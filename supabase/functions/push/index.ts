import webpush from "npm:web-push@3.6.7";

const BASE = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

async function rpc(fn: string, args: unknown) {
  const h: Record<string, string> = { apikey: KEY, "content-type": "application/json" };
  if (KEY.startsWith("eyJ")) h.Authorization = `Bearer ${KEY}`;
  const r = await fetch(`${BASE}/rest/v1/rpc/${fn}`, { method: "POST", headers: h, body: JSON.stringify(args) });
  if (!r.ok) throw new Error(`${fn}: ${r.status} ${await r.text()}`);
  return r.json();
}

Deno.serve(async (req) => {
  try {
    const { id } = await req.json();
    const job = await rpc("push_claim", { p_id: id });
    if (!job || !job.subs?.length) return new Response(JSON.stringify({ sent: 0 }));
    webpush.setVapidDetails(job.subject, job.pub, job.priv);
    const payload = JSON.stringify({ title: "UH Roster", body: job.text, tag: "n" + id });
    const dead: string[] = [];
    let sent = 0;
    await Promise.all(job.subs.map(async (s: { endpoint: string; p256dh: string; auth: string }) => {
      try {
        await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payload, { TTL: 86400, urgency: "high" });
        sent++;
      } catch (e) {
        const code = (e as { statusCode?: number }).statusCode;
        if (code === 404 || code === 410) dead.push(s.endpoint);
        else console.error("push failed", code, String(e));
      }
    }));
    if (dead.length) await rpc("push_drop", { p_endpoints: dead });
    return new Response(JSON.stringify({ sent, dropped: dead.length }), { headers: { "content-type": "application/json" } });
  } catch (e) {
    console.error(String(e));
    return new Response(JSON.stringify({ error: String(e) }), { status: 500 });
  }
});
