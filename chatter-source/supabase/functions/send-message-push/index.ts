import { createClient } from "npm:@supabase/supabase-js@2.117.3";

const allowedOrigins = new Set(["https://mickeychatbox-oss.github.io"]);

function corsHeaders(request: Request) {
  const origin = request.headers.get("Origin");
  return {
    ...(origin && allowedOrigins.has(origin)
      ? { "Access-Control-Allow-Origin": origin, "Vary": "Origin" }
      : {}),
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
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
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
  const pem = account.private_key
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "");
  const der = Uint8Array.from(atob(pem), (character) => character.charCodeAt(0));
  const key = await crypto.subtle.importKey(
    "pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"],
  );
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned),
  ));
  const assertion = `${unsigned}.${base64Url(signature)}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  if (!response.ok) throw new Error("FCM OAuth token request failed.");
  const data = await response.json();
  return data.access_token as string;
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders(request) });
  }
  if (request.method !== "POST") return json(request, { error: "Method not allowed." }, 405);

  let admin: ReturnType<typeof createClient> | null = null;
  let claimedDispatchKey: string | null = null;
  let claimedDispatchTable: string | null = null;
  let claimedDispatchColumn: string | null = null;
  let claimedSenderId: string | null = null;
  let retryCandidates: string[] = [];

  try {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) {
      return json(request, { error: "Authentication required." }, 401);
    }

    const url = Deno.env.get("SUPABASE_URL");
    const publishableKeys = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
    const legacyAnon = Deno.env.get("SUPABASE_ANON_KEY");
    const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
    const legacyServiceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!url) throw new Error("Supabase URL is not configured.");

    const publishable = publishableKeys ? JSON.parse(publishableKeys).default : legacyAnon;
    const secret = secretKeys ? JSON.parse(secretKeys).default : legacyServiceRole;
    if (!publishable || !secret) throw new Error("Supabase server keys are not configured.");

    const userClient = createClient(url, publishable, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const token = authorization.substring("Bearer ".length);
    const { data: userData, error: userError } = await userClient.auth.getUser(token);
    if (userError || !userData.user) return json(request, { error: "Invalid session." }, 401);

    const body = await request.json();
    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    const envelopeId = body?.envelope_id;
    const clientMessageId = body?.client_message_id;
    const requestedRecipientId = body?.recipient_id;
    const isV2 = typeof clientMessageId === "string" && uuidPattern.test(clientMessageId) &&
      typeof requestedRecipientId === "string" && uuidPattern.test(requestedRecipientId);
    const isLegacy = typeof envelopeId === "string" && uuidPattern.test(envelopeId);
    if (!isV2 && !isLegacy) {
      return json(request, { error: "Provide a valid legacy envelope_id or V2 client_message_id and recipient_id." }, 400);
    }

    admin = createClient(url, secret, { auth: { persistSession: false, autoRefreshToken: false } });
    let recipientId: string;
    let dispatchKey: string;
    let dispatchTable: string;
    let dispatchColumn: string;
    if (isV2) {
      const { data: v2Message, error: v2Error } = await admin
        .from("message_transport_v2")
        .select("id,sender_id,recipient_id,client_message_id,expires_at")
        .eq("client_message_id", clientMessageId)
        .eq("recipient_id", requestedRecipientId)
        .eq("sender_id", userData.user.id)
        .gt("expires_at", new Date().toISOString())
        .limit(1)
        .maybeSingle();
      if (v2Error || !v2Message) {
        return json(request, { error: "Queued V2 message not found or expired." }, 404);
      }
      recipientId = v2Message.recipient_id;
      dispatchKey = clientMessageId;
      dispatchTable = "message_transport_v2_push_dispatches";
      dispatchColumn = "client_message_id";
    } else {
      const { data: envelope, error: envelopeError } = await admin
        .from("message_envelopes")
        .select("id,sender_id,recipient_id,expires_at")
        .eq("id", envelopeId)
        .eq("sender_id", userData.user.id)
        .maybeSingle();
      if (envelopeError || !envelope || new Date(envelope.expires_at).getTime() <= Date.now()) {
        return json(request, { error: "Queued message not found or expired." }, 404);
      }
      recipientId = envelope.recipient_id;
      dispatchKey = envelope.id;
      dispatchTable = "push_dispatches";
      dispatchColumn = "envelope_id";
    }
    claimedSenderId = userData.user.id;

    const { data: devices, error: devicesError } = await admin
      .from("push_devices")
      .select("id,fcm_token")
      .eq("user_id", recipientId)
      .eq("platform", "android")
      .is("revoked_at", null);
    if (devicesError) throw new Error("Could not load recipient notification devices.");
    if (!devices?.length) {
      console.warn("Message push has no active recipient devices.");
      return json(request, { sent: 0, failed: 0, reason: "No registered notification devices." }, 409);
    }

    const { data: preferences, error: preferencesError } = await admin
      .from("user_preferences")
      .select("message_notifications,notification_sound")
      .eq("user_id", recipientId)
      .maybeSingle();
    if (preferencesError) throw new Error("Could not load recipient notification preferences.");
    if (preferences?.message_notifications === false) {
      return json(request, { sent: 0, reason: "Recipient disabled message notifications." });
    }
    const notificationSound = preferences?.notification_sound !== false;

    const serviceAccountRaw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
    if (!serviceAccountRaw) return json(request, { error: "Push sender is not configured yet." }, 503);
    const serviceAccount = JSON.parse(serviceAccountRaw);
    if (!serviceAccount.client_email || !serviceAccount.private_key || !serviceAccount.project_id) {
      throw new Error("FCM service account configuration is incomplete.");
    }
    const accessToken = await getFcmAccessToken(serviceAccount);

    // Claim a new dispatch, or atomically reclaim a failed/partial one.
    // A partial retry targets only devices that did not receive the first push.
    retryCandidates = devices.map((device) => device.id);
    const claimPayload = isV2
      ? { client_message_id: dispatchKey, sender_id: userData.user.id, recipient_id: recipientId }
      : { envelope_id: dispatchKey, sender_id: userData.user.id };
    const { error: claimError } = await admin.from(dispatchTable).insert(claimPayload);
    let retryDeviceIds: string[] | null = null;
    if (claimError?.code === "23505") {
      const staleClaimBefore = new Date(Date.now() - 2 * 60 * 1000).toISOString();
      const { data: retryClaim, error: retryClaimError } = await admin
        .from(dispatchTable)
        .update({ status: "claimed", dispatched_at: new Date().toISOString() })
        .eq(dispatchColumn, dispatchKey)
        .eq("sender_id", userData.user.id)
        .or(`status.in.(failed,partial),and(status.eq.claimed,dispatched_at.lt.${staleClaimBefore})`)
        .select("failed_device_ids")
        .maybeSingle();
      if (retryClaimError) throw new Error("Could not reclaim failed notification dispatch.");
      if (!retryClaim) return json(request, { sent: 0, duplicate: true });
      const failedIds = retryClaim.failed_device_ids;
      // Empty means there are no known failed devices. Do not resend to
      // successful devices merely because an older dispatch lacks retry data.
      retryDeviceIds = Array.isArray(failedIds)
        ? failedIds.filter((value: unknown): value is string => typeof value === "string")
        : [];
    } else if (claimError) {
      throw new Error("Could not claim notification dispatch.");
    }
    claimedDispatchKey = dispatchKey;
    claimedDispatchTable = dispatchTable;
    claimedDispatchColumn = dispatchColumn;

    const targetDevices = retryDeviceIds === null
      ? devices
      : devices.filter((device) => retryDeviceIds!.includes(device.id));
    retryCandidates = targetDevices.map((device) => device.id);
    let sent = 0;
    let failed = 0;
    const failedDeviceIds: string[] = [];
    for (const device of targetDevices) {
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${serviceAccount.project_id}/messages:send`,
        {
          method: "POST",
          headers: { Authorization: `Bearer ${accessToken}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            message: {
              token: device.fcm_token,
              notification: { title: "Mickey Chatbox", body: "You have a new message." },
              data: { type: "new_message", sender_id: userData.user.id },
              android: {
                priority: "HIGH",
                notification: {
                  channel_id: notificationSound ? "mickey_messages_v1" : "messages_silent",
                  ...(notificationSound ? { sound: "mickey" } : {}),
                },
              },
              apns: {
                payload: {
                  aps: {
                    ...(notificationSound ? { sound: "mickey.wav" } : {}),
                  },
                },
              },
            },
          }),
        },
      );
      if (response.ok) {
        sent += 1;
        retryCandidates = retryCandidates.filter((id) => id !== device.id);
      } else {
        const errorBody = await response.text();
        console.error("FCM rejected message push.", { httpStatus: response.status, error: errorBody.slice(0, 400) });
        if (errorBody.includes("UNREGISTERED")) {
          await admin.from("push_devices").delete().eq("id", device.id);
          retryCandidates = retryCandidates.filter((id) => id !== device.id);
        } else {
          failed += 1;
          failedDeviceIds.push(device.id);
        }
      }
    }

    const status = failed === 0 ? "sent" : sent === 0 ? "failed" : "partial";
    const { error: updateError } = await admin.from(dispatchTable)
      .update({
        sent_count: sent,
        failed_count: failed,
        status,
        failed_device_ids: failedDeviceIds,
      })
      .eq(dispatchColumn, dispatchKey)
      .eq("sender_id", userData.user.id);
    if (updateError) console.error("Could not update push dispatch status.");
    claimedDispatchKey = null;
    console.info("Message push dispatch completed.", { deviceCount: targetDevices.length, sent, failed });
    if (sent === 0 && failed > 0) return json(request, { sent, failed, reason: "FCM did not accept the message push." }, 502);
    return json(request, { sent, failed });
  } catch (error) {
    if (admin && claimedDispatchKey && claimedDispatchTable && claimedDispatchColumn && claimedSenderId) {
      await admin.from(claimedDispatchTable)
        .update({ status: "failed", failed_device_ids: retryCandidates })
        .eq(claimedDispatchColumn, claimedDispatchKey)
        .eq("sender_id", claimedSenderId);
    }
    console.error("send-message-push failed:", error);
    return json(request, { error: "Push notification could not be sent." }, 500);
  }
});
