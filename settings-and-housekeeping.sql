create or replace function save_setting(p_token text, p_k text, p_v jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can do that.'; end if;
  if p_k not in ('roster_rules','shops','pay') then raise exception 'Unknown setting.'; end if;
  insert into app_settings(k, v, updated_at, updated_by) values (p_k, p_v, now(), me.id)
  on conflict (k) do update set v = excluded.v, updated_at = now(), updated_by = me.id;
  insert into log(by_id, text) values (me.id, me.name || ' changed the settings (' ||
    case p_k when 'shops' then 'shop names' when 'pay' then 'pay per shift' else 'staffing rules' end || ')');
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
                 from announcements a where a.active and a.at > now() - interval '30 days'),
    'cfg',      json_build_object('shops', (select v from app_settings where k = 'shops'), 'pay', (select v from app_settings where k = 'pay')));
end $$;

create or replace function _shift_reminders() returns void
language plpgsql security definer set search_path = public as $$
declare t date := (now() at time zone 'Africa/Johannesburg')::date + 1; d days;
  nu text := coalesce(nullif(btrim((select v->>'u' from app_settings where k='shops')),''), 'Urban Haze');
  nc text := coalesce(nullif(btrim((select v->>'c' from app_settings where k='shops')),''), 'Cannabi.ZA');
begin
  select * into d from days where day = t::text;
  if d.day is null or not exists (select 1 from months where ym = left(d.day,7) and published) then return; end if;
  insert into notes(to_id, text)
  select x, 'Reminder: you’re working tomorrow (' || trim(to_char(t,'Dy FMDD Mon')) || ') at ' || nu || '.' from jsonb_array_elements_text(d.u) x where not d.xu
  union all
  select x, 'Reminder: you’re working tomorrow (' || trim(to_char(t,'Dy FMDD Mon')) || ') at ' || nc || '.' from jsonb_array_elements_text(d.c) x where not d.xc;
end $$;

-- weekly tidy-up so the database never fills up
create or replace function _housekeeping() returns void
language plpgsql security definer set search_path = public as $$
begin
  delete from notes where at < now() - interval '120 days';
  delete from log where at < now() - interval '3 years';
  delete from announcements where at < now() - interval '1 year';
  delete from pk_challenges where created_at < now() - interval '1 day';
end $$;
revoke execute on function _housekeeping(), _shift_reminders() from public, anon, authenticated;
