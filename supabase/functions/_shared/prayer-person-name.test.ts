import { test } from 'node:test';
import assert from 'node:assert/strict';
import { getPrayerPersonName } from './prayer-person-name.ts';

test('기도의 person ID로 사람 이름을 조회한다', async () => {
  const chain = {select(column:string){assert.equal(column,'display_name');return chain;},
    eq(column:string,id:string){assert.equal(column,'id');assert.equal(id,'person-a');return chain;},
    async maybeSingle(){return {data:{display_name:'홍길동'},error:null};}};
  const client={from(table:string){assert.equal(table,'people');return chain;}};
  assert.equal(await getPrayerPersonName(client,'person-a'),'홍길동');
});
test('person 연결이 없으면 예전 ID를 추측 조회하지 않는다',async()=>{
  const client={from(){throw Error('조회 금지');}};
  for(const id of [null,undefined,'',123]) assert.equal(await getPrayerPersonName(client,id),'성도');
});
test('이름 조회 실패는 다른 사람 조회로 대체하지 않는다',async()=>{
  const chain={select(){return chain;},eq(){return chain;},async maybeSingle(){return {data:null,error:{message:'unavailable'}};}};
  assert.equal(await getPrayerPersonName({from(){return chain;}},'person-a'),'성도');
});
