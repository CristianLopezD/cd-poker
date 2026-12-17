import { supabase } from './supabase';

export type Seat = 1 | 2;
export type Legal = {
  can_check: boolean; can_call: boolean; call_amount: number; can_bet: boolean; can_raise: boolean;
  can_all_in: boolean; min_to: number; max_to: number;
} | null;
export type HandResult = {
  type: 'fold' | 'showdown'; winner: Seat | null; pot: number; folded?: Seat;
  net: Record<string, number>; cards?: Record<string, string[]>; names?: Record<string, string>;
  refund?: { seat: Seat | null; amount: number };
};
export type Hand = {
  id: string; no: number; dealer: Seat; street: string; status: 'active' | 'finished'; board: string[];
  pot: number; main_pot: number; uncalled: number; bets: number[]; actor: Seat | null; min_raise: number;
  my_cards: string[]; result: HandResult | null; legal: Legal;
};
export type Member = { seat: Seat; name: string; stack: number; ready: boolean; is_me: boolean };
export type RoomState = {
  room: { id: string; code: string; status: 'open' | 'closed'; sb: number; bb: number; start_stack: number; game_no: number };
  me: Seat; members: Member[]; hand: Hand | null; game_over: boolean;
};
export type RoomRef = { room_id: string; code: string; seat: Seat; recovery_token?: string | null };
export type MyRoom = { room_id: string; code: string; seat: Seat; members: number };
export type ChatMsg = { id: number; seat: Seat; mine: boolean; body: string; created_at: string };
export type RankRow = { seat: Seat; name: string; played: number; won: number; lost: number; ties: number; chips_net: number; win_pct: number };
export type Tally = { played: number; seats: { seat: Seat; name: string; won: number; lost: number; ties: number; played: number; paid: number }[] };
export type HistoryItem = {
  hand_no: number; finished_at: string; dealer: Seat; board: string[]; result: HandResult;
  actions: { seat: Seat; street: string; action: string; amount: number }[];
};

const ERRORS: Record<string, string> = {
  NOT_AUTHENTICATED: 'Tu sesión no es válida. Recarga la página.',
  NOT_MEMBER: 'No perteneces a esta sala.',
  ROOM_FULL: 'La sala ya tiene dos jugadores.',
  ROOM_NOT_FOUND: 'No existe una sala abierta con ese código.',
  ROOM_CLOSED: 'La sala está cerrada.',
  NOT_YOUR_TURN: 'No es tu turno.',
  INVALID_ACTION: 'Esa acción no es válida ahora.',
  INSUFFICIENT_STACK: 'No tienes suficientes fichas.',
  HAND_NOT_READY: 'Todavía no se puede iniciar o actuar en la mano.',
  GAME_OVER: 'Alguien se quedó sin fichas. Inicia una nueva partida.',
  INVALID_MESSAGE: 'El mensaje debe tener entre 1 y 1000 caracteres.',
  RECOVERY_FAILED: 'No se pudo recuperar el asiento con ese token.',
  WRONG_PIN: 'PIN incorrecto.',
  PIN_NOT_SET: 'El PIN todavía no está configurado en Supabase.',
  TOO_MANY_ATTEMPTS: 'Demasiados intentos fallidos. Espera unos minutos.',
  TOO_MANY_ROOMS: 'Tienes demasiadas salas abiertas. Cierra alguna.',
};
export const errText = (e: unknown): string => {
  const m = (e as { message?: string })?.message ?? String(e);
  if (/anonymous/i.test(m) && /disabled/i.test(m)) return 'Activa Anonymous Sign-Ins en Supabase (Authentication → Sign In / Providers).';
  return ERRORS[m] ?? (m.includes('Failed to fetch') ? 'Sin conexión con el servidor.' : m);
};

async function rpc<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase!.rpc(fn, args);
  if (error) throw error;
  return data as T;
}

// join/recover devuelven {error} como valor (para registrar el intento fallido en el servidor).
const orThrow = <T extends object>(r: T | { error: string }): T => {
  if ('error' in r) throw new Error((r as { error: string }).error);
  return r as T;
};
// randomUUID solo existe en contextos seguros (HTTPS/localhost); en HTTP por LAN hace falta alternativa.
export const newId = (): string => {
  if (typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  const b = crypto.getRandomValues(new Uint8Array(16)); b[6] = (b[6] & 0x0f) | 0x40; b[8] = (b[8] & 0x3f) | 0x80;
  const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('');
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
};

export const api = {
  createRoom: async (pin: string) => orThrow(await rpc<RoomRef | { error: string }>('cdp_create_room', { p_pin: pin })),
  joinRoom: async (code: string) => orThrow(await rpc<RoomRef | { error: string }>('cdp_join_room', { p_code: code })),
  recover: async (code: string, seat: Seat, token: string) =>
    orThrow(await rpc<RoomRef | { error: string }>('cdp_recover_seat', { p_code: code, p_seat: seat, p_token: token })),
  myRooms: () => rpc<MyRoom[]>('cdp_my_rooms'),
  state: (room: string) => rpc<RoomState>('cdp_get_state', { p_room: room }),
  ready: (room: string) => rpc<RoomState>('cdp_ready', { p_room: room }),
  newGame: (room: string) => rpc<RoomState>('cdp_new_game', { p_room: room }),
  act: (room: string, action: string, amount: number | null, actionId: string) =>
    rpc<RoomState>('cdp_act', { p_room: room, p_action: action, p_amount: amount, p_action_id: actionId }),
  close: (room: string) => rpc<void>('cdp_close_room', { p_room: room }),
  sendChat: (room: string, body: string) => rpc<void>('cdp_send_chat', { p_room: room, p_body: body }),
  chat: (room: string) => rpc<ChatMsg[]>('cdp_get_chat', { p_room: room, p_limit: 100 }),
  ranking: (room: string) => rpc<RankRow[]>('cdp_get_ranking', { p_room: room }),
  tally: () => rpc<Tally>('cdp_tally'),
  tallyUnlock: (pin: string) => rpc<boolean>('cdp_tally_unlock', { p_pin: pin }),
  tallyAdjust: async (seat: Seat, delta: 1 | -1, pin: string) =>
    orThrow(await rpc<Tally | { error: string }>('cdp_tally_adjust', { p_seat: seat, p_delta: delta, p_pin: pin })),
  history: (room: string, before: number | null) => rpc<HistoryItem[]>('cdp_get_history', { p_room: room, p_limit: 10, p_before: before }),
};

// Token de recuperación: solo en este dispositivo (el servidor guarda únicamente su hash).
const TK = 'cdp.recovery.v1';
type Tokens = Record<string, { seat: Seat; token: string }>;
export const tokens = {
  all(): Tokens { try { return JSON.parse(localStorage.getItem(TK) || '{}'); } catch { return {}; } },
  set(code: string, seat: Seat, token: string) { try { localStorage.setItem(TK, JSON.stringify({ ...tokens.all(), [code]: { seat, token } })); } catch { /* sin almacenamiento */ } },
  drop(code: string) { try { const t = tokens.all(); delete t[code]; localStorage.setItem(TK, JSON.stringify(t)); } catch { /* */ } },
};
