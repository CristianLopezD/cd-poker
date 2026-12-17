-- Marcador global por mano: cada mano terminada es una "partida" (ganada/perdida/empatada).
-- Fuente: cdp.hands (una fila por mano, status 'finished' se fija una sola vez bajo bloqueo de sala,
-- resultado calculado por el servidor) => no hay contador aparte que pueda duplicarse.
-- Incluye manos de salas cerradas; la mano en curso al cerrar la pierde quien cierra (regla existente).
-- No toca cdp.tally (pagadas). Aditiva: solo reemplaza la función de lectura.

create or replace function public.cdp_tally() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare w1 int; w2 int; ties int; p1 int; p2 int;
begin
  perform cdp.me();
  select count(*) filter (where result->>'winner' = '1'),
         count(*) filter (where result->>'winner' = '2'),
         count(*) filter (where result->>'winner' is null)
    into w1, w2, ties from cdp.hands where status = 'finished' and result is not null;
  select paid into p1 from cdp.tally where seat = 1;
  select paid into p2 from cdp.tally where seat = 2;
  return jsonb_build_object('played', w1 + w2 + ties, 'ties', ties, 'seats', jsonb_build_array(
    jsonb_build_object('seat', 1, 'name', cdp.seat_name(1), 'won', w1, 'lost', w2, 'ties', ties, 'played', w1 + w2 + ties, 'paid', p1),
    jsonb_build_object('seat', 2, 'name', cdp.seat_name(2), 'won', w2, 'lost', w1, 'ties', ties, 'played', w1 + w2 + ties, 'paid', p2)));
end $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'cdp_tally' loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;
