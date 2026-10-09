import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/auth/domain/onboarding_group_identity.dart';

void main() {
  const groups = [
    {'id': 'group-a', 'department_id': 'dept-a', 'name': '1조'},
    {'id': 'group-b', 'department_id': 'dept-b', 'name': '1조'},
  ];
  test('같은 조 이름이 있어도 명시한 부서와 조만 선택한다', () {
    expect(resolveOnboardingGroupId({'group_id': 'group-b', 'department_id': 'dept-b', 'group_name': '1조'}, groups), 'group-b');
  });
  test('이름만으로 소속을 추정하지 않는다', () {
    expect(resolveOnboardingGroupId({'group_name': '1조'}, groups), isNull);
  });
  test('다른 부서 또는 조회할 수 없는 조는 선택하지 않는다', () {
    expect(resolveOnboardingGroupId({'group_id': 'group-b', 'department_id': 'dept-a'}, groups), isNull);
    expect(resolveOnboardingGroupId({'group_id': 'missing'}, groups), isNull);
  });
}
