-- ===== PAYROLL DETAILS (only the person, John and managers can see them; John's only John) =====
create table if not exists person_details (
  person_id text primary key references people(id) on delete cascade,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by text);
alter table person_details enable row level security;
revoke all on person_details from public, anon, authenticated;

create or replace function _det_keys() returns text[] language sql immutable as $$
  select array['legal_name','id_number','dob','phone','address','bank','account_holder','account_number','branch_code','account_type',
               'emergency_name','emergency_phone','emergency_rel','tax_number','start_date'] $$;
create or replace function _det_req() returns text[] language sql immutable as $$
  select array['legal_name','id_number','dob','phone','address','bank','account_holder','account_number','branch_code','account_type',
               'emergency_name','emergency_phone'] $$;

create or replace function _det_can(me people, p_person text) returns boolean
language sql stable security definer set search_path = public as $$
  select me.id = p_person
      or (_priv(me) and coalesce((select role from people where id = p_person),'') <> 'admin')
      or me.role = 'admin' $$;

create or replace function get_details(p_token text, p_person text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token); r person_details;
begin
  if not _det_can(me, p_person) then raise exception 'You can’t see these details.'; end if;
  select * into r from person_details where person_id = p_person;
  return json_build_object('data', coalesce(r.data,'{}'::jsonb), 'updated_at', r.updated_at,
    'updated_by', (select name from people where id = r.updated_by));
end $$;

create or replace function save_details(p_token text, p_person text, p_data jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); clean jsonb := '{}'::jsonb; k text; v text;
begin
  if not _det_can(me, p_person) then raise exception 'You can’t change these details.'; end if;
  if not exists (select 1 from people where id = p_person) then raise exception 'Unknown person.'; end if;
  foreach k in array _det_keys() loop
    v := btrim(coalesce(p_data->>k, ''));
    if v <> '' then clean := clean || jsonb_build_object(k, left(v, 300)); end if;
  end loop;
  insert into person_details(person_id, data, updated_at, updated_by) values (p_person, clean, now(), me.id)
  on conflict (person_id) do update set data = excluded.data, updated_at = now(), updated_by = me.id;
  insert into log(by_id, text) values (me.id,
    case when me.id = p_person then me.name || ' updated their payroll details'
         else me.name || ' updated ' || (select name from people where id = p_person) || '’s payroll details' end);
end $$;

-- who has filled in what (no actual details), for John and managers
create or replace function list_details(p_token text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can see that.'; end if;
  return (select coalesce(json_agg(json_build_object('person_id', p.id,
            'filled', (select count(*) from unnest(_det_req()) k where coalesce(d.data->>k,'') <> ''),
            'need', cardinality(_det_req()), 'updated_at', d.updated_at)),'[]'::json)
          from people p left join person_details d on d.person_id = p.id);
end $$;

-- how many required fields I've filled (for the dot on the account icon)
create or replace function my_details_status(p_token text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare me people := _who(p_token); d jsonb;
begin
  select data into d from person_details where person_id = me.id;
  return json_build_object('filled', (select count(*) from unnest(_det_req()) k where coalesce(d->>k,'') <> ''), 'need', cardinality(_det_req()));
end $$;

revoke execute on function _det_can(people, text) from public, anon, authenticated;
