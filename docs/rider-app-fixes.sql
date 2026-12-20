-- SC Courier rider app: database changes the app needs.
--
-- Run the whole file in Supabase -> SQL Editor. Safe to re-run. It only adds
-- columns, a table, functions, triggers and a storage bucket; it does not
-- remove anything or turn row level security on, so the web admin and
-- customer sites keep working.
-- ---------------------------------------------------------------------------


-- ---------------------------------------------------------------------------
-- 1. Profile photo: a column to hold its link, and the bucket it uploads to.
--    Without these the photo was dropped silently on save.
-- ---------------------------------------------------------------------------
alter table public.rider add column if not exists "Profile_Photo_Url" text;
alter table public.rider add column if not exists user_id uuid;

insert into storage.buckets (id, name, public)
values ('rider-assets', 'rider-assets', true)
on conflict (id) do update set public = true;

-- Paths are <folder>/<auth user id>/<file>; a rider may write only their own.
drop policy if exists "Riders upload own files" on storage.objects;
create policy "Riders upload own files"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'rider-assets'
    and (storage.foldername(name))[2] = auth.uid()::text
  );

drop policy if exists "Riders replace own files" on storage.objects;
create policy "Riders replace own files"
  on storage.objects for update to authenticated
  using (
    bucket_id = 'rider-assets'
    and (storage.foldername(name))[2] = auth.uid()::text
  );

drop policy if exists "Riders read own files" on storage.objects;
create policy "Riders read own files"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'rider-assets'
    and (storage.foldername(name))[2] = auth.uid()::text
  );


-- ---------------------------------------------------------------------------
-- 2. "Add delivery" details. delivery only had addresses, so recipient,
--    phone, parcel, distance and price were thrown away.
--    trip_id may be empty so a declined delivery can wait for a new rider.
-- ---------------------------------------------------------------------------
alter table public.delivery add column if not exists recipient_name text;
alter table public.delivery add column if not exists recipient_phone text;
alter table public.delivery add column if not exists package_description text;
alter table public.delivery add column if not exists distance_km numeric;
alter table public.delivery add column if not exists price numeric;
alter table public.delivery add column if not exists pickup_lat double precision;
alter table public.delivery add column if not exists pickup_lng double precision;
alter table public.delivery add column if not exists drop_lat double precision;
alter table public.delivery add column if not exists drop_lng double precision;
alter table public.delivery alter column trip_id drop not null;


-- ---------------------------------------------------------------------------
-- 3. Live location. The app sends a fix every few seconds; until now there was
--    nowhere to keep it.
--      delivery / personal_delivery .rider_lat, .rider_lng, .last_location_at
--        -> what the customer site reads for that parcel
--      rider_locations -> one row per rider, for the admin
-- ---------------------------------------------------------------------------
alter table public.delivery add column if not exists rider_lat double precision;
alter table public.delivery add column if not exists rider_lng double precision;
alter table public.delivery add column if not exists last_location_at timestamptz;

alter table public.personal_delivery add column if not exists assigned_rider_user_id uuid;
alter table public.personal_delivery add column if not exists assigned_rider_nic text;
alter table public.personal_delivery add column if not exists rider_lat double precision;
alter table public.personal_delivery add column if not exists rider_lng double precision;
alter table public.personal_delivery add column if not exists last_location_at timestamptz;

create table if not exists public.rider_locations (
  id uuid primary key references auth.users (id) on delete cascade,
  rider_id uuid,
  latitude double precision,
  longitude double precision,
  accuracy double precision,
  speed double precision,
  heading double precision,
  is_online boolean not null default false,
  stopped_at timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.rider_locations enable row level security;
grant select, insert, update on public.rider_locations to authenticated;

drop policy if exists "Riders manage own location" on public.rider_locations;
create policy "Riders manage own location"
  on public.rider_locations for all to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());


-- ---------------------------------------------------------------------------
-- 4. Live updates for customer-booked (personal) deliveries on the dashboard.
-- ---------------------------------------------------------------------------
do $$
begin
  alter publication supabase_realtime add table public.personal_delivery;
exception
  when duplicate_object then
    raise notice 'public.personal_delivery is already published';
end
$$;


-- ---------------------------------------------------------------------------
-- 5. Decline / hand back. Unassigns the job and sets it back to pending so
--    dispatch can give it to someone else, instead of cancelling the
--    customer's order. Only works on a job assigned to the calling rider.
--    'Pending' / 'pending' is the waiting status this function writes: change
--    it here if your admin site uses another word.
-- ---------------------------------------------------------------------------
create or replace function public.rider_release_delivery(p_delivery_id text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_nic text;
  v_id text := trim(p_delivery_id);
  v_rows int;
  v_source_type text;
  v_source_id text;
begin
  if v_uid is null then
    raise exception 'Sign in first.';
  end if;

  select r."NIC" into v_nic
  from public.rider r
  where r.user_id = v_uid
     or lower(trim(r.email)) = lower(auth.jwt() ->> 'email')
  limit 1;

  if upper(v_id) like 'PD-%' then
    update public.personal_delivery pd
    set status = 'Pending',
        assigned_rider_user_id = null,
        assigned_rider_nic = null
    where pd.pd_id::text = trim(substr(v_id, 4))
      and (pd.assigned_rider_user_id = v_uid
           or (v_nic is not null and pd.assigned_rider_nic = v_nic));
    get diagnostics v_rows = row_count;
  else
    update public.delivery d
    set delivery_status = 'pending',
        trip_id = null
    where d.del_id::text = v_id
      and v_nic is not null
      and d.trip_id in (select t.trip_id from public.trip t where t.rider_nic = v_nic)
    returning d.source_type, d.source_id::text into v_source_type, v_source_id;
    get diagnostics v_rows = row_count;

    if v_rows > 0 and lower(coalesce(v_source_type, '')) = 'atr' then
      update public.atr set status = 'Pending' where atr_id::text = v_source_id;
    end if;
  end if;

  if v_rows = 0 then
    raise exception 'This delivery is not assigned to you.';
  end if;
end;
$$;

revoke all on function public.rider_release_delivery(text) from public, anon;
grant execute on function public.rider_release_delivery(text) to authenticated;


-- ---------------------------------------------------------------------------
-- 6. Delete account. Removes the signed-in login and unlinks its rider row,
--    so the rider record itself (owned by the branch) stays.
-- ---------------------------------------------------------------------------
create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Sign in first.';
  end if;
  update public.rider set user_id = null where user_id = v_uid;
  delete from auth.users where id = v_uid;
end;
$$;

revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;


-- ---------------------------------------------------------------------------
-- 7. NIC takeover guard. A signed-in rider can no longer move a rider row that
--    already belongs to another login onto their own. The admin site is not
--    affected (it does not sign in as a rider, so auth.uid() is empty there).
-- ---------------------------------------------------------------------------
create or replace function public.guard_rider_owner()
returns trigger
language plpgsql
as $$
begin
  if auth.uid() is not null
     and old.user_id is not null
     and new.user_id is distinct from old.user_id then
    raise exception 'This rider record is already linked to another account.';
  end if;
  return new;
end;
$$;

drop trigger if exists rider_owner_guard on public.rider;
create trigger rider_owner_guard
  before update on public.rider
  for each row execute function public.guard_rider_owner();


-- ---------------------------------------------------------------------------
-- 8. Push notifications for personal deliveries. Needs docs/push-notifications.sql
--    to have been run, and the updated notify-rider Edge Function deployed:
--      supabase functions deploy notify-rider
-- ---------------------------------------------------------------------------
do $$
begin
  if to_regprocedure('public.notify_rider_event()') is null then
    raise notice 'notify_rider_event() not found: run docs/push-notifications.sql first, then re-run this file.';
    return;
  end if;

  execute 'drop trigger if exists personal_delivery_assigned_notify on public.personal_delivery';
  execute $t$
    create trigger personal_delivery_assigned_notify
      after insert on public.personal_delivery
      for each row
      when (new.assigned_rider_nic is not null or new.assigned_rider_user_id is not null)
      execute function public.notify_rider_event('personal_delivery_changed')
  $t$;

  execute 'drop trigger if exists personal_delivery_changed_notify on public.personal_delivery';
  execute $t$
    create trigger personal_delivery_changed_notify
      after update on public.personal_delivery
      for each row
      when (
        new.assigned_rider_nic is distinct from old.assigned_rider_nic
        or new.assigned_rider_user_id is distinct from old.assigned_rider_user_id
        or new.status is distinct from old.status
      )
      execute function public.notify_rider_event('personal_delivery_changed')
  $t$;
end
$$;


-- ---------------------------------------------------------------------------
-- 9. Check. Every row should say true.
-- ---------------------------------------------------------------------------
select 'rider.Profile_Photo_Url' as item,
       exists (select 1 from information_schema.columns
               where table_schema = 'public' and table_name = 'rider'
                 and column_name = 'Profile_Photo_Url') as ok
union all
select 'rider-assets bucket', exists (select 1 from storage.buckets where id = 'rider-assets')
union all
select 'delivery.recipient_name', exists (select 1 from information_schema.columns
       where table_schema = 'public' and table_name = 'delivery' and column_name = 'recipient_name')
union all
select 'rider_locations table', to_regclass('public.rider_locations') is not null
union all
select 'rider_release_delivery()', to_regprocedure('public.rider_release_delivery(text)') is not null
union all
select 'delete_my_account()', to_regprocedure('public.delete_my_account()') is not null
union all
select 'personal delivery push triggers', exists (select 1 from information_schema.triggers
       where trigger_name = 'personal_delivery_changed_notify');
