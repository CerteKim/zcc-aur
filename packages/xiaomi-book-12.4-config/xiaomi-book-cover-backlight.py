#!/usr/bin/env python3
"""Zero-polling daemon that disables the Xiaomi Book S 12.4 cover USB port
(SINO WEALTH 2717:5032) while the display backlight is off, turning off the
keyboard backlight on lock screen / DPMS off.

Uses the root-hub port's hardware `disable` attribute (1=off, 0=on) rather than
USB runtime autosuspend because 2717:5032 floods -EOVERFLOW (-75) and kills the
touchpad when resuming from runtime suspend without a port reset, whereas
USB_QUIRK_RESET_RESUME disables autosuspend while usbhid is open.
"""
import os
import select
import sys
from pathlib import Path

BL_DIR = Path(os.environ.get("BACKLIGHT_DIR", "/sys/class/backlight/backlight"))
FALLBACK_PORT = Path("/sys/bus/usb/devices/usb1/1-0:1.0/usb1-port2/disable")
VID = "2717"
PID = "5032"

_cached_port: Path | None = None


def read_text(p: Path) -> str | None:
    try:
        return p.read_text().strip()
    except OSError:
        return None


def is_screen_on() -> bool:
    br = read_text(BL_DIR / "actual_brightness")
    if br is None:
        br = read_text(BL_DIR / "brightness")
    if br is not None:
        try:
            if int(br) <= 0:
                return False
        except ValueError:
            pass
    bp = read_text(BL_DIR / "bl_power")
    if bp is not None:
        try:
            if int(bp) != 0:
                return False
        except ValueError:
            pass
    return True


def resolve_port_disable() -> Path | None:
    global _cached_port
    usb_root = Path("/sys/bus/usb/devices")
    try:
        for entry in usb_root.iterdir():
            if ":" in entry.name or not (entry / "idVendor").is_file():
                continue
            if read_text(entry / "idVendor") == VID and read_text(entry / "idProduct") == PID:
                parts = entry.name.split("-")
                if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
                    bus, port = parts
                    cand = usb_root / f"usb{bus}" / f"{bus}-0:1.0" / f"usb{bus}-port{port}" / "disable"
                    if cand.exists():
                        _cached_port = cand
                        return cand
    except OSError:
        pass
    if _cached_port is not None and _cached_port.exists():
        return _cached_port
    if FALLBACK_PORT.exists():
        _cached_port = FALLBACK_PORT
        return FALLBACK_PORT
    return None


def set_port_disabled(disabled: bool) -> None:
    port = resolve_port_disable()
    if port is None:
        return
    want = "1" if disabled else "0"
    if read_text(port) == want:
        return
    try:
        port.write_text(want + "\n")
        print(f"xiaomi-book-cover-backlight: {port} -> {want}", flush=True)
    except OSError as e:
        print(f"xiaomi-book-cover-backlight: failed writing {want} to {port}: {e}",
              file=sys.stderr, flush=True)


def main() -> None:
    if len(sys.argv) > 1 and sys.argv[1] == "--enable":
        set_port_disabled(False)
        return

    # Cache port path while the cover is attached before syncing initial state.
    resolve_port_disable()
    set_port_disabled(not is_screen_on())

    notify_path = BL_DIR / "actual_brightness"
    fd = os.open(notify_path, os.O_RDONLY)
    try:
        os.read(fd, 64)
        poller = select.poll()
        poller.register(fd, select.POLLPRI | select.POLLERR)
        while True:
            events = poller.poll()
            for _, _ in events:
                os.lseek(fd, 0, os.SEEK_SET)
                os.read(fd, 64)
            set_port_disabled(not is_screen_on())
    finally:
        os.close(fd)
        set_port_disabled(False)


if __name__ == "__main__":
    main()
