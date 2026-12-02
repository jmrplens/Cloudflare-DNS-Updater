#!/usr/bin/env bash
# Unit tests for src/config.sh (YAML parser)

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
PROJECT_ROOT="$TESTS_DIR/.."
FIXTURES="$TESTS_DIR/fixtures"

function set_up() {
	export DEBUG="false" SILENT="true" FORCE="false"
	# shellcheck source=/dev/null
	source "$PROJECT_ROOT/src/logger.sh"
	# shellcheck source=/dev/null
	source "$PROJECT_ROOT/src/config.sh"
	parse_config "$FIXTURES/full_config.yaml"
}

# --- Global settings ---

function test_parses_zone_id() {
	assert_same "test-zone-123" "$CF_ZONE_ID"
}

function test_parses_api_token() {
	assert_same "test-token-abc" "$CF_API_TOKEN"
}

function test_parses_network_interface() {
	assert_same "eth0" "$NET_INTERFACE"
}

# --- Notifications ---

function test_parses_telegram_settings() {
	assert_same "true" "$TG_ENABLED"
	assert_same "tg-bot-token" "$TG_BOT_TOKEN"
	assert_same "12345" "$TG_CHAT_ID"
}

function test_parses_discord_settings() {
	assert_same "false" "$DISCORD_ENABLED"
	assert_same "https://discord.example.invalid/webhook" "$DISCORD_WEBHOOK"
}

# --- Domains block ---

function test_parses_all_domains() {
	assert_same "4" "$DOMAIN_COUNT"
	assert_same "example.com" "${domains_names[0]}"
	assert_same "v4.example.com" "${domains_names[1]}"
	assert_same "v6.example.com" "${domains_names[2]}"
	assert_same "direct.example.com" "${domains_names[3]}"
}

function test_domain_defaults() {
	assert_same "true" "${domains_proxied[0]}"
	assert_same "true" "${domains_ipv4[0]}"
	assert_same "true" "${domains_ipv6[0]}"
	assert_same "auto" "${domains_ttl[0]}"
}

function test_ip_type_ipv4_disables_ipv6() {
	assert_same "true" "${domains_ipv4[1]}"
	assert_same "false" "${domains_ipv6[1]}"
}

function test_ip_type_ipv6_disables_ipv4() {
	assert_same "false" "${domains_ipv4[2]}"
	assert_same "true" "${domains_ipv6[2]}"
}

function test_ip_type_both_enables_all() {
	assert_same "true" "${domains_ipv4[3]}"
	assert_same "true" "${domains_ipv6[3]}"
}

function test_domain_overrides_proxied_and_ttl() {
	assert_same "false" "${domains_proxied[3]}"
	assert_same "300" "${domains_ttl[3]}"
}

# --- Quoted values and inline comments ---

function test_quoted_property_values_are_stripped() {
	parse_config "$FIXTURES/quoted_config.yaml"
	assert_same "quoted-zone" "$CF_ZONE_ID"
	assert_same "quoted-token" "$CF_API_TOKEN"
	assert_same "false" "${domains_proxied[0]}"
	# quoted ip_type used to be silently ignored
	assert_same "true" "${domains_ipv4[0]}"
	assert_same "false" "${domains_ipv6[0]}"
}

function test_inline_comments_are_stripped_from_values() {
	parse_config "$FIXTURES/quoted_config.yaml"
	assert_same "120" "${domains_ttl[0]}"
}

# --- Global options defaults ---

function test_domains_inherit_options_defaults() {
	parse_config "$FIXTURES/options_config.yaml"
	assert_same "false" "${domains_proxied[0]}"
	assert_same "300" "${domains_ttl[0]}"
}

function test_domain_overrides_beat_options_defaults() {
	parse_config "$FIXTURES/options_config.yaml"
	assert_same "true" "${domains_proxied[1]}"
	assert_same "60" "${domains_ttl[1]}"
}

function test_later_sections_do_not_leak_into_last_domain() {
	parse_config "$FIXTURES/options_config.yaml"
	# custom_section sets proxied: true / ttl: 999; the parser must have
	# closed the domains block before reaching it.
	assert_same "60" "${domains_ttl[1]}"
	assert_same "2" "$DOMAIN_COUNT"
}

# --- create_if_missing ---

function test_create_if_missing_defaults_to_false() {
	# full_config.yaml does not mention the option at all
	assert_same "false" "${domains_create[0]}"
}

function test_create_if_missing_inherited_from_options() {
	parse_config "$FIXTURES/create_config.yaml"
	assert_same "true" "${domains_create[0]}"
}

function test_create_if_missing_overridden_per_domain() {
	parse_config "$FIXTURES/create_config.yaml"
	assert_same "false" "${domains_create[1]}"
}

function test_options_block_is_not_limited_to_five_lines() {
	# create_if_missing sits deep in a commented options block; a fixed
	# grep -A window would silently miss it.
	parse_config "$FIXTURES/create_config.yaml"
	assert_same "eth0" "$NET_INTERFACE"
	assert_same "true" "$DEFAULT_CREATE"
}

function test_options_block_does_not_leak_into_defaults() {
	parse_config "$FIXTURES/options_config.yaml"
	# custom_section further down sets ttl: 999 and proxied: true
	assert_same "300" "$DEFAULT_TTL"
	assert_same "false" "$DEFAULT_PROXIED"
}

# --- CRLF (Windows line endings) ---

function test_parses_crlf_config() {
	local tmp
	tmp=$(mktemp)
	printf 'cloudflare:\r\n  zone_id: "crlf-zone"\r\n  api_token: "crlf-token"\r\n\r\ndomains:\r\n  - name: "crlf.example.com"\r\n    proxied: false\r\n' >"$tmp"
	parse_config "$tmp"
	assert_same "crlf-zone" "$CF_ZONE_ID"
	assert_same "crlf-token" "$CF_API_TOKEN"
	assert_same "crlf.example.com" "${domains_names[0]}"
	assert_same "false" "${domains_proxied[0]}"
	rm -f "$tmp"
}

# --- Error handling ---

function test_missing_config_file_returns_error() {
	assert_general_error "$(parse_config "$FIXTURES/does-not-exist.yaml" 2>/dev/null)"
}

# --- Notification block boundaries ---

# Writes a config whose notifications: block is stdin, and parses it.
function _parse_notifications() {
	local file
	file=$(mktemp)
	{
		printf 'cloudflare:\n  zone_id: "z"\n  api_token: "t"\n'
		cat
	} >"$file"
	parse_config "$file"
	rm -f "$file"
}

function test_notification_comments_do_not_push_settings_out() {
	_parse_notifications <<'YAML'
notifications:
  telegram:
    # one
    # two
    # three
    # four
    enabled: true
    bot_token: "bot"
    chat_id: "77"
YAML
	assert_same "true" "$TG_ENABLED"
	assert_same "bot" "$TG_BOT_TOKEN"
	assert_same "77" "$TG_CHAT_ID"
}

function test_telegram_does_not_inherit_discord_settings() {
	_parse_notifications <<'YAML'
notifications:
  telegram:
    bot_token: "bot"
    chat_id: "77"
  discord:
    enabled: true
    webhook_url: "https://discord.example.invalid/wh"
YAML
	assert_empty "$TG_ENABLED"
	assert_same "true" "$DISCORD_ENABLED"
}

function test_comment_naming_a_service_is_not_its_block() {
	_parse_notifications <<'YAML'
# telegram: see the docs
enabled: true
chat_id: "wrong"
notifications:
  telegram:
    enabled: false
    chat_id: "right"
YAML
	assert_same "false" "$TG_ENABLED"
	assert_same "right" "$TG_CHAT_ID"
}

function test_notification_block_ends_at_next_top_level_key() {
	_parse_notifications <<'YAML'
notifications:
  discord:
    webhook_url: "https://discord.example.invalid/wh"
other:
  enabled: true
YAML
	assert_empty "$DISCORD_ENABLED"
}

function test_notification_blocks_parse_with_crlf() {
	_parse_notifications < <(printf 'notifications:\r\n  telegram:\r\n    enabled: true\r\n    chat_id: "5"\r\n  discord:\r\n    enabled: false\r\n')
	assert_same "true" "$TG_ENABLED"
	assert_same "5" "$TG_CHAT_ID"
	assert_same "false" "$DISCORD_ENABLED"
}

function test_notification_comment_at_column_zero_stays_inside_the_block() {
	_parse_notifications <<'YAML'
notifications:
  telegram:
# a comment without indentation
    enabled: true
    chat_id: "9"
YAML
	assert_same "true" "$TG_ENABLED"
	assert_same "9" "$TG_CHAT_ID"
}
