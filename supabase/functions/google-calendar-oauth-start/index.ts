import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json"
};
const ownerEmail = "valentonk...@gmail.com"; // Replace with the exact owner login email before deployment.

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return new Response("Method not allowed", { status: 405, headers: cors });
  try {
    const auth = req.headers.get("Authorization") || "";
    if (!auth.startsWith("Bearer ")) return Response.json({ error: "Owner login required." }, { status: 401, headers: cors });
    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const userClient = createClient(url, anon, { global: { headers: { Authorization: auth } } });
    const { data: { user }, error: userError } = await userClient.auth.getUser();
    if (userError || !user || (user.email || "").toLowerCase() !== ownerEmail.toLowerCase()) {
      return Response.json({ error: "Only the studio owner can connect Google Calendar." }, { status: 403, headers: cors });
    }
    const clientId = Deno.env.get("GOOGLE_CLIENT_ID");
    const redirectUri = Deno.env.get("GOOGLE_REDIRECT_URI");
    if (!clientId || !redirectUri) return Response.json({ error: "Google OAuth configuration is incomplete. Add GOOGLE_CLIENT_ID and GOOGLE_REDIRECT_URI." }, { status: 500, headers: cors });
    const body = await req.json().catch(() => ({}));
    const returnTo = typeof body.return_to === "string" ? new URL(body.return_to) : null;
    const allowed = returnTo && (returnTo.hostname === "naileditby-gel.com" || returnTo.hostname.endsWith(".naileditby-gel-app-preview.pages.dev"));
    if (!allowed || returnTo!.pathname !== "/admin.html") return Response.json({ error: "Invalid dashboard return address." }, { status: 400, headers: cors });
    const rawState = crypto.randomUUID() + crypto.randomUUID();
    const stateHash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(rawState));
    const hashHex = [...new Uint8Array(stateHash)].map(b => b.toString(16).padStart(2,"0")).join("");
    const admin = createClient(url, service);
    const { error: insertError } = await admin.from("google_calendar_oauth_states").insert({
      state_hash: hashHex, owner_user_id: user.id, return_to: returnTo!.origin + "/admin.html",
      expires_at: new Date(Date.now() + 10 * 60 * 1000).toISOString()
    });
    if (insertError) throw insertError;
    const params = new URLSearchParams({
      client_id: clientId, redirect_uri: redirectUri, response_type: "code",
      scope: "https://www.googleapis.com/auth/calendar.events https://www.googleapis.com/auth/userinfo.email",
      access_type: "offline", prompt: "consent", include_granted_scopes: "true", state: rawState
    });
    return Response.json({ url: "https://accounts.google.com/o/oauth2/v2/auth?" + params.toString() }, { headers: cors });
  } catch (e) {
    return Response.json({ error: e instanceof Error ? e.message : "Could not start Google authorization." }, { status: 500, headers: cors });
  }
});
