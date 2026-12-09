#!/bin/sh
# systemd-sleep hook: re-bind the Himax HIMX1234 touchscreen after a resume.
#
# On every resume i2c_hid's resume callback NAKs SET_POWER(PWR_ON), so
# i2c_hid_core_pm_resume() returns -ENXIO and the controller is left parked.
# The device stays bound, which is why neither the driver core nor the udev
# rule that handles the boot case ever touches it again:
#
#   i2c_hid_of 0-004f: failed to change power setting.
#   i2c_hid_of 0-004f: PM: dpm_run_callback(): i2c_hid_core_pm_resume [i2c_hid] returns -6
#   i2c_hid_of 0-004f: PM: failed to resume async: error -6
#
# An unbind followed by a bind is the only sequence this controller reliably
# answers on: it drops LDO4_C/LDO12_E, and the probe that follows is a cold
# power cycle -- exactly what the boot-time helper does for the first probe.
# The pen policy daemon (ra9530-charge-policy) re-resolves the stylus input
# node every tick precisely because a HID re-probe hands it a new one, so it
# picks the new node up instead of writing to a dead one.
#
# Installed as /usr/lib/systemd/system-sleep/90-xiaomi-touchscreen-rebind.sh;
# systemd-sleep runs it synchronously with "pre" and "post", so only act on
# "post".  The timeout keeps a dead controller from holding the resume open.
set -u

[ "${1:-}" = post ] || exit 0

# systemd-sleep 的 hook 环境里 PATH 不保证，用绝对路径；timeout 只是兜底，
# 正常情况第一次 bind 就成功，整个 hook 只有几十毫秒。
exec /usr/bin/timeout 20 /usr/local/bin/xiaomi-touchscreen-bind.sh --rebind
