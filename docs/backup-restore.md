# Backup & Restore implementation status

The teacher Settings page contains **Create Backup** and **Import Backup**.
Create uses the signed-in teacher's Supabase session to request a consistent
database snapshot and download message attachments through normal Storage RLS.
It asks for a passphrase, writes an encrypted ZIP file through the platform
save picker or share sheet, shows progress, and records the last confirmed save.

Import opens a native file picker, checks ZIP bounds and integrity, decrypts
the archive, asks the backend to validate ownership and conflicts, and shows a
preview before a transactional merge. It adds missing UUID-keyed records in
dependency order and leaves existing records unchanged. Financial conflicts
and missing attachment objects block the merge. The app clears its cached
screens after a successful merge.

Implementation files:

- `maestro-mobile/lib/screens/backup_restore_card.dart` and the Settings/App
  shell integration in `settings_screen.dart` and `maestro_app.dart`.
- `maestro-mobile/lib/services/backup_codec.dart` and `backup_service.dart`.
- `maestro-mobile/pubspec.yaml` and `pubspec.lock` for archive and encryption
  dependencies.
- `maestro-mobile/test/backup_codec_test.dart`.
- `supabase/migrations/20261210140000_teacher_backup_restore.sql` and
  `supabase/tests/database/teacher_backup_restore.sql`.

## Archive format, version 1

```
Maestro_Backup_YYYY-MM-DD_HHMMSS.zip
├── manifest.json
├── data/teachers.json.gcm
├── data/students.json.gcm
├── data/lessons.json.gcm
├── data/payments.json.gcm
├── data/invoices.json.gcm
├── data/... (one entry for each allowed table)
└── media/<message-attachment-uuid>.bin.gcm
```

The manifest records the version, schema version `20261210140000`, owner
teacher UUID, UTC creation time, PBKDF2 salt and iteration count, AES-GCM
nonces, encrypted entry sizes, and SHA-256 checksums. PBKDF2-HMAC-SHA256 uses
210,000 iterations; each entry uses a distinct 96-bit nonce and AES-256-GCM.
The passphrase stays on the device and is required for import. The manifest is
cleartext; table JSON and message media bytes are encrypted. AES-GCM
associated data binds every entry to its table name, owner, schema, and
creation time.

Archive limits are 24 MB on disk, 20 MB expanded, 16 MB for message media,
512 entries, and 40,000 database rows. The import parser rejects unexpected
paths, compressed or ZIP64 entries, duplicate names, bad checksums, malformed
JSON, incorrect passphrases, and incompatible schema versions before calling
the restore RPC. The server rejects payloads above 16 MB of JSON.

## Database migration and permissions

`supabase/migrations/20261210140000_teacher_backup_restore.sql` adds
`teachers.last_backup_at`, a private table allowlist, and four public RPCs:

- `maestro_backup_snapshot()`
- `maestro_backup_validate(jsonb)`
- `maestro_backup_merge(jsonb)`
- `maestro_backup_mark_created()`

The RPCs derive teacher identity from `auth.uid()` and require an active
teacher account with the `teacher` profile role. Snapshot scopes student data
to active teacher–student links and messages to the existing messaging access
check. An inactive link cannot expose a shared student's current profile.
Invitation/share token hashes, auth accounts, credentials, service-role keys,
notification queues, and SQL text are never included. The merge uses a fixed
server-owned table list; imported identifiers never become SQL identifiers.

Merge rejects identifiers already owned by another teacher, changed financial
records, inconsistent invoice totals, duplicate keys in the file, forged
relationships, and unsupported attachment changes. It keeps foreign keys,
allocation checks, and booking checks active. The notification, automatic
payment-allocation, and derived review triggers are disabled and re-enabled
inside the restore transaction while their tables are locked. An exception
rolls back all database changes, including trigger state. Repeated imports
add zero records.

## Current limits

- **Replace existing data is disabled.** Shared students, auth-linked access
  grants, immutable message media, and notification history prevent a safe
  tenant-only replacement with the current schema. No replace RPC exists.
- Merge preserves the existing teacher profile and access grants. It cannot
  create auth accounts, grant portal access, or recreate parent links.
- Message attachment bytes are in the archive, but Storage policy requires a
  message row before upload and immutable metadata afterward. The importer
  therefore requires attachment metadata and objects to already exist in the
  target studio; it blocks a merge that would create broken message history.
- A backup file controlled by a teacher cannot prove that a new message was
  authored by a student or parent. Such messages are included in the archive
  but can only merge when the same message already exists in the target.
  Student-submitted booking requests are reference-only for the same reason.
- Practice video metadata is included for reference; large practice videos
  and their charge/review rows are not automatically restored.
- Inactive teacher–student links and data behind revoked messaging access are
  excluded to follow current authorization rules. Archived rows attached to
  an active relationship are included.
- Generated integer `app_id` values are assigned afresh for newly inserted
  rows. UUID primary and foreign keys, timestamps, and monetary values are
  preserved. Existing row values remain untouched in merge mode.
- Local and cloud use the same format and RPCs, but an archive is bound to its
  teacher UUID. Import into a different teacher account or a project where
  that identity was recreated with another UUID is rejected.
- A backup larger than the limits above fails with an explicit error. The
  passphrase cannot be recovered if lost.

## Verification and deployment

Run these commands from the repository root on a machine with a working local
Supabase stack and Docker access. They apply migrations without resetting the
database; the SQL test wraps its fixtures in a rollback transaction.

```sh
npx --no-install supabase start
npx --no-install supabase migration up --local
npx --no-install supabase test db --local
cd maestro-mobile
flutter pub get
flutter analyze
flutter test test/backup_codec_test.dart
flutter test
flutter build web
```

After local database tests pass, verify the linked project is **cloud-staging**,
review pending migrations, then apply there. Never run `db reset` against a
data-bearing project.

```sh
npx --no-install supabase migration list
npx --no-install supabase db push --remote --dry-run
npx --no-install supabase db push --remote
python3 scripts/run_maestro.py cloud-staging
```

This workspace's `.git` directory and Flutter SDK cache are read-only, and
the sandbox denies Docker and localhost sockets. The migration and database
test have therefore **not been applied or executed locally**, and the staging
push has **not** been run. Git branch creation and commits are also blocked by
the read-only `.git` mount. The files remain available as uncommitted changes
in the current worktree. The Flutter static check found no errors or warnings
in the new backup code; it reported existing lint infos elsewhere. A release
web build and a standalone Dart crypto/archive smoke test passed. `flutter
test` could not start because its runner cannot bind a localhost socket.
`supabase test db --local` could not connect to `127.0.0.1:54322` because no
local stack is available in this sandbox.
The Android APK build could not download Flutter's missing Android artifact
because outbound DNS/network access is blocked; mobile packaging remains
unverified here.
