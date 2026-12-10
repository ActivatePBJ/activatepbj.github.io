-- =====================================================================
-- Activate PBJ - Cleaning Supplies : Supabase setup
-- Run in Supabase > SQL Editor (same project as the Billing app).
-- Full page needs staff LOGIN (same as Billing). QR scan needs no login
-- but can only take stock / undo / request restock.
-- Safe to run again (it replaces the old rules, keeps your data).
-- =====================================================================

-- 1) Tables -----------------------------------------------------------
create table if not exists public.cleaning_items (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  icon        text not null default '🧴',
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

-- Add icon column if the table was created by an older version
alter table public.cleaning_items add column if not exists icon text not null default '🧴';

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

-- 3) Security --------------------------------------------------------
--  * Full cleaning page  = staff LOGIN (same accounts as Billing): full access
--  * QR scan (no login)  = can only VIEW items and use the 3 functions below
--    (take / undo take / request restock). Cannot add, edit or remove items.
alter table public.cleaning_log add column if not exists undone boolean not null default false;

-- Turn ON the security rules (without this, the rules below do nothing)
alter table public.cleaning_items    enable row level security;
alter table public.cleaning_requests enable row level security;
alter table public.cleaning_log      enable row level security;
alter table public.cleaning_admins   enable row level security;

drop policy if exists "items read"   on public.cleaning_items;
drop policy if exists "items add"    on public.cleaning_items;
drop policy if exists "items edit"   on public.cleaning_items;
drop policy if exists "items delete" on public.cleaning_items;
create policy "items read"   on public.cleaning_items for select to anon, authenticated using (true);
create policy "items add"    on public.cleaning_items for insert to authenticated with check (true);
create policy "items edit"   on public.cleaning_items for update to authenticated using (true) with check (true);
create policy "items delete" on public.cleaning_items for delete to authenticated using (true);

drop policy if exists "req read" on public.cleaning_requests;
drop policy if exists "req add"  on public.cleaning_requests;
drop policy if exists "req edit" on public.cleaning_requests;
create policy "req read" on public.cleaning_requests for select to anon, authenticated using (true);
create policy "req add"  on public.cleaning_requests for insert to authenticated with check (true);
create policy "req edit" on public.cleaning_requests for update to authenticated using (true) with check (true);

drop policy if exists "log read" on public.cleaning_log;
drop policy if exists "log add"  on public.cleaning_log;
create policy "log read" on public.cleaning_log for select to authenticated using (true);
create policy "log add"  on public.cleaning_log for insert to authenticated with check (true);

drop policy if exists "admins read" on public.cleaning_admins;
create policy "admins read" on public.cleaning_admins for select to authenticated using (true);

-- QR: take stock (deduct only, 1-50 at a time, never below 0)
create or replace function public.cleaning_take(p_item uuid, p_qty numeric, p_name text)
returns json language plpgsql security definer set search_path = public as $$
declare it record; newq numeric; lid bigint; nm text := left(trim(coalesce(p_name,'')), 40);
begin
  if p_qty is null or p_qty < 1 or p_qty > 50 or p_qty <> trunc(p_qty) then raise exception 'Invalid amount'; end if;
  if nm = '' then raise exception 'Name required'; end if;
  select * into it from cleaning_items where id = p_item for update;
  if not found then raise exception 'Item not found'; end if;
  if it.qty < p_qty then raise exception 'Not enough stock (only % left)', it.qty; end if;
  newq := it.qty - p_qty;
  update cleaning_items set qty = newq, updated_at = now(), updated_by = nm where id = p_item;
  insert into cleaning_log (item_id, item_name, action, change, qty_after, by_email)
  values (p_item, it.name, 'Taken (QR scan)', -p_qty, newq, nm) returning id into lid;
  return json_build_object('log_id', lid, 'qty', newq);
end $$;

-- QR: undo a take (only within 2 minutes, only once)
create or replace function public.cleaning_undo_take(p_log bigint)
returns json language plpgsql security definer set search_path = public as $$
declare l record; newq numeric;
begin
  select * into l from cleaning_log where id = p_log for update;
  if not found or l.action <> 'Taken (QR scan)' or l.undone or l.at < now() - interval '2 minutes'
    then raise exception 'Already undone or more than 2 minutes passed'; end if;
  update cleaning_items set qty = qty - l.change, updated_at = now() where id = l.item_id returning qty into newq;
  update cleaning_log set undone = true where id = p_log;
  insert into cleaning_log (item_id, item_name, action, change, qty_after, by_email)
  values (l.item_id, l.item_name, 'Undo QR take', -l.change, newq, l.by_email);
  return json_build_object('qty', newq);
end $$;

-- QR: request restock (skipped if one is already open)
create or replace function public.cleaning_request_restock(p_item uuid, p_qty numeric, p_note text, p_name text)
returns void language plpgsql security definer set search_path = public as $$
declare it record; nm text := left(trim(coalesce(p_name,'')), 40);
begin
  if nm = '' then raise exception 'Name required'; end if;
  select * into it from cleaning_items where id = p_item;
  if not found then raise exception 'Item not found'; end if;
  if exists (select 1 from cleaning_requests where item_id = p_item and status in ('Requested','Ordered')) then return; end if;
  insert into cleaning_requests (item_id, item_name, qty_needed, note, requested_by, updated_by)
  values (p_item, it.name, least(greatest(coalesce(p_qty,1),1),500), left(p_note,200), nm, nm);
  insert into cleaning_log (item_id, item_name, action, note, by_email)
  values (p_item, it.name, 'Restock requested', coalesce(p_qty,1)::text || ' ' || it.unit, nm);
end $$;

grant execute on function public.cleaning_take(uuid, numeric, text) to anon, authenticated;
grant execute on function public.cleaning_undo_take(bigint) to anon, authenticated;
grant execute on function public.cleaning_request_restock(uuid, numeric, text, text) to anon, authenticated;

-- 4) Managers who can delete items (edit emails) -----------------------
insert into public.cleaning_admins (email) values
  ('waiseng@playwithactivate.com')
  -- ,('vishu@playwithactivate.com')   -- add Vishu's real login email
on conflict do nothing;

-- 5) Remove the old example items from the first version (only if still unused, qty 0)
delete from public.cleaning_items
where qty = 0 and updated_by is null and name in (
  'Floor cleaner','Disinfectant spray','Glass cleaner','Hand sanitizer refill','Hand soap refill',
  'Toilet roll','Hand towel / tissue','Garbage bag (large)','Garbage bag (small)','Microfiber cloth',
  'Mop head','Sponge / scrubber','Rubber gloves','Disposable gloves','Equipment wipes');

-- 6) Activate's cleaning items (from the old cleaning page). Skips any that already exist.
insert into public.cleaning_items (icon, name, category, unit, qty, min_qty, location, notes)
select v.* from (values
  ('🧹','Blue Cloth',                         'Cloths',         'pcs',    10, 4, 'Store room', 'Cleaning cloth'),
  ('🪣','Black Cloth',                        'Cloths',         'pcs',    10, 4, 'Store room', 'Cleaning cloth'),
  ('🧻','Wet Tissues',                        'Wipes & Tissue', 'pack',   14, 4, 'Store room', 'Disposable wipes'),
  ('🪟','Glass Cleaner 3M',                   'Cleaners',       'bottle',  2, 4, 'Store room', 'Surface spray'),
  ('🌿','Multipurpose Cleaner (Serai Wangi)', 'Cleaners',       'bottle',  2, 1, 'Store room', 'General cleaner'),
  ('🪣','Zip Floor Cleaner',                  'Cleaners',       'bottle',  1, 1, 'Store room', 'Floor cleaner'),
  ('🧴','Ball Disinfectant',                  'Disinfectant',   'bottle',  7, 2, 'Store room', 'Disinfectant'),
  ('💻','Electronic Wipe',                    'Wipes & Tissue', 'pack',    0, 2, 'Store room', 'Electronics cleaning'),
  ('🗑️','Trash Bag (M)',                      'Bags',           'roll',   10, 1, 'Store room', 'Medium size'),
  ('🗑️','Trash Bag (XL)',                     'Bags',           'roll',    4, 1, 'Store room', 'Extra large size'),
  ('💨','Febreeze',                           'Air Freshener',  'can',     1, 1, 'Store room', 'Air freshener'),
  ('🌸','Glade',                              'Air Freshener',  'can',     1, 1, 'Store room', 'Air freshener'),
  ('🧻','Kitchen Towel',                      'Wipes & Tissue', 'roll',   10, 1, 'Store room', 'Paper towel'),
  ('🫧','Hand Sanitizer Fluid',               'Hygiene',        'bottle',  2, 2, 'Store room', 'Hand hygiene')
) as v(icon, name, category, unit, qty, min_qty, location, notes)
where not exists (select 1 from public.cleaning_items c where lower(c.name) = lower(v.name));
