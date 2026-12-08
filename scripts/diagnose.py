#!/usr/bin/env python3
"""Isolate why the listings tool returns nothing: checks table data, RLS, and the search_listings_flex
function through the SAME REST endpoint + anon key the n8n tool uses. No n8n, no LLM. Standard library only.

PowerShell:
  $env:SUPABASE_URL = "https://<ref>.supabase.co"
  $env:SUPABASE_ANON_KEY = "<anon key>"
  python scripts/diagnose.py
Prints counts and verdicts only; never prints your key.
"""
import json, os, sys, urllib.request, urllib.error, collections

def _load_dotenv():
    """Load ../.env (stdlib). .env values override stale shell vars; placeholders (YOUR/<...>/empty) are ignored."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".env")
    if not os.path.exists(path):
        return
    for line in open(path, encoding="utf-8-sig"):
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        val = val.split("  #")[0].split(" #")[0].strip().strip('"').strip("'")
        if val and "YOUR" not in val and "<" not in val:
            os.environ[key.strip()] = val

_load_dotenv()

URL = (os.environ.get("SUPABASE_URL") or "").rstrip("/")
KEY = os.environ.get("SUPABASE_ANON_KEY") or ""
if not URL or not KEY:
    sys.exit("Set SUPABASE_URL and SUPABASE_ANON_KEY first.")
import re
if "<" in URL or ">" in URL or "your-project" in URL.lower() or not re.match(r"^https://[a-z0-9]{15,25}\.supabase\.co$", URL):
    sys.exit(f"SUPABASE_URL looks wrong: {URL!r}\nIt must look like https://abcdefghijklmnopqrst.supabase.co (Supabase > Project Settings > API > Project URL),\nwith no <angle brackets>, no trailing path, and not the postgresql:// connection string.")
H = {"apikey": KEY, "Content-Type": "application/json"}
if KEY.startswith("eyJ"):   # legacy JWT keys go in Authorization too; new sb_publishable_/sb_secret_ keys are NOT JWTs and must not
    H["Authorization"] = f"Bearer {KEY}"

def call(method, path, body=None):
    req = urllib.request.Request(URL + path, method=method, headers=H,
                                 data=json.dumps(body).encode() if body is not None else None)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read().decode() or "null")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:300]
    except Exception as e:
        return 0, str(e)

def flex(filters):
    return call("POST", "/rest/v1/rpc/search_listings_flex", {"filters": filters})

def codes(res):
    st, data = res
    return f"HTTP {st}: {data}" if st != 200 or not isinstance(data, list) else f"{len(data)} rows {[d['listing_code'] for d in data][:4]}"

print("== 1. TABLE DATA (anon key, REST) ==")
st, rows = call("GET", "/rest/v1/listings?select=listing_code,city,status&limit=1000")
table_ok = st == 200 and isinstance(rows, list)
if st == 0:
    sys.exit(f"Cannot reach {URL}: {rows}\nCheck the URL spelling, your internet/VPN/proxy, and that the Supabase project is not paused.")
if not table_ok:
    print(f"  cannot read listings: HTTP {st} {rows}   -> RLS/grant problem or wrong URL/key")
else:
    print(f"  total rows visible to anon: {len(rows)}   (expected 40)")
    by = collections.Counter((r["city"], r["status"]) for r in rows)
    for city in sorted({r['city'] for r in rows}):
        print(f"  {city:<10}", {s: n for (c, s), n in by.items() if c == city})
    missing = {"Austin","Denver","Seattle","Chicago","Raleigh"} - {r["city"] for r in rows}
    if missing: print("  MISSING CITIES:", sorted(missing))

print("\n== 2. FUNCTION, clean arguments ==")
for label, f in [("Raleigh", {"city": "Raleigh"}), ("Denver furnished", {"city": "Denver", "furnished": "true"}),
                 ("Seattle/Ballard", {"city": "Seattle", "neighborhood": "Ballard"}),
                 ("Austin pets 2bd <3000", {"city": "Austin", "pets_allowed": "true", "min_bedrooms": "2", "max_price": "3000"})]:
    print(f"  {label:<24}{codes(flex(f))}")

print("\n== 3. FUNCTION, junk arguments an LLM might send (needs 05_flex_hardening.sql) ==")
junk = {"city": "Raleigh", "max_price": "0", "min_price": "0", "pets_allowed": "false", "neighborhood": "any", "property_type": "N/A"}
j = flex(junk); print(f"  Raleigh + junk            {codes(j)}")
j2 = flex({"city": "Raleigh, NC"}); print(f"  'Raleigh, NC'             {codes(j2)}")

print("\n== VERDICT ==")
if not table_ok:
    print("  A) The anon key cannot read 'listings' (or URL/key wrong). Re-run database/01_listings.sql; check the anon key.")
elif len(rows) < 40:
    print(f"  B) DATA: Supabase has only {len(rows)}/40 listings. Reload: psql \"$DATABASE_URL\" ... ./scripts/setup-database.sh,")
    print("     or in the SQL editor run database/01_listings.sql then import data/listings.csv (see script for column list).")
elif flex({"city": "Raleigh"})[0] == 200 and not flex({"city": "Raleigh"})[1]:
    print("  C) Data is present but search_listings_flex returns nothing for a clean query: function is stale/different.")
    print("     Run database/01_listings.sql and database/05_flex_hardening.sql in the SQL editor.")
elif j[0] != 200 or not j[1] or not j2[1]:
    print("  D) Clean queries work but junk arguments fail: 05_flex_hardening.sql is NOT applied in this database. Run it.")
else:
    print("  E) Database layer is healthy. The problem is in the n8n tool (what it sends / how it returns results).")
    print("     Next: open the failing run in n8n > Executions > search_listings node, and note the exact input and output.")