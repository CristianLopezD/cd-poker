# S&D Poker — Informe de auditoría (fase 2)

Alcance: migración `20261216000000_cdp_poker_engine.sql`, RPC `cdp_*`, permisos, motor heads-up, concurrencia e interfaz. Sin despliegue. Los hallazgos corregidos se reverificaron con las pruebas indicadas.

## Qué se probó y dónde (no mezclar)

| Entorno | Qué | Resultado |
|---|---|---|
| **Local — Postgres 16 en Docker** | 149 comprobaciones SQL (`tests/db/10,20,30`), migración aplicada 2 veces | OK |
| **Local — Docker, conexiones independientes** | 6 escenarios de concurrencia, 55 rondas (`scripts/test-db.mjs`) | OK |
| **Local — Edge + shim de Supabase** | 38 comprobaciones, 2 contextos móviles 375 px (`scripts/ui-test.mjs`), capturas en `qa/screenshots/` | OK |
| **Supabase real** | — | **NO realizado** |
| **Dos dispositivos físicos** | — | **NO realizado** |

El shim imita Auth anónima y `/rpc` y ejecuta las funciones reales con rol `authenticated`, pero **no es Supabase**: no tiene Realtime, ni PostgREST, ni los privilegios por defecto reales.

## Hallazgos

**CRÍTICO: ninguno encontrado.** (No se detectó forma de leer cartas ajenas, cambiar stacks, actuar por el otro ni apropiarse de un asiento en las pruebas locales; ver "Límites".)

### ALTO

**A1 — Token de recuperación borrado ante cualquier fallo.**
- Función: `loadRooms` en `src/App.tsx`.
- Riesgo: un fallo de red durante la recuperación automática eliminaba el token de `localStorage` y el asiento quedaba irrecuperable.
- Corrección: solo se borra si el servidor responde `RECOVERY_FAILED`.
- Prueba: la ruta feliz (sesión perdida → recupera asiento y cartas) pasa en la prueba de UI. **El caso "fallo de red conserva el token" no tiene prueba automática**; se verificó solo por revisión de código.

**A2 — Sin límite de intentos para código de sala y token.**
- Funciones: `cdp_join_room`, `cdp_recover_seat`.
- Riesgo: adivinar códigos de sala abiertos (32^6) para ocupar el asiento de Delilah antes que el invitado.
- Corrección: tabla `cdp.attempts`; 10 fallos / 10 min por usuario → `TOO_MANY_ATTEMPTS`. Los fallos se devuelven como valor (`{error}`) porque un `RAISE` revertiría el registro del intento.
- Prueba: `30_audit.sql` (intento 11 bloqueado, otro usuario no afectado, recuperación comparte el límite). OK.
- Residual: el límite es por usuario; con sesiones anónimas nuevas se elude. Depende del límite de altas anónimas por IP de Supabase (no verificado).

### MEDIO

**M1 — Aislamiento de `cdp` basado solo en "no expuesto".**
- Riesgo: si alguien añadiera `cdp` a los esquemas expuestos o cambiaran los privilegios por defecto, los grants implícitos podrían abrir tablas/funciones.
- Corrección: `REVOKE` explícito sobre tablas, secuencias y funciones de `cdp` + `ALTER DEFAULT PRIVILEGES`.
- Prueba: consultas a `information_schema` (ningún grant a anon/authenticated/PUBLIC), RLS activo en todas las tablas, `authenticated` no puede ejecutar `cdp.me()`, `cdp.new_deck()` ni `cdp.settle()`. OK.

**M2 — `action_id` único global.**
- Tabla: `cdp.actions`.
- Riesgo: el mismo UUID en otra sala provocaba un error de clave duplicada (fuga de existencia/denegación).
- Corrección: unicidad por `(hand_id, action_id)`.
- Prueba: mismo `action_id` en dos salas → ambas acciones se ejecutan. OK.

**M3 — Chat y nueva partida en sala cerrada.**
- Funciones: `cdp_send_chat`, `cdp_new_game`. Corrección: `ROOM_CLOSED`. Prueba: `30_audit.sql`. OK.

**M4 — `crypto.randomUUID` no existe fuera de contexto seguro.**
- Riesgo: al probar por `http://IP-LAN` en un teléfono, cada acción fallaba.
- Corrección: `newId()` con `getRandomValues`.
- Prueba: **no verificada en HTTP real**; la prueba de UI usa `localhost` (contexto seguro).

**M5 — El aviso de error desaparecía al instante.** *(hallado por la prueba de UI)*
- Causa: `refresh()` borraba el error justo después del fallo.
- Corrección: el error solo se limpia al iniciar otra acción, al pulsarlo o a los 8 s. Aviso movido arriba en móvil para no tapar controles.
- Prueba: UI (error visible tras red caída; reintento OK). OK.

**M6 — Doble clic y reintentos.**
- Corrección: cerrojo síncrono (`useRef`) y reutilización del `action_id` al reintentar la misma acción tras un fallo.
- Prueba: UI (el reintento usa el mismo `action_id` y la igualación se registra una vez) + SQL (triple envío = una ejecución) + concurrencia C1. OK.

**M7 — Mesa móvil con elementos solapados.** *(hallado revisando capturas, no por aserciones)*
- La ficha de dealer y los asientos pisaban el bote y el estado; el hueco del river parecía una carta.
- Corrección: alto de mesa 460–480 px y CSS del hueco vacío.
- Prueba: captura `04-mesa-preflop-B.png` revisada visualmente. No hay aserción automática de solapamiento.

### BAJO

- **B1 — Enumeración de códigos.** `ROOM_FULL` vs `ROOM_NOT_FOUND` revela si un código existe. Aceptado; mitigado por A2.
- **B2 — "Cerrar sesión" conserva los tokens de recuperación** en el dispositivo; en un equipo compartido el siguiente usuario recuperaría el asiento. Documentado, no cambiado.
- **B3 — Sin límite de mensajes de chat ni caducidad de salas abiertas.** Posible crecimiento de datos. No corregido.
- **B4 — Documentación** decía token de 256 bits; la entropía real es ~244 bits (dos UUID v4). Corregido.
- **B5 — Una mano "gratis" permite `fold` con `to_call = 0`.** Legal en póker; se mantiene.
- **B6 — La ficha impar** en empate nunca ocurre en heads-up (el bote siempre es par); el código de reparto del impar es inalcanzable y no está probado.

## Auditoría del motor heads-up
Verificado con pruebas: dealer = SB y actúa primero preflop; el no-dealer actúa primero postflop; el botón alterna; check/call/bet/raise/fold inválidos rechazados; mínimos de apuesta y re-subida; `INSUFFICIENT_STACK`; all-in desigual con devolución de lo no igualado; all-in corto como ciega grande y como small blind; all-in corto postflop sin posibilidad de re-subir; run-out automático; showdown; empate; conservación de fichas; 40 manos sin trucar (52 cartas únicas, 9 distintas al final, fichas = 2000); fin de partida y nueva partida; cierre con mano activa.
**Side pots:** con dos jugadores solo existen bote principal y fichas no igualadas (devueltas). No hay side pots de más de dos niveles porque no hay más jugadores.

## Concurrencia
Real, con procesos `psql` independientes: (C1) mismo `action_id` simultáneo → una ejecución; (C2) fold vs raise del mismo jugador → exactamente una; (C2b) A y B a la vez → B solo tras A; (C3) ready simultáneo → una sola mano y un reparto; (C4) unión simultánea → un solo asiento 2; (C5) una transacción abierta 1,5 s hace esperar a la otra (~1,2 s) y esta se ejecuta después (el `FOR UPDATE` es efectivo).
Límite: es un Postgres local de una sola instancia; no incluye PgBouncer/pooler de Supabase ni latencias de red.

## Migración
- Repetible: aplicada dos veces sin error (`IF NOT EXISTS`, `CREATE OR REPLACE`, `DROP POLICY IF EXISTS`).
- No destructiva: no hay `DROP`/`DELETE`/`ALTER` sobre objetos previos; no toca tablas ni RPC heredadas.
- Conflictos: usa nombres nuevos (`cdp`, `cdp_*`, `public.cdp_room_events`). Si ya existiera en remoto un objeto con esos nombres y otra forma, `IF NOT EXISTS` lo omitiría en silencio. **No se pudo comprobar en remoto.**
- `SECURITY DEFINER`: todas fijan `search_path = ''` (verificado por consulta al catálogo). `EXECUTE` solo para `authenticated`.
- La migración no estaba aplicada en remoto, por lo que se editó en el sitio (no hay datos que migrar).

## Límites: lo que NO está verificado
1. **RLS y permisos con usuarios reales de Supabase.** Se probó con roles `anon`/`authenticated` creados a mano y `auth.uid()` simulado. Los privilegios por defecto, PostgREST, el esquema expuesto y el rol real de los usuarios anónimos pueden diferir.
2. **Realtime.** No existe en el shim. La suscripción, la política RLS de `cdp_room_events` sobre Realtime y la reconexión por WebSocket no se han ejecutado. El indicador mostró "RECONECTANDO" durante toda la prueba. La resincronización se probó solo forzando el evento `online`.
3. **Dos dispositivos reales**, iOS/Safari, Android/Chrome, teclado virtual, notch/safe areas: no probados. Solo Edge (Chromium) emulando 375×700.
4. **Estados de carga y desconexión prolongada** probados solo parcialmente (fallo puntual de una RPC). No se probó perder y recuperar red de forma sostenida.
5. **Tablas heredadas** del proyecto remoto: no auditadas (sin acceso).
6. **Anonymous Sign-Ins y límites de Auth** de Supabase: no verificados.
7. Contexto no seguro (HTTP por LAN): corrección sin probar (M4).

## Verificación final (esta fase)
`npm run build` OK · `npm run test:db` OK (149 SQL + 6 escenarios de concurrencia) · `npm run test:ui` OK (38).

## Siguiente paso recomendado
Aplicar la migración en un **proyecto Supabase de pruebas** (o rama), activar Anonymous Sign-Ins, y repetir con usuarios reales: las pruebas de `tests/db/20` y `30` adaptadas a roles reales, Realtime entre dos teléfonos y el recorrido de `ui-test.mjs` apuntando a ese proyecto.
