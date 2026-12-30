import { createClient } from "npm:@supabase/supabase-js@2.117.3";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") {
    return Response.json({ error: "Method not allowed." }, { status: 405, headers: corsHeaders });
  }
  try {
    const authorization = request.headers.get("Authorization");
    if (!authorization?.startsWith("Bearer ")) {
      return Response.json({ error: "Authentication required." }, { status: 401, headers: corsHeaders });
    }
    const url = Deno.env.get("SUPABASE_URL");
    const publishableKeys = Deno.env.get("SUPABASE_PUBLISHABLE_KEYS");
    const legacyAnon = Deno.env.get("SUPABASE_ANON_KEY");
    if (!url) throw new Error("Supabase URL is not configured.");
    const publishable = publishableKeys ? JSON.parse(publishableKeys).default : legacyAnon;
    if (!publishable) throw new Error("Supabase publishable key is not configured.");
    const userClient = createClient(url, publishable, {
      global: { headers: { Authorization: authorization } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const token = authorization.substring("Bearer ".length);
    const { data: userData, error: userError } = await userClient.auth.getUser(token);
    if (userError || !userData.user) {
      return Response.json({ error: "Invalid session." }, { status: 401, headers: corsHeaders });
    }
    const keyId = Deno.env.get("CLOUDFLARE_TURN_KEY_ID");
    const keySecret = Deno.env.get("CLOUDFLARE_TURN_KEY_SECRET");
    if (!keyId || !keySecret) {
      return Response.json({ error: "TURN relay is not configured yet." }, { status: 503, headers: corsHeaders });
    }
    const response = await fetch(
      `https://rtc.live.cloudflare.com/v1/turn/keys/${encodeURIComponent(keyId)}/credentials/generate-ice-servers`,
      {
        method: "POST",
        headers: { Authorization: `Bearer ${keySecret}`, "Content-Type": "application/json" },
        body: JSON.stringify({ ttl: 3600 }),
      },
    );
    if (!response.ok) {
      console.error("Cloudflare TURN credential request failed:", response.status);
      return Response.json({ error: "Could not obtain TURN credentials." }, { status: 502, headers: corsHeaders });
    }
    const data = await response.json();
    if (!Array.isArray(data?.iceServers) || data.iceServers.length === 0) {
      return Response.json({ error: "Cloudflare returned an invalid ICE server configuration." }, { status: 502, headers: corsHeaders });
    }
    return Response.json({ iceServers: data.iceServers, expiresIn: 3600 }, {
      headers: { ...corsHeaders, "Cache-Control": "no-store" },
    });
  } catch (error) {
    console.error("turn-credentials failed:", error);
    return Response.json({ error: "TURN credentials could not be issued." }, { status: 500, headers: corsHeaders });
  }
});