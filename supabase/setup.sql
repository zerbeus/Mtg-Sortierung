-- MTG Sortierer: Gruppen-Sammlungen. Einmal im Supabase SQL Editor ausführen.
create extension if not exists pgcrypto;

create table if not exists public.collections (
  id uuid primary key default gen_random_uuid(),
  name text not null default 'Meine Sammlung',
  invite_code text unique not null,
  owner uuid not null default auth.uid(),
  state jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create table if not exists public.members (
  collection_id uuid references public.collections on delete cascade,
  user_id uuid not null,
  joined_at timestamptz not null default now(),
  primary key (collection_id, user_id)
);
create table if not exists public.cards (
  collection_id uuid references public.collections on delete cascade,
  id text not null,
  data jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (collection_id, id)
);

create or replace function public.is_member(cid uuid) returns boolean
language sql stable security definer set search_path = public as
$$ select exists(select 1 from members where collection_id = cid and user_id = auth.uid()) $$;

alter table public.collections enable row level security;
alter table public.members enable row level security;
alter table public.cards enable row level security;

drop policy if exists c_sel on public.collections;
drop policy if exists c_upd on public.collections;
drop policy if exists m_sel on public.members;
drop policy if exists m_del on public.members;
drop policy if exists k_all on public.cards;
create policy c_sel on public.collections for select using (public.is_member(id));
create policy c_upd on public.collections for update using (public.is_member(id)) with check (public.is_member(id));
create policy m_sel on public.members for select using (public.is_member(collection_id));
create policy m_del on public.members for delete using (user_id = auth.uid());
create policy k_all on public.cards for all using (public.is_member(collection_id)) with check (public.is_member(collection_id));

create or replace function public.new_code() returns text language sql volatile as
$$ select upper(substr(translate(encode(gen_random_bytes(9),'base64'),'+/=0O1IL','XYZ'),1,3)) || '-' ||
          upper(substr(translate(encode(gen_random_bytes(9),'base64'),'+/=0O1IL','XYZ'),1,3)) || '-' ||
          upper(substr(translate(encode(gen_random_bytes(9),'base64'),'+/=0O1IL','XYZ'),1,3)) $$;

create or replace function public.create_collection(p_name text, p_state jsonb) returns public.collections
language plpgsql security definer set search_path = public as $$
declare c collections;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  insert into collections(name, invite_code, owner, state) values (coalesce(nullif(p_name,''),'Meine Sammlung'), new_code(), auth.uid(), coalesce(p_state,'{}'::jsonb)) returning * into c;
  insert into members(collection_id, user_id) values (c.id, auth.uid());
  return c;
end $$;

create or replace function public.join_collection(p_code text) returns uuid
language plpgsql security definer set search_path = public as $$
declare cid uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select id into cid from collections where invite_code = upper(trim(p_code));
  if cid is null then raise exception 'code not found'; end if;
  insert into members(collection_id, user_id) values (cid, auth.uid()) on conflict do nothing;
  return cid;
end $$;

create or replace function public.rotate_invite(cid uuid) returns text
language plpgsql security definer set search_path = public as $$
declare code text;
begin
  if not is_member(cid) then raise exception 'not a member'; end if;
  code := new_code();
  update collections set invite_code = code where id = cid;
  return code;
end $$;

grant usage on schema public to authenticated;
grant select, insert, update, delete on public.collections, public.members, public.cards to authenticated;

revoke all on function public.create_collection(text, jsonb), public.join_collection(text), public.rotate_invite(uuid) from public, anon;
grant execute on function public.create_collection(text, jsonb), public.join_collection(text), public.rotate_invite(uuid) to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.cards;
exception when others then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.collections;
exception when others then null; end $$;
