# Jellyfin-, Plex- en Emby-bronnen: ontwerpnotitie (build 235, nog niet gebouwd)

**Status:** alleen ontwerp. Het bronformaat kent de soorten al (`"Plex"`, `"Jellyfin"`, `"Emby"`, `"Stremio"` in docs/ACCOUNT.md "Bron"), inclusief `secrets` voor tokens; de apps en de proxy ondersteunen ze nog niet.

## Doel
Films en series van de eigen mediaserver van de gebruiker tonen en afspelen in Bingr, naast IPTV-bronnen, met dezelfde Mijn lijst, Verder kijken en profielen.

## Aanpak
- **Catalogus:** per soort een `SourceAdapter` in de apps (zelfde protocol als Xtream/M3U: lijst categorieën → titels → afspeel-URL). Jellyfin/Emby: REST (`/Users/AuthenticateByName`, `/Items`, `/Videos/{id}/stream`); Plex: plex.tv-aanmelding (PIN-flow), `/library/sections`, `/library/metadata`, transcoderen via `/video/:/transcode/universal`.
- **Tokens:** altijd in `secrets` van de bron (versleuteld op de server, in de sleutelhanger lokaal), nooit in URL's die naar de server gaan of in logs. Plex- en Jellyfin-tokens worden door de gebruiker zelf aangemaakt (geen gedeelde client-sleutel van ons).
- **Afspelen via de web-proxy:** de webspeler kan een server in het LAN of met een eigen certificaat niet rechtstreeks bereiken (CORS, mixed content). De proxy laat nu **publieke** hosts toe en blokkeert privé-IP's (SSRF-bescherming): een Jellyfin in het thuisnetwerk werkt dus alleen in de apps, niet in de webspeler. Een publiek bereikbare server (eigen domein, reverse proxy) werkt overal. Geen uitzondering voor privé-adressen in de proxy.
- **Voortgang en Mijn lijst:** items krijgen een id met het bron-id ervoor (`<server-id>|<soort>-<id>`, zoals `profile.<id>`-secties al doen); `progress` en `myList` blijven onveranderd (zie docs/SYNC221.md), dus sync over apparaten werkt zonder serverwijziging. Kijktijd telt mee in `stream_start`/`watch_stats` met `kind` movie/episode.
- **Limieten:** bronnenlimiet per plan blijft gelden; de streamlimiet van Bingr telt hier net zo (los van de limiet van de mediaserver).

## Afhankelijkheden
- Apps: adapter per soort, inlogscherm per soort, ondertiteling en audiosporen (Plex/Jellyfin bieden ze per stream), transcoderen vs. direct afspelen, HLS-keuze.
- Proxy: alleen als webondersteuning gewenst is; dan headers (`X-Emby-Token`, `X-Plex-Token`) doorgeven zonder in logs; tokens via de `Authorization`-kop van de POST, niet in de query.
- Server: geen schemawijziging nodig; `put_sources` bewaart al alle soorten. `diagnostics` (diagnose-bijlage) moet tokens strippen (`secrets`, `X-Plex-Token=`), getest in `diagnostics_test.ts`.
- Privacy: in de privacyverklaring vermelden dat mediaserver-gegevens alleen de inloggegevens (versleuteld) en de bron-URL zijn, geen titels of bestanden.
- Tests: fixtures met antwoorden per soort, tokens nooit in logs, proxy weigert privé-adressen.

## Risico's
Grote verschillen per serverversie, transcoderen kost bandbreedte bij de gebruiker thuis, Plex-aanmelding via hun PIN-dienst (afhankelijk van plex.tv).
