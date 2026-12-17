-- Solo quien conoce el PIN puede cambiar "pagadas". El PIN se valida en el servidor.
-- El hash NO está en este archivo (el repositorio es público): se guarda una sola vez con el SQL de README.md.

create table if not exists cdp.config (key text primary key, value text not null);
alter table cdp.config enable row level security;
revoke all on cdp.config from public, anon, authenticated;

-- Versión anterior sin PIN: debe desaparecer (si no, cualquiera podría seguir llamándola).
drop function if exists public.cdp_tally_adjust(int, int);

-- Comprueba el PIN (sha256 hex) con límite de intentos. true/false; los fallos quedan registrados.
create or replace function cdp.pin_ok(p_uid uuid, p_pin text) returns boolean
language plpgsql set search_path = '' as $$
declare v_hash text;
begin
  perform cdp.throttle(p_uid);
  select value into v_hash from cdp.config where key = 'tally_pin_sha256';
  if v_hash is null then perform cdp.err('PIN_NOT_SET'); end if;
  if p_pin is not null and char_length(p_pin) between 1 and 32 and cdp.hash_token(p_pin) = lower(v_hash) then
    return true;
  end if;
  insert into cdp.attempts(user_id) values (p_uid);
  return false;
end $$;

create or replace function public.cdp_tally_unlock(p_pin text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  return cdp.pin_ok(cdp.me(), p_pin);
end $$;

create or replace function public.cdp_tally_adjust(p_seat int, p_delta int, p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not cdp.pin_ok(cdp.me(), p_pin) then return jsonb_build_object('error', 'WRONG_PIN'); end if;
  if p_seat not in (1, 2) or p_delta not in (-1, 1) then perform cdp.err('INVALID_ACTION'); end if;
  update cdp.tally set paid = greatest(paid + p_delta, 0) where seat = p_seat;
  return public.cdp_tally();
end $$;

do $$
declare f record;
begin
  revoke all on all functions in schema cdp from public, anon, authenticated;
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('cdp_tally_unlock', 'cdp_tally_adjust') loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;
