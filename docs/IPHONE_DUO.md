# Bingr op de iPhone Duo (build 179)

iPhone Duo (iOS 27): binnenscherm 1878×2670 px = **626×890 pt** (@3x, reguliere breedte en hoogte), buitenscherm
1398×2034 px = **466×678 pt** (@3x; portret compact/regulier, landschap compact/compact). Bronnen: Apples
richtlijn *Designing for iPhone Duo* (HIG), de tech talks *Prepare your app for iPhone Duo*, *Raise the bar with
iPhone Duo* en *Strike a pose with adaptive layouts on iPhone Duo*, en de SwiftUI-interface van de iOS 27.2-SDK
(Xcode 27.2 op de runner `xcode-27`).

## Xcode en SDK

- `ReservedRegion`, `GeometryProxy.reservedRegions(kind:options:)`, `ArrangementView`, `toolbarVerticalEdge`,
  `toolbarVerticalBehavior` en `onHingeChange` bestaan vanaf de **iOS 27.1-SDK** (`@available(anyAppleOS 27.1, *)`).
  Pas met Xcode 27.1 of nieuwer gebruikt de app het hele scherm en staan tabbalk en toolbars verticaal aan de zijkant.
- De gewone CI (`compileren`) draait nog op Xcode 16; die code staat daarom achter `#if compiler(>=6.4) && canImport(SwiftUICore, _version: 8.0.85)` (SwiftUICore 8.0.85 = Xcode 27.1; Xcode 27.0 heeft 8.0.84 zonder `ReservedRegion`, Swift is in beide 6.4) en
  `if #available(iOS 27.1, *)`. De job `sdk27` in `build.yml` (alleen op verzoek: `inputs[sdk27]=true`) compileert iOS
  met de nieuwste Xcode 27 op de runner `xcode-27`, zodat die code ook echt gecontroleerd wordt.
- **Léon: maak de TestFlight-build met Xcode 27.1 of nieuwer**, anders draait Bingr op de iPhone Duo in de
  compatibiliteitsmodus (iPhone-verhouding met zwarte randen) en zie je de aanpassingen hieronder niet.

## Wat is aangepast

- **Tabbladen per size class** (`MainTabView`, regels in `Duo179.tabs`): compact (buitenscherm, iPhone, iPad in een
  smal venster) = de iPhone-tabbladen (max. 5), regulier (binnenscherm, iPad) = ook Categorieën, Zoeken en Downloads.
  Bingr gebruikt de systeem-`TabView`; die zet de tabbalk met de iOS 27.1-SDK zelf verticaal aan de zijkant. Zelfde
  tabbladen in dezelfde volgorde; staat je op Zoeken of Downloads bij dichtklappen, dan naar Home (Zoeken zit daar als
  vergrootglas, Downloads in Mijn Bingr).
- **Radio-minispeler**: met de tabbalk aan de zijkant onderin naast de zijbalk in plaats van 58 pt boven een tabbalk
  die er niet is.
- **Tv-gids** en **Sport-kaarten**: telefoon- of brede layout per size class (niet meer "is dit een iPhone"). De gekozen
  zender en dag blijven bij open- en dichtklappen.
- **Rasters** (categorie met films/series): op reguliere breedte een even aantal kolommen (binnenscherm portret 2,
  landschap 4), zodat de vouw tussen twee kolommen valt.
- **Speler in tafelstand** (half open, vouw horizontaal): beeld boven de vouw, ondertitels net boven de vouw,
  bediening eronder. Plat of dicht: schermvullend zoals altijd. Doorspelen bij vouwen doet het systeem (geen herladen:
  het is een wijziging van size class, geen nieuwe scene).
- **Diagnose**: schermresolutie van het scherm waar Bingr nu op staat (niet meer `UIScreen.main`).
- **AirPlay-video / CarPlay** (iOS 26, auto staat stil): de Apple-speler heeft `allowsExternalPlayback`; wordt er een
  AirPlay-route actief terwijl VLC speelt, dan wisselt Bingr vanzelf naar de Apple-speler op dezelfde positie (VLC
  eerst dicht, één verbinding). Eén keer per route; rtsp/rtmp blijft VLC. CarPlay-audio tijdens het rijden wisselt niet.

Al in orde (geen wijziging nodig): de detailpagina kiest de brede of smalle knoppenrij op de breedte van de pagina
(`Detail174.isCompact`); bladen, meldingen en menu's zijn systeemonderdelen die zelf om de vouw heen gaan; de app
ondersteunt alle oriëntaties en heeft `UIRequiresFullScreen = false` (Split View op het binnenscherm werkt).

Niet gedaan (bewust): `ArrangementView` voor de speler. De tafelstand is met `ReservedRegion` zelf ingedeeld, omdat
`ArrangementView` op álle iPhones met iOS 27.1 actief wordt en de speler (gebaren, vergrendelen, panelen) daar niet
op gebouwd is. Geen `defaultTabBarPlacement(.sidebar)`: Apple raadt aan de standaardplaatsing te houden.

## Controleren op het toestel (Léon)

1. Dicht (buitenscherm), portret en landschap: tabbalk aan de zijkant, 5 tabbladen, niets onder de camera rechtsboven;
   radio-minispeler naast de tabbalk.
2. Openklappen tijdens het scrollen in Films: zelfde plek in de lijst, tabbladen erbij (Categorieën, Zoeken,
   Downloads), raster 2 (portret) of 4 (landschap) kolommen.
3. Split View op het binnenscherm, Bingr links en rechts: de tabbalk aan de buitenkant, niets onder de bediening.
4. Tv-gids en Sport: brede gids open, telefoon-gids dicht; gekozen zender blijft.
5. Speler: open- en dichtklappen tijdens een live zender en een film: speelt door zonder herladen. Half open op tafel
   (landschap): beeld boven, bediening onder, ondertitels niet in de vouw.
6. Detailpagina (Meer-menu), profielmenu, instellingen, onboarding en het Lifetime-scherm op beide schermen: niets
   afgesneden of onder de camera.
7. Widgets en Live Activity (downloads, radio) in het Dynamic Island van beide schermen.
8. AirPlay: VLC-zender starten, AirPlay naar een Apple TV kiezen via het Bedieningspaneel: Bingr wisselt naar de
   Apple-speler en het beeld gaat naar de tv. In de auto (CarPlay met AirPlay-video, geparkeerd): zelfde.
9. Diagnose: schermresolutie klopt met het scherm waar Bingr op staat.

## App Store-screenshots

Voor de iPhone Duo vraagt App Store Connect (Screenshot specifications) eigen maten. Volgens de schermen:
binnenscherm **2007×2853** (portret) / **2853×2007** (landschap) en buitenscherm **1398×2034** / **2034×1398**.
Optioneel tot april 2027; uploaden kan nog niet (Apple: later dit jaar). Binnenscherm-set staat in `AppStore/screenshots/*/iphone-duo-inner/` (zie `AppStore/screenshots/IPHONE_DUO.md`).

## Build 202 (versie 1.1.4): controle tegen de officiële documentatie en aanvullingen

Gelezen op 30-11-2026: de pagina *Get ready for iPhone Duo* (developer.apple.com/iphone-duo), het artikel *Preparing
your app for iPhone Duo* (documentation/technologyoverviews), de pagina *Three steps to make your app shine on iPhone
Duo* (iphone-duo/prepare) en de samenvatting van de Group Lab (forums, thread 847644; alleen de eerste ± 100.000 tekens
zijn gelezen).

### Wat Apple vraagt (samengevat)

- **Bouwen met Xcode 27.1 of nieuwer.** iOS 26-SDK of ouder: de app draait op iPhone-formaat (op het binnenscherm
  gecentreerd met lege ruimte, op het buitenscherm links van statusbalk en camera). iOS 27-SDK: vult het binnenscherm
  grotendeels. Iets vanaf 27.1: rand tot rand, werkbalken en tabbalk verticaal onder de statusbalk. Er is **geen
  Info.plist-sleutel of capability** voor de iPhone Duo; `UIRequiresFullScreen` wordt gehonoreerd (Bingr: false, goed),
  `UISupportedInterfaceOrientations` ook, maar het binnenscherm houdt zich er niet altijd aan (size classes zijn
  betrouwbaarder). `UIApplicationSupportsMultipleScenes` hoeft niet aan: scenes zijn alleen nodig voor meerdere
  vensters (alleen op het binnenscherm) en scene-accessoires (camera); Split View werkt zonder.
- **Patronen om op te ruimen** (iphone-duo/prepare, stap 2): `UIScreen.main` voor afmetingen; layout op basis van
  `UIDevice.current.orientation` / `interfaceOrientation`; `userInterfaceIdiom == .phone` of `.pad` en vaste
  toestelmaten voor layoutkeuzes; `.scaleAspectFill`-beelden die op brede schermen te veel afsnijden; maten eenmalig
  bij het opstarten lezen (een vouw verandert de maat tijdens het gebruik).
- **Balken**: gebruik de balken van de navigatiecontainers; een werkbalkitem met alleen een titel of met een eigen view
  wordt niet verticaal getoond, een item met symbool en titel wel (symbool verticaal, symbool of titel horizontaal,
  beide in het overloopmenu). `toolbarVerticalEdge` (SwiftUI) laat zien of de balken verticaal staan. Sheets krijgen
  hun balk op het buitenscherm standaard verticaal.
- **Gereserveerde gebieden** (`ReservedRegion`: vouw = division, camera = occlusion) voor eigen views; `ArrangementView`
  is optioneel. Fold en ontvouwen zijn size-class-wijzigingen, geen scene-wissel (de app blijft draaien).
- **App Store**: iPhone Duo-screenshots in App Store Connect geven het label *Made for iPhone Duo*; apart een
  featuring-nominatie indienen met de vermelding dat alle standen ondersteund worden.

### Audit van Bingr (iOS-target, Shared/ + iOS/)

Al in orde sinds build 179 (opnieuw nagelopen): geen `UIScreen.main` (alleen `scene.screen` in de diagnose en de
helderheid), geen `UIWindow(frame:)` (extern scherm gebruikt `UIWindow(windowScene:)`), geen layout op
`UIDevice.orientation`/`interfaceOrientation`, tabbladen, tv-gids, sport en rasters per size class, detailpagina op
paginabreedte, speler met `ReservedRegion` voor de tafelstand, radio-minispeler naast de verticale tabbalk. De vaste
breedtes en hoogtes (420, 520, 760 pt en dergelijke) staan allemaal binnen `#if os(tvOS)`; de iOS-kaarten (hero 330 ×
470) staan gecentreerd en passen op elke breedte vanaf 320 pt.

Gevonden en aangepast in build 202:

1. **Werkbalkknoppen met alleen een titel** (Annuleer, Sluit, Klaar, Bewaar; 31 plekken in sheets en panelen, onder
   andere Instellingen, bronnen en talen, spelerpanelen, afspeellijst toevoegen). Op het buitenscherm krijgen sheets een
   verticale balk en daar toont het systeem een knop met alleen een titel niet. Nieuw: `BarButton202` (Shared/UI).
   Normaal gewoon een knop met alleen de titel, precies als voorheen; alleen als `toolbarVerticalEdge` gezet is
   (iOS 27.1-SDK) titel + symbool (xmark of checkmark). Zelfde compiler-afscherming als build 179
   (`#if compiler(>=6.4) && canImport(SwiftUICore, _version: 8.0.85)`), dus de gewone CI blijft compileren.
2. **Vaste afstand tot de bovenrand** op de detailpagina (sluitknop en trailerknoppen 58 pt, titelbalk 50 pt, gekozen
   voor de statusbalk van een iPhone). `Duo202.overlayTop`: de vaste waarde blijft tot het bovenste veilige gebied
   duidelijk groter is (meer dan vaste waarde + 16 pt; bestaande iPhones en iPads hooguit ± 62 pt), dan volgt de knop
   het veilige gebied. Op bestaande toestellen verandert er dus niets.
3. **Idiom-aanname** op de detailpagina (`userInterfaceIdiom == .phone` zolang de breedte nog onbekend is) is een size
   class geworden (`Duo202.compactBeforeMeasured`). Dode code `ChannelPreview.isPhone` verwijderd.

4. **Brede tv-gids**: het live voorbeeld was altijd 440 pt breed; op het binnenscherm in portret (± 626 pt) bleef er
   naast het beeld geen ruimte voor de tekst. `Duo202.guideHeroWidth`: 440 pt zoals altijd vanaf ± 744 pt gidsbreedte
   (iPad mini portret en groter), daaronder smaller (minimaal 240 pt, zelfde 16:9). Dat raakt ook een iPad in Split View
   op twee derde (nu smaller beeld, meer ruimte voor de tekst).

Bewust niet aangepast: `TitlePreview176.device`, `AccountService` en `CrashReporter` gebruiken het toesteltype voor
beleid en rapportage (trailers op de kaart sparen data en batterij op telefoons; apparaatnaam), niet voor layout. De
hero-kaart op Home blijft 330 × 470 (gecentreerd), een grotere kaart op het binnenscherm zou iPad veranderen.
`backgroundExtensionEffect` voor de kopafbeelding onder een verticale balk is niet toegevoegd: de kop loopt al over de
volle breedte en onder de bovenrand, een verticale balk valt over de rand van het beeld; te beoordelen op het toestel.
`UIApplicationSupportsMultipleScenes` blijft false (meerdere vensters vragen een eigen scene-ontwerp voor speler,
downloads en CarPlay; Split View werkt wel).

### Niet te controleren zonder toestel of Xcode 27.1

- Schermmaten: de pagina's die ik kon lezen noemen **geen** punten of pixels; Apple schrijft zelfs dat je ze tijdens het
  draaien moet meten. De maten bovenaan dit document (626×890 en 466×678 pt) komen uit build 179 en uit de HIG en tech
  talks, die ik nu niet kon openen (buiten de toegestane lijst); `Duo179.points` is alleen een hulpfunctie, de layout
  gebruikt ze nergens. Ook de pixelmaten voor de screenshots zijn niet opnieuw bevestigd.
- Of `toolbarVerticalEdge` binnen de `ToolbarItem` van een sheet al gezet is (omgeving van de inhoud), en of het
  systeem een `Label` daar als symbool toont. Zo niet: de knoppen blijven zoals voorheen (geen regressie, wel geen fix).
- Of `GeometryProxy.safeAreaInsets.top` van de achtergrond van de detailpagina het volledige bovenste veilige gebied
  geeft (anders 0 en dus de vaste waarde, zoals voorheen).
- Er is niets gecompileerd (geen Swift/Xcode in deze omgeving): de nieuwe code is alleen nagelezen.
