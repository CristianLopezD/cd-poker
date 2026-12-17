// Describe la mejor mano posible con las cartas dadas (2 a 7). Solo para mostrar en pantalla:
// el ganador real lo decide siempre el servidor. Se valida contra el evaluador SQL en scripts/test-db.mjs.
const SING: Record<number, string> = { 2: 'Dos', 3: 'Tres', 4: 'Cuatro', 5: 'Cinco', 6: 'Seis', 7: 'Siete', 8: 'Ocho', 9: 'Nueve', 10: 'Diez', 11: 'Jota', 12: 'Reina', 13: 'Rey', 14: 'As' };
const PLUR: Record<number, string> = { 2: 'Doses', 3: 'Treses', 4: 'Cuatros', 5: 'Cincos', 6: 'Seises', 7: 'Sietes', 8: 'Ochos', 9: 'Nueves', 10: 'Dieces', 11: 'Jotas', 12: 'Reinas', 13: 'Reyes', 14: 'Ases' };
const val = (c: string) => '23456789TJQKA'.indexOf(c[0]) + 2;

function straightHigh(ranks: number[]): number {
  const s = new Set(ranks);
  if (s.has(14)) s.add(1); // el As también cuenta como 1 (A-2-3-4-5)
  for (let hi = 14; hi >= 5; hi--) if ([0, 1, 2, 3, 4].every((i) => s.has(hi - i))) return hi;
  return 0;
}

/** cat: 8 escalera de color … 0 carta alta (misma escala que el servidor). */
export function describe(cards: string[]): { cat: number; text: string } {
  const rs = cards.map(val);
  const count = new Map<number, number>();
  rs.forEach((r) => count.set(r, (count.get(r) ?? 0) + 1));
  const atLeast = (n: number) => [...count].filter(([, c]) => c >= n).map(([r]) => r).sort((a, b) => b - a);
  const suits: Record<string, number[]> = {};
  cards.forEach((c) => (suits[c[1]] ??= []).push(val(c)));
  const flush = Object.values(suits).find((v) => v.length >= 5);
  const sf = flush ? straightHigh(flush) : 0;
  if (sf) return sf === 14 ? { cat: 8, text: 'Escalera real' } : { cat: 8, text: `Escalera de color al ${SING[sf]}` };
  const quads = atLeast(4), trips = atLeast(3), pairs = atLeast(2);
  if (quads.length) return { cat: 7, text: `Póker de ${PLUR[quads[0]]}` };
  const second = pairs.find((r) => r !== trips[0]);
  if (trips.length && second) return { cat: 6, text: `Full de ${PLUR[trips[0]]} y ${PLUR[second]}` };
  if (flush) return { cat: 5, text: `Color al ${SING[Math.max(...flush)]}` };
  const st = straightHigh(rs);
  if (st) return { cat: 4, text: `Escalera al ${SING[st]}` };
  if (trips.length) return { cat: 3, text: `Trío de ${PLUR[trips[0]]}` };
  if (pairs.length >= 2) return { cat: 2, text: `Doble pareja de ${PLUR[pairs[0]]} y ${PLUR[pairs[1]]}` };
  if (pairs.length) return { cat: 1, text: `Pareja de ${PLUR[pairs[0]]}` };
  return { cat: 0, text: `Carta alta: ${SING[Math.max(...rs)]}` };
}
