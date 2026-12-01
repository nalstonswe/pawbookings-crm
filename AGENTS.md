## Agent skills

### Issue tracker

Issues live in GitHub Issues for `nalstonswe/pawbookings-crm`, via the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` at the repo root and ADRs in `docs/adr/`. See `docs/agents/domain.md`.

## Refactoring checks

When you remove, rename, or change the interface of a class or method:

1. Grep the whole repository for every caller, including `db/`, `lib/`, `bin/`, `docs/`, and READMEs. Exclude only `node_modules` and `log/`.
2. If the change touches code that `db/seeds.rb` or `db/seeds/*` calls, run `RAILS_ENV=test bin/rails db:seed`, then reset with `RAILS_ENV=test bin/rails db:schema:load`. RSpec does not load the seeds.
3. Before calling the work done, run from `backend/`, individually and not via `bin/ci` (its `bin/setup` step clears logs and may run migrations on the development database):
   - `bundle exec rspec`
   - `bin/rubocop`
   - `bin/bundler-audit`
   - `bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error`
4. In your final message, briefly list the callers you found for each removed or changed symbol.
