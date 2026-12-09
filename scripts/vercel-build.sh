#!/usr/bin/env bash
# Vercel build: Vercel's build image ships no Flutter, so install a pinned
# SDK first and then produce the static web bundle. Credentials come from the
# Vercel project's environment variables (SUPABASE_URL / SUPABASE_ANON_KEY)
# and are compiled in with --dart-define; the anon key is public by design.
set -euo pipefail

FLUTTER_VERSION="${FLUTTER_VERSION:-3.50.1}"
export PATH="$HOME/flutter/bin:$PATH"

echo "==> Flutter: $(command -v flutter || echo 'not installed yet')"

if ! command -v flutter >/dev/null 2>&1; then
  echo "==> Installing Flutter $FLUTTER_VERSION"
  git clone --depth 1 --branch "$FLUTTER_VERSION" \
    https://github.com/flutter/flutter.git "$HOME/flutter"
fi

flutter config --no-analytics >/dev/null
flutter --version

echo "==> Precaching web artifacts"
flutter precache --web

echo "==> flutter pub get"
flutter pub get

if [ -z "${SUPABASE_URL:-}" ] || [ -z "${SUPABASE_ANON_KEY:-}" ]; then
  echo "WARNING: SUPABASE_URL / SUPABASE_ANON_KEY are not set; the app will deploy in offline/demo mode." >&2
fi

DART_DEFINES=(
  --dart-define="SUPABASE_URL=${SUPABASE_URL:-}"
  --dart-define="SUPABASE_ANON_KEY=${SUPABASE_ANON_KEY:-}"
)
# Optional. Only pass it when non-empty: an empty --dart-define would override
# the compiled-in default and lock the Manajer view for everybody.
if [ -n "${MANAGER_PIN:-}" ]; then
  echo "==> Using a custom MANAGER_PIN from the environment"
  DART_DEFINES+=(--dart-define="MANAGER_PIN=${MANAGER_PIN}")
else
  echo "==> MANAGER_PIN not set; using the build-time default PIN" >&2
fi

echo "==> flutter build web --release"
flutter build web --release "${DART_DEFINES[@]}"

echo "==> Build output:"
ls -la build/web
