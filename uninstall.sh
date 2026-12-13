#!/bin/bash
# SPDX-License-Identifier: MIT
#
# Remove usb-wake-fix and restore the distro's power/control=auto policy.

set -euo pipefail

die() { echo "uninstall.sh: $*" >&2; exit 1; }

if [[ -z ${PREFIX:-} && ${EUID:-$(id -u)} -ne 0 ]]; then
    die "must be run as root (sudo ./uninstall.sh)"
fi

prefix=${PREFIX:-}

if [[ -z $prefix ]] && command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now usb-wake-fix.service 2>/dev/null || true
fi

# Give the controller back to the distro's autosuspend rule.
if [[ -x "$prefix/etc/usb-wake-fix/usb-wake-fix" ]]; then
    USB_WAKE_FIX_MODE=restore "$prefix/etc/usb-wake-fix/usb-wake-fix" sync || true
fi

rm -f "$prefix/etc/udev/rules.d/99-usb-wake-fix.rules"
rm -f "$prefix/etc/systemd/system-sleep/90-usb-wake-fix"
rm -f "$prefix/etc/systemd/system/usb-wake-fix.service"
rm -rf "$prefix/etc/usb-wake-fix"

if [[ -z $prefix ]]; then
    systemctl daemon-reload
    command -v udevadm >/dev/null 2>&1 && udevadm control --reload-rules
fi

echo "Removed usb-wake-fix."
