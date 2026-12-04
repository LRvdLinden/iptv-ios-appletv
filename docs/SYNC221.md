# Build 221 (versie 1.1.7): contract Mijn lijst ↔ Trakt ↔ BingrTrack, Voor jou en Populair

Leidend voor Apple, Android, webspeler en BingrTrack (build 16). Wijzigingen aan dit contract alleen in dit bestand (Apple-agent/coördinator), de andere agents lezen het van branch `build-221` van iptv-ios-appletv. Geen nieuwe serverendpoints of schemawijzigingen nodig.

## 1. Identiteit en sleutelformaat
- **Mijn lijst** is per profiel een set sleutels `<server-id>|<item-id>` in het veld `myList` van de profielstatus (zoals nu, `docs/ACCOUNT.md`). Server-id hoofdletterongevoelig, item-id exact.
- Een titel die niet uit een bibliotheek komt (Trakt, Track, Ontdekken) staat als `<server-id>|tmdb-movie-<tmdbId>` of `<server-id>|tmdb-tv-<tmdbId>`.
- **Server-id voor een nieuwe tmdb-sleutel** (kiest wie schrijft): eerst de server-id die al in `myList` van dit profiel voorkomt (bij voorkeur van een eerdere tmdb-sleutel), anders de open/hoofdserver, anders de vaste UUID `00000000-0000-0000-0000-000000000000`. Elke app toont elke tmdb-sleutel via TMDB, ongeacht de server-id.
- **Zelfde titel** = zelfde (soort, TMDB-id), soort `movie` of `tv`. Sleutels met een bibliotheek-id tellen mee als dezelfde titel als hun TMDB-id bekend is (Apple: `catalogmeta`-item van die sleutel of de bibliotheek; Android/web: dezelfde bron die de app al gebruikt voor Mijn lijst-tegels).

## 2. Punt 1: knop "Mijn lijst" over server-ids heen
- De knop (detail) staat **aan** als de titel onder een willekeurige server-id in `myList` staat, via `tmdb-…`-sleutel of via een sleutel met dezelfde (soort, TMDB-id). Niet alleen op de actieve server.
- **Aanzetten**: zoals nu (sleutel op de actieve server, of `tmdb-…` voor titels buiten de bibliotheek).
- **Uitzetten**: haal **alle** sleutels van die titel weg (alle server-ids, tmdb- en bibliotheeksleutels met hetzelfde TMDB-id), anders komt hij via een andere schrijfwijze terug.
- Trakt-aanroep bij aan/uit (zie 3) gaat op TMDB-id, niet meer alleen op IMDb-id en niet meer alleen als de titel op de hoofdserver staat.

## 3. Punt 2: sync Mijn lijst ↔ Trakt-kijklijst ("Beginnen met kijken" in Trakt en BingrTrack)
Alleen als Trakt gekoppeld is en de gebruiker het hoofdprofiel gebruikt (zoals nu voor alle Trakt-functies; Trakt-rechten zoals nu). Zonder Trakt blijft alles zoals het is (Bingr ↔ Track loopt altijd via het Bingr-account, zie 4).

**Entry** = `(isShow, tmdb)`. Trakt-kant: `GET /sync/watchlist` (movies + shows, `ids.tmdb`; items zonder tmdb-id overslaan). Lijst-kant: de entries van alle sleutels in `myList` met bekend TMDB-id (sleutels zonder bekend TMDB-id doen niet mee en blijven ongemoeid).

**Derde snapshot `synced`** (per profiel/account, lokaal opgeslagen: Apple UserDefaults, Android SharedPreferences, web localStorage; sleutel `bingr.traktListSynced.v1`): de verzameling entries na de laatste geslaagde sync. Ontbreekt hij (eerste keer): `synced = nil`.

**Plan** (pure functie, op alle platformen gelijk; testgevallen in `docs/sync221_cases.json` zodra de Apple-agent ze publiceert):
```
T = trakt, L = lijst, S = synced
if S == nil:               // eerste keer: samenvoegen
    addToList  = T − L;  addToTrakt = L − T;  removeFromList = removeFromTrakt = ∅
else:
    addToList      = (T − S) − L      // nieuw op Trakt/Track
    removeFromList = (S − T) ∩ L      // door Trakt/Track verwijderd
    addToTrakt     = (L − S) − T      // nieuw in Bingr
    removeFromTrakt= (S − L) ∩ T      // in Bingr verwijderd
new S = (T ∪ addToTrakt ∪ addToList) − removeFromList − removeFromTrakt
```
- **Samenvoegen bij conflict**: toevoegen aan één kant wint van verwijderen aan de andere kant voor dezelfde titel in dezelfde ronde (geen titel verliezen); de sets hierboven geven dat vanzelf (een titel die op de ene kant in `S` stond en daar weg is, maar aan de andere kant net opnieuw is toegevoegd, is geen verwijdering). Anders geldt de nieuwste wijziging omdat de sync direct na elke wijziging draait.
- **Toepassen**: `addToList` → sleutel `<server-id>|tmdb-movie-<id>` of `<server-id>|tmdb-tv-<id>` (zie 1) in `myList` zetten; `removeFromList` → alle sleutels van die titel (zie 2) verwijderen; `addToTrakt` → `POST /sync/watchlist` met `{"movies":[{"ids":{"tmdb":N}}]}` of `{"shows":[…]}`; `removeFromTrakt` → `POST /sync/watchlist/remove`. Mislukt een Trakt-aanroep: `S` niet bijwerken voor die titels (volgende ronde probeert opnieuw; er wordt niets lokaal verwijderd).
- **Wanneer**: (a) na elke geslaagde Trakt-refresh bij het openen van de app/webspeler (en bij terug naar voorgrond), (b) 3 s na elke wijziging van `myList` (debounce), (c) direct bij een aan/uit-tik op de knop. Nooit twee runs tegelijk.
- **Verwijderen en "gezien"**: verwijderingen uit `myList` lopen via de bestaande profielsync (per-veld tijdstempels en tombstones in `state`, `docs/ACCOUNT.md`; nieuwste wijziging wint). "Gezien" loopt al tweezijdig tussen Bingr en Trakt (scrobble/`/sync/history` en `/sync/watched`) en tussen Bingr en BingrTrack via Trakt; geen nieuwe code in 221 behalve dat Mijn lijst-sync hierboven bij een nieuw "gezien" een titel niet terugzet (de bestaande regel "gezien haalt een titel uit Mijn lijst" blijft).

## 4. BingrTrack (build 16) ↔ Bingr
- Track werkt op hetzelfde Bingr-account/profiel (verplicht) en schrijft in `myList` van dat profiel in het formaat van 1. Verwijderen/tombstones: zelfde profielsync als de apps (Track build 15 schrijft al zo).
- Track synchroniseert zelf met Trakt als er gekoppeld is (zijn eigen Trakt-client); Bingr doet dat ook. Beide gebruiken **dezelfde** sync-regels uit 3 (zelfde `S`-logica per app), dat is veilig omdat de plannen idempotent zijn: een titel die al aan beide kanten staat, doet niets.
- Track-lijst "Beginnen met kijken" = Trakt-kijklijst (`/sync/watchlist`) = Mijn lijst in Bingr.

## 5. Punt 4: Trakt-inhoud op Bingr-home (alleen met Trakt gekoppeld, hoofdprofiel)
- **Voor jou**: de rij begint met de persoonlijke Trakt-aanbevelingen (`GET /recommendations/movies` en `/recommendations/shows`, `limit=50`, `ignore_collected=false`, met oauth), gekoppeld aan de titels van **alle servers** van het account (eerst TMDB-id, anders genormaliseerde titel + jaar via dezelfde koppeling als Top 10/Voor jou), movies en series afwisselend, zonder titels die al bekeken/begonnen zijn of een duim omlaag hebben. Daarna vult de eigen logica de rij aan tot de bestaande 30. Zonder Trakt-koppeling: ongewijzigd de eigen logica.
- **Populair** (nieuwe rij, titel NL "Populair", EN "Popular"): `GET /movies/popular` en `/shows/popular` (`limit=40`, zonder oauth, `X-Trakt-Client-ID` zoals de rest van de Trakt-code), gekoppeld zoals hierboven, movies en series afwisselend, tot 20 titels. Staat **direct onder** de rij "Top 10 films vandaag" (bij een kinderprofiel of zonder Trakt-koppeling niet). Verbergen als er minder dan 4 titels overblijven. Rij-id (voor de indeling): `traktPopular`. De rij hoort bij de Top 10-rijen: staat die rij uit in Instellingen → Startscherm, dan staat Populair ook uit (geen eigen schakelaar in 221).
- Bij een titel die op geen enkele server staat: niet tonen (alleen wat de gebruiker kan afspelen), tenzij de app zulke titels al in Voor jou toont.
- Zonder Trakt-koppeling komt "Populair" van Trakt **niet** (de oude Populair-terugval van Voor jou zonder kijkgeschiedenis blijft zoals hij is, alleen met een andere interne naam in de code als dat nodig is).

## 6. Hero van bingr.online (alleen website)
- Echte posters (TMDB, zoals de app-splashscreens), alleen website-agent. Geen server of apps.

## 7. Changelog-punten (alleen de Apple-agent bewerkt `docs/changelog.json`; de andere agents schrijven niets in changelog.json)
Item 1.1.7 (`build` 221). Nieuwe punten bovenaan, per punt de platformen die echt veranderen:
1. `fixed` — **ios, ipados, tvos, macos, android, androidtv, web**: "De knop Mijn lijst herkent een titel ook als die onder een andere server staat of via Bingr Track is toegevoegd, en haalt hem er bij uitzetten overal weer uit." / "The My List button now recognises a title that is saved under another server or added through Bingr Track, and removes it everywhere when you turn it off."
2. `new` — **ios, ipados, tvos, macos, android, androidtv, web**: "Met Trakt gekoppeld loopt Mijn lijst voortaan synchroon met je Trakt-kijklijst en Bingr Track: toevoegen en verwijderen gaan beide kanten op." / "With Trakt linked, My List now stays in sync with your Trakt watchlist and Bingr Track: adding and removing work both ways."
3. `new` — **ios, ipados, tvos, macos, android, androidtv, web**: "Met Trakt gekoppeld toont Voor jou je Trakt-aanbevelingen en staat er een nieuwe rij Populair onder de Top 10 films vandaag." / "With Trakt linked, For you shows your Trakt recommendations and there is a new Popular row below the Top 10 movies today."
4. `improved` — **web**: "De bovenkant van bingr.online toont echte covers, net als het startscherm van de apps." / "The top of bingr.online now shows real posters, like the apps' launch screen."
Geen betalingen en geen beheer in de changelog. Het veld `builds` zet de Apple-agent: alle platformen die in een punt voorkomen krijgen 221 (windows blijft op zijn oude nummer, `server` komt niet voor).

## 8. Tests (per platform)
- Eenheidstests van het plan uit 3 met de gevallen: eerste keer (samenvoegen), toevoegen aan beide kanten, verwijderen aan één kant, conflict toevoegen vs verwijderen, mislukte Trakt-aanroep.
- Detailknop: titel onder andere server-id (tmdb-sleutel en bibliotheeksleutel met zelfde TMDB-id) → knop aan; uitzetten haalt alle sleutels weg.
- Voor jou/Populair: met en zonder Trakt, kinderprofiel, minder dan 4 resultaten.
