#!/bin/bash
# SPDX-License-Identifier: MIT
#
# Collect the information needed to confirm the dwc3 HS-PHY L2 failure.
# Read-only; safe to run as a normal user.

set -uo pipefail

model=$(tr -d '\0' < /sys/firmware/devicetree/base/model 2>/dev/null || true)
helper=/etc/usb-wake-fix/usb-wake-fix

hr() { printf '%s\n' '----------------------------------------------------------------------'; }

echo "usb-wake-fix diagnostic report"
echo "date:    $(date -Is)"
echo "kernel:  $(uname -srm)"
echo "model:   ${model:-unknown}"
echo "cmdline: $(cat /proc/cmdline 2>/dev/null)"
echo "distro:  $(. /etc/os-release 2>/dev/null && printf '%s %s' "$NAME" "$VERSION_ID")"

hr
echo "dwc3-qcom controllers"
for dev in /sys/bus/platform/devices/*.usb; do
    [[ -e $dev/driver ]] || continue
    driver=$(basename "$(readlink -f "$dev/driver" 2>/dev/null)") || continue
    [[ $driver == dwc3-qcom ]] || continue
    printf '%s\n' "$dev"
    for attr in power/control power/runtime_status power/runtime_suspended_time \
                power/autosuspend_delay_ms power/wakeup; do
        printf '  %-32s %s\n' "$attr" "$(cat "$dev/$attr" 2>/dev/null)"
    done
done

hr
echo "USB devices"
if command -v lsusb >/dev/null 2>&1; then
    lsusb
else
    for d in /sys/bus/usb/devices/*; do
        [[ -e $d/idVendor ]] || continue
        printf '%s %s:%s %s\n' "${d##*/}" \
            "$(cat "$d/idVendor" 2>/dev/null)" \
            "$(cat "$d/idProduct" 2>/dev/null)" \
            "$(cat "$d/product" 2>/dev/null)"
    done
fi

hr
echo "kernel USB / PM messages (this boot, last 120)"
journalctl -k -b --no-pager 2>/dev/null \
    | grep -iE 'dwc3|xhci|HS-PHY|USB disconnect|usb [0-9]+-[0-9.]+:.*(reset|error|fail)|PM: suspend' \
    | tail -n 120 \
    || echo "(journalctl unavailable)"

hr
echo "HS-PHY L2 warnings (this boot)"
count=$(journalctl -k -b --no-pager 2>/dev/null | grep -c 'HS-PHY not in L2' || true)
printf '%s\n' "${count:-0}"

hr
echo "relevant udev rules"
shopt -s nullglob
rule_files=(/usr/lib/udev/rules.d/*usb*autosuspend* /etc/udev/rules.d/*usb*)
if (( ${#rule_files[@]} )); then
    grep -Hn . "${rule_files[@]}" 2>/dev/null
else
    echo "(none)"
fi

hr
if [[ -x $helper ]]; then
    echo "installed helper status"
    "$helper" status 2>&1
else
    echo "helper: not installed at $helper"
fi
