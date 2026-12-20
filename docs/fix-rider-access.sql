-- Fix: "No rider record is linked to <email>" / dashboard shows "Rider",
-- no deliveries, and availability cannot be saved.
--
-- The app finds the signed-in rider's row in public.rider by user_id (the
-- Supabase Auth id), then by email. It fails when either:
--   A. the row has no user_id and its email differs from the login, or
--   B. row level security (RLS) is on for rider and no policy lets a rider
--      read and update their own row, so the row is silently invisible.
--
-- Run in Supabase -> SQL Editor. Safe to re-run. It does NOT turn RLS on or
-- off: policies below are inert while RLS is off and take effect once it is
-- on, so the web admin and customer sites keep working either way.
-- ---------------------------------------------------------------------------


-- ---------------------------------------------------------------------------
-- 1. Diagnose. Put the email the rider logs in with on the next line.
-- ---------------------------------------------------------------------------
with login as (select lower(trim('manushkadivyan@gmail.com')) as email)
select
  (select relrowsecurity from pg_class
    where oid = 'public.rider'::regclass)                  as rider_rls_on,
  u.id                                                      as auth_user_id,
  u.email                                                   as auth_email,
  r."NIC"                                                   as rider_nic,
  r.email                                                   as rider_email,
  r.user_id                                                 as rider_user_id,
  case
    when u.id is null then 'No Auth account with this email: register first'
    when r."NIC" is null then 'No rider row with this email (case/spaces ignored): fix rider.email'
    when r.user_id is null then 'Cause A: rider.user_id empty -> step 2 fixes it'
    when r.user_id <> u.id then 'rider.user_id points at a different account'
    else 'Row is linked; if the app still fails, it is cause B -> step 3'
  end                                                       as diagnosis
from login
left join auth.users u on lower(u.email) = login.email
left join public.rider r on lower(trim(r.email)) = login.email;

-- Policies currently on the rider table:
select policyname, cmd, qual, with_check
from pg_policies
where schemaname = 'public' and tablename = 'rider';


-- ---------------------------------------------------------------------------
-- 2. Cause A: link rider rows to their Auth account by email.
--    Email is compared without case or surrounding spaces. A row is skipped
--    when another rider row shares that email or already holds that Auth id,
--    so a duplicate can never be linked to the wrong person.
-- ---------------------------------------------------------------------------
alter table public.rider add column if not exists user_id uuid;

update public.rider r
set user_id = u.id
from auth.users u
where r.user_id is null
  and lower(trim(r.email)) = lower(u.email)
  and not exists (
    select 1 from public.rider other
    where other.ctid <> r.ctid
      and (lower(trim(other.email)) = lower(trim(r.email))
           or other.user_id = u.id)
  );

-- Rows still unlinked after this need a human: usually a typo in rider.email.
select "NIC", "Name", email
from public.rider
where user_id is null;


-- ---------------------------------------------------------------------------
-- 3. Cause B: let each rider read and update only their own data.
--    Matches on user_id, or on the email in the rider's login token for rows
--    step 2 could not link.
-- ---------------------------------------------------------------------------
grant select, update on public.rider to authenticated;

drop policy if exists "Riders read own rider row" on public.rider;
create policy "Riders read own rider row"
  on public.rider for select to authenticated
  using (
    user_id = auth.uid()
    or lower(trim(email)) = lower(auth.jwt() ->> 'email')
  );

drop policy if exists "Riders update own rider row" on public.rider;
create policy "Riders update own rider row"
  on public.rider for update to authenticated
  using (
    user_id = auth.uid()
    or lower(trim(email)) = lower(auth.jwt() ->> 'email')
  )
  with check (
    user_id = auth.uid()
    or lower(trim(email)) = lower(auth.jwt() ->> 'email')
  );

-- Trips and deliveries reach a rider through their NIC, so they need the same
-- treatment once RLS is on for those tables.
grant select, update on public.trip to authenticated;
grant select, update on public.delivery to authenticated;

drop policy if exists "Riders read own trips" on public.trip;
create policy "Riders read own trips"
  on public.trip for select to authenticated
  using (
    rider_nic in (
      select r."NIC" from public.rider r
      where r.user_id = auth.uid()
         or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
    )
  );

drop policy if exists "Riders update own trips" on public.trip;
create policy "Riders update own trips"
  on public.trip for update to authenticated
  using (
    rider_nic in (
      select r."NIC" from public.rider r
      where r.user_id = auth.uid()
         or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
    )
  );

drop policy if exists "Riders read own deliveries" on public.delivery;
create policy "Riders read own deliveries"
  on public.delivery for select to authenticated
  using (
    trip_id in (
      select t.trip_id from public.trip t
      where t.rider_nic in (
        select r."NIC" from public.rider r
        where r.user_id = auth.uid()
           or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
      )
    )
  );

drop policy if exists "Riders update own deliveries" on public.delivery;
create policy "Riders update own deliveries"
  on public.delivery for update to authenticated
  using (
    trip_id in (
      select t.trip_id from public.trip t
      where t.rider_nic in (
        select r."NIC" from public.rider r
        where r.user_id = auth.uid()
           or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
      )
    )
  );

-- personal_delivery is assigned by rider user id or NIC. Wrapped so that if
-- either column is named differently here, steps 2-3 above still apply.
do $$
begin
  execute 'grant select, update on public.personal_delivery to authenticated';
  execute 'drop policy if exists "Riders read own personal deliveries" on public.personal_delivery';
  execute $p$
    create policy "Riders read own personal deliveries"
      on public.personal_delivery for select to authenticated
      using (
        assigned_rider_user_id = auth.uid()
        or assigned_rider_nic in (
          select r."NIC" from public.rider r
          where r.user_id = auth.uid()
             or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
        )
      )
  $p$;
  execute 'drop policy if exists "Riders update own personal deliveries" on public.personal_delivery';
  execute $p$
    create policy "Riders update own personal deliveries"
      on public.personal_delivery for update to authenticated
      using (
        assigned_rider_user_id = auth.uid()
        or assigned_rider_nic in (
          select r."NIC" from public.rider r
          where r.user_id = auth.uid()
             or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
        )
      )
  $p$;
exception
  when others then
    raise notice 'personal_delivery policies skipped: %', sqlerrm;
end
$$;
