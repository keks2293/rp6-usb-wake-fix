# rp6-usb-wake-fix

Keep USB working after resume on Qualcomm SM8550/QCS8550 handhelds, tested on
the **Retroid Pocket 6** running **Armada OS**.

The workaround stops the `dwc3-qcom` USB controller from entering its broken
runtime-autosuspend path. The real bug is in the kernel; see
[docs/KERNEL.md](docs/KERNEL.md).

## Symptom

- A USB keyboard, mouse, dock or SSD stops working after waking from sleep.
- It may work for a few seconds after resume and then die.
- Replugging sometimes helps; otherwise only a reboot recovers the port.
- The kernel log shows:

```text
dwc3-qcom a600000.usb: port-1 HS-PHY not in L2
```

On the affected unit the warning appeared 6 seconds after every resume,
matching the 5-second runtime-autosuspend delay:

```text
18:58:41  PM: suspend exit
18:58:47  dwc3-qcom a600000.usb: port-1 HS-PHY not in L2
```

## Root cause

Armada OS enables runtime autosuspend for the `dwc3-qcom` glue device to save
power (`/usr/lib/udev/rules.d/60-armada-usb-autosuspend.rules`). That
overrides a deliberate driver policy: `dwc3_core_probe()` calls
`pm_runtime_forbid()` on the glue, and xHCI keeps its own runtime PM off
(`xhci_plat_probe()` forbids it and expects userspace to opt in).

The result is a half-enabled power chain. Five seconds after resume the glue
runtime-suspends while the xHCI host controller is still active. The bus is
therefore in U0, the HS PHY cannot enter L2, and the glue disables the USB
clocks and the interconnect anyway. The hub and all attached devices drop off.

`dwc3_qcom_suspend()` notices the bad state but only logs it and continues:

```c
if (!(val & PWR_EVNT_LPM_IN_L2_MASK))
        dev_err(qcom->dev, "port-%d HS-PHY not in L2\n", i + 1);
...
clk_bulk_disable_unprepare(qcom->num_clocks, qcom->clks);
```

## Do I need a kernel patch?

**No, not to get USB working again.** Keeping the glue at
`power/control=on` restores the driver's default and prevents the broken
runtime suspend. The trade-off is that the controller keeps its USB-to-DDR
interconnect vote while active, which costs some idle power.

A kernel patch is the better long-term fix because it makes the driver safe
even when userspace enables runtime PM: refuse the suspend while xHCI is
active, and abort it if the HS-PHY still fails to enter L2. That fixes the
problem for every distro and every board using this glue driver. See
[docs/KERNEL.md](docs/KERNEL.md) for the analysis and [kernel/](kernel/) for
the proposed patch.

### Upstream status (December 2026)

**Nobody has fixed this exact case upstream yet.** `torvalds/linux` still logs
the warning and runtime-suspends the controller anyway.

`linux-next` has Qualcomm's PM refactor (distinguishing runtime from system
suspend) and a change that only checks L2 for a host with wakeup. The RP6 is
exactly a host with wakeup during runtime suspend, so the check still runs and
still continues. There is no patch that refuses runtime suspend while the
xHCI child is active or when the L2 check fails. See
[docs/KERNEL.md](docs/KERNEL.md#upstream-status-2026-12-13) for the commits
and why they do not cover this bug.

The refactor is useful groundwork: it makes the runtime path explicit, so the
patch in [kernel/](kernel/) is straightforward to submit.

A proposed upstream patch is in [kernel/](kernel/README.md). It is
`checkpatch`-clean but has not been hardware-tested yet; that directory has
the recipients, the send command and the test checklist.

## What this repo does

1. A udev rule runs after Armada's autosuspend rule and sets the controller's
   `power/control` to `on`, overriding the bad runtime suspend.
2. A helper re-applies the policy when USB devices are added/removed and after
   system resume.
3. An optional recovery command can unbind/rebind a controller that is already
   stuck, without rebooting.

By default the controller is kept runtime-active all the time. Releasing it
back to `auto` without enabling xHCI runtime PM as well is not safe, so that
mode is intentionally not offered.

## Install

```bash
git clone https://github.com/keks2293/rp6-usb-wake-fix.git
cd rp6-usb-wake-fix
sudo ./install.sh
```

Everything is installed under `/etc`, so it survives immutable
rpm-ostree/bootc image updates:

```text
/etc/usb-wake-fix/usb-wake-fix
/etc/udev/rules.d/99-usb-wake-fix.rules
/etc/systemd/system/usb-wake-fix.service
/etc/systemd/system-sleep/90-usb-wake-fix
```

Check it:

```bash
sudo /etc/usb-wake-fix/usb-wake-fix status
```

Expected:

```text
model: Retroid Pocket 6
mode: on
usb devices: attached
controller: a600000.usb
  power/control:                on
  power/runtime_status:         active
  power/runtime_suspended_time: 0 ms
HS-PHY L2 warnings this boot: 0
```

## Verify

1. Suspend and resume the handheld.
2. Check that USB input and storage still work.
3. Re-run the status command and compare the L2 warning count.
4. `dmesg | grep 'HS-PHY not in L2'` should stop growing after resume.

> A warning logged **during** system suspend is not automatically a failure;
> the important part is that the controller is not runtime-suspended right
> after resume and that the port still works.

## Configuration

Optional `/etc/usb-wake-fix.conf`:

```bash
# on       - controller is always runtime-active (default, most reliable)
# restore  - put the controller back to the distro default (auto)
USB_WAKE_FIX_MODE=on

# Set to 1 to let the resume hook unbind/rebind a controller that is still
# stuck suspended. Disruptive: all USB devices are re-enumerated.
# USB_WAKE_FIX_RECOVER=0
```

The old `attached` mode is rejected: setting the glue back to `auto` while
xHCI is still active is exactly the broken state, and with the port already
dead the hotplug event that would re-apply the policy never arrives. It now
falls back to `on` with a warning.

Apply a change with:

```bash
sudo /etc/usb-wake-fix/usb-wake-fix sync
```

## If USB is already dead

If the controller reports `suspended`:

```bash
sudo /etc/usb-wake-fix/usb-wake-fix recover --rebind
```

If the controller claims to be `active` but the port is still dead, force a
rebind. This disconnects every USB device for a few seconds:

```bash
sudo /etc/usb-wake-fix/usb-wake-fix rebind
```

Without this repo installed, the manual equivalent is:

```bash
echo a600000.usb | sudo tee /sys/bus/platform/drivers/dwc3-qcom/unbind
sleep 1
echo a600000.usb | sudo tee /sys/bus/platform/drivers/dwc3-qcom/bind
```

Do **not** do that if your root filesystem is on a USB drive.

## Uninstall

```bash
sudo ./uninstall.sh
```

This removes the rule/service/helper and restores `power/control=auto`, i.e.
Armada's original power-saving behaviour.

## Diagnostics

```bash
./diagnose.sh
```

It prints the model, controller power state, USB devices, kernel messages,
warning count and the relevant udev rules. Attach that output to a bug report.

## Why not just delete Armada's rule?

`60-armada-usb-autosuspend.rules` exists because an active DWC3 holds a
1 GB/s USB-to-DDR interconnect vote that blocks lower DDR power states. The
intent is valid, but the rule currently enables runtime PM on the glue alone.
To keep that power saving safely, xHCI (and the USB devices) must be allowed
to autosuspend as well, so the bus is actually suspended before the glue is
torn down. Until that policy exists, keeping the glue at `on` is the correct
trade-off.

The proper kernel fix is to refuse runtime suspend while the xHCI child is
active, and to abort it when the PHY did not reach L2; see
[docs/KERNEL.md](docs/KERNEL.md). Once that is in the kernel, this repo is no
longer needed.

## Tested on

| Device | SoC | OS | Kernel | Result |
| --- | --- | --- | --- | --- |
| Retroid Pocket 6 | QCS8550 / SM8550 | Armada 20261109 (Fedora 44 base) | 7.2.6 | Diagnosis reproduced; helper/install tested in a staged install |

Other `dwc3-qcom` handhelds may be affected. Please open an issue with the
output of `./diagnose.sh` if you test it on another device.

## License

MIT. See [LICENSE](LICENSE).
