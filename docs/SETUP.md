# Setup

## Without a database

Serve the folder with any static server and open it over http. With no `env.js` (or an empty one) the app uses sample data and accepts any sign-in.

## With Supabase

1. Create a Supabase project.
2. Run `supabase/migrations/0001_schema.sql` in the SQL editor. It creates the tables, functions, row-level security policies and the default payment field.
3. Build the environment file: `SUPABASE_URL=... SUPABASE_ANON_KEY=... npm run build`.
4. Create the first administrator: add a user in Supabase Auth, then insert a matching row in `public.profiles` with `role = 'ADMIN'` and `is_active = true`.
5. In Supabase Auth, add your site URL to the redirect allow-list to use Google sign-in.

Roles: `ADMIN`, `MANAGER`, `STAFF`. Admins manage permissions, master data and demo mode; managers manage staff accounts and settings.

## Cloudflare Pages

- Build command `npm run build`, output directory `.`.
- Set `SUPABASE_URL` and `SUPABASE_ANON_KEY` (Preview and Production).
- Optional `BOOKING_API_URL` points the inbox at a companion booking system.

## Booking intake

Create an intake key in Calendar > Integrations. The booking system sends `POST /api/intake` with the headers `X-App-Timestamp`, `X-App-Signature` (`v2=` + hex HMAC-SHA256 of `<timestamp>.<raw body>`) and `X-App-Idempotency-Key`, and a JSON body `{ "event": "booking.submitted" | "ping", "entry": { ... } }`. The signature is verified in the database; the function only needs the anon key.

## Checks

`npm test` runs the summary-language and booking-import checks.
