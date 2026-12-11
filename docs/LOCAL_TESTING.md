# Local testing with managed test accounts

Develop and test everything against the **local** Supabase stack, then deploy
validated migrations and Edge Functions to Supabase Cloud. Test accounts and
fictional data never leave your machine.

## 1. Start local Supabase

One-time: Docker Desktop → Settings → Resources → WSL integration → enable your
distro. Then, from the repository root:

```bash
docker ps                                   # must work inside WSL
npx --no-install supabase start             # starts (or reuses) the stack
npx --no-install supabase migration up --local   # applies new migrations, keeps data
python3 scripts/write_local_flutter_config.py    # public URL + publishable key for Flutter
```

Restarting the stack keeps data: `npx --no-install supabase stop` then `start`.
Do **not** use `supabase db reset` or `stop --no-backup` on data you want to keep.
If Edge Functions answer 404/503 locally, a stop/start recreates the Edge Runtime.

| Service | URL |
| --- | --- |
| API | http://127.0.0.1:54321 |
| Studio | http://127.0.0.1:54323 |
| Mailpit (all local emails) | http://127.0.0.1:54324 |
| Flutter web (local) | http://localhost:7357 |

## 2. Test accounts

```bash
python3 scripts/manage_test_users.py status    # checks stack, accounts, relationships
python3 scripts/manage_test_users.py create    # idempotent
python3 scripts/manage_test_users.py list      # roles and ids
python3 scripts/manage_test_users.py list --show-password
```

| Key | Role | Email | Linked to |
| --- | --- | --- | --- |
| teacher1 | Teacher | teacher1@maestro.test | student1, student2, student3 |
| teacher2 | Teacher | teacher2@maestro.test | student4 |
| student1 | Student | student1@maestro.test | teacher1 (Lena Fischer, piano) |
| student2 | Student | student2@maestro.test | teacher1 (Max Fischer, piano) |
| student3 | Student | student3@maestro.test | teacher1 (Yuki Tanaka, violin) |
| student4 | Student | student4@maestro.test | teacher2 (Omar Haddad, guitar) |
| parent1 | Parent | parent1@maestro.test | student1 + student2 (two children) |
| parent2 | Parent | parent2@maestro.test | student3 |
| parent3 | Parent | parent3@maestro.test | student4 (other teacher) |

**Credentials.** All test accounts share one password. It is generated on the
first `create` and stored in the git-ignored `.local/maestro-test-users.json`
(file mode 600). Show it with `list --show-password`. To choose your own, set it
before `create`/`reset` (8+ characters, upper and lower case, a digit):

```bash
MAESTRO_TEST_PASSWORD='YourLocalPass123' python3 scripts/manage_test_users.py reset
```

**How they are built.** Accounts are created with the Supabase Auth Admin API
(pre-confirmed, no email sent). Students and parents are then linked through
Maestro's normal invitation RPCs: the teacher invites, the account is created
with that invitation (as the sign-up hook requires), and the student or parent
accepts while signed in. Registration and invitation code is unchanged.

## 3. Fictional data

```bash
python3 scripts/manage_test_users.py seed
```

Creates (through the same RPCs the app uses, under RLS):

- invoice settings (manual delivery, no emails), booking settings, weekly
  availability (Mon–Thu 15:00–20:00) and one calendar block per teacher;
- per student: 5 lessons, the first three in the past with attendance
  (present/absent) and homework, 2 pieces with shared practice instructions,
  a shared practice note with a 2-week review;
- student portal permissions (self-booking for student1 and student4);
- payments (student1, student3, student4) with stable request keys, leaving
  student2 and student3 with outstanding balances;
- one issued invoice per student for past lessons (lessons can be invoiced
  only once, so reruns add nothing);
- teacher↔student and teacher↔parent messages (stable client ids).

Reruns are no-ops. Not seeded: practice videos (they need file uploads).

## 4. Reset and delete

```bash
python3 scripts/manage_test_users.py reset          # asks you to type a confirmation
python3 scripts/manage_test_users.py reset --seed   # reset, then seed again
python3 scripts/manage_test_users.py delete         # removes accounts + their test data
```

`reset` removes the test teachers' data and the test students'/parents' links,
restores the password, and re-creates the relationships. `delete` also removes
the Auth users. Add `--yes` to skip the typed confirmation (scripts/tests).

## 5. Safety guarantees

- Targets only the local stack: settings come from `npx supabase status`
  (never from environment variables); the API must be `http://127.0.0.1:54321`
  and must not mention the linked cloud project; SQL runs only in the local
  `supabase_db_Maestro` container mapped to port 54322; hosted admin keys are
  refused. There is no fallback to the cloud.
- An account is managed only if it is in the registry **and** carries the
  admin-only `app_metadata.maestro_test_account` marker **and** the email
  matches. Other accounts, even `@maestro.test` ones, are never modified or
  deleted; `create` refuses to adopt an unmarked account with a test email.
- No test mode, bypass or admin endpoint exists in the app; Flutter only ever
  receives the public publishable key.
- `send-invitation` never sends to reserved test domains (`.test`,
  `.example`, `.invalid`, `.localhost`, `example.com/net/org`); the teacher gets
  the link to share instead.

## 6. End-to-end email flows (Mailpit)

Pre-confirmed accounts are for functional testing. Use fresh addresses for the
real flows; every Auth email sent by the local stack is caught by Mailpit.

```bash
python3 scripts/manage_test_users.py fresh-email            # e.g. signup-20261208…@maestro.test
python3 scripts/manage_test_users.py fresh-email --prefix student
python3 scripts/manage_test_users.py mail --to <address>    # list captured emails
```

- **Teacher registration:** in the app, *I am a Teacher → Create Teacher
  Account* with a fresh address; open the confirmation email in Mailpit.
- **Student / parent invitation:** as teacher1, *Student Access* (or *Parents /
  Guardians*) → invite a fresh address. Invitation emails go through the
  `send-invitation` function, not Mailpit; for `.test` addresses the app shows
  the link to share manually. Open that link, choose *Set password and
  activate*, confirm the account email in Mailpit, then accept.
- **Password recovery:** *Forgot Password?* on any sign-in page → open the email
  in Mailpit **in the same browser** → *Reset Password* → sign in with the new
  password. Works with the managed accounts too (then run `reset` to restore
  the shared password).

## 7. Launch Flutter locally

```bash
python3 scripts/run_maestro.py local          # Chrome on :7357
cd maestro-mobile && flutter analyze && flutter test
```

## 8. Tests

```bash
python3 -m unittest scripts/tests/test_manage_test_users.py          # safeguards (no stack needed)
MAESTRO_LOCAL_INTEGRATION=1 python3 -m unittest scripts/tests/test_manage_test_users.py -v
npx --no-install supabase test db --local
```

The integration tests sign in as every role, check teacher/family isolation,
and run create twice, delete (with an unrelated decoy account that must
survive) and reset; they leave the accounts created and seeded.

## 9. Deploy validated changes to Supabase Cloud

Only migrations, Edge Functions and configuration are deployed — never local
data or test accounts. Run each step after local tests pass and you approve:

```bash
npx --no-install supabase migration list --remote        # compare local vs cloud
npx --no-install supabase db push --remote --dry-run     # preview
npx --no-install supabase db push --remote               # apply
npx --no-install supabase secrets set --env-file supabase/functions/.env.cloud   # once / when changed
npx --no-install supabase functions deploy send-invitation   # JWT verification stays on
npx --no-install supabase functions list
python3 scripts/run_maestro.py cloud-staging             # verify against the cloud
```

Never run `supabase config push` (it would push local Auth settings such as
`site_url = 127.0.0.1`); change cloud Auth settings in the Dashboard.
