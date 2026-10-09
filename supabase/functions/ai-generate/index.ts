import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0";
import { syntheticMemoProbe } from './synthetic-probe.ts';

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status: number) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
});

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const token = req.headers.get("authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token) return json({ error: "authentication_required" }, 401);
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: { user }, error: authError } = await supabase.auth.getUser(token);
  if (authError || !user) return json({ error: "authentication_required" }, 401);
  const { data: profile } = await supabase.from("profiles").select("id,church_id,is_onboarding_complete,is_master").eq("id", user.id).maybeSingle();
  if (!profile || (!profile.is_master && (!profile.church_id || !profile.is_onboarding_complete))) {
    return json({ error: "membership_required" }, 403);
  }
  const { data: consent, error: consentError } = await supabase.rpc("has_policy_consent", { p_user_id: user.id, p_kind: "ai" });
  if (consentError) return json({ error: "consent_unavailable" }, 503);
  if (!consent) return json({ error: "ai_consent_required" }, 403);
  // A master-only probe sends a fixed synthetic fixture, never the request data.
  const probe = syntheticMemoProbe(Deno.env.get('SUPABASE_URL')!, profile.is_master === true, req.headers.get('x-groo-ai-probe'));
  if (Deno.env.get("SUPABASE_URL") === "https://eftdfxmdiefdduksdpwg.supabase.co" && !probe) {
    return json({ error: "development_ai_delivery_disabled" }, 503);
  }
  try {
    // Enforce the actual streamed byte limit, not an untrusted Content-Length.
    const reader = req.body?.getReader();
    if (!reader) return json({ error: "invalid_request" }, 400);
    let size = 0;
    const chunks: Uint8Array[] = [];
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > 131072) { await reader.cancel(); return json({ error: "request_too_large" }, 413); }
      chunks.push(value);
    }
    const bytes = new Uint8Array(size);
    let offset = 0;
    for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
    const input = probe ?? JSON.parse(new TextDecoder().decode(bytes));
    if (!["gemini-3.5-flash", "gemini-2.5-flash"].includes(input.model) || !Array.isArray(input.contents) || input.contents.length !== 1) {
      return json({ error: "invalid_request" }, 400);
    }
    const parts = input.contents[0]?.parts;
    if (!Array.isArray(parts) || parts.length !== 1 || typeof parts[0]?.text !== "string" || !parts[0].text.trim()) {
      return json({ error: "invalid_request" }, 400);
    }
    const key = Deno.env.get("GEMINI_API_KEY");
    if (!key) return json({ error: "ai_not_configured" }, 503);
    const { data: allowed, error: quotaError } = await supabase.rpc("consume_ai_request_quota", { p_user_id: user.id });
    if (quotaError) return json({ error: "quota_unavailable" }, 503);
    if (!allowed) return json({ error: "rate_limit_exceeded" }, 429);
    const config = input.generationConfig ?? {};
    const upstream = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${input.model}:generateContent`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "x-goog-api-key": key },
      body: JSON.stringify({
        contents: [{ parts: [{ text: parts[0].text }] }],
        generationConfig: {
          topK: 40,
          topP: 0.95,
          temperature: typeof config.temperature === "number" ? Math.max(0, Math.min(1, config.temperature)) : 0.2,
          maxOutputTokens: Math.min(4096, Math.max(1, Number(config.maxOutputTokens) || 2048)),
          responseMimeType: "application/json",
          ...(config.responseSchema ? { responseSchema: config.responseSchema } : {}),
          ...(input.model.startsWith("gemini-3") ? { thinkingConfig: { thinkingLevel: "minimal" } } : { thinkingConfig: { thinkingBudget: 0 } }),
        },
      }),
      signal: AbortSignal.timeout(23000),
    });
    if (!upstream.ok) return json({ error: "ai_provider_error" }, upstream.status === 429 ? 429 : 502);
    return new Response(await upstream.text(), { headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" } });
  } catch {
    return json({ error: "ai_request_failed" }, 400);
  }
});
