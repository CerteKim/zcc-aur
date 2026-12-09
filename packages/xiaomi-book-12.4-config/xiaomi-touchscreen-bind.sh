#!/bin/sh
# Bind -- or, with --rebind, re-bind -- the Himax HIMX1234 touch controller
# (HID 4858:121a, i2c client "hid-over-i2c" on QUP0 SE1).
#
# The controller only answers on i2c after its rails have seen an off->on
# edge.  At boot the firmware leaves LDO4_C (vdd) and LDO12_E (vddl) enabled
# with the controller parked, so i2c_hid_of's first probe -- which only finds
# the rails already on -- gets a NAK from the device's address.  The driver
# core maps that to -ENXIO, logs it at dev_dbg ("rejects match") and never
# retries, so the touchscreen stays dead until someone writes to
# /sys/bus/i2c/drivers/i2c_hid_of/bind by hand (which is what used to be done
# after every boot).
#
# Every failed probe powers the rails back down, so the next bind attempt is a
# real power cycle and the controller boots and answers.  Retry a handful of
# times -- that is exactly what the manual bind did.
#
# The same failure happens on every resume: the device is still bound, but
# i2c_hid's resume callback NAKs SET_POWER(PWR_ON), returns -ENXIO and leaves
# the controller parked.  --rebind unbinds first, so the bind that follows is
# the same cold power cycle that cures the boot case; 90-xiaomi-touchscreen-
# rebind.sh (a systemd-sleep hook) calls this mode on every resume.
set -u

# Runs from a systemd unit and from a systemd-sleep hook; both start with a
# minimal environment, so pin a PATH that has modprobe and sleep.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

mode=${1:-bind}

find_client() {
	for d in /sys/bus/i2c/devices/*-*; do
		[ -e "$d/name" ] || continue
		[ "$(cat "$d/name" 2>/dev/null)" = "hid-over-i2c" ] || continue
		printf '%s\n' "$d"
		return 0
	done
	return 1
}

dev=$(find_client) || exit 0
client=$(basename "$dev")

# Already bound: the boot-time caller has nothing to do, the resume hook has to
# cycle the driver to get the rails (and therefore the controller) restarted.
if [ -e "$dev/driver" ]; then
	[ "$mode" = "--rebind" ] || exit 0
	{ echo "$client" > /sys/bus/i2c/drivers/i2c_hid_of/unbind; } 2>/dev/null || true
	i=0
	while [ -e "$dev/driver" ] && [ "$i" -lt 20 ]; do
		sleep 0.1
		i=$((i + 1))
	done
fi

modprobe -q i2c_hid_of 2>/dev/null || true

bind=/sys/bus/i2c/drivers/i2c_hid_of/bind

i=0
while [ "$i" -lt 10 ]; do
	[ -e "$dev/driver" ] && exit 0
	[ -w "$bind" ] && { echo "$client" > "$bind" 2>/dev/null || true; }
	[ -e "$dev/driver" ] && exit 0
	i=$((i + 1))
	sleep 1
done

echo "xiaomi-touchscreen-bind: $client still unbound after 10 attempts" >&2
exit 1
