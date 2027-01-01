#!/usr/bin/env python3
"""Genummerde migraties (supabase/migrations/NNNN_naam.sql) voor de workflow Backend: zie README.md in deze map.

  run.py --check   alleen de bestandsnamen controleren (nummering, geen gaten, geen dubbelen); geen netwerk
  run.py --list    de bestanden tonen
  run.py           de nog niet gedraaide migraties uitvoeren via de Management API (SUPABASE_ACCESS_TOKEN, SUPABASE_PROJECT_REF;
                   zonder secrets: niets doen). Elk bestand in één transactie, daarna een regel in public.bingr_migrations.
Nooit SQL, antwoorden of gegevens in het log: alleen bestandsnamen en statuscodes."""
import json
import os
import re
import sys
import urllib.error
import urllib.request

_F = globals().get("__file__") or "<stdin>"
HERE = os.path.dirname(os.path.abspath(_F if not _F.startswith("<") else "supabase/migrations/run.py"))   # ook via stdin (python3 - < run.py)
NAME = re.compile(r"^(\d{4})_([a-z0-9][a-z0-9_]*)\.sql$")


def files():
    return sorted(f for f in os.listdir(HERE) if re.match(r"^\d{4}_.*\.sql$", f))


def check(names):
    problems, expect = [], 1
    for f in names:
        m = NAME.match(f)
        if not m:
            problems.append(f"{f}: ongeldige naam (verwacht NNNN_kleine_letters.sql)")
            continue
        n = int(m.group(1))
        if n != expect:
            problems.append(f"{f}: nummer {n:04d}, verwacht {expect:04d} (oplopend, zonder gaten of dubbelen)")
            expect = n
        expect += 1
    for f in names:
        body = open(os.path.join(HERE, f), encoding="utf-8").read()
        if re.search(r"^\s*(begin|commit)\s*;", body, re.I | re.M):
            problems.append(f"{f}: eigen begin/commit niet toegestaan (de runner doet dat)")
    return problems


def api(ref, token, query):
    req = urllib.request.Request(
        f"https://api.supabase.com/v1/projects/{ref}/database/query",
        data=json.dumps({"query": query}).encode(), method="POST",
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, None


def main(argv):
    names = files()
    problems = check(names)
    if "--list" in argv:
        print("\n".join(names) or "(geen migraties)")
    if problems:
        print("\n".join(f"::error::{p}" for p in problems))
        return 1
    if "--check" in argv or "--list" in argv:
        print(f"{len(names)} migratie(s) in orde")
        return 0
    token, ref = os.environ.get("SUPABASE_ACCESS_TOKEN"), os.environ.get("REF") or os.environ.get("SUPABASE_PROJECT_REF")
    if not token or not ref:
        print("::notice::geen secrets: migraties overgeslagen")
        return 0
    status, rows = api(ref, token, "select name from public.bingr_migrations")
    if status >= 300 or not isinstance(rows, list):
        print(f"::error::migraties: lijst van gedraaide stappen ophalen mislukt (HTTP {status})")
        return 1
    done = {r.get("name") for r in rows}
    todo = [f for f in names if f[:-4] not in done]
    for f in todo:
        body = open(os.path.join(HERE, f), encoding="utf-8").read()
        name = f[:-4]
        sql = f"begin;\n{body}\ninsert into public.bingr_migrations (name) values ('{name}');\ncommit;"
        status, _ = api(ref, token, sql)
        if status >= 300:
            print(f"::error::migratie {name} mislukt (HTTP {status}); niets van deze stap is vastgelegd, de deploy stopt")
            return 1
        print(f"::notice::migratie {name} uitgevoerd")
    if not todo:
        print("::notice::geen nieuwe migraties")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
