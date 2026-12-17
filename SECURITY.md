# Seguridad

- **Sin secretos en el cliente.** Solo `VITE_SUPABASE_URL` y la clave Publishable. El bundle se revisó: no contiene claves Secret/service_role.
- **Clave Secret expuesta antes en una conversación:** debe considerarse comprometida. No se usó. Rótala en Supabase → Project Settings → API Keys. No se pudo comprobar si ya fue rotada (sin acceso al panel).
- **Sin escritura directa.** El esquema `cdp` no tiene `USAGE` ni grants para `anon`/`authenticated`, y además tiene RLS activado sin políticas. Toda mutación pasa por RPC que validan `auth.uid()`, membresía, turno y estado dentro de la misma transacción.
- **Cartas privadas.** `cdp_get_state` devuelve solo las cartas del llamador. Las del rival solo aparecen en `result.cards` si hubo showdown. El mazo no sale de `cdp`. Tras un fold no se revelan.
- **Realtime.** Solo se publica `cdp_room_events` (`room_id`, contador), con política RLS de lectura para miembros.
- **Aleatoriedad.** El mazo se baraja en servidor ordenando por `gen_random_uuid()` (CSPRNG de Postgres).
- **Suplantación.** El asiento lo fija el servidor; no hay `display_name` libre. Recuperar un asiento exige el token de ~244 bits de entropía (solo se guarda su hash) y rota el token.
- **Idempotencia.** Cada acción lleva un `action_id` único; un reintento no se ejecuta dos veces.
- Las funciones `SECURITY DEFINER` fijan `search_path = ''`, y `EXECUTE` se revoca a `public`/`anon`.
- Límites: 5 salas abiertas por usuario; chat ≤ 1000 caracteres; el chat se renderiza como texto (React escapa).

## Pendiente / riesgos conocidos

- **Tablas heredadas sin auditar.** No pude inspeccionar el proyecto remoto. La política de inserción de `players` que permitía elegir `display_name` libremente (señalada en la orden maestra) sigue ahí si existe; la app nueva ya no usa esas tablas. Recomendado: revocar `INSERT/UPDATE/DELETE` a `authenticated` en las tablas heredadas y quitarlas de la publicación Realtime.
- **Límite de intentos por usuario, no por IP:** el código de sala (32^6) y el token (~244 bits) hacen inviable la fuerza bruta; además hay límite de 10 fallos/10 min por usuario (`TOO_MANY_ATTEMPTS`). Un atacante puede crear sesiones anónimas nuevas: confía en el límite de altas anónimas por IP de Supabase (revisar en Auth → Rate Limits).
- Si se borra `localStorage` y la sesión anónima a la vez, el asiento es irrecuperable (por diseño; no hay identidad que lo respalde).
