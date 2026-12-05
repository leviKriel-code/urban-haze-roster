-- ===== FACE ID / FINGERPRINT SIGN-IN (passkeys) =====
create table if not exists passkeys (
  id text primary key, person_id text not null references people(id) on delete cascade,
  public_key text not null, counter bigint not null default 0, transports jsonb not null default '[]',
  device text not null default '', created_at timestamptz not null default now(), last_used timestamptz);
create table if not exists pk_challenges (
  id uuid primary key default gen_random_uuid(), challenge text not null, kind text not null,
  person_id text, created_at timestamptz not null default now());
alter table passkeys enable row level security;
alter table pk_challenges enable row level security;
revoke all on passkeys, pk_challenges from public, anon, authenticated;

-- removing someone's login also removes their Face ID sign-in
create or replace function _pk_drop_on_unlink() returns trigger language plpgsql security definer set search_path = public as $$
begin delete from passkeys where person_id = old.person_id; return null; end $$;
drop trigger if exists pk_drop_on_unlink on accounts;
create trigger pk_drop_on_unlink after delete on accounts for each row execute function _pk_drop_on_unlink();

-- for the app (signed in)
create or replace function my_passkeys(p_token text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin return (select coalesce(json_agg(json_build_object('id', id, 'device', device, 'created_at', created_at, 'last_used', last_used) order by created_at),'[]'::json)
              from passkeys where person_id = me.id); end $$;
create or replace function delete_passkey(p_token text, p_id text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin delete from passkeys where id = p_id and person_id = me.id; end $$;

-- for the passkey server function only (service role)
create or replace function pk_challenge_put(p_challenge text, p_kind text, p_person text) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare i uuid;
begin
  delete from pk_challenges where created_at < now() - interval '10 minutes';
  insert into pk_challenges(challenge, kind, person_id) values (p_challenge, p_kind, p_person) returning id into i;
  return i;
end $$;
create or replace function pk_challenge_take(p_id uuid) returns json
language plpgsql security definer set search_path = public as $$
declare c pk_challenges;
begin
  delete from pk_challenges where id = p_id and created_at > now() - interval '5 minutes' returning * into c;
  if c.id is null then return null; end if;
  return json_build_object('challenge', c.challenge, 'kind', c.kind, 'person_id', c.person_id);
end $$;
create or replace function pk_person(p_person text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('name', p.name, 'creds', (select coalesce(json_agg(json_build_object('id', k.id, 'transports', k.transports)),'[]'::json) from passkeys k where k.person_id = p.id))
    from people p where p.id = p_person and p.status = 'active' $$;
create or replace function pk_add(p_person text, p_id text, p_key text, p_counter bigint, p_transports jsonb, p_device text) returns void
language sql security definer set search_path = public as $$
  insert into passkeys(id, person_id, public_key, counter, transports, device) values (p_id, p_person, p_key, p_counter, coalesce(p_transports,'[]'), left(coalesce(p_device,''),60)) $$;
create or replace function pk_find(p_id text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('id', k.id, 'person_id', k.person_id, 'key', k.public_key, 'counter', k.counter, 'transports', k.transports)
    from passkeys k join people p on p.id = k.person_id
   where k.id = p_id and p.status = 'active' and exists (select 1 from accounts a where a.person_id = p.id) $$;
create or replace function pk_login(p_id text, p_counter bigint) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare k passkeys;
begin
  update passkeys set counter = greatest(counter, p_counter), last_used = now() where id = p_id returning * into k;
  if k.id is null then raise exception 'Unknown passkey'; end if;
  return _new_session(k.person_id);
end $$;

revoke execute on function pk_challenge_put(text,text,text), pk_challenge_take(uuid), pk_person(text), pk_add(text,text,text,bigint,jsonb,text), pk_find(text), pk_login(text,bigint), _pk_drop_on_unlink() from public, anon, authenticated;
grant execute on function pk_challenge_put(text,text,text), pk_challenge_take(uuid), pk_person(text), pk_add(text,text,text,bigint,jsonb,text), pk_find(text), pk_login(text,bigint) to service_role;
