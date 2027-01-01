# Apple build 235: nieuwe functies

Pure logica staat in `Shared/Account/Build235.swift` (getest in `tools/selftest/main.swift`); opslag, planning en de brug naar
widgets in `Shared/Account/Build235Store.swift`; dunne UI in `Shared/UI/Screens/Build235Views.swift`. Alle teksten staan in de
11 talen van de app (`Shared/Resources/Translations.json`, widgets en Siri apart, zie onder).

- **Herinnering voor het einde van het abonnement** (iOS, iPadOS, macOS): de `exp_date` van Xtream wordt bij het inloggen
  (`XtreamClient.authenticate`) onthouden (`Build235ExpiryStore`). `Build235ExpiryCenter` plant per Xtream-bron lokale meldingen
  7 dagen en 1 dag voor het einde, om 10:00. Bij elke wijziging (bron erbij/weg/hernoemd, nieuwe einddatum, schakelaar) worden
  alle meldingen van dit soort (`bingr.expiry.*`) weggehaald en opnieuw gepland. Schakelaar: Instellingen > Algemeen > Meldingen
  (standaard aan; plant alleen als het systeem meldingen toestaat, bij aanzetten wordt zo nodig om toestemming gevraagd).
  Niet op Apple TV (geen meldingen).
- **EPG-tijdverschuiving** (alle Apple-apps): per zender (zendermenu) en per groep (zendermenu en het menu in de kopregel van
  Live TV), −12…+12 uur in stappen van 15 minuten en 1 uur. Per profiel en bron op dit apparaat bewaard
  (`Build235Store.shiftRules`), niet via de account gesynchroniseerd. Een eigen waarde voor de zender gaat voor die van de groep,
  die gaat voor `tvg-shift` uit de M3U (`Channel.tvgShift`). Toegepast in `PlaylistService.apply` (`Build235Apply.swift`): een
  verschoven zender krijgt een kopie van zijn programmalijst onder `<gids-id>#shift+<min>`; gids, lijst, zoeken, terugkijken en het
  archief (`archiveEPG`) volgen dat. Terugkijken gebruikt de gecorrigeerde begintijd (de terugkijk-correctie per zender blijft erbovenop).
- **Favorieten bovenaan** en **dubbele zenders invouwen** (alle Apple-apps): schakelaars in Instellingen > Algemeen > Zenderlijst,
  per profiel, standaard uit. Alleen in Alle zenders, een groep en Terugkijken. Invouwen: zelfde gids-id en kwaliteit, of dezelfde
  genormaliseerde naam (`CatalogNorm.channel`, minstens 3 tekens) en kwaliteit; de eerste blijft, de rest staat in het zendermenu
  ("Alternatief: ...") en de rij toont "+N".
- **Verder kijken en Favoriete zenders als widget** (iOS, iPadOS, macOS): `BingrWidgets/Build235Widgets.swift` (ook in de
  Mac-extensie), klein en middel. De app schrijft `shelf235.json` en kleine posters/logo's in de App Group
  (`Build235Bridge`); tikken opent `bingr://continue?key=` of `bingr://live?channel=`.
- **Top Shelf** (tvOS): extensie `BingrTopShelf` (TVServices) toont Verder kijken uit dezelfde bestanden in de App Group
  (`group.nl.lrvdlinden.bingr`, nu ook in de entitlements van de tvOS-app).
- **Siri en Opdrachten** (iOS, iPadOS, macOS): `Shared/Platform/Build235Siri.swift`: "Zet {zender} aan in Bingr" en "Ga verder met
  kijken in Bingr" (en Engelse zinnen). Nederlandse zinnen in `Shared/Resources/AppShortcuts.xcstrings`, titels in
  `Localizable.xcstrings`. De zenderlijst voor de keuze staat in `channels235.json` in de App Group.
- **Bediening vergrendelen**: bestond al op iPhone en iPad (zelfde iOS-app). Niet op de Mac (muis en toetsenbord) en niet op Apple TV.
