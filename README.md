# MSI Katana Fan

An Omarchy Quattro bar widget for MSI laptop cooling. It displays two fan
tachometer channels and CPU/GPU temperatures when the corresponding drivers
expose them. It controls the cooling modes and Cooler Boost exposed by
[msi-ec](https://github.com/MControlSuite/msi-ec).

![Fan with CPU and GPU curve editors](preview.png)

## Install

Requires Omarchy Quattro, Python 3, Polkit with a graphical authentication agent,
and a working `msi-ec` driver for mode control. RPM uses `msi_wmi_platform`.
Fan shows only the cooling modes advertised by the driver. Cooler Boost is
shown when its control exists. Availability varies by MSI model, firmware and
kernel. Missing readings appear as dashes.

GPU temperature uses the MSI EC reading first. If it is missing or zero, the unprivileged widget poll can query an already-active NVIDIA GPU via `nvidia-smi`. If neither source yields a reading, the widget shows a dash.

Check whether your driver exposes controls with
`cat /sys/devices/platform/msi-ec/available_fan_modes`.

```bash
omarchy plugin add https://github.com/AmirAdelevich/omarchy-fan --enable
sudo install -D -o root -g root -m 0755 \
  "$HOME/.config/omarchy/plugins/io.github.amiradelevich.fan/fan" \
  /usr/local/libexec/omarchy-fan
```

Open Fan from the bar. Live metrics run as your user. Mode changes and curve
operations invoke the installed helper through `pkexec`, which prompts for
authentication through your system. Repeat the helper installation after
updating the plugin.

## Fan curves

Curve editing was tested on MSI Katana 17 B12VFK with EC firmware
`17L5EMS2.115`. The helper checks both identifiers before accessing the EC.
The six temperature breakpoints come from the firmware. Edit the six duty
values per curve, then apply to enter Advanced. The first apply saves the
original duty tables in `/var/lib/omarchy-fan/original.json`. Restore returns
to those tables and selects Auto.

The optional curve editor requires the kernel's `ec_sys` driver with write
support and debugfs mounted at `/sys/kernel/debug`. If you need the editor on
the supported model, load the module with
`sudo modprobe ec_sys write_support=1`. If the module is already loaded in
read-only mode, this command does not change its configuration. The plugin
does not install or replace kernel drivers. The Katana EC layout is documented
by [GhostDeck](https://github.com/wygodad/ghostdeck/issues/125).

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
sudo rm /usr/local/libexec/omarchy-fan
```

The saved original tables remain in `/var/lib/omarchy-fan` for recovery.

## License

MIT.
