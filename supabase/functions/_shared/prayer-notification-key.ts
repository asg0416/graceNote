type PrayerRecord = Record<string, unknown>;

const CONTENT_FIELDS = [
  "status",
  "content",
  "ai_refined_content",
  "group_id",
  "week_id",
  "author_id",
  "person_id",
  "member_id",
  "directory_member_id",
  "recorded_group_id",
  "recorded_department_id",
] as const;

/**
 * Published prayers have two notification meanings: their first publication
 * and a later edit. The old row is the authoritative signal for the latter.
 */
export function getPrayerNotificationEventType(
  type: unknown,
  oldRecord?: PrayerRecord | null,
): "prayer_published" | "prayer_updated" {
  return type === "UPDATE" && oldRecord?.first_published_at != null
    ? "prayer_updated"
    : "prayer_published";
}

function textRevision(value: unknown): string | null {
  if (value == null) return null;
  const text = String(value);
  return text.length > 0 ? text : null;
}

async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(value),
  );
  return [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

/**
 * Builds a bounded, retry-stable key for one prayer notification revision.
 * The timestamp/version distinguishes revisions while the content digest also
 * handles rapid successive updates that happen to share a timestamp.
 */
export async function buildPrayerNotificationEventKey(
  type: unknown,
  record: PrayerRecord,
  oldRecord?: PrayerRecord | null,
): Promise<string> {
  const eventType = getPrayerNotificationEventType(type, oldRecord);
  const revision = eventType === "prayer_updated"
    ? textRevision(record.updated_at) ??
      textRevision(record.content_version) ??
      textRevision(record.version)
    : textRevision(record.first_published_at) ??
      textRevision(record.created_at) ??
      textRevision(record.updated_at);

  const content = JSON.stringify(
    CONTENT_FIELDS.map((field) => [field, record[field] ?? null]),
  );
  const digest = await sha256Hex(content);
  return `${eventType}:${revision ?? "content"}:${digest}`;
}
