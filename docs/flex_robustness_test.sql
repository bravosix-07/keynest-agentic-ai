-- Run: psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/flex_robustness_test.sql
do $$
declare n int; codes text;
begin
  -- real filters must still narrow correctly
  select string_agg(listing_code, ',') into codes from search_listings_flex('{"city":"Austin","pets_allowed":"true","min_bedrooms":"2","max_price":"3000"}');
  assert codes = 'KN-AUS-004', 'austin pet query: got '||coalesce(codes,'null');
  select count(*) into n from search_listings_flex('{"city":"Denver","furnished":"true"}');
  assert n = 1, 'denver furnished should be 1, got '||n;
  -- junk placeholders must behave like "no filter"
  select string_agg(listing_code, ',' order by price_usd) into codes from search_listings_flex('{"city":"Raleigh","max_price":"0","min_price":"0","pets_allowed":"false","neighborhood":"any","property_type":"N/A"}');
  assert codes like 'KN-RAL-008,KN-RAL-002%', 'raleigh cheapest with junk args: got '||coalesce(codes,'null');
  select count(*) into n from search_listings_flex('{"city":"Raleigh, NC"}');   assert n = 7, 'city with state suffix';
  select count(*) into n from search_listings_flex('{"city":"Denver","max_price":"N/A"}'); assert n > 0, 'non-numeric price must not error';
  select count(*) into n from search_listings_flex('{"city":"Denver","max_price":"$2,500"}'); assert n > 0, 'formatted price';
  -- no city/neighbourhood: must NOT return a misleading cross-city list, only the retry instruction row
  select count(*), min(listing_code) into n, codes from search_listings_flex('{}');
  assert n = 1 and codes = 'ERROR_NO_CITY', 'empty filters must return the retry row, got '||n||' '||coalesce(codes,'null');
  select count(*), min(listing_code) into n, codes from search_listings_flex('{"city":"","neighborhood":"any","max_price":"0"}');
  assert n = 1 and codes = 'ERROR_NO_CITY', 'junk-only filters must return the retry row';
  select count(*) into n from search_listings_flex('{"neighborhood":"Ballard"}') where listing_code like 'KN-%'; assert n = 3, 'neighbourhood alone is enough';
  -- negative case and safety rules still hold
  select count(*) into n from search_listings_flex('{"city":"Paris"}');          assert n = 0, 'paris must be empty';
  select count(*) into n from search_listings_flex('{"city":"Austin","status":"all","limit":"9999"}'); assert n <= 25, 'row cap';
  select count(*) into n from search_listings_flex('{"city":"Austin"}') where status <> 'Available'; assert n = 0, 'default must be Available only';
end $$;
select 'ALL FLEX ROBUSTNESS TESTS PASSED' as result;
