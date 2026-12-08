import { createClient } from '@supabase/supabase-js';

const supabaseUrl = process.env.SUPABASE_URL;
const supabaseServiceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

if (!supabaseUrl || !supabaseServiceRoleKey) {
  console.warn('SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY not set — media uploads will fail');
}

export const supabase = createClient(
  supabaseUrl || '',
  supabaseServiceRoleKey || ''
);

export const MEDIA_BUCKET = 'media';
