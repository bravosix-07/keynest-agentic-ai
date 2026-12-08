-- =====================================================================
-- 03_viewing_requests.sql  -  ENHANCEMENT: a WRITE tool for the agent
-- The agent can book a viewing, but only through this validated function.
-- =====================================================================

create table if not exists public.viewing_requests (
  id              bigserial primary key,
  listing_code    text not null references public.listings (listing_code),
  visitor_name    text not null,
  visitor_email   text not null check (visitor_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  preferred_time  timestamptz not null,
  status          text not null default 'requested',
  created_at      timestamptz not null default now()
);

alter table public.viewing_requests enable row level security;   -- no policies = no public access

-- SECURITY DEFINER lets the function insert even though callers can't.
-- All the business rules live HERE, not in the prompt, so a jailbroken
-- model still can't book an unavailable listing.
create or replace function public.request_viewing(
  p_listing_code   text,
  p_visitor_name   text,
  p_visitor_email  text,
  p_preferred_time timestamptz
)
returns table (request_id bigint, listing_code text, preferred_time timestamptz, status text)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_listing public.listings%rowtype;
begin
  select * into v_listing from public.listings l where l.listing_code = p_listing_code;

  if not found then
    raise exception 'Unknown listing code: %', p_listing_code;
  end if;
  if v_listing.status <> 'Available' or not v_listing.viewing_available then
    raise exception 'Listing % is not open for viewings (status: %)', p_listing_code, v_listing.status;
  end if;
  if p_preferred_time <= now() then
    raise exception 'Preferred time must be in the future';
  end if;

  return query
    insert into public.viewing_requests as vr (listing_code, visitor_name, visitor_email, preferred_time)
    values (p_listing_code, trim(p_visitor_name), lower(trim(p_visitor_email)), p_preferred_time)
    returning vr.id, vr.listing_code, vr.preferred_time, vr.status;
end;
$$;

-- Only the service role (n8n's backend credential) may call it.
revoke all on function public.request_viewing(text, text, text, timestamptz) from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on function public.request_viewing(text, text, text, timestamptz) from anon;
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.request_viewing(text, text, text, timestamptz) to service_role;
  end if;
end $$;

select pg_notify('pgrst', 'reload schema');
