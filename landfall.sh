#!/bin/bash
#
#
#		  _                    _   __          _   _
#		 | |  __ _  _ __    __| | / _|  __ _  | | | |
#		 | | / _` || '_ \  / _` || |_  / _` | | | | |
#		 | || (_| || | | || (_| ||  _|| (_| | | | | |
#		 |_| \__,_||_| |_| \__,_||_|   \__,_| |_| |_|
#
#		landfall
#
#		makes a copied-down WordPress multisite reachable locally
#
#		version 1.0.0
#
#
# exfil extracts a site from production. landfall is the other half: it takes a
# multisite that has just landed on this Mac and makes every blog in the network
# resolve through Valet. Harmless on single-site installs, so it is safe to call
# from every .conf file's script_after.
#
# Usage:
#
#	bash landfall.sh [path] [--dry-run] [--no-secure] [--secure-all]
#	                 [--all-blogs] [--no-cookie-domain] [--help]
#
# With no path it works on the current directory, which is how exfil's
# script_after calls it:
#
#	[script_after]="bash /Users/user/Sites/exfil/landfall.sh"
#
# Dependencies: bash 4.2+, wp-cli, Laravel Valet, jq.


landfall_version="1.0.0"

# Colors for red and yellow text.
RED='\033[0;31m'
YELLOW='\033[0;33m'
NO_COLOR='\033[0m'

landfall_fail() {
	printf "${RED}%s${NO_COLOR}\n" "$1" >&2
	exit 1
}

landfall_warn() {
	printf "${YELLOW}%s${NO_COLOR}\n" "$1" >&2
}

landfall_usage() {
	cat <<'EOFUSAGE'
landfall — makes a copied-down WordPress multisite reachable locally

	bash landfall.sh [path] [options]

	path            WordPress root to work on. Defaults to the current
	                directory. Must live under ~/Sites or ~/sites.

	--dry-run       Report every intended change without making any.
	--no-secure     Skip `valet secure`, and skip the http -> https rewrite
	                that depends on it.
	--secure-all    Also issue certificates for, and move to https, the blogs
	                that were already on the Valet TLD. Off by default so a
	                normal run leaves converted-by-hand blogs untouched; use
	                it to make the whole network one scheme.
	--all-blogs     Include blogs flagged archived or deleted in wp_blogs.
	                They are skipped by default.
	--no-cookie-domain
	                Leave wp-config.php alone instead of defining
	                COOKIE_DOMAIN as an empty string. Without that constant,
	                logging in to a mapped-domain blog fails.
	--help          This message.
EOFUSAGE
}


# ------------------------------------------------------------------ parameters

landfall_path=""
landfall_dry_run="n"
landfall_secure="y"
landfall_secure_all="n"
landfall_all_blogs="n"
landfall_cookie_domain="y"

for ARG in "$@"
do
	case $ARG in
		--dry-run)
			landfall_dry_run="y"
		;;

		--no-secure)
			landfall_secure="n"
		;;

		--secure-all)
			landfall_secure_all="y"
		;;

		--all-blogs)
			landfall_all_blogs="y"
		;;

		--no-cookie-domain)
			landfall_cookie_domain="n"
		;;

		-h|--help)
			landfall_usage
			exit 0
		;;

		--path=*)
			landfall_path="${ARG#--path=}"
		;;

		-*)
			landfall_fail "landfall: unrecognized option ${ARG}. Try --help."
		;;

		*)
			if [ -n "${landfall_path}" ]
			then
				landfall_fail "landfall: more than one path given. Try --help."
			fi
			landfall_path="$ARG"
		;;
	esac
done

if [ -z "${landfall_path}" ]
then
	landfall_path="$( pwd )"
fi

if [ ! -d "${landfall_path}" ]
then
	landfall_fail "landfall: ${landfall_path} is not a directory."
fi

# Canonicalize so the ~/Sites guard below cannot be walked around with symlinks
# or ../.. segments.
landfall_path="$( cd "${landfall_path}" && pwd -P )"

# Never touch production. Only paths under the directories where local sites
# live are allowed, and that check happens before anything is read or written.
case "${landfall_path}" in
	"${HOME}"/Sites | "${HOME}"/Sites/* | "${HOME}"/sites | "${HOME}"/sites/* )
		# Allowed.
	;;
	*)
		landfall_fail "landfall: refusing to run on ${landfall_path}. Only paths under ${HOME}/Sites are allowed."
	;;
esac

if [ ! -f "${landfall_path}/wp-config.php" ]
then
	landfall_fail "landfall: no wp-config.php in ${landfall_path}."
fi

for landfall_dependency in wp valet jq
do
	if ! command -v "${landfall_dependency}" > /dev/null 2>&1
	then
		landfall_fail "landfall: ${landfall_dependency} is required but was not found in PATH."
	fi
done

echo "landfall ${landfall_version} — ${landfall_path}"
if [ "y" == "${landfall_dry_run}" ]
then
	echo "Dry run. Nothing will be changed."
fi


# -------------------------------------------------------------------- wp-cli

# wp-cli's own phar emits "Deprecated:" notices under recent PHP versions, and
# several of these sites emit warnings about uninitialized classes. Everything
# here runs with --skip-plugins --skip-themes and strips the noise so the output
# is readable.
landfall_strip_notices() {
	grep -vE '^(PHP )?(Deprecated|Notice):' | sed '/^[[:space:]]*$/d'
}

# Runs a wp-cli command against the target site and returns its output with the
# PHP notices stripped. Returns wp-cli's own exit status.
landfall_wp() {
	local out status
	out="$( wp "$@" --path="${landfall_path}" --skip-plugins --skip-themes 2>&1 )"
	status=$?
	printf '%s\n' "${out}" | landfall_strip_notices
	return $status
}

# Replaces a string in every table of the network. --all-tables-with-prefix
# catches tables that plugins never registered on $wpdb, which is where the
# stale hostnames tend to hide.
landfall_search_replace() {
	local dry=""
	if [ "y" == "${landfall_dry_run}" ]
	then
		dry="--dry-run"
	fi
	landfall_wp search-replace "$1" "$2" \
		--network \
		--all-tables-with-prefix \
		--report-changed-only \
		${dry}
}


# ------------------------------------------------------------- is it multisite?

# wp config get exits non-zero when the constant is absent, and prints an empty
# string when it is defined as false. Both mean single site.
landfall_multisite="$( landfall_wp config get MULTISITE --type=constant 2>/dev/null )"
if [ "1" != "${landfall_multisite}" ]
then
	echo "Not a multisite. Nothing to do."
	exit 0
fi

# 1 for a subdomain install, empty for a subdirectory install.
landfall_subdomain_install="$( landfall_wp config get SUBDOMAIN_INSTALL --type=constant 2>/dev/null )"
landfall_domain_current_site="$( landfall_wp config get DOMAIN_CURRENT_SITE --type=constant 2>/dev/null )"
landfall_path_current_site="$( landfall_wp config get PATH_CURRENT_SITE --type=constant 2>/dev/null )"
landfall_table_prefix="$( landfall_wp config get table_prefix --type=variable 2>/dev/null )"

if [ -z "${landfall_domain_current_site}" ]
then
	landfall_fail "landfall: MULTISITE is true but DOMAIN_CURRENT_SITE is empty in wp-config.php."
fi

if [ -z "${landfall_table_prefix}" ]
then
	landfall_fail "landfall: could not read \$table_prefix from wp-config.php."
fi

if [ "1" == "${landfall_subdomain_install}" ]
then
	landfall_install_type="subdomain"
else
	landfall_install_type="subdirectory"
fi

echo "Multisite detected: ${landfall_install_type} install, primary ${landfall_domain_current_site}${landfall_path_current_site}"


# ------------------------------------------------------------- COOKIE_DOMAIN

# A mapped-domain network cannot be logged in to without COOKIE_DOMAIN defined
# as an empty string. For a subdomain install ms_cookie_constants() sets
# COOKIE_DOMAIN to '.' . DOMAIN_CURRENT_SITE, and that cookie is never sent to a
# blog sitting on a different root domain, so wp-login.php answers "Cookies are
# blocked or not supported by your browser" and the login loop never ends.
# Empty means "use the request host", which is what every blog in a
# mapped-domain network needs.
#
# It goes in with the other multisite constants so it is defined before
# ms_cookie_constants() runs, and so the next person reading wp-config.php finds
# it where it belongs.
landfall_ensure_cookie_domain() {
	local config="${landfall_path}/wp-config.php" line snippet tmp

	# Defined already? `wp config get` exits non-zero only when the constant is
	# absent, so this is true even when the value is the empty string we want.
	if wp config get COOKIE_DOMAIN --type=constant --path="${landfall_path}" > /dev/null 2>&1
	then
		echo "COOKIE_DOMAIN is already defined in wp-config.php"
		return 0
	fi

	# Insert after the last of the multisite constants.
	line="$( grep -nE "^[[:space:]]*define\([[:space:]]*'(MULTISITE|SUBDOMAIN_INSTALL|DOMAIN_CURRENT_SITE|PATH_CURRENT_SITE|SITE_ID_CURRENT_SITE|BLOG_ID_CURRENT_SITE)'" "${config}" | tail -1 | cut -d: -f1 )"
	if [ -z "${line}" ]
	then
		landfall_warn "landfall: MULTISITE is true but no multisite constants were found in wp-config.php, so there is nowhere obvious to put COOKIE_DOMAIN. Add define( 'COOKIE_DOMAIN', '' ); by hand or logging in to a mapped-domain blog will fail."
		return 0
	fi

	if [ "y" == "${landfall_dry_run}" ]
	then
		echo "Would define COOKIE_DOMAIN as an empty string in wp-config.php, after line ${line}"
		return 0
	fi

	snippet="$( mktemp )"
	tmp="$( mktemp )"
	cat > "${snippet}" <<'EOFCOOKIE'

/*
 * Added by landfall. This network maps blogs onto their own root domains. For a
 * subdomain install WordPress would otherwise set COOKIE_DOMAIN to
 * '.' . DOMAIN_CURRENT_SITE, and that cookie is never sent to a blog on a
 * different root domain, so wp-login.php reports "Cookies are blocked or not
 * supported by your browser." Empty means use the request host, which is what
 * any mapped-domain network needs.
 */
define( 'COOKIE_DOMAIN', '' );
EOFCOOKIE

	if awk -v at="${line}" -v snip="${snippet}" '
		{ print }
		NR == at { while ( ( getline l < snip ) > 0 ) { print l } }
	' "${config}" > "${tmp}" && [ -s "${tmp}" ]
	then
		cat "${tmp}" > "${config}"
		echo "Defined COOKIE_DOMAIN as an empty string in wp-config.php, after line ${line}"
	else
		landfall_warn "landfall: failed to edit wp-config.php. Add define( 'COOKIE_DOMAIN', '' ); by hand."
	fi
	rm -f "${snippet}" "${tmp}"
}

if [ "y" == "${landfall_cookie_domain}" ]
then
	landfall_ensure_cookie_domain
fi


# --------------------------------------------------------------------- valet

landfall_valet_config="${HOME}/.config/valet/config.json"
if [ ! -f "${landfall_valet_config}" ]
then
	landfall_fail "landfall: ${landfall_valet_config} not found. Is Valet installed?"
fi

landfall_valet_tld="$( jq -r '.tld // "test"' "${landfall_valet_config}" )"
landfall_valet_links_dir="${HOME}/.config/valet/Sites"
landfall_valet_certs_dir="${HOME}/.config/valet/Certificates"

# Parked directories. A directory named foo inside one of these is served at
# foo.<tld>, and Valet serves wildcard subdomains of it too.
mapfile -t landfall_valet_paths < <( jq -r '.paths[]?' "${landfall_valet_config}" )

# Which directory does Valet serve for the single label $1? Prints the path, or
# nothing. Links win over parked directories because Valet's own Sites folder is
# listed first in config.json's paths.
landfall_name_owner() {
	local name="$1" parked
	if [ -L "${landfall_valet_links_dir}/${name}" ] && [ -d "${landfall_valet_links_dir}/${name}" ]
	then
		( cd -P "${landfall_valet_links_dir}/${name}" && pwd -P )
		return 0
	fi
	for parked in "${landfall_valet_paths[@]}"
	do
		if [ "${parked}" == "${landfall_valet_links_dir}" ]
		then
			continue
		fi
		if [ -d "${parked}/${name}" ]
		then
			( cd -P "${parked}/${name}" && pwd -P )
			return 0
		fi
	done
	return 1
}

# Who serves the hostname $1? Sets landfall_owner_path and landfall_owner_name, or
# clears both when nothing serves it.
#
# Valet serves wildcard subdomains of any parked or linked site, so
# employment.direct2lawyers.test resolves purely because direct2lawyers.test is
# parked. That is why this walks the labels from left to right: the first one
# that resolves is the site actually doing the serving.
landfall_owner_path=""
landfall_owner_name=""
landfall_resolve_host() {
	local rest="${1%.${landfall_valet_tld}}" owner
	landfall_owner_path=""
	landfall_owner_name=""
	while [ -n "${rest}" ]
	do
		if owner="$( landfall_name_owner "${rest}" )"
		then
			landfall_owner_path="${owner}"
			landfall_owner_name="${rest}"
			return 0
		fi
		if [[ "${rest}" != *.* ]]
		then
			break
		fi
		# Drop the leftmost label: www.example -> example. Valet serves
		# wildcard subdomains, so the parent name is what resolves.
		rest="${rest#*.}"
	done
	return 1
}

# The name to hand `valet link`. Link the bare name rather than the www one:
# linking example covers example.test and www.example.test both.
landfall_link_name() {
	local base="${1%.${landfall_valet_tld}}"
	printf '%s' "${base##*.}"
}


# ------------------------------------------------------- public suffix handling

# Converting a hostname means keeping it and swapping its public suffix for the
# Valet TLD, so www.example.co.uk becomes www.example.test. Naively dropping the
# last label would produce www.example.co.test.
#
# How this decides: the full Public Suffix List is thousands of entries that go
# stale and would need fetching and caching. Instead the last two labels are
# checked against the short list below, which covers the country-code
# registries whose second level is an administrative label. Anything not on the
# list is treated as a single-label suffix, which is correct for .com, .net,
# .org, .io, .uk, .de and every other gTLD or flat ccTLD. Three-label suffixes
# are not handled; add them here if a client ever turns up on one.
landfall_multi_label_suffixes="
ac.uk co.uk gov.uk ltd.uk me.uk net.uk nhs.uk org.uk plc.uk police.uk sch.uk
asn.au com.au edu.au gov.au id.au net.au org.au
ac.nz co.nz geek.nz govt.nz net.nz org.nz school.nz
co.za gov.za net.za org.za web.za
com.ar com.br net.br org.br com.mx com.co com.pe com.uy
ac.in co.in net.in org.in
ac.jp co.jp go.jp ne.jp or.jp
com.cn gov.cn net.cn org.cn
com.hk com.my com.ph com.sg com.tw com.tr com.ua com.vn
co.id co.il co.ke co.kr co.th com.ng com.pk com.sa org.il
"

# Prints the local hostname for the production hostname $1.
landfall_local_host() {
	local host="$1" last_two
	# Already on the Valet TLD. Leave it exactly as it is.
	if [ "${host}" == "${landfall_valet_tld}" ] || [[ "${host}" == *".${landfall_valet_tld}" ]]
	then
		printf '%s' "${host}"
		return 0
	fi
	last_two="$( awk -F. 'NF >= 2 { print $(NF-1)"."$NF }' <<< "${host}" )"
	if [ -n "${last_two}" ] && [[ " $( echo ${landfall_multi_label_suffixes} ) " == *" ${last_two} "* ]]
	then
		printf '%s.%s' "${host%.${last_two}}" "${landfall_valet_tld}"
		return 0
	fi
	if [[ "${host}" == *.* ]]
	then
		printf '%s.%s' "${host%.*}" "${landfall_valet_tld}"
		return 0
	fi
	# A single label with no suffix to swap. Append the TLD.
	printf '%s.%s' "${host}" "${landfall_valet_tld}"
}


# -------------------------------------------------------------- read the blogs

# wp_blogs holds a bare hostname with no leading slash and no scheme.
landfall_blogs_query="SELECT blog_id, domain, path, archived, deleted FROM ${landfall_table_prefix}blogs ORDER BY blog_id"
if ! landfall_blogs_raw="$( landfall_wp db query "${landfall_blogs_query}" --skip-column-names )" || [ -z "${landfall_blogs_raw}" ]
then
	landfall_fail "landfall: could not read ${landfall_table_prefix}blogs. ${landfall_blogs_raw}"
fi

# Parallel arrays describing the work. landfall_todo_* holds blogs to convert.
landfall_todo_id=()
landfall_todo_old=()
landfall_todo_new=()
landfall_todo_path=()
landfall_skipped_local=()
landfall_skipped_flagged=()
landfall_skipped_shared=()
landfall_insecure_local=()

# new hostname -> what claims it, for collision detection.
declare -A landfall_claimed=()
landfall_rows=0

while IFS=$'\t' read -r blog_id blog_domain blog_path blog_archived blog_deleted
do
	# Guard against anything that is not a wp_blogs row, including stray
	# notice text that slipped past the filter.
	if [[ ! "${blog_id}" =~ ^[0-9]+$ ]] || [ -z "${blog_domain}" ]
	then
		continue
	fi
	landfall_rows=$(( landfall_rows + 1 ))

	# Archived and deleted blogs are skipped. WordPress refuses to serve them
	# anyway, so rewriting their URLs buys nothing and risks colliding with a
	# live blog. --all-blogs includes them.
	if [ "n" == "${landfall_all_blogs}" ] && { [ "1" == "${blog_archived}" ] || [ "1" == "${blog_deleted}" ]; }
	then
		landfall_skipped_flagged+=( "${blog_id} ${blog_domain} (archived=${blog_archived} deleted=${blog_deleted})" )
		continue
	fi

	# In a subdirectory install, blogs that share the primary domain are told
	# apart by their path, not by a hostname of their own. Converting the
	# primary rewrites the one hostname they all use, so they need nothing of
	# their own. This has to be checked before the already-local test below, or
	# every one of them looks like a separate blog sitting on the same
	# hostname.
	if [ "subdirectory" == "${landfall_install_type}" ] \
		&& [ "${blog_domain}" == "${landfall_domain_current_site}" ] \
		&& [ "${blog_path}" != "${landfall_path_current_site}" ]
	then
		landfall_skipped_shared+=( "${blog_id} ${blog_domain}${blog_path}" )
		continue
	fi

	# Already local. Leave it alone, but remember it owns this hostname.
	if [ "${blog_domain}" == "${landfall_valet_tld}" ] || [[ "${blog_domain}" == *".${landfall_valet_tld}" ]]
	then
		if [ -n "${landfall_claimed[${blog_domain}|${blog_path}]}" ]
		then
			landfall_fail "landfall: collision. Blog ${blog_id} is already on ${blog_domain}${blog_path} and ${landfall_claimed[${blog_domain}|${blog_path}]} would be converted to it. Nothing has been changed. Give one of them a different local hostname by hand and run landfall again."
		fi
		landfall_skipped_local+=( "${blog_id} ${blog_domain}" )
		landfall_claimed["${blog_domain}|${blog_path}"]="blog ${blog_id} (already local)"
		continue
	fi

	new_host="$( landfall_local_host "${blog_domain}" )"

	# Never operate on a hostname that is not on the Valet TLD after
	# conversion.
	if [[ "${new_host}" != *".${landfall_valet_tld}" ]]
	then
		landfall_fail "landfall: blog ${blog_id} domain ${blog_domain} converts to ${new_host}, which is not on .${landfall_valet_tld}. Refusing."
	fi

	# The collision key carries the path as well as the hostname. Two blogs
	# arriving at one hostname are only a collision when they also share a
	# path; in a subdirectory install they legitimately do not.
	if [ -n "${landfall_claimed[${new_host}|${blog_path}]}" ]
	then
		landfall_fail "landfall: collision. Blog ${blog_id} (${blog_domain}) and ${landfall_claimed[${new_host}|${blog_path}]} both want ${new_host}${blog_path}. Nothing has been changed. Give one of them a different local hostname by hand and run landfall again."
	fi
	landfall_claimed["${new_host}|${blog_path}"]="blog ${blog_id} (${blog_domain})"

	landfall_todo_id+=( "${blog_id}" )
	landfall_todo_old+=( "${blog_domain}" )
	landfall_todo_new+=( "${new_host}" )
	landfall_todo_path+=( "${blog_path}" )
done <<< "${landfall_blogs_raw}"

# Every multisite has at least blog 1. No parsable rows means the query did not
# do what it looks like it did, and reporting "nothing to do" would be a lie.
if [ 0 -eq ${landfall_rows} ]
then
	landfall_fail "landfall: no blogs could be read from ${landfall_table_prefix}blogs. ${landfall_blogs_raw}"
fi


# ------------------------------------------------------------------- the plan

# For each blog to convert, work out whether Valet already serves the new
# hostname, which name needs linking, and which name needs a certificate.
landfall_todo_link=()
landfall_todo_secure=()

landfall_index=0
while [ ${landfall_index} -lt ${#landfall_todo_id[@]} ]
do
	new_host="${landfall_todo_new[$landfall_index]}"
	link_name="$( landfall_link_name "${new_host}" )"

	if landfall_resolve_host "${new_host}"
	then
		if [ "${landfall_owner_path}" == "${landfall_path}" ]
		then
			# This site already serves it, either as the parked directory or
			# through a link made on an earlier run.
			landfall_todo_link+=( "" )
			landfall_todo_secure+=( "${landfall_owner_name}" )
		else
			landfall_fail "landfall: ${new_host} is already served by ${landfall_owner_path} as '${landfall_owner_name}'. Blog ${landfall_todo_id[$landfall_index]} would be shadowed by another local site. Nothing has been changed."
		fi
	else
		landfall_todo_link+=( "${link_name}" )
		landfall_todo_secure+=( "${link_name}" )
	fi

	landfall_index=$(( landfall_index + 1 ))
done

# Report the already-local blogs that are still on http, so a half-and-half
# network is visible rather than silent. These are left alone on purpose.
landfall_urls="$( landfall_wp site list --fields=blog_id,url 2>/dev/null )"
for landfall_entry in "${landfall_skipped_local[@]}"
do
	blog_id="${landfall_entry%% *}"
	if grep -qE "^${blog_id}[[:space:]]+http://" <<< "${landfall_urls}"
	then
		landfall_insecure_local+=( "${landfall_entry}" )
	fi
done

echo
echo "Blogs needing work: ${#landfall_todo_id[@]}"
if [ 0 -eq ${#landfall_todo_id[@]} ]
then
	echo "  (none)"
else
	printf '  %-6s %-55s %-55s %s\n' "BLOG" "FROM" "TO" "VALET"
	landfall_index=0
	while [ ${landfall_index} -lt ${#landfall_todo_id[@]} ]
	do
		if [ -n "${landfall_todo_link[$landfall_index]}" ]
		then
			valet_note="link ${landfall_todo_link[$landfall_index]}"
		else
			valet_note="already served"
		fi
		printf '  %-6s %-55s %-55s %s\n' \
			"${landfall_todo_id[$landfall_index]}" \
			"${landfall_todo_old[$landfall_index]}" \
			"${landfall_todo_new[$landfall_index]}" \
			"${valet_note}"
		landfall_index=$(( landfall_index + 1 ))
	done
fi

echo
echo "Leaving alone:"
printf '  %d already on .%s\n' "${#landfall_skipped_local[@]}" "${landfall_valet_tld}"
if [ 0 -lt ${#landfall_skipped_shared[@]} ]
then
	printf '  %d sharing the primary domain by path\n' "${#landfall_skipped_shared[@]}"
fi
if [ 0 -lt ${#landfall_skipped_flagged[@]} ]
then
	printf '  %d archived or deleted\n' "${#landfall_skipped_flagged[@]}"
	for landfall_entry in "${landfall_skipped_flagged[@]}"
	do
		printf '    %s\n' "${landfall_entry}"
	done
fi

if [ "y" == "${landfall_dry_run}" ] && [ 0 -eq ${#landfall_todo_id[@]} ]
then
	echo
	echo "Nothing to do."
	exit 0
fi


# ------------------------------------------------------------------- do it

landfall_changed=0
landfall_linked=0
landfall_secured=0

# Issues the certificate for $2 and moves $1's stored URLs to https, so the
# network is not half one scheme and half the other. The certificate Valet
# issues for a name covers its wildcard subdomains too, so securing the bare
# name covers the www host.
landfall_secure_and_https() {
	local host="$1" secure_name="$2" has_cert="n"

	if [ -f "${landfall_valet_certs_dir}/${secure_name}.${landfall_valet_tld}.crt" ]
	then
		has_cert="y"
	fi

	if [ "n" == "${landfall_secure}" ]
	then
		echo "  Skipping valet secure (--no-secure). ${host} stays on http, and a"
		echo "  later run will see it as already local and leave it alone. Run with"
		echo "  --secure-all to come back to it."
		return 0
	elif [ "y" == "${has_cert}" ]
	then
		echo "  Certificate for ${secure_name}.${landfall_valet_tld} already exists"
	elif [ "y" == "${landfall_dry_run}" ]
	then
		echo "  Would run: valet secure ${secure_name}"
	else
		echo "  valet secure ${secure_name}"
		if ( cd "${landfall_path}" && valet secure "${secure_name}" ) > /dev/null
		then
			has_cert="y"
			landfall_secured=$(( landfall_secured + 1 ))
		else
			landfall_warn "landfall: valet secure ${secure_name} failed. ${host} will stay on http."
		fi
	fi

	# Now that the certificate exists, move this hostname's stored URLs to
	# https. Both the plain form and the escaped form serialized data uses.
	if [ "y" == "${has_cert}" ]
	then
		echo "  Converting http://${host} to https://${host}"
		landfall_search_replace "http://${host}" "https://${host}"
		landfall_search_replace "http:\\/\\/${host}" "https:\\/\\/${host}"
	fi
}

# Process the primary first. If blog 1's domain changes, the database and
# wp-config.php have to agree again before any other wp-cli call runs, or the
# whole network stops resolving.
landfall_order=()
landfall_index=0
while [ ${landfall_index} -lt ${#landfall_todo_id[@]} ]
do
	if [ "${landfall_todo_old[$landfall_index]}" == "${landfall_domain_current_site}" ]
	then
		landfall_order=( "${landfall_index}" "${landfall_order[@]}" )
	else
		landfall_order+=( "${landfall_index}" )
	fi
	landfall_index=$(( landfall_index + 1 ))
done

for landfall_index in "${landfall_order[@]}"
do
	blog_id="${landfall_todo_id[$landfall_index]}"
	old_host="${landfall_todo_old[$landfall_index]}"
	new_host="${landfall_todo_new[$landfall_index]}"
	link_name="${landfall_todo_link[$landfall_index]}"
	secure_name="${landfall_todo_secure[$landfall_index]}"

	echo
	echo "Blog ${blog_id}: ${old_host} -> ${new_host}"

	# Match the bare hostname, not /host. exfil matches /host so that both
	# ://host and the escaped \/\/host inside serialized data are caught in one
	# pass, but wp_blogs.domain and wp_site.domain hold a bare hostname with no
	# leading slash, so that pattern never touches them. The result is a blog
	# whose content URLs are all rewritten and which is still unreachable, with
	# no error anywhere. Matching the bare hostname updates wp_blogs.domain
	# along with everything else in a single pass.
	landfall_search_replace "${old_host}" "${new_host}"

	if [ "y" == "${landfall_dry_run}" ]
	then
		if [ "${old_host}" == "${landfall_domain_current_site}" ]
		then
			echo "  Would set DOMAIN_CURRENT_SITE to ${new_host} in wp-config.php"
		fi
	else
		landfall_changed=$(( landfall_changed + 1 ))

		# The primary is special: DOMAIN_CURRENT_SITE in wp-config.php has to
		# move with it, and so does wp_site. `wp config set` edits the file
		# without bootstrapping WordPress, which matters here because the
		# database now holds the new domain and the file still holds the old
		# one.
		if [ "${old_host}" == "${landfall_domain_current_site}" ]
		then
			echo "  Setting DOMAIN_CURRENT_SITE to ${new_host}"
			wp config set DOMAIN_CURRENT_SITE "${new_host}" --type=constant --path="${landfall_path}" > /dev/null 2>&1 \
				|| landfall_fail "landfall: failed to set DOMAIN_CURRENT_SITE in wp-config.php. The database now says ${new_host} and wp-config.php still says ${old_host}. Fix wp-config.php by hand before using this site."

			landfall_config_now="$( landfall_wp config get DOMAIN_CURRENT_SITE --type=constant 2>/dev/null )"
			if [ "${new_host}" != "${landfall_config_now}" ]
			then
				landfall_fail "landfall: DOMAIN_CURRENT_SITE reads '${landfall_config_now}' but should read '${new_host}'. Fix wp-config.php by hand."
			fi

			# wp_site is covered by the bare-hostname replacement above, but
			# verify rather than trust it. Out of sync with wp_blogs, nothing
			# in the network resolves.
			landfall_site_domain="$( landfall_wp db query "SELECT domain FROM ${landfall_table_prefix}site WHERE id = (SELECT site_id FROM ${landfall_table_prefix}blogs WHERE blog_id = ${blog_id})" --skip-column-names 2>/dev/null )"
			if [ "${new_host}" != "${landfall_site_domain}" ]
			then
				echo "  ${landfall_table_prefix}site still reads '${landfall_site_domain}'. Updating it directly."
				landfall_wp db query "UPDATE ${landfall_table_prefix}site SET domain = '${new_host}' WHERE domain = '${old_host}'" > /dev/null
			fi
			landfall_domain_current_site="${new_host}"
		fi

		# Confirm the blog row actually moved. The replacement count is not
		# proof; read the column.
		landfall_blog_domain_now="$( landfall_wp db query "SELECT domain FROM ${landfall_table_prefix}blogs WHERE blog_id = ${blog_id}" --skip-column-names 2>/dev/null )"
		if [ "${new_host}" != "${landfall_blog_domain_now}" ]
		then
			landfall_fail "landfall: ${landfall_table_prefix}blogs.domain for blog ${blog_id} reads '${landfall_blog_domain_now}' but should read '${new_host}'. Nothing further has been changed."
		fi
		echo "  ${landfall_table_prefix}blogs.domain is ${landfall_blog_domain_now}"
	fi

	# A hostname that is not the parked directory name and not a subdomain of
	# it needs a link. Valet writes a symlink into ~/.config/valet/Sites and it
	# persists forever, so this is a no-op on later runs.
	if [ -n "${link_name}" ]
	then
		if [ "y" == "${landfall_dry_run}" ]
		then
			echo "  Would run: valet link ${link_name}"
		else
			echo "  valet link ${link_name}"
			( cd "${landfall_path}" && valet link "${link_name}" ) > /dev/null \
				|| landfall_warn "landfall: valet link ${link_name} failed. ${new_host} will not resolve until it is linked."
			landfall_linked=$(( landfall_linked + 1 ))
		fi
	else
		echo "  Valet already serves ${new_host}, no link needed"
	fi

	landfall_secure_and_https "${new_host}" "${secure_name}"
done


# Second pass: the blogs that were already on the Valet TLD. Skipped unless
# --secure-all, because a blog somebody converted by hand is not landfall's to
# touch on a routine run.
if [ "y" == "${landfall_secure_all}" ] && [ "y" == "${landfall_secure}" ]
then
	for landfall_entry in "${landfall_insecure_local[@]}"
	do
		landfall_host="${landfall_entry#* }"
		echo
		echo "Blog ${landfall_entry%% *}: ${landfall_host} is already local but on http"
		if landfall_resolve_host "${landfall_host}" && [ "${landfall_owner_path}" == "${landfall_path}" ]
		then
			landfall_secure_and_https "${landfall_host}" "${landfall_owner_name}"
		else
			landfall_warn "landfall: nothing local serves ${landfall_host}. Skipping it."
		fi
	done
	landfall_insecure_local=()
fi


# -------------------------------------------------------------------- report

echo
if [ "y" == "${landfall_dry_run}" ]
then
	echo "Dry run complete. ${#landfall_todo_id[@]} blog(s) would be converted."
else
	echo "Done. ${landfall_changed} blog(s) converted, ${landfall_linked} Valet link(s) created, ${landfall_secured} certificate(s) issued."
fi

if [ 0 -lt ${#landfall_insecure_local[@]} ]
then
	echo
	echo "These blogs were already local and are still on http. Left alone on purpose:"
	for landfall_entry in "${landfall_insecure_local[@]}"
	do
		printf '  blog %s\n' "${landfall_entry}"
	done
fi

if [ "n" == "${landfall_dry_run}" ] && [ 0 -lt ${landfall_changed} ]
then
	echo
	echo "Reachable now:"
	for landfall_index in "${landfall_order[@]}"
	do
		printf '  https://%s%s\n' "${landfall_todo_new[$landfall_index]}" "${landfall_todo_path[$landfall_index]}"
	done
fi
