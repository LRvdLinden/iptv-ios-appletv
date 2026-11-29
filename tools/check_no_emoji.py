#!/usr/bin/env python3
"""Build 197: geen emoji meer in de Apple-apps (iOS, iPadOS, tvOS, macOS), ook niet op mobiel.
Faalt bij een emoji in de bronteksten van de apps (Swift, widgets, Translations.json, stringcatalogi, mailsjablonen).
Gebruik een SF Symbol (Image(systemName:)) of gewone tekst. Typografische tekens als ✓ ★ ● → ↔ ▶ zijn geen emoji
(zonder variatiekeuze U+FE0F) en blijven toegestaan. Heb je een emoji nodig als testinvoer, schrijf hem dan als \\u{...}."""
import pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
DIRS = ["Shared", "iOS", "macOS", "tvOS", "BingrWidgets", "BingrMacWidgets", "tools/selftest", "supabase/templates"]
EXT = {".swift", ".json", ".strings", ".stringsdict", ".xcstrings", ".plist", ".md", ".html", ".txt", ".js"}

# Emoji_Presentation (standaard als emoji getekend) en alles met variatiekeuze, keycap of ZWJ-reeks
EMOJI = re.compile(
    "[\U0001F000-\U0001FAFF"                      # pictogrammen, gezichten, vlaggen (regionale indicatoren), enz.
    "⌚⌛⏩-⏬⏰⏳"        # klok, zandloper, snel voor/achteruit
    "◽◾☔☕♈-♓♿⚓⚡⚪⚫⚽⚾⛄⛅⛎⛔⛪"
    "⛲⛳⛵⛺⛽✅✊✋✨❌❎❓-❕❗➕-➗➰➿"
    "⬛⬜⭐⭕"
    "️⃣‍]"
)

def scan(path):
    out = []
    try:
        text = path.read_text(encoding="utf-8")
    except (UnicodeDecodeError, OSError):
        return out
    for i, line in enumerate(text.splitlines(), 1):
        m = EMOJI.search(line)
        if m:
            out.append(f"{path.relative_to(root)}:{i}: U+{ord(m.group()):04X}  {line.strip()[:100]}")
    return out

bad = []
for d in DIRS:
    base = root / d
    if not base.exists(): continue
    for f in sorted(base.rglob("*")):
        if f.is_file() and f.suffix in EXT:
            bad += scan(f)
if bad:
    print("Emoji in de bronteksten van de apps (build 197: gebruik een SF Symbol of gewone tekst):", *bad, sep="\n  ")
    sys.exit(1)
print("Geen emoji in de bronteksten van de apps")
