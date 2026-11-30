# Running PawBookings CRM locally

`bin/run-pawbookings-crm` starts the whole stack with one command, so
you can open the app at <http://localhost:5173>. It targets Linux and
WSL (Ubuntu); run it from inside your WSL distro and keep the repo on
the WSL filesystem (e.g. `~/coding-projects/pawbookings-crm`), not under
`/mnt/c`.

## Prerequisites

- Ruby 3.4.10 (`backend/.ruby-version`) and Node.js 20+, available on
  your `PATH` (via `mise`, `rbenv`, `asdf`, ...)
- Docker with Compose, with the daemon running (in WSL without Docker
  Desktop: `sudo service docker start`)
- Free ports `3000` (API), `5173` (frontend) and `5432` (PostgreSQL)

## Run it

From **any directory** inside the repo:

```sh
bin/run-pawbookings-crm            # from the repo root
../bin/run-pawbookings-crm         # from backend/ or frontend/
```

The script finds the repo from its own location, so it works from any
current directory when called by path.

### Optional: a global `run-pawbookings-crm` command

```sh
bin/install-command
```

This symlinks the script into `~/.local/bin` (and tells you if that
directory isn't on your `PATH`). After that, from any directory:

```sh
run-pawbookings-crm
```

Re-run `bin/install-command` if you move the repo.

## What it does

1. Creates `.env` from `.env.example` if it doesn't exist.
2. Checks that ports 3000 and 5173 are free, and fails with a message
   instead of starting on a different port (the backend CORS setting
   expects the frontend on 5173).
3. Starts PostgreSQL with `docker compose up -d --wait db` and waits for
   it to be healthy.
4. Backend: runs `bundle install` if gems are missing, then
   `bin/rails db:prepare db:seed` (create/migrate/seed; safe to repeat).
5. Frontend: runs `npm install` if `frontend/node_modules` is missing or
   older than `package-lock.json`.
6. Starts the Rails API (`127.0.0.1:3000`), the Solid Queue jobs worker
   (`bin/jobs`) and the Vite dev server (`5173`), each in its own process
   group, and prints the URLs and demo login.

The script runs in the foreground and streams all logs. If any service
exits, it shuts the others down.

## Stopping

Press **Ctrl+C**. This stops the backend, jobs and frontend. The
PostgreSQL container is left running so the next start is fast; to stop
it too, either run with `--stop-db` or run `docker compose stop db`.

```sh
bin/run-pawbookings-crm --stop-db
```

## Troubleshooting

- **`Port 3000/5173 is already in use`** - another copy is running (for
  example `bin/dev` or an earlier launch). Find it with
  `ss -ltnp 'sport = :3000'` and stop it.
- **`'ruby' not found on PATH`** (or node/npm/bundle) - install the
  tools from the prerequisites. The script adds `~/.local/bin` and
  mise's shims (`~/.local/share/mise/shims`) to `PATH`; for other
  version managers, make sure they are initialised for non-interactive
  shells or run the script from a terminal where `ruby` and `node`
  already work.
- **`Docker daemon isn't running`** - start Docker, then re-run.
- **Port 5432 conflict** - another PostgreSQL is using it; stop that or
  change `DATABASE_PORT` in `.env`.

For individual manual steps (and tests, linting), see the
[README](../README.md); `bin/setup` and `bin/dev` remain available if you
prefer them.
