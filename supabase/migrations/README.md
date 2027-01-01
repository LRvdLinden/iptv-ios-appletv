# Genummerde migraties (destructieve wijzigingen)

`schema.sql` is bewust **herhaalbaar** (`create ... if not exists`, `create or replace`): elke deploy draait het hele bestand
opnieuw. Dat is veilig voor toevoegen, maar niet voor wat iets **wegdoet of omzet**: kolom of tabel verwijderen, type wijzigen,
gegevens verplaatsen, een `not null` of unieke regel toevoegen aan bestaande rijen. Zulke wijzigingen komen hier, als genummerd bestand:

    supabase/migrations/0001_korte_naam.sql
    supabase/migrations/0002_volgende.sql

Regels:

- Naam `NNNN_kleine_letters_met_underscores.sql`, oplopend en zonder gaten (`0001`, `0002`, ...). `python3 supabase/migrations/run.py --check` controleert dat.
- Een bestand draait **één keer** op de echte database, na `schema.sql`; het wordt vastgelegd in `public.bingr_migrations` (kolom `name` = bestandsnaam zonder `.sql`). Wijzig een bestand dat al gedraaid heeft nooit; maak een nieuwe.
- Schrijf ze veilig: begin met een controle (`if exists ...`), doe niets als de situatie al klopt, en maak eerst een kopie van wat je wegdoet (bv. `create table ..._backup_<datum> as select ...`) als herstel nodig kan zijn. De runner zet elk bestand in één transactie (`begin; ...; commit;`): schrijf dus geen eigen `begin`/`commit`.
- Zet de nieuwe definitie (zonder het oude) ook in `schema.sql`, zodat een lege database na `schema.sql` al klopt; de migratie haalt dan alleen het oude weg of zet bestaande gegevens om.
- De controle op een tijdelijke Postgres (`supabase/tests/schema_full_test.sh`, in de workflow *Backend* vóór de echte deploy) laadt `schema.sql` twee keer en draait daarna alle migraties in volgorde. Een fout daarin stopt de deploy voordat de productie is aangeraakt.
- `0000_voorbeeld.sql.example` laat de vorm zien (de uitgang `.example` draait nooit).

De workflow *Backend* draait `python3 supabase/migrations/run.py` na het schema. Zonder secrets (`SUPABASE_ACCESS_TOKEN`, `SUPABASE_PROJECT_REF`)
doet de runner niets (alleen `--check` en `--list` werken lokaal).
