#!/bin/bash
# SPDX-License-Identifier: MIT
#
# Install usb-wake-fix. Only /etc is used, so this survives rpm-ostree/bootc
# image updates (the root filesystem is read-only).
#
#   sudo ./install.sh
#
# PREFIX=/tmp/stage ./install.sh installs into a staging tree and skips
# systemctl/udevadm. Useful for packaging and tests.

set -euo pipefail

die() { echo "install.sh: $*" >&2; exit 1; }

if [[ -z ${PREFIX:-} && ${EUID:-$(id -u)} -ne 0 ]]; then
    die "must be run as root (sudo ./install.sh)"
fi

src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
prefix=${PREFIX:-}

install -Dm755 "$src/usb-wake-fix" "$prefix/etc/usb-wake-fix/usb-wake-fix"
install -Dm644 "$src/udev/99-usb-wake-fix.rules" "$prefix/etc/udev/rules.d/99-usb-wake-fix.rules"
install -Dm755 "$src/sleep/90-usb-wake-fix" "$prefix/etc/systemd/system-sleep/90-usb-wake-fix"
install -Dm644 "$src/systemd/usb-wake-fix.service" "$prefix/etc/systemd/system/usb-wake-fix.service"

if [[ -n $prefix ]]; then
    echo "Staged install under $prefix (systemctl/udevadm skipped)."
    exit 0
fi

command -v systemctl >/dev/null 2>&1 || die "systemctl not found"
command -v udevadm >/dev/null 2>&1 || die "udevadm not found"

systemctl daemon-reload
systemctl enable usb-wake-fix.service
systemctl restart usb-wake-fix.service

udevadm control --reload-rules
udevadm trigger --action=change --subsystem-match=platform --sysname-match='*.usb' || true
udevadm trigger --action=change --subsystem-match=usb || true

/etc/usb-wake-fix/usb-wake-fix sync || true

echo
echo "Installed. Current state:"
/etc/usb-wake-fix/usb-wake-fix status || true
echo
echo "Suspend and resume, then check:"
echo "  /etc/usb-wake-fix/usb-wake-fix status"
echo "  dmesg | grep 'HS-PHY not in L2'"
