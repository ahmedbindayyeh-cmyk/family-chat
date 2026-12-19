// Shared by upload-photo and upload-voice: checks the member token, then stores the body in a bucket.
const URL_ = Deno.env.get('SUPABASE_URL')!;
const ANON = Deno.env.get('SUPABASE_ANON_KEY')!;
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
export const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-token',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
export const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });
export async function whoAmI(token: string): Promise<string | null> {
  const who = await fetch(`${URL_}/rest/v1/rpc/who_am_i`, {
    method: 'POST',
    headers: { apikey: ANON, Authorization: `Bearer ${ANON}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_token: token }),
  });
  return who.ok ? await who.json() : null;
}
export function serveUpload(bucket: string, EXT: Record<string, string>, max: number, storeType: (t: string) => string) {
  Deno.serve(async (req) => {
    if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
    if (req.method !== 'POST') return json({ error: 'method' }, 405);
    const token = req.headers.get('x-token') || '';
    const type = (req.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
    const ext = EXT[type];
    if (!ext) return json({ error: 'type' }, 415);
    const id = await whoAmI(token);
    if (!id) return json({ error: 'not_member' }, 403);
    const buf = new Uint8Array(await req.arrayBuffer());
    if (buf.byteLength === 0 || buf.byteLength > max) return json({ error: 'size' }, 413);
    const path = `${id}/${crypto.randomUUID()}.${ext}`;
    const up = await fetch(`${URL_}/storage/v1/object/${bucket}/${path}`, {
      method: 'POST',
      headers: { apikey: SERVICE, Authorization: `Bearer ${SERVICE}`, 'Content-Type': storeType(type), 'cache-control': '31536000' },
      body: buf,
    });
    if (!up.ok) { console.error('upload', up.status, await up.text()); return json({ error: 'upload' }, 500); }
    return json({ path });
  });
}
