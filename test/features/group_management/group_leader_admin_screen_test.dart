import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/features/group_management/presentation/screens/group_leader_admin_screen.dart';

void main() {
  testWidgets('현재 조의 설정과 조 단위 등반 집계를 사용한다', (tester) async {
    var progressStreamCount = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          userGroupsProvider.overrideWith(
            (ref) => Stream.value([
              {
                'group_id': 'other-group',
                'is_new_member_group': false,
                'climbing_threshold': 99,
              },
              {
                'group_id': 'target-group',
                'is_new_member_group': true,
                'climbing_threshold': 2,
              },
            ]),
          ),
          groupMembersProvider('target-group').overrideWith(
            (ref) async => [
              {
                'id': 'member-1',
                'full_name': '한사람',
                'role_in_group': 'member',
              },
              {
                'id': 'member-2',
                'full_name': '두사람',
                'role_in_group': 'member',
              },
            ],
          ),
          groupClimbingProgressProvider('target-group').overrideWith((ref) {
            progressStreamCount++;
            return Stream.value({'member-1': 0, 'member-2': 2});
          }),
        ],
        child: const MaterialApp(
          home: GroupLeaderAdminScreen(
            groupId: 'target-group',
            groupName: '대상 조',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('등반 0 / 2'), findsOneWidget);
    expect(find.text('등반 완료'), findsOneWidget);
    expect(progressStreamCount, 1);
    expect(tester.takeException(), isNull);
  });
}
