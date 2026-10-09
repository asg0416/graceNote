#!/usr/bin/env python3
"""승인된 DEV 전용 합성 계정 탈퇴 API 검사. 재실행은 상태 확인 후 별도 처리한다."""
import base64
import json
import os
from pathlib import Path
import secrets
import sys
import urllib.request
import urllib.error
import uuid

ROOT = Path(__file__).resolve().parents[1]
URL = 'https://eftdfxmdiefdduksdpwg.supabase.co'
mode = sys.argv[1:]
no_cache = mode in [['--run-approved-no-cache-test'], ['--resume-no-cache-erasure']]
resume = mode in [['--resume-completed-erasure'], ['--resume-no-cache-erasure']]
if mode not in [['--run-approved-dev-test'], ['--resume-completed-erasure'], ['--run-approved-no-cache-test'], ['--resume-no-cache-erasure']]:
    raise SystemExit('개발 전용 승인 시험 인자가 필요합니다.')
suffix = '-no-cache' if no_cache else ''
STATE = ROOT / ('.local-backups/2026-09-07/erasure-api-smoke-state'+suffix+'.json')
EVIDENCE = ROOT / ('docs/release/evidence/erasure-dev-api-smoke-20260908'+suffix+'.json')
if STATE.exists() and not resume:
    raise SystemExit('기존 시험 상태가 있습니다. 중복 계정 생성 대신 기존 상태부터 확인하세요.')
keys = json.loads((ROOT / '.local-backups/2026-09-07/dev-api-keys.json').read_text())
admin = next(x['api_key'] for x in keys if x.get('name') == 'service_role')
anon = next(x['api_key'] for x in keys if x.get('name') == 'anon')
for key in [admin, anon]:
    payload = key.split('.')[1]
    assert json.loads(base64.urlsafe_b64decode(payload+'='*(-len(payload)%4)))['ref'] == 'eftdfxmdiefdduksdpwg'
if resume:
    state=json.loads(STATE.read_text())
    assert state.get('edge_result',{}).get('status')=='completed'
    assert state.get('edge_result',{}).get('request_id')==state.get('request_id')
    assert not state.get('rejoined_id'), '재가입 계정이 이미 있으면 개별 상태 확인이 필요합니다.'
    checks=json.loads(EVIDENCE.read_text())['checks']
else:
    state = {'email': f'groo-erasure-{uuid.uuid4().hex}@example.invalid', 'password': secrets.token_urlsafe(32)}
    fd = os.open(STATE, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(fd)
    checks = []
def save():
    STATE.write_text(json.dumps(state))
    EVIDENCE.write_text(json.dumps({'project':'GraceNote-dev','checks':checks,'complete':False}, ensure_ascii=False, indent=2)+'\n')
def check(name, ok):
    checks.append({'check':name,'passed':bool(ok)})
    save()
    print(name, 'PASS' if ok else 'FAIL', flush=True)
    if not ok: raise RuntimeError(name)
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl): return None
opener = urllib.request.build_opener(NoRedirect)
def api(method, path, body=None, token=None, service=False, raw=False):
    key=admin if service else anon
    headers={'apikey':key,'Authorization':'Bearer '+(token or key),'Content-Type':'image/png' if raw else 'application/json'}
    if raw and no_cache: headers['Cache-Control']='max-age=0'
    data=body if raw else (json.dumps(body).encode() if body is not None else None)
    req=urllib.request.Request(URL+path,data=data,headers=headers,method=method)
    try:
        with opener.open(req,timeout=45) as response: status, data=response.status,response.read()
    except urllib.error.HTTPError as error: status,data=error.code,error.read()
    try: result=json.loads(data)
    except (ValueError,UnicodeDecodeError): result=None
    return status,result,data
try:
    if not resume:
        save()
        status, user, _=api('POST','/auth/v1/admin/users',{'email':state['email'],'password':state['password'],'email_confirm':True,'app_metadata':{'groo_erasure_test':True},'user_metadata':{'full_name':'Synthetic erasure API test'}},service=True)
        check('synthetic_account_created_without_email',status in (200,201) and bool(user.get('id')))
        state['user_id']=user['id'];save()
        status, session, _=api('POST','/auth/v1/token?grant_type=password',{'email':state['email'],'password':state['password']})
        check('password_login',status==200 and bool(session.get('access_token')))
        state['access_token']=session['access_token'];state['refresh_token']=session['refresh_token'];save()
        token=state['access_token']; uid=state['user_id']
        name=uid+'_synthetic_erasure.png';state['object_name']=name;save()
        png=base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=')
        status, _, _=api('POST','/storage/v1/object/avatars/'+name,png,token=token,raw=True)
        check('synthetic_avatar_uploaded_as_user',status in (200,201))
        status, _, data=api('GET','/storage/v1/object/authenticated/avatars/'+name,service=True)
        check('avatar_bytes_read_before_delete',status==200 and data==png)
        if no_cache:
            status, _, data=api('GET','/storage/v1/object/public/avatars/'+name)
            check('public_avatar_bytes_read_before_delete',status==200 and data==png)
        status, request, _=api('POST','/rest/v1/rpc/request_account_deletion',{'p_confirm':True},token=token)
        if isinstance(request,list): request=request[0] if request else {}
        check('own_deletion_request',status==200 and bool(request.get('id')))
        state['request_id']=request['id'];save()
        status, result, _=api('POST','/functions/v1/delete-account',{'request_id':request['id'],'confirm':'DELETE'},token=token)
        state['edge_status']=status;state['edge_result']=result;save()
        check('edge_completed_matching_request',status==200 and result.get('status')=='completed' and result.get('request_id')==request['id'])
        status, _, _=api('GET','/auth/v1/admin/users/'+uid,service=True)
        check('auth_user_absent',status==404)
        status, profiles, _=api('GET','/rest/v1/profiles?id=eq.'+uid+'&select=id',service=True)
        check('profile_absent',status==200 and profiles==[])
        status, _, _=api('GET','/storage/v1/object/authenticated/avatars/'+name,service=True)
        check('avatar_not_downloadable',status in (400,404))
        if no_cache:
            status, _, _=api('GET','/storage/v1/object/public/avatars/'+name)
            check('previous_public_url_not_downloadable',status in (400,404))
    else:
        uid=state['user_id'];name=state['object_name'];request={'id':state['request_id']}
        status, _, _=api('GET','/auth/v1/admin/users/'+uid,service=True)
        check('resume_confirms_auth_user_absent',status==404)
        status, _, _=api('GET','/storage/v1/object/authenticated/avatars/'+name+'?cache-check=erasure-verification',service=True)
        check('uncached_avatar_origin_absent',status in (400,404))
    status, receipt, _=api('POST','/rest/v1/rpc/get_account_erasure_receipt',{'p_request_id':request['id']},service=True)
    check('receipt_completed',status==200 and receipt.get('phase')=='completed')
    status, _, _=api('POST','/auth/v1/token?grant_type=refresh_token',{'refresh_token':state['refresh_token']})
    check('old_refresh_token_rejected',status in (400,401,403))
    status, rejoined, _=api('POST','/auth/v1/admin/users',{'email':state['email'],'password':state['password'],'email_confirm':True,'app_metadata':{'groo_erasure_test':True},'user_metadata':{'full_name':'Synthetic erasure rejoin'}},service=True)
    check('same_email_new_account',status in (200,201) and bool(rejoined.get('id')) and rejoined['id']!=uid)
    state['rejoined_id']=rejoined['id'];save()
    status, session, _=api('POST','/auth/v1/token?grant_type=password',{'email':state['email'],'password':state['password']})
    check('rejoined_login',status==200 and session.get('user',{}).get('id')==rejoined['id'])
    # Only this script's second, empty synthetic account is removed directly.
    status, _, _=api('DELETE','/auth/v1/admin/users/'+rejoined['id'],service=True)
    check('empty_rejoined_account_cleaned',status==200)
    state['complete']=True;save()
    EVIDENCE.write_text(json.dumps({'project':'GraceNote-dev','checks':checks,'complete':all(x['passed'] for x in checks),'functional_flow_completed':True,'upload_cache_control':'max-age=0' if no_cache else 'default','remaining':[] if all(x['passed'] for x in checks) else ['기존 파일 URL의 CDN 캐시 무효화 검증'],'scope':'가입 전 합성 계정·실제 avatar 파일·Edge 탈퇴·Auth 삭제·refresh 거부·동일 이메일 관리자 재생성 및 로그인. 일반 가입 UI와 소속 인물 전체 통합은 별도.'},ensure_ascii=False,indent=2)+'\n')
except Exception as error:
    save()
    print('검사 중단:',type(error).__name__,'비공개 상태 파일에 진행 지점을 보존했습니다.',flush=True)
    raise SystemExit(1)
