# Bingr — App information for App Store Connect (version 1.1.7, build 221)

Everything below is derived from the code (`project.yml`, `Shared/PrivacyInfo.xcprivacy`, `Shared/Account/*`,
`docs/ACCOUNT.md`, `docs/PREMIUM_APPLE.md`, `Bingr.storekit`) and the privacy statement on bingr.online.
Fields only Léon can fill in are marked **TODO**. The Dutch (nl-NL) metadata in `metadata/nl-NL/` still describes 1.0.5 and has not been updated.

## General Information

| Field | Value |
|---|---|
| Name | Bingr: IPTV Player (en-US) — or keep the current name in ASC |
| Bundle ID | `nl.lrvdlinden.bingr` (iOS/iPadOS, tvOS and macOS: one app record, universal purchase) |
| SKU | `nl.lrvdlinden.bingr` (or the existing SKU in ASC) |
| Apple ID | 6821401598 (apps.apple.com/nl/app/bingr/id6821401598) |
| Team ID | EU3UY476T6 |
| Version / build | 1.1.7 / 221 (iOS, tvOS and macOS) |
| Primary language | Dutch (nl-NL); this package updates en-US only |
| App languages | English, Dutch, German, French, Spanish, Italian, Portuguese, Turkish, Polish, Arabic, Chinese (Simplified) — `CFBundleLocalizations` |
| Platforms | iPhone, iPad (iOS 17+), Apple TV (tvOS 17+), Mac (macOS 14+, own native app). No Apple Watch, no Vision Pro |
| Primary category | **Entertainment** (matches `LSApplicationCategoryType`) |
| Secondary category | **Photo & Video** |
| Copyright | © 2026 PixelForges |
| License Agreement | Apple Standard EULA (bingr.online/voorwaarden/ applies in addition) |
| Support URL | https://support.bingr.online |
| Marketing URL | https://bingr.online |
| Privacy Policy URL | https://bingr.online/privacy.html |
| Encryption | `ITSAppUsesNonExemptEncryption = false` (standard HTTPS only) |

### Content Rights
**Does your app contain, show, or access third-party content? → Yes.**
- Bingr contains no content of its own. It plays streams from sources the user adds (own IPTV subscription, M3U, Xtream Codes, MAC portal, own media server); the user is responsible for the rights to them (guideline 5.2.3).
- Title information and images in the app come from the TMDB API (attribution in Settings > About; used under TMDB's API terms). Streaming data: JustWatch (attribution in About). Trailers via YouTube.
- **Store images (since this package):** the screenshots and marketing images of en-US show real covers of this week's popular movies and series, taken from the same TMDB data the app's intro screen shows. Titles, covers and years are real; descriptions, ratings, genres and episodes are not shown for them. Channel names, programmes and logos in the guide remain invented. Review risk: App Review may ask about the rights to posters and titles; the answer is TMDB's API terms and the attribution in About.

### Age Rating (questionnaire)
Bingr supplies no content itself; all questions about violence, sex, profanity, drugs, gambling, horror etc. → **None**.
- Unrestricted Web Access: **No** (no browser in the app; trailers via the YouTube player, links to own sites).
- User-Generated Content / chat: **No** (support tickets are only between the user and Bingr support).
- Messaging, Gambling, Contests, Medical: **No**. Parental Controls: **Yes** (kids profiles with age limit and PIN).
- **TODO (Léon's choice):** users can load any stream, including adult content from their own provider. Apple sometimes asks for a higher age on IPTV players; consider an *Age Rating Override* → 18+ if App Review asks.

## App Privacy (privacy label)

**Tracking: No** (no ATT, no ads, no analytics SDKs; `NSPrivacyTracking = false`).
External SDKs: only VLCKit (playback, collects nothing). No Firebase, no crash SDK, no ad SDK.

| Data type (ASC) | Collected | Linked to user | Tracking | Purpose | Where in the code |
|---|---|---|---|---|---|
| Contact Info › Name | Yes | Yes | No | App Functionality | first and last name when creating an account (`/auth/v1/signup`) |
| Contact Info › Email Address | Yes | Yes | No | App Functionality | sign-in, account, support |
| User Content › Photos or Videos | Yes (optional) | Yes | No | App Functionality | own profile photo (`uploadPhoto`) |
| User Content › Customer Support | Yes | Yes | No | App Functionality | support tickets in the app |
| User Content › Other User Content | Yes | Yes | No | App Functionality | profiles, servers (encrypted), lists, collections |
| Identifiers › User ID | Yes | Yes | No | App Functionality | account id |
| Identifiers › Device ID | Yes | Yes | No | App Functionality | own `device_id` (UUID) per device, device management and screen limit |
| Usage Data › Product Interaction | Yes | Yes | No | App Functionality | what is watched (`stream_start`), viewing history 8 days, statistics |
| Location › Coarse Location | Yes (country code from the network only, no IP) | Yes | No | Analytics | country overview in the admin |
| Diagnostics › Crash Data / Other Diagnostic Data | Yes (only if the user sends it with a ticket) | Yes | No | App Functionality | Diagnostics in Support |

Not collected: precise location, contacts, health, browsing history, search history (search runs locally or against the user's own server), audio, sensitive info.
Purchases: payments go through StoreKit and Apple; Bingr receives the subscription or Lifetime status for the account (Apple server notifications), not card or payment details.
**TODO (Léon):** check in ASC whether the App Privacy answers need a *Purchases › Purchase History* entry now that the account stores the purchase status; the manifest and label above predate the StoreKit purchases.

> **TODO (code, not changed in this package):** `Shared/PrivacyInfo.xcprivacy` still lists only Email Address and User ID.
> A matching manifest also needs Name, Device ID, Product Interaction, Customer Support, Other User Content,
> Photos or Videos, Coarse Location and (optionally) Crash/Diagnostic Data — in a later Apple build.

Privacy texts: `metadata/privacy/` (NL/EN summary and the short text for the **Apple TV Privacy Policy** field).

## App Accessibility (Accessibility Nutrition Labels)

Only what can be verified in the code is claimed:

| Feature | iPhone | iPad | Mac | Apple TV | Reason |
|---|---|---|---|---|---|
| Dark Interface | ✓ | ✓ | ✓ | ✓ | the app is always dark (`UIUserInterfaceStyle: Dark`) |
| VoiceOver | not claimed | not claimed | not claimed | not claimed | labels on many buttons (e.g. TV guide), but not all screens reviewed |
| Voice Control | not claimed | not claimed | not claimed | – | not tested |
| Larger Text | not claimed | not claimed | not claimed | – | fixed font sizes (`.system(size:)`) |
| Differentiate Without Color Alone | not claimed | not claimed | not claimed | not claimed | NOW uses text + colour, but not reviewed everywhere |
| Sufficient Contrast | not claimed | not claimed | not claimed | not claimed | not measured |
| Reduced Motion | not claimed | not claimed | not claimed | not claimed | partly (background motion and checkmark), not everywhere |
| Captions / Audio Descriptions | n/a | n/a | n/a | n/a | Bingr has no content of its own; subtitles from the stream and via OpenSubtitles can be played |

## Subscriptions and payments (since build 181)

- **Plans:** after a 3-day free trial for new accounts, the user chooses *Bingr Premium* or *Bingr Lifetime*. Everything is bought in the app with StoreKit 2 (`PremiumStore.swift`, paywall "Choose your plan", `PremiumPaywall.swift`).
- **Subscriptions** (one group, *Bingr Premium*, per Apple Account, no Family Sharing): `bingr.premium.monthly` (1 month), `bingr.premium.sixmonths` (6 months), `bingr.premium.yearly` (1 year). Each has an introductory offer of 3 days free, for new accounts only (`trial_days` = 3). Prices are shown from StoreKit (`displayPrice`), not hard-coded.
- **Lifetime:** `bingr.lifetime4999`, non-consumable, one-time, no trial. The earlier product `nl.lrvdlinden.bingr.lifetime` stays valid for existing owners.
- **Required subscription information** (price, period, auto-renewal, cancellation, Restore Purchases, Terms of Use, Privacy) is in the paywall and in the description (block "SUBSCRIPTION INFORMATION"). Restore Purchases and Manage Subscription are on the plan screen and in Settings > Subscription.
- **Server switches** (`app_settings.premium`: `enabled`, `new_from_apple`, `existing_from` = 2026-12-01) decide for whom the plan screen applies; existing users keep their servers, profiles and settings.
- No external payment links, QR codes or website prices in the Apple apps (`upgrade.link.apple = false`).
- The description and screenshots name no prices. App Review: see `metadata/review_information/notes.txt`.
