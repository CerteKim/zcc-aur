#!/bin/bash
# Auto-rotate the greeter's niri output from the SSC accelerometer.
#
# niri has no built-in auto-rotation; the only supported mechanism is to change
# the output transform at runtime:
#
#     niri msg output DSI-1 transform <normal|90|180|270>
#
# driven by the orientation iio-sensor-proxy reports through monitor-sensor.
# The session-side equivalent is niri-rotate.sh from niri-tablet's scripts/;
# the greeter needs its own copy for three reasons:
#
#   * niri spawns this script (spawn-at-startup in niri_overrides.kdl), so it
#     inherits NIRI_SOCKET from niri.  Nothing has to guess the socket path or
#     go through the greeter user's user manager.
#   * no tablet-mode gate: this board exposes no tablet-mode switch, and a
#     greeter is not a user session anyway.
#   * monitor-sensor is restarted whenever it exits.  On a cold boot greetd
#     starts the greeter a second or so before iio-sensor-proxy has opened the
#     SSC accelerometer; ClaimAccelerometer then fails and monitor-sensor
#     quits.  The same happens if polkit will not authorise the claim.  Until
#     a claim succeeds the output simply keeps the transform from
#     niri_overrides.kdl (270), so a failure here is cosmetic, not fatal.
#
# No OSK restart is needed: wvkbd takes its landscape/portrait height from the
# output size it is configured with, and niri reconfigures layer surfaces when
# the transform changes.
#
# Everything runs as the unprivileged greeter user.  If the greeter never
# rotates, look for the reason in
#     journalctl -b -u greetd --no-pager | grep -i 'claim\|sensor'
# (a failing claim is the polkit action net.hadess.SensorProxy.claim-sensor,
# whose allow_active covers the greeter's logind session while it is on the
# active VT).

OUTPUT="${NIRI_ROTATE_OUTPUT:-DSI-1}"

ORIENT=normal

# The accelerometer replays a burst of alternating orientations when it
# settles around the 35 degree threshold (and after resume).  Wait for the
# stream to go quiet, then apply only the final value.  Requires bash's
# fractional `read -t`.
DEBOUNCE=0.35

apply_orientation() {
    case "$ORIENT" in
        bottom-up) niri msg output "$OUTPUT" transform 180 ;;
        right-up)  niri msg output "$OUTPUT" transform 270 ;;
        left-up)   niri msg output "$OUTPUT" transform 90 ;;
        *)         niri msg output "$OUTPUT" transform normal ;;
    esac
}

# monitor-sensor prints the current orientation at startup and after every
# change; both update ORIENT.  Return 0 if the line was an orientation line.
parse_orientation() {
    case "$1" in
        *"orientation changed: normal"*|"=== Has accelerometer (orientation: normal"*)
            ORIENT=normal ;;
        *"orientation changed: bottom-up"*|"=== Has accelerometer (orientation: bottom-up"*)
            ORIENT=bottom-up ;;
        *"orientation changed: right-up"*|"=== Has accelerometer (orientation: right-up"*)
            ORIENT=right-up ;;
        *"orientation changed: left-up"*|"=== Has accelerometer (orientation: left-up"*)
            ORIENT=left-up ;;
        *)
            return 1 ;;
    esac
    return 0
}

# niri runs spawn-at-startup children early; wait for the connector to show up
# (and give up if the IPC socket never answers, e.g. when run by hand outside
# a niri session).
i=0
while ! niri msg outputs 2>/dev/null | grep -q "$OUTPUT"; do
    sleep 0.2
    i=$((i + 1))
    [ "$i" -ge 50 ] && exit 0
done

attempt=0
while :; do
    monitor-sensor | while read -r line; do
        parse_orientation "$line" || continue

        # Drain the rest of the burst, keeping only the final orientation.
        while read -t "$DEBOUNCE" -r line; do
            parse_orientation "$line" || true
        done

        apply_orientation
    done

    # monitor-sensor only exits early when it cannot claim the accelerometer;
    # when iio-sensor-proxy merely goes away it keeps waiting and re-claims.
    attempt=$((attempt + 1))
    if [ "$attempt" -lt 15 ]; then
        sleep 2
    else
        echo "greeter-rotate: no usable accelerometer; retrying in 30s" >&2
        sleep 30
    fi
done
