import {test} from 'node:test';
import assert from 'node:assert/strict';
import {buildPushMessage} from './push-message.ts';
test('Android와 iOS에 OS 표시 메시지와 앱 이동 데이터를 제공한다',()=>{
 const m=buildPushMessage('token','제목','내용','/attendance','week-a');
 assert.equal('notification' in m,false);
 assert.equal(m.android.notification.title,'제목');
 assert.deepEqual(m.apns.payload.aps.alert,{title:'제목',body:'내용'});
 assert.equal(m.data.link,'/attendance');
 assert.equal(m.android.notification.tag,'week-a');
});
