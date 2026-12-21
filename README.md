# Booking Calendar

A calendar and booking operations dashboard for tour and transfer teams. Staff view and edit bookings on a calendar, track each booking from payment to settlement, review revenue by staff member, and receive bookings pushed from a companion booking system.

## Features

- Month, week, day, agenda and year calendar views.
- Seven-step booking progress (Paid to Settled) with reassign and cancelled/refunded states.
- Performance analytics by day, week, month and staff member; revenue normalised to one currency.
- Booking intake: `POST /api/intake` accepts signed bookings from an external booking system, shown in an inbox.
- Guest and driver summaries in one chosen language.
- Two-layer permissions: UI and database (row-level security and triggers), including blocking unauthorised edits of money fields.
- Accounts: admin-managed accounts, username sign-up with approval, Google sign-in.
- Multi-language interface (lazy-loaded language packs), sidebar or top-bar layout, font size and light/dark themes.
- Sound and voice notifications, admin broadcast notices, and a demo mode with expiring sample data.
- **Runs without a database**: with no Supabase configuration the app starts on built-in sample data and a demo sign-in (any ID and password).

## Stack

| Layer | Technology |
|---|---|
| Front end | Plain HTML/JS in one file (`index.html`), no bundler; Chart.js; `@supabase/supabase-js` via `esm.sh` |
| Backend | Supabase (Postgres, Auth, Row Level Security) |
| API | Cloudflare Pages Functions (`functions/api/intake.js`, `functions/env.js.js`) |
| Hosting | Cloudflare Pages |

## Quick start (no database)

```bash
npx serve .          # or any static server; open the printed http:// URL
```

Use a server that serves `.js` as `text/javascript`. Sign in with any ID and password to see the sample data.

## Connect a Supabase project

```bash
SUPABASE_URL=https://<ref>.supabase.co SUPABASE_ANON_KEY=<anon key> npm run build
```

This writes `env.js` (git-ignored). Only the anon key is accepted; the build refuses a service-role key. Apply `supabase/migrations/0001_schema.sql` first. See [docs/SETUP.md](docs/SETUP.md).

## Layout

```
index.html            interface and logic
supabaseClient.js     Supabase access layer (window.AppSupabase)
lang/                 lazy-loaded language packs
functions/            Cloudflare Pages Functions
supabase/migrations/  database schema
scripts/              env writer and check scripts
```

## Scripts

| Command | Purpose |
|---|---|
| `npm run build` | Write `env.js` from `SUPABASE_URL` / `SUPABASE_ANON_KEY` |
| `npm test` | Run the summary-language and booking-import checks |
