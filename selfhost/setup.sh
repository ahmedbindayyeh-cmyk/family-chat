#!/usr/bin/env bash
# Starts (or updates) the family chat server on this computer.
#   ./setup.sh https://your-mac.your-tailnet.ts.net
# Safe to run again: it keeps the existing keys and data, refreshes the web page and functions.
set -euo pipefail
cd "$(dirname "$0")"

PUBLIC_URL="${1:-}"
OLD_URL=https://qdkjdbrpskwxaehasyos.supabase.co
b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
jwt() { # role, secret
  local now h p s
  now=$(date +%s)
  h=$(printf '{"alg":"HS256","typ":"JWT"}' | b64url)
  p=$(printf '{"role":"%s","iss":"supabase","iat":%d,"exp":%d}' "$1" "$now" $((now + 315360000)) | b64url)
  s=$(printf '%s.%s' "$h" "$p" | openssl dgst -sha256 -hmac "$2" -binary | b64url)
  printf '%s.%s.%s' "$h" "$p" "$s"
}

command -v docker >/dev/null || { echo "Docker is not installed. Install Docker Desktop first."; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker is not running. Open Docker Desktop and try again."; exit 1; }

# 1. Keys, made once and kept in .env (never commit it).
if [ ! -f .env ]; then
  [ -n "$PUBLIC_URL" ] || { echo "First run needs the public address, e.g. ./setup.sh https://imac.tail1234.ts.net"; exit 1; }
  secret=$(openssl rand -hex 32)
  umask 077
  cat > .env <<EOF
POSTGRES_PASSWORD=$(openssl rand -hex 24)
JWT_SECRET=$secret
ANON_KEY=$(jwt anon "$secret")
SERVICE_ROLE_KEY=$(jwt service_role "$secret")
PUBLIC_URL=$PUBLIC_URL
EOF
  echo "Made new keys in .env"
elif [ -n "$PUBLIC_URL" ]; then
  sed -i.bak "s|^PUBLIC_URL=.*|PUBLIC_URL=$PUBLIC_URL|" .env && rm -f .env.bak
fi
set -a; . ./.env; set +a

# 2. The web page: the app's files plus config.js that points it at this server.
# Empty the folder in place (Docker Desktop on Mac loses a mount whose folder is replaced).
mkdir -p web && find web -mindepth 1 -delete
for f in index.html sw.js manifest.webmanifest icon-192.png icon-512.png frame.jpg paper.jpg qr.min.js jsqr.min.js; do
  cp "../$f" web/
done
printf 'window.FC_CONFIG={url:location.origin,key:"%s"};\n' "$ANON_KEY" > web/config.js

# 3. Start everything.
docker compose up -d --remove-orphans
psql() { docker compose exec -T db psql -v ON_ERROR_STOP=1 -U supabase_admin -d postgres -q "$@"; }
printf 'Waiting for the database'
until docker compose exec -T db pg_isready -U postgres -h localhost >/dev/null 2>&1; do printf .; sleep 2; done
until psql -tAc 'select 1' >/dev/null 2>&1; do printf .; sleep 2; done; echo

if [ "$(psql -tAc "select to_regclass('public.messages') is null")" = "t" ]; then
  echo "Creating tables and functions"
  psql -f - < db/01-tables.sql
  psql -f - < db/02-functions.sql
  docker compose restart rest >/dev/null
fi
# Later additions are safe to re-apply on every run.
for f in db/04-*.sql; do psql -f - < "$f"; done
docker compose exec -T db psql -U supabase_admin -d postgres -qc "notify pgrst, 'reload schema'"

printf 'Waiting for file storage'
until [ "$(psql -tAc "select to_regclass('storage.buckets') is not null and exists (select 1 from information_schema.columns where table_schema='storage' and table_name='buckets' and column_name='file_size_limit')")" = "t" ]; do printf .; sleep 2; done; echo
psql -f - < db/03-buckets.sql

# 4. Move the data over from Supabase cloud, once (migration/ is filled in by Claude).
if [ -f migration/data.sql ] && [ "$(psql -tAc 'select count(*) from public.members')" = "0" ]; then
  echo "Importing messages from the old server"
  # Triggers off while importing, so old messages do not ring everyone's phone again.
  { echo "set session_replication_role = replica;"; cat migration/data.sql; } | psql -f -
  if [ -f migration/files.txt ]; then
    while IFS=' ' read -r bucket path; do
      [ -n "$bucket" ] || continue
      tmp=$(mktemp)
      curl -fsS "$OLD_URL/storage/v1/object/public/$bucket/$path" -o "$tmp" || { echo "  could not fetch $bucket/$path"; rm -f "$tmp"; continue; }
      type=$(file -b --mime-type "$tmp")
      curl -fsS -X POST "http://127.0.0.1:8080/storage/v1/object/$bucket/$path" \
        -H "Authorization: Bearer $SERVICE_ROLE_KEY" -H "apikey: $SERVICE_ROLE_KEY" -H "Content-Type: $type" \
        -H 'cache-control: 31536000' -H 'x-upsert: true' --data-binary @"$tmp" >/dev/null && echo "  copied $bucket/$path"
      rm -f "$tmp"
    done < migration/files.txt
  fi
fi

# 5. New messages ring phones through this server's own push function.
psql -c "insert into private.settings(key, value) values ('push_url', 'http://web:8080/functions/v1/push') on conflict (key) do update set value = excluded.value"
if [ "$(psql -tAc "select count(*) from private.settings where key in ('vapid_public','vapid_private','hook_secret','family_code_hash')")" != "4" ]; then
  echo "Note: push keys or family code are not set yet (they come with the data import)."
fi

echo
echo "Done. The chat is at $PUBLIC_URL (and http://127.0.0.1:8080 on this Mac)."
