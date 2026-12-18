#!/usr/bin/env bash
#
# wait-for-streamdeck.sh — ExecStartPre helper for opendeck.service
#
# OpenDeck enumerates HID devices once at startup and never retries. On cold
# boots the deck's hidraw node can appear late, or with udev permissions not
# yet applied, and OpenDeck then runs forever without a device: lit-but-dead
# until someone notices and restarts it (observed 2026-12-18).
#
# This script polls until an Elgato Stream Deck hidraw node exists AND is
# readable/writable for the current user, then exits 0. If nothing shows up
# within SDLO_WAIT_SECS (default 30) it exits 0 anyway with a warning, so the
# service is never blocked on hardware that may not be plugged in.

set -u

VID="00000FD9"                                    # Elgato/Corsair, as in HID_ID
PIDS=("0000006D" "00000080" "000000A5" "000000B9") # Classic family, as in HID_ID
WAIT_SECS="${SDLO_WAIT_SECS:-30}"

deck_ready() {
	local uev rest vid pid p name node match
	for uev in /sys/class/hidraw/hidraw*/device/uevent; do
		[ -r "$uev" ] || continue
		rest=$(sed -n 's/^HID_ID=[0-9A-Fa-f]*:\([0-9A-Fa-f]*\):\([0-9A-Fa-f]*\).*$/\1:\2/p' "$uev" | head -1)
		[ -n "$rest" ] || continue
		vid=$(printf '%s' "${rest%%:*}" | tr 'a-f' 'A-F')
		pid=$(printf '%s' "${rest##*:}" | tr 'a-f' 'A-F')
		[ "$vid" = "$VID" ] || continue
		match=0
		for p in "${PIDS[@]}"; do
			[ "$pid" = "$p" ] && match=1
		done
		[ "$match" = 1 ] || continue
		name=$(basename "$(dirname "$(dirname "$uev")")")
		node="/dev/$name"
		if [ -r "$node" ] && [ -w "$node" ]; then
			return 0
		fi
	done
	return 1
}

deadline=$((SECONDS + WAIT_SECS))
while ! deck_ready; do
	if [ "$SECONDS" -ge "$deadline" ]; then
		echo "wait-for-streamdeck: no accessible Elgato deck after ${WAIT_SECS}s, starting OpenDeck anyway" >&2
		exit 0
	fi
	sleep 1
done
exit 0