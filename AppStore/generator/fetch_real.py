#!/usr/bin/env python3
"""Haalt echte covers (TMDB, via de functie splash-covers van Bingr, geen API-sleutel nodig) op voor de App Store-afbeeldingen.
Schrijft naar AppStore/generator/.covers/ (niet in git) en real.js (window.REAL). render.py gebruikt ze als real.js bestaat.
Gebruik: python3 AppStore/generator/fetch_real.py"""
import json, pathlib, re, urllib.request
from io import BytesIO
from PIL import Image, ImageFilter, ImageEnhance

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE / ".covers"; OUT.mkdir(exist_ok=True)
URL = "https://vjewsncmsxmhmhnoxwqx.supabase.co/functions/v1/splash-covers"
UA = {"User-Agent": "BingrAppStore/1.0"}

def get(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=40) as r:
        return r.read()

years = {}
cj = HERE.parent.parent / "docs" / "covers" / "covers.json"
if cj.exists():
    for m in json.loads(cj.read_text()):
        years[(m["kind"], m["title"])] = m.get("year") or ""

data = json.loads(get(URL))
real = []
for kind, key in (("movie", "movies"), ("tv", "tv")):
    for it in data.get(key, []):
        poster = it["poster"].replace("/w500/", "/w780/")
        s = re.sub(r"[^a-z0-9]+", "-", f"{kind}-{it['title']}".lower()).strip("-")[:60]
        try:
            im = Image.open(BytesIO(get(poster))).convert("RGB")
        except Exception as e:
            print("fout", it["title"], e); continue
        im.save(OUT / f"{s}.jpg", quality=88, optimize=True)
        # achtergrond (alleen posters beschikbaar): uitgesneden, sterk vervaagd en donkerder
        w, h = im.size; bw, bh = 1600, 900
        sc = bw / w; t = im.resize((bw, int(h * sc)), Image.LANCZOS)
        top = int(t.size[1] * .18); t = t.crop((0, top, bw, top + bh)).filter(ImageFilter.GaussianBlur(26))
        t = ImageEnhance.Brightness(t).enhance(.62)
        t.save(OUT / f"{s}_bd.jpg", quality=82, optimize=True)
        # kleine stills (afleveringen, kaarten): scherp uitsnede (16:9) uit de poster
        sh = int(w * 9 / 16); y0 = int(h * .12)
        im.crop((0, y0, w, y0 + sh)).resize((640, 360), Image.LANCZOS).save(OUT / f"{s}_st.jpg", quality=84, optimize=True)
        real.append({"slug": s, "title": it["title"], "kind": kind, "year": years.get((kind, it["title"]), "")})
(HERE / "real.js").write_text("window.REAL = " + json.dumps(real, ensure_ascii=False, indent=1) + ";\n")
print(len(real), "covers")
