import { createClient } from "npm:@supabase/supabase-js@2.117.3";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: Record<string, unknown>, status = 200) {
  return Response.json(body, { status, headers: corsHeaders });
}

function tokenClaims(token: string): Record<string, unknown> | null {
  try {
    const part = token.split(".")[1];
    if (!part) return null;
    const normalized = part.replace(/-/g, "+").replace(/_/g, "/");
    return JSON.parse(atob(normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "=")));
  } catch {
    return null;
  }
}

async function removeProfilePhotos(admin: ReturnType<typeof createClient>, userId: string) {
  const bucket = admin.storage.from("profile-photos");
  const pageSize = 500;
  // Always read from offset zero after each removal; using a growing offset
  // while deleting pages could skip the remaining objects as the list shrinks.
  while (true) {
    const { data, error } = await bucket.list(userId, { limit: pageSize, offset: 0 });
    if (error) throw new Error("Profile photo cleanup failed: " + error.message);
    const names = (data ?? [])
      .filter((item) => item.id !== null)
      .map((item) => userId + "/" + item.name);
    if (names.length === 0) break;
    const { error: removeError } = await bucket.remove(names);
    if (removeError) throw new Error("Profile photo cleanup failed: " + removeError.message);
  }
}


async function listStorageEntries(bucket: ReturnType<ReturnType<typeof createClient>["storage"]["from"]>, prefix: string) {
  const entries: Array<{ name: string; id: string | null }> = [];
  for (let offset = 0; ; offset += 500) {
    const { data, error } = await bucket.list(prefix, { limit: 500, offset });
    if (error) throw new Error("Encrypted attachment listing failed: " + error.message);
    entries.push(...(data ?? []).map((item) => ({ name: item.name, id: item.id })));
    if (!data || data.length < 500) break;
  }
  return entries;
}

async function removeStorageFolder(
  bucket: ReturnType<ReturnType<typeof createClient>["storage"]["from"]>,
  prefix: string,
) {
  const entries = await listStorageEntries(bucket, prefix);
  const files: string[] = [];
  for (const entry of entries) {
    const path = prefix + "/" + entry.name;
    if (entry.id === null) {
      await removeStorageFolder(bucket, path);
    } else {
      files.push(path);
    }
  }
  for (let index = 0; index < files.length; index += 100) {
    const { error } = await bucket.remove(files.slice(index, index + 100));
    if (error) throw new Error("Encrypted attachment cleanup failed: " + error.message);
  }
}

async function removeChatAttachments(admin: ReturnType<typeof createClient>, userId: string) {
  const bucket = admin.storage.from("chat-attachments");
  const senders = await listStorageEntries(bucket, "");
  for (const sender of senders.filter((item) => item.id === null)) {
    if (sender.name === userId) {
      await removeStorageFolder(bucket, userId);
      continue;
    }
    const recipients = await listStorageEntries(bucket, sender.name);
    if (recipients.some((item) => item.id === null && item.name === userId)) {
      await removeStorageFolder(bucket, sender.name + "/" + userId);
    }
  }
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json({ error: "Method not allowed." }, 405);

  try {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) return json({ error: "Authentication required." }, 401);

    const url = Deno.env.get("SUPABASE_URL");
    const publishableKeys = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
    const legacyAnon = Deno.env.get("SUPABASE_ANON_KEY");
    const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
    const legacyServiceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!url) return json({ error: "Server configuration is incomplete." }, 503);

    const publishable = publishableKeys ? JSON.parse(publishableKeys).default : legacyAnon;
    const secret = secretKeys ? JSON.parse(secretKeys).default : legacyServiceRole;
    if (!publishable || !secret) return json({ error: "Server configuration is incomplete." }, 503);

    const accessToken = authorization.slice("Bearer ".length);
    const userClient = createClient(url, publishable, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData, error: userError } = await userClient.auth.getUser(accessToken);
    const user = userData.user;
    if (userError || !user) return json({ error: "Invalid session." }, 401);
    if (!user.email || !user.email_confirmed_at) {
      return json({ error: "A verified email address is required." }, 403);
    }

    // Require a recently verified password-recovery OTP, not an old login session.
    const claims = tokenClaims(accessToken);
    const now = Math.floor(Date.now() / 1000);
    const issuedAt = typeof claims?.iat === "number" ? claims.iat : 0;
    const methods = Array.isArray(claims?.amr) ? claims.amr as Array<Record<string, unknown>> : [];
    const latestMethod = methods[0];
    const recoveryAt = typeof latestMethod?.timestamp === "number" ? latestMethod.timestamp : 0;
    if (
      issuedAt <= 0 ||
      issuedAt > now + 30 ||
      now - issuedAt > 300 ||
      latestMethod?.method !== "recovery" ||
      recoveryAt <= 0 ||
      recoveryAt > now + 30 ||
      now - recoveryAt > 300
    ) {
      return json({ error: "A fresh email recovery code is required before account deletion." }, 401);
    }

    const admin = createClient(url, secret, {
      auth: { persistSession: false, autoRefreshToken: false },
    });

    // Storage objects do not cascade with auth.users. Remove every profile
    // photo first; if cleanup fails, keep the account intact and report failure.
    try {
      await removeProfilePhotos(admin, user.id);
      await removeChatAttachments(admin, user.id);
    } catch (error) {
      console.error("delete-account: account storage cleanup failed:", error);
      return json({ error: "Account storage cleanup failed. Your account was not deleted; please retry." }, 409);
    }

    const { error: deleteError } = await admin.auth.admin.deleteUser(user.id);
    if (deleteError) {
      console.error("delete-account: Supabase rejected account deletion:", deleteError.message);
      return json({ error: "Account deletion could not be completed. Please retry or contact support." }, 409);
    }

    return json({ deleted: true });
  } catch (error) {
    console.error("delete-account failed:", error);
    return json({ error: "Account deletion failed safely. No success was reported." }, 500);
  }
});
