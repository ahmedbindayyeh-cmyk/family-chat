// Router: /functions/v1/<name> (prefix stripped by Caddy) runs ./<name>/index.ts in its own worker.
const NAMES = new Set(['push', 'upload-photo', 'upload-voice', 'video-upload-url']);
Deno.serve(async (req: Request) => {
  const name = new URL(req.url).pathname.split('/').filter(Boolean)[0] || '';
  if (!NAMES.has(name)) return new Response(JSON.stringify({ error: 'not_found' }), { status: 404 });
  try {
    // deno-lint-ignore no-explicit-any
    const worker = await (globalThis as any).EdgeRuntime.userWorkers.create({
      servicePath: `/home/deno/functions/${name}`,
      memoryLimitMb: 256,
      workerTimeoutMs: 5 * 60 * 1000,
      noModuleCache: false,
      envVars: Object.entries(Deno.env.toObject()),
      forceCreate: false,
      cpuTimeSoftLimitMs: 10000,
      cpuTimeHardLimitMs: 20000,
    });
    return await worker.fetch(req);
  } catch (e) {
    console.error(e);
    return new Response(JSON.stringify({ error: String(e) }), { status: 500 });
  }
});
