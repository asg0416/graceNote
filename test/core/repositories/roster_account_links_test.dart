import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/repositories/roster_account_links.dart';

void main() {
  final member = <String, dynamic>{
    'id': 'directory-a',
    'person_id': 'person-a',
    'full_name': '동명이인',
    'membership_id': 'old-membership',
    'is_active': false
  };
  final ownAccount = <String, dynamic>{
    'id': 'account-a',
    'person_id': 'person-a',
    'full_name': '변경된 이름',
    'church_id': 'new-church'
  };
  final otherAccount = <String, dynamic>{
    'id': 'account-b',
    'person_id': 'person-b',
    'full_name': '동명이인'
  };

  test('동명이인은 계정과 연결하지 않고 미가입 명단을 보존한다', () {
    final result =
        attachVerifiedRosterAccounts([member], [otherAccount]).single;
    expect(result['profiles'], isNull);
    expect(result['profile_id'], isNull);
    expect(result['person_id'], 'person-a');
    expect(result['id'], 'directory-a');
  });
  test('명시 계정이 다른 사람을 가리키면 이름이나 다른 계정으로 대체하지 않는다', () {
    final result = attachVerifiedRosterAccounts([
      {...member, 'profile_id': 'account-b'}
    ], [
      ownAccount,
      otherAccount
    ]).single;
    expect(result['profiles'], isNull);
    expect(result['profile_id'], isNull);
    expect(result['person_id'], 'person-a');
  });
  test('이름·현재 교회가 달라도 확인된 같은 person은 과거 명단에 연결된다', () {
    final result = attachVerifiedRosterAccounts([member], [ownAccount]).single;
    expect(result['profile_id'], 'account-a');
    expect(result['full_name'], '동명이인');
    expect(result['membership_id'], 'old-membership');
    expect(result.containsKey('group_member_id'), isFalse);
    expect(result['is_active'], false);
  });
  test('동일 person 계정이 여러 개면 명시 연결 없이 하나를 추측하지 않는다', () {
    final accounts = [
      ownAccount,
      {...ownAccount, 'id': 'account-c'}
    ];
    expect(
        attachVerifiedRosterAccounts([member], accounts).single['profile_id'],
        isNull);
    expect(
        attachVerifiedRosterAccounts([
          {...member, 'profile_id': 'account-a'}
        ], accounts)
            .single['profile_id'],
        'account-a');
  });
  test('person 없는 명단을 이름·명시 계정만으로 연결하지 않는다', () {
    expect(
        attachVerifiedRosterAccounts([
          {...member, 'person_id': null, 'profile_id': 'account-a'}
        ], [
          ownAccount
        ]).single['profiles'],
        isNull);
  });
}
