import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info, x-supabase-api-version",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const OWNER_EMAIL = "valentonkevin24@gmail.com";
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: cors });

async function googleRequest(url: string, accessToken: string, init: RequestInit = {}) {
  return await fetch(url, {
    ...init,
    headers: { Authorization: "Bearer " + accessToken, "Content-Type": "application/json", ...(init.headers || {}) },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Method not allowed." }, 405);
  try {
    const authorization = req.headers.get("Authorization") || "";
    if (!authorization.startsWith("Bearer ")) return json({ error: "Owner login required." }, 401);
    const url = Deno.env.get("SUPABASE_URL")!;
    const anon = Deno.env.get("SUPABASE_ANON_KEY")!;
    const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const userClient = createClient(url, anon, { global: { headers: { Authorization: authorization } } });
    const { data: { user }, error: authError } = await userClient.auth.getUser();
    if (authError || !user || (user.email || "").toLowerCase() !== OWNER_EMAIL.toLowerCase()) {
      return json({ error: "Only the studio owner can manage Google Calendar events." }, 403);
    }

    const body = await req.json().catch(() => ({}));
    const bookingId = typeof body.booking_id === "string" ? body.booking_id : "";
    const action = body.action === "delete" ? "delete" : "upsert";
    if (!bookingId) return json({ error: "A booking ID is required." }, 400);

    const admin = createClient(url, service);
    const { data: booking, error: bookingError } = await admin.from("bookings")
      .select("id,name,phone,service,appointment_date,appointment_time,status,allergy_information,notes,google_calendar_event_id")
      .eq("id", bookingId).maybeSingle();
    if (bookingError || !booking) return json({ error: bookingError?.message || "Appointment not found." }, 404);

    const eventId = booking.google_calendar_event_id as string | null;
    if (action === "delete" || ["completed", "cancelled", "rejected"].includes(booking.status)) {
      if (!eventId) return json({ success: true, deleted: false, message: "No synced Google Calendar event exists." });
    }

    const { data: connection, error: connectionError } = await admin.from("google_calendar_connections")
      .select("connected_email,refresh_token,access_token,access_token_expires_at,calendar_id")
      .eq("owner_user_id", user.id).maybeSingle();
    if (connectionError || !connection) return json({ error: "Connect Google Calendar from the Owner Dashboard first." }, 409);

    let accessToken = connection.access_token as string | null;
    const expiresAt = connection.access_token_expires_at ? new Date(connection.access_token_expires_at).getTime() : 0;
    if (!accessToken || expiresAt < Date.now() + 60_000) {
      const clientId = Deno.env.get("GOOGLE_CLIENT_ID");
      const clientSecret = Deno.env.get("GOOGLE_CLIENT_SECRET");
      if (!clientId || !clientSecret) return json({ error: "Google OAuth client configuration is incomplete." }, 500);
      const refreshed = await fetch("https://oauth2.googleapis.com/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({ client_id: clientId, client_secret: clientSecret, refresh_token: connection.refresh_token, grant_type: "refresh_token" }),
      });
      const tokenData = await refreshed.json();
      if (!refreshed.ok || !tokenData.access_token) return json({ error: tokenData.error_description || "Google access-token refresh failed. Reconnect Google Calendar." }, 502);
      accessToken = tokenData.access_token;
      await admin.from("google_calendar_connections").update({
        access_token: accessToken,
        access_token_expires_at: new Date(Date.now() + Number(tokenData.expires_in || 3600) * 1000).toISOString(),
        updated_at: new Date().toISOString(),
      }).eq("owner_user_id", user.id);
    }

    const calendarId = encodeURIComponent(connection.calendar_id || "primary");
    const base = "https://www.googleapis.com/calendar/v3/calendars/" + calendarId + "/events";
    if (action === "delete" || ["completed", "cancelled", "rejected"].includes(booking.status)) {
      const response = await googleRequest(base + "/" + encodeURIComponent(eventId!), accessToken!, { method: "DELETE" });
      if (!response.ok && response.status !== 404 && response.status !== 410) {
        const detail = await response.text();
        return json({ error: "Google Calendar could not delete the event: " + detail.slice(0, 500) }, 502);
      }
      await admin.from("bookings").update({ google_calendar_event_id: null }).eq("id", bookingId);
      return json({ success: true, deleted: true });
    }

    const start = new Date(String(booking.appointment_date) + "T" + String(booking.appointment_time).slice(0, 8) + "+08:00");
    if (Number.isNaN(start.getTime())) return json({ error: "The appointment date or time is invalid." }, 400);
    const end = new Date(start.getTime() + 60 * 60 * 1000);
    const event = {
      summary: "💅 Naileditby_gel — " + (booking.service || "Nail Appointment"),
      description: [
        "Client: " + (booking.name || ""),
        "Phone: " + (booking.phone || "Not provided"),
        "Service: " + (booking.service || "Nail appointment"),
        "Status: " + booking.status,
        "Allergies: " + (booking.allergy_information || "Not provided"),
        "Notes: " + (booking.notes || "None"),
      ].join("\n"),
      location: "Don Primitivo, Holy Spirit, Quezon City — near Ginto Store",
      start: { dateTime: start.toISOString(), timeZone: "Asia/Manila" },
      end: { dateTime: end.toISOString(), timeZone: "Asia/Manila" },
    };
    const response = eventId
      ? await googleRequest(base + "/" + encodeURIComponent(eventId), accessToken!, { method: "PATCH", body: JSON.stringify(event) })
      : await googleRequest(base, accessToken!, { method: "POST", body: JSON.stringify(event) });
    const result = await response.json().catch(() => ({}));
    if (!response.ok || !result.id) return json({ error: result.error?.message || "Google Calendar could not save the appointment." }, 502);
    const { error: saveError } = await admin.from("bookings").update({ google_calendar_event_id: result.id }).eq("id", bookingId);
    if (saveError) return json({ error: "Calendar event was created but its ID could not be saved: " + saveError.message }, 500);
    return json({ success: true, event_id: result.id, updated: Boolean(eventId), connected_email: connection.connected_email });
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : "Google Calendar sync failed." }, 500);
  }
});
