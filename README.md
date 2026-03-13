# therm

A zero-dependency bash script that renders a full-width ASCII thermal dashboard
directly from the Linux kernel's hardware monitoring subsystem.

```
╔══════════════════════════════════════════════════════════════════════════════╗
║                                                                              ║
║                    T H E R M A L   D A S H B O A R D                        ║
║                       Linux Kernel Sensor Monitor                            ║
║                                                                              ║
╠══════════════════════════════════════════════════════════════════════════════╣
║ ▸ SYSTEM OVERVIEW ───────────────────────────────────────────────────────────║
║    Hostname ·············································· aquila             ║
║    Kernel ··································· 6.17.0-14-generic              ║
║    Sensors found ·················································· 10        ║
╠══════════════════════════════════════════════════════════════════════════════╣
║ ▸ HARDWARE MONITORS ─────────────────────────────────────────────────────────║
║  ┌─ CORETEMP                                                                 ║
║  Package id 0           [█████████░░░░░░░░░░░░░░░░]   41.0C / 105.0C [    OK]║
║  Core 0                 [█████████░░░░░░░░░░░░░░░░]   40.0C / 105.0C [    OK]║
║  Core 1                 [█████████░░░░░░░░░░░░░░░░]   40.0C / 105.0C [    OK]║
╚══════════════════════════════════════════════════════════════════════════════╝
```

## Usage

```bash
bash therm.sh
# or, after making it executable:
chmod +x therm.sh
./therm.sh
```

The script adapts its layout to the current terminal width automatically.

## What it shows

| Section | Source | Details |
|---|---|---|
| **System Overview** | `hostname`, `uname` | Hostname, kernel version, timestamp, sensor count |
| **Hardware Monitors** | `/sys/class/hwmon/` | Per-sensor temperature bars with critical thresholds; fan RPM bars where available |
| **Thermal Zones** | `/sys/class/thermal/thermal_zone*/` | ACPI, CPU package, and device thermal zones with trip-point limits |
| **Cooling Devices** | `/sys/class/thermal/cooling_device*/` | Active cooling device states (fan levels, CPU throttle, powerclamp) |

Each temperature bar shows:
- A filled (`█`) / unfilled (`░`) progress bar relative to the sensor's critical or max threshold
- Current temperature and threshold value
- A colour-coded status badge: `OK` (green) · `WARN` (yellow, ≥70%) · `DANGER` (red, ≥90%)

## Requirements

- **OS:** Linux only (exits cleanly on macOS/BSDs with an informative message)
- **Kernel interfaces:** `/sys/class/hwmon` and/or `/sys/class/thermal` (standard since Linux 2.6)
- **Shell:** bash 4+
- **Utilities:** `awk`, `tput` — both available on any standard Linux system

No packages need to be installed. The script reads directly from the kernel's
sysfs virtual filesystem and falls back gracefully when interfaces are absent
or when individual sensor files are unreadable.

## Compatibility notes

- If `lm-sensors` (`sensors`) or `acpi` are not installed, the script still works
  using raw kernel sysfs paths.
- If the terminal does not support colour (`tput colors < 8` or output is
  redirected), all ANSI codes are suppressed automatically.
- Sensor availability varies by hardware; sections with no discovered devices
  are omitted from the output entirely.
- Temperature thresholds (critical, max) are read from the kernel driver when
  available; otherwise a conservative 100 °C reference is used.
