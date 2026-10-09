import assert from 'node:assert/strict';
import test from 'node:test';
import { iamMediaObjectPath } from './iamMedia.ts';

const project = 'https://eftdfxmdiefdduksdpwg.supabase.co';
test('IAM cleanup uses exact decoded object path without query or fragment', () => {
    assert.equal(iamMediaObjectPath(`${project}/storage/v1/object/public/iam-images/a%20b.png?width=10#preview`, project), 'a b.png');
    assert.equal(iamMediaObjectPath(`${project}/storage/v1/object/sign/iam-images/folder%2Fa.png?token=example`, project), 'folder/a.png');
});
test('foreign projects and buckets cannot become local deletion targets', () => {
    assert.equal(iamMediaObjectPath('https://other.invalid/storage/v1/object/public/iam-images/a.png', project), null);
    assert.equal(iamMediaObjectPath(`${project}/storage/v1/object/public/avatars/a.png`, project), null);
});
test('malformed encodings and traversal are not deletion targets', () => {
    for (const path of ['%zz.png', '%00.png', 'folder%2F..%2Fa.png']) {
        assert.equal(iamMediaObjectPath(`${project}/storage/v1/object/public/iam-images/${path}`, project), null);
    }
    assert.equal(iamMediaObjectPath(undefined, project), null);
});
