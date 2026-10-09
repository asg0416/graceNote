import { buildPushMessage } from "../_shared/push-message.ts";
import {
  isDevelopmentDeliveryDisabled,
} from "../_shared/delivery-guard.ts";
import { getPrayerPersonName } from "../_shared/prayer-person-name.ts";
import { getCurrentGroupAccounts } from "../_shared/current-group-accounts.ts";
import { isInternalWebhookRequest } from "../_shared/internal-webhook-auth.ts";
import {
  buildPrayerNotificationEventKey,
  getPrayerNotificationEventType,
} from "../_shared/prayer-notification-key.ts";
import { notificationRecordMatchesCurrent } from "../_shared/notification-payload.ts";
import { getNotificationAdminProfileIds } from "../_shared/notification-targets.ts";
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const FIREBASE_PROJECT_ID = Deno.env.get("FIREBASE_PROJECT_ID");
const FIREBASE_CLIENT_EMAIL = Deno.env.get("FIREBASE_CLIENT_EMAIL");
const FIREBASE_PRIVATE_KEY = Deno.env.get("FIREBASE_PRIVATE_KEY");

const APP_BASE_URL = "https://grace-note-app-pwa-asg0416.vercel.app";
type SupabaseClientLike = any;

const uniqueStrings = (values: unknown[]): string[] => [
  ...new Set(values.filter((value): value is string => typeof value === "string" && value.length > 0)),
];

async function getLeaderProfileIdsByGroups(supabase: SupabaseClientLike, groupIds: string[]): Promise<string[]> {
  return uniqueStrings((await getCurrentGroupAccounts(supabase, groupIds, { leadersOnly: true })).map(row => row.profile_id));
}

async function getActiveProfileIdsByGroups(supabase: SupabaseClientLike, groupIds: string[]): Promise<string[]> {
  return uniqueStrings((await getCurrentGroupAccounts(supabase, groupIds)).map(row => row.profile_id));
}

async function getAccessToken(): Promise<string> {
  const privateKey = FIREBASE_PRIVATE_KEY!.replace(/\\n/g, "\n");
  const header = { alg: "RS256", typ: "JWT" };
  const now = Math.floor(Date.now() / 1000);
  const claim = {
    iss: FIREBASE_CLIENT_EMAIL,
    aud: "https://oauth2.googleapis.com/token",
    exp: now + 3600,
    iat: now,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
  };
  const toBase64Url = (data: string) =>
    btoa(data).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const headerB64 = toBase64Url(JSON.stringify(header));
  const claimB64 = toBase64Url(JSON.stringify(claim));
  const unsignedToken = `${headerB64}.${claimB64}`;
  const keyData = privateKey
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "");
  const binaryKey = Uint8Array.from(atob(keyData), (c) => c.charCodeAt(0));
  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8", binaryKey,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false, ["sign"]
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", cryptoKey,
    new TextEncoder().encode(unsignedToken)
  );
  const signatureB64 = toBase64Url(String.fromCharCode(...new Uint8Array(signature)));
  const jwt = `${unsignedToken}.${signatureB64}`;

  const tokenRes = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: `grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer&assertion=${jwt}`,
  });
  const tokenData = await tokenRes.json();
  return tokenData.access_token;
}

// Internal function to send native Android/iOS push via Google's FCM v1 API.
async function sendPush(accessToken: string, token: string, title: string, body: string, payload: any = {}): Promise<{ success: boolean; unregistered?: boolean }> {
  const res = await fetch(
    `https://fcm.googleapis.com/v1/projects/${FIREBASE_PROJECT_ID}/messages:send`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        message: buildPushMessage(token, title, body, payload.link || "/", payload.tag || "groo"),
      }),
    }
  );
  const responseBody = await res.text();
  if (!res.ok) {
    const errStr = responseBody;
    console.error("[notify-event] Send failed:", errStr);
    const isUnregistered = errStr.includes("UNREGISTERED") || errStr.includes("registration-token-not-registered");
    return { success: false, unregistered: isUnregistered };
  }
  return { success: true };
}

Deno.serve(async (req: Request) => {
  const url = new URL(req.url);
  const dryRun = url.searchParams.get("dry_run") === "true";
  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

  // The webhook secret is checked through the DEV Vault-backed RPC. This also
  // works when the gateway is configured with verify_jwt=false; with the
  // current verify_jwt=true setting, the caller additionally supplies a valid
  // service-role Authorization header before reaching this handler.
  const authorized = await isInternalWebhookRequest(
    supabase,
    req.headers.get("x-groo-webhook-secret"),
    Deno.env.get("NOTIFICATION_WEBHOOK_SECRET"),
  );
  if (!authorized) {
    return new Response(JSON.stringify({ error: "Internal notification authorization required" }), {
      status: 401,
      headers: { "Content-Type": "application/json" },
    });
  }

  // Development clones may calculate targets, but must never call FCM. Keep
  // dry-run inspection available for synthetic verification.
  if (isDevelopmentDeliveryDisabled(SUPABASE_URL, dryRun)) {
    return new Response(JSON.stringify({ error: "Development delivery is disabled", code: "development_delivery_disabled" }), {
      status: 503,
      headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" },
    });
  }

  const payload = await req.json();
  const { table, record, old_record, type } = payload;

  console.log(`[notify-event] Triggered for ${table} on ${type}. DryRun: ${dryRun}`);

  if (type !== 'INSERT' && type !== 'UPDATE') return new Response(JSON.stringify({ skipped: true }));

  // The callback body is authenticated but still treated as untrusted input.
  // Re-read the current row so a leaked callback token cannot invent a prayer
  // status/group/revision and cause a notification for unrelated data.
  if (table === "prayer_entries") {
    if (!record?.id) {
      return new Response(JSON.stringify({ skipped: true, reason: "missing_record_id" }), { status: 400 });
    }
    const { data: currentPrayer, error: prayerReadError } = await supabase
      .from("prayer_entries")
      .select("id,status,group_id,week_id,author_id,member_id,directory_member_id,person_id,first_published_at,created_at,updated_at,content,ai_refined_content")
      .eq("id", record.id)
      .maybeSingle();
    if (prayerReadError || !currentPrayer) {
      return new Response(JSON.stringify({ skipped: true, reason: "prayer_not_found" }), { status: 404 });
    }
    if (!notificationRecordMatchesCurrent(
      record,
      currentPrayer,
      ["id", "status", "group_id", "week_id", "author_id", "member_id", "directory_member_id", "person_id", "first_published_at", "created_at", "updated_at", "content", "ai_refined_content"],
    )) {
      return new Response(JSON.stringify({ skipped: true, reason: "stale_or_invalid_payload" }), { status: 409 });
    }
  }

  const accessToken = dryRun ? "" : await getAccessToken();
  let title = "";
  let body = "";
  let link = "/";
  let targetUserIds: string[] = [];
  let preferenceField: string = "";

  if (table === 'prayer_entries') {
    // Only send notifications for published prayers (not drafts)
    if (record.status !== 'published') {
      console.log(`[notify-event] Skipping prayer notification: status is '${record.status}', not 'published'`);
      return new Response(JSON.stringify({ skipped: true, reason: "not_published" }));
    }
    if (!record.id || !record.group_id || !record.week_id) {
      console.log("[notify-event] Skipping prayer notification: missing entry/group/week identity");
      return new Response(JSON.stringify({ skipped: true, reason: "missing_prayer_identity" }));
    }

    // 1. Atomic dedup: INSERT with UNIQUE constraint on the prayer revision.
    // Retries for one revision skip, while each changed published revision can
    // notify independently.
    if (!dryRun) {
      const eventType = getPrayerNotificationEventType(type, old_record);
      const eventKey = await buildPrayerNotificationEventKey(
        type,
        record,
        old_record,
      );
      const { data: inserted, error: dedupError } = await supabase
        .from("notification_dedup")
        .insert({
          prayer_entry_id: record.id,
          group_id: record.group_id,
          week_id: record.week_id,
          event_type: eventType,
          event_key: eventKey,
        })
        .select("id")
        .single();

      if (dedupError || !inserted) {
        console.log(`[notify-event] Skipping duplicate ${type} notification (dedup conflict)`);
        return new Response(JSON.stringify({ skipped: true, reason: "dedup" }));
      }
    }

    // 2. Data fetching
    const { data: group } = await supabase.from("groups").select("name, church_id, department_id").eq("id", record.group_id).single();
    const memberName = await getPrayerPersonName(supabase, record.person_id);

    // Determine first publish vs re-publish using first_published_at column.
    // - first_published_at is set by DB trigger on first publish (draft→published or direct INSERT with published).
    // - If old_record already had first_published_at set, this is an edit (re-publish), not a first registration.
    // - For INSERT type, it's always a first publish.
    const isTrueUpdate = type === 'UPDATE' && old_record?.first_published_at != null;

    title = isTrueUpdate
      ? `✏️ [${group?.name || '조'}] 기도제목 수정`
      : `🙏 [${group?.name || '조'}] 기도제목 업데이트`;
    body = isTrueUpdate
      ? `${memberName}님의 기도제목이 수정되었습니다.`
      : `${memberName}님의 기도제목이 등록되었습니다. 함께 기도해주세요!`;
    link = `/attendance/share?groupId=${record.group_id}`;
    preferenceField = "push_prayer_enabled";

    // 2. Target users: department leaders + department admins (excluding author)
    const departmentId = group?.department_id;
    if (!departmentId) {
      console.log("[notify-event] No department_id found for group, skipping");
      return new Response(JSON.stringify({ skipped: true, reason: "no_department" }));
    }

    // Get all groups in the same department
    const { data: deptGroups } = await supabase.from("groups").select("id").eq("department_id", departmentId);
    const deptGroupIds = (deptGroups || []).map(g => g.id);

    // Get leaders from all groups in the department.
    // Canonical account lookup does not fall back to legacy group assignments.
    const leaderIds = await getLeaderProfileIdsByGroups(supabase, deptGroupIds);

    // Department administrators are explicit, time-bounded scope grants.
    // A profile's legacy role/department columns alone must not expand this
    // notification to every administrator in the department.
    const adminIds = await getNotificationAdminProfileIds(
      supabase,
      group?.church_id,
      departmentId,
    );

    // Exclude the author (prayer_entries uses author_id, not created_by)
    const authorId = record.author_id || record.created_by || record.user_id;
    targetUserIds = [...new Set([
      ...leaderIds,
      ...adminIds,
    ])].filter(id => id !== authorId);

  } else if (table === 'notices') {
    title = `\ud83d\udce2 \uc0c8 \uacf5\uc9c0\uc0ac\ud56d: ${record.title}`;
    const plainContent = (record.content || "").replace(/<[^>]*>/g, "").trim();
    body = plainContent.substring(0, 50) + (plainContent.length > 50 ? "..." : "");
    link = "/home/notices";
    preferenceField = "push_notice_enabled";

    // Determine target users based on notice scope
    const tChurchIds: string[] = record.target_church_ids?.length ? record.target_church_ids : [];
    const tDeptIds: string[] = record.target_department_ids?.length ? record.target_department_ids : [];

    if (record.is_global) {
      // Global notice
      if (!record.church_id && tChurchIds.length === 0) {
        // No church specified: master global → ALL users
        const { data: author } = await supabase.from("profiles").select("role, is_master").eq("id", record.created_by).single();
        if (author?.is_master === true || author?.role === 'system_admin') {
          const { data: allUsers } = await supabase.from("profiles").select("id");
          targetUserIds = (allUsers || []).map(u => u.id);
        } else {
          console.log("[notify-event] Global notice without church_id from non-master, skipping");
        }
      } else {
        // Church-scoped global
        const churchId = record.church_id;
        const { data: allUsers } = await supabase.from("profiles").select("id").eq("church_id", churchId);
        targetUserIds = (allUsers || []).map(u => u.id);
      }
    } else if (tDeptIds.length > 0) {
      // Multi-department target (new array column)
      const { data: deptGroups } = await supabase.from("groups").select("id").in("department_id", tDeptIds);
      const groupIds = (deptGroups || []).map(g => g.id);
      if (groupIds.length > 0) {
        targetUserIds = await getActiveProfileIdsByGroups(supabase, groupIds);
      }
    } else if (tChurchIds.length > 0) {
      // Multi-church target (no departments selected → all users in those churches)
      const { data: churchUsers } = await supabase.from("profiles").select("id").in("church_id", tChurchIds);
      targetUserIds = (churchUsers || []).map(u => u.id);
    } else if (record.department_id) {
      // Legacy single department target
      const { data: deptGroups } = await supabase.from("groups").select("id").eq("department_id", record.department_id);
      const groupIds = (deptGroups || []).map(g => g.id);
      targetUserIds = await getActiveProfileIdsByGroups(supabase, groupIds);
    } else if (record.church_id) {
      // Legacy single church target (no department)
      const { data: churchUsers } = await supabase.from("profiles").select("id").eq("church_id", record.church_id);
      targetUserIds = (churchUsers || []).map(u => u.id);
    }
  }

  if (targetUserIds.length === 0) return new Response(JSON.stringify({ skipped: true }));

  // 3. Filter targets by preference (NEW)
  const { data: preferredProfiles } = await supabase
    .from("profiles")
    .select("id")
    .in("id", targetUserIds)
    .eq(preferenceField, true);

  const finalRecipientIds = (preferredProfiles || []).map(p => p.id);
  if (finalRecipientIds.length === 0) return new Response(JSON.stringify({ filtered: true }));

  // 4. Token identification: deliver to every currently registered device.
  // A member may be signed in on both Android and iOS; selecting one token per
  // user silently drops one of those devices.
  const { data: tokens } = await supabase
    .from("fcm_tokens")
    .select("token, user_id")
    .in("user_id", finalRecipientIds)
    .like("device_info", "native:%")
    .order("updated_at", { ascending: false });

  if (!tokens?.length) return new Response(JSON.stringify({ skipped: true }));

  // Token deduplication by token (the same token can be present in retries or
  // legacy rows, while distinct devices must remain eligible).
  const seenTokens = new Set<string>();
  const uniqueTokens = (tokens || [])
    .filter((row) => {
      if (!row.token || seenTokens.has(row.token)) return false;
      seenTokens.add(row.token);
      return true;
    })
    .map((row) => [row.user_id, row.token] as [string, string]);
  // Use distinct tags per notification record to prevent separate prayers
  // from overwriting each other while an edit can replace that prayer's alert.
  // - notices: unique per notice id
  const tag = table === 'prayer_entries'
    ? `prayer-${record.id}`
    : `notice-${record.id}`;

  if (dryRun) {
    console.log(`[notify-event] Dry run target users: ${finalRecipientIds.length}, devices: ${uniqueTokens.length}, tag: ${tag}`);
    return new Response(JSON.stringify({
      dry_run: true,
      table,
      target_user_count: finalRecipientIds.length,
      device_count: uniqueTokens.length,
      tag,
      title,
      body,
      link,
    }));
  }

  const results = await Promise.allSettled(
    uniqueTokens.map(([userId, token]) => sendPush(accessToken, token, title, body, { link, tag }))
  );

  // Cleanup: remove expired/unregistered tokens
  const expiredTokens: string[] = [];
  results.forEach((result, index) => {
    if (result.status === 'fulfilled' && result.value.unregistered) {
      expiredTokens.push(uniqueTokens[index][1]);
    }
  });
  if (expiredTokens.length > 0) {
    await supabase.from("fcm_tokens").delete().in("token", expiredTokens);
    console.log(`[notify-event] Cleaned up ${expiredTokens.length} expired token(s)`);
  }

  // Keep keyed revisions permanently so a retried trigger cannot deliver the
  // same edit again after a short cleanup window. Legacy rows without an event
  // key may still be trimmed while old deployments drain.
  void (async () => {
    try {
      await supabase.from("notification_dedup")
        .delete()
        .is("event_key", null)
        .lt("created_at", new Date(Date.now() - 5 * 60 * 1000).toISOString());
      console.log("[notify-event] Legacy dedup cleanup done");
    } catch (_) {
      // Best-effort cleanup only. Do not fail notification delivery.
    }
  })();

  const sent = results.filter(r => r.status === 'fulfilled' && r.value.success).length;
  console.log(`[notify-event] Sent: ${sent}/${uniqueTokens.length}, expired cleaned: ${expiredTokens.length}`);
  return new Response(JSON.stringify({
    sent,
    total: uniqueTokens.length,
    cleaned: expiredTokens.length,
  }));
});
