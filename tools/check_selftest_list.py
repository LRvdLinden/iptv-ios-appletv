#!/usr/bin/env python3
"""Build 235: elk Build*.swift in Shared/ moet ofwel in de bestandenlijst van de zelftest (`swiftc -O ...` in
.github/workflows/build.yml), ofwel met reden in tools/selftest/geen_zelftest.txt staan (UI- of netwerkcode die niet los
te compileren is). Een nieuw Build*.swift dat nergens staat, laat de CI falen; zo valt pure logica niet meer buiten de
zelftest. Ook: een bestand in de lijst dat niet bestaat, en een bestand dat in beide staat.

Gebruik: python3 tools/check_selftest_list.py   (exit 1 bij een fout)"""
import pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
yml = (root / ".github/workflows/build.yml").read_text()
cmd = next((l for l in yml.splitlines() if l.strip().startswith("swiftc -O Shared/")), None)
if cmd is None:
    print("Geen `swiftc -O Shared/...`-regel gevonden in .github/workflows/build.yml"); sys.exit(1)
listed = set(re.findall(r"\S+\.swift", cmd)) - {"tools/selftest/main.swift"}

skip = {}
skip_file = root / "tools/selftest/geen_zelftest.txt"
for raw in skip_file.read_text().splitlines():
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    path, _, why = line.partition(" ")
    skip[path] = why.strip()

existing = {str(f.relative_to(root)) for f in (root / "Shared").rglob("Build*.swift") if re.match(r"Build\d", f.name)}
errors = []
for f in sorted(existing - listed - set(skip)):
    errors.append(f"{f}: niet in de zelftestlijst van build.yml en niet in tools/selftest/geen_zelftest.txt")
for f in sorted(l for l in listed if not (root / l).exists()):
    errors.append(f"{f}: staat in de zelftestlijst maar bestaat niet")
for f in sorted(set(skip) - existing):
    errors.append(f"{f}: staat in geen_zelftest.txt maar bestaat niet")
for f in sorted(listed & set(skip)):
    errors.append(f"{f}: staat zowel in de zelftestlijst als in geen_zelftest.txt")
for f, why in sorted(skip.items()):
    if not why:
        errors.append(f"{f}: geen reden in geen_zelftest.txt")
if errors:
    print("Zelftestlijst klopt niet:", *errors, sep="\n  "); sys.exit(1)
print(f"Zelftestlijst klopt: {len(listed)} in de zelftest, {len(skip)} bewust erbuiten")
