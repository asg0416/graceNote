import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/providers/settings_provider.dart';
import 'package:grace_note/features/search/presentation/screens/search_screen.dart';

void main() {
  testWidgets('group selector loads the selected membership department',
      (tester) async {
    // The current role model starts in personal space. This scenario is
    // explicitly testing a saved leader workspace for the B membership.
    SharedPreferences.setMockInitialValues({
      'active_membership_group_id': 'group-b',
      'active_membership_role': 'leader',
    });
    final preferences = await SharedPreferences.getInstance();
    var selectedDepartmentLoaded = false;
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      userProfileProvider.overrideWith((ref) => Stream.value(ProfileModel(
          id: 'account-a',
          fullName: 'Leader',
          churchId: 'church-a',
          departmentId: 'department-a'))),
      userGroupsProvider.overrideWith((ref) => Stream.value([
            {
              'group_id': 'group-b',
              'group_name': 'B',
              'department_id': 'department-b',
              'role_in_group': 'leader'
            }
          ])),
      departmentGroupsProvider('department-a').overrideWith(
          (ref) async => throw StateError('Wrong profile department')),
      departmentGroupsProvider('department-b').overrideWith((ref) async {
        selectedDepartmentLoaded = true;
        return [
          {'id': 'group-b', 'name': 'B'}
        ];
      }),
    ]);
    addTearDown(container.dispose);
    await container.read(userProfileProvider.future);
    await container.read(userGroupsProvider.future);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: ShadApp.custom(
            appBuilder: (context) => MaterialApp(
                builder: (context, child) => ShadAppBuilder(child: child!),
                home: const SearchScreen()))));
    await tester.pumpAndSettle();
    expect(selectedDepartmentLoaded, isTrue);
    expect(find.text('로드 실패'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('unaffiliated member finishes search without loading forever',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      userProfileProvider.overrideWith((ref) => Stream.value(ProfileModel(
          id: 'account-a',
          fullName: 'Member',
          churchId: 'church-a',
          departmentId: 'department-a'))),
      userGroupsProvider.overrideWith((ref) => Stream.value([])),
      departmentGroupsProvider('department-a').overrideWith((ref) async => []),
    ]);
    addTearDown(container.dispose);
    // Settle the role inputs before the first frame. Otherwise the initial
    // loading state looks like a role change to the screen's route guard.
    await container.read(userProfileProvider.future);
    await container.read(userGroupsProvider.future);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: SearchScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'prayer');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('검색 결과가 없습니다'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('initial profile and membership hydration does not redirect',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'active_membership_group_id': 'group-b',
      'active_membership_role': 'leader',
    });
    final preferences = await SharedPreferences.getInstance();
    final profileController = StreamController<ProfileModel?>.broadcast();
    final membershipsController =
        StreamController<List<Map<String, dynamic>>>.broadcast();
    addTearDown(profileController.close);
    addTearDown(membershipsController.close);

    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(preferences),
      userProfileProvider.overrideWith((ref) => profileController.stream),
      userGroupsProvider.overrideWith((ref) => membershipsController.stream),
      departmentGroupsProvider('department-a').overrideWith((ref) async => []),
      departmentGroupsProvider('department-b').overrideWith((ref) async => []),
    ]);
    addTearDown(container.dispose);

    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: ShadApp.custom(
        appBuilder: (context) => MaterialApp(
          builder: (context, child) => ShadAppBuilder(child: child!),
          home: const SearchScreen(),
        ),
      ),
    ));
    await tester.pump();

    profileController.add(ProfileModel(
      id: 'account-a',
      fullName: 'Leader',
      churchId: 'church-a',
      departmentId: 'department-a',
    ));
    membershipsController.add([
      {
        'group_id': 'group-b',
        'group_name': 'B',
        'department_id': 'department-b',
        'role_in_group': 'leader',
      }
    ]);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('로드 실패'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
