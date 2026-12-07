-- ===== ANNUAL LEAVE (BCEA: 1 day for every 17 days worked or paid; cycle = 12 months from start) =====
create or replace function _leave_for(p_person text) returns json
language plpgsql stable security definer set search_path = public as $$
declare st date; t date := (now() at time zone 'Africa/Johannesburg')::date; worked int; paid int; taken int; upcoming int; yrs int; cs date; ce date;
  after_year boolean := coalesce((select (v->>'after_year')::boolean from app_settings where k='leave'), true);
begin
  select case when (d.data->>'start_date') ~ '^\d{4}-\d\d-\d\d$' then (d.data->>'start_date')::date end into st from person_details d where d.person_id = p_person;
  if st is null then select min(day)::date into st from days where (u ? p_person and not xu) or (c ? p_person and not xc); end if;
  if st is null then return json_build_object('person_id', p_person, 'start', null); end if;
  select count(*) into worked from days where day >= st::text and day < t::text and ((u ? p_person and not xu) or (c ? p_person and not xc));
  select count(*) filter (where x < t::text), count(*), count(*) filter (where x >= t::text) into paid, taken, upcoming
    from requests r, jsonb_array_elements_text(coalesce(r.extra->'days','[]')) x where r.type = 'leave' and r.status = 'approved' and r.from_id = p_person;
  yrs := greatest(0, (extract(year from age(t, st)))::int);
  cs := (st + make_interval(years => yrs))::date; ce := (cs + interval '1 year' - interval '1 day')::date;
  return json_build_object('person_id', p_person, 'start', st, 'worked', worked, 'paid_leave', paid,
    'accrued', round((worked + paid)::numeric / 17, 2), 'taken', taken, 'upcoming', upcoming,
    'available', round((worked + paid)::numeric / 17 - taken, 2),
    'cycle_start', cs, 'cycle_end', ce, 'can_book_from', case when after_year then (st + interval '1 year')::date else st end);
end $$;
revoke execute on function _leave_for(text) from public, anon, authenticated;

create or replace function leave_summary(p_token text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if _priv(me) then
    return (select coalesce(json_agg(_leave_for(p.id) order by p.sort),'[]'::json) from people p where p.status = 'active' and p.role <> 'admin');
  end if;
  return json_build_array(_leave_for(me.id));
end $$;

-- staff can only ask leave for themselves
create or replace function add_request(p_token text, p_r jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); row requests; pv boolean := _priv(me);
begin
  if not pv and (p_r->>'type') in ('swap','trade','cancel','move','leave','dayoff') and (p_r->>'from_id') <> me.id then
    raise exception 'You can only ask about your own shifts.'; end if;
  if not pv and (p_r->>'type') in ('roster','publish','open') then raise exception 'Only John or a manager can do that.'; end if;
  if (p_r->>'type') = 'leave' and jsonb_array_length(coalesce(p_r->'extra'->'days','[]')) = 0 then raise exception 'Pick the days.'; end if;
  insert into requests(type,day,v,from_id,to_id,by_id,reason,status,reply,decided_by,decided_at,needs_john,extra)
  values (p_r->>'type', p_r->>'day', p_r->>'v', p_r->>'from_id', p_r->>'to_id', me.id,
          coalesce(p_r->>'reason',''),
          case when pv then coalesce(p_r->>'status','pending') else 'pending' end,
          coalesce(p_r->>'reply',''),
          case when pv then p_r->>'decided_by' end,
          case when pv then (p_r->>'decided_at')::timestamptz end,
          case when (p_r->>'type') = 'leave' then true else coalesce((p_r->>'needs_john')::boolean,false) end, p_r->'extra')
  returning * into row;
  return row_to_json(row);
end $$;

create or replace function save_setting(p_token text, p_k text, p_v jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can do that.'; end if;
  if p_k not in ('roster_rules','shops','pay','leave') then raise exception 'Unknown setting.'; end if;
  insert into app_settings(k, v, updated_at, updated_by) values (p_k, p_v, now(), me.id)
  on conflict (k) do update set v = excluded.v, updated_at = now(), updated_by = me.id;
  insert into log(by_id, text) values (me.id, me.name || ' changed the settings (' ||
    case p_k when 'shops' then 'shop names' when 'pay' then 'pay per shift' when 'leave' then 'leave rule' else 'staffing rules' end || ')');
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
    'cfg',      json_build_object('shops', (select v from app_settings where k = 'shops'), 'pay', (select v from app_settings where k = 'pay'), 'leave', (select v from app_settings where k = 'leave')),
    'bdays',    (select coalesce(json_agg(json_build_object('person_id', d.person_id, 'md', substr(d.data->>'dob', 6, 5))),'[]'::json)
                 from person_details d join people p on p.id = d.person_id
                 where p.status = 'active' and coalesce(d.data->>'dob','') ~ '^\d{4}-\d\d-\d\d$' and coalesce(d.data->>'bday_private','') <> '1'));
end $$;
