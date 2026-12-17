// Prueba de interfaz en navegador real (Edge) con DOS contextos móviles (uno por jugador).
// ⚠ NO usa Supabase real: un shim local imita Auth anónima y /rpc y ejecuta las RPC REALES de la migración
//   sobre un Postgres 16 en Docker. Realtime (WebSocket) NO existe en el shim: la resincronización se fuerza.
import { spawnSync } from 'node:child_process';
import { createServer } from 'node:http';
import { readFileSync, existsSync, mkdirSync } from 'node:fs';
import { extname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import pg from 'pg';
import { chromium } from 'playwright-core';

const NAME = 'cdp-ui-pg', PG_PORT = 54329, API = 54330, WEB = 54331;
const root = fileURLToPath(new URL('..', import.meta.url));
const shots = join(root, 'qa', 'screenshots'); mkdirSync(shots, { recursive: true });
const sh = (a, input) => spawnSync('docker', a, { input, encoding: 'utf8' });
const results = []; const problems = [];
const ok = (m) => { results.push(m); console.log('✓', m); };
const bad = (m) => { problems.push(m); console.error('✗', m); };
const expect = (c, m) => (c ? ok(m) : bad(m));
let server, web, browser;
const cleanup = async () => { try { await browser?.close(); } catch {} server?.close(); web?.close(); sh(['rm', '-f', NAME]); };

// ── Postgres con la migración real ──
sh(['rm', '-f', NAME]);
if (sh(['run', '-d', '--name', NAME, '-p', `${PG_PORT}:5432`, '-e', 'POSTGRES_PASSWORD=test', 'postgres:16-alpine']).status) throw new Error('docker run');
for (let i = 0; i < 40; i++) { if (sh(['exec', NAME, 'psql', '-U', 'postgres', '-c', 'select 1']).status === 0) break; await new Promise((r) => setTimeout(r, 500)); }
for (const f of ['tests/db/00_setup.sql', 'supabase/migrations/20261216000000_cdp_poker_engine.sql', 'supabase/migrations/20261217000000_cdp_global_tally.sql', 'supabase/migrations/20261218000000_cdp_tally_pin.sql', 'supabase/migrations/20261219000000_cdp_create_room_pin.sql', 'supabase/migrations/20261220000000_cdp_tally_hands.sql']) {
  const r = sh(['exec', '-i', NAME, 'psql', '-U', 'postgres', '-v', 'ON_ERROR_STOP=1', '-q'], readFileSync(join(root, f), 'utf8'));
  if (r.status) { console.error(r.stderr); await cleanup(); process.exit(1); }
}
const pool = new pg.Pool({ connectionString: `postgres://postgres:test@localhost:${PG_PORT}/postgres`, max: 6 });
sh(['exec', '-i', NAME, 'psql', '-U', 'postgres', '-q'], "insert into cdp.config values ('tally_pin_sha256', cdp.hash_token('2468'));"); // PIN de prueba; el real nunca está en el repo

// ── Shim de Supabase (Auth anónima + RPC) ──
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt = (sub) => `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64({ sub, role: 'authenticated', aud: 'authenticated', is_anonymous: true, exp: Math.floor(Date.now() / 1000) + 3600 })}.sig`;
const subOf = (h) => JSON.parse(Buffer.from((h || '').replace('Bearer ', '').split('.')[1], 'base64url').toString()).sub;
let anonCount = 0;
const session = (id) => ({ access_token: jwt(id), token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: `r-${id}`,
  user: { id, aud: 'authenticated', role: 'authenticated', email: '', is_anonymous: true, app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() } });
server = createServer(async (req, res) => {
  const cors = { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' };
  if (req.method === 'OPTIONS') { res.writeHead(204, cors); return res.end(); }
  let body = ''; for await (const c of req) body += c;
  const send = (code, obj) => { res.writeHead(code, { ...cors, 'content-type': 'application/json' }); res.end(obj === undefined ? '' : JSON.stringify(obj)); };
  try {
    if (req.url.startsWith('/auth/v1/signup')) return send(200, session(`00000000-0000-0000-0000-${String(++anonCount + 100).padStart(12, '0')}`));
    if (req.url.startsWith('/auth/v1/token')) { const t = JSON.parse(body).refresh_token; return send(200, session(t.slice(2))); }
    const m = req.url.match(/^\/rest\/v1\/rpc\/(cdp_[a-z_]+)/);
    if (m) {
      const args = body ? JSON.parse(body) : {}; const keys = Object.keys(args);
      if (!keys.every((k) => /^p_[a-z_]+$/.test(k))) return send(400, { message: 'bad args' });
      const client = await pool.connect();
      try {
        await client.query('begin');
        await client.query("select set_config('request.jwt.claim.sub', $1, true)", [subOf(req.headers.authorization)]);
        await client.query('set local role authenticated');
        const r = await client.query(`select public.${m[1]}(${keys.map((k, i) => `${k} => $${i + 1}`).join(',')}) as r`, keys.map((k) => args[k]));
        await client.query('commit');
        const v = r.rows[0].r; return v == null ? (res.writeHead(204, cors), res.end()) : send(200, v);
      } catch (e) { await client.query('rollback'); return send(400, { code: e.code, message: e.message, details: null, hint: null }); }
      finally { client.release(); }
    }
    send(404, { message: 'no existe en el shim' });
  } catch (e) { send(500, { message: String(e) }); }
}).listen(API);

// ── Build de la app apuntando al shim + servidor estático ──
const b = spawnSync('npx', ['vite', 'build', '--outDir', 'dist-test'], { cwd: root, shell: true, encoding: 'utf8',
  env: { ...process.env, VITE_SUPABASE_URL: `http://localhost:${API}`, VITE_SUPABASE_ANON_KEY: 'sb_publishable_localtest' } });
if (b.status) { console.error(b.stdout, b.stderr); await cleanup(); process.exit(1); }
const mime = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json' };
web = createServer((req, res) => { let f = join(root, 'dist-test', req.url.split('?')[0]); if (!existsSync(f) || f.endsWith('dist-test\\') || f.endsWith('dist-test/')) f = join(root, 'dist-test', 'index.html');
  res.writeHead(200, { 'content-type': mime[extname(f)] || 'text/plain' }); res.end(readFileSync(f)); }).listen(WEB);

// ── Navegador ──
browser = await chromium.launch({ executablePath: 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', headless: true });
const mobile = { viewport: { width: 375, height: 700 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true };
async function open(label) {
  const ctx = await browser.newContext(mobile); const page = await ctx.newPage();
  page.label = label; page.errors = []; page.rpc = [];
  page.on('pageerror', (e) => page.errors.push(String(e)));
  page.on('console', (m) => { if (m.type() === 'error' && !/WebSocket|websocket|ERR_CONNECTION|Failed to load resource|net::/.test(m.text())) page.errors.push(m.text()); });
  page.on('response', async (r) => { if (r.url().includes('/rpc/')) { try { page.rpc.push({ fn: r.url().split('/rpc/')[1], body: await r.text() }); } catch {} } });
  await page.goto(`http://localhost:${WEB}/`); return { ctx, page };
}
const sync = async (p) => { await p.evaluate(() => window.dispatchEvent(new Event('online'))); await p.waitForTimeout(450); };
const noOverflow = async (p, name) => expect(await p.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1), `${name}: sin scroll horizontal a 375 px`);

try {
  let pa;
  const A = await open('Señor'), B = await open('Delilah');
  pa = A.page; const pb = B.page;

  // Marcador global visible en el lobby y contador manual de pagadas
  await pa.getByText('MARCADOR GLOBAL').waitFor();
  expect((await pa.locator('.tally').innerText()).includes('0 partidas jugadas'), 'lobby: marcador global visible (0 partidas jugadas)');
  expect((await pa.getByRole('button', { name: /Sumar un pago/ }).count()) === 0, 'sin PIN no hay botones para modificar pagadas');
  const pinHtml = await pa.content();
  expect(!pinHtml.includes('2468') && !/[0-9a-f]{64}/.test(pinHtml), 'el HTML de la página no contiene el PIN ni ningún hash');
  await pa.getByRole('button', { name: /EDITAR PAGADAS/ }).click();
  await pa.getByLabel('PIN', { exact: true }).fill('0000'); await pa.getByRole('button', { name: /DESBLOQUEAR/ }).click();
  await pa.getByText('PIN incorrecto.').waitFor(); ok('PIN incorrecto → mensaje y sigue bloqueado');
  expect((await pa.getByRole('button', { name: /Sumar un pago/ }).count()) === 0, 'tras PIN incorrecto siguen sin aparecer los botones');
  await pa.getByLabel('PIN', { exact: true }).fill('2468'); await pa.getByRole('button', { name: /DESBLOQUEAR/ }).click();
  await pa.getByRole('button', { name: 'Sumar un pago de Señor' }).click(); await pa.waitForTimeout(400);
  expect((await pa.locator('.tally-row').first().innerText()).includes('Pagó 1 de 0'), 'con PIN correcto: +1 a Señor se guarda');
  await pa.getByRole('button', { name: 'Sumar un pago de Delilah' }).click(); await pa.getByRole('button', { name: 'Quitar un pago de Delilah' }).click(); await pa.waitForTimeout(400);
  expect((await pa.locator('.tally-row').nth(1).innerText()).includes('Pagó 0 de 0'), 'con PIN correcto: +1 y −1 a Delilah vuelve a 0');
  await pa.getByRole('button', { name: 'BLOQUEAR' }).click();
  expect((await pa.getByRole('button', { name: /Sumar un pago/ }).count()) === 0, 'BLOQUEAR vuelve a ocultar los botones');
  await pa.screenshot({ path: join(shots, '00-lobby-marcador.png') }); await noOverflow(pa, 'lobby con marcador');
  // Lobby y creación
  await pa.getByRole('button', { name: /CREAR MESA/ }).waitFor();
  await pa.screenshot({ path: join(shots, '01-lobby.png') }); await noOverflow(pa, 'lobby');
  await pa.getByRole('button', { name: /CREAR MESA/ }).click();
  await pa.getByRole('button', { name: /CANCELAR/ }).click();
  expect((await pa.getByLabel('PIN de la mesa').count()) === 0 && (await pa.locator('.code-pill').count()) === 0, 'cancelar no crea mesa');
  await pa.getByRole('button', { name: /CREAR MESA/ }).click();
  expect(await pa.getByRole('button', { name: /CONFIRMAR/ }).isDisabled(), 'sin PIN no se puede confirmar');
  await pa.getByLabel('PIN de la mesa').fill('0000'); await pa.getByRole('button', { name: /CONFIRMAR/ }).click();
  await pa.getByText('PIN incorrecto.').waitFor();
  expect((await pa.locator('.code-pill').count()) === 0, 'PIN incorrecto no crea mesa');
  await pa.getByLabel('PIN de la mesa').fill('2468'); await pa.getByRole('button', { name: /CONFIRMAR/ }).click();
  await pa.locator('.code-pill span').waitFor();
  const code = (await pa.locator('.code-pill span').innerText()).trim();
  expect(/^[A-Z2-9]{6}$/.test(code), `crear sala muestra código válido (${code.length} caracteres)`);
  expect((await pa.locator('.room-heading').innerText()).includes('SEÑOR'), 'el creador ve que es SEÑOR');

  // Unirse
  expect((await pa.getByRole('button', { name: /COMPARTIR ENLACE/ }).count()) === 1, 'el creador ve el botón COMPARTIR ENLACE');
  await pb.goto(`http://localhost:${WEB}/?join=${code}`);   // enlace de invitación: entra directo, sin escribir el código
  await pb.locator('.room-heading').waitFor();
  expect(!pb.url().includes('join='), 'el código se quita de la barra de direcciones');
  expect((await pb.locator('.room-heading').innerText()).includes('DELILAH'), 'quien se une ve que es DELILAH');
  // Código inexistente
  const C = await open('Intruso');
  await C.page.getByLabel('Código de sala').fill('ZZZZZZ'); await C.page.getByRole('button', { name: /ENTRAR/ }).click();
  await C.page.getByRole('alert').waitFor();
  expect((await C.page.getByRole('alert').innerText()).includes('No existe'), 'código inexistente → mensaje claro');
  // Sala llena
  await C.page.getByLabel('Código de sala').fill(code); await C.page.getByRole('button', { name: /ENTRAR/ }).click();
  await C.page.getByText('ya tiene dos jugadores').waitFor();
  ok('tercer jugador → "La sala ya tiene dos jugadores"');
  await C.ctx.close();

  // Listos → mano
  await pa.screenshot({ path: join(shots, '02-sala-espera.png') });
  await sync(pa);
  await pa.getByRole('button', { name: /ESTOY LISTO/ }).click();
  await pb.getByRole('button', { name: /ESTOY LISTO/ }).click();
  await sync(pa); await sync(pb);
  await pa.locator('.hole-row .pcard').first().waitFor();
  expect((await pa.locator('.hole-row .cards').nth(1).locator('.pcard:not(.back)').count()) === 2, 'A ve sus 2 cartas');
  expect((await pa.locator('.hole-row .cards').nth(0).locator('.pcard.back').count()) === 2, 'A ve las 2 cartas del rival boca abajo');
  expect((await pb.locator('.hole-row .cards').nth(0).locator('.pcard.back').count()) === 2, 'B ve las 2 cartas de A boca abajo');
  expect(/Llevas: (Pareja|Carta alta)/.test(await pa.locator('.my-hand').first().innerText()), 'preflop: A ve qué lleva ("Llevas: …")');
  await pa.screenshot({ path: join(shots, '03-mesa-preflop-A.png'), fullPage: true }); await pb.screenshot({ path: join(shots, '04-mesa-preflop-B.png'), fullPage: true });
  await noOverflow(pa, 'mesa A'); await noOverflow(pb, 'mesa B');

  // Cartas reales según la base de datos
  const hole = (await pool.query(`select seat, cards from cdp.hole_cards order by seat`)).rows;
  const cards1 = hole[0].cards, cards2 = hole[1].cards;
  const seen = (p, cards) => p.rpc.some((r) => cards.some((c) => r.body.includes(`"${c}"`)));
  // en preflop ninguna respuesta de A debe contener cartas de B, y viceversa
  expect(!seen(pa, cards2) && seen(pa, cards1), 'respuestas de red de A: contienen sus cartas y NO las de B (preflop)');
  expect(!seen(pb, cards1) && seen(pb, cards2), 'respuestas de red de B: contienen sus cartas y NO las de A (preflop)');

  // Turno: solo el actor ve controles
  const hasCtl = async (p) => (await p.getByRole('button', { name: /RETIRARSE/ }).count()) > 0;
  expect((await hasCtl(pa)) && !(await hasCtl(pb)), 'solo el jugador con turno (dealer/SB = Señor) ve los controles');

  // Fallo de red en una acción + reintento con el MISMO action_id
  const bodies = [];
  await pa.route('**/rpc/cdp_act', async (r) => { bodies.push(r.request().postData()); await r.abort(); });
  await pa.getByRole('button', { name: /IGUALAR/ }).click();
  await pa.getByRole('alert').waitFor();
  ok('acción con red caída → aviso de error visible');
  await pa.unroute('**/rpc/cdp_act');
  pa.on('request', (r) => { if (r.url().includes('cdp_act')) bodies.push(r.postData()); });
  await pa.getByRole('alert').click();
  await pa.getByRole('button', { name: /IGUALAR/ }).click();
  await pa.waitForTimeout(600);
  const ids = bodies.map((x) => JSON.parse(x).p_action_id);
  expect(ids.length === 2 && ids[0] === ids[1], 'el reintento tras el fallo reutiliza el mismo action_id');
  const calls = (await pool.query(`select count(*)::int n from cdp.actions where action='call'`)).rows[0].n;
  expect(calls === 1, 'la igualación se registró una sola vez');

  // Subida desde B (BB): B hace raise con el panel de apuesta
  await sync(pb);
  await pb.locator('.bet-panel').waitFor();
  await pb.screenshot({ path: join(shots, '05-controles-apuesta.png') });
  await pb.getByLabel('Cantidad').fill('5');
  await pb.getByLabel('Cantidad').fill('40');
  await pb.getByRole('button', { name: /SUBIR 40/ }).click();
  await pb.waitForTimeout(500); await sync(pa);
  expect((await pa.locator('.pot-label').innerText()).includes('50'), 'bote = 50 tras subida a 40 (10 + 40)');
  expect((await pa.getByRole('button', { name: /IGUALAR 30/ }).count()) === 1, 'A ve IGUALAR 30');

  // Chat entre dispositivos + XSS
  const nav = (p, n) => p.locator('.bottom-nav').getByRole('button', { name: n });
  await pa.locator('.chat-compose input').fill('hola <img src=x onerror="window.__xss=1">');
  await pa.locator('.chat-compose button').click();
  await sync(pb);
  expect((await pb.locator('.chat-bubble p').last().innerText()).includes('<img'), 'el chat llega a B como texto');
  expect((await pb.locator('.chat-bubble img').count()) === 0 && !(await pb.evaluate(() => window.__xss)), 'el chat no ejecuta HTML (XSS)');
  await pb.locator('.chat-compose input').fill('x'.repeat(1200));
  expect((await pb.locator('.chat-compose input').inputValue()).length === 1000, 'el campo limita a 1000 caracteres');
  await pb.screenshot({ path: join(shots, '06-chat.png') });

  // Jugar hasta el final (call/check)
  await pa.getByRole('button', { name: /IGUALAR 30/ }).click(); await pa.waitForTimeout(400);
  const preShowdown = { a: pa.rpc.length, b: pb.rpc.length };
  for (let i = 0; i < 12; i++) {
    await sync(pa); await sync(pb);
    if (await pa.locator('.result-panel').count()) break;
    for (const p of [pa, pb]) {
      if (await p.getByRole('button', { name: /RETIRARSE/ }).count()) {
        preShowdown.a = pa.rpc.length; preShowdown.b = pb.rpc.length;
        const call = p.getByRole('button', { name: /IGUALAR/ });
        await ((await call.count()) ? call : p.getByRole('button', { name: /PASAR/ })).click(); await p.waitForTimeout(350);
      }
    }
  }
  await sync(pa); await sync(pb);
  await pa.locator('.result-panel').waitFor();
  expect(/gana \d+ fichas con .+\(.+:/.test(await pa.locator('.result-panel').innerText()), 'el resultado explica con qué mano se ganó');
  await pa.screenshot({ path: join(shots, '07-resultado-A.png') });
  const res = (await pool.query(`select result->>'type' t, board from cdp.hands`)).rows[0];
  expect(res.t === 'showdown' && res.board.length === 5, 'la mano llega a showdown con 5 cartas comunitarias');
  expect((await pa.locator('.community-cards .pcard:not(.empty)').count()) === 5, 'A ve las 5 cartas comunitarias');
  expect((await pb.locator('.hole-row .cards').nth(0).locator('.pcard:not(.back)').count()) === 2, 'en showdown B ve las cartas reveladas de A');
  // Antes del último movimiento, ninguna respuesta de B contenía las cartas de A
  expect(!pb.rpc.slice(0, preShowdown.b).some((r) => cards1.some((c) => r.body.includes(`"${c}"`))), 'hasta el último movimiento, B nunca recibió las cartas de A');
  const stacks = (await pool.query(`select stack from cdp.members order by seat`)).rows.map((r) => r.stack);
  expect(stacks[0] + stacks[1] === 2000, `fichas conservadas (${stacks.join(' + ')} = 2000)`);

  // Ranking e historial
  await nav(pa, /Ranking/).click(); await pa.locator('table.rank').waitFor();
  expect((await pa.locator('table.rank tbody tr').count()) === 2 && (await pa.locator('table.rank tbody tr').first().innerText()).includes('Señor'), 'ranking muestra a ambos jugadores');
  await pa.screenshot({ path: join(shots, '08-ranking.png') }); await noOverflow(pa, 'ranking');
  await nav(pa, /Historial/).click(); await pa.locator('.hist').first().waitFor();
  await pa.locator('.hist summary').first().click();
  expect((await pa.locator('.hist').first().innerText()).includes('Mano 1'), 'historial lista la mano 1');
  await pa.screenshot({ path: join(shots, '09-historial.png') }); await noOverflow(pa, 'historial');
  await nav(pa, /Ajustes/).click(); await pa.getByText('Reglas de la mesa').waitFor();
  await pa.screenshot({ path: join(shots, '10-ajustes.png') }); await noOverflow(pa, 'ajustes');
  ok('ranking, historial y ajustes renderizan en móvil');

  // Siguiente mano: el dealer alterna
  await nav(pa, /Mesa/).click();
  await pa.getByRole('button', { name: /SIGUIENTE MANO/ }).click(); await pb.getByRole('button', { name: /SIGUIENTE MANO/ }).click();
  await sync(pa); await sync(pb);
  expect((await pool.query(`select dealer_seat from cdp.hands order by hand_no`)).rows.map((r) => r.dealer_seat).join() === '1,2', 'la mano 2 la reparte Delilah (dealer alterna)');
  await pb.screenshot({ path: join(shots, '11-mano2-B.png') });

  // Recarga: la sesión persiste y se reentra desde el lobby
  await pa.reload(); await pa.getByRole('button', { name: new RegExp(code) }).waitFor();
  expect((await pa.getByRole('button', { name: new RegExp(code) }).innerText()).includes('Señor'), 'tras recargar, la sala aparece en "Tus mesas abiertas" con asiento Señor');
  await pa.screenshot({ path: join(shots, '12-lobby-reentrada.png') });

  // Sesión anónima perdida: se borra la sesión de Supabase pero no el token de recuperación → recupera el asiento
  await pa.evaluate(() => { for (const k of Object.keys(localStorage)) if (k.startsWith('sb-')) localStorage.removeItem(k); });
  await pa.reload(); await pa.getByRole('button', { name: new RegExp(code) }).waitFor();
  await pa.getByRole('button', { name: new RegExp(code) }).click(); await pa.locator('.poker-table').waitFor();
  expect((await pa.locator('.hole-row .cards').nth(1).locator('.pcard:not(.back)').count()) === 2, 'sesión perdida: A recupera su asiento y sus cartas con el token del dispositivo');
  // Un dispositivo SIN token no puede apropiarse del asiento
  const D = await open('SinToken');
  await D.page.getByLabel('Código de sala').fill(code); await D.page.getByRole('button', { name: /ENTRAR/ }).click();
  await D.page.getByText('ya tiene dos jugadores').waitFor(); ok('dispositivo sin token no puede ocupar un asiento');
  await D.ctx.close();

  // Errores de consola
  const errs = [...pa.errors, ...pb.errors];
  expect(errs.length === 0, `sin errores de JavaScript en consola (${errs.length}${errs.length ? ': ' + errs.slice(0, 3).join(' | ') : ''})`);
} catch (e) { bad(`excepción en el recorrido: ${e.message.split('\n').slice(0, 6).join(' / ')}`); try { await pa.screenshot({ path: join(shots, 'fallo.png') }); } catch {} }

console.log(`\n${results.length} comprobaciones OK, ${problems.length} problemas`);
await cleanup(); await pool.end().catch(() => {});
process.exit(problems.length ? 1 : 0);
