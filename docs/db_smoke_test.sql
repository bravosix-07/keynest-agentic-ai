-- Run:  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/db_smoke_test.sql
-- Each block raises an exception on failure. Everything runs in a transaction that is rolled back.
begin;

do $$ begin
  assert (select count(*) from public.listings) >= 40, 'expected >= 40 listings';
  assert not exists (select 1 from public.search_listings(p_status => null, p_limit => 25) where status is null), 'null status';
end $$;

-- default status filter = Available only
do $$ begin
  assert not exists (select 1 from public.search_listings(p_limit => 25) where status <> 'Available'),
    'default search returned non-available listings';
end $$;

-- filters combine and are case-insensitive
do $$ declare n int; begin
  select count(*) into n from public.search_listings(p_city => ' austin ', p_pets_allowed => true, p_min_bedrooms => 2, p_price_max => 3000);
  assert n >= 1, 'expected at least one pet-friendly 2+ bed in Austin under 3000';
  assert not exists (
    select 1 from public.search_listings(p_city => 'Austin', p_pets_allowed => true, p_min_bedrooms => 2, p_price_max => 3000)
    where city <> 'Austin' or pets_allowed is not true or bedrooms < 2 or price_usd > 3000), 'filter leak';
end $$;

-- results sorted by price asc
do $$ begin
  assert (select array_agg(price_usd order by ord) = array_agg(price_usd order by price_usd)
          from (select price_usd, row_number() over () ord from public.search_listings(p_limit => 25)) s),
    'not sorted by price';
end $$;

-- the row cap cannot be bypassed
do $$ begin
  assert (select count(*) from public.search_listings(p_status => null, p_limit => 9999)) <= 25, 'limit cap broken';
end $$;

-- a nonsense query returns nothing (agent must say "none found", not invent)
do $$ begin
  assert (select count(*) from public.search_listings(p_city => 'Atlantis')) = 0, 'Atlantis exists?!';
end $$;

-- flex wrapper: blanks / "null" strings mean "no filter" and must not crash on int/boolean casts
do $$ declare n_flex int; n_direct int; begin
  select count(*) into n_flex   from public.search_listings_flex('{"city":"Austin","min_bedrooms":"","pets_allowed":"null","max_price":"3000","furnished":""}'::jsonb);
  select count(*) into n_direct from public.search_listings(p_city => 'Austin', p_price_max => 3000);
  assert n_flex = n_direct and n_flex > 0, format('flex (%s) disagrees with direct (%s)', n_flex, n_direct);
  assert (select count(*) from public.search_listings_flex('{"city":"Austin"}'::jsonb)) between 1 and 10, 'flex default limit';
  assert (select count(*) from public.search_listings_flex('{"city":"Austin","pets_allowed":"true","min_bedrooms":"2","max_price":"3000"}')) = 1, 'flex strings coerced wrong';
end $$;

-- viewing rules live in the DB
do $$ declare ok_code text; bad_code text; r record; begin
  select listing_code into ok_code  from public.listings where status = 'Available' and viewing_available limit 1;
  select listing_code into bad_code from public.listings where status = 'Rented' limit 1;

  select * into r from public.request_viewing(ok_code, 'Test User', 'Test@Example.com', now() + interval '2 days');
  assert r.status = 'requested', 'viewing not created';
  assert (select visitor_email from public.viewing_requests where id = r.request_id) = 'test@example.com', 'email not normalised';

  begin
    perform public.request_viewing(bad_code, 'X', 'x@example.com', now() + interval '2 days');
    assert false, 'rented listing was bookable';
  exception when raise_exception then null; end;

  begin
    perform public.request_viewing(ok_code, 'X', 'x@example.com', now() - interval '1 day');
    assert false, 'past time accepted';
  exception when raise_exception then null; end;

  begin
    perform public.request_viewing(ok_code, 'X', 'not-an-email', now() + interval '2 days');
    assert false, 'bad email accepted';
  exception when check_violation then null; end;
end $$;

-- vector + hybrid search work end to end with synthetic 1536-d vectors
do $$ declare v1 vector(1536); v2 vector(1536); top bigint; hy bigint; begin
  select array_agg(case when i = 1 then 1.0 else 0.0 end)::vector(1536) into v1 from generate_series(1,1536) i;
  select array_agg(case when i = 2 then 1.0 else 0.0 end)::vector(1536) into v2 from generate_series(1,1536) i;
  insert into public.property_knowledge_base (content, embedding, metadata) values
    ('Pet deposit is 300 dollars per pet.', v1, '{"doc_type":"policy"}'),
    ('Raleigh neighborhoods guide: Glenwood South nightlife.', v2, '{"doc_type":"guide"}');

  select id into top from public.match_documents('{}'::jsonb, 1, v1);
  assert (select content from public.property_knowledge_base where id = top) like 'Pet deposit%', 'vector match wrong';

  assert (select count(*) from public.match_documents('{"doc_type":"guide"}'::jsonb, 5, v1)) = 1, 'metadata filter broken';

  -- keyword says "Glenwood" (row 2), vector says row 1 -> both appear, hybrid finds the keyword-only hit
  assert exists (select 1 from public.hybrid_match_documents('Glenwood', v1, 5) h where h.content like 'Raleigh%'), 'hybrid missed keyword hit';
end $$;

rollback;
select 'ALL DB SMOKE TESTS PASSED' as result;
