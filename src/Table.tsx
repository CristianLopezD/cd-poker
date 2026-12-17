import { useEffect, useState } from 'react';
import { CircleDollarSign, Crown } from 'lucide-react';
import type { Hand, Member, RoomState } from './lib/api';
import { describe } from './lib/hand';

const SUITS: Record<string, string> = { s: '♠', h: '♥', d: '♦', c: '♣' };
const fmt = (n: number) => n.toLocaleString('es-CO');
const STREET: Record<string, string> = { preflop: 'PREFLOP', flop: 'FLOP', turn: 'TURN', river: 'RIVER', showdown: 'SHOWDOWN' };

export function Card({ c, hidden }: { c?: string; hidden?: boolean }) {
  if (hidden || !c) return <span className="pcard back" aria-label="Carta oculta" />;
  const red = c[1] === 'h' || c[1] === 'd';
  return <span className={`pcard ${red ? 'red' : ''}`} aria-label={`${c[0] === 'T' ? '10' : c[0]} de ${c[1]}`}>{c[0] === 'T' ? '10' : c[0]}<i>{SUITS[c[1]]}</i></span>;
}

function Seat({ m, hand, pos, winner }: { m: Member; hand: Hand | null; pos: 'top' | 'bottom'; winner: boolean }) {
  const turn = hand?.status === 'active' && hand.actor === m.seat;
  const bet = hand?.status === 'active' ? hand.bets[m.seat - 1] : 0;
  return <div className={`seat seat-${pos} ${turn ? 'turn' : ''} ${winner ? 'winner' : ''}`} aria-live="polite">
    <div className={`avatar ${m.seat === 1 ? 'gold' : ''}`}>{m.name[0]}{hand?.dealer === m.seat && <span className="dealer" title="Dealer">D</span>}</div>
    <b>{m.name}{m.is_me ? ' (tú)' : ''}</b>
    <small>{fmt(m.stack)} FICHAS{turn ? ' · TURNO' : ''}</small>
    {bet > 0 && <span className="bet-chip">{fmt(bet)}</span>}
  </div>;
}

export default function Table({ s, busy, onReady, onAct, onNewGame }: {
  s: RoomState; busy: boolean; onReady: () => void; onNewGame: () => void;
  onAct: (action: string, amount?: number) => void;
}) {
  const h = s.hand;
  const me = s.members.find((m) => m.is_me)!;
  const opp = s.members.find((m) => !m.is_me);
  const legal = h?.legal ?? null;
  const [amt, setAmt] = useState(0);
  useEffect(() => { if (legal) setAmt(legal.min_to); }, [legal?.min_to, legal?.max_to, h?.street, h?.no]); // eslint-disable-line react-hooks/exhaustive-deps
  const res = h?.status === 'finished' ? h.result : null;
  const active = h?.status === 'active';
  const board = h?.board ?? [];
  const showdown = res?.type === 'showdown';
  const mine = h && h.my_cards.length === 2 ? describe([...h.my_cards, ...board]).text : null;
  const names: Record<number, string> | null = showdown && res!.cards
    ? Object.fromEntries(s.members.map((m) => [m.seat, describe([...res!.cards![String(m.seat)], ...board]).text])) : null;
  const nameOf = (seat: number) => s.members.find((m) => m.seat === seat)?.name;
  const oppCards = showdown && opp ? res!.cards?.[String(opp.seat)] : undefined;

  let status = '';
  if (!opp) status = 'ESPERANDO AL SEGUNDO JUGADOR';
  else if (active) status = h!.actor === s.me ? 'ES TU TURNO' : `TURNO DE ${opp.name.toUpperCase()}`;
  else if (res) status = res.winner == null ? 'EMPATE' : res.winner === s.me ? 'GANASTE LA MANO' : `GANA ${s.members.find((m) => m.seat === res.winner)?.name.toUpperCase()}`;
  else status = 'LISTOS PARA LA PRIMERA MANO';

  const bounded = Math.min(Math.max(amt || 0, legal?.min_to ?? 0), legal?.max_to ?? 0);
  const verb = legal?.can_bet ? 'bet' : 'raise';

  return <>
    <div className="poker-table-wrap"><div className="poker-table">
      <div className="table-ornament">S&D</div>
      <div className="table-center">
        <span className="eyebrow">{h ? `MANO ${h.no} · ${STREET[h.street]}` : "TEXAS HOLD'EM"}</span>
        <div className="community-cards">{[0, 1, 2, 3, 4].map((i) => board[i] ? <Card key={i} c={board[i]} /> : <span key={i} className="pcard empty" />)}</div>
        <div className="pot-label"><CircleDollarSign size={17} /> BOTE <b>{fmt(h?.pot ?? 0)}</b></div>
        {h && h.uncalled > 0 && active && <span className="side-pot">Principal {fmt(h.main_pot)} · sin igualar {fmt(h.uncalled)}</span>}
        <span className="table-status" role="status">{status}</span>
        {res?.type === 'fold' && <span className="table-status">Bote {fmt(res.pot)} sin showdown</span>}
      </div>
      {opp && <Seat m={opp} hand={h} pos="top" winner={res?.winner === opp.seat} />}
      <Seat m={me} hand={h} pos="bottom" winner={res?.winner === me.seat} />
    </div></div>

    <div className="hole-row" aria-label="Cartas">
      <div><small>{opp ? opp.name.toUpperCase() : 'RIVAL'}</small><div className="cards">{h ? (oppCards ? oppCards.map((c, i) => <Card key={i} c={c} />) : <><Card hidden /><Card hidden /></>) : null}</div>{names && opp && <div className="my-hand"><b>{names[opp.seat]}</b></div>}</div>
      <div><small>TUS CARTAS</small><div className="cards">{h ? h.my_cards.map((c, i) => <Card key={i} c={c} />) : null}</div>{mine && <div className="my-hand" role="status">Llevas: <b>{mine}</b></div>}</div>
    </div>

    {res && <div className="panel result-panel"><span className="eyebrow">RESULTADO</span>
      <p>{res.type === 'fold' ? `${nameOf(res.folded!)} se retiró. ${nameOf(res.winner!)} gana ${fmt(res.pot)} fichas.`
        : res.winner == null ? `Empate: el bote se divide. ${s.members.map((m) => `${m.name}: ${names?.[m.seat]}`).join(' · ')}.`
        : `${nameOf(res.winner)} gana ${fmt(res.pot)} fichas con ${names?.[res.winner]} (${nameOf(3 - res.winner)}: ${names?.[3 - res.winner]}).`} Tu balance en la mano: <b>{res.net[String(s.me)] >= 0 ? '+' : ''}{fmt(res.net[String(s.me)])}</b>.</p></div>}

    {active && legal && <div className="panel controls" role="group" aria-label="Acciones">
      <div className="btn-row">
        <button className="act fold" disabled={busy} onClick={() => onAct('fold')}>RETIRARSE</button>
        {legal.can_check && <button className="act" disabled={busy} onClick={() => onAct('check')}>PASAR</button>}
        {legal.can_call && <button className="act" disabled={busy} onClick={() => onAct('call')}>IGUALAR {fmt(legal.call_amount)}</button>}
        {legal.can_all_in && <button className="act allin" disabled={busy} onClick={() => onAct('allin')}>ALL-IN {fmt(legal.max_to)}</button>}
      </div>
      {(legal.can_bet || legal.can_raise) && legal.max_to > legal.min_to - 1 && <div className="bet-panel">
        <label htmlFor="amt">{legal.can_bet ? 'APOSTAR' : 'SUBIR A'}</label>
        <input id="amt" type="range" min={legal.min_to} max={legal.max_to} value={bounded} onChange={(e) => setAmt(+e.target.value)} />
        <input type="number" aria-label="Cantidad" min={legal.min_to} max={legal.max_to} value={bounded} onChange={(e) => setAmt(+e.target.value)} />
        <button className="primary-btn" disabled={busy || bounded < legal.min_to || bounded > legal.max_to} onClick={() => onAct(verb, bounded)}>{legal.can_bet ? 'APOSTAR' : 'SUBIR'} {fmt(bounded)}</button>
      </div>}
    </div>}

    {!active && opp && <div className="panel controls">
      {s.game_over ? <><p>Partida terminada: alguien se quedó sin fichas.</p><button className="primary-btn" disabled={busy} onClick={onNewGame}>NUEVA PARTIDA ({fmt(s.room.start_stack)} FICHAS)</button></>
        : <><button className="primary-btn" disabled={busy || me.ready} onClick={onReady}><Crown size={16} /> {me.ready ? 'ESPERANDO AL RIVAL…' : h ? 'SIGUIENTE MANO' : 'ESTOY LISTO'}</button>
          {me.ready && <p>Cuando ambos estén listos se reparte la mano.</p>}</>}
    </div>}
  </>;
}
