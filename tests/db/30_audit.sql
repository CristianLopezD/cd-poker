-- Pruebas de auditoría (fase 2): permisos, motor heads-up, repartos sin duplicados, anti fuerza bruta.

-- ── Permisos y configuración de funciones ──
select t.check(not exists (
  select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where p.prosecdef and n.nspname in ('public', 'cdp')
    and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%')),
  'toda función SECURITY DEFINER fija search_path');
select t.check(not exists (
  select 1 from information_schema.routine_privileges
  where routine_schema = 'public' and routine_name like 'cdp\_%' and grantee in ('anon', 'PUBLIC')),
  'ninguna RPC cdp_* es ejecutable por anon/PUBLIC');
select t.check(not exists (
  select 1 from information_schema.routine_privileges
  where routine_schema = 'cdp' and grantee in ('anon', 'authenticated', 'PUBLIC')),
  'ninguna función interna cdp.* es ejecutable por clientes');
select t.check(not exists (
  select 1 from information_schema.table_privileges
  where table_schema = 'cdp' and grantee in ('anon', 'authenticated', 'PUBLIC')),
  'ninguna tabla cdp.* tiene grants para clientes');
select t.check((select bool_and(relrowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'cdp' and c.relkind = 'r'), 'RLS activado en todas las tablas cdp');
select t.check(not exists (
  select 1 from information_schema.table_privileges
  where table_schema = 'public' and table_name = 'cdp_room_events' and grantee in ('anon', 'PUBLIC')
     or (table_schema = 'public' and table_name = 'cdp_room_events' and grantee = 'authenticated' and privilege_type <> 'SELECT')),
  'cdp_room_events: authenticated solo SELECT, anon nada');
-- Con rol real: las funciones internas y secuencias no son alcanzables
set role authenticated;
select t.as_user(t.u(1));
select t.check(t.err_of('select cdp.me()') like 'permission denied%', 'authenticated no ejecuta cdp.me()');
select t.check(t.err_of('select cdp.new_deck()') like 'permission denied%', 'authenticated no puede pedir un mazo');
select t.check(t.err_of('select cdp.settle(gen_random_uuid(), 1)') like 'permission denied%', 'authenticated no puede liquidar manos');
reset role;

-- ── Reparto: 40 manos sin trucar, sin cartas duplicadas, fichas conservadas ──
create or replace function t.autoplay(p_room uuid) returns void language plpgsql as $$
declare s jsonb; n int := 0; a int;
begin
  loop
    select actor into a from cdp.hands where room_id = p_room and status = 'active';
    exit when a is null;
    n := n + 1; if n > 30 then raise exception 'bucle de acciones'; end if;
    perform t.as_user(t.u(a)); s := public.cdp_get_state(p_room);
    perform t.act(p_room, a, case when (s->'hand'->'legal'->>'can_call')::boolean then 'call' else 'check' end);
  end loop;
end $$;

do $$
declare v_room uuid; v_code text; i int; h record; hole text[]; allc text[]; bad int := 0; total int;
begin
  for i in 1..40 loop
    delete from cdp.rooms where creator = t.u(1);
    perform t.as_user(t.u(1)); select (public.cdp_create_room('2468')->>'room_id')::uuid into v_room;
    select code into v_code from cdp.rooms where id = v_room;
    perform t.as_user(t.u(2)); perform public.cdp_join_room(v_code);
    perform t.as_user(t.u(1)); perform public.cdp_ready(v_room);
    perform t.as_user(t.u(2)); perform public.cdp_ready(v_room);
    select * into h from cdp.hands where room_id = v_room;
    select array_agg(c) into hole from (select unnest(cards) c from cdp.hole_cards where hand_id = h.id) x;
    allc := hole || h.deck;
    if array_length(allc, 1) <> 52 or (select count(distinct x) from unnest(allc) x) <> 52 then bad := bad + 1; end if;
    perform t.autoplay(v_room);
    select * into h from cdp.hands where room_id = v_room;
    select array_agg(c) into hole from (select unnest(cards) c from cdp.hole_cards where hand_id = h.id) x;
    allc := hole || h.board;
    if array_length(h.board, 1) <> 5 or (select count(distinct x) from unnest(allc) x) <> 9 then bad := bad + 1; end if;
    select sum(x) into total from unnest(t.stacks(v_room)) x;
    if total <> 2000 or h.status <> 'finished' then bad := bad + 1; end if;
  end loop;
  perform t.check(bad = 0, '40 manos: 52 cartas únicas al repartir, 9 cartas distintas al final, fichas conservadas');
end $$;

-- ── Reglas heads-up adicionales ──
do $$
declare v_room uuid; s jsonb;
begin
  -- re-subida mínima: raise a 30 (incremento 20) → el mínimo siguiente es 50
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s');
  perform t.act(v_room, 1, 'raise', 30);
  perform t.check(t.try(v_room, 2, 'raise', 40) = 'INVALID_ACTION', 're-subida a 40 (<50) rechazada');
  s := t.act(v_room, 2, 'raise', 50);
  perform t.check((s->'hand'->>'min_raise')::int = 20 and (s->'hand'->'legal') is not distinct from 'null'::jsonb, 're-subida a 50 válida; turno de A');
  perform t.check(t.try(v_room, 1, 'raise', 60) = 'INVALID_ACTION', 'A: subir a 60 (<70) rechazado');
  s := t.act(v_room, 1, 'call');
  perform t.check(s->'hand'->>'street' = 'flop' and (s->'hand'->>'pot')::int = 100, 'tras igualar pasa al flop con bote 100');

  -- Ciega grande corta all-in: B (stack 7) paga 7; A (dealer) completa y va a showdown
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s', 1000, 7);
  s := public.cdp_get_state(v_room);
  perform t.check((s->'hand'->>'actor')::int = 1 and (s->'hand'->>'pot')::int = 12, 'ciega grande corta: B pone 7 all-in');
  s := t.act(v_room, 1, 'call');
  perform t.check(s->'hand'->>'status' = 'finished' and (s->'hand'->'result'->>'pot')::int = 14 and t.stacks(v_room) = array[1007, 0], 'BB corto: bote 14, gana A, sin errores');

  -- Small blind corta all-in (dealer con 3 fichas)
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s', 3, 1000);
  s := public.cdp_get_state(v_room);
  perform t.check(s->'hand'->>'status' = 'finished' and (s->'hand'->'result'->'refund'->>'amount')::int = 7, 'SB corto all-in: resuelto al instante, B recupera 7');
  perform t.check((select sum(x) from unnest(t.stacks(v_room)) x) = 1003, 'fichas conservadas con SB corto');

  -- All-in corto postflop (< ciega grande): el rival solo puede igualar o retirarse
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s', 1000, 12);
  perform t.act(v_room, 1, 'call'); perform t.act(v_room, 2, 'check');       -- flop, B conserva 2 fichas
  s := t.act(v_room, 2, 'allin');
  perform t.check((s->'hand'->>'actor')::int = 1 and (s->'hand'->>'street') = 'flop', 'B all-in por 2 (<BB): A decide');
  perform t.check(t.try(v_room, 1, 'raise', 100) = 'INVALID_ACTION', 'A no puede subir sobre un all-in');
  s := t.act(v_room, 1, 'call');
  perform t.check(s->'hand'->>'status' = 'finished' and jsonb_array_length(s->'hand'->'board') = 5, 'tras igualar se completan turn y river');

  -- Doble envío del mismo action_id: una sola ejecución
  v_room := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s');
  declare aid uuid := gen_random_uuid(); n0 int;
  begin
    perform t.as_user(t.u(1));
    perform public.cdp_act(v_room, 'call', null, aid);
    perform public.cdp_act(v_room, 'call', null, aid);
    perform public.cdp_act(v_room, 'call', null, aid);
    perform t.check((select count(*) from cdp.actions where action_id = aid) = 1 and t.stacks(v_room) = array[990, 990], 'triple envío del mismo action_id = una sola igualación');
  end;

end $$;

-- Mismo action_id en dos salas distintas: ambas acciones se ejecutan
do $$
declare ra uuid; rb uuid; aid uuid := gen_random_uuid(); ca int; cb int;
begin
  ra := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s');
  perform t.as_user(t.u(1)); perform public.cdp_act(ra, 'call', null, aid);
  -- segunda sala con otros usuarios (3 y 4)
  declare r jsonb; code text; begin
    perform t.as_user(t.u(3)); r := public.cdp_create_room('2468'); rb := (r->>'room_id')::uuid; code := r->>'code';
    perform t.as_user(t.u(4)); perform public.cdp_join_room(code);
    perform t.as_user(t.u(3)); perform public.cdp_ready(rb);
    perform t.as_user(t.u(4)); perform public.cdp_ready(rb);
    perform t.as_user(t.u(3)); perform public.cdp_act(rb, 'call', null, aid);
  end;
  select count(*) into ca from cdp.actions where action_id = aid;
  perform t.check(ca = 2, 'action_id repetido en otra sala/mano no provoca colisión');
end $$;

-- ── Anti fuerza bruta ──
do $$
declare i int; e text;
begin
  perform t.as_user(t.u(20));
  for i in 1..10 loop perform t.check(public.cdp_join_room('AAAAA' || i)->>'error' = 'ROOM_NOT_FOUND', 'intento fallido ' || i); end loop;
  perform t.check(t.err_of('select public.cdp_join_room(''BBBBBB'')') = 'TOO_MANY_ATTEMPTS', 'intento 11 bloqueado: TOO_MANY_ATTEMPTS');
  perform t.check(t.err_of('select public.cdp_recover_seat(''BBBBBB'', 1, ''x'')') = 'TOO_MANY_ATTEMPTS', 'la recuperación comparte el límite');
  perform t.as_user(t.u(21));
  perform t.check(public.cdp_join_room('BBBBBB')->>'error' = 'ROOM_NOT_FOUND', 'otro usuario no está bloqueado');
end $$;

-- ── Sala cerrada ──
do $$
declare v_room uuid := t.table('As Ah', 'Kc Kd', '2c 7d 9h Jc 3s');
begin
  perform t.as_user(t.u(1)); perform public.cdp_close_room(v_room);
  perform t.check(t.err_of(format('select public.cdp_send_chat(%L, %L)', v_room, 'hola')) = 'ROOM_CLOSED', 'chat en sala cerrada rechazado');
  perform t.check(t.err_of(format('select public.cdp_new_game(%L)', v_room)) = 'ROOM_CLOSED', 'nueva partida en sala cerrada rechazada');
  perform t.check(t.try(v_room, 2, 'check') = 'HAND_NOT_READY', 'no se actúa en sala cerrada');
  perform t.check(t.stacks(v_room) = array[990, 1010] or t.stacks(v_room) = array[995, 1005] or (select sum(x) from unnest(t.stacks(v_room)) x) = 2000, 'cierre conserva las fichas');
end $$;

-- ── Códigos de sala ──
select t.check((select bool_and(cdp.gen_code() ~ '^[A-HJ-NP-Z2-9]{6}$') from generate_series(1, 200)), '200 códigos con formato válido (sin 0,O,1,I)');
select t.check((select count(distinct cdp.gen_code()) from generate_series(1, 200)) > 195, 'códigos con entropía (≥195 distintos de 200)');

select 'AUDITORÍA SQL OK' as resultado;
