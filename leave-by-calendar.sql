-- Annual leave by calendar time (BCEA s20(2)(a)): 21 consecutive days per 12-month cycle from the start date,
-- i.e. 3 working days per day worked in a normal week (6-day week = 18, 5-day = 15, 2-day = 6).
create or replace function _leave_for(p_person text) returns json
language plpgsql stable security definer set search_path = public as $$
declare st date; t date := (now() at time zone 'Africa/Johannesburg')::date; taken int; upcoming int; yrs int; cs date; ce date;
  seen_from date; seen_days int; seen_worked int; dpw int; per_year int; accrued numeric;
  after_year boolean := coalesce((select (v->>'after_year')::boolean from app_settings where k='leave'), true);
begin
  select case when (d.data->>'start_date') ~ '^\d{4}-\d\d-\d\d$' then (d.data->>'start_date')::date end into st from person_details d where d.person_id = p_person;
  if st is null then select min(day)::date into st from days where (u ? p_person and not xu) or (c ? p_person and not xc); end if;
  if st is null then return json_build_object('person_id', p_person, 'start', null); end if;
  -- normal days per week, from the roster the app has (last 12 months, up to today)
  select greatest(st, min(day)::date) into seen_from from days where day >= (t - 365)::text;
  seen_days := greatest(1, t - coalesce(seen_from, t));
  select count(*) into seen_worked from days where day >= coalesce(seen_from,t)::text and day < t::text and ((u ? p_person and not xu) or (c ? p_person and not xc));
  dpw := least(6, greatest(1, round(seen_worked::numeric / seen_days * 7)::int));
  per_year := 3 * dpw;
  yrs := greatest(0, (extract(year from age(t, st)))::int);
  cs := (st + make_interval(years => yrs))::date; ce := (cs + interval '1 year' - interval '1 day')::date;
  accrued := per_year * yrs + per_year * ((t - cs)::numeric / ((cs + interval '1 year')::date - cs));
  select count(*), count(*) filter (where x >= t::text) into taken, upcoming
    from requests r, jsonb_array_elements_text(coalesce(r.extra->'days','[]')) x where r.type = 'leave' and r.status = 'approved' and r.from_id = p_person;
  return json_build_object('person_id', p_person, 'start', st, 'days_per_week', dpw, 'per_year', per_year,
    'accrued', round(accrued, 2), 'taken', taken, 'upcoming', upcoming, 'available', round(accrued - taken, 2),
    'cycle_start', cs, 'cycle_end', ce, 'full_years', yrs,
    'can_book_from', case when after_year then (st + interval '1 year')::date else st end);
end $$;
revoke execute on function _leave_for(text) from public, anon, authenticated;
