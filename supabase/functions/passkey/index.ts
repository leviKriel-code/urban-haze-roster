import {
  generateAuthenticationOptions, generateRegistrationOptions,
  verifyAuthenticationResponse, verifyRegistrationResponse,
} from "npm:@simplewebauthn/server@13.2.2";
import { isoBase64URL } from "npm:@simplewebauthn/server@13.2.2/helpers";

const BASE = Deno.env.get("SUPABASE_URL")!;
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ORIGINS = (Deno.env.get("PK_ORIGINS") || "https://levikriel-code.github.io,https://roster.urbanhaze.co.za").split(",");

async function rpc(fn: string, args: unknown) {
  const h: Record<string, string> = { apikey: KEY, "content-type": "application/json" };
  if (KEY.startsWith("eyJ")) h.Authorization = `Bearer ${KEY}`;
  const r = await fetch(`${BASE}/rest/v1/rpc/${fn}`, { method: "POST", headers: h, body: JSON.stringify(args) });
  if (!r.ok) throw new Error(`${fn}: ${r.status} ${await r.text()}`);
  return r.json();
}
class Nope extends Error {}

Deno.serve(async (req) => {
  const origin = req.headers.get("origin") || "";
  const ok = ORIGINS.includes(origin);
  const cors = {
    "Access-Control-Allow-Origin": ok ? origin : ORIGINS[0],
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Access-Control-Allow-Headers": "content-type, apikey, authorization, x-client-info",
    "Vary": "Origin",
  };
  const out = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { ...cors, "content-type": "application/json" } });
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (!ok) return out({ error: "Not allowed from here." }, 403);
  const rpID = new URL(origin).hostname;
  try {
    const b = await req.json();
    if (b.action === "reg_options" || b.action === "reg_verify") {
      const s = await rpc("check_session", { p_token: b.token });
      if (!s?.person_id) throw new Nope("Please sign in again.");
      const pid = s.person_id;
      if (b.action === "reg_options") {
        const p = await rpc("pk_person", { p_person: pid });
        if (!p) throw new Nope("Please sign in again.");
        const options = await generateRegistrationOptions({
          rpName: "UH Roster", rpID, userName: p.name, userDisplayName: p.name,
          userID: new TextEncoder().encode(pid), attestationType: "none",
          excludeCredentials: p.creds.map((c: { id: string; transports: string[] }) => ({ id: c.id, transports: c.transports })),
          authenticatorSelection: { residentKey: "required", userVerification: "required" },
        });
        const cid = await rpc("pk_challenge_put", { p_challenge: options.challenge, p_kind: "reg", p_person: pid });
        return out({ cid, options });
      }
      const ch = await rpc("pk_challenge_take", { p_id: b.cid });
      if (!ch || ch.kind !== "reg" || ch.person_id !== pid) throw new Nope("That took too long. Try again.");
      const v = await verifyRegistrationResponse({ response: b.response, expectedChallenge: ch.challenge, expectedOrigin: origin, expectedRPID: rpID, requireUserVerification: true });
      if (!v.verified || !v.registrationInfo) throw new Nope("Couldn’t set it up. Try again.");
      const c = v.registrationInfo.credential;
      await rpc("pk_add", { p_person: pid, p_id: c.id, p_key: isoBase64URL.fromBuffer(c.publicKey), p_counter: c.counter, p_transports: b.response?.response?.transports || [], p_device: String(b.device || "") });
      return out({ ok: true, id: c.id });
    }
    if (b.action === "auth_options") {
      const options = await generateAuthenticationOptions({ rpID, userVerification: "required" });
      const cid = await rpc("pk_challenge_put", { p_challenge: options.challenge, p_kind: "auth", p_person: null });
      return out({ cid, options });
    }
    if (b.action === "auth_verify") {
      const ch = await rpc("pk_challenge_take", { p_id: b.cid });
      if (!ch || ch.kind !== "auth") throw new Nope("That took too long. Try again.");
      const k = await rpc("pk_find", { p_id: b.response?.id });
      if (!k) throw new Nope("Face ID / fingerprint isn’t set up for this account anymore. Sign in with your password.");
      const v = await verifyAuthenticationResponse({
        response: b.response, expectedChallenge: ch.challenge, expectedOrigin: origin, expectedRPID: rpID, requireUserVerification: true,
        credential: { id: k.id, publicKey: isoBase64URL.toBuffer(k.key), counter: Number(k.counter), transports: k.transports },
      });
      if (!v.verified) throw new Nope("Couldn’t confirm it’s you. Try again or use your password.");
      return out(await rpc("pk_login", { p_id: k.id, p_counter: v.authenticationInfo.newCounter }));
    }
    throw new Nope("Unknown action");
  } catch (e) {
    if (e instanceof Nope) return out({ error: e.message }, 400);
    console.error(String(e));
    return out({ error: "Something went wrong. Use your password for now." }, 500);
  }
});
