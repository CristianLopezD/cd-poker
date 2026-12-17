-- Evaluador de manos: categorías, desempates, rueda, board plays, empates.
create or replace function t.s(c text) returns bigint language sql as $$ select cdp.best_hand(string_to_array(c, ' ')) $$;

select t.check(cdp.hand_name(t.s('As Ks Qs Js Ts 2d 3c')) = 'Escalera real', 'escalera real');
select t.check(cdp.hand_name(t.s('9h 8h 7h 6h 5h Ac Ad')) = 'Escalera de color', 'escalera de color');
select t.check(cdp.hand_name(t.s('9h 9s 9d 9c 5h Ac Ad')) = 'Póker', 'póker');
select t.check(cdp.hand_name(t.s('9h 9s 9d 5c 5h 2c 3d')) = 'Full house', 'full house');
select t.check(cdp.hand_name(t.s('Ah 9h 7h 4h 2h Kc Kd')) = 'Color', 'color');
select t.check(cdp.hand_name(t.s('9h 8s 7d 6c 5h 2c 2d')) = 'Escalera', 'escalera');
select t.check(cdp.hand_name(t.s('9h 9s 9d 6c 5h 2c Kd')) = 'Trío', 'trío');
select t.check(cdp.hand_name(t.s('9h 9s 6d 6c 5h 2c Kd')) = 'Doble pareja', 'doble pareja');
select t.check(cdp.hand_name(t.s('9h 9s 7d 6c 5h 2c Kd')) = 'Pareja', 'pareja');
select t.check(cdp.hand_name(t.s('Ah 9s 7d 6c 4h 2c Kd')) = 'Carta alta', 'carta alta');

-- Rueda A-2-3-4-5 es la escalera más baja y pierde contra 2-6.
select t.check(cdp.hand_name(t.s('Ah 2s 3d 4c 5h Kc Kd')) = 'Escalera', 'rueda es escalera');
select t.check(t.s('Ah 2s 3d 4c 5h Kc Kd') < t.s('2h 3s 4d 5c 6h Kc Kd'), 'rueda < escalera al 6');
select t.check(t.s('Ah Ks Qd Jc Th 2c 3d') > t.s('9h 8s 7d 6c 5h 2c 3d'), 'escalera al As > al 9');
-- Kickers
select t.check(t.s('Ah Ad Kc 7s 4h 3c 2d') > t.s('Ac As Qc 7d 4d 3h 2s'), 'pareja de ases: kicker K > Q');
select t.check(t.s('9h 9d Ac 7s 4h 3c 2d') < t.s('9c 9s Ac 8d 4d 3h 2s'), 'pareja: tercer kicker 8 > 7');
-- Doble pareja: mejor tercera pareja de 7 cartas
select t.check(t.s('Ah Ad Kc Ks Qh Qd 2c') = t.s('Ah Ad Kc Ks Qh 2d 3c'), 'doble pareja: se elige la mejor de tres parejas');
-- Full: trío manda
select t.check(t.s('Ah Ad Ac 2s 2h 3c 4d') > t.s('Kh Kd Kc As Ah 3c 4d'), 'full: trío de ases > trío de reyes');
-- Board plays y empate real
select t.check(t.s('2h 3d 9c 9s 9h Kc Qd') = t.s('2c 4d 9c 9s 9h Kc Qd'), 'board play empata (kicker en el board)');
select t.check(t.s('Ah Kh Qh Jh Th 2c 3d') = t.s('As Ks Qs Js Ts 2h 3h'), 'dos escaleras reales empatan');
select t.check(t.s('Ah Kh Qh Jh Th 9h 3d') = t.s('Ac Kc Qc Jc Tc 2h 3h'), 'el 9 extra no cambia la escalera real');
-- Categoría domina sobre kickers
select t.check(t.s('2h 2d 3c 3s 4h 6c 8d') > t.s('Ah Kd Qc Js 9h 7c 5d'), 'doble pareja baja > carta alta máxima');
-- Baraja: 52 únicas
select t.check((select count(distinct x) from unnest(cdp.new_deck()) x) = 52, 'baraja 52 cartas únicas');
select t.check(cdp.new_deck() <> cdp.new_deck(), 'dos barajas distintas');
