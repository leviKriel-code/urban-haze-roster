-- ===== ANNOUNCEMENTS + ROSTER DRAFT RULES =====
create table if not exists announcements (
  id bigserial primary key, text text not null, by_id text not null references people(id),
  at timestamptz not null default now(), active boolean not null default true);
create table if not exists ann_reads (
  ann_id bigint not null references announcements(id) on delete cascade, person_id text not null references people(id) on delete cascade,
  at timestamptz not null default now(), primary key (ann_id, person_id));
create table if not exists app_settings (k text primary key, v jsonb not null, updated_at timestamptz not null default now(), updated_by text);
alter table announcements enable row level security;
alter table ann_reads enable row level security;
alter table app_settings enable row level security;
revoke all on announcements, ann_reads, app_settings from public, anon, authenticated;

do $$ declare t text; begin
  foreach t in array array['announcements','ann_reads'] loop
    execute format('drop trigger if exists bump_%1$s on %1$I', t);
    execute format('create trigger bump_%1$s after insert or update or delete on %1$I for each statement execute function _bump()', t);
  end loop; end $$;

create or replace function post_announcement(p_token text, p_text text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); t text := btrim(coalesce(p_text,''));
begin
  if not _priv(me) then raise exception 'Only John or a manager can post announcements.'; end if;
  if t = '' then raise exception 'Write something first.'; end if;
  insert into announcements(text, by_id) values (left(t, 1000), me.id);
  insert into notes(to_id, text)
  select p.id, '📣 ' || me.name || ': ' || left(t, 400) from people p where p.status = 'active' and p.id <> me.id;
  insert into log(by_id, text) values (me.id, me.name || ' posted an announcement');
end $$;

create or replace function remove_announcement(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can do that.'; end if;
  update announcements set active = false where id = p_id;
end $$;

create or replace function read_announcement(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin insert into ann_reads(ann_id, person_id) values (p_id, me.id) on conflict do nothing; end $$;

create or replace function get_setting(p_token text, p_k text) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can see that.'; end if;
  return (select v from app_settings where k = p_k);
end $$;

create or replace function save_setting(p_token text, p_k text, p_v jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can do that.'; end if;
  if p_k not in ('roster_rules') then raise exception 'Unknown setting.'; end if;
  insert into app_settings(k, v, updated_at, updated_by) values (p_k, p_v, now(), me.id)
  on conflict (k) do update set v = excluded.v, updated_at = now(), updated_by = me.id;
end $$;

create or replace function load_all(p_token text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  return json_build_object(
    'people',   (select coalesce(json_agg(p order by p.sort),'[]'::json) from people p),
    'days',     (select coalesce(json_agg(d order by d.day),'[]'::json) from days d
                  where d.day >= to_char(date_trunc('month', now()) - interval '12 months','YYYY-MM-DD')),
    'months',   (select coalesce(json_agg(m),'[]'::json) from months m),
    'requests', (select coalesce(json_agg(r),'[]'::json) from (select * from requests order by created_at desc limit 1000) r),
    'log',      (select coalesce(json_agg(l),'[]'::json) from (select * from log order by at desc limit 400) l),
    'notes',    (select coalesce(json_agg(n),'[]'::json) from (select * from notes where to_id = me.id order by at desc limit 60) n),
    'ann',      (select coalesce(json_agg(json_build_object('id', a.id, 'text', a.text, 'by_id', a.by_id, 'at', a.at,
                   'read_by', (select coalesce(json_agg(r.person_id),'[]'::json) from ann_reads r where r.ann_id = a.id)) order by a.at desc),'[]'::json)
                 from announcements a where a.active and a.at > now() - interval '30 days'));
end $$;

insert into app_settings(k, v) values ('roster_rules', '{
  "needU":[2,1,1,2,2,2,2], "needC":[1,1,1,1,1,1,1],
  "maxRun":5, "minRun":3, "noDoubleOff":true, "noSingleCZ":true,
  "people":{
    "H":{"on":true,"u":true,"c":true,"days":[1,1,1,1,1,1,1],"always":[0,0,0,0,0,0,0],"target":null},
    "L":{"on":true,"u":true,"c":true,"days":[1,1,1,1,1,1,1],"always":[0,0,0,0,0,0,0],"target":null},
    "P":{"on":true,"u":true,"c":true,"days":[1,1,1,1,1,1,1],"always":[0,0,0,0,0,0,0],"target":null},
    "M":{"on":true,"u":true,"c":false,"days":[1,0,0,0,1,1,0],"always":[0,0,0,0,1,0,0],"target":8}
  }}'::jsonb) on conflict (k) do nothing;
