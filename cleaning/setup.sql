-- =====================================================================
-- Activate PBJ - Cleaning Supplies : Supabase setup
-- Run in Supabase > SQL Editor (same project as the Billing app).
-- NO STAFF LOGIN: anyone with the page link can view / update stock
-- and request restock. Nobody can delete from the page.
-- Safe to run again (it replaces the old rules, keeps your data).
-- =====================================================================

-- 1) Tables -----------------------------------------------------------
create table if not exists public.cleaning_items (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  category    text not null default 'General',
  unit        text not null default 'pcs',
  qty         numeric not null default 0,
  min_qty     numeric not null default 1,
  location    text,
  notes       text,
  updated_at  timestamptz not null default now(),
  updated_by  text
);

create table if not exists public.cleaning_requests (
  id            uuid primary key default gen_random_uuid(),
  item_id       uuid references public.cleaning_items(id) on delete cascade,
  item_name     text not null,
  qty_needed    numeric,
  status        text not null default 'Requested'
                check (status in ('Requested','Ordered','Received','Cancelled')),
  note          text,
  requested_by  text,
  requested_at  timestamptz not null default now(),
  updated_by    text,
  updated_at    timestamptz not null default now()
);

create table if not exists public.cleaning_log (
  id         bigint generated always as identity primary key,
  item_id    uuid,
  item_name  text,
  action     text not null,
  change     numeric,
  qty_after  numeric,
  note       text,
  by_email   text,
  at         timestamptz not null default now()
);

-- Managers allowed to delete items when logged in (optional, for later).
create table if not exists public.cleaning_admins (
  email text primary key
);

-- 2) Admin check ------------------------------------------------------
create or replace function public.is_cleaning_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.cleaning_admins
    where lower(email) = lower(coalesce(auth.jwt() ->> 'email',''))
  );
$$;

-- 3) Security (no login: public can read/add/update, NOT delete) ---------
alter table public.cleaning_items    enable row level security;
alter table public.cleaning_requests enable row level security;
alter table public.cleaning_log      enable row level security;
alter table public.cleaning_admins   enable row level security;

drop policy if exists "items read"   on public.cleaning_items;
drop policy if exists "items add"    on public.cleaning_items;
drop policy if exists "items edit"   on public.cleaning_items;
drop policy if exists "items delete" on public.cleaning_items;
create policy "items read"   on public.cleaning_items for select to anon, authenticated using (true);
create policy "items add"    on public.cleaning_items for insert to anon, authenticated with check (true);
create policy "items edit"   on public.cleaning_items for update to anon, authenticated using (true) with check (true);
create policy "items delete" on public.cleaning_items for delete to authenticated using (public.is_cleaning_admin());

drop policy if exists "req read" on public.cleaning_requests;
drop policy if exists "req add"  on public.cleaning_requests;
drop policy if exists "req edit" on public.cleaning_requests;
create policy "req read" on public.cleaning_requests for select to anon, authenticated using (true);
create policy "req add"  on public.cleaning_requests for insert to anon, authenticated with check (true);
create policy "req edit" on public.cleaning_requests for update to anon, authenticated using (true) with check (true);

drop policy if exists "log read" on public.cleaning_log;
drop policy if exists "log add"  on public.cleaning_log;
create policy "log read" on public.cleaning_log for select to anon, authenticated using (true);
create policy "log add"  on public.cleaning_log for insert to anon, authenticated with check (true);

drop policy if exists "admins read" on public.cleaning_admins;
create policy "admins read" on public.cleaning_admins for select to authenticated using (true);

-- 4) Managers who can delete items (edit emails) -----------------------
insert into public.cleaning_admins (email) values
  ('waiseng@playwithactivate.com')
  -- ,('vishu@playwithactivate.com')   -- add Vishu's real login email
on conflict do nothing;

-- 5) Starter list (edit qty / min level in the app afterwards) ----------
insert into public.cleaning_items (name, category, unit, qty, min_qty, location)
select * from (values
  ('Floor cleaner',              'Chemicals', 'bottle', 0, 2, 'Store room'),
  ('Disinfectant spray',         'Chemicals', 'bottle', 0, 3, 'Store room'),
  ('Glass cleaner',              'Chemicals', 'bottle', 0, 2, 'Store room'),
  ('Hand sanitizer refill',      'Chemicals', 'bottle', 0, 2, 'Store room'),
  ('Hand soap refill',           'Toilet',    'bottle', 0, 2, 'Store room'),
  ('Toilet roll',                'Toilet',    'roll',   0, 12,'Store room'),
  ('Hand towel / tissue',        'Toilet',    'pack',   0, 6, 'Store room'),
  ('Garbage bag (large)',        'Bags',      'roll',   0, 3, 'Store room'),
  ('Garbage bag (small)',        'Bags',      'roll',   0, 3, 'Store room'),
  ('Microfiber cloth',           'Tools',     'pcs',    0, 10,'Store room'),
  ('Mop head',                   'Tools',     'pcs',    0, 2, 'Store room'),
  ('Sponge / scrubber',          'Tools',     'pcs',    0, 5, 'Store room'),
  ('Rubber gloves',              'Safety',    'pair',   0, 4, 'Store room'),
  ('Disposable gloves',          'Safety',    'box',    0, 1, 'Store room'),
  ('Equipment wipes',            'Chemicals', 'pack',   0, 4, 'Store room')
) as v(name, category, unit, qty, min_qty, location)
where not exists (select 1 from public.cleaning_items);
