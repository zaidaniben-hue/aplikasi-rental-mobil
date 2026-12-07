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
```

Do not configure `SUPABASE_SERVICE_ROLE_KEY` for these functions.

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

The local demo login is for development only. Demo credentials are intentionally
simple and must not be used against a production backend. The demo login does
not create a server session, so it exercises the same UI view modes against
local data.

## Checks

```bash
flutter analyze
flutter test
```
