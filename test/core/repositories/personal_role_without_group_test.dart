import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/providers/user_role_provider.dart';

void main() {
  for (final signedIn in [true, false]) {
    test(signedIn ? '소속이 없어도 본인 기능에 접근한다' : '계정 없는 상태에 역할을 만들지 않는다', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(overrides: [
        userProfileProvider.overrideWith((ref) => Stream.value(signedIn
            ? ProfileModel(id: 'test-person-account', fullName: '테스트')
            : null)),
        userGroupsProvider.overrideWith((ref) => Stream.value([])),
        activeMembershipProvider.overrideWith(
            (ref) => ActiveMembershipNotifier(ref, prefs, [])),
      ]);
      addTearDown(container.dispose);
      await container.read(userProfileProvider.future);
      await container.read(userGroupsProvider.future);
      expect(container.read(activeMembershipProvider), isNull);
      expect(container.read(activeRoleProvider), signedIn ? AppRole.member : null);
    });
  }
}
