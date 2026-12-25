-- Activate PBJ: Review & Follow Tracker. Run in Supabase project Inv/Quo. Safe to run again.
create table if not exists public.review_follow (
  id uuid primary key default gen_random_uuid(),
  phone text not null unique check (phone ~ '^[0-9]{9,15}$'),
  name text not null check (char_length(name) between 1 and 60),
  ig text not null default '' check (char_length(ig) <= 30),
  review_opened timestamptz,
  review_done timestamptz,
  review_by text,
  follow_opened timestamptz,
  follow_done timestamptz,
  follow_by text,
  created_at timestamptz not null default now()
);
alter table public.review_follow enable row level security;
revoke all on public.review_follow from anon, authenticated;
grant select, insert, update, delete on public.review_follow to authenticated;
drop policy if exists "staff full access" on public.review_follow;
create policy "staff full access" on public.review_follow for all to authenticated
  using (coalesce((auth.jwt()->>'is_anonymous')::boolean, false) = false)
  with check (coalesce((auth.jwt()->>'is_anonymous')::boolean, false) = false);

-- Records which staff login ticked "done"
create or replace function public.review_follow_stamp() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.review_done is null then new.review_by := null;
  elsif tg_op = 'INSERT' or old.review_done is null then
    new.review_done := now(); new.review_by := auth.jwt()->>'email';
  else new.review_done := old.review_done; new.review_by := old.review_by; end if;
  if new.follow_done is null then new.follow_by := null;
  elsif tg_op = 'INSERT' or old.follow_done is null then
    new.follow_done := now(); new.follow_by := auth.jwt()->>'email';
  else new.follow_done := old.follow_done; new.follow_by := old.follow_by; end if;
  return new;
end $$;
drop trigger if exists review_follow_stamp on public.review_follow;
create trigger review_follow_stamp before insert or update on public.review_follow
  for each row execute function public.review_follow_stamp();

-- Customers have no login. They can only call this. It returns nothing.
create or replace function public.review_follow_scan(p_kind text, p_name text, p_phone text, p_ig text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_phone text := regexp_replace(coalesce(p_phone,''), '[^0-9]', '', 'g');
  v_name text := left(btrim(coalesce(p_name,'')), 60);
  v_ig text := left(regexp_replace(lower(coalesce(p_ig,'')), '[^a-z0-9._]', '', 'g'), 30);
begin
  if p_kind is null or p_kind not in ('review','follow') then raise exception 'bad kind'; end if;
  if left(v_phone,1) = '0' then v_phone := '6' || v_phone; end if;
  if v_phone !~ '^[0-9]{9,15}$' or v_name = '' then raise exception 'bad details'; end if;
  insert into public.review_follow as r (phone, name, ig, review_opened, follow_opened)
  values (v_phone, v_name, v_ig,
          case when p_kind='review' then now() end, case when p_kind='follow' then now() end)
  on conflict (phone) do update set
    ig = case when r.ig = '' then excluded.ig else r.ig end,
    review_opened = coalesce(r.review_opened, excluded.review_opened),
    follow_opened = coalesce(r.follow_opened, excluded.follow_opened);
end $$;
revoke all on function public.review_follow_scan(text,text,text,text) from public;
grant execute on function public.review_follow_scan(text,text,text,text) to anon, authenticated;
