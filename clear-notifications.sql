create or replace function clear_notes(p_token text, p_ids jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare me people := _who(p_token);
begin
  delete from notes where to_id = me.id
    and (p_ids is null or jsonb_typeof(p_ids) <> 'array' or id in (select (x)::bigint from jsonb_array_elements_text(p_ids) x));
end $$;
