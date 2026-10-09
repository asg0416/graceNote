import assert from "node:assert/strict";
import test from "node:test";
import { notificationRecordMatchesCurrent } from "./notification-payload.ts";

test("notification payload validation compares supplied fields only", () => {
  const current = { id: "prayer-1", status: "published", group_id: "group-1" };
  assert.equal(
    notificationRecordMatchesCurrent(
      { id: "prayer-1", status: "published" },
      current,
      ["id", "status", "group_id"],
    ),
    true,
  );
  assert.equal(
    notificationRecordMatchesCurrent(
      { id: "prayer-1", status: "draft", group_id: "group-1" },
      current,
      ["id", "status", "group_id"],
    ),
    false,
  );
});
