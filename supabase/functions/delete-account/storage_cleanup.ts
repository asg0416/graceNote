export type PlannedStorageObject = {
  bucket_id: string;
  name: string;
};

export const privateInquiryBucket = "inquiry-private-images";
export const privateInquiryReferencePrefix = `storage://${privateInquiryBucket}/`;
export const privateInquirySignedUrlTtlSeconds = 120;

const publicAccountMediaBuckets = new Set(["avatars", "inquiry_images"]);

type StorageApi = {
  from(bucket: string): {
    remove(paths: string[]): Promise<{ error: unknown | null }>;
  };
};

export type CacheCleanupState =
  | "no_owned_media"
  | "private_media_removed"
  | "private_cache_expiry_unconfirmed"
  | "public_cache_purge_requested"
  | "public_cache_expiry_unconfirmed";

const cacheCleanupStates = new Set<CacheCleanupState>([
  "no_owned_media",
  "private_media_removed",
  "private_cache_expiry_unconfirmed",
  "public_cache_purge_requested",
  "public_cache_expiry_unconfirmed",
]);

export function isCacheCleanupState(value: unknown): value is CacheCleanupState {
  return typeof value === "string" && cacheCleanupStates.has(value as CacheCleanupState);
}

export type StorageCleanupResult = {
  state: CacheCleanupState;
  publicObjectCount: number;
  purgeRequestedCount: number;
  purgeFailedCount: number;
};

export function privateInquiryReference(path: string): string {
  return `${privateInquiryReferencePrefix}${path}`;
}

export function privateInquiryPathFromReference(reference: string): string | null {
  if (!reference.startsWith(privateInquiryReferencePrefix)) return null;
  const path = reference.slice(privateInquiryReferencePrefix.length);
  if (!path || path.startsWith("/") || path.split("/").some((part) => !part || part === "." || part === "..")) {
    throw new Error("Invalid private inquiry image path.");
  }
  return path;
}

export function isPrivateInquiryPathOwnedBy(path: string, userId: string): boolean {
  return path.split("/", 1)[0] === userId;
}

function validatePlannedStorageObject(object: PlannedStorageObject): void {
  if (
    !object ||
    typeof object.bucket_id !== "string" ||
    typeof object.name !== "string" ||
    !object.bucket_id ||
    !object.name ||
    object.name.split("/").some((part) => !part || part === "." || part === "..")
  ) {
    throw new Error("Invalid planned Storage object.");
  }
}

/**
 * Remove the source objects for an erasure job without touching its cache
 * receipt. This is needed when a previous attempt recorded its receipt but
 * failed before database erasure; the next attempt must still remove any
 * objects discovered in the meantime.
 */
export async function removePlannedStorageObjects(
  storage: StorageApi,
  objects: PlannedStorageObject[],
): Promise<void> {
  if (!Array.isArray(objects)) throw new Error("Invalid planned Storage objects.");

  const byBucket = new Map<string, string[]>();
  for (const object of objects) {
    validatePlannedStorageObject(object);
    byBucket.set(object.bucket_id, [...(byBucket.get(object.bucket_id) ?? []), object.name]);
  }

  for (const [bucket, names] of byBucket) {
    for (let start = 0; start < names.length; start += 100) {
      const { error } = await storage.from(bucket).remove(names.slice(start, start + 100));
      if (error) throw error;
    }
  }
}

async function requestCachePurge(
  projectUrl: string,
  serviceRoleKey: string,
  object: PlannedStorageObject,
  fetcher: typeof fetch,
): Promise<boolean> {
  const encodedBucket = encodeURIComponent(object.bucket_id);
  const encodedPath = object.name.split("/").map(encodeURIComponent).join("/");
  const url = `${projectUrl.replace(/\/$/, "")}/storage/v1/cdn/${encodedBucket}/${encodedPath}`;
  try {
    const response = await fetcher(url, {
      method: "DELETE",
      headers: {
        apikey: serviceRoleKey,
        Authorization: `Bearer ${serviceRoleKey}`,
      },
      signal: AbortSignal.timeout(5000),
    });
    return response.ok;
  } catch {
    return false;
  }
}

export async function removeErasureStorageObjects(
  storage: StorageApi,
  projectUrl: string,
  serviceRoleKey: string,
  objects: PlannedStorageObject[],
  fetcher: typeof fetch = fetch,
): Promise<StorageCleanupResult> {
  if (!Array.isArray(objects)) throw new Error("Invalid planned Storage objects.");
  if (objects.length === 0) {
    return {
      state: "no_owned_media",
      publicObjectCount: 0,
      purgeRequestedCount: 0,
      purgeFailedCount: 0,
    };
  }

  await removePlannedStorageObjects(storage, objects);

  const publicObjectCount = objects.filter((object) => publicAccountMediaBuckets.has(object.bucket_id)).length;
  let purgeRequestedCount = 0;
  let purgeFailedCount = 0;
  let publicPurgeFailedCount = 0;
  // Avoid serial waits when an account has many historical inquiry attachments.
  for (let start = 0; start < objects.length; start += 20) {
    const batch = objects.slice(start, start + 20);
    const results = await Promise.all(batch.map(async (object) => ({
      isPublic: publicAccountMediaBuckets.has(object.bucket_id),
      succeeded: await requestCachePurge(projectUrl, serviceRoleKey, object, fetcher),
    })));
    for (const result of results) {
      if (result.succeeded) {
        purgeRequestedCount++;
      } else {
        // Free projects do not offer manual CDN purging. Keep deletion moving,
        // but return a receipt that does not claim the cached response is gone.
        purgeFailedCount++;
        if (result.isPublic) publicPurgeFailedCount++;
      }
    }
  }

  let state: CacheCleanupState;
  if (publicObjectCount > 0) {
    state = publicPurgeFailedCount > 0 ? "public_cache_expiry_unconfirmed" : "public_cache_purge_requested";
  } else if (purgeFailedCount > 0) {
    state = "private_cache_expiry_unconfirmed";
  } else {
    state = "private_media_removed";
  }

  return { state, publicObjectCount, purgeRequestedCount, purgeFailedCount };
}
