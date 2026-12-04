#!/usr/bin/env bash
# The panel needs three things it cannot provide itself:
#   * the MSI EC kernel module — this repository ships the Katana driver in
#     driver/ and builds it with DKMS against the running kernel,
#   * the helper in /usr/local/libexec/omarchy-fan, which the panel calls
#     through pkexec for modes and curves,
#   * ec_sys with write support, without which the curve editor has no EC.
#
# bash setup.sh            install what is missing (asks for your password)
# bash setup.sh status     show what is ready, without sudo
# bash setup.sh --remove   drop the ec_sys settings and the helper
#
# The panel runs this same script through pkexec ("Set up" button), so it works
# both ways: as the user it goes through sudo, as root with PKEXEC_UID set it
# works directly.
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
kernel=$(uname -r)
source_dir=/usr/src/msi-ec-0.18.katana1
helper=/usr/local/libexec/omarchy-fan
ec_modprobe=/etc/modprobe.d/ec_sys.conf
ec_modules_load=/etc/modules-load.d/ec_sys.conf
ec_io=/sys/kernel/debug/ec/ec0/io

usage() {
  cat <<'EOF'
Usage:
  bash setup.sh            build the driver, install the helper, enable ec_sys
  bash setup.sh status     what is ready (no password needed)
  bash setup.sh --remove   remove the helper and the ec_sys settings

The cooling modes need the msi-ec module and the helper; the curve editor also
needs ec_sys with write support, because the EC is read and written through
/sys/kernel/debug/ec/ec0/io. The driver is built for MSI Katana 17 B12VFK with
firmware 17L5EMS2.1xx; other models are left alone.
EOF
}

die() { printf '%s\n' "$*" >&2; exit 1; }

if [[ $EUID -eq 0 ]]; then
  as_root() { "$@"; }
  user=$(getent passwd "${PKEXEC_UID:-0}" | cut -d: -f1)
  [[ -n $user ]] || die 'Не удалось определить пользователя, от имени которого идёт pkexec.'
else
  as_root() { sudo "$@"; }
  user=$(id -un)
fi

is_katana() { [[ $(</sys/class/dmi/id/product_name) == 'Katana 17 B12VFK' ]]; }
module_ok() { modinfo -k "$kernel" msi-ec >/dev/null 2>&1 && [[ -r /sys/devices/platform/msi-ec/fan_mode ]]; }
helper_ok() { [[ -x $helper ]] && cmp -s "$here/fan" "$helper"; }
ec_persist_ok() {
  [[ -f $ec_modprobe ]] && grep -q 'write_support=1' "$ec_modprobe" &&
    [[ -f $ec_modules_load ]] && grep -qx ec_sys "$ec_modules_load"
}
ec_loaded_ok() { [[ $(cat /sys/module/ec_sys/parameters/write_support 2>/dev/null) == Y ]]; }

status() {
  local failed=0
  if ! is_katana; then
    printf 'Model: %s — this driver is for MSI Katana 17 B12VFK\n' "$(</sys/class/dmi/id/product_name)"
  fi
  if module_ok; then
    printf 'msi-ec: loaded, modes %s\n' "$(tr '\n' ' ' < /sys/devices/platform/msi-ec/available_fan_modes)"
  else
    printf 'msi-ec: missing or not loaded — modes and RPM need the driver\n'
    failed=1
  fi
  if helper_ok; then
    printf 'helper: %s\n' "$helper"
  else
    printf 'helper: missing or out of date — %s\n' "$helper"
    failed=1
  fi
  if ec_loaded_ok && ec_persist_ok; then
    printf 'ec_sys: write support on and saved for boot\n'
  else
    printf 'ec_sys: curve editor needs write support (%s)\n' "$ec_modprobe"
    failed=1
  fi
  return $failed
}

install_deps() {
  command -v dkms >/dev/null 2>&1 || as_root pacman -S --needed --noconfirm dkms
  if ! command -v make >/dev/null 2>&1 || ! command -v gcc >/dev/null 2>&1; then
    as_root pacman -S --needed --noconfirm base-devel
  fi
  if [[ ! -f /usr/lib/modules/$kernel/build/Makefile ]]; then
    case $kernel in
      *-omarchy) as_root pacman -S --needed --noconfirm linux-omarchy-headers ;;
      *) die "Нет заголовков ядра $kernel: установи пакет заголовков для своего ядра." ;;
    esac
  fi
}

install_driver() {
  if module_ok; then
    printf 'Driver msi-ec: already built for %s and loaded\n' "$kernel"
    return 0
  fi
  if ! is_katana; then
    printf 'Driver: this build is for MSI Katana 17 B12VFK, this is %s — skipping\n' \
      "$(</sys/class/dmi/id/product_name)" >&2
    return 1
  fi
  install_deps
  as_root install -d -o root -g root -m 0755 "$source_dir"
  as_root install -o root -g root -m 0644 "$here/driver/"* "$source_dir/"
  if ! as_root dkms install -m msi-ec -v 0.18.katana1 -k "$kernel" --force; then
    printf 'Driver build failed, last lines of the log:\n' >&2
    as_root tail -n 20 "/var/lib/dkms/msi-ec/0.18.katana1/build/make.log" >&2 2>/dev/null || true
    return 1
  fi
  as_root depmod -a "$kernel"
  printf 'msi-ec\n' | as_root tee /etc/modules-load.d/msi-ec.conf >/dev/null
  as_root modprobe -r msi-ec 2>/dev/null || true
  as_root modprobe msi-ec
  module_ok || die 'Модуль собрался, но /sys/devices/platform/msi-ec не появился: смотри dmesg | grep msi.'
}

install_helper() {
  if helper_ok; then
    printf 'Helper: already installed\n'
    return 0
  fi
  as_root install -D -o root -g root -m 0755 "$here/fan" "$helper"
  printf 'Helper installed: %s\n' "$helper"
}

install_ec_sys() {
  if ! ec_persist_ok; then
    printf 'options ec_sys write_support=1\n' | as_root tee "$ec_modprobe" >/dev/null
    printf 'ec_sys\n' | as_root tee "$ec_modules_load" >/dev/null
    printf 'ec_sys: write support saved for boot\n'
  fi
  if ! ec_loaded_ok; then
    # A module already loaded read-only keeps its parameters until reloaded.
    as_root modprobe -r ec_sys 2>/dev/null || true
    as_root modprobe ec_sys
  fi
  ec_loaded_ok || die 'ec_sys не поднялся с правом записи: проверь dmesg | grep ec_sys.'
}

remove_everything() {
  if as_root test -e "$ec_modprobe" || as_root test -e "$ec_modules_load"; then
    as_root rm -f "$ec_modprobe" "$ec_modules_load"
    printf 'Removed the ec_sys settings; the curve editor stops working until setup runs again.\n'
  else
    printf 'The ec_sys settings are not installed.\n'
  fi
  if as_root test -e "$helper"; then
    as_root rm -f "$helper"
    printf 'Removed %s; the panel needs setup.sh before it can change modes again.\n' "$helper"
  else
    printf '%s is not installed.\n' "$helper"
  fi
  printf 'The msi-ec module and its DKMS build were left in place.\n'
}

case "${1:-}" in
  '') install_driver
      install_helper
      install_ec_sys
      status || die 'Setup finished but something is still missing.' ;;
  status) status ;;
  --remove|remove) remove_everything ;;
  -h|--help) usage ;;
  *) usage >&2; exit 2 ;;
esac
