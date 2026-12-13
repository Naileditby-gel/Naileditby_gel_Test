import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

function html(title: string, message: string) {
  return new Response(`<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><title>${title}</title></head><body style="font-family:Arial,sans-serif;background:#fff7fa;color:#6f2944;padding:32px;line-height:1.6"><h2>${title}</h2><p>${message}</p></body></html>`, { headers: { "Content-Type": "text/html; charset=utf-8" } });
}
Deno.serve(async (req: Request) => {
  if (req.method !== "GET") return new Response("Method not allowed", { status: 405 });
  const incoming = new URL(req.url);
  const code = incoming.searchParams.get("code");
  const rawState = incoming.searchParams.get("state");
  const googleError = incoming.searchParams.get("error");
  if (googleError) return html("Google Calendar connection not completed", "Google did not authorize the connection. You can close this page and try again from the Owner Dashboard.");
  if (!code || !rawState) return html("Invalid authorization response", "The authorization code or state is missing. Please restart the connection from the Owner Dashboard.");
  try {
    const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(rawState));
    const hashHex = [...new Uint8Array(digest)].map(b => b.toString(16).padStart(2,"0")).join("");
    const url = Deno.env.get("SUPABASE_URL")!;
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const admin = createClient(url, service);
    const { data: stateRow, error: stateError } = await admin.from("google_calendar_oauth_states")
      .select("*").eq("state_hash", hashHex).gt("expires_at", new Date().toISOString()).maybeSingle();
    if (stateError || !stateRow) return html("Authorization expired", "Please return to the Owner Dashboard and connect Google Calendar again.");
    await admin.from("google_calendar_oauth_states").delete().eq("state_hash", hashHex);
    const clientId = Deno.env.get("GOOGLE_CLIENT_ID")!;
    const clientSecret = Deno.env.get("GOOGLE_CLIENT_SECRET")!;
    const redirectUri = Deno.env.get("GOOGLE_REDIRECT_URI")!;
    const tokenResponse = await fetch("https://oauth2.googleapis.com/token", {
      method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: new URLSearchParams({ code, client_id: clientId, client_secret: clientSecret, redirect_uri: redirectUri, grant_type: "authorization_code" })
    });
    const tokens = await tokenResponse.json();
    if (!tokenResponse.ok || !tokens.refresh_token) throw new Error(tokens.error_description || "Google did not return a refresh token. Revoke the app's access in Google Account permissions and retry.");
    const userInfoResponse = await fetch("https://www.googleapis.com/oauth2/v2/userinfo", {
      headers: { Authorization: "Bearer " + tokens.access_token }
    });
    const userInfo = await userInfoResponse.json();
    if (!userInfoResponse.ok || !userInfo.email) throw new Error("Could not verify the Google account email.");
    const { error: saveError } = await admin.from("google_calendar_connections").upsert({
      owner_user_id: stateRow.owner_user_id, connected_email: userInfo.email,
      refresh_token: tokens.refresh_token, access_token: tokens.access_token,
      access_token_expires_at: new Date(Date.now() + Number(tokens.expires_in || 3600) * 1000).toISOString(),
      granted_scope: tokens.scope || null, calendar_id: "primary", updated_at: new Date().toISOString()
    });
    if (saveError) throw saveError;
    return Response.redirect(stateRow.return_to + "?google_calendar=connected", 303);
  } catch (e) {
    return html("Google Calendar connection failed", e instanceof Error ? e.message : "Please try again from the Owner Dashboard.");
  }
});
