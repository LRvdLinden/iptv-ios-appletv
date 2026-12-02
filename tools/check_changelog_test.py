#!/usr/bin/env python3
"""Test van het optionele veld `builds` in tools/check_changelog.py (python3 tools/check_changelog_test.py)."""
import copy, pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from check_changelog import problems

BASE = [{"build": 10, "version": "1.0.0", "date": "2026-12-01", "items": [
    {"type": "new", "platforms": ["ios", "web"], "nl": "a", "en": "b"}]}]

def errs(builds):
    d = copy.deepcopy(BASE)
    if builds is not None: d[0]["builds"] = builds
    return problems(d)[0]

assert errs(None) == [], "zonder builds blijft geldig"
assert errs({"ios": 8, "web": 10}) == [], "geldig builds-object"
assert errs("x"), "geen object"
assert errs({"tizen": 5}), "onbekend platform"
assert errs({"android": 5}), "platform niet in de punten"
assert errs({"ios": 0}) and errs({"ios": "8"}) and errs({"ios": True}), "waarde moet positief geheel getal zijn"
assert errs({"ios": 11}), "hoger dan item.build"
print("check_changelog builds: ok")
