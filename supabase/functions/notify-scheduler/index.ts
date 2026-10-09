import { buildPushMessage } from "../_shared/push-message.ts";
import { isDevelopmentDeliveryDisabled } from "../_shared/delivery-guard.ts";
import { getLeaderIdentitySetsByGroup } from "../_shared/leader-identities.ts";
import { getCurrentGroupAccounts } from "../_shared/current-group-accounts.ts";
import { isInternalWebhookRequest } from "../_shared/internal-webhook-auth.ts";
import {
  calculateIncompleteWeeklyGroups,
  getNotificationAdminProfiles,
} from "../_shared/notification-targets.ts";
// chore: trigger dev deployment 2026-04-11
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const FIREBASE_PROJECT_ID = Deno.env.get("FIREBASE_PROJECT_ID");
const FIREBASE_CLIENT_EMAIL = Deno.env.get("FIREBASE_CLIENT_EMAIL");
const FIREBASE_PRIVATE_KEY = Deno.env.get("FIREBASE_PRIVATE_KEY");
type SupabaseClientLike = any;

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

async function sendPush(
  accessToken: string,
  token: string,
  title: string,
  body: string,
  tag = "grace-note-scheduler",
): Promise<{ success: boolean; unregistered?: boolean }> {
  const res = await fetch(
    `https://fcm.googleapis.com/v1/projects/${FIREBASE_PROJECT_ID}/messages:send`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${accessToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        message: buildPushMessage(token, title, body, "/attendance", tag),
      }),
    }
  );
  if (res.ok) return { success: true };
  const errorBody = await res.text().catch(() => "");
  return {
    success: false,
    unregistered: errorBody.includes("UNREGISTERED") ||
      errorBody.includes("registration-token-not-registered"),
  };
}

function getCurrentSundayDateKey(nowKST: Date): string {
  const sunday = new Date(nowKST);
  sunday.setDate(nowKST.getDate() - nowKST.getDay());
  return sunday.toISOString().split("T")[0];
}

async function ensureCurrentWeekRows(
  supabase: SupabaseClientLike,
  nowKST: Date,
  force: boolean,
  log: string[],
) {
  const dayOfWeek = nowKST.getDay();
  if (!force && dayOfWeek !== 0) {
    log.push("[week_bootstrap] Skipped: not Sunday KST");
    return;
  }

  const weekDate = getCurrentSundayDateKey(nowKST);
  const { data, error } = await supabase.rpc("ensure_current_week_exists_for_active_churches", {
    p_week_date: weekDate,
  });

  if (error) {
    log.push(`[week_bootstrap] Failed for ${weekDate}: ${error.message}`);
    return;
  }

  const rows = Array.isArray(data) ? data : [];
  const createdCount = rows.filter((row: any) => row?.created === true).length;
  log.push(`[week_bootstrap] Week ${weekDate}: ensured ${rows.length}, created ${createdCount}`);
}

async function getLeaderRowsByGroups(
  supabase: SupabaseClientLike,
  groupIds: string[],
  includePushPreference = false,
): Promise<any[]> {
  return getCurrentGroupAccounts(supabase, groupIds, { leadersOnly: true, includePushPreference });
}

async function getCandidateDisplayNames(
  supabase: SupabaseClientLike,
  candidateKeys: string[],
): Promise<string> {
  const personIds = candidateKeys
    .filter((key) => key.startsWith("person:"))
    .map((key) => key.replace("person:", ""));
  const directoryIds = candidateKeys
    .filter((key) => key.startsWith("directory:"))
    .map((key) => key.replace("directory:", ""));

  const names: string[] = [];

  if (personIds.length > 0) {
    const { data: people } = await supabase
      .from("people")
      .select("id, display_name")
      .in("id", personIds);
    names.push(...(people || []).map((person: any) => person.display_name).filter(Boolean));
  }

  if (directoryIds.length > 0) {
    const { data: directoryRows } = await supabase
      .from("person_department_directory_read")
      .select("legacy_member_directory_id, full_name")
      .in("legacy_member_directory_id", directoryIds);
    names.push(...(directoryRows || []).map((member: any) => member.full_name).filter(Boolean));
  }

  return [...new Set(names)].join(", ");
}

Deno.serve(async (req: Request) => {
  const url = new URL(req.url);
  const task = url.searchParams.get("task");
  const force = url.searchParams.get("force") === "true"; // bypass time/day check for manual testing
  const dryRun = url.searchParams.get("dry_run") === "true"; // calculate targets without sending push
  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY);

  // Require the private webhook secret even when verify_jwt=false. This keeps
  // force and dry-run from becoming an unauthenticated service-role oracle.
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

  const accessToken = dryRun || task === "ensure_current_week" ? "" : await getAccessToken();

  const nowKST = new Date(new Date().getTime() + (9 * 60 * 60 * 1000));
  const dayOfWeek = nowKST.getDay();
  const hourKST = nowKST.getHours();
  const minuteKST = nowKST.getMinutes();

  const log: string[] = [];
  log.push(`Task: ${task}, Day: ${dayOfWeek}, Hour(KST): ${hourKST}, Minute(KST): ${minuteKST}, Force: ${force}, DryRun: ${dryRun}`);

  const { data: activeDepts } = await supabase.from("departments").select("id, name, church_id, leader_reminder_enabled, leader_reminder_days, leader_reminder_time, climbing_alert_enabled, climbing_alert_day, climbing_alert_time");
  if (!activeDepts?.length) return new Response(JSON.stringify({ log: ["No departments found"] }));

  if (task === "all_tasks" || task === "ensure_current_week") {
    if (dryRun) {
      log.push("[week_bootstrap] Dry run: skipped ensure_current_week_exists_for_active_churches write");
    } else {
      await ensureCurrentWeekRows(supabase, nowKST, force, log);
    }
  }

  if (task === "all_tasks" || task === "leader_reminder") {
    // 1. Leader Reminder
    const reminderDepts = force
      ? activeDepts.filter(c => c.leader_reminder_enabled)
      : activeDepts.filter(c => {
        if (!c.leader_reminder_enabled || !c.leader_reminder_days?.includes(dayOfWeek)) return false;
        const [h, m] = (c.leader_reminder_time || '').split(':').map(Number);
        return h === hourKST && (m || 0) === minuteKST;
      });

    log.push(`[leader_reminder] Matched depts: ${reminderDepts.map(d => d.name).join(', ') || 'none'}`);

    if (reminderDepts.length > 0) {
      const dateStr = getCurrentSundayDateKey(nowKST);
      log.push(`[leader_reminder] Week date: ${dateStr}`);

      const reminderDeptIds = reminderDepts.map(c => c.id);
      const reminderChurchIds = [...new Set(reminderDepts.map(c => c.church_id))];

      const { data: weeks } = await supabase.from("weeks").select("id, church_id").in("church_id", reminderChurchIds).eq("week_date", dateStr);
      log.push(`[leader_reminder] Weeks found: ${weeks?.length || 0}`);

      if (weeks?.length) {
        const { data: allGroups } = await supabase.from("groups").select("id, name, department_id, church_id").in("department_id", reminderDeptIds);
        // group_week_record_submissions is the completion source of truth.
        // Raw attendance/prayer row existence is insufficient because autosave
        // can leave only a partial record behind.
        const { data: submissionRows } = await supabase
          .from("group_week_record_submissions")
          .select("group_id, week_id, attendance_submitted_at, prayer_submitted_at, attendance_submission_kind, prayer_submission_kind")
          .in("week_id", weeks.map(w => w.id));
        // Prayer rows are retained only to explain a missing submission that
        // has a draft; they never mark a week complete.
        const { data: prayerRows } = await supabase
          .from("prayer_entries")
          .select("group_id, recorded_group_id, week_id, status")
          .in("week_id", weeks.map(w => w.id));

        // The submission's group_id is the canonical recorded owner. The
        // helper also understands recorded_group_id for restored legacy rows.
        const {
          attendedKeys,
          publishedPrayerKeys,
          draftOnlyKeys,
          incompleteGroups,
        } = calculateIncompleteWeeklyGroups(
          allGroups || [],
          weeks,
          submissionRows || [],
          prayerRows || [],
        );

        log.push(`[leader_reminder] Total groups: ${allGroups?.length || 0}, Attended: ${attendedKeys.size}, Prayed: ${publishedPrayerKeys.size}, Incomplete: ${incompleteGroups.length}`);
        log.push(`[leader_reminder] Incomplete groups: ${incompleteGroups.map(g => g.name).join(', ') || 'none'}`);

        if (incompleteGroups.length > 0) {
          // Build detail per incomplete group: what's missing
          const groupMissing = new Map<string, { name: string; noAttendance: boolean; noPrayer: boolean; hasDraftOnly: boolean }>();
          for (const g of incompleteGroups) {
            const key = `${g.id}:${g.week_id}`;
            groupMissing.set(g.id, {
              name: g.name || "조",
              noAttendance: !attendedKeys.has(key),
              noPrayer: !publishedPrayerKeys.has(key),
              hasDraftOnly: !publishedPrayerKeys.has(key) && draftOnlyKeys.has(key),
            });
          }

          const leaders = await getLeaderRowsByGroups(
            supabase,
            incompleteGroups.map(g => g.id),
            true,
          );

          // Build map: leader profile_id → list of { groupName, missing info }
          const leaderGroupMap = new Map<string, { name: string; noAttendance: boolean; noPrayer: boolean; hasDraftOnly: boolean }[]>();
          (leaders || [])
            .filter(l => (l.profiles as any)?.push_reminder_enabled === true && l.profile_id)
            .forEach(l => {
              const info = groupMissing.get(l.group_id);
              if (!info) return;
              const existing = leaderGroupMap.get(l.profile_id) || [];
              existing.push(info);
              leaderGroupMap.set(l.profile_id, existing);
            });

          const uniqueLeaderIds = [...leaderGroupMap.keys()];
          log.push(`[leader_reminder] Target leaders: ${uniqueLeaderIds.length}`);

          if (uniqueLeaderIds.length > 0) {
            const { data: tokens } = await supabase.from("fcm_tokens").select("token, user_id").in("user_id", uniqueLeaderIds).like("device_info", "native:%");
            // Keep every current device token. A user can have multiple tokens
            // for one platform after rotation, and device_info is not a stable
            // identity for deciding which registration to drop.
            const seen = new Set<string>();
            const uniqueTokens = (tokens || []).filter(t => {
              if (!t.token || seen.has(t.token)) return false;
              seen.add(t.token);
              return true;
            });
            log.push(`[leader_reminder] Sending to ${uniqueTokens.length} devices`);
            const title = "📝 이번주 기도제목을 업로드해주세요!";
            if (dryRun) {
              log.push(`[leader_reminder] Dry run skipped send for ${uniqueTokens.length} devices`);
            } else {
              const results = await Promise.allSettled(uniqueTokens.map(t => {
                const groups = leaderGroupMap.get(t.user_id) || [];
                const details = groups.map(g => {
                  const missing: string[] = [];
                  if (g.noAttendance) missing.push("출석 미체크");
                  if (g.noPrayer && g.hasDraftOnly) missing.push("임시저장 확인 필요");
                  else if (g.noPrayer) missing.push("기도제목 미등록");
                  return `${g.name}(${missing.join(", ")})`;
                });
                const body = `${details.join(", ")} 🙏`;
                return sendPush(accessToken, t.token, title, body, "grace-note-leader-reminder");
              }));
              const expiredTokens = results.flatMap((result, index) =>
                result.status === "fulfilled" && result.value.unregistered
                  ? [uniqueTokens[index].token]
                  : []
              );
              if (expiredTokens.length > 0) {
                await supabase.from("fcm_tokens").delete().in("token", expiredTokens);
              }
              const sent = results.filter(r => r.status === 'fulfilled' && r.value.success).length;
              log.push(`[leader_reminder] Sent: ${sent}/${uniqueTokens.length}`);
            }
          }
        }
      }
    }
  }

  if (task === "all_tasks" || task === "climbing_reminder") {
    // 2. Climbing Alert
    const climbingDepts = force
      ? activeDepts.filter(c => c.climbing_alert_enabled)
      : activeDepts.filter(c => {
        if (!c.climbing_alert_enabled || c.climbing_alert_day !== dayOfWeek) return false;
        const [h, m] = (c.climbing_alert_time || '').split(':').map(Number);
        return h === hourKST && (m || 0) === minuteKST;
      });

    log.push(`[climbing] Matched depts: ${climbingDepts.map(d => d.name).join(', ') || 'none'}`);

    if (climbingDepts.length > 0) {
      const climbingDeptIds = climbingDepts.map(c => c.id);

      const { data: groups } = await supabase
        .from("groups")
        .select("id, name, climbing_threshold, department_id, church_id")
        .in("department_id", climbingDeptIds)
        .eq("is_new_member_group", true);

      log.push(`[climbing] New member groups: ${groups?.map(g => `${g.name}(threshold:${g.climbing_threshold})`).join(', ') || 'none'}`);

      if (groups?.length) {
        for (const group of groups) {
          if (!group.climbing_threshold) continue;
          const leaderIdentities = await getLeaderIdentitySetsByGroup(supabase, group.id);

          const { data: attendance } = await supabase
            .from("attendance")
            .select("person_id, directory_member_id")
            .eq("group_id", group.id)
            .eq("status", "present");
          const counts: Record<string, number> = {};
          attendance?.forEach(a => {
            const personId = a.person_id as string | null;
            const directoryId = a.directory_member_id as string | null;
            if (personId && leaderIdentities.personIds.has(personId)) return;
            if (!personId && directoryId && leaderIdentities.legacyDirectoryIds.has(directoryId)) return;

            const candidateKey = personId
              ? `person:${personId}`
              : directoryId
                ? `directory:${directoryId}`
                : null;
            if (candidateKey) {
              counts[candidateKey] = (counts[candidateKey] || 0) + 1;
            }
          });
          const targetThreshold = group.climbing_threshold - 1;
          const candidates = Object.entries(counts).filter(([_, count]) => count === targetThreshold);

          log.push(`[climbing] ${group.name}: ${attendance?.length || 0} attendance records, ${candidates.length} candidates at threshold ${targetThreshold}`);

          if (candidates.length > 0) {
            const memberNames = await getCandidateDisplayNames(supabase, candidates.map(c => c[0]));
            const leaders = await getLeaderRowsByGroups(supabase, [group.id], true);
            const leaderIds = (leaders || [])
              .filter((leader) => leader.profiles?.push_reminder_enabled !== false)
              .map((leader) => leader.profile_id)
              .filter((id): id is string => Boolean(id));

            // Also notify department admins
            const adminProfiles = await getNotificationAdminProfiles(
              supabase,
              group.church_id,
              group.department_id,
              { includePushPreference: true },
            );
            const adminIds = adminProfiles
              .filter((profile) => profile.push_reminder_enabled !== false)
              .map((profile) => profile.id)
              .filter((id): id is string => Boolean(id));

            const allRecipientIds = [...new Set([...leaderIds, ...adminIds])].filter(id => id);
            log.push(`[climbing] Recipients: ${allRecipientIds.length} (leaders: ${leaderIds.length}, admins: ${adminIds.length})`);

            if (allRecipientIds.length > 0) {
              const { data: tokens } = await supabase.from("fcm_tokens").select("token, user_id").in("user_id", allRecipientIds).like("device_info", "native:%");
              const seen = new Set<string>();
              const uniqueTokens = (tokens || []).filter(t => {
                if (!t.token || seen.has(t.token)) return false;
                seen.add(t.token);
                return true;
              });
              const title = "🧗 등반 예정자 알림";
              const body = `다음 번 출석 시 등반 예정자가 있습니다: ${memberNames}`;
              if (dryRun) {
                log.push(`[climbing] Dry run skipped send to ${uniqueTokens.length} devices for candidates: ${memberNames}`);
                continue;
              }
              const results = await Promise.allSettled(uniqueTokens.map(t => sendPush(accessToken, t.token, title, body, "grace-note-climbing")));
              const expiredTokens = results.flatMap((result, index) =>
                result.status === "fulfilled" && result.value.unregistered
                  ? [uniqueTokens[index].token]
                  : []
              );
              if (expiredTokens.length > 0) {
                await supabase.from("fcm_tokens").delete().in("token", expiredTokens);
              }
              const sent = results.filter(r => r.status === 'fulfilled' && r.value.success).length;
              log.push(`[climbing] Sent: ${sent}/${uniqueTokens.length} for candidates: ${memberNames}`);
            }
          }
        }
      }
    }
  }

  console.log(log.join('\n'));
  return new Response(JSON.stringify({ log }, null, 2));
});
