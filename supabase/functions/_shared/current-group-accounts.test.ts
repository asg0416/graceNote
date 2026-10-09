import { test } from "node:test";
import assert from "node:assert/strict";
import { getCurrentGroupAccounts } from "./current-group-accounts.ts";

const now = new Date("2026-09-08T01:00:00Z");
function fixture() {
  return {
    groups: [{ id: "group-a", church_id: "church-a", department_id: "department-a", is_active: true, active_from: "2026-09-08", ended_at: null }],
    memberships: [{ person_id: "person-a", group_id: "group-a", church_id: "church-a", department_id: "department-a", role: "leader", status: "active", starts_at: "2026-09-01T00:00:00Z", ends_at: null }],
    profiles: [{ id: "account-a", person_id: "person-a", church_id: "church-a", push_reminder_enabled: false }],
  };
}
function client(rows: Record<string, any[]>, failure?: string) {
  const calls: string[] = [];
  return {
    calls,
    from(table: string) {
      assert.ok(["groups", "memberships", "profiles"].includes(table), `Unexpected legacy query: ${table}`);
      calls.push(table);
      return {
        select() { return this; }, in() { return this; }, eq() { return this; },
        then(resolve: (value: any) => unknown) { return Promise.resolve(resolve({ data: rows[table], error: failure === table ? { message: "test failure" } : null })); },
      };
    },
  };
}

test("current leader account and reminder preference remain intact", async () => {
  const rows = await getCurrentGroupAccounts(client(fixture()), ["group-a", "group-a"], { now, leadersOnly: true, includePushPreference: true });
  assert.equal(rows.length, 1);
  assert.equal(rows[0].profile_id, "account-a");
  assert.equal(rows[0].group_id, "group-a");
  assert.equal(rows[0].profiles.push_reminder_enabled, false);
  assert.equal(Array.isArray(rows[0].profiles), false);
});

test("date-only membership and group end dates include the complete KST end date", async () => {
  const data = fixture();
  data.memberships[0].ends_at = "2026-09-08";
  data.groups[0].ended_at = "2026-09-08";

  const throughEndOfDay = new Date("2026-09-08T14:59:59.999Z");
  const atNextKstMidnight = new Date("2026-09-08T15:00:00.000Z");

  assert.equal(
    (await getCurrentGroupAccounts(client(data), ["group-a"], { now: throughEndOfDay })).length,
    1,
  );
  assert.deepEqual(
    await getCurrentGroupAccounts(client(data), ["group-a"], { now: atNextKstMidnight }),
    [],
  );
});

for (const field of ["person_id", "church_id"]) {
  test(`account ${field} mismatch never falls back`, async () => {
    const data = fixture(); data.profiles[0][field as "person_id" | "church_id"] = "other";
    assert.deepEqual(await getCurrentGroupAccounts(client(data), ["group-a"], { now }), []);
  });
}
for (const field of ["church_id", "department_id", "person_id"]) {
  test(`membership invalid ${field} never reaches an account`, async () => {
    const data = fixture(); data.memberships[0][field as "church_id" | "department_id" | "person_id"] = "other";
    assert.deepEqual(await getCurrentGroupAccounts(client(data), ["group-a"], { now }), []);
  });
}
for (const change of [
  { status: "ended" }, { status: "inactive" },
  { starts_at: "2026-09-08T01:00:01Z" }, { ends_at: now.toISOString() },
]) {
  test(`inactive membership is excluded: ${JSON.stringify(change)}`, async () => {
    const data = fixture(); Object.assign(data.memberships[0], change);
    assert.deepEqual(await getCurrentGroupAccounts(client(data), ["group-a"], { now }), []);
  });
}
for (const change of [{ is_active: false }, { active_from: "2026-09-09" }, { ended_at: now.toISOString() }, { active_from: "invalid" }]) {
  test(`inactive group is excluded: ${JSON.stringify(change)}`, async () => {
    const data = fixture(); Object.assign(data.groups[0], change);
    assert.deepEqual(await getCurrentGroupAccounts(client(data), ["group-a"], { now }), []);
  });
}
for (const table of ["groups", "memberships", "profiles"]) {
  test(`${table} failure discards partial rows`, async () => {
    assert.deepEqual(await getCurrentGroupAccounts(client(fixture(), table), ["group-a"], { now }), []);
  });
}
test("member remains eligible for group news but not a leader reminder", async () => {
  const data = fixture(); data.memberships[0].role = "member";
  assert.equal((await getCurrentGroupAccounts(client(data), ["group-a"], { now })).length, 1);
  assert.deepEqual(await getCurrentGroupAccounts(client(data), ["group-a"], { now, leadersOnly: true }), []);
});
test("missing account and empty group list stay empty", async () => {
  const data = fixture(); data.profiles = [];
  assert.deepEqual(await getCurrentGroupAccounts(client(data), ["group-a"], { now }), []);
  const db = client(fixture());
  assert.deepEqual(await getCurrentGroupAccounts(db, [], { now }), []);
  assert.deepEqual(db.calls, []);
});
