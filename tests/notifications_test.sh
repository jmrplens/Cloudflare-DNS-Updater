#!/usr/bin/env bash
# Unit tests for src/notifications.sh

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
PROJECT_ROOT="$TESTS_DIR/.."

function set_up() {
	export DEBUG="false" SILENT="true" FORCE="false"
	# shellcheck source=/dev/null
	source "$PROJECT_ROOT/src/logger.sh"
	# shellcheck source=/dev/null
	source "$PROJECT_ROOT/src/notifications.sh"
}

# --- Encoding helpers ---

function test_url_encode_keeps_unreserved_characters() {
	assert_same "abc-123_x.y~z" "$(url_encode "abc-123_x.y~z")"
}

function test_url_encode_encodes_spaces_and_symbols() {
	assert_same "Updated%202%20records%20to%201.2.3.4" \
		"$(url_encode "Updated 2 records to 1.2.3.4")"
}

function test_url_encode_encodes_ampersand_and_equals() {
	assert_same "a%3Db%26c%3Dd" "$(url_encode "a=b&c=d")"
}

function test_json_escape_escapes_quotes() {
	assert_same 'say \"hi\"' "$(json_escape 'say "hi"')"
}

function test_json_escape_escapes_backslashes_and_newlines() {
	assert_same 'path\\to\nend' "$(json_escape $'path\\to\nend')"
}

# --- send_notification ---

function test_telegram_notification_sends_encoded_body() {
	TG_ENABLED="true" TG_BOT_TOKEN="bt" TG_CHAT_ID="42" DISCORD_ENABLED="false"
	bashunit::spy http_request
	send_notification "IP changed to 1.2.3.4"
	assert_have_been_called_with http_request \
		POST "https://api.telegram.org/botbt/sendMessage" \
		"chat_id=42&text=IP%20changed%20to%201.2.3.4"
}

function test_discord_notification_escapes_json() {
	TG_ENABLED="false" DISCORD_ENABLED="true" DISCORD_WEBHOOK="https://discord.example.invalid/wh"
	bashunit::spy http_request
	send_notification 'quote " inside'
	assert_have_been_called_with http_request \
		POST "https://discord.example.invalid/wh" \
		'{"content": "quote \" inside"}' "Content-Type: application/json"
}

function test_no_notification_sent_when_disabled() {
	TG_ENABLED="false" DISCORD_ENABLED="false"
	bashunit::spy http_request
	send_notification "nothing should happen"
	assert_have_been_called_times 0 http_request
}

function test_telegram_skipped_without_credentials() {
	TG_ENABLED="true" TG_BOT_TOKEN="" TG_CHAT_ID="" DISCORD_ENABLED="false"
	bashunit::spy http_request
	send_notification "no creds"
	assert_have_been_called_times 0 http_request
}

function test_url_encode_encodes_utf8_bytes() {
	assert_same "se%C3%B1al%20%E2%9C%93" "$(LC_ALL=C.UTF-8 url_encode "señal ✓")"
}

# --- rejected notifications ---

function fake_telegram_ok() { echo '{"ok":true,"result":{"message_id":1}}'; }
function fake_telegram_refuses() { echo '{"ok":false,"error_code":400,"description":"Bad Request: chat not found"}'; }
function fake_discord_refuses() { echo '{"message": "Unknown Webhook", "code": 10015}'; }
function fake_answer_empty() { :; }
function fake_no_answer() { return 6; }

# Usage: notification_output MOCK telegram|discord
function notification_output() {
	TG_ENABLED="false" TG_BOT_TOKEN="bt-secret" TG_CHAT_ID="42"
	DISCORD_ENABLED="false" DISCORD_WEBHOOK="https://discord.example.invalid/wh-secret"
	[[ "$2" == "telegram" ]] && TG_ENABLED="true" || DISCORD_ENABLED="true"
	bashunit::mock http_request "$1"
	SILENT="false" send_notification "hello" 2>&1
	echo "status $?"
}

function test_accepted_notifications_print_nothing() {
	assert_same "status 0" "$(notification_output fake_telegram_ok telegram)"
	# Discord answers 204, with no body
	assert_same "status 0" "$(notification_output fake_answer_empty discord)"
}

function test_refused_telegram_notification_says_why() {
	local out
	out=$(notification_output fake_telegram_refuses telegram)
	assert_contains "Telegram notification was not sent: Bad Request: chat not found" "$out"
	assert_not_contains "bt-secret" "$out"
	# It is a warning: the DNS update itself went well
	assert_contains "status 0" "$out"
}

function test_refused_discord_notification_says_why() {
	local out
	out=$(notification_output fake_discord_refuses discord)
	assert_contains "Discord notification was not sent: Unknown Webhook" "$out"
	assert_not_contains "wh-secret" "$out"
	assert_contains "status 0" "$out"
}

function test_unanswered_notification_is_reported() {
	assert_contains "Telegram notification was not sent: no answer" "$(notification_output fake_no_answer telegram)"
	assert_contains "Discord notification was not sent: no answer" "$(notification_output fake_no_answer discord)"
}
