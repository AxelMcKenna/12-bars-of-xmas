#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
container="xmas-native-tests-$$"
trap 'docker rm -f "$container" >/dev/null 2>&1 || true' EXIT
docker run --rm -d --name "$container" -e POSTGRES_HOST_AUTH_METHOD=trust postgres:17-bookworm -c wal_level=logical >/dev/null
i=0
until docker exec "$container" pg_isready -U postgres >/dev/null 2>&1; do
  i=$((i+1))
  if [ "$i" -ge 20 ]; then docker logs "$container"; exit 1; fi
  sleep 1
done
psql() { docker exec -i "$container" psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres; }
psql < ios/Tests/local-platform.sql
psql < supabase/migrations/20261206073507_crawl.sql
# The harness lacks Supabase's pg_cron extension. SQL functions still run unchanged.
sed '/^create extension if not exists pg_cron;/d; /^select cron.schedule/d' supabase/migrations/20261206074402_crawl_operations.sql | psql
psql < supabase/migrations/20261206080310_native_v2.sql
psql < supabase/migrations/20261206081855_native_push_token_validation.sql
psql < supabase/migrations/20261206082034_native_push_delivery_lease.sql
psql < supabase/migrations/20261213081732_review_safety.sql
psql < ios/Tests/v2.sql
