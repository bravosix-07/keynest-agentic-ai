#!/usr/bin/env bash
# Creates tables/functions and loads sample listings.
# Usage:  DATABASE_URL='postgresql://postgres:<pw>@db.<ref>.supabase.co:5432/postgres' ./scripts/setup-database.sh
# NOTE: DATABASE_URL is the *Postgres connection string* (Supabase > Project Settings > Database),
#       NOT the https://<ref>.supabase.co API URL.
set -euo pipefail

: "${DATABASE_URL:?Set DATABASE_URL to your Postgres connection string}"
cd "$(dirname "$0")/.."

echo "==> Creating schema"
for f in database/01_listings.sql database/02_knowledge_base.sql database/03_viewing_requests.sql database/04_hybrid_search.sql; do
  echo "    running $f"
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null
done

echo "==> Loading sample listings (idempotent: existing listing_codes are skipped)"
# \copy needs an explicit column list because the table has an auto-generated id/created_at.
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q <<'SQL'
begin;
create temp table _stage (
  listing_code text, city text, neighborhood text, property_type text, bedrooms int,
  bathrooms numeric, furnished boolean, pets_allowed boolean, price_usd int,
  units_available int, status text, viewing_available boolean, listing_url text
) on commit drop;
\copy _stage from 'data/listings.csv' with (format csv, header true)
insert into public.listings
  (listing_code, city, neighborhood, property_type, bedrooms, bathrooms, furnished,
   pets_allowed, price_usd, units_available, status, viewing_available, listing_url)
select * from _stage
on conflict (listing_code) do nothing;
commit;
SQL

echo "==> Done. Rows in listings: $(psql "$DATABASE_URL" -tAc 'select count(*) from public.listings')"
echo "Next: ingest data/knowledge/*.md through the n8n ingestion workflow (see docs/n8n-build-guide.md)."
