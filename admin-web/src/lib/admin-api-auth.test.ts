import assert from 'node:assert/strict';
import test from 'node:test';
import { ApiRequestError, readBoundedJson, requireAdminAiUser } from './admin-api-auth.ts';

const request = (body: string) => new Request('https://test.invalid/api', { method: 'POST', body });

test('unauthenticated AI requests fail before provider or database access', async () => {
    await assert.rejects(requireAdminAiUser(request('{}')), (error: unknown) =>
        error instanceof ApiRequestError && error.status === 401);
});

test('body limit counts actual UTF-8 bytes even without Content-Length', async () => {
    await assert.rejects(readBoundedJson(request('{"text":"기도"}'), 12), (error: unknown) =>
        error instanceof ApiRequestError && error.status === 413);
});

test('body limit accepts the exact byte boundary', async () => {
    const body = '{"text":"기도"}';
    assert.deepEqual(await readBoundedJson(request(body), Buffer.byteLength(body)), { text: '기도' });
});

test('invalid JSON and non-object payloads are rejected', async () => {
    for (const body of ['{', 'null', '[]', '"text"']) {
        await assert.rejects(readBoundedJson(request(body), 100), (error: unknown) =>
            error instanceof ApiRequestError && error.status === 400);
    }
});
