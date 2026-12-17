# C&D Poker — Informe de implementación

**Resumen honesto:** el código, la migración y las pruebas están terminados y auditados (fase 2) contra un Postgres 16 local. **Nada se aplicó ni se desplegó en Supabase ni en un hosting**, porque el entorno no tenía credenciales, CLI de Supabase, `.env` ni CLI de despliegue. La interfaz no se ha probado contra un Supabase real ni en un navegador.

## 1. Funcionalidades implementadas (verificadas por pruebas SQL salvo que se indique)
- Creación de sala (Señor, asiento 1) y unión por código (Delilah, asiento 2); sala llena, código inexistente, reingreso.
- Recuperación segura de asiento por token (hash en servidor, rotación).
- Texas Hold'em heads-up completo: ciegas, botón alterno, preflop/flop/turn/river, quema de cartas, fold/check/call/bet/raise/all-in, mínimos, turnos, devolución de fichas no igualadas, run-out automático, showdown, empate.
- Evaluador de manos (10 categorías, rueda, kickers, board play, empate).
- Chat privado, ranking e historial calculados desde manos terminadas, con paginación.
- Nueva partida cuando alguien se queda sin fichas; cierre de sala.
- UI React/TS responsive (lobby, mesa, chat, ranking, historial, ajustes), estado de conexión, resincronización al volver a la pestaña/red y sondeo de respaldo cada 20 s. **Sin probar en navegador.**

## 2. Archivos
Creados: `supabase/migrations/20261216000000_cdp_poker_engine.sql`, `tests/db/*.sql`, `scripts/test-db.mjs`, `src/{App,Table,Panels,main}.tsx`, `src/lib/{api,supabase}.ts`, `tsconfig.json`, `vite.config.ts`, `public/health.json`, `.gitignore`, `SECURITY.md`, este informe.
Modificados: `package.json`, `index.html`, `.env.example`, `README.md`, `src/styles.css` (ampliado, estilo conservado).
Eliminados: `src/App.jsx`, `src/main.jsx`, `src/lib/supabase.js` (maqueta v0.1 reemplazada).

## 3. Cambios en Supabase
**Ninguno aplicado.** Preparado: esquema privado `cdp` (6 tablas), `public.cdp_room_events`, 14 funciones `public.cdp_*`, tabla `cdp.attempts` (límite de intentos), política RLS de eventos, alta en `supabase_realtime`. Aditivo; no toca tablas ni RPC heredadas.

## 4. Migraciones
`20261216000000_cdp_poker_engine.sql`: **verificada** en Postgres 16 (Docker) aplicada dos veces (idempotente). **No aplicada** al proyecto `gczmnkdebpkomywuneuo`.
Limitación: no pude auditar el esquema, RLS ni publicaciones remotas. Por eso el motor es independiente de las tablas heredadas en vez de reutilizarlas.

## 5. Pruebas (actualizado en la fase 2; detalle y límites en `AUDIT_REPORT.md`)
**Locales (Postgres 16 en Docker, `npm run test:db`):** 149 comprobaciones SQL (evaluador 23, juego/seguridad 84, auditoría 42) + 6 escenarios de concurrencia con conexiones `psql` independientes (55 rondas). Todo OK.
**Locales en navegador (Edge, 2 contextos móviles de 375 px, `npm run test:ui`):** 38 comprobaciones OK contra un *shim* local de Supabase + las RPC reales. No es Supabase real y no tiene Realtime.
**`npm run build`:** OK.
**Con Supabase real:** ninguna. **Con dos dispositivos físicos:** ninguna.

## 6. Problemas detectados y corregidos
Ver `AUDIT_REPORT.md` (15 hallazgos de la fase 2 (2 altos, 7 medios, 6 bajos; ninguno crítico), corregidos o aceptados y documentados). Fase 1:
- Variable `bets`/`RETURNING INTO` sobre campo de record: reemplazado por variables locales.
- Fallos propios del arnés de pruebas (permisos del esquema de ayuda, límite de salas, comparación de JSON null): corregidos; el motor no cambió por ellos.

## 7. Despliegue
**No realizado.** Sin CLI/credenciales de hosting. `dist/` generado. Pasos en `README.md`.

## 8. Acciones humanas necesarias (en orden)
1. Activar Anonymous Sign-Ins en Supabase.
2. Aplicar la migración (`supabase db push` o SQL Editor).
3. Copiar la clave **Publishable** a `.env` (`VITE_SUPABASE_ANON_KEY`).
4. **Rotar la clave Secret** que se compartió en una conversación.
5. Probar en dos teléfonos: partida completa, chat, recarga, reconexión.
6. Desplegar `dist/` y añadir la URL en Supabase Auth → URL Configuration.
7. Revisar/revocar permisos de las tablas heredadas (ver `SECURITY.md`).

## Decisiones y desviaciones
- La entrada ya no pide elegir identidad: el rol lo determina crear (Señor) o unirse (Delilah), que es lo que exige la orden por seguridad.
- No hay temporizador de turno (era opcional).
- No se creó tabla `scores`: el ranking se calcula en vivo desde manos terminadas.
- Directorio: los archivos de referencia estaban en `C:\Code\Python\Nueva carpeta`, no en el directorio de la sesión (repo Equisoft); trabajé allí y no toqué el repo Equisoft.
- La carpeta no es un repositorio Git; no se hizo ningún commit.
