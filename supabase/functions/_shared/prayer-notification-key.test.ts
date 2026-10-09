import assert from "node:assert/strict";
import test from "node:test";
import {
  buildPrayerNotificationEventKey,
  getPrayerNotificationEventType,
} from "./prayer-notification-key.ts";

const published = {
  id: "prayer-1",
  status: "published",
  content: "첫 번째 기도제목",
  group_id: "group-1",
  week_id: "week-1",
  author_id: "profile-1",
  first_published_at: "2026-09-25T01:00:00Z",
  created_at: "2026-09-25T00:00:00Z",
  updated_at: "2026-09-25T01:00:00Z",
};

test("first publication retries keep the same dedup key", async () => {
  const first = await buildPrayerNotificationEventKey("INSERT", published);
  const retry = await buildPrayerNotificationEventKey("INSERT", { ...published });

  assert.equal(getPrayerNotificationEventType("INSERT"), "prayer_published");
  assert.equal(first, retry);
});

test("each changed prayer revision gets a new update key", async () => {
  const oldRecord = { ...published };
  const firstEdit = {
    ...published,
    content: "내용이 실제로 수정됨",
    updated_at: "2026-09-25T01:01:00Z",
  };
  const secondEditSameTimestamp = {
    ...firstEdit,
    content: "같은 시각에 다시 수정됨",
  };

  const firstKey = await buildPrayerNotificationEventKey(
    "UPDATE",
    firstEdit,
    oldRecord,
  );
  const retryKey = await buildPrayerNotificationEventKey(
    "UPDATE",
    { ...firstEdit },
    oldRecord,
  );
  const secondKey = await buildPrayerNotificationEventKey(
    "UPDATE",
    secondEditSameTimestamp,
    firstEdit,
  );

  assert.equal(getPrayerNotificationEventType("UPDATE", oldRecord), "prayer_updated");
  assert.equal(firstKey, retryKey);
  assert.notEqual(firstKey, secondKey);
});

test("draft to published update remains a first publication event", async () => {
  const draft = { ...published, status: "draft", first_published_at: null };
  const publishedRecord = { ...published };

  assert.equal(
    getPrayerNotificationEventType("UPDATE", draft),
    "prayer_published",
  );
  const key = await buildPrayerNotificationEventKey(
    "UPDATE",
    publishedRecord,
    draft,
  );
  assert.match(key, /^prayer_published:/);
});
