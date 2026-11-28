-- Ma Maison — schéma de la base Supabase (reconstitué depuis le projet en ligne)
-- À exécuter dans un projet Supabase vide (SQL Editor) pour tout recréer.

create schema if not exists private;

-- ───────── Tables ─────────
create table public.households (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 60),
  invite_code text not null unique,
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table public.members (
  household_id uuid not null references public.households(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  display_name text not null default '' check (char_length(display_name) <= 40),
  role text not null default 'member' check (role in ('owner','member')),
  joined_at timestamptz not null default now(),
  primary key (household_id, user_id)
);

create table public.entries (
  household_id uuid not null references public.households(id) on delete cascade,
  col text not null check (col in ('lists','items','menu','recipes','papers','expenses','subs','stock','maint','meta','todos')),
  id text not null check (char_length(id) between 1 and 80),
  data jsonb not null default '{}'::jsonb,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  updated_by uuid default auth.uid() references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (household_id, col, id)
);

-- Code de l'app servi par le lanceur Netlify (morceaux concaténés par part croissant)
create table public.app_code (
  part integer primary key,
  body text not null,
  updated_at timestamptz not null default now()
);

-- ───────── Fonctions ─────────
create or replace function private.is_member(h uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.members m where m.household_id = h and m.user_id = auth.uid());
$$;

create or replace function private.is_owner(h uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.members m where m.household_id = h and m.user_id = auth.uid() and m.role = 'owner');
$$;

-- Premier dossier d'un chemin Storage = id du foyer
create or replace function private.path_house(p text) returns uuid
language sql immutable as $$
  select case when split_part(p,'/',1) ~ '^[0-9a-f-]{36}$' then split_part(p,'/',1)::uuid end
$$;

grant usage on schema private to authenticated;
grant execute on function private.is_member(uuid), private.is_owner(uuid), private.path_house(text) to authenticated;

create or replace function public.new_code() returns text
language plpgsql set search_path = '' as $$
declare c text;
begin
  loop
    c := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
    exit when not exists (select 1 from public.households where invite_code = c);
  end loop;
  return c;
end $$;

create or replace function public.create_household(p_name text, p_display text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'non_connecte'; end if;
  insert into public.households (name, invite_code, created_by)
    values (left(trim(p_name), 60), public.new_code(), auth.uid())
    returning id into h;
  insert into public.members (household_id, user_id, display_name, role)
    values (h, auth.uid(), left(coalesce(nullif(trim(p_display), ''), 'Moi'), 40), 'owner');
  return h;
end $$;

create or replace function public.join_household(p_code text, p_display text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'non_connecte'; end if;
  select id into h from public.households where invite_code = upper(trim(p_code));
  if h is null then raise exception 'code_invalide'; end if;
  insert into public.members (household_id, user_id, display_name)
    values (h, auth.uid(), left(coalesce(nullif(trim(p_display), ''), 'Membre'), 40))
    on conflict do nothing;
  return h;
end $$;

create or replace function public.regenerate_code(h uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare c text;
begin
  if not private.is_owner(h) then raise exception 'interdit'; end if;
  update public.households set invite_code = public.new_code() where id = h returning invite_code into c;
  return c;
end $$;

create or replace function public.touch_entry() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  if tg_op = 'UPDATE' then new.created_by := old.created_by; end if;
  return new;
end $$;

create trigger entries_touch before insert or update on public.entries
  for each row execute function public.touch_entry();

-- ───────── Sécurité (RLS) ─────────
alter table public.households enable row level security;
alter table public.members    enable row level security;
alter table public.entries    enable row level security;
alter table public.app_code   enable row level security;

create policy "voir mon foyer"     on public.households for select to authenticated using (private.is_member(id));
create policy "renommer mon foyer" on public.households for update to authenticated using (private.is_owner(id)) with check (private.is_owner(id));

create policy "voir les membres"   on public.members for select to authenticated using (private.is_member(household_id));
create policy "quitter ou retirer" on public.members for delete to authenticated
  using ((user_id = auth.uid() and role <> 'owner') or (private.is_owner(household_id) and user_id <> auth.uid()));
create policy "changer mon nom"    on public.members for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy "donnees du foyer"   on public.entries for all to authenticated using (private.is_member(household_id)) with check (private.is_member(household_id));

create policy "lecture du code de l'app" on public.app_code for select to anon, authenticated using (true);

-- Temps réel
alter publication supabase_realtime add table public.entries, public.members;

-- ───────── Stockage des photos de papiers ─────────
-- Fichiers rangés sous  papers/<id du foyer>/<id>.jpg
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('papers', 'papers', false, 8388608, array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;

create policy "papiers lecture"     on storage.objects for select to authenticated using (bucket_id = 'papers' and private.is_member(private.path_house(name)));
create policy "papiers ajout"       on storage.objects for insert to authenticated with check (bucket_id = 'papers' and private.is_member(private.path_house(name)));
create policy "papiers suppression" on storage.objects for delete to authenticated using (bucket_id = 'papers' and private.is_member(private.path_house(name)));

-- ───────── Durcissement de sécurité (appliqué le 28/11/2026) ─────────
create or replace function private.path_house(p text) returns uuid
language sql immutable set search_path = '' as $$
  select case when split_part(p,'/',1) ~ '^[0-9a-f-]{36}$' then split_part(p,'/',1)::uuid end
$$;

-- Droits minimaux (RLS reste active en plus)
revoke all on public.households, public.members, public.entries from anon;
revoke truncate, references, trigger on public.households, public.members, public.entries, public.app_code from anon, authenticated;
revoke insert, update, delete on public.app_code from anon, authenticated;
revoke insert, delete on public.households from authenticated;
revoke insert on public.members from authenticated;
-- seules colonnes modifiables : households.name et members.display_name
revoke update on public.households, public.members from authenticated;
grant update (name) on public.households to authenticated;
grant update (display_name) on public.members to authenticated;

revoke execute on function public.new_code(), public.touch_entry() from public, anon, authenticated;
revoke execute on function private.path_house(text), private.is_member(uuid), private.is_owner(uuid) from public, anon;
revoke execute on function public.create_household(text,text), public.join_household(text,text), public.regenerate_code(uuid) from public, anon;
grant execute on function private.path_house(text), private.is_member(uuid), private.is_owner(uuid) to authenticated;
grant execute on function public.create_household(text,text), public.join_household(text,text), public.regenerate_code(uuid) to authenticated;

-- L'auteur d'une donnée est toujours l'utilisateur connecté
create or replace function public.touch_entry() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  if tg_op = 'INSERT' then new.created_by := auth.uid(); else new.created_by := old.created_by; end if;
  return new;
end $$;

-- 256 Ko maximum par donnée
alter table public.entries add constraint entries_data_size check (pg_column_size(data) <= 262144);

-- Anti force brute sur les codes d'invitation (8 essais ratés / heure) et 5 foyers max par personne
create table if not exists private.join_fails (user_id uuid not null, at timestamptz not null default now());
create index if not exists join_fails_user_at on private.join_fails (user_id, at);
revoke all on private.join_fails from public, anon, authenticated;

create or replace function public.join_household(p_code text, p_display text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'non_connecte'; end if;
  if (select count(*) from private.join_fails f where f.user_id = auth.uid() and f.at > now() - interval '1 hour') >= 8 then
    raise exception 'trop_essais';
  end if;
  select id into h from public.households where invite_code = upper(trim(p_code));
  if h is null then
    insert into private.join_fails (user_id) values (auth.uid());
    delete from private.join_fails f where f.at < now() - interval '1 day';
    return null;
  end if;
  insert into public.members (household_id, user_id, display_name)
    values (h, auth.uid(), left(coalesce(nullif(trim(p_display), ''), 'Membre'), 40))
    on conflict do nothing;
  return h;
end $$;

create or replace function public.create_household(p_name text, p_display text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'non_connecte'; end if;
  if (select count(*) from public.households x where x.created_by = auth.uid()) >= 5 then raise exception 'trop_de_foyers'; end if;
  insert into public.households (name, invite_code, created_by)
    values (left(trim(p_name), 60), public.new_code(), auth.uid())
    returning id into h;
  insert into public.members (household_id, user_id, display_name, role)
    values (h, auth.uid(), left(coalesce(nullif(trim(p_display), ''), 'Moi'), 40), 'owner');
  return h;
end $$;

drop policy if exists "changer mon nom" on public.members;
create policy "changer mon nom" on public.members for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
drop policy if exists "quitter ou retirer" on public.members;
create policy "quitter ou retirer" on public.members for delete to authenticated
  using ((user_id = (select auth.uid()) and role <> 'owner') or (private.is_owner(household_id) and user_id <> (select auth.uid())));

create index if not exists entries_created_by_idx on public.entries (created_by);
create index if not exists entries_updated_by_idx on public.entries (updated_by);
create index if not exists households_created_by_idx on public.households (created_by);

-- ───────── Code d'accès pour créer un foyer (administrateur de l'app) ─────────
create table if not exists private.admins (user_id uuid primary key references auth.users(id) on delete cascade);
create table if not exists private.app_settings (key text primary key, value text not null);
revoke all on private.admins, private.app_settings from public, anon, authenticated;
-- insert into private.admins (user_id) values ('<id du compte administrateur>');
create or replace function private.new_access_code() returns text language sql volatile set search_path = '' as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random()*32)::int, 1), '') from generate_series(1, 8)
$$;
insert into private.app_settings (key, value) values ('access_code', private.new_access_code()) on conflict (key) do nothing;
create or replace function private.is_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.admins a where a.user_id = auth.uid())
$$;
create or replace function public.get_access_code() returns text language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then return null; end if;
  return (select value from private.app_settings where key = 'access_code');
end $$;
create or replace function public.regenerate_access_code() returns text language plpgsql security definer set search_path = '' as $$
declare c text;
begin
  if not private.is_admin() then raise exception 'interdit'; end if;
  c := private.new_access_code();
  update private.app_settings set value = c where key = 'access_code';
  return c;
end $$;
drop function if exists public.create_household(text, text);
create or replace function public.create_household(p_name text, p_display text, p_access text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare h uuid;
begin
  if auth.uid() is null then raise exception 'non_connecte'; end if;
  if (select count(*) from private.join_fails f where f.user_id = auth.uid() and f.at > now() - interval '1 hour') >= 8 then raise exception 'trop_essais'; end if;
  if not private.is_admin() and upper(trim(coalesce(p_access, ''))) is distinct from (select value from private.app_settings where key = 'access_code') then
    insert into private.join_fails (user_id) values (auth.uid());
    return null;
  end if;
  if (select count(*) from public.households x where x.created_by = auth.uid()) >= 5 then raise exception 'trop_de_foyers'; end if;
  insert into public.households (name, invite_code, created_by) values (left(trim(p_name), 60), public.new_code(), auth.uid()) returning id into h;
  insert into public.members (household_id, user_id, display_name, role) values (h, auth.uid(), left(coalesce(nullif(trim(p_display), ''), 'Moi'), 40), 'owner');
  return h;
end $$;
revoke execute on function private.new_access_code(), private.is_admin() from public, anon, authenticated;
revoke execute on function public.create_household(text,text,text), public.get_access_code(), public.regenerate_access_code() from public, anon;
grant execute on function public.create_household(text,text,text), public.get_access_code(), public.regenerate_access_code() to authenticated;
