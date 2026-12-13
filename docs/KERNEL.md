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

That is the correct trade-off for an idle, empty port. It is wrong while a
hub/dock is attached and the PHY fails to enter L2.

## A proper driver fix

A minimal fix is to abort *runtime* suspend (not system suspend) when the
PHY check fails, then let the RPM core retry later. The controller stays
active, which is exactly what the userspace workaround does, but the kernel
can make the decision based on the real PHY state.

Sketch (not tested, not shipped by this repo):

```c
static int dwc3_qcom_suspend(struct dwc3_qcom *qcom, bool wakeup, bool runtime)
{
        ...
        for (i = 0; i < qcom->num_ports; i++) {
                val = readl(qcom->qscratch_base + pwr_evnt_irq_stat_reg[i]);
                if (!(val & PWR_EVNT_LPM_IN_L2_MASK)) {
                        dev_err(qcom->dev, "port-%d HS-PHY not in L2\n", i + 1);
                        l2_failed = true;
                }
        }
        if (l2_failed && runtime)
                return -EBUSY;
        ...
}
```

The caller must roll back the already-suspended DWC3 core when the glue
suspend returns an error:

```c
static int dwc3_qcom_runtime_suspend(struct device *dev)
{
        ...
        ret = dwc3_runtime_suspend(&qcom->dwc);
        if (ret)
                return ret;

        ret = dwc3_qcom_suspend(qcom, true, true);
        if (ret) {
                dwc3_runtime_resume(&qcom->dwc);
                return ret;
        }
        return 0;
}
```

System suspend keeps the existing "log and continue" behaviour: aborting a
whole system suspend because one USB port did not enter L2 would be worse.

Another option is a device-tree quirk that keeps `power/control` at `on`
for this board, or a driver check of the actual HS-PHY state in
`dwc3_qcom_runtime_idle()`. Either way, the policy decision belongs in the
kernel instead of a userspace udev rule.

## Reporting upstream

Useful search terms:

- `dwc3-qcom "HS-PHY not in L2"`
- `dwc3_qcom_suspend PWR_EVNT_LPM_IN_L2_MASK`
- SM8550/QCS8550 dwc3 runtime suspend USB dead after resume
