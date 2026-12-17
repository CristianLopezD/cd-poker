# S&D Poker

Mesa privada de Texas Hold'em para dos personas (**Señor** y **Delilah**), con fichas virtuales. Sin dinero real.

Señor crea una sala → Delilah entra con el código → juegan desde sus teléfonos → chat incluido.

## Puesta en marcha (4 pasos)

1. **Supabase → Authentication → Sign In / Providers →** activar **Anonymous Sign-Ins**.
2. **Supabase → SQL Editor →** pegar y ejecutar, en este orden, `supabase/migrations/20261216000000_cdp_poker_engine.sql` después `20261217000000_cdp_global_tally.sql` (marcador global) después `20261218000000_cdp_tally_pin.sql` (PIN) y por último `20261219000000_cdp_create_room_pin.sql` (crear mesa con PIN). Es seguro repetirlas y no tocan tablas antiguas.
3. Copiar `.env.example` a `.env` y poner la clave **Publishable** (Settings → API Keys) en `VITE_SUPABASE_ANON_KEY`. Nunca la Secret.
4. `npm install && npm run build`, y publicar la carpeta `dist/` en cualquier hosting estático (por ejemplo Netlify: arrastrar `dist/` a https://app.netlify.com/drop). Las dos variables `VITE_*` deben estar definidas al compilar.

Para probar en local: `npm run dev`. Para probarlo desde el teléfono usa HTTPS (hosting) o `localhost`.

Después de publicar, añade la URL en Supabase → Authentication → URL Configuration.

## PIN para editar «pagadas» y crear mesas

Solo quien conoce el PIN puede cambiar los contadores de pagadas y crear mesas (el mismo PIN). El PIN se valida en Supabase, no en la página, y su hash **no se guarda en este repositorio**. Se configura una sola vez en el SQL Editor (sustituye por el SHA-256 hexadecimal de tu PIN):

```sql
insert into cdp.config(key, value) values ('tally_pin_sha256', '<SHA256_DE_TU_PIN>')
on conflict (key) do update set value = excluded.value;
```

Para cambiar el PIN, vuelve a ejecutarlo con otro hash. Recomendado: 6 o más dígitos.

## Cómo funciona (en corto)

- El servidor (funciones SQL en Supabase) reparte, valida cada jugada y calcula el ganador. El navegador solo pide acciones y muestra su estado, así que no puede ver las cartas del rival ni cambiar fichas.
- Quien crea la sala es Señor; quien entra con el código es Delilah. Solo caben dos.
- Cada teléfono guarda un token para recuperar su asiento si se pierde la sesión.
- Reglas: 1.000 fichas, ciegas 5/10, No-Limit. Si alguien se queda sin fichas, se inicia una nueva partida.

## Pruebas (opcionales, requieren Docker)

`npm run test:db` (motor, seguridad y concurrencia) · `npm run test:ui` (navegador, dos móviles) · `npm run build`.
Detalle y límites de lo probado: `SIMPLE_COMPLETION_REPORT.md` y `AUDIT_REPORT.md`.
