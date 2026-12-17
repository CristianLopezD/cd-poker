-- Simulación mínima de Supabase para probar la migración en un Postgres vacío.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'supabase_realtime_admin') then create role supabase_realtime_admin nologin; end if;
end $$;
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated;
grant usage on schema public to anon, authenticated;
create publication supabase_realtime;

create schema if not exists t;
grant usage on schema t to anon, authenticated;
create or replace function t.as_user(u uuid) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', u::text, false) $$;
create or replace function t.check(cond boolean, msg text) returns void language plpgsql as
  $$ begin if cond is not true then raise exception 'FALLO: %', msg; end if; raise notice 'ok  - %', msg; end $$;
-- Ejecuta una sentencia y devuelve el mensaje de error (o null si no falló).
create or replace function t.err_of(q text) returns text language plpgsql as
  $$ begin execute q; return null; exception when others then return sqlerrm; end $$;
grant execute on all functions in schema t to anon, authenticated;
