-- ===== PHONE NOTIFICATIONS =====
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron;

create table if not exists push_subs (
  endpoint text primary key, person_id text not null, p256dh text not null, auth text not null,
  created_at timestamptz not null default now());
create table if not exists push_cfg (k text primary key, v text not null);
alter table push_subs enable row level security;
alter table push_cfg enable row level security;
revoke all on push_subs, push_cfg from public, anon, authenticated;
insert into push_cfg values ('pub','BLVLkRVjCSWxr5kmv9mrRQHQDpMqqKkPTzGu2KVmdZO50WmZMgfNdnbKaGr75qzGVkxoZS4Sbtp-w5InotL-P4A'),('priv','<private key kept in the database>'),('subject','https://levikriel-code.github.io/urban-haze-roster/')
  on conflict (k) do nothing;
alter table notes add column if not exists pushed boolean not null default false;

create or replace function save_push(p_token text, p_sub jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  if coalesce(p_sub->>'endpoint','') not like 'https://%' then raise exception 'Bad subscription.'; end if;
  insert into push_subs(endpoint, person_id, p256dh, auth)
  values (p_sub->>'endpoint', me.id, p_sub->'keys'->>'p256dh', p_sub->'keys'->>'auth')
  on conflict (endpoint) do update set person_id = excluded.person_id, p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
end $$;

create or replace function drop_push(p_token text, p_endpoint text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin delete from push_subs where endpoint = p_endpoint and person_id = me.id; end $$;

create or replace function push_test(p_token text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin insert into notes(to_id, text) values (me.id, 'Notifications are on ✓ You’ll get a buzz for swaps, open shifts and the night-before reminder.'); end $$;

-- used only by the push sender (service role)
create or replace function push_claim(p_id bigint) returns json
language plpgsql security definer set search_path = public as $$
declare n notes;
begin
  update notes set pushed = true where id = p_id and not pushed and at > now() - interval '10 minutes' returning * into n;
  if n.id is null then return null; end if;
  return json_build_object('text', n.text,
    'pub', (select v from push_cfg where k='pub'), 'priv', (select v from push_cfg where k='priv'), 'subject', (select v from push_cfg where k='subject'),
    'subs', (select coalesce(json_agg(json_build_object('endpoint',endpoint,'p256dh',p256dh,'auth',auth)),'[]'::json) from push_subs where person_id = n.to_id));
end $$;

create or replace function push_drop(p_endpoints text[]) returns void
language sql security definer set search_path = public as $$ delete from push_subs where endpoint = any(p_endpoints) $$;

revoke execute on function push_claim(bigint), push_drop(text[]) from public, anon, authenticated;
grant execute on function push_claim(bigint), push_drop(text[]) to service_role;

create or replace function _push_note() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  if exists (select 1 from push_subs where person_id = new.to_id) then
    perform net.http_post(url := 'https://btiyxezbmzszbodivsit.supabase.co/functions/v1/push',
      body := jsonb_build_object('id', new.id), headers := '{"Content-Type":"application/json"}'::jsonb);
  end if;
  return null;
end $$;
revoke execute on function _push_note() from public, anon, authenticated;
drop trigger if exists push_note on notes;
create trigger push_note after insert on notes for each row execute function _push_note();

-- 7pm (SA time) reminder for whoever works tomorrow, on published months
create or replace function _shift_reminders() returns void
language plpgsql security definer set search_path = public as $$
declare t date := (now() at time zone 'Africa/Johannesburg')::date + 1; d days;
begin
  select * into d from days where day = t::text;
  if d.day is null or not exists (select 1 from months where ym = left(d.day,7) and published) then return; end if;
  insert into notes(to_id, text)
  select x, 'Reminder: you’re working tomorrow (' || trim(to_char(t,'Dy FMDD Mon')) || ') at Urban Haze.' from jsonb_array_elements_text(d.u) x where not d.xu
  union all
  select x, 'Reminder: you’re working tomorrow (' || trim(to_char(t,'Dy FMDD Mon')) || ') at Cannabi.ZA.' from jsonb_array_elements_text(d.c) x where not d.xc;
end $$;
revoke execute on function _shift_reminders() from public, anon, authenticated;
select cron.schedule('shift-reminders','0 17 * * *','select public._shift_reminders()');
