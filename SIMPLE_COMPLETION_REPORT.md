# S&D Poker — Informe de finalización

## Estado en una línea
La aplicación está **terminada y probada en local**, pero **no está conectada a Supabase ni publicada**. Falta lo que solo tú puedes dar: la clave Publishable y una cuenta de hosting.

## Qué ya existía (no se rehízo nada)
Todo lo que pediste ya estaba implementado en las fases anteriores:
1. Señor crea sala privada con código.
2. Delilah entra con el código (asiento 2); un tercero recibe "sala llena".
3. Ambos en la misma mesa.
4. Cartas privadas repartidas por el servidor; cada uno ve solo las suyas.
5. Mano completa de Texas Hold'em (ciegas, flop, turn, river, showdown).
6. Pasar, igualar, apostar, subir, all-in y retirarse, validados en el servidor.
7. Ganador y empates calculados por el servidor.
8. Fichas virtuales actualizadas (no modificables desde el navegador).
9. Siguiente mano / nueva partida cuando alguien se queda sin fichas.
10. Chat sencillo.

## Qué completé en esta fase
Nada nuevo de funcionalidad: no hacía falta. Solo verifiqué, simplifiqué la documentación (README de 4 pasos) y comprobé la conexión.

## Qué sobra (no lo quité, funciona y no estorba)
Ranking e historial (simples, calculados de manos reales), límite de intentos de códigos, token de recuperación de asiento y los informes de auditoría. Si prefieres una app más pequeña, ranking/historial se pueden ocultar de la barra inferior sin tocar el servidor. No lo hice sin que lo pidas.

## Pruebas ejecutadas hoy (todas en local)
- `npm run build`: OK.
- `npm run test:db` (Postgres 16 en Docker): motor, reglas, seguridad de cartas y fichas, y concurrencia con dos conexiones: **OK**.
- `npm run test:ui` (Edge, dos móviles de 375 px): crear sala, unirse, jugar una mano completa hasta el showdown, chat, ganador, siguiente mano, recarga y recuperación: **38/38 OK**.
- Esto usa un Postgres local y un *simulador* de Supabase. **No es el Supabase real.**

## ¿Supabase conectado de verdad?
**No.** El proyecto `gczmnkdebpkomywuneuo` responde (HTTP 401: existe y exige clave), pero no tengo la clave Publishable (no hay `.env`) ni la CLI de Supabase ni permiso para tocar el panel. Por eso **no pude**: activar la autenticación anónima, aplicar la migración, ni comprobar Realtime. No hay tampoco ninguna prueba con dos teléfonos reales.

## ¿Publicada?
**No.** No hay CLI/cuenta de hosting configurada en este equipo (Vercel, Netlify, Cloudflare). La compilación está lista en `dist/`.

## Pasos que faltan (los mínimos, ~10 minutos)
1. Supabase → Authentication → Providers → activar **Anonymous Sign-Ins**.
2. Supabase → SQL Editor → ejecutar `supabase/migrations/20261216000000_cdp_poker_engine.sql`.
3. Crear `.env` con `VITE_SUPABASE_URL` (ya en `.env.example`) y la clave **Publishable** en `VITE_SUPABASE_ANON_KEY`; ejecutar `npm run build`.
4. Arrastrar `dist/` a https://app.netlify.com/drop (gratis) y abrir la URL en los dos teléfonos.
5. Añadir esa URL en Supabase → Authentication → URL Configuration.

Si algo falla al probar con los teléfonos, lo más probable es Realtime: comprueba en Supabase → Database → Replication que `cdp_room_events` está en `supabase_realtime`. Aun así el juego se resincroniza solo cada 20 s y al volver a la pestaña.

## Pendiente de seguridad (sigue siendo así)
La clave **Secret** que se compartió antes en una conversación debe **rotarse** en Supabase → Settings → API Keys. No la usé ni la guardé.
