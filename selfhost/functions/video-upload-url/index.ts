import { cors, json, whoAmI } from './_upload.ts';
const URL_ = Deno.env.get('SUPABASE_URL')!;
// The phone uploads straight to storage, so it needs the public address, not the internal one.
const PUBLIC = Deno.env.get('SUPABASE_PUBLIC_URL') || URL_;
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const EXT: Record<string, string> = { 'video/mp4': 'mp4', 'video/quicktime': 'mov', 'video/webm': 'webm' };
const MAX = 50 * 1024 * 1024;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'method' }, 405);
  let b: { type?: string; size?: number };
  try { b = await req.json(); } catch { return json({ error: 'bad' }, 400); }
  const type = String(b.type || '').split(';')[0].trim().toLowerCase();
  const ext = EXT[type];
  if (!ext) return json({ error: 'type' }, 415);
  if (!b.size || b.size > MAX) return json({ error: 'size' }, 413);
  const id = await whoAmI(req.headers.get('x-token') || '');
  if (!id) return json({ error: 'not_member' }, 403);
  const path = `${id}/${crypto.randomUUID()}.${ext}`;
  const r = await fetch(`${URL_}/storage/v1/object/upload/sign/videos/${path}`, {
    method: 'POST',
    headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, 'Content-Type': 'application/json' },
    body: '{}',
  });
  const t = await r.text();
  if (!r.ok) { console.error('sign', r.status, t); return json({ error: 'sign' }, 500); }
  const j = JSON.parse(t);
  return json({ path, url: `${PUBLIC}/storage/v1${j.url}` });
});
