# Upstream kernel patch

Proposed mainline fix for the `dwc3-qcom` runtime-suspend bug described in
[../docs/KERNEL.md](../docs/KERNEL.md).

```text
0001-usb-dwc3-qcom-dont-runtime-suspend-under-live-xhci.patch
```

- Author: Ruslan Mitkov `<rusmitkov@gmail.com>`
- Base: `gregkh/usb.git`, branch `usb-next`, commit `07c25043b`
  ("xhci: dbc: advance transfer ring dequeue pointer")

## What it changes

The glue disables the USB clocks and the USB-to-DDR interconnect on runtime
suspend. That is only safe after the xHCI child has suspended the bus.

The patch adds two guards:

1. `dwc3_qcom_runtime_suspend()` returns `-EBUSY` while the xHCI platform
   device is not runtime-suspended. This is the primary fix: udev rules (for
   example Armada's) can set `power/control=auto` on the glue alone, while
   xHCI keeps its default runtime PM disabled.
2. If xHCI is suspended but the HS-PHY still did not enter L2,
   `dwc3_qcom_suspend()` aborts the runtime suspend before touching the
   clocks, and the caller rolls `dwc3_runtime_suspend()` back.

Both return `-EBUSY`, which the PM core treats as transient: the glue stays
active, `runtime_error` is not set, and a later autosuspend can still
succeed.

System suspend keeps the existing log-and-continue behaviour. Failing a whole
system suspend because one USB port did not enter L2 would be worse.

## Status

- `checkpatch.pl --strict`: clean.
- **Not built and not tested on hardware here.** Do not send it until a
  patched kernel has booted on the Retroid Pocket 6 and survived
  suspend/resume.

For testing on Armada's 7.2.6 kernel, use the test-only backport in
[testing/](testing/README.md). It is not for upstream submission.

It is based on `usb-next` because the `dwc3_qcom_suspend()` refactor to
`pm_message_t` / `PMSG_IS_AUTO()` lives there. That refactor is not in
mainline and not in Armada's 7.2.6 kernel, so the 7.2.6 test build needs a
small backport: pass a `bool runtime` argument and use it in place of
`PMSG_IS_AUTO()`.

## Before sending

1. Build a kernel with the patch and boot it on the RP6.
2. Attach the USB device or hub that reproduced the failure.
3. Leave the glue at `power/control=auto` (do not install the userspace
   workaround while testing the kernel patch).
4. Suspend and resume at least three times.
5. Confirm:
   - the port still enumerates after every resume;
   - `dmesg | grep 'HS-PHY not in L2'` does not grow after resume;
   - `power/control` stays `auto` and the glue stays `active`.
6. Keep the boot log and `lsusb` output for the cover letter.

If the port still dies, the patch is wrong for this board. Do not send it.

## Recipients

```text
To: Greg Kroah-Hartman <gregkh@linuxfoundation.org>
To: Thinh Nguyen <Thinh.Nguyen@synopsys.com>
Cc: Bjorn Andersson <andersson@kernel.org>
Cc: Konrad Dybcio <konradybcio@kernel.org>
Cc: Abel Vesa <abelvesa@kernel.org>
Cc: linux-usb@vger.kernel.org
Cc: linux-arm-msm@vger.kernel.org
```

## Send

`git send-email` and `b4` are not installed in this workspace.

```bash
sudo dnf install git-email

git config --global sendemail.smtpServer smtp.gmail.com
git config --global sendemail.smtpServerPort 587
git config --global sendemail.smtpEncryption tls
git config --global sendemail.smtpUser rusmitkov@gmail.com
# Gmail requires an App Password. Do not store your normal password.

git send-email \
  --to='Greg Kroah-Hartman <gregkh@linuxfoundation.org>' \
  --to='Thinh Nguyen <Thinh.Nguyen@synopsys.com>' \
  --cc='Bjorn Andersson <andersson@kernel.org>' \
  --cc='Konrad Dybcio <konradybcio@kernel.org>' \
  --cc='Abel Vesa <abelvesa@kernel.org>' \
  --cc='linux-usb@vger.kernel.org' \
  --cc='linux-arm-msm@vger.kernel.org' \
  0001-usb-dwc3-qcom-dont-runtime-suspend-under-live-xhci.patch
```

`git send-email` prompts for the SMTP password. For Gmail, create an App
Password under Google Account -> Security -> 2-Step Verification -> App
passwords. `git send-email --dry-run` prints the mails without sending.

## After sending

- Watch the `linux-usb` and `linux-arm-msm` archives for replies.
- Reply inline, bottom-posted, plain text, no HTML.
- For v2: update the commit, add a changelog below the `---` line, regenerate
  with `git format-patch -v2 -1`, and send again.
- Add `Reviewed-by` / `Tested-by` tags only when someone actually gives them.
