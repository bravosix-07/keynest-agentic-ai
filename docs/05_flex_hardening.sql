-- 05_flex_hardening.sql
-- Makes search_listings_flex() tolerant of the junk values an LLM sends for filters the user never asked for.
-- Observed failures with the original version (all returned 0 rows or an error):
--   max_price "0" | neighborhood "any" | property_type "N/A" | city "Raleigh, NC" | max_price "N/A" (type error)
-- Rules:
--   * text placeholders (blank, null, none, any, all, n/a, unknown, ...) mean "no filter"
--   * numbers are parsed from text like "$2,500"; non-numeric or 0 means "no filter"
--   * pets_allowed / furnished: only an explicit true/yes narrows the search. "false" means "not requested",
--     because the agent is told to pass only filters the user asked for (nobody asks for "no pets allowed").
--   * city "Raleigh, NC" -> "raleigh"
-- Same signature as before, so `create or replace` is safe and re-runnable.
create or replace function public.search_listings_flex(filters jsonb default '{}'::jsonb)
returns table (
  listing_code text, city text, neighborhood text, property_type text, bedrooms int,
  bathrooms numeric, furnished boolean, pets_allowed boolean, price_usd int,
  units_available int, status text, viewing_available boolean, listing_url text
)
language sql
stable
as $$
  with raw as (
    select
      lower(trim(coalesce(filters->>'city', '')))          as city,
      lower(trim(coalesce(filters->>'neighborhood', '')))  as hood,
      lower(trim(coalesce(filters->>'property_type', ''))) as ptype,
      lower(trim(coalesce(filters->>'pets_allowed', '')))  as pets,
      lower(trim(coalesce(filters->>'furnished', '')))     as furn,
      lower(trim(coalesce(filters->>'status', '')))        as status,
      regexp_replace(coalesce(filters->>'min_bedrooms', ''), '[^0-9]', '', 'g') as min_bd,
      regexp_replace(coalesce(filters->>'max_bedrooms', ''), '[^0-9]', '', 'g') as max_bd,
      regexp_replace(coalesce(filters->>'min_price', ''),    '[^0-9]', '', 'g') as pmin,
      regexp_replace(coalesce(filters->>'max_price', ''),    '[^0-9]', '', 'g') as pmax,
      regexp_replace(coalesce(filters->>'limit', ''),        '[^0-9]', '', 'g') as lim
  ),
  f as (
    select
      nullif(case when city  in ('','null','none','any','all','n/a','na','unknown','undefined','unspecified','not specified','-') then '' else split_part(city, ',', 1) end, '') as city,
      case when hood  in ('','null','none','any','all','n/a','na','unknown','undefined','unspecified','not specified','-') then null else hood  end as hood,
      case when ptype in ('','null','none','any','all','n/a','na','unknown','undefined','unspecified','not specified','-') then null else ptype end as ptype,
      case when pets in ('true','yes','t','1')  then true else null end as pets,
      case when furn in ('true','yes','t','1')  then true else null end as furn,
      case when min_bd = '' or min_bd::bigint = 0 then null else least(min_bd::bigint, 100)::int end as min_bd,
      case when max_bd = '' or max_bd::bigint = 0 then null else least(max_bd::bigint, 100)::int end as max_bd,
      case when pmin   = '' or pmin::numeric   = 0 then null else least(pmin::numeric, 1000000)::int end as pmin,
      case when pmax   = '' or pmax::numeric   = 0 then null else least(pmax::numeric, 1000000)::int end as pmax,
      case when status in ('','null','none','any','n/a','na') then 'Available'
           when status = 'all' then null            -- explicit "all statuses" is still possible
           else status end as status,
      case when lim = '' or lim::bigint = 0 then 10 else least(lim::bigint, 25)::int end as lim
    from raw
  )
  -- Guardrail: with no city AND no neighbourhood the tool would return "the cheapest 10 anywhere" (all one city),
  -- which the agent misreads as "nothing in the city I asked about" (observed: tool called with input {}).
  -- Instead return ONE instruction row so the model retries with a city (or asks the user).
  select s.* from f,
    lateral public.search_listings(f.city, f.hood, f.ptype, f.min_bd, f.max_bd, f.pets, f.furn,
                                   f.pmin, f.pmax, f.status, f.lim) s
  where f.city is not null or f.hood is not null
  union all
  select 'ERROR_NO_CITY'::text,
         'You called search_listings without a city. Call it again with "city" set to one of: Austin, Denver, Seattle, Chicago, Raleigh. If the user did not name a city, ask them which one.'::text,
         null::text, null::text, null::int, null::numeric, null::boolean, null::boolean,
         null::int, null::int, null::text, null::boolean, null::text
  from f
  where f.city is null and f.hood is null
$$;

grant execute on function public.search_listings_flex(jsonb) to anon, authenticated, service_role;
select pg_notify('pgrst', 'reload schema');
