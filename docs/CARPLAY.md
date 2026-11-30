# CarPlay (build 171)

De code voor radio in CarPlay staat klaar (`iOS/CarPlay/CarPlaySceneDelegate.swift`): een lijst met radiozenders
(favorieten bovenaan) en Now Playing (`CPNowPlayingTemplate`). Apple heeft de entitlement gegeven:
vanaf build 172 staan de entitlement en de CarPlay-scene in `project.yml` (stap 3 hieronder is gedaan).

## Wat Léon moet doen

1. Bij Apple de CarPlay-entitlement aanvragen: <https://developer.apple.com/contact/carplay/> → soort **Audio**
   (`com.apple.developer.carplay-audio`) voor de bundle-id `nl.lrvdlinden.bingr`.
2. Na goedkeuring in het Developer-portaal het provisioningprofiel van `nl.lrvdlinden.bingr` (iOS) opnieuw laten maken
   (de entitlement moet erin staan; automatisch ondertekenen in Xcode doet dat vanzelf na het vernieuwen).
3. In `project.yml`, target **Bingr** (iOS):

   - onder `entitlements:` → `properties:` deze regel toevoegen:

     ```yaml
             com.apple.developer.carplay-audio: true
     ```

   - onder `info:` → `properties:` → `UIApplicationSceneManifest:` → `UISceneConfigurations:` (naast
     `UIWindowSceneSessionRoleExternalDisplayNonInteractive`) toevoegen:

     ```yaml
             CPTemplateApplicationSceneSessionRoleApplication:
               - UISceneConfigurationName: CarPlay
                 UISceneDelegateClassName: $(PRODUCT_MODULE_NAME).CarPlaySceneDelegate
     ```

4. Nieuwe build: in de CarPlay-simulator (Xcode → I/O → External Displays → CarPlay) of in de auto testen.

Zonder stap 1 en 2 weigert Xcode het ondertekenen zodra de regel uit stap 3 erin staat; zet hem er dus pas daarna in.

## Hoe het werkt

- De zenderlijst komt uit `RadioPlayer.shared.stations()`: de radiozenders van de open server, al gefilterd voor het
  actieve profiel (kinderprofiel: alleen toegestane zenders), favorieten bovenaan.
- Kiezen = `RadioPlayer.play` (alleen geluid, telt als stream met `kind: "radio"`), daarna Now Playing.
- Vorige/volgende zender via de knoppen in Now Playing (`MPRemoteCommandCenter`).

## Video in CarPlay (build 202, versie 1.1.4)

Code: `iOS/CarPlay/CarPlayVideo202.swift` (speler), `iOS/CarPlay/CarPlaySceneDelegate.swift` (tabblad **Video**, lege staten)
en de pure beslislogica `Shared/Account/Build202CarPlay.swift` (met tests in `tools/selftest/main.swift`).

### Entitlement: alleen `carplay-audio`

Apple heeft de entitlement **CarPlay Audio** uitgebreid voor apps met audio **en** video gemengd (CarPlay Developer Guide,
iOS 27.2; Apple Developer Forums, thread 851377). Audio + video in één app combineren kan niet ("multiple CarPlay
entitlements may not be combined"). Bingr houdt dus alleen `com.apple.developer.carplay-audio` (al in `project.yml`) en voegt
`com.apple.developer.carplay-video` **niet** toe. (Forum 843374 meldt bovendien dat de scene-callbacks wegblijven met de video-entitlement in de iOS 27-beta: nog een reden om hem niet toe te voegen.) Er is geen extra Info.plist- of scene-sleutel voor video bekend: dezelfde
`CPTemplateApplicationScene`-configuratie als voor radio. (Bron: Developer Guide en WWDC26-sessie 212; die noemen geen sleutel.)
Voorwaarde uit de Developer Guide: een audio-app die ook video in CarPlay toont moet **AirPlay-video** ondersteunen. De Apple-speler
van Bingr doet dat al (`allowsExternalPlayback`, build 57/179).

### Hoe het werkt

- Het tabblad **Video** (Live TV, Films, Series) verschijnt alleen als `CPSessionConfiguration.supportsVideoPlayback` waar is
  (iOS 27, door de auto gemeld; de auto meldt dit niet tijdens het rijden). De eigenschap wordt via KVC gelezen
  (`CarPlayVideoPlayer.supportsVideo`, met `responds(to:)`), zodat de code ook met een oudere SDK compileert; zonder de
  eigenschap blijft CarPlay zoals voor build 202 (alleen radio).
- Kiezen start `CarPlayVideoPlayer`: een `AVPlayer` met `allowsExternalPlayback`. Staat de auto stil en meldt hij video, dan
  stuurt het systeem het beeld naar het autoscherm. Valt de video weg (de auto rijdt), dan speelt het systeem zelf alleen het
  geluid door (Apple: "video isn't available -> audio-only"); Now Playing blijft staan.
- Vlak voor het starten wordt **opnieuw** gecontroleerd: toegang, profiel, of de auto nu video meldt en of de Apple-speler het adres
  kan openen (geen rtsp/udp; VLC kan geen AirPlay). Weigert de auto video alsnog: melding "Video is alleen beschikbaar als de auto
  stilstaat", er speelt niets (`Build202CarPlay.decide`).
- Volgorde: toegang -> adres -> `stream_start` (plan, limiet, fail-closed van build 201) -> pas dan afspelen. Een stream telt mee
  zoals in de app; radio of de iPhone-speler die overneemt stopt de CarPlay-video (`StreamSession.onReplaced`).
- Kinderprofiel: alleen zenders, films en series uit kindercategorieën (`KidsCategory`) en binnen het leeftijdsfilter
  (`ParentalControl.allowed`); categorieën op slot (pincode) zijn er niet, want in de auto kan geen pincode worden ingevoerd.
- Niet in CarPlay: voortgang bewaren ("verder kijken"), ondertitels/audiospoor kiezen, `CPPlaybackConfiguration` en de
  kaartoverlays (voortgangsbalk, "live"-badge): die API's komen uit de iOS 27-SDK en CI bouwt met Xcode 16; zodra CI op de
  Xcode 27 GM draait kunnen ze erbij.

### Lege staten (geen inlog in CarPlay)

CarPlay draait op de iPhone en gebruikt dezelfde sessie, hetzelfde profiel en dezelfde server als de app. Er is **geen**
inlog-, koppel- of tekstinvoerscherm in CarPlay. Is er iets niet in orde, dan toont het hoofdscherm een `CPInformationTemplate`
met een korte melding (alle talen via `L()`), en speelt er niets (een lopende radio of video stopt):

| Situatie | Melding (EN) |
| --- | --- |
| niet ingelogd | Open Bingr on your iPhone to sign in. |
| geen profiel gekozen | Open Bingr on your iPhone and choose a profile first. |
| geen server gekozen (na 12 s; eerst kan de app nog laden) | Open Bingr on your iPhone and choose a server. |
| "Verbinding vereist" (fail-closed, build 201) | Connection required. Open Bingr on your iPhone. |
| `activation_required` / `plan_required` (activeren of plan kiezen) | Open Bingr on your iPhone to choose a plan. |
| kinderprofiel zonder toegestane inhoud | No channels are allowed for this kids profile. |

Het scherm volgt de iPhone: wijzigt het account, het profiel of het plan, dan wisselt CarPlay vanzelf terug naar de tabbladen.
Beslislogica: `Build202CarPlay.denial` en `rootState` (getest in de zelftest).

### Testen

1. **CarPlay Simulator**: in *Additional Tools for Xcode* (Developer-downloads; vanaf Xcode 27 in Device Hub). Verbind de iPhone-simulator
   (of een toestel) en kies een voertuigconfiguratie **met videoondersteuning**; met een auto zonder video moet het tabblad Video
   ontbreken en alleen radio werken. Test beide.
2. Controleer: tabblad Video aanwezig -> film kiezen -> beeld in het simulatorscherm; auto zonder video -> geen tabblad; kinderprofiel
   -> alleen kindercategorieën; uitgelogd/geen plan/offline met verlopen recht -> informatiescherm.
3. In een echte auto: video werkt alleen als de koppeling het meldt (forum 854477: sommige auto's melden `videoPlayback` niet,
   dan blijft het bij audio; dat kan de app niet afdwingen).

### Onzekerheden (eerlijk)

- Niet te verifiëren zonder Xcode 27/auto: of **AirPlay-video onder alleen de audio-entitlement** zonder verdere stap het autoscherm
  haalt. Apple zegt dat een audio-app met video AirPlay-video moet ondersteunen en dat de gebruiker daarbij het autoscherm kiest als
  route op de iPhone (WWDC26/212); of de CarPlay-lijst zelf een route kan kiezen is onbekend. Valt het tegen, dan is de
  terugval: audio-only via Now Playing.
- Of de auto "geparkeerd" aan de app meldt: de app leest alleen `supportsVideoPlayback` (de wijzigingsmelding
  `limitedUserInterfacesChanged` is niet gebouwd: het Swift-type was in de SDK niet te gebruiken). Er is geen aparte park-API; de controle vlak voor het starten is de beste
  benadering. Apple: "Video availability is controlled by the system and can change at any time".
- Een nieuwe delegatemethode voor veranderingen van `supportsVideoPlayback` is niet gevonden; de lijst wordt opnieuw bepaald bij elke
  wijziging (profiel, plan, bibliotheek, beperking) en bij het kiezen.
- Builds met Xcode 27 beta kunnen niet naar App Store Connect; releasen kan pas met de GM/RC (forum 838529). Dit bestand is gecontroleerd
  op syntaxis zonder compiler; de eerste CI-run (`compileren`) is de echte controle.
