-- Marcador global: partidas ganadas reales + contador manual de pagadas.
-- PIN de prueba 2468 (el real nunca está en el repositorio)
insert into cdp.config values ('tally_pin_sha256', cdp.hash_token('2468')) on conflict (key) do update set value = excluded.value;
do $$
declare b jsonb; a jsonb; v_room uuid; s jsonb;
begin
  perform t.as_user(t.u(1)); b := public.cdp_tally();
  -- Partida A: Señor gana (Delilah queda en 0)
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s', 1000, 300);
  perform t.act(v_room, 1, 'allin'); perform t.act(v_room, 2, 'call');
  perform t.as_user(t.u(1)); a := public.cdp_tally();
  perform t.check((a->>'played')::int = (b->>'played')::int + 1, 'tally: partida terminada suma a jugadas');
  perform t.check((a->'seats'->0->>'won')::int = (b->'seats'->0->>'won')::int + 1 and (a->'seats'->1->>'lost')::int = (b->'seats'->1->>'lost')::int + 1, 'tally: gana Señor, pierde Delilah');
  -- Partida B: Delilah gana
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Kh 3s', 300, 1000);
  perform t.act(v_room, 1, 'allin'); perform t.act(v_room, 2, 'call');
  perform t.as_user(t.u(1)); b := public.cdp_tally();
  perform t.check((b->'seats'->1->>'won')::int = (a->'seats'->1->>'won')::int + 1, 'tally: gana Delilah');
  -- Una mano suelta (sin bancarrota) no cuenta
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s');
  perform t.as_user(t.u(1)); b := public.cdp_tally();   -- baseline tras crear la mesa (t.table borra salas previas)
  perform t.act(v_room, 1, 'fold');
  perform t.as_user(t.u(1)); a := public.cdp_tally();
  perform t.check((a->>'played')::int = (b->>'played')::int, 'tally: una mano suelta no es una partida');
  -- Pagadas con PIN: +1, +1, -1, nunca por debajo de 0
  perform t.as_user(t.u(2));
  s := public.cdp_tally_adjust(1, 1, '2468'); s := public.cdp_tally_adjust(1, 1, '2468'); s := public.cdp_tally_adjust(1, -1, '2468');
  perform t.check((s->'seats'->0->>'paid')::int = (b->'seats'->0->>'paid')::int + 1 and (s->'seats'->1->>'paid')::int = (b->'seats'->1->>'paid')::int, 'pagadas: +1 +1 -1 solo afecta al jugador elegido');
  s := public.cdp_tally_adjust(2, -1, '2468'); s := public.cdp_tally_adjust(2, -1, '2468'); s := public.cdp_tally_adjust(2, -1, '2468');
  perform t.check((s->'seats'->1->>'paid')::int = 0, 'pagadas: no baja de 0');
  perform t.check(t.err_of('select public.cdp_tally_adjust(3, 1, ''2468'')') = 'INVALID_ACTION', 'pagadas: asiento inválido rechazado');
  perform t.check(t.err_of('select public.cdp_tally_adjust(1, 50, ''2468'')') = 'INVALID_ACTION', 'pagadas: solo pasos de ±1');
  -- PIN
  perform t.as_user(t.u(30));
  perform t.check(public.cdp_tally_unlock('2468') is true, 'PIN correcto desbloquea');
  perform t.check(public.cdp_tally_unlock('1452') is false and public.cdp_tally_unlock('') is false and public.cdp_tally_unlock(null) is false, 'PIN incorrecto/vacío/nulo no desbloquea');
  perform t.check(public.cdp_tally_adjust(1, 1, '0000')->>'error' = 'WRONG_PIN', 'ajuste con PIN incorrecto rechazado');
  perform t.check(public.cdp_tally_adjust(1, 1, null)->>'error' = 'WRONG_PIN', 'ajuste sin PIN rechazado');
  perform t.check(((public.cdp_tally()->'seats'->0->>'paid')::int) = (s->'seats'->0->>'paid')::int, 'el contador no cambió con PIN incorrecto');
  perform t.check(t.err_of('select public.cdp_tally_adjust(1, 1)') like '%does not exist%', 'la versión sin PIN ya no existe');
  perform t.check(t.err_of('select public.cdp_tally_unlock(''9999'')') is null, 'intento 5 aún permitido');
  perform public.cdp_tally_unlock('1'); perform public.cdp_tally_unlock('2'); perform public.cdp_tally_unlock('3'); perform public.cdp_tally_unlock('4');
  perform t.check(t.err_of('select public.cdp_tally_unlock(''2468'')') = 'TOO_MANY_ATTEMPTS', 'tras 10 fallos, ni el PIN correcto pasa (anti fuerza bruta)');
  -- Sin hash configurado, nadie puede cambiar nada
  delete from cdp.config where key = 'tally_pin_sha256';
  perform t.as_user(t.u(31));
  perform t.check(t.err_of('select public.cdp_tally_adjust(1, 1, ''2468'')') = 'PIN_NOT_SET', 'sin PIN configurado todo se rechaza');
  insert into cdp.config values ('tally_pin_sha256', cdp.hash_token('2468'));
end $$;
set role anon;
select t.check(t.err_of('select public.cdp_tally()') like 'permission denied%', 'tally: anon sin acceso');
select t.check(t.err_of('select public.cdp_tally_adjust(1, 1, ''2468'')') like 'permission denied%', 'tally_adjust: anon sin acceso');
select t.check(t.err_of('select public.cdp_tally_unlock(''2468'')') like 'permission denied%', 'tally_unlock: anon sin acceso');
reset role;
set role authenticated;
select t.as_user(t.u(1));
select t.check(t.err_of('select * from cdp.tally') like 'permission denied%', 'tally: tabla no legible ni editable directamente');
select t.check(t.err_of('select * from cdp.config') like 'permission denied%', 'el hash del PIN no es legible desde la API');
select t.check(t.err_of('update cdp.tally set paid = 99') like 'permission denied%', 'tally: no se puede escribir directo');
reset role;
select 'MARCADOR OK' as resultado;
