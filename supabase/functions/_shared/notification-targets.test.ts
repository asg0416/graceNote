import { test } from "node:test";
import assert from "node:assert/strict";
import {
  calculateIncompleteWeeklyGroups,
  getNotificationAdminProfiles,
  notificationScopeCoversDepartment,
  selectNotificationAdminProfiles,
} from "./notification-targets.ts";

const now = new Date("2026-09-09T00:00:00Z");
const churchA = "church-a";
const churchB = "church-b";
const departmentA = "department-a";
const departmentB = "department-b";

test("administrator scope is exact, time-bounded, and church isolated", () => {
  const churchScope = {
    account_id: "account-church",
    church_id: churchA,
    department_id: null,
    scope_role: "church_admin",
    status: "active",
    starts_at: "2026-01-01T00:00:00Z",
    ends_at: null,
  };
  const departmentScope = {
    account_id: "account-department-a",
    church_id: churchA,
    department_id: departmentA,
    scope_role: "department_pastor",
    status: "active",
    starts_at: "2026-09-01T00:00:00Z",
    ends_at: "2026-10-01T00:00:00Z",
  };

  assert.equal(
    notificationScopeCoversDepartment(churchScope, churchA, departmentB, now),
    true,
  );
  assert.equal(
    notificationScopeCoversDepartment(
      departmentScope,
      churchA,
      departmentA,
      now,
    ),
    true,
  );
  assert.equal(
    notificationScopeCoversDepartment(
      departmentScope,
      churchA,
      departmentB,
      now,
    ),
    false,
  );
  assert.equal(
    notificationScopeCoversDepartment(
      departmentScope,
      churchB,
      departmentA,
      now,
    ),
    false,
  );
  assert.equal(
    notificationScopeCoversDepartment(
      { ...departmentScope, status: "revoked" },
      churchA,
      departmentA,
      now,
    ),
    false,
  );
  assert.equal(
    notificationScopeCoversDepartment(
      { ...departmentScope, starts_at: "2026-09-10T00:00:00Z" },
      churchA,
      departmentA,
      now,
    ),
    false,
  );
  assert.equal(
    notificationScopeCoversDepartment(
      { ...departmentScope, ends_at: now.toISOString() },
      churchA,
      departmentA,
      now,
    ),
    false,
  );
});

test("legacy admin role without an explicit scope is never a department target", () => {
  const scopes = [
    {
      account_id: "account-a",
      church_id: churchA,
      department_id: departmentA,
      scope_role: "department_officer",
      status: "active",
      starts_at: "2026-01-01T00:00:00Z",
    },
  ];
  const profiles = [
    {
      id: "account-a",
      church_id: churchA,
      role: "admin",
      admin_status: "approved",
    },
    {
      id: "legacy-admin",
      church_id: churchA,
      role: "admin",
      admin_status: "approved",
    },
    {
      id: "pending",
      church_id: churchA,
      role: "admin",
      admin_status: "pending",
    },
    {
      id: "other-church",
      church_id: churchB,
      role: "admin",
      admin_status: "approved",
    },
  ];

  assert.deepEqual(
    selectNotificationAdminProfiles(scopes, profiles, churchA, departmentA, now)
      .map((profile) => profile.id),
    ["account-a"],
  );
});

test("an explicit master remains church-scoped without a synthetic department row", () => {
  const profiles = [
    { id: "master-a", church_id: churchA, is_master: true },
    { id: "master-b", church_id: churchB, is_master: true },
  ];
  assert.deepEqual(
    selectNotificationAdminProfiles([], profiles, churchA, departmentA, now)
      .map((profile) => profile.id),
    ["master-a"],
  );
});

test("service-role admin lookup reads scopes and a church slice, never legacy role expansion", async () => {
  const calls: {
    table: string;
    selects: string[];
    filters: Record<string, string>;
  }[] = [];
  const rows = {
    account_admin_scopes: [{
      account_id: "account-a",
      church_id: churchA,
      department_id: departmentA,
      scope_role: "department_pastor",
      status: "active",
      starts_at: "2026-01-01T00:00:00Z",
      ends_at: null,
    }],
    profiles: [
      {
        id: "account-a",
        church_id: churchA,
        role: "admin",
        admin_status: "approved",
        push_reminder_enabled: true,
      },
      {
        id: "legacy-admin",
        church_id: churchA,
        role: "admin",
        admin_status: "approved",
        push_reminder_enabled: true,
      },
    ],
  };
  const client = {
    from(table: string) {
      const call: {
        table: string;
        selects: string[];
        filters: Record<string, string>;
      } = {
        table,
        selects: [],
        filters: {},
      };
      calls.push(call);
      const chain = {
        select(fields: string) {
          call.selects.push(fields);
          return chain;
        },
        eq(field: string, value: string) {
          call.filters[field] = value;
          return chain;
        },
        then(resolve: (value: unknown) => unknown) {
          return Promise.resolve(
            resolve({ data: rows[table as keyof typeof rows], error: null }),
          );
        },
      };
      return chain;
    },
  };

  const result = await getNotificationAdminProfiles(
    client,
    churchA,
    departmentA,
    {
      now,
      includePushPreference: true,
    },
  );
  assert.deepEqual(result.map((profile) => profile.id), ["account-a"]);
  assert.deepEqual(calls.map((call) => call.table), [
    "account_admin_scopes",
    "profiles",
  ]);
  assert.equal(calls[0].filters.status, "active");
  assert.equal(calls[1].filters.church_id, churchA);
  assert.match(calls[1].selects[0], /push_reminder_enabled/);
});

test("recorded_group_id owns weekly completion for a joint submission", () => {
  const result = calculateIncompleteWeeklyGroups(
    [
      {
        id: "group-a",
        name: "A조",
        church_id: churchA,
        department_id: departmentA,
      },
      {
        id: "group-b",
        name: "B조",
        church_id: churchA,
        department_id: departmentA,
      },
      {
        id: "group-c",
        name: "C조",
        church_id: churchA,
        department_id: departmentA,
      },
    ],
    [{ id: "week-1", church_id: churchA }],
    [{
      group_id: "group-a",
      recorded_group_id: "group-b",
      week_id: "week-1",
      attendance_submitted_at: "2026-09-09T01:00:00Z",
      prayer_submitted_at: "2026-09-09T01:01:00Z",
    }],
    [
      {
        group_id: "group-a",
        recorded_group_id: "group-b",
        week_id: "week-1",
        status: "published",
      },
      { group_id: "group-c", week_id: "week-1", status: "draft" },
    ],
  );

  assert.equal(
    result.incompleteGroups.some((group) => group.id === "group-b"),
    false,
  );
  assert.deepEqual(
    result.incompleteGroups.map((
      group,
    ) => [group.id, group.noAttendance, group.noPrayer, group.hasDraftOnly]),
    [
      ["group-a", true, true, false],
      ["group-c", true, true, true],
    ],
  );
});

test("raw attendance or prayer rows without submission markers do not complete a week", () => {
  const result = calculateIncompleteWeeklyGroups(
    [{
      id: "group-a",
      name: "A조",
      church_id: churchA,
      department_id: departmentA,
    }],
    [{ id: "week-1", church_id: churchA }],
    [{ group_id: "group-a", week_id: "week-1" }],
    [{ group_id: "group-a", week_id: "week-1", status: "published" }],
  );

  assert.deepEqual(
    result.incompleteGroups.map((group) => [group.noAttendance, group.noPrayer]),
    [[true, true]],
  );
});
