#!/usr/bin/env bash
# Unit tests for src/logger.sh

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
PROJECT_ROOT="$TESTS_DIR/.."

function set_up() {
	export DEBUG="false" SILENT="true" FORCE="false"
	# shellcheck source=/dev/null
	source "$PROJECT_ROOT/src/logger.sh"
}

# --- Boolean helpers ---

function test_is_debug_reads_env() {
	DEBUG="true"
	is_debug
	assert_successful_code
	DEBUG="false"
	is_debug
	assert_general_error
}

function test_is_silent_reads_env() {
	SILENT="true"
	is_silent
	assert_successful_code
	SILENT="false"
	is_silent
	assert_general_error
}

function test_is_force_reads_env() {
	FORCE="true"
	is_force
	assert_successful_code
	FORCE="false"
	is_force
	assert_general_error
}

# --- sanitize_log ---

function test_sanitize_redacts_api_token() {
	CF_API_TOKEN="super-secret-token"
	CF_ZONE_ID=""
	assert_same "Bearer ********" "$(sanitize_log "Bearer super-secret-token")"
}

function test_sanitize_redacts_zone_id() {
	CF_API_TOKEN=""
	CF_ZONE_ID="zone-id-42"
	assert_same "zones/********/dns_records" "$(sanitize_log "zones/zone-id-42/dns_records")"
}

function test_sanitize_redacts_multiple_occurrences() {
	CF_API_TOKEN="tok123"
	CF_ZONE_ID=""
	assert_same "******** and ********" "$(sanitize_log "tok123 and tok123")"
}

function test_sanitize_keeps_clean_messages_intact() {
	CF_API_TOKEN="tok123"
	CF_ZONE_ID="zone456"
	assert_same "nothing sensitive here" "$(sanitize_log "nothing sensitive here")"
}

# --- File logging ---

function test_logger_init_creates_log_file() {
	local log_dir
	log_dir=$(mktemp -d)
	logger_init "$log_dir/nested/updater.log"
	test -f "$log_dir/nested/updater.log"
	assert_successful_code
	rm -rf "$log_dir"
}

function test_logger_rotates_log_over_one_megabyte() {
	local log_dir
	log_dir=$(mktemp -d)
	head -c $((1024 * 1024 + 16)) /dev/zero | tr '\0' 'x' >"$log_dir/updater.log"
	logger_init "$log_dir/updater.log"
	test -f "$log_dir/updater.log.old"
	assert_successful_code
	assert_contains "Log rotated" "$(cat "$log_dir/updater.log")"
	rm -rf "$log_dir"
}

function test_logger_keeps_small_log_untouched() {
	local log_dir
	log_dir=$(mktemp -d)
	echo "previous content" >"$log_dir/updater.log"
	logger_init "$log_dir/updater.log"
	test -f "$log_dir/updater.log.old"
	assert_general_error
	assert_contains "previous content" "$(cat "$log_dir/updater.log")"
	rm -rf "$log_dir"
}

function test_log_info_writes_to_file() {
	local log_dir
	log_dir=$(mktemp -d)
	logger_init "$log_dir/updater.log"
	log_info "hello from test" 2>/dev/null
	assert_contains "[INFO] hello from test" "$(cat "$log_dir/updater.log")"
	rm -rf "$log_dir"
}

function test_log_error_writes_to_file() {
	local log_dir
	log_dir=$(mktemp -d)
	logger_init "$log_dir/updater.log"
	log_error "something failed" 2>/dev/null
	assert_contains "[ERROR] something failed" "$(cat "$log_dir/updater.log")"
	rm -rf "$log_dir"
}

function test_log_debug_silent_when_debug_off() {
	local log_dir
	log_dir=$(mktemp -d)
	logger_init "$log_dir/updater.log"
	DEBUG="false"
	log_debug "invisible" 2>/dev/null
	assert_not_contains "invisible" "$(cat "$log_dir/updater.log")"
	rm -rf "$log_dir"
}

function test_log_debug_redacted_sanitizes_output() {
	local log_dir
	log_dir=$(mktemp -d)
	logger_init "$log_dir/updater.log"
	DEBUG="true"
	CF_API_TOKEN="tok-abc"
	CF_ZONE_ID=""
	log_debug_redacted "calling with tok-abc" 2>/dev/null
	assert_contains "calling with ********" "$(cat "$log_dir/updater.log")"
	rm -rf "$log_dir"
}

# Several configs on one schedule start together, so they all find the log
# over the limit. Only one may rotate it: a second move would replace the
# rotated history with the one-line file the first one left behind.
function test_concurrent_rotation_keeps_the_old_log() {
	local log_dir i
	log_dir=$(mktemp -d)
	head -c $((1024 * 1024 + 16)) /dev/zero | tr '\0' 'x' >"$log_dir/updater.log"
	# A slow mv holds the window open: every process has already read the
	# size by the time the first one moves the file.
	mkdir "$log_dir/bin"
	printf '#!/bin/sh\nsleep 0.3\nexec /bin/mv "$@"\n' >"$log_dir/bin/mv"
	chmod +x "$log_dir/bin/mv"
	for i in 1 2 3 4 5; do
		(
			# Later processes start while the first is still rotating
			sleep "0.$i"
			PATH="$log_dir/bin:$PATH" logger_init "$log_dir/updater.log"
		) &
	done
	wait
	assert_greater_than 1048576 "$(wc -c <"$log_dir/updater.log.old")"
	# Whoever took the new file by mistake put it back
	assert_contains "Log rotated" "$(cat "$log_dir/updater.log")"
	assert_same "bin updater.log updater.log.old" "$(cd "$log_dir" && echo *)"
	rm -rf "$log_dir"
}

# A run that took a just rotated log by mistake puts its lines back, and
# another run can claim the log at that very moment: here, while cat runs.
function test_lines_put_back_survive_another_run_claiming_the_log() {
	local log_dir
	log_dir=$(mktemp -d)
	LOG_FILE="$log_dir/updater.log"
	echo "a line to keep" >"$LOG_FILE"
	# shellcheck disable=SC2329 # called by _rotate_log
	cat() {
		[[ -e "$LOG_FILE" ]] && command mv "$LOG_FILE" "$log_dir/claimed-by-other"
		command cat "$@"
	}
	_rotate_log 1048576
	unset -f cat
	assert_same "a line to keep" "$(cat "$LOG_FILE" 2>/dev/null)"
	assert_same "updater.log" "$(cd "$log_dir" && echo *)"
	rm -rf "$log_dir"
}

# While another run rotates the log, its path is missing for an instant.
function test_log_line_survives_while_the_file_is_being_rotated() {
	local log_dir
	log_dir=$(mktemp -d)
	logger_init "$log_dir/updater.log"
	mv "$log_dir/updater.log" "$log_dir/updater.log.claimed"
	log_info "written mid-rotation" 2>/dev/null
	assert_contains "written mid-rotation" "$(cat "$log_dir/updater.log" 2>/dev/null)"
	rm -rf "$log_dir"
}

function test_unwritable_log_is_not_an_error_on_the_console() {
	local out
	LOG_FILE="/nonexistent/dir/updater.log"
	out=$(log_info "hello" 2>&1)
	assert_successful_code
	assert_empty "$out"
}
