-- =====================================================================
-- 01_listings.sql  -  STRUCTURED data source (replaces `inventory`)
-- Questions it answers: exact filters (city, price, bedrooms, pets...)
-- =====================================================================

create table if not exists public.listings (
  id                 bigserial primary key,
  listing_code       text unique not null,          -- like the VIN in the car project
  city               text not null,
  neighborhood       text not null,
  property_type      text not null check (property_type in ('Studio','Apartment','House')),
  bedrooms           int  not null check (bedrooms >= 0),
  bathrooms          numeric(3,1) not null check (bathrooms > 0),
  furnished          boolean not null default false,
  pets_allowed       boolean not null default false,
  price_usd          int  not null check (price_usd > 0),   -- monthly rent
  units_available    int  not null default 0 check (units_available >= 0),
  status             text not null check (status in ('Available','Pending','Rented')),
  viewing_available  boolean not null default false,
  listing_url        text,
  created_at         timestamptz not null default now()
);

-- Indexes on the columns the agent filters on most.
create index if not exists listings_city_idx   on public.listings (lower(city));
create index if not exists listings_status_idx on public.listings (status);
create index if not exists listings_price_idx  on public.listings (price_usd);

-- ---------------------------------------------------------------------
-- search_listings(): the function the agent's SQL tool calls.
-- Every parameter is optional, so ONE function serves any combination.
-- ---------------------------------------------------------------------
create or replace function public.search_listings(
  p_city           text    default null,
  p_neighborhood   text    default null,
  p_property_type  text    default null,
  p_min_bedrooms   int     default null,
  p_max_bedrooms   int     default null,
  p_pets_allowed   boolean default null,
  p_furnished      boolean default null,
  p_price_min      int     default null,
  p_price_max      int     default null,
  p_status         text    default 'Available',   -- null = any status
  p_limit          int     default 10
)
returns table (
  listing_code      text,
  city              text,
  neighborhood      text,
  property_type     text,
  bedrooms          int,
  bathrooms         numeric,
  furnished         boolean,
  pets_allowed      boolean,
  price_usd         int,
  units_available   int,
  status            text,
  viewing_available boolean,
  listing_url       text
)
language sql
stable
as $$
  select l.listing_code, l.city, l.neighborhood, l.property_type, l.bedrooms,
         l.bathrooms, l.furnished, l.pets_allowed, l.price_usd,
         l.units_available, l.status, l.viewing_available, l.listing_url
  from public.listings l
  where (p_city          is null or lower(l.city)          = lower(trim(p_city)))
    and (p_neighborhood  is null or lower(l.neighborhood)  = lower(trim(p_neighborhood)))
    and (p_property_type is null or lower(l.property_type) = lower(trim(p_property_type)))
    and (p_min_bedrooms  is null or l.bedrooms >= p_min_bedrooms)
    and (p_max_bedrooms  is null or l.bedrooms <= p_max_bedrooms)
    and (p_pets_allowed  is null or l.pets_allowed = p_pets_allowed)
    and (p_furnished     is null or l.furnished    = p_furnished)
    and (p_price_min     is null or l.price_usd   >= p_price_min)
    and (p_price_max     is null or l.price_usd   <= p_price_max)
    and (p_status        is null or lower(l.status) = lower(trim(p_status)))
  order by l.price_usd asc, l.listing_code
  limit greatest(1, least(coalesce(p_limit, 10), 25));   -- hard cap: the model can't dump the table
$$;

-- ---------------------------------------------------------------------
-- search_listings_flex(): tolerant wrapper for LLM tool calls.
-- Models sometimes send "" or "null" for filters they don't need, and
-- PostgREST rejects "" for an int parameter. This takes ONE jsonb object,
-- treats blank/"null" values as "no filter", and then calls search_listings().
--   body: {"filters": {"city": "Austin", "pets_allowed": "true", "max_price": "3000"}}
-- Recognised keys: city, neighborhood, property_type, min_bedrooms, max_bedrooms,
--                  pets_allowed, furnished, min_price, max_price, status, limit
-- ---------------------------------------------------------------------
create or replace function public.search_listings_flex(filters jsonb default '{}'::jsonb)
returns table (
  listing_code text, city text, neighborhood text, property_type text, bedrooms int,
  bathrooms numeric, furnished boolean, pets_allowed boolean, price_usd int,
  units_available int, status text, viewing_available boolean, listing_url text
)
language sql
stable
as $$
  with f as (
    select
      nullif(nullif(lower(trim(filters->>'city')), ''), 'null')          as city,
      nullif(nullif(lower(trim(filters->>'neighborhood')), ''), 'null')  as hood,
      nullif(nullif(lower(trim(filters->>'property_type')), ''), 'null') as ptype,
      nullif(nullif(trim(filters->>'min_bedrooms'), ''), 'null')::int    as min_bd,
      nullif(nullif(trim(filters->>'max_bedrooms'), ''), 'null')::int    as max_bd,
      nullif(nullif(lower(trim(filters->>'pets_allowed')), ''), 'null')::boolean as pets,
      nullif(nullif(lower(trim(filters->>'furnished')), ''), 'null')::boolean    as furn,
      nullif(nullif(trim(filters->>'min_price'), ''), 'null')::int       as pmin,
      nullif(nullif(trim(filters->>'max_price'), ''), 'null')::int       as pmax,
      coalesce(nullif(nullif(trim(filters->>'status'), ''), 'null'), 'Available') as status,
      coalesce(nullif(nullif(trim(filters->>'limit'), ''), 'null')::int, 10)     as lim
  )
  select s.* from f,
    lateral public.search_listings(f.city, f.hood, f.ptype, f.min_bd, f.max_bd, f.pets, f.furn,
                                   f.pmin, f.pmax, f.status, f.lim) s
$$;

-- ---------------------------------------------------------------------
-- Security: read-only for the public/anon key. RLS is ON, with one
-- SELECT policy. (Supabase already has the roles anon/authenticated.)
-- ---------------------------------------------------------------------
alter table public.listings enable row level security;

drop policy if exists listings_read on public.listings;
create policy listings_read on public.listings
  for select to anon, authenticated using (true);

select pg_notify('pgrst', 'reload schema');   -- make the new RPC visible to the REST API
