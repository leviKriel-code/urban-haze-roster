create or replace function _det_keys() returns text[] language sql immutable as $$
  select array['legal_name','id_number','dob','phone','address','bank','account_holder','account_number','branch_code','account_type',
               'emergency_name','emergency_phone','emergency_rel','tax_number','start_date','bday_private'] $$;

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
    'cfg',      json_build_object('shops', (select v from app_settings where k = 'shops'), 'pay', (select v from app_settings where k = 'pay')),
    'bdays',    (select coalesce(json_agg(json_build_object('person_id', d.person_id, 'md', substr(d.data->>'dob', 6, 5))),'[]'::json)
                 from person_details d join people p on p.id = d.person_id
                 where p.status = 'active' and coalesce(d.data->>'dob','') ~ '^\d{4}-\d\d-\d\d$' and coalesce(d.data->>'bday_private','') <> '1'));
end $$;

create or replace function _birthday_notes() returns void
language plpgsql security definer set search_path = public as $$
declare t date := (now() at time zone 'Africa/Johannesburg')::date; md text := to_char(t,'MM-DD'); b record;
begin
  for b in select p.id, p.name from person_details d join people p on p.id = d.person_id
           where p.status = 'active' and coalesce(d.data->>'bday_private','') <> '1'
             and (substr(d.data->>'dob',6,5) = md
                  or (md = '02-28' and substr(d.data->>'dob',6,5) = '02-29' and not (extract(year from t)::int % 4 = 0 and (extract(year from t)::int % 100 <> 0 or extract(year from t)::int % 400 = 0))))
  loop
    insert into notes(to_id, text) values (b.id, '🎂 Happy birthday, ' || b.name || '! From the whole team 🥳');
    insert into notes(to_id, text) select p.id, '🎂 It’s ' || b.name || '’s birthday today! Don’t forget to wish them well.' from people p where p.status = 'active' and p.id <> b.id;
  end loop;
end $$;
revoke execute on function _birthday_notes() from public, anon, authenticated;
