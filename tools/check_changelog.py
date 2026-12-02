#!/usr/bin/env python3
"""Controleert docs/changelog.json (afspraak van Léon, 30-11-2026: de changelog heeft per VERSIE precies één item).

Regels:
  - per `version` precies één item, met het HOOGSTE buildnummer van die versie en de datum van die build;
  - items staan nieuwste eerst: builds en datums lopen naar beneden, een versie staat niet op twee plekken;
  - elk punt heeft `type` (new|improved|fixed), `platforms` (bekende platforms, geen dubbele) en `nl` + `en`;
  - binnen een versie geen dubbele punten (zelfde type, platforms, nl en en);
  - optioneel veld `builds` per item: {platform: buildnummer} = de laatste build waarin dat platform echt veranderde (platforms
    zonder sleutel gebruiken `build`); sleutels zijn bekende platforms die in de punten van het item voorkomen, waarden
    positieve gehele getallen <= `build`.
Waarschuwing (geen fout): een tekst met "Netflix" (afspraak: nooit in de changelog of op de website).

Gebruik: python3 tools/check_changelog.py            controleren (exit 1 bij een fout)
         python3 tools/check_changelog.py --next     controleren en het volgende vrije buildnummer tonen (hoogste + 1)"""
import json, pathlib, re, sys

PLATFORMS = {"ios", "ipados", "tvos", "macos", "android", "androidtv", "windows", "web", "server"}
TYPES = {"new", "improved", "fixed"}
ROOT = pathlib.Path(__file__).resolve().parent.parent

def builds_problems(bl, build, used, where):
    """Fouten voor het optionele veld `builds` van een item (zie boven)."""
    if bl is None: return []
    if not isinstance(bl, dict): return [f"{where}: builds moet een object {{platform: build}} zijn"]
    err = []
    for k, v in bl.items():
        if k not in PLATFORMS: err.append(f"{where}: builds: onbekend platform {k!r}")
        elif k not in used: err.append(f"{where}: builds: {k} komt niet voor in de punten van dit item")
        if not isinstance(v, int) or isinstance(v, bool) or v <= 0: err.append(f"{where}: builds.{k} moet een positief geheel getal zijn ({v!r})")
        elif v > build: err.append(f"{where}: builds.{k} ({v}) is hoger dan de build van het item ({build})")
    return err

def problems(data):
    """(fouten, waarschuwingen) voor de geladen changelog."""
    err, warn = [], []
    if not isinstance(data, list) or not data:
        return ["changelog.json is geen lijst met items"], warn
    seen_versions, prev = {}, None
    for n, e in enumerate(data):
        where = f"item {n + 1}"
        if not isinstance(e, dict): err.append(f"{where}: geen object"); continue
        b, v, d, items = e.get("build"), e.get("version"), e.get("date"), e.get("items")
        if not isinstance(b, int) or isinstance(b, bool) or b <= 0: err.append(f"{where}: build moet een positief geheel getal zijn ({b!r})"); continue
        where = f"versie {v} build {b}"
        if not isinstance(v, str) or not re.fullmatch(r"\d+\.\d+\.\d+", v): err.append(f"{where}: version moet x.y.z zijn ({v!r})"); continue
        if not isinstance(d, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", d): err.append(f"{where}: date moet jjjj-mm-dd zijn ({d!r})")
        if v in seen_versions:
            err.append(f"versie {v} heeft meer dan één item (builds {seen_versions[v]} en {b}): voeg ze samen tot één item met het hoogste buildnummer")
        else:
            seen_versions[v] = b
        if prev:
            if b >= prev["build"]: err.append(f"{where}: builds moeten aflopen (nieuwste eerst), vorige is {prev['build']}")
            if isinstance(d, str) and isinstance(prev.get("date"), str) and d > prev["date"]: err.append(f"{where}: datum {d} is later dan die van het item erboven ({prev['date']})")
        prev = e
        if not isinstance(items, list) or not items: err.append(f"{where}: geen punten"); continue
        used = {p for i in items if isinstance(i, dict) and isinstance(i.get("platforms"), list) for p in i["platforms"]}
        err += builds_problems(e.get("builds"), b, used, where)
        keys = set()
        for j, i in enumerate(items):
            w = f"{where}, punt {j + 1}"
            if not isinstance(i, dict): err.append(f"{w}: geen object"); continue
            if i.get("type") not in TYPES: err.append(f"{w}: type moet new, improved of fixed zijn ({i.get('type')!r})")
            pl = i.get("platforms")
            if not isinstance(pl, list) or not pl: err.append(f"{w}: platforms ontbreekt of is leeg"); pl = []
            bad = [p for p in pl if p not in PLATFORMS]
            if bad: err.append(f"{w}: onbekend platform {bad}")
            if len(set(pl)) != len(pl): err.append(f"{w}: platform dubbel")
            for t in ("nl", "en"):
                if not isinstance(i.get(t), str) or not i[t].strip(): err.append(f"{w}: {t} ontbreekt of is leeg")
            k = (i.get("type"), tuple(sorted(pl)), i.get("nl"), i.get("en"))
            if k in keys: err.append(f"{w}: dubbel punt (zelfde type, platforms, nl en en): {str(i.get('nl'))[:60]}")
            keys.add(k)
            if re.search(r"netflix", f"{i.get('nl')} {i.get('en')}", re.I): warn.append(f"{w}: bevat 'Netflix' (niet in de changelog): {str(i.get('nl'))[:60]}")
    return err, warn

def main(argv):
    data = json.loads((ROOT / "docs/changelog.json").read_text())
    err, warn = problems(data)
    for w in warn: print(f"waarschuwing: {w}", file=sys.stderr)
    for e in err: print(f"FOUT: {e}", file=sys.stderr)
    if err: return 1
    top = max(e["build"] for e in data)
    print(f"changelog.json ok: {len(data)} versies, {sum(len(e['items']) for e in data)} punten, hoogste build {top}")
    if "--next" in argv: print(f"volgende vrije build: {top + 1}")
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
