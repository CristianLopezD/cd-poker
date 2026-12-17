import { createClient } from '@supabase/supabase-js';

const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const key = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;

// Solo clave pública (Publishable/anon). Nunca Secret ni service_role.
export const hasSupabaseConfig = Boolean(url && key && !key.includes('PEGA_AQUI'));
export const supabase = hasSupabaseConfig
  ? createClient(url!, key!, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false } })
  : null;
