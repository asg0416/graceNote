#!/usr/bin/env python3
"""Exercise joint recording as two ordinary DEV leaders, using synthetic data only."""
import datetime
import json
from pathlib import Path
import runpy

ROOT = Path(__file__).resolve().parents[1]
fixture = runpy.run_path(str(ROOT / 'scripts/dev-joint-group-fixture.py'))
api, state, acting = fixture['api'], fixture['state'], fixture['acting']
checks = []
def check(name, result):
    checks.append({'check': name, 'passed': bool(result)})
    (ROOT / 'docs/release/evidence/dev-joint-groups-20260914.json').write_text(
        json.dumps({'project': 'GraceNote-dev', 'synthetic_only': True, 'checks': checks}, ensure_ascii=False, indent=2) + '\n')
    print(name, 'PASS' if result else 'FAIL', flush=True)
    assert result, name
def login(account):
    return api('POST','/auth/v1/token?grant_type=password', {
        'email': account['email'], 'password': account['password']})['access_token']
actor_token, source_token = login(acting), login(state)
for token in [actor_token, source_token]:
    uid = api('GET', '/auth/v1/user', token=token)['id']
    profile = api('GET', '/rest/v1/profiles?select=is_master&id=eq.' + uid, token=token)[0]
    check('ordinary_leader_' + ('acting' if token == actor_token else 'source'), not profile['is_master'])
    version = api('GET','/rest/v1/service_policy_versions?select=version&is_current=eq.true',service=True)[0]['version']
    api('POST','/rest/v1/rpc/record_policy_consents',{
        'p_version': version, 'p_age_confirmed': True, 'p_terms_accepted': True,
        'p_privacy_accepted': True, 'p_sensitive_accepted': True, 'p_ai_accepted': False}, token=token)
options = api('GET','/rest/v1/groups?select=id&church_id=eq.' + state['church_id'] +
    '&department_id=eq.' + state['department_id'] + '&is_active=eq.true', token=actor_token)
check('source_groups_visible_to_acting_leader', all(g in [r['id'] for r in options] for g in state['group_ids']))
today = datetime.datetime.now(datetime.timezone(datetime.timedelta(hours=9))).date()
week_date = (today - datetime.timedelta(days=(today.weekday()+1)%7)).isoformat()
weeks = api('GET','/rest/v1/weeks?select=id&church_id=eq.' + state['church_id'] + '&week_date=eq.' + week_date,service=True)
if not weeks:
    weeks = api('POST','/rest/v1/weeks',{'church_id':state['church_id'],'week_date':week_date,'is_active':True},service=True,prefer='return=representation')
week_id = weeks[0]['id']
joint = api('POST','/rest/v1/rpc/create_weekly_joint_group',{
    'p_church_id':state['church_id'],'p_department_id':state['department_id'],
    'p_week_id':week_id,'p_acting_group_id':state['acting_group_id'],
    'p_source_group_id':state['group_ids'][0]},token=actor_token)[0]
roster = api('POST','/rest/v1/rpc/get_weekly_joint_group_roster',{'p_joint_group_id':joint['id']},token=actor_token)
check('canonical_roster_three_without_legacy_ids',len(roster)==3 and all(r['directory_member_id'] is None for r in roster))
member = next(r for r in roster if r['person_id']==state['person_ids'][1])
pointer = {k:member[k] for k in ['person_id','membership_id','directory_member_id']}
saved = api('POST','/rest/v1/rpc/save_weekly_joint_group_records',{
    'p_joint_group_id':joint['id'], 'p_attendance':[{**pointer,'status':'present'}],
    'p_prayers':[{**pointer,'content':'[합조 기능 검증용 가상 기도] 한 주의 평안','status':'published'}]},token=actor_token)
check('acting_leader_saved', bool(saved))
path = '/rest/v1/prayer_entries?select=id,content,person_id,recorded_group_id,weekly_joint_group_id&weekly_joint_group_id=eq.' + joint['id'] + '&person_id=eq.' + member['person_id']
source_records = api('GET', path, token=source_token)
check('source_leader_reads_same_record', len(source_records)==1 and source_records[0]['recorded_group_id']==state['group_ids'][0])
rid = source_records[0]['id']
changed = api('PATCH','/rest/v1/prayer_entries?select=id,content&id=eq.' + rid, {
    'content':'[합조 기능 검증용 가상 기도] 원래 조장이 수정했습니다.'},token=source_token,prefer='return=representation')
check('source_leader_can_edit', len(changed)==1)
actor_records = api('GET',path,token=actor_token)
check('acting_leader_sees_source_edit', len(actor_records)==1 and actor_records[0]['content']==changed[0]['content'])
check('one_record_not_copied',actor_records[0]['id']==rid and actor_records[0]['weekly_joint_group_id']==joint['id'])
state.update(verified_week=week_date,verified_joint_id=joint['id'])
fixture['save']()
