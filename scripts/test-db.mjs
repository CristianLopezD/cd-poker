// Ejecuta la migración y las pruebas SQL contra un Postgres 16 desechable en Docker.
import { spawn, spawnSync } from 'node:child_process';
import { readFileSync, readdirSync } from 'node:fs';

const NAME = 'cdp-test-pg';
const sh = (args, input) => spawnSync('docker', args, { input, encoding: 'utf8' });
const psql = (sql, label) => {
  const r = sh(['exec', '-i', NAME, 'psql', '-U', 'postgres', '-v', 'ON_ERROR_STOP=1', '-q'], sql);
  if (r.status !== 0) { console.error(`✗ ${label}\n${r.stderr}`); cleanup(); process.exit(1); }
  const ok = (r.stderr.match(/ok {2}- /g) || []).length;
  console.log(`✓ ${label}${ok ? ` (${ok} comprobaciones)` : ''}`);
  return r;
};
const cleanup = () => sh(['rm', '-f', NAME]);

cleanup();
let r = sh(['run', '-d', '--name', NAME, '-e', 'POSTGRES_PASSWORD=test', 'postgres:16-alpine']);
if (r.status !== 0) { console.error(r.stderr); process.exit(1); }
for (let i = 0; i < 40; i++) {
  if (sh(['exec', NAME, 'pg_isready', '-U', 'postgres']).status === 0 &&
      sh(['exec', NAME, 'psql', '-U', 'postgres', '-c', 'select 1']).status === 0) break;
  spawnSync(process.execPath, ['-e', 'setTimeout(()=>{},500)']);
}
const dir = new URL('../tests/db/', import.meta.url);
const read = (f) => readFileSync(f, 'utf8');
psql(read(new URL('00_setup.sql', dir)), 'setup (auth simulado)');
// Se aplica dos veces: la migración debe ser idempotente.
const mig = new URL('../supabase/migrations/', import.meta.url);
for (const f of readdirSync(mig).sort()) { psql(read(new URL(f, mig)), `migración ${f}`); psql(read(new URL(f, mig)), `migración ${f} (reaplicada)`); }
for (const f of readdirSync(dir).filter((x) => /^[1-9]\d_/.test(x)).sort()) {
  const out = psql(read(new URL(f, dir)), f);
  if (process.argv.includes('-v')) console.log(out.stderr);
}
console.log('Todas las pruebas SQL pasaron.');

// ── Concurrencia real: conexiones psql independientes ──
const uid = (n) => `00000000-0000-0000-0000-${String(n).padStart(12, '0')}`;
const as = (n, sql) => `select set_config('request.jwt.claim.sub','${uid(n)}',false);\n${sql}`;
const q = (sql) => { const r = sh(['exec', '-i', NAME, 'psql', '-U', 'postgres', '-At', '-q', '-v', 'ON_ERROR_STOP=1'], sql); if (r.status) throw new Error(r.stderr); return r.stdout.trim().split('\n').pop(); };
const conn = (sql) => new Promise((res) => {
  const t0 = Date.now(); const p = spawn('docker', ['exec', '-i', NAME, 'psql', '-U', 'postgres', '-At', '-q', '-v', 'ON_ERROR_STOP=1']);
  let out = '', err = ''; p.stdout.on('data', (d) => (out += d)); p.stderr.on('data', (d) => (err += d));
  p.on('close', (code) => res({ ok: code === 0, out: out.trim(), err: err.trim(), ms: Date.now() - t0 })); p.stdin.end(sql);
});
const fail = (m) => { console.error(`✗ concurrencia: ${m}`); cleanup(); process.exit(1); };
const check = (c, m) => { if (!c) fail(m); };
const rig = () => q("select t.table('As Ah','Kc Kd','2c 7d 9h Jc 3s')");
const conserved = (room) => Number(q(`select (select sum(stack) from cdp.members where room_id='${room}') + coalesce((select sum(x) from cdp.hands h, unnest(h.total) x where h.room_id='${room}' and h.status='active'),0)`)) === 2000
  || Number(q(`select sum(stack) from cdp.members where room_id='${room}'`)) === 2000;
const uuid = () => crypto.randomUUID();

// C1: mismo action_id enviado a la vez por dos conexiones → una sola ejecución
for (let i = 0; i < 10; i++) {
  const room = rig(), aid = uuid();
  const rs = await Promise.all([1, 2].map(() => conn(as(1, `select public.cdp_act('${room}','call',null,'${aid}')::text;`))));
  check(rs.every((r) => r.ok), `C1 ronda ${i}: ambas peticiones deben responder bien (${rs.map((r) => r.err)})`);
  check(q(`select count(*) from cdp.actions where action_id='${aid}'`) === '1', `C1 ronda ${i}: acción duplicada`);
  check(q(`select array_to_string(array_agg(stack order by seat),',') from cdp.members where room_id='${room}'`) === '990,990', `C1 ronda ${i}: apuesta duplicada`);
}
console.log('✓ concurrencia C1: mismo action_id simultáneo ejecutado una sola vez (10 rondas)');

// C2: dos acciones incompatibles del mismo jugador a la vez → solo una prospera
for (let i = 0; i < 15; i++) {
  const room = rig();
  const rs = await Promise.all([
    conn(as(1, `select public.cdp_act('${room}','fold',null,'${uuid()}')::text;`)),
    conn(as(1, `select public.cdp_act('${room}','raise',30,'${uuid()}')::text;`)),
  ]);
  check(rs.filter((r) => r.ok).length === 1, `C2 ronda ${i}: debe prosperar exactamente una (${rs.map((r) => r.ok + r.err)})`);
  check(rs.some((r) => /NOT_YOUR_TURN|HAND_NOT_READY/.test(r.err)), `C2 ronda ${i}: la perdedora debe fallar limpia`);
  check(Number(q(`select count(*) from cdp.actions a join cdp.hands h on h.id=a.hand_id where h.room_id='${room}'`)) === 1, `C2 ronda ${i}: se registraron varias acciones`);
  check(conserved(room), `C2 ronda ${i}: fichas no conservadas`);
}
console.log('✓ concurrencia C2: fold vs raise simultáneos → exactamente una acción (15 rondas)');

// C2b: ambos jugadores actúan a la vez (A call vs B check/call): B nunca puede actuar fuera de turno
for (let i = 0; i < 10; i++) {
  const room = rig();
  const rs = await Promise.all([
    conn(as(1, `select public.cdp_act('${room}','call',null,'${uuid()}')::text;`)),
    conn(as(2, `select public.cdp_act('${room}','check',null,'${uuid()}')::text;`)),
  ]);
  const st = q(`select street||':'||(select string_agg(action,',' order by id) from cdp.actions a where a.hand_id=h.id) from cdp.hands h where room_id='${room}'`);
  check(['flop:call,check', 'preflop:call'].includes(st) && (st === 'flop:call,check' ? rs.every((r) => r.ok) : rs[0].ok && /NOT_YOUR_TURN/.test(rs[1].err)), `C2b ronda ${i}: estado inesperado ${st} / ${rs.map((r) => r.err)}`);
  check(conserved(room), `C2b ronda ${i}: fichas no conservadas`);
}
console.log('✓ concurrencia C2b: A y B simultáneos → B solo actúa tras A (10 rondas)');

// C3: ambos "listos" a la vez → una sola mano repartida
for (let i = 0; i < 10; i++) {
  q('delete from cdp.rooms where creator = t.u(1)');
  const out = q(`${as(1, "select public.cdp_create_room('2468')->>'code'")}`);
  const room = q(`select id from cdp.rooms where code='${out}'`);
  q(as(2, `select public.cdp_join_room('${out}')`));
  const rs = await Promise.all([1, 2].map((n) => conn(as(n, `select public.cdp_ready('${room}')::text;`))));
  check(rs.every((r) => r.ok), `C3 ronda ${i}: ${rs.map((r) => r.err)}`);
  check(q(`select count(*)||'/'||max(hand_no) from cdp.hands where room_id='${room}'`) === '1/1', `C3 ronda ${i}: se repartió más de una mano`);
  check(q(`select count(*) from cdp.hole_cards c join cdp.hands h on h.id=c.hand_id where h.room_id='${room}'`) === '2', `C3 ronda ${i}: cartas duplicadas`);
}
console.log('✓ concurrencia C3: ready simultáneo → una sola mano y un solo reparto (10 rondas)');

// C4: dos usuarios se unen a la vez → solo uno ocupa el asiento 2
for (let i = 0; i < 10; i++) {
  q('delete from cdp.rooms where creator = t.u(1)');
  const code = q(as(1, "select public.cdp_create_room('2468')->>'code'"));
  const rs = await Promise.all([2, 3].map((n) => conn(as(n, `select public.cdp_join_room('${code}')::text;`))));
  check(rs.filter((r) => r.ok).length === 1 && rs.some((r) => r.err.includes('ROOM_FULL')), `C4 ronda ${i}: ${rs.map((r) => r.ok + r.err)}`);
  check(q(`select count(*) from cdp.members m join cdp.rooms r on r.id=m.room_id where r.code='${code}'`) === '2', `C4 ronda ${i}: miembros incorrectos`);
}
console.log('✓ concurrencia C4: unión simultánea → un solo Delilah, el otro ROOM_FULL (10 rondas)');

// C5: el bloqueo de fila serializa de verdad: A mantiene la transacción abierta 1,5 s; la acción de B espera y luego es válida
{
  const room = rig();
  const a = conn(as(1, `begin;\nselect public.cdp_act('${room}','call',null,'${uuid()}')::text;\nselect pg_sleep(1.5);\ncommit;`));
  await new Promise((r) => setTimeout(r, 500));
  const b = await conn(as(2, `select public.cdp_act('${room}','check',null,'${uuid()}')::text;`));
  await a;
  check(b.ok, `C5: la acción de B debía ser válida tras el commit de A (${b.err})`);
  check(b.ms >= 900, `C5: B no esperó el bloqueo (${b.ms} ms)`);
  check(q(`select street from cdp.hands where room_id='${room}'`) === 'flop', 'C5: no avanzó al flop');
  console.log(`✓ concurrencia C5: la acción de B esperó ${b.ms} ms al bloqueo de A y se ejecutó después (FOR UPDATE efectivo)`);
}
console.log('Todas las pruebas de concurrencia pasaron.');

// ── Descripción de mano en pantalla (src/lib/hand.ts) vs evaluador SQL ──
const { describe } = await import('../src/lib/hand.ts');
const known = [
  [['Ks', '2c', '4d', '8h', 'Kd'], 'Pareja de Reyes'], [['Kh', 'Kd'], 'Pareja de Reyes'], [['As', 'Kd'], 'Carta alta: As'],
  [['8s', '8h', '8d', '2c', '4d', 'Kc', '9h'], 'Trío de Ochos'], [['As', '2c', '3d', '4h', '5s'], 'Escalera al Cinco'],
  [['9h', '8h', '7h', '6h', '5h', '2c', '2d'], 'Escalera de color al Nueve'], [['As', 'Ks', 'Qs', 'Js', 'Ts'], 'Escalera real'],
  [['3s', '3h', '3d', '9c', '9d', '9h', '2c'], 'Full de Nueves y Treses'], [['Ah', 'Kh', '9h', '4h', '2h', 'Kc', 'Kd'], 'Color al As'],
  [['Qs', 'Qh', '4d', '4c', '2h', '9c', '9d'], 'Doble pareja de Reinas y Nueves'], [['7s', '7h', '7d', '7c', '2h'], 'Póker de Sietes'],
];
for (const [c, t] of known) check(describe(c).text === t, `descripción: ${c.join(' ')} → esperado "${t}", obtenido "${describe(c).text}"`);
const deck = ['2', '3', '4', '5', '6', '7', '8', '9', 'T', 'J', 'Q', 'K', 'A'].flatMap((r) => ['s', 'h', 'd', 'c'].map((u) => r + u));
const rnd = [];
for (let i = 0; i < 600; i++) { const d = [...deck].sort(() => Math.random() - 0.5); rnd.push(d.slice(0, [5, 7][i % 2])); }
// fuerza más manos de categorías raras para que el cotejo no sea solo carta alta/pareja
for (let i = 0; i < 100; i++) { const r = deck[Math.floor(Math.random() * 52)][0], f = ['s', 'h', 'd', 'c'].sort(() => Math.random() - 0.5);
  rnd.push([r + f[0], r + f[1], r + f[2], ...[...deck].filter((c) => c[0] !== r).sort(() => Math.random() - 0.5).slice(0, [2, 4][i % 2])]); }
const sqlCats = q(`select string_agg((cdp.best_hand(string_to_array(h, ' ')) / 759375)::text, ',') from unnest(array[${rnd.map((h) => `'${h.join(' ')}'`).join(',')}]) h`).split(',');
const diff = rnd.filter((h, i) => describe(h).cat !== Number(sqlCats[i]));
console.log('  (el servidor solo evalúa 5 o 7 cartas; con 6 su evaluador no está definido y el juego nunca lo usa)');
check(diff.length === 0, `descripción vs SQL: ${diff.length} discrepancias, p. ej. ${diff[0]?.join(' ')}`);
console.log(`✓ descripción de mano: ${known.length} casos conocidos y ${rnd.length} manos al azar coinciden con el evaluador SQL`);
cleanup();
