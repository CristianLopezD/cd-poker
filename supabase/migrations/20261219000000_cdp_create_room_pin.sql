-- Crear una mesa exige el mismo PIN que el contador de pagadas (cdp.config.tally_pin_sha256).
-- Requiere 20261218000000 (cdp.pin_ok). Idempotente.

-- La versión sin PIN debe desaparecer: si no, cualquiera podría seguir creando mesas.
drop function if exists public.cdp_create_room();

create or replace function public.cdp_create_room(p_pin text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); v_room uuid; v_code text; v_token text := cdp.gen_token(); n int; tries int := 0; ss int := 1000;
begin
  if not cdp.pin_ok(u, p_pin) then return jsonb_build_object('error', 'WRONG_PIN'); end if;  -- como valor, para conservar el intento fallido
  select count(*) into n from cdp.rooms r join cdp.members m on m.room_id = r.id
    where r.status = 'open' and m.user_id = u;
  if n >= 5 then perform cdp.err('TOO_MANY_ROOMS'); end if;
  loop
    v_code := cdp.gen_code(); tries := tries + 1;
    begin
      insert into cdp.rooms(code, creator, start_stack) values (v_code, u, ss) returning id into v_room;
      exit;
    exception when unique_violation then
      if tries > 10 then perform cdp.err('CODE_GENERATION_FAILED'); end if;
    end;
  end loop;
  insert into cdp.members(room_id, seat, user_id, recovery_hash, stack)
    values (v_room, 1, u, cdp.hash_token(v_token), ss);
  perform cdp.touch(v_room);
  return jsonb_build_object('room_id', v_room, 'code', v_code, 'seat', 1, 'recovery_token', v_token);
end $$;

do $$
declare f record;
begin
  revoke all on all functions in schema cdp from public, anon, authenticated;
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'cdp_create_room' loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;
