# MSI Katana Fan

An Omarchy Quattro bar widget for MSI laptop cooling. It displays two fan
tachometer channels and CPU/GPU temperatures when the corresponding drivers
expose them. It controls the cooling modes and Cooler Boost exposed by
[msi-ec](https://github.com/MControlSuite/msi-ec).

![Fan with CPU and GPU curve editors](preview.png)

## Install

Requires Omarchy Quattro, Python 3 and Polkit with a graphical authentication
agent. RPM uses `msi_wmi_platform`; the cooling modes need `msi-ec`, which this
repository builds itself: the Katana driver sources are in `driver/`. Fan shows
only the cooling modes advertised by the driver. Cooler Boost is shown when its
control exists. Availability varies by MSI model, firmware and kernel. Missing
readings appear as dashes.

GPU temperature uses the MSI EC reading first. If it is missing or zero, the unprivileged widget poll can query an already-active NVIDIA GPU via `nvidia-smi`. If neither source yields a reading, the widget shows a dash.

```bash
omarchy plugin add https://github.com/AmirAdelevich/omarchy-fan --enable
bash ~/.config/omarchy/plugins/io.github.amiradelevich.fan/setup.sh
```

`setup.sh` builds the driver with DKMS for the running kernel, installs the
helper into `/usr/local/libexec/omarchy-fan`, and enables `ec_sys` with write
support (saved in `/etc/modprobe.d` and `/etc/modules-load.d` so it survives a
reboot). It asks for your password once; `setup.sh status` reports what is ready
without one, and `--remove` takes the helper and the `ec_sys` settings back out.

When something is missing the panel shows a **Set up** button that runs the same
script, so nothing has to be configured from outside the plugin.

Open Fan from the bar. Live metrics run as your user. Mode changes and curve
operations invoke the installed helper through `pkexec`, which prompts for
authentication through your system. Repeat `setup.sh` after updating the plugin
so the installed helper matches.

## Fan curves

Curve editing was tested on MSI Katana 17 B12VFK with EC firmware
`17L5EMS2.115`. The helper checks both identifiers before accessing the EC.
The six temperature breakpoints come from the firmware. Edit the six duty
values per curve, then apply to enter Advanced. The first apply saves the
original duty tables in `/var/lib/omarchy-fan/original.json`. Restore returns
to those tables and selects Auto.

The EC computes fan duty from those tables whatever the mode byte says, so a
mode change alone does not drop an applied curve: Auto and Silent would keep
the fans running exactly as the custom curve asks. Selecting Auto or Silent
therefore writes the original tables back before switching, and Advanced leaves
the current tables alone. That is why Silent looks broken on a machine where a
quiet curve was never restored.

The curve editor needs the kernel's `ec_sys` driver with write support and
debugfs at `/sys/kernel/debug`. `setup.sh` loads the module with
`write_support=1` and keeps the setting in `/etc/modprobe.d/ec_sys.conf` and
`/etc/modules-load.d/ec_sys.conf`, so it survives a reboot; without it the
panel shows a **Set up** button instead of an error. The Katana EC layout is
documented by [GhostDeck](https://github.com/wygodad/ghostdeck/issues/125).

## Restore settings at boot

Fan remembers the last selected mode, Cooler Boost state and both applied
curves. Install and enable the optional systemd service to restore them at
boot. The MSI driver and, for curve editing, writable `ec_sys` must already
be configured to load at boot.

```bash
sudo install -Dm644 "$HOME/.config/omarchy/plugins/io.github.amiradelevich.fan/omarchy-fan-restore.service" /etc/systemd/system/omarchy-fan-restore.service
sudo systemctl daemon-reload
sudo systemctl enable omarchy-fan-restore.service
```

Choose the desired mode in Fan and apply both curves once to save them.
Mode changes preserve the saved curves. Restore original curves replaces
the saved curves with the original tables and selects Auto.

## Remove

If you applied a custom curve, use Restore in Fan before removal. If you
enabled boot restoration, disable `omarchy-fan-restore.service` and remove
its unit file from `/etc/systemd/system` before removing the helper.

```bash
omarchy plugin remove io.github.amiradelevich.fan
bash ~/.config/omarchy/plugins/io.github.amiradelevich.fan/setup.sh --remove
```

If the plugin directory is already gone, remove the helper and the `ec_sys`
settings by hand: `sudo rm /usr/local/libexec/omarchy-fan
/etc/modprobe.d/ec_sys.conf /etc/modules-load.d/ec_sys.conf`.

The saved original tables remain in `/var/lib/omarchy-fan` for recovery.

## License

MIT.
