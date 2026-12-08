# Automatic invoicing: implementation and local verification

## Architecture audit

Maestro's active mobile client is Flutter in `maestro-mobile`. The Supabase
schema, RPCs, RLS and Edge Functions are in `supabase`. The older Java and
SQLite modules remain in the repository and were not changed. Before this
work, there were no invoice tables or invoice screens. Payments are recorded
through `maestro_record_payment`; lesson fees are held on `lessons.price`.
Teacher/student balances are lesson charges for `NOTHING`, `PRESENT` and
`ABSENT` minus `payments.amount`. `CANCELED` and `MOVED` carry no charge in
that calculation. Recording a prepayment may create future lesson rows.
Student finance display is controlled by `student_portal_access`; parent
finance display requires both `parent_access` and `parent_students` grants.

The invoicing module references those lesson and payment rows. Creating or
finalizing an invoice does not insert a lesson, payment or balance adjustment.
It snapshots the financial and contact information at finalization. Included
tax is a portion of the existing lesson price, so tax never adds debt. The
teacher's studio currency is the currency of the underlying lesson charges.
Existing payments are allocated to issued invoices, including prepayments.
Payment corrections consume unallocated prepaid credit before reducing an
invoice allocation; the existing payment rows remain the source of truth.
The unique `invoice_lesson_claims.lesson_id` key prevents the same lesson
from appearing on two active finalized invoices. A charged lesson linked to
an invoice must be voided before its price, date, student, teacher or charged
versus uncharged status is changed.

## Files

- `supabase/migrations/20261207100000_automatic_invoicing.sql`: settings,
  invoices, items, lesson claims, allocations, delivery, notifications,
  audit events, RLS, checked RPCs, payment and lesson triggers.
- `supabase/functions/invoice-pdf/index.ts` and
  `supabase/functions/_shared/invoice_pdf.ts`: authenticated server PDF.
  Fonts and their license are in `_shared/fonts`.
- `supabase/functions/invoice-worker/index.ts`: server-only generation,
  reminders and email worker; mock email is the default.
- `supabase/snippets/schedule_invoice_worker.sql`: optional staging Cron
  configuration using Vault and pg_net. It is not a migration.
- `maestro-mobile/lib/services/invoice_service.dart` and
  `maestro-mobile/lib/screens/invoice_panel.dart`: invoice queries, teacher
  actions, student/parent read-only history and PDF sharing.
- `maestro-mobile/lib/screens/invoice_settings_card.dart`: teacher settings.
- Payments, Settings, student profile, student portal and parent portal
  screens: invoice entry points without changing their payment flow.
- `supabase/tests/database/automatic_invoicing.sql`: rollback-only local
  financial and RLS test using the synthetic seed.
- `supabase/tests/invoice_api_smoke.py`: read-only local REST/RPC/PDF access
  test; requires an issued local Aria invoice and finance permission.

## Security boundaries

All invoice tables have RLS. Authenticated clients have read access to the
tables needed for their UI and no direct invoice/payment write privileges.
Teacher mutation goes through security-definer RPCs that derive the teacher
from the signed-in user. Student invoice reads require an active portal
finance permission. Parent reads require active links and both finance grants.
The PDF function validates the user JWT and then reads through RLS using that
JWT; it does not hold a service-role key. It returns bytes with `no-store` and
no public Storage URL. The worker accepts a separate random server secret,
uses the service-role key only in Edge runtime, and checks recipient access
again before delivery. Provider credentials remain server side.

The delivery log claims work with row locks. Resend receives a per-log
`Idempotency-Key`. An ambiguous delivery more than 23 hours old is held for
teacher review, because Resend retains keys for 24 hours. Teacher resends
create a new auditable delivery record. Automatic reminders have a unique
invoice/offset key and a 24-hour minimum gap.

## Required configuration

Edge Function secrets (do not commit values):

| Name | Purpose |
| --- | --- |
| `MAESTRO_INVOICE_WORKER_SECRET` | Random secret checked on worker requests |
| `MAESTRO_APP_URL` | Login URL sent in invoice email |
| `MAESTRO_EMAIL_MODE` | `mock` for tests; `live` only after staging approval |
| `RESEND_API_KEY` | Resend key, needed only for live email |
| `MAESTRO_FROM_EMAIL` | Verified transactional sender, live email only |
| `SUPABASE_URL` | Supabase Edge runtime URL |
| `SUPABASE_SERVICE_ROLE_KEY` | Supabase Edge runtime service role key, worker only |
| `SUPABASE_ANON_KEY` | Supabase Edge runtime anon key, PDF function |

The local worker defaults to mock delivery when `MAESTRO_EMAIL_MODE` is
absent. Mock delivery records success without contacting Resend. Use `fail`
to exercise retry and failure logs without sending mail. The optional
hourly Cron job calls the worker even when no Flutter client is open. The
snippet requires `pg_cron`, `pg_net`, Supabase Vault, and a random worker
secret that matches the Edge Function secret. No job has been installed here.

## Exact local database verification commands

Run only against an existing **local** Supabase stack with Docker integration
enabled and synthetic seed data. These commands never reset a database.
From the repository root:

```bash
npx supabase status
export MAESTRO_LOCAL_DB_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres'
psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 -c 'select current_database(), current_user'
```

Before applying the new migration, dry-run it against the actual local
database and compare all teacher/student balances in one transaction:

```bash
psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 <<'SQL'
BEGIN;
CREATE TEMP TABLE invoice_balance_before AS
SELECT ts.teacher_id, ts.student_id,
       public.maestro_teacher_student_balance(ts.teacher_id, ts.student_id) AS balance
FROM public.teacher_students ts;
CREATE TEMP TABLE invoice_count_before AS
SELECT (SELECT count(*) FROM public.lessons) AS lessons,
       (SELECT count(*) FROM public.payments) AS payments;
\i supabase/migrations/20261207100000_automatic_invoicing.sql
DO $$ BEGIN
  IF EXISTS (
    SELECT 1 FROM invoice_balance_before b
    WHERE b.balance IS DISTINCT FROM
      public.maestro_teacher_student_balance(b.teacher_id,b.student_id)
  ) THEN RAISE EXCEPTION 'A student balance changed'; END IF;
  IF EXISTS (
    SELECT 1 FROM invoice_count_before b
    WHERE b.lessons <> (SELECT count(*) FROM public.lessons)
       OR b.payments <> (SELECT count(*) FROM public.payments)
  ) THEN RAISE EXCEPTION 'A lesson or payment row changed'; END IF;
END $$;
ROLLBACK;
SQL
```

Apply pending local migrations, then run rollback-only database tests:

```bash
npx supabase migration list
npx supabase migration up
psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 \
  -f supabase/tests/database/automatic_invoicing.sql
psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 \
  -f supabase/tests/database/parent_finance_isolation.sql
psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 \
  -f supabase/tests/database/student_portal_security.sql
```

For a real concurrent execution test, use a disposable local draft created
through the teacher UI. Replace the UUID and run both finalizations at the
same time. One succeeds; the other must fail because the draft is already
finalized. Inspect the claim and invoice counts afterward. This has **not**
been executed in this environment:

```bash
export MAESTRO_TEST_DRAFT_ID='PASTE_LOCAL_DRAFT_UUID'
(
  psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 -c \
    "SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false); SELECT public.maestro_finalize_invoice('$MAESTRO_TEST_DRAFT_ID'::uuid);"
) &
(
  psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 -c \
    "SET ROLE authenticated; SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false); SELECT public.maestro_finalize_invoice('$MAESTRO_TEST_DRAFT_ID'::uuid);"
) &
wait
psql "$MAESTRO_LOCAL_DB_URL" -v ON_ERROR_STOP=1 -c \
  "SELECT i.id,i.status,i.invoice_number,count(c.lesson_id) AS claims FROM public.invoices i LEFT JOIN public.invoice_lesson_claims c ON c.invoice_id=i.id WHERE i.id='$MAESTRO_TEST_DRAFT_ID'::uuid GROUP BY i.id;"
```

For a read-only direct API test, first
create a local issued invoice for seeded Aria, enable Aria's student finance
permission, and pass its UUID:

```bash
export MAESTRO_TEST_INVOICE_ID='PASTE_LOCAL_ARIA_INVOICE_UUID'
python3 supabase/tests/invoice_api_smoke.py
```

The API script refuses nonlocal Supabase URLs. PDF access checks require the
Edge Functions to be served locally. Use a local secrets file in `/tmp` with
`MAESTRO_EMAIL_MODE=mock`, `MAESTRO_APP_URL` and a random worker secret:

```bash
npx supabase functions serve --env-file /tmp/maestro-invoice.env
```

Flutter checks from `maestro-mobile`:

```bash
dart format --output=none --set-exit-if-changed lib
flutter analyze
flutter test --no-pub
```

## Staging deployment later

After local database and API tests pass, review the migration and apply it to
cloud staging with the normal linked-project workflow. Do not use `db reset`.
Deploy `invoice-pdf` and `invoice-worker`, set Edge Function secrets, keep
`MAESTRO_EMAIL_MODE=mock`, verify test recipients, then configure
`supabase/snippets/schedule_invoice_worker.sql` in staging with secrets in
Vault. Switch to `live` only after a deliberate mail review. Production
deployment is a separate decision.

```bash
npx supabase link --project-ref YOUR_STAGING_PROJECT_REF
npx supabase migration up --remote
npx supabase functions deploy invoice-pdf
npx supabase functions deploy invoice-worker --no-verify-jwt
```

## Known limitations and verification status

- This environment could not run PostgreSQL/Supabase tests: Docker is not
  available in WSL and socket creation is restricted. The migration has not
  been applied or verified against a running database.
- Flutter formatting of changed files and static analysis completed. A
  repository-wide formatting check reports eight pre-existing unrelated Dart
  files that need formatting. Flutter tests
  could not start because the sandbox prohibits the tester's localhost
  socket. Existing functionality and balance invariance are therefore design
  properties and pending verification, not confirmed runtime results.
- Additional services, discounts and manual adjustments are not exposed:
  Maestro has no corresponding source-of-truth charge ledger. Creating those
  only on an invoice would change invoice debt without changing the existing
  student balance. Chargeable cancellations are also unavailable because the
  current balance policy excludes `CANCELED` lessons.
- Studio logo upload is unavailable in the existing teacher storage model.
  The PDF currently uses Maestro text branding. The PDF is generated on
  demand server side and is not stored in Supabase Storage.
- Recipient selection uses an authorized student portal account first, then
  the first authorized parent account. Teachers cannot choose another billing
  recipient or email multiple parents through this module yet.
- The mail link opens Maestro; the recipient opens Payments/Invoices after
  signing in. Deep linking to a particular invoice is not implemented.
- The scheduler uses the teacher's local date and unique period keys. It does
  not backfill a billing day missed during a prolonged scheduler outage.
  Billing days are limited to 1 through 28, so month-end choices of 29–31
  are not supported.
- Resend live mode, Edge PDF rendering, direct REST/PDF authorization,
  concurrency, and regression tests remain unverified locally.

## Estimated operating cost

An hourly worker makes about 720 Edge Function calls in a 30-day month,
plus one PDF invocation per download. That is below Supabase's published
500,000 free-tier Edge invocation allowance; usage above paid-plan quota is
currently $2 per million invocations. Supabase Pro is currently $25/month
before usage and compute adjustments. Resend currently allows 3,000 free
transactional emails/month with a 100/day limit; its Pro tier is $20/month
for 50,000 emails. Actual cost depends on invoice/reminder volume and the
existing Supabase plan. Sources: [Supabase Edge pricing](https://supabase.com/docs/guides/functions/pricing),
[Supabase pricing](https://supabase.com/pricing), [Resend pricing](https://resend.com/pricing).
