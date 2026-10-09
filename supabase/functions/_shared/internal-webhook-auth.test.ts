import assert from "node:assert/strict";
import test from "node:test";
import {
  isInternalWebhookRequest,
  isInternalWebhookSecretValid,
} from "./internal-webhook-auth.ts";

test("internal webhook secret comparison fails closed", () => {
  assert.equal(isInternalWebhookSecretValid(null, "secret"), false);
  assert.equal(isInternalWebhookSecretValid("secret", undefined), false);
  assert.equal(isInternalWebhookSecretValid("secret", "secret"), true);
  assert.equal(isInternalWebhookSecretValid("SECRET", "secret"), false);
  assert.equal(isInternalWebhookSecretValid("secret-x", "secret"), false);
});

test("Vault-backed RPC validation stays fail-closed", async () => {
  const calls: { name: string; args: Record<string, unknown> }[] = [];
  const client = {
    async rpc(name: string, args: Record<string, unknown>) {
      calls.push({ name, args });
      return { data: args.p_token === "vault-token", error: null };
    },
  };

  assert.equal(await isInternalWebhookRequest(client, "vault-token"), true);
  assert.equal(await isInternalWebhookRequest(client, "wrong-token"), false);
  assert.equal(calls[0].name, "verify_notification_webhook_secret");
  assert.equal(calls[0].args.p_token, "vault-token");
});
