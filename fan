#!/usr/bin/python
import fcntl
import glob
import json
import os
from pathlib import Path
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

def metrics():
    return dict(curveSupport=supports_curves(), modes=available_modes(),
                rpm=rpm_channels(),
                temp=[optional(DRIVER / chip / "realtime_temperature") for chip in ("cpu", "gpu")],
                mode=optional(DRIVER / "fan_mode"), boost=optional(DRIVER / "cooler_boost"))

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

def main():
    action, *args = sys.argv[1:]
    if action == "metrics" and not args:
        return metrics()
    if os.geteuid():
        raise RuntimeError("Требуется авторизация и поддерживаемая прошивка")
    STATE.mkdir(mode=0o700, exist_ok=True)
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if action == "mode" and len(args) == 1 and args[0] in available_modes():
            if optional(DRIVER / "cooler_boost") == "on":
                write("cooler_boost", "off")
            write("fan_mode", args[0])
            return metrics()
        if action == "boost" and len(args) == 1 and args[0] in ("on", "off"):
            write("cooler_boost", args[0])
            return metrics()
        if action not in ("read", "apply", "restore") or len(args) != (12 if action == "apply" else 0):
            raise ValueError("Неизвестная операция")
        if not supports_curves():
            raise RuntimeError("Редактор кривых недоступен для этой модели или прошивки")
        fd = os.open(EC, os.O_RDONLY if action == "read" else os.O_RDWR)
        try:
            current = tables(fd)
            backup = STATE / "original.json"
            if action == "read":
                return dict(curves=current, backup=backup.exists())
            if action == "restore":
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
                write("fan_mode", "auto" if action == "restore" else "advanced")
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
