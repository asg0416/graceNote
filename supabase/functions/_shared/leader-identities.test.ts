import { test } from 'node:test';
import assert from 'node:assert/strict';
import { getLeaderIdentitySetsByGroup } from './leader-identities.ts';

function fixture(data: any[], error: unknown = null) {
  const filters: Record<string,string> = {};
  const chain = {
    select() { return chain; },
    eq(k: string,v: string) { filters[k]=v; return chain; },
    then(resolve: (v: any)=>unknown) { return Promise.resolve(resolve({data,error})); },
  };
  return { filters, client: { from(table: string) {
    assert.equal(table,'memberships','예전 명부·조원 표를 조회하면 안 된다');return chain;
  } } };
}
test('현재 소속의 조장과 과거 출석 연결을 중복 없이 판별한다',async()=>{
  const f=fixture([{person_id:'p',legacy_member_directory_id:'d'},{person_id:'p',legacy_member_directory_id:null}]);
  const r=await getLeaderIdentitySetsByGroup(f.client,'g');
  assert.deepEqual([...r.personIds],['p']);assert.deepEqual([...r.legacyDirectoryIds],['d']);
  assert.deepEqual(f.filters,{group_id:'g',role:'leader',status:'active'});
});
test('조장이 없는 소속에서 예전 조장을 되살리지 않는다',async()=>{
  const f=fixture([]);const r=await getLeaderIdentitySetsByGroup(f.client,'g');
  assert.equal(r.personIds.size,0);assert.equal(r.legacyDirectoryIds.size,0);
});
test('조회 오류를 조장 없음으로 바꾸어 잘못된 후보를 만들지 않는다',async()=>{
  const f=fixture([],{message:'unavailable'});
  await assert.rejects(getLeaderIdentitySetsByGroup(f.client,'g'),/중단/);
});
