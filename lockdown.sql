-- =====================================================================
-- LOCKDOWN: everything goes through functions that check the login.
-- Part 1 (safe to run any time): new functions + live-update pulse.
-- =====================================================================
create or replace function _today() returns text language sql stable as $$
  select ((now() at time zone 'Africa/Johannesburg')::date)::text $$;

create or replace function _who(p_token text) returns people
language plpgsql stable security definer set search_path = public, extensions as $$
declare r people;
begin
  select p.* into r from sessions s join people p on p.id = s.person_id
   where s.token = p_token and p.status = 'active';
  if r.id is null then raise exception 'Please sign in again.'; end if;
  return r;
end $$;

create or replace function _priv(r people) returns boolean language sql immutable as $$
  select r.role in ('admin','manager') $$;

-- names for the sign-up screen only (no other data)
create or replace function signup_people() returns json
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(json_agg(json_build_object('id',id,'name',name,'role',role,'status',status,'color',color,'sort',sort) order by sort),'[]'::json) from people;
$$;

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
    'notes',    (select coalesce(json_agg(n),'[]'::json) from (select * from notes where to_id = me.id order by at desc limit 60) n));
end $$;

create or replace function get_day(p_token text, p_day text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
begin perform _who(p_token); return (select row_to_json(d) from days d where d.day = p_day); end $$;

create or replace function upsert_days(p_token text, p_rows jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); r jsonb; d days; ch text[];
begin
  for r in select * from jsonb_array_elements(p_rows) loop
    if not _priv(me) then
      if (r->>'day') < _today() then raise exception 'Past days are locked.'; end if;
      select * into d from days where day = r->>'day';
      if d.day is null then raise exception 'Only John or a manager can add days.'; end if;
      if coalesce((r->>'xu')::boolean,false) <> d.xu or coalesce((r->>'xc')::boolean,false) <> d.xc
         or (r ? 'ou' and r->'ou' <> d.ou) or (r ? 'oc' and r->'oc' <> d.oc) then
        raise exception 'Only John or a manager can change that.'; end if;
      -- people whose shift on this day changes
      select coalesce(array_agg(distinct x),'{}') into ch from (
        (select jsonb_array_elements_text(coalesce(r->'u','[]')) except all select jsonb_array_elements_text(d.u))
        union all (select jsonb_array_elements_text(d.u) except all select jsonb_array_elements_text(coalesce(r->'u','[]')))
        union all (select jsonb_array_elements_text(coalesce(r->'c','[]')) except all select jsonb_array_elements_text(d.c))
        union all (select jsonb_array_elements_text(d.c) except all select jsonb_array_elements_text(coalesce(r->'c','[]')))
      ) t(x);
      if cardinality(ch) > 0 and not exists (
        select 1 from requests q
         where q.status = 'approved' and q.decided_at > now() - interval '10 minutes'
           and me.id in (q.from_id, q.to_id, q.decided_by)
           and (q.day = r->>'day' or q.extra->'back'->>'day' = r->>'day')
           and ch <@ array[q.from_id, q.to_id]) then
        raise exception 'Only John or a manager can change the roster.'; end if;
    end if;
    insert into days(day,u,c,ou,oc,xu,xc,updated_at)
    values (r->>'day', coalesce(r->'u','[]'), coalesce(r->'c','[]'),
            coalesce(r->'ou', r->'u', '[]'), coalesce(r->'oc', r->'c', '[]'),
            coalesce((r->>'xu')::boolean,false), coalesce((r->>'xc')::boolean,false), now())
    on conflict (day) do update set u = excluded.u, c = excluded.c,
      ou = case when r ? 'ou' then excluded.ou else days.ou end,
      oc = case when r ? 'oc' then excluded.oc else days.oc end,
      xu = excluded.xu, xc = excluded.xc, updated_at = now();
  end loop;
end $$;

create or replace function upsert_month(p_token text, p_ym text, p_published boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if not _priv(me) then raise exception 'Only John or a manager can do that.'; end if;
  insert into months(ym, published) values (p_ym, p_published)
  on conflict (ym) do update set published = excluded.published;
end $$;

create or replace function add_request(p_token text, p_r jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); row requests; pv boolean := _priv(me);
begin
  if not pv and (p_r->>'type') in ('swap','trade','cancel','move') and (p_r->>'from_id') <> me.id then
    raise exception 'You can only ask about your own shifts.'; end if;
  if not pv and (p_r->>'type') in ('roster','publish','open') then raise exception 'Only John or a manager can do that.'; end if;
  insert into requests(type,day,v,from_id,to_id,by_id,reason,status,reply,decided_by,decided_at,needs_john,extra)
  values (p_r->>'type', p_r->>'day', p_r->>'v', p_r->>'from_id', p_r->>'to_id', me.id,
          coalesce(p_r->>'reason',''),
          case when pv then coalesce(p_r->>'status','pending') else 'pending' end,
          coalesce(p_r->>'reply',''),
          case when pv then p_r->>'decided_by' end,
          case when pv then (p_r->>'decided_at')::timestamptz end,
          coalesce((p_r->>'needs_john')::boolean,false), p_r->'extra')
  returning * into row;
  return row_to_json(row);
end $$;

-- only changes a request that is still pending; returns null if someone already decided it
create or replace function decide_request(p_token text, p_id uuid, p_patch jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); r requests; st text := p_patch->>'status'; ok boolean;
begin
  select * into r from requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then return null; end if;
  ok := _priv(me)
     or (st = 'withdrawn' and r.by_id = me.id)
     or (st in ('approved','declined') and r.type in ('swap','trade') and not r.needs_john and r.to_id = me.id)
     or (st = 'approved' and r.type = 'open' and (p_patch->>'to_id') = me.id)
     or (st = 'void' and r.day < _today());
  if not ok then raise exception 'You can’t answer this request.'; end if;
  update requests set status = st,
    reply = coalesce(p_patch->>'reply', reply),
    decided_by = coalesce(p_patch->>'decided_by', me.id),
    decided_at = coalesce((p_patch->>'decided_at')::timestamptz, now()),
    to_id = case when r.type = 'open' and p_patch ? 'to_id' then p_patch->>'to_id' else to_id end,
    extra = case when p_patch ? 'extra' then p_patch->'extra' else extra end
  where id = p_id returning * into r;
  return row_to_json(r);
end $$;

-- mark a request as "couldn't apply" after it was decided (only by whoever decided it, or John/manager)
create or replace function void_request(p_token text, p_id uuid, p_reply text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  update requests set status = 'void', reply = coalesce(p_reply,'')
   where id = p_id and (decided_by = me.id or _priv(me));
end $$;

create or replace function add_log(p_token text, p_text text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin insert into log(by_id, text) values (me.id, left(p_text, 500)); end $$;

create or replace function add_notes(p_token text, p_rows jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  insert into notes(to_id, text)
  select x->>'to_id', left(x->>'text', 500) from jsonb_array_elements(p_rows) x
   where exists (select 1 from people p where p.id = x->>'to_id');
end $$;

create or replace function mark_read(p_token text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin update notes set read = true where to_id = me.id and not read; end $$;

create or replace function upsert_person(p_token text, p jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); t people;
begin
  if not _priv(me) then raise exception 'Only John or a manager can do that.'; end if;
  if (p->>'role') = 'admin' then raise exception 'There can only be one owner.'; end if;
  select * into t from people where id = p->>'id';
  if t.id is null then
    insert into people(id,name,role,status,color,sort)
    values (p->>'id', p->>'name', coalesce(p->>'role','staff'), coalesce(p->>'status','active'),
            coalesce((p->>'color')::int,0), coalesce((p->>'sort')::int,100));
  else
    if t.role = 'admin' and me.role <> 'admin' then raise exception 'Only John can change John.'; end if;
    if t.role = 'admin' and (p ? 'role' or p ? 'status') then raise exception 'John’s role can’t be changed.'; end if;
    update people set
      name    = coalesce(p->>'name', name),
      role    = coalesce(p->>'role', role),
      status  = coalesce(p->>'status', status),
      color   = coalesce((p->>'color')::int, color),
      sort    = coalesce((p->>'sort')::int, sort),
      unavail = coalesce(p->'unavail', unavail)
    where id = t.id;
  end if;
end $$;

-- live updates without exposing data: a tiny "something changed" row
create table if not exists pulse (id int primary key, at timestamptz not null default now());
insert into pulse(id) values (1) on conflict (id) do nothing;
alter table pulse enable row level security;
drop policy if exists pulse_read on pulse;
create policy pulse_read on pulse for select using (true);
do $$ begin execute 'grant select on pulse to anon, authenticated'; exception when undefined_object then null; end $$;

create or replace function _bump() returns trigger
language plpgsql security definer set search_path = public as $$
begin update pulse set at = now() where id = 1; return null; end $$;

do $$
declare t text;
begin
  foreach t in array array['days','requests','months','people','notes','log'] loop
    execute format('drop trigger if exists bump_%1$s on %1$I', t);
    execute format('create trigger bump_%1$s after insert or update or delete on %1$I for each statement execute function _bump()', t);
  end loop;
end $$;

do $$ begin alter publication supabase_realtime add table pulse; exception when others then null; end $$;

revoke execute on function _who(text), _bump() from public;
do $$ begin execute 'revoke execute on function _who(text), _bump() from anon, authenticated'; exception when undefined_object then null; end $$;
