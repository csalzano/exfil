#!/bin/bash
#
#
#		    .-''-.   _____     __   ________ .-./`)   .---.
#		  .'_ _   \  \   _\   /  / |        |\ .-.')  | ,_|
#		 / ( ` )   ' .-./ ). /  '  |   .----'/ `-' \,-./  )
#		. (_ o _)  | \ '_ .') .'   |  _|____  `-'`"`\  '_ '`)
#		|  (_,_)___|(_ (_) _) '    |_( )_   | .---.  > (_)  )
#		'  \   .---.  /    \   \   (_ o._)__| |   | (  .  .-'
#		 \  `-'    /  `-'`-'    \  |(_,_)     |   |  `-'`-'|___
#		  \       /  /  /   \    \ |   |      |   |   |        \
#		   `'-..-'  '--'     '----''---'      '---'   `--------`
#
#		exfil
#
#       extracts WordPress databases and files
#
#		version 3.2.1
#



# Changes the admin email address so your local sites don't email anyone else
development_email="938411+csalzano@users.noreply.github.com"
# Change the email address with sed:
# sed -i '' -e "s|938411+csalzano@users.noreply.github.com|youremail@example.com|g" exfil.sh


echo "exfil updates local WordPress sites with fresh production data. Enter q at any prompt to quit."

# Was a site name was passed as the first argument?
if [ -z "$1" ]
then
	# No. Ask the user to provide a site name.
	echo "Which site would you like to sync?"
	# TODO the available sites are...
	read site_name
else
	site_name=$1
fi

# Process parameters passed to the script.
for ARG in "$@"; do
	case $ARG in
		# Should we delete any local files before we start?
		--no-deletes)
			delete_wp_content="n"
		;;

		# Should we download any files?
		--no-downloads)
			download_wp_content="n"
		;;
		--download-plugins)
			download_wp_content="p"
		;;
		--download-themes)
			download_wp_content="t"
		;;
		--download-themes-plugins)
			download_wp_content="o"
		;;

		# Keep local .sql file after importing? (y/n).
		--no-keep-sql)
			keep_sql_file="n"
		;;
	esac
done

# Colors for red text.
RED='\033[0;31m'
NO_COLOR='\033[0m' # No Color

exfil_fail() {
	printf "${RED}%s${NO_COLOR}\n" "$1" >&2
	exit 1
}

# PHP 8.5 prints a WP-CLI deprecation on stdout. Values read here are written
# back into wp-config.php, so that notice has to stay off stdout.
exfil_wp() {
	php -d display_errors=0 "$(command -v wp)" "$@"
}

exfil_host_is_wpengine() {
	[[ "${SITE[ssh_user_at_host]}" == *"wpengine.net"* ]]
}

# WP Engine serves WordPress at /sites/<install>, not the SSH home directory.
exfil_remote_wp_path() {
	local path="${SITE[production_path]}"
	if exfil_host_is_wpengine; then
		path="/${path}"
	fi
	printf '%s' "${path%/}"
}

exfil_ssh() {
	if [ -n "${SITE[ssh_password]}" ]; then
		sshpass -e ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "$@"
	else
		ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "$@"
	fi
}

exfil_rsync() {
	if [ -n "${SITE[ssh_password]}" ]; then
		sshpass -p "${SITE[ssh_password]}" rsync "$@"
	else
		rsync "$@"
	fi
}

# WP Engine's database user rejects mysqldump with the password stored in the
# site config. wp db export reads the live wp-config.php over the SSH key.
exfil_export_with_wpcli() {
	local wp_path remote_sql
	wp_path=$(exfil_remote_wp_path)
	# A later rsync connection on WP Engine cannot see files written to /tmp.
	remote_sql="${SITE[production_path]%/}/exfil-${SITE[production_mysql_database]}-$$.sql"
	echo "Exporting database with wp-cli over SSH..."
	if ! exfil_retry_command exfil_ssh "wp db export \"/${remote_sql}\" --path=\"${wp_path}\" --skip-plugins"
	then
		exfil_fail "wp db export failed on ${SITE[ssh_user_at_host]}."
	fi
	echo "wp-cli export success"
	echo "Downloading .sql file..."
	if ! exfil_retry_command exfil_rsync -avz --partial -e "ssh -p ${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}:${remote_sql}" "${SITE[local_path]}"
	then
		exfil_ssh "rm -f \"/${remote_sql}\""
		exfil_fail "Failed to download the exported SQL file from ${SITE[ssh_user_at_host]}."
	fi
	mv "${SITE[local_path]}$(basename "${remote_sql}")" "${SITE[local_path]}${FILE}"
	exfil_ssh "rm -f \"/${remote_sql}\""
}

exfil_retry_attempts="${EXFIL_RETRY_ATTEMPTS:-3}"
exfil_retry_delay="${EXFIL_RETRY_DELAY:-5}"

exfil_retry_command() {
	local attempt=1 status
	while true
	do
		"$@"
		status=$?
		if [ "$status" -eq 0 ]
		then
			return 0
		fi
		if [ "$attempt" -ge "$exfil_retry_attempts" ]
		then
			return "$status"
		fi
		echo "Command failed with exit ${status}. Retrying in ${exfil_retry_delay}s (${attempt}/${exfil_retry_attempts})..." >&2
		sleep "$exfil_retry_delay"
		attempt=$(( attempt + 1 ))
	done
}

# Do we have a .conf file for the name provided? Check the current directory and
# one level above.
if [ ! -f "${site_name}.conf" ]
then
	if [ ! -f "../${site_name}.conf" ]
	then
		printf "${RED}$site_name.conf not found, please check the spelling.${NO_COLOR} Use the instructions at in README.md to construct a conf file."
		exit
	else
		source "../${site_name}.conf"
	fi
else
	source "${site_name}.conf"
fi
echo "Loaded ${site_name}.conf"

# Remember the current DISABLE_WP_CRON value so we can restore it later.
LOCAL_DISABLE_WP_CRON_WAS_SET=false
if wp config has DISABLE_WP_CRON --type=constant --path="${SITE[local_path]}" >/dev/null 2>&1
then
	LOCAL_DISABLE_WP_CRON_WAS_SET=true
	LOCAL_DISABLE_WP_CRON_VALUE=$(exfil_wp config get DISABLE_WP_CRON --type=constant --path="${SITE[local_path]}" 2>/dev/null | tail -n 1 | tr -d '[:space:]')
fi

# Disable WP Cron locally before we DROP all database tables.
wp config set DISABLE_WP_CRON true --raw --path="${SITE[local_path]}"

# Shared file treatment options for delete and download prompts.
# n = No
# t = Themes
# p = Plugins
# o = Themes & Plugins
# u = Uploads
# ugf = Gravity Forms uploads
# a = Themes, Plugins, Must-Use Plugins, and Uploads
# b = Themes, Plugins, and Uploads
# c = All of wp-content
file_treatment_options="n = No\nt = Themes\np = Plugins\no = Themes & Plugins\nu = Uploads\nugf = Gravity Forms uploads\na = Themes, Plugins, Must-Use Plugins, and Uploads\nb = Themes, Plugins, and Uploads\nc = All of wp-content"

if [ -z "$delete_wp_content" ]
then
	# Should we delete any local files before we start?
	printf "Would you like to ${RED}delete${NO_COLOR} any local files before we start?\n${file_treatment_options}\n"
	read delete_wp_content

	# check if the user wants to quit
	if [ "q" == "$delete_wp_content" ]
	then
		exit
	fi
fi

# Delete local files
case $delete_wp_content in
	t)
		rm -rf "${SITE[local_path]}wp-content/themes/*"
	;;

	p) # Plugins
		rm -rf "${SITE[local_path]}wp-content/plugins/*"
	;;

	o) # Themes & Plugins
		rm -rf "${SITE[local_path]}wp-content/themes/*"
		rm -rf "${SITE[local_path]}wp-content/plugins/*"
	;;

	u) # Uploads
		rm -rf "${SITE[local_path]}wp-content/uploads/*"
	;;

	ugf) # Gravity Forms uploads
		rm -rf "${SITE[local_path]}wp-content/uploads/gravity_forms/*"
	;;

	a) # Themes, Plugins, Must-Use Plugins, and Uploads
		rm -rf "${SITE[local_path]}wp-content/themes/*"
		rm -rf "${SITE[local_path]}wp-content/plugins/*"
		rm -rf "${SITE[local_path]}wp-content/mu-plugins/*"
		rm -rf "${SITE[local_path]}wp-content/uploads/*"
	;;

	b) # Themes, Plugins, and Uploads
		rm -rf "${SITE[local_path]}wp-content/themes/*"
		rm -rf "${SITE[local_path]}wp-content/plugins/*"
		rm -rf "${SITE[local_path]}wp-content/uploads/*"
	;;

	c) # All of wp-content
		rm -rf "${SITE[local_path]}wp-content/"*
	;;
esac


if [ -z "$download_wp_content" ]
then
	# Would you like to download any files?
	printf "Would you like to download any files?\n${file_treatment_options}\n"
	read download_wp_content

	# check if the user wants to quit
	if [ "q" == "$download_wp_content" ]
	then
		exit
	fi
fi

if [ -z "$keep_sql_file" ]
then
	# Keep local .sql file after importing? (y/n)
	echo "Keep local .sql file after importing? (y/n)"
	read keep_sql_file

	# check if the user wants to quit
	if [ "q" == "$keep_sql_file" ]
	then
		exit
	fi
fi

# CREATE & DOWNLOAD BACKUP

# create the database backup on the server
FILE="${SITE[local_mysql_database]}.sql"
REMOTE_WPCLI_EXPORT="/tmp/exfil-${SITE[production_mysql_database]}-$$.sql"
if [ -z "${SITE[ssh_remote_key_file]}" ] && [ -n "${SITE[ssh_password]}" ]; # Remote key file is empty and password is not empty.
then
	echo "Using sshpass...";
	if exfil_host_is_wpengine; then
		exfil_export_with_wpcli
	else
	echo "Exporting database..."

	# -o delivers option StrictHostKeyChecking=no to avoid a yes/no question and blindly trust the host's ssh key
	# -q suppresses the server welcome message
	# -p specifies the port number
		exfil_retry_command sshpass -e ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" << EOF
		"\$(command -v mariadb-dump || command -v mysqldump)" --user="${SITE[production_mysql_user]}" --password="${SITE[production_mysql_password]}" "${SITE[production_mysql_database]}" > "${SITE[production_root_path]}${FILE}" --no-tablespaces
EOF
	# $? is the exit status of the most recently-executed command; by convention
	# 0 means success and anything else indicates failure.
	if [ "$?" -ne 0 ]; then
		echo "Database dump failed, exporting via wp-cli..."

		if ! exfil_retry_command sshpass -e ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "
			cd \"${SITE[production_path]}\";
			wp db export \"${REMOTE_WPCLI_EXPORT}\" --skip-plugins
		"
		then
			exfil_fail "wp db export failed on ${SITE[ssh_user_at_host]}."
		fi
		echo "wp-cli export success"
		if ! exfil_retry_command sshpass -p "${SITE[ssh_password]}" rsync -avz --partial -e "ssh -p ${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}:${REMOTE_WPCLI_EXPORT}" "${SITE[local_path]}"
		then
			exfil_fail "Failed to download the exported SQL file from ${SITE[ssh_user_at_host]}."
		fi
		# rename it from mysql.sql to the file name we will use later
		mv "${SITE[local_path]}$(basename "${REMOTE_WPCLI_EXPORT}")" "${SITE[local_path]}${FILE}"
		# clean up server-side fallback export file
		sshpass -e ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "rm -f \"${REMOTE_WPCLI_EXPORT}\""
	else
		echo "Database dump success"

		# download the .sql payload
		echo "Downloading .sql file..."
		if ! exfil_retry_command sshpass -p "${SITE[ssh_password]}" rsync -avz --partial -e "ssh -p ${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}:${SITE[production_root_path]}${FILE}" "${SITE[local_path]}"
		then
			exfil_fail "Failed to download ${FILE} from ${SITE[ssh_user_at_host]}."
		fi

		# delete the .sql payload from the server
		echo "Deleting .sql file from server..."
		sshpass -e ssh -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "rm -f ${SITE[production_root_path]}${FILE}"
	fi
	fi

	# maybe download files
	case $download_wp_content in
		t)
			# rsync params
			# -a archive mode; equals -rlptgoD (no -H,-A,-X)
			# -z compress file data during the transfer
			# -v increase verbosity
			echo "Downloading the wp-content/themes folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
		;;
		
		p) # Plugins
			echo "Downloading the wp-content/plugins folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
		;;

		o) # Themes & Plugins
			echo "Downloading the wp-content/themes folder..."
			if ! exfil_retry_command sshpass -p "${SITE[ssh_password]}" rsync -azv --partial -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
			then
				exfil_fail "Failed to download wp-content/themes from ${SITE[ssh_user_at_host]}."
			fi
			echo "Downloading the wp-content/plugins folder..."
			if ! exfil_retry_command sshpass -p "${SITE[ssh_password]}" rsync -azv --partial -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
			then
				exfil_fail "Failed to download wp-content/plugins from ${SITE[ssh_user_at_host]}."
			fi
		;;

		u) # Uploads
			echo "Downloading the wp-content/uploads folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads" "${SITE[local_path]}wp-content"
		;;

		ugf) # Gravity Forms uploads
			echo "Downloading the wp-content/uploads/gravity_forms folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads/gravity_forms" "${SITE[local_path]}wp-content/uploads"
		;;

		a) # Themes, Plugins, Must-Use Plugins, and Uploads
			echo "Downloading the wp-content/themes folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/plugins folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/mu-plugins folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/mu-plugins" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/uploads folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads" "${SITE[local_path]}wp-content"
		;;

		b) # Themes, Plugins, and Uploads
			echo "Downloading the wp-content/themes folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/plugins folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/uploads folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads" "${SITE[local_path]}wp-content"
		;;

		c) # All of wp-content
			echo "Downloading the wp-content folder..."
			sshpass -p "${SITE[ssh_password]}" rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content" "${SITE[local_path]}"
		;;
	esac

	# Store $table_prefix for later
	echo "Downloading \$table_prefix..."
	TABLE_PREFIX=$(sshpass -e ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "
		cd "${SITE[production_path]}";
		wp db prefix --skip-plugins
	")
	echo "\$table_prefix = '${TABLE_PREFIX}'"

else
	# can't automate this unless we track the password on the key
	# ssh-add /Users/{user-name}/{...}/"${SITE[ssh_remote_key_file]}"

	if exfil_host_is_wpengine; then
		exfil_export_with_wpcli
	else
	echo "Exporting database..."

	exfil_retry_command ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" << EEOF
		"\$(command -v mariadb-dump || command -v mysqldump)" --user="${SITE[production_mysql_user]}" --password="${SITE[production_mysql_password]}" "${SITE[production_mysql_database]}" > "${SITE[production_root_path]}${FILE}" --no-tablespaces
EEOF
	# $? is the exit status of the most recently-executed command; by convention
	# 0 means success and anything else indicates failure.
	if [ "$?" -ne 0 ]; then
		echo "Database dump failed, exporting via wp-cli..."

		if ! exfil_retry_command ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "
			cd \"${SITE[production_path]}\";
			wp db export \"${REMOTE_WPCLI_EXPORT}\" --skip-plugins
		"
		then
			exfil_fail "wp db export failed on ${SITE[ssh_user_at_host]}."
		fi
		echo "wp-cli export success"
		if ! exfil_retry_command rsync -avz --partial -e "ssh -p ${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}:${REMOTE_WPCLI_EXPORT}" "${SITE[local_path]}"
		then
			exfil_fail "Failed to download the exported SQL file from ${SITE[ssh_user_at_host]}."
		fi
		# rename it from mysql.sql to the file name we will use later
		mv "${SITE[local_path]}$(basename "${REMOTE_WPCLI_EXPORT}")" "${SITE[local_path]}${FILE}"
		# clean up server-side fallback export file
		ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "rm -f \"${REMOTE_WPCLI_EXPORT}\""
	else
		echo "Database dump success"

		# download the .sql payload
		echo "Downloading .sql file..."
		if ! exfil_retry_command rsync -avz --partial -e "ssh -p ${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}:${SITE[production_root_path]}${FILE}" "${SITE[local_path]}"
		then
			exfil_fail "Failed to download ${FILE} from ${SITE[ssh_user_at_host]}."
		fi

		# delete the .sql payload from the server
		echo "Deleting .sql file from server..."
		ssh -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "rm -f ${SITE[production_root_path]}${FILE}"
	fi
	fi

	# maybe download files
	case $download_wp_content in
		t)
			echo "Downloading the wp-content/themes folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
		;;

		p) # Plugins
			echo "Downloading the wp-content/plugins folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
		;;

		o) # Themes & Plugins
			echo "Downloading the wp-content/themes folder..."
			if ! exfil_retry_command rsync -azv --partial -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
			then
				exfil_fail "Failed to download wp-content/themes from ${SITE[ssh_user_at_host]}."
			fi
			echo "Downloading the wp-content/plugins folder..."
			if ! exfil_retry_command rsync -azv --partial -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
			then
				exfil_fail "Failed to download wp-content/plugins from ${SITE[ssh_user_at_host]}."
			fi
		;;

		u) # Uploads
			echo "Downloading the wp-content/uploads folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads" "${SITE[local_path]}wp-content"
		;;

		ugf) # Gravity Forms uploads
			echo "Downloading the wp-content/uploads/gravity_forms folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads/gravity_forms" "${SITE[local_path]}wp-content/uploads"
		;;

		a) # Themes, Plugins, Must-Use Plugins, and Uploads
			echo "Downloading the wp-content/themes folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/plugins folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/mu-plugins folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/mu-plugins" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/uploads folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads" "${SITE[local_path]}wp-content"
		;;

		b) # Themes, Plugins, and Uploads
			echo "Downloading the wp-content/themes folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/themes" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/plugins folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/plugins" "${SITE[local_path]}wp-content"
			echo "Downloading the wp-content/uploads folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content/uploads" "${SITE[local_path]}wp-content"
		;;

		c) # All of wp-content
			echo "Downloading the wp-content folder..."
			rsync -azv -e 'ssh -p '"${SITE[ssh_port]}" "${SITE[ssh_user_at_host]}":"${SITE[production_path]}wp-content" "${SITE[local_path]}"
		;;
	esac

	# Store $table_prefix for later
	echo "Downloading \$table_prefix..."
	TABLE_PREFIX=$(ssh -q -o StrictHostKeyChecking=no "${SITE[ssh_user_at_host]}" -p "${SITE[ssh_port]}" "
		cd "${SITE[production_path]}";
		wp db prefix --skip-plugins
	")
	echo "\$table_prefix = '${TABLE_PREFIX}'"
fi

# if local file does not exist, do not continue
if [ ! -f "${SITE[local_path]}${FILE}" ]; then
	exfil_fail "Local .sql file not found, aborting."
fi



# ALTER FILE AND EXECUTE

# Remember the current directory.
dir=$(pwd)
# Move to the site folder
cd "${SITE[local_path]}"

# Stash the local $table_prefix before we wipe the database
TABLE_PREFIX_LOCAL=$(exfil_wp db prefix 2>/dev/null | tail -n 1 | tr -d '[:space:]')

# Views, triggers, and routines name the production database user as their
# DEFINER, and that user does not exist locally. Use whoever runs the import.
# Matches only the lines where a dump defines these, so content is never changed.
echo "Replacing DEFINER users..."
if ! LC_ALL=C sed -i '' -E '/^(\/\*M?!|CREATE )/s/DEFINER=`([^`]|``)*`@`([^`]|``)*`/DEFINER=CURRENT_USER/' "${SITE[local_path]}${FILE}"
then
	exfil_fail "Failed to replace DEFINER users in ${SITE[local_path]}${FILE}."
fi

# Start the MySQL monitor
# Drop all tables in the local database
# Run the file we've downloaded and modified
# An empty database is a no-op: PREPARE cannot run an empty statement.
mysql --host=localhost --user="${SITE[local_mysql_user]}" --password="${SITE[local_mysql_password]}" -f --database="${SITE[local_mysql_database]}" <<EOFMYSQL
SET SESSION group_concat_max_len = 1000000;
SET FOREIGN_KEY_CHECKS = 0;
SET @tables = NULL;
SELECT GROUP_CONCAT('\`', table_schema, '\`.', table_name) INTO @tables FROM information_schema.tables WHERE table_schema = '${SITE[local_mysql_database]}' AND table_type = 'BASE TABLE';
SET @drop_sql = IFNULL(CONCAT('DROP TABLE IF EXISTS ', @tables), 'DO 0');
PREPARE stmt1 FROM @drop_sql;
EXECUTE stmt1;
DEALLOCATE PREPARE stmt1;
SET FOREIGN_KEY_CHECKS = 1;
SET autocommit=0;
source ${SITE[local_path]}$FILE;
COMMIT;
EOFMYSQL

# wp-cli, the WordPress Command Line Interface

# Make sure the $table_prefix variable in wp-config.php is accurate
if [ -n "${TABLE_PREFIX}" ] && [ "${TABLE_PREFIX}" != "${TABLE_PREFIX_LOCAL}" ]
then
	echo "Changing \$table_prefix from '${TABLE_PREFIX_LOCAL}' to '${TABLE_PREFIX}'"
	# Looks like $table_prefix = 'hif_';
	sed -i '' "s/\$table_prefix = '${TABLE_PREFIX_LOCAL}'/\$table_prefix = '${TABLE_PREFIX}'/" wp-config.php
	sed -i '' "s/\$table_prefix = \"${TABLE_PREFIX_LOCAL}\"/\$table_prefix = \"${TABLE_PREFIX}\"/" wp-config.php
fi

# Replace a string in every prefixed table.
wp_search_replace() {
	wp search-replace "$1" "$2" \
		--all-tables-with-prefix \
		--report-changed-only \
		--skip-packages
}

# Match "/host". Covers both "://host" and the JSON form "\/\/host" used by
# Gravity Forms.
prod_host="/${SITE[production_domain]#://}"
local_host="/${SITE[local_domain]#://}"
echo "Replacing ${prod_host} with ${local_host}..."
wp_search_replace "${prod_host}" "${local_host}"

# Also replace www versions of the domains if production_domain is not already www.
# [[ $a == z* ]] is true if $a starts with a "z" (wildcard matching).
if [[ "${SITE[production_domain]}" != ://www* ]]
then
	echo "Replacing /www.${prod_host#/} with /www.${local_host#/}..."
	wp_search_replace "/www.${prod_host#/}" "/www.${local_host#/}"
fi

# and file paths
echo "Replacing ${SITE[production_path]} with ${SITE[local_path]}..."
wp_search_replace "${SITE[production_path]}" "${SITE[local_path]}"

# Delete the local .sql files
if [ "n" == "$keep_sql_file" ]
then
	rm -f "${SITE[local_path]}${FILE}"
fi

# Are we loading plugins?
if [ "o" == "$download_wp_content" ] || [ "p" == "$download_wp_content" ] || [ "a" == "$download_wp_content" ] || [ "b" == "$download_wp_content" ]
then
	# install all active plugins based on the `active_plugins` option value
	# that was just written to the database
	exfil_wp option get active_plugins --format=json | php -r "foreach( json_decode( fgets(STDIN) ) as \$value ) { \$p=explode('/',\$value);fwrite(STDOUT, (is_array( \$p ) ? \$p[0] : \$p).PHP_EOL); }" | xargs -n1 bash -c '
	VERSION=$(php -d display_errors=0 "$(command -v wp)" plugin get $0 --field=version --quiet 2>/dev/null | tail -n 1 | tr -d "[:space:]")
	if [ ${#VERSION} -gt 0 ]
	then
		echo "Plugin ${0} is already installed (${VERSION})."
	else
		echo "Trying to install ${0}"
		wp plugin install $0
	fi'
fi

# Is the Gravity Forms plugin active?
wp plugin is-active gravityforms
if [ 0 == "$?" ]
then
	# Yes

	# Is the Gravity Forms wp-cli add-on installed?
	wp plugin is-installed gravityformscli
	if [ 1 == "$?" ]
	then
		# No
		wp plugin install gravityformscli --activate
	else
		wp plugin activate gravityformscli
	fi

	# Is the Power Boost for Gravity Forms plugin installed?
	wp plugin is-installed power-boost-for-gravity-forms
	if [ 1 == "$?" ]
	then
		# No
		wp plugin install power-boost-for-gravity-forms --activate
	else
		wp plugin activate power-boost-for-gravity-forms
	fi

	#TODO disable all gravity forms notifications & feeds

	# Is the Gravity Forms Cloudflare Turnstile add-on active?
	wp plugin is-active gravityformsturnstile
	if [ 0 == "$?" ]
	then
		# Yes.
		# Replace the key and secret with always-pass dummy values.
		# https://developers.cloudflare.com/turnstile/troubleshooting/testing/
		wp option get gravityformsaddon_gravityformsturnstile_settings --format=json | php -r "
\$option = json_decode( fgets(STDIN) );
\$option->site_key = \"1x00000000000000000000AA\";
\$option->site_secret = \"1x0000000000000000000000000000000AA\";
print json_encode(\$option);
" | wp option set gravityformsaddon_gravityformsturnstile_settings --format=json
	fi
fi

# Is the SiteGround Optimizer plugin active?
wp plugin is-active sg-cachepress
if [ 0 == "$?" ]
then
	# Yes. Deactivate it, we do not want to run it locally
	wp plugin deactivate sg-cachepress
fi

# Install and activate Minn Admin https://github.com/austinginder/minn-admin
wp plugin is-installed minn-admin
if [ 1 == "$?" ]
then
	# No.
	wp plugin install https://github.com/austinginder/minn-admin/archive/refs/heads/main.zip
	# GitHub zips extract as {repo}-{branch}. Newer WP-CLI already strips that suffix.
	if [ -d wp-content/plugins/minn-admin-main ]
	then
		rm -rf wp-content/plugins/minn-admin
		mv wp-content/plugins/minn-admin-main wp-content/plugins/minn-admin
	fi
fi
wp plugin activate minn-admin

# Is the Use MailHog plugin active?
wp plugin is-installed use-mailhog
if [ 1 == "$?" ]
then
	# No.
	wp plugin install https://github.com/csalzano/use-mailhog/archive/refs/heads/main.zip
	# GitHub zips extract as {repo}-{branch}. Newer WP-CLI already strips that suffix.
	if [ -d wp-content/plugins/use-mailhog-main ]
	then
		rm -rf wp-content/plugins/use-mailhog
		mv wp-content/plugins/use-mailhog-main wp-content/plugins/use-mailhog
	fi
fi
wp plugin activate use-mailhog

# Does the site folder have a favicon.ico file?
if [ ! -f "${SITE[local_path]}favicon.ico" ]
then
	# No.
	# Create a colored circle SVG image.
	node "${dir}"/client-color-coder.js "$(basename "${SITE[local_path]}")" > "${SITE[local_path]}favicon.svg"
	# Convert the .svg to an .ico.
	magick convert -density 300 -define icon:auto-resize=256,128,96,64,48,32,16 -background none "${SITE[local_path]}favicon.svg" "${SITE[local_path]}favicon.ico"
	# Delete the .svg
	rm "${SITE[local_path]}favicon.svg"
fi

# Does the site config have a script_after we need to run?
if [ -v SITE[script_after] ]
then
	echo "Running script_after: ${SITE[script_after]}"
	eval ${SITE[script_after]}
fi

# Change admin email to me
# Do not load plugins or themes to avoid debug message output
# Waited to do this until after the stop-emails plugin is active
wp option update admin_email "${development_email}" --skip-plugins --skip-themes
wp option update new_admin_email "${development_email}" --skip-plugins --skip-themes

# Restore the previous WP Cron setting locally.
if [ "true" = "${LOCAL_DISABLE_WP_CRON_WAS_SET}" ]
then
	# Only write a real boolean back. A PHP notice captured from wp-cli was
	# previously stored here and written into wp-config.php.
	case "${LOCAL_DISABLE_WP_CRON_VALUE}" in
		1|true)
			wp config set DISABLE_WP_CRON true --raw --path="${SITE[local_path]}"
		;;
		0|false|'')
			wp config set DISABLE_WP_CRON false --raw --path="${SITE[local_path]}"
		;;
		*)
			echo "Leaving DISABLE_WP_CRON true. The saved value was not a boolean, so it was not written back to wp-config.php."
		;;
	esac
else
	wp config delete DISABLE_WP_CRON --type=constant --path="${SITE[local_path]}"
fi