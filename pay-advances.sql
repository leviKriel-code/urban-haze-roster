-- ===== PAY ADVANCES (up to what's been earned so far this month) =====
create or replace function _earned_so_far(p_person text) returns numeric
language sql stable security definer set search_path = public as $$
  select count(*)::numeric * coalesce(nullif((select (v->>'rate')::numeric from app_settings where k='pay'),0), 500)
    from days where left(day,7) = to_char((now() at time zone 'Africa/Johannesburg')::date,'YYYY-MM')
     and day < ((now() at time zone 'Africa/Johannesburg')::date)::text
     and ((u ? p_person and not xu) or (c ? p_person and not xc)) $$;
create or replace function _advanced(p_person text, p_ym text) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum((extra->>'amount')::numeric),0) from requests
   where type = 'advance' and from_id = p_person and status in ('pending','approved') and extra->>'ym' = p_ym $$;
revoke execute on function _earned_so_far(text), _advanced(text,text) from public, anon, authenticated;

create or replace function add_request(p_token text, p_r jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); row requests; pv boolean := _priv(me); amt numeric; ym text := to_char((now() at time zone 'Africa/Johannesburg')::date,'YYYY-MM'); room numeric; ex jsonb := p_r->'extra';
begin
  if not pv and (p_r->>'type') in ('swap','trade','cancel','move','leave','dayoff') and (p_r->>'from_id') <> me.id then
    raise exception 'You can only ask about your own shifts.'; end if;
  if not pv and (p_r->>'type') in ('roster','publish','open') then raise exception 'Only John or a manager can do that.'; end if;
  if (p_r->>'type') = 'leave' and jsonb_array_length(coalesce(p_r->'extra'->'days','[]')) = 0 then raise exception 'Pick the days.'; end if;
  if (p_r->>'type') = 'advance' then
    if (p_r->>'from_id') <> me.id then raise exception 'You can only ask for your own advance.'; end if;
    amt := round(coalesce((p_r->'extra'->>'amount')::numeric, 0));
    room := _earned_so_far(me.id) - _advanced(me.id, ym);
    if amt <= 0 then raise exception 'Enter an amount.'; end if;
    if amt > room then raise exception 'You can ask for up to R% right now.', greatest(room,0)::int; end if;
    ex := jsonb_build_object('amount', amt, 'ym', ym, 'earned', _earned_so_far(me.id));
  end if;
  insert into requests(type,day,v,from_id,to_id,by_id,reason,status,reply,decided_by,decided_at,needs_john,extra)
  values (p_r->>'type', case when (p_r->>'type')='advance' then _today() else p_r->>'day' end, coalesce(p_r->>'v','u'), p_r->>'from_id', p_r->>'to_id', me.id,
          coalesce(p_r->>'reason',''),
          case when pv and (p_r->>'type') not in ('advance','leave') then coalesce(p_r->>'status','pending') else 'pending' end,
          coalesce(p_r->>'reply',''),
          case when pv and (p_r->>'type') not in ('advance','leave') then p_r->>'decided_by' end,
          case when pv and (p_r->>'type') not in ('advance','leave') then (p_r->>'decided_at')::timestamptz end,
          case when (p_r->>'type') in ('leave','advance') then true else coalesce((p_r->>'needs_john')::boolean,false) end, ex)
  returning * into row;
  return row_to_json(row);
end $$;

-- nobody approves their own leave or advance
create or replace function decide_request(p_token text, p_id uuid, p_patch jsonb) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token); r requests; st text := p_patch->>'status'; ok boolean;
begin
  select * into r from requests where id = p_id for update;
  if r.id is null or r.status <> 'pending' then return null; end if;
  ok := (_priv(me) and not (r.type in ('leave','advance') and r.from_id = me.id and st = 'approved'))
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
    extra = case when p_patch ? 'extra' and r.type <> 'advance' then p_patch->'extra' else extra end
  where id = p_id returning * into r;
  return row_to_json(r);
end $$;
