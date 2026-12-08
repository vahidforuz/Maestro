# Maestro

run the desktop GUI app with:
```
  cd /home/vahid/Maestro
  mvn -pl maestro-desktop -am javafx:run

  Other runnable modules:

  # API server
  mvn -pl maestro-api -am spring-boot:run

  # review worker
  mvn -pl maestro-review-worker -am spring-boot:run
```

Flutter client:
```bash
cd /home/vahid/Maestro
npm ci
npx --no-install supabase start
cd maestro-mobile && flutter pub get && cd ..
python3 scripts/run_maestro.py local
```

The local launcher uses the ignored public config files and generates them from
the running local stack if missing. Docker Desktop with WSL integration is
required for the local stack. `supabase` is installed in `node_modules`, so use
`npx --no-install supabase` instead of a global `supabase` command.

For cloud staging, from the repository root run:

```bash
python3 scripts/run_maestro.py cloud-staging
```

For an Android emulator, use `python3 scripts/run_maestro.py local --device android`
or `python3 scripts/run_maestro.py cloud-staging --device android`. Start the
emulator first. In VS Code, open the repository root and choose the matching
`Maestro Chrome` or `Maestro Android` profile in Run and Debug. Generate local
config with `python3 scripts/write_local_flutter_config.py` before using the
local VS Code profiles.

## Flutter + Supabase migration status

Flutter now signs teachers in with Supabase Auth and reads/writes existing
teacher, student, lesson, review, and payment workflows through Supabase.
No Spring API is needed for the Flutter app. The Java modules remain for legacy
desktop use and data migration. See [local development](docs/local-development.md)
and [cutover status](docs/supabase-flutter-cutover.md). The new teacher/student
messaging implementation and its local verification steps are in
[messaging](docs/messaging.md).

To start the local Supabase stack on Windows/WSL2, enable Docker Desktop's WSL
integration for this distro, then run from the repository root:

    npx --yes supabase start
    npx --yes supabase status

To stop the local stack:

    npx --yes supabase stop

The start command applies versioned migrations to local PostgreSQL and does not
touch the original SQLite files. Local synthetic teachers can sign in as
`ada.teacher@maestro.example` or `ben.teacher@maestro.example` with password
`LocalMaestro123!`. These accounts are only for local development.
