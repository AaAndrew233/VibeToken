#!/bin/sh
# Optional Claude Code statusLine command. Store only subscription window readings.
set -eu
umask 077
slot=${1:-default}
case "$slot" in default|account-[1-9]|account-[1-9][0-9]|account-[1-9][0-9][0-9]) ;; *) exit 2 ;; esac
dir="$HOME/Library/Application Support/VibeToken/ClaudeQuota"
mkdir -p "$dir"
tmp=$(mktemp "$dir/.reading.XXXXXX")
trap 'rm -f "$tmp"' EXIT
/usr/bin/jq -c 'def window: if (.used_percentage | type) == "number" then {used_percentage, resets_at} else null end; {observed:(now|floor), five_hour:(.rate_limits.five_hour|window), seven_day:(.rate_limits.seven_day|window)}' > "$tmp"
test -s "$tmp" && mv -f "$tmp" "$dir/$slot.json"
/usr/bin/jq -r '[if .five_hour then "5h \(100-.five_hour.used_percentage)%" else empty end, if .seven_day then "7d \(100-.seven_day.used_percentage)%" else empty end] | join(" · ")' "$dir/$slot.json"
