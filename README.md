# exfil

A bash script that extracts production WordPress websites and updates their local versions on my computer. Designed to run on a MacBook.

The repo also holds [`landfall.sh`](#landfall-making-a-copied-down-multisite-reachable-locally), which makes a copied-down WordPress multisite reachable locally.

## How to Use

### Dependencies

1. Requires bash 4.2
	- Associative arrays were introduced in bash 4.0
	- The `-v` flag used on line 580 `if [ -v SITE[script_after] ]` tests whether an associative array key actually exists was added in bash 4.2.
2. Requires sshpass for any site configured with ssh_password rather than ssh_remote_key_file.
3. Requires Node.js to generate a colored circle SVG when creating a missing `favicon.ico` via `client-color-coder.js`.
4. Requires ImageMagick (`magick`) to convert that SVG into a multi-size `favicon.ico`.

### Instructions

1. [Download](https://github.com/csalzano/exfil/archive/master.zip) exfil.sh and this README.md file
2. Create a configuration file `example.conf` for each local and production website pair. Use the sample file contents below.
3. Change the email address on [line 24](https://github.com/csalzano/exfil/blob/master/exfil.sh#L24) to your email address. Consider using a command like `sed -i '' -e "s|938411+csalzano@users.noreply.github.com|youremail@example.com|g" exfil.sh`
4. Navigate to the directory that contains `exfil.sh` and your configuration files in Terminal
5. Type `bash exfil.sh` or `bash exfil.sh example` to skip the prompt asking which configuration file should be loaded
6. Enter `q` at any prompt to abort the program

## Sample Configuration File

Create a file in the same directory as `exfil.sh` named `example.conf` and change all the example values to match your local and production environments. An explanation of each variable in the config file can be found below the sample.

```
declare -A SITE=(

	[ssh_user_at_host]="user@host.tld"
	[ssh_port]=12345
	[ssh_password]=""
	[ssh_remote_key_file]="privatekeyfilename"

	[production_mysql_database]="database_name"
	[production_mysql_user]="user"
	[production_mysql_password]="password"

	[local_mysql_database]="database_name"
	[local_mysql_user]="user"
	[local_mysql_password]="password"

	[production_domain]="://example.xyz"
	[local_domain]="://example.test"

	[production_path]="path/public_html/example.xyz/"
	[local_path]="/Users/user/Sites/example/"

	[production_root_path]="path/"

	[script_after]=""
)
# Passes ssh_password to sshpass via the SSHPASS environment variable
export SSHPASS="${SITE[ssh_password]}"
```

#### Explanation of Config File Variables

- __ssh_user_at_host__ The SSH user name and host separated by @. *user@example.com*
- __ssh_port__ The port number where SSH is available. *58134*
- __ssh_password__ The SSH user password. See SSH Authentication notes below. *o0o00oo0oo00o0o*
- __ssh_remote_key_file__ The name of a file containing an SSH private key. SSH Authentication notes below. *example*
- __production_mysql_database__ The name of the database on the remote server. *breakfastco*
- __production_mysql_user__ The name of the user with permission to query the remote database. *user_name*
- __production_mysql_password__ The remote database user's password. *66g6gggg6g66g*
- __local_mysql_database__ The name of the database on the local server. *wp_breakfastco*
- __local_mysql_user__ The name of the user with permission to query the local database. *root*
- __local_mysql_password__ The local database user's password *root*
- __production_domain__ The remote site's domain including subdomain and starting with `://`. Used to change all URLs stored in the database. The host is matched with a leading slash, so both `://example.com` and JSON `\/\/example.com` are replaced in one pass. When this value does not already start with `://www.`, a `www.` version is replaced too. *://example.com*
- __local_domain__ The local site's domain including subdomain and starting with `://`. *://example.test*
- __production_path__ Full path to the WordPress root folder on the remote server. *path/public_html/example.com/*
- __local_path__ Full path to the WordPress root folder on the local server. */Users/user/Sites/example/*
- __production_root_path__ Full path to the user's home directory you land in when connecting to the server via SSH. Sometimes does not like a preceding slash. *path/*
- __script_after__ Optional. Script to run after the local copy of the site is updated. Find my favorites in the [Shell Command Library](https://breakfastco.xyz/wp-cli-command-library/). `wp user create corey 938411+csalzano@users.noreply.github.com --role=administrator`

### SSH Authentication

This script supports both password and public key SSH authentication. To use a password, provide it in `ssh_password`. Register an SSH private key file using a command like `ssh-add /Users/{user-name}/{...}/privatekeyfilename` before running exfil, and provide the private key file name in `ssh_remote_key_file`.

## Running script_after Without a Full Sync

To re-run a conf file's `script_after` commands against an already-synced local site — without downloading anything — source the conf file and eval the value directly. Run from any directory:

```bash
source ~/Sites/site.conf && cd "${SITE[local_path]}" && eval "${SITE[script_after]}"
```

Swap the conf filename for any other site:

```bash
source ~/Sites/site.conf && cd "${SITE[local_path]}" && eval "${SITE[script_after]}"
```

The `source` loads the conf and populates the `SITE` array. The `cd` puts the shell in the WordPress root so wp-cli targets the right site. Then `eval` runs the commands exactly as exfil would.

## landfall: making a copied-down multisite reachable locally

`exfil.sh` extracts a site from production. `landfall.sh` is the other half: it takes a WordPress **multisite** that has just landed on this Mac and makes every blog in the network resolve through Valet. exfil rewrites one domain pair, the primary site's, which leaves a multisite half-done — every content URL rewritten and most of the blogs still unreachable.

The name is the counterpart to exfil's: exfil is the extraction, landfall is where the site comes ashore and starts being somewhere. `infil` was the obvious pair but it reads as the reverse direction, like pushing a site back up to the server, which is the one thing this script must never do.

### Dependencies

1. Requires bash 4.2, the same as exfil.
2. Requires [wp-cli](https://wp-cli.org/).
3. Requires [Laravel Valet](https://laravel.com/docs/valet).
4. Requires `jq` to read `~/.config/valet/config.json`.

### Instructions

Run it from a WordPress root, or pass a path:

```bash
bash ~/Sites/exfil/landfall.sh --dry-run
```

```bash
bash ~/Sites/exfil/landfall.sh ~/Sites/example
```

It is harmless on a single site — it detects `MULTISITE` and exits cleanly — so it is safe to put in every .conf file's `script_after`, where it runs in the site root with no arguments:

```
[script_after]="bash /Users/user/Sites/exfil/landfall.sh"
```

### Options

- __--dry-run__ Report every intended change without making any.
- __--no-secure__ Skip `valet secure`, and skip the `http` to `https` rewrite that depends on a certificate existing. Blogs converted this way stay on `http`, and a later run sees them as already local and leaves them alone; `--secure-all` is how you come back to them.
- __--secure-all__ Also issue certificates for, and move to `https`, blogs that were already on the Valet TLD. Off by default so a routine run does not touch a blog somebody converted by hand.
- __--all-blogs__ Include blogs flagged `archived` or `deleted` in `wp_blogs`. They are skipped by default: WordPress refuses to serve them anyway, so rewriting their URLs buys nothing and risks colliding with a live blog.
- __--no-cookie-domain__ Leave `wp-config.php` alone instead of defining `COOKIE_DOMAIN` as an empty string.
- __--help__ Usage.

### What it does

1. Reads `MULTISITE`, `SUBDOMAIN_INSTALL`, `DOMAIN_CURRENT_SITE`, `PATH_CURRENT_SITE` and `$table_prefix` from `wp-config.php`, and the blog list from `wp_blogs`.
2. Defines `COOKIE_DOMAIN` as an empty string in `wp-config.php` if it is not defined already, so you can log in to a mapped-domain blog.
3. Works out each blog's local hostname by keeping the hostname and swapping its public suffix for the Valet TLD, so `www.example.co.uk` becomes `www.example.test`. A short list of two-label suffixes in the script keeps `.co.uk` and `.com.au` from turning into `example.co.test`.
4. Search-replaces the old hostname for the new one across the network with `--network --all-tables-with-prefix --report-changed-only`, then reads `wp_blogs.domain` back to confirm it moved rather than trusting the replacement count.
5. Runs `valet link` for any hostname Valet is not already serving, and `valet secure` for its certificate.
6. Rewrites `http://` to `https://` for each converted hostname once its certificate exists, in both the plain and the JSON-escaped form.
7. Reports what it changed, and which already-local blogs are still on `http`.

### Notes on how it decides things

- __Valet serves wildcard subdomains__ of any parked or linked site, so in a subdomain multisite a blog that is a subdomain of the primary needs no link at all. `www.example.com` becoming `www.example.test` is served by the parked `example` directory for free. landfall resolves each hostname label by label against `~/.config/valet/Sites` and the parked `paths`, and only links what nothing already serves. It links the bare name rather than the `www` one, because linking `example` covers `example.test` and `www.example.test` both.
- __Matching the bare hostname, not `/host`.__ exfil deliberately matches `/host` so that `://host` and the escaped `\/\/host` that Gravity Forms stores are both caught in one pass. But `wp_blogs.domain` holds a bare hostname with no leading slash, so that pattern never touches it. landfall matches the bare hostname, which updates `wp_blogs.domain` along with everything else in a single pass.
- __COOKIE_DOMAIN.__ A mapped-domain network cannot be logged in to without it. For a subdomain install `ms_cookie_constants()` sets `COOKIE_DOMAIN` to `'.' . DOMAIN_CURRENT_SITE`, and that cookie is never sent to a blog on a different root domain, so wp-login.php answers "Cookies are blocked or not supported by your browser" and the login loop never ends. Empty means use the request host. landfall inserts it after the last of the multisite constants, so it is defined before `ms_cookie_constants()` runs and so the next person reading `wp-config.php` finds it where it belongs. It is applied to every multisite, not only the ones with mapped domains: it is harmless for a subdirectory network where every blog shares the host, and for a subdomain network where every blog is under the primary, and you do not have to remember which kind you are looking at.
- __The primary is special.__ If blog 1's domain changes, `DOMAIN_CURRENT_SITE` in `wp-config.php` and the `wp_site` table have to move with it or the whole network stops resolving. landfall does the primary first, writes `wp-config.php` immediately after the database, and verifies both.
- __Subdirectory multisites.__ With `SUBDOMAIN_INSTALL` false, blogs sharing the primary domain are told apart by their path and need nothing of their own; converting the primary rewrites the one hostname they all use. Only blogs with their own mapped domain are converted.
- __Idempotent.__ Running it twice is a no-op. Blogs already on the Valet TLD are skipped and `valet link` is never re-run for an existing link.

### It refuses rather than half-finishing

- A target path that is not under `~/Sites` or `~/sites`.
- A hostname that would not end in the Valet TLD after conversion.
- A collision: `example.com` and `example.co.uk` both reduce to `example.test`. It stops before changing anything rather than silently merging two blogs.
- A hostname another local site already serves, which would leave the blog shadowed.

## changelog

### 3.2.1

- __Fixed__ Drops every table in the local database before importing. The wipe query had extra quotes around the database name, so it never found the tables and MySQL printed `ERROR 1065` and `ERROR 1243`. An empty database is now a no-op.
- __Fixed__ Exports with `mariadb-dump` when the server has it, and `mysqldump` otherwise. Avoids MariaDB's "Deprecated program name" warning. Fixes #28.
- __Fixed__ Replaces the production database user in `DEFINER` statements with the local user before importing, so views, triggers, and routines work locally. Fixes #22.

### 3.2.0

- __Added__ `landfall.sh`, which makes a copied-down multisite reachable locally. Documented above. Call it from a .conf file's `script_after`; it exits cleanly on a single site.
- __Changed__ Replaces `/host` instead of `://host`, so plain URLs and JSON-escaped URLs are updated in one pass instead of two. Plugins and themes still load so serialized objects can be rewritten.
- __Fixed__ On WP Engine, exports the database with wp-cli into the site directory, where rsync can download it, and retries that export.
- __Fixed__ Skips `wp plugin install` when the plugin is already on disk, so premium plugins are not requested from WordPress.org.

### 3.0.0

- __Added__ Generates a unique colored circle `favicon.ico` when a local site does not already have one, using `client-color-coder.js` and ImageMagick.
- __Added__ File treatment option `b` = Themes, Plugins, and Uploads for both delete and download.
- __Added__ File treatment option `c` = All of wp-content for delete (download already had this under `a`).
- __Added__ Download support for Gravity Forms uploads (`ugf`) and for Themes, Plugins, Must-Use Plugins, and Uploads (`a`).
- __Changed__ Unifies the delete and download prompts so both present the same file treatment options.
- __Changed__ Moves "All of wp-content" from download option `a` to `c` so `a` means Themes, Plugins, Must-Use Plugins, and Uploads on both prompts.
- __Fixed__ Favicon color generation always produced the same dark blue. Now derives a full RGB color from the site folder name.

### 2.2.0

- __Added__ Starts installing and/or activating GF wp-cli add-on if Gravity Forms is installed.
- __Fixed__ Sets and restores DISABLE_WP_CRON constant. Avoid missing database table errors by disabling wp-cron while we work on the site.

### 2.1.3

- __Fixed__ Instead of a WP Engine fallback, uses wp-cli to export the database any time mysqldump fails. Restores compatibility with WP Engine.

### 2.1.2

- __Fixed__ Updates documentation. "Requires bash 5" was incorrect. This script requires bash 4.2. Clarifies when sshpass is required.

### 2.1.1

- __Fixed__ Skip plugins when fetching table prefix.
- __Fixed__ Prevent ever setting the table prefix to empty string.

### 1.8.1

- __Fixed__ Fixes a bug when downloading "All of wp-content"

### 1.8.0

- __Added__ Replaces Gravity Forms Cloudflare Turnstile add-on site key and secret keys with dummy values that will always pass.

### 1.7.3

- __Fixed__ Changes all multi file transfers to use rsync instead of scp.
- __Fixed__ Adds a warning when sshpass is being used.
- __Fixed__ Prevents sshpass from being used when no password is found in conf file.

### 1.7.2

- __Fixed__ Do not activate the use-mailhog plugin before the folder is renamed.
- __Fixed__ Only replaces www. versions of the production domain if the production domain does not already start with www.
- __Fixed__ Adds -O parameter to all scp calls so the script works on WP Engine.
- __Changed__ Adds the --report-changed-only parameter to all wp search-replace calls to shrink the output.

### 1.7.1

- __Added__ Checks one level above the current directory for .conf files. I have moved this script into a directory to simplify my copy of the repo.
- __Fixed__ Adds --no-tablespaces to the mysqldump commands. Rocket.net requires it.

### 1.7.0

- __Changed__ Stops installing and activating stop-emails. Replaces it with use-mailhog.

### 1.6.2

- __Added__ Now replaces versions of each domain that begin with `://www.` in addition to the provided domains.
- __Changed__ Changes my email address in the code to a Github anonymized address.

### 1.6.0

- __Added__ Now detects a `$table_prefix` mismatch and edits the local `wp-config.php` to match remote

### 1.5.0

- __Added__ Now checks for the WP Engine mysql.sql file when `mysqldump` fails

### 1.4.0

- __Added__ Adds a .conf file variable `script_after` to hold scripting that will be run in the local site's directory after the local site is updated.

### 1.3.0

- __Added__ Accepts `q` at any prompt to abort the program.
- __Added__ If the Gravity Forms plugin is active, exfil now activates or installs and activates the [Power Boost for Gravity Forms](https://wordpress.org/plugins/power-boost-for-gravity-forms/) plugin.
- __Added__ Deactivates SiteGround's [SG Optimizer](https://wordpress.org/plugins/sg-cachepress/) plugin if it is active.
- __Added__ Installs and activates the [Stop Emails](https://wordpress.org/plugins/stop-emails/) plugin if it is not found to be active.
- __Fixed__ Specify a full path when saving the .sql backup file on the server so we can predict where to find it.
- __Changed__ Asks whether to delete the downloaded .sql file after importing it before starting the import. This puts all questions at the beginning, and lets the program exit instead of sitting on this question if the user turns their attention away while the import is running.

### 1.2.1

- __Fixed__ Now checks that the specified .conf file exists before trying to load it. If the file does not exist, delivers an error message and aborts the program.

### 1.2.0

- __Added__ Adds the GPL 2 license file
- __Added__ Adds instructions to change the email address used to overwrite the admin email
- __Changed__ Changes the file download feature to present a menu with five choices instead of just yes/no on the whole wp-content folder

### 1.1.1

- __Changed__ Now suppresses the server's welcome message during ssh connections for cleaner output
- __Changed__ Skips loading plugins and themes when running [WP CLI](https://wp-cli.org/) commands for cleaner output
- __Changed__ Downloading the wp-content folder is now optional
- __Fixed__ The delete local .sql files feature now works

### 1.1.0

- __Added__ Now downloads the `wp-content` directory

### 1.0.1

- __Fixed__ Edits all `ssh` commands to add option `-o StrictHostKeyChecking=no`. This prevents the prompt `Are you sure you want to continue connecting (yes/no)?` from disrupting the first call to `ssh`. I had been manually connecting with `ssh` prior to using this script to answer yes to the prompt, and this version eliminates that step by always trusting the host keys.

### 1.0.0

First version that supports both SSH password and public key authentication methods.

- __Added__ Adds this change log to README.md
- __Removed__ Removes duplicate credentials in configuration files
