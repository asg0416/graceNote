import { test } from "node:test";
import assert from "node:assert/strict";
import {
  DEVELOPMENT_PROJECT_REF,
  isDevelopmentDeliveryDisabled,
} from "./delivery-guard.ts";

test("development delivery is blocked while dry-run inspection remains available", () => {
  const devUrl = `https://${DEVELOPMENT_PROJECT_REF}.supabase.co`;
  assert.equal(isDevelopmentDeliveryDisabled(devUrl), true);
  assert.equal(isDevelopmentDeliveryDisabled(devUrl, true), false);
});

test("non-development delivery is not blocked by the development guard", () => {
  assert.equal(
    isDevelopmentDeliveryDisabled("https://production-project.supabase.co"),
    false,
  );
});
