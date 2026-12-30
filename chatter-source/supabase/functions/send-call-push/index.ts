import { createClient } from "npm:@supabase/supabase-js@2.117.3";

const allowedOrigins = new Set(["https://mickeychatbox-oss.github.io"]);

function corsHeaders(request: Request) {
  const origin = request.headers.get("Origin");
  return {
    ...(origin && allowedOrigins.has(origin) ? { "Access-Control-Allow-Origin": origin, "Vary": "Origin" } : {}),
    "Access-Control-Allow-Headers": "authorization, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
  };
}

function json(request: Request, body: Record<string, unknown>, status = 200) {
  return Response.json(body, { status, headers: corsHeaders(request) });
}

function base64Url(value: string | Uint8Array): string {
  const bytes = typeof value === "string" ? new TextEncoder().encode(value) : value;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

async function getFcmAccessToken(account: Record<string, string>): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64Url(JSON.stringify({ alg: "RS256", typ: "JWT" }));
  const claims = base64Url(JSON.stringify({
    iss: account.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  }));
  const unsigned = `${header}.${claims}`;
  const pem = account.private_key.replace("-----BEGIN PRIVATE KEY-----", "").replace("-----END PRIVATE KEY-----", "").replace(/\s/g, "");
  const der = Uint8Array.from(atob(pem), (character) => character.charCodeAt(0));
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned)));
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${unsigned}.${base64Url(signature)}`,
    }),
  });
  if (!response.ok) throw new Error("FCM OAuth token request failed.");
  const data = await response.json();
  return data.access_token as string;
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders(request) });
  if (request.method !== "POST") return json(request, { error: "Method not allowed." }, 405);

  try {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) return json(request, { error: "Authentication required." }, 401);
    const url = Deno.env.get("SUPABASE_URL");
    const publishableKeys = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
    const legacyAnon = Deno.env.get("SUPABASE_ANON_KEY");
    const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
    const legacyServiceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!url) throw new Error("Supabase URL is not configured.");
    const publishable = publishableKeys ? JSON.parse(publishableKeys).default : legacyAnon;
    const secret = secretKeys ? JSON.parse(secretKeys).default : legacyServiceRole;
    if (!publishable || !secret) throw new Error("Supabase server keys are not configured.");

    const token = authorization.substring("Bearer ".length);
    const userClient = createClient(url, publishable, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await userClient.auth.getUser(token);
    if (userError || !userData.user) return json(request, { error: "Invalid session." }, 401);

    const body = await request.json();
    const roomId = body?.room_id;
    if (typeof roomId !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(roomId)) {
      return json(request, { error: "A valid room_id is required." }, 400);
    }

    const admin = createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: room, error: roomError } = await admin.from("call_rooms")
      .select("id,created_by,media_type,status")
      .eq("id", roomId)
      .maybeSingle();
    if (roomError || !room || room.created_by !== userData.user.id || !["ringing", "active"].includes(room.status)) {
      return json(request, { error: "Call room not found or caller is not authorized." }, 404);
    }

    const { data: participants, error: participantError } = await admin.from("call_participants")
      .select("user_id")
      .eq("room_id", roomId)
      .is("left_at", null);
    if (participantError) throw new Error("Could not load invited call participants.");
    const recipientIds = [...new Set((participants ?? []).map((row) => row.user_id).filter((id) => id !== userData.user.id))];
    if (recipientIds.length === 0) return json(request, { sent: 0, reason: "No invitees." });

    const { data: profile } = await admin.from("profiles")
      .select("display_name,avatar_url")
      .eq("id", userData.user.id)
      .maybeSingle();
    const callerName = typeof profile?.display_name === "string" && profile.display_name.trim()
      ? profile.display_name.trim().slice(0, 80)
      : "Mickey Chatbox contact";

    const { data: devices, error: devicesError } = await admin.from("push_devices")
      .select("id,user_id,fcm_token,platform")
      .in("user_id", recipientIds)
      .eq("platform", "android")
      .is("revoked_at", null);
    if (devicesError) throw new Error("Could not load call notification devices.");
    if (!devices?.length) {
      console.warn("Incoming-call push has no active recipient devices.");
      return json(request, { sent: 0, failed: 0, reason: "No registered call notification devices." }, 409);
    }

    const serviceAccountRaw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
    if (!serviceAccountRaw) return json(request, { error: "Push sender is not configured." }, 503);
    const serviceAccount = JSON.parse(serviceAccountRaw);
    if (!serviceAccount.client_email || !serviceAccount.private_key || !serviceAccount.project_id) {
      throw new Error("FCM service account configuration is incomplete.");
    }
    const accessToken = await getFcmAccessToken(serviceAccount);
    let sent = 0;
    let failed = 0;
    for (const device of devices) {
      const data = {
        type: "incoming_call",
        room_id: room.id,
        caller_id: userData.user.id,
        caller_name: callerName,
        media_type: room.media_type === "video" ? "video" : "audio",
      };
      const message: Record<string, unknown> = {
        token: device.fcm_token,
        // Visible fallback if Android cannot start the data-message handler.
        // Tapping the alert opens the app and restores the CallKit screen.
        notification: {
          title: "Incoming call",
          body: `${callerName} is calling you.`,
        },
        data,
        android: {
          priority: "HIGH",
          ttl: "45s",
          notification: {
            channel_id: "mickey_calls_v1",
            sound: "mickey",
            priority: "max",
            default_vibrate_timings: true,
          },
        },
      };
      if (device.platform === "ios") {
        // Standard APNs notification is a fallback. iOS terminated-state
        // CallKit requires the separate PushKit VoIP token integration.
        message.notification = {
          title: "Incoming call",
          body: `${callerName} is calling you.`,
        };
        message.apns = {
          headers: { "apns-priority": "10" },
          payload: { aps: { sound: "mickey.wav", category: "INCOMING_CALL" } },
        };
      }
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`,
        {
          method: "POST",
          headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({ message }),
        },
      );
      if (response.ok) {
        sent += 1;
      } else {
        const errorBody = await response.text();
        console.error("FCM rejected incoming-call push.", { httpStatus: response.status, error: errorBody.slice(0, 400) });
        if (errorBody.includes("UNREGISTERED")) {
          await admin.from("push_devices").delete().eq("id", device.id);
        } else {
          failed += 1;
        }
      }
    }
    console.info("Incoming-call push dispatch completed.", { deviceCount: devices.length, sent, failed });
    if (sent === 0) return json(request, { sent, failed, reason: "FCM did not accept the incoming-call push." }, 502);
    return json(request, { sent, failed });
  } catch (error) {
    console.error("send-call-push failed:", error);
    return json(request, { error: "Incoming call notification could not be sent." }, 500);
  }
});
