# Test-only 7.2.6 backport

```text
0633-usb-dwc3-qcom-dont-runtime-suspend-under-live-xhci.patch
```

This is the same fix as [../README.md](../README.md), backported to Armada's
7.2.6 kernel. It passes an explicit `runtime` argument instead of using
`PMSG_IS_AUTO()`, because v7.2.6 does not have the upstream PM refactor.

**Do not send this one upstream.** Its only purpose is to let you verify the
behavior on the RP6 before posting the real patch.

## Apply to an Armada kernel build

```bash
git clone https://github.com/armada-os/armada
cd armada

cp /path/to/0633-usb-dwc3-qcom-dont-runtime-suspend-under-live-xhci.patch \
   packages/kernel/patches/
```

Then add this line to `packages/kernel/patches/series`, at the end of the
kernel patch list and before the `# ============== Build host tools ==============`
section:

```text
0633-usb-dwc3-qcom-dont-runtime-suspend-under-live-xhci.patch
```

Build the kernel with the project's usual kernel build target. The package
uses `packages/kernel/build.sh`, `BASE.env` (`VERSION=7.2.6`) and
`scripts/build-kernel.sh`; see the Armada build documentation for the exact
container or host command.

## Test

1. Remove the userspace workaround if it is installed:

   ```bash
   sudo /path/to/rp6-usb-wake-fix/uninstall.sh
   ```

2. Boot the patched kernel and confirm the controller is back on autosuspend:

   ```bash
   cat /sys/devices/platform/soc@0/a600000.usb/power/control   # auto
   cat /sys/devices/platform/soc@0/a600000.usb/power/autosuspend_delay_ms
   ```

3. Attach the device or hub that reproduced the failure.
4. Suspend and resume at least three times.
5. After each resume:

   ```bash
   lsusb
   dmesg | grep 'HS-PHY not in L2'
   cat /sys/devices/platform/soc@0/a600000.usb/power/runtime_status
   cat /sys/devices/platform/soc@0/a600000.usb/xhci-hcd.*/power/runtime_status
   ```

Expected with the patch:

- the port keeps working after every resume;
- the glue stays `active` instead of runtime-suspending while the xHCI child
  is active;
- `dmesg | grep 'HS-PHY not in L2'` does not grow;
- `power/control` stays `auto` the whole time.

If the port still dies, capture the full `dmesg` around the resume and do not
send the upstream patch.

## Roll back

Keep the previous kernel deployment so you can use `rpm-ostree rollback` (or
the equivalent Armada update rollback) if the patched kernel does not boot or
the port gets worse.
