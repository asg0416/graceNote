import assert from 'node:assert/strict';
import test from 'node:test';
import {
    PRIVATE_INQUIRY_BUCKET,
    PRIVATE_INQUIRY_REFERENCE_PREFIX,
    PRIVATE_INQUIRY_SIGNED_URL_TTL_SECONDS,
    resolveInquiryImageUrls,
} from './inquiryMedia.ts';

test('fresh private inquiry URLs are signed briefly for the matching owner folder', async () => {
    const calls: Array<{ bucket: string; path: string; ttl: number }> = [];
    const client = {
        storage: {
            from(bucket: string) {
                return {
                    async createSignedUrl(path: string, ttl: number) {
                        calls.push({ bucket, path, ttl });
                        return { data: { signedUrl: `https://signed.test/${path}?token=fresh` }, error: null };
                    },
                };
            },
        },
    };
    const urls = await resolveInquiryImageUrls(client, 'owner-a', [
        `${PRIVATE_INQUIRY_REFERENCE_PREFIX}owner-a/image.png`,
        'https://old.example/storage/v1/object/public/inquiry_images/old.png',
    ]);
    assert.deepEqual(urls, [
        'https://signed.test/owner-a/image.png?token=fresh',
        'https://old.example/storage/v1/object/public/inquiry_images/old.png',
    ]);
    assert.deepEqual(calls, [{
        bucket: PRIVATE_INQUIRY_BUCKET,
        path: 'owner-a/image.png',
        ttl: PRIVATE_INQUIRY_SIGNED_URL_TTL_SECONDS,
    }]);
});

test('wrong-owner and malformed private references never fall back to public access', async () => {
    let calls = 0;
    const client = {
        storage: {
            from() {
                return {
                    async createSignedUrl() {
                        calls++;
                        return { data: { signedUrl: 'https://should-not-sign.test' }, error: null };
                    },
                };
            },
        },
    };
    const urls = await resolveInquiryImageUrls(client, 'owner-a', [
        `${PRIVATE_INQUIRY_REFERENCE_PREFIX}owner-b/image.png`,
        `${PRIVATE_INQUIRY_REFERENCE_PREFIX}owner-a/../secret.png`,
    ]);
    assert.deepEqual(urls, [null, null]);
    assert.equal(calls, 0);
});

test('signing failures stay inaccessible and do not leak the stored private reference', async () => {
    const client = {
        storage: {
            from() {
                return {
                    async createSignedUrl() {
                        return { data: null, error: new Error('not authorized') };
                    },
                };
            },
        },
    };
    const ref = `${PRIVATE_INQUIRY_REFERENCE_PREFIX}owner-a/private.png`;
    assert.deepEqual(await resolveInquiryImageUrls(client, 'owner-a', [ref]), [null]);
});
