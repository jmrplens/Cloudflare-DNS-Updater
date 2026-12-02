#!/usr/bin/env bash

# Percent-encode a string for use in an application/x-www-form-urlencoded body
url_encode() {
	local raw="$1"
	local out=""
	local i c code
	# One byte at a time: in a UTF-8 locale a character can be several bytes,
	# and printf would give its code point instead.
	local LC_ALL=C
	for ((i = 0; i < ${#raw}; i++)); do
		c="${raw:i:1}"
		case "$c" in
		[a-zA-Z0-9.~_-]) out+="$c" ;;
		*)
			# Some bash versions report bytes above 127 as negative
			printf -v code '%d' "'$c"
			printf -v code '%%%02X' "$((code & 255))"
			out+="$code"
			;;
		esac
	done
	printf '%s\n' "$out"
}

# Escape a string for embedding inside a JSON string literal
json_escape() {
	local raw="$1"
	raw="${raw//\\/\\\\}"
	raw="${raw//\"/\\\"}"
	raw="${raw//$'\n'/\\n}"
	raw="${raw//$'\r'/\\r}"
	raw="${raw//$'\t'/\\t}"
	printf '%s\n' "$raw"
}

send_notification() {
	local message="$1"

	local body

	# Telegram
	if [[ "$TG_ENABLED" == "true" ]]; then
		if [[ -n "$TG_BOT_TOKEN" && -n "$TG_CHAT_ID" ]]; then
			body="chat_id=${TG_CHAT_ID}&text=$(url_encode "$message")"
			http_request "POST" "https://api.telegram.org/bot$TG_BOT_TOKEN/sendMessage" "$body" >/dev/null
		fi
	fi

	# Discord
	if [[ "$DISCORD_ENABLED" == "true" ]]; then
		if [[ -n "$DISCORD_WEBHOOK" ]]; then
			body="{\"content\": \"$(json_escape "$message")\"}"
			http_request "POST" "$DISCORD_WEBHOOK" "$body" "Content-Type: application/json" >/dev/null
		fi
	fi
}
