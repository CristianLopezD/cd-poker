-- S&D Poker — motor Texas Hold'em heads-up (aditivo, no destructivo)
-- Esquema privado `cdp` (no expuesto por la API) + RPC públicas `cdp_*`.
-- No toca las tablas/RPC heredadas (players, poker_rooms, room_members, games, ...).
-- Idempotente: se puede ejecutar varias veces.

create schema if not exists cdp;
revoke all on schema cdp from public, anon, authenticated;

-- ───────────────────────── TABLAS ─────────────────────────
create table if not exists cdp.rooms (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  status text not null default 'open' check (status in ('open','closed')),
  creator uuid not null,
  sb int not null default 5,
  bb int not null default 10,
  start_stack int not null default 1000,
  game_no int not null default 1,
  hand_counter int not null default 0,
  created_at timestamptz not null default now(),
  closed_at timestamptz
);

create table if not exists cdp.members (
  room_id uuid not null references cdp.rooms(id) on delete cascade,
  seat int not null check (seat in (1,2)),
  user_id uuid not null,
  recovery_hash text not null,           -- sha256 del token; el token nunca se guarda
  stack int not null check (stack >= 0),
  ready boolean not null default false,
  joined_at timestamptz not null default now(),
  primary key (room_id, seat),
  unique (room_id, user_id)
);

create table if not exists cdp.hands (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references cdp.rooms(id) on delete cascade,
  hand_no int not null,
  game_no int not null,
  dealer_seat int not null check (dealer_seat in (1,2)),
  street text not null default 'preflop' check (street in ('preflop','flop','turn','river','showdown')),
  status text not null default 'active' check (status in ('active','finished')),
  board text[] not null default '{}',
  deck text[] not null,                  -- privado: nunca sale de cdp
  bets int[] not null,                   -- apuesta de la calle por asiento
  total int[] not null,                  -- aportado a la mano por asiento
  stack_start int[] not null,
  acted boolean[] not null,
  actor int,
  min_raise int not null,
  result jsonb,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  unique (room_id, hand_no)
);
create unique index if not exists cdp_one_active_hand on cdp.hands(room_id) where status = 'active';

create table if not exists cdp.hole_cards (
  hand_id uuid not null references cdp.hands(id) on delete cascade,
  seat int not null check (seat in (1,2)),
  cards text[] not null,
  primary key (hand_id, seat)
);

create table if not exists cdp.actions (
  id bigserial primary key,
  hand_id uuid not null references cdp.hands(id) on delete cascade,
  seat int not null,
  street text not null,
  action text not null,
  amount int not null,
  action_id uuid not null,               -- idempotencia (única por mano)
  created_at timestamptz not null default now(),
  unique (hand_id, action_id)
);

create table if not exists cdp.chat (
  id bigserial primary key,
  room_id uuid not null references cdp.rooms(id) on delete cascade,
  user_id uuid not null,
  seat int not null,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now()
);
create index if not exists cdp_chat_room on cdp.chat(room_id, id);

create table if not exists cdp.attempts (
  id bigserial primary key,
  user_id uuid not null,
  at timestamptz not null default now()
);
create index if not exists cdp_attempts_user on cdp.attempts(user_id, at);
alter table cdp.attempts enable row level security;

alter table cdp.rooms enable row level security;
alter table cdp.members enable row level security;
alter table cdp.hands enable row level security;
alter table cdp.hole_cards enable row level security;
alter table cdp.actions enable row level security;
alter table cdp.chat enable row level security;
-- Sin políticas ni grants: solo las funciones SECURITY DEFINER acceden.

-- Señal Realtime: solo room_id + contador. Nunca contiene datos de juego.
create table if not exists public.cdp_room_events (
  room_id uuid primary key references cdp.rooms(id) on delete cascade,
  version bigint not null default 0,
  updated_at timestamptz not null default now()
);
alter table public.cdp_room_events enable row level security;
revoke all on public.cdp_room_events from public, anon, authenticated;
grant select on public.cdp_room_events to authenticated;

create or replace function public.cdp_is_member(p_room uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from cdp.members where room_id = p_room and user_id = auth.uid())
$$;
revoke all on function public.cdp_is_member(uuid) from public, anon;
grant execute on function public.cdp_is_member(uuid) to authenticated;

drop policy if exists cdp_events_select on public.cdp_room_events;
create policy cdp_events_select on public.cdp_room_events
  for select to authenticated using (public.cdp_is_member(room_id));

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'cdp_room_events') then
    alter publication supabase_realtime add table public.cdp_room_events;
  end if;
end $$;

-- ───────────────────────── HELPERS INTERNOS ─────────────────────────
create or replace function cdp.err(p_code text) returns void
language plpgsql set search_path = '' as $$
begin raise exception using message = p_code, errcode = 'P0001'; end $$;

create or replace function cdp.me() returns uuid
language plpgsql set search_path = '' as $$
declare u uuid := auth.uid();
begin
  if u is null then perform cdp.err('NOT_AUTHENTICATED'); end if;
  return u;
end $$;

create or replace function cdp.seat_of(p_room uuid, p_uid uuid) returns int
language plpgsql set search_path = '' as $$
declare s int;
begin
  select seat into s from cdp.members where room_id = p_room and user_id = p_uid;
  if s is null then perform cdp.err('NOT_MEMBER'); end if;
  return s;
end $$;

-- Limita intentos fallidos de código/token (anti fuerza bruta): 10 fallos cada 10 minutos por usuario.
create or replace function cdp.throttle(p_uid uuid) returns void
language plpgsql set search_path = '' as $$
begin
  delete from cdp.attempts where at < now() - interval '1 hour';
  if (select count(*) from cdp.attempts where user_id = p_uid and at > now() - interval '10 minutes') >= 10 then
    perform cdp.err('TOO_MANY_ATTEMPTS');
  end if;
end $$;

create or replace function cdp.touch(p_room uuid) returns void
language sql set search_path = '' as $$
  insert into public.cdp_room_events(room_id, version) values (p_room, 1)
  on conflict (room_id) do update set version = public.cdp_room_events.version + 1, updated_at = now()
$$;

create or replace function cdp.seat_name(p_seat int) returns text
language sql immutable set search_path = '' as $$ select case p_seat when 1 then 'Señor' else 'Delilah' end $$;

create or replace function cdp.gen_code() returns text
language sql volatile set search_path = '' as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789',
         1 + (get_byte(decode(substr(md5(gen_random_uuid()::text), 1, 2), 'hex'), 0) % 32), 1), '')
  from generate_series(1, 6) i
$$;

create or replace function cdp.gen_token() returns text
language sql volatile set search_path = '' as $$
  select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
$$;

create or replace function cdp.hash_token(p_token text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(p_token, 'utf8')), 'hex')
$$;

-- Baraja de 52 cartas barajada con CSPRNG (gen_random_uuid usa pg_strong_random).
create or replace function cdp.new_deck() returns text[]
language sql volatile set search_path = '' as $$
  select array_agg(r || s order by gen_random_uuid())
  from unnest(array['2','3','4','5','6','7','8','9','T','J','Q','K','A']) r,
       unnest(array['s','h','d','c']) s
$$;

-- ───────────────────────── EVALUADOR ─────────────────────────
-- Puntuación = categoría*15^5 + kickers en base 15. Categorías: 8 escalera de color ... 0 carta alta.
create or replace function cdp.rank5(c text[]) returns bigint
language plpgsql immutable set search_path = '' as $$
declare
  r int[]; grp int[]; cnt int[]; k int[]; hi int; cat int; score bigint := 0; i int;
  is_flush boolean; is_straight boolean;
begin
  select array_agg(strpos('23456789TJQKA', left(x, 1)) + 1 order by strpos('23456789TJQKA', left(x, 1)) desc)
    into r from unnest(c) as x;
  is_flush := (select count(distinct right(x, 1)) from unnest(c) as x) = 1;
  select array_agg(rk order by n desc, rk desc), array_agg(n order by n desc, rk desc)
    into grp, cnt from (select v as rk, count(*) as n from unnest(r) as t(v) group by v) g;
  is_straight := false;
  if array_length(grp, 1) = 5 then
    if r[1] - r[5] = 4 then is_straight := true; hi := r[1];
    elsif r = array[14,5,4,3,2] then is_straight := true; hi := 5; end if;
  end if;
  cat := case
    when is_straight and is_flush then 8
    when cnt[1] = 4 then 7
    when cnt[1] = 3 and cnt[2] = 2 then 6
    when is_flush then 5
    when is_straight then 4
    when cnt[1] = 3 then 3
    when cnt[1] = 2 and cnt[2] = 2 then 2
    when cnt[1] = 2 then 1
    else 0 end;
  k := case when is_straight then array[hi] else grp end;
  score := cat;
  for i in 1..5 loop score := score * 15 + coalesce(k[i], 0); end loop;
  return score;
end $$;

-- Mejor mano de 5 entre N (5..7) cartas.
create or replace function cdp.best_hand(cards text[]) returns bigint
language plpgsql immutable set search_path = '' as $$
declare n int := array_length(cards, 1); i int; j int; best bigint := -1; s bigint;
begin
  if n = 5 then return cdp.rank5(cards); end if;
  for i in 1..n - 1 loop
    for j in i + 1..n loop
      s := cdp.rank5(array(select cards[x] from generate_series(1, n) x where x <> i and x <> j));
      if s > best then best := s; end if;
    end loop;
  end loop;
  return best;
end $$;

create or replace function cdp.hand_name(score bigint) returns text
language sql immutable set search_path = '' as $$
  select case (score / 759375)::int
    when 8 then case when (score % 759375) / 50625 = 14 then 'Escalera real' else 'Escalera de color' end
    when 7 then 'Póker' when 6 then 'Full house' when 5 then 'Color' when 4 then 'Escalera'
    when 3 then 'Trío' when 2 then 'Doble pareja' when 1 then 'Pareja' else 'Carta alta' end
$$;

-- ───────────────────────── MOTOR ─────────────────────────
create or replace function cdp.deal_street(p_hand uuid) returns void
language plpgsql set search_path = '' as $$
declare h cdp.hands;
begin
  select * into h from cdp.hands where id = p_hand;
  if h.street = 'preflop' then
    update cdp.hands set board = h.board || h.deck[2:4], deck = h.deck[5:], street = 'flop' where id = p_hand;
  elsif h.street = 'flop' then
    update cdp.hands set board = h.board || h.deck[2:2], deck = h.deck[3:], street = 'turn' where id = p_hand;
  elsif h.street = 'turn' then
    update cdp.hands set board = h.board || h.deck[2:2], deck = h.deck[3:], street = 'river' where id = p_hand;
  end if;
end $$;

create or replace function cdp.settle(p_hand uuid, p_fold int) returns void
language plpgsql set search_path = '' as $$
declare
  h cdp.hands; t1 int; t2 int; pot int; matched int; v_win int; refund_seat int; refund int := 0;
  c1 text[]; c2 text[]; sc1 bigint; sc2 bigint; res jsonb; s int[]; net jsonb; half int; odd_seat int;
begin
  select * into h from cdp.hands where id = p_hand;
  t1 := h.total[1]; t2 := h.total[2];
  if p_fold is not null then
    v_win := 3 - p_fold; pot := t1 + t2;
    update cdp.members set stack = stack + pot where room_id = h.room_id and seat = v_win;
    res := jsonb_build_object('type', 'fold', 'winner', v_win, 'folded', p_fold, 'pot', pot);
  else
    matched := least(t1, t2); pot := 2 * matched;
    if t1 > t2 then refund_seat := 1; refund := t1 - t2;
    elsif t2 > t1 then refund_seat := 2; refund := t2 - t1; end if;
    if refund > 0 then
      update cdp.members set stack = stack + refund where room_id = h.room_id and seat = refund_seat;
    end if;
    select cards into c1 from cdp.hole_cards where hand_id = p_hand and seat = 1;
    select cards into c2 from cdp.hole_cards where hand_id = p_hand and seat = 2;
    sc1 := cdp.best_hand(c1 || h.board); sc2 := cdp.best_hand(c2 || h.board);
    if sc1 <> sc2 then
      v_win := case when sc1 > sc2 then 1 else 2 end;
      update cdp.members set stack = stack + pot where room_id = h.room_id and seat = v_win;
    else
      v_win := null; half := pot / 2; odd_seat := 3 - h.dealer_seat; -- ficha impar: al no-dealer (primero a la izquierda del botón)
      update cdp.members set stack = stack + half + case when seat = odd_seat then pot - 2 * half else 0 end
        where room_id = h.room_id;
    end if;
    res := jsonb_build_object('type', 'showdown', 'winner', v_win, 'pot', pot,
      'refund', jsonb_build_object('seat', refund_seat, 'amount', refund),
      'cards', jsonb_build_object('1', to_jsonb(c1), '2', to_jsonb(c2)),
      'names', jsonb_build_object('1', cdp.hand_name(sc1), '2', cdp.hand_name(sc2)));
  end if;
  select array_agg(stack order by seat) into s from cdp.members where room_id = h.room_id;
  net := jsonb_build_object('1', s[1] - h.stack_start[1], '2', s[2] - h.stack_start[2]);
  update cdp.hands set status = 'finished', actor = null, finished_at = now(),
    street = case when p_fold is null then 'showdown' else street end,
    result = res || jsonb_build_object('net', net) where id = p_hand;
  update cdp.members set ready = false where room_id = h.room_id;
end $$;

-- Decide si la calle terminó y avanza (calles, run-out, showdown) o fija el siguiente actor.
create or replace function cdp.progress(p_hand uuid, p_last int) returns void
language plpgsql set search_path = '' as $$
declare h cdp.hands; s int[]; over boolean; v_last int := p_last; bb int;
begin
  loop
    select * into h from cdp.hands where id = p_hand;
    select r.bb into bb from cdp.rooms r where r.id = h.room_id;
    select array_agg(stack order by seat) into s from cdp.members where room_id = h.room_id;
    over := (h.bets[1] = h.bets[2] and h.acted[1] and h.acted[2])
         or (s[1] = 0 and h.bets[2] >= h.bets[1])
         or (s[2] = 0 and h.bets[1] >= h.bets[2]);
    if not over then
      update cdp.hands set actor = 3 - v_last where id = p_hand;
      return;
    end if;
    if h.street = 'river' then perform cdp.settle(p_hand, null); return; end if;
    if s[1] = 0 or s[2] = 0 then   -- all-in: completar calles restantes
      while (select street from cdp.hands where id = p_hand) <> 'river' loop
        perform cdp.deal_street(p_hand);
      end loop;
      perform cdp.settle(p_hand, null); return;
    end if;
    perform cdp.deal_street(p_hand);
    update cdp.hands set bets = array[0,0], acted = array[false,false], min_raise = bb where id = p_hand;
    v_last := h.dealer_seat;       -- primer actor postflop: el no-dealer
  end loop;
end $$;

create or replace function cdp.start_hand(p_room uuid) returns void
language plpgsql set search_path = '' as $$
declare
  r cdp.rooms; s int[]; prev int; d int; o int; dk text[]; hid uuid; sba int; bba int; bets int[] := array[0,0]; v_hn int;
begin
  select * into r from cdp.rooms where id = p_room;
  select array_agg(stack order by seat) into s from cdp.members where room_id = p_room;
  if s[1] <= 0 or s[2] <= 0 then perform cdp.err('GAME_OVER'); end if;
  select dealer_seat into prev from cdp.hands where room_id = p_room order by hand_no desc limit 1;
  d := case when prev is null then 1 else 3 - prev end; o := 3 - d;
  sba := least(r.sb, s[d]); bba := least(r.bb, s[o]);
  bets[d] := sba; bets[o] := bba;
  update cdp.members set stack = stack - bets[seat], ready = false where room_id = p_room;
  dk := cdp.new_deck();
  update cdp.rooms set hand_counter = hand_counter + 1 where id = p_room returning hand_counter into v_hn;
  insert into cdp.hands(room_id, hand_no, game_no, dealer_seat, deck, bets, total, stack_start, acted, min_raise)
  values (p_room, v_hn, r.game_no, d, dk[5:], bets, bets, s, array[false,false], r.bb)
  returning id into hid;
  insert into cdp.hole_cards(hand_id, seat, cards) values (hid, 1, dk[1:2]), (hid, 2, dk[3:4]);
  perform cdp.progress(hid, o);    -- actor inicial = dealer (SB); resuelve ciegas all-in
end $$;

-- ───────────────────────── RPC PÚBLICAS ─────────────────────────
create or replace function public.cdp_create_room() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); v_room uuid; v_code text; v_token text := cdp.gen_token(); n int; tries int := 0; ss int := 1000;
begin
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

create or replace function public.cdp_join_room(p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); r cdp.rooms; v_token text := cdp.gen_token(); s int;
begin
  perform cdp.throttle(u);
  select * into r from cdp.rooms where code = upper(btrim(coalesce(p_code, ''))) for update;
  if r.id is null or r.status <> 'open' then
    insert into cdp.attempts(user_id) values (u);
    return jsonb_build_object('error', 'ROOM_NOT_FOUND');
  end if;
  select seat into s from cdp.members where room_id = r.id and user_id = u;
  if s is not null then   -- ya es miembro: reingreso sin token nuevo
    return jsonb_build_object('room_id', r.id, 'code', r.code, 'seat', s, 'recovery_token', null);
  end if;
  if (select count(*) from cdp.members where room_id = r.id) >= 2 then perform cdp.err('ROOM_FULL'); end if;
  insert into cdp.members(room_id, seat, user_id, recovery_hash, stack)
    values (r.id, 2, u, cdp.hash_token(v_token), r.start_stack);
  perform cdp.touch(r.id);
  return jsonb_build_object('room_id', r.id, 'code', r.code, 'seat', 2, 'recovery_token', v_token);
end $$;

-- Recupera un asiento con el token guardado en el dispositivo (sesión anónima perdida). Rota el token.
create or replace function public.cdp_recover_seat(p_code text, p_seat int, p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); r cdp.rooms; v_new text := cdp.gen_token(); n int := 0;
begin
  perform cdp.throttle(u);
  select * into r from cdp.rooms where code = upper(btrim(coalesce(p_code, ''))) for update;
  if r.id is not null and r.status = 'open' and p_seat in (1,2) and p_token is not null
     and not exists (select 1 from cdp.members where room_id = r.id and user_id = u and seat <> p_seat) then
    update cdp.members set user_id = u, recovery_hash = cdp.hash_token(v_new)
      where room_id = r.id and seat = p_seat and recovery_hash = cdp.hash_token(p_token);
    get diagnostics n = row_count;
  end if;
  if n = 0 then
    insert into cdp.attempts(user_id) values (u);
    return jsonb_build_object('error', 'RECOVERY_FAILED');   -- valor, no RAISE: así el intento queda registrado
  end if;
  perform cdp.touch(r.id);
  return jsonb_build_object('room_id', r.id, 'code', r.code, 'seat', p_seat, 'recovery_token', v_new);
end $$;

create or replace function public.cdp_my_rooms() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me();
begin
  return coalesce((select jsonb_agg(jsonb_build_object('room_id', r.id, 'code', r.code, 'seat', m.seat,
      'members', (select count(*) from cdp.members x where x.room_id = r.id),
      'created_at', r.created_at) order by r.created_at desc)
    from cdp.rooms r join cdp.members m on m.room_id = r.id
    where m.user_id = u and r.status = 'open'), '[]'::jsonb);
end $$;

create or replace function public.cdp_get_state(p_room uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  u uuid := cdp.me(); v_seat int; r cdp.rooms; h cdp.hands; mem jsonb; hj jsonb := null; mine text[];
  cb int; to_call int; st int; opp_st int; stk int[]; legal jsonb := null; res jsonb;
begin
  v_seat := cdp.seat_of(p_room, u);
  select * into r from cdp.rooms where id = p_room;
  select jsonb_agg(jsonb_build_object('seat', seat, 'name', cdp.seat_name(seat), 'stack', stack,
      'ready', ready, 'is_me', seat = v_seat) order by seat) into mem from cdp.members where room_id = p_room;
  select array_agg(stack order by seat) into stk from cdp.members where room_id = p_room;
  select * into h from cdp.hands where room_id = p_room order by hand_no desc limit 1;
  if h.id is not null then
    select cards into mine from cdp.hole_cards where hand_id = h.id and seat = v_seat;
    res := h.result;
    if h.status = 'active' and h.actor = v_seat then
      cb := greatest(h.bets[1], h.bets[2]); to_call := cb - h.bets[v_seat];
      st := stk[v_seat]; opp_st := stk[3 - v_seat];
      legal := jsonb_build_object(
        'can_check', to_call = 0, 'can_call', to_call > 0, 'call_amount', least(to_call, st),
        'can_bet', cb = 0 and opp_st > 0 and st > 0,
        'can_raise', cb > 0 and opp_st > 0 and st > to_call,
        'can_all_in', st > 0,
        'min_to', least(cb + h.min_raise, h.bets[v_seat] + st), 'max_to', h.bets[v_seat] + st);
    end if;
    hj := jsonb_build_object('id', h.id, 'no', h.hand_no, 'dealer', h.dealer_seat, 'street', h.street,
      'status', h.status, 'board', to_jsonb(h.board), 'pot', h.total[1] + h.total[2],
      'main_pot', 2 * least(h.total[1], h.total[2]), 'uncalled', abs(h.total[1] - h.total[2]),
      'bets', to_jsonb(h.bets), 'actor', h.actor, 'min_raise', h.min_raise,
      'my_cards', to_jsonb(coalesce(mine, '{}'::text[])), 'result', res, 'legal', legal);
  end if;
  return jsonb_build_object('room', jsonb_build_object('id', r.id, 'code', r.code, 'status', r.status,
      'sb', r.sb, 'bb', r.bb, 'start_stack', r.start_stack, 'game_no', r.game_no),
    'me', v_seat, 'members', mem, 'hand', hj,
    'game_over', (select count(*) from cdp.members where room_id = p_room and stack = 0) > 0);
end $$;

create or replace function public.cdp_ready(p_room uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); v_seat int; r cdp.rooms;
begin
  select * into r from cdp.rooms where id = p_room for update;
  if r.id is null then perform cdp.err('NOT_MEMBER'); end if;
  v_seat := cdp.seat_of(p_room, u);
  if r.status <> 'open' then perform cdp.err('ROOM_CLOSED'); end if;
  if (select count(*) from cdp.members where room_id = p_room) < 2 then perform cdp.err('HAND_NOT_READY'); end if;
  if exists (select 1 from cdp.hands where room_id = p_room and status = 'active') then perform cdp.err('HAND_NOT_READY'); end if;
  if exists (select 1 from cdp.members where room_id = p_room and stack = 0) then perform cdp.err('GAME_OVER'); end if;
  update cdp.members set ready = true where room_id = p_room and seat = v_seat;
  if (select count(*) from cdp.members where room_id = p_room and ready) = 2 then
    perform cdp.start_hand(p_room);
  end if;
  perform cdp.touch(p_room);
  return public.cdp_get_state(p_room);
end $$;

-- Nueva partida (stacks reiniciados) solo cuando alguien se quedó sin fichas y no hay mano activa.
create or replace function public.cdp_new_game(p_room uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); r cdp.rooms;
begin
  select * into r from cdp.rooms where id = p_room for update;
  if r.id is null then perform cdp.err('NOT_MEMBER'); end if;
  perform cdp.seat_of(p_room, u);
  if r.status <> 'open' then perform cdp.err('ROOM_CLOSED'); end if;
  if exists (select 1 from cdp.hands where room_id = p_room and status = 'active') then perform cdp.err('HAND_NOT_READY'); end if;
  if not exists (select 1 from cdp.members where room_id = p_room and stack = 0) then perform cdp.err('INVALID_ACTION'); end if;
  update cdp.members set stack = r.start_stack, ready = false where room_id = p_room;
  update cdp.rooms set game_no = game_no + 1 where id = p_room;
  perform cdp.touch(p_room);
  return public.cdp_get_state(p_room);
end $$;

create or replace function public.cdp_act(p_room uuid, p_action text, p_amount int, p_action_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  u uuid := cdp.me(); r cdp.rooms; h cdp.hands; v_seat int; opp int; stk int[]; cb int; to_call int; pay int;
  v_bets int[]; v_total int[]; v_acted boolean[]; v_min int; amount int; st int; v_act text := lower(coalesce(p_action, ''));
  new_to int; min_to int;
begin
  if p_action_id is null then perform cdp.err('INVALID_ACTION'); end if;
  select * into r from cdp.rooms where id = p_room for update;   -- serializa las acciones de la sala
  if r.id is null then perform cdp.err('NOT_MEMBER'); end if;
  v_seat := cdp.seat_of(p_room, u); opp := 3 - v_seat;
  if exists (select 1 from cdp.actions a join cdp.hands x on x.id = a.hand_id
             where a.action_id = p_action_id and x.room_id = p_room) then
    return public.cdp_get_state(p_room);                          -- reintento: no se ejecuta dos veces
  end if;
  select * into h from cdp.hands where room_id = p_room and status = 'active';
  if h.id is null then perform cdp.err('HAND_NOT_READY'); end if;
  if h.actor is distinct from v_seat then perform cdp.err('NOT_YOUR_TURN'); end if;

  select array_agg(stack order by seat) into stk from cdp.members where room_id = p_room;
  v_bets := h.bets; v_total := h.total; v_acted := h.acted; v_min := h.min_raise;
  cb := greatest(v_bets[1], v_bets[2]); to_call := cb - v_bets[v_seat]; st := stk[v_seat];

  if v_act = 'fold' then
    insert into cdp.actions(hand_id, seat, street, action, amount, action_id) values (h.id, v_seat, h.street, 'fold', v_bets[v_seat], p_action_id);
    perform cdp.settle(h.id, v_seat);
    perform cdp.touch(p_room);
    return public.cdp_get_state(p_room);
  end if;

  if v_act = 'allin' then
    if st <= 0 then perform cdp.err('INVALID_ACTION'); end if;
    if v_bets[v_seat] + st <= cb or stk[opp] = 0 then v_act := 'call'; else v_act := case when cb = 0 then 'bet' else 'raise' end; p_amount := v_bets[v_seat] + st; end if;
  end if;

  if v_act = 'check' then
    if to_call <> 0 then perform cdp.err('INVALID_ACTION'); end if;
    pay := 0; v_acted[v_seat] := true; amount := v_bets[v_seat];
  elsif v_act = 'call' then
    if to_call <= 0 then perform cdp.err('INVALID_ACTION'); end if;
    pay := least(to_call, st); v_acted[v_seat] := true;
  elsif v_act in ('bet', 'raise') then
    if (v_act = 'bet') <> (cb = 0) then perform cdp.err('INVALID_ACTION'); end if;
    if stk[opp] = 0 or p_amount is null then perform cdp.err('INVALID_ACTION'); end if;
    new_to := p_amount; pay := new_to - v_bets[v_seat];
    if pay <= 0 or new_to <= cb then perform cdp.err('INVALID_ACTION'); end if;
    if pay > st then perform cdp.err('INSUFFICIENT_STACK'); end if;
    min_to := cb + v_min;
    if new_to < min_to and pay < st then perform cdp.err('INVALID_ACTION'); end if;  -- bajo el mínimo solo si es all-in
    if new_to - cb >= v_min then v_min := new_to - cb; end if;
    v_acted[v_seat] := true; v_acted[opp] := false;
  else
    perform cdp.err('INVALID_ACTION');
  end if;

  v_bets[v_seat] := v_bets[v_seat] + pay; v_total[v_seat] := v_total[v_seat] + pay;
  update cdp.members set stack = stack - pay where room_id = p_room and seat = v_seat;
  update cdp.hands set bets = v_bets, total = v_total, acted = v_acted, min_raise = v_min where id = h.id;
  insert into cdp.actions(hand_id, seat, street, action, amount, action_id)
    values (h.id, v_seat, h.street, v_act, v_bets[v_seat], p_action_id);
  perform cdp.progress(h.id, v_seat);
  perform cdp.touch(p_room);
  return public.cdp_get_state(p_room);
end $$;

create or replace function public.cdp_close_room(p_room uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); r cdp.rooms; v_seat int; h uuid;
begin
  select * into r from cdp.rooms where id = p_room for update;
  if r.id is null then perform cdp.err('NOT_MEMBER'); end if;
  v_seat := cdp.seat_of(p_room, u);
  select id into h from cdp.hands where room_id = p_room and status = 'active';
  if h is not null then perform cdp.settle(h, v_seat); end if;   -- quien cierra pierde la mano en curso
  update cdp.rooms set status = 'closed', closed_at = now() where id = p_room;
  perform cdp.touch(p_room);
end $$;

create or replace function public.cdp_send_chat(p_room uuid, p_body text) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); v_seat int; b text := btrim(coalesce(p_body, ''));
begin
  v_seat := cdp.seat_of(p_room, u);
  if (select status from cdp.rooms where id = p_room) <> 'open' then perform cdp.err('ROOM_CLOSED'); end if;
  if char_length(b) < 1 or char_length(b) > 1000 then perform cdp.err('INVALID_MESSAGE'); end if;
  insert into cdp.chat(room_id, user_id, seat, body) values (p_room, u, v_seat, b);
  perform cdp.touch(p_room);
end $$;

create or replace function public.cdp_get_chat(p_room uuid, p_limit int default 100) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me(); v_seat int;
begin
  v_seat := cdp.seat_of(p_room, u);
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'seat', seat, 'mine', seat = v_seat,
      'body', body, 'created_at', created_at) order by id)
    from (select * from cdp.chat where room_id = p_room order by id desc limit least(greatest(coalesce(p_limit, 100), 1), 200)) c),
    '[]'::jsonb);
end $$;

create or replace function public.cdp_get_ranking(p_room uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me();
begin
  perform cdp.seat_of(p_room, u);
  return (select jsonb_agg(jsonb_build_object('seat', s.seat, 'name', cdp.seat_name(s.seat),
      'played', coalesce(a.played, 0), 'won', coalesce(a.won, 0), 'lost', coalesce(a.lost, 0),
      'ties', coalesce(a.ties, 0), 'chips_net', coalesce(a.net, 0),
      'win_pct', case when coalesce(a.played, 0) = 0 then 0 else round(100.0 * a.won / a.played, 1) end) order by s.seat)
    from (values (1), (2)) s(seat)
    left join (
      select x.seat, count(*) played,
        count(*) filter (where (h.result->>'winner')::int = x.seat) won,
        count(*) filter (where (h.result->>'winner') is not null and (h.result->>'winner')::int <> x.seat) lost,
        count(*) filter (where (h.result->>'winner') is null) ties,
        sum((h.result->'net'->>(x.seat::text))::int) net
      from cdp.hands h cross join (values (1), (2)) x(seat)
      where h.room_id = p_room and h.status = 'finished' group by x.seat) a on a.seat = s.seat);
end $$;

create or replace function public.cdp_get_history(p_room uuid, p_limit int default 20, p_before int default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u uuid := cdp.me();
begin
  perform cdp.seat_of(p_room, u);
  return coalesce((select jsonb_agg(row order by (row->>'hand_no')::int desc) from (
    select jsonb_build_object('hand_no', h.hand_no, 'finished_at', h.finished_at, 'dealer', h.dealer_seat,
      'board', to_jsonb(h.board), 'result', h.result,   -- cartas solo existen en result si hubo showdown
      'actions', coalesce((select jsonb_agg(jsonb_build_object('seat', a.seat, 'street', a.street,
          'action', a.action, 'amount', a.amount) order by a.id) from cdp.actions a where a.hand_id = h.id), '[]'::jsonb)) as row
    from cdp.hands h
    where h.room_id = p_room and h.status = 'finished' and (p_before is null or h.hand_no < p_before)
    order by h.hand_no desc limit least(greatest(coalesce(p_limit, 20), 1), 100)) q), '[]'::jsonb);
end $$;

-- ───────────────────────── PERMISOS ─────────────────────────
-- El esquema cdp no debe ser alcanzable por la API aunque alguien lo exponga por error.
revoke all on all tables in schema cdp from public, anon, authenticated;
revoke all on all sequences in schema cdp from public, anon, authenticated;
revoke all on all functions in schema cdp from public, anon, authenticated;
alter default privileges in schema cdp revoke all on tables from public, anon, authenticated;
alter default privileges in schema cdp revoke all on functions from public, anon, authenticated;
alter default privileges in schema cdp revoke all on sequences from public, anon, authenticated;
do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname like 'cdp\_%' loop
    execute format('revoke all on function %s from public, anon', f.sig);
    execute format('grant execute on function %s to authenticated', f.sig);
  end loop;
end $$;
