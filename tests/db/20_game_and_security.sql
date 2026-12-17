-- PIN de prueba 2468 (el real nunca está en el repositorio)
insert into cdp.config values ('tally_pin_sha256', cdp.hash_token('2468')) on conflict (key) do update set value = excluded.value;
-- Flujo de juego, reglas de apuesta, all-in, empate, idempotencia, seguridad y recuperación.
create or replace function t.u(n int) returns uuid language sql immutable as
  $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;

create or replace function t.act(p_room uuid, p_user int, p_action text, p_amount int default null) returns jsonb
language plpgsql as $$ begin
  perform t.as_user(t.u(p_user));
  return public.cdp_act(p_room, p_action, p_amount, gen_random_uuid());
end $$;

create or replace function t.try(p_room uuid, p_user int, p_action text, p_amount int default null) returns text
language plpgsql as $$ begin
  perform t.act(p_room, p_user, p_action, p_amount); return null;
exception when others then return sqlerrm; end $$;

-- Sala con A=usuario 1 (Señor) y B=usuario 2 (Delilah); ambos listos → mano 1 repartida.
create or replace function t.table(p_c1 text, p_c2 text, p_board text, p_stack1 int default 1000, p_stack2 int default 1000)
returns uuid language plpgsql as $$
declare v_room uuid; v_code text; h uuid; b text[] := string_to_array(p_board, ' ');
begin
  delete from cdp.rooms where creator = t.u(1);
  perform t.as_user(t.u(1));
  select (public.cdp_create_room('2468')->>'room_id')::uuid into v_room;
  select code into v_code from cdp.rooms where id = v_room;
  perform t.as_user(t.u(2)); perform public.cdp_join_room(v_code);
  update cdp.members set stack = p_stack1 where room_id = v_room and seat = 1;
  update cdp.members set stack = p_stack2 where room_id = v_room and seat = 2;
  perform t.as_user(t.u(1)); perform public.cdp_ready(v_room);
  perform t.as_user(t.u(2)); perform public.cdp_ready(v_room);
  select id into h from cdp.hands where room_id = v_room and status = 'active';
  -- Reparto trucado (solo en pruebas): cartas privadas y board conocidos. Mazo: quema,flop x3,quema,turn,quema,river.
  update cdp.hole_cards set cards = string_to_array(p_c1, ' ') where hand_id = h and seat = 1;
  update cdp.hole_cards set cards = string_to_array(p_c2, ' ') where hand_id = h and seat = 2;
  update cdp.hands set deck = array['Xx', b[1], b[2], b[3], 'Xx', b[4], 'Xx', b[5]] where id = h;
  return v_room;
end $$;

create or replace function t.stacks(p_room uuid) returns int[] language sql as
  $$ select array_agg(stack order by seat) from cdp.members where room_id = p_room $$;

-- ── Creación, asientos, sala llena ──
do $$
declare r jsonb; v_room uuid; v_code text; e text;
begin
  perform t.as_user(t.u(1)); r := public.cdp_create_room('2468');
  perform t.check((r->>'seat')::int = 1, 'creador ocupa asiento 1 (Señor)');
  perform t.check(length(r->>'recovery_token') = 64, 'token de recuperación entregado una vez');
  perform t.check(not exists (select 1 from cdp.members where recovery_hash = r->>'recovery_token'), 'el token no se guarda en claro');
  v_room := (r->>'room_id')::uuid; v_code := r->>'code';
  perform t.as_user(t.u(1)); r := public.cdp_join_room(v_code);
  perform t.check((r->>'seat')::int = 1 and r->>'recovery_token' is null, 'el creador no puede reclamar el asiento 2');
  perform t.as_user(t.u(2)); r := public.cdp_join_room(lower(v_code));
  perform t.check((r->>'seat')::int = 2, 'segundo usuario ocupa asiento 2 (Delilah)');
  perform t.as_user(t.u(3));
  perform t.check(t.err_of(format('select public.cdp_join_room(%L)', v_code)) = 'ROOM_FULL', 'tercer jugador: ROOM_FULL');
  perform t.check(t.err_of(format('select public.cdp_get_state(%L)', v_room)) = 'NOT_MEMBER', 'ajeno no lee el estado: NOT_MEMBER');
  perform t.check(t.err_of(format('select public.cdp_send_chat(%L, %L)', v_room, 'hola')) = 'NOT_MEMBER', 'ajeno no escribe chat');
  perform t.check(t.err_of(format('select public.cdp_get_chat(%L)', v_room)) = 'NOT_MEMBER', 'ajeno no lee chat');
  perform t.check(t.err_of(format('select public.cdp_act(%L, %L, 0, gen_random_uuid())', v_room, 'fold')) = 'NOT_MEMBER', 'ajeno no actúa');
  perform t.check(public.cdp_join_room('ZZZZZZ')->>'error' = 'ROOM_NOT_FOUND', 'código inexistente');
  perform t.as_user(t.u(1));
  perform t.check(t.err_of(format('select public.cdp_send_chat(%L, %L)', v_room, repeat('x', 1001))) = 'INVALID_MESSAGE', 'chat > 1000 rechazado');
  perform public.cdp_send_chat(v_room, 'hola Delilah');
  perform t.as_user(t.u(2));
  perform t.check(public.cdp_get_chat(v_room)->0->>'body' = 'hola Delilah' and (public.cdp_get_chat(v_room)->0->>'mine')::boolean = false, 'chat llega al otro jugador');
  perform t.check(t.err_of(format('select public.cdp_ready(%L)', v_room)) is null, 'ready sin mano activa ok');
end $$;

-- ── Permisos a nivel de rol (RLS/grants) ──
do $$ declare v_room uuid; begin
  perform t.as_user(t.u(1)); select (public.cdp_create_room('2468')->>'room_id')::uuid into v_room;
  perform set_config('t.room', v_room::text, false);
end $$;
set role authenticated;
select t.as_user(t.u(1));
select t.check(t.err_of('select * from cdp.hands') like 'permission denied%', 'authenticated no lee cdp.hands');
select t.check(t.err_of('select * from cdp.hole_cards') like 'permission denied%', 'authenticated no lee cdp.hole_cards');
select t.check(t.err_of('select * from cdp.members') like 'permission denied%', 'authenticated no lee cdp.members');
select t.check(t.err_of('update cdp.members set stack = 99999') like 'permission denied%', 'no puede cambiar stacks');
select t.check(t.err_of('insert into cdp.actions(hand_id,seat,street,action,amount,action_id) values (gen_random_uuid(),1,''x'',''x'',0,gen_random_uuid())') like 'permission denied%', 'no puede escribir acciones');
select t.check(t.err_of('insert into cdp.chat(room_id,user_id,seat,body) values (gen_random_uuid(),gen_random_uuid(),1,''x'')') like 'permission denied%', 'no escribe chat directo');
select t.check(t.err_of('insert into public.cdp_room_events(room_id) values (gen_random_uuid())') like 'permission denied%', 'no puede escribir eventos');
select t.check((select count(*) from public.cdp_room_events) >= 1, 'miembro ve su señal Realtime (RLS positiva)');
select t.as_user(t.u(9));
select t.check((select count(*) from public.cdp_room_events) = 0, 'ajeno no ve señales de otras salas (RLS negativa)');
set role anon;
select t.check(t.err_of('select public.cdp_create_room(''2468'')') like 'permission denied%', 'anon sin acceso a RPC');
select t.check(t.err_of('select * from public.cdp_room_events') like 'permission denied%', 'anon sin acceso a eventos');
reset role;

-- ── S1: fold preflop ──
do $$
declare v_room uuid := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s'); s jsonb; v_aid uuid := gen_random_uuid();
begin
  perform t.as_user(t.u(1)); s := public.cdp_get_state(v_room);
  perform t.check((s->'hand'->>'dealer')::int = 1 and (s->'hand'->>'actor')::int = 1, 'heads-up: dealer (SB) actúa primero preflop');
  perform t.check(s->'hand'->'my_cards' = '["As","Ah"]'::jsonb, 'A ve sus cartas');
  perform t.check(position('Kc' in s::text) = 0 and position('Kd' in s::text) = 0, 'el estado de A no contiene las cartas de B');
  perform t.check(position('deck' in s::text) = 0, 'el mazo no sale en el estado');
  perform t.as_user(t.u(2)); s := public.cdp_get_state(v_room);
  perform t.check(position('As' in s::text) = 0 and position('Ah' in s::text) = 0, 'el estado de B no contiene las cartas de A');
  perform t.check(t.try(v_room, 2, 'call') = 'NOT_YOUR_TURN', 'B fuera de turno: NOT_YOUR_TURN');
  perform t.check(t.try(v_room, 1, 'check') = 'INVALID_ACTION', 'check con apuesta pendiente: INVALID_ACTION');
  perform t.check(t.try(v_room, 1, 'bet', 40) = 'INVALID_ACTION', 'bet con apuesta en la calle: INVALID_ACTION');
  perform t.check(t.try(v_room, 1, 'raise', 15) = 'INVALID_ACTION', 'raise bajo el mínimo (20): INVALID_ACTION');
  perform t.check(t.try(v_room, 1, 'raise', 5000) = 'INSUFFICIENT_STACK', 'raise por encima del stack: INSUFFICIENT_STACK');
  perform t.as_user(t.u(1)); perform public.cdp_act(v_room, 'fold', null, v_aid);
  perform public.cdp_act(v_room, 'fold', null, v_aid);   -- reintento idempotente (no falla ni duplica)
  perform t.check(t.stacks(v_room) = array[995, 1005], 'fold: B gana 15 (ciegas), A pierde 5');
  perform t.check((select count(*) from cdp.actions) >= 1 and (select count(*) from cdp.actions where action_id = v_aid) = 1, 'acción idempotente registrada una vez');
  perform t.check(t.try(v_room, 2, 'check') = 'HAND_NOT_READY', 'sin mano activa: HAND_NOT_READY');
  perform t.check(position('"cards"' in (public.cdp_get_state(v_room)->'hand'->'result')::text) = 0, 'fold no revela cartas');
  -- Mano 2: dealer pasa a Delilah (seat 2). Check-down hasta showdown.
  perform t.as_user(t.u(1)); perform public.cdp_ready(v_room); perform t.as_user(t.u(2)); perform public.cdp_ready(v_room);
  declare h uuid; begin
    select id into h from cdp.hands where room_id = v_room and status = 'active';
    update cdp.hole_cards set cards = '{Qc,Qd}' where hand_id = h and seat = 1;
    update cdp.hole_cards set cards = '{Ac,Ad}' where hand_id = h and seat = 2;
    update cdp.hands set deck = array['Xx','2c','7d','9h','Xx','Jc','Xx','3s'] where id = h;
  end;
  perform t.check((public.cdp_get_state(v_room)->'hand'->>'dealer')::int = 2, 'el botón alterna: dealer = Delilah');
  perform t.act(v_room, 2, 'call'); perform t.act(v_room, 1, 'check');
  perform t.check((public.cdp_get_state(v_room)->'hand'->>'street') = 'flop' and (public.cdp_get_state(v_room)->'hand'->>'actor')::int = 1, 'postflop actúa primero el no-dealer');
  perform t.act(v_room, 1, 'check'); perform t.act(v_room, 2, 'check');
  perform t.act(v_room, 1, 'check'); perform t.act(v_room, 2, 'check');
  perform t.act(v_room, 1, 'check'); s := t.act(v_room, 2, 'check');
  perform t.check(s->'hand'->>'status' = 'finished' and s->'hand'->'result'->>'type' = 'showdown', 'check-down llega a showdown');
  perform t.check((s->'hand'->'result'->>'winner')::int = 2 and s->'hand'->'result'->'names'->>'2' = 'Pareja', 'gana Delilah con pareja de ases');
  perform t.check(s->'hand'->'result'->'cards'->'1' = '["Qc","Qd"]'::jsonb, 'showdown revela cartas de ambos');
  perform t.check(t.stacks(v_room) = array[985, 1015], 'stacks tras showdown (995-10, 1005+10)');
  perform t.check((select sum(x) from unnest(t.stacks(v_room)) x) = 2000, 'conservación de fichas');
  -- Ranking e historial desde manos reales
  declare rk jsonb := public.cdp_get_ranking(v_room); hs jsonb := public.cdp_get_history(v_room);
  begin
    perform t.check((rk->0->>'played')::int = 2 and (rk->0->>'lost')::int = 2 and (rk->1->>'won')::int = 2, 'ranking: 2 manos, Delilah ganó ambas');
    perform t.check((rk->1->>'chips_net')::int = 15 and (rk->0->>'chips_net')::int = -15, 'ranking: fichas netas');
    perform t.check(jsonb_array_length(hs) = 2 and (hs->0->>'hand_no')::int = 2, 'historial: 2 manos, la más reciente primero');
    perform t.check(jsonb_array_length(hs->0->'actions') = 8, 'historial: acciones registradas');
    perform t.check(jsonb_array_length(public.cdp_get_history(v_room, 20, 2)) = 1, 'historial: paginación por hand_no');
  end;
end $$;

-- ── S2: apuestas postflop, mínimos, raise, call ──
do $$
declare v_room uuid := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s'); s jsonb;
begin
  perform t.act(v_room, 1, 'call'); perform t.act(v_room, 2, 'check');
  perform t.check(t.try(v_room, 2, 'bet', 5) = 'INVALID_ACTION', 'bet bajo la ciega grande rechazado');
  perform t.check(t.try(v_room, 2, 'raise', 40) = 'INVALID_ACTION', 'raise sin apuesta previa rechazado');
  perform t.check(t.try(v_room, 2, 'call') = 'INVALID_ACTION', 'call sin nada que igualar rechazado');
  perform t.act(v_room, 2, 'bet', 30);
  perform t.check(t.try(v_room, 1, 'raise', 50) = 'INVALID_ACTION', 'raise 50 < mínimo 60 rechazado');
  s := t.act(v_room, 1, 'raise', 80);
  perform t.check((s->'hand'->>'min_raise')::int = 50 and (s->'hand'->>'actor')::int = 2, 'raise actualiza min_raise y turno');
  perform t.check((s->'hand'->>'pot')::int = 20 + 30 + 80, 'bote consistente');
  s := t.act(v_room, 2, 'call');
  perform t.check(s->'hand'->>'street' = 'turn' and (s->'hand'->>'pot')::int = 180, 'call cierra la calle y pasa al turn');
  perform t.check(jsonb_array_length(s->'hand'->'board') = 4, 'turn: 4 cartas comunitarias');
  perform t.act(v_room, 2, 'check'); perform t.act(v_room, 1, 'check');
  perform t.act(v_room, 2, 'check'); s := t.act(v_room, 1, 'check');
  perform t.check((s->'hand'->'result'->>'winner')::int = 1 and (s->'hand'->'result'->>'pot')::int = 180, 'A gana bote de 180 con ases');
  perform t.check(t.stacks(v_room) = array[1090, 910], 'stacks finales correctos');
end $$;

-- ── S3: all-in desigual con fichas no igualadas devueltas ──
do $$
declare v_room uuid := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s', 1000, 300); s jsonb;
begin
  s := t.act(v_room, 1, 'allin');
  perform t.check(jsonb_typeof(s->'hand'->'legal') = 'null' and (s->'hand'->>'actor')::int = 2, 'A all-in; turno de B');
  perform t.check(t.try(v_room, 2, 'raise', 300) in ('INVALID_ACTION', 'INSUFFICIENT_STACK'), 'B no puede subir sobre un all-in');
  s := t.act(v_room, 2, 'allin');
  perform t.check(s->'hand'->>'status' = 'finished' and jsonb_array_length(s->'hand'->'board') = 5, 'all-in: se completan las calles solas');
  perform t.check((s->'hand'->'result'->>'pot')::int = 600 and (s->'hand'->'result'->'refund'->>'amount')::int = 700, 'bote 600 y 700 no igualados devueltos');
  perform t.check(t.stacks(v_room) = array[1300, 0], 'A gana (ases) 600 + 700 devueltos; B a 0');
  perform t.check((public.cdp_get_state(v_room)->>'game_over')::boolean, 'partida terminada (stack agotado)');
  perform t.as_user(t.u(1));
  perform t.check(t.err_of(format('select public.cdp_ready(%L)', v_room)) = 'GAME_OVER', 'no se inicia mano con stack 0');
  s := public.cdp_new_game(v_room);
  perform t.check(t.stacks(v_room) = array[1000, 1000], 'nueva partida reinicia stacks');
  perform t.check(t.err_of(format('select public.cdp_new_game(%L)', v_room)) = 'INVALID_ACTION', 'nueva partida solo si hay stack agotado');
end $$;

-- ── S4: all-in corto contra apuesta mayor y B gana ──
do $$
declare v_room uuid := t.table('As Ah', 'Kc Kd', '2c 7d 9h Kh 3s', 1000, 300); s jsonb;
begin
  s := t.act(v_room, 1, 'raise', 1000);       -- A sube a 1000 (all-in)
  s := t.act(v_room, 2, 'call');              -- B iguala con sus 300
  perform t.check(s->'hand'->>'status' = 'finished' and (s->'hand'->'result'->>'winner')::int = 2, 'B gana con trío de reyes');
  perform t.check(t.stacks(v_room) = array[700, 600], 'devolución de 700 a A, bote 600 a B');
end $$;

-- ── S5: empate (board play) ──
do $$
declare v_room uuid := t.table('2h 3d', '4h 5d', 'As Ks Qs Js Ts'); s jsonb;
begin
  s := t.act(v_room, 1, 'allin'); s := t.act(v_room, 2, 'call');
  perform t.check((s->'hand'->'result'->>'winner') is null and s->'hand'->'result'->'names'->>'1' = 'Escalera real', 'empate real con escalera real en el board');
  perform t.check(t.stacks(v_room) = array[1000, 1000], 'empate: el bote se divide');
  perform t.check(((public.cdp_get_ranking(v_room))->0->>'ties')::int = 1, 'ranking cuenta el empate');
end $$;

-- ── S6: cerrar sala con mano activa y recuperación de asiento ──
do $$
declare v_room uuid; r jsonb; v_code text; tok text; tok2 text; e text;
begin
  perform t.as_user(t.u(1)); r := public.cdp_create_room('2468'); v_room := (r->>'room_id')::uuid; v_code := r->>'code'; tok := r->>'recovery_token';
  perform t.as_user(t.u(2)); perform public.cdp_join_room(v_code);
  perform t.as_user(t.u(7));
  perform t.check(public.cdp_recover_seat(v_code, 1, repeat('0', 64))->>'error' = 'RECOVERY_FAILED', 'token falso no recupera asiento');
  perform t.check(public.cdp_recover_seat(v_code, 2, tok)->>'error' = 'RECOVERY_FAILED', 'token de otro asiento no sirve');
  r := public.cdp_recover_seat(v_code, 1, tok); tok2 := r->>'recovery_token';
  perform t.check((r->>'seat')::int = 1 and tok2 <> tok, 'recuperación con token válido y rotación');
  perform t.check(public.cdp_get_state(v_room)->>'me' = '1', 'nuevo dispositivo tiene el asiento 1');
  perform t.as_user(t.u(1));
  perform t.check(t.err_of(format('select public.cdp_get_state(%L)', v_room)) = 'NOT_MEMBER', 'el dispositivo anterior pierde el asiento');
  perform t.as_user(t.u(8));
  perform t.check(public.cdp_recover_seat(v_code, 1, tok)->>'error' = 'RECOVERY_FAILED', 'token antiguo ya no sirve');
  perform t.as_user(t.u(7)); perform public.cdp_ready(v_room);
  perform t.as_user(t.u(2)); perform public.cdp_ready(v_room);
  perform t.as_user(t.u(7)); perform public.cdp_close_room(v_room);
  perform t.check((public.cdp_get_state(v_room)->'room'->>'status') = 'closed' and (public.cdp_get_state(v_room)->'hand'->>'status') = 'finished', 'cerrar sala finaliza la mano');
  perform t.check(jsonb_array_length(public.cdp_my_rooms()) = 0, 'sala cerrada no aparece en el lobby');
  perform t.as_user(t.u(2));
  perform t.check(t.err_of(format('select public.cdp_ready(%L)', v_room)) = 'ROOM_CLOSED', 'sala cerrada no admite manos');
end $$;

select 'TODAS LAS PRUEBAS PASARON' as resultado;
