# Tweestapsverificatie (2FA): ontwerpnotitie (build 235, nog niet gebouwd)

**Status:** alleen ontwerp. Te groot voor build 235 (raakt Auth, alle apps, de login-functie en het beheer).

## Doel
Een account kan een tweede factor inschakelen (TOTP), zodat een gestolen wachtwoord of een doorgestuurde tv-koppelcode niet genoeg is. Optioneel, standaard uit; geen afhankelijkheid van sms.

## Aanpak
- **Supabase Auth MFA (TOTP)** gebruiken in plaats van zelf bouwen: `auth.mfa.enroll/challenge/verify` (AAL1 → AAL2). Geen eigen geheimen in onze tabellen; herstelcodes zelf (zie onder).
- **Functie `login`** (build 141) is het enige pad dat wachtwoorden controleert (`login_via_function_required`): die krijgt een tweede stap. Antwoord bij een account met MFA: `200 {mfa_required:true, factor_id, challenge_token}`
  (kortlevend, 5 minuten, eenmalig, alleen de hash in de database); daarna `POST login {challenge_token, code}` → sessie op AAL2. Foute codes tellen mee in dezelfde blokkade per account (`auth_password_failures`).
- **Gevoelige acties** (`delete_account`, `export_account`, geheimen wijzigen, `approve` van een tv) vragen AAL2 als het account MFA heeft: de JWT-claim `aal` controleren in `authed()` van device-auth.
- **Tv-koppeling (QR-login)**: de telefoon die goedkeurt is al AAL2; de tv krijgt een gewone sessie. Geen tweede scherm nodig.
- **Herstel:** 10 eenmalige herstelcodes (willekeurig, alleen SHA-256 in `account_recovery_codes`, één keer te gebruiken), plus herstel via de supportsite met mailverificatie en een wachttijd van 7 dagen (melding naar het adres).
- **Apps:** instellingen → "Tweestapsverificatie" met QR-code (otpauth://), bevestigen met een code, herstelcodes tonen. Web, iOS/tvOS/macOS, Android, Windows; Apple TV en Android TV tonen alleen de invoer (de inrichting gaat op de telefoon of het web).

## Afhankelijkheden
- Auth-instelling MFA TOTP aan (Management API `config/auth`, `mfa_totp_enroll_enabled`, `mfa_totp_verify_enabled`) in de workflow *Backend*.
- Wijziging aan de Custom Access Token hook (claim `aal`) en aan de functie `login` (contract uitbreiden, oude apps blijven werken zolang het account geen MFA heeft).
- Alle apps moeten `mfa_required` kennen vóór iemand het kan aanzetten (anders sluit een oude app iemand buiten): aanzetten pas als de laatste app-build met de nieuwe stap in de winkel staat (minimale versie via `app-update`).
- Beheer: zien of MFA aan staat (ja/nee), MFA uitzetten na identiteitscontrole (auditlog), tellingen.
- Tests: TOTP-testvectoren, blokkade, herstelcodes één keer, oude app zonder MFA ongewijzigd.

## Risico's
Buitengesloten gebruikers (herstelproces moet kloppen voor de start), klokafwijking (±1 stap toelaten), support-misbruik (altijd mailverificatie + wachttijd).
