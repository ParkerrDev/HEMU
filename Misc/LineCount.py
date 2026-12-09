#!/usr/bin/env python3
"""Check HEMU's physical HolyC machine-source budget across both backends."""
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
entries = ("Kernel/Snapshot.HC", "Kernel/JitCore.HC", "Kernel/DiskHost.HC",
           "Linux/HEMU.CPP")
# These run inside HEMU or exercise it. If the machine includes one, count it.
fixtures = {"Kernel/Anim.HC", "Kernel/Boot.HC", "Kernel/CpuRst.HC", "Kernel/Test.HC"}
guest_apps = {"Kernel/GuestWin.HC"}
includes = re.compile(rb'^[ \t]*#[ \t]*include[ \t]+"([^"]+)"', re.M)
seen = set()


def count(path):
    path = path.resolve()
    if path in seen:
        return 0
    seen.add(path)
    source = path.read_bytes()
    total = len(source.splitlines()) if path.suffix in {".HC", ".HH"} else 0
    for name in includes.findall(source):
        child = path.parent / name.decode("ascii")
        total += count(child if child.suffix else child.with_suffix(".HC"))
    return total


total = 0
for entry in entries:
    lines = count(root / entry)
    total += lines
    print(f"{entry:<23} {lines:4d}")

# A new machine source may be built separately instead of being #included.
sources = sorted(p for directory in ("Kernel", "Linux")
                 for p in (root / directory).rglob("*") if p.suffix in {".HC", ".HH"})
for path in sources:
    if path.resolve() not in seen and str(path.relative_to(root)) not in fixtures | guest_apps:
        lines = count(path)
        total += lines
        print(f"{str(path.relative_to(root)):<23} {lines:4d}")
print(f"{'Unique HolyC lines':<23} {total:4d} / 4999")
for label, paths in (("Guest window app", guest_apps), ("Demos and self-test", fixtures)):
    lines = sum(len((root / p).read_bytes().splitlines()) for p in paths
                if (root / p).is_file() and (root / p).resolve() not in seen)
    print(f"{label:<23} {lines:4d} (outside machine)")
raise SystemExit(total >= 5000)
