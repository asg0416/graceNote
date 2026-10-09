/**
 * Constant-time comparison for the short internal webhook secret. The Edge
 * gateway may be configured with verify_jwt=false for DB/cron callbacks; in
 * that mode this header is the second authentication boundary.
 */
export function isInternalWebhookSecretValid(
  provided: string | null,
  expected: string | null | undefined,
): boolean {
  if (!provided || !expected) return false;
  const providedBytes = new TextEncoder().encode(provided);
  const expectedBytes = new TextEncoder().encode(expected);
  if (providedBytes.length !== expectedBytes.length) return false;
  let difference = 0;
  for (let index = 0; index < providedBytes.length; index += 1) {
    difference |= providedBytes[index] ^ expectedBytes[index];
  }
  return difference === 0;
}

type RpcClient = {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<{
    data: unknown;
    error: unknown;
  }>;
};

/**
 * Accept an explicitly provisioned Edge secret or the DEV Vault-backed RPC.
 * The RPC compares inside Postgres, so the Vault plaintext never leaves the
 * database and is never placed in an Edge response or log.
 */
export async function isInternalWebhookRequest(
  client: RpcClient,
  provided: string | null,
  expectedFromEnvironment?: string | null,
): Promise<boolean> {
  if (!provided) return false;
  if (isInternalWebhookSecretValid(provided, expectedFromEnvironment)) {
    return true;
  }
  try {
    const { data, error } = await client.rpc(
      "verify_notification_webhook_secret",
      { p_token: provided },
    );
    return !error && data === true;
  } catch (_) {
    return false;
  }
}
