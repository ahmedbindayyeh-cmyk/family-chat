import webpush from 'npm:web-push@3.6.7';

const URL_ = Deno.env.get('SUPABASE_URL')!;
const KEY = Deno.env.get('SUPABASE_ANON_KEY')!;

async function rpc(fn: string, args: Record<string, unknown>) {
  const r = await fetch(`${URL_}/rest/v1/rpc/${fn}`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify(args),
  });
  if (!r.ok) throw new Error(`${fn} ${r.status} ${await r.text()}`);
  const t = await r.text();
  return t ? JSON.parse(t) : null;
}

type Sub = { endpoint: string; p256dh: string; auth: string; mention?: boolean };

async function sendAll(secret: string, subs: Sub[], pick: (s: Sub) => string, ttl: number) {
  let sent = 0, dropped = 0;
  await Promise.all(subs.map(async (s) => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, pick(s), { TTL: ttl, urgency: 'high' });
      sent++;
    } catch (e) {
      const code = (e as { statusCode?: number }).statusCode;
      console.error('push fail', code);
      if (code === 404 || code === 410) { dropped++; await rpc('drop_push', { p_secret: secret, p_endpoint: s.endpoint }).catch(() => {}); }
    }
  }));
  return { sent, dropped };
}

const json = (o: unknown) => new Response(JSON.stringify(o), { headers: { 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('no', { status: 405 });
  let body: { id?: number; call?: string; secret?: string };
  try { body = await req.json(); } catch { return new Response('bad', { status: 400 }); }
  if (!body.secret || (!body.id && !body.call)) return new Response('bad', { status: 400 });

  if (body.call) {
    let c;
    try { c = await rpc('call_targets', { p_secret: body.secret, p_call: body.call }); }
    catch (e) { console.error(e); return new Response('denied', { status: 403 }); }
    if (!c) return new Response('gone');
    webpush.setVapidDetails('mailto:family-chat@example.com', c.vapid_public, c.vapid_private);
    const p = JSON.stringify({ title: `${c.video ? '🎥' : '📞'} مكالمة من ${c.name}`, body: c.video ? 'مكالمة فيديو، اضغط للرد' : 'مكالمة صوتية، اضغط للرد', url: `./?call=${c.id}`, call: true });
    return json(await sendAll(body.secret, c.subs, () => p, 45));
  }

  let t;
  try { t = await rpc('push_targets', { p_secret: body.secret, p_message: body.id }); }
  catch (e) { console.error(e); return new Response('denied', { status: 403 }); }
  if (!t) return new Response('gone');
  webpush.setVapidDetails('mailto:family-chat@example.com', t.vapid_public, t.vapid_private);
  const text = String(t.body).slice(0, 180);
  const plain = JSON.stringify({ title: t.name, body: text });
  const ment = JSON.stringify({ title: `${t.name} ذكرك 📣`, body: text, mention: true });
  return json(await sendAll(body.secret, t.subs, (s) => s.mention ? ment : plain, 86400));
});
