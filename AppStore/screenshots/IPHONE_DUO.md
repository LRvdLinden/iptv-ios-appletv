# iPhone Duo-screenshots (build 202, versie 1.1.4)

Nieuw, naast de bestaande sets (niets vervangen). Per taal (nl-NL, en-US) in `iphone-duo-inner/`:
1 Home · 2 Tv-gids met live beeld · 3 Categorieën · 4 Werkt op al je apparaten.
Maat **2007×2853** (binnenscherm, staand), PNG zonder alfakanaal.

## Status bij Apple (gelezen op 30-11-2026)
- Maten volgens *Screenshot specifications*: buitenscherm 1398×2034 / 2034×1398, binnenscherm 2007×2853 / 2853×2007.
- **Uploaden kan nog niet**: App Store Connect heeft nog geen iPhone Duo-keuze (Apple DTS: "later this year"). Bewaar deze set tot het
  kan; de API kent ook nog geen Duo-schermtype. Gebruik de iPhone 6,9"-screenshots niet als vervanging.
- Screenshots zijn nu optioneel; vanaf april 2027 verplicht voor apps met de iOS 27.1-SDK of nieuwer (volgens de Apple-pagina).
  Met Duo-screenshots krijgt de winkelpagina het label *Made for iPhone Duo*.

## Wat er niet is
- **Buitenscherm (1398×2034)**: niet gemaakt. De recreatie kent alleen de vaste iPhone-indeling (402×874 pt); hoe Bingr op
  het buitenscherm (± 466×678 pt) indeelt is niet te weten zonder Duo-simulator of -toestel.
- **Detail en profielen**: niet opgenomen; de recreatie van die twee schermen op 626 pt breed klopte niet (afgesneden titel,
  overlappende knop).
- Dit zijn **recreaties** (HTML naar de SwiftUI-code, build 202-gedrag van de tv-gids: smaller livebeeld), geen opnames. Vervang
  ze door simulatoropnames zodra de Duo-simulator er is.

Opnieuw maken: `CHROME=<pad naar chromium> python3 AppStore/generator/render.py iphone-duo`
