#!/usr/bin/env bash

# Resolve directory
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
# shellcheck source=src/logger.sh
source "$DIR/src/logger.sh"
CONFIG_FILE=""

# Ensure tools are found by adding standard paths (including Windows/MSYS2)
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/c/msys64/mingw64/bin:/mnt/c/msys64/mingw64/bin:$PATH"
# Picks the HTTP client (curl, GNU Wget or PowerShell) from that PATH
# shellcheck source=src/network.sh
source "$DIR/src/network.sh"

# Help does not need the lock or a config file
for arg in "$@"; do
	if [[ "$arg" == "-h" || "$arg" == "--help" ]]; then
		exec "$DIR/src/main.sh" --help
	fi
done

# A non-flag argument is the config file, as documented in --help. Relative
# paths resolve against the caller's directory, absolute ones are taken as is.
for arg in "$@"; do
	[[ "$arg" == -* ]] && continue
	if [[ -f "$arg" ]]; then
		CONFIG_FILE="$arg"
	elif [[ -f "$PWD/$arg" ]]; then
		CONFIG_FILE="$PWD/$arg"
	else
		echo "Error: Configuration file '$arg' not found!" >&2
		exit 1
	fi
done

[[ -z "$CONFIG_FILE" ]] && CONFIG_FILE="$DIR/cloudflare-dns.yaml"

# --- LOCK MECHANISM ---
# One lock per config file, so several configs (different zones, different
# schedules) can run concurrently while a single config still cannot overlap
# with itself.
# The key is the absolute path: "cfg.yaml" in two directories is two files,
# and a relative path is the same file as its absolute form.
LOCK_PATH="$CONFIG_FILE"
if LOCK_DIR=$(cd -P "$(dirname "$CONFIG_FILE")" 2>/dev/null && pwd -P); then
	LOCK_PATH="$LOCK_DIR/$(basename "$CONFIG_FILE")"
fi
LOCK_KEY=$(printf '%s' "$LOCK_PATH" | cksum | cut -d' ' -f1)
LOCKFILE="/tmp/cloudflare-dns-updater-$LOCK_KEY.lock"
# Fallback if /tmp is not available
if [[ ! -d "/tmp" ]]; then
	LOCKFILE="$DIR/cloudflare-dns-updater-$LOCK_KEY.lock"
fi

if command -v flock >/dev/null 2>&1; then
	# Atomic lock: held for the lifetime of this process, released by the
	# kernel on exit (no stale-lock or check-then-write races). Open in
	# append mode so a losing instance never truncates the holder's PID.
	exec 200>>"$LOCKFILE"
	if ! flock -n 200; then
		echo "Script is already running (lock: $LOCKFILE). Exiting."
		exit 1
	fi
	printf '%s\n' $$ >"$LOCKFILE" # informational: PID of the lock holder
else
	# Portable fallback: PID file with staleness check
	if [[ -f "$LOCKFILE" ]]; then
		PID=$(cat "$LOCKFILE")
		if ps -p "$PID" >/dev/null 2>&1; then
			echo "Script is already running (PID: $PID). Exiting."
			exit 1
		else
			echo "Found stale lock file (PID: $PID). Overwriting."
		fi
	fi

	echo $$ >"$LOCKFILE"
	trap 'rm -f "$LOCKFILE"' EXIT
fi
# ----------------------

# Parse Arguments
export SILENT="false"
export DEBUG="false"
export FORCE="false"
for arg in "$@"; do
	case $arg in
	-s | --silent)
		export SILENT="true"
		;;
	-d | --debug)
		export DEBUG="true"
		;;
	-f | --force)
		export FORCE="true"
		;;
	*)
		# Non-flag arguments are the config file, already resolved above
		;;
	esac
done

# Check Dependencies: refuse here, naming what is missing, rather than
# failing on the first request
if [[ -z "$HTTP_CLIENT" ]]; then
	http_client_problem >&2
	exit 1
fi

if ! command -v jq &>/dev/null && ! command -v jq.exe &>/dev/null; then
	if ! is_silent; then
		echo "Warning: 'jq' not found. Using slower/limited sed-based parser." >&2
	fi
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
	# Try alternate or example
	if [[ -f "$DIR/config.example.yaml" ]]; then
		echo "Configuration file cloudflare-dns.yaml not found."
		echo "Please copy config.example.yaml to cloudflare-dns.yaml and configure it."
		exit 1
	fi
	echo "Configuration file not found!"
	exit 1
fi

# The config contains the API token: warn if group/others can read it
# (octal mask 0044 = the group and other read bits)
if ! is_silent; then
	CONFIG_PERMS=$(stat -c '%a' "$CONFIG_FILE" 2>/dev/null || stat -f '%Lp' "$CONFIG_FILE" 2>/dev/null)
	if [[ "$CONFIG_PERMS" =~ ^[0-7]+$ ]] && ((8#$CONFIG_PERMS & 8#0044)); then
		echo "Warning: $CONFIG_FILE is readable by other users (mode $CONFIG_PERMS)." >&2
		echo "It contains your API token; consider: chmod 600 $CONFIG_FILE" >&2
	fi
fi

"$DIR/src/main.sh" "$CONFIG_FILE"
