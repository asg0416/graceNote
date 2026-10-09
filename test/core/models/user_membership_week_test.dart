import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/models/models.dart';

void main() {
  UserMembership membership({String? start, String? end, String? groupStart}) =>
      UserMembership(
        groupId: 'test', groupName: 'test', roleInGroup: 'leader',
        membershipStartsAt: start, membershipEndsAt: end,
        groupActiveFrom: groupStart,
      );

  test('Monday membership and group can record the current Sunday-based week', () {
    final value = membership(
      start: '2026-09-07T07:11:25Z', groupStart: '2026-09-07',
    );
    expect(value.isActiveOnWeek(DateTime(2026, 9, 6)), isTrue);
    expect(value.isActiveOnWeek(DateTime(2026, 9, 7)), isTrue);
    expect(value.isActiveOnWeek(DateTime(2026, 8, 30)), isFalse);
  });

  test('next Sunday at Korean midnight is excluded from previous week', () {
    expect(membership(start: '2026-09-12T15:00:00Z')
        .isActiveOnWeek(DateTime(2026, 9, 6)), isFalse);
    expect(membership(start: '2026-09-12T14:59:59Z')
        .isActiveOnWeek(DateTime(2026, 9, 6)), isTrue);
    expect(membership(groupStart: '2026-09-13')
        .isActiveOnWeek(DateTime(2026, 9, 6)), isFalse);
  });

  test('ended membership follows inclusive Korean week-start boundary', () {
    expect(membership(end: '2026-09-05T14:59:59Z')
        .isActiveOnWeek(DateTime(2026, 9, 6)), isFalse);
    expect(membership(end: '2026-09-05T15:00:00Z')
        .isActiveOnWeek(DateTime(2026, 9, 6)), isTrue);
    expect(membership(end: '2026-09-06T00:00:00+09:00')
        .isActiveOnWeek(DateTime(2026, 9, 6)), isTrue);
  });
}
