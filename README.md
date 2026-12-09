# RentDesk

Flutter car-rental management / POS app (Indonesian UI) with Supabase auth + Postgres,
offline-first caching, and a local demo mode.

## Requirements

- Flutter 3.50+ / Dart 3.14+
- A Supabase project (optional; the app still runs in offline/demo mode)
- Supabase CLI (for migrations/functions)

## Run

Supabase credentials are supplied at build time and are no longer committed to
source:

```bash
flutter pub get
flutter run \
  --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<anon-key>
```

Without those defines the app starts in offline/demo mode (`isConnected == false`).
The anon key is safe to ship to clients; the service-role key must **never** be
given to the app or committed.

## Deploy (Vercel)

The site is a static Flutter web bundle; Vercel's build image has no Flutter
SDK, so `scripts/vercel-build.sh` installs a pinned Flutter (override with the
`FLUTTER_VERSION` env var) and runs `flutter build web --release` with the
credentials from Vercel's project env vars.

1. Push the repo to GitHub.
2. Vercel → **New Project** → import the repo → Framework Preset **Other**
   (the presets are detected from `vercel.json`; no framework is used).
3. Project → Settings → Environment Variables, for Production, Preview and
   Development:
   - `SUPABASE_URL=https://<project-ref>.supabase.co`
   - `SUPABASE_ANON_KEY=<publishable/anon key>`
4. Deploy.
5. Supabase → Authentication → URL Configuration: set Site URL to
   `https://<your-app>.vercel.app` and add the same value to Additional
   Redirect URLs. Google sign-in returns to `Uri.base.origin`, so without this
   step the OAuth callback is rejected.

Locally you can dry-run the same build:

```bash
SUPABASE_URL=... SUPABASE_ANON_KEY=... bash scripts/vercel-build.sh
```

`vercel.json` marks the app shell (`index.html`, `flutter_bootstrap.js`,
`flutter_service_worker.js`, `main.dart.js`, `version.json`) as
`no-cache, must-revalidate` so a new deploy is picked up immediately. Nothing
else gets a long-lived cache rule: Flutter's output filenames (`main.dart.js`,
`canvaskit/…`, `assets/…`) are **not** content-hashed, so caching them as
immutable would serve a stale bundle after a deploy — Vercel's default
revalidation applies instead. Unknown paths fall back to `/index.html`.

## Backend setup

Apply migrations in filename order (the consolidation migration must run last):

```bash
supabase link --project-ref <project-ref>
supabase db push
```

After deploying, run `supabase/verify_security.sql` in the SQL editor and confirm
there are no permissive policies, no PII helper executable by `anon`, and that
the `identity-docs` bucket is private.

`20261207000200_security_hardening.sql` rebuilds RLS policies and storage
policies deterministically. On first deploy it generates a PII encryption key in
the non-exposed `private` schema. For production, rotate it to a key you manage:

```sql
ALTER DATABASE postgres
  SET "app.settings.pii_encryption_key" = '<long-random-key>';
```

Then re-encrypt existing identity columns from their plaintext columns by
re-running the `UPDATE public.customers ...` statement in section 2 of that
migration. If the repository was ever public, rotate the Supabase anon key in
the dashboard as well (the anon key is not a secret, but the previously
permissive RLS made it usable across tenants).

Edge Functions authenticate with the caller's JWT and rely on RLS:

```bash
supabase functions deploy validate-and-book
supabase functions deploy checkout-rental
supabase functions deploy checkin-settlement
supabase functions deploy maintenance-monitor
supabase functions deploy car-recommendation
```

Do not configure `SUPABASE_SERVICE_ROLE_KEY` for these functions.

Without the Supabase CLI, deploy the same files from the dashboard:
**Edge Functions → Deploy a new function → Via Editor**, using the function's
directory name (e.g. `car-recommendation`) and pasting the contents of
`supabase/functions/<name>/index.ts`. Set the AI secrets under
**Project Settings → Edge Functions → Secrets**.

## AI Car Recommendation

The booking dialog now ships a **Rekomendasi AI** panel
(`lib/widgets/car_recommendation_panel.dart`) that suggests the ideal fleet
vehicle for a customer's intended use case (trip, passengers, luggage, budget,
preferences, rental history).

- The client calls the Supabase Edge Function `car-recommendation`, which
  verifies the caller's JWT (RLS-scoped vehicle reads), builds a strict-JSON
  prompt for Google Gemini, and validates the returned vehicle ID against the
  caller's available fleet before responding.
- The API key lives in Supabase secrets — never in the app build:

  ```bash
  supabase secrets set AI_API_KEY=<gemini-api-key>
  supabase secrets set AI_MODEL=<gemini-model-id>   # e.g. gemini-3.8-flash
  ```

- The recommendation UI is online-only (the search button is disabled in
  offline mode and errors surface clearly when the AI provider fails).
- It also requires a real Supabase Auth session (Google login). With the local
  offline login there is no JWT for the function to verify, so the panel says
  so instead of calling the server.
- When running on web, use a fixed port so the Google session survives
  restarts (`localStorage` is scoped to the origin):
  `flutter run -d chrome --web-port 3000 --dart-define=...`.
- The function prefers the request's `apikey` header over the legacy
  `SUPABASE_ANON_KEY` env var, because migrated projects can leave the legacy
  key disabled and then authenticated reads fail with a misleading 401. It
  validates the caller with `auth.getUser(jwt)` explicitly (the server client
  uses `persistSession: false`, so `getUser()` without a JWT cannot work).
  If neither the request header nor `SUPABASE_PUBLISHABLE_KEYS` is available,
  set a secret `PUBLIC_SUPABASE_KEY` with your `sb_publishable_...` value.
- No PII (NIK/SIM/phone/email/name/plate/VIN) ever leaves the device; only
  anonymized rental-history context is sent with the request.

## Maintenance schedules

- Every new unit automatically receives a default service schedule based on its
  fuel type (`lib/services/maintenance_schedule.dart`):
  petrol gets oil 5.000 km / 180 days, periodic service 10.000 km / 365 days,
  tyre rotation, air/cabin filter, brake fluid, spark plugs, timing belt, battery
  and STNK; diesel swaps spark plugs for glow plugs and adds a fuel filter;
  EVs skip oil/plugs.
- The countdown starts at the odometer when the unit is added. Crossing an
  interval marks the item `LEWAT`, turns the unit red and locks it to
  `PERAWATAN` until the service is recorded.
- Existing owner fleets are backfilled once after a successful Supabase read;
  the backfill only touches vehicles with **zero** rules, so deleting an
  optional item (e.g. Timing Belt) is permanent. Rule ids are deterministic, so
  repeated backfills cannot create duplicates.
- **Atur Jadwal Servis** lets a mechanic/manager add, edit or delete items per
  unit (name, every N km, every N days, last service odometer/date).
- Recording a service ticks only the items that were actually done; unselected
  items keep counting, and the unit stays locked if another item is still due.
- Schedules sync through `upsert_maintenance_rule` / `delete_maintenance_rule`
  and a vehicle's `PERAWATAN` lock is queued as a vehicle update so the next
  sync cannot silently unlock it offline.
- Vehicle categories now include `SEDAN` and `SPORT`; the schema change lives in
  `supabase/migrations/20261208000200_add_vehicle_categories.sql`.

## Security model (Step 2)

- Every authenticated account is the owner of its own workspace
  (`owner_id = auth.uid()`). This is a single-owner model, not a multi-user
  tenant model.
- `profiles.role` is assigned by the server (`MANAGER`) and is immutable for
  authenticated clients. The Kasir / Mekanik / Manajer selector is a **UI view
  mode** only; it grants no server privileges.
- Rental pricing, checkout and check-in are server-authoritative PostgreSQL
  RPCs: `create_booking`, `checkout_rental`, `checkin_rental`. They re-check
  ownership, read the daily rate from the vehicle row, and recompute all
  overtime/fuel/damage/deposit math.
- Direct client `INSERT`/`UPDATE`/`DELETE` on `rentals` and `inspections` is
  revoked. Only those RPCs may write them.
- The Edge Functions are thin wrappers around the same RPCs. They no longer
  contain a second copy of the pricing rules.

## Local data protection (Step 3)

- The offline snapshot and pending-sync queue are encrypted at rest with
  AES-256-GCM (`LocalCrypto`). The whole JSON blob is encrypted, not just the
  identity fields.
- The 256-bit key is generated per install and stored in the platform keystore
  via `flutter_secure_storage` (Android Keystore, iOS Keychain, Windows DPAPI,
  Linux libsecret). It is never committed or derived from a constant.
- Each blob is bound to its account scope as GCM associated data, so a cache
  file copied into another account fails authentication.
- A tampered or undecryptable cache is deleted and rebuilt from Supabase; it is
  never trusted.
- Legacy v1/v2 cache entries are deleted on first launch. They used a
  hardcoded key, so they are treated as compromised.
- Customers past `retention_expires_at` are persisted only in anonymized form.
- On explicit logout, that account's snapshot and queue are deleted.
- On web the cache is memory-only (`localStorage` is not written), so a page
  reload re-syncs from the backend.

## Manager view PIN

The Manajer view mode (reports, PII retention, fleet pricing) is gated by a
PIN. It is a **screen lock, not a data boundary**: every role already reads the
same owner-scoped rows through Supabase RLS, and the compiled default is
visible in `main.dart.js`. It exists so a Kasir/Mekanik session on an unlocked
screen cannot wander into the Manajer tabs.

- The PIN is requested **on every entry**: the Manajer role chip, the app-bar
  role popup, and the login form (both local and Google login with the Manajer
  role selected). There is no persistent unlock
  flag, and leaving the Manajer view never asks for anything.
- Default PIN: `manajer123`. Override it at build time with
  `--dart-define=MANAGER_PIN=...`, or set the `MANAGER_PIN` env var in Vercel
  (passed through by `scripts/vercel-build.sh` only when non-empty). An empty
  PIN fails closed.
- Only the **SHA-256 hash** is persisted: in the browser cache (survives
  logout, global rather than per-account) and in the `manager_settings` table
  (one row per owner, owner-only RLS).
- Changing the PIN requires the current one plus a confirmation, minimum 4
  characters. The form lives in the third tab **"PIN Manajer"** of the
  Offline-First & Privacy dialog and is visible only while the Manajer persona
  is active. The new PIN takes effect immediately on this device; it is written
  to Supabase when online and queued as an `upsertManagerPin` sync operation
  when not, so it reaches the other devices later.
- On Google sign-in the server value is fetched and applied, except while a
  local change is still queued (the local change is newer).

Run this once in the Supabase SQL editor (re-runnable) before changing the PIN
with a Google session — without it the app keeps using the local/default PIN
and never locks you out:

```sql
-- supabase/migrations/20261209000000_manager_settings.sql
```

## Sync resilience

- A failed Supabase read (`null`) is never treated as "the account has no
  data": the last-known-good snapshot is kept and the error is shown in the UI.
  Only a successful read can replace local state.
- Large tables are fetched in 500-row pages, so sync does not silently truncate.
- The pending queue retries each operation up to `AppState.maxSyncRetries`
  times, then marks it as a dead letter. Dead letters stay visible with their
  error and can be cleared from the sync dialog; they no longer block later
  operations forever.
- Logout clears the cached snapshot but keeps the encrypted pending queue, so
  unsynced rentals are restored and flushed on the next login.

## Demo accounts

The local demo login is for development only. Demo credentials are
intentionally simple and must not be used against a production backend. The
login page ships no quick-fill shortcuts and no prefilled credentials: demo
usernames and passwords must be typed manually.

The email/password form signs in through **Supabase Auth when online**, so a
demo session behaves like a Google session (sync, AI recommendation, RLS and
the shared Manajer PIN all work). To enable that, in the Supabase dashboard:

1. Authentication → Providers → enable **Email** sign-in.
2. Authentication → Users → **Add user** for `kasir@rentdesk.id`,
   `mekanik@rentdesk.id` and `owner@rentdesk.id` with password `rentdesk123`
   (auto-confirm the email).

The first online demo login seeds that account's fleet, customers and service
schedules once (rentals stay local - bookings are created through RPCs). When
Supabase is unreachable or rejects the credentials, login falls back to
local-only mode exactly as before, with a small notice when it was rejected
while online. Without the dashboard setup nothing breaks: the demo simply
stays local.

## Checks

```bash
flutter analyze
flutter test
```
