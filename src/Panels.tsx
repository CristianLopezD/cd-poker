import { useEffect, useRef, useState } from 'react';
import { MessageCircle, Send, LogOut, DoorClosed, RefreshCw } from 'lucide-react';
import { api, errText, type ChatMsg, type HistoryItem, type RankRow, type RoomState, type Seat, type Tally as TallyData } from './lib/api';
import { Card } from './Table';

const hhmm = (v: string) => new Date(v).toLocaleTimeString('es-CO', { hour: '2-digit', minute: '2-digit' });
const NAMES = { 1: 'Señor', 2: 'Delilah' } as const;

export function Chat({ messages, onSend }: { messages: ChatMsg[]; onSend: (t: string) => Promise<void> }) {
  const [text, setText] = useState('');
  const end = useRef<HTMLDivElement>(null);
  useEffect(() => { end.current?.scrollIntoView({ block: 'end' }); }, [messages.length]);
  const submit = async (e: React.FormEvent) => {
    e.preventDefault();
    const t = text.trim(); if (!t) return;
    setText(''); try { await onSend(t); } catch { setText(t); }
  };
  return <section className="panel chat-panel">
    <div className="panel-title"><div><MessageCircle size={17} /><h3>Chat privado</h3></div><span className="live-dot">EN VIVO</span></div>
    <div className="chat-messages" aria-live="polite">
      {messages.length ? messages.map((m) => <div className={`chat-bubble ${m.mine ? 'mine' : ''}`} key={m.id}>
        <span className="chat-author">{NAMES[m.seat].toUpperCase()}</span>{/* React escapa el texto: sin HTML inyectable */}
        <p>{m.body}</p><time>{hhmm(m.created_at)}</time></div>)
        : <div className="chat-empty"><MessageCircle size={25} /><p>Aún no hay mensajes.</p></div>}
      <div ref={end} />
    </div>
    <form className="chat-compose" onSubmit={submit}>
      <input value={text} onChange={(e) => setText(e.target.value)} placeholder="Escribe un mensaje…" maxLength={1000} aria-label="Mensaje" />
      <button aria-label="Enviar mensaje" disabled={!text.trim()}><Send size={17} /></button>
    </form>
  </section>;
}

export function Ranking({ room, tick }: { room: string; tick: number }) {
  const [rows, setRows] = useState<RankRow[] | null>(null);
  const [err, setErr] = useState('');
  useEffect(() => { api.ranking(room).then(setRows).catch((e) => setErr(errText(e))); }, [room, tick]);
  if (err) return <p className="error-text">{err}</p>;
  if (!rows) return <p className="status-text">Cargando…</p>;
  return <><Tally tick={tick} /><div className="panel"><span className="eyebrow">RANKING</span><h2>Manos de esta sala</h2>
    {rows.every((r) => r.played === 0) && <p>Aún no hay manos terminadas.</p>}
    <div className="table-scroll"><table className="rank"><thead><tr><th>Jugador</th><th>Manos</th><th>Ganadas</th><th>Perdidas</th><th>Empates</th><th>Fichas</th><th>% victoria</th></tr></thead>
      <tbody>{rows.map((r) => <tr key={r.seat}><td>{r.name}</td><td>{r.played}</td><td>{r.won}</td><td>{r.lost}</td><td>{r.ties}</td>
        <td>{r.chips_net > 0 ? '+' : ''}{r.chips_net}</td><td>{r.win_pct}%</td></tr>)}</tbody></table></div></div></>;
}

export function History({ room, tick }: { room: string; tick: number }) {
  const [items, setItems] = useState<HistoryItem[] | null>(null);
  const [more, setMore] = useState(true);
  const [err, setErr] = useState('');
  const load = async (before: number | null, reset: boolean) => {
    try {
      const page = await api.history(room, before);
      setMore(page.length === 10);
      setItems((p) => (reset ? page : [...(p ?? []), ...page]));
    } catch (e) { setErr(errText(e)); }
  };
  useEffect(() => { void load(null, true); }, [room, tick]); // eslint-disable-line react-hooks/exhaustive-deps
  if (err) return <p className="error-text">{err}</p>;
  if (!items) return <p className="status-text">Cargando…</p>;
  return <div className="panel"><span className="eyebrow">HISTORIAL</span><h2>Manos jugadas</h2>
    {!items.length && <p>Todavía no hay manos terminadas.</p>}
    {items.map((it) => {
      const r = it.result; const w = r.winner;
      return <details className="hist" key={it.hand_no}><summary>
        <b>Mano {it.hand_no}</b> · {w == null ? 'Empate' : `Gana ${NAMES[w]}`} · bote {r.pot} · {new Date(it.finished_at).toLocaleString('es-CO')}</summary>
        {it.board.length > 0 && <div className="cards">{it.board.map((c, i) => <Card key={i} c={c} />)}</div>}
        {r.type === 'showdown' && r.cards && <p>{([1, 2] as const).map((s) => `${NAMES[s]}: ${r.cards![String(s)].join(' ')} (${r.names?.[String(s)]})`).join(' · ')}</p>}
        {r.type === 'fold' && <p>{NAMES[r.folded!]} se retiró.</p>}
        <ol className="acts">{it.actions.map((a, i) => <li key={i}>{a.street} · {NAMES[a.seat]} {a.action}{a.amount ? ` ${a.amount}` : ''}</li>)}</ol>
      </details>;
    })}
    {more && items.length > 0 && <button className="primary-btn" onClick={() => load(items[items.length - 1].hand_no, false)}>CARGAR MÁS</button>}
  </div>;
}

export function Settings({ s, connected, sound, anim, setSound, setAnim, onClose, onLeave, onSignOut, onResync }: {
  s: RoomState; connected: string; sound: boolean; anim: boolean; setSound: (v: boolean) => void; setAnim: (v: boolean) => void;
  onClose: () => void; onLeave: () => void; onSignOut: () => void; onResync: () => void;
}) {
  return <div className="panel settings"><span className="eyebrow">AJUSTES</span><h2>Mesa y dispositivo</h2>
    <label className="toggle"><input type="checkbox" checked={sound} onChange={(e) => setSound(e.target.checked)} /> Sonido al llegar tu turno</label>
    <label className="toggle"><input type="checkbox" checked={anim} onChange={(e) => setAnim(e.target.checked)} /> Animaciones</label>
    <p>Conexión: <b>{connected}</b> <button className="icon-btn inline" onClick={onResync} aria-label="Resincronizar"><RefreshCw size={14} /></button></p>
    <h3>Reglas de la mesa</h3>
    <ul className="rules">
      <li>Texas Hold'em No-Limit, dos jugadores, solo fichas virtuales.</li>
      <li>Stack inicial {s.room.start_stack}; ciegas {s.room.sb}/{s.room.bb}. El dealer (small blind) actúa primero preflop.</li>
      <li>El botón alterna cada mano. Si un jugador se queda sin fichas, se puede iniciar una nueva partida.</li>
      <li>Las fichas no igualadas en un all-in se devuelven. Un empate divide el bote.</li>
    </ul>
    <h3>Sesión</h3>
    <p>Tu asiento ({NAMES[s.me]}) está ligado a este dispositivo y a un token de recuperación guardado aquí. Si borras los datos del navegador perderás el acceso a este asiento.</p>
    <div className="btn-row">
      <button className="act" onClick={onLeave}><LogOut size={15} /> VOLVER AL LOBBY</button>
      <button className="act fold" onClick={onClose}><DoorClosed size={15} /> CERRAR SALA</button>
      <button className="act" onClick={onSignOut}>CERRAR SESIÓN</button>
    </div>
  </div>;
}

// Marcador global (todas las salas). Cualquiera lo ve; solo quien conoce el PIN puede cambiar "pagadas".
// El PIN se valida en el servidor (la página no contiene ni el PIN ni su hash).
export function Tally({ tick = 0 }: { tick?: number }) {
  const [t, setT] = useState<TallyData | null>(null);
  const [failed, setFailed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [pin, setPin] = useState<string | null>(null); // solo en memoria: al recargar se vuelve a pedir
  const [asking, setAsking] = useState(false);
  const [input, setInput] = useState('');
  const [msg, setMsg] = useState('');
  useEffect(() => { api.tally().then((d) => { setT(d); setFailed(false); }).catch(() => setFailed(true)); }, [tick]);
  const unlock = async (e: React.FormEvent) => {
    e.preventDefault(); if (busy || !input) return;
    setBusy(true); setMsg('');
    try {
      if (await api.tallyUnlock(input)) { setPin(input); setAsking(false); } else setMsg('PIN incorrecto.');
      setInput('');
    } catch (err) { setMsg(errText(err)); } finally { setBusy(false); }
  };
  const adjust = async (seat: Seat, d: 1 | -1) => {
    if (busy || !pin) return;
    setBusy(true); setMsg('');
    try { setT(await api.tallyAdjust(seat, d, pin)); }
    catch (err) { setMsg(errText(err)); if ((err as Error).message === 'WRONG_PIN') setPin(null); } finally { setBusy(false); }
  };
  if (failed) return <p className="status-text">Marcador no disponible por ahora.</p>;
  if (!t) return null;
  return <section className="panel tally"><span className="eyebrow">MARCADOR GLOBAL</span>
    <h2>{t.played} {t.played === 1 ? 'partida jugada' : 'partidas jugadas'}</h2>
    {t.seats.map((s) => <div className="tally-row" key={s.seat}>
      <b>{s.name}</b>
      <div className="tally-info"><span>Jugó <b>{s.played}</b> · Ganó <b>{s.won}</b> · Perdió <b>{s.lost}</b>{s.ties > 0 && <> · Empató <b>{s.ties}</b></>}</span><span>Pagó <b>{s.paid}</b> de {s.lost} perdidas</span></div>
      {pin && <div className="stepper">
        <button aria-label={`Quitar un pago de ${s.name}`} disabled={busy || s.paid === 0} onClick={() => adjust(s.seat, -1)}>−</button>
        <button aria-label={`Sumar un pago de ${s.name}`} disabled={busy} onClick={() => adjust(s.seat, 1)}>+</button>
      </div>}
    </div>)}
    {msg && <p className="error-text" role="alert">{msg}</p>}
    {pin ? <button className="act" onClick={() => setPin(null)}>BLOQUEAR</button>
      : asking ? <form className="join-form" onSubmit={unlock}>
          <input type="password" inputMode="numeric" autoComplete="off" autoFocus maxLength={32} value={input} onChange={(e) => setInput(e.target.value)} placeholder="PIN" aria-label="PIN" />
          <button className="primary-btn" disabled={busy || !input}>DESBLOQUEAR</button></form>
        : <button className="act" onClick={() => { setAsking(true); setMsg(''); }}>EDITAR PAGADAS (PIN)</button>}
  </section>;
}
