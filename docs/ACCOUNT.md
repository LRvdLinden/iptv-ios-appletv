# Bingr-account: contract (iOS, iPadOS, tvOS, macOS, Android, Android TV, Windows, website)

> **Samsung TV (Tizen) en LG-tv (webOS) worden niet meer ondersteund.** Wat hieronder over `tizen` en `webos` staat, is
> geschiedenis: de server herkent die platforms nog (bestaande apparaten, tickets en instellingen blijven bewaard), maar er
> komen geen builds, changelogpunten, statusmonitors of downloads meer voor.

Inloggen is **verplicht**. Flow: **splash → (geen geldige sessie) inlogscherm → "Wie kijkt er?" → app**. Met een geldige sessie gaat de app na de splash direct naar "Wie kijkt er?". Uitloggen brengt je terug naar het inlogscherm.

De account regelt het inloggen en bewaart de **profielen** (zonder pincodes en eigen foto's). Servers, voortgang, lijsten en pincodes blijven zoals ze zijn (iCloud op Apple, lokaal op Android). (Sinds build 144 gebruiken de Apple-apps geen iCloud meer, zie "Build 144".)

**Pushmeldingen** (registreren van apparaten, releasemeldingen, berichten uit het beheer en herinneringen via de functie `push`): zie [PUSH.md](PUSH.md).

## Profielen migreren en delen

Bestaande gebruikers houden al hun profielen: het inlogscherm komt vóór "Wie kijkt er?" en raakt geen lokale gegevens aan.

> **Sinds build 146** staan de profielen versleuteld en lezen en schrijven de apps ze via device-auth `get_profiles` /
> `put_profiles`; de REST-route hieronder is alleen nog voor apps van build 145 en ouder. Zie "Build 146".

Tabel `account_data`: één rij per account, `{user_id, profiles, updated_at}`. Lezen en schrijven gaat via PostgREST met de sessie van de gebruiker:
- Lezen: `GET {URL}/rest/v1/account_data?select=profiles,updated_at` + `apikey` + `Authorization: Bearer <access_token>`. Antwoord: `[]` of `[{profiles, updated_at}]`.
- Schrijven: `POST {URL}/rest/v1/account_data` + dezelfde headers + `Prefer: resolution=merge-duplicates,return=minimal`, body `{"user_id":"<user.id>","profiles":[…],"updated_at":"<ISO-8601 nu>"}`.

`profiles` is een lijst van objecten met deze velden:
- `id`: het bestaande profiel-ID
- `name`
- `avatar`: emoji, kleur en/of figuur `kidNN`, zoals de app het al opslaat; een eigen foto wordt niet meegestuurd
- `kids`: true of false
- `ageLimit`: getal of null
- `isMain`: true of false
- `order`: getal

Extra velden negeren en bewaren.

Na inloggen (en bij het starten met een geldige sessie):
1. Lees `account_data`.
2. Leeg op de server en lokaal wel profielen: **migreren**, dus de lokale profielen uploaden.
3. Lokaal geen profielen (alleen het automatische hoofdprofiel of niets) en op de server wel: **importeren**, dus de profielen lokaal aanmaken met hetzelfde `id` en zonder pincode.
4. Allebei: samenvoegen op `id`. Lokale profielen blijven. Profielen die alleen op de server staan, worden lokaal toegevoegd. Daarna wordt de samengevoegde lijst geüpload.

Wijzigingen in profielen (toevoegen, hernoemen, avatar, kinderprofiel, verwijderen) worden daarna geüpload: de hele lijst, met een korte vertraging. Een fout bij synchroniseren blokkeert de app nooit; het gebeurt stil op de achtergrond.

## Configuratie

- `SUPABASE_URL` (bv. `https://abcd1234.supabase.co`) en `SUPABASE_ANON_KEY` (publiek, `eyJ…` of `sb_publishable_…`).
- iOS: `Secrets.supabaseURL` / `Secrets.supabaseAnonKey`, ingebouwd door `tools/inject_keys.py` uit de omgevingsvariabelen. Ze staan alleen in `builtIn` en worden **niet** in de sleutelhanger gezet en niet in de app aangepast.
- Android: `BuildConfig.SUPABASE_URL` / `BuildConfig.SUPABASE_ANON_KEY` (build.gradle: `key("SUPABASE_URL")`, `key("SUPABASE_ANON_KEY")`).
- Zijn ze leeg, dan toont het inlogscherm "Accounts are not configured in this build." en is er (alleen dan) een knop "Continue without account". Zo blijft een build zonder sleutels bruikbaar.

## Endpoints (gewone REST, geen SDK)

Elke aanvraag krijgt de header `apikey: <ANON_KEY>` en `Content-Type: application/json`.

| Wat | Aanvraag | Antwoord |
|---|---|---|
| Account maken | `POST {URL}/auth/v1/signup` `{email, password, data:{lang, first_name, last_name}}` (`lang` = huidige app-taal, bv. `"nl"`; bepaalt de taal van de e-mails. `first_name` / `last_name` = voor- en achternaam, verplicht en opgeschoond, zie "Voor- en achternaam" hieronder) | 200: sessie (zie onder) **of** een user zonder `access_token`. Dan moet het e-mailadres eerst bevestigd worden: toon "Check your inbox to confirm your email address, then sign in." |
| Naam wijzigen | `PUT {URL}/auth/v1/user` `{data:{first_name, last_name}}` + `Authorization: Bearer <access_token>` (Mijn Bingr; `data` wordt samengevoegd met de bestaande user_metadata) | 200: user met `user_metadata`. **400** `{code:"PT400", message:"Names cannot contain links, email addresses or HTML.", detail:"first_name"\|"last_name", hint:"bingr_invalid_name"}`: naam geweigerd (zie "Voor- en achternaam"; met supabase-js 500). 401/403: sessie ongeldig |
| Inloggen | Vanaf build 141: `POST {URL}/functions/v1/login` `{email, password, device_id?, platform?}` (zie "Inloggen via de functie login (build 141)"; bij 404 terugvallen op:) `POST {URL}/auth/v1/token?grant_type=password` `{email, password}` | 200: sessie. 400: `error_code` is `invalid_credentials` ("Incorrect email or password.") of `email_not_confirmed` ("Confirm your email address first. Check your inbox.") |
| Vernieuwen | `POST {URL}/auth/v1/token?grant_type=refresh_token` `{refresh_token}` | 200: nieuwe sessie (sla het **nieuwe** refresh_token op). 400/401: sessie ongeldig, dus uitloggen. Netwerkfout: sessie houden (offline blijft de app werken). |
| Wachtwoord vergeten | `POST {URL}/auth/v1/recover?redirect_to=https%3A%2F%2Fbingr.online%2Freset` `{email}` | 200: altijd "If an account exists, you'll receive an email to reset your password." |
| Uitloggen | `POST {URL}/auth/v1/logout?scope=local` + `Authorization: Bearer <access_token>` | 204. Alleen de sessie van dít apparaat (zonder `scope=local` logt Supabase alle apparaten uit). Daarna altijd lokaal wissen, ook als dit mislukt. |
| Tv-code starten | `POST {URL}/functions/v1/device-auth` `{"action":"start","device":"Apple TV"}` | `{code, poll_secret, url, expires_in, interval}` |
| Tv-code pollen | idem `{"action":"poll","code","poll_secret"}` om de `interval` (3) seconden | `{status:"pending"}` / `{status:"expired"}` (nieuwe code starten) / `{status:"approved", token_hash, email}` |
| Tv-sessie ophalen | `POST {URL}/auth/v1/verify` `{"type":"magiclink","token_hash":…}` | 200: sessie |
| Tv koppelen (telefoon/Mac) | device-auth `{"action":"approve","code","name"?}` + `Authorization: Bearer <access_token>` | `{ok:true, device, name}` of 404 `{error:"invalid_code"}` of 400 `{error:"name_too_long"}` (naam max. 40 tekens; wordt de naam van het apparaat zodra het zich aanmeldt, en blijft staan) |
| Soort apparaat bij een code | device-auth `{"action":"code_info","code"}` + `Authorization` | `{ok:true, device, kind, label, created_at, age_s, expires_in}` (naamveld "Apple TV - …" en de bevestigingsstap; `age_s` = seconden sinds de code is aangemaakt, door de server berekend) of 404 `{error:"invalid_code"}` |
| Account verwijderen | device-auth `{"action":"delete_account","password":…}` + `Authorization: Bearer <access_token>` | `{ok:true}`, daarna lokaal uitloggen. Geen of fout wachtwoord: 403 `{error:"wrong_password"}` (account blijft); te vaak: 429 `{error:"rate_limited"}`; storing: 503 `{error:"unavailable"}` |

**Sessie** = `{access_token, refresh_token, expires_in, expires_at?, user:{id, email}}`. Bewaar `refresh_token`, `access_token`, `expires_at` (nu + expires_in) en `email`. Bewaar ze **alleen op dit apparaat**: op Apple in de sleutelhanger zonder iCloud-sync (refresh tokens zijn eenmalig, dus delen tussen apparaten werkt niet), op Android in de app-opslag. Bij het starten van de app: is er een refresh_token, ga dan door naar "Wie kijkt er?" en vernieuw op de achtergrond. Komt daar 400/401 uit, ga dan terug naar het inlogscherm.

Tv-code tonen als `K7Q-4MX` (3 + 3). Bij het invoeren hoofdletters maken en `-` en spaties weghalen.

### Voor- en achternaam (user_metadata `first_name` / `last_name`)

- **Bij het aanmaken van een account** vragen alle apps en de website (iOS/iPadOS/tvOS/macOS, Android/Android TV, Samsung TV, webspeler, bingr.online/koppelen/?mode=signup) **Voornaam** en **Achternaam** (verplicht) en sturen ze mee in `data` van `/auth/v1/signup` (Supabase `options.data`).
- **Opschonen** (overal gelijk: `Account.cleanName` in Swift/Kotlin, `BingrAuth.cleanName` op de site, `A.cleanName` in de webspeler, `cleanName` op Samsung TV, `personName()` in `supabase/functions/_shared/layout.ts`): stuurtekens en `<` `>` weg, witruimte samengevoegd, getrimd, max. **50 tekens** (Unicode-tekens). Leeg na opschonen = "Enter your first name." / "Enter your last name." en niets versturen.
- **Server**: de trigger `bingr_user_names` op `auth.users` (schema.sql) schoont de naam bij elk opslaan op en **weigert** een naam met een link of e-mailadres (`://`, `www.`, `@`), met `<` of `>`, of langer dan 50 tekens; Supabase Auth geeft dan een fout en er wordt geen account gemaakt of gewijzigd. Een lege naam of `null` haalt de sleutel weg.
- **Foutmelding bij een geweigerde naam (build 136)**: de trigger weigert met SQLSTATE **`PT400`** (was `22023`, wat Supabase Auth als **500** `unexpected_failure` doorgaf). Supabase Auth zet een SQLSTATE `PTnnn` om in HTTP-status `nnn` en stuurt dan `{code:"PT400", message:"Names cannot contain links, email addresses or HTML.", detail:"first_name"|"last_name", hint:"bingr_invalid_name"}`; de oude naam blijft staan. Dat geldt voor `PUT /auth/v1/user` (naam wijzigen) en voor `POST /auth/v1/admin/users` / `PUT /auth/v1/admin/users/{id}` (beheer, CI). Bij `/auth/v1/signup` weigert de hook `bingr_before_user_created` de naam al eerder (400, zie hieronder).
  - **Let op, supabase-js**: Supabase Auth geeft de `PTnnn`-status alleen door aan aanroepen **zonder** de header `X-Supabase-Api-Version` (curl, URLSession, OkHttp, `fetch`). supabase-js (`sb.auth.updateUser`) stuurt altijd `X-Supabase-Api-Version: 2024-01-01`; dan antwoordt Auth bij elke databasefout met **500** `{code:"unexpected_failure", message:"Error updating user"}`. Een trigger kan daar niets aan veranderen (er is geen "Before User Updated"-hook). Herken een geweigerde naam dus zo: 400 met `hint` `bingr_invalid_name`, **of** een 500 op `PUT /auth/v1/user` met alleen `data.first_name` / `data.last_name` (de naam was al opgeschoond, dus de naamregel is de enige reden). Toon dan "This name can't be saved. Don't use links or email addresses." (zoals Mijn Bingr op bingr.online, `nameBad`). Wil een client altijd de 400, dan roept hij `PUT /auth/v1/user` zelf aan met `fetch` (zonder die header).
  - Welke clients de naam wijzigen: alleen Mijn Bingr op bingr.online (`account/index.html`, supabase-js) en het beheer (functie `admin`, `user_set_name`, met een eigen controle vooraf: 400 `{error, field}`). De apps (Apple, Android, Samsung TV, webspeler) sturen de naam alleen mee bij het aanmaken van een account.
- **Bestaande accounts** hebben geen naam; de eigenaar vult die in via het beheer (functie `admin`, dezelfde sleutels) en de gebruiker zelf in Mijn Bingr (`PUT /auth/v1/user`).
- **E-mails** beginnen met **"Hoi <voornaam>,"** / **"Hi <first name>,"** als de voornaam bekend is, anders zonder aanhef (zoals voorheen): de accountmails (`supabase/templates`, `{{ if .Data.first_name }}…{{ end }}`; Supabase escapet met Go html/template), supportmails aan de klant (alleen als het ticket bij het account hoort (user_id) en naar het aantoonbaar bevestigde adres ervan gaat: bevestigen per e-mail verplicht en later bevestigd dan aangemaakt, zie `emailProven` in `support/logic.ts`), statusmails aan abonnees met een bevestigd Bingr-account op hetzelfde adres (`bingr_first_names`) en berichten uit het beheer. Mails aan support@ of de beheerder krijgen geen aanhef.

### Bescherming tegen nepaccounts (build 134)

Alleen op de server: geen captcha en geen app-update, dus ook voor de tv-apps en oudere builds. Bestaande regels blijven: bevestigen per e-mail verplicht (`mailer_autoconfirm` false) en de naamcontrole hierboven.

- **Auth-hook "Before User Created"** = Postgres-functie `public.bingr_before_user_created(event jsonb)` (schema.sql; aangezet door de workflow Backend, `pg-functions://postgres/public/bingr_before_user_created`). Hij draait bij elk nieuw account via `/auth/v1/signup` (niet bij bestaande adressen en niet bij accounts die het beheer of de CI via de admin-API maakt). Weigert, in deze volgorde:

  | Reden (`reason`) | Regel | Antwoord van `/auth/v1/signup` |
  |---|---|---|
  | `honeypot` (build 138) | `user_metadata.hp` is niet leeg: het verborgen veld van de webformulieren is ingevuld (zie hieronder) | **400** `Something went wrong. Please try again.` |
  | `too_fast` (build 138) | `user_metadata.fill_ms` is aanwezig en kleiner dan **1500** (formulier sneller verstuurd dan een mens kan) | **400** `Something went wrong. Please try again.` |
  | `rate_limit` | meer dan **3 nieuwe accounts per uur** of **10 per 24 uur** vanaf één netwerk (IPv4-adres of IPv6-/64); instelbaar in `app_settings.signup_limits` `{per_hour, per_day}` | **429** `Too many sign-ups from this network. Try again later.` |
  | `name` | voor- of achternaam met een link, e-mailadres of HTML, of langer dan 50 tekens (zelfde regel als de trigger: `bingr_person_name_invalid`) | **400** `Names cannot contain links, email addresses or HTML.` |
  | `disposable` | wegwerp-e-mailadres: het domein of een bovenliggend domein staat in `disposable_domains` (open lijst [disposable-email-domains](https://github.com/disposable-email-domains/disposable-email-domains), vast op een commit en sha256, plus een eigen lijst) | **400** `Use a permanent email address. Disposable email addresses are not accepted.` |

  Supabase geeft de melding door als `msg` met `error_code` `unknown`. **Wat de gebruiker ziet:** de apps (iOS/iPadOS/tvOS/macOS, Android/Android TV, Samsung TV, webspeler) kennen die code niet en tonen "Something went wrong. Please try again."; bingr.online/koppelen toont bij de 429 "Even wachten: er zijn te veel pogingen gedaan…". Daarom bevatten de meldingen geen woorden die de apps anders herkennen (already, banned, password, confirm). Een fout in de hook zelf = toestaan (nooit legitieme aanmeldingen blokkeren).
- **Honeypot en tijdmeting (build 138, alleen de webformulieren):** bingr.online/koppelen (ook vanaf Mijn Bingr en /upgrade, via `assets/js/auth-forms.js`, `BingrAuth.honeypot`) en de webspeler (`web/js/screens.js` → `A.signUp` in `web/js/account.js`) hebben een verborgen veld `website` (buiten beeld via de CSS-klasse `hp-field`, `tabindex="-1"`, `autocomplete="off"`, `aria-hidden`, label "Laat dit veld leeg" / "Leave this field empty"). Mensen zien het niet; bots vullen het in. Ze sturen in `options.data` mee:
  - `fill_ms`: altijd, de milliseconden tussen het tonen van het formulier (in de modus "account maken") en het versturen (`performance.now()`, afgerond);
  - `hp`: alleen als het veld gevuld is (dan wordt de aanmelding toch geweigerd). Na een fout maakt het formulier het veld weer leeg (een autofill bij een echte gebruiker blokkeert dan maar één poging).

  De apps (Apple, Android, Samsung TV) sturen ze niet: **ontbreken = toestaan**, net als `hp` leeg/null en een onleesbare `fill_ms`. De melding is bewust neutraal (geen hint voor bots); de site en de webspeler tonen "Er ging iets mis. Probeer het opnieuw." De trigger `bingr_user_names` haalt `hp` en `fill_ms` bij het opslaan weer uit `raw_user_meta_data`: ze staan nooit in het account, het beheer of de mails (die gebruiken alleen `lang` en `first_name`).
- **Privacy:** geen IP- of e-mailadressen opgeslagen. `signup_attempts` bewaart alleen `sha256(salt | netwerk)` (de salt staat alleen in de database, `signup_guard_secret`), tijd, toegestaan en reden; na **7 dagen** weg (dagelijks via `bingr_support_cleanup`).
- **Auth-limieten** (workflow Backend; strengere bestaande waarden blijven): `rate_limit_email_sent` max. 30 per uur, `rate_limit_otp` (aanmelden, wachtwoord vergeten, opnieuw sturen, `PUT /user`) max. 10 per IP per 5 minuten.
- **Onbevestigde accounts** verdwijnen na **48 uur** (pg_cron `bingr-unconfirmed-cleanup`, elk uur, `bingr_signup_cleanup`): alleen als het adres nooit bevestigd is, er nooit is ingelogd en er niets aan hangt (geen abonnement, aankoop, blokkade, supportticket, profielen of apparaten). Alleen het aantal wordt bewaard (`signup_cleanups`). Wie later alsnog wil, maakt gewoon opnieuw een account.
- **Beheer:** `bingr_admin_signup_guard()` (alleen aantallen: geweigerd per reden in 24 uur / 7 dagen (`rate_limit`, `disposable`, `name`, `honeypot`, `too_fast`), toegestaan, onbevestigd verwijderd), in het Overzicht van het beheer.
- **Testen:** `supabase/tests/signup_guard_test.sh` (unittests op een lege Postgres, ook in de workflow) en de job `registratie` (de regels met SQL, ook honeypot en tijdmeting, één echte aanmelding met een wegwerpadres, het opruimen met een tijdelijk account).

### Inlogbescherming

Workflow Backend, job *beveiliging* (`supabase/tests/login_guard.py`, `supabase/tests/security_advisor.py`).

- **Limieten per IP** (Supabase Auth, per 5 minuten; strengere bestaande waarden blijven): `rate_limit_token_refresh` 100 (`/token`: inloggen met wachtwoord en sessies verversen), `rate_limit_verify` 20 (`/verify`: links uit mails en de tv-koppeling), `rate_limit_otp` 10 (aanmelden, inloggen met link/OTP, wachtwoord vergeten, opnieuw sturen), `rate_limit_email_sent` 30 per uur. Daarboven geeft Auth 429 (`over_request_rate_limit`).
- **Wachtwoorden**: minimaal 8 tekens (`password_min_length`; bestaande kortere wachtwoorden blijven werken tot ze gewijzigd worden). Gelekte wachtwoorden (HaveIBeenPwned, `password_hibp_enabled`) worden geweigerd als het Supabase-plan dat toestaat; anders een waarschuwing in Backend. Te kort of gelekt = 422 `weak_password`.
- **Blokkade per account** (hook *Password Verification Attempt* → `public.bingr_password_attempt`, tabel `auth_password_failures`: alleen user_id en tijden, na 1 dag weg): 5 foute wachtwoorden binnen 15 minuten = dat account 15 minuten dicht, ook met het goede wachtwoord; elke volgende blokkade binnen 24 uur duurt twee keer zo lang (30, daarna 60 minuten, max. 60). Antwoord van `/token?grant_type=password`: **429** met `msg` "Too many attempts. Try again in 15 minutes." (aantal minuten volgt de blokkade). Gelukt = teller weg; bestaande sessies blijven werken. Geldt ook voor de wachtwoordcontrole van `delete_account` (dan 429 `rate_limited`). De hook is in Supabase alleen beschikbaar op het Team- of Enterprise-plan; staat het plan hem niet toe, dan meldt Backend dat (de functie staat klaar). Op het Free-plan geldt dezelfde blokkade via de functie login (zie "Inloggen via de functie login (build 141)").
- **Apps en website**: bij 429 op inloggen hoort de melding "Too many attempts. Wait a few minutes and try again." (website: *rateLimit* in `assets/js/auth-forms.js`; de Apple-apps tonen bij 429 op `/token` nu nog "Something went wrong. Please try again." — bijwerken in een volgende app-build). Bij `weak_password` hoort "Password must be at least 8 characters."; apps en website controleren zelf nog op 6 tekens en tonen "at least 6 characters" — bijwerken naar 8 (alle apps en bingr.online: aanmelden, reset, bevestigen, koppelen).
- **Eigen eindpunten**: device-auth `start` 10 per IP per 10 min; `code_info`/`approve` 30 per account en 60 per IP per minuut, en max. 20 **foute** koppelcodes per account en per IP per uur (429 `rate_limited`); `delete_account` 5 per account en 20 per IP per 10 min. support: nieuw ticket 5 per IP per uur (3 per e-mailadres), ticket openen 60 per IP per minuut, reageren 4 per ticket per minuut; billing 10 per account en 30 per IP per 10 min; title-meta 60 per IP per minuut; web-proxy 600 per account per minuut; admin (beheer) 5 fouten per IP = 15 min dicht en max. 60 pogingen per uur in totaal.
- **Blijvende controle** (na elke deploy): faalt als een tabel in `public` geen RLS heeft of de security-advisor van Supabase een ERROR geeft; WARN-bevindingen staan als waarschuwing in het log. Alle security-definer-functies in `public` zijn niet uit te voeren door `anon`/`authenticated`.

### Inloggen via de functie login (build 141)

De blokkade per account hierboven hangt aan de hook *Password Verification Attempt*, en die kan op het Free-plan niet aan. Daarom loopt inloggen met e-mail en wachtwoord vanaf build 141 via een eigen Edge Function, en gaat de directe route dicht met de **Custom Access Token hook** (die wel op het Free-plan beschikbaar is, net als Before User Created en Send Email). Geen Supabase-upgrade nodig.

**Contract (vast; alle apps en de website bouwen hiertegen):**

| | |
|---|---|
| Aanvraag | `POST {SUPABASE_URL}/functions/v1/login`, headers `apikey: <publishable key>` en `Content-Type: application/json`, body `{email, password, device_id?, platform?}` (`device_id`/`platform` optioneel, nu alleen geaccepteerd) |
| Gelukt | **200** met exact hetzelfde JSON als `/auth/v1/token?grant_type=password`: `access_token`, `token_type`, `expires_in`, `expires_at`, `refresh_token`, `user`. De bestaande sessiecode blijft gelijk; verversen gaat gewoon via `/auth/v1/token?grant_type=refresh_token` (ongewijzigd). |
| Fout wachtwoord / onbekend adres | **400** `{error_code:"invalid_credentials", msg:"Invalid login credentials"}` (ook bij lege of te lange invoer) |
| Niet bevestigd | **400** `{error_code:"email_not_confirmed", msg:"Email not confirmed"}` |
| Te veel pogingen | **429** `{error_code:"too_many_attempts", msg:"Too many attempts. Try again in 15 minutes.", retry_after:<seconden>}` + kopregel `Retry-After`. Voor de blokkade per account **en** voor de limieten per IP en per e-mailadres (en een 429 van Auth zelf: `retry_after` 60). |
| Geblokkeerd account | **403** `{error_code:"user_banned", msg:"User is banned"}` (zelfde herkenning als "Geblokkeerd account") |
| Storing | **503** `{error_code:"login_unavailable", msg:…}` (database of Auth onbereikbaar, sleutelprobleem) |
| Functie bestaat niet | **404** (oudere backend): terugvallen op de directe route `/auth/v1/token?grant_type=password` |

**Regels in de functie** (`supabase/functions/login`, logica in `logic.ts`; database: `bingr_login_begin` / `bingr_login_finish` in `schema.sql`):

- Limiet per IP: **30 pogingen per 10 minuten**; per e-mailadres: **10 per 15 minuten**. In `rate_limits` staan alleen gezouten hashes (`login_guard_secret`, alleen in de database), nooit het IP of het adres. Het IP komt uit de kopregels die het Supabase-platform zelf zet (`_shared/ip.ts`: `cf-connecting-ip`, anders de laatste waarde van `X-Forwarded-For`; alleen een geldig IP).
- Blokkade per account: dezelfde tabel en regels als de hook (`auth_password_failures` via `bingr_password_attempt`): 5 foute wachtwoorden binnen 15 minuten = 15 minuten dicht, ook met het goede wachtwoord; de volgende blokkades binnen 24 uur 30 en daarna 60 minuten (max. 60). De 5e fout geeft al de 429. Gelukt = teller weg. `email_not_confirmed`, `user_banned`, storingen en onbekende adressen tellen niet. Ook de wachtwoordcontrole van `delete_account` (device-auth) telt mee en is dicht tijdens een blokkade (429 `rate_limited`).
- Daarna controleert **GoTrue zelf** het wachtwoord: de functie roept `/auth/v1/token?grant_type=password` aan met een **secret key** (`sb_secret_…`, uit `SUPABASE_SECRET_KEYS`) en de kopregel **`Sb-Forwarded-For: <IP van de bezoeker>`**. Supabase Auth gebruikt dat IP dan voor zijn eigen limieten en het auditlog, mits `security_sb_forwarded_for_enabled` aan staat (zet Backend); het werkt alleen met een secret key (niet met publishable of de oude anon/service_role-sleutels).

**Afweging (waarom zo):** Supabase documenteert `Sb-Forwarded-For` + secret key precies voor server-side aanroepen ([Rate limits](https://supabase.com/docs/guides/auth/rate-limits)). Daarmee blijft GoTrue de enige die wachtwoorden controleert (hash-formaten, rehash, bans, `email_not_confirmed`, sessies, auditlog en de refresh-flow blijven precies zoals ze zijn), en telt de IP-limiet van `/token` (150 per 5 min per IP) per bezoeker in plaats van voor alle logins samen vanaf het IP van de Edge Function. Het alternatief (wachtwoord in Postgres controleren met pgcrypto `crypt()` en daarna een sessie uitgeven via `generateLink` + `verify`) dupliceert de wachtwoordlogica van GoTrue, ondersteunt niet elk hashformaat, geeft een sessie met `amr` `magiclink`/`otp` i.p.v. `password` en loopt via `/verify` (20 per 5 min per IP) en de mail-/OTP-limieten; dat is minder robuust. Ontbreekt de secret key, dan werkt login nog wel (met de publishable key, zonder IP-doorgifte) maar telt de IP-limiet van Auth alle logins via de functie samen: Backend waarschuwt dan.

**De directe route dichten (Custom Access Token hook):**

- `public.bingr_access_token_hook` (aangezet door Backend, `pg-functions://postgres/public/bingr_access_token_hook`, alleen uit te voeren door `supabase_auth_admin`) laat de claims altijd ongewijzigd. Alleen bij `authentication_method` **`password`** en met de schakelaar aan eist hij een **login-ticket** (`login_tickets`: user_id + tijd) van minder dan **60 seconden**, en verbruikt het (enkel gebruik). Geen ticket = **403** "Sign in with the latest version of Bingr." Verversen (`token_refresh`), inloglink/OTP (`magiclink`, `otp`, tv-koppeling via `/verify`), herstel (`recovery`), uitnodiging, aanmelden, e-mail wijzigen en de admin-API gaan nooit langs die eis. Een fout in de hook laat de aanvraag door (nooit iedereen buitensluiten).
- De functie login zet het ticket vlak voor zijn aanroep van `/token` (`bingr_login_begin`) en ruimt het na afloop op (`bingr_login_finish`); device-auth doet hetzelfde bij `delete_account` (`bingr_login_ticket`). Tickets ouder dan 5 minuten gaan bij elke poging weg; bij het verwijderen van een account gaan ze mee (cascade).
- **Schakelaar** `app_settings.login_via_function_required` (jsonb `true`/`false`, standaard **false**): uit = de hook laat alles door, dus oude apps loggen gewoon direct in. **Testmodus per account:** `app_metadata.bingr_login_ticket_required = true` (alleen via de admin-API te zetten) geldt voor dat ene account alsof de schakelaar aan staat; de rooktest gebruikt dat, zodat de schakelaar nooit kort aan hoeft.
- **Wanneer aan:** pas als vrijwel alle gebruikers een app ≥ build 141 hebben (beheer: appversies per apparaat, `register_device`/`heartbeat`) **en** alle web-clients via `/functions/v1/login` inloggen: de webspeler en Windows gaan meteen mee (geen app-store-update), net als bingr.online (`/koppelen`, Mijn Bingr, `/upgrade`) en support.bingr.online (`/mijn`, `/nieuw`), die nu supabase-js `signInWithPassword` gebruiken. Ook de CI-tests die nu direct `grant_type=password` gebruiken (backend.yml: Testen, blokkade, abonnementen, betalen, namen; `support_owner_e2e.py`, `all_mails_e2e.py`, `login_guard.py`) moeten dan eerst naar `/functions/v1/login`. Aanzetten: `update public.app_settings set value = 'true' where key = 'login_via_function_required';` (uit: `'false'`). Oude apps krijgen dan bij inloggen een fout (403 → "Something went wrong"); bestaande sessies blijven werken.
- Staat ooit (Team-plan) ook de hook *Password Verification Attempt* aan, dan tellen fouten via de functie dubbel (hook + functie); zet hem in dat geval uit of laat de functie het tellen.
- **Testen:** unittests `supabase/tests/login_function_test.sh` (SQL: limieten, blokkade oplopend, tickets, hook, schakelaar, testmodus, rechten) en `supabase/functions/login/logic_test.ts` (contract en foutcodes), beide blokkerend in Backend; job *beveiliging* draait `supabase/tests/login_function.py`: hook en IP-doorgifte aanzetten, rooktest (direct inloggen + verversen; mislukt = hook terug naar de vorige stand), login ok met een tijdelijk account, 5× fout → 429 `too_many_attempts`, directe `/token` zonder ticket geweigerd (testmodus) en zonder testmodus toegestaan, geen tickets over, IP-doorgifte (auditlog), schakelaar nog uit; daarna de accounts weg.

### Accountmails via de Send Email Hook (build 137)

Supabase Auth verstuurt de accountmails (bevestigen, wachtwoord vergeten, uitnodiging, inloglink, e-mailadres wijzigen, verificatiecode) **niet meer zelf** via SMTP. De mails van Auth (GoTrue) hadden geen `Message-ID`-kopregel, en Gmail en Outlook stelden ze daarom minutenlang uit of lieten ze vallen. Nu:

- **Send Email Hook** (Auth-config `hook_send_email_*`, gezet door de workflow Backend) → Edge Function **`auth-mail`** (`supabase/functions/auth-mail`, zonder JWT). Die controleert de Standard-Webhooks-handtekening (`AUTH_MAIL_HOOK_SECRET`, `v1,whsec_…`; de workflow maakt het geheim één keer, of opnieuw met de invoer `auth_mail_new_secret`) en rendert dezelfde templates (`supabase/templates/build.ts` maakt ook `auth-mail/templates.ts`). Daarna verstuurt hij via `_shared/mail.ts` (nodemailer met `BINGR_SMTP_*`, met Message-ID, Date en een tekstversie), net als de welkomstmail. Kopregel `X-Bingr-Mail: auth-<template>`.
- E-mailadres wijzigen met "Secure email change": twee mails. Supabase noemt de hashes andersom: `token_hash_new` hoort bij het huidige adres, `token_hash` bij het nieuwe.
- Mislukt het versturen, dan geeft Auth een fout (500) aan de app. Een soort zonder template (bv. een melding) wordt overgeslagen en de actie gaat gewoon door.
- De Auth-SMTP (`smtp_*`, afzender "Bingr") blijft ingesteld als terugval wanneer de hook uit staat.
- **Testen:** unittests `auth-mail/logic_test.ts` (die blokkeren de deploy) en de job `authmail` in Backend (ook in Diagnose als `mailtest`, met de invoer `alleen_mailtest`). Die doet een echte aanmelding naar een plus-adres van support@ en controleert via IMAP (`BINGR_IMAP_*`) dat de bevestigingsmail binnen 3 minuten aankomt, via de hook en met Message-ID. Daarna worden de testmails, het testaccount en de hookpoging verwijderd. Er komt geen ticket van: de afzender is noreply@ en de inbox-import negeert die.

## Schermen

**Inlogscherm op telefoon, tablet en Mac** (Netflix-stijl): zwarte achtergrond met een gedimde, licht vervaagde collage van posters (covers uit de bibliotheek als die er zijn, anders een donker verloop met rood), bovenaan het Bingr-logo. Daaronder een kaart met de kop **"Sign In"** of **"Create account"** (bij "Create account" eerst de velden **First name** en **Last name**), de velden **E-mail** en **Password** (met tonen/verbergen), een rode volle knop, en een foutmelding in oranje/rood onder de velden. Daaronder: "Forgot password?", en "New to Bingr? **Sign up now.**" / "Already have an account? **Sign in.**". Wachtwoord minimaal 6 tekens. Tijdens het laden een spinner in de knop.

**Inlogscherm op tv** (Apple TV, Android TV, Fire TV), zoals Netflix:
- Links: **"Sign in with your phone"**, "Scan the QR code with your phone's camera" + grote witte QR-code (de `url` uit start) + "Or go to **bingr.online/koppelen** and enter this code:" + de code groot (`K7Q-4MX`). De code ververst automatisch als hij verloopt. Onderaan "Waiting for confirmation…" met een spinner.
- Rechts, gescheiden door "OR": knop **"Sign in with email"**, die het e-mailformulier opent (tv-toetsenbord). Daarin ook "Create account".
- Is de tv gekoppeld, dan kort "Signed in as %@" en door naar "Wie kijkt er?".

**Mijn Bingr / Instellingen → sectie "Account"** (hoofdaccount en alle profielen zien de e-mail):
- "Signed in as %@"
- **"Link a TV"** (niet op tv): veld "Enter the code shown on your TV" + knop "Link". Bij succes "%@ is now signed in." (apparaatnaam), bij een fout "That code is invalid or has expired."
- **"Sign out"** met bevestiging "Sign out of Bingr on this device?"
- **"Delete account"** (verplicht volgens App Store-regels) met bevestiging "Delete your Bingr account? This can't be undone." Daarna uitloggen.

## Teksten (Engels = sleutel in Translations.json, 11 talen)

Sign In · Create account · Email · Password · Show · Hide · Sign up now. · New to Bingr? · Already have an account? · Sign in. · Forgot password? · Reset password · Send reset link · If an account exists, you'll receive an email to reset your password. · Incorrect email or password. · Confirm your email address first. Check your inbox. · Check your inbox to confirm your email address, then sign in. · Enter a valid email address. · Password must be at least 6 characters. · An account with this email already exists. · Something went wrong. Please try again. · No internet connection. · Sign in with your phone · Scan the QR code with your phone's camera · Or go to · and enter this code: · Waiting for confirmation… · Sign in with email · OR · Signed in as %@ · Account · Link a TV · Enter the code shown on your TV · Link · %@ is now signed in. · That code is invalid or has expired. · Sign out · Sign out of Bingr on this device? · Delete account · Delete your Bingr account? This can't be undone. · Accounts are not configured in this build. · Continue without account · First name · Last name · Enter your first name. · Enter your last name.

## Website

- `bingr.online/koppelen?code=XXXXXX` (oude link `bingr.online/tv` stuurt door): inloggen (of account maken) en de tv koppelen. Vóór het goedkeuren toont de pagina een bevestigingsstap: het apparaat zoals het dat zelf opgaf, hoe lang geleden de code is aangemaakt en de waarschuwing "Koppel alleen als deze code nu op je eigen scherm staat. Heeft iemand je deze link of code gestuurd? Koppel dan niet." Komt de code uit de link, dan moet de gebruiker hem nog een keer zelf intypen of aanvinken "Ik zie deze code op mijn eigen tv" voordat de knop werkt (tegen phishing met een doorgestuurde koppellink). bingr.online mag niet in een frame (`frame-ancestors 'none'`, `X-Frame-Options: DENY`).
- `bingr.online/bevestigen/?token_hash=…&type=…&lang=…[&next=…]`: alle links in de accountmails (bevestigen, wachtwoord, inloglink, uitnodiging, e-mailwijziging) gaan hierheen, nooit naar `…supabase.co/auth/v1/verify`. De pagina bevestigt pas na een klik (`POST /auth/v1/verify` met `token_hash`), zodat linkscanners de eenmalige link niet opmaken. Bij `recovery` gaat hij daarna door naar `bingr.online/reset`. `next` is de `redirect_to` van de aanvraag (bv. `koppelen/?code=…`, `web/`); alleen adressen op bingr.online worden gevolgd. De apps hoeven hiervoor niets te veranderen: de `redirect_to` bij wachtwoord vergeten mag blijven zoals hij is.
- `bingr.online/reset`: nieuw wachtwoord instellen (na `bevestigen/`, en voor oude links met `#access_token`).
- `assets/config.js` (`window.BINGR_SUPABASE = {url, anonKey}`) wordt bij de deploy uit de secrets gemaakt.

## Gekoppelde apparaten (max. 15, was 10 tot build 51)

Elk apparaat heeft een eigen, vaste **device_id** (UUID). Die wordt één keer aangemaakt en alleen lokaal bewaard: op Apple in de sleutelhanger zonder iCloud-sync, op Android in de app-opslag. Hij blijft bestaan na uitloggen.

Alle aanroepen gaan naar device-auth, met `Authorization: Bearer <access_token>`:

| Actie | Body | Antwoord |
|---|---|---|
| `register_device` | `{device_id, name, platform}` | `{ok, limit}`, of **403** `{error:"device_limit", limit, devices:[…]}` |
| `heartbeat` | `{device_id}` | `{ok}`, of `{revoked:true}`: het apparaat is verwijderd, dus direct lokaal uitloggen (zonder de logout-aanroep) en terug naar het inlogscherm. Sinds build 60: **401** bij een ongeldig/verlopen token (sessie vernieuwen en opnieuw proberen; alleen een mislukte refresh met 400/401 logt uit) en **503** als de server tijdelijk niet kan controleren (niets doen). |
| `list_devices` | `{device_id}` | `{limit, devices:[{device_id, name, platform, created_at, last_seen_at, signed_in_at, current}]}`, nieuwste gebruik eerst |
| `remove_device` | `{device_id}` | `{ok}`. De sessie van dat apparaat wordt ingetrokken, zodat het apparaat uitlogt. |

- **name**: de naam van het apparaat (op iOS `UIDevice.current.name`, op de Mac `Host.current().localizedName`, op Android `Settings.Global.DEVICE_NAME` of anders `Build.MODEL`).
- **platform**: een van `iPhone`, `iPad`, `Apple TV`, `Mac`, `Android`, `Android tablet`, `Android TV`, `Google TV`, `Fire TV`, `tizen` (Samsung TV, build 55), `browser` (webspeler op bingr.online, build 62).

**Wanneer de app wat aanroept**
- **Na elke geslaagde login** (e-mail of tv-koppeling): `register_device`.
  - Geeft dat `device_limit`, toon dan het scherm **"Too many devices"**: "Your account can be used on up to %d devices. Remove a device to sign in on this one." met de lijst en per apparaat een knop **Remove**.
  - Na het verwijderen opnieuw `register_device`. Lukt het daarna, ga dan door naar "Wie kijkt er?".
  - Met **Cancel** log je uit.
  - Lokaal onthouden: `deviceRegistered = true`.
- **Bij het starten, bij terugkeer naar de voorgrond en elke 5 minuten zolang de app open is**:
  - Als `deviceRegistered`: `heartbeat`. Geeft die `revoked`, dan uitloggen.
  - Zo niet (bijvoorbeeld bij een sessie van vóór build 39): `register_device`, met dezelfde afhandeling van de limiet.
- **Uitloggen** door de gebruiker: eerst `remove_device` voor het eigen apparaat, daarna de logout-aanroep en lokaal wissen.
- **Refresh met 400/401**: uitloggen (dit gebeurt al).

**Mijn Bingr → Account → "Devices"** (op alle platforms, ook op tv):
- Kop: "%d of %d devices".
- Lijst met:
  - een icoon per platform;
  - de **naam**, en het platform eronder;
  - "Linked %@" (datum, bijvoorbeeld 12 okt 2026);
  - "Last used %@" (relatieve tijd: "just now", "5 min ago", "yesterday", of een datum).
- Het eigen apparaat krijgt het label **"This device"** en als laatst gebruikt "Now".
- Per apparaat een knop **"Remove"**, met de bevestiging "Remove %@? It will be signed out." Remove bij het eigen apparaat betekent hetzelfde als uitloggen.

**Nieuwe teksten:** Devices · %d of %d devices · Linked %@ · Last used %@ · This device · Now · Remove · Remove %@? It will be signed out. · Too many devices · Your account can be used on up to %d devices. Remove a device to sign in on this one. · Cancel · just now · %d min ago · yesterday

Op de website staat hetzelfde beheer op `bingr.online/account`.

## Profielfoto's delen (build 40)

Eigen profielfoto's horen bij het account. Iedereen die met hetzelfde account inlogt, ziet dezelfde foto, op elk platform en los van iCloud of Apple ID.

**Opslag:** de privé-bucket `avatars`. Elk bestand staat op `<user_id>/<profiel_id>.jpg`, is JPEG, maximaal 512×512 pixels (vierkant bijgesneden) met kwaliteit 0,8, en maximaal 1 MB. Alleen de eigenaar heeft toegang. Alle aanvragen hebben de headers `apikey` en `Authorization: Bearer <access_token>`.

| Wat | Aanvraag |
|---|---|
| Uploaden of vervangen | `POST {URL}/storage/v1/object/avatars/<user_id>/<profiel_id>.jpg` met de headers `Content-Type: image/jpeg` en `x-upsert: true`, body: de JPEG-bytes |
| Downloaden | `GET {URL}/storage/v1/object/authenticated/avatars/<user_id>/<profiel_id>.jpg` |
| Verwijderen | `DELETE {URL}/storage/v1/object/avatars/<user_id>/<profiel_id>.jpg` |

**In `account_data.profiles`** krijgt elk profiel het veld `photo`:
- met foto: `{"path": "<user_id>/<profiel_id>.jpg", "updated": "<ISO-8601>"}`;
- zonder foto: `null`.

Het avatar-icoon wordt ook gewoon meegestuurd, zodat er altijd iets te tonen is.

**Lokaal bijhouden:** per profiel de `updated` van de foto die het apparaat heeft, de *photoVersion*.

**Synchroniseren**
- **Foto gekozen of gewijzigd op dit apparaat:** verklein de foto, upload hem, zet `photo` met `updated` = nu, sla die waarde lokaal op als *photoVersion* en upload de profiellijst (met de vertraging die er al is).
- **Foto verwijderd:** stuur DELETE (fouten negeren), zet `photo: null` en upload de lijst.
- **Bij lezen, migreren, importeren of samenvoegen:**
  - Is `photo.updated` op de server nieuwer dan de lokale *photoVersion*, of heeft het apparaat geen foto: download en bewaar de foto als profielfoto. Op Apple gaat hij ook zoals nu via iCloud.
  - Is `photo` `null` en kwam de lokale foto eerder uit de sync (er staat een *photoVersion*): verwijder de lokale foto.
- **Migratie:** heeft een profiel lokaal een foto en op de server niet (`photo` ontbreekt of is `null`, en het apparaat heeft geen *photoVersion*), upload de foto dan.
- **Wanneer:** bij het starten en bij elke heartbeat (elke 5 minuten) de `account_data` opnieuw lezen en deze regels toepassen. Zo verschijnt een nieuwe foto ook op apparaten die al open staan.
- **Fouten:** altijd stil, de app nooit blokkeren.

## App-sleutels van de server (build 41)

De repo is openbaar, dus de sleutels voor Trakt, OpenSubtitles, OMDb en TMDB worden niet in de app gebouwd. De app haalt ze op bij de server:

- **Aanroep:** device-auth `{"action":"config"}` met `Authorization: Bearer <access_token>`.
- **Antwoord:** `{traktClientID, traktClientSecret, openSubtitlesAPIKey, omdbAPIKey, tmdbAPIKey}`. Een waarde kan `""` zijn. Security L5 (server, 23-10-2026): `traktClientID`/`traktClientSecret` alleen voor Lifetime (functie `trakt`); ontbreekt een veld, dan houdt de app zijn opgeslagen waarde. Max. 60 aanvragen per uur per account (429 `rate_limited`).
- **Wanneer:** na elke login en bij het starten met een geldige sessie, op de achtergrond.
- **Bewaren:** alleen lokaal, op Apple in de sleutelhanger zonder iCloud, op Android in privé-instellingen. Zo werkt de app daarna ook offline.
- **Uitloggen:** de opgehaalde sleutels blijven staan.
- **Volgorde bij het opzoeken van een sleutel:** eerst wat de gebruiker zelf heeft ingevuld (de bestaande instelling), dan de sleutel van de server, dan de ingebouwde (`builtIn`, op Android `BuildConfig`).
- **Is de sleutel van de server binnen,** dan is `traktReady` / `openSubtitlesReady` waar. De gebruiker ziet dan gewoon **"Inloggen bij Trakt"** (koppelcode en QR) en **"Inloggen bij OpenSubtitles"** (gebruikersnaam en wachtwoord), en nooit het scherm "Koppelingen instellen".
- **"Koppelingen instellen"** blijft alleen bereikbaar als een sleutel ontbreekt, en als geavanceerde optie onderaan in Mijn Bingr.
- **Na het ophalen van de config:** UI verversen en `Secrets.reload()`, of iets vergelijkbaars, zodat Trakt en OpenSubtitles direct werken.

## Profielen volledig synchroniseren (build 41)

`account_data.profiles` wordt de bron van waarheid voor de profielen van een account: toevoegen, wijzigen en verwijderen. Pincodes blijven lokaal.

**Extra velden per profiel**
- `updatedAt` (ISO-8601): wanneer naam, avatar, `kids`, `ageLimit` of `order` voor het laatst lokaal is gewijzigd.
- `deleted: true` en `deletedAt` (ISO-8601): een tombstone. Een verwijderd profiel blijft als tombstone in de lijst staan, met alleen `id`, `deleted`, `deletedAt` en `updatedAt`, zodat andere apparaten het ook verwijderen. Tombstones ouder dan 90 dagen mogen bij het uploaden weg.

**Lokaal bijhouden:** per profiel de `updatedAt` van de versie die het apparaat heeft (de *localUpdatedAt*).

**Lokaal wijzigen**
- Profiel aanmaken, naam, avatar, kinderprofiel, leeftijdsgrens of volgorde wijzigen: zet `updatedAt` = nu, sla het lokaal op en upload de lijst (met de vertraging die er al is).
- Profiel verwijderen: verwijder het lokaal (met de lokale gegevens), zet er een tombstone voor in de lijst, verwijder de foto (DELETE in Storage) en upload de lijst.
- **Het hoofdprofiel** (`isMain`) kan nooit verwijderd worden en wordt nooit door een tombstone verwijderd.

**Toepassen van de server.** Dit gebeurt bij elke lezing: na login, bij het starten, bij terugkeer naar de voorgrond en bij elke heartbeat (elke 5 minuten). Per `id`:
- **Server-tombstone en lokaal profiel bestaat:** verwijder het lokaal, met de foto en de gegevens van dat profiel. Is dit het actieve profiel, ga dan terug naar "Wie kijkt er?".
- **Server actief en lokaal ontbreekt:** voeg het toe, zonder pincode.
- **Allebei actief:** is de `updatedAt` van de server nieuwer dan de lokale *localUpdatedAt*, neem dan `name`, `avatar`, `kids`, `ageLimit` en `order` van de server over. Anders blijft lokaal staan.
- **Lokaal actief en niet op de server:** dat is een nieuw lokaal profiel of een migratie, dus houden en uploaden.
- **Sortering:** op `order`.
- **Daarna:** is lokaal iets nieuwer dan de server, of ontbreekt het op de server, upload dan de samengevoegde lijst. Tombstones van de server blijven daarin staan.

**Ouder formaat zonder `updatedAt`:** behandel dat als heel oud (epoch). De regels voor migreren en importeren van build 38 blijven gelden.

## Servers en afspeellijsten via het account (build 43)

Servers horen bij het account. Na het (opnieuw) installeren, na een update en op een nieuw apparaat staat alles weer klaar zodra je inlogt. Opslag gebeurt via de Edge Function, die alles versleutelt (AES-GCM) met een sleutel die alleen de server kent. De database ziet de gegevens nooit leesbaar.

| Actie (device-auth, met `Authorization: Bearer <access_token>`) | Body | Antwoord |
|---|---|---|
| `get_sources` | `{}` | `{sources:[…], mainSourceID, updatedAt}`. Voor een nieuw account: `sources: []`, `updatedAt: null`. |
| `put_sources` | `{sources:[…], mainSourceID}` | `{ok, updatedAt}`. Stuurt altijd de **hele** lijst, inclusief tombstones. Maximaal 512 KB, 100 bronnen. Sinds build 60 voegt de server samen (zie "Build 60"). Security L4: meer niet-verwijderde bronnen dan het abonnement toestaat (Gratis 1) geeft 403 `{error:"server_limit", limit}`, tenzij het account er al zoveel had (bestaande servers blijven altijd staan). Planfout = Gratis-limieten (L3), er wordt nooit iets gewist. |

**Bron (gedeeld formaat, gelijk op iOS en Android)**

| Veld | Inhoud |
|---|---|
| `id` | UUID als tekst. Bewaar het exact; iOS gebruikt hoofdletters. |
| `name` | naam |
| `kind` | de raw value: `"M3U / M3U8"`, `"Xtream Codes"`, `"Stalker / MAC-portal"`, `"Plex"`, `"Jellyfin"`, `"Emby"` of `"Stremio"` |
| `avatar` | `{symbol, colorIndex, emoji?}`, net als bij profielen (iOS-symboolnaam, Android vertaalt met `AvatarMap`) |
| `m3uURL`, `epgURL`, `serverURL`, `username`, `macAddress` | tekst, `""` als het leeg is |
| `preferHLS` | true of false |
| `secrets` | `{ "<naam>": "<waarde>" }`: **alle** geheime velden die nu lokaal in de sleutelhanger of privé-opslag staan onder `playlist.<id>.<naam>`. Bijvoorbeeld `password`, en bij Plex, Jellyfin, Emby en Stremio ook tokens. Zoek alle sleutels met dat voorvoegsel op. |
| `apple`, `android` | optioneel, per platform een eigen blok met instellingen die bij deze bron horen. Denk aan categorieën aan/uit, hernoemde, verborgen of herschikte groepen en zenders. Elk platform leest alleen zijn eigen blok en bewaart het blok van het andere platform onaangeroerd. |
| `updatedAt` | ISO-8601 |
| `deleted`, `deletedAt` | `deleted: true` met `deletedAt` maakt er een tombstone van, zelfde regels als bij profielen. Tombstones ouder dan 90 dagen weg. |

`mainSourceID` is de actieve server van het account.

**Wie beheert:** alleen het hoofdaccount voegt servers toe, wijzigt ze en verwijdert ze; dat is al zo. Elk apparaat van het account leest ze en past ze toe, ongeacht het actieve profiel.

**Build 130: alle servers voor alle profielen.** Elk profiel (ook subprofielen) ziet en gebruikt **alle** servers van het account: de actieve server kiezen/wisselen, zoeken ("In je andere afspeellijsten"), Andere bronnen, andere bronnen van een zender, vernieuwen van alle servers, terugkijken en de lijsten over alle servers (build 128/129). Er is geen serverfilter of -toewijzing per profiel. Alleen toevoegen, wijzigen en verwijderen van servers (en groepen/zenders beheren: hernoemen, samenvoegen, volgorde) blijft bij het hoofdaccount. Kinderslot, leeftijdsgrens en verborgen categorieën van het profiel gelden per server, ook voor de andere servers. Kiest een subprofiel een andere server, dan geldt die keuze alleen voor dat profiel op dat apparaat (lokaal); `mainSourceID` verandert alleen vanuit het hoofdaccount. Opslag en formaat veranderen niet.

**Synchroniseren** volgt hetzelfde patroon als profielen. Het gebeurt na login (vóór "Wie kijkt er?", met maximaal 8 seconden wachten), bij het starten, bij terugkeer naar de voorgrond en bij elke heartbeat:
- **Server leeg en lokaal bronnen:** uploaden. Dat is de migratie van bestaande gebruikers, inclusief de wachtwoorden en tokens uit de sleutelhanger.
- **Lokaal leeg en server bronnen:** alles lokaal aanmaken met hetzelfde `id`, de `secrets` terugzetten in de sleutelhanger of opslag, het eigen platformblok toepassen, `mainSourceID` instellen en de bibliotheek laden. Dit is het geval na herinstallatie of op een nieuw apparaat.
- **Allebei:** per `id` geldt de nieuwste `updatedAt`. Tombstones verwijderen lokaal, inclusief de secrets en de cache van die bron. Daarna uploaden als lokaal iets nieuwer is of ontbreekt.
- **Lokaal wijzigen:** server toevoegen, wijzigen (ook wachtwoord) of verwijderen, en wijzigingen aan categorieën of groepen. Zet `updatedAt` = nu en upload met ongeveer 2 seconden vertraging.
- **Fouten:** stil. De app blijft werken met wat lokaal staat.

Op Apple blijft de bestaande iCloud-sync van servers ook werken. Omdat de `id`'s gelijk zijn, botst dat niet.

**Uitloggen:** de lokale servers blijven staan. Logt een **ander** account in op het apparaat, wis dan eerst de lokale servers, profielen en gegevens van het vorige account. Op Apple, waar iCloud ook servers kan leveren: wis lokaal en importeer daarna van het nieuwe account. Om dit te kunnen zien, onthoud je de user-id van het laatst ingelogde account.

## Alle overige gegevens via het account (build 44)

Alles wat iemand in Bingr instelt of opbouwt, komt na het (opnieuw) installeren of op een nieuw apparaat terug. De gegevens worden versleuteld opgeslagen per **onderdeel** (section), via device-auth met `Authorization: Bearer <access_token>`:

| Actie | Body | Antwoord |
|---|---|---|
| `get_state` | `{sections?: ["…"]}` (leeg = alles) | `{sections: {"<naam>": {data, updatedAt}}}` |
| `put_state` | `{section, data}` (`data` = JSON, max. 1 MB) | `{ok, updatedAt}` |
| `delete_state` | `{section}` | `{ok}` |

**Onderdelen.** Gedeelde sleutels hebben op iOS en Android dezelfde naam en betekenis. Platform-specifieke sleutels gaan in een blok `apple` of `android`; een platform bewaart het blok van het andere platform onaangeroerd.

| Section | Inhoud |
|---|---|
| `connections` | `trakt: {accessToken, refreshToken, expiresAt (ISO), username}` of `null`; `opensubtitles: {token, username, password?, baseURL?}` of `null` (precies wat de app nu lokaal bewaart om ingelogd te blijven). Plus `updatedAt`. |
| `settings` | `shared`: instellingen met dezelfde betekenis op beide platforms, zoals app-taal, speler-engine (`auto`/`apple`/`exo`/`vlc`, elk platform vertaalt naar wat het heeft), ondertitelgrootte, standaard audio- en ondertiteltaal, automatisch ondertitels, OpenSubtitles-standaardtaal, startscherm, verborgen tabbladen, intromuziek (vervallen, altijd `true`), verversinterval en kinderslot-instellingen die niet per server zijn. Daarnaast `apple: {…}` en `android: {…}` met de rest. Plus `updatedAt`. |
| `profile.<profielID>` | per profiel: `myList`, `favorites`, `progress` (`{key: {position, duration, updatedAt, …}}`), `watched` (set van sleutels), `history` (lijst met tijd), `recentChannels`, `prefs` (kijkvoorkeuren), `pin` (de pincode zoals de app hem nu bewaart, of `null`), `updatedAt`. Sleutels voor inhoud zijn op iOS en Android al gelijk (bijvoorbeeld `ep:<serieID>\|s-e`). Het precieze formaat staat bij "Build 60". |
| `reminders` | lijst met herinneringen van alle profielen, plus `updatedAt` (formaat: zie "Herinneringen per profiel") |

**Samenvoegen** (bij lezen: na login, bij het starten, bij terugkeer naar de voorgrond en bij elke heartbeat):
- **Lijsten en sets** (`myList`, `favorites`, `watched`, `recentChannels`): samenvoegen, maar een **verwijdering** moet doorkomen. Houd daarom per item `{id, removed?, at}` bij, of een aparte lijst `removed: {id: at}`. Per item wint de nieuwste `at`.
- **`progress`**: per sleutel wint de nieuwste `updatedAt`.
- **`history`**: samenvoegen op id of tijd, nieuwste eerst, maximaal 500 items.
- **Instellingen, `connections`, `pin` en `prefs`**: het geheel met de nieuwste `updatedAt` wint, niet per veld.
- **Trakt-tokens zijn eenmalig bij verversen.** Lees daarom eerst `connections` voordat je een Trakt-token ververst. Heeft de server nieuwere tokens (een later `updatedAt`), gebruik die en ververs niet. Na het verversen meteen `put_state` voor `connections`.
- **Uploaden:** bij elke lokale wijziging, met ongeveer 3 seconden vertraging. Voortgang tijdens het afspelen maximaal eens per 30 seconden en bij stoppen.
- **Profiel verwijderd** (tombstone): `delete_state` voor `profile.<id>`.
- **Ander account op dit apparaat:** zoals bij build 43 alles lokaal wissen, daarna alles importeren.
- **Fouten:** altijd stil. Lokaal blijft leidend tot er weer verbinding is.
- **Migratie:** is een onderdeel op de server leeg en is er lokaal iets, dan uploaden.

## Apparaten hernoemen en platformnamen (build 45)

- **Hernoemen:** device-auth `{"action":"rename_device","device_id","name"}` met `Authorization: Bearer <access_token>` geeft `{ok}`. De naam mag maximaal 60 tekens zijn. Daarna overschrijft `register_device` de naam niet meer.
- **Waar:** in de app bij Mijn Bingr → Account → Apparaten, per apparaat (ook het eigen apparaat). Dat geldt op iPhone, iPad, Mac, Apple TV, Android-telefoon, -tablet, Android TV, Google TV en Fire TV, en op bingr.online/account.
  - Er is een knop **"Rename"**. Die opent een tekstveld met de huidige naam, met de knoppen **Save** en **Cancel**. Op tv's gebruik je het tv-toetsenbord.
  - Nieuwe teksten: "Rename" · "Device name" · "Save".
- **Platformnamen** (`platform` bij `register_device`):
  - `iPhone`, `iPad`, `Mac`, `Apple TV`
  - `Android` (telefoon), `Android tablet`, `Android TV`, `Google TV`, `Fire TV`
  - Samsung TV (Tizen, build 55): `tizen`. Apps tonen dit als "Samsung TV" met een tv-icoon.
  - Android: `Fire TV` als `Build.MANUFACTURER == "Amazon"`. `Google TV` als het een tv is en `packageManager.hasSystemFeature("com.google.android.feature.GOOGLE_EXPERIENCE")` waar is, of als `Build.MODEL` "Chromecast" bevat of `Build.BRAND` "google" is. Anders `Android TV`.
- **Iconen per platform:** gebruik in de apparatenlijst dezelfde soort iconen als iOS.
  - iPhone: telefoon. iPad: tablet. Mac: laptop of computer. Apple TV: Apple TV-kastje.
  - Android: telefoon. Android tablet: tablet. Android TV, Google TV, Fire TV en Samsung TV (`tizen`): tv.
- **Delen op tv's:** op Apple TV, Android TV, Google TV en Fire TV staat **geen** deelknop (ook geen QR) op de detailpagina.

## Build 51: collecties, startscherm, terugkijk-correctie en webconsole

**Collecties** (eigen rijen, voor het hele account). State-section `collections` = `{items:[…], updatedAt}`. Elk item:

| Veld | Inhoud |
|---|---|
| `id` | UUID als tekst |
| `name` | naam |
| `image` | `{symbol, colorIndex}` zoals een avatar, of `{url}` voor een eigen plaatje (https-URL of TMDB-poster) |
| `kind` | `"manual"` of `"smart"` |
| `items` | bij manual: lijst `{type:"channel"\|"movie"\|"series", id}` met de lokale id's zoals de app ze gebruikt (bijvoorbeeld `x123`, `xv456`, `xs789`); die zijn op iOS en Android gelijk voor dezelfde server |
| `query` | bij smart: zoekwoorden, gescheiden door komma's (bijvoorbeeld `"sport, voetbal, F1"`) |
| `types` | bij smart: welke soorten mogen erin, bijvoorbeeld `["channel","movie","series"]` |
| `group` | optioneel: beperkt tot een categorie |
| `sourceID` | optioneel: beperkt tot één server |
| `order` | volgorde |
| `updatedAt` | ISO-8601 |
| `deleted`, `deletedAt` | tombstone, zelfde regels als bij profielen |

Samenvoegen: per item wint de nieuwste `updatedAt`.

**Startscherm per profiel.** In `profile.<id>` het veld `homeLayout` = `{rows:[{key, visible}], updatedAt}`.
- Vaste rij-sleutels:
  - `continue` (Verder kijken), `mylist`, `top10`, `foryou` (Voor jou), `recent` (Onlangs toegevoegd)
  - `live` (Live nu / favoriete zenders), `movies`, `series`
  - `categories` (rijen per categorie)
  - `collection:<id>` voor elke collectie
- Onbekende sleutels negeren. Nieuwe collecties komen standaard zichtbaar onderaan.
- Het hele object wint op `updatedAt`.

**Terugkijk-correctie per zender.** Elke bron in `get_sources`/`put_sources` krijgt het gedeelde veld `catchupOffsets: {"<channelID>": minuten}`. Een getal, mag negatief zijn, van −120 tot 120. Bij het afspelen van terugkijken wordt het begintijdstip met dit aantal minuten verschoven. Op iOS en Android gelijk; ook de website bewaart het onaangeroerd.

**Kleur per bron.** Elke bron heeft al `avatar.colorIndex`. Gebruik die kleur, uit dezelfde 8 paletten, als badge en accent bij zoekresultaten en waar meerdere bronnen door elkaar staan.

**Evenementzenders.** Herkennen gebeurt alleen lokaal en wordt niet gesynchroniseerd:
- **Herkenning:** zenders in een groep met `PPV`, `EVENT`, `EVENTS`, `LIVE EVENT`, `SPORTS EVENT` of `UFC/WWE/BOXING EVENTS` in de naam, of zendernamen met een datum/tijd en "vs"/"v"/"-" tussen twee namen.
- **Uitlezen** uit de naam: de wedstrijd, de datum en de tijd. Formaten zoals `12/10 20:45`, `2026-10-12 20:45`, `Oct 12 8:45pm`, met tijdzone als die erbij staat, anders lokaal.
- **Tonen:** een nette kaart met de titel (bijvoorbeeld "Ajax – PSV"), de begintijd in de lokale tijd ("vandaag 20:45") en het label **LIVE** zodra die begonnen is.
- **Live TV:** een eigen groep "Evenementen", gesorteerd op begintijd, met verlopen evenementen (meer dan 6 uur oud) onderaan of weg.

**Webconsole** (bingr.online/account → Servers):
- **Wie:** alleen het hoofdaccount; de website kan dat niet controleren, dus iedereen met de inlog kan het, net als in de apps.
- **Bekijken:** de lijst uit `get_sources`.
- **Toevoegen en wijzigen:** M3U (URL en EPG-URL), Xtream (server, gebruikersnaam, wachtwoord, HLS aan of uit) en Stalker (portal-URL en MAC-adres).
- **Plex, Jellyfin, Emby en Stremio:** alleen hernoemen en verwijderen, want daar is een login in de app nodig.
- **Hoofdserver** instellen.
- **Verwijderen** maakt een tombstone.
- **Bewaren:** onbekende velden, het `apple`- en `android`-blok, `secrets` die niet gewijzigd zijn, en `catchupOffsets` blijven onaangeroerd.
- **Wachtwoorden** worden nooit getoond; leeg laten betekent "ongewijzigd".
- **Tijd:** `updatedAt` wordt op nu gezet bij elke wijziging.
- **Collecties:** bekijken, hernoemen, verwijderen en smart-collecties maken via state-section `collections`.


## Build 51: maximaal 6 tegelijk kijken, 15 apparaten, wie kijkt er nu, kijkgeschiedenis van 7 dagen

- **Apparaten:** een account kan op maximaal **15** apparaten ingelogd zijn (dit was 10). Gebruik overal de `limit` uit het antwoord van de server, nooit een vast getal in de app.
- **Tegelijk kijken:** maximaal **6** apparaten tegelijk. device-auth, met `Authorization: Bearer <access_token>`:

| Actie | Body | Antwoord |
|---|---|---|
| `stream_start` | `{device_id, profile_id, profile_name, title, kind ("live"\|"movie"\|"episode"), content_id}` | `{ok}`, of **403** `{error:"stream_limit", limit, streams:[…]}` |
| `stream_ping` | `{device_id, title?, kind?, content_id?}` | `{ok}`, of `{stopped:true}`: deze stream telt niet meer (geen ping in 90 s, of gestopt op een ander apparaat), dus opnieuw `stream_start` (dat controleert de limiet opnieuw). Ook Multiview moet hierop reageren. |
| `stream_stop` | `{device_id}` | `{ok}` (build 235: ook `was_active`; idempotent, zonder lopende stream een no-op) |
| `list_streams` | `{}` | `{limit, streams:[{device_id, device_name, platform, profile_id, profile_name, title, kind, started_at, last_ping, signed_in_at}]}` |
| `watch_log` | `{days: 7}` | `{entries:[{device_name, platform, profile_id, profile_name, title, kind, content_id, started_at, ended_at, minutes}]}`, nieuwste eerst (max. 1000) |

**De speler:**
- **Starten:** bij het starten van elke stream (live, film of aflevering, ook bij zappen of de volgende aflevering) roep je `stream_start` aan, met het actieve profiel en de titel. Bij een live-zender is dat de zendernaam plus het programma als dat bekend is ("NPO 1 · Journaal").
- **Bij 403** stopt het afspelen en toon je **"Too many people are watching"**: "Your account can be used on up to %d screens at the same time." met de lijst van wie er kijkt (apparaat, profiel en titel). Daaronder de knoppen **Try again** en **Close**.
- **Netwerkfout bij `stream_start`:** gewoon afspelen. Offline wordt niet geblokkeerd.
- **Tijdens het afspelen**, ook bij pauze: elke 30 s `stream_ping`.
- **Bij stoppen of sluiten** en als de app naar de achtergrond gaat (behalve bij beeld-in-beeld of AirPlay/Chromecast): `stream_stop`. De speler stopt dan ook echt (niet alleen pauzeren), zodat de HTTP-verbinding met de IPTV-provider meteen dicht is; terug op de voorgrond start hij opnieuw op dezelfde plek (live: weer live) met `stream_start`. Ook bij afsluiten van de app (iOS/macOS `willTerminate`, Tizen `exit`, web `pagehide` met `keepalive`) gaat er nog een `stream_stop` uit; lukt dat niet, dan telt de stream na 90 s zonder ping niet meer mee.
- **Verbindingen vrijgeven:** bij zappen, de volgende aflevering, een andere speler (VLC ↔ AVPlayer/ExoPlayer), een andere bron en bij de foutmelding wordt de vorige stream eerst echt gestopt (speler stoppen/vrijgeven, hls.js/mpegts.js `destroy`, AVPlay `close`) vóór er een nieuwe opent. Het zendervoorbeeld stopt als de app naar de achtergrond gaat.
- **Multiview** telt als één stream per apparaat.
- **Limiet van de IPTV-provider (los van Bingr):** de streamlimiet van Bingr is onze eigen telling (`account_streams`) en geldt ongeacht wat de IPTV-provider toestaat; de providerlimiet wordt nooit als Bingr-limiet gebruikt. Een Xtream-provider heeft daarnaast een eigen limiet (`player_api.php` → `user_info.max_connections` / `user_info.active_cons`). De apps lezen die bij het ophalen van de accountinfo en tonen hem in de serverinfo ("Provider: max X verbindingen"). **Mislukt het afspelen** (HTTP 401/403/458/509 of de stream start niet) én is `active_cons >= max_connections` (met `max_connections > 0`), dan toont de app in plaats van een algemene fout: "Je IPTV-abonnement staat maximaal %d verbinding(en) tegelijk toe en die zijn in gebruik. Dit is een limiet van je provider, niet van Bingr." / "Your IPTV subscription allows up to %d connection(s) at the same time and they are all in use. This is a limit of your provider, not of Bingr." Daaronder staat altijd de tip: "Stop de stream op je andere apparaat, of wacht even: een net gesloten verbinding wordt soms pas na een minuut vrijgegeven door je provider." / "Stop the stream on your other device, or wait a moment: your provider sometimes only releases a connection you just closed after a minute." Er wordt **niet** vooraf geblokkeerd op `active_cons` (die telling van de provider loopt achter). Bij M3U-bronnen is er geen providerinfo en dus geen controle.

**Stream na sluiten snel vrijgeven (build 235, Apple-apps):**
- **`stream_stop` met nieuwe pogingen.** Een stop die mislukt (geen verbinding, time-out, 408/425/429/5xx) wordt tot 3 keer geprobeerd: direct, na 2 s en na 5 s. Een andere 4xx (sessie ongeldig, geblokkeerd) is klaar: er valt niets meer te stoppen. De stop wacht hooguit 4 s op een hangende `stream_ping` of `stream_start` (elke aanvraag heeft 20 s time-out) en gaat daarna toch uit; een latere `stream_start` wordt achter de stop in de wachtrij gezet, zodat hij hem niet inhaalt.
- **Markering "stream staat nog open".** Bij elke `stream_start` bewaart de app lokaal een markering (UserDefaults, alleen het tijdstip). De markering wordt gewist zodra een `stream_stop` met 2xx is bevestigd. Is de stop niet gelukt (offline, app beëindigd), dan blijft de markering staan en stuurt de app de stop alsnog bij de volgende start, bij terugkeer naar de voorgrond en zodra er weer netwerk is, maar alleen als er op dat moment geen eigen stream speelt. Een markering ouder dan 24 uur, of zonder ingelogde account, wordt weggegooid.
- **Nieuwe `stream_start` na een eigen stop.** Staat er een onbevestigde stop open, dan gaat die eerst uit (in dezelfde wachtrij) vóór de nieuwe `stream_start`, zodat de oude stream niet meetelt voor de limiet van 6.
- **Speler weg zonder af te melden.** Verdwijnt het object dat de stream heeft aangemeld (scherm weggehaald zonder sluitpad), dan meldt de eerstvolgende `stream_ping` (binnen 30 s) hem af.
- **Afsluiten van de app** (`willTerminate`): één kort blokkerende stop van ten hoogste 1,5 s met het bestaande token. Lukt dat niet, dan blijft de markering staan; de server ruimt de stream anders na 90 s zonder ping op.
- **Provider zit vol bij het afspelen.** Voordat de definitieve foutmelding van de providerlimiet (zie hierboven) komt, probeert de speler het 3 keer opnieuw, na 5, 10 en 15 s, met de melding "Je aanbieder geeft de verbinding vrij…" / "Your provider is releasing the connection…" in plaats van "Opnieuw verbinden…". Dat gebeurt alleen als de provider zelf zegt vol te zitten (`active_cons >= max_connections`, `max_connections > 0`; statussen 401/403/458/509 of een stream die niet start); zonder die melding wordt niet gewacht. Vóór elke nieuwe poging is de vorige verbinding van deze speler echt gesloten (engine gestopt), en een poging vervalt als de speler intussen sluit. Na de derde poging volgt de gewone providermelding en zoekt de app zoals voorheen een andere server (build 208).

**Alleen voor het hoofdprofiel** in Mijn Bingr → Account:
- **Nu aan het kijken**: de rij toont "%d van %d kijken nu". Een tik opent een detailscherm met per stream:
  - het apparaat-icoon en de naam;
  - het profiel;
  - de titel;
  - hoe lang al ("kijkt al 42 min", vanaf `started_at`);
  - "Ingelogd sinds %@" (`signed_in_at`).
  
  Het scherm ververst elke 30 s.
- **Kijkgeschiedenis (7 dagen)**: gegroepeerd per dag, met als kop "Vandaag", "Gisteren" of de dag en datum ("maandag 12 oktober"). Per regel: tijd, titel, profiel, apparaat en hoe lang er gekeken is ("45 min"). Bij een film of aflevering die in de bibliotheek staat, opent een tik de detailpagina.
- **Op de website** staat hetzelfde in bingr.online/account, onder Apparaten.

## Wachtwoord gewijzigd: overal uitgelogd

Een database-trigger op `auth.users` wist bij elke wachtwoordwijziging alle sessies, alle gekoppelde apparaten en alle lopende streams van dat account. Dat geldt ook voor wijzigingen via bingr.online/reset. De apps hoeven hier niets nieuws voor te doen. Bij de volgende heartbeat (bij openen, terugkeer naar de voorgrond of binnen 5 minuten) geeft de server `revoked`, en het verversen van de sessie geeft 400/401. Dan gaat de app naar het inlogscherm.

## Geblokkeerd account (build 82 apps, server build 83)

Het beheer kan een account blokkeren (met reden en einddatum, of voor onbepaalde tijd). De blokkade is de ban van het
auth-account (`banned_until`); reden, einddatum en geschiedenis staan in `account_blocks`. De klant krijgt een mail vanaf
support@bingr.online ("Je Bingr-account is geblokkeerd", met reden en tot wanneer), bij opheffen "weer actief" en bij
verwijderen een bevestiging.

**De sessies blijven bij een blokkade bestaan** (alleen lopende streams worden gestopt). Daardoor kan de app het verschil
zien tussen "geblokkeerd" en "gewoon uitgelogd". Wat de server teruggeeft:

| Waar | Antwoord bij een geblokkeerd account |
|---|---|
| Inloggen `POST /auth/v1/token?grant_type=password` | 400 `{error_code:"user_banned", msg:"User is banned"}` |
| Vernieuwen `POST /auth/v1/token?grant_type=refresh_token` | 400 `{error_code:"user_banned", msg:"Invalid Refresh Token: User Banned"}` (de refresh token bestaat nog) |
| Tv-sessie `POST /auth/v1/verify` (magiclink) | 403 `{error_code:"user_banned"}` |
| device-auth, elke actie met inloggen (`heartbeat`, `register_device`, `config`, `list_devices`, `approve`, `code_info`, …) | **401** `{error:"user_banned", banned:true, reason:"banned"}`, ook met een access token van vóór de blokkade |
| device-auth `poll` (tv-code, het goedkeurende account is geblokkeerd) | 403 `{status:"banned", error:"user_banned", banned:true}`; de code vervalt |
| support `mine` / `my_devices` | 401 `{error:"user_banned", banned:true}`; een nieuw ticket maken kan wel (als gast) |

**Herkennen in de app** (zo doen Apple, Android en Samsung TV het sinds build 82): een antwoord is "geblokkeerd" als
`banned === true`, of `error_code`/`error`/`code`/`reason` gelijk is aan `user_banned`, `banned` of `account_blocked`, of
de tekst (`msg`/`message`/`error_description`) "banned" bevat. Dan lokaal uitloggen (geen logout-aanroep) en op het
inlogscherm de melding tonen: *"Je account is geblokkeerd. Je hebt een e-mail gekregen met de reden en tot wanneer.
Vragen? Ga naar support.bingr.online."* Let op: Android en Samsung TV vernieuwen bij een 401 eerst de sessie; dat geeft
door de ban ook `user_banned`, dus beide routes komen bij de melding uit. Na opheffen kan de klant gewoon weer inloggen.

**Website:** bingr.online/account, /koppelen, de webspeler en support.bingr.online (/mijn, /nieuw) tonen dezelfde melding
bij inloggen en als een lopende sessie `user_banned` krijgt.

## Build 52: intro-markeringen, accentkleur, deinterlacing en laatste zender

Vier nieuwe sleutels in `settings.shared`, op iOS en Android gelijk. Zoals alle instellingen wint het geheel met de nieuwste `updatedAt`.

| Sleutel | Waarde | Standaard |
|---|---|---|
| `accentColor` | `"red"`, `"blue"`, `"green"`, `"purple"`, `"orange"` of `"pink"` | `"red"` |
| `deinterlace` | `"off"`, `"auto"` of `"on"` (alleen voor VLC-afspelen) | `"auto"` |
| `resumeLastChannel` | `true`/`false`: na het kiezen van een profiel meteen de laatst bekeken zender van dat profiel openen | `false` |
| `introMarkers` | `{"<serverID>:<serieID>": {introStart, introEnd, creditsStart}}`, in seconden; een veld mag ontbreken of `null` zijn | `{}` |

- **`serverID`** is de `id` van de bron zoals in `get_sources`/`put_sources`. **`serieID`** is de lokale serie-id die ook in `ep:<serieID>|s-e` staat.
- Sleutels worden zonder onderscheid tussen hoofdletters en kleine letters vergeleken.
- Een item waarvan alle drie de velden leeg zijn, telt als gewist.
- **Intro:** zonder `introStart` loopt de intro vanaf het begin van de aflevering. Zolang de speler in de intro zit, staat er een knop **Intro overslaan** in beeld.
- **Aftiteling:** vanaf `creditsStart` verschijnt de kaart **Volgende aflevering**. Na 10 seconden aftellen start die automatisch.
- Het app-icoon (alleen op Apple) wordt niet gesynchroniseerd.
- **Sinds build 54** staat `accentColor` per profiel in `account_data.profiles` (zie "Build 54"); `settings.shared.accentColor` is alleen nog de bron voor de migratie.

## Build 54: accentkleur per profiel, app-icoon alleen hoofdprofiel, collecties per profiel

### Accentkleur per profiel

Elk profiel heeft een eigen accentkleur. Die staat in `account_data.profiles`, dus bij het profiel zelf: hij blijft na een update of herinstallatie en volgt het profiel naar elk apparaat.

| Veld (per profiel in `profiles`) | Waarde | Ontbreekt |
|---|---|---|
| `accentColor` | `"red"`, `"blue"`, `"green"`, `"purple"`, `"orange"`, `"pink"` of `"gold"` | `"red"` |

- **Goud (`"gold"`, nieuw):** `#F5B30B`, het goud van het gouden app-icoon. Licht, dus tekst en iconen óp een vlak in de accentkleur (afspeelknop, labels, badges) worden donker (`#1A1400`) in plaats van wit. Een oudere app kent `"gold"` niet en tekent dan rood (of houdt zijn eigen lokale kleur). Uploadt zo'n app de profielenlijst (na een eigen wijziging aan de profielen), dan kan hij `"gold"` vervangen door zijn lokale kleur van dat profiel. Een onbekende waarde betekent: rood tekenen en de waarde van de server niet zelf vervangen.
- **Wijzigen** (Mijn Bingr → Uiterlijk, elk profiel): zet `accentColor` bij het actieve profiel, zet `updatedAt` = nu en upload de profielenlijst (zoals bij naam of avatar). `accentColor` hoort bij de velden die bij "server nieuwer" worden overgenomen.
- **Samenvoegen:** is de server nieuwer en heeft hij `accentColor`, neem die over. Ontbreekt `accentColor` op de server (een oudere app), laat de lokale waarde staan. Heeft het profiel lokaal nog geen kleur en de server wel, neem die van de server over (ook als de server niet nieuwer is).
- **Toepassen:** bij het kiezen van een profiel en zodra de kleur van het actieve profiel (ook via de sync) verandert, meteen de hele interface in die kleur. "Wie kijkt er?" houdt de laatste kleur.
- **Migratie (eenmalig per apparaat):** is `settings.shared.accentColor` bekend (build 52/53) en heeft een profiel nog geen `accentColor`, kopieer die oude kleur dan naar **alle bestaande profielen** zonder eigen kleur. Doe dit pas nadat de profielen van de server zijn toegepast, zodat een kleur die een ander apparaat al per profiel bewaarde voorgaat. Daarna gaat de wijziging gewoon mee met de profielenlijst. Is er geen oude kleur, dan gebeurt er niets (rood).
- **Na de migratie** wordt `settings.shared.accentColor` niet meer gelezen en niet meer geschreven. De waarde blijft op de server staan (bij het samenvoegen van `settings` blijft hij onaangeroerd), zodat oudere apps blijven werken.

### App-icoon alleen voor het hoofdprofiel (alleen Apple)

- Alleen het hoofdprofiel (`isMain`, hetzelfde profiel dat servers, kinderslot en de kijkgeschiedenis van het account beheert) ziet de keuze voor het app-icoon. Andere profielen zien in Uiterlijk alleen de accentkleuren.
- Het icoon blijft een instelling van het apparaat (UserDefaults `ui.appIcon`) en wordt niet gesynchroniseerd. Bij het starten wordt de bewaarde keuze gelijkgetrokken met het icoon dat het systeem toont (iPhone/iPad, blijft na een update staan) of opnieuw als Dock-icoon gezet (Mac).

### Collecties per profiel

Elk profiel heeft zijn eigen collecties; elk profiel mag ze maken, wijzigen, herschikken en verwijderen, ook een kinderprofiel. De inhoud komt uit de bibliotheek van dat profiel, die al op leeftijd gefilterd is: een kinderprofiel ziet in een (slimme of handmatige) collectie dus alleen wat door het kinderfilter komt.

State-section `collections`:

```json
{
  "version": 2,
  "profiles": {
    "<profielID>": {
      "items": [ { "id": "…", "name": "…", "image": {…}, "kind": "manual|smart", "items": […], "query": "…",
                   "types": […], "group": "…", "sourceID": "…", "order": 0, "updatedAt": "ISO-8601",
                   "deleted": true, "deletedAt": "ISO-8601" } ],
      "updatedAt": "ISO-8601"
    }
  },
  "items": [ … ],
  "migratedAt": "ISO-8601",
  "updatedAt": "ISO-8601"
}
```

- **`profiles`**: per profiel-ID (zoals in `account_data.profiles[].id`, en zoals in `profile.<id>`) een emmer met `items` en `updatedAt` (= de nieuwste `updatedAt` van de items erin). Een collectie-item heeft precies het formaat van build 51 (zie hierboven).
- **`version: 2`**: de section is gemigreerd. Zonder `version` (of < 2) en zonder `profiles` is het nog het oude formaat.
- **`items`** op het hoogste niveau: de oude collecties van build 51–53 (voor het hele account). Apps van build 54 lezen ze alleen voor de migratie en laten ze daarna onaangeroerd staan (oudere apps lezen ze nog).
- **Collectie-ID's** zijn uniek binnen een profiel. Dezelfde `id` mag in meerdere profielen voorkomen (na de migratie is dat zo); `homeLayout` in `profile.<id>` blijft `collection:<id>` gebruiken.
- **Samenvoegen:** per profiel en per collectie-`id` wint de nieuwste `updatedAt`, ook een tombstone. Tombstones ouder dan 90 dagen mogen weg. Onbekende velden en emmers van profielen die het apparaat (nog) niet kent blijven onaangeroerd. De emmer van een verwijderd profiel (tombstone in `account_data.profiles`) gaat weg.
- **Migratie** (eerste build 54-app die de section leest en `version` < 2 ziet): elke oude collectie uit `items` (en lokale collecties van vóór build 54) gaat naar **elk bestaand profiel** dat nog geen collectie met die `id` heeft, met dezelfde `id`, `order` en `updatedAt`. Zo verdwijnt er niets en blijven de startscherm-rijen werken. Daarna `version: 2`, `migratedAt` = nu en uploaden. Doen twee apparaten dit tegelijk, dan levert dat dezelfde items op (zelfde `id` en `updatedAt`). Profielen die later worden aangemaakt beginnen leeg.
- **Sinds build 74 (Apple): alleen eigen collecties.** Een profiel ziet en wijzigt alleen de collecties in zijn eigen emmer, nooit die van het hoofdprofiel of van een ander profiel. De migratie hierboven zet oude collecties (uit `items` en lokale zonder profiel) alleen nog in de emmer van het **hoofdprofiel**. Kopieën die build 54–73 bij andere profielen zette en die sindsdien niet gewijzigd zijn (zelfde `id` en `updatedAt` als de oude collectie in `items` of als die van het hoofdprofiel), worden in die profielen tombstones (`deleted`, `updatedAt` = nu), zodat ze op alle apparaten verdwijnen. Het formaat (`version: 2`, emmers per profiel) blijft gelijk.
- **Uploaden:** bij elke eigen wijziging (ongeveer 3 seconden vertraging) de hele section, met alle emmers.

### Apple Vision Pro

Build 54 ondersteunt Apple Vision Pro niet meer (`SUPPORTS_XR_DESIGNED_FOR_IPHONE_IPAD: NO`).

## Build 59: taal van titels, voorkeurstaal en automatische ondertitels

### Instellingen (`settings.shared` en `profile.<id>.prefs`)

| Sleutel | Waarde | Standaard |
|---|---|---|
| `audioLanguage` | ISO 639-1 (`"nl"`, `"en"` …); `""` = de app-taal | `""` |
| `subtitleLanguage` | voorkeurstaal ondertitels, ISO 639-1; `""` = de app-taal. Het oude `"off"` betekent nu `autoSubtitles: "off"`. In `prefs` heet dit veld `streamSubtitleLanguage` (zoals sinds build 44). | `""` |
| `autoSubtitles` | `"off"`, `"whenNeeded"` of `"always"` (was `true`/`false`). Lezen: `true` → `"always"`, `false` → `"whenNeeded"`. | `"whenNeeded"` |

- **Audio:** heeft een stream meer dan één audiotaal, dan kiest de speler bij de start de voorkeurstaal (AVPlayer via de media-selectie, VLC via `:audio-language`), daarna nog eens op naam/taalcode zodra de sporen bekend zijn.
- **`whenNeeded`:** alleen als de gesproken taal (gekozen audiospoor, anders het taallabel van de titel, anders de originele taal uit TMDB) bekend is en verschilt van de voorkeurstaal, en er nog geen ondertitels in die taal in beeld zitten (`NL SUBS`). Eerst een ondertitelspoor uit de stream, anders op de achtergrond de beste treffer van OpenSubtitles (IMDb-id, anders TMDB-id, met seizoen/aflevering; met de bestandshash als dat kan), automatisch aan, met de melding "Ondertitels: Nederlands (OpenSubtitles)".
- **`always`:** altijd ondertitels in de voorkeurstaal (eerst uit de stream, anders OpenSubtitles), behalve als ze al in beeld zitten.
- Het afspelen wacht nooit op ondertitels.

### Taal van een titel (`ContentLanguage`)

Volgorde: titel → categorie → originele taal uit TMDB (alleen als die al geladen is; op de cover iets gedimd).

- **Titel:** labels vooraan (`NL | `, `NL: `, `|NL| `, `[NL] `, `NL - `, `EN-`), tussen haken waar dan ook (`(IT)`, `[NL]`, `(NL SUBS)`, `(MULTI)`, `(ITA/ENG)` = dual), en achteraan zonder haken (`NL SUBS`, `MULTI`, `DUAL`, `NL GESPROKEN`, ` - NL`).
- **Woorden die ook een code zijn** (`IN`, `NO`, `US`, `SO`, `AL`, `IT`): alleen tussen haken of met `|`. `IT - ` mag (Italiaans), `IT: Chapter Two` niet. `(IN)` = Hindi.
- **`(UK)` / `(US)`** tellen als Engels maar blijven in de titel staan (landversie, bijv. "The Office (UK)").
- **Categorie:** codes van 2–3 letters alleen in hoofdletters (`NL Films`, `VOD | DE`), volledige namen in elke schrijfwijze (`Italian Movies`).
- **Weergave:** de titel zonder label ("Animal (IT)" → "Animal"); een strook onderaan de poster: `IT`, `EN · NL ondertitels`, `Multi`. Detailpagina: "Taal: Italiaans". Zoeken en koppelen gebruiken de opgeschoonde titel.

### Andere taal

Dezelfde titel in een andere taal: zelfde TMDB-id als die van beide bekend is, anders zelfde opgeschoonde titel en jaar (±1). Alleen versies met een ander taallabel. Detailpagina: knop **"Andere taal"**; in de speler onder Audio & ondertitels, met bij één audiospoor "Deze stream heeft één audiotaal". Wisselen in de speler hervat op dezelfde plek; elke versie houdt verder haar eigen voortgang.

## Build 60: backend-hardening en het volledige formaat van de gedeelde gegevens

### Server (device-auth)

- **Fouten** zijn altijd JSON `{error}` zonder interne details: 400 `bad_json` / `bad_section` / `bad_sources` / `device_id_missing` / `name_missing`, 401 `not_signed_in`, 403 `device_limit` / `stream_limit` / `feature_locked` (abonnementen) / `wrong_password` (`delete_account`), 404 `invalid_code`, 413 `too_large` / `too_many_sections`, 500 `server_error` / `decrypt_failed` / `delete_failed`, 503 `unavailable` / `try_again`. Een aanvraag mag maximaal 2 MB zijn.
- **401 = token ongeldig of verlopen**, voor alle acties met inloggen (ook `heartbeat` en `stream_ping`, die gaven eerder `revoked`/`stopped`): sessie vernieuwen en één keer opnieuw proberen. **503** = de server kon het token tijdelijk niet controleren: niets doen, niet uitloggen.
- **Limieten atomair:** `register_device` (apparatenlimiet) en `stream_start` (streamlimiet) tellen en schrijven in één databasetransactie met een slot per account. Gelijktijdige aanvragen kunnen de limiet niet meer overschrijden.
- **Opruimen:** verlopen tv-codes, streams zonder ping (> 1 dag) en kijkgeschiedenis ouder dan 8 dagen worden voor alle accounts opgeruimd, niet alleen bij een nieuwe stream van hetzelfde account. Sinds build 235 via pg_cron (`bingr-cleanup`, elke 10 minuten) en niet meer bij toeval (zie "Build 235").
- **`approve`** claimt een code alleen als hij nog vrij is (of al van jou); twee accounts kunnen niet dezelfde tv koppelen.
- **`delete_account`** vraagt het huidige wachtwoord (`password`); de server controleert het met een losse inlogpoging op het e-mailadres van het account (die sessie wordt meteen weer ingetrokken). Geen of fout wachtwoord: 403 `wrong_password`; max. 5 pogingen per account en 20 per IP per 10 minuten (429 `rate_limited`). Alle apps vragen het wachtwoord in de bevestigingsdialoog. Daarna verwijdert hij alle profielfoto's in Storage en de gebruiker; alle tabellen (profielen, servers, onderdelen, apparaten, streams, geschiedenis, tv-codes) gaan mee. Alleen aankopen en terugbetalingen blijven, zonder koppeling aan het account (fiscale bewaarplicht, zie "Betalen" → "Bewaarplicht").
- **`account_data.profiles`** is maximaal 512 KB.

### `put_sources`: samenvoegen op de server

De server voegt de binnenkomende lijst samen met wat er al staat, per `id` (zonder onderscheid tussen hoofd- en kleine letters):
- de versie met de nieuwste `updatedAt` (bij een tombstone `updatedAt`, anders `deletedAt`) wint; bij gelijke tijd de binnenkomende;
- een bron die **alleen op de server** staat blijft staan. Een apparaat met een verouderde lijst kan dus niets meer wissen; **verwijderen gaat altijd via een tombstone**;
- tombstones ouder dan 90 dagen gaan weg;
- `mainSourceID` is altijd die uit de aanvraag.
De apps hoeven hier niets voor te veranderen. De website haalt vóór elke wijziging de nieuwste lijst op en past alleen de gewijzigde velden toe.

### `settings` (section): alle gedeelde sleutels

`{shared:{…}, apple:{…}, android:{…}, updatedAt}`. Het geheel met de nieuwste `updatedAt` wint. Wie schrijft, houdt onbekende sleutels in `shared` en het blok van het andere platform onaangeroerd (lees eerst de serverversie en pas alleen eigen sleutels aan).

| Sleutel in `shared` | Waarde |
|---|---|
| `appLanguage` | taalcode (`"nl"`, `"en"` …) of `""` = systeemtaal. Oud: `language`. |
| `playerEngine` | `"auto"`, `"apple"`, `"exo"` of `"vlc"`; een onbekende waarde betekent `"auto"` en blijft op de server staan |
| `subtitleSize` | `"small"`, `"medium"` of `"large"` |
| `audioLanguage` | ISO 639-1, `""` = app-taal, `"stream"` = niets kiezen (zoals de stream) |
| `subtitleLanguage` | taal van **ondertitels in de stream**, ISO 639-1; `""` = app-taal; oud `"off"` = `autoSubtitles: "off"` |
| `autoSubtitles` | `"off"`, `"whenNeeded"` of `"always"`; oud `true` → `"always"`, `false` → `"whenNeeded"` |
| `openSubtitlesLanguage` | standaardtaal voor zoeken bij OpenSubtitles (`""` = alle) |
| `openSubtitlesLanguages` | lijst met taalcodes |
| `startScreen` | `"home"`, `"live"`, `"movies"` of `"series"` |
| `hiddenTabs` | lijst met `"live"`, `"movies"`, `"series"` |
| `introMusic` | vervallen: de intromuziek staat altijd aan. Nieuwe apps lezen dit veld niet meer en schrijven altijd `true` (oudere apps lezen het nog); niet verwijderen |
| `refreshInterval` | de raw value van het verversbeleid (gelijk op iOS en Android). Apple vanaf build 145: niet meer lezen of schrijven (de vernieuwtermijn is vervallen; "Servers laden bij openen" is per apparaat, lokaal, niet gesynct); laten staan |
| `categorySort` | `"standard"` of een andere sorteerwijze |
| `parentalControl`, `parentalAutoLockAdult` | true/false (lezen: ook een object `parentalControl: {enabled, autoLockAdult}`) |
| `traktScrobble`, `traktAskRating` | true/false |
| `deinterlace`, `resumeLastChannel`, `introMarkers` | zie build 52 |
| `accentColor` | alleen nog voor de migratie (build 54); niet meer schrijven, wel laten staan |

### `profile.<id>` (section): het volledige formaat

| Veld | Inhoud |
|---|---|
| `myList`, `favorites`, `watched`, `recentChannels` | lijst `[{id, at}]` (aanwezig). Een verwijdering mag ook in de lijst staan als `{id, removed:true, at}`. |
| `progress` | `{"<sleutel>": {position, duration, fraction, updatedAt, title, artwork?, playlistID?}}` (seconden; `fraction` 0…1) |
| `history` | lijst `{id, itemID, playlistID?, title, subtitle?, artwork?, type ("live"\|"movie"\|"series"\|"episode"), channelID?, at, date}`, nieuwste eerst, max. 500. `at` en `date` zijn dezelfde tijd (iOS schreef `at`, Android/Tizen `date`); schrijf allebei, lees wat er is. |
| `removed` | **verwijderingen**: `{"myList": {id: at}, "favorites": {…}, "watched": {…}, "recentChannels": {…}, "progress": {sleutel: at}, "history": {id: at}}`. Per item wint de nieuwste tijd. Verwijderingen ouder dan 90 dagen mogen weg. |
| `prefs` | `{autoSubtitles, audioLanguage, streamSubtitleLanguage, subtitleLanguage, updatedAt}`; `null` = niet ingesteld (dan geldt `settings.shared`). **Let op:** in `prefs` is `subtitleLanguage` de **OpenSubtitles**-taal en `streamSubtitleLanguage` de taal van ondertitels in de stream (in `settings.shared` heten die `openSubtitlesLanguage` en `subtitleLanguage`). Oud `autoSubtitles: false` in `prefs` = niet ingesteld. |
| `pin`, `pinUpdatedAt` | pincode of `null`, met eigen tijd |
| `homeLayout` | zie build 51 |
| `updatedAt` | tijd van de laatste upload |

- **Lezen:** accepteer verwijderingen in alle drie de vormen: `removed.<veld>`, `{removed:true}` in de lijst/in een `progress`-item, en de oudere iOS-velden `progressRemoved` / `historyRemoved` (en `<veld>Removed`).
- **Schrijven:** zet verwijderingen altijd in `removed` (Android en Tizen lezen alleen die vorm voor `progress` en `history`). Haal `removed` nooit weg; iOS-apps van vóór build 60 schrijven daarnaast `progressRemoved` / `historyRemoved`, laat die staan.
- **Verwijderingen uit `progress` alleen bij een bewuste actie** (uitgekeken, "Verwijder uit Verder kijken"), met de tijd van die actie. Een sleutel die lokaal ontbreekt (onvolledige of verouderde lokale kopie, ander profiel dat van schijf gelezen wordt) is géén verwijdering: dan wint wat de server heeft. Anders wist de eerstvolgende sync-ronde (bijvoorbeeld direct na "+ Mijn lijst") Verder kijken op alle apparaten. Web en Samsung TV deden dit al zo; iOS/tvOS/macOS en Android sinds de fix voor dit probleem. Het formaat verandert niet.
- **Geschiedenis net zo:** een verwijdering uit `history` alleen bij "Verwijder uit geschiedenis" of wissen, niet omdat een vermelding lokaal ontbreekt.
- **Server-id in sleutels hoofdletterongevoelig.** In `myList`, `favorites`, `recentChannels` en `history` (`<server-id>|<item>`) en in `progress[…].playlistID` mag de server-id in hoofdletters (iOS) of kleine letters (web/Android/Samsung TV, server daar aangemaakt) staan. Vergelijk de server-id altijd zonder op hoofdletters te letten, het item-id exact. Opgeslagen sleutels niet herschrijven. Uitzetten = alle schrijfwijzen van dat item verwijderen; aanzetten in de eigen schrijfwijze als er nog geen is. Een geschiedenis-verwijdering mag ook in beide schrijfwijzen in `removed.history` staan.

### `collections`: wanneer is het gemigreerd

Gemigreerd (version 2) als `version >= 2` **of** als er een object `profiles` is. Alleen dan niet opnieuw migreren.

### Profielen (`account_data.profiles`): alle velden

`id`, `name`, `avatar {symbol, colorIndex, emoji?}`, `kids`, `ageLimit` (getal of `null`), `isMain`, `order`, `accentColor` (build 54), `photo` (build 40, `{path, updated}` of `null`), `updatedAt`, en bij een tombstone `deleted`, `deletedAt`. Onbekende velden blijven staan.

## Build 62: appversies, berichten en de webspeler

### `register_device` en `heartbeat`: app- en systeemversie

Beide acties accepteren twee optionele velden. De server bewaart ze bij het apparaat (`account_devices.app_version` / `os_version`) en werkt ze bij elke aanroep bij; ontbreekt een veld of is het leeg, dan blijft de oude waarde staan.

| Veld | Inhoud | Voorbeeld |
|---|---|---|
| `app_version` | versie en build, max. 40 tekens | `"1.0.0 (62)"` |
| `os_version` | systeem en versie, max. 40 tekens | `"iOS 26.1"`, `"tvOS 26.0"`, `"macOS 26.1"`, `"Android 15"`, `"Tizen 9.0"`, `"Chrome 141 / macOS"` |

Stuur ze bij **elke** `register_device` en `heartbeat`. Antwoorden en foutcodes blijven gelijk.

**Webspeler:** `platform` = `"browser"`, `name` = browser + systeem, bijvoorbeeld `"Chrome op Mac"`, `"Safari op iPhone"`, `"Edge op Windows"`. De apps tonen `browser` in de apparatenlijst als "Webbrowser" met een globe-icoon (Apple: `globe`, Android: `Icons.Default.Language`).

### Berichten (`announcements`) — vervallen

Berichten uit het beheer komen alleen nog als **pushmelding** (docs/PUSH.md). Geen app vraagt `announcements` nog op of
toont berichten in de app (geen banner, geen venster). device-auth `{"action":"announcements"}` blijft bestaan voor oude
builds (vóór de pushmeldingen), maar geeft sinds build 117 altijd een lege lijst (ingelogd; anders 401 zoals elders):

```json
{"items":[]}
```

Zo tonen oude builds niets meer in de app en lopen ze niet vast op een onbekende actie. De tabel `announcements` (beheer)
blijft voor de e-mailberichten uit het beheer; device-auth leest hem niet meer.

### Webproxy (`web-proxy`) voor de webspeler

IPTV-servers sturen zelden CORS-headers en draaien vaak op **http**. Een https-pagina (bingr.online) mag niets van http laden (mixed content: de browser blokkeert API, M3U, XMLTV, afbeeldingen én video). De webspeler haalt daarom alles van een http-server via deze Edge Function op (aan de serverkant geldt die beperking niet); https-servers eerst direct, en alleen bij een CORS-/netwerkfout via de proxy.

**POST** `{URL}/functions/v1/web-proxy`, headers `apikey`, `Authorization: Bearer <access_token>`, `Content-Type: application/json`, body:

| Veld | Inhoud |
|---|---|
| `url` | volledige **http**- of **https**-URL |
| `range` | optioneel, bv. `"bytes=0-1048575"` |

**Token** voor de GET-vorm: `POST {"action":"token"}` (met JWT) geeft `{token, expires_at}`. Het token (`<user-id>.<verloopt>.<HMAC-SHA256>`, sleutel afgeleid van `BINGR_SOURCES_KEY`, dus geen extra secret) is **6 uur** geldig; de webspeler haalt het na het inloggen op en ververst het ruim voor het verloopt.

**GET** `{URL}/functions/v1/web-proxy?u=<base64url van de URL>&t=<token>` voor `<video>`, hls.js en Safari's eigen HLS-speler (die geen `Authorization`-header kunnen meesturen). De `Range`-header van de browser gaat mee; een open bereik (`bytes=N-`) voor een bestand wordt per 8 MB beantwoord (206 met `Content-Range`), zodat één aanvraag binnen de tijdslimiet blijft en de browser zelf het volgende stuk vraagt. Afbeeldingen krijgen `Cache-Control: private, max-age=86400`.

- **HLS-afspeellijsten herschrijven (alleen GET):** is het antwoord een HLS-afspeellijst (content-type `mpegurl` of een pad op `.m3u8`, én de inhoud heeft `#EXT-X-`-regels; een IPTV-zenderlijst in M3U-vorm blijft ongemoeid), dan wordt elke URI absoluut gemaakt t.o.v. het adres ná doorverwijzingen en vervangen door een GET-URL van de proxy: regels zonder `#` (varianten, segmenten) en `URI="…"` in `#EXT-X-KEY`, `-MAP`, `-MEDIA`, `-I-FRAME-STREAM-INF`, `-SESSION-KEY`, `-PART`, `-PRELOAD-HINT`, `-RENDITION-REPORT`. Andere schema's (`skd://`, `data:`) blijven staan. Zo haalt de browser varianten, segmenten en sleutels ook via de proxy op. Die URL's dragen een extra parameter `s` (HMAC over gebruiker + URL): daarmee mag de proxy ook naar de host waar de afspeellijst naar verwijst (Xtream-servers sturen streams vaak door naar een ander IP of CDN).
- **Segmenten en MP4** gaan gestreamd door (niet gebufferd), met `Range`. Een doorlopende live-`.ts`-stream loopt tegen de tijdslimiet aan: de webspeler gebruikt voor Xtream live en terugkijken daarom HLS (`/live/<user>/<pw>/<id>.m3u8`, `/timeshift/…/<id>.m3u8`).
- **Antwoord:** de body van de server met dezelfde status (200, 206, 404 …) en `Content-Type`, `Content-Length`, `Content-Range`, `Accept-Ranges`. De header **`X-Final-URL`** geeft het adres na doorverwijzingen.
- **Alleen eigen servers:** de begin-URL moet een host hebben uit de eigen bronnen van het account (`get_sources`: `m3uURL`, `epgURL`, `serverURL`; ook subdomeinen van hetzelfde domein), of een door de proxy zelf ondertekende URL uit een afspeellijst zijn (`s`). Doorverwijzingen (max. 5) volgt de proxy zelf, http ↔ https en naar elke publieke host. Nooit naar interne adressen (localhost, 10/8, 172.16/12, 192.168/16, 169.254/16, 100.64/10, IPv6-literals …), ook niet via een doorverwijzing, en waar de runtime het kan ook na DNS-opvraging. Een net toegevoegde bron werkt binnen ongeveer een minuut.
- **Grenzen:** max. 200 MB per aanvraag (afspeellijsten 4 MB), 120 s per aanvraag, 600 aanvragen per minuut per account (POST en GET samen).
- **Fouten van de proxy zelf** zijn JSON `{error}`: 400 `bad_json` / `bad_url` / `bad_range`, 401 `not_signed_in` (POST) / `bad_token` (GET), 403 `host_not_allowed`, 413 `too_large`, 429 `rate_limited`, 502 `upstream_failed`, 503 `unavailable`, 504 `timeout`. Een fout van de IPTV-server zelf komt gewoon door met zijn eigen status.
- **CORS:** alleen voor `https://bingr.online` (en `http://localhost` / `127.0.0.1` om te testen); methoden GET, POST, OPTIONS; header `Range` toegestaan.
- **Kosten:** alles via de proxy (bij http-servers ook alle video) kost dataverkeer en aanroepen van Supabase. Sommige aanbieders blokkeren datacenter-IP's of staan maar één verbinding tegelijk toe; dan werkt de webspeler voor die server niet of alleen als er niet tegelijk in een app wordt gekeken.

### Beheer (alleen intern)

Er is een aparte Edge Function `admin` voor het beheer-dashboard (https://beheer.bingr.online). Beide staan in de privé-repo LRvdLinden/bingr-beheer en worden daar gedeployd; de Backend-workflow hier raakt de functie niet. De tabellen en `bingr_admin_*`-functies die hij gebruikt staan wel hier in `supabase/schema.sql`. Apps roepen `admin` nooit aan; de enige openbare actie is `unsubscribe` (vanaf `bingr.online`). Het enige wat apps ervan merken: berichten (hierboven), en dat e-mails met berichten een afmeldlink naar `bingr.online/unsubscribe/` hebben. Accountmails (bevestigen, wachtwoord) worden altijd verstuurd.

**Nieuwsbrief** (sinds build 120, contract `docs/NEWSLETTER.md`): de functie `newsletter` stuurt zo 09:00 en wo 18:00 (Amsterdam) "wat is nieuw aan films en series" naar ingeschreven accounts (standaard ingeschreven; afmelden zet `account_email_prefs.newsletter_opt_out`). Links in die mail gaan naar `https://bingr.online/titel/?type=movie|tv&id=<tmdb-id>&q=<titel>&y=<jaar>`; met de app geïnstalleerd opent die (universal links / app links), anders de webspeler (`/web/#/titel?…`).

## Status en monitoring (bingr.online/status)

Een aparte Edge Function `status` controleert elke 5 minuten de backend, de website en de downloads. Apps roepen die niet aan; ze hoeven er niets voor te doen.

- **`ping`** (nieuw in device-auth en web-proxy): `{action:"ping"}` geeft `{ok:true}`, zonder inloggen en zonder database. Alleen voor de statuscontrole.
- **Openbaar:** `GET /functions/v1/status?action=public` (of POST `{action:"public"}`), zonder sleutel, ~60 s in de cache. Antwoord: `{generated_at, overall:{state, down, degraded}, groups:[{id, name:{nl,en}, monitors:[{id, name:{nl,en}, state, checked_at, ms24, uptime:{d1,d7,d30,d90}, days:[{d, u, s}] (90 dagen)}]}], incidents:[{id, monitor_id, name, started_at, ended_at, duration_s}] (30 dagen)}`. `state` is `up`, `degraded` (verminderd) of `down`; `s` per dag ook `none` (geen gegevens). Alleen openbare monitors; nooit gebruikers- of apparaataantallen.
- **Intern** (header `x-status-secret` = function-secret `STATUS_CRON_SECRET`, alleen pg_cron en de functie `admin`): `run` (controleren), `admin` (alles, ook niet-openbare monitors, actieve apparaten per platform en de planning), `checks`, `monitor_save`, `monitor_delete`. Het beheer gebruikt dit via `admin` `{action:"status", op:…}`.
- **Regels:** time-out 10 s per controle. Eén fout = verminderd, twee fouten op rij = storing (incident open), twee goede controles op rij = storing voorbij. GitHub-builds tellen per run en alleen de echte build-jobs: zie "Build 147" → "Statuspagina: GitHub-builds". Trager dan 5 s = verminderd; TLS-certificaat van bingr.online minder dan 14 dagen geldig = verminderd. Uptime telt alleen storingen als uit.
- **Tabellen:** `status_monitors`, `status_checks` (ruwe controles, 90 dagen bewaard), `status_daily` (dagtotalen, Nederlandse tijd), `status_incidents`. Alleen de service role kan erbij.
- **Planning:** pg_cron-taak `bingr-status` (elke 5 min) roept via pg_net de functie aan. De Backend-workflow zet de taak bij elke deploy opnieuw klaar met het geheim; dat staat nooit in de repo.
- **Meldingen:** bij het openen en sluiten van een storing een e-mail naar `BINGR_ALERT_EMAIL` (optioneel), via dezelfde SMTP-instellingen als de berichten.

## Build 68: kijkstatistieken (zoals Trakt)

De server houdt per profiel bij hoeveel er gekeken is: per lokale dag, per soort (film, serie, live) en per titel. Hij telt dat zelf op uit `stream_start` / `stream_ping` / `stream_stop`; de apps sturen alleen een paar extra velden mee en lezen het resultaat met `watch_stats`.

### `stream_start`: extra velden (optioneel)

| Veld | Inhoud |
|---|---|
| `series_id` | bij een aflevering: de serie-id van de app (max. 200 tekens), dezelfde id als in `ep:<serieID>\|s-e`, voortgang en collecties |
| `series_title` | bij een aflevering: de serietitel (max. 200) |
| `tz` | IANA-tijdzone van het apparaat, bv. `"Europe/Amsterdam"`; bepaalt op welke dag de kijktijd valt |

- `kind`: `"movie"`, `"episode"` of `"live"`; `"catchup"` (terugkijken) telt als live. Een andere waarde telt niet mee (wel voor de limiet en de geschiedenis).
- `content_id` blijft: bij een film de film-id, bij een aflevering de afleverings-id, bij live de zender-id.
- `stream_ping` accepteert ook `series_id` / `series_title` (alleen nodig als de titel wisselt zonder nieuwe `stream_start`; normaal: bij elke nieuwe titel `stream_start`).
- **Oudere apps** sturen deze velden niet. Dan: tijdzone `Europe/Amsterdam`; serie = de titel vóór `S<n>E<n>` / `S<n>:E<n>` (en vóór ` · `), sleutel `t:<serietitel in kleine letters>`. Die sleutel is anders dan de `series_id` van nieuwe apps, dus dezelfde serie kan in de overgangsperiode twee keer in de lijst staan.
- **Live:** de zendernaam is het deel van `title` vóór ` · ` ("NPO 1 · Journaal" → "NPO 1"). Stuur dus zoals nu de zendernaam vooraan.

### Hoe de server telt

- **Tabel** `account_watch_stats` (alleen service role, RLS zonder policies): `user_id, profile_id, profile_name, day (lokale dag in tz), kind (movie|episode|live), item_key, title, episodes (text[], unieke afleverings-id's, max. 500), minutes (numeric), plays (int), updated_at`. Sleutel: `(user_id, profile_id, day, kind, item_key)`.
- **`item_key`**: film = `content_id`; aflevering = `series_id` (oude apps: `t:<serietitel>`); live = `content_id` van de zender. Zonder `content_id`: `t:<titel>`.
- **`title`**: filmtitel (deel vóór ` · `), serietitel, zendernaam.
- **Kijktijd:** bij elke `stream_ping` en `stream_stop` (en bij een nieuwe `stream_start` op hetzelfde apparaat) telt de server de tijd sinds het laatst getelde moment (`account_streams.last_accounted_at`) bij de titel die liep, **max. 3 minuten per keer** (een gat telt niet). Was de stream al verlopen (geen ping in 90 s), dan alleen tot de laatste ping. Pauze telt mee zolang de app pingt (zoals bij de limiet).
- **Weergaven:** één `plays` per `stream_start`.
- **Afleveringen:** elke afleverings-`content_id` waarvoor kijktijd is geteld, komt (uniek) in `episodes`.
- **Bewaren:** 400 dagen (opruimen in `bingr_cleanup`). `delete_account` wist alles (on delete cascade).
- **Start:** eenmalig gevuld uit de bestaande kijkgeschiedenis (max. 8 dagen terug, Nederlandse tijd). Echte telling vanaf 13 oktober 2026.

### `watch_month` (maandaggregatie, alleen server, build 158)

- **Tabel** `public.watch_month` (alleen service role, RLS zonder policies): `user_id` (→ `auth.users` on delete cascade),
  `profile_id`, `month` (`YYYY-MM`, lokale maand), `kind` (movie|episode|live), `item_key` (zelfde sleutel als
  `account_watch_stats`), `title` (versleuteld), `plays`, `minutes`, `episodes` (unieke afleverings-id's, max. 1000),
  `first_at`, `last_at`, `first_label` / `last_label` (versleuteld: de streamtitel van de eerste en laatste keer, bv.
  "Serie · S1:E2 · Naam"), `tz`, `tmdb_id`, `poster`, `backdrop` (door de maandrecap opgezocht), `approx`, `updated_at`.
  Sleutel `(user_id, profile_id, month, kind, item_key)`.
- **Bijgewerkt** door de trigger `watch_month_sync` op `account_watch_stats`: elke `stream_start` / `stream_ping` /
  `stream_stop` telt het verschil (weergaven, minuten, nieuwe afleveringen) direct op; een gewiste dagrij
  (`delete_watch_stats`, opruimen) wist de maandrij van die titel. Een fout stopt het afspelen nooit.
- **Alleen Lifetime:** voor Gratis-accounts schrijft de trigger niets. Wordt een account Lifetime (`account_plans`, trigger
  `watch_month_upgrade`), dan begint de aggregatie op dat moment, aangevuld met de laatste 8 dagen uit `account_watch_stats`.
  Terug naar Gratis: niet meer bijgewerkt, wat er is blijft tot de bewaartermijn voorbij is.
- **Start:** eenmalig gevuld voor Lifetime-accounts uit `account_watch_stats` (sinds oktober 2026; tijden bij benadering, `approx`).
- **Bewaren:** 13 maanden (de lopende maand en de 12 ervoor), in `bingr_cleanup`. Gebruikt door de maandrecap
  (docs/NEWSLETTER.md); de apps lezen deze tabel niet.

### `watch_stats` (ingelogd)

Body: `{period: "week"|"month"|"year" (standaard "month"), offset: 0 (0 = huidig, -1 = vorige …, min. -600; positief = 0), profile_id?: string (ontbreekt/null/"" = alle profielen), tz?: IANA (standaard Europe/Amsterdam)}`. Een week loopt van maandag t/m zondag; "vandaag" is de datum in `tz`.

```json
{
  "period": "month", "offset": 0, "from": "2026-10-01", "to": "2026-10-31", "label_hint": "2026-10",
  "tz": "Europe/Amsterdam", "profile_id": null,
  "totals": {
    "minutes": 1260,
    "movies": {"count": 4, "minutes": 410},
    "series": {"shows": 3, "episodes": 17, "minutes": 690},
    "live": {"channels": 6, "minutes": 160}
  },
  "by_bucket": [{"key": "2026-10-01", "minutes": 95, "movie_minutes": 0, "episode_minutes": 80, "live_minutes": 15}, …],
  "top": {
    "series": [{"title": "Bluey", "item_key": "xs7", "minutes": 300, "episodes": 9}],
    "movies": [{"title": "Dune", "item_key": "xv5", "minutes": 155}],
    "channels": [{"title": "NPO 1", "item_key": "x12", "minutes": 90}]
  },
  "profiles": [{"profile_id": "…", "profile_name": "Léon", "minutes": 900}],
  "since": "2026-10-06"
}
```

- **Alle minuten zijn hele getallen** (afgerond); `totals.minutes` is de afgeronde som, dus niet altijd precies de som van de afgeronde delen.
- **`label_hint`**: week `"2026-W42"` (ISO-week), maand `"2026-10"`, jaar `"2026"`. Apps maken hun eigen label uit `from`/`to` ("12–18 okt", "oktober 2026", "2026").
- **`by_bucket`**: altijd compleet en op volgorde, ook dagen zonder kijktijd (0): per dag (`"YYYY-MM-DD"`) bij week en maand, per maand (`"YYYY-MM"`, 12 stuks) bij jaar.
- **`top`**: max. 10 per soort, meeste minuten eerst; alleen titels met minstens 1 minuut. Tellers (`count`, `shows`, `channels`) tellen ook alleen titels met minstens 1 minuut. `episodes` = unieke afleveringen in de periode.
- **`profiles`**: alleen bij alle profielen (`profile_id` null), anders `[]`. Naam zoals het profiel nu heet (`account_data`), anders de naam van toen. `profile_id` `null` = kijktijd van een oude app zonder profiel.
- **`since`**: eerste dag met gegevens (voor dit profiel / alle profielen), of `null` als er nog niets is. Toon dan de lege staat: "Statistieken worden bijgehouden vanaf 13 oktober 2026" (EN "Statistics are being kept since 13 October 2026").
- `item_key` is bij nieuwe apps de eigen id (film-id, `series_id`, zender-id): een tik kan de detailpagina openen als die titel in de bibliotheek staat. `t:…` = afgeleid van de titel (geen id).

### `delete_watch_stats` (ingelogd)

`{profile_id?}` → `{ok:true}`. Met `profile_id`: alleen dat profiel; zonder (of `null`/`""`): het hele account. Roep dit ook aan bij het verwijderen van een profiel (tombstone), zodat de statistieken van dat profiel meteen weg zijn.

### Wie ziet wat (in de apps)

- **Hoofdprofiel** (`isMain`): Mijn Bingr → **Statistieken** met alle profielen samen, en een filter "Alle profielen" + per profiel (rond avatar). Mag ook de statistieken van een ander profiel of alles wissen.
- **Ander profiel en kinderprofiel:** alleen de eigen statistieken (`profile_id` = het actieve profiel), zonder filter; "Statistieken wissen" wist alleen het eigen profiel.
- De server weet niet welk profiel actief is: deze beperking gebeurt in de app, net als bij de andere onderdelen die alleen het hoofdprofiel ziet (nu aan het kijken, kijkgeschiedenis).
- **Website** (bingr.online/account, sectie Statistieken): alles, met het profielfilter (hoofdaccount). **Webspeler** (Instellingen → Statistieken): zoals de apps.

### Scherm (alle platforms)

Periode **Week / Maand (standaard) / Jaar** met ‹ › om terug en (tot de huidige periode) vooruit te gaan; tegels **Uren gekeken**, **Films** (aantal + uren), **Series** (series, afleveringen, uren), **Live TV** (zenders, uren); een staafgrafiek per dag (week/maand) of per maand (jaar), gestapeld: films in de accentkleur (rood), series blauw `#3B82F6`, live oranje `#F59E0B`; toplijsten series, films en zenders; **Statistieken wissen** met bevestiging.

## Abonnementen: Gratis en Lifetime

Er zijn twee abonnementen. Betalen kan sinds build 133 op bingr.online/upgrade/ (Stripe, zie "Betalen (Stripe, build 133)"); de server regelt wat elk abonnement mag.

| | **Gratis** (€ 0) | **Lifetime** (€ 4,99 eenmalig) |
|---|---|---|
| Tegelijk kijken (`limits.streams`) | 1 | tot 3 |
| Ingelogde apparaten (`limits.devices`) | 8 | 15 |
| Servers (`limits.servers`) | 1 | onbeperkt (`null`) |
| Statistieken (`features.stats`) | – | ✓ |
| Nu aan het kijken + kijkgeschiedenis 7 dagen (`features.now_watching`) | – | ✓ |
| Trakt-koppeling (`features.trakt`) | – | ✓ |
| Meer dan één server (`features.multi_server`) | – | ✓ |
| Thema's en accentkleuren (`features.themes`) | – | ✓ |

- **Opslag:** tabel `account_plans` (`user_id` pk → `auth.users` on delete cascade, `plan` `'free'|'lifetime'` standaard `'free'`, `max_streams` / `max_devices` (null = standaard van het abonnement), `source` `'legacy'|'admin'|'purchase'`, `note`, `granted_by`, `created_at`, `updated_at`). RLS: de gebruiker leest alleen zijn eigen rij; schrijven alleen de functies (service role). **Geen rij = Gratis.**
- **Account verwijderd:** de rij in `account_plans` gaat mee (cascade). De aankopen blijven bewaard zonder koppeling aan het account (zie "Betalen" → "Bewaarplicht"); een nieuw account met hetzelfde e-mailadres krijgt een eerder gekochte Lifetime dus niet vanzelf terug (dat kan het beheer, `source='admin'`).
- **Bestaande accounts:** alle accounts die bestonden toen de abonnementen werden ingevoerd, kregen Lifetime cadeau (`source:'legacy'`). Dat gebeurt één keer (markering `plans_legacy_done` in `app_settings`); nieuwe accounts daarna beginnen op Gratis.
- **Beheer:** kan een account Lifetime geven (`source:'admin'`, gratis) en per account `max_streams` (1–50) en `max_devices` (1–200) verhogen, ook bij Gratis.
- **Build 128: Lifetime = tot 3 schermen tegelijk** (de limiet van Bingr). Overal tonen als "tot 3 schermen" met eronder: NL "Hoeveel je tegelijk kunt kijken, hangt ook af van je IPTV-aanbieder." / EN "How many you can watch at once also depends on your IPTV provider." De getallen in de vergelijking komen uit `entitlements` (eigen abonnement) en voor het andere abonnement uit de standaard (Gratis 1 scherm, 8 apparaten, 1 server; Lifetime tot 3 schermen, 15 apparaten, onbeperkt). Apple-builds tonen nooit een prijs.
- **Standaardwaarden** staan in `supabase/functions/_shared/plans.ts` (met unittests in `plans_test.ts`); apps gebruiken altijd de getallen uit `entitlements`, nooit een vast getal.

### `trakt_oauth` (device-auth, ingelogd; BingrTrack 1.0.2)
Track koppelt zelf aan Trakt (apparaatcode). Body `{action:"trakt_oauth", step:"code"|"poll"|"refresh", device_code?, refresh_token?}`; alleen Lifetime (`entitlements.features.trakt`, anders 403 `trakt_not_allowed`), 600 per uur per account. De server gebruikt het client secret van de Trakt-app van Bingr (`BINGR_TRAKT_CLIENT_SECRET`) of, als dat gezet is, `TRACK_TRAKT_CLIENT_SECRET` met het `client_id` uit de body. Antwoord altijd HTTP 200 `{status:<Trakt-status>, data, retryAfter?}` (status 0 = netwerkfout); `503 not_configured` zonder secret. Het secret verlaat de server nooit.

### `entitlements` (device-auth, ingelogd)

Body `{platform?, device_id?}`; `platform` is één van `ios`, `ipados`, `tvos`, `macos`, `android`, `androidtv`, `tizen`, `web`. Zonder `platform` neemt de server het platform van het geregistreerde apparaat (`device_id`); onbekend = geen upgrade-link.

```json
{
  "plan": "free",
  "limits": { "streams": 1, "devices": 8, "servers": 1 },
  "features": { "stats": false, "now_watching": false, "trakt": false, "multi_server": false, "themes": false },
  "upgrade": { "url": "https://bingr.online/upgrade/", "link": true, "price": "€ 4,99", "price_en": "€4.99" },
  "plans": { "free": { "streams": 1, "devices": 8, "servers": 1 }, "lifetime": { "streams": 3, "devices": 15, "servers": null } }
}
```

- **`plans`** (build 128): de standaardlimieten van beide abonnementen (uit `plans.ts`), voor de vergelijking Gratis/Lifetime. `limits` is wat dít account mag (met eigen limieten uit het beheer); de vergelijking toont altijd `plans`, nooit de eigen limieten. Ontbreekt `plans` (oudere server), gebruik dan Gratis 1/8/1 en Lifetime 3/15/onbeperkt.

- Hetzelfde object staat als `entitlements` in het antwoord van **`heartbeat`** (platform van dat apparaat, of `platform` in de body) en **`config`** (met `platform`/`device_id` in de body). Kon de server het niet bepalen, dan ontbreekt het veld: houd dan de laatst bekende waarde aan.
- **`upgrade.link`**: per platform in te stellen in het beheer (`app_settings`, sleutel `upgrade_link` = `{"apple": false, "android": true, "androidtv": true, "tizen": true, "web": true}`; `apple` geldt voor ios, ipados, tvos en macos). Standaard **uit voor Apple**: de Apple-apps tonen dan wel de vergelijking Gratis/Lifetime, maar **geen link, knop of QR-code** naar de betaalpagina. Staat het aan, dan opent de app `upgrade.url` (mag `?from=app&platform=<platform>` meegeven; op een tv als QR-code).
- Prijs: `price` (Nederlands) en `price_en` (Engels).

### Afdwingen

| Wat | Waar | Gratis-account |
|---|---|---|
| Tegelijk kijken | server: `stream_start` | **403** `{error:"stream_limit", limit, plan, streams:[…]}` (zelfde vorm als voorheen, plus `plan`) |
| Ingelogde apparaten | server: `register_device` | **403** `{error:"device_limit", limit, plan, devices:[…]}` (bestaande apparaten blijven ingelogd) |
| Statistieken | server: `watch_stats` | **403** `{error:"feature_locked", feature:"stats", plan:"free"}` |
| Nu aan het kijken / kijkgeschiedenis | server: `list_streams`, `watch_log` | **403** `{error:"feature_locked", feature:"now_watching", plan:"free"}` |
| Trakt, aantal servers, thema's en accentkleuren | alleen in de apps, op `features` / `limits.servers` | – |

- `register_device`, `list_devices`, `stream_start` en `list_streams` geven `limit` = de limiet van het abonnement (of de eigen limiet).
- De kijktijd wordt ook voor Gratis-accounts bijgehouden (`stream_start/ping/stop`), zodat de statistieken er na het upgraden meteen zijn. `delete_watch_stats` werkt altijd.
- **In de apps bij `feature_locked`:** een slotje met de vergelijking en (als `upgrade.link`) de knop **Upgrade naar Lifetime**. Bij Gratis met meer servers dan `limits.servers`: alleen de hoofdserver gebruiken; servers worden nooit gewist.

### Website

- **bingr.online** (homepage): vergelijkingstabel Gratis / Lifetime met **Maak gratis een account** en **Upgrade naar Lifetime** (→ /upgrade/).
- **bingr.online/upgrade/**: ingelogd het huidige abonnement (`entitlements` met `platform:"web"`) en de vergelijking; Gratis: het vinkje (directe levering / afstand herroepingsrecht) en de knop **Koop Lifetime – € 4,99** (build 133, zie hieronder; zonder Stripe-sleutel een uitgeschakelde knop "Betalen is binnenkort beschikbaar"). Niet ingelogd: eerst inloggen of een account maken, daarna terug naar /upgrade/. Parameters `?from=app&platform=…` worden geaccepteerd.
- **Mijn Bingr** (/account/): "Abonnement: Gratis/Lifetime" met de limieten en een Upgrade-link; bij een gekochte Lifetime "Gekocht op …" met de link naar de kwitantie (build 133); Statistieken en Nu aan het kijken met een slotje voor Gratis.

## Betalen (Stripe, build 133)

Lifetime (€ 4,99 eenmalig, incl. btw) is te koop op **bingr.online/upgrade/**, alleen op de website. Verkoper is **PixelForges** (Apeldoorn, KvK 70031576, btw NL001876986B40, support@bingr.online); Bingr is een product van PixelForges. Betalen gaat via **Stripe Checkout** (doorsturen naar checkout.stripe.com, geen Stripe.js op de site). De betaalmethoden (iDEAL, kaart, Apple Pay, Bancontact, …) kiest het Stripe-dashboard. Bingr ziet en bewaart nooit betaalgegevens.

- **Apple-apps:** nooit een prijs, koopknop, link of QR-code naar de betaalpagina (`upgrade.link.apple` blijft `false`), met twee uitzonderingen sinds build 167: de **in-app aankoop via StoreKit** (`iap.apple`, prijs uit StoreKit) en de **EU External Purchase Link** (achter de flag `upgrade.link_eu_apple`, alleen in de EU, met het informatieblad van Apple). Verder niets: geen vaste prijs, geen kortingscode, geen QR-code. Een gekochte Lifetime werkt daar wel meteen (via `entitlements`). Zie "Build 167: alleen Lifetime".
- **Andere apps** (Android, Android TV, Samsung TV): met `upgrade.link` openen ze `upgrade.url`; betalen gebeurt daar in de browser.

### Functie `billing` (`/functions/v1/billing/<actie>`, header `apikey`)

| Actie | Inloggen | Antwoord |
|---|---|---|
| `config` (GET/POST) | nee | `{enabled, mode: "test"\|"live"\|null, price_cents: 499, currency: "eur", product: "Bingr Lifetime"}` |
| `checkout` (POST `{lang?: "nl"\|"en", waiver: true}`) | ja | `{url}` → doorsturen naar Stripe. **409** `already_lifetime` (ook cadeau/beheer), **400** `waiver_required`, **429** `rate_limited` (10 per account / 30 per IP per 10 min), **503** `billing_unavailable` (geen `STRIPE_SECRET_KEY`), **502** `stripe_error` |
| `status` (GET/POST `session_id`) | ja | `{paid, status, payment_status, plan}`. Vangnet: is de sessie betaald, dan zet de functie Lifetime meteen (idempotent), ook als de webhook nog niet binnen is. Sessie van een ander account: **404** |
| `purchases` (GET/POST) | ja | `{items:[{created_at, paid_at, amount, currency, status, refunded_at, receipt_url, invoice_url, invoice_pdf}]}` (eigen aankopen, max. 10; links van Stripe, alleen `https://…stripe.com/…`) |

Zonder (geldig) token **401** `not_signed_in`, geblokkeerd account **401** `user_banned` (zoals device-auth). CORS: https://bingr.online (en localhost).

**Checkout Session:** `mode=payment`, één regel `price_data` (eur, `PRICE_CENTS` = 499 en `PRODUCT_NAME` = "Bingr Lifetime" uit `_shared/plans.ts`), `client_reference_id` en `metadata.user_id` = account-id, `metadata.plan = lifetime`, `metadata.withdrawal_waiver_at` (tijd van het vinkje), `customer_email` = e-mail van het account, `locale` nl/en, `success_url` `https://bingr.online/upgrade/?status=success&session_id={CHECKOUT_SESSION_ID}`, `cancel_url` `…/upgrade/?status=cancel`, `invoice_creation` aan (factuur/kwitantie met de verkoper in de voettekst), `payment_intent_data.statement_descriptor_suffix = BINGR` (afschrift "PIXELFORGES* BINGR", de prefix staat in het dashboard), `custom_text.submit` met de afstand van het herroepingsrecht en "Verkoper: PixelForges (KvK 70031576)". Met function-secret `STRIPE_AUTOMATIC_TAX=true`: `automatic_tax` aan, prijs `tax_behavior=inclusive`, `tax_code txcd_10000000`. Idempotency-Key per account, taal en minuut.

### Webhook `stripe-webhook` (`/functions/v1/stripe-webhook`, verify_jwt uit)

- Handtekening: header `Stripe-Signature` (`t=…,v1=…`), HMAC-SHA256 van `"<t>.<ruwe body>"` met `STRIPE_WEBHOOK_SECRET`, tolerantie 5 minuten; fout, te oud of ontbrekend → **400**.
- `checkout.session.completed` met `payment_status: paid` en `checkout.session.async_payment_succeeded` → aankoop `paid` en `account_plans` upsert `plan='lifetime'`, `source='purchase'`, `granted_by='stripe'`, `note` = sessie-/payment-intent-id (geen persoonsgegevens); bestaande `max_streams`/`max_devices` blijven.
- `checkout.session.completed` met `unpaid` (vertraagde betaalmethode) → aankoop `pending`; `checkout.session.async_payment_failed` → `failed` (abonnement verandert niet).
- `charge.refunded` (volledig) → `refunded`; `charge.dispute.created` → `disputed`. Een gedeeltelijke terugbetaling verandert het abonnement niet, maar komt wel in `billing_refunds` (omzet). Was Lifetime van dit account gekocht (`source='purchase'`) en is er geen andere betaalde aankoop, dan terug naar **Gratis**: zonder eigen limieten gaat de rij weg, met eigen limieten blijft een rij `plan='free'`. Lifetime uit het beheer of cadeau (`admin`/`legacy`) blijft staan. Een terugbetaalde aankoop wordt nooit opnieuw actief door een laat event.
- **Omzet (tab Omzet in het beheer):** bij een betaalde aankoop haalt de webhook de PaymentIntent op (`expand[]=latest_charge.balance_transaction`, met `STRIPE_SECRET_KEY`) en zet `fee`, `net_amount`, `charge_id`, `payment_method` (type; `apple_pay`/`google_pay` bij een kaart met wallet) en `country` (factuuradres, anders land van de kaart; alleen de landcode). Is de balance transaction er nog niet, dan bij `charge.updated` (6e event), of via de beheeractie `revenue_backfill`. Met Stripe Tax (`automatic_tax` aan) komt `total_details.amount_tax` in `tax_amount`. Elke terugbetaling (`GET /v1/refunds?charge=…`, ook gedeeltelijk; zonder sleutel één rij per charge met `amount_refunded`) en elke chargeback (bedrag + dispute fee) komt in `billing_refunds`. Een fout bij het ophalen laat de webhook gewoon slagen.
- **Account intussen verwijderd:** een laat event (betaling van een vertraagde methode, terugbetaling, chargeback) wordt nog vastgelegd bij de aankoop (`user_id` null), maar geeft of neemt geen Lifetime (`result` `account_deleted`, of `refunded_account_deleted` / `disputed_account_deleted`). Bestaat het account bij een nieuwe aankoop al niet meer (foreign key), dan komt de aankoop er zonder account bij (`user_deleted_at` = nu).
- Idempotent: `billing_events` (event-id uniek, 90 dagen bewaard) en elke stap zelf. Antwoord `200 {received:true, result}`; bij een fout 500 (Stripe probeert opnieuw).
- Logs: alleen eventtype en resultaat, nooit e-mailadressen, namen of betaalgegevens.

### Tabellen (`supabase/schema.sql`)

- **`billing_purchases`**: `id`, `user_id` (→ auth.users, **on delete set null**; `null` = account verwijderd), `user_deleted_at` (moment van verwijderen, gezet door de trigger `bingr_billing_user_unlinked`), `stripe_session_id` (uniek), `payment_intent`, `amount` (centen, incl. btw), `currency`, `status` `pending|paid|failed|refunded|disputed`, `paid_at`, `refunded_at` (volledig terugbetaald/chargeback), `created_at`, `updated_at`. Voor de omzet: `charge_id` (`ch_…`/`py_…`), `fee` (Stripe-kosten in centen, `null` = nog niet bekend), `net_amount` (balance transaction: bedrag − kosten), `tax_amount` (btw volgens Stripe Tax; `null` = geen Stripe Tax), `payment_method` (`card`, `ideal`, `apple_pay`, `bancontact`, …), `country` (ISO-landcode), `details_at`. RLS: de gebruiker leest alleen zijn eigen rijen; schrijven alleen de functies (service role).
- **`billing_refunds`**: `id` (`re_…`, `dp_…`/`du_…`, of `ch_…` zonder Stripe-sleutel; aankopen die al terugbetaald waren kregen eenmalig `ch_legacy_<id>`), `purchase_id` (→ billing_purchases, cascade), `kind` `refund|dispute`, `amount` (centen), `fee` (dispute fee), `refunded_at`, `created_at`. Alleen service role.
- **`app_settings.revenue_vat`**: `{rate: 21}`, het btw-tarief voor de omzet zonder Stripe Tax (bedragen incl. btw: btw = bruto × 21/121); in te stellen in het beheer.
- **`billing_events`**: `id` (evt_…), `type`, `result`, `created_at` (alleen service role).
- **`app_settings.billing_webhook`**: `{endpoint_id, mode, url}` van het endpoint dat de workflow aanmaakte.
- Beheer: `bingr_admin_stats` geeft `purchases_paid`, `purchases_refunded`, `purchases_7d`, `revenue_cents` (som van de betaalde aankopen; terugbetaald telt niet mee); `bingr_admin_users` / `bingr_admin_user` geven bij `plan` `purchased_at`, `amount`, `currency`, `status` (laatste aankoop) en `user_detail.purchases`; `bingr_admin_insights` metric `purchases` (`paid`, `refunded`); `bingr_admin_revenue(p_edges, p_mode live|test|all, p_ranges)` (per tijdvak `count`, `gross`, `vat`, `fees`, `refunds`, `refunds_vat`, `refund_count`, en totalen per bereik met verdeling per betaalmethode en land) en `bingr_admin_revenue_rows` (CSV: datum, soort, bedrag, btw, kosten, methode, land; geen account of Stripe-id). De beheer-app krijgt "Nieuwe Lifetime-aankoop" (alleen het bedrag; voorkeur `purchases`, ontbreekt = aan) via de cron van `push` (watermerk `admin_push_state.last_purchase_at`).

### Bewaarplicht (account verwijderd)

Aankopen moeten 7 jaar bewaard blijven (fiscale bewaarplicht), ook als het account wordt verwijderd, maar zonder persoonsgegevens.

- **Verwijderen** (device-auth `delete_account`, beheer `user_delete`, het opruimen van onbevestigde accounts of elke andere `auth.admin.deleteUser`): `billing_purchases.user_id` wordt `null` (foreign key **on delete set null**) en de trigger `bingr_billing_user_unlinked` zet `user_deleted_at`. `billing_refunds` hangt aan de aankoop en blijft dus ook. `account_plans` gaat wel weg.
- **Wat blijft:** datum (`created_at`, `paid_at`, `refunded_at`), bedrag, btw (`tax_amount`, of berekend met het tarief), Stripe-kosten en netto, betaalmethode (alleen het soort), land (alleen de code), status en de Stripe-id's (`cs_…`, `pi_…`, `ch_…`, `re_…`/`dp_…`; de boekhouding gaat uit van Stripe). Er staan in deze tabellen **geen** e-mailadressen, namen, adressen of betaalgegevens, en ook geen kwitantie-URL: die haalt `billing purchases` live bij Stripe, alleen voor het eigen (ingelogde) account, dus na verwijderen niet meer.
- **Zichtbaarheid:** RLS blijft `user_id = auth.uid()`; een rij zonder account ziet niemand via de API. Het beheer telt alles mee: `bingr_admin_stats`, `bingr_admin_insights` (`purchases`), `bingr_admin_revenue` en `bingr_admin_revenue_rows` filteren niet op het account (geen join met `auth.users`), dus de tab Omzet en het Overzicht blijven compleet. `bingr_admin_purchase` (laatste aankoop per account) vindt bij een verwijderd account niets meer.
- **Bewaartermijn:** `bingr_billing_retention(p_now)` verwijdert aankopen **zonder account** waarvan het laatste moment (aangemaakt, betaald, terugbetaald, of een rij in `billing_refunds`) in een boekjaar (kalenderjaar, Europe/Amsterdam) ligt dat meer dan 7 jaar geleden is afgelopen: een aankoop uit 2026 gaat op of na 1 januari 2034 weg. De terugbetalingen gaan mee (cascade). Dagelijks via `bingr_support_cleanup` (pg_cron `bingr-support-cleanup`, sleutel `purchases` in het antwoord). Bij een bestaand account blijven de aankopen tot het account wordt verwijderd.
- **Migratie:** `schema.sql` maakt `user_id` nullable en vervangt een foreign key met on delete cascade door `billing_purchases_user_id_fkey` met on delete set null (herhaalbaar).
- **Tests:** `supabase/tests/billing_test.sh` (lokale Postgres: migratie vanaf de oude tabel, account met aankoop verwijderen → aankoop blijft met `user_id` null, omzet gelijk, RLS, bewaartermijn) blokkeert de deploy; na het schema controleert de stap "Bewaarplicht aankopen - rooktest" in Backend de foreign key, de kolom, de trigger en de functie op de server. De webhookstappen staan in `_shared/billing_test.ts`.

### Terugbetalen

Op verzoek via support (support.bingr.online): terugbetalen in het **Stripe-dashboard** (Betalingen → Terugbetalen, volledig). De webhook zet het account dan vanzelf terug naar Gratis. Een chargeback doet hetzelfde. Lifetime opnieuw geven kan altijd in het beheer (`source='admin'`).

### Instellen (workflow Backend, job `billing`)

- GitHub-secrets in **LRvdLinden/iptv-ios-appletv**: `STRIPE_SECRET_KEY` (verplicht om betalen aan te zetten; begin met `sk_test_…`), optioneel `STRIPE_AUTOMATIC_TAX` (`true`) en `STRIPE_WEBHOOK_SECRET` (alleen als je het endpoint zelf in Stripe maakte). Ontbreekt `STRIPE_SECRET_KEY`, dan haalt de workflow hem ook van de server: betalen staat uit (503 `billing_unavailable`, site "Betalen is binnenkort beschikbaar").
- De job maakt het webhook-endpoint `https://<ref>.supabase.co/functions/v1/stripe-webhook` zelf aan (per modus, test en live apart) met de zes events hierboven (ook `charge.updated`) en zet het signing secret als function-secret `STRIPE_WEBHOOK_SECRET` (gemaskeerd, nooit in het log). Bestaat het endpoint al maar is het secret onbekend, dan gebruikt hij GitHub-secret `STRIPE_WEBHOOK_SECRET`, anders vervangt hij het endpoint.
- Rooktest: `billing` zonder inloggen 401, webhook met foute handtekening 400 (met juiste 200), en met een tijdelijk account 503 (zonder sleutel) of in testmodus een echte Checkout Session, `status` onbetaald en 409 `already_lifetime`.
- **Naar live:** GitHub-secret `STRIPE_SECRET_KEY` vervangen door de `sk_live_…`-sleutel (of een restricted key `rk_live_…` met schrijfrechten op Checkout Sessions en Webhook Endpoints en leesrechten op Payment Intents, Charges, Refunds, Balance (balance transactions) en Invoices) en de workflow **Backend** opnieuw draaien (Actions → Backend → Run workflow). Die maakt het live-endpoint en het live-secret aan. Testaankopen blijven in `billing_purchases` staan (herkenbaar aan `cs_test_`).

## Herinneringen per profiel

Elk profiel (ook een kinderprofiel of een profiel met pincode) zet, ziet en verwijdert alleen zijn **eigen** herinneringen. Meldingen komen wel voor de herinneringen van **alle** profielen op het apparaat, ook als een ander profiel open staat of als niemand gekozen is.

State-section `reminders` (één lijst voor het hele account, zoals sinds build 44):

```json
{
  "items": [ { "id": "p:<profiel-id>:<zender-id>-<start in s>", "profileID": "<profiel-id>", "playlistID": "…",
               "channelID": "…", "channelName": "…", "title": "…", "start": "ISO-8601", "at": "ISO-8601" } ],
  "removed": { "<id>": "ISO-8601" },
  "updatedAt": "ISO-8601"
}
```

- **`id`**: hoofdprofiel `"<zender-id>-<start in seconden>"` (ongewijzigd, zodat oudere apps hem herkennen); elk ander profiel `"p:<profiel-id in kleine letters>:<zender-id>-<start>"`. Zo kunnen twee profielen een herinnering voor hetzelfde programma hebben.
- **`profileID`** (nieuw, optioneel): het profiel-ID in kleine letters, alleen bij een ander profiel dan het hoofdprofiel. Oudere apps schrijven het veld niet mee; lees daarom: `profileID`, anders het profiel uit de `id` (`p:<profiel>:`), anders het **hoofdprofiel**. Profiel-ID's altijd zonder onderscheid tussen hoofd- en kleine letters vergelijken.
- **Lijst:** Android en Samsung TV schrijven `items`, iOS schreef `reminders`. Lees `items`, anders `reminders`, anders `list` (staan `items` en `reminders` er allebei, dan is `items` het nieuwst). Wie schrijft, zet één lijst en laat de andere weg; andere onbekende sleutels (zoals `removed`) blijven staan.
- **In de apps:** het belletje in de tv-gids, de knop "Herinner me"/"Herinnering staat aan" en de lijst met herinneringen (Samsung TV) tonen alleen de herinneringen van het actieve profiel. Een nieuwe herinnering krijgt het actieve profiel.
- **Melding/banner:** voor elke herinnering op het apparaat (iPhone, iPad en Mac: lokale melding 2 minuten van tevoren; Apple TV, Android TV en Samsung TV: banner in de app; Android-telefoon: melding en banner). Heeft het account meer dan één profiel, dan staat de profielnaam ervoor: "For %@: %@" (bijv. "Voor Emma: Journaal"). Na het tonen van de banner gaat de herinnering uit de lijst, zoals altijd (dus ook op de andere apparaten).
- **Kijken vanuit de banner** opent de zender alleen bij een eigen herinnering, of als het actieve profiel geen leeftijdsgrens heeft (anders alleen de melding), zodat een kinderprofiel niet via de herinnering van een ander profiel langs het leeftijdsfilter gaat.
- **Profiel verwijderd** (hier of via een tombstone van een ander apparaat): zijn herinneringen gaan weg, met hun meldingen/alarmen, en de verwijdering gaat mee naar de account.
- **Server:** geen schemawijziging; de section blijft versleutelde JSON.
- **Push:** de functie `push` leest deze section (alleen lezen) en stuurt 2 minuten voor de start een systeem-push naar de apparaten van het account met push (PUSH.md, "Herinneringen"). Een app met geregistreerde push plant dan zelf geen lokale melding meer.

## Build 128: één lijst over alle servers

Per profiel is er, ongeacht het aantal servers, **één** Verder kijken, **één** Mijn lijst, **één** set favoriete en recente zenders en **één** kijkgeschiedenis; collecties gelden over alle servers heen. Niemand verliest iets: items worden nooit automatisch verwijderd. Bestaande sleutels en sections veranderen niet; alles hieronder is een aanvulling, oudere apps negeren het en zien gewoon de (herschreven) lijsten.

### Weergave en openen

- **Over alle servers:** Verder kijken, Mijn lijst, favoriete zenders, recente zenders, geschiedenis en (handmatige) collecties tonen items van **alle** servers van het account, niet alleen van de actieve, op volgorde van laatst bekeken/toegevoegd (`at`). Dezelfde titel op twee servers is één tegel (match: TMDB-id, anders genormaliseerde titel + jaar; zenders: genormaliseerde naam of EPG-id); de tegel van de actieve server gaat voor. Tegels zien er hetzelfde uit als andere tegels (geen label "andere server").
- **Server bestaat nog** (ook niet-actief): openen en afspelen via die server, met zijn eigen inloggegevens uit `get_sources`, zonder de actieve server te wisselen. Kan een app dat technisch niet, dan als terugval zoeken op de actieve server (zie Matching).
- **Server verwijderd** (tombstone in de sources) **of item niet (meer) op zijn server:** op de achtergrond (rustig: alleen als er zulke items zijn, catalogi van andere servers gecachet, niet tijdens afspelen, met time-outs) en bij aanklikken (als het nog niet gebeurd is) zoeken op de andere servers. Voorrang: actieve server, daarna de overige in de volgorde van de sources.
  - **Gevonden** → remap (hieronder) en meteen openen/afspelen op hetzelfde punt.
  - **Niet gevonden** → het item blijft staan. Bij aanklikken een melding met de knoppen **Verwijderen uit {Verder kijken | Mijn lijst | Favorieten | collectie}**, **Zoeken** (zoekscherm met de titel ingevuld) en **Annuleren**:
    - server verwijderd: NL "‘{titel}’ stond op ‘{servernaam}’, maar die server is verwijderd. Op je andere servers ({namen}) is deze titel niet gevonden." · EN "“{title}” was on “{server}”, but that server has been removed. This title wasn't found on your other servers ({names})."
    - item weg van een bestaande server: NL "‘{titel}’ staat niet meer op ‘{servernaam}’ en is ook niet gevonden op {namen}." · EN "“{title}” is no longer on “{server}” and wasn't found on {names} either."
    - geen andere server: NL "‘{titel}’ stond op ‘{servernaam}’, maar die server is verwijderd, en je hebt geen andere server waarop we kunnen zoeken." · EN "“{title}” was on “{server}”, but that server has been removed, and you have no other server to search." (bestaande server: "‘{titel}’ staat niet meer op ‘{servernaam}’, en je hebt geen andere server waarop we kunnen zoeken." · "“{title}” is no longer on “{server}”, and you have no other server to search.")
    - Servernaam onbekend (geen meta): NL "een verwijderde server" · EN "a removed server". Titel onbekend: "Onbekende titel" / "Unknown title".
- **Kinderslot, leeftijdsgrens en verborgen categorieën** van het profiel gelden ook voor items van andere servers en voor de gevonden server.

### Sleutels

- Bestaande sleutels blijven: `<server-id>|<item-id>` in `myList`, `favorites`, `recentChannels`, `history` (id), en `progress[<item-id>]` met `playlistID` (de server). Voor catalogmeta en remap is de sleutel van een voortgangsitem `<playlistID>|<item-id>`, van een collectie-item `<sid>|<id>` (zie Collecties).
- Server-id altijd **hoofdletterongevoelig** vergelijken, item-id exact (zoals sinds build 60).
- **`catalogmeta.items`**: sleutel = server-id in **kleine letters** + `|` + item-id **exact**. Lezen hoofdletterongevoelig.
- **`catalogmeta.remap`**: sleutel = de oude sleutel **helemaal in kleine letters** (ook het item-id); `to` = de nieuwe sleutel ongewijzigd (zoals de app hem schrijft). Opzoeken: eerst `lowercase(sleutel)`; een app mag daarnaast `<sid kleine letters>|<item exact>` proberen.

### State-section `catalogmeta` (hele account, naast `collections`)

```json
{
  "items": {
    "<server-id kleine letters>|<item-id>": {
      "t": "titel", "y": 2019, "k": "movie|series|episode|channel", "tmdb": 603, "img": "https://…",
      "sid": "<server-id>", "sname": "servernaam",
      "ep": { "series": "<server-id>|<serie-id>", "st": "serietitel", "s": 1, "e": 2 },
      "ch": { "name": "NPO 1 HD", "epg": "npo1.nl" },
      "at": "ISO-8601"
    }
  },
  "remap": { "<oude sleutel kleine letters>": { "to": "<nieuwe sleutel>", "at": "ISO-8601" } },
  "updatedAt": "ISO-8601"
}
```

- `y`, `tmdb`, `img`, `ep`, `ch` mogen `null` zijn of ontbreken. `tmdb` is een getal (lees ook een getal als tekst). `ep` alleen bij `k:"episode"`, `ch` alleen bij `k:"channel"`.
- **Schrijven:** bij elke toevoeging (Mijn lijst, favoriet, collectie) en bij afspelen schrijft de app de meta van dat item mee als die ontbreekt of veranderd is (titel, jaar, TMDB-id, poster/logo, servernaam). Uploaden zoals andere sections (ongeveer 3 seconden vertraging; tijdens afspelen niet vaker dan andere uploads).
- **Samenvoegen:** per sleutel (items en remap apart) wint de nieuwste `at`. Onbekende velden op het hoogste niveau blijven staan.
- **Begrenzen** (vóór elke upload): items waar in geen enkel profiel of collectie meer naar verwezen wordt en die ouder zijn dan 90 dagen weg; `remap`-regels ouder dan 180 dagen weg; maximaal 6000 items (eerst de oudste waarnaar niet verwezen wordt); en de hele section onder ~1 MB (de server weigert boven 1 MB met 413 `too_large`; mik op < 900 KB door de oudste items weg te laten).
- **Server:** geen schemawijziging. `put_state`/`get_state` accepteren elke section-naam (`[a-zA-Z0-9._:-]`, max 80 tekens), data max 1 MB (JSON-tekst), max 200 sections per account. De workflow Backend test `catalogmeta` end-to-end (opslaan, teruglezen, > 1 MB = 413).

### Matching (normalisatie)

- **Titels:** taallabels/landcodes vooraan weg (`NL | `, `NL: `, `|NL| `, `[NL] `, `NL - `), afleveringsmarkering (`S01E02`) en alles erna weg, jaar (`(2019)`, ` 2019`) apart nemen, alles tussen haken weg, kwaliteits- en taalwoorden weg (`4K UHD FHD HD SD HEVC H265 X265 X264 1080p 720p 2160p MULTI DUAL SUBS NL SUBS DOLBY ATMOS HDR`), accenten en hoofdletters weg, alleen letters en cijfers. Match = gelijke genormaliseerde titel **en** jaar gelijk of ±1 (is aan één kant het jaar onbekend: de titel alleen, met voorkeur voor een treffer met jaar). TMDB-id gaat altijd voor als beide kanten hem hebben.
- **Films/series:** zelfde soort (`movie` ↔ film, `series` ↔ serie).
- **Afleveringen:** eerst de serie (TMDB-id, anders `ep.st` + jaar), dan in die serie seizoen `ep.s` + aflevering `ep.e`. Zonder `ep` (oude voortgang zonder meta): niet te koppelen → melding.
- **Zenders:** gelijke EPG-id (`ch.epg`, hoofdletterongevoelig, niet leeg), anders gelijke genormaliseerde naam: voorvoegsels (`NL |`, `NL:`, `|NL|`, `[NL]`, `NL -`) weg, kwaliteitswoorden (`HD FHD UHD SD 4K 8K HEVC H264 H265 50FPS 60FPS HDR RAW BACKUP`) weg, een losse landcode achteraan weg, accenten, hoofdletters, spaties en leestekens weg ("NL: NPO 1 FHD" → "npo1").

### Remap toepassen

- **Gevonden** → regel `remap[lowercase(oud)] = {to: nieuw, at: nu}` en meta voor de nieuwe sleutel.
- Elke app past bij het laden/syncen **alle** regels toe op **alle profielen** en **alle collecties**: oude sleutel → nieuwe in `myList`, `favorites`, `recentChannels`, `watched`, `history` (`playlistID` en `itemID`), `progress` (sleutel en `playlistID`; positie, `fraction`, `updatedAt` blijven) en collectie-items (`id` en `sid`). De nieuwe sleutel krijgt **dezelfde `at`** (volgorde blijft), de oude komt in `removed.<veld>` met de tijd van de remap. Bekeken: het nieuwe item-id (en bij een serie `ep:<nieuwe serie-id>|s-e`) wordt toegevoegd; dat is genoeg.
- Idempotent (nogmaals toepassen verandert niets), ketens volgen (a→b→c, maximaal 10 stappen), **nooit een lus**: een regel die terug zou leiden naar een eerdere sleutel wordt niet aangemaakt en bij het toepassen genegeerd. Bestaat de nieuwe sleutel al in de lijst, dan blijft die (met de nieuwste `at`) en verdwijnt alleen de oude.

### Collecties

- Collectie-items `{type, id}` krijgen een optioneel veld **`sid`** (server-id): `{type, id, sid}`. Nieuwe items krijgen altijd `sid`.
- Een item **zonder** `sid` hoort bij `collection.sourceID` als die gezet is, anders bij de server waarop het item gevonden wordt (actieve eerst, dan de overige). Een app mag `sid` dan invullen zodra het gevonden is (collectie `updatedAt` = nu).
- Een remap herschrijft `id` **en** `sid` (collectie `updatedAt` = nu). Gelijke items vergelijken op `type` + `id` + `sid` (hoofdletterongevoelig; ontbreekt `sid` aan één kant, dan alleen `type` + `id`).
- Handmatige collecties tonen items van alle servers. Slimme collecties (zoekwoorden) zoeken in de actieve server, of in `sourceID` als die gezet is.
  - **Build 129 (Apple):** slimme collecties zonder `sourceID` zoeken in **alle** servers van het account (actieve eerst, dan de overige in de volgorde van de sources; met `sourceID` alleen in die server, ook als die niet actief is), met het filter van het profiel per server (kinderslot, leeftijdsgrens, categorieën). Dezelfde titel/zender op twee servers is één item (zelfde match als hierboven); openen en afspelen via de eigen server. Opslag en formaat veranderen niet.

### Migratie (eerste start van build 128, niets verliezen)

- Voor elk item in Mijn lijst, Verder kijken, favorieten, recente zenders, geschiedenis en collecties van **alle** profielen: meta aanvullen uit de catalogus van zijn eigen server (zodra die geladen is, ook voor niet-actieve servers, rustig op de achtergrond). Voortgang en geschiedenis hebben al een titel en artwork: die eerst gebruiken (geschiedenis van een aflevering: seizoen/aflevering uit de ondertitel "S1:E2").
- Items van al verwijderde servers zonder meta blijven bewaard: de app probeert ze te herkennen via de titel uit voortgang/geschiedenis; lukt dat niet, dan een tegel "Onbekende titel" en pas bij aanklikken de melding. Niets raden op basis van het item-id, niets verwijderen.
- Een vlag per apparaat (lokaal) dat de migratie gedaan is; de migratie mag veilig vaker lopen.

### Categorieën per profiel

**Hoe het tot build 127 was opgeslagen (Apple):** categorieën aan/uit stonden **per server voor het hele account** in het platformblok van de bron (`get_sources` → bron → `apple.customization.hidden`, lijst met `"group:<categorienaam>"`, naast verborgen zender-/titel-id's zonder voorvoegsel). Hernoemen (`renamed`), samenvoegen (`merged`) en volgorde (`groupOrder`, `channelOrder`) staan daar ook. Android/Tizen/web hebben hun eigen opslag in hun eigen blok; elk platform migreert zijn eigen oude keuzes.

**Nieuw (build 128):**
- Het categorieënscherm (Live TV / Films / Series, de landen/talen-knoppen, aan/uit) is **per profiel** en toont de categorieën van **alle** servers van het account. Dezelfde naam op twee servers is één regel; aan/uit geldt dan voor beide servers. Waar nodig staat eronder van welke server(s) de categorie komt.
- Opslag in `profile.<id>` als set **`hiddenCategories`** = `[{id: "<server-id>|<categorienaam>", at}]` met verwijderingen in `removed.hiddenCategories` (precies zoals `myList`: per item wint de nieuwste `at`). Categorienaam = de naam zoals de server hem levert (vóór hernoemen/samenvoegen), exact. Server-id hoofdletterongevoelig. Staat erin = categorie **uit** voor dat profiel.
- Rijen, filters, zoeken, de Live TV-lijst en de items van andere servers gebruiken de keuzes van het profiel, per server.
- **Migratie** (eenmalig per apparaat, vlag lokaal): voor elke server elke `"group:<naam>"` uit het oude platformblok → `"<server-id>|<naam>"` in `hiddenCategories` van **elk** profiel, met een **oude** `at` (epoch), zodat een keuze die een ander apparaat inmiddels per profiel maakte voorgaat. Het oude blok blijft onaangeroerd staan (oudere apps lezen het); build 128 leest er voor categorieën niets meer uit. Verborgen losse zenders/titels, hernoemen, samenvoegen en volgorde blijven per server voor het hele account.
- **Server verwijderd (tombstone):** zijn categorieën verdwijnen meteen uit het scherm, de rijen en de filters, en alle `"<server-id>|…"`-sleutels gaan uit `hiddenCategories` van alle profielen (als verwijdering, dus gesynct). Komt dezelfde server-id terug, dan begint hij met de standaard (alles aan).
- Items die via een remap naar een andere server verhuisd zijn, vallen onder de categoriekeuzes van die nieuwe server.

## Build 140: categorieën per account, kinderprofielen en de ouderpoort

Versie 1.0.1, build 140. Dit is het gedeelde contract voor Apple, Android/Android TV, Samsung TV (Tizen) en web.

### Categorieën per account (vervangt "Categorieën per profiel" van build 128)

- Eén set verborgen categorieën voor het **hele account**. Die geldt voor alle profielen die **geen** kinderprofiel zijn. Elk niet-kinderprofiel ziet en zet in het categorieënscherm dezelfde set. Kinderprofielen zien het categorieënscherm niet; voor hen gelden de kinderregels hieronder.
- **Opslag:** een nieuwe state-section **`account`** (via `get_state`/`put_state`, versleuteld zoals de andere sections):

```json
{
  "hiddenCategories": [ { "id": "<server-id kleine letters>|<categorienaam exact>", "at": "ISO-8601" } ],
  "removed": { "hiddenCategories": { "<id>": "ISO-8601" } },
  "updatedAt": "ISO-8601"
}
```

  - De sleutel is de **server-id in kleine letters**, dan `|`, dan de categorienaam **exact** zoals de server hem levert (vóór hernoemen of samenvoegen). Lees hoofdletterongevoelig op de server-id, want een sleutel uit `profile.<id>.hiddenCategories` (build 128, iOS schreef hoofdletters) kan via de migratie binnenkomen. Vergelijk de categorienaam exact.
  - Staat een sleutel erin, dan staat de categorie **uit** voor alle niet-kinderprofielen.
  - **Samenvoegen** gaat zoals bij `myList`: per sleutel wint de nieuwste `at` tussen `hiddenCategories` en `removed.hiddenCategories`. Een verwijdering mag ook in de lijst staan als `{id, removed:true, at}`. Verwijderingen ouder dan 90 dagen mogen weg. Onbekende velden op het hoogste niveau blijven staan; een ander platform kan er later iets bij zetten.
  - **Uploaden** gaat zoals andere sections: ongeveer 3 seconden na een wijziging, en bij het lezen als lokaal iets nieuwer is of ontbreekt. Is de section op de server leeg en is er lokaal iets, dan uploaden.
- **Migratie** (eenmalig per apparaat, met een lokale vlag; mag veilig vaker lopen): neem de unie van `hiddenCategories` uit `profile.<id>` van **alle niet-kinderprofielen** en zet die in `account.hiddenCategories`, met `at` = epoch (`1970-01-01T00:00:00Z`). Een keuze die een ander apparaat al in `account` maakte (of een verwijdering daarvan) wint dan altijd. Normaliseer de server-id naar kleine letters. De per-profiel-data niet wissen of wijzigen, want oudere apps lezen die nog. Build 140 en nieuwer lezen voor categorieën alleen nog `account`.
- **Server verwijderd** (tombstone in de sources): zijn categorieën verdwijnen uit het scherm, de rijen en de filters, en alle `"<server-id>|…"`-sleutels gaan als verwijdering (met `at` = nu) uit `account.hiddenCategories`.
- Rijen, filters, zoeken, Live TV en de items van andere servers gebruiken de account-set, per server. Verborgen losse zenders/titels, hernoemen, samenvoegen en volgorde blijven zoals ze waren (per server, voor het hele account).

### Kinderprofielen: alleen kinderinhoud

Een kinderprofiel (`kids: true`) ziet **alleen** inhoud uit kindercategorieën. Dat geldt overal: Home-rijen, uitgelicht, Films, Series, Live TV en de gids, Zoeken, Andere bronnen, Categorieën, Mijn lijst, Verder kijken, collecties, favoriete/recente zenders, Voor jou en Nieuw op Bingr. Items die niet mogen, worden **verborgen**, niet verwijderd. Ze blijven in de opgeslagen lijsten staan.

**Kindercategorie.** Neem de categorienaam zoals de server hem levert (vóór hernoemen/samenvoegen) en bepaal:
1. **Normaliseren:** kleine letters, accenten weg, en een landprefix vooraan weg, ook herhaald: `NL | `, `NL: `, `NL - `, `NL – `, `|NL| `, `[NL] `, `(NL) ` (2–3 letters). Bijvoorbeeld "NL | Kinderfilms" → "kinderfilms" en "|EN| Kids" → "kids".
2. **Nooit kinderen:** bevat de genormaliseerde naam ergens `adult`, `xxx`, `18+`, `+18`, `porn`, `erotic` of `erotiek` (ook "for adults"), dan is het nooit een kindercategorie, ook niet als er een kinderwoord in staat.
3. **Kinderwoorden.** Een woord begint aan het begin of na een teken dat geen letter of cijfer is.
   - **Woordbegin** (het woord mag doorlopen, bv. "kinderfilms", "familiefilms", "cartoons", "disney+"): `kinder`, `kids`, `children`, `familie`, `family`, `jeugd`, `cartoon` (ook "cartoon network"), `animatie`, `animation`, `disney`, `pixar`, `nickelodeon`, `peuter`, `kleuter`, `ketnet`, `zappelin`, `jetix`, `boomerang`.
   - **Heel woord** (er mag geen letter of cijfer achter staan): `kid`, `child`, `baby`, `junior`, `nick jr`, `z@pp`.
   - **Niet:** `anime` (ook niet via "anim"); "kidnap" telt niet (want `kid` moet een heel woord zijn).
4. Een kindercategorie = punt 2 niet, punt 3 wel.

**Leeftijd erbovenop.** Ook binnen een kindercategorie blijft de leeftijdsgrens van het profiel gelden (`ageLimit`, bij een kinderprofiel zonder grens 12). Een bekende classificatie boven de grens maakt het item onzichtbaar. Een titel zonder bekende classificatie is toegestaan, omdat hij uit een kindercategorie komt. Zenders volgen alleen de categorie; de zendernaam telt niet mee.

**Lijsten** (Mijn lijst, Verder kijken, collecties, favorieten, geschiedenis): een item toon je alleen als het in de (gefilterde) bibliotheek van zijn eigen server gevonden wordt. Voor items van een andere server of een gevonden server (remap) gelden de categorieën van die server.

Voor een kinderprofiel gelden de account-brede verborgen categorieën niet; het kinderfilter bepaalt alles. Wat een kinderprofiel ooit in `profile.<id>.hiddenCategories` had, wordt genegeerd.

### Ouderpoort: rekensom om een kinderprofiel te verlaten

Een rekensom (zoals bij NLziet) komt **vóór** elke actie waarmee je een actief kinderprofiel verlaat:
- profiel wisselen (avatar/profielmenu, "Wie kijkt er?");
- Instellingen en Mijn Bingr openen (account, apparaten, abonnement);
- uitloggen.

Kies je bij het starten van de app in "Wie kijkt er?" een profiel en was het laatst actieve profiel op dit apparaat een kinderprofiel, dan komt de rekensom ook. Dat geldt niet bij het kiezen van een ander kinderprofiel.

- **Som:** willekeurig. In de helft van de gevallen een vermenigvuldiging `a × b` met a ∈ 6…12 en b ∈ 3…9. Anders een optelling `a + b` met a, b ∈ 11…49. Toon de som als "7 × 8 = ?" of "23 + 46 = ?".
- **Invoer:** alleen cijfers (maximaal 3), met wis/terug. Op tv met de cijfertoetsen of de afstandsbediening (zelfde soort cijferpaneel als de pincode). Controleer bij **OK**, of vanzelf zodra er evenveel cijfers staan als het antwoord heeft.
- **Fout:** schud of rode tekst, invoer leeg, opnieuw proberen. Na **3 foute pogingen** komt er een nieuwe som en beginnen de pogingen opnieuw. Annuleren of fout betekent: je blijft in het kinderprofiel en de actie gaat niet door.
- **Goed:** de actie gaat meteen door. Er is geen ontgrendeling voor later: elke volgende actie vraagt weer een som zolang het kinderprofiel actief is.
- **Teksten** (Engels = sleutel): "Ask a grown-up" (NL "Vraag een volwassene") · "Solve this sum to leave the kids profile." (NL "Los deze som op om het kinderprofiel te verlaten.") · "That's not right. Try again." (NL "Dat klopt niet. Probeer het nog eens.") · "New sum" (NL "Nieuwe som") · "OK" · "Cancel" (NL "Annuleren").
- Dit is alleen lokaal; er gaat niets naar de server.

### Overig (lokaal, geen opslagwijziging)

- **Voor jou** is per actief profiel. Het is gebaseerd op Verder kijken, de geschiedenis en wat bekeken is van dat profiel: de genres van de laatst/meest bekeken titels en (met TMDB) "recommendations"/"similar". Alleen titels die op een server van het account staan, zonder titels die al bekeken of uitgekeken zijn, met het kinder- en leeftijdsfilter. Zonder geschiedenis heet de rij "Popular" (NL "Populair").
- **Nieuw op Bingr** toont de titels die het laatst aan de bibliotheek (alle servers) zijn toegevoegd, nieuwste eerst. Volgorde: de toevoegdatum van de provider (Xtream `added`, Plex/Jellyfin `addedAt`/`DateCreated`), anders het moment waarop de app de titel voor het eerst zag (lokaal per apparaat bewaard).
- **Uitgelicht (hero)** is een vaste selectie van maximaal 8 titels: om en om uit Voor jou en Nieuw op Bingr, dubbele weg. De selectie wisselt vanzelf om de 8 seconden. Waar de selectie start, schuift elke dag één plek op (dagnummer modulo het aantal). Er is geen willekeur per opening.

## Build 144 (Apple): geen sleutelhanger en geen iCloud meer

- De Apple-apps bewaren niets meer in de (iCloud-)sleutelhanger of in iCloud KV. Wachtwoorden en tokens van servers,
  M3U/EPG-adressen, pincodes, Trakt en OpenSubtitles staan lokaal in één bestand in de sandbox van de app (Application
  Support, op Apple TV Caches als dat niet kan; bestandsbescherming tot de eerste ontgrendeling). Synchroniseren gaat
  alleen via de account (`get_sources`/`put_sources` met `secrets`, `profile.<id>.pin`, `settings`/`connections`), zoals
  hierboven; zonder account blijft alles op het apparaat.
- **Eenmalige overzetting** (eerste start van build 144, op de achtergrond na het eerste beeld): wat er nog in de
  sleutelhanger of de oude iCloud KV-spiegel staat, gaat naar dat bestand en daarna uit de sleutelhanger; wat alleen
  in iCloud KV stond (lijsten van een ander apparaat zonder account) gaat naar de lokale opslag. De sync wacht hooguit
  10 s op de overzetting. Lukt het lezen van de sleutelhanger niet (bijv. op Apple TV), dan vergeet de app zijn lokale
  sync-stand, zodat de account de bron is (zoals bij een nieuw apparaat) en lege lokale waarden nooit als
  "verwijderd" naar de server gaan.
- **Contract:** ongewijzigd. `pin` blijft de pincode zelf (Android, Samsung TV en web lezen hem zo); een hash in de sync
  vraagt een nieuwe sleutel (bijv. `pinHash`) in alle apps tegelijk. Die komt in build 146: zie "Build 146" → "Pincode als hash".


## Build 146: alles versleuteld, pincode als hash en support in de app

Server: live sinds build 146 (functies `device-auth`, `support`, `push`, schema). De apps (Apple, Android/Android TV,
Samsung TV, webspeler/Windows, bingr.online) bouwen hiertegen in hun eigen build. **Alles is terugwaarts compatibel:**
apps van build 145 en ouder blijven werken zoals nu; zie per onderdeel wat ze zien.

Versleuteld betekent overal: AES-256-GCM in de Edge Functions met `BINGR_SOURCES_KEY` (function-secret, nooit in de repo of
de database), dezelfde sleutel als bij servers en state sinds build 43. De database ziet alleen base64 of een veld
`enc1:<base64(nonce‖ciphertext‖tag)>` (`supabase/functions/_shared/sealed.ts`). Apps versleutelen niets zelf; ze praten
altijd via de functies, met `apikey` en `Authorization: Bearer <access_token>`.

### Wat versleuteld is en wat bewust leesbaar blijft

| Gegevens | Waar | Build 146 |
|---|---|---|
| Profielen (naam, avatar, kids, ageLimit, isMain, order, accentColor, photo, tombstones) | `account_data.sealed` | **versleuteld**; `account_data.profiles` is alleen nog een leesbare kopie voor oude apps zolang die er zijn (zie "Overgang") |
| Pincodes | state `profile.<id>` (al versleuteld) | **hash** (`pinHash`), `pin` nooit meer leesbaar op de server zodra er een hash is |
| Servers, wachtwoorden, tokens, instellingen, lijsten, voortgang, herinneringen | `account_sources`, `account_state` | al versleuteld (build 43/44) |
| Titels, serietitels, profiel- en apparaatnamen van lopende streams, kijkgeschiedenis (8 dagen) en statistieken (400 dagen) | `account_streams`, `account_watch_log`, `account_watch_stats` | **versleuteld** per veld; een statistieksleutel die van een titel kwam (`t:<titel>`) is nu `h:<HMAC>` per account |
| Supportberichten (klant, support, notities) en diagnose-bijlagen | `support_messages.body`, `.diagnostics` | **versleuteld**; statuswijzigingen (`event`) zijn geen inhoud en blijven leesbaar |
| Inbox-logboek van support@ (afzender, onderwerp, detail; 30 dagen) | `support_inbox_log` | **versleuteld** |
| Payload van pushherinneringen en supportmeldingen (programma, zender, profielnaam, onderwerp) | `push_messages.payload.sealed` | **versleuteld** (`start_ms` en het ticketnummer blijven leesbaar voor de planning) |
| Profielfoto's | Storage-bucket `avatars` | **beschermd, niet versleuteld** (zie "Profielfoto's") |
| E-mailadres, voor- en achternaam, taal | `auth.users` | leesbaar: Supabase Auth heeft ze nodig om in te loggen en te mailen; het beheer zoekt erop |
| Onderwerp, naam en e-mailadres van een ticket | `support_tickets` | leesbaar: het beheer zoekt erop (`ilike`), de inbox-import koppelt mails op adres en nummer, de mails hebben ze nodig |
| Apparaatnamen, platform, app- en systeemversie | `account_devices` | leesbaar: het beheer toont de apparaten van een account, support.bingr.online/mijn kiest erop, de streamfuncties lezen ze in SQL |
| Push-tokens | `push_devices` | leesbaar: de wachtrij koppelt in SQL op token (uniek per kanaal); een token is zonder onze APNs/FCM/VAPID-sleutels niets waard |
| Abonnement, aankopen (zonder betaalgegevens), blokkades (reden), statusabonnees (adres), mailinglijsten | diverse | leesbaar: het beheer en de mailfuncties rekenen en zoeken ermee; geen inhoud van de gebruiker |
| Kijkgegevens als getal (minuten, aantal, dag, soort, content-id's van afleveringen) | `account_watch_stats` | leesbaar: de server telt en groepeert ermee in SQL (geen titels) |

De bestaande rijen zijn bij de deploy van build 146 versleuteld (workflow *Backend*, stap "bestaande gegevens
versleutelen", device-auth `maint_seal`; draait bij elke deploy opnieuw en is dan meteen klaar).

### 1. Profielen versleuteld

**Nu (build 145 en ouder):** alle apps en bingr.online lezen en schrijven `account_data.profiles` rechtstreeks via
PostgREST (RLS): Apple (`AccountService.swift`), Android (`ProfileSync.kt`), Samsung TV (`tizen/js/account.js`), webspeler
(`web/js/account.js`), bingr.online (`account/index.html`, `assets/js/console.js`, `assets/js/userbtn.js`) en
support.bingr.online (`assets/js/userbtn.js`, kopie van bingr.online).

**Vanaf build 146: alleen nog via device-auth.**

| Actie | Body | Antwoord |
|---|---|---|
| `get_profiles` | `{}` | `{profiles:[…], updatedAt}` (ook tombstones; `updatedAt` = laatste opslag, `null` voor een nieuw account) |
| `put_profiles` | `{profiles:[…]}` (de **hele** lijst met tombstones, zoals nu) | `{ok:true, profiles:[samengevoegde lijst], updatedAt}` |

Fouten: 400 `bad_profiles` (geen lijst), 413 `too_large` (> 512 KB), 429 `rate_limited` (> 60 `put_profiles` per minuut
per account), 503 `try_again` (vier keer achter elkaar een gelijktijdige schrijfactie: later opnieuw), 401/503 zoals bij
alle acties. Het profielformaat verandert niet (zie "Profielen (`account_data.profiles`): alle velden" bij build 60).
Pincodes horen niet in de lijst: `pin`, `pinHash` en `pinCode` worden door de server weggehaald.

**Samenvoegen op de server** (zodat een apparaat met een verouderde lijst nooit iets wist):
- per `id` (hoofdletterongevoelig; de schrijfwijze van de winnende versie blijft) wint de versie met de nieuwste tijd
  (`updatedAt`, bij een tombstone ook `deletedAt`); bij gelijke tijd de binnenkomende;
- een tombstone wint nooit van een levend hoofdprofiel (`isMain: true`);
- velden die alleen in de verliezende (levende) versie staan blijven bewaard (behalve `deleted`/`deletedAt`): een app die
  een veld nog niet kent, wist het dus niet. **Een veld wissen = het op `null` zetten** (zoals `photo: null`);
- een profiel dat alleen op de server staat blijft staan; verwijderen gaat altijd via een tombstone;
- tombstones ouder dan 90 dagen gaan weg; de lijst komt terug gesorteerd op `order`, dan `id`.

**Wat de app doet** (de regels van build 38/41/54 voor migreren, importeren en samenvoegen blijven hetzelfde, alleen de
transportlaag wisselt):
1. Overal waar nu `GET /rest/v1/account_data?select=profiles,updated_at` staat: `get_profiles`. Waar nu `POST
   /rest/v1/account_data` (of supabase-js `update`) staat: `put_profiles`. Pas de lijst uit het antwoord van
   `put_profiles` direct toe (dat is wat de server nu heeft).
2. Zelfde momenten als nu: na login, bij het starten, bij terugkeer naar de voorgrond en bij elke heartbeat lezen; na een
   eigen wijziging (met de bestaande vertraging) de hele lijst uploaden.
3. Nooit meer rechtstreeks `account_data` lezen of schrijven. Krijgt `get_profiles` 400 `unknown_action` (functie te oud,
   kan alleen bij een terugrol): stil terugvallen op de oude REST-route.

**Overgang voor oude apps** (`app_settings.profiles_legacy`, jsonb-tekst; zet het beheer of Léon met SQL):

| Stand | Leesbare kopie in `account_data.profiles` | Oude app (≤ 145) |
|---|---|---|
| `"mirror"` (standaard, nu) | altijd, gelijk aan de versleutelde lijst | werkt precies zoals nu. Schrijft hij rechtstreeks, dan neemt de server dat bij de volgende `get_profiles`/`put_profiles` mee (samenvoegen) en versleutelt het |
| `"auto"` | alleen voor accounts met een apparaat met build < 146 (of zonder versie) in `account_devices`, of waar een oude app/pagina in de laatste 30 dagen rechtstreeks schreef; anders leeg (`[]`) | meldt een oude app zich aan (`register_device`/`heartbeat`) bij een account met een lege kopie, dan zet de server de kopie meteen terug |
| `"off"` | nergens; alles leeg | leest een lege lijst (`[]`) en probeert zijn lokale profielen te uploaden; dat weigert de database (403, `hint` `bingr_profiles_moved`). De app werkt met zijn lokale profielen, maar synchroniseert ze niet meer |

- Kolomrechten: met de sessie van een gebruiker zijn alleen `user_id`, `profiles` en `updated_at` te lezen en te
  schrijven; de versleutelde lijst (`sealed`) en de beheervelden niet. Een trigger zet bij elke rechtstreekse schrijfactie
  `legacy_at` en `profile_count` (beheer).
- **Wanneer omzetten:** naar `"auto"` zodra bingr.online (`account/`, `console.js`, `userbtn.js`) en support.bingr.online
  (`userbtn.js`, opnieuw kopiëren) `get_profiles`/`put_profiles` gebruiken; naar `"off"` als het beheer (of
  `profiles_status` in de workflow) geen apparaten met build < 146 meer laat zien. Daarna staat er nergens meer leesbare
  profieldata in de database. SQL: `update public.app_settings set value = '"auto"' where key = 'profiles_legacy';`
  (`'"off"'`, terug: `'"mirror"'`). De volgende deploy (of `maint_seal` met `what:"profiles"`) maakt de kopieën leeg; in
  `"off"` hasht hij ook de laatste leesbare pincodes (`what:"pins"`).
- De stand van de overgang (alleen aantallen) geeft `bingr_profiles_status()` (workflow *Backend*, stap "bestaande gegevens
  versleutelen").

**Profielfoto's (build 40).** Ze staan in de privé-bucket `avatars` op `<user_id>/<profiel-id>.jpg`; alleen de eigenaar
kan ze lezen, schrijven en verwijderen (RLS op `storage.objects`), niemand anders. Build 146 maakt dat strenger: alleen
precies `<eigen user_id>/<profiel-id>.jpg` (één map diep) en ook bij wijzigen een `with check`, zodat een bestand niet via
"verplaatsen" in de map van een ander account kan belanden (dat kon voorheen). De foto's zelf worden **niet** door Bingr
versleuteld: alle apps halen ze rechtstreeks bij Storage op (tot 1 MB per profiel, bij elke heartbeat gecontroleerd); door
de Edge Function zou elke foto als base64 door de functie moeten, voor elk apparaat. Storage versleutelt de bestanden at
rest. De apps hoeven hiervoor niets te veranderen.

### 2. Pincode als hash

In state-section `profile.<id>` komt naast `pin` en `pinUpdatedAt` het veld **`pinHash`**:

```json
{"alg":"pbkdf2-sha256","iter":100000,"salt":"<base64, 16 bytes>","hash":"<base64, 32 bytes>"}
```

- **Afleiding:** PBKDF2-HMAC-SHA256, wachtwoord = de pincode als ASCII-cijfers precies zoals ingetypt (4 t/m 8 cijfers;
  voorloopnullen tellen mee, `"0123"` ≠ `"123"`), salt = 16 willekeurige bytes (CSPRNG), **100.000** iteraties, 32 bytes
  uitvoer. base64 = standaard (RFC 4648 §4, met `+`, `/` en `=`). Volgorde van de sleutels maakt niet uit.
- **Nieuwe salt** bij elke nieuwe pincode (en per profiel). Lezen: gebruik `iter` en `salt` uit het object (een latere
  build mag het aantal verhogen; accepteer 10.000 t/m 2.000.000); schrijven: altijd 100.000. Onbekend `alg` = geen geldige
  hash.
- **Controleren:** afleiden met de ingetypte pincode en vergelijken in vaste tijd. Doe het buiten de UI-thread; op de
  Samsung TV kan het zonder WebCrypto ~1–3 s duren (toon de cijfers dan als "controleren…").
- **Platforms:** Swift `CCKeyDerivationPBKDF(kCCPBKDF2, …, kCCPRFHmacAlgSHA256, 100000, …, 32)` (CommonCrypto; of
  CryptoKit-vrij met dezelfde parameters); Kotlin `SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")` met
  `PBEKeySpec(pin.toCharArray(), salt, 100000, 256)` (cijfers zijn ASCII, dus gelijk aan UTF-8); JavaScript
  `crypto.subtle.deriveBits({name:"PBKDF2", hash:"SHA-256", salt, iterations:100000}, key, 256)`; Tizen-webview of een
  browser zonder `crypto.subtle` (geen veilige context): de pure-JavaScript-functie `pbkdf2Js` uit
  `supabase/functions/_shared/pin.ts` (ES5 na `const`/`let` → `var`), die dezelfde uitkomst geeft.
- **Referentie en test:** `supabase/functions/_shared/pin.ts` (`makePinHash`, `verifyPin`, `pbkdf2Js`,
  `normalizePinSection`) en `pin_test.ts` (`deno test supabase/functions/_shared/pin_test.ts`).

**Testvectoren** (iter 100.000, dkLen 32; nagerekend met WebCrypto, pure JS en Python `hashlib.pbkdf2_hmac`):

| pincode | salt (base64) | salt (hex) | hash (base64) |
|---|---|---|---|
| `1234` | `AAECAwQFBgcICQoLDA0ODw==` | `000102030405060708090a0b0c0d0e0f` | `hp5sg1DFvrCsw5n7qsO2DSIEM4lrJqZHc00NjxWG4fo=` |
| `0000` | `QmluZ3ItcGluLXRlc3QtMQ==` | ASCII `Bingr-pin-test-1` | `+fGTeA7fJpt28Rrq3DjQxUFemZFqDW4eAb85/ZRYHg8=` |
| `98765432` | `//79/Pv6+fj39vX08/Lx8A==` | `fffefdfcfbfaf9f8f7f6f5f4f3f2f1f0` | `ZPbmm6a1FOjvmJWC0XNDHIDHyxK4739iaGZkx4Oid7c=` |

Extra (alleen om de lus te testen): `1234` met de eerste salt en 1 iteratie = `i/F57D1qcIBBiv5AzlKB8LqqXqCNwubIJuZH8P6K1uI=`,
met 2 iteraties = `oNCs4eO5peWpZXM8MGUdRebd/Uv8TI0RC7CQ7Ngh0N4=`. `1235` of `01234` tegen de eerste vector = fout.

**Regels voor apps vanaf build 146:**
- `pin`, `pinHash` en `pinUpdatedAt` zijn samen één geheel: het geheel met de nieuwste `pinUpdatedAt` wint (zoals nu `pin`).
- **Pincode instellen of wijzigen:** nieuwe `pinHash` (nieuwe salt), `pin: null`, `pinUpdatedAt` = nu, uploaden.
- **Pincode verwijderen:** `pinHash: null`, `pin: null`, `pinUpdatedAt` = nu.
- **Lezen:** is `pinHash` er (geldig object), dan geldt alleen de hash; `pin` negeren. Ontbreekt `pinHash` (sleutel er
  niet, of `null` zonder nieuwere tijd) en is `pin` een tekst: dat is een pincode van een oude app. **Hash die meteen**
  (ook zonder dat iemand hem intypt), zet `pinHash`, `pin: null` en **laat `pinUpdatedAt` ongewijzigd**, en upload.
- Lokaal bewaren: alleen de hash (in de beveiligde lokale opslag zoals nu de pincode), nooit de pincode zelf.

**Wat de server doet** (`put_state` op `profile.<id>`, `normalizePinSection`): naast een geldige `pinHash` maakt hij `pin`
altijd `null`; een ongeldige `pinHash` = 400 `{error:"bad_pin_hash"}`. Heeft de server al een hash en komt er een upload
zonder de sleutel `pinHash` (een oude app), dan blijft de opgeslagen hash staan en wordt `pin` `null`; is de `pin` van die
upload nieuwer (`pinUpdatedAt`), dan hasht de server hem zelf, en `pin: null` met een nieuwere tijd betekent: verwijderd.
`get_state` geeft naast een geldige hash nooit een `pin`. Zolang er voor een profiel nog geen hash is (alleen oude apps),
verandert er niets. In de stand `profiles_legacy = "off"` hasht het onderhoud ook de laatste leesbare pincodes.

**Wat oude apps (≤ 145) dan zien:** `pin: null`.
- Na de **migratie** (hash met dezelfde `pinUpdatedAt`) houden oude apparaten die de pincode al hadden hun lokale
  pincode: Apple en Android nemen een pincode van de server alleen over als `pinUpdatedAt` strikt nieuwer is. Het profiel
  blijft daar dus beveiligd.
- **Wijzigt** iemand de pincode in een nieuwe app (nieuwere `pinUpdatedAt`), of installeert iemand een oude app opnieuw,
  dan neemt de oude app `pin: null` over: **het profiel heeft op dat oude apparaat geen pincode** tot de app is bijgewerkt.
  Stelt een oude app daarna zelf een pincode in, dan hasht de server die (hij staat nooit leesbaar op de server) en geldt
  hij in de nieuwe apps; de oude app zelf kent hem lokaal.
- Advies in de nieuwe apps (optioneel): bij een profiel met pincode in Instellingen → Kinderslot de regel "Werk Bingr ook
  bij op je andere apparaten, anders werkt de pincode daar niet." / "Also update Bingr on your other devices, otherwise the
  PIN won't work there."

### 3. Support vanuit de app

Een tab (of scherm) **Support** in alle apps: tickets bekijken in drie groepen (**Open**, **In behandeling**, **Gesloten**),
een ticket openen met het gesprek, reageren, een nieuw ticket maken en een **startdiagnose** of **app-diagnose**
meesturen. In een actief kinderprofiel komt eerst de ouderpoort (rekensom, build 140), zoals bij Mijn Bingr.

`POST {URL}/functions/v1/support`, headers `apikey`, `Content-Type: application/json` en **altijd** `Authorization: Bearer
<access_token>`. Eigenaar van een ticket is alleen het account met `user_id` (security H1): tickets die in de app of
ingelogd op support.bingr.online zijn gemaakt, of met de geheime link gekoppeld. Een ticket van een ander account (of dat
niet bestaat) geeft altijd 404 `not_found`. CORS: support.bingr.online, bingr.online (webspeler, ook in de Windows-app),
`file://`/`null` (Samsung TV) en localhost; native apps sturen geen Origin.

| Actie | Body | Antwoord |
|---|---|---|
| `app_list` | `{status?: "all" \| "open" \| "in_progress" \| "closed"}` | `{items:[ticket…], counts:{open, in_progress, closed, unread}}` (max. 200, laatst bijgewerkt eerst; `counts` altijd over alle eigen tickets) |
| `app_get` | `{number, mark_read?: true}` | `{ticket, messages:[{author, body, created_at, diagnostics?:{kind, createdAt}}]}`; zet het ticket op gelezen tenzij `mark_read: false` |
| `app_mark_read` | `{number}` | `{ok:true}` |
| `app_reply` | `{number, message, diagnostics?}` | `{ok:true, status, group, diagnostics:"accepted"\|"stripped"\|null}`; gesloten ticket: 409 `closed` |
| `app_create` | `{subject, message, category, diagnostics?, device_id?, platform?, app_version?, lang?}` | `{ok:true, number, status, group, email_sent, diagnostics}` |
| `app_close` | `{number}` | `{ok:true, status:"closed", group:"closed"}` |

- **ticket** = `{number, subject, status, group, category, platform, app_version, device_name, device_type, device_model,
  os_version, created_at, last_reply_at, closed_at, can_reply}` en in `app_list` ook `unread_count` en `unread`.
- **status** (zoals op de site): `new` (Nieuw), `open` (In behandeling), `pending` (Wacht op jouw reactie), `resolved`
  (Opgelost), `closed` (Gesloten). **group** voor de tabs: `open` = new; `in_progress` = open en pending; `closed` =
  resolved en closed. Toon bij `pending` het label "Wacht op jouw reactie". Reageren op een opgelost ticket zet het weer op
  In behandeling; gesloten = alleen lezen (`can_reply: false`), met een knop naar een nieuw ticket.
- **author**: `customer` (jij), `support` (Bingr Support) en `event` (statuswijziging, `body` = de nieuwe status). Interne
  notities komen nooit mee. `body` is platte tekst (max. 5000 tekens); links mogen aanklikbaar.
- **Ongelezen** = berichten van support na het laatst openen (`app_get`/`app_mark_read`). De tab krijgt een badge met
  `counts.unread`. Vernieuwen: bij het openen van de tab, bij terugkeer naar de voorgrond en bij elke heartbeat (elke
  5 minuten) `app_list`; zo zien ook apparaten zonder push (Apple TV, Android TV, Samsung TV) een nieuw antwoord.
- **category**: `account`, `afspelen`, `apps`, `website`, `overig` (labels zoals op support.bingr.online: "Account en
  inloggen", "Afspelen en streams", "Apps en installeren", "Website en webspeler", "Overig"). **subject** 3–120 tekens,
  **message** 10–5000 (reactie 1–5000), max. 6 links. **lang** `nl`/`en` (taal van de mails). **device_id** = het eigen
  device_id (naam, platform en systeemversie komen dan uit `account_devices`). **platform** en **app_version** mogen weg:
  de server neemt ze uit de bijlage (`app.platform`, `app.version` + `app.build`).
- **Nieuw ticket zonder captcha** (geen proof-of-work, geen lokveld): naam en e-mailadres komen van het account (voor- en
  achternaam, anders "Bingr-app"). Limieten: **5 per uur en 15 per dag per account**, 10 per uur per IP; reageren 4 per
  minuut en 20 per uur per ticket; alle `app_*` samen 120 per minuut per account. Daarboven 429 `rate_limited`. Zonder
  account blijft support.bingr.online/nieuw met de bestaande captcha (`create` + `pow`); de apps gebruiken die route niet
  meer (iOS deed dat tot nu toe).
- **Fouten:** 401 `not_signed_in` (sessie vernieuwen en één keer opnieuw) of `user_banned` (melding zoals bij "Geblokkeerd
  account"), 404 `not_found`, 409 `closed`, 400 met `{error, field}` zoals het formulier (`subject_missing`,
  `subject_too_long`, `message_too_short`, `message_too_long`, `message_missing`, `too_many_links`, `bad_category`,
  `bad_status`, `bad_diagnostics`), 413 `diagnostics_too_large` / `too_large` (aanvraag > 64 KB), 429 `rate_limited`.
- **Mails** blijven zoals nu: bevestiging aan de klant (met de tekst alleen bij een aantoonbaar bevestigd adres), een
  melding aan support@, en bij een antwoord uit het beheer of per mail een mail aan de klant.

#### Diagnose-bijlage (`diagnostics`, schema 1)

Optioneel bij `app_create` en `app_reply`. Twee soorten: **`start`** (startdiagnose: hoe het opstarten verliep, ook na een
crash) en **`app`** (app-diagnose op verzoek van de gebruiker). De app toont vóór het versturen wat er meegaat ("Diagnose
meesturen" aan/uit, standaard aan, met "Bekijken").

| Veld | Type | Inhoud |
|---|---|---|
| `schema` | getal | `1` |
| `kind` | tekst, **verplicht** | `start` \| `app` |
| `createdAt` | ISO-8601 | wanneer gemaakt |
| `app.platform` | tekst, **verplicht** | `ios`, `ipados`, `tvos`, `macos`, `android`, `androidtv` (ook Google TV/Fire TV), `tizen`, `web`, `windows` |
| `app.version`, `app.build` | tekst (≤ 20), getal | `"1.0.1"`, `146` |
| `app.engine` | tekst (≤ 30) | speler: `apple`, `vlc`, `exo`, `avplay`, `hls.js`, … |
| `device.type` | tekst | `phone`, `tablet`, `tv`, `desktop`, `browser` |
| `device.model` | tekst (≤ 80) | model, géén eigen naam: `"Apple TV 4K (3rd generation)"`, `"iPhone 16 Pro"`, `Build.MODEL` (`"SM-S921B"`, `"AFTKA"`), Samsung-modelcode (`"QE55Q80C"`), browser: weglaten |
| `device.manufacturer` | tekst (≤ 40) | `Apple`, `Build.MANUFACTURER`, `Samsung` |
| `device.os`, `device.osVersion` | tekst (≤ 20 / ≤ 30) | `tvOS` + `26.1`, `Android` + `15`, `Tizen` + `9.0`, `Windows` + `11`, browser: systeem van de browser |
| `device.language` | BCP 47 | `nl-NL` |
| `device.browser`, `device.screen` | tekst | `"Chrome 141"` (alleen web/Windows), `"3840x2160"` |
| `milestones` | lijst, max. 40 | `{name, ms, ok?}`: `name` = `^[a-z][a-z0-9_.-]{0,39}$` (bv. `splash`, `session`, `profiles`, `sources`, `servers_loaded`, `epg`, `first_frame`), `ms` = milliseconden sinds de start (0–600000) |
| `memory` | object | `usedMB`, `totalMB`, `appMB` (getallen), `lowMemory` (boolean) |
| `crash` | object | laatste crash: `at`, `type` (≤ 80, bv. `EXC_BAD_ACCESS`, `java.lang.IllegalStateException`), `reason` (≤ 300), `stack` (max. 50 regels van ≤ 200 tekens, gesymboliseerd: `"0 Bingr PlayerView.play() + 120"`), `build` |
| `state` | object | `signedIn`, `profiles`, `servers` (aantallen), `serverKinds` (soorten, zoals `kind` van een bron: `"Xtream Codes"`), `lastSync` (ISO), `lastSyncOk`, `plan` (`free`/`lifetime`), `pushEnabled`, `channels`, `movies`, `series` (aantallen), `uptimeS` |
| `state.network` | object | `online`, `type` (`wifi`, `ethernet`, `cellular`, `none`, `other`, `unknown`), `backend` en `provider` (`ok`, `slow`, `fail`, `skipped`, `unknown`) met `backendMs`/`providerMs`, `vpn` |
| `state.storage` | object | `usedMB`, `freeMB`, `cacheMB`, `dbMB` |

Voorbeeld (precies dit komt ongewijzigd door, zie `diagnostics_test.ts`):

```json
{"schema":1,"kind":"app","createdAt":"2026-10-24T10:15:00.000Z",
 "app":{"platform":"tvos","version":"1.0.1","build":146,"engine":"vlc"},
 "device":{"type":"tv","model":"Apple TV 4K (3rd generation)","manufacturer":"Apple","os":"tvOS","osVersion":"26.1","language":"nl-NL","screen":"3840x2160"},
 "milestones":[{"name":"splash","ms":420},{"name":"profiles","ms":1310},{"name":"servers_loaded","ms":5200,"ok":true}],
 "memory":{"usedMB":812,"totalMB":3072,"appMB":410,"lowMemory":false},
 "crash":{"at":"2026-10-23T21:02:11.000Z","type":"EXC_BAD_ACCESS","reason":"KERN_INVALID_ADDRESS","stack":["0 Bingr PlayerView.play() + 120","1 Bingr LiveTV.zap(to:) + 44"],"build":145},
 "state":{"signedIn":true,"profiles":3,"servers":2,"serverKinds":["Xtream Codes","M3U / M3U8"],"lastSync":"2026-10-24T10:14:02.000Z","lastSyncOk":true,
  "plan":"lifetime","pushEnabled":false,"channels":12450,"movies":30210,"series":4120,"uptimeS":5400,
  "network":{"online":true,"type":"ethernet","backend":"ok","backendMs":180,"provider":"slow","providerMs":2900,"vpn":false},
  "storage":{"usedMB":950,"freeMB":18000,"cacheMB":640,"dbMB":120}}}
```

- **Nooit meesturen:** e-mailadressen, namen (ook niet de apparaatnaam "iPhone van …"), gebruikersnamen, wachtwoorden,
  tokens, URL's of servernamen (ook niet van de IPTV-provider), IP- of MAC-adressen, paden met een gebruikersmap, titels of
  zenders. De **server** houdt alleen de velden hierboven over (met vaste typen en lengtes) en gooit elke tekst weg die op
  een URL, e-mailadres, IP-/MAC-adres, gebruikersmap of `username=`/`password=`/`token=` lijkt; het antwoord zegt dan
  `diagnostics:"stripped"`. Ongeldig `kind` of `app.platform`: 400 `bad_diagnostics` (`field`); ruw groter dan 32 KB: 413;
  na opschonen max. 12 KB (de stack en mijlpalen worden dan ingekort). De bijlage wordt versleuteld bewaard.
- **Startdiagnose:** de app houdt bij het opstarten de mijlpalen bij en bewaart bij een crash de gesymboliseerde stack
  (Apple: `MXCrashDiagnostic`/eigen handler; Android: `Thread.setDefaultUncaughtExceptionHandler`; web/Tizen:
  `window.onerror`/`unhandledrejection`). Na een crash biedt de app bij de volgende start in de Support-tab "Startdiagnose
  meesturen" aan (bij een nieuw ticket of een reactie).
- **App-diagnose:** op verzoek ("Diagnose maken"): de `state`-velden, een korte netwerkcheck (backend: device-auth `ping`;
  provider: een `HEAD`/`GET` op de eigen server zonder iets te loggen of mee te sturen), opslag en geheugen.

#### Pushmelding bij een antwoord (`support_reply`)

Reageert support op een ticket met een account (in het beheer, of per mail via support@), dan krijgt de eigenaar naast de
mail een pushmelding op al zijn apparaten met systeem-push (`push_devices`: iPhone, iPad, Mac, Android, webspeler) waar
hij met dat account is ingelogd. Eén melding per antwoord. Formaat zoals bij de andere pushmeldingen (docs/PUSH.md):

- `title`: NL "Nieuw antwoord op je supportvraag", EN "New reply to your support request" (nl voor apparaten in het
  Nederlands, anders en). `body`: `#<nummer> · <onderwerp>` (onderwerp max. 100 tekens). Nooit de tekst van het antwoord.
- `data`: `{kind:"support_reply", ticket:"<nummer>", deeplink:"bingr://support/ticket?n=<nummer>", url, msg_id}` (APNs ook
  plat naast `aps`, `thread-id` `support_reply`; FCM data-only, eigen kanaal "Support"; Web Push in `data`). `url` =
  `https://support.bingr.online/ticket/?n=<nummer>` (opent het ticket als je daar ingelogd bent) of voor de webspeler
  `https://bingr.online/web/#/support/ticket?n=<nummer>`.
- **Tikken:** open de Support-tab met dat ticket (`app_get`). Is de app niet ingelogd: na het inloggen de Support-tab met
  de ticketlijst. Geeft `app_get` 404 (ander account op dit apparaat, of het ticket bestaat niet meer): de ticketlijst.
  Kinderprofiel actief: eerst de ouderpoort. Deeplink `bingr://support` (zonder ticket) opent de lijst.
- **Zonder push** (Apple TV, Android TV, Samsung TV, of push uit): de badge op de Support-tab via `counts.unread` van
  `app_list` (zie hierboven). Geen eigen banner of venster.

### 4. Kijkgegevens (alleen server)

`stream_start`, `stream_ping`, `stream_stop`, `list_streams`, `watch_log` en `watch_stats` werken en antwoorden precies
zoals voorheen; de apps hoeven niets te veranderen. In de database staan titel, serietitel, profielnaam en apparaatnaam nu
versleuteld; device-auth rekent de statistiek-uitkomst (soort, sleutel, weergavenaam) zelf uit (`device-auth/watch.ts`,
gelijk aan `bingr_stats_item`) en geeft een titelsleutel als `h:<HMAC>` door. Het beheer ziet alleen aantallen, zoals
voorheen.

### 5. Checklist per platform (build 146)

**Apple (iOS, iPadOS, tvOS, macOS)**
- [ ] Profielen: `fetchProfiles`/`uploadProfiles` (`AccountService.swift`, `ProfileSync.swift`) naar device-auth
  `get_profiles`/`put_profiles`; lijst uit het `put_profiles`-antwoord toepassen; nooit meer `/rest/v1/account_data`.
- [ ] Pincode: `pinHash` (PBKDF2, CommonCrypto) schrijven en controleren; `pin` alleen lezen zonder hash, dan meteen hashen
  met dezelfde `pinUpdatedAt` en uploaden; lokaal alleen de hash; testvectoren in een unittest.
- [ ] Support-tab (iPhone/iPad/Mac in Mijn Bingr of als tab; Apple TV als scherm in Instellingen): lijst met Open / In
  behandeling / Gesloten, ticket met gesprek, reageren, nieuw ticket, diagnose meesturen; `app_*` gebruiken (de oude
  `create`-met-captcha in `AccountService.swift` weg).
- [ ] Diagnose: mijlpalen bij het opstarten, crash-stack (MetricKit of eigen handler), app-diagnose; `device.model` uit
  `hw.machine` naar een leesbare naam ("Apple TV 4K (3rd generation)").
- [ ] Push `support_reply` (iOS/iPadOS/macOS): `ticket`/`deeplink` lezen, `bingr://support/ticket?n=` en `bingr://support`
  afhandelen (niet ingelogd → na login de lijst; 404 → de lijst; kinderprofiel → ouderpoort). tvOS: badge via `app_list`.
- [ ] Badge op de Support-tab met `counts.unread` (bij openen, voorgrond, heartbeat).

**Android en Android TV (Google TV, Fire TV)**
- [ ] Profielen: `ProfileSync.kt` (`call("/rest/v1/account_data…")`) naar `get_profiles`/`put_profiles`.
- [ ] Pincode: `pinHash` met `PBKDF2WithHmacSHA256`; zelfde lees-/migratieregels; testvectoren in een unittest.
- [ ] Support-scherm (telefoon/tablet en tv-navigatie met de afstandsbediening), `app_*`, diagnose (`Build.MODEL`,
  `Build.MANUFACTURER`, `UncaughtExceptionHandler`).
- [ ] FCM `support_reply`: notificatiekanaal "Support"/"Support", tik → deeplink; Android TV: badge via `app_list`.

**Samsung TV (Tizen, `bingr-android/tizen`)**
- [ ] Profielen: `tizen/js/account.js` (`rest('GET'|'POST', '/rest/v1/account_data')`) naar `get_profiles`/`put_profiles`;
  `tizen/test/fake_backend.py` meenemen.
- [ ] Pincode: `crypto.subtle` als beschikbaar, anders `pbkdf2Js` (kopie uit `_shared/pin.ts`, ES5); controleren met
  "controleren…" in beeld.
- [ ] Support-scherm met de afstandsbediening (lijst, ticket, reageren met het tv-toetsenbord, nieuw ticket, diagnose:
  `device.type:"tv"`, model via `tizen.systeminfo` `BUILD.model`); geen push: badge via `app_list`.

**Webspeler (`bingr-website/web`, ook in de Windows-app)**
- [ ] Profielen: `web/js/account.js` en het profielbeheer in `web/js/sync.js` naar `get_profiles`/`put_profiles`.
- [ ] Pincode: WebCrypto PBKDF2 (`pinHash`), `pbkdf2Js` als terugval; zelfde regels.
- [ ] Support-tab `#/support` en `#/support/ticket?n=<nummer>` (doel van `url` in de Web Push), `app_*`, diagnose
  (`device.type:"browser"`; in de Windows-app `app.platform:"windows"`, `device.type:"desktop"`).
- [ ] Service worker: `support_reply` openen op `data.url`.

**bingr.online (`bingr-website`) en support.bingr.online (`bingr-support`)**
- [ ] `account/index.html`, `assets/js/console.js` en `assets/js/userbtn.js` naar `get_profiles`/`put_profiles` (geen
  supabase-js `from("account_data")` meer); daarna `userbtn.js` opnieuw kopiëren naar bingr-support.
- [ ] Daarna `profiles_legacy` op `"auto"`; als er geen apparaten < 146 meer zijn op `"off"`.
- [ ] support.bingr.online zelf: geen wijziging nodig (`mine`/`get`/`reply` werken zoals nu; berichten worden door de
  functie ontsleuteld; ook tickets uit de app staan in Mijn tickets).

**Server (deze build, klaar):** `get_profiles`/`put_profiles`, versleutelde profielen en overgang, pincoderegels in
`put_state`, versleutelde kijkgegevens, supportberichten, inbox-logboek en pushpayloads, `app_*` in support, diagnose-
bijlage, push `support_reply`, aangescherpte regels voor profielfoto's, onderhoud `maint_seal`, unittests en een
end-to-end-test in de workflow *Backend*.


## Build 147: diagnose-schema 2, eerlijke statuspagina en LG webOS

Server: live in build 147 (functies `support`, `device-auth`, `status`, schema). **Terugwaarts compatibel:** schema 1
blijft geldig en wordt opgeslagen en getoond zoals in build 146; apps die schema 2 sturen terwijl een oudere server
draait, krijgen `diagnostics:"stripped"` (de nieuwe velden vallen dan weg).

### 1. Diagnose-bijlage, schema 2

Alles van schema 1 (zie "Build 146" → "Diagnose-bijlage") blijft, met `schema: 2` en daarbovenop:

| Veld | Type | Inhoud |
|---|---|---|
| `schema` | getal | `2` (een hoger getal wordt als 2 gelezen; zonder of `1` = schema 1, dan vallen de velden hieronder weg) |
| `start.summary` | `good` \| `slow` \| `hung` | **goed / traag / vastgelopen**. Traag = app-tijd boven 5 s of een hang boven 2 s; vastgelopen = een hang boven 10 s of een crash (de app rekent dit uit) |
| `start.appMs` | getal (0–3 600 000) | app-tijd van deze start in ms, **zonder** wachten op de gebruiker |
| `start.userWaitMs` | getal (0–86 400 000) | wachten op de gebruiker: profielkeuze getoond → profiel gekozen, en pincodescherm → pincode goed |
| `start.maxHangMs` | getal, optioneel | langste hang van de hoofdthread in deze start |
| `start.previous.problem` | `none` \| `hang` \| `crash` \| `not_finished` | probleem bij de **vorige** start (`not_finished` = de app kwam niet tot `ready` en is gestopt) |
| `start.previous.milestone` | naam (als `milestones`) | laatste mijlpaal vóór het probleem, bv. `ready` |
| `start.previous.seconds` | getal (0–86 400, 1 decimaal) | duur van de hang (of tijd tot de crash) in seconden |
| `start.previous.foreground` | boolean | stond de app op de voorgrond? (een "hang" op de achtergrond is geen hang; stuur dan `none`) |
| `start.previous.task` | tekst (≤ 60) | actieve taak of fase, bv. `"catalogus sorteren"`, `"sync toepassen"`, `"pin migreren"` |
| `start.previous.stack` | lijst, max. 30 regels van ≤ 200 | momentopname van de stack van de hoofdthread (waar het platform dat toelaat), gesymboliseerd |
| `start.previous.at`, `.build` | ISO-8601, getal | optioneel: wanneer en in welke build |
| `fetch` | lijst, max. 30 | `{server, kind, status, count?, error?}` per server en soort |
| `fetch[].server` | `s1` … `s99` | server **geanonimiseerd** op volgorde in de app; nooit een naam of adres |
| `fetch[].kind` | `live` \| `movie` \| `series` | zenders, films, series |
| `fetch[].status` | `ok` \| `empty` \| `failed` \| `hidden` | geleverd / provider leverde niets / ophalen mislukt / alles verborgen (verborgen categorieën of kinderfilter) |
| `fetch[].count` | getal | aantal (bij `ok` geleverd, bij `hidden` het aantal dat verborgen is) |
| `fetch[].error` | tekst (≤ 60) | korte foutcode zonder URL: `timeout`, `HTTP 503`, `parse`, `auth`, `ENOTFOUND` |
| `network.type` | `wifi` \| `cellular` \| `ethernet` \| `unknown` (ook `none`, `other`) | verbinding, vroeg bij de start gevolgd; browser: `navigator.connection`, anders `unknown`. Optioneel ook `online`, `backend`/`backendMs`, `provider`/`providerMs`, `vpn` zoals `state.network` |
| `storage` | object | `totalMB` = `cacheMB` + `catalogMB` + `downloadsMB` (samen het totaal van Bingr), plus `freeMB` (vrij op het apparaat, waar dat kan) |

`network` en `storage` staan in schema 2 **bovenaan**; `state.network` en `state.storage` (schema 1) blijven
toegestaan, maar het beheer toont bij schema 2 de nieuwe. De mijlpaal `keychain`/"sleutelhanger" vervalt (Apple). Een
mijlpaal mag nu tot 3 600 000 ms (wachten op de gebruiker telt mee in de tijd sinds de start).

Voorbeeld (komt ongewijzigd door, zie `EXAMPLE2` in `diagnostics_test.ts`):

```json
{"schema":2,"kind":"start","createdAt":"2026-10-24T10:15:00.000Z",
 "app":{"platform":"ios","version":"1.0.1","build":147,"engine":"vlc"},
 "device":{"type":"phone","model":"iPhone 17 Pro Max","manufacturer":"Apple","os":"iOS","osVersion":"27.2","language":"nl-NL","screen":"1320x2868"},
 "start":{"summary":"hung","appMs":7400,"userWaitMs":7000,"maxHangMs":1200,
  "previous":{"problem":"hang","milestone":"ready","seconds":80.1,"foreground":true,"task":"catalogus sorteren",
   "at":"2026-10-24T09:58:00.000Z","build":146,"stack":["0 Bingr CatalogStore.sort(_:) + 312","1 Bingr HomeViewModel.rebuildRows() + 88"]}},
 "milestones":[{"name":"launch","ms":0},{"name":"session","ms":200},{"name":"first_frame","ms":300},{"name":"ready","ms":14400}],
 "fetch":[{"server":"s1","kind":"live","status":"ok","count":1056},{"server":"s1","kind":"movie","status":"ok","count":10259},
  {"server":"s1","kind":"series","status":"failed","count":0,"error":"timeout"},{"server":"s2","kind":"series","status":"empty","count":0},
  {"server":"s2","kind":"movie","status":"hidden","count":812}],
 "network":{"type":"wifi","online":true},
 "storage":{"totalMB":156,"cacheMB":24,"catalogMB":120,"downloadsMB":12,"freeMB":81234},
 "memory":{"usedMB":332,"appMB":332,"lowMemory":false},
 "state":{"signedIn":true,"profiles":2,"servers":2,"channels":1056,"movies":10259,"series":0}}
```

- **Opschonen (beide schema's):** stack-regels (`crash.stack`, `start.previous.stack`) en foutteksten (`crash.type`,
  `crash.reason`, `start.previous.task`, `fetch[].error`) worden niet meer helemaal weggegooid, maar de gevoelige stukken
  worden vervangen: URL → `[url]`, e-mailadres → `[e-mail]`, IP-adres (ook met poort) → `[ip]`, MAC-adres → `[mac]`,
  servernaam (`iptv.provider.tv`, `host.example.com:8080`) → `[host]`, `username=`/`password=`/`token=`… → `…=[x]`,
  een pad → `…/<bestandsnaam>` (`/Users/…/Player.swift:10` → `…/Player.swift:10`). Symbolen zoals
  `Bingr.PlayerView.play()` of `nl.lrvdlinden.bingr.MainActivity` blijven staan. Andere tekstvelden (model, taal, …) die
  op iets persoonlijks lijken, vallen zoals in build 146 helemaal weg. Elke aanpassing = `diagnostics:"stripped"`.
- **Grenzen:** ruwe bijlage max. **48 KB** (was 32 KB; groter = 413 `diagnostics_too_large`), de hele aanvraag max.
  **80 KB** (was 64 KB; groter = 413 `too_large`), na opschonen max. **20 KB** (was 12 KB). Is het dan te groot, dan
  worden eerst `crash.stack`, dan `start.previous.stack`, dan `milestones` en `fetch` ingekort.
- `app.platform` kent nu ook **`webos`** (LG TV).
- **Altijd meesturen:** elke diagnose uit een app (knop "Naar support sturen" of een ticket met "Diagnose meesturen") bevat
  `start` met de huidige en de vorige start.
- **Beheer:** de diagnose bij een ticket toont bovenaan in rood een probleem bij de vorige start (hang, crash of niet klaar,
  met fase, duur, voorgrond en taak), de samenvatting als gekleurd label, de `fetch`-status per soort en een knop
  **Kopiëren** (hele diagnose als leesbare tekst). Schema 1 wordt getoond zoals in build 146.

### 2. Statuspagina: GitHub-builds

De monitors van soort `gh_workflow` hebben als doel `repo|workflow|branch|job1,job2` en kijken alleen naar de uitkomst van
die echte build- en aanleverjob(s), niet naar test- of rooktest-jobs en niet naar de conclusie van de hele run.

| Monitor | Repo, workflow | Jobs die tellen | Openbaar |
|---|---|---|---|
| `apple` | iptv-ios-appletv, `build.yml` | `build` (niet `sdk27`) | ja |
| `windows` | bingr-windows, `build.yml` | `windows` | ja |
| `android-ci` | bingr-android, `build.yml` | `apk`, `tizen` (niet de workflow Rooktest) | nee (beheer); openbaar blijven de opslagmonitors `apk`/`wgt` |
| `webos` | bingr-webos, `build.yml` | `build` (bestaat die job niet: alle jobs behalve test/smoke/lint) | ja, zodra de workflow bestaat |

- Geannuleerde, overgeslagen en lopende runs tellen niet, en ook een run waarin de build-job zelf is overgeslagen niet:
  dan geldt de laatste afgeronde run. Matrix-jobs (`build (ios)`) tellen bij hun naam.
- **Eén mislukte run = verminderd** (geel). **Storing** (incident, "Grote storing") pas na **2 mislukte runs op rij**, of als
  een mislukte build **langer dan 2 uur** de laatste is. Dezelfde rode run telt niet opnieuw bij elke controle.
- Bestaat de workflow (nog) niet (404), dan telt de monitor niet mee en staat hij niet op de statuspagina (webOS tot de
  eerste run). Bij de GitHub-limiet: overslaan; de terugval op de badge geeft hoogstens "verminderd".
- Een storing die nog door de oude regels openstond, sluit vanzelf: dezelfde run geeft nu "verminderd", en na twee goede
  controles gaat het incident en de automatische melding dicht.

### 3. LG webOS (`webos`)

- **device-auth `register_device`:** `platform: "webos"` (ook `"LG TV"` / `"LG webOS"` worden herkend), `name` bv. `"LG TV"`
  of de eigen naam. Soort `webos` (koppelen via bingr.online/koppelen met `device: "LG TV"`), label "LG TV",
  platformgroep `webos` in het beheer, upgrade-link `webos` (standaard aan).
- **Support:** ticketplatform `webos` ("LG TV (webOS)"), diagnose `app.platform: "webos"`, `device.type: "tv"`,
  `device.manufacturer: "LG"`, `device.os: "webOS"`.
- **Builds:** het pakket (`.ipk`) gaat versleuteld naar de privé inbox met `tools/seal_build.sh` van bingr-beheer, platform
  `webos` (zie de README daar). Niet openbaar: alleen via het beheer (tab Downloads, kortgeldige link).
- **Changelog:** platform `webos` (vanaf build 147).

## Build 148: diagnose-schema 3 (codes, langste hang, bijwerken per server, geleverd en zichtbaar, app-taal)

Server: functie `support` accepteert schema 3 vanaf build 148. **Terugwaarts compatibel:** schema 1 en 2 blijven geldig en
worden opgeslagen en getoond zoals in build 146/147. Een app die schema 3 stuurt naar een oudere server krijgt
`diagnostics:"stripped"` (de nieuwe velden vallen weg, de rest komt door als schema 2).

### 1. Diagnose-bijlage, schema 3

Alles van schema 2 (zie "Build 147") blijft, met `schema: 3` en daarbovenop:

| Veld | Type | Inhoud |
|---|---|---|
| `schema` | getal | `3` (een hoger getal wordt als 3 gelezen; `2` = schema 2, zonder of `1` = schema 1) |
| `app.lang` | taalcode | de **app-taal** (de taal waarin de app de teksten toont, niet die van het systeem): `nl`, `en`, `de`, … (`^[a-z]{2,3}(-[A-Za-z0-9]{2,8})?$`, ≤ 12) |
| `milestones[].code` | code | mijlpaal als **code** (zie de vaste lijst hieronder), in plaats van `name`. `name` (de oude naam) mag nog meekomen; elke mijlpaal heeft `code` of `name` |
| `start.longestHang` | object, optioneel | langste hang van de hoofdthread in **deze** start: `{ms, task, milestone, foreground, stack}` |
| `start.longestHang.ms` | getal (0–3 600 000) | duur van de hang in ms |
| `start.longestHang.task` | code | actieve taak of fase tijdens de hang (code uit de lijst, bv. `apply`, `catalog_sort`) |
| `start.longestHang.milestone` | code | laatste mijlpaal vóór de hang (bv. `ready`) |
| `start.longestHang.foreground` | boolean | stond de app op de voorgrond? |
| `start.longestHang.stack` | lijst, max. 30 regels van ≤ 200 | momentopname van de stack van de hoofdthread, gesymboliseerd (opgeschoond zoals `start.previous.stack`) |
| `start.previous.task`, `start.previous.milestone` | code | in schema 3 ook als code (tekst van schema 2 blijft toegestaan en wordt opgeschoond) |
| `updates` | lijst, max. **5** | de laatste keren bijwerken van een server, nieuwste eerst |
| `updates[].server` | `s1` … `s99` | server geanonimiseerd, zoals bij `fetch` |
| `updates[].at` | ISO-8601 | begin van het bijwerken |
| `updates[].phases` | lijst, max. **5** | `{code, ms, memMB}` in volgorde: `code` = `fetch` (ophalen) \| `parse` (inlezen) \| `index` (indexeren) \| `apply` (toepassen) \| `save` (bewaren); `ms` = duur (0–3 600 000); `memMB` = geheugen van de app aan het eind van de fase (0–100 000) |
| `updates[].totalMs` | getal (0–3 600 000) | totale duur |
| `updates[].peakMB` | getal (0–100 000) | piekgeheugen tijdens het bijwerken |
| `updates[].result` | `ok` \| `failed` \| `cancelled` | uitkomst |
| `fetch[].delivered` | getal (0–10 000 000) | wat de provider leverde (vóór filters) |
| `fetch[].visible` | getal (0–10 000 000) | wat de gebruiker ziet |
| `playback.stalls` | lijst, max. **20** | haperingen tijdens het afspelen (code `playback_stall`): `{atMs, ms, engine?, format?}`; `atMs` = tijd na de start van de app (0–86 400 000), `ms` = duur van de hapering (0–3 600 000), `engine` (≤ 30) zoals `app.engine`, `format` (≤ 20) bv. `hls`, `ts`, `mp4`. Geen titel, zender of URL |
| `fetch[].hidden` | object | reden van het verschil, aantallen: `{categories, kids, duplicates, other}` (verborgen categorieën, kinderfilter, dubbel, overig) |

`fetch[].count` (schema 2) mag blijven; het beheer toont bij schema 3 `delivered` en `visible`, bv.
"Films: 36.593 geleverd · 10.286 zichtbaar (26.307 verborgen door categorieën)".

**Codes** (mijlpalen, taken en fasen): snake_case Engels, `^[a-z][a-z0-9_]{0,39}$`. Vaste lijst:

`started`, `storage`, `account`, `first_frame`, `intro_done`, `profile_picker`, `profile_picked`, `pin_screen`, `pin_ok`,
`profile`, `servers`, `home`, `catalog`, `ready`, `fetch`, `parse`, `index`, `apply`, `save`, `sync_apply`,
`catalog_filter`, `catalog_sort`, `catalog_meta`, `pin_migrate`, `rows_build`, `guide_parse`, `playback_stall`.

- Nieuwe codes alleen in deze stijl, en altijd melden (dan komt de vertaling erbij in het beheer). Een onbekende code in
  de juiste stijl komt door en wordt in het beheer als code getoond.
- De bijlage bevat **alleen codes en getallen**, geen teksten in de app-taal. De app vertaalt de codes zelf voor de tabs
  Diagnose en Support (NL, EN en de andere app-talen); het beheer vertaalt ze naar het Nederlands, ook de oude namen
  van schema 1/2 (`launch`, `session`, `splash`, `profiles`, `sources`, `servers_loaded`, `epg`, …).

Voorbeeld (komt ongewijzigd door, zie `EXAMPLE3` in `diagnostics_test.ts`):

```json
{"schema":3,"kind":"start","createdAt":"2026-10-24T14:04:00.000Z",
 "app":{"platform":"ios","version":"1.0.1","build":148,"engine":"vlc","lang":"nl"},
 "device":{"type":"phone","model":"iPhone 17 Pro Max","manufacturer":"Apple","os":"iOS","osVersion":"27.2","language":"nl-NL"},
 "start":{"summary":"slow","appMs":5300,"userWaitMs":11600,"maxHangMs":5500,
  "longestHang":{"ms":5500,"task":"apply","milestone":"ready","foreground":true,"stack":["0 Bingr CatalogStore.apply(_:) + 210","1 Bingr ServerSync.finish() + 64"]},
  "previous":{"problem":"hang","milestone":"ready","seconds":110,"foreground":true,"task":"apply","build":147}},
 "milestones":[{"code":"started","ms":0},{"code":"first_frame","ms":300},{"code":"profile_picked","ms":12100},{"code":"ready","ms":16900},{"code":"fetch","ms":20800},{"code":"save","ms":42300}],
 "updates":[{"server":"s1","at":"2026-10-24T14:04:20.000Z","phases":[{"code":"fetch","ms":3900,"memMB":210},{"code":"parse","ms":6200,"memMB":455},
   {"code":"index","ms":2100,"memMB":430},{"code":"apply","ms":5500,"memMB":440},{"code":"save","ms":3800,"memMB":320}],"totalMs":21500,"peakMB":455,"result":"ok"}],
 "fetch":[{"server":"s1","kind":"live","status":"ok","delivered":11784,"visible":1056,"hidden":{"categories":10728,"kids":0,"duplicates":0,"other":0}},
  {"server":"s1","kind":"movie","status":"ok","delivered":36593,"visible":10286,"hidden":{"categories":26307,"kids":0,"duplicates":0,"other":0}},
  {"server":"s1","kind":"series","status":"ok","delivered":8773,"visible":3570,"hidden":{"categories":5203,"kids":0,"duplicates":0,"other":0}}],
 "network":{"type":"wifi","online":true},
 "memory":{"appMB":455,"lowMemory":false},
 "state":{"signedIn":true,"profiles":2,"servers":1,"channels":1056,"movies":10286,"series":3570}}
```

- **Opschonen:** zoals schema 2. Codes die niet aan het patroon voldoen vallen weg; `updates` zonder geldige `server` of
  met meer dan 5 items/fasen worden ingekort; fasen met een onbekende code vallen weg. Elke aanpassing =
  `diagnostics:"stripped"`.
- **Grenzen:** gelijk aan schema 2 (ruw 48 KB, aanvraag 80 KB, na opschonen 20 KB). Inkorten bij te groot: `crash.stack`,
  `start.previous.stack`, `start.longestHang.stack`, `milestones`, `fetch`, daarna `updates`.
- **Beheer:** toont schema 3 met de codes in het Nederlands, de langste hang van deze start (duur, taak, mijlpaal,
  voorgrond, stack), de laatste 5 keer bijwerken per server met per fase ms en MB (balkje), per soort "geleverd ·
  zichtbaar (x verborgen door categorieën / kinderfilter / dubbel)", de app-taal en de haperingen tijdens het afspelen
  (aantal, langste, tijd na de start). **Kopiëren** neemt dit allemaal mee.

### 2. Profielkopie voor oude apps: `"auto"`

`app_settings.profiles_legacy` gaat bij de deploy van build 148 eenmalig van `"mirror"` naar `"auto"` (zie "Build 146" →
"Overgang voor oude apps"): bingr.online en support.bingr.online gebruiken `get_profiles`/`put_profiles`, en oude
apps/pagina's schreven de laatste 30 dagen niet meer rechtstreeks. Een leesbare kopie in `account_data.profiles` staat dan
alleen nog bij accounts met een apparaat ouder dan build 146; de stap "bestaande gegevens versleutelen" maakt de andere
kopieën leeg. Het merkteken `profiles_legacy_auto_148` voorkomt dat een latere deploy een handmatige terugzetting naar
`"mirror"` ongedaan maakt. Naar `"off"` pas als `profiles_status` geen accounts met oude apparaten meer telt.

## Build 154: gezien over alle servers en betrouwbare Trakt-sync (versie 1.0.3)

Geldt voor Apple, Android/Android TV en de webspeler (en dus ook Windows). De server verandert niet:
`put_state` bewaart `profile.<id>` al zoals hij is. De testgevallen staan in `docs/watched_keys_cases.json`;
elk platform draait ze in zijn eigen tests.

### Inhoudssleutels voor "gezien"
Naast de bestaande id-sleutels (`xv123`, `ep:<serieID>|s-e`, …) komen er **extra** sleutels in dezelfde set
`profile.<id>.watched` (`[{id, at}]` met `removed.watched`). Oudere apps bewaren onbekende id's gewoon en
blijven werken.

| Soort | Sleutels (alle bekende schrijven) |
|---|---|
| Film | `w:m:tmdb:<id>`, `w:m:imdb:<tt…>`, `w:m:t:<norm>\|<jaar>` |
| Serie (alle uitgezonden afleveringen gezien) | `w:s:<show>` |
| Aflevering | `w:e:<show>\|<seizoen>-<aflevering>` |

- `<show>` = `tmdb:<id>`, anders `imdb:<tt…>`, anders `t:<norm>|<jaar>`. Bij een aflevering wordt **één** show-vorm
  per bekende id geschreven (dus met tmdb én titel: twee sleutels).
- `<jaar>`: vier cijfers, of `0` als het onbekend is. Seizoen en aflevering zijn gehele getallen zonder voorloopnullen.
  Een aflevering zonder seizoen- of afleveringsnummer krijgt geen `w:e:`-sleutel.
- `<norm>` (titel-normalisatie, op alle platforms gelijk, los van de weergave-opschoning):
  1. Begin bij de **opgeschoonde weergavetitel** (zonder taal-, land- en pipe-aanduidingen, build 150/153),
     zonder een eigen hernoeming van de gebruiker; een jaartal tussen haakjes achteraan gaat eraf.
  2. Unicode NFKD, diakritische tekens weg, kleine letters.
  3. `&` wordt `and`, `+` wordt `plus`.
  4. Alles wat geen letter of cijfer is (elk schrift) gaat weg, ook spaties.
  - Precies: NFKD, daarna alle tekens met Unicode-categorie `Mn` weg (ook Japanse dakuten: `が` → `か`), daarna lowercase
    (Unicode, niet locale-gevoelig), daarna alleen tekens van categorie `L*` en `N*` houden.
  - Voorbeelden: `Amélie` → `amelie`, `Fast & Furious 7` → `fastandfurious7`, `Disney+` → `disneyplus`,
    `Blade Runner 2049` → `bladerunner2049`.
- **Lezen:** een item is gezien als zijn eigen id-sleutel **of één** van zijn inhoudssleutels in de set staat.
  - Bij de titelsleutel met een jaar zoek je ook jaar −1 en +1 op.
  - Een sleutel met jaar `0` matcht alleen op jaar `0`.
  - tmdb en imdb gaan altijd voor; de titel is de laatste terugval.
- **Uitvinken:** de oude id-sleutel en **alle** inhoudssleutels van het item komen in `removed.watched` met dezelfde tijd.
- **Nieuwste gebeurtenis wint, over alle sleutels van het item:** kijk naar alle kandidaatsleutels van het item (id-sleutel en
  inhoudssleutels, titel met jaar ±1). Het item is gezien als de nieuwste tijd daarvan een **toevoeging** is (in `watched`), en
  niet gezien als het een **verwijdering** is (in `removed.watched`). Zo wordt een kopie zonder tmdb-id (alleen titelsleutel) die
  je uitvinkt ook uitgevinkt op een server waar dezelfde film met een tmdb-sleutel staat.
- **Serie gezien:** zijn alle uitgezonden afleveringen gezien, dan schrijf je `w:s:<show>`.
  - Uitgezonden afleveringen: het aantal van Trakt (`aired_episodes`), anders het aantal afleveringen op de server.
  - Is er daarna een aflevering niet meer gezien, dan gaat `w:s:` naar `removed`.
  - Een seriekaart toont "gezien" als `w:s:` erin staat. Anders toont hij het label "N bekeken" zoals nu.
- **Migratie (eenmalig per profiel en apparaat):** bestaande id-sleutels die in de catalogus van een van je servers
  (of in `catalogmeta`) bij een item horen, krijgen hun inhoudssleutels erbij, met dezelfde `at`.
  Wat niet te vinden is, blijft zoals het is. Niets raden.
- **Grootte:** de section `profile.<id>` mag hooguit 1 MB zijn. Kom je erboven, dan vallen eerst de titelsleutels
  van films weg die ook een tmdb- of imdb-sleutel hebben, de oudste eerst.

### Trakt (alleen het hoofdprofiel, zoals nu)
- **Token:**
  - Verversen pas als het token minder dan 1 uur geldig is, of na een 401 (dan één keer verversen en het verzoek opnieuw doen).
  - Eén verversing tegelijk per apparaat (single-flight).
  - Mislukt het verversen, lees dan eerst `connections` opnieuw uit het account en neem een nieuwer token over.
  - Een mislukte verversing zet **nooit** `trakt: null` in het account. Alleen een bewuste uitlog doet dat.
- **Wachtrij:**
  - Gezien en niet-gezien gaan via een blijvende wachtrij op het apparaat (`/sync/history` en `/sync/history/remove`, met `watched_at`).
  - Opnieuw proberen bij de start, bij terugkeer naar de voorgrond, na een verversing en elke 15 minuten.
  - Met backoff, en met `Retry-After` bij een 429.
  - Lees het antwoord: wat Trakt bij `not_found` teruggeeft, komt in de diagnose en niet als "gelukt".
- **Gezien-grens:**
  - Markeert Bingr iets lokaal als gezien (85%, of meer dan 70% met minder dan 3 minuten over, of in de aftiteling), dan gaat het ook naar Trakt via de wachtrij.
  - Wordt de speler gesloten of gaat de app naar de achtergrond, dan gaat er een scrobble-stop met de huidige positie.
- **Ophalen:**
  - Bij de start, bij terugkeer naar de voorgrond, 3 seconden na een stop, en elke 15 minuten zolang de app open is en er niets afspeelt.
  - Altijd eerst `/sync/last_activities`.
- **Koppelen:**
  - Trakt-gezien wordt in het geheugen bewaard als dezelfde inhoudssleutels (tmdb, imdb en titel + jaar uit het Trakt-antwoord). Items zonder IMDb-id vallen niet meer weg.
  - Een item is "gezien op Trakt" als een van zijn inhoudssleutels erin staat.
  - Trakt-gezien wordt **niet** in het account geschreven.
- **Naar Trakt:**
  - Stuur `ids` met `tmdb` en/of `imdb`, wat bekend is.
  - Zoeken op titel alleen als er geen id is, en een treffer alleen gebruiken als de titel (norm) en het jaar (±1) kloppen.
- **TMDB-id uit de server:** lees bij Xtream `tmdb`/`tmdb_id` uit `get_vod_streams` en `get_series` (ook als tekst). Voor de sleutels gaat die vóór titel en jaar.

### Titelopschoning (weergave)
- Een voorvoegsel met `:` of `-` gaat alleen weg als het een taal- of landcode, een kwaliteitswoord of een bekend
  IPTV-woord is (de lijsten van build 150).
  - `NCIS: Hawaii`, `FBI: Most Wanted`, `CSI: Vegas` en `BBC - Planet Earth` blijven heel.
  - `NL: Bioscoop` wordt `Bioscoop`.
- Een los jaartal achteraan gaat alleen weg als het tussen haakjes of blokhaken staat, of achter een scheidingsteken
  (`-`, `|`), en tussen 1900 en volgend jaar ligt.
  - `Blade Runner 2049` en `Sub Zero` blijven heel.
  - `Dune (2021)` en `Dune - 2021` worden `Dune` met jaar 2021.

## Versies bij de downloadknoppen (alleen server en website)

Geen app-wijziging. Het beheer zet per platform welke versie live staat en welke bèta het nieuwst is; bingr.online toont dat
als rode badge bij de downloadknoppen.

- **Opslag:** `app_settings.release_channels` (jsonb), sleutels `apple` (iOS, iPadOS, tvOS, macOS) en `android` (ook
  Android TV, Google TV en Fire TV): `{live: {version, build, date?} | null, beta: {version, build, date?, label} | null}`,
  plus `updatedAt` (ISO). `version` = `1.0.3` (2 tot 4 getallen), `build` = geheel getal ≥ 1, `date` = `YYYY-MM-DD`,
  `label` = `"TestFlight"` of `"Beta"` (standaard Apple `TestFlight`, Android `Beta`). Een kanaal zonder geldige versie
  én build is `null`.
- **Schrijven:** alleen het beheer (functie `admin`, acties `releases_get` / `releases_set`, in admin_audit).
- **Lezen (openbaar):** functie `status`, `GET /functions/v1/status?action=releases` (60 s in de cache), zelfde vorm;
  alleen de velden hierboven gaan naar buiten (`status/releases.ts`). `app_settings` blijft dicht voor anon.

## Build 157: Gratis en Lifetime aangepast (versie 1.0.3)

Nieuwe verdeling. Dit vervangt de tabel onder "Abonnementen" waar die verschilt; de rest blijft gelden.

| | **Gratis** | **Lifetime** |
|---|---|---|
| Tegelijk kijken (`limits.streams`) | 1 | tot 3 |
| Ingelogde apparaten (`limits.devices`) | **2** (was 8) | 15 |
| Servers (`limits.servers`) | 1 | onbeperkt |
| Statistieken, Nu aan het kijken, Trakt, thema's | – | ✓ (zoals voorheen) |
| **Verder kijken** (`features.continue_watching`) | – | ✓ |
| **Kinderprofielen** (`features.kids_profiles`) | – | ✓ |
| **OpenSubtitles** (`features.opensubtitles`) | – | ✓ |
| Profielen, Mijn lijst, live tv met gids, films en series, sync via het account, alle apparaten | ✓ | ✓ |

- **Server:**
  - `plans.ts`: Gratis `devices: 2`.
  - `entitlements.features` krijgt `continue_watching`, `kids_profiles` en `opensubtitles` (Gratis `false`, Lifetime `true`).
  - `plans` in `entitlements` geeft Gratis `devices: 2`.
  - Eigen limieten uit het beheer (`max_devices`) blijven voorgaan.
- **Apparaten:** `register_device` weigert een nieuw apparaat boven de limiet (403 `device_limit`, zoals nu).
  - De app toont bij `device_limit` de lijst om een ander apparaat af te melden, zoals nu.
- **Server dwingt direct af (geldt meteen voor alle Gratis-accounts, ook met oude apps; gaat voor de rest van deze sectie):**
  - **Apparaten:** een Gratis-account zonder eigen `max_devices` met meer dan 2 apparaten houdt de 2 die het laatst actief waren (`last_seen_at`, dan `created_at`). De rest wordt verwijderd, met hun sessie en lopende stream; hun `heartbeat` geeft dan `{revoked:true}` en ze loggen uit. Functie `bingr_enforce_free_devices(limit, user?)` in `supabase/schema.sql`:
    - één keer voor alle accounts bij de deploy, en daarna bij elke deploy opnieuw (herhaalbaar; workflow *Backend*, stap "Build 157 - apparatenlimiet Gratis afdwingen", logt alleen aantallen);
    - per account bij elke `register_device` en `heartbeat` (is het apparaat van de heartbeat zelf weg: `{revoked:true}`).
    - Lifetime-accounts en eigen limieten uit het beheer worden nooit aangeraakt.
  - **OpenSubtitles:** `config` geeft `openSubtitlesAPIKey` alleen bij `features.opensubtitles`; bij Gratis een **lege string** (de apps wissen dan hun opgeslagen serversleutel). Kon de server het abonnement niet bepalen, dan ontbreekt het veld (de app houdt zijn laatst bekende waarde). Een sleutel die iemand zelf heeft ingevuld (Koppelingen instellen) of die in een app is ingebouwd, kan de server niet tegenhouden.
  - **Kinderprofielen:** `put_profiles` weigert bij Gratis een **nieuw** kinderprofiel met 403 `{error:"feature_locked", feature:"kids_profiles", plan:"free"}`: na het samenvoegen een levend profiel met `kids: true` dat op de server nog niet bestond, een tombstone was of geen kinderprofiel was. Bestaande kinderprofielen blijven ongewijzigd en altijd kinderprofiel; wijzigen of verwijderen ervan wordt niet geweigerd. (`kids` komt onversleuteld binnen; de server versleutelt pas bij het opslaan.) Apps van vóór build 146 die `account_data.profiles` rechtstreeks schrijven, controleert de server niet.
  - **Verder kijken:** niet op de server af te dwingen zonder het hervatten te breken (de voortgang moet blijven syncen); alleen in de apps.
- **Oudere apps** kennen de nieuwe `features`-sleutels niet en blijven Verder kijken tonen; apparaten, OpenSubtitles (sleutel van de server) en nieuwe kinderprofielen dwingt de server af.
- **In de apps (feature ontbreekt of is `false` = Gratis):**
  - **Verder kijken:**
    - De rij Verder kijken op Home en in Mijn Bingr toont een slotje met de vergelijking (en bij `upgrade.link` de knop Upgrade naar Lifetime).
    - De voortgang wordt **wel** bewaard en gesynct, zodat hij er na het upgraden meteen is.
    - "Hervatten vanaf …" in de speler en op de detailpagina blijft werken.
    - Mijn lijst blijft gratis.
  - **Kinderprofielen:**
    - Een nieuw kinderprofiel maken, of een profiel tot kinderprofiel maken, toont het slotje.
    - **Bestaande kinderprofielen blijven kinderprofielen en blijven gefilterd** (veiligheid: nooit ineens zonder beperkingen).
    - De instellingen van een bestaand kinderprofiel (leeftijd, toegestane categorieën) zijn bij Gratis alleen te lezen.
    - Een kinderprofiel verwijderen mag altijd, achter de ouderpoort.
  - **OpenSubtitles:**
    - Zoeken en downloaden via OpenSubtitles en de koppeling in Instellingen tonen het slotje.
    - Ondertitels uit de stream zelf blijven gratis.
    - Een bestaande koppeling blijft bewaard (`connections.opensubtitles`) maar wordt niet gebruikt tot het account Lifetime is.
- **Vergelijking in de apps en op de website:**
  - Gratis 1 scherm, **2 apparaten**, 1 server.
  - Nieuwe regels onder Lifetime: Verder kijken, Kinderprofielen, OpenSubtitles-ondertitels.
  - Onder beide: Profielen, Mijn lijst.
  - Ontbreekt `plans`, gebruik dan Gratis 1/2/1.
- **Apple-apps:** nooit een prijs, koopknop, link of QR-code, zoals altijd (`upgrade.link.apple`); sinds build 167 alleen StoreKit-IAP en de EU-link achter de flag (zie "Build 167: alleen Lifetime").

## Build 167: alleen Lifetime

Bingr gaat van Gratis + Lifetime naar **alleen Lifetime**. De overgang is **1 december 2026 00:00 (Europe/Amsterdam)**: `cutover_at` = `2026-12-01T00:00:00+01:00`. Tot dan krijgen gratis accounts een aankondiging en een persoonlijke kortingscode van 30 % (geldig t/m 30 november 2026 23:59). Lifetime-accounts (`source` legacy, admin of purchase) merken niets.

**Alles staat standaard uit** (`app_settings.lifetime_only.enabled = false`). Zolang dat zo is, werkt alles precies zoals vóór build 167. Daarom kunnen de apps en de server veilig met deze code uitkomen; Léon zet het aan in het beheer op dag D, als alles live staat.

### Instellingen (`app_settings`, alleen service role)

| Sleutel | Standaard | Betekenis |
|---|---|---|
| `lifetime_only` | `{"enabled": false, "announce_at": null, "cutover_at": "2026-12-01T00:00:00+01:00", "discount_pct": 30, "code_valid_until": "2026-12-01T00:00:00+01:00", "trial_days": 0}` | Lifetime-only. `announce_at` = vanaf wanneer de aankondiging zichtbaar is. `code_valid_until` = tot wanneer de codes werken (leeg = `cutover_at`). `trial_days` = proefperiode voor nieuwe accounts na `cutover_at` (0 = geen). Sinds build 168 ook `new_paid_from` en `new_paid_from_apple` (zie "Build 168: nieuwe accounts eerst kopen"). |
| `iap` | `{"apple": false}` | Koopknop (StoreKit) in de Apple-apps. Pas aanzetten als het product in App Store Connect klaar staat. |
| `upgrade_link.apple_eu` | `false` | EU External Purchase Link in de Apple-apps. Pas aanzetten als Apple de entitlement heeft toegekend. |

- Het beheer leest en schrijft ze met `bingr_admin_lifetime_settings(p_lifetime jsonb, p_iap jsonb, p_apple_eu boolean)` (alle drie null = alleen lezen). `p_lifetime` wordt samengevoegd met de huidige waarde. De functie controleert de waarden: `enabled` boolean, tijden null of ISO, `discount_pct` 1–90, `trial_days` 0–90, en aanzetten kan alleen met `cutover_at`. Bij een fout: exception `bad_lifetime_settings` (SQLSTATE 22023) en er verandert niets.
- `device-auth` houdt de instellingen 60 seconden in het geheugen. Bij een databasefout gelden de standaardwaarden (uit).

### `entitlements` (device-auth `entitlements`, `heartbeat` en `config`, de webspeler, en `billing` `claim` / `apple_verify`)

De bestaande velden veranderen niet. Er komen altijd drie velden bij, en een vierde als Lifetime-only aan staat:

```json
{
  "plan": "free", "limits": {}, "features": {}, "plans": {},
  "upgrade": { "url": "https://bingr.online/upgrade/", "link": true, "price": "€ 4,99", "price_en": "€4.99", "link_eu_apple": false },
  "access": "full",
  "iap": { "apple": false, "product_id": "nl.lrvdlinden.bingr.lifetime" },
  "lifetime_only": { "enabled": true, "announced": true, "cutover_at": "2026-12-01T00:00:00+01:00", "code": "BINGR-7K2Q-9FXM",
                     "code_valid_until": "2026-12-01T00:00:00+01:00", "discount_pct": 30, "trial_until": null }
}
```

- **`access`**: `"full"` (normaal) of `"activate"` (alleen het scherm Activeer Lifetime). `"activate"` geldt als Lifetime-only aan staat, `cutover_at` voorbij is, het account niet Lifetime is en er geen proefperiode loopt. Ontbreekt het veld (oudere server), dan is het `"full"`.
- **`lifetime_only`**: alleen aanwezig als `enabled` true is.
  - `announced` = nu ≥ `announce_at`.
  - `code` en `code_valid_until` alleen voor een gratis account met een ongebruikte, geldige code (promotion code klaar), en **nooit op een Apple-platform** (`ios`, `ipados`, `tvos`, `macos`): de server laat ze daar weg, want het is korting buiten Apple om. De andere apps en de web-app tonen hem wel.
  - `trial_until`: einde van de proefperiode (alleen voor accounts die op of na `cutover_at` zijn aangemaakt en alleen met `trial_days` > 0), anders null.
- **`iap.apple`**: uit `app_settings.iap.apple`. Pas dan tonen de Apple-apps de koopknop (StoreKit). `product_id` is altijd `nl.lrvdlinden.bingr.lifetime`.
- **`upgrade.link_eu_apple`**: uit `app_settings.upgrade_link.apple_eu` (standaard false). De Apple-apps tonen de EU-link alleen als dit true is, `ExternalPurchaseLink.canOpen` true is en de storefront in de EU ligt.
- De logica staat in `supabase/functions/_shared/lifetime.ts` (`withLifetime`, `accessFor`, `trialUntil`) en `lifetime_store.ts` (`buildEntitlements`), met unittests in `lifetime_test.ts`. Daar staat ook een test dat met `enabled` false alle bestaande velden precies gelijk blijven.

### Afdwingen bij `access` = `"activate"`

| Wat | Gedrag |
|---|---|
| `stream_start` | **403** `{error:"activation_required", plan:"free"}`. Ook oudere apps kunnen dan niet meer afspelen. Bij een databasefout mag het afspelen door (een storing blokkeert nooit een Lifetime-account; de streamlimiet blijft gelden). |
| Inloggen, `config`, `entitlements`, `heartbeat`, lezen en schrijven van sync, `delete_account`, export, support | Blijven werken. Alle gegevens blijven bewaard: servers, lijsten, profielen en instellingen. |
| `register_device` | Blijft werken, met de bestaande limieten. |

### Kortingscodes (tabel `lifetime_codes`)

- **Kolommen:** `user_id` (pk → auth.users, on delete cascade), `code` (uniek, `BINGR-XXXX-XXXX` met tekens uit `ABCDEFGHJKMNPQRSTUVWXYZ23456789`, dus zonder 0/O/1/I/L), `stripe_coupon_id`, `stripe_promotion_code_id` (uniek), `stripe_mode` (`test`/`live`), `created_at`, `expires_at`, `mailed_at`, `mail_error`, `reminded_at`, `remind_error`, `redeemed_at`, `purchase_id` (→ billing_purchases), en `mail_claimed_at` / `remind_claimed_at` voor een lopende verzendronde. Alleen service role; geen e-mailadressen.
- **Wie krijgt er een:** elk gratis account met een bevestigd e-mailadres, niet verwijderd en niet geblokkeerd (`bingr_lifetime_eligible`).
- **Aanmaken** gaat alleen server-side, via `billing` actie **`admin_codes_generate`** `{dry_run?, batch?}` (header `x-lifetime-secret`, zie "Beheer").
  - Eén Stripe-coupon met een vaste id `bingr_lifetime_<pct>_<jjjjmmdd>`: `percent_off` 30, `duration` once, `redeem_by` = `code_valid_until`.
  - Per account eerst een rij met de code (`bingr_lifetime_candidates`), daarna een promotion code (`code`, `max_redemptions` 1, `expires_at`, `metadata.user_id`), met een Idempotency-Key per account en code. Een rij zonder promotion code wordt in een volgende ronde opnieuw geprobeerd; bestaat de promotion code al in Stripe, dan neemt de functie hem over.
  - Antwoord: `dry_run` → `{ok, dry_run, candidates, pending_stripe, coupon, valid_until, discount_pct, mode}`; anders één batch → `{ok, created, stripe_created, stripe_errors, remaining, coupon}`. Herhaal tot `remaining` 0 is.
  - Fouten: 409 `settings_incomplete`, 409 `valid_until_past`, 409 `coupon_mismatch` (coupon met die id heeft andere waarden), 409 `stripe_mode_mismatch` (er bestaan al codes uit de andere Stripe-modus), 503 `billing_unavailable`, 502 `stripe_error`.
  - Gebruik een code alleen in dezelfde Stripe-modus waarin hij gemaakt is. Codes uit de testmodus werken dus niet meer na de overstap naar live.
- **`billing` `checkout`** neemt `code?` aan (vrij ingetypt, bv. `bingr abcd efgh`, wordt genormaliseerd):
  - de code moet bij dít account horen, ongebruikt en niet verlopen zijn, en uit dezelfde Stripe-modus komen. Anders **400** `{error:"code_invalid", reason}` met `reason` `not_found`, `other_account`, `redeemed`, `expired`, `not_ready` of `other_mode`;
  - zonder `code` gebruikt de functie automatisch de eigen geldige code van het account;
  - de sessie krijgt `discounts[0][promotion_code]` en `metadata.promotion_code`. Zelf een code intypen op de Stripe-pagina kan niet (`allow_promotion_codes` staat uit).
- **Gebruikt:** `stripe-webhook` (en het vangnet `billing status`) zet bij een betaalde sessie met een promotion code `redeemed_at` en `purchase_id`, alleen op de code van dat account met die promotion code (idempotent).
- **Beheer:** `bingr_admin_lifetime_stats()` geeft alleen totalen: `created`, `ready`, `pending_stripe`, `mailed`, `mail_error`, `reminded`, `remind_error`, `redeemed`, `expired`, `candidates`, `mail_pending`, `remind_pending` en `unclaimed` (gastaankopen zonder account). `bingr_admin_user` geeft `lifetime_code` (`bingr_lifetime_code_of`: `code`, `created_at`, `expires_at`, `mailed_at`, `mail_error`, `reminded_at`, `redeemed_at`, `status` = `redeemed|expired|mail_error|mailed|ready|pending_stripe`, of null).

### `billing` `config` (publiek)

Bestaande velden blijven. Erbij komen altijd `lifetime_only` en `iap`, ook zonder inloggen:

```json
{ "lifetime_only": { "enabled": true, "cutover_at": "2026-12-01T00:00:00+01:00", "after_cutover": false, "trial_days": 0,
                     "announce_at": "2026-11-07T00:00:00+01:00", "announced": true },
  "iap": { "apple": false, "product_id": "nl.lrvdlinden.bingr.lifetime" } }
```

- Met `enabled` false: `{enabled: false, cutover_at: null, after_cutover: false, trial_days: 0, announce_at: null, announced: false}`.
- Ingelogd (`Authorization: Bearer …`) en aan: in `lifetime_only` ook `code`, `code_valid_until`, `discount_pct` en `discounted_price_cents` (bv. 349). Zonder bruikbare code zijn `code`, `code_valid_until` en `discounted_price_cents` null.
- De apps gebruiken dit voor het welkomstscherm als er nog niemand is ingelogd (zie "Eerst betalen, dan het account"). Ze cachen het; zonder netwerk tonen ze het welkomstscherm zoals nu.

### Eerst betalen, dan het account (nieuwe gebruikers na `cutover_at`)

De app blijft gratis te downloaden. Na `cutover_at` is de volgorde **kopen → account maken** (zo wil Apple het ook: geen account verplicht vóór een aankoop).

**Web en Android (Stripe, zonder account):**
- `billing` `checkout` met `{lang, waiver: true, guest: true}` **zonder** `Authorization`:
  - Stripe vraagt het e-mailadres (`customer_creation` always);
  - de functie maakt een `claim_token` (32 willekeurige bytes, base64url). Het token staat in de sessie-metadata (zodat de webhook de claimmail kan sturen) en in de success-URL **`https://bingr.online/upgrade/klaar/?claim=<token>&session_id={CHECKOUT_SESSION_ID}`**. In de database staat alleen de SHA-256;
  - max. 30 per IP per 10 minuten.
- `billing` `status` zonder inloggen met `{session_id, claim_token}` → `{paid, status, payment_status, email}`. `email` komt van Stripe en alleen als het token bij die sessie hoort (anders 404 `not_found`). Is de sessie betaald, dan legt `status` de aankoop ook meteen vast (vangnet als de webhook nog niet binnen is).
- **Webhook bij betaald zonder account:** `billing_purchases` met `user_id` null, `claim_token_hash`, `claim_expires_at` (30 dagen) en `claim_email_hash` (SHA-256 van het getrimde kleine-letter-e-mailadres; het adres zelf staat alleen bij Stripe). Bestaat er al precies één bevestigd account met dat adres, dan wordt de aankoop meteen gekoppeld. Anders gaat er een mail "Maak je Bingr-account" (NL/EN, naar de taal van de sessie) met de claimlink `https://bingr.online/upgrade/klaar/?claim=<token>`, één keer (`claim_notified_at`). Een mailfout laat de webhook gewoon slagen.
- **Claimen:**
  - `billing` `claim` `{claim_token?, platform?}` (ingelogd) koppelt de aankoop aan dit account. Antwoord 200 `{claimed, result, plan, entitlements}` met `result` `claimed`, `already_yours`, `claimed_by_email` of `none`;
  - 400 `claim_invalid` (onbekend of terugbetaald) of `claim_expired` (na 30 dagen), 409 `owned_by_other_account` (al door een ander account geclaimd), 409 `already_lifetime` (dit account is al Lifetime; de aankoop blijft dan ongeclaimd, voor een ander account, terugbetalen of koppelen in het beheer);
  - het token werkt één keer; daarna geeft hetzelfde account `already_yours`;
  - **automatisch via het e-mailadres**, alleen als dat adres bevestigd is: bij het bevestigen (trigger `bingr_billing_claim_on_confirm` op `auth.users`), bij elke `register_device` (inloggen), bij `billing claim` en bij `billing purchases`. Dit werkt altijd, zonder verloopdatum.
- Database: `bingr_billing_claim(p_user, p_token_hash)`, `bingr_billing_claim_email(p_user)`, `bingr_billing_claim_hash(p_email_hash)`, `bingr_email_hash(email)` (gelijk aan `emailHash` in `_shared/billing.ts`), allemaal alleen service role.
- **Android en de webspeler:** op het welkomstscherm na `cutover_at` opent Koop Lifetime `https://bingr.online/upgrade/?guest=1`; Android TV toont daarvoor een QR-code.

**Apple (StoreKit 2):**
- Koop vóór het account met `appAccountToken` = een willekeurige UUID (`pendingAccountToken` in de Keychain). Roep `finish()` pas aan nadat `apple_verify` gelukt is.
- Na registreren of inloggen gaat de transactie naar `apple_verify`. De server koppelt de `originalTransactionId` aan het eerste account dat hem claimt.
- `appAccountToken` hoeft **niet** de account-id te zijn. De echte controle is de unieke koppeling op `apple_original_transaction_id`.

### Apple-aankoop verwerken

- **`billing` `apple_verify`** (POST, ingelogd), body `{signed_transaction, platform?}` = `Transaction.jwsRepresentation` van StoreKit 2.
  - **JWS-controle** (`_shared/apple_jws.ts`, pure WebCrypto):
    - header `alg` ES256 en `x5c` met precies drie certificaten;
    - de root moet byte voor byte **Apple Root CA - G3** zijn (`_shared/apple_root.ts`, openbaar, SHA-256 `63:34:3A:BF:…:91:79`);
    - het tussencertificaat is door de root ondertekend en de leaf door het tussencertificaat (ECDSA SHA-256/384, P-256/P-384), met uitgever = onderwerp;
    - alle drie geldig op `signedDate` (niet meer dan 5 minuten in de toekomst);
    - het tussencertificaat is een CA met OID `1.2.840.113635.100.6.2.1`; de leaf is geen CA, heeft OID `1.2.840.113635.100.6.11.1` en een P-256-sleutel;
    - geen onbekende kritieke extensies;
    - daarna de handtekening ES256 over `header.payload`.
  - **Transactie** (`_shared/apple.ts`): `bundleId` = `nl.lrvdlinden.bingr`, `productId` = `nl.lrvdlinden.bingr.lifetime`, geen `revocationDate`; `environment` Production = `live`, Sandbox (en alles anders) = `test`.
  - **Koppelen** (`_shared/apple_store.ts`): `billing_purchases` met `provider='apple'`, `apple_original_transaction_id` (uniek), `apple_transaction_id`, `environment`, bedrag en valuta uit `price` (milli-eenheden → centen) en `currency`. Daarna `account_plans` lifetime met `source='purchase'` en `granted_by='apple'`; eigen limieten blijven, en Lifetime uit het beheer of cadeau blijft zoals hij is. Idempotent.
  - **Antwoord:** `{plan:"lifetime", entitlements}`.
  - **Fouten:** 400 `{error:"bad_transaction", reason}` (JWS of transactie ongeldig), 409 `owned_by_other_account` (de transactie hangt al aan een ander of verwijderd account), 409 `transaction_revoked` (ingetrokken of terugbetaald), 429 `rate_limited` (30 per account per 10 min).
- **`apple-notify`** (nieuwe functie, verify_jwt uit): App Store Server Notifications **V2**.
  - **URL voor App Store Connect** (Productie én Sandbox): **`https://vjewsncmsxmhmhnoxwqx.supabase.co/functions/v1/apple-notify`**.
  - `signedPayload` wordt op dezelfde manier gecontroleerd, daarna de `signedTransactionInfo` erin.
  - `REFUND` en `REVOKE` (onze bundle en ons product): aankoop `refunded`, een rij `apl_<transactie-id>` in `billing_refunds` voor de omzet, en een gekochte Lifetime terug naar Gratis, net als bij een terugbetaling via Stripe.
  - `REFUND_REVERSED` (build 214): Apple draait een terugbetaling terug. De aankoop wordt weer `paid` (`refunded_at` leeg), de rij `apl_<transactie-id>` verdwijnt uit `billing_refunds` (omzet) en een gekochte Lifetime wordt opnieuw gegeven (dezelfde sandbox-regels als `apple_verify`). Een abonnement wordt weer `active`/`trialing`/`canceled` volgens de transactie. Niet-teruggedraaide aankopen blijven ongemoeid (idempotent).
  - `TEST` en andere types: 200 zonder actie. Ongeldige handtekening: 400.
  - Elke notificatie één keer (`notificationUUID` in `billing_apple_events`, 90 dagen bewaard).
  - Logs alleen met het type en het resultaat.
  - **Build 213, alleen server:** de verwerking staat in `_shared/apple_notify.ts` (apple-notify en de inhaalronde gebruiken dezelfde code). Een **Production**-notificatie met een andere `appAppleId` dan onze app (`APPLE_APP_ID` = 6821401598, `_shared/apple.ts`) wordt genegeerd (`ignore_wrong_app_id`, 200), zoals Apples SignedDataVerifier; Sandbox heeft geen `appAppleId`. Volgens Apple laat elke 40x of 50x Apple opnieuw proberen: Production vijf keer (na 1, 12, 24, 48 en 72 uur), **Sandbox maar één keer**.
  - **Inhaalronde:** functie `apple-sales`, actie `notifications` (elke 6 uur via pg_cron `bingr-apple-notify-catchup`, dezelfde sleutel en hetzelfde geheim als Omzet Apple, function-secrets `ASC_*`). Roept *Get Notification History* van de App Store Server API aan (Production en Sandbox, `onlyFailures`, laatste 7 dagen, max. 10 pagina's en 500 meldingen) met een JWT met `bid` = `nl.lrvdlinden.bingr`, en verwerkt elke melding alsnog; idempotent via `notificationUUID`. Antwoord `{configured, found, processed, duplicate, failed, errors}`; zonder de ASC-secrets `configured:false`. Logs alleen aantallen.
- **Omzet:** sinds "Omzet: Apple (App Store Connect)" (hieronder) komt het geld van Apple uit de dagrapporten van App Store Connect (`apple_sales_daily`), niet meer uit `billing_purchases`; `revenue_by_provider.apple` en `revenue_cents` volgen dat. Daarvoor: `bingr_admin_stats` geeft `revenue_by_provider` `{stripe: {count, cents}, apple: {count, cents}}`, `purchases_apple` en `purchases_unclaimed`. `bingr_admin_revenue` en `bingr_revenue_sum` geven per bereik `by_provider` (`[{key, count, gross}]`). De modi live/test tellen Apple mee op `environment`. `user_detail.purchases` krijgt `provider` en `claimed_at`, en `billing purchases` geeft bij een Apple-aankoop `provider: "apple"` (zonder Stripe-links).

### Mail "Bingr wordt Lifetime" (functie `lifetime-notice`)

- Functie **`lifetime-notice`** (verify_jwt uit), alleen met de header `x-lifetime-secret`. Actie **`admin_send`** `{mode, batch?, kind?, to?, lang?}`:
  - `dry_run` → `{ok, notice_pending, remind_pending, remind_window, enabled, smtp}` (alleen aantallen);
  - `test` → naar `to` (het beheeradres), onderwerp "[Test] …", met de voorbeeldcode `BINGR-ABCD-EFGH`; NL en EN, tenzij `lang`; `kind` `notice` of `remind`;
  - `send` → één batch van "Bingr wordt Lifetime" (`{ok, sent, failed, retry, errors, remaining}`), idempotent via `mailed_at`. Herhaal tot `remaining` 0 is;
  - `remind` → hetzelfde voor de herinnering (`reminded_at`), alleen in de 7 dagen vóór `cutover_at` (anders 409 `not_remind_window`);
  - `send` en `remind`: 409 `not_enabled` (Lifetime-only staat uit) of `after_cutover`, en 503 `smtp_not_configured`.
  - Ook: `admin_preview` `{kind?, lang?}` → `{subject, html}`, en `admin_stats` → zoals `bingr_admin_lifetime_stats`.
- **Wie krijgt de mail:** alleen gratis accounts met een bevestigd e-mailadres, niet geblokkeerd, met een ongebruikte, geldige code (`bingr_lifetime_mail_take` / `bingr_lifetime_mail_mark`; een ronde die vastloopt, telt na 30 minuten niet meer). Lifetime-gebruikers krijgen hem niet. Het is een dienstmelding (wijziging van de voorwaarden), dus ook zonder nieuwsbrief-opt-in en zonder afmeldlink. Afzender `BINGR_SMTP_FROM`, Reply-To support@bingr.online.
- **Templates** (`supabase/functions/lifetime-notice/mail.ts`, huisstijl van `_shared/layout.ts`):
  - onderwerp NL "Bingr wordt Lifetime – met 30% korting voor jou", EN "Bingr is going Lifetime – 30% off for you";
  - herinnering NL "Nog 7 dagen: Bingr wordt Lifetime op 1 december 2026", EN "7 days left: Bingr goes Lifetime on 1 December 2026";
  - inhoud: waarom (één ontwikkelaar, server- en ontwikkelkosten, geen reclame), wat er verandert per **1 december 2026**, en dat je gegevens bewaard blijven (account verwijderen kan altijd);
  - de code groot in beeld met "Geldig t/m 30 november 2026", en de prijs (€ 4,99, met de code € 3,49);
  - de knop naar `https://bingr.online/upgrade/?code=<code>`, en vragen via support.bingr.online;
  - nooit Apple of de App Store.
- **In-app melding:** zet in het beheer een `announcements`-item (pushbericht) klaar, niet automatisch:
  - NL titel "Bingr wordt Lifetime op 1 december 2026", tekst "Vanaf 1 december 2026 is Bingr alleen nog te gebruiken met Lifetime. Je gegevens blijven bewaard. Bekijk je persoonlijke korting in Instellingen > Abonnement of op bingr.online/upgrade.";
  - EN titel "Bingr goes Lifetime on 1 December 2026", tekst "From 1 December 2026 Bingr can only be used with Lifetime. Your data is kept. See your personal discount in Settings > Subscription or at bingr.online/upgrade.";
  - voor de Apple-apps zonder korting en zonder link: alleen de eerste twee zinnen.

### Beheer (functie `admin` in bingr-beheer)

- Geheim **`LIFETIME_ADMIN_SECRET`** in de header **`x-lifetime-secret`**. De workflow Backend maakt het één keer zelf aan (function-secrets gelden voor het hele project, dus ook voor `admin`). Zonder of met een fout geheim: 403 `forbidden`.
- **Aanroepen:**
  - `billing` acties `admin_codes_generate` (`dry_run`) en `admin_codes_stats`;
  - `lifetime-notice` actie `admin_send` (`mode` `dry_run`/`test`/`send`/`remind`);
  - de RPC's `bingr_admin_lifetime_settings`, `bingr_admin_lifetime_stats`, `bingr_lifetime_code_of`, `bingr_admin_unclaimed(p_limit)` en `bingr_admin_purchase_assign(p_purchase_id, p_user_id)`.
- **`bingr_admin_unclaimed(p_limit)`** geeft `{total, items:[{id, provider, created_at, paid_at, amount, currency, status, mode, claim_mailed, token_valid, has_email_hash}]}`, zonder e-mailadres, hash of token.
- **`bingr_admin_purchase_assign(p_purchase_id, p_user_id)`** koppelt een betaalde aankoop zonder account. Antwoord `{ok, result: assigned | not_assignable | no_user}`.
- Wijzigingen aan het beheer komen nooit in de changelog.

### Tabellen en kolommen (`supabase/schema.sql`)

- `billing_purchases` krijgt de kolommen:
  - `provider` (`stripe` standaard, of `apple`);
  - `apple_original_transaction_id` (uniek), `apple_transaction_id` en `environment` (`live`/`test`);
  - `claim_token_hash` (uniek), `claim_expires_at`, `claim_email_hash`, `claim_notified_at` en `claimed_at`.
- `stripe_session_id` mag leeg bij Apple. Een controle eist bij `stripe` een sessie en bij `apple` een transactie-id.
- In `billing_refunds` mag de id ook `apl_…` zijn.
- Nieuwe tabellen: `billing_apple_events` en `lifetime_codes`.
- De privacycontrole in `supabase/tests/billing_test.sql` staat alleen `claim_email_hash` toe: alleen de hash, nooit het adres.

### Tests

- Deno (blokkeert de deploy):
  - `supabase/functions/_shared/apple_test.ts`: de JWS-keten met een zelfgemaakte test-CA in `apple_testdata.ts`, vervalsingen, tijden, de echte (openbare) Apple-keten alleen als certificaten, transacties, notificaties en Apple-aankopen in de nep-database (`testdb.ts`). Nooit echte transacties.
  - `supabase/functions/_shared/lifetime_test.ts`: toegang, proefperiode, codes, entitlements (enabled false = zoals nu), Stripe-parameters, de webhook voor een gebruikte code, gastaankoop en claimen, en de mails.
- SQL (blokkeert de deploy): `supabase/tests/lifetime_test.sh`, in een tijdelijke Postgres. Dekt de standaardwaarden, de controle van de instellingen, de codes, wie de mail krijgt, Apple-aankopen en omzet, het claimen (token, e-mail, trigger), handmatig koppelen en de rechten.

### Build 168: nieuwe accounts eerst kopen (per platformgroep)

Vóór 1 december moeten **nieuwe** accounts al meteen kopen; bestaande gratis accounts blijven gratis tot `cutover_at`. Dat gaat per platformgroep, met twee extra sleutels in `app_settings.lifetime_only` (beide standaard **null** = uit, dan is alles precies zoals build 167):

| Sleutel | Groep | Platforms |
|---|---|---|
| `new_paid_from` | web en Android | `android`, `androidtv`, `web` (ook de Windows-app via de webspeler; de oude `tizen`/`webos` horen hier ook bij) |
| `new_paid_from_apple` | Apple-apps | `ios`, `ipados`, `tvos`, `macos` (pas na de goedkeuring van Apple) |

- Ze werken alleen als `enabled` true is, en pas vanaf het moment zelf (nu ≥ datum). `bingr_admin_lifetime_settings` accepteert ze als null of een ISO-tijd (anders `bad_lifetime_settings`).
- **Toegang per account en platform** (`_shared/lifetime.ts`: `paidGroup`, `newPaidSubject`, `effectiveCutover`, `accessFor(…, platform)`): een account dat **op of na** de datum van zijn platformgroep is aangemaakt (`auth.users.created_at`) krijgt op dat platform `access: "activate"`, tenzij het Lifetime is of een proefperiode heeft (`trial_days` geldt ook voor deze accounts: `trial_until` = aanmaken + `trial_days`). Een account van vóór de datum verandert niet en blijft gratis tot `cutover_at`.
  - Hetzelfde nieuwe account kan dus op Android `activate` hebben en in de Apple-apps nog `full` (tot `new_paid_from_apple` of `cutover_at`).
  - **Platform:** entitlements, `heartbeat` en `config` gebruiken `body.platform` of het geregistreerde apparaat (`device_id`), zoals al voor de upgrade-link. `stream_start` doet nu hetzelfde (`device_id` is daar verplicht; het platform komt uit `account_devices`). Is het platform niet te bepalen (apparaat niet geregistreerd, onbekende naam), dan geldt de groep web en Android: de strenge kant. De Apple-apps registreren hun apparaat altijd met hun platform (iPhone, iPad, Mac, Apple TV), dus die vallen nooit per ongeluk onder `new_paid_from`.
  - `stream_start` geeft dan 403 `activation_required` (ook voor oudere apps).
- **`entitlements.lifetime_only`** voor een account onder de regel: `cutover_at` = de datum van zijn platformgroep (in het verleden: voor dit account is gratis al voorbij), `code` en `code_valid_until` null, en een extra veld `new_paid: true`. Voor alle andere accounts verandert er niets (geen `new_paid`-veld).
- **Publieke `billing config`** per platformgroep (`publicLifetime`, `configGroup`):
  - de groep komt uit `body.platform` (of `?platform=`), anders uit de User-Agent: de Apple-apps (URLSession, `Bingr/<build> CFNetwork/… Darwin/…`) = Apple, Android en Android TV (OkHttp, `Bingr v<versie>`) = web en Android, browsers (`Mozilla/…`: website, webspeler, Windows-app) = web en Android. Onbekend = Apple, de voorzichtige kant voor het welkomstscherm. De website en de webspeler sturen sinds build 168 zelf `platform: "web"` mee; Apple 167 en Android 167 sturen geen platform (daarom de User-Agent);
  - **niet ingelogd** en de regel geldt voor die groep: `after_cutover: true`, plus `new_paid: true` en `new_paid_from`. Het welkomstscherm van Apple 167, Android 167 en de webspeler wisselt daardoor **zonder app-wijziging** naar Koop Lifetime / Ik heb al een account (/ Herstel aankopen op Apple). Ingelogde apps gebruiken hiervoor niet de publieke config maar `entitlements`, dus bestaande gratis gebruikers zien geen "na de overgang"-teksten;
  - **ingelogd** (`Authorization`, alleen de website gebruikt dat): per account. Een bestaand account krijgt `after_cutover` pas na `cutover_at` en houdt zijn code; een account onder de regel krijgt `after_cutover: true`, `new_paid: true` en geen code.
  - Met beide datums null is het antwoord precies zoals build 167 (unittest).
- **Codes en de mail "Bingr wordt Lifetime":** `bingr_lifetime_eligible` laat accounts weg die op of na de **vroegste** ingestelde datum (`least(new_paid_from, new_paid_from_apple)`) zijn aangemaakt: de korting en de mail zijn voor bestaande accounts. Een account dat tussen de twee datums is aangemaakt en alleen de Apple-apps gebruikt, krijgt dus ook geen code (Apple toont de code toch nooit).
- **Website** (bingr.online): gebruikt alleen `new_paid_from` (groep web en Android). Niet ingelogd en de regel geldt: geen Gratis-kolom en geen "Maak gratis een account", en op /upgrade/ is de gastaankoop de standaard. Ingelogde bestaande gratis accounts zien nog "Gratis (tot 1 december 2026)" en hun code.
- **Beheer:** twee datumvelden in Lifetime-only, "Nieuwe accounts eerst kopen — web en Android" en "— Apple-apps", elk met een bevestiging; bij de Apple-datum een waarschuwing als `iap.apple` uit staat (dan is er in de Apple-apps geen koopknop en kan een nieuw account niets).
- **Tests:** `lifetime_test.ts` (alles met beide datums null gelijk aan een kopie van de logica van build 167; per platform; op de grens; proefperiode; publieke config; User-Agent) en `supabase/tests/lifetime_test.sql` (instellingen, codes niet voor nieuwe accounts, null = zoals 167).

### Wat Léon zelf doet (pas op dag D, alles tegelijk)

- **Stripe:** niets vooraf aanmaken. `admin_codes_generate` maakt de coupon en de promotion codes zelf aan in de modus van `STRIPE_SECRET_KEY`. Maak de codes pas aan met de **live**-sleutel; codes uit de testmodus werken niet in live. De webhook-events blijven gelijk (`checkout.session.completed` bevat de korting).
- **App Store Connect:**
  - maak de non-consumable `nl.lrvdlinden.bingr.lifetime` aan, met prijs, beschrijving en een screenshot voor de review;
  - sluit je aan bij het Small Business Program;
  - vul bij App Store Server Notifications (Productie en Sandbox, **versie 2**) de URL `https://vjewsncmsxmhmhnoxwqx.supabase.co/functions/v1/apple-notify` in;
  - vraag de StoreKit External Purchase Link-entitlement (EU) aan. Zet `upgrade_link.apple_eu` pas aan als die er is.
- **Beheer:**
  - zet `iap.apple` aan zodra het product goedgekeurd is;
  - zet `lifetime_only.enabled` aan met `announce_at` = nu (de andere waarden staan al op 1 december 2026);
  - maak de codes aan (eerst droog), stuur de testmail en daarna de mail;
  - zet het `announcements`-item klaar;
  - stuur vanaf 24 november de herinnering.

## Omzet: Apple (App Store Connect)

Alleen server en beheer (geen app, geen changelog-item). De echte Apple-omzet komt uit **Sales and Trends** van App Store Connect, dezelfde API als de DevTools-app gebruikt. `billing_purchases` (provider `apple`, uit `apple_verify`) blijft voor de koppeling aan accounts; voor het geld is `apple_sales_daily` de bron van de waarheid, omdat daar ook aankopen in staan die nooit aan een account zijn gekoppeld, en omdat alleen Apple weet wat er na btw en commissie overblijft.

### Ophalen (functie `apple-sales`, verify_jwt uit)

- `POST /functions/v1/apple-sales`, alleen met de header `x-apple-sales-secret` (function-secret `APPLE_SALES_SECRET`; pg_cron en de functie `admin`) of `Authorization: Bearer <service role>`. Anders **403**.
  - `{action: "run"}`: de laatste 7 dagen t/m gisteren (UTC). Dagelijks via pg_cron **`bingr-apple-sales`** (14:37 UTC; de rapporten staan er rond 13:00 UTC).
  - `{action: "backfill", from, to}`: een bereik (`YYYY-MM-DD`, inclusief, niet in de toekomst, max. **365 dagen**; anders 400 `bad_range` / `range_too_long`). Het beheer stuurt stukken van 31 dagen.
  - `{action: "status"}`: `{configured, through, last_run}`.
  - Antwoord: `{configured, days, ok, empty, not_ready, failed, rows, through, error?: "asc_unauthorized"}`. Zonder de secrets `ASC_*` **`{configured: false}`** (200). Ongeldige sleutel: 503 `asc_key_invalid`.
- Per dag `GET https://api.appstoreconnect.apple.com/v1/salesReports?filter[frequency]=DAILY&filter[reportType]=SALES&filter[reportSubType]=SUMMARY&filter[vendorNumber]=<vendor>&filter[reportDate]=YYYY-MM-DD&filter[version]=1_1` (6 tegelijk, 25 s per dag). Antwoord: gzip met een TSV (kopregel, tab-gescheiden).
  - **404** = geen fout: met "no sales" in het antwoord `empty` (geen verkopen), anders `not_ready` (nog niet klaar, of ouder dan Apple bewaart). **401/403** = `asc_unauthorized` (verkeerde rol of sleutel). Andere fouten `failed`; die dag blijft zoals hij was.
- **JWT** (ES256): header `{alg: "ES256", kid: <KEY_ID>, typ: "JWT"}`, payload `{iss: <ISSUER_ID>, iat, exp: iat + 15 min, aud: "appstoreconnect-v1"}` (Apple staat max. 20 minuten toe), ondertekend met de private key (.p8, PKCS#8 P-256) via WebCrypto. Eén JWT per ronde.
- **Welke regels:** in rapportversie 1_1 staat bij een in-app aankoop de Product ID in de kolom **`SKU`** en de SKU van de app in **`Parent Identifier`**. Een regel telt mee als `SKU` = `nl.lrvdlinden.bingr.lifetime`, of als het een in-app aankoop is (`Product Type Identifier` IA1, IA9, IAY, IAC of FI1, ook met `-M` voor de Mac) met `Parent Identifier` = de app (`nl.lrvdlinden.bingr`, of de SKU's in het optionele function-secret `ASC_APP_SKU`, kommagescheiden, als de app-SKU in App Store Connect anders is). Downloads van de app zelf tellen nooit mee.
- **Per regel:** `Units` (negatief = terugbetaling), `Customer Price` (per stuk, wat de klant betaalt, incl. btw, in `Customer Currency`), `Developer Proceeds` (per stuk, wat Apple uitbetaalt, in `Currency of Proceeds`) en `Country Code`. Samengevoegd per soort (`sale`/`refund`), land, valuta's, product en klantprijs; units positief, opbrengst per stuk gewogen gemiddeld.
- **Idempotent:** een dag met een rapport wordt helemaal overschreven (`bingr_apple_sales_put(p_date, p_rows)`: eerst alles van die dag weg, dan de nieuwe rijen; alles of niets). Een dag zonder verkopen wordt leeg gemaakt.
- **"Apple bijgewerkt t/m"** (`app_settings.apple_sales_status` `{through, last_run}`): de laatste dag met een rapport of zonder verkopen; gaat nooit terug. `last_run` = alleen aantallen.
- **Logs:** alleen datum, aantal regels en status (en de HTTP-code). Nooit de sleutel, de JWT, het vendornummer of de URL (die bevat het vendornummer).

### Releasestand uit App Store Connect en automatische releasemelding (build 219)

- `apple-sales` actie **`release_state`** (zelfde geheim of service role; alleen lezen): per platform iOS en tvOS de nieuwste versie en de nieuwste versie die live staat (`appStoreState`/`appVersionState` = `READY_FOR_SALE` of `READY_FOR_DISTRIBUTION`) met het buildnummer eraan. Antwoord `{configured, at, platforms:[{platform:"IOS"|"TV_OS", latest:{version,state}, ready:{version,build}|null}], ready:{version,build}|null, waiting}`; `ready` alleen als beide platformen dezelfde versie en hetzelfde buildnummer live hebben, anders `waiting` (`ios`, `tvos`, `versie_verschilt`, `build_verschilt`, …). Fout = `{configured:true, error}`.
- `admin` actie **`release_watch`** (alleen cron, header `x-apple-sales-secret` = `APPLE_SALES_SECRET`, anders 403; pg_cron `bingr-release-watch`, elke 15 minuten) beslist en roept `push` (`release`) aan; acties met token: **`release_auto`** (status voor het beheer) en **`release_auto_set`** `{enabled}` (kill-switch).
- `app_settings.release_auto`: `{enabled, apple:{version,build,at,devices?}, android:{…}, checked_at, waiting}` = de laatst gemelde build per groep. De `release_channels` bij de downloadknoppen worden ook bijgewerkt (nooit omlaag).

### Opslag (`supabase/schema.sql`, blok `unittest apple-sales`)

- **`apple_sales_daily`**: `id`, `date` (rapportdag van Apple), `kind` (`sale`|`refund`), `product_id`, `country` (2 letters), `customer_currency`, `proceeds_currency` (3 letters), `units` (> 0), `customer_price` en `developer_proceeds` (per stuk, 4 decimalen), `fetched_at`. Unieke sleutel: datum + soort + land + beide valuta's + product + klantprijs. RLS aan, `revoke all` voor anon en authenticated (alleen de service role), zoals de andere billing-tabellen. **Geen persoonsgegevens**: het rapport heeft ze ook niet (geen account, e-mail of transactie).
- **`app_settings.fx_rates`**: `{"USD": 0.92, …}` = handmatige koers in **EUR per 1 eenheid**, in te stellen in het beheer; die gaat voor de dagkoers (leeg = dagkoers).
- **Dagkoersen (build 216)**: tabel `apple_fx_daily` (`date`, `currency`, `eur_per_unit`; RLS aan, alleen de service role). `apple-sales` haalt bij `run`, `backfill` en de actie **`fx`** de ontbrekende dagen (`bingr_apple_fx_missing`, rapportdagen t/m gisteren, valuta's van klantprijs en opbrengst, niet EUR) op bij de ECB-koersen van **frankfurter.app** (gratis, geen sleutel; `?from=EUR&to=…`; opgeslagen als 1 / koers) via `bingr_apple_fx_put` (alles of niets, max. 2000 rijen). Elke verkooprij rekent met de koers van zijn eigen rapportdag (`bingr_apple_rate(valuta, dag, fx_rates)`: EUR = 1, handmatige koers eerst, anders de laatste dagkoers op of vóór die dag, hoogstens 10 dagen terug voor weekenden en feestdagen); zo veranderen oude euro-bedragen niet meer. Een mislukte of ontbrekende koers is nooit fataal: de rij telt niet mee en staat apart (`unconverted`) tot de volgende ronde. `bingr_admin_revenue_apple` geeft ook `fx_daily` (laatste koers per valuta) en `fx_days`; de CSV heeft per regel de gebruikte koers (`rate`).
- **`app_settings.apple_commission`**: `{rate: 15}` = de commissie van Apple in % van de prijs **zonder btw** (15 in het App Store Small Business Program, anders 30), in te stellen in het beheer (0–50).
- **`app_settings.apple_sales_backfill`**: `{from, to, next_to, done_at}`, de stand van het eenmalige terugvullen (zie Instellen).

### Rekenen (beheer, tab Omzet)

Per tijdvak telt een Apple-regel op **12:00 Nederlandse tijd van de rapportdag** (de rapporten zijn per dag, niet per moment). Omrekenen naar EUR: EUR blijft gelijk, anders met de vaste koers; **zonder koers telt een regel niet mee** en staat hij apart (`unconverted`, per valuta met aantallen). In de modus *test* is er geen Apple-omzet (het salesrapport bevat alleen echte aankopen).

Apple geeft per stuk de klantprijs (incl. btw) en de opbrengst (na btw én commissie), maar niet de btw per land. Daarom, eerlijk en controleerbaar:

| Post | Apple | Website (Stripe) |
|---|---|---|
| **Bruto** | units × klantprijs (incl. btw) | bedrag incl. btw |
| **Prijs zonder btw** | opbrengst ÷ (1 − commissie), nooit meer dan bruto | bruto − btw (Stripe Tax of het vaste tarief) |
| **Btw** | bruto − prijs zonder btw (afgeleid; Apple draagt hem af) | Stripe Tax of berekend |
| **Inhouding** | **Apple-commissie = prijs zonder btw − opbrengst** | Stripe-kosten (balance transaction) |
| **Terugbetaald** | units × klantprijs van de terugbetalingen (incl. btw) | terugbetalingen en chargebacks |
| **Netto opbrengst** | opbrengst verkopen − opbrengst terugbetalingen (= wat Apple uitbetaalt, op afronding en wisselkoers na) | netto − kosten − terugbetalingen (excl. btw) |

De netto opbrengst van Apple is dus een gemeten getal; alleen de verdeling van het verschil (bruto − opbrengst) over btw en commissie hangt af van het ingestelde commissiepercentage. Staat dat verkeerd (bijv. 15 terwijl Bingr niet in het Small Business Program zit), dan verschuift alleen die verdeling, niet de opbrengst. Het **totaal** is website + Apple.

### Beheer (functie `admin` in bingr-beheer)

- `revenue`: totalen en series = website (`bingr_admin_revenue` met de modus **`web_live` / `web_test` / `web_all`**: alleen Stripe) + Apple (`bingr_admin_revenue_apple(p_edges, p_mode, p_ranges)`: series `units`, `gross`, `proceeds`, `refund_units`, `refunds`, `refund_proceeds` en per bereik `bingr_apple_sales_sum`). Extra: `sources: {web, apple}` per bereik, `apple: {configured, through, last_run, commission, fx_rates, unconverted, linked, linked_all, text}` en de series `web_gross` / `apple_gross` (grafiek: reeksen Website en Apple). `linked` = Apple-aankopen die in die periode via `apple_verify` aan een account zijn gekoppeld (`billing_purchases`), zodat het verschil met de rapporten zichtbaar is. Zonder het nieuwe schema werkt `revenue` zoals voorheen.
- `revenue_export`: de CSV met de website (aanbieder "Website (Stripe)") en de Apple-regels per dag (`bingr_admin_apple_sales_rows`), met afgeleide btw en commissie; niet omgerekende regels met de bedragen in hun eigen valuta.
- `apple_sales_refresh {from, to}` (knop **Apple-omzet bijwerken**) en `revenue_apple_set {fx_rates?, commission?}` (commissie en koersen). Allebei in `admin_audit` (alleen bereik en aantallen).
- `bingr_admin_stats`: `revenue_cents` = website (Stripe, betaald) + Apple (verkopen − terugbetalingen, in EUR); `revenue_by_provider.apple` uit de rapporten; `purchases_apple` blijft het aantal gekoppelde Apple-aankopen; `apple_sales_through`.
- Web-beheer, Beheer-app (build 49) en LRbeheer (build 13) tonen hetzelfde blok *Website en Apple* in Omzet.

### Instellen (workflow Backend, job `billing`, stap "Apple-omzet")

- GitHub-secrets in **LRvdLinden/iptv-ios-appletv**: `ISSUER_ID_APPSTORE_CONNECT`, `KEY_ID_APPSTORE_CONNECT`, `VENDOR_APPSTORE_CONNECT` en `PRIVATE_KEY_APPSTORE_CONNECT` (de inhoud van het .p8-bestand). De workflow controleert de vorm (zonder waarden te tonen) en zet ze als function-secrets `ASC_ISSUER_ID`, `ASC_KEY_ID`, `ASC_VENDOR` en `ASC_PRIVATE_KEY` (alleen het base64-deel). Optioneel `ASC_APP_SKU` en `APPLE_SALES_SECRET` (anders per deploy een nieuw geheim, zoals `STATUS_CRON_SECRET`). Ontbreken ze: `::notice::`, `apple-sales` geeft `{configured:false}`, de planning staat uit en de deploy blijft groen. Alles gemaskeerd; nooit in een log of URL.
- De API-sleutel (App Store Connect → Gebruikers en toegang → Integraties → App Store Connect API, **teamsleutel**) heeft de rol **Sales** (of Finance, Admin) nodig; met een andere rol geeft Apple 403 en meldt het beheer "App Store Connect weigert de sleutel". Het vendornummer staat in App Store Connect bij Betalingen en financiële rapporten.
- Rooktest: zonder en met een fout geheim 403, met het juiste geheim `status` 200 met de verwachte `configured`. Daarna meteen een ronde `run` (alleen aantallen in het log).
- **Eenmalig terugvullen (365 dagen):** na de eerste deploy met de secrets vult de stap de laatste 365 dagen (t/m gisteren) zelf terug, van nieuw naar oud in stukken van 31 dagen, en zet `app_settings.apple_sales_backfill.done_at`. Mislukt een stuk (of duurt het langer dan 5 minuten), dan onthoudt `next_to` waar hij was en gaat de volgende deploy verder. Opnieuw terugvullen: **Actions → Backend → Run workflow** met **`apple_sales_backfill`** aan, of in het beheer *Apple-omzet bijwerken* met een eigen bereik.
- **Koersen:** het salesrapport geeft prijs en opbrengst in de valuta van de winkel (eurolanden EUR, de VS USD, het VK GBP, Zwitserland CHF, …). Zet in het beheer (Omzet → Commissie en koersen) een vaste koers voor elke valuta die onder "Niet omgerekend" verschijnt; tot dan tellen die verkopen niet mee in de bedragen (wel zichtbaar met aantallen). De uitbetaling van Apple zelf (in EUR, met de koers van Apple) kan daardoor iets afwijken.

### Tests

- Deno (blokkeert de deploy): `supabase/functions/_shared/asc_test.ts` — JWT (zelfgemaakte testsleutel, controle met de publieke sleutel, max. 20 min), URL van het dagrapport, gzip + TSV, het filter op het product (SKU, Parent Identifier, Mac, downloads en andere apps niet), samenvoegen (verkoop/terugbetaling), omrekenen, 404 = geen fout, nooit de URL in een resultaat. Alleen verzonnen rapportregels.
- SQL (blokkeert de deploy): `supabase/tests/apple_sales_test.sh` (tijdelijke Postgres): een dag overschrijven (alles of niets), "bijgewerkt t/m", omrekenen met en zonder koers, bereiken en series, website apart (`web_*`), gekoppelde aankopen, het totaal en de rechten (alleen de service role, RLS aan, geen kolommen met persoonsgegevens).
- bingr-beheer: `apple_revenue_test.ts` (blokkeert de deploy van `admin`) en de dashboard-rooktest (blok Website en Apple, bijwerken in stukken, commissie en koersen).

## Build 171 (versie 1.0.7): stoppen op een ander apparaat, betere limietschermen en eigen crashrapporten

Server-deel van build 171 (branch `build-171`, pas na akkoord naar `main`). Alles is **compatibel met oudere apps**: er komen
alleen velden en een actie bij; niets verdwijnt of krijgt een andere betekenis. Apps die de server nog zonder deze build
spreken, krijgen bij `crash_report` **400 `unknown_action`** (of 404 als de functie niet bereikbaar is): rapport lokaal
bewaren en later opnieuw proberen, max. 7 dagen.

### 1. Profielsets zonder serverwijziging (#15, #17, #20)

In `profile.<id>` komen drie nieuwe sets, precies zoals `hiddenCategories` hierboven (per item wint de nieuwste `at`,
verwijderingen in `removed.<set>`). De sync is generiek; de server verandert er niets voor.

```json
{
  "hiddenChannels":   [ { "id": "<server-id kleine letters>|<stream-id>", "at": "ISO-8601" } ],
  "pinnedCategories": [ { "id": "<server-id kleine letters>|<categorienaam exact>", "at": "ISO-8601" } ],
  "blockedTitles":    [ { "id": "<server-id kleine letters>|movie:<id>", "at": "ISO-8601" },
                        { "id": "<server-id kleine letters>|series:<id>", "at": "ISO-8601" } ],
  "removed": { "hiddenChannels": { "<id>": "ISO-8601" }, "pinnedCategories": { "<id>": "ISO-8601" }, "blockedTitles": { "<id>": "ISO-8601" } }
}
```

`put_state` vervangt de sectie als geheel: wie schrijft, leest eerst de serverversie en houdt onbekende sleutels en sets
(ook onder `removed`) onaangeroerd, zoals bij de andere sets in `profile.<id>`. Oudere apps die dat al doen, laten de nieuwe
sets dus staan.

### 2. "Te veel apparaten" en "te veel streams" (#31)

**`stream_stop` op een ander apparaat:** dat mocht al (`device_id` = elk apparaat van hetzelfde account; alles filtert op het
account). Nieuw is het optionele veld **`by_device_id`** (het apparaat dat op "Stoppen op dat apparaat" tikt):

| Actie | Body | Antwoord |
|---|---|---|
| `stream_stop` | `{device_id, by_device_id?}` | `{ok}` (ook als er geen stream was) |
| `stream_ping` | `{device_id, …}` | `{ok}`, `{stopped:true}`, of nieuw **`{stopped:true, reason:"stopped_remotely", by_device_name}`** |

- Is `by_device_id` gezet en anders dan `device_id`, en liep er een stream, dan bewaart de server een markering
  (`account_stream_stops`, max. 10 minuten geldig, na 1 dag opgeruimd). De **eerstvolgende** `stream_ping` van het gestopte
  apparaat geeft dan `reason:"stopped_remotely"` en `by_device_name` (naam van het apparaat dat stopte, `""` als onbekend);
  daarna is de markering op.
- **Nieuwe apps** stoppen bij `reason:"stopped_remotely"` de speler en tonen "Gestopt vanaf %@" / "Stopped from %@" (zonder naam:
  "Gestopt vanaf een ander apparaat" / "Stopped from another device"), en starten **niet** vanzelf opnieuw. Een nieuwe
  `stream_start` van dat apparaat (de gebruiker drukt op Afspelen) haalt een eventuele markering weg.
- **Oudere apps** zien `{stopped:true}` zoals voorheen en doen opnieuw `stream_start`. Omdat het apparaat dat stopte meteen
  daarna zelf `stream_start` doet (zie onder), krijgt de oude app dan `stream_limit`; dat is het gewenste gedrag.
- Het apparaat dat stopt, doet direct daarna (zonder extra tik) opnieuw `stream_start` met dezelfde gegevens.

**Verrijkte lijsten** (alleen velden erbij; de volgorde blijft zoals voorheen, de apps sorteren zelf):

`register_device` → **403** `{error:"device_limit", limit, plan, devices:[…], suggest_remove}`, per apparaat:

| veld | |
|---|---|
| `device_id`, `name`, `platform`, `created_at`, `last_seen_at`, `signed_in_at` | zoals voorheen |
| `last_seen` | nieuw: `last_seen_at` (anders `signed_in_at`/`created_at`), ISO-8601; de app toont het relatief ("2 uur geleden") |
| `current` | nieuw: altijd `false` hier (het apparaat dat zich aanmeldt staat nog niet in de lijst); "Dit apparaat" toont de app zelf |
| `watching`, `profile_id`, `profile_name`, `title`, `kind` | nieuw: de lopende stream op dat apparaat (anders `false`/`null`) |

`suggest_remove` = `{device_id, last_seen}` van het langst niet gebruikte apparaat dat niet kijkt, of `null`: de app toont
bovenaan "Afmelden: niet gebruikt sinds …".

`stream_start` → **403** `{error:"stream_limit", limit, plan, streams:[…], stop_remote:true}`, per stream:

| veld | |
|---|---|
| `device_id`, `device_name`, `platform`, `profile_id`, `profile_name`, `title`, `kind`, `started_at`, `last_ping`, `signed_in_at` | zoals voorheen |
| `last_seen` | nieuw: laatste ping van de stream (anders het apparaat) |
| `device_last_seen` | nieuw: `last_seen_at` van het apparaat |
| `current` | nieuw: `true` voor de stream van het apparaat dat `stream_start` deed (normaal niet in de lijst) |

`stop_remote:true` betekent dat de knop **"Stoppen op dat apparaat"** (`stream_stop` met `device_id` van die stream en
`by_device_id` van dit apparaat) werkt. Ontbreekt het veld (oude server), toon de knop dan niet.

Bij Gratis onderaan de uitleg van de limiet, en bij Lifetime-only de knop naar Lifetime volgens de bestaande regels (Apple
alleen StoreKit, geen weblink). Na `remove_device` of `stream_stop` gaat het meteen verder: opnieuw `register_device`
respectievelijk `stream_start`, zonder dat de gebruiker opnieuw hoeft te tikken.

### 3. Crashrapporten (#37)

Eigen crashrapporten, zonder derde partij. Instelling **"Crashrapporten delen"** onder Privacy, standaard aan; uit = niets
verzamelen en niets versturen (ook de wachtrij weg).

**Aanvraag:** `POST {SUPABASE_URL}/functions/v1/device-auth`, header `apikey: <publishable key>` en, als de gebruiker is
ingelogd, `Authorization: Bearer <access_token>`.

```json
{ "action": "crash_report", "platform": "ios", "app_version": "1.0.7 (171)", "build": 171, "os_version": "iOS 18.1",
  "device_model": "iPhone15,3", "kind": "crash", "signature": "EXC_BAD_ACCESS PlayerView.swift:120", "message": "…",
  "stack": "…", "at": "2026-11-15T10:12:00Z", "count": 1, "device_id": "<eigen device_id>" }
```

| veld | regels |
|---|---|
| `platform` | `ios`, `ipados`, `tvos`, `macos`, `android`, `androidtv`, `web`, `windows` (verplicht) |
| `kind` | `crash` \| `anr` (hang / Application Not Responding) \| `error` (verplicht) |
| `signature` | groepeersleutel, max. 200 tekens (verplicht). Apple: soort + eerste eigen frame (`EXC_BAD_ACCESS PlayerView.swift:120`, `NSInvalidArgumentException -[X y]`); Android: exceptionklasse + eerste `nl.lrvdlinden`-frame; web: `TypeError: <tekst zonder getallen> @ <bestand>:<regel>`. Geen geheugenadressen of getallen die per keer verschillen. |
| `message` | max. **500** tekens (langer = ingekort) |
| `stack` | tekst (regels gescheiden door `\n`) of een lijst regels, max. **16 KB** (UTF-8; langer = ingekort); elke regel max. 1000 tekens |
| `at` | ISO-8601 of epoch (s/ms) van het moment van de crash; ouder dan **7 dagen** = 400 (niet meer versturen), in de toekomst = nu |
| `count` | 1..1000: zo vaak is het (ontdubbeld) gebeurd sinds het vorige rapport met deze signature; standaard 1 |
| `build`, `app_version`, `os_version`, `device_model` | optioneel; `build` geheel getal |
| `device_id` | optioneel maar gewenst: voor de limiet per apparaat (wordt alleen als HMAC bewaard) |

**Antwoorden:** `{ok:true, group:"new"|"regressed"|"known"}`; **400** `{error:"bad_report", field}` (niet opnieuw proberen,
weggooien); **401** `{error:"not_signed_in"}` (geen geldig token en geen geldige apikey); **413** `too_large` (> 64 KB);
**429** `{error:"rate_limited", retry_after:3600}` (bewaren, na een uur opnieuw); **503** `try_again` / `unavailable` (bewaren);
**400 `unknown_action`** of **404** (oude server): bewaren, max. 7 dagen.

**Zonder inloggen** (crash vóór het inloggen, of uitgelogd): alleen met de publishable key van dit project als `apikey`, en
max. **30 per IP per uur**. **Ingelogd** of niet: max. **20 per apparaat per uur** en **60 per account per uur**.

**Privacy (eerst in de app, de server doet het daarna nog een keer):** vóór het versturen gaan uit `message`, `stack` en
`signature`:
- alles wat op een URL lijkt → `<url>`: met schema (`http://`, `https://`, `rtmp://`, `udp://`, `file://`, …), `www.…`,
  `gebruiker:wachtwoord@host…`, Xtream-paden (`/live/<user>/<pass>/…`, `/movie/…`, `/series/…`, `/timeshift/…`) en
  `get.php?…` / `player_api.php?…` / `xmltv.php?…`. IPTV-URL's bevatten gebruikersnamen en wachtwoorden;
- query-strings (`?a=b…`) → `<query>`; `username=`, `password=`, `token=`, `key=`, `mac=`, `auth=` e.d. → `<naam>=<redacted>`;
- e-mailadressen → `<email>`; IPv4 (met poort) en IPv6 → `<ip>`;
- lange tokens → `<token>`: JWT (`eyJ….….…`), hex van 32+ tekens, base64/base64url van 40+ tekens met cijfers en hoofd- en
  kleine letters (Swift-symbolen `$s…` blijven staan).
De servercode (`supabase/functions/device-auth/crash.ts`, tests in `crash_test.ts`) is de referentie; de apps doen hetzelfde
in `Build171` (Apple `Shared/Build171.swift`, Android `Build171Logic.kt`, web `web/`).

**Opslag** (`supabase/schema.sql`, blok `unittest crash`): `crash_reports` (één rij per rapport) en `crash_groups` (per
`signature`: eerst/laatst gezien, `resolved_build`, `resolved_at`, `regressed_at`, `pending_notice`). RLS aan, alleen de
service role. Geen e-mail en geen account-id: `account_hash` en `device_hash` zijn HMAC's (`keyedHash` met
`BINGR_SOURCES_KEY`); het IP alleen als HMAC in de limietsleutel. **Na 90 dagen weg** (pg_cron `bingr-crash-cleanup`,
dagelijks 03:23 UTC, `bingr_crash_cleanup()`).

**Opgelost en teruggekomen:** het beheer markeert een groep als "opgelost in build N". Komt daarna een rapport van build
**≥ N**, dan is de groep **teruggekomen** (`regressed_at`; één keer gemeld tot hij opnieuw wordt opgelost). Rapporten van
oudere builds (nog niet bijgewerkte apps) tellen niet als terugkomen.

**Beheer** (functie `admin` in bingr-beheer, actie `crashes`; geen wijziging aan de rechten hier): RPC's met de service role:

| RPC | |
|---|---|
| `bingr_admin_crashes(p_platform text, p_build int, p_status text 'all'\|'open'\|'resolved'\|'regressed', p_limit int ≤ 500)` | `{groups:[{signature, kind, reports, occurrences, platforms[], builds[], devices, accounts, first_seen, last_seen, message, app_version, status, resolved_build, resolved_at, regressed_at}], platforms[], builds[], totals:{groups, open, regressed, reports_24h}}`; aantallen over de rapporten die aan het filter voldoen, nieuwste eerst |
| `bingr_admin_crash_detail(p_signature, p_platform, p_build, p_limit ≤ 100)` | `{group:{…}, reports:[{id, created_at, occurred_at, platform, kind, app_version, build, os_version, device_model, message, stack, count, signed_in}]}` of `null` |
| `bingr_admin_crash_resolve(p_signature, p_build int \| null)` | nieuwe status (`resolved` / `open`), `null` = onbekende groep; build ≤ 0 = fout 22023 |

**Pushmelding voor het beheer:** bij een nieuwe groep of een groep die terugkomt (soort `crash`, pref `crashes`,
`bingrbeheer://crashes`; zie docs/PUSH.md).

**Wat de apps verzamelen:** Apple: MetricKit (`MXCrashDiagnostic`, `MXHangDiagnostic`) en een eigen handler voor
`NSException`, versturen bij de volgende start. Android: `Thread.setDefaultUncaughtExceptionHandler` (opslaan, versturen bij
de volgende start) en ANR's/native crashes via `ApplicationExitInfo` (API 30+). Web (webspeler): `window.onerror` en
`unhandledrejection`, ontdubbeld op `signature`, max. 10 per sessie.

### 4. Tests

`deno test supabase/functions/device-auth/crash_test.ts supabase/functions/device-auth/limits_test.ts` en
`supabase/functions/push/beheer_test.ts` (crashmeldingen); in SQL `supabase/tests/crash_test.sh` (groepen, opgelost en
teruggekomen, filters, details, pushclaim, grenzen in de tabel, opschonen na 90 dagen, rechten). Alle in de workflow Backend
en blokkerend voor de deploy.

## Build 172: Sport (wedstrijden uit de tv-gids, belletje bij de aftrap)

Tabblad **Sport** in alle apps met live tv (iPhone, iPad, Mac, Apple TV, Android, Android TV en de webspeler). De
wedstrijden komen uit de EPG van de servers van het account, niet uit een externe dienst. De herkenning is pure logica,
gelijk op alle platforms (Apple `Shared/Sport/Build173.swift`, Android `Build173Logic.kt`, web `web/js/sportlogic.js`),
met gedeelde testgevallen in `docs/sport_cases.json`.

### 1. Herkennen (lokaal, geen serverwijziging)

- **Zenders:** categorie die op sport lijkt (woorden `sport`, `sports`, `voetbal`, `football`, `soccer`, `f1`, `motorsport`,
  `tennis`, `darts`, `golf`, `nba`, `nfl`, `nhl`, `ufc`, `boxing`, `dazn`, `espn`, `eurosport`, `viaplay`, `bein`, `supersport`,
  ook met cijfers erachter zoals `sport1`; en `ziggo sport`, `sky sports`, `tnt sports`, `canal+ sport`, `arena sport`),
  of een `EVENTS`/`event`/`PPV`-categorie, of een **favoriete zender** waarvan de naam op sport lijkt. Radiozenders niet.
  De bibliotheek is al gefilterd: verborgen zenders en categorieën (build 171) en de regels van het kinderprofiel gelden.
- **Wedstrijd:** de titel is een duel (`A - B`, `A – B`, `A vs B`, `A vs. B`, `A v B`; twee kanten met ≥ 2 letters, hooguit
  4 woorden, geen woorden als journaal/weer/nieuws/deel/aflevering) of een bekend evenement (Grand Prix/GP, F1, MotoGP,
  kwalificatie/qualifying; race/sprint/training alleen met F1-context; darts/PDC; ATP/WTA/Grand Slams; Tour de …, Giro,
  Vuelta, klassiekers; UFC/boksen/MMA). Motorsport en wielrennen zijn nooit een duel.
- **Uitgesloten:** `(R)`, herh(aling), replay, samenvatting, highlights, studio, voor-/nabeschouwing, magazine; een duel
  korter dan 20 minuten (evenementen mogen korter).
- **Competitie en sport:** eerst de tabel met competities in titel en beschrijving, dan het evenement, dan de tabel in
  zendernaam en categorie, dan trefwoorden; onbekend = `other` (Overig). Sport-id's: `football`, `motorsport`, `tennis`,
  `darts`, `cycling`, `basketball`, `icehockey`, `americanfootball`, `combat`, `golf`, `other`.
- **Teams:** opgeschoond (zonder voorvoegsels als `NL:`/`|NL|`, haakjes, LIVE, kwaliteit en tijden); initialen (3 tekens)
  en een kleur uit 12 kleuren (FNV-1a van de teamsleutel). Teamsleutel = kleine letters zonder accenten, alleen letters en
  cijfers, zonder clubaffixen (`fc`, `sc`, `sv`, …): `FC Twente` = `Twente`.
- **Ontdubbelen:** zelfde teams (volgorde maakt niet uit) of zelfde evenementtitel, aftrap hooguit 15 minuten verschil =
  één wedstrijd met meerdere zenders. Volgorde van de zenders: favoriete zender, dan kwaliteit (4K > FHD > HD/onbekend >
  SD), dan de gids. Live = nu bezig volgens de gids (voortgang uit start/einde).
- **Sleutel per wedstrijd** (`matchKey`): duel `sport:<teamsleutel a>~<teamsleutel b>:<jjjjmmdd>` (teams alfabetisch,
  UTC-datum van de aftrap), evenement `sport:<titel als letters/cijfers>:<jjjjmmdduumm>` (UTC, minuten afgerond op 00/30).

### 2. Het belletje = een gewone herinnering (state-section `reminders`)

Een belletje bij een wedstrijd is een item in `reminders` (zie "Herinneringen per profiel"), met optionele velden:

```json
{ "id": "sport:ajax~psv:20261121", "playlistID": "…", "channelID": "…", "channelName": "ESPN 1 FHD",
  "title": "Ajax - PSV", "start": "2026-11-21T19:30:00Z", "at": "…",
  "leadMin": 5, "competition": "Eredivisie", "matchKey": "sport:ajax~psv:20261121", "auto": true }
```

- **`id`**: de `matchKey` (hoofdprofiel), bij een ander profiel `p:<profiel-id>:<matchKey>`. Eén herinnering per
  wedstrijd per profiel, op de beste zender; zo komen er geen dubbele.
- **`leadMin`**: `0` (bij de start), `5` (standaard) of `15` minuten vóór `start`. Andere waarden = 5. Zonder `leadMin`
  (gewone herinnering) blijft het 2 minuten.
- **`competition`** (optioneel): voor de tekst. **`matchKey`**: maakt het een sportherinnering. **`auto`**: automatisch gezet
  (favoriet team of competitie).
- Apps die deze velden niet kennen, laten ze bij het herschrijven weg; dan wordt het een gewone herinnering (2 minuten).
- **Tekst** (melding, banner, push): titel `"<titel> begint over <n> minuten"` / `"<titel> begint nu"` (EN `"<title> starts in
  <n> minutes"` / `"<title> starts now"`), met de profielnaam ervoor zoals bij gewone herinneringen; tweede regel
  `"<competitie> · <zender>. Tik om live te kijken."` (EN `"… Tap to watch live."`). Tikken = de zender live (`bingr://live`,
  zoals bij een gewone herinnering).
- **Standaardmoment:** Instellingen > Meldingen (alleen op het apparaat, `sport.lead`), per herinnering te wijzigen.
- **Apple TV, Android TV:** banner in de app op het gekozen moment. **iPhone, iPad, Mac, Android, webspeler:** push van de
  server, zonder push een lokale melding op het gekozen moment.

### 3. Mijn teams en competities (`profile.<id>`)

Drie sets per profiel, met hetzelfde patroon als `hiddenCategories`/`hiddenChannels` (`[{id, at}]`, verwijderd als
`{id, removed:true, at}` en in `removed.<veld>`):

| veld | sleutel |
|---|---|
| `favoriteTeams` | de teamnaam zoals getoond (`"FC Twente"`); vergelijken op teamsleutel |
| `favoriteCompetitions` | competitie-id uit de tabel (`eredivisie`, `champions-league`, `premier-league`, `formula-1`, `atp`, …) |
| `sportMuted` | `matchKey` van een wedstrijd waarvan de gebruiker het belletje uitzette; opgeruimd na 2 dagen (datum in de sleutel) |

- Het apparaat dat de EPG ververst, zet voor het actieve profiel automatisch een belletje (`auto: true`, standaardmoment)
  bij elke wedstrijd van een favoriet team of een favoriete competitie in de komende 7 dagen, als er voor die `matchKey`
  nog geen herinnering is en hij niet in `sportMuted` staat.
- Belletje uitzetten → `matchKey` in `sportMuted` (komt niet terug); weer aanzetten → eruit.

### 4. Server (functie `push`)

De cron van `push` leest `leadMin`, `competition` en `matchKey`: een sportherinnering gaat `leadMin` minuten vóór de start
(bij `0`: vanaf de start tot 2 minuten erna), met de sporttekst hierboven in de taal van het apparaat (11 talen). Gewone
herinneringen blijven 2 minuten vooraf. Sleutel `reminder:<account>:<id>` (ongewijzigd). Tests in
`supabase/functions/push/push_test.ts`.

## Build 176 (versie 1.0.8): autoplay, vergrendelen, momenten, Binnenkort, zoeken in de gids, data besparen

Gedeeld contract voor Apple, Android en de webspeler. Alles is **compatibel met oudere apps**: alleen nieuwe velden in
`profile.<id>` en optionele velden in `reminders`; oudere apps laten onbekende sleutels staan (zie "Build 171"). Pure logica
gelijk op alle platforms (Apple `Shared/Build176.swift`, Android `Build176Logic.kt`, web `web/js/build176.js`) met
gedeelde testgevallen in **`docs/build176_cases.json`** (kopieën in bingr-android en bingr-website, niet los aanpassen).

### 1. Automatisch volgende aflevering (`profile.<id>.autoplayNext`)

```json
{ "autoplayNext": { "value": false, "at": "ISO-8601" } }
```

- Eén waarde per profiel; de nieuwste `at` wint (niet per veld samenvoegen). Ontbreekt het veld: **aan**, behalve in een
  kinderprofiel (`kids: true`): **uit**. Instellen in Instellingen > Afspelen (voor het actieve profiel).
- **Regel** (`autoplay` in de testgevallen): `start = (value ?? !kids) && !stillWatchingDue`. De aftelknop "Volgende
  aflevering" blijft altijd zichtbaar (als er een volgende is); bij uit telt hij niet af en start hij niet vanzelf (tikken
  start wel). Komt "Kijk je nog?" (build 171), dan gaat die voor en start er niets vanzelf.

### 2. Vergrendelen met pincode (`lockedChannels`, `lockedTitles`)

Twee sets per profiel, zelfde vorm en sleutels als `hiddenChannels` en `blockedTitles` (build 171: `[{id, at}]`,
verwijderingen in `removed.<veld>` of als `{id, removed:true, at}`):

| veld | sleutel |
|---|---|
| `lockedChannels` | `"<server-id kleine letters>\|<stream-id>"` |
| `lockedTitles` | `"<server-id kleine letters>\|movie:<id>"` / `"<server-id kleine letters>\|series:<id>"` |

- **Vergrendelen**: lange druk/Meer-menu op een zender, film of serie: "Vergrendelen met pincode" / "Lock with PIN".
  Alleen als het **hoofdprofiel een pincode** heeft (anders de melding "Stel eerst een pincode in voor het hoofdprofiel" /
  "Set a PIN for the main profile first"). In een kinderprofiel mag vergrendelen zonder pincode; **ontgrendelen**
  ("Ontgrendelen" / "Unlock", en uit de lijst halen) vraagt altijd de pincode van het hoofdprofiel.
- **Openen** van een vergrendelde zender of titel (afspelen, detailpagina, zappen, Verder kijken, herinnering, deeplink)
  vraagt de pincode van het hoofdprofiel (bestaande PIN-flow). Na de juiste pincode is **dat item** 4 uur open **op dit
  apparaat** (lokaal, niet gesynct: `unlocked[<sleutel>] = tijd`). Zappen naar een vergrendelde zender = eerst de pincode;
  Annuleren = blijven op de huidige zender.
- **Regel** (`lock` in de testgevallen): `ask = locked && hasMainPin && !(unlockedAt != null && now - unlockedAt < 14400)`.
  Heeft het hoofdprofiel (niet meer) een pincode, dan opent alles gewoon (vergrendelen kan dan ook niet).
- Vergrendelde items blijven **zichtbaar** (met een slotje op poster/zender), het voorbeeld (live preview, trailer) speelt
  niet en de EPG-tekst van een vergrendelde zender blijft zichtbaar.
- **Overzicht**: Instellingen > Profiel > "Vergrendeld" / "Locked" (zoals Verborgen zenders), per item ontgrendelen (pincode).

### 3. Momenten bewaren (`profile.<id>.bookmarks`): vervallen sinds build 178

Momenten bewaren is in **build 178** (versie 1.0.8) op alle platforms (Apple, Android, webspeler) weer weggehaald: geen
knop of menu-item "Moment bewaren" in de speler, geen rij "Momenten" op de detailpagina, in Mijn lijst / Mijn Bingr of op
Home, en geen toets B meer in de webspeler.

- De sleutel **`bookmarks`** in `profile.<id>` wordt sinds build 178 **genegeerd**: niet meer gelezen en niet meer
  geschreven, maar ook **niet gewist**. Hij blijft als onbekende sleutel ongewijzigd staan (zoals altijd, zie "Build 171"),
  zodat apps van build 176 en 177 hun momenten houden.
- De oude vorm, ter informatie: `{ "bookmarks": [ { "id": "<server-id kleine letters>|<key>@<t>", "playlistID", "key",
  "title", "t", "at" }, { "id", "removed": true, "at" } ] }` (per `id` de nieuwste `at`, max. 200 per profiel).
- De testgevallen `bookmarks` en `bookmarkID` zijn uit `docs/build176_cases.json` (en de kopieën) gehaald.

### 4. Binnenkort / Nieuw en populair: herinnering op de releasedatum (`reminders`)

Het belletje bij een titel is een gewoon item in `reminders` (zie "Herinneringen per profiel" en "Build 172"), met extra
velden. Oudere apps lezen het als gewone herinnering (daarom zijn `playlistID` en `channelID` gevuld):

```json
{ "id": "release:movie:550", "kind": "release", "tmdb": 550, "mediaType": "movie", "season": null,
  "playlistID": "<server-id van het hoofdprofiel, anders 00000000-0000-0000-0000-000000000000>",
  "channelID": "release:movie:550", "channelName": "Bingr", "title": "Fight Club",
  "start": "2026-12-04T08:00:00Z", "at": "ISO-8601" }
```

- **`id`** = `release:<movie|tv>:<tmdb-id>` (serie met nieuw seizoen: `release:tv:<tmdb-id>:s<seizoen>`); bij een ander
  profiel dan het hoofdprofiel `p:<profiel-id kleine letters>:` ervoor (zoals altijd). `channelID` = dezelfde sleutel zonder
  profiel. `season` alleen bij een nieuw seizoen.
- **`start`** = de releasedatum (TMDB, regio van de app) om **09:00 lokale tijd** van het apparaat dat het belletje zet,
  als UTC ISO-8601. De melding komt **op** `start` (niet 2 minuten ervoor). Na `start` + 1 uur ruimt de gewone regel hem op.
- **Tekst**: titel "Nu te zien: %@" / "Out now: %@" (met de profielnaam ervoor als er meer profielen zijn, zoals altijd);
  tweede regel "Vandaag verschenen. Tik om te bekijken." / "Released today. Tap to view." Tikken = de detailpagina via
  de bestaande titel-link (`bingr://title?type=<movie|tv>&id=<tmdb-id>&q=<titel>`, zie build 120): staat de titel op een server van het account (bestaande TMDB-matching),
  dan die titel, anders de TMDB-detailpagina met Mijn lijst.
- **Apple TV, Android TV**: banner in de app; **iPhone, iPad, Mac, Android, webspeler**: push van de server (functie `push`,
  zie "Server" hieronder), zonder push een lokale melding op `start`.
- **Let op, twee soorten "release"**: `kind: "release"` hier is een veld van het item in `reminders`. De push die eruit
  komt heeft `data.kind = "reminder"` met `deeplink` `bingr://title?…`, nooit `data.kind = "release"` (dat is de melding
  van een nieuwe app-versie met een link naar de changelog, zie PUSH.md). Apps beslissen bij het tikken op de deeplink.
- **Server**: de functie `push` kent `kind: "release"` vanaf branch `build-176-server` (PR #2) (PR, pas na akkoord naar `main`): melding op
  `start`, tekst en link zoals hierboven. Zonder die wijziging stuurt de server 2 minuten vóór `start` een gewone
  herinnering ("Bingr": "<titel> begint om 09:00"), wat acceptabel is.
- **"Nu beschikbaar"**: staat een titel uit Binnenkort al op een server van het account (TMDB-id, anders titel + jaar,
  zoals "Nieuw op Bingr"), dan het label "Nu beschikbaar" / "Available now" en geen belletje maar afspelen.
- **Pagina "Nieuw en populair"** / "New & Popular" (rij op Home + eigen pagina): drie secties via de bestaande TMDB-route
  (zonder eigen sleutel in de app): "Binnenkort" (`/movie/upcoming` regio), "Nieuwe seizoenen" (series uit Mijn lijst en
  Verder kijken met een `next_episode_to_air` of een seizoen dat in de komende 60 dagen begint), "Populair" (`/trending/all/week`).
  Kinderprofiel: alleen titels met een toegestane leeftijd (bestaande regels), geen Populair zonder leeftijd.

### 5. Zoeken in programmabeschrijvingen (lokaal)

- Zoeken en de zoekfunctie van de tv-gids doorzoeken ook de **beschrijvingen** van de EPG (programma's die nog niet
  voorbij zijn, tot 7 dagen vooruit), in een aparte sectie "In de tv-gids" / "In the TV guide", na de gewone resultaten.
- **Regel** (`epgSearch` in de testgevallen): tekst normaliseren = kleine letters, zonder accenten (NFD, combinerende tekens
  weg), alles wat geen letter of cijfer is wordt een spatie. Zoekterm in woorden (≥ 2 tekens na normaliseren; minder dan
  3 tekens in totaal = niet zoeken). Een programma past als **elk** woord voorkomt (als deel van een woord) in titel +
  beschrijving. `field` = `"title"` als alle woorden in de titel staan, anders `"description"`. **Markeren**: het eerste
  woord van de zoekterm dat in de beschrijving staat, als het originele stuk tekst (`highlight`); bij `field = "title"`
  de titel markeren. Normaliseer per teken (één genormaliseerd teken per origineel teken), dan is de plek in de
  genormaliseerde tekst ook de plek in de originele tekst.
- Volgorde: `title` vóór `description`, dan starttijd; max. 100 resultaten; één resultaat per (zender, start).
- Op de achtergrond met een index (genormaliseerde tekst per programma, opnieuw bij een nieuwe EPG), zoeken pas na
  250 ms stilte; de UI blijft vlot bij 50.000 programma's. Kinderprofiel, verborgen en vergrendelde zenders volgen de
  bestaande regels (verborgen: niet tonen; vergrendeld: wel tonen, pincode bij openen).

### 6. Data besparen op mobiel netwerk (per apparaat, geen sync)

Instellingen > Afspelen: "Op mobiel netwerk" / "On cellular": **Automatisch** (`auto`, standaard) / **Data besparen**
(`saver`) / **Hoogste kwaliteit** (`max`). Lokale sleutel `dataMode`.

- **Regel** (`dataMode` in de testgevallen): `saver = net == "cellular" && (mode == "saver" || (mode == "auto" && constrained))`,
  met `constrained` = systeem-databesparing (iOS Modus voor weinig data / `isConstrained`, Android Databesparing,
  web `navigator.connection.saveData`). `net` = `wifi` / `cellular` / `unknown` (`unknown` = als wifi; web: `navigator.connection.type`
  of `effectiveType` in `slow-2g`/`2g`/`3g` = `cellular`). Wifi en bekabeld: nooit `saver`.
- Bij `saver`: max. **1.500.000 bit/s** (`preferredPeakBitRate` / Media3 `setMaxVideoBitrate` / hls.js-niveau),
  **geen live voorbeeld** (zender-preview), **geen trailer-autoplay** en **geen voorvertoning op posters**.
- **Variant kiezen** (`variant` in de testgevallen) uit een HLS-master `[{bandwidth, height}]`: bij `saver` de variant
  met de hoogste `bandwidth` waarvoor `bandwidth ≤ 1500000` en (`height` ontbreekt of `≤ 576`); is er geen, dan die met de
  laagste `bandwidth`. Zonder `saver`: geen keuze (`null`, de speler kiest zelf).

### 7. Voorvertoning op een titel (per apparaat, geen sync)

Instellingen > Afspelen: "Voorvertoning" / "Previews" (lokaal `posterPreview`, standaard aan). Na **2 s** focus (tv) of
hover (web/desktop) op een poster, of in de hero op de telefoon/tablet, speelt de trailer (YouTube/TMDB, nooit de
IPTV-stream) **zonder geluid** in de kaart of de hero. Niet bij `saver` (punt 6), niet bij een vergrendelde titel,
niet in een kinderprofiel als de titel geen toegestane leeftijd heeft. Telt niet als stream.

### 8. Helpcentrum

Instellingen > Hulp ("Helpcentrum" / "Help centre") opent `https://support.bingr.online/hulp/` (de supportsite heeft geen
index/JSON; daarom de startpagina, die de artikelen toont): iOS/iPadOS `SFSafariViewController`, Mac de browser,
Android Custom Tabs, web een nieuw venster; **tvOS en Android TV**: een QR-code met die link.

## Build 179 (versie 1.0.8): vanzelf verversen, Live Activity, andere speler, zappen, Sport-scores, beoordelingen, Voor jou, sorteren, opruimen en WebDAV

Gedeeld contract voor Apple, Android en de webspeler. Alles is **compatibel met oudere apps**: alleen nieuwe sleutels in
`profile.<id>`, een nieuwe `kind` in de bronnenlijst en nieuwe server-functies; oudere apps laten onbekende sleutels en
bronnen staan (zie "Build 171" en `SourceSync`: onbekende `kind` onaangeroerd terugsturen). Pure logica gelijk op alle
platforms (Apple `Shared/**/Build179*.swift`, Android `Build179Logic.kt`, web `web/js/build179.js`) met gedeelde
testgevallen in **`docs/build179_cases.json`** (kopieën in bingr-android en bingr-website, niet los aanpassen; de sleutel
per regel staat hieronder tussen haakjes). Ideeën zijn zelf nagebouwd: er is **geen** code, tekst of afbeelding uit Lume
(AGPL) gebruikt.

Normaliseren (`norm`) betekent overal hieronder: zoals build 176 `epgSearch` (kleine letters, NFD zonder combinerende
tekens, alles wat geen letter of cijfer is wordt een spatie). `teamKey` is die van build 172 (`Sport173.teamKey`).

### 1. Gids en servers vanzelf verversen (per apparaat, geen sync)

Instellingen > Servers bijwerken (bij "Servers laden bij openen" van build 145, die blijft):

| instelling (lokale sleutel) | waarden | standaard |
|---|---|---|
| "Zenders, films en series verversen" / "Refresh channels, movies and series" (`refresh.catalog`) | `6h` Elke 6 uur / `daily` Dagelijks / `3d` Elke 3 dagen / `weekly` Wekelijks / `manual` Alleen handmatig | `daily` |
| "Tv-gids verversen" / "Refresh TV guide" (`refresh.epg`) | `6h` Elke 6 uur / `12h` Elke 12 uur / `daily` Dagelijks | `6h` |
| "Ook via mobiel netwerk" / "Also on cellular" (`refresh.cellular`, alleen telefoon/tablet) | aan/uit | uit |

- Per server bewaart het apparaat de tijd van de laatste **geslaagde volledige** verversing (ook handmatig, ook bij de
  eerste keer laden) en van de laatste geslaagde **gidsverversing**. Een volledige verversing haalt de gids ook op.
- **Regel** (`refresh`): `full = due(catalog, lastFull)`, `epg = due(epg, max(lastEpg, lastFull))`, met
  `due(i, last) = i != manual && (last == null || now - last >= i || last - now > 3600)` (klok teruggezet = opnieuw).
  Uitkomst `full` > `epg` > `none`; is het `full` of `epg` en geldt Data besparen (build 176 `dataMode` = `saver`)
  zonder `refresh.cellular`, dan `blocked` (niets doen, later opnieuw kijken). Onbekende waarden = de standaard.
- **Wanneer kijken**: bij openen van de app (na de profielkeuze, op het hoofdscherm), bij terugkeer naar de voorgrond en
  elke 15 minuten zolang de app open is; per server, de open server eerst. Nooit tijdens het afspelen (wachten), nooit
  in "Wie kijkt er?" of op een pincodescherm; één verversing tegelijk (gaat niet door een handmatige heen).
  Een automatische verversing vervangt die keer de vraag "Servers bijwerken?" (build 145).
- **Op de achtergrond**: iOS/iPadOS `BGAppRefreshTask` (`nl.lrvdlinden.bingr.refresh`, gids) en `BGProcessingTask`
  (`nl.lrvdlinden.bingr.refresh.full`, met netwerk, volledige verversing), volgende keer ingepland op het eerstvolgende
  moment dat iets `due` wordt; tvOS/macOS alleen bij openen/voorgrond. Android WorkManager (periodiek, netwerk vereist,
  onbeperkt netwerk als `refresh.cellular` uit staat). Web: bij openen en `visibilitychange` naar zichtbaar.
- **Weergave**: in de bestaande vernieuw-weergave (het "Bijwerken"-pilletje en de voortgang "Server x van y"), niet
  blokkerend; de lijst blijft bruikbaar. Een gids-alleen verversing ververst alleen `epg` (geen catalogus).
- De oude gesyncte `refreshInterval` (vervallen in build 145) blijft vervallen; dit is een nieuwe lokale instelling.

### 2. Live Activity voor live tv (iOS/iPadOS) en de mediasessie (Android)

- **iOS/iPadOS** (16.2+; Dynamic Island, vergrendelscherm, en CarPlay/Watch compact zoals de radio van build 174/175):
  zendernaam, logo, het programma van nu met voortgang (begin/einde, het systeem tekent de balk zelf) en wat er daarna
  komt; knoppen Pauze/Afspelen (App Intent, alleen zolang de app de speler heeft). Lokaal, **zonder push**: bijwerken bij
  zappen en op de programmawissel (timer op het einde van het programma), stoppen bij sluiten van de speler (ook bij
  een fout of stoppen op een ander apparaat). Niet bij voorbeelden, Multiview, radio (die heeft zijn eigen activiteit)
  en niet voor films/series.
- Instelling "Live Activity bij live tv" / "Live Activity for live TV" (lokaal `liveActivity.tv`, standaard aan) in
  Instellingen > Afspelen.
- **Android**: geen Live Activity; de mediasessie-notificatie toont bij live tv de zender als titel, "Nu: …" en
  "Straks: …" (als die er nog niet was). Web/tvOS/macOS: niets.

### 3. Automatisch een andere speler proberen

Engines: Apple `apple`/`vlc` (AVPlayer, VLCKit), Android `exo`/`vlc`, web `hls`/`mpegts`/`native`. **Nooit** een
externe app.

- **Volgorde** = de spelerinstelling: gekozen engine eerst, dan de andere; bij Automatisch de engine die het platform
  voor dit adres kiest eerst. Is er voor deze stream een engine **onthouden**, dan begint die (`engineFirst`).
- **Wisselen** (`engineSwitch`): `!switched && ((error && played < 10) || (!firstFrame && sinceStart >= 10) ||
  (firstFrame && stalled >= 10 && played < 30))` (seconden; `played` = echt afgespeeld, `stalled` = nu aan één stuk aan
  het bufferen). Eén keer per stream (per start, ook na zappen opnieuw één keer); de volgende engine is de eerste in de
  volgorde die niet de huidige is (`engineNext`). Daarna gaat het bestaande herstel verder (stille nieuwe poging,
  andere bron, foutmelding met Opnieuw / Andere bron / Andere speler).
- **Melding**: kort "Andere speler geprobeerd" / "Tried another player" (de bestaande korte melding in de speler).
- **Onthouden** (`engineMemo`, lokaal per apparaat, niet gesynct; `player.engineMemo`, max. 500, ouder dan 60 dagen weg):
  speelt de stream uiteindelijk (eerste beeld), dan wordt de engine die speelt onthouden; lukt ook de andere niet, dan
  wordt het onthouden gewist. Sleutel: live `"<server-id kleine letters>|<stream-id>"`, film
  `"<server-id kleine letters>|movie:<id>"`, aflevering `"<server-id kleine letters>|episode:<id>"`.
- Niet bij: gedownloade bestanden, adressen die maar één engine kan openen (bijv. `smb://`, `.movpkg`), Chromecast/
  AirPlay-overdracht, voorbeelden en Multiview.

### 5. Zappen-lijst uitbreiden

- In de zaplijst van de speler (build 173) boven de zenders: tabs **Alle** + **Favorieten** (als er favorieten zijn) +
  de categorieën in volgorde van eerste voorkomen (`zapCategories`), en een zoekveld (telefoon/tablet/Mac/web: tekstveld;
  tvOS en Android TV: knop "Zoeken" met het systeemtoetsenbord). Openen staat op de categorie van de zender die speelt.
- **Zoeken** (`zapSearch`): alleen cijfers = zendernummer (geen zender met dat nummer: de cijfers in de naam zonder
  spaties); anders genormaliseerd, elk woord (≥ 2 tekens of een getal) moet als deel in de genormaliseerde naam staan.
- Verborgen zenders en het kinderprofiel: zoals nu al gefilterd (niet in de lijst); vergrendelde zenders staan erin met
  een slotje en vragen de pincode bij kiezen (build 176).
- **tvOS openen**: bediening verborgen, live, **niet achter live** (geen timeshift/pauze): **klik links** op de ring opent
  de zaplijst. Achter live blijft links −10 s (build 176); vegen blijft voor de tijdbalk (build 169), dus geen veeg.
  Android TV: links (D-pad) met verborgen bediening bij live, zelfde voorwaarde. Telefoon/tablet/web: de knop Zappen.

### 7. Live scores en standen in Sport (ESPN)

- Bron: `https://site.api.espn.com/apis/site/v2/sports/<sport>/<league>/scoreboard?dates=<YYYYMMDD>` en
  `https://site.api.espn.com/apis/v2/sports/<sport>/<league>/standings` (geen sleutel). Competitie (id van build 172) →
  ESPN: `eredivisie` soccer/ned.1, `kkd` soccer/ned.2, `knvb-beker` soccer/ned.cup, `champions-league`
  soccer/uefa.champions, `europa-league` soccer/uefa.europa, `conference-league` soccer/uefa.europa.conf,
  `premier-league` soccer/eng.1, `laliga` soccer/esp.1, `serie-a` soccer/ita.1, `bundesliga` soccer/ger.1, `ligue-1`
  soccer/fra.1, `jupiler-pro-league` soccer/bel.1, `nba` basketball/nba, `nfl` football/nfl, `nhl` hockey/nhl. Andere
  competities: geen scores.
- **Koppelen** aan een wedstrijd uit de gids (`espnLink`, `teamEq`): beide teams (ook omgedraaid) en aftrap ≤ 900 s
  verschil, de dichtstbijzijnde. Team gelijk: `teamKey` gelijk, of de kortste (≥ 3 tekens) is het begin van de langste,
  of de kortste (≥ 5 tekens) staat in de langste; vergelijk met alle ESPN-namen (`displayName`, `shortDisplayName`,
  `name`, `location`, `abbreviation`).
- **Tekst** (`scoreText`): `state` = `status.type.state`; `in`: "2–1 · 67'" (`status.displayClock`), `post`: "2–1" met
  het label "Afgelopen" / "Full time", `pre`: geen score. Op de kaarten bij Nu live en Afgelopen; in de wedstrijdmelding
  (build 172) de stand als die er is.
- Wedstrijden van gevolgde competities/teams die de gids niet heeft: wel tonen, met "Niet in je gids" / "Not in your
  guide" (zonder afspeelknop).
- **Standen**: per competitie in het wedstrijdblad / een tab "Stand" / "Standings" (positie, team, gespeeld, punten).
- **Cache**: scores 60 s, standen 1 uur; bij Data besparen (176 `saver`) scores 300 s en geen verversing op de
  achtergrond. Fouten stil (dan zonder scores). Web: alleen als ESPN CORS toestaat, anders zonder scores (niet via een
  eigen proxy).

### 8. Kaarten in de kleuren van het team

- **Regel** (`teamColor`, `contrast`): kandidaten in volgorde: ESPN `team.color`, `team.alternateColor`, de gemiddelde
  kleur van het logo (alleen niet-transparante pixels); ongeldige hex overslaan. De eerste met contrast ≥ 4.5 met wit
  (WCAG 2.1: `(1.05)/(L + 0.05)`, `L` = relatieve luminantie met sRGB-linearisatie) wint. Geen enkele: de eerste
  kandidaat donkerder maken met factor `1 − 0.1·k` (k = 1…9, elk kanaal `round(v·f)`) tot ≥ 4.5; anders `000000`.
  Geen kandidaten: de bestaande vaste kleur (`Sport173.color`). Tekst op de kaart is altijd wit.

### 9. Meer beoordelingen (MDBList via de server)

Server-functie **`ratings`** (`supabase/functions/ratings`, `verify_jwt` aan, device-auth zoals de andere functies:
`apikey` + `Authorization: Bearer <access_token>`). De MDBList-sleutel staat alleen als function-secret
`MDBLIST_API_KEY` (nooit in een repo, app of log).

| Request (POST JSON) | Antwoord 200 |
|---|---|
| `{ "type": "movie" \| "show", "tmdb": 550 }` of `{ "imdb": "tt0137523" }` | `{ "ok": true, "ratings": [ { "source": "imdb", "value": 8.8, "votes": 2300000 }, … ], "cached": true\|false }` |

- `source` ∈ `imdb`, `tmdb`, `tomatoes` (critici, %), `tomatoesaudience` (%), `metacritic` (0–100), `letterboxd` (0–5),
  `trakt` (%). Bronnen zonder waarde ontbreken. Cache op de server 7 dagen (tabel `ratings_cache`, sleutel
  `movie:<tmdb>`/`show:<tmdb>`/`imdb:<id>`), max. 120 aanvragen per minuut per account (429 `{ "error": "rate_limited" }`).
- Zonder secret of bij een MDBList-fout: 200 `{ "ok": false, "error": "unavailable" }`; de app toont dan alleen wat er
  al was (TMDB/IMDb uit de bestaande metadata).
- **Tekst** (`ratingText`): `imdb`, `tmdb`, `letterboxd` één decimaal; `tomatoes`, `tomatoesaudience`, `trakt` als
  percentage; `metacritic` als geheel getal; onbekende bron of geen waarde = niet tonen. Op de detailpagina één rij met
  korte namen + score: "IMDb 8.8 · RT 92% · Publiek 85% (Audience) · MC 66 · Letterboxd 4.3 · Trakt 86% · TMDB 8.4".
  App-cache 7 dagen per titel.

### 10. Intro en samenvatting overslaan via IntroDB

Server-functie **`introdb`** (zelfde aanroep als `ratings`; een eventuele sleutel alleen als function-secret):

| Request | Antwoord 200 |
|---|---|
| `{ "tmdb": 1396, "imdb": "tt0903747", "season": 1, "episode": 2 }` (`imdb` optioneel) | `{ "ok": true, "intro": { "start": 12.5, "end": 75.0 } \| null, "recap": {…} \| null, "credits": { "start": 2580.0 } \| null }` |

- Tijden in seconden vanaf het begin van de aflevering; `ok: false` (`unavailable`/`not_found`) = de bestaande detectie
  (build 52 intro-markeringen) gebruiken. Cache: server 30 dagen, app per aflevering 30 dagen (`not_found` 1 dag). De
  bestaande knoppen "Intro overslaan" / "Samenvatting overslaan" gebruiken deze tijden eerst.
- Build 186: zonder `tmdb` ook `{ "title": "Breaking Bad", "year": 2008, "imdb": "tt0903747", "season": 1, "episode": 2 }`
  (`title` = serietitel uit de bibliotheek, mag een ruwe IPTV-titel zijn; `year` en `imdb` optioneel; `title` of `imdb`
  verplicht). De server zoekt dan het TMDB-id van de serie (TMDB `/find/{imdb}` → `tv_results`, anders `/search/tv`
  met de opgeschoonde titel en het jaar, daarna zonder jaar; function-secret `BINGR_TMDB_API_KEY`) en bewaart het in
  `ratings_cache` onder `introdb-show:<genormaliseerde titel>:<jaar>` (gevonden 30 dagen, niet gevonden 1 dag).
  Daarna zoals hierboven. Geen geldige invoer = 400 `bad_request`. Heeft IntroDB tijden voor de intro of de samenvatting,
  dan tonen de apps "Intro hier markeren" niet.

### 11. "Voor jou" met duim omhoog/omlaag (`profile.<id>.ratings`)

```json
{ "ratings": [ { "key": "tmdb:movie:550", "value": 1, "at": "ISO-8601" }, { "key": "tmdb:tv:1396", "value": -1, "at": "…" },
               { "key": "tmdb:movie:13", "value": 0, "at": "…" } ] }
```

- `key`: `tmdb:movie:<id>` / `tmdb:tv:<id>`; zonder TMDB-id `"<server-id kleine letters>|movie:<id>"` /
  `"…|series:<id>"`. `value` 1 = duim omhoog, −1 = omlaag, **0 = weggehaald** (blijft als tombstone, 90 dagen). Per
  `key` de nieuwste `at` (zoals de sets van build 171). Max. 2000 per profiel (oudste tombstones eerst weg).
- Op de detailpagina (en in Meer op de telefoon) duim omhoog/omlaag; nog eens tikken = weghalen.
- **Rij "Voor jou" / "For you"** op Home (uit te zetten: Instellingen > Startscherm, lokaal `home.forYou`, standaard aan),
  op het apparaat berekend (`forYou`): genregewicht +2 per duim omhoog, +1 per bekeken titel (zonder duim), −2 per duim
  omlaag; castgewicht +1 per persoon (top 5) van een titel met duim omhoog; score = som genregewichten + som castgewichten
  (top 5) + 3 × (aantal keer in de TMDB-aanbevelingen van titels met duim omhoog) + 1 × (idem van bekeken titels).
  Alleen titels die op je servers staan, niet bekeken, zonder duim, niet geblokkeerd of verborgen; alleen score > 0;
  volgorde score ↓, beoordeling ↓, genormaliseerde titel ↑; max. 30. Kinderprofiel: alleen toegestane titels.

### 12. Sorteren per categorie (`profile.<id>.categorySort`)

```json
{ "categorySort": { "<sleutel>": { "value": "name", "at": "ISO-8601" } } }
```

- Sleutel (`sortKey`): `"<server-id kleine letters>|<movie|series>|<categorienaam>"`; voor de lijsten over alle servers
  (build 128) `"*|<movie|series>|<categorienaam>"`. Per sleutel de nieuwste `at` (`sortMerge`); terug naar Standaard =
  `value: "server"` (blijft staan).
- Waarden (`sort`): `server` Standaard (volgorde van de server), `name` Naam A–Z (genormaliseerd, zonder lidwoord
  vooraan: "the ", "de ", "het ", "een ", "a ", "an "), `year` Jaar (nieuwste), `added` Toegevoegd (nieuwste; Xtream
  `added`, mediaservers `DateCreated`/`addedAt`), `rating` Beoordeling (hoogste). Ontbrekend of ≤ 0 achteraan; gelijk =
  volgorde van de server. Onbekende waarde = `server`.
- Kiezen via een knop "Sorteren" / "Sort" bij de categorie (pagina van een categorie en de rij-menu's).

### 13. Titels opruimen die de aanbieder verwijderd heeft

- Na een **volledige, geslaagde** verversing van een server (automatisch of handmatig), alleen als `cleanupAllowed`:
  `complete && new > 0 && !(old >= 100 && new < old · 0.5)` (films + series; zo ruimt een halve of mislukte lijst niets op).
- Per verwijzing naar een film/serie/aflevering van die server in **Verder kijken**, **Mijn lijst** en de
  **metadata van downloads** (`cleanupAction`): staat nog op de server = `keep`; staat op een andere server van het
  account (build 128-matching: TMDB-id, anders genormaliseerde titel + jaar + soort) = `remap` (daarheen wijzen);
  anders `remove`. **Downloads zelf blijven** (alleen de koppeling naar de server vervalt; afspelen van het bestand blijft
  werken). Kijkgeschiedenis, gezien-markeringen en Trakt worden **niet** aangeraakt.
- Melding in de vernieuw-samenvatting: "%d titels niet meer beschikbaar" / "%d titles no longer available" (remap +
  remove), alleen als > 0.

### 16. WebDAV als bron

Nieuwe `kind` in de bronnenlijst: **`"WebDAV"`**. Velden: `serverURL` = basisadres (`https://host/pad/`), `username`,
`secrets.password` (zoals alle wachtwoorden: lokaal in de privé-opslag onder `playlist.<id>.password`, naar de server
alleen in `secrets` van `put_sources`, die versleutelt; nooit in klare tekst elders). Overige velden `""`. Apps die
`WebDAV` niet kennen laten de bron onaangeroerd (`SourceSync`: onbekende `kind`).

- Doorbladeren met `PROPFIND` (`Depth: 1`), Basic of Digest (na 401 `WWW-Authenticate`), recursief tot 6 niveaus en
  max. 20.000 bestanden; video's afspelen met dezelfde inloggegevens (Apple: AVURLAsset-headers of VLC
  `http-user`/`http-pwd`).
- **Herkennen** (`webdavParse`): videobestanden (mkv, mp4, m4v, avi, mov, wmv, ts, m2ts, webm, mpg, mpeg, flv);
  aflevering bij `SxxEyy`/`1x02` in de bestandsnaam, of in een seizoensmap (`Season 1`, `Seizoen 1`, `Staffel 1`,
  `Saison 1`, `S01`) met `E04`/`Episode 4`/`Aflevering 4`/een nummer vooraan; serie = de map boven de seizoensmap
  (of de map zelf); anders film (jaartal = het laatste jaartal 1900–2099 dat niet vooraan staat; algemene namen als
  "movie"/"film"/"video" of zonder jaartal: de map erboven als die een jaartal heeft). Opschonen: `.`/`_` → spatie,
  `[...]` weg, haakjes weg, afkappen bij het eerste kwaliteitswoord (1080p, x265, WEB-DL, …). Daarna TMDB-metadata zoals
  bij mediaservers.
- Geen live tv, geen downloads. Web: alleen als de server CORS toestaat (anders bij toevoegen de melding "Deze
  WebDAV-server staat geen browsers toe" / "This WebDAV server doesn't allow browsers" en de bron niet tonen op web).

### Overzicht nieuwe sleutels

| waar | sleutel | punt |
|---|---|---|
| lokaal | `refresh.catalog`, `refresh.epg`, `refresh.cellular`, laatste verversing per server | 1 |
| lokaal | `liveActivity.tv` | 2 |
| lokaal | `player.engineMemo` | 3 |
| lokaal | `home.forYou` | 11 |
| `profile.<id>` | `ratings` | 11 |
| `profile.<id>` | `categorySort` | 12 |
| bronnenlijst | `kind: "WebDAV"` | 16 |
| server | functies `ratings`, `introdb`, tabel `ratings_cache`, secret `MDBLIST_API_KEY` | 9, 10 |

## Build 181: Bingr Premium (versie 1.1.0)

Bingr krijgt abonnementen naast Lifetime. **Alles staat standaard uit** (`app_settings.premium.enabled = false`): zolang dat zo is, is elk antwoord van de server precies zoals in build 180 (unittest), op één nieuw veld `premium` na dat oudere apps negeren. Léon zet het per platformgroep aan in het beheer. Dit contract gaat voor waar het afwijkt van "Build 167: alleen Lifetime" en "Build 168"; de rest blijft gelden. De vaste testgevallen staan in **`docs/build181_cases.json`** (server, Apple, Android en web gebruiken dezelfde gevallen).

### 1. Plannen en producten

| Plan (`plan`, overal deze sleutels; ook in `prices` en `products`) | Prijs (NL, incl. btw) | Proef | Apple (StoreKit 2) | Stripe (`lookup_key`) |
|---|---|---|---|---|
| `month` | € 4,99 / maand | 3 dagen | `bingr.premium.monthly` (abonnement) | `bingr_premium_month_eur_499` |
| `half` | € 19,99 / 6 maanden ("33% voordeliger") | 3 dagen | `bingr.premium.sixmonths` (abonnement) | `bingr_premium_half_eur_1999` |
| `year` | € 29,99 / jaar (uitgelicht: "Meest gekozen · 50% voordeliger") | 3 dagen | `bingr.premium.yearly` (abonnement) | `bingr_premium_year_eur_2999` |
| `lifetime` | € 49,99 eenmalig | nee | `bingr.lifetime4999` (niet-verbruikbaar) | `bingr_premium_lifetime_eur_4999` |

- De drie abonnementen zitten bij Apple in één abonnementsgroep **"Bingr Premium"** (elk met een introductieaanbod van 3 dagen gratis), bij Stripe in het product `bingr_premium` (recurring, EUR); Lifetime in het product `bingr_premium_lifetime` (one-time). Het voordeel-percentage is t.o.v. 12 × de maandprijs (19,99 × 2 = 39,98 vs 59,88 → 33 %; 29,99 vs 59,88 → 50 %).
- **Bestaande Lifetime-product-id** `nl.lrvdlinden.bingr.lifetime` (€ 4,99) blijft geldig voor herstellen en `apple_verify`, en wordt niet van prijs veranderd. Een nieuw id voor € 49,99 is het veiligst: bestaande kopers houden exact hun transactie, de omzetrapporten blijven per prijs te lezen, en oudere Apple-apps (≤ 180) verkopen geen € 49,99-product onder de oude naam. Léon haalt het oude product uit de verkoop zodra 1.1.0 in de App Store staat (herstellen blijft werken).
- Prijzen en Stripe-price-id's staan in `app_settings.premium` (hieronder); de apps nemen ze nooit hardcoded over, behalve als terugval voor de weergave. Apple toont altijd de prijs uit StoreKit (`Product.displayPrice`).
- `trial_days` (standaard 3) geldt voor alle drie de abonnementen; Lifetime heeft nooit een proef.

### 2. Instellingen (`app_settings.premium`, alleen service role)

Standaard (schema, `on conflict do nothing`):

```json
{ "enabled": false, "new_from_web": null, "new_from_apple": null, "existing_from": "2026-12-01T00:01:00+01:00",
  "trial_days": 3, "show_prices_web": false, "grace_days": 3,
  "prices": { "month": 499, "half": 1999, "year": 2999, "lifetime": 4999 },
  "stripe_prices": { "test": {}, "live": {} }, "stripe_portal": { "test": null, "live": null },
  "test_users": [] }
```

| Sleutel | Betekenis |
|---|---|
| `enabled` | Hoofdschakelaar. `false` = alles zoals build 180. |
| `new_from_web` | ISO-tijd of null. Vanaf dit moment doet de **groep web en Android** mee (`android`, `androidtv`, `web`; Windows = `web`): nieuwe accounts (aangemaakt op of na dit moment) moeten een plan kiezen, met proef. |
| `new_from_apple` | Hetzelfde voor de **groep Apple** (`ios`, `ipados`, `tvos`, `macos`). Pas aanzetten na goedkeuring van build 181 en de producten. |
| `existing_from` | Vanaf dit moment moeten ook **bestaande gratis accounts** van een groep die meedoet een plan kiezen, **zonder** proef. Standaard 1 december 2026 00:01 (Europe/Amsterdam). |
| `trial_days` | 0–14, standaard 3. 0 = geen proef. |
| `show_prices_web` | Prijsblok en nieuwe plannen op bingr.online (en /upgrade/) zichtbaar. Los van `enabled`, zodat de site al kan tonen vóór de apps. |
| `grace_days` | 0–16, standaard 3. Na een mislukte verlenging (Stripe `past_due`) blijft Premium zo lang na `expires_at` actief. Apple gebruikt zijn eigen `gracePeriodExpiresDate`. |
| `prices` | Centen per plan, voor weergave en voor `admin_premium_setup`. Elk 99–99999. |
| `stripe_prices` | Per Stripe-modus de price-id's `{month, half, year, lifetime}` (`price_…`). Alleen gezet door `admin_premium_setup`. |
| `stripe_portal` | Per Stripe-modus de id van de Customer Portal-configuratie (`bpc_…`), ook door `admin_premium_setup`. |
| `test_users` | Max. 10 account-id's. Voor deze accounts doen **beide** groepen nu mee, alsof het account nieuw is (proef mag), ook als `enabled` false is. Zo ziet Léon het eerst zelf ("Test met mijn account" in het beheer). |

- **Een groep doet mee** (`groupOn(g)`): (`enabled` én `new_from_<g>` gezet én nu ≥ `new_from_<g>`) of het account staat in `test_users`. `existing_from` werkt alleen binnen een groep die meedoet: staat `new_from_apple` nog op null, dan merken de Apple-apps op 1 december niets van Premium (daar geldt dan Lifetime-only van build 167, als dat aan staat).
- Het beheer leest en schrijft met **`bingr_admin_premium_settings(p_premium jsonb)`** (null = alleen lezen; anders samenvoegen met de huidige waarde, `prices` en `stripe_prices` per sleutel). Controles: `enabled`/`show_prices_web` boolean, tijden null of ISO, `trial_days` 0–14, `grace_days` 0–16, `prices.*` geheel 99–99999 en `lifetime` > `year`, `stripe_prices.<modus>.<plan>` `^price_[A-Za-z0-9]+$`, `stripe_portal.<modus>` null of `^bpc_[A-Za-z0-9]+$`, `test_users` ≤ 10 bestaande account-id's, en aanzetten (`enabled` true) kan alleen met `existing_from`. Bij een fout: exception `bad_premium_settings` (SQLSTATE 22023), er verandert niets. Antwoord: de nieuwe waarde.
- `device-auth` en `billing` houden de instellingen 60 seconden in het geheugen. Bij een databasefout gelden de standaardwaarden (uit) — behalve dat een actief abonnement altijd actief blijft (dat komt uit `account_plans`, niet uit de instellingen).

### 3. Opslag (`supabase/schema.sql`)

- **`account_plans`** (bestaand): `source` mag ook **`subscription`** zijn, en er komt een kolom **`premium_until timestamptz`**. Een actief abonnement wordt hier gespiegeld als `plan = 'lifetime'` (= het volledige niveau: limieten, functies, apparaten), `source = 'subscription'`, `premium_until` = tot wanneer toegang. Zo werken alle bestaande controles (limieten, functies, `bingr_enforce_free_devices`, statistieken, webspeler-proxy) zonder wijziging, ook in oudere apps.
  - **Lifetime-bescherming:** de spiegel (`bingr_premium_mirror`) schrijft alleen als er geen rij is, de rij `plan = 'free'` heeft, of `source = 'subscription'`. Een rij met `source` `legacy`, `admin` of `purchase` (en elke andere Lifetime) verandert nooit door een abonnement, ook niet bij verlopen, opzeggen of terugbetalen. Omgekeerd mag een gekochte Lifetime (`grant`, `grantApple`, `bingr_billing_attach`) een `subscription`-rij overschrijven.
  - Een `subscription`-rij met `premium_until` < nu telt overal als Gratis: de functies controleren dat zelf (`effectivePlan`), en de pg_cron-taak **`bingr-premium-sweep`** (elk uur, `bingr_premium_sweep()`) ruimt verlopen spiegels op (rij weg, of `plan = 'free'`, `source = null` als er eigen limieten zijn).
- **`premium_subscriptions`** (nieuw, alleen service role, geen e-mailadressen): één rij per abonnement.
  `id bigserial`, `user_id uuid null → auth.users on delete set null`, `provider text ('stripe'|'apple')`, `plan text ('month'|'half'|'year')`, `status text ('incomplete'|'trialing'|'active'|'past_due'|'grace'|'canceled'|'expired'|'revoked')`, `will_renew boolean`, `started_at`, `expires_at` (einde huidige periode of proef), `trial_until` (null zonder proef), `access_until` (berekend, zie §4), `canceled_at`, `mode text ('test'|'live')`, `stripe_subscription_id text unique`, `stripe_customer_id`, `stripe_price_id`, `apple_original_transaction_id text unique`, `apple_product_id`, `claim_token_hash text unique`, `claim_expires_at`, `claim_email_hash`, `claim_notified_at`, `claimed_at`, `user_deleted_at`, `created_at`, `updated_at`. Controle: bij `stripe` een `stripe_subscription_id`, bij `apple` een `apple_original_transaction_id`.
- **`premium_trials`** (nieuw): `user_id uuid primary key → auth.users on delete cascade`, `provider`, `subscription_id → premium_subscriptions on delete set null`, `started_at`. Eén proef per account, ooit.
- **`premium_payments`** (nieuw, omzet van Stripe-abonnementen): `id text primary key` (`in_…`), `subscription_id`, `user_id` (null na verwijderen), `plan`, `amount`, `currency`, `tax_amount`, `fee`, `net_amount`, `payment_intent`, `charge_id`, `billing_reason` (`subscription_create`|`subscription_cycle`|…), `mode`, `paid_at`, `refunded_amount int default 0`, `refunded_at`. Apple-omzet blijft uit de App Store Connect-rapporten komen (`apple_sales_daily`), daar zitten abonnementen al in.
- **`billing_purchases.plan`** (nieuw, `'lifetime'` standaard, of `'lifetime49'`): welke Lifetime-prijs. `lifetime` = € 4,99 (oud, met of zonder code), `lifetime49` = Premium Lifetime € 49,99.
- Functies (alleen service role): `bingr_premium_mirror(p_user uuid)` (spiegel bijwerken vanuit de beste actieve rij in `premium_subscriptions`: hoogste `access_until` > nu), `bingr_premium_sweep()` → `{expired}`, `bingr_admin_premium_settings(p_premium)`, `bingr_admin_premium_stats()`, `bingr_admin_premium_test(p_user uuid, p_on boolean)`, `bingr_premium_claim(p_user, p_token_hash)`, `bingr_premium_claim_email(p_user)`.
- `bingr_billing_attach` overschrijft voortaan ook een `subscription`-rij. `bingr_lifetime_eligible` laat accounts met een `subscription`-rij weg (die zijn al Premium).

### 4. Entitlement `premium` (device-auth `entitlements`, `heartbeat`, `config`; `billing` `claim`, `apple_verify`, `refresh`)

Alle bestaande velden blijven. Er komt **altijd** een veld `premium` bij:

```json
"premium": {
  "enabled": true, "active": true, "source": "stripe", "plan": "year", "status": "trialing",
  "expires_at": "2026-12-04T10:00:00Z", "trial_until": "2026-12-04T10:00:00Z", "will_renew": true,
  "required": true, "trial_eligible": false, "legacy_offer": false, "manage": "stripe", "test": false,
  "prices": { "month": 499, "half": 1999, "year": 2999, "lifetime": 4999, "currency": "eur" },
  "products": { "month": "bingr.premium.monthly", "half": "bingr.premium.sixmonths",
                "year": "bingr.premium.yearly", "lifetime": "bingr.lifetime4999" }
}
```

| Veld | Regel (`premiumView` in `_shared/premium.ts`) |
|---|---|
| `enabled` | `groupOn(groep van het platform)` voor dit account. False = de apps tonen niets nieuws (alles zoals nu). |
| `active` | Lifetime (elke `source` behalve `subscription`), of een abonnement met `access_until` > nu. |
| `source` | `legacy` / `admin` / `lifetime` (= `account_plans.source` `legacy` / `admin` / `purchase`), of `stripe` / `apple` voor een abonnement. Null = nooit Premium gehad. Een account met Lifetime én een abonnement: altijd de Lifetime-bron. |
| `plan` | `lifetime` bij Lifetime, anders `month`/`half`/`year` van het (laatste) abonnement, of null. |
| `status` | `lifetime`, of de status van het abonnement (`trialing`, `active`, `past_due`, `grace`, `canceled` = opgezegd maar nog actief tot `expires_at`, `expired`, `revoked`), of null. |
| `expires_at` | Einde van de huidige periode (null bij Lifetime). |
| `trial_until` | Einde van de proef als het abonnement nu in de proef zit, anders null. |
| `will_renew` | Verlengt automatisch (false bij Lifetime, opgezegd of verlopen). |
| `required` | Dit account moet op dit platform een plan hebben: groep doet mee én (account aangemaakt op of na `new_from_<g>`, of nu ≥ `existing_from`, of testaccount). |
| `trial_eligible` | Proef mag: `trial_days` > 0, groep doet mee, account is **nieuw** (aangemaakt op of na `new_from_<g>`) of testaccount, nog nooit een proef (`premium_trials`), nooit een abonnement gehad, en niet `active`. Bestaande accounts nooit. |
| `legacy_offer` | Mag nog Lifetime € 4,99 (met de 30%-code € 3,49) kopen zoals nu: niet `active`, niet nieuw onder de regel, nu < `existing_from`, en **niet** op een Apple-platform. |
| `manage` | Waar het abonnement te beheren is: `apple` (`showManageSubscriptions`), `stripe` (`billing portal`), of null. |
| `test` | Account staat in `test_users`. |
| `prices` | Uit `app_settings.premium.prices`. Op Apple-platforms alleen ter info; Apple toont StoreKit-prijzen. |
| `products` | Vaste Apple-product-id's. |

- **`access`** (bestaand veld) blijft `"full"` of `"activate"`; er komt bewust **geen** nieuwe waarde (zoals `"paywall"`): oudere apps (≤ 180) kennen alleen `"activate"` en blokkeren daarmee al het afspelen met hun bestaande scherm; een onbekende waarde zouden ze als `"full"` behandelen. Nieuwe apps tonen bij `"activate"` met `premium.enabled` de paywall, anders het oude scherm. Doet de groep mee voor dit account, dan is `access = "activate"` precies als `required` en niet `active`; Lifetime-only (build 167/168) bepaalt `access` dan niet meer. Doet de groep niet mee: `access` zoals in build 168.
- **`plan`** (bestaand veld, `free`|`lifetime`) blijft het **niveau**: een actief abonnement geeft `plan: "lifetime"` met de Lifetime-limieten en -functies (zo werken oudere apps en de server-controles). De apps tonen de naam uit `premium` ("Premium jaarlijks", "Lifetime"), nooit "Lifetime" voor een abonnement als `premium.source` `stripe`/`apple` is.
- **`lifetime_only.code`** blijft zoals in build 167 (alleen voor bestaande gratis accounts, niet op Apple, tot `code_valid_until`).
- **Oudere apps** (≤ 180): `access = "activate"` toont hun scherm "Activeer Lifetime"; Android en de webspeler openen daarmee bingr.online/upgrade/, waar de nieuwe plannen staan. `upgrade.price` blijft "€ 4,99" (= ook de maandprijs).

### 5. Afdwingen

- `stream_start`: **403** `{error:"activation_required", plan:"free", premium:true}` als `access` `"activate"` is (ook voor oudere apps). Bij een databasefout mag het afspelen door (zoals build 167).
- Verlopen = afspelen geblokkeerd; servers, profielen, lijsten en instellingen blijven bewaard. Inloggen, sync, `config`, `entitlements`, support, export en `delete_account` blijven werken.
- Een verlopen abonnement valt terug naar Gratis-limieten (de spiegel verdwijnt); `bingr_enforce_free_devices` geldt dan zoals voor elk gratis account.

### 6. `billing` (Stripe en Apple)

**`config`** (publiek) krijgt `premium` erbij, per platformgroep zoals build 168 (`body.platform`/`?platform=`, anders de User-Agent):

```json
"premium": { "enabled": true, "web": true, "apple": false, "required_new": true, "new_from": "2026-11-21T12:00:00+01:00", "existing_from": "2026-12-01T00:01:00+01:00",
             "existing_after": false, "trial_days": 3, "show_prices_web": true, "stripe_ready": true,
             "prices": { "month": 499, "half": 1999, "year": 2999, "lifetime": 4999, "currency": "eur" }, "products": { … } }
```
- `enabled` = de groep van deze aanvraag doet nu mee; `web` / `apple` = de groep web en Android / Apple doet nu mee (los van de aanvraag; `apple` = `enabled` én `new_from_apple` voorbij); `required_new` = nieuwe accounts in deze groep moeten een plan kiezen (= `enabled`); `existing_after` = nu ≥ `existing_from`; `stripe_ready` = er is een Stripe-sleutel én price-id's voor alle vier plannen in de huidige modus. Met `enabled` false: `{enabled:false, web:false, apple:false, required_new:false, new_from:null, existing_from:null, existing_after:false, trial_days:0, show_prices_web, stripe_ready, prices, products}` (`show_prices_web` en `prices` altijd, voor de website).
- Ingelogd (`Authorization`): ook `view` = het `premium`-object van §4 voor dit account (platform `web`).

**`checkout`** (POST) neemt `plan?` aan (`month`|`half`|`year`|`lifetime`):
- **Zonder `plan`** (oude clients) = Lifetime € 4,99 zoals build 167 (met code), alleen als `legacy_offer` true is of de groep `web` niet meedoet; anders **400 `plan_required`**.
- **`month`/`half`/`year`:** alleen als de groep `web` meedoet voor dit account (of testaccount), anders 409 `premium_off`. Al Lifetime → 409 `already_lifetime`; al een actief abonnement → 409 `already_premium` (`{manage}`), gebruik `portal`. Stripe Checkout `mode=subscription` met de price-id van `stripe_prices[modus][plan]`, `client_reference_id` en `metadata[user_id]`, `metadata[plan]`, `subscription_data[metadata][user_id|plan]`, `payment_method_collection=always`, en **alleen als `trial_eligible`** `subscription_data[trial_period_days]=trial_days` plus `subscription_data[trial_settings][end_behavior][missing_payment_method]=cancel`. Success-URL `https://bingr.online/upgrade/?status=success&session_id={CHECKOUT_SESSION_ID}`.
- **`lifetime`:** Lifetime € 49,99 met `stripe_prices[modus].lifetime` (`mode=payment`, `metadata[plan]=lifetime49`). Een kortingscode geldt hier niet (`code` → 400 `code_invalid`, `reason: "not_for_plan"`). Heeft het account een actief Stripe-abonnement, dan zet de webhook dat na betaling op `cancel_at_period_end` (best effort).
- Geen price-id voor de modus → 503 `premium_not_configured`. Idempotency-Key per account, plan, taal en minuut.
- **Gast** (`guest: true`, zonder inloggen, alleen als de groep `web` publiek meedoet): ook met `plan`; abonnementen krijgen dan altijd de proef (er is nog geen account). Het claimtoken komt in `subscription_data[metadata][claim_token]` en de success-URL `/upgrade/klaar/?claim=…&session_id=…`, zoals build 167. Claimen (`billing claim`, of automatisch via het bevestigde e-mailadres) koppelt ook een gast-abonnement (`bingr_premium_claim`); het account krijgt dan een `premium_trials`-rij als er een proef liep. Is het account al Lifetime, dan 409 `already_lifetime` en blijft het abonnement ongekoppeld (het beheer toont het).
- Waiver (`waiver: true`) blijft verplicht.

**`portal`** (POST, ingelogd, `{return_url?}`) → `{url}`: Stripe Customer Portal (`billing_portal/sessions`, met de klant van het laatste Stripe-abonnement en `configuration` = `stripe_portal[modus]`). `return_url` alleen `https://bingr.online/…`, standaard `https://bingr.online/upgrade/`. 404 `no_customer` (nooit via Stripe betaald), 503 `premium_not_configured`.

**`refresh`** (POST, ingelogd, `{platform?}`) → `{premium, entitlements}`: haalt de Stripe-abonnementen van dit account opnieuw op (vangnet na terugkeer van Checkout of de portal, als de webhook nog niet binnen is) en geeft de entitlements. Max. 20 per account per 10 min.

**`status`** (bestaand): bij een sessie met `mode=subscription` ook vastleggen (vangnet) en `{paid, status, payment_status, plan, premium}` met `paid` = sessie `complete`.

**`apple_verify`** (bestaand, `{signed_transaction, signed_renewal_info?, platform?}`):
- Producten: `nl.lrvdlinden.bingr.lifetime` (oud) en `bingr.lifetime4999` → Lifetime zoals nu (`billing_purchases.plan` `lifetime` / `lifetime49`); de drie abonnementen → `premium_subscriptions` (provider `apple`, uniek op `originalTransactionId`). Andere producten: 400 `bad_transaction` `wrong_product`.
- Abonnement: `expires_at` = `expiresDate`; proef als `offerDiscountType` = `FREE_TRIAL` (of `offerType` 1 met prijs 0) → `trial_until` = `expiresDate` en een `premium_trials`-rij; `will_renew` uit `signed_renewal_info` (`autoRenewStatus` 1), anders true; `revocationDate` → `revoked`. Een `originalTransactionId` hoort bij één account (eerste die claimt); staat de rij er al zonder account (notificatie kwam eerst), dan koppelt hij aan dit account.
- Antwoord `{plan, premium, entitlements}` met `plan` = het Premium-plan van deze transactie: `month`, `half`, `year` of `lifetime` (beide Lifetime-producten geven `lifetime`; zelfde vorm als build 167). Fouten zoals build 167.
- Apple bepaalt zelf of een Apple ID de introductieproef krijgt; de server kan een tweede proef op een ander Apple ID niet tegenhouden. De app toont "3 dagen gratis" alleen als `premium.trial_eligible` én StoreKit `isEligibleForIntroOffer` true zijn.

**`admin_premium_setup`** (POST, header `x-lifetime-secret`, `{dry_run?}`): maakt in de modus van `STRIPE_SECRET_KEY` idempotent de producten `bingr_premium` en `bingr_premium_lifetime`, de vier prijzen (gezocht op `lookup_key`; een gewijzigde prijs in `prices` = een nieuwe prijs met een nieuwe `lookup_key`, `transfer_lookup_key` nooit) en een Customer Portal-configuratie (opzeggen aan het eind van de periode, betaalmethode en facturen; geen plan wisselen) aan, en schrijft de id's in `stripe_prices[modus]` en `stripe_portal[modus]`. Antwoord `{ok, mode, products, prices:{month,half,year,lifetime}, portal, created}` (alleen Stripe-id's). Fouten 503 `billing_unavailable`, 502 `stripe_error`.

### 7. Webhooks

**Stripe** (`stripe-webhook`), events erbij: `customer.subscription.created`, `customer.subscription.updated`, `customer.subscription.deleted`, `invoice.paid`, `invoice.payment_failed`. De workflow Backend werkt de `enabled_events` van het bestaande endpoint bij.
- `checkout.session.completed` met `mode=subscription` → abonnement ophalen en vastleggen (account uit `metadata.user_id`, of gast met claimtoken: claimmail zoals build 167, tekst over Premium).
- `customer.subscription.*` → `premium_subscriptions` bijwerken (`stripeSubStatus`): Stripe `trialing` → `trialing`; `active` → `active` (of `canceled` als `cancel_at_period_end`); `past_due` → `past_due`; `canceled`/`unpaid`/`incomplete_expired` → `expired`; `incomplete` → `incomplete`. `expires_at` = `current_period_end` (bij API-versie basil op `items.data[0]`), `trial_until` = `trial_end` als status `trialing`. Daarna `bingr_premium_mirror`.
- **`access_until`** (`accessUntil`): `trialing` → `trial_until`; `active`/`canceled` → `expires_at` + 1 uur (marge voor een late verlenging); `past_due`/`grace` → `expires_at` + `grace_days` (Apple: `gracePeriodExpiresDate`); `incomplete`/`expired`/`revoked` → null.
- `invoice.paid` → `premium_payments` (bedrag > 0; een proeffactuur van € 0 telt niet), daarna kosten zoals bij Lifetime. `invoice.payment_failed` → status `past_due` (vangnet; het `subscription.updated`-event volgt).
- `charge.refunded` / `charge.dispute.created` voor een abonnementsbetaling → `premium_payments.refunded_amount`; een **volledige** terugbetaling of een chargeback trekt het abonnement sinds build 201 in (zie "Build 201"); een gedeeltelijke terugbetaling verandert alleen het bedrag. Lifetime € 49,99 terugbetaald → terug naar Gratis zoals build 133.

**Apple** (`apple-notify`), bestaande URL, voor de drie abonnementen:
| Type | Gevolg |
|---|---|
| `SUBSCRIBED`, `DID_RENEW`, `OFFER_REDEEMED`, `DID_CHANGE_RENEWAL_PREF`, `RENEWAL_EXTENDED` | `active` (of `trialing` met proef), `expires_at`, `plan` uit `productId` |
| `DID_CHANGE_RENEWAL_STATUS` | `will_renew` uit `autoRenewStatus` (`canceled` als false en nog niet verlopen) |
| `DID_FAIL_TO_RENEW` | `grace` met `gracePeriodExpiresDate` (subtype `GRACE_PERIOD`), anders `past_due` |
| `GRACE_PERIOD_EXPIRED`, `EXPIRED` | `expired` |
| `REFUND`, `REVOKE` | abonnement `revoked`; Lifetime zoals build 167 |
| `REFUND_REVERSED` | abonnement weer actief; Lifetime weer gegeven (build 214) |
- Onbekende `originalTransactionId` → rij zonder account (wacht op `apple_verify`). Daarna altijd `bingr_premium_mirror`. Logs alleen type en resultaat.

### 8. Beheer (functie `admin` in bingr-beheer)

Acties: `premium_settings` (lezen/schrijven via `bingr_admin_premium_settings`), `premium_stats` (`bingr_admin_premium_stats`), `premium_setup` (`billing admin_premium_setup` met `x-lifetime-secret`, eerst `dry_run`), `premium_test` (`bingr_admin_premium_test`, `{user_id, on}`, → `test_users`). `bingr_admin_premium_stats()` geeft alleen totalen, per `provider` (`stripe`/`apple`) en per `plan`: `active`, `trialing`, `canceled` (opgezegd, nog actief), `past_due`, `expired_30d`, `trials_started`, `trials_converted`, `mrr_cents` (actieve, betaalde abonnementen: maand × 1, half ÷ 6, jaar ÷ 12, afgerond; proeven tellen niet), en `lifetime49` (aantal en bruto). De omzetpagina telt `premium_payments` mee (Stripe) en Apple-abonnementen uit `apple_sales_daily`. Het beheer zet ook een concept-mailing "Bingr Premium" voor bestaande gratis accounts klaar, niet versturen. Wijzigingen aan het beheer komen nooit in de changelog.

**Kolom Abonnement bij Gebruikers (`bingr_admin_access`, `access`).** `free` = oud account dat nog gratis toegang heeft (`access_until` = `existing_from` als de gratis toegang eindigt, anders null). `no_plan` = account dat een plan nodig heeft (zelfde regel als `premiumView().required`: platformgroep aan en aangemaakt op of na `new_from_<groep>`, of nu ≥ `existing_from`, of testaccount) maar geen Lifetime of abonnement heeft: betaalmuur, `access: "activate"`. `bingr_admin_plan_required(uuid)` bepaalt dat; de platformgroep volgt uit de apparaten van het account (Apple: iPhone, iPad, Mac, Apple TV; anders other; zonder apparaat other; verplicht in een van beide groepen telt). `access_totals` en het filter `access:<code>` kennen `no_plan` dus apart van `free`. Test: `supabase/tests/premium_test.sql`.

### 9. Website en webspeler

- **bingr.online:** het nieuwe prijsblok (schakelaar Maand / Halfjaar / Jaar, kaart Premium met badge "3 dagen gratis", jaar uitgelicht, kaart Lifetime € 49,99, wat je krijgt en op welke apparaten, knoppen App Store en bingr.online/upgrade) alleen als `billing config` `premium.show_prices_web` true is; anders de huidige tekst en tabel.
- **/upgrade/:** met `show_prices_web` de vier plannen (checkout met `plan`), "Abonnement beheren" (`portal`) voor wie een Stripe-abonnement heeft, en voor een ingelogd account met `legacy_offer` nog de oude Lifetime € 4,99 met de code (tot `existing_from`).
- **Webspeler** (`web/`): bij `access = "activate"` met `premium.enabled` het scherm "Kies een plan" (zelfde vier plannen, naar /upgrade/?plan=…, "Ik heb al betaald" = `refresh`), anders het bestaande scherm. In Instellingen: plan, verlengt op / verloopt op, "Abonnement beheren".

### 10. Apple en Android (later, andere builds)

- **Apple:** paywall "Kies je plan" (schakelaar maand/halfjaar/jaar + Lifetime-kaart, jaar uitgelicht, "3 dagen gratis" als beide eligible, Herstel aankopen, voorwaarden/privacy) achter `premium.enabled` + `required`; geen webprijzen, links of codes (`legacy_offer` en `lifetime_only.code` negeren). Na een aankoop `apple_verify`, `finish()` pas daarna. `appAccountToken` = account-id als er een account is (anders `pendingAccountToken`, build 167). Instellingen: plan, verlengt op, beheren via `showManageSubscriptions` (als `manage` = `apple`); bij `manage` = `stripe` alleen de tekst "Beheer je abonnement op het apparaat waar je het hebt afgesloten", geen link.
- **Android / Android TV / Windows:** dezelfde paywall; afrekenen via `checkout` met `plan` (Android: Custom Tab; Android TV: QR-code naar `https://bingr.online/upgrade/?plan=<plan>`); na terugkeer `refresh`. "Abonnement beheren" = `portal`.
- Client-logica (`premiumScreen`, gedeeld via `docs/build181_cases.json`, groep `client`): blokkeren als `access = "activate"`; paywall-variant `trial` als `trial_eligible`, anders `plans`; badge "3 dagen gratis" alleen bij `trial_eligible` (Apple: ook StoreKit); beheren volgens `manage`; offline met een bekend `premium.expires_at` in het verleden en geen `will_renew` → ook blokkeren tot de server weer antwoordt.

### 11. Tests

- Deno (blokkeert de deploy): `supabase/functions/_shared/premium_test.ts` op alle groepen van `docs/build181_cases.json` (`settings`, `access`, `stripe`, `apple`, `access_until`, `mirror`, `client`), plus `enabled` false = entitlements gelijk aan build 180 (op `premium` na), Stripe-parameters (proef alleen als eligible), webhook-beslissingen en Apple-notificaties.
- SQL (blokkeert de deploy): `supabase/tests/premium_test.sql` in een tijdelijke Postgres: standaardwaarden, `bingr_admin_premium_settings` (geldig/ongeldig), Lifetime-bescherming van de spiegel (legacy/admin/purchase blijven, `subscription` wordt bijgewerkt en opgeruimd), sweep, één proef per account, claimen, statistieken en rechten.
- Apple zelftest, Android-unittest en web (`tools/test`) gebruiken de groep `client` (en `access` waar ze zelf rekenen).

## Build 193: sandbox-aankopen en de betaaltrechter (versie 1.1.2)

### 1. Sandbox-aankopen (Apple)

Een aankoop in de Apple-sandbox (TestFlight, App Review; `environment` ≠ `Production`) is geen betaling. Tot build 193 gaf een sandbox-Lifetime elk account blijvend Lifetime. Nu:

- **Testaccounts** (`app_settings.premium.test_users`, te beheren in het beheer met `premium_test`): een sandbox-Lifetime is blijvend, zoals voorheen.
- **Elk ander account:** `billing apple_verify` geeft bij een sandbox-Lifetime alleen **tijdelijke toegang van 3 dagen**, gerekend vanaf de **eerste** sandbox-aankoop van dat account (`billing_purchases`, `provider = apple`, `environment = test`). Eenmalig: herstellen, opnieuw kopen of een andere sandbox-Apple ID verlengt niets. Bestaande toegang (echte Lifetime, Lifetime uit het beheer, een lopend abonnement) wordt nooit vervangen door tijdelijke toegang. Na afloop is het account weer zonder plan. Het antwoord van `apple_verify` heeft in deze gevallen ook `sandbox: "temporary" | "expired"` en `sandbox_until` (ISO); apps hoeven daar niets mee te doen, de entitlements kloppen al.
- **Een echte aankoop** (Apple `Production` of Stripe) of Lifetime uit het beheer maakt een tijdelijke sandbox-Lifetime blijvend; een echt abonnement gaat eroverheen.
- **Sandbox-abonnementen** (`premium_subscriptions.mode = test`) blijven werken zoals ze deden (ze verlopen vanzelf) en worden alleen gemerkt.

Opslag: een tijdelijke sandbox-Lifetime is een rij in `account_plans` met `plan = lifetime`, `source = purchase` én `premium_until` (einde). `effectivePlanRow` (gedeeld door device-auth, billing en web-proxy) telt zo'n rij na `premium_until` als geen plan; `bingr_premium_sweep` (elk uur) zet hem daarna op `free`. Een gewone aankoop heeft nooit `premium_until`. `account_plans.sandbox` (boolean) en `sandbox_at` merken een account waarvan de toegang uit de sandbox komt; de trigger `bingr_account_plans_sandbox` zet de vlag (rij "gekocht bij Apple" met notitie `Apple sandbox …`) en haalt hem en `premium_until` weg bij elke andere aankoop, gift of beheerwijziging. De sandbox-Lifetimes van vóór build 193 zijn alleen gemerkt (blijvend, zonder `premium_until`); intrekken gebeurt in het beheer.

Beheer: `bingr_admin_users` kent het filter `sandbox`, geeft per account `sandbox` (boolean) en `sandbox_until`, en bovenaan `sandbox_total`. `bingr_admin_sandbox_stats()` → `{lifetime_accounts, active_7d, temporary}` (alleen aantallen; testaccounts tellen niet mee in `lifetime_accounts`).

### 2. Betaaltrechter

`POST /functions/v1/billing` met `{action: "funnel", step, platform, build, product?, error?}`, **zonder inloggen** (header `apikey` zoals altijd):

- `step`: `paywall_shown` | `purchase_started` | `purchase_ok` | `purchase_failed` | `purchase_cancelled` | `restore_started` | `restore_ok` | `restore_failed`
- `platform`: `ios` | `ipados` | `tvos` | `macos` | `android` | `androidtv` | `web` | `windows`; `build`: geheel getal (1 t/m 999999)
- `product` (optioneel): `month` | `half` | `year` | `lifetime`
- `error` (optioneel, alleen bij `purchase_failed` / `restore_failed`): korte code `^[a-z0-9_]{1,40}$` (bv. `network_error`, `http_413`, `waiver_required`). Nooit vrije tekst: wat niet aan de vorm voldoet, telt zonder code.

Antwoord altijd `200 {ok: true}`; bij ongeldige invoer `200 {ok: false}`. Nooit een 4xx of 5xx waar een app op kan stuklopen; apps sturen de melding los van het kopen en negeren het antwoord. Best effort begrensd (120 per IP per 10 minuten; daarboven wordt niet geteld, het antwoord blijft `{ok: true}`).

Opslag: alleen dagtellingen in `billing_funnel_daily (day, platform, step, product, error, n)` via `bingr_funnel_hit` (dag in UTC; `product` en `error` zijn `''` als ze ontbreken; hooguit 60 verschillende foutcodes per dag, de rest telt als `other`; na 400 dagen weg). Geen account-id, apparaat-id of IP-adres. `build` wordt alleen gecontroleerd, niet opgeslagen.

### 3. Status van een gast-abonnement

`billing status` zonder inloggen (`{session_id, claim_token}`) werkt nu ook voor een gast-**abonnement** (Checkout `mode = subscription`): `{paid, status, payment_status, email}`, alleen met het claimtoken van precies die sessie (anders `404 not_found`). `paid` is ook waar bij een proefperiode zonder betaling. Het abonnement zelf legt de webhook vast.

### 4. Tests

- Deno (blokkeert de deploy): `apple_test.ts` (einde van de tijdelijke toegang, de beslissing, de databasestappen: 3 dagen, niet te verlengen, testaccount, echte aankoop over tijdelijk), `funnel_test.ts` (alleen geldige meldingen, nooit vrije tekst), `billing_test.ts` (gast-abonnement), `premium_test.ts`.
- SQL (blokkeert de deploy): `supabase/tests/premium_test.sql`: de trigger, de spiegel en de sweep voor tijdelijke sandbox-Lifetimes, de tellingen, de trechter (optellen, ongeldig, grens op foutcodes) en de rechten.

## Build 197 (versie 1.1.3): geen emoji meer, icoon-id's en programma-afbeelding

**Emoji en pictogrammen (voor Android en web: zoek in dit bestand naar "emoji").** De Apple-apps tonen en schrijven nergens meer emoji; pictogrammen zijn echte iconen (SF Symbols). Voor gesynchroniseerde waarden geldt één regel, zodat niets verloren gaat en oude apparaten blijven werken:

- **Lezen blijft alles accepteren**: een emoji, een kale symboolnaam (`film`, `popcorn`), een figuur `kidNN` of een icoon-id. Oude emoji-waarden worden nooit gewist of herschreven; onbekende velden (zoals `avatar.emoji`) blijven staan.
- **Nieuwe keuzes slaan een icoon-id op** als `sym:<naam>`, bijvoorbeeld `sym:film`. De naam is een SF-symboolnaam (kleine letters, cijfers en punten). Android en web vertalen de naam naar hun eigen iconenset (zoals `AvatarMap` al doet voor `avatar.symbol`) en tonen bij een onbekende naam het standaardicoon (`person`).
- **Emoji naar symbool bij het lezen** (Apple-app, `Build197.avatarSymbol`): kijk naar het eerste teken zonder variatiekeuze. Smileys naar `face.smiling`; dieren naar `pawprint` (konijn `hare`); ster `star`; hart `heart`; vuur `flame`; bliksem `bolt`; film/camera `film`; spelcomputer `gamecontroller`; popcorn `popcorn`; kroon `crown`; maan `moon.stars`; zon en regenboog `sun.max`; muziek `music.note`; koptelefoon `headphones`; voetbal `soccerball`; andere balsporten `sportscourt`; tv `tv`; aarde `globe`; mens `person`; penseel `paintbrush`; boek `book.closed`; schitteren `sparkle`; paraplu `umbrella`. Elke andere emoji wordt `person`.
- `avatar` blijft `{symbol, colorIndex, emoji?}`: de Apple-apps schrijven in `symbol` een kale symboolnaam of `kidNN` (zoals voorheen) en laten `emoji` ongemoeid.
- **Landvlaggen** zijn geen emoji meer in de app: de spoorlijsten (audio en ondertitels) tonen de taalnaam of een korte tekstcode.
- Bronteksten van de apps worden gecontroleerd door `tools/check_no_emoji.py` (workflow Build); typografische tekens zonder variatiekeuze (✓ ★ ● →) blijven toegestaan.

**Programma-afbeelding in de gids.** `EPGProgram` heeft een optioneel veld `image` (de link uit XMLTV `<icon src="…">`, alleen http(s) en niet langer dan 600 tekens). Het wordt alleen bewaard voor programma's van 1 dag terug tot 2 dagen vooruit (geheugen en cache blijven klein); oude caches zonder het veld blijven werken. Er wordt niets over het netwerk van of naar het account gestuurd: de afbeelding komt rechtstreeks van de EPG-bron.

**Live TV-gids.** Eén ronde menuknop (Alle zenders met doorklik naar de categorieën, Weergave Raster/Lijst, Ga naar Radio en Multiview), een aparte ronde zoekknop, alleen de gekozen dag als gevulde pil en alleen de dagen met terugkijk-historie (hooguit 14 terug) en gids (hooguit 7 vooruit). Geen wijziging in het account of de synchronisatie.

**Instellingen (iPhone, iPad, Mac).** Bovenaan "Schrijf een recensie": opent `https://apps.apple.com/nl/app/id6821401598?action=write-review`. Niet op Apple TV.

## Build 198 (versie 1.1.3): intro overslaan zonder TMDB-sleutel en programma-afbeelding via TMDB

**Intro overslaan (Apple).** Heeft een aflevering geen TMDB-id van de server en is er geen TMDB-sleutel in de app (of vindt die niets), dan roept de Apple-speler net als Android en web de functie `introdb` aan met `{ title, year?, imdb?, season, episode }` (geen `tmdb`; een `tmdb` van 0 wordt nooit gestuurd, de server wijst die af). De server schoont de titel op (`cleanTitle`: taalcodes als "NL | ", jaartal, kwaliteitswoorden) en zoekt zelf het TMDB-id. Cachesleutel in de app: `<tmdb>:<s>:<a>` (ongewijzigd), anders `<imdb>:<s>:<a>`, anders `t:<titel>:<jaar>:<s>:<a>`; gevonden 30 dagen, niet gevonden 1 dag. Geen serverwijziging.

**Programma-afbeelding in de Nu-weergave (Apple TV).** Heeft de EPG geen `<icon>` bij een programma, dan zoekt de app de titel bij TMDB (`/search/multi`) en neemt de achtergrond (`w780`) van een film of serie met precies dezelfde (genormaliseerde) titel; nooit het genre Nieuws, en niets voor nieuws, weer, sport, reclame en lege titels. Alleen voor programma's die in beeld zijn, hoogstens 12 in de wachtrij, een zoekopdracht per 1,5 seconde, hoogstens 250 per sessie; resultaat bewaard (gevonden 30 dagen, niet gevonden 3 dagen). Er gaat niets over het account; alleen de programmatitel gaat naar TMDB. Zonder TMDB-sleutel in de app gebeurt er niets.

**Tweede bron voor intro-tijden (server, build 198).** De functie `introdb` vraagt eerst TheIntroDB. Ontbreekt de intro (niet gevonden, of alleen samenvatting/aftiteling), dan vraagt ze ook introdb.app: `GET https://api.introdb.app/segments?imdb_id=<serie>&season=<s>&episode=<a>` (seizoen en aflevering vanaf 1; lezen kan zonder sleutel, de optionele function-secret `INTRODB_APP_API` gaat alleen als `X-API-Key` mee en komt nooit in een antwoord of log; de workflow *Backend* zet hem uit het GitHub-secret `INTRODB_APP_API`). Het imdb-id komt uit het verzoek, anders via TMDB `/tv/{id}/external_ids`. `intro`/`recap` gebruiken `start_sec`/`end_sec`, `credits` is de `outro` (`start_sec`). Wat TheIntroDB heeft, wint; de rest komt uit de tweede bron. Het antwoord van de app is ongewijzigd. Cache: dezelfde `ratings_cache`-rij (`{ result, app }`; `app: true` = tweede bron al geprobeerd, dan niet opnieuw tot de rij verloopt: gevonden 30 dagen, niet gevonden 1 dag).

## Build 200 (versie 1.1.3): zonder plan alleen de plankeuze

- **Regel:** een account met `access = "activate"` en `premium.active` niet true heeft geen plan. Een plan is Lifetime (elke bron, ook via de App Store), een abonnement of lopende proef (Stripe of Apple) of een oud gratis account (`access = "full"`, tot `existing_from`). Een Apple-aankoop telt zodra de server hem kent (`apple_verify` of de App Store-notificatie): `premium.active` is dan true met `source = "apple"`.
- **Website (`BingrPremium.gate`, `assets/js/premium.js`):** na aanmaken of inloggen gaan Mijn Bingr (`/account/`) en tv koppelen (`/koppelen/`) bij `gate = "plan"` direct naar `/upgrade/?need=plan` (alleen de plankeuze en Uitloggen). Geen antwoord van de server = doorgaan; de server weigert zelf. Tests: `tools/test/build200_test.js`.
- **Server (device-auth):** zonder plan geven `put_sources` (alleen een nieuwe server erbij; bijwerken en verwijderen mag) en `approve` (tv koppelen) **403** `{error:"activation_required", plan:"free", premium:true}`, net als `stream_start`. `register_device` blijft werken (de apps loggen in en tonen hun plankeuze). `account_sources` is alleen via deze functie bereikbaar (geen RLS-toegang), dus er is geen weg om er rechtstreeks een server in te zetten.


## Build 200: accounts zonder plan (server, functie `no-plan`)

Een account dat een plan nodig heeft maar er geen heeft, krijgt twee mails en wordt daarna verwijderd. Alleen de server; de apps en de website veranderen niet.

**Wie.** Accounts met `bingr_admin_access` = `no_plan` (betaalmuur: platformgroep aan en aangemaakt op of na `new_from_<groep>`, of nu ≥ `existing_from`), met een **bevestigd** e-mailadres, **zonder** Lifetime of lopend abonnement, geen testgebruiker (`premium.test_users`), niet geband (`banned_until`) en zonder actieve blokkade (`account_blocks`). Alles wordt elke ronde opnieuw gecontroleerd; een plan tussentijds (Lifetime of abonnement, ook een proef) maakt het account meteen geen kandidaat meer, ook vlak voor het verwijderen. Een account met een lopende betaling (`incomplete` abonnement of `pending` aankoop, korter dan 48 uur geleden) wordt niet verwijderd (stap `hold`).

**Klok (`since`).** Nieuw account: het aanmaakmoment. Bestaand account dat pas later een plan nodig kreeg: `existing_from` (niet het aanmaakmoment). `bingr_no_plan_since(uuid)`.
Build 203: had het account een abonnement of proef (ook een opgezegd of niet verlengd), dan telt de klok vanaf het einde daarvan (het laatste einde van de toegang: `expires_at`, `access_until`, `trial_until` of `revoked_at`), als dat later is dan het aanmaakmoment of `existing_from`. Een niet-afgeronde betaling (`incomplete`) telt niet als abonnement. Een account dat nooit een plan had, telt zoals eerder vanaf het aanmaken.

**Sandbox (TestFlight, build 204).** De app meldt bij `register_device` `sandbox: true` als StoreKit de omgeving `sandbox` geeft (`AppTransaction.shared`). `bingr_sandbox_install(uuid)` geeft een nieuw account zonder plan dan eenmalig 3 dagen volledige toegang vanaf het aanmaken (tijdelijke sandbox-Lifetime in `account_plans`, `premium_until`, vlag `sandbox`, einde ook in `sandbox_until`); niet voor testaccounts, accounts met een abonnement of accounts ouder dan 3 dagen. Daarna geldt de gewone regel (geen plan = `activation_required`) en tellen de 48 uur uit `bingr_no_plan_since` pas vanaf `sandbox_until`. De melding komt van de app zelf en is dus niet waterdicht: het enige wat een valse melding oplevert is 3 dagen toegang voor een nieuw account.

**Stappen** (`bingr_no_plan_stage`, gedeelde gevallen `docs/no_plan_cases.json`, Deno `supabase/functions/no-plan/logic.ts`):
| stap | wanneer |
| --- | --- |
| `new` | minder dan 24 uur sinds `since` |
| `mail1` | ≥ 24 uur, mail 1 nog niet verstuurd |
| `wait_mail2` / `mail2` | mail 2 ≥ 40 uur na `since` én ≥ 16 uur na mail 1 |
| `wait_delete` / `delete` | verwijderen ≥ 48 uur na `since` én ≥ 8 uur na mail 2 |
| `hold` | lopende betaling: niet verwijderen |
| `busy` | een mail wordt nu verstuurd (claim, 30 minuten) |
| `failed` | een mail is blijvend mislukt (bijv. adres bestaat niet): het account wordt **nooit** verwijderd zonder dat mail 2 aankwam |

Nieuw account: 24 / 40 / 48 uur. Een bestaand account dat al langer zonder plan is, krijgt dag 1 mail 1, minstens 16 uur later mail 2 en minstens 8 uur na mail 2 pas de verwijdering; nooit meteen verwijderen.

**Mails** (`mail.ts`, huisstijl `_shared/layout.ts`, afzender `BINGR_SMTP_FROM`, antwoorden naar support@bingr.online, bron `no-plan` in het verzendlogboek): mail 1 "Je Bingr-account staat klaar, kies een plan om te starten" / "Your Bingr account is ready, pick a plan to start"; mail 2 "Laatste kans: je Bingr-account wordt over 8 uur verwijderd" / "Last chance: your Bingr account will be deleted in 8 hours". Knop naar `https://bingr.online/upgrade/?lang=nl|en` (de plankeuze). **Taal:** `langFor(lang, land)`: opgeslagen `user_metadata.lang` (nl* = Nederlands, elke andere taal = Engels); zonder taal alleen land NL (`account_country`) = Nederlands; anders Engels. **Oud account:** staat in mail 1 "gisteren" alleen als het account hooguit 30 uur oud is; anders "eerder" (je hebt eerder een account gemaakt). Dienstmelding over het account: geen afmeldlink (zoals de andere accountmails), ook zonder nieuwsbrief-opt-in; alleen bevestigde adressen.

**Database** (`supabase/schema.sql`, blok `unittest no-plan`): `no_plan_notices` (user_id, stage `mail1|mail2`, claimed_at, sent_at, error; primaire sleutel user_id+stage = nooit dubbel; cascade bij verwijderen), `no_plan_runs` (aantallen per ronde met activiteit, blijft na verwijderen), `app_settings.no_plan` = `{mail: true, deletion: true, per_run: 50, per_day: 600, delete_per_run: 25}`. Functies (alleen service role): `bingr_no_plan_state`, `_claim`, `_mark`, `_delete_due`, `_delete_check`, `_run_log`, `_settings`.

**Planning.** pg_cron `bingr-no-plan` elk uur (minuut 23) roept `no-plan` actie `cron` aan (header `x-no-plan-secret` = `NO_PLAN_CRON_SECRET`, door de workflow Backend per deploy gezet). Per ronde hoogstens `per_run` mails (mail 2 gaat voor mail 1), hoogstens `per_day` per 24 uur (spreidt de eerste dag), SMTP-tempo van `_shared/mail.ts`; een tijdelijke SMTP-fout stopt de ronde (de rest wordt opnieuw geclaimd), een blijvende fout stopt het account. **Verwijderen staat standaard AAN (automatisch, afspraak van Léon 29-11-2026)** (`deletion: false`, uitzetten via het beheer): dan telt de ronde alleen `would_delete` (in `no_plan_runs`). Aan: hoogstens `delete_per_run` per ronde, elk account vlak ervoor opnieuw gecontroleerd (`bingr_no_plan_delete_check`), dezelfde routine als `device-auth` `delete_account` (profielfoto's, daarna `auth.admin.deleteUser`; alle tabellen gaan mee via cascade, aankopen blijven zonder koppeling aan het account). Logs: alleen aantallen en foutcodes.

**Beheer (functie `admin` in bingr-beheer; contract met de beheer-agent).** De adminfunctie roept RPC's aan met de service role:
- **`no_plan_overview`** -> `bingr_admin_no_plan_overview(p_recent int default 20)` (afgestemd met bingr-beheer PR #6): `{deletion_enabled, counts: {waiting_mail1, mail1_sent, mail2_sent, deletable, deleted}, hours: {mail1: 24, mail2: 40, delete: 48}, recent: [{stage: "mail1"|"mail2"|"deleted", at}], stages: {new, mail1, wait_mail2, mail2, wait_delete, delete, hold, busy, failed}, settings, totals_24h, totals_7d}`. `waiting_mail1` = nog geen mail 1; `mail1_sent` / `mail2_sent` = accounts in het traject met die mail verstuurd; `deletable` = stap `delete` (ook als verwijderen uit staat); `deleted` = totaal verwijderd. `recent` (1-100) en alle aantallen bevatten **geen e-mailadressen of id's**.
- Extra, niet in het overzicht: `bingr_admin_no_plan_list(p_stage text default null, p_limit int default 50, p_offset int default 0)` -> `{total, users: [{id, email, created_at, since, stage, mail1_at, mail2_at, hold}]}` (max. 200). Heeft e-mailadressen: alleen binnen de beveiligde adminfunctie, nooit loggen of in de repo.
- **`no_plan_set_deletion`** `{enabled: bool, confirm: true bij aanzetten}` -> `bingr_admin_no_plan_set_deletion(p_enabled boolean)` -> de instellingen (`deletion` aan of uit). Onomkeerbaar werk: het beheer toont eerst `counts.deletable` en eist `confirm: true`.
- Extra: `bingr_admin_no_plan_set_mail(p_enabled)` (noodrem voor de mails; zonder mails komt niemand bij het verwijderen).
- Voorbeeld en testmail: `no-plan` actie `admin_preview {stage, lang, older?}` -> `{subject, html}` en `admin_test {to, stage, lang: nl|en|both}` met header `x-no-plan-admin` = `NO_PLAN_ADMIN_SECRET` (maakt de workflow één keer zelf aan).

**Tests (blokkeren de deploy).** Deno `supabase/functions/no-plan/no_plan_test.ts` (stap, 24/40/48 uur, oud account, taal, mailteksten); SQL `supabase/tests/no_plan_test.sh` (kandidaten, nooit dubbel, retry, blijvende fout, tussentijds plan, testgebruiker, geband, lopende betaling, verwijderen uit/aan, per dag, rechten).

## Build 201: paywall-gaten dicht (server, versie 1.1.3)

Alleen server (`supabase/`); geen wijziging in de apps of het contract van de antwoorden, behalve de nieuwe foutcodes hieronder. Bestaande, actieve aankopen en abonnementen worden niet aangeraakt (geen terugwerkende intrekking, behalve de volledige terugbetaling/chargeback van punt 5 voor een nieuw event). Alles staat achter dezelfde schakelaars als Premium zelf: staat `premium.enabled` uit, dan is alles zoals voor build 201 (behalve de punten 2, 4 (register), 5, 6 en 7, die ook dan gelden).

1. **Gast-Lifetime van € 4,99.** `billing checkout` met `guest: true` zonder `plan` geeft **400 `plan_required`** zodra de groep web en Android meedoet (`groupOn(web)`); het oude gastaanbod bestaat dus alleen nog zolang Premium daar niet aan staat. Een bestaand account koopt het oude aanbod (`legacy_offer`) ingelogd, zoals altijd. Bij het koppelen weigert de database (`bingr_billing_claim`, `bingr_billing_claim_email`, dus ook de webhook en de trigger bij bevestigen) een oude gast-Lifetime (`billing_purchases.plan = 'lifetime'`) waarvan `paid_at` op of na `new_from_web` ligt terwijl `premium.enabled` aan staat (`bingr_billing_legacy_closed`). `billing claim` geeft dan **409 `legacy_offer_closed`**, het koppelen per e-mailadres koppelt niets; de aankoop blijft ongeclaimd (beheer: terugbetalen of handmatig koppelen met `bingr_admin_purchase_assign`, dat nooit geweigerd wordt). Een aankoop van vóór `new_from_web` blijft geldig en claimbaar, ook door een account dat pas daarna is aangemaakt ("eerst betalen, dan het account"); Premium Lifetime (`lifetime49`) valt hier nooit onder. De regel kijkt dus naar het moment van de aankoop, niet naar de leeftijd van het account: dat is het enige dat een legitieme oude gast niet raakt.
2. **Apple-abonnement na een terugbetaling.** `premium_subscriptions` krijgt `apple_signed_at`, `apple_last_transaction_id` en `revoked_at`. `saveAppleSub` (apple_verify en apple-notify) vraagt eerst `appleSubGuard` (`_shared/premium.ts`): een rij met status `revoked` blijft `revoked`, behalve voor een andere transactie die ná de intrekking is gekocht (`purchaseDate` > `revoked_at`); een oudere ondertekening (`signedDate`, bij notificaties die van de notificatie zelf) of een korter einde dan wat er staat wordt genegeerd; een verlopen rij verlengt alleen met een later einde. Een genegeerde boodschap verandert niets (behalve het koppelen van een rij zonder account aan het account dat apple_verify aanroept). apple_verify geeft voor een ingetrokken rij **409 `transaction_revoked`**, apple-notify meldt `premium_ignored_<reden>`. Bestaande revoked-rijen krijgen `revoked_at = updated_at`.
3. **Oud Apple-Lifetime-product (€ 4,99).** `apple_verify` weigert `nl.lrvdlinden.bingr.lifetime` met **400 `bad_transaction`, `reason: "legacy_product_closed"`** als Premium voor de Apple-groep meedoet op het moment van de AANKOOP (`purchaseDate`, anders nu), of als het account een web-/Android-account is dat Premium moet kopen (`appleLegacyBlocked`, gerekend op het moment van aankoop). Een aankoop van vóór die momenten blijft geldig en claimbaar (herstellen, nieuw account). Het nieuwe product `bingr.lifetime4999` en de abonnementen vallen hier niet onder.
4. **Proef herhalen.** Nieuw register `premium_trial_register` (geen verwijzing naar `auth.users`, dus het blijft staan als het account verwijderd wordt): alleen hashes, nooit een e-mailadres. `email_hash` = SHA-256 van het genormaliseerde adres (`bingr_trial_email_hash`: kleine letters, `+tag` weg, bij gmail.com/googlemail.com ook de punten), `card_fingerprint` = Stripe-kaartvingerafdruk (`default_payment_method.card.fingerprint`, best effort), `stripe_subscription_id`. Een rij komt er alleen bij een daadwerkelijk gestarte proef (trigger op `premium_trials`, en `bingr_premium_trial_check` in de webhook), nooit bij het aanmaken of verwijderen van een account (een verwijderd no-plan-account zonder proef schrijft niets). `trial_eligible` is false zodra het adres in het register staat (`bingr_premium_trial_seen`, in `premiumInfo`): checkout geeft dan geen `trial_period_days`. Komt toch een proef binnen (gastcheckout, ander adres met dezelfde kaart), dan zegt de webhook dat abonnement meteen op bij Stripe (`DELETE subscriptions/<id>`: annuleren, klantgegevens blijven; er is nog niets betaald), legt het lokaal vast als `expired` zonder proef en geeft geen toegang (`trial_repeat_canceled`). Een storing in het register laat een betaling nooit mislukken (de proef gaat dan door). Bewaartermijn 24 maanden (`bingr_premium_sweep`); lopende proeven van vóór deze build worden eenmalig overgenomen. Apple bepaalt zelf de introductieproef per Apple ID; daar is alleen `trial_eligible` (UI) te sturen.
5. **Terugbetaling en chargeback van een abonnement.** `charge.refunded` (volledig) en `charge.dispute.created` voor een abonnementsbetaling (`premium_payments`) zetten het abonnement op `revoked` (geen toegang, `will_renew` false), werken de spiegel in `account_plans` bij (een gekochte Lifetime blijft) en zeggen het abonnement bij Stripe op (`DELETE`; 404 = al weg = goed; een andere fout geeft 500 zodat Stripe het opnieuw stuurt). Idempotent; een later Stripe-event (`updated`/`deleted`) zet een ingetrokken abonnement nooit terug (alleen een nieuwe `sub_…` doet dat). Een gedeeltelijke terugbetaling blijft alleen een bedrag in `premium_payments.refunded_amount`. De handtekening blijft verplicht.
6. **Kinderprofielen via de leesbare kopie.** De trigger `bingr_account_data_legacy` (rol `authenticated`) haalt `kids` weg bij een kinderprofiel dat niet al in de bestaande kopie stond, voor accounts zonder Lifetime-niveau (`bingr_is_lifetime`: zelfde betekenis als `effectivePlanRow`; een verlopen abonnementsspiegel telt niet). `readProfiles` doet hetzelfde bij het samenvoegen (`limitPlainKids`): `kids` in de leesbare kopie telt alleen als het profiel al als kinderprofiel in de versleutelde lijst staat (bestaande kinderprofielen blijven dus altijd staan, zoals bij `put_profiles`). Accounts zonder versleutelde lijst (nog niet overgezet) en Lifetime worden niet aangeraakt. `profiles_legacy` blijft op `"auto"` (zie hierboven): `"off"` weigert alle rechtstreekse schrijfacties van apps van vóór build 146 en kan pas als `bingr_profiles_status()` geen `accounts_with_old_devices` en geen `legacy_writes_30d` meer toont; dat is een bewuste keuze van Léon in het beheer, niet van deze build.
7. **Proxy's zonder plan.** `_shared/access.ts` (`activationRequiredFor`) is de regel van `stream_start` (build 167/168/181), nu gedeeld. `web-proxy` (platform `web`; `token`, `os`/`osfile`, `probe`, de POST-proxy en het GET-pad met token), `ratings` en `introdb` (platform uit de User-Agent: Apple-apps `ios`, de rest `web`) geven **403 `activation_required`** (`{plan:"free", premium:true}`) aan een account dat een plan moet kiezen; "geweigerd" onthouden ze 30 s, "mag" 1 tot 5 min. `os`/`osfile` (de OpenSubtitles-serversleutel) eisen daarnaast Lifetime-niveau (`features.opensubtitles`): anders **403 `feature_locked`** (`feature: "opensubtitles"`). Inloggen, `entitlements`, `billing` en de plankeuze zelf blijven werken. Een databasefout laat het toe (zoals `stream_start`). `title-meta` is de openbare deelpreview zonder inloggen en blijft zoals hij is.
8. **Tijdzone van de Premium-instellingen.** `bingr_admin_premium_settings` weigert (`bad_premium_settings`) een `new_from_web`, `new_from_apple` of `existing_from` die in de aanroep staat zonder expliciete offset (`Z` of `+01:00`): zonder offset leest Postgres de tijd als UTC. Al opgeslagen waarden worden niet opnieuw gecontroleerd. De standaard (`existing_from` = `2026-12-01T00:01:00+01:00`) heeft een offset; de productiewaarden zijn niet aangepast.

**Tests.** `supabase/functions/_shared/paywall_201_test.ts` (Deno; stap *Unittests (build 201, paywall-gaten)* in de workflow Backend) en in SQL `supabase/tests/premium_test.sql` (proefregister, claimen van de oude gast-Lifetime, tijdzone, kolommen) en `profiles_test.sql` (kinderprofielen in de trigger), via de bestaande stappen van de workflow.

## Build 201: verplichte update (server, functie `app-update`)

Doel: een blokkerende popup "werk de app bij" in de apps, door Léon aan en uit te zetten in het beheer (tab App-update in
beheer.bingr.online, de Beheer-app en LRbeheer). Wie een oudere build heeft dan het ingestelde minimum, krijgt hem. De
schakelaar is **per platformgroep**, omdat Apple pas later in de store staat: `apple` (ios, ipados, tvos, macos) en `android`
(android, androidtv). Web en Windows krijgen hem niet. **Standaard uit.** Geen changelog-punt.

**Instelling** `app_settings.app_update` (service role; `supabase/schema.sql`, blok `unittest app-update`, idempotent):
`{"apple": {"enabled": false, "min_build": 0, "url": null}, "android": {"enabled": false, "min_build": 0, "url": null}}`.

**Publieke functie `app-update`** (`supabase/functions/app-update`, `verify_jwt = false`, CORS `*`, geen login):
- POST `{platform: "ios"|"ipados"|"tvos"|"macos"|"android"|"androidtv", build: <geheel getal>}` (met `apikey` = publishable key)
  -> 200 `{ok: true, required: bool, min_build: int, url: string|null}`.
- `required` = de groep staat aan **en** `build < min_build`. `url` = de ingestelde https-link, anders de standaardlink:
  apple -> `https://apps.apple.com/nl/app/bingr/id6821401598`, android -> `https://bingr.online/apk`. `min_build` wordt ook
  teruggegeven als de groep uit staat (`required` is dan altijd `false`).
- Onbekend platform (ook `web`, `windows`), ontbrekende of ongeldige `build` (geen geheel getal 0..1.000.000), geen JSON:
  400 `{ok: false}`. GET: 405 `{ok: false}`. Meer dan 60 verzoeken per minuut per IP (gehasht met een zout per instantie): 429 `{ok: false}`.
- Een fout aan de serverkant (instelling niet te lezen) geeft 200 met `required: false`: een storing blokkeert nooit een app.
- Geen persoonsgegevens: het IP-adres wordt alleen gehasht voor de limiet gebruikt en nergens bewaard of gelogd. De instelling wordt 30 seconden onthouden.

**App-gedrag** (voor de apps in build 201 en nieuwer): bij het openen (en daarna hooguit eens per paar uur) `app-update`
aanroepen met het eigen platform en de eigen build; bij `required: true` een blokkerende popup met een knop naar `url`;
bij een fout of netwerkprobleem niets tonen.

**Beheer** (functie `admin` in bingr-beheer, alleen service role):
- RPC `bingr_admin_app_update_get()` -> de instelling hierboven (ontbrekende waarden aangevuld met de standaard).
- RPC `bingr_admin_app_update_set(p_group text, p_enabled boolean, p_min_build int, p_url text)` -> de nieuwe instelling. Alleen de
  genoemde groep verandert. Controle: groep `apple` of `android`, `p_min_build` 0..100000, `p_url` alleen `https://` (max. 500 tekens,
  zonder spaties) of leeg (= standaardlink); anders fout 22023 (`bad_app_update_group|enabled|min_build|url`).
- Acties `app_update` en `app_update_set` van `admin` (zie bingr-beheer); elke wijziging komt in `admin_audit`.

**Tests (blokkeren de deploy).** Deno `supabase/functions/app-update/app_update_test.ts`; SQL `supabase/tests/app_update_test.sh`
(standaard uit, per groep zetten, validatie, twee keer draaien, rechten). Workflow *Backend* deployt de functie en test 400/405/CORS.

### Oudere builds (zonder popup)

Alleen builds met de popup (build 201 en nieuwer) kunnen `app-update` gebruiken. Voor oudere builds is onderzocht wat de server kan:
- **Mededelingen (`announcements`)**: de tabel heeft alleen titel, tekst (nl/en), einddatum en e-mailvelden; **geen** platform-, build- of link-veld.
  `device-auth` `announcements` geeft sinds build 117 altijd een lege lijst, en geen Apple-build (Shared/Account/AccountService.swift),
  Android-build (Root.kt) of webspeler vraagt ze nog op. De in-app mededelingen bestonden van build 62 tot en met 116; de beheeracties
  om ze te maken zijn weggehaald (build 14 van de Beheer-app). Voor builds vanaf 117 is dit dus geen werkend kanaal, en voor oudere
  builds hebben mededelingen geen knop en geen doelgroep: **niet gebouwd**.
- **Pushmeldingen (docs/PUSH.md)** zijn het kanaal dat wel werkt voor oudere builds: een beheerbericht (`admin_send`) heeft een
  optionele https-`url` waar tikken op de melding uitkomt. Doelgroep sinds build 201 ook `{platforms: [...], below_build: N}` (alleen
  apparaten met `app_build < N`; onbekend telt als 0; zelfde mechanisme als de releasemelding). Het beheer heeft daarvoor de knop
  "Oude builds" (sjabloon: platformgroep, N, link naar de App Store of de APK).
- Grenzen: alleen toestellen die pushmeldingen hebben toegestaan en zich geregistreerd hebben (iPhone, iPad, Mac en Android, vanaf de build
  waarin push kwam, ruim vóór build 146); tvOS, Android TV, de webspeler zonder toestemming en builds van vóór push zijn **niet** te
  bereiken. Een melding blokkeert niets: het is een bericht, geen verplichte popup.

## Trakt-koppeling: bescherming tegen verouderde tokens en diagnose (server, geen buildnummer)

Aanleiding: een afspeelgeschiedenis in Bingr die niet in Trakt staat. Een Trakt-refreshtoken is **eenmalig**: verversen maakt
het oude token ongeldig (`invalid_grant`). Het verversen gebeurt op de apparaten (de server houdt alleen de sleutels en de
opgeslagen `connections`); `put_state` voor `connections` was last-write-wins, dus een apparaat met een achterstand kon het
nieuwere token in het account terugzetten naar het oude, al ingeleverde token. Daarna weigert Trakt het token op elk
apparaat dat het uit het account overneemt, en stoppen scrobbles en de wachtrij stilletjes.

**`put_state` op `connections` (server).** De server voegt het binnenkomende document samen met het opgeslagene:
- Het Trakt-token met de **laatste `trakt.expiresAt`** wint (die komt van Trakt zelf, `created_at + expires_in`, dus de klok van
  het apparaat doet er niet toe), ook als het binnenkomende document een nieuwere `updatedAt` heeft.
- Een document zonder sleutel `trakt`, of met een `trakt` zonder `refreshToken` of met een kapotte `expiresAt`, wist een geldig
  token nooit.
- `trakt: null` (bewust uitloggen) wint alleen als `updatedAt` van het document niet ouder is dan het opgeslagene.
- `opensubtitles` en de rest volgen de aanvraag. Lezen, samenvoegen en schrijven gaan als compare-and-swap op `updated_at`
  (gelijktijdige schrijvers: opnieuw lezen en samenvoegen, max. 4 rondes).
- Antwoord: `{ok, updatedAt}`, en als de server iets heeft behouden ook `kept` (`trakt_token` | `trakt_clear` | `trakt_missing`)
  en `data` (het samengevoegde document). **Apps:** bij `kept` het meegegeven `data` overnemen (geen nieuwe `put_state`), en
  níet het eigen oudere token blijven gebruiken. Oudere apps negeren de extra velden en lezen het goede token bij de volgende `get_state`.
- Dit vervangt niet de afspraak uit "Alle overige gegevens via het account": eerst `connections` lezen vóór een verversing, en na
  een verversing meteen schrijven. Twee apparaten die op hetzelfde moment verversen met hetzelfde refreshtoken kan de server niet
  voorkomen (de tweede krijgt `invalid_grant` van Trakt); de apps lezen dan `connections` opnieuw en nemen het nieuwere token over.

**Diagnose: `trakt_report`.** `{"action":"trakt_report","kind":"<soort>","platform":"<platform>","n":1}` (ingelogd, max. 120 per uur
per account). Toegestane soorten: `refresh_ok`, `refresh_invalid_grant`, `refresh_failed`, `reauth_required`,
`adopted_server_token`, `queue_flush_ok`, `queue_flush_failed`, `queue_skipped_no_entitlement`, `queue_skipped_no_token`, `token_missing`.
De server telt per dag, platform en soort in `trakt_sync_stats` (geen account, geen token, geen titel; 90 dagen) en zelf ook
`conn_put`, `conn_kept_token`, `conn_kept_clear`, `conn_kept_missing`, `conn_linked`, `conn_cleared`, `conn_replaced`,
`conn_conflict`, `config_trakt_denied` (geen Trakt-sleutels: geen Lifetime) en `config_trakt_unknown` (plan niet te bepalen).
Lezen: `select * from bingr_trakt_stats(14)` (service role). Een hoge `config_trakt_denied` bij `tvos` terwijl er Lifetime-accounts
op zitten wijst op een plan dat de server als Gratis ziet; veel `refresh_invalid_grant` naast weinig `conn_kept_token` op een
ander platform op een race tussen apparaten.

**Wanneer is `features.trakt` uit voor een Lifetime-account?** Alleen als `effectivePlanRow` de rij Gratis maakt: een gekochte
Lifetime met `premium_until` in het verleden (tijdelijke Apple-sandbox-Lifetime van een account dat geen testaccount is,
3 dagen) en een abonnementsspiegel (`source = subscription`) zonder lopend einde. Legacy, admin, cadeau, `source` leeg en
gekocht zonder einde blijven Lifetime, ook met `sandbox = true` of een oud `premium_until` (`trakt_access_test.ts`).
`bingr_sandbox_install` (build 204) zet een Lifetime die tegelijk is toegekend niet meer terug naar 3 dagen.

## Build 235 (server): veerkrachtiger streams, revisies, AVG en sluitende limieten

Alles hieronder is **achterwaarts compatibel**: bestaande apps blijven werken zonder aanpassing; nieuwe velden en acties zijn optioneel.
Tests: `supabase/tests/backend235_test.sql` (SQL, op het volledige schema), `_shared/state_patch_test.ts`, `_shared/account_action_test.ts`,
`_shared/cors_test.ts`, `web-proxy/os_redirect_test.ts`, `push/push_test.ts`.

### 1. Streams blijven niet meer te lang bezet

**Onderzoek.** Een stream telt mee tot 90 s na de laatste `stream_ping` (`STREAM_TTL_MS` in device-auth; de apps pingen elke 30 s:
`StreamSession.swift` (iOS/tvOS/macOS), `Streams.kt` (Android), `account.js` (web)). Blijft een stream na stoppen "bezet" ("geen vrije plekken"), dan
zijn er twee oorzaken:

1. `stream_stop` komt niet (goed) aan: app gesloten zonder netwerk, of met een **verlopen access token**. Een verlopen token geeft bij `stream_stop`
   bewust `{ok:true}` (401 wordt stil genegeerd, de app mag niet blijven hangen) zonder iets te doen; de stream telt dan nog tot 90 s. De server
   kan dit niet veilig oplossen: een token zonder geldige handtekening en verloopdatum accepteren is een gat. **Advies voor de apps (volgende build):**
   vernieuw de sessie vóór `stream_stop` als het token binnen 60 s verloopt, en probeer `stream_stop` één keer opnieuw na een 401.
2. Een stream die al "dood" is maar nog geen 90 s geleden pingde, houdt een plek bezet voor een nieuwe `stream_start` van een ander apparaat.

**Wat de server nu doet (build 235):**

- `stream_stop` is **één databasetransactie** (`bingr_stream_stop`, met hetzelfde slot per account als `stream_start`): kijktijd bijschrijven, geschiedenis
  afsluiten, stream weg, en bij `by_device_id` de markering "gestopt op een ander apparaat". Idempotent: zonder lopende stream is het een no-op.
  Antwoord `{ok:true}` plus nieuw, optioneel `was_active` (true/false). Een database zonder de functie valt terug op de oude stappen.
- **"Waarschijnlijk stuk" telt niet mee (`p_stale_seconds`, standaard 45 s = 1,5 × pingelinterval).** Komt `stream_start` bij de limiet (`stream_limit`)
  en heeft een ander apparaat van **hetzelfde account** een stream zonder ping sinds > 45 s, dan wordt die stream (alleen zoveel als nodig, oudste eerst)
  beëindigd: kijktijd tot de laatste ping, geschiedenis afgesloten, markering gezet. Dat apparaat krijgt bij zijn volgende `stream_ping`
  `{stopped:true, reason:"stopped_remotely", by_device_name}` en moet opnieuw `stream_start` doen; de limiet geldt dan weer volledig.
- **Misbruik:** streams met een verse ping (< 45 s) tellen altijd mee, dus gelijktijdig kijken komt nooit boven de limiet uit; wie pings achterhoudt
  verliest zijn eigen plek (eerst de ander, bij de volgende ping hijzelf). Alleen de eigen streams van het account tellen, nooit die van een ander account.
  Schakelaar: function-secret `BINGR_STREAM_STALE_S` (`0` = uit, zoals vóór build 235; waarden < 30 of ≥ 90 worden door de database genegeerd).
- **TTL: voorstel, niet doorgevoerd.** Regel: TTL ≥ 2 × interval + marge. Met interval 30 s en 15 s marge kan de TTL van 90 naar **75 s** zonder gevolgen voor
  gezonde apps. Eerst de 45 s-regel laten draaien en in het beheer kijken of "geen vrije plekken" nog voorkomt; pas dan `STREAM_TTL_MS` (device-auth,
  en de default van `bingr_stream_account`) en de tekst over 90 s in dit document aanpassen. Korter dan 75 s raakt apps die op de achtergrond pingen
  (iOS kan timers uitstellen) en is daarom niet voorgesteld.

### 2. Revisies en `patch_state` (contract voor BingrTrack en andere schrijvers)

`account_state` heeft per sectie een revisie `rev` (bigint, begint op 1, **+1 bij elke schrijfactie**, ook van oudere code die rechtstreeks schrijft).

| Actie | Aanvraag | Antwoord |
|---|---|---|
| `get_state` | `{sections?:[naam…]}` | `{sections:{naam:{data, updatedAt, rev}}}`. `rev` is nieuw; oudere apps negeren het. |
| `put_state` | `{section, data, base_rev?}` | `{ok, updatedAt, rev}`. Zonder `base_rev`: zoals voorheen (de laatste schrijver wint), met de nieuwe `rev` in het antwoord. Met `base_rev` (integer ≥ 0; `0` = "alleen aanmaken"): klopt hij met de revisie op de server, dan wordt geschreven; anders **409** `{error:"conflict", rev, data, updatedAt}` met de actuele revisie en het actuele document (niets geschreven). Ongeldige `base_rev` → 400 `bad_base_rev`. |
| `patch_state` | `{section, list?, ops:[{op:"set"\|"remove", id, value?}]}` | `{ok, rev, updatedAt, changed, list:[…]}` (de lijst na de wijziging) |

- **Conflict afhandelen (put_state):** lees uit `data` van het 409-antwoord de actuele sectie, voeg je eigen wijziging opnieuw toe, en probeer `put_state` opnieuw met
  `base_rev = rev` uit het antwoord. Voor lijsten op id (Mijn lijst, BingrTV-keuzes) is `patch_state` beter: geen lees-wijzig-schrijf meer aan de kant van de app.
- **`patch_state`** past de wijzigingen op de server toe op het zojuist gelezen document en schrijft met een compare-and-swap op `rev` (onder een slot per account en
  sectie, opnieuw lezen bij een gelijktijdige schrijver, max. 6 rondes, daarna 503 `try_again`). Een gelijktijdige wijziging van een ander apparaat gaat dus niet verloren.
  - `list`: de naam van de lijst in het document (standaard `"myList"`; bv. `"watched"`). Alleen `[A-Za-z][A-Za-z0-9_]{0,39}`; nooit `pin`, `pinHash`, `removed`, `updatedAt` (400 `bad_list`).
    Bestaat de sleutel maar is het geen array: 400 `bad_list`. Bestaat hij niet: hij wordt een lege lijst.
  - `ops` (1 t/m 200): `id` is de **exacte** sleutel van het element (`e.id`, of het element zelf als het een kale string is); 400 `bad_ops` bij een ongeldige op.
    - `set`: vervangt het element met dat id door `{...value, id}` (zonder `value`: `{id, at: <nu ISO>}`; staat het er al en is er geen `value`: niets doen). Een grafsteen voor dat id vervalt.
    - `remove`: verwijdert alle elementen met dat id en zet `removed.<list>[id] = <nu ISO>` (de grafsteen-conventie van SYNC221.md; grafstenen ouder dan 90 dagen verdwijnen). Een onbekend id is geen fout en maakt geen grafsteen.
    - Ops worden in volgorde toegepast. Verandert er niets, dan wordt er niets geschreven (`changed:false`, `rev` ongewijzigd). `updatedAt` van het document wordt bij een wijziging gezet; alle andere sleutels blijven onaangeroerd.
  - Fouten: 400 `bad_section` (ook voor `connections`: die heeft zijn eigen samenvoeglogica), 413 `too_large` (> 1 MB) / `too_many_sections`, 429 `rate_limited` (120 per minuut), 500 `decrypt_failed` (het bestaande document is onleesbaar: er wordt nooit overschreven), 503 `try_again`.
- **`connections`:** `put_state` geeft ook hier `rev`, maar controleert `base_rev` niet (de server voegt de koppelingen zelf samen, zie "Trakt-koppeling").
- **Deploy-volgorde:** schema eerst (doet de workflow); zonder `bingr_state_put` valt `put_state` terug op schrijven zonder revisie.

### 3. Opruimen via pg_cron

`bingr_cleanup()` heeft **één definitie** in `schema.sql` (eerder vier, waarvan de laatste won) en draait elke 10 minuten via pg_cron (taak `bingr-cleanup`,
net als de andere taken in het schema). De 5-10% "bij toeval" in `start` en `stream_start` van device-auth is vervallen. Een nieuwe opruimregel komt alleen in die ene functie.

### 4. Limieten die sluiten bij een databasefout

Gevoelige acties sluiten nu bij een fout in de limiet-tabel (503 `{error:"try_again"}`; geen enkele limiet blijft dan "open"): `delete_account`, `export_account`, `request_account_confirmation`,
`confirm_account_action`, de koppelcodes (`start`, `code_info`, `approve`, foute codes), de wachtwoordcontrole en het **aanmaken van een supportticket** (functie `support`, ook 503 `try_again` in plaats van 500).
De functie `login` geeft bij een fout in `bingr_login_begin` nu 503 `login_unavailable` in plaats van zonder blokkade per account door te laten (Auth gebruikt dezelfde database, dus inloggen
lukte dan toch vrijwel niet). Overige limieten (diagnose, profielen, patch, Trakt) blijven open bij een databasefout. De Custom Access Token hook (`bingr_access_token_hook`) blijft fail open (een fout daar mag Auth niet breken).

### 5. AVG: gegevens downloaden en account verwijderen zonder wachtwoord

| Actie | Aanvraag | Antwoord |
|---|---|---|
| `export_account` | `{password}` (ingelogd) | `{ok, exported_at, data}`: JSON met account, profielen, bronnen, gegevens per onderdeel (`sections`), apparaten, abonnement, aankopen (aankopen, abonnementen, betalingen), supporttickets met berichten en e-mailvoorkeuren. Max. 3 per uur per account, 10 per uur per IP (429 `rate_limited`). |
| `delete_account` | `{password}` (ingelogd) | zoals voorheen |
| `request_account_confirmation` | `{kind:"delete_account"\|"export_account", lang?}` (ingelogd) | `{ok, sent:true, expires_in:900}`: mail naar het adres van het account. 3 per uur per account, 10 per IP. 503 `unavailable` zonder SMTP. |
| `confirm_account_action` | `{kind, token}` (**zonder** inloggen; het token is het bewijs) | `delete_account`: `{ok}`; `export_account`: `{ok, exported_at, data}`. 404 `invalid_token` bij een onbekend, verlopen of al gebruikt token; max. 10 per 10 minuten per IP. |

- **Accounts zonder wachtwoord** (magic link, tv-koppeling; `bingr_has_password` is false): `delete_account` en `export_account` zonder `password` geven **403** `{error:"confirmation_required", via:"email"}`
  (vroeger `wrong_password`, oude apps tonen gewoon een fout). De app toont dan "We sturen je een e-mail" en roept `request_account_confirmation` aan. Accounts mét wachtwoord mogen dezelfde mailweg ook gebruiken (wachtwoord vergeten).
- **Token:** 256 bit willekeurig (base64url, 43 tekens), alleen de SHA-256 staat in de database (`account_action_tokens`), **15 minuten** geldig, **één keer** te gebruiken (atomair), een nieuwe mail laat de vorige vervallen, weg bij het verwijderen van het account en bij het opruimen.
- **Link in de mail:** `https://bingr.online/account/bevestigen/?a=verwijderen#t=<token>` (of `a=exporteren`). Het token staat in het **fragment** (`#`): het gaat niet naar servers of logs. De pagina (bingr-website) toont eerst een knop ("Ja, verwijder mijn account" / "Download mijn gegevens") en doet pas na de klik de POST naar `confirm_account_action`, zodat een mailscanner die de link alleen ophaalt niets uitvoert. Bij `export_account` bewaart de pagina `data` als bestand `bingr-gegevens.json`.
- **Wat niet in de export zit:** wachtwoorden en geheimen (`secrets` van bronnen: alleen de namen, de waarden zijn `[verborgen]`), tokens (Trakt, OpenSubtitles), pincodes en hun hash, wachtwoorden en geheime query-parameters in bron-URL's, toegangstokens van tickets, IP-hashes, interne notities en betaal-/klantnummers van Stripe of Apple. Dit staat vast in `_shared/account_export.ts`.
- De aankopen blijven na verwijderen bestaan zoals beschreven onder "Bewaarplicht" (fiscaal, 7 jaar).

### 6. CORS

`device-auth` en `push` geven `Access-Control-Allow-Origin` alleen nog aan `https://bingr.online` (en `www.`, `track.`, `support.`, `beheer.`), `localhost` en de oorsprong `null` (de Apple-schil van BingrTrack laadt `web/` via `file://` en stuurt
`Origin: null`). De native apps en pg_cron sturen geen `Origin`: voor hen verandert er niets. Extra origins: function-secret `BINGR_CORS_EXTRA` (komma's). De functies eisen een Bearer-token; CORS is geen vervanging daarvan.
`web-proxy` had dit al (GET met token blijft open voor Chromecast).

### 7. web-proxy: OpenSubtitles

De API-aanvragen (`osApi`) volgen geen doorverwijzing meer automatisch (`redirect: "manual"`, de kopregel `Api-Key` ging anders mee naar elke bestemming). Een doorverwijzing wordt alleen gevolgd als de nieuwe bestemming opnieuw aan dezelfde regels voldoet
(https, `api.opensubtitles.com` of `vip-api.opensubtitles.com`, standaardpoort, geen gebruikersinfo, pad `/api/v1/<toegestaan>`), max. 3 stappen; anders 502 `redirect_not_allowed`. **Peer-IP na het verbinden:** de `fetch` van Deno laat het IP van de verbinding niet zien, dus controleren kan daar niet; de hosts zijn vast. De vaste-IP-variant
(`BINGR_PROXY_PIN_IP=1`, verbinden met een gecontroleerd adres) staat **uit** (brak op 27-10 IPTV-servers) en blijft opt-in.

### 8. Push

Dubbele meldingen dempen: releasemeldingen vervangen elkaar per platformgroep (APNs collapse-id, FCM `collapse_key`, Web Push `Topic` = `rel-<groep>`), antwoorden van support per ticket (`sup-<nummer>`), herinneringen en beheerberichten per bericht (zoals voorheen).
Web Push `Urgency`: herinneringen en supportantwoorden `high`, releases en beheerberichten `normal`. `bingr_push_finish` wordt per 25 meldingen aangeroepen in plaats van pas na de hele batch: wordt de functie halverwege afgebroken, dan blijven bezorgde meldingen niet op `sending` staan (ze werden na 3 minuten opnieuw verstuurd = dubbele melding).

### 9. Schema veiliger uitrollen

De workflow *Backend* laadt vóór de deploy het hele `schema.sql` **twee keer** in een lege, tijdelijke Postgres met een nabootsing van Supabase (`supabase/tests/schema_full_test.sh`, `full_stub.sql`) en draait de SQL-tests; een fout stopt de deploy voordat de productie is aangeraakt.
Destructieve wijzigingen komen voortaan als genummerd bestand in `supabase/migrations/` (zie README daar): één keer, in één transactie, vastgelegd in `bingr_migrations`, na `schema.sql`. De antwoorden van de Management API worden niet meer ongefilterd in het log gezet.

### 10. Bewust niet gedaan

Tweestapsverificatie en Jellyfin/Plex/Emby-bronnen zijn te groot voor deze ronde; de aanpak staat in `docs/2FA_ONTWERP.md` en `docs/MEDIASERVERS_ONTWERP.md`.
