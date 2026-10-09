import {
  isPrivateInquiryPathOwnedBy,
  privateInquiryPathFromReference,
  privateInquiryReference,
  removePlannedStorageObjects,
  removeErasureStorageObjects,
} from "./storage_cleanup.ts";

function assertEquals(actual: unknown, expected: unknown): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`Expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

function assertThrows(action: () => unknown): void {
  let threw = false;
  try {
    action();
  } catch {
    threw = true;
  }
  if (!threw) throw new Error("Expected action to throw.");
}

async function assertRejects(
  action: () => Promise<unknown>,
  errorType: new (...args: never[]) => Error,
  message: string,
): Promise<void> {
  try {
    await action();
  } catch (error) {
    if (!(error instanceof errorType) || !error.message.includes(message)) throw error;
    return;
  }
  throw new Error("Expected promise to reject.");
}

Deno.test("private inquiry references preserve object paths without persisting signed URLs", () => {
  const ref = privateInquiryReference("owner-a/1700000000000000_0.png");
  assertEquals(ref, "storage://inquiry-private-images/owner-a/1700000000000000_0.png");
  assertEquals(privateInquiryPathFromReference(ref), "owner-a/1700000000000000_0.png");
  assertEquals(privateInquiryPathFromReference("https://old.example/public.png"), null);
  assertEquals(isPrivateInquiryPathOwnedBy("owner-a/photo.png", "owner-a"), true);
  assertEquals(isPrivateInquiryPathOwnedBy("owner-b/photo.png", "owner-a"), false);
});

Deno.test("private inquiry references reject traversal and empty path segments", () => {
  assertThrows(() => privateInquiryPathFromReference("storage://inquiry-private-images/../secret.png"));
  assertThrows(() => privateInquiryPathFromReference("storage://inquiry-private-images/owner-a//secret.png"));
});

Deno.test("erasure removes files before best-effort cache purge and records public residue", async () => {
  const calls: string[] = [];
  const storage = {
    from(bucket: string) {
      return {
        async remove(paths: string[]) {
          calls.push(`remove:${bucket}:${paths.join(",")}`);
          return { error: null };
        },
      };
    },
  };
  const result = await removeErasureStorageObjects(
    storage,
    "https://dev.example",
    "service-secret",
    [
      { bucket_id: "avatars", name: "owner-a/avatar.png" },
      { bucket_id: "inquiry-private-images", name: "owner-a/inquiry.png" },
    ],
    async (input, init) => {
      calls.push(`purge:${String(input)}`);
      const requestInit = init as RequestInit | undefined;
      assertEquals(requestInit?.method, "DELETE");
      assertEquals(new Headers(requestInit?.headers).get("apikey"), "service-secret");
      return new Response("{\"message\":\"success\"}", { status: 200 });
    },
  );

  assertEquals(calls[0], "remove:avatars:owner-a/avatar.png");
  assertEquals(calls[1], "remove:inquiry-private-images:owner-a/inquiry.png");
  assertEquals(calls[2], "purge:https://dev.example/storage/v1/cdn/avatars/owner-a/avatar.png");
  assertEquals(result, {
    state: "public_cache_purge_requested",
    publicObjectCount: 1,
    purgeRequestedCount: 2,
    purgeFailedCount: 0,
  });
});

Deno.test("CDN purge failure never blocks deletion but is not reported as purged", async () => {
  const storage = {
    from(_bucket: string) {
      return {
        async remove(_paths: string[]) {
          return { error: null };
        },
      };
    },
  };
  const result = await removeErasureStorageObjects(
    storage,
    "https://dev.example",
    "service-secret",
    [{ bucket_id: "avatars", name: "owner-a/avatar.png" }],
    async () => new Response("feature unavailable on this plan", { status: 403 }),
  );
  assertEquals(result.state, "public_cache_expiry_unconfirmed");
  assertEquals(result.publicObjectCount, 1);
  assertEquals(result.purgeFailedCount, 1);
});

Deno.test("private cache cleanup failure does not mislabel a successful public purge request", async () => {
  const storage = {
    from(_bucket: string) {
      return {
        async remove(_paths: string[]) {
          return { error: null };
        },
      };
    },
  };
  const result = await removeErasureStorageObjects(
    storage,
    "https://dev.example",
    "service-secret",
    [
      { bucket_id: "avatars", name: "owner-a/avatar.png" },
      { bucket_id: "inquiry-private-images", name: "owner-a/inquiry.png" },
    ],
    async (input) => String(input).includes("/cdn/avatars/")
      ? new Response("requested", { status: 200 })
      : new Response("manual purge unavailable", { status: 403 }),
  );
  assertEquals(result.state, "public_cache_purge_requested");
  assertEquals(result.publicObjectCount, 1);
  assertEquals(result.purgeRequestedCount, 1);
  assertEquals(result.purgeFailedCount, 1);
});

Deno.test("Storage source deletion errors stop before CDN cleanup", async () => {
  let purges = 0;
  const storage = {
    from(_bucket: string) {
      return {
        async remove(_paths: string[]) {
          return { error: new Error("remove failed") };
        },
      };
    },
  };
  await assertRejects(
    () => removeErasureStorageObjects(
      storage,
      "https://dev.example",
      "service-secret",
      [{ bucket_id: "avatars", name: "owner-a/avatar.png" }],
      async () => {
        purges++;
        return new Response("ok", { status: 200 });
      },
    ),
    Error,
    "remove failed",
  );
  assertEquals(purges, 0);
});

Deno.test("recorded cache receipts still retry source deletion in 100-object batches", async () => {
  const calls: string[][] = [];
  const storage = {
    from(_bucket: string) {
      return {
        async remove(paths: string[]) {
          calls.push(paths);
          return { error: null };
        },
      };
    },
  };
  await removePlannedStorageObjects(
    storage,
    Array.from({ length: 101 }, (_, index) => ({
      bucket_id: "avatars",
      name: `owner-a/${index}.png`,
    })),
  );
  assertEquals(calls.map((paths) => paths.length), [100, 1]);
  assertEquals(calls[0][0], "owner-a/0.png");
  assertEquals(calls[1][0], "owner-a/100.png");
});

Deno.test("source deletion rejects malformed planned objects before calling Storage", async () => {
  let removeCalls = 0;
  const storage = {
    from(_bucket: string) {
      return {
        async remove(_paths: string[]) {
          removeCalls++;
          return { error: null };
        },
      };
    },
  };
  await assertRejects(
    () => removePlannedStorageObjects(storage, [{ bucket_id: "avatars", name: "owner-a/../secret.png" }]),
    Error,
    "Invalid planned Storage object.",
  );
  assertEquals(removeCalls, 0);
});
