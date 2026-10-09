import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const source = readFileSync(new URL('../../web/firebase-messaging-sw.js', import.meta.url), 'utf8');

for (const mode of ['existing', 'missing', 'lookup-failed']) {
  test(`retired web push unregisters safely: ${mode}`, async () => {
    const handlers = new Map();
    const calls = [];
    const self = {
      addEventListener: (event, fn) => handlers.set(event, fn),
      skipWaiting: async () => calls.push('skipWaiting'),
      registration: {
        pushManager: { getSubscription: async () => {
          if (mode === 'lookup-failed') throw new Error('browser unavailable');
          return mode === 'missing' ? null : { unsubscribe: async () => calls.push('unsubscribe') };
        } },
        unregister: async () => calls.push('unregister'),
      },
    };
    vm.runInNewContext(source, { self });
    assert.deepEqual([...handlers.keys()], ['install', 'activate']);
    let completion;
    handlers.get('install')({ waitUntil: p => { completion = p; } });
    await completion;
    handlers.get('activate')({ waitUntil: p => { completion = p; } });
    if (mode === 'lookup-failed') await assert.rejects(completion);
    else await completion;
    assert.equal(calls.at(-1), 'unregister');
    assert.equal(calls.includes('unsubscribe'), mode === 'existing');
  });
}

test('web deployment does not regenerate native options or web push', () => {
  const workflow = readFileSync(new URL('../../.github/workflows/deploy-app.yml', import.meta.url), 'utf8');
  assert.doesNotMatch(workflow, /cat > (lib\/firebase_options\.dart|web\/firebase-messaging-sw\.js)/);
});
