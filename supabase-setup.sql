-- =====================================================================
-- URBAN HAZE TEAM ROSTER: database setup
-- Paste this whole file into Supabase > SQL Editor > New query > Run.
-- Safe to run more than once.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------- PEOPLE (who can be on the roster) ----------
create table if not exists people (
  id      text primary key,
  name    text not null,
  role    text not null default 'staff',      -- 'admin' (John) or 'staff'
  status  text not null default 'active',     -- 'active' or 'left'
  color   int  not null default 0,
  sort    int  not null default 100
);

-- ---------- ROSTER DAYS ----------
-- u = Urban Haze, c = Cannabi.ZA. ou/oc = as John originally set it (so changes show).
create table if not exists days (
  day        text primary key,                -- YYYY-MM-DD
  u          jsonb not null default '[]',
  c          jsonb not null default '[]',
  ou         jsonb not null default '[]',
  oc         jsonb not null default '[]',
  xu         boolean not null default false,  -- Urban Haze closed
  xc         boolean not null default false,  -- Cannabi.ZA closed
  updated_at timestamptz not null default now()
);

-- ---------- MONTHS (published = staff can see it) ----------
create table if not exists months (
  ym        text primary key,                 -- YYYY-MM
  published boolean not null default false
);

-- ---------- SHIFT CHANGE REQUESTS ----------
create table if not exists requests (
  id          uuid primary key default gen_random_uuid(),
  type        text not null,                  -- 'swap' | 'cancel' | 'move'
  day         text not null,
  v           text not null,                  -- venue of the shift: 'u' or 'c'
  from_id     text not null,                  -- whose shift it is
  to_id       text,                           -- who takes it (swap) or venue moved to (move)
  by_id       text not null,                  -- who asked
  reason      text not null default '',
  status      text not null default 'pending',-- pending | approved | declined | withdrawn | void
  reply       text not null default '',       -- answer from the person / John
  decided_by  text,
  decided_at  timestamptz,
  created_at  timestamptz not null default now()
);

-- ---------- ACTIVITY LOG + NOTIFICATIONS ----------
create table if not exists log (
  id    bigint generated always as identity primary key,
  at    timestamptz not null default now(),
  by_id text,
  text  text not null
);
create table if not exists notes (
  id    bigint generated always as identity primary key,
  to_id text not null,
  text  text not null,
  at    timestamptz not null default now(),
  read  boolean not null default false
);

-- ---------- LOGINS (passwords hashed, never readable from the app) ----------
create table if not exists accounts (
  person_id  text primary key references people(id) on delete cascade,
  email      text not null unique,
  pw         text not null,
  reset      boolean not null default false,
  created_at timestamptz not null default now()
);
create table if not exists sessions (
  token      text primary key,
  person_id  text not null references people(id) on delete cascade,
  created_at timestamptz not null default now()
);

-- ---------- ACCESS ----------
-- Roster tables: open to the app (low security, as agreed: the link is private).
do $$
declare t text;
begin
  foreach t in array array['people','days','months','requests','log','notes'] loop
    execute format('alter table %I enable row level security', t);
    execute format('drop policy if exists app_all on %I', t);
    execute format('create policy app_all on %I for all using (true) with check (true)', t);
  end loop;
end $$;
-- Logins: locked. Only the functions below can touch them.
alter table accounts enable row level security;
alter table sessions enable row level security;
revoke all on accounts from public;
revoke all on sessions from public;
do $$ begin
  execute 'revoke all on accounts, sessions from anon, authenticated';
exception when undefined_object then null; end $$;

-- Live updates
do $$ begin
  alter publication supabase_realtime add table days, requests, months, people, notes;
exception when others then null; end $$;

-- ---------- LOGIN FUNCTIONS ----------
create or replace function _new_session(p_person text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare t text := encode(gen_random_bytes(24), 'hex');
begin
  insert into sessions(token, person_id) values (t, p_person);
  return json_build_object('token', t, 'person_id', p_person);
end $$;

create or replace function _admin_of(p_token text) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare pid text;
begin
  select s.person_id into pid from sessions s join people p on p.id = s.person_id
   where s.token = p_token and p.role = 'admin' and p.status = 'active';
  if pid is null then raise exception 'Only John can do that.'; end if;
  return pid;
end $$;

-- Which people already have an account (no emails), for the sign-up list.
create or replace function claimed_people() returns json
language sql security definer set search_path = public, extensions as $$
  select coalesce(json_agg(person_id), '[]'::json) from accounts;
$$;

create or replace function claim_account(p_person text, p_email text, p_pw text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare r people; e text := lower(trim(p_email));
begin
  select * into r from people where id = p_person;
  if r.id is null or r.status <> 'active' then raise exception 'That name isn’t on the team list.'; end if;
  if exists (select 1 from accounts where person_id = p_person) then
    raise exception '% already has an account. Sign in instead, or ask John to reset it.', r.name; end if;
  if r.role <> 'admin' and not exists (select 1 from accounts a join people p on p.id = a.person_id where p.role = 'admin') then
    raise exception 'John needs to sign up first.'; end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email doesn’t look right.'; end if;
  if exists (select 1 from accounts where email = e) then raise exception 'That email is already used by someone else.'; end if;
  if length(coalesce(p_pw, '')) < 6 then raise exception 'Password needs at least 6 characters.'; end if;
  insert into accounts(person_id, email, pw) values (p_person, e, crypt(p_pw, gen_salt('bf')));
  insert into log(by_id, text) values (p_person, r.name || ' signed up');
  return _new_session(p_person);
end $$;

create or replace function sign_in(p_email text, p_pw text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a accounts; r people;
begin
  select * into a from accounts where email = lower(trim(p_email));
  if a.person_id is null then raise exception 'No account with that email. New here? Tap Sign up.'; end if;
  select * into r from people where id = a.person_id;
  if r.status <> 'active' then raise exception 'This account no longer has access.'; end if;
  if a.reset then return json_build_object('reset', true, 'name', r.name); end if;
  if a.pw <> crypt(coalesce(p_pw, ''), a.pw) then raise exception 'Wrong password. Forgot it? Ask John to reset it.'; end if;
  return _new_session(a.person_id);
end $$;

-- After John resets someone, they choose a new password here (no old password needed).
create or replace function set_new_password(p_email text, p_pw text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare a accounts;
begin
  select * into a from accounts where email = lower(trim(p_email));
  if a.person_id is null or not a.reset then raise exception 'There’s no password reset waiting for that email.'; end if;
  if length(coalesce(p_pw, '')) < 6 then raise exception 'Password needs at least 6 characters.'; end if;
  update accounts set pw = crypt(p_pw, gen_salt('bf')), reset = false where person_id = a.person_id;
  insert into log(by_id, text) values (a.person_id, (select name from people where id = a.person_id) || ' set a new password');
  return _new_session(a.person_id);
end $$;

create or replace function check_session(p_token text) returns json
language sql security definer set search_path = public, extensions as $$
  select json_build_object('person_id', s.person_id)
    from sessions s join people p on p.id = s.person_id
   where s.token = p_token and p.status = 'active';
$$;

create or replace function sign_out(p_token text) returns void
language sql security definer set search_path = public, extensions as $$
  delete from sessions where token = p_token;
$$;

create or replace function change_password(p_token text, p_old text, p_new text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare pid text; a accounts;
begin
  select person_id into pid from sessions where token = p_token;
  if pid is null then raise exception 'Please sign in again.'; end if;
  select * into a from accounts where person_id = pid;
  if a.pw <> crypt(coalesce(p_old, ''), a.pw) then raise exception 'Your current password is wrong.'; end if;
  if length(coalesce(p_new, '')) < 6 then raise exception 'Password needs at least 6 characters.'; end if;
  update accounts set pw = crypt(p_new, gen_salt('bf')) where person_id = pid;
  delete from sessions where person_id = pid and token <> p_token;
end $$;

-- ---------- JOHN ONLY ----------
create or replace function list_accounts(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform _admin_of(p_token);
  return (select coalesce(json_agg(json_build_object('person_id', person_id, 'email', email, 'reset', reset, 'created_at', created_at)), '[]'::json) from accounts);
end $$;

create or replace function admin_reset(p_token text, p_person text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me text := _admin_of(p_token);
begin
  if p_person = me then raise exception 'Use Change password for your own account.'; end if;
  update accounts set reset = true where person_id = p_person;
  if not found then raise exception 'They haven’t signed up yet.'; end if;
  delete from sessions where person_id = p_person;
  insert into log(by_id, text) values (me, 'Reset the password for ' || (select name from people where id = p_person));
end $$;

create or replace function admin_unlink(p_token text, p_person text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me text := _admin_of(p_token);
begin
  if p_person = me then raise exception 'You can’t remove your own login.'; end if;
  delete from accounts where person_id = p_person;
  delete from sessions where person_id = p_person;
  insert into log(by_id, text) values (me, 'Removed the login for ' || (select name from people where id = p_person) || ' so they can sign up again');
end $$;

revoke execute on function _new_session(text), _admin_of(text) from public;
do $$ begin
  execute 'revoke execute on function _new_session(text), _admin_of(text) from anon, authenticated';
exception when undefined_object then null; end $$;

-- ---------- STARTING DATA ----------
insert into people(id, name, role, status, color, sort) values
  ('admin', 'John',    'admin', 'active', 0, 0),
  ('H',     'Hardus',  'staff', 'active', 0, 1),
  ('L',     'Levi',    'staff', 'active', 1, 2),
  ('P',     'Pieter',  'staff', 'active', 2, 3),
  ('M',     'Michael', 'staff', 'active', 3, 4),
  ('J',     'Jason',   'staff', 'left',   4, 5)
on conflict (id) do nothing;

insert into months(ym, published) values ('2026-11', true), ('2026-12', true)
on conflict (ym) do nothing;

insert into days(day,u,c,ou,oc,xu,xc) values
('2026-11-02','["H", "L"]'::jsonb,'["J"]'::jsonb,'["H", "L"]'::jsonb,'["J"]'::jsonb,false,false),
('2026-11-03','["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-04','["P", "H"]'::jsonb,'["L"]'::jsonb,'["P", "H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-05','["P", "M"]'::jsonb,'["L"]'::jsonb,'["P", "M"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-06','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-07','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-08','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-09','["H"]'::jsonb,'["L"]'::jsonb,'["H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-10','["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-11','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-12','["L", "M"]'::jsonb,'["P"]'::jsonb,'["L", "M"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-13','["P", "H"]'::jsonb,'["L"]'::jsonb,'["P", "H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-14','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-15','["H", "M"]'::jsonb,'["L"]'::jsonb,'["H", "M"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-16','["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-17','["L"]'::jsonb,'["P"]'::jsonb,'["L"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-18','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-19','["L", "M"]'::jsonb,'["H"]'::jsonb,'["L", "M"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-20','["P", "H"]'::jsonb,'["L"]'::jsonb,'["P", "H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-21','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-22','["P", "M"]'::jsonb,'["H"]'::jsonb,'["P", "M"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-23','["P"]'::jsonb,'["L"]'::jsonb,'["P"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-24','["H"]'::jsonb,'["L"]'::jsonb,'["H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-25','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-26','["H", "M"]'::jsonb,'["P"]'::jsonb,'["H", "M"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-11-27','["P", "M"]'::jsonb,'["L"]'::jsonb,'["P", "M"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-11-28','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-29','["L", "M"]'::jsonb,'["H"]'::jsonb,'["L", "M"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-11-30','["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-01','["P"]'::jsonb,'["L"]'::jsonb,'["P"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-02','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-03','["H", "M"]'::jsonb,'["L"]'::jsonb,'["H", "M"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-04','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-05','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-06','["P", "M"]'::jsonb,'["H"]'::jsonb,'["P", "M"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-07','["L"]'::jsonb,'["P"]'::jsonb,'["L"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-08','["H"]'::jsonb,'["L"]'::jsonb,'["H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-09','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-10','["H", "M"]'::jsonb,'["P"]'::jsonb,'["H", "M"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-11','["L", "M"]'::jsonb,'["P"]'::jsonb,'["L", "M"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-12','["P", "H"]'::jsonb,'["L"]'::jsonb,'["P", "H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-13','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-14','["H"]'::jsonb,'["L"]'::jsonb,'["H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-15','["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-16','["P", "H"]'::jsonb,'["L"]'::jsonb,'["P", "H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-17','["P", "M"]'::jsonb,'["L"]'::jsonb,'["P", "M"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-18','["L", "M"]'::jsonb,'["H"]'::jsonb,'["L", "M"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-19','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-20','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-21','["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-22','["P"]'::jsonb,'["L"]'::jsonb,'["P"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-23','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-24','["H", "M"]'::jsonb,'["L"]'::jsonb,'["H", "M"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-25','[]'::jsonb,'[]'::jsonb,'[]'::jsonb,'[]'::jsonb,true,true),
('2026-12-26','["L", "H"]'::jsonb,'["P"]'::jsonb,'["L", "H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-27','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-28','["H"]'::jsonb,'["L"]'::jsonb,'["H"]'::jsonb,'["L"]'::jsonb,false,false),
('2026-12-29','["H"]'::jsonb,'["P"]'::jsonb,'["H"]'::jsonb,'["P"]'::jsonb,false,false),
('2026-12-30','["P", "L"]'::jsonb,'["H"]'::jsonb,'["P", "L"]'::jsonb,'["H"]'::jsonb,false,false),
('2026-12-31','["P", "M"]'::jsonb,'["L"]'::jsonb,'["P", "M"]'::jsonb,'["L"]'::jsonb,false,false)
on conflict (day) do nothing;


-- ---------- MANAGER ROLE (added 5 Dec 2026) ----------
alter table requests add column if not exists needs_john boolean not null default false;
alter table requests add column if not exists extra jsonb;
create or replace function list_accounts(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from sessions s join people p on p.id = s.person_id
                 where s.token = p_token and p.role in ('admin','manager') and p.status = 'active') then
    raise exception 'Only John or a manager can see that.';
  end if;
  return (select coalesce(json_agg(json_build_object('person_id', person_id, 'email', email, 'reset', reset, 'created_at', created_at)), '[]'::json) from accounts);
end $$;
