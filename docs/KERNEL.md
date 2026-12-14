# The kernel-side bug

`usb-wake-fix` is a userspace workaround. The underlying problem is in
`drivers/usb/dwc3/dwc3-qcom.c`.

## What happens

`dwc3_qcom_suspend()` is used for both system suspend and runtime
autosuspend. Before it disables the clocks and the USB-to-DDR interconnect,
it checks whether every USB2 port's HS PHY has entered L2:

```c
for (i = 0; i < qcom->num_ports; i++) {
        val = readl(qcom->qscratch_base + pwr_evnt_irq_stat_reg[i]);
        if (!(val & PWR_EVNT_LPM_IN_L2_MASK))
                dev_err(qcom->dev, "port-%d HS-PHY not in L2\n", i + 1);
}
clk_bulk_disable_unprepare(qcom->num_clocks, qcom->clks);
```

On the Retroid Pocket 6 (QCS8550/SM8550) the PHY is *not* in L2 when the
controller is runtime-suspended a few seconds after resume. The driver logs
the error and suspends anyway. The controller is now in a state where the
port cannot be brought back, so the port appears dead until the controller
is rebound or the machine reboots.

## Why it is easy to trigger

Armada OS ships `/usr/lib/udev/rules.d/60-armada-usb-autosuspend.rules`:

```
ACTION=="add|bind", SUBSYSTEM=="platform", KERNEL=="*.usb", DRIVERS=="dwc3-qcom", ATTR{power/control}="auto"
```

The comment explains the reason: an active DWC3 holds a 1 GB/s USB-to-DDR
interconnect vote in the sleep set and blocks DDR low-power tiers. So the
controller is allowed to runtime-suspend after the default 5 s delay.

The intent (drop the interconnect vote when the port is idle) is reasonable,
but the rule only enables runtime PM on the parent glue. That leaves the
xHCI child active, so the bus never suspends.

### The rule overrides a driver policy

This is the part that makes it a real bug rather than just a bad tuning
choice. In this kernel the glue is *not* meant to runtime-suspend by
default:

- `dwc3_core_probe()` calls `pm_runtime_forbid(dev)` on the glue device
  (`drivers/usb/dwc3/core.c`). The qcom glue probe never calls
  `pm_runtime_allow()`; only remove does. So the device boots with
  `power/control=on` and the 5 s autosuspend timer is suppressed.
- Writing `auto` to `power/control` calls `pm_runtime_allow()`
  (`drivers/base/power/sysfs.c`), which cancels that forbid. The Armada
  rule does exactly this at `add|bind`.
- `xhci_plat_probe()` also calls `pm_runtime_forbid()` on the xHCI child
  (`drivers/usb/host/xhci-plat.c`). The host controller therefore never
  runtime-suspends and never suspends the bus, so the HS-PHY cannot enter
  L2 at all.
- The glue's 5 s timer is independent of the xHCI child. Because the child
  is runtime-forbidden, it does not hold the glue's `child_count` in a way
  that would block the parent in `rpm_check_suspend_allowed()`.

So `power/control=auto` does not "let an idle controller save power". It
runs a runtime-PM transition the driver explicitly disabled, with the bus
still active.

Evidence from the journal (boot ending 2026-12-13 21:31):

```
[ 6762.908050] PM: suspend entry (s2idle)
[ 6769.777683] PM: suspend exit
[ 6775.737464] dwc3-qcom a600000.usb: port-1 HS-PHY not in L2
21:16:41        usb 1-1.4: USB disconnect, device number 4
21:16:41        usb 1-1.4.2/1-1.4.4/1-1.4.5: USB disconnect
```

The warning lands 5.96 s after resume - the 5000 ms autosuspend delay plus
overhead - and the external hub and all its children disappear in the same
second. During system suspend the same warning is harmless, and the boot
time warning is harmless too (the glue is resumed when the xHCI child
probes a few seconds later).

Consequences for the patch:

- The primary guard is `!pm_runtime_status_suspended(&qcom->dwc.xhci->dev)`
  in `dwc3_qcom_runtime_suspend()`: the glue must never be torn down under a
  live host controller.
- Runtime PM is always "wakeup enabled" (`dwc3_qcom_wakeup_enabled()`
  returns true for `PMSG_IS_AUTO`), so the L2 check still runs on the RP6
  even though its glue has no `wakeup-source` property. The L2 `-EBUSY`
  abort is the fallback for the case where xHCI is suspended but the PHY
  still failed to enter L2.
- The commit message says that runtime PM is enabled by userspace
  (`power/control=auto`), it does not claim that this happens by default.
  Upstream added `pm_runtime_forbid()` deliberately.

## A proper driver fix

There are two layers to fix.

**1. Config/policy.** Do not enable runtime PM on the glue while xHCI is
left at its default `on`. For the RP6 the safe setting is `power/control=on`
on the glue, which is what this repository's userspace helper does. Armada's
rule can only keep `auto` if it also enables autosuspend for the xHCI child
and the USB devices, so the whole chain is idle before the glue is torn
down.

**2. Kernel safety net.** The glue must refuse to tear down the clocks while
the xHCI child is still active. If xHCI *is* suspended but the PHY still did
not reach L2, the runtime suspend must also be aborted.

The upstream patch in [../kernel/](../kernel/) implements both:

```c
static int dwc3_qcom_runtime_suspend(struct device *dev)
{
        struct dwc3 *dwc = dev_get_drvdata(dev);
        struct dwc3_qcom *qcom = to_dwc3_qcom(dwc);
        int ret;

        if (dwc->current_dr_role == DWC3_GCTL_PRTCAP_HOST &&
            (!dwc->xhci || !pm_runtime_status_suspended(&dwc->xhci->dev)))
                return -EBUSY;

        ret = dwc3_runtime_suspend(&qcom->dwc);
        if (ret)
                return ret;

        ret = dwc3_qcom_suspend(qcom, PMSG_AUTO_SUSPEND);
        if (ret) {
                int rollback = dwc3_runtime_resume(&qcom->dwc);

                if (rollback)
                        dev_err(dev, "failed to resume DWC3 core: %d\n",
                                rollback);
        }

        return ret;
}
```

`dwc3_qcom_suspend()` keeps the existing L2 check but now records the
failure and returns `-EBUSY` for the runtime path before disabling the
clocks:

```c
if (l2_failed && PMSG_IS_AUTO(msg))
        return -EBUSY;
```

Both errors are transient for the PM core: the device stays active,
`runtime_error` is not set, and a later autosuspend can succeed.

System suspend keeps the existing "log and continue" behaviour: aborting a
whole system suspend because one USB port did not enter L2 would be worse.

If a board deliberately wants the glue to runtime-suspend, it must also
enable runtime PM for xHCI (and let the USB tree autosuspend). The driver
guard then allows the chain to work in the right order.

## Upstream status (2026-12-13)

Checked `torvalds/master`, `linux-next`, the USB tree and the mailing-list
archives. There is **no upstream fix for this case yet**. Mainline still has
the unconditional check, logs the error and continues into suspend.

These dwc3-qcom changes are in `linux-next` but not yet in mainline:

| Commit | Subject | Effect on this bug |
| --- | --- | --- |
| `b8a269b6` | Distinguish PM and runtime suspend/resume paths (Faisal Hassan, Qualcomm) | Groundwork only. Passes `pm_message_t` and uses `PMSG_IS_AUTO()`; no behaviour change. |
| `b39754cc` | Check for L2 only when suspending a host with wakeup (Fabricio Akio) | Removes false warnings in peripheral mode. Does not help the RP6: runtime PM always counts as wakeup, and the RP6 is a host, so the check still runs. |
| `d68a0893` | check for hcd in `dwc3_qcom_read_usb2_speed` (Prashanth K) | Prevents the oops when xHCI probe already failed; does not keep the port alive. |
| `a6c9063e` | Disarm wakeup IRQs on system suspend without wakeup (Faisal Hassan) | System-suspend IRQ bookkeeping only. |

The DP-only / UTMI PIPE / xHCI-reset series (Joonhoe Kim, Filippo Falezza,
Prashanth K) that Armada carries as patches 0627-0632 fixes the AYN Thor
failure with a 4-lane DisplayPort sink (Armada issue #959). That is a
different failure: the combo PHY stays in DP-only mode, `usb_init_count` is
mismatched and `dwc3_qcom_pm_resume` returns `-110`. None of those patches
touch the runtime-autosuspend path.

Armada's autosuspend rule is intentional. Commit `98d8f537` ("only
autosuspend the DWC3 controller, not whole USB tree") keeps the controller
autosuspended so it drops its 1 GB/s USB-to-DDR interconnect vote when the
port is idle. The intent is reasonable, but the rule only enables the parent
glue. That is the trigger for this bug, because the driver explicitly keeps
the glue runtime-PM-forbidden by default and xHCI runtime PM stays off.

What is missing upstream is still the safety fix: return an error from
`dwc3_qcom_runtime_suspend()` while the xHCI child is active, and from
`dwc3_qcom_suspend()` for the runtime path when the L2 check fails. The
`PMSG_IS_AUTO()` refactor above makes that patch straightforward to write
and test. The proposed patch is in [../kernel/](../kernel/).

## Reporting upstream

Useful search terms:

- `dwc3-qcom "HS-PHY not in L2"`
- `dwc3_qcom_suspend PWR_EVNT_LPM_IN_L2_MASK`
- SM8550/QCS8550 dwc3 runtime suspend USB dead after resume
