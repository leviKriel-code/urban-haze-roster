-- =====================================================================
-- LOCKDOWN part 2: close direct table access (run after the app update is live).
-- =====================================================================
do $$
declare t text;
begin
  foreach t in array array['people','days','months','requests','log','notes'] loop
    execute format('drop policy if exists app_all on %I', t);
    execute format('alter table %I enable row level security', t);
    execute format('revoke all on %I from public', t);
    begin execute format('revoke all on %I from anon, authenticated', t); exception when undefined_object then null; end;
  end loop;
end $$;
