-- Marcador global: partidas ganadas reales + contador manual de pagadas.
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
  -- Pagadas: +1, +1, -1, nunca por debajo de 0
  perform t.as_user(t.u(2));
  s := public.cdp_tally_adjust(1, 1); s := public.cdp_tally_adjust(1, 1); s := public.cdp_tally_adjust(1, -1);
  perform t.check((s->'seats'->0->>'paid')::int = (b->'seats'->0->>'paid')::int + 1 and (s->'seats'->1->>'paid')::int = (b->'seats'->1->>'paid')::int, 'pagadas: +1 +1 -1 solo afecta al jugador elegido');
  s := public.cdp_tally_adjust(2, -1); s := public.cdp_tally_adjust(2, -1); s := public.cdp_tally_adjust(2, -1);
  perform t.check((s->'seats'->1->>'paid')::int = 0, 'pagadas: no baja de 0');
  perform t.check(t.err_of('select public.cdp_tally_adjust(3, 1)') = 'INVALID_ACTION', 'pagadas: asiento inválido rechazado');
  perform t.check(t.err_of('select public.cdp_tally_adjust(1, 50)') = 'INVALID_ACTION', 'pagadas: solo pasos de ±1');
end $$;
set role anon;
select t.check(t.err_of('select public.cdp_tally()') like 'permission denied%', 'tally: anon sin acceso');
select t.check(t.err_of('select public.cdp_tally_adjust(1, 1)') like 'permission denied%', 'tally_adjust: anon sin acceso');
reset role;
set role authenticated;
select t.as_user(t.u(1));
select t.check(t.err_of('select * from cdp.tally') like 'permission denied%', 'tally: tabla no legible ni editable directamente');
select t.check(t.err_of('update cdp.tally set paid = 99') like 'permission denied%', 'tally: no se puede escribir directo');
reset role;
select 'MARCADOR OK' as resultado;
