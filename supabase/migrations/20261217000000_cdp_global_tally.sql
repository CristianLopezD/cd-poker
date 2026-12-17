-- Marcador global: partidas ganadas (calculadas de partidas reales terminadas) + contador manual de "pagadas".
-- Aditivo e idempotente. Requiere la migración 20261216000000.

create table if not exists cdp.tally (
  seat int primary key check (seat in (1,2)),
  paid int not null default 0 check (paid >= 0)
);
alter table cdp.tally enable row level security;
revoke all on cdp.tally from public, anon, authenticated;
insert into cdp.tally(seat) values (1), (2) on conflict do nothing;

-- Una partida termina cuando la última mano deja a un jugador sin fichas; gana el que conserva fichas.
create or replace function public.cdp_tally() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare won1 int; won2 int; p1 int; p2 int;
begin
  perform cdp.me();
  with last as (
    select distinct on (room_id, game_no)
      stack_start[1] + (result->'net'->>'1')::int as f1,
      stack_start[2] + (result->'net'->>'2')::int as f2
    from cdp.hands where status = 'finished' and result is not null
    order by room_id, game_no, hand_no desc)
  select count(*) filter (where f1 > 0 and f2 = 0), count(*) filter (where f2 > 0 and f1 = 0)
    into won1, won2 from last;
  select paid into p1 from cdp.tally where seat = 1;
  select paid into p2 from cdp.tally where seat = 2;
  return jsonb_build_object('played', won1 + won2, 'seats', jsonb_build_array(
    jsonb_build_object('seat', 1, 'name', cdp.seat_name(1), 'won', won1, 'lost', won2, 'paid', p1),
    jsonb_build_object('seat', 2, 'name', cdp.seat_name(2), 'won', won2, 'lost', won1, 'paid', p2)));
end $$;

-- Ajuste manual del contador de pagadas de un jugador (+1 / -1). Nunca baja de 0.
create or replace function public.cdp_tally_adjust(p_seat int, p_delta int) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform cdp.me();
  if p_seat not in (1, 2) or p_delta not in (-1, 1) then perform cdp.err('INVALID_ACTION'); end if;
  update cdp.tally set paid = greatest(paid + p_delta, 0) where seat = p_seat;
  return public.cdp_tally();
end $$;

do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname in ('cdp_tally', 'cdp_tally_adjust') loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;
