#!/bin/sh

# Smoke test: runs the program for real, as a user would, and checks what it
# does. The unit tests load the functions one by one; this runs the finished
# thing, which is the only way to notice a binary that does not start.
#
# Usage: tools/smoke-test.sh [--online] [--without "NAMES"] PROGRAM
#   PROGRAM   a standalone binary, or cloudflare-dns-updater.sh
#   --online  also make real requests: look up the public IP and send
#             Cloudflare a made-up token, which it must refuse
#   --without the program does not find these commands: "jq jq.exe" tries
#             the parser it falls back to, "curl curl.exe" the next client
#
# POSIX sh, so that it also runs where there is no bash (Alpine, for one):
# that is where the bash inside a binary has to prove itself.

set -u

online=false
without=""
while [ "$#" -gt 1 ]; do
	case "$1" in
	--online) online=true ;;
	--without)
		without=$2
		shift
		;;
	*) break ;;
	esac
	shift
done
if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
	echo "Usage: $0 [--online] [--without \"NAMES\"] PROGRAM" >&2
	exit 2
fi

root=$(cd "$(dirname "$0")/.." && pwd)
program=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
version=$(tr -d '[:space:]' <"$root/VERSION")
work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT
failures=0

# Bash reads the file named in BASH_ENV before a script, so these work inside
# the program, whatever its PATH is and however it starts. The first one hides
# commands from it, the second one also stands in for curl.
cat >"$work/hide.bash" <<'HIDE'
command() {
	if [[ "$1" == "-v" && " $SMOKE_WITHOUT " == *" $2 "* ]]; then
		declare -F "$2" >/dev/null || return 1
	fi
	builtin command "$@"
}
HIDE
cp "$work/hide.bash" "$work/fake-curl.bash"
cat >>"$work/fake-curl.bash" <<'FAKE'
curl() {
	local url body="" config
	while (($#)); do
		[[ "$1" == "-d" ]] && body="$2"
		shift
	done
	config=$(cat)
	url="${config#url = \"}"
	url="${url%%\"*}"
	case "$url" in
	https://*/dns_records/batch)
		[[ "$config" == *"Bearer smoke-token"* ]] || return 1
		printf '%s\n' "$body" >>"$SMOKE_WORK/batch"
		printf '{"success":%s,"errors":[],"result":{}}\n' "$SMOKE_ACCEPT"
		;;
	https://*/dns_records\?*)
		[[ "$config" == *"Bearer smoke-token"* ]] || return 1
		printf '{"result":['
		printf '{"id":"id-1","name":"one.example.com","type":"A","content":"192.0.2.1","proxied":true},'
		printf '{"id":"id-2","name":"two.example.com","type":"A","content":"192.0.2.1","proxied":false}'
		printf '],"result_info":{"page":1,"total_pages":1},"success":true,"errors":[]}\n'
		;;
	*) printf '%s\n' "$SMOKE_IP" ;;
	esac
}
FAKE

# write_config FILE TOKEN
write_config() {
	cat >"$1" <<CONFIG
cloudflare:
  zone_id: "0123456789abcdef0123456789abcdef"
  api_token: "$2"
options:
  proxied: true
  ttl: auto
domains:
  - name: "one.example.com"
    ipv6: false
  - name: "two.example.com"
    ipv6: false
    proxied: false
CONFIG
}

# run ARGS...: runs the program from the work directory. Leaves its output in
# $work/out and its exit status in $status.
run() {
	rm -f "$work/batch"
	status=0
	(
		cd "$work" || exit 2
		BASH_ENV=${BASH_ENV:-$work/hide.bash} SMOKE_WITHOUT=$without
		export BASH_ENV SMOKE_WITHOUT
		"$program" "$@"
	) >"$work/out" 2>&1 || status=$?
}

# run_fake IP ACCEPT ARGS...: the same, with the fake curl answering
run_fake() {
	fake_ip=$1
	fake_accept=$2
	shift 2
	BASH_ENV="$work/fake-curl.bash" SMOKE_WORK="$work" SMOKE_IP="$fake_ip" SMOKE_ACCEPT="$fake_accept"
	export BASH_ENV SMOKE_WORK SMOKE_IP SMOKE_ACCEPT
	run "$@"
	unset BASH_ENV SMOKE_WORK SMOKE_IP SMOKE_ACCEPT
}

# check NAME CONDITION...: reports one result, with the output if it failed
check() {
	name=$1
	shift
	if "$@"; then
		echo "ok   - $name"
	else
		echo "FAIL - $name (exit status $status)"
		sed 's/^/       | /' "$work/out"
		[ ! -f "$work/batch" ] || sed 's/^/       batch: /' "$work/batch"
		failures=$((failures + 1))
	fi
}
exited() { [ "$status" -eq "$1" ]; }
said() { grep -Fq -- "$1" "$work/out"; }
not_said() { ! said "$1"; }
sent() { [ -f "$work/batch" ] && grep -Fq -- "$1" "$work/batch"; }
sent_nothing() { [ ! -f "$work/batch" ]; }
# GNU Wget drops the body of a 401, so there the program says it instead
refused() { said '"success":false' || said "refused the credentials (HTTP 401)"; }
no_leftovers() {
	for left in /tmp/cf-updater-*; do
		[ ! -d "$left" ] || return 1
	done
}

echo "Smoke test of $program on $(uname -sm)${without:+, without $without}"
write_config "$work/smoke.yaml" smoke-token

run --help
check "--help exits 0" exited 0
check "--help shows version $version" said "v$version"

run_fake 192.0.2.1 true smoke.yaml
check "records up to date: exits 0" exited 0
check "records up to date: says so" said "No changes needed"
check "records up to date: sends no update" sent_nothing
check "no other program's help is printed" not_said "Manipulates network routing tables"
check "both records were read" said "Parsed 2 records"
case " $without " in
*" jq "*) check "without jq: falls back to sed" said "jq not found" ;;
*) check "a JSON parser was found" not_said "jq not found" ;;
esac

run_fake 192.0.2.99 true smoke.yaml
check "IP changed: exits 0" exited 0
check "IP changed: reports 2 updates" said "Successfully updated 2 records"
check "IP changed: sends the first record" sent \
	'{"id":"id-1","type":"A","name":"one.example.com","content":"192.0.2.99","ttl":1,"proxied":true}'
check "IP changed: sends the second record" sent \
	'{"id":"id-2","type":"A","name":"two.example.com","content":"192.0.2.99","ttl":1,"proxied":false}'

run_fake 192.0.2.1 true --force smoke.yaml
check "--force: sends the records anyway" sent '"id":"id-1"'

run_fake 192.0.2.99 false smoke.yaml
check "update rejected: exits 1" exited 1
check "update rejected: says so" said "Batch update failed"

run_fake 192.0.2.1 true missing.yaml
check "missing config: exits 1" exited 1
check "missing config: names it" said "missing.yaml"

mkdir "$work/a folder"
cp "$work/smoke.yaml" "$work/a folder/my config.yaml"
run_fake 192.0.2.1 true "a folder/my config.yaml"
check "spaces in the config path: exits 0" exited 0

check "no temporary folder left behind" no_leftovers

if [ "$online" = true ]; then
	write_config "$work/online.yaml" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
	# Up to three times, so that a service that is down for a moment does not
	# look like a program that does not work
	for attempt in 1 2 3; do
		run --debug online.yaml
		if { said "Detected IPv4:" && refused; } || [ "$attempt" = 3 ]; then
			break
		fi
		sleep 20
	done
	check "online: finds the public IPv4" said "Detected IPv4:"
	check "online: Cloudflare answers and accepts no made-up token" refused
	check "online: exits 1" exited 1
fi

if [ "$failures" -gt 0 ]; then
	echo "$failures check(s) failed."
	exit 1
fi
echo "All checks passed."
