#!/usr/bin/python
import fcntl
import glob
import json
import os
from pathlib import Path
import subprocess
import sys

DRIVER = Path("/sys/devices/platform/msi-ec")
EC = "/sys/kernel/debug/ec/ec0/io"
STATE = Path("/var/lib/omarchy-fan")
TABLES = ((0x69, 0x72), (0x81, 0x8a))

def read(path):
    return Path(path).read_text().strip()

def optional(path):
    try:
        return read(path)
    except OSError:
        return None

def write(name, value):
    path = DRIVER / name
    path.write_text(value + "\n")
    if read(path) != value:
        raise RuntimeError("Проверка режима не прошла")

def supports_curves():
    return (optional("/sys/class/dmi/id/product_name") == "Katana 17 B12VFK"
            and optional(DRIVER / "fw_version") == "17L5EMS2.115")

def available_modes():
    return [mode for mode in (optional(DRIVER / "available_fan_modes") or "").split()
            if mode in ("auto", "silent", "advanced")]

def rpm_channels():
    for name in sorted(glob.glob("/sys/class/hwmon/hwmon*/name")):
        if optional(name) not in ("msi_wmi_platform", "msi_ec", "msi-ec"):
            continue
        channels = []
        for index in (1, 2):
            value = optional(Path(name).parent / f"fan{index}_input")
            channels.append(int(value) if value and value.isascii() and value.isdecimal() else None)
        if any(value is not None for value in channels):
            return channels
    return [None, None]

def positive_temperature(value):
    return value if value and value.isascii() and value.isdecimal() and int(value) > 0 else None

def gpu_temperature():
    temperature = positive_temperature(optional(DRIVER / "gpu/realtime_temperature"))
    if temperature is not None or os.geteuid() == 0:
        return temperature

    # Query NVIDIA only when the discrete GPU is already awake.
    for device in sorted(Path("/sys/bus/pci/devices").glob("*")):
        if optional(device / "vendor") != "0x10de":
            continue
        if optional(device / "class") not in ("0x030000", "0x030200"):
            continue
        if optional(device / "power/runtime_status") != "active":
            continue
        try:
            result = subprocess.run(
                ["/usr/bin/nvidia-smi", "-i", device.name,
                 "--query-gpu=temperature.gpu", "--format=csv,noheader,nounits"],
                capture_output=True, text=True, check=True, timeout=1,
            )
        except (OSError, subprocess.SubprocessError):
            continue
        temperature = positive_temperature(result.stdout.strip())
        if temperature is not None:
            return temperature
    return None

def ec_ready():
    # Curve editing reads and writes the EC, which needs ec_sys with write
    # support; the module parameter is readable without root.
    return optional("/sys/module/ec_sys/parameters/write_support") == "Y"

def metrics():
    return dict(curveSupport=supports_curves(), modes=available_modes(),
                rpm=rpm_channels(),
                temp=[optional(DRIVER / "cpu/realtime_temperature"), gpu_temperature()],
                mode=optional(DRIVER / "fan_mode"), boost=optional(DRIVER / "cooler_boost"),
                ecReady=ec_ready())

def tables(fd):
    result = [[list(os.pread(fd, 6, address)) for address in pair] for pair in TABLES]
    for temp, speed in result:
        if (len(temp) != 6 or len(speed) != 6 or temp[0] != 0 or
            any(not 35 <= t <= 100 for t in temp[1:]) or sorted(set(temp)) != temp or
            any(s > 150 for s in speed)):
            raise RuntimeError("Таблицы EC не соответствуют ожидаемому формату")
    return result

def put(fd, speeds):
    for (_, address), curve in zip(TABLES, speeds):
        for i, speed in enumerate(curve):
            if os.pread(fd, 1, address + i) != bytes([speed]):
                if os.pwrite(fd, bytes([speed]), address + i) != 1:
                    raise RuntimeError("Неполная запись EC")
    if [speed for _, speed in tables(fd)] != speeds:
        raise RuntimeError("Контроллер вернул другие значения")

def save_profile(profile, curves=None):
    profile.update(mode=optional(DRIVER / "fan_mode"), boost=optional(DRIVER / "cooler_boost"))
    if curves is not None:
        profile["curves"] = curves
    tmp = STATE / "profile.tmp"
    with tmp.open("w") as stream:
        json.dump(profile, stream)
        stream.flush()
        os.fsync(stream.fileno())
    tmp.replace(STATE / "profile.json")


def factory_speeds():
    backup = STATE / "original.json"
    if not backup.exists():
        return None
    try:
        return json.loads(backup.read_text())
    except ValueError:
        return None


def write_tables(speeds):
    # Returns the tables read back from the EC, or None when the EC is not
    # writable (ec_sys missing) — the caller still reports the mode change.
    try:
        fd = os.open(EC, os.O_RDWR)
    except OSError:
        return None
    try:
        put(fd, speeds)
        return tables(fd)
    finally:
        os.close(fd)


def current_speeds():
    # Only the duty columns, so it compares directly with original.json.
    try:
        fd = os.open(EC, os.O_RDONLY)
    except OSError:
        return None
    try:
        return [speed for _, speed in tables(fd)]
    except (OSError, RuntimeError):
        return None
    finally:
        os.close(fd)


def restore_mode(profile):
    if profile.get("mode") not in available_modes():
        raise RuntimeError("Saved fan mode is unavailable")
    if optional(DRIVER / "cooler_boost") == "on":
        write("cooler_boost", "off")
    write("fan_mode", profile["mode"])
    if profile.get("boost") in ("on", "off") and optional(DRIVER / "cooler_boost") is not None:
        write("cooler_boost", profile["boost"])

def main():
    action, *args = sys.argv[1:]
    if action == "metrics" and not args:
        return metrics()
    if os.geteuid():
        raise RuntimeError("Требуется авторизация и поддерживаемая прошивка")
    STATE.mkdir(mode=0o700, exist_ok=True)
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        saved = optional(STATE / "profile.json")
        profile = json.loads(saved) if saved is not None else {}
        if action == "replay" and not args:
            if not profile:
                return metrics()
            if not profile.get("curves") or not supports_curves():
                restore_mode(profile)
                return metrics()
        if action == "mode" and len(args) == 1 and args[0] in available_modes():
            if optional(DRIVER / "cooler_boost") == "on":
                write("cooler_boost", "off")
            write("fan_mode", args[0])
            # Auto and Silent compute duty from the EC tables, so a curve applied
            # earlier keeps the fans loud whatever the mode byte says. Put the
            # factory tables back, otherwise Silent looks broken.
            factory = factory_speeds() if args[0] != "advanced" else None
            current = current_speeds() if factory else None
            if not factory or current is None or current == factory:
                save_profile(profile)
                return metrics()
            curves = write_tables(factory)
            if curves is None:
                save_profile(profile)
                return dict(metrics(), error="Режим изменён, но кривая осталась: нет записи в EC")
            save_profile(profile, curves)
            return dict(metrics(), curves=curves)
        if action == "boost" and len(args) == 1 and args[0] in ("on", "off"):
            write("cooler_boost", args[0])
            save_profile(profile)
            return metrics()
        if action not in ("read", "apply", "restore", "replay") or len(args) != (12 if action == "apply" else 0):
            raise ValueError("Неизвестная операция")
        if not supports_curves():
            raise RuntimeError("Редактор кривых недоступен для этой модели или прошивки")
        try:
            fd = os.open(EC, os.O_RDONLY if action == "read" else os.O_RDWR)
        except OSError:
            # Without ec_sys the raw errno means nothing in the panel.
            raise RuntimeError("Нет доступа к EC: нужен модуль ec_sys с записью — нажми «Настроить»")
        try:
            current = tables(fd)
            backup = STATE / "original.json"
            if action == "read":
                return dict(curves=current, backup=backup.exists())
            if action == "replay":
                if [t for t, _ in profile["curves"]] != [t for t, _ in current]:
                    raise RuntimeError("Saved temperature thresholds do not match firmware")
                target = [speed for _, speed in profile["curves"]]
            elif action == "restore":
                target = json.loads(backup.read_text())
            else:
                values = list(map(int, args))
                target = [values[:6], values[6:]]
                for curve in target:
                    if any(not 0 <= s <= 100 for s in curve) or curve != sorted(curve) or curve[-1] < 75:
                        raise ValueError("Скорости должны расти от 0 до 100%, последняя точка — от 75%")
                if not backup.exists():
                    tmp = STATE / "original.tmp"
                    tmp.write_text(json.dumps([speed for _, speed in current]))
                    tmp.replace(backup)
            before = [speed for _, speed in current]
            old_mode = read(DRIVER / "fan_mode")
            old_boost = read(DRIVER / "cooler_boost")
            try:
                write("cooler_boost", "off")
                write("fan_mode", "auto")
                put(fd, target)
                if action == "replay":
                    restore_mode(profile)
                else:
                    write("fan_mode", "auto" if action == "restore" else "advanced")
                    save_profile(profile, tables(fd))
            except Exception:
                try:
                    put(fd, before)
                    write("fan_mode", old_mode)
                    write("cooler_boost", old_boost)
                except Exception:
                    write("fan_mode", "auto")
                    raise RuntimeError("Восстановление таблиц не удалось. Включён Auto")
                raise
            return dict(curves=tables(fd), backup=backup.exists())
        finally:
            os.close(fd)

try:
    print(json.dumps(main(), ensure_ascii=False))
except (OSError, ValueError, RuntimeError) as error:
    print(json.dumps({"error": str(error)}, ensure_ascii=False))
    sys.exit(1)
