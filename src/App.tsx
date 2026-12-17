import { useCallback, useEffect, useRef, useState } from 'react';
import { Spade, ShieldCheck, Plus, LogIn, Trophy, History as HistIcon, Settings as Cog, Wifi, WifiOff, Copy, Check, LogOut, Share2 } from 'lucide-react';
import { supabase, hasSupabaseConfig } from './lib/supabase';
import { api, errText, newId, tokens, type ChatMsg, type MyRoom, type RoomRef, type RoomState } from './lib/api';
import Table from './Table';
import { Chat, History, Ranking, Settings, Tally } from './Panels';

type Conn = 'conectado' | 'reconectando' | 'desconectado';
const pref = (k: string, d: boolean) => { try { const v = localStorage.getItem('cdp.' + k); return v == null ? d : v === '1'; } catch { return d; } };
const setPref = (k: string, v: boolean) => { try { localStorage.setItem('cdp.' + k, v ? '1' : '0'); } catch { /* */ } };

export default function App() {
  const [ready, setReady] = useState(false);
  const [fatal, setFatal] = useState('');
  const [rooms, setRooms] = useState<MyRoom[]>([]);
  const [current, setCurrent] = useState<{ id: string; code: string } | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [joinCode, setJoinCode] = useState('');
  const [createPin, setCreatePin] = useState('');
  const [askPin, setAskPin] = useState(false);

  const loadRooms = useCallback(async () => {
    let list = await api.myRooms();
    // Sesión anónima perdida: recupera automáticamente los asientos con el token guardado en este dispositivo.
    const mine = new Set(list.map((r) => r.code));
    let recovered = false;
    for (const [code, t] of Object.entries(tokens.all())) {
      if (mine.has(code)) continue;
      try { const r = await api.recover(code, t.seat, t.token); if (r.recovery_token) tokens.set(code, t.seat, r.recovery_token); recovered = true; }
      catch (e) { if ((e as Error).message === 'RECOVERY_FAILED') tokens.drop(code); }   // solo si es definitivo; un fallo de red conserva el token
    }
    if (recovered) list = await api.myRooms();
    setRooms(list);
    return list;
  }, []);

  useEffect(() => {
    if (!supabase) return;
    (async () => {
      try {
        let { data: { session } } = await supabase.auth.getSession();
        if (!session) {
          const { data, error: e } = await supabase.auth.signInAnonymously();
          if (e) throw e;
          session = data.session;
        }
        const list = await loadRooms();
        // Enlace de invitación (?join=CODIGO): entra directo; si ya eres miembro, solo abre la sala. El código se quita de la barra.
        const code = new URLSearchParams(location.search).get('join')?.trim().toUpperCase();
        if (code) {
          history.replaceState(null, '', location.pathname);
          const mine = list.find((r) => r.code === code);
          try { if (mine) setCurrent({ id: mine.room_id, code: mine.code }); else if (/^[A-Z2-9]{6}$/.test(code)) enter(await api.joinRoom(code)); }
          catch (e) { setError(errText(e)); }
        }
        setReady(true);
      } catch (e) { setFatal(errText(e)); }
    })();
  }, [loadRooms]);

  const enter = (r: RoomRef) => {
    if (r.recovery_token) tokens.set(r.code, r.seat, r.recovery_token);
    setCurrent({ id: r.room_id, code: r.code });
  };
  const run = async (fn: () => Promise<void>) => {
    setBusy(true); setError('');
    try { await fn(); } catch (e) { setError(errText(e)); } finally { setBusy(false); }
  };
  const create = (e: React.FormEvent) => { e.preventDefault(); void run(async () => { const pin = createPin; setCreatePin(''); enter(await api.createRoom(pin)); setAskPin(false); }); };
  const join = (e: React.FormEvent) => { e.preventDefault(); void run(async () => enter(await api.joinRoom(joinCode))); };
  const leaveLobby = async () => { setCurrent(null); try { await loadRooms(); } catch (e) { setError(errText(e)); } };
  const signOut = async () => { await supabase!.auth.signOut(); setCurrent(null); setReady(false); location.reload(); };

  if (!hasSupabaseConfig) return <SetupScreen />;
  if (fatal) return <main className="setup-screen"><div className="setup-card"><h1>No se pudo iniciar</h1><p className="error-text">{fatal}</p><button className="primary-btn" onClick={() => location.reload()}>REINTENTAR</button></div></main>;
  if (!ready) return <main className="welcome-screen"><div className="welcome-card"><Brand /><p className="status-text" role="status">Preparando sesión segura…</p></div></main>;

  if (current) return <RoomView key={current.id} id={current.id} code={current.code} onLeave={leaveLobby} onSignOut={signOut} />;

  return <main className="app-shell">
    <header className="topbar"><Brand /><div className="top-actions"><button className="icon-btn" onClick={signOut} title="Cerrar sesión" aria-label="Cerrar sesión"><LogOut size={17} /></button></div></header>
    <section className="welcome-strip"><div><span className="eyebrow">MESA PRIVADA</span><h1>S&D Poker</h1><p>Quien crea la mesa es Señor. Quien entra con el código es Delilah.</p></div></section>
    <Tally />
    <section className="lobby-grid">
      <article className="panel"><div className="panel-icon"><Plus /></div><span className="eyebrow">NUEVA PARTIDA</span><h2>Crear una mesa</h2><p>Abre una sala privada (asiento Señor) y comparte el código. Requiere el PIN.</p>
        {askPin
          ? <form onSubmit={create} className="join-form"><input type="password" inputMode="numeric" autoComplete="off" autoFocus value={createPin} onChange={(e) => setCreatePin(e.target.value)} placeholder="PIN" maxLength={32} aria-label="PIN de la mesa" />
              <button className="primary-btn" disabled={busy || !createPin}><Plus size={17} /> CONFIRMAR</button>
              <button type="button" className="act" onClick={() => { setAskPin(false); setCreatePin(''); }}>CANCELAR</button></form>
          : <button className="primary-btn" onClick={() => setAskPin(true)} disabled={busy}><Plus size={17} /> CREAR MESA</button>}</article>
      <article className="panel"><div className="panel-icon red"><LogIn /></div><span className="eyebrow">UNIRSE</span><h2>Entrar a una mesa</h2><p>Introduce el código de invitación (asiento Delilah).</p>
        <form onSubmit={join} className="join-form"><input value={joinCode} onChange={(e) => setJoinCode(e.target.value.toUpperCase())} placeholder="CÓDIGO" maxLength={6} aria-label="Código de sala" />
          <button className="primary-btn" disabled={busy || joinCode.trim().length < 6}><LogIn size={17} /> ENTRAR</button></form></article>
    </section>
    {rooms.length > 0 && <section className="panel"><span className="eyebrow">TUS MESAS ABIERTAS</span>
      {rooms.map((r) => <button key={r.room_id} className="room-row" onClick={() => setCurrent({ id: r.room_id, code: r.code })}>
        <b>{r.code}</b><span>{r.seat === 1 ? 'Señor' : 'Delilah'} · {r.members}/2 jugadores</span><LogIn size={16} /></button>)}</section>}
    {error && <div className="toast error" role="alert" onClick={() => setError('')}>{error}</div>}
    <footer className="footer-note"><ShieldCheck size={13} /> Solo fichas virtuales · Sin dinero real · Juego privado S&D</footer>
  </main>;
}

function RoomView({ id, code, onLeave, onSignOut }: { id: string; code: string; onLeave: () => void; onSignOut: () => void }) {
  const [s, setS] = useState<RoomState | null>(null);
  const [chat, setChat] = useState<ChatMsg[]>([]);
  const [conn, setConn] = useState<Conn>('reconectando');
  const [tab, setTab] = useState<'mesa' | 'ranking' | 'historial' | 'ajustes'>('mesa');
  const [tick, setTick] = useState(0);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [copied, setCopied] = useState(false);
  const [sound, setSoundS] = useState(() => pref('sound', true));
  const [anim, setAnimS] = useState(() => pref('anim', true));
  const seq = useRef(0);
  const lock = useRef(false);
  const pending = useRef<{ key: string; id: string } | null>(null);
  const wasMyTurn = useRef(false);

  // El servidor es la fuente de verdad: ante cualquier señal se vuelve a pedir el estado autorizado.
  const refresh = useCallback(async () => {
    const n = ++seq.current;
    try {
      const [st, msgs] = await Promise.all([api.state(id), api.chat(id)]);
      if (n !== seq.current) return;          // respuesta obsoleta
      setS(st); setChat(msgs); setTick((t) => t + 1);
    } catch (e) { if (n === seq.current) setError(errText(e)); }
  }, [id]);

  useEffect(() => {
    void refresh();
    const ch = supabase!.channel(`cdp-${id}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'cdp_room_events', filter: `room_id=eq.${id}` }, () => void refresh())
      .subscribe((st) => {
        if (st === 'SUBSCRIBED') { setConn('conectado'); void refresh(); }
        else if (st === 'CLOSED') setConn('desconectado');
        else setConn('reconectando');
      });
    const onVis = () => { if (!document.hidden) void refresh(); };
    document.addEventListener('visibilitychange', onVis);
    window.addEventListener('online', onVis);
    const poll = setInterval(() => { if (!document.hidden) void refresh(); }, 20000); // red de seguridad si se pierde un evento
    return () => { clearInterval(poll); document.removeEventListener('visibilitychange', onVis); window.removeEventListener('online', onVis); void supabase!.removeChannel(ch); };
  }, [id, refresh]);

  useEffect(() => { if (!error) return; const t = setTimeout(() => setError(''), 8000); return () => clearTimeout(t); }, [error]);

  const myTurn = !!s && s.hand?.status === 'active' && s.hand.actor === s.me;
  useEffect(() => {
    if (myTurn && !wasMyTurn.current && sound) beep();
    wasMyTurn.current = myTurn;
  }, [myTurn, sound]);

  const run = async (fn: () => Promise<RoomState | void>) => {
    if (lock.current) return;                  // evita doble clic (síncrono, no depende del render)
    lock.current = true; setBusy(true); setError('');
    try { const r = await fn(); if (r) setS(r); await refresh(); } catch (e) { setError(errText(e)); void refresh(); } finally { lock.current = false; setBusy(false); }
  };
  // Un reintento de la misma acción tras un fallo de red reutiliza su action_id: el servidor no la ejecuta dos veces.
  const act = (action: string, amount?: number) => {
    const key = `${s?.hand?.id}:${s?.hand?.street}:${action}:${amount ?? ''}`;
    if (pending.current?.key !== key) pending.current = { key, id: newId() };
    const aid = pending.current.id;
    return run(async () => { const r = await api.act(id, action, amount ?? null, aid); pending.current = null; return r; });
  };
  const share = async () => {
    const url = `${location.origin}${location.pathname}?join=${code}`;
    try { if (navigator.share) await navigator.share({ title: 'S&D Poker', text: 'Te invito a mi mesa', url }); else { await navigator.clipboard.writeText(url); setCopied(true); setTimeout(() => setCopied(false), 1600); } }
    catch (e) { if ((e as Error).name !== 'AbortError') setError('No se pudo compartir. Copia el código manualmente.'); }
  };
  const copy = async () => { try { await navigator.clipboard.writeText(code); setCopied(true); setTimeout(() => setCopied(false), 1600); } catch { setError('No se pudo copiar. Copia el código manualmente.'); } };
  const closeRoom = async () => {
    if (!confirm('¿Cerrar la sala? Si hay una mano en curso la perderás.')) return;
    try { await api.close(id); tokens.drop(code); onLeave(); } catch (e) { setError(errText(e)); }
  };

  const status = conn === 'conectado' ? 'EN LÍNEA' : conn === 'reconectando' ? 'RECONECTANDO' : 'DESCONECTADO';
  return <main className={`app-shell ${anim ? '' : 'no-anim'}`}>
    <header className="topbar"><Brand />
      <div className="top-actions"><span className={`connection ${conn === 'conectado' ? 'online' : ''}`} role="status">{conn === 'conectado' ? <Wifi size={14} /> : <WifiOff size={14} />} {status}</span>
        <button className="icon-btn" onClick={onLeave} title="Volver al lobby" aria-label="Volver al lobby"><LogOut size={17} /></button></div></header>
    {!s ? <p className="status-text" role="status">Cargando mesa…</p> : <>
      {s.room.status === 'closed' && <div className="panel"><p className="error-text">La sala está cerrada.</p></div>}
      {tab === 'mesa' && <section className="table-layout">
        <div className="main-column">
          <div className="room-heading panel"><div><span className="eyebrow">SALA PRIVADA · {s.members.find((m) => m.is_me)?.name.toUpperCase()}</span><h2>Mesa S&D</h2>
            <p>{s.members.length < 2 ? 'Comparte el código para invitar a Delilah.' : `Ciegas ${s.room.sb}/${s.room.bb}`}</p></div>
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}><button className="code-pill" onClick={copy} aria-label="Copiar código de invitación"><span>{code}</span>{copied ? <Check size={16} /> : <Copy size={16} />}</button>
            <button className="act" onClick={share}><Share2 size={15} /> COMPARTIR ENLACE</button></div></div>
          <Table s={s} busy={busy || s.room.status === 'closed'} onAct={act} onReady={() => run(() => api.ready(id))} onNewGame={() => run(() => api.newGame(id))} />
        </div>
        <aside className="side-column"><Chat messages={chat} onSend={async (t) => { try { await api.sendChat(id, t); await refresh(); } catch (e) { setError(errText(e)); throw e; } }} /></aside>
      </section>}
      {tab === 'ranking' && <Ranking room={id} tick={tick} />}
      {tab === 'historial' && <History room={id} tick={tick} />}
      {tab === 'ajustes' && <Settings s={s} connected={conn} sound={sound} anim={anim}
        setSound={(v) => { setSoundS(v); setPref('sound', v); }} setAnim={(v) => { setAnimS(v); setPref('anim', v); }}
        onClose={closeRoom} onLeave={onLeave} onSignOut={onSignOut} onResync={() => void refresh()} />}
    </>}
    <nav className="bottom-nav" aria-label="Secciones">
      {([['mesa', Spade, 'Mesa'], ['ranking', Trophy, 'Ranking'], ['historial', HistIcon, 'Historial'], ['ajustes', Cog, 'Ajustes']] as const).map(([k, Icon, label]) =>
        <button key={k} className={tab === k ? 'active' : ''} aria-current={tab === k} onClick={() => setTab(k)}><Icon size={18} /><span>{label}</span></button>)}
    </nav>
    {error && <div className="toast error" role="alert" onClick={() => setError('')}>{error}<button aria-label="Cerrar aviso">×</button></div>}
    <footer className="footer-note"><ShieldCheck size={13} /> Solo fichas virtuales · Sin dinero real · Juego privado S&D</footer>
  </main>;
}

function beep() {
  try {
    const ctx = new AudioContext(); const o = ctx.createOscillator(); const g = ctx.createGain();
    o.frequency.value = 660; g.gain.value = 0.05; o.connect(g); g.connect(ctx.destination); o.start(); o.stop(ctx.currentTime + 0.12);
    setTimeout(() => void ctx.close(), 300);
  } catch { /* sin audio */ }
}

function Brand() {
  return <div className="brand"><div className="brand-mark"><Spade size={23} /></div><div><div className="brand-name">S&D <span>POKER</span></div><div className="brand-sub">PRIVATE TEXAS HOLD'EM</div></div></div>;
}

function SetupScreen() {
  return <main className="setup-screen"><div className="setup-card"><Brand /><h1>Conecta tu mesa.</h1>
    <p>Crea un archivo <code>.env</code> en la raíz con la URL y la clave <b>Publishable</b> de Supabase (ver <code>.env.example</code>).</p>
    <p className="warning-text">No uses nunca la clave Secret ni la service_role en el frontend.</p></div></main>;
}
