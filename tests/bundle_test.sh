#!/usr/bin/env bash
# Tests for tools/bundle.sh output (monolith build)

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
PROJECT_ROOT="$TESTS_DIR/.."
MONOLITH="$PROJECT_ROOT/dist/cloudflare-dns-updater-monolith.sh"

function set_up_before_script() {
	(cd "$PROJECT_ROOT" && ./tools/bundle.sh >/dev/null)
}

function test_monolith_has_valid_syntax() {
	bash -n "$MONOLITH"
	assert_successful_code
}

function test_monolith_lockfile_stores_real_pid() {
	# A previous bug bundled 'echo $' (a literal dollar sign) instead of
	# the PID, which broke the stale-lock detection in built binaries.
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains 'echo $$ >"$LOCKFILE"' "$(cat "$MONOLITH")"
}

function test_monolith_uses_flock_when_available() {
	assert_contains 'flock -n 200' "$(cat "$MONOLITH")"
}

function test_launcher_help_flag_works() {
	assert_contains "Usage:" "$("$PROJECT_ROOT/cloudflare-dns-updater.sh" --help 2>/dev/null)"
}

# --- positional config path (documented in --help and in the docs site) ---

# The launcher hands off to main.sh, which would hit the network. Reading the
# first lines is enough to see which config it resolved: the pipe closes and
# the run dies on SIGPIPE before any API call.
function launcher_head() {
	"$PROJECT_ROOT/cloudflare-dns-updater.sh" "$@" 2>&1 | head -n 6
}

function test_launcher_uses_config_path_argument() {
	assert_contains "Loading configuration from $TESTS_DIR/fixtures/main_config.yaml" \
		"$(launcher_head "$TESTS_DIR/fixtures/main_config.yaml")"
}

function test_launcher_defaults_to_bundled_config_without_argument() {
	# Asserted on the source: running the launcher with no argument would
	# start a real update against whatever config sits next to it.
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains '[[ -z "$CONFIG_FILE" ]] && CONFIG_FILE="$DIR/cloudflare-dns.yaml"' \
		"$(cat "$PROJECT_ROOT/cloudflare-dns-updater.sh")"
}

function test_launcher_reports_missing_config_path() {
	local out
	out=$("$PROJECT_ROOT/cloudflare-dns-updater.sh" /nonexistent/path/to/config.yaml 2>&1)
	assert_general_error
	assert_contains "not found" "$out"
}

function test_launcher_accepts_any_config_extension() {
	local cfg="/tmp/launcher_config_$$.yml"
	cp "$TESTS_DIR/fixtures/main_config.yaml" "$cfg"
	local out
	out=$(launcher_head "$cfg")
	rm -f "$cfg"
	assert_contains "Loading configuration from $cfg" "$out"
}

function test_launcher_lock_is_per_config_file() {
	# Two configs must not lock each other out. Same config, same lock.
	local a b
	a=$(printf '%s' "/etc/a.yaml" | cksum | cut -d' ' -f1)
	b=$(printf '%s' "/etc/b.yaml" | cksum | cut -d' ' -f1)
	assert_not_same "$a" "$b"
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains 'LOCKFILE="/tmp/cloudflare-dns-updater-$LOCK_KEY.lock"' \
		"$(cat "$PROJECT_ROOT/cloudflare-dns-updater.sh")"
}

function test_monolith_accepts_any_config_extension() {
	# The bundle used to only recognise arguments ending in .yaml, silently
	# ignoring any other path and falling back to the default config.
	assert_not_contains '== *.yaml' "$(cat "$MONOLITH")"
}

function test_monolith_lock_is_per_config_file() {
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains 'LOCKFILE="/tmp/cloudflare-dns-updater-$LOCK_KEY.lock"' "$(cat "$MONOLITH")"
}

# --- Lock identity ---

# Runs the launcher up to the lock (a missing HTTP client or config stops it
# later) and prints the lock file it chose.
function launcher_lock_for() {
	bash -c "$(sed -n '/^CONFIG_FILE=/,/^if command -v flock/p' "$PROJECT_ROOT/cloudflare-dns-updater.sh" | sed '/^export PATH/d;$d'); printf '%s' \"\$LOCKFILE\"" launcher "$1"
}

function monolith_lock_for() {
	bash -c "CONFIG_FILE=\"\$1\"; $(sed -n '/^# --- LOCK MECHANISM/,/^if command -v flock/p' "$MONOLITH" | sed '$d'); printf '%s' \"\$LOCKFILE\"" monolith "$1"
}

function _assert_lock_follows_the_file() {
	local lock_for="$1" base
	base=$(mktemp -d)
	mkdir "$base/a" "$base/b"
	touch "$base/a/cfg.yaml" "$base/b/cfg.yaml"
	mkdir "$base/b/sub"
	ln -s ../b/sub "$base/a/link"
	local rel_a rel_b dot_a abs_a abs_b link_b
	rel_a=$(cd "$base/a" && "$lock_for" cfg.yaml)
	rel_b=$(cd "$base/b" && "$lock_for" cfg.yaml)
	dot_a=$(cd "$base/b" && "$lock_for" ../a/cfg.yaml)
	abs_a=$("$lock_for" "$base/a/cfg.yaml")
	abs_b=$("$lock_for" "$base/b/cfg.yaml")
	# The kernel follows the link before "..", so this is b/cfg.yaml
	link_b=$("$lock_for" "$base/a/link/../cfg.yaml")
	# Git Bash makes a copy instead of a link, unless told otherwise
	[[ -L "$base/a/link" ]] || link_b="$abs_b"
	rm -rf "$base"
	assert_not_empty "$abs_a"
	# Same name in two directories: two files, two locks
	assert_not_same "$rel_a" "$rel_b"
	# One file, however it is written: one lock
	assert_same "$abs_a" "$rel_a"
	assert_same "$abs_a" "$dot_a"
	assert_same "$abs_b" "$link_b"
}

function test_launcher_lock_follows_the_file_not_its_spelling() {
	_assert_lock_follows_the_file launcher_lock_for
}

function test_monolith_lock_follows_the_file_not_its_spelling() {
	_assert_lock_follows_the_file monolith_lock_for
}

# --- bundled toolchain on PATH ---

function test_monolith_adds_bundled_bin_to_path() {
	# Without this the bundled jq is never reachable and the binary silently
	# falls back to the sed parser, which is what shipped until now.
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains 'export PATH="$PATH:$DIR/bin"' "$(cat "$MONOLITH")"
}

function test_bundled_bin_is_a_fallback_not_an_override() {
	# Appended, never prepended: a host with its own jq keeps using it.
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_not_contains 'export PATH="$DIR/bin:$PATH"' "$(cat "$MONOLITH")"
}

# --- toolchain download guard ---

BUILDER="$PROJECT_ROOT/tools/build-all.sh"

function test_downloads_use_failing_curl() {
	# "curl -L -s -o" without --fail writes the 404 body to the destination
	# and exits 0, which is how a 258-byte HTML page shipped as busybox.
	assert_not_contains 'curl -L -s -o' "$(cat "$BUILDER")"
	assert_contains 'curl -fsSL' "$(cat "$BUILDER")"
}

# fetch() lives in a build script, so the tests source just the helpers they
# need. expected_sha256 can be overridden per case: the digests in the builder
# belong to real upstream assets, which a fixture cannot reproduce.
function run_fetch() {
	local dest="$1" src="$2" digest="${3:-}"
	# Git Bash's curl is a Windows program: it needs file:///C:/...
	command -v cygpath >/dev/null 2>&1 && src="/$(cygpath -m "$src")"
	(
		cd "$PROJECT_ROOT" || exit 1
		bash -c '
			eval "$(sed -n "/^expected_sha256()/,/^}/p;/^sha256_of()/,/^}/p;/^fetch()/,/^}/p" tools/build-all.sh)"
			if [[ -n "'"$digest"'" ]]; then
				expected_sha256() { echo "'"$digest"'"; }
			fi
			fetch "'"$dest"'" "file://'"$src"'"
		' 2>&1
	)
}

# Enough of an executable for fetch(): the first bytes of one, and its size. A
# real program would not do, as macOS has "fat" ones that fetch() has no reason
# to accept. The bytes are those of a Windows program, because Git Bash only
# calls a file executable when it starts like one.
function fake_executable() {
	{
		printf 'MZ'
		head -c 200000 /dev/zero
	} >"$1"
}

function test_fetch_rejects_html_error_pages() {
	local tmp out
	tmp=$(mktemp -d)
	printf '<!DOCTYPE HTML><html><body>404 Not Found</body></html>' >"$tmp/fake"
	out=$(run_fetch "$tmp/dest" "$tmp/fake")
	rm -rf "$tmp"
	assert_contains "Suspiciously small download" "$out"
}

function test_fetch_rejects_non_executable_payload() {
	local tmp out
	tmp=$(mktemp -d)
	# Large enough to clear the size floor, still not an executable
	head -c 200000 /dev/zero | tr '\0' 'x' >"$tmp/fake"
	out=$(run_fetch "$tmp/dest" "$tmp/fake")
	rm -rf "$tmp"
	assert_contains "not an executable" "$out"
}

function test_fetch_accepts_a_matching_executable() {
	local tmp out digest
	tmp=$(mktemp -d)
	fake_executable "$tmp/fake"
	digest=$(sha256sum "$tmp/fake" | cut -d' ' -f1)
	out=$(run_fetch "$tmp/dest" "$tmp/fake" "$digest")
	local mode=""
	[[ -x "$tmp/dest" ]] && mode="executable"
	rm -rf "$tmp"
	assert_empty "$out"
	assert_same "executable" "$mode"
}

function test_fetch_rejects_a_checksum_mismatch() {
	local tmp out
	tmp=$(mktemp -d)
	fake_executable "$tmp/fake"
	# A real executable, correct size, wrong content for that digest
	out=$(run_fetch "$tmp/dest" "$tmp/fake" \
		"0000000000000000000000000000000000000000000000000000000000000000")
	rm -rf "$tmp"
	assert_contains "Checksum mismatch" "$out"
}

function test_unknown_asset_without_a_recorded_digest_is_refused() {
	local tmp out
	tmp=$(mktemp -d)
	fake_executable "$tmp/brand-new-tool"
	out=$(run_fetch "$tmp/dest" "$tmp/brand-new-tool")
	rm -rf "$tmp"
	assert_contains "No SHA-256 recorded" "$out"
}

# --- no Windows target ---

function test_no_windows_build_target() {
	# The program needs a real bash: BusyBox ash cannot even parse the
	# monolith (arrays, BASH_SOURCE, here-strings), and there is no static
	# single-file bash for Windows to bundle instead. Reintroducing a Windows
	# artifact needs a windows-latest job that actually runs it.
	assert_not_contains 'mingw' "$(cat "$BUILDER")"
	# Indented comments count as comments too, hence the leading-space class
	assert_not_contains 'busybox' "$(grep -v '^[[:space:]]*#' "$BUILDER")"
	assert_not_contains 'jq-windows' "$(cat "$BUILDER")"
}

function test_release_workflow_publishes_no_windows_binary() {
	# The workflow does run the program from source on Windows
	local wf
	wf=$(cat "$PROJECT_ROOT/.github/workflows/binaries.yml")
	assert_not_contains 'build-all.sh windows' "$wf"
	assert_not_contains 'cf-updater-windows' "$wf"
	assert_not_contains 'name: windows' "$wf"
	assert_not_contains '.exe' "$(sed -n '/^  build-linux:/,/^  run-source:/p;/^  release:/,$p' <<<"$wf")"
}

function test_nothing_is_released_before_every_binary_has_run() {
	local wf
	wf=$(cat "$PROJECT_ROOT/.github/workflows/binaries.yml")
	assert_contains 'needs: [run-binary, run-source, unit-tests]' "$wf"
	assert_contains 'needs: [build-linux, build-macos]' "$wf"
	local binary
	for binary in linux-x86_64 linux-aarch64 macos-x86_64 macos-aarch64; do
		assert_contains "binary: $binary, runner:" "$wf"
	done
}

function test_monolith_still_carries_windows_runtime_fallbacks() {
	# Running from source under Git Bash, MSYS2 or WSL stays supported, so
	# the powershell/curl.exe/jq.exe detection must not be collateral damage.
	local mono
	mono=$(cat "$MONOLITH")
	assert_contains 'powershell.exe' "$mono"
	assert_contains 'curl.exe' "$mono"
	assert_contains 'jq.exe' "$mono"
}

# --- supply chain ---

function test_every_download_url_is_version_pinned() {
	# "latest/download" changes the payload under us and makes a recorded
	# checksum impossible to keep valid.
	assert_not_contains 'releases/latest/download' "$(cat "$BUILDER")"
}

function test_recorded_digests_cover_every_fetched_asset() {
	# Each asset the builder fetches must have an entry, or the build stops.
	local missing=""
	local asset
	for asset in bash-linux-x86_64 bash-linux-aarch64 bash-macos-x86_64 \
		bash-macos-aarch64 jq-linux-amd64 jq-linux-arm64 jq-macos-amd64 \
		jq-macos-arm64; do
		grep -q "$asset)" "$BUILDER" || missing+=" $asset"
	done
	assert_empty "$missing"
}

# --- every script under tools/ ---

# The guards above read build-all.sh only. An older builder that nothing
# called any more slipped past them: it fetched a static curl from
# releases/latest with a silent curl and packed it under the release asset
# names. These read every script in tools/, so a leftover fails here too.

function test_every_curl_in_tools_fails_on_http_errors() {
	assert_empty "$(cat "$PROJECT_ROOT"/tools/*.sh | _curls_without_fail)"
}

# The curl commands on stdin that carry no -f or --fail. Comments are dropped
# first, so neither a commented-out curl nor a "-f" in a comment counts.
function _curls_without_fail() {
	sed -E 's/(^|[[:space:]])#.*$//' |
		grep -E '(^|[[:space:](])curl[[:space:]]' |
		grep -vE '[[:space:]](-[[:alpha:]]*f[[:alpha:]]*|--fail)([[:space:]]|$)' || true
}

function test_curl_guard_catches_every_spelling() {
	# shellcheck disable=SC2016 # literal source text
	assert_not_empty "$(echo 'curl -s "$url" -o "$dest"' | _curls_without_fail)"
	# shellcheck disable=SC2016 # literal source text
	assert_not_empty "$(echo 'curl "$url" -o "$dest"' | _curls_without_fail)"
	# shellcheck disable=SC2016 # literal source text
	assert_not_empty "$(echo 'curl -s "$url" # add -f later' | _curls_without_fail)"
	# shellcheck disable=SC2016 # literal source text
	assert_empty "$(echo 'curl "$url" -fsSL -o "$dest"' | _curls_without_fail)"
	assert_empty "$(echo '# curl is taken from the host' | _curls_without_fail)"
}

function test_build_starts_from_an_empty_work_dir() {
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains 'rm -rf "$work_dir"' "$(cat "$BUILDER")"
}

function test_no_tool_downloads_from_latest() {
	assert_not_contains 'releases/latest/download' "$(cat "$PROJECT_ROOT"/tools/*.sh)"
}

function test_no_tool_bundles_curl() {
	# The binaries carry bash and jq. curl always comes from the host.
	local tools
	tools=$(cat "$PROJECT_ROOT"/tools/*.sh)
	assert_not_contains 'static-curl' "$tools"
	assert_not_contains 'bin/curl' "$tools"
}

# --- target architecture ---

function test_launcher_is_built_for_the_target_not_the_builder() {
	# A bare "gcc" ignores the target: the published linux-aarch64 binary is
	# an x86-64 ELF and cannot start on ARM at all.
	assert_contains 'verify_launcher_arch' "$(cat "$BUILDER")"
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains '${arch}-linux-gnu-gcc' "$(cat "$BUILDER")"
	# shellcheck disable=SC2016 # asserting on literal source text
	assert_contains '-arch "$apple_arch"' "$(cat "$BUILDER")"
}

# Checks a launcher that file(1) describes this way against the target ARCH.
# The description is given, not taken from a real program: which programs a
# host has, and for which architectures, is different on every system.
# Usage: launcher_arch_check DESCRIPTION ARCH
function launcher_arch_check() {
	local described_as="$1" arch="$2"
	(
		cd "$PROJECT_ROOT" || exit 1
		eval "$(sed -n "/^verify_launcher_arch()/,/^}/p" tools/build-all.sh)"
		# shellcheck disable=SC2329 # called by verify_launcher_arch
		file() { echo "$described_as"; }
		verify_launcher_arch launcher "$arch" 2>&1
	)
}

function test_verify_launcher_arch_rejects_a_mismatch() {
	assert_contains "wrong architecture" \
		"$(launcher_arch_check 'ELF 64-bit LSB executable, x86-64, statically linked' aarch64)"
	assert_contains "wrong architecture" \
		"$(launcher_arch_check 'ELF 64-bit LSB executable, ARM aarch64, statically linked' x86_64)"
}

function test_verify_launcher_arch_accepts_the_target_arch() {
	assert_empty "$(launcher_arch_check 'ELF 64-bit LSB executable, x86-64, statically linked' x86_64)"
	assert_empty "$(launcher_arch_check 'ELF 64-bit LSB executable, ARM aarch64, statically linked' aarch64)"
	assert_empty "$(launcher_arch_check 'Mach-O 64-bit executable x86_64' x86_64)"
	assert_empty "$(launcher_arch_check 'Mach-O 64-bit executable arm64' aarch64)"
}

function test_linux_launchers_are_static() {
	# A dynamic one needs a glibc as new as the builder's: v1.4.0 did not
	# start on Debian 11, Ubuntu 20.04, RHEL 8 or Alpine.
	local compiles
	# shellcheck disable=SC2016 # matching literal source text
	compiles=$(grep -E '^[[:space:]]*(gcc|"\$cross") ' "$BUILDER")
	assert_same 2 "$(printf '%s\n' "$compiles" | grep -c .)"
	assert_same 2 "$(printf '%s\n' "$compiles" | grep -c -- ' -static ')"
}

function test_workflow_cross_compiles_and_checks_the_arm_target() {
	local wf
	wf=$(cat "$PROJECT_ROOT/.github/workflows/binaries.yml")
	assert_contains 'gcc-aarch64-linux-gnu' "$wf"
	assert_contains 'Verify artifact architecture' "$wf"
}

# --- the HTTP client check ---
#
# The source launcher puts /usr/bin and the other system directories back on
# PATH, so a narrowed PATH cannot hide the host's curl from it. These tests
# hide the clients from `command -v` instead, which is how the program looks
# for them, through a file that BASH_ENV sources into every bash the launcher
# starts. A client defined there as a function stays visible: that is how a
# test hands the program a stub wget.

function client_env() {
	local env_file="$1" stubs="$2"
	cat >"$env_file" <<'HIDE'
command() {
	if [[ "$1" == "-v" ]]; then
		case "$2" in
		curl | curl.exe | wget | wget2 | pwsh | pwsh.exe | powershell.exe)
			declare -F "$2" >/dev/null || return 1
			;;
		esac
	fi
	builtin command "$@"
}
HIDE
	printf '%s\n' "$stubs" >>"$env_file"
}

# A config of its own per test: the lock is per config file, so tests that
# share one could see each other as "already running" under --parallel.
function own_config() {
	local cfg
	cfg=$(mktemp "${TMPDIR:-/tmp}/launcher_client_XXXXXX")
	cp "$TESTS_DIR/fixtures/main_config.yaml" "$cfg"
	echo "$cfg"
}

function test_launcher_refuses_without_an_http_client() {
	local env cfg out status
	env=$(mktemp)
	cfg=$(own_config)
	client_env "$env" ""
	out=$(BASH_ENV="$env" "$PROJECT_ROOT/cloudflare-dns-updater.sh" "$cfg" 2>&1)
	status=$?
	rm -f "$env" "$cfg"
	assert_same 1 "$status"
	assert_contains "no HTTP client this program can use was found" "$out"
	assert_contains "curl, GNU Wget 1.15 or later (or GNU Wget2), or" "$out"
	assert_contains "PowerShell (pwsh, or powershell.exe under Git Bash, MSYS2 or WSL)" "$out"
	assert_contains "apt install curl" "$out"
	assert_not_contains "Loading configuration" "$out"
}

function test_launcher_names_busybox_wget_when_it_is_the_only_client() {
	local env cfg out status
	env=$(mktemp)
	cfg=$(own_config)
	client_env "$env" 'wget() {
	echo "wget: unrecognized option '"'"'--version'"'"'" >&2
	echo "BusyBox v1.37.0 (2026-01-10 15:38:28 UTC) multi-call binary." >&2
	return 1
}'
	out=$(BASH_ENV="$env" "$PROJECT_ROOT/cloudflare-dns-updater.sh" "$cfg" 2>&1)
	status=$?
	rm -f "$env" "$cfg"
	assert_same 1 "$status"
	assert_contains "The wget found here is BusyBox wget" "$out"
	assert_contains "Install curl" "$out"
}

# A GNU Wget that answers like the IP services and the Cloudflare API, and
# writes down every request it was asked to send: its arguments, the URL it
# read on stdin and the headers in the startup file $WGETRC names.
# shellcheck disable=SC2016 # stub code
GNU_WGET_STUB='wget() {
	[[ "$1" == "--version" ]] && { echo "GNU Wget 1.21.4 built on linux-gnu."; return 0; }
	local url headers=""
	IFS= read -r url
	[[ -f "$WGETRC" ]] && headers=$(<"$WGETRC")
	printf "ARGS: %s\nURL: %s\nRC: %s\n" "$*" "$url" "${headers//$'"'"'\n'"'"'/; }" >>"$WGET_LOG"
	case " $* " in
	*" -6 "*) return 4 ;;
	esac
	case "$url" in
	https://icanhazip.com) echo "198.51.100.7" ;;
	*/dns_records/batch) echo "{\"success\":true,\"result\":{\"puts\":[{\"id\":\"rec-1\",\"name\":\"home.example.com\",\"content\":\"198.51.100.7\"}]}}" ;;
	*/dns_records*) echo "{\"success\":true,\"result\":[{\"id\":\"rec-1\",\"name\":\"home.example.com\",\"type\":\"A\",\"content\":\"192.0.2.1\",\"proxied\":false}],\"result_info\":{\"total_pages\":1}}" ;;
	*) return 4 ;;
	esac
}'

function test_launcher_runs_the_update_with_gnu_wget_and_no_curl() {
	local env cfg log out status requests
	env=$(mktemp)
	log=$(mktemp)
	cfg=$(mktemp "${TMPDIR:-/tmp}/launcher_client_XXXXXX")
	cat >"$cfg" <<'CFG'
cloudflare:
  zone_id: "zone-1"
  api_token: "token-1"
options:
  interface: "no-such-interface"
domains:
  - name: "home.example.com"
    ip_type: ipv4
    proxied: false
CFG
	client_env "$env" "$GNU_WGET_STUB"
	out=$(WGET_LOG="$log" BASH_ENV="$env" "$PROJECT_ROOT/cloudflare-dns-updater.sh" "$cfg" 2>&1)
	status=$?
	requests=$(cat "$log")
	rm -f "$env" "$cfg" "$log"
	assert_same 0 "$status"
	assert_contains "Detected IPv4: 198.51.100.7" "$out"
	assert_contains "Successfully updated 1 records!" "$out"
	assert_contains "ARGS: -q -O - --content-on-error --method=GET --dns-timeout=10 --connect-timeout=10 --read-timeout=30 --tries=1 -i -
URL: https://api.cloudflare.com/client/v4/zones/zone-1/dns_records?per_page=5000&type=A&page=1
RC: header = Authorization: Bearer token-1; header = Content-Type: application/json" "$requests"
	assert_contains 'ARGS: -q -O - --content-on-error --method=POST --body-data={"puts":[{"id":"rec-1","type":"A","name":"home.example.com","content":"198.51.100.7","ttl":1,"proxied":false}]} --dns-timeout=10 --connect-timeout=10 --read-timeout=30 --tries=1 -i -
URL: https://api.cloudflare.com/client/v4/zones/zone-1/dns_records/batch
RC: header = Authorization: Bearer token-1; header = Content-Type: application/json' "$requests"
	# The token never reached a command line
	assert_not_contains "token-1" "$(grep '^ARGS:' <<<"$requests")"
}

function test_monolith_refuses_without_an_http_client() {
	# The bundle leaves PATH as it finds it, so here a PATH that holds the
	# usual tools and no HTTP client is enough.
	local sandbox cfg out status tool
	sandbox=$(mktemp -d)
	cfg=$(own_config)
	for tool in bash dirname cksum cut cat mkdir touch date rm flock ps tr sed grep awk head tail wc stat basename; do
		command -v "$tool" >/dev/null 2>&1 && {
			# A script, not a link: Git Bash makes copies instead of links,
			# and a program copied out of its folder loses its libraries
			printf '#!%s\nexec %q "$@"\n' "$BASH" "$(command -v "$tool")" >"$sandbox/$tool"
			chmod +x "$sandbox/$tool"
		}
	done
	out=$(PATH="$sandbox" "$BASH" "$MONOLITH" "$cfg" 2>&1)
	status=$?
	rm -rf "$sandbox" "$cfg"
	assert_same 1 "$status"
	assert_contains "no HTTP client this program can use was found" "$out"
}
