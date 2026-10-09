import { createClient } from "https://esm.sh/@supabase/supabase-js@2.89.0";
import {
  isCacheCleanupState,
  removePlannedStorageObjects,
  removeErasureStorageObjects,
  type PlannedStorageObject,
  type StorageCleanupResult,
} from "./storage_cleanup.ts";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
});
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const token = req.headers.get("authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token) return json({ error: "authentication_required" }, 401);
  const url = Deno.env.get("SUPABASE_URL")!;
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const client = createClient(url, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  const { data: { user }, error: authError } = await client.auth.getUser(token);
  if (authError || !user) return json({ error: "authentication_required" }, 401);
  // A cloned production account must never be erased by a DEV test.
  if (url === "https://eftdfxmdiefdduksdpwg.supabase.co") {
    if (user.app_metadata?.groo_erasure_test !== true) return json({ error: "development_synthetic_only" }, 403);
  } else if (Deno.env.get("ACCOUNT_ERASURE_ENABLED") !== "true") {
    return json({ error: "account_erasure_not_enabled" }, 503);
  }

  let body: { request_id?: string; confirm?: string };
  let sessionId: string;
  try {
    const reader = req.body?.getReader();
    if (!reader) return json({ error: "invalid_request" }, 400);
    let size = 0;
    const chunks: Uint8Array[] = [];
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.length;
      if (size > 2048) { await reader.cancel(); return json({ error: "request_too_large" }, 413); }
      chunks.push(value);
    }
    const bytes = new Uint8Array(size);
    let offset = 0;
    for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
    body = JSON.parse(new TextDecoder().decode(bytes));
    if (!body || typeof body.request_id !== "string" || !uuid.test(body.request_id) || body.confirm !== "DELETE") {
      return json({ error: "explicit_confirmation_required" }, 400);
    }
    // getUser above verified this exact JWT; never trust a client-provided user ID.
    const encoded = token.split(".")[1].replaceAll("-", "+").replaceAll("_", "/");
    sessionId = JSON.parse(atob(encoded.padEnd(Math.ceil(encoded.length / 4) * 4, "="))).session_id;
    if (typeof sessionId !== "string" || !uuid.test(sessionId)) return json({ error: "recent_sign_in_required" }, 401);
  } catch { return json({ error: "invalid_request" }, 400); }

  try {
    const { data: job, error: prepareError } = await client.rpc("prepare_account_erasure", {
      p_request_id: body.request_id, p_user_id: user.id, p_session_id: sessionId,
    });
    if (prepareError) {
      if (prepareError.message === "Recent sign-in required.") return json({ error: "recent_sign_in_required" }, 401);
      if (prepareError.code === "55000" || prepareError.code === "PGRST202") {
        return json({ error: "account_erasure_not_ready", request_id: body.request_id }, 503);
      }
      return json({ error: "erasure_review_required", request_id: body.request_id }, 409);
    }
    if (job.phase === "needs_handoff") return json({ status: "needs_handoff", request_id: body.request_id }, 409);
    let cleanup: StorageCleanupResult;
    if (isCacheCleanupState(job.cache_cleanup_state)) {
      try {
        // The receipt is immutable, but the source deletion must remain
        // retryable until erase_account_database can prove no object remains.
        await removePlannedStorageObjects(
          client.storage,
          job.storage_objects as PlannedStorageObject[],
        );
      } catch {
        return json({ error: "storage_delete_failed", request_id: body.request_id }, 503);
      }
      // Retry after an earlier deletion attempt: retain the original truthful
      // cache result instead of replacing it with "no files" after removal.
      cleanup = {
        state: job.cache_cleanup_state,
        publicObjectCount: Number(job.public_object_count ?? 0),
        purgeRequestedCount: Number(job.purge_requested_count ?? 0),
        purgeFailedCount: Number(job.purge_failed_count ?? 0),
      };
    } else {
      try {
        cleanup = await removeErasureStorageObjects(
          client.storage,
          url,
          serviceRoleKey,
          job.storage_objects as PlannedStorageObject[],
        );
      } catch {
        return json({ error: "storage_delete_failed", request_id: body.request_id }, 503);
      }
      const { error: cacheReceiptError } = await client.rpc("record_account_erasure_cache_cleanup", {
        p_request_id: body.request_id,
        p_cache_cleanup_state: cleanup.state,
        p_public_object_count: cleanup.publicObjectCount,
        p_purge_requested_count: cleanup.purgeRequestedCount,
        p_purge_failed_count: cleanup.purgeFailedCount,
      });
      if (cacheReceiptError) {
        return json({ error: "cache_cleanup_receipt_failed", request_id: body.request_id }, 503);
      }
    }
    // The erasure guard already blocks account writes. Revoke the remaining
    // sessions only after media cleanup and its non-identifying receipt succeed,
    // so a retry remains possible when Storage deletion itself fails.
    const { error: signOutError } = await client.auth.admin.signOut(token, "global");
    if (signOutError && signOutError.status !== 404) {
      return json({ error: "session_revocation_failed", request_id: body.request_id }, 503);
    }
    const { error: eraseError } = await client.rpc("erase_account_database", { p_request_id: body.request_id });
    if (eraseError) return json({ error: "database_erasure_failed", request_id: body.request_id }, 503);
    const { error: deleteError } = await client.auth.admin.deleteUser(user.id);
    // The Auth deletion trigger commits the completion receipt atomically.
    if (deleteError) {
      const { data: receipt } = await client.rpc("get_account_erasure_receipt", { p_request_id: body.request_id });
      if (receipt?.phase !== "completed") return json({ error: "auth_erasure_failed", request_id: body.request_id }, 503);
    }
    const { data: receipt, error: receiptError } = await client.rpc("get_account_erasure_receipt", {
      p_request_id: body.request_id,
    });
    if (receiptError || receipt?.phase !== "completed") {
      return json({ error: "auth_erasure_failed", request_id: body.request_id }, 503);
    }
    return json({
      status: "completed",
      request_id: body.request_id,
      cache_cleanup: {
        status: receipt.cache_cleanup_state,
        public_object_count: receipt.public_object_count,
        purge_requested_count: receipt.purge_requested_count,
        purge_failed_count: receipt.purge_failed_count,
      },
    });
  } catch {
    return json({ error: "erasure_retry_required", request_id: body.request_id }, 503);
  }
});
