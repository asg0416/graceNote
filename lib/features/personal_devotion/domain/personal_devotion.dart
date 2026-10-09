import 'package:flutter/foundation.dart';

/// A private record owned by an account/person pair.
enum PersonalDevotionKind {
  prayer('prayer', '기도'),
  sermonNote('sermon_note', '예배');

  const PersonalDevotionKind(this.databaseValue, this.label);

  final String databaseValue;
  final String label;

  static PersonalDevotionKind fromDatabaseValue(Object? value) {
    final text = value?.toString();
    for (final kind in values) {
      if (kind.databaseValue == text) return kind;
    }
    throw FormatException('알 수 없는 개인 기록 종류입니다: $value');
  }
}

@immutable
class PersonalDevotion {
  const PersonalDevotion({
    required this.id,
    required this.personId,
    required this.ownerProfileId,
    required this.kind,
    required this.title,
    required this.body,
    required this.entryDate,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String personId;
  final String ownerProfileId;
  final PersonalDevotionKind kind;
  final String title;
  final String body;
  final DateTime entryDate;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory PersonalDevotion.fromJson(Map<String, dynamic> json) {
    final id = _requiredText(json['id'], 'id');
    final personId = _requiredText(json['person_id'], 'person_id');
    final ownerProfileId =
        _requiredText(json['owner_profile_id'], 'owner_profile_id');
    final title = _requiredText(json['title'], 'title');
    final body = _requiredText(json['body'], 'body');

    return PersonalDevotion(
      id: id,
      personId: personId,
      ownerProfileId: ownerProfileId,
      kind: PersonalDevotionKind.fromDatabaseValue(json['kind']),
      title: title,
      body: body,
      entryDate: _dateOnly(json['entry_date'], 'entry_date'),
      createdAt: _optionalDate(json['created_at'], 'created_at'),
      updatedAt: _optionalDate(json['updated_at'], 'updated_at'),
    );
  }

  Map<String, dynamic> toInsertJson() {
    return {
      'kind': kind.databaseValue,
      'title': title.trim(),
      'body': body.trim(),
      'entry_date': _dateText(entryDate),
    };
  }

  Map<String, dynamic> toUpdateJson() => toInsertJson();

  PersonalDevotion copyWith({
    PersonalDevotionKind? kind,
    String? title,
    String? body,
    DateTime? entryDate,
    DateTime? updatedAt,
  }) {
    return PersonalDevotion(
      id: id,
      personId: personId,
      ownerProfileId: ownerProfileId,
      kind: kind ?? this.kind,
      title: title ?? this.title,
      body: body ?? this.body,
      entryDate: entryDate ?? this.entryDate,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  static String _requiredText(Object? value, String field) {
    final text = value?.toString().trim();
    if (text == null || text.isEmpty) {
      throw FormatException('개인 기록의 $field 값이 없습니다.');
    }
    return text;
  }

  static DateTime _dateOnly(Object? value, String field) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) {
      throw FormatException('개인 기록의 $field 날짜가 올바르지 않습니다.');
    }
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  static DateTime? _optionalDate(Object? value, String field) {
    if (value == null) return null;
    final parsed = DateTime.tryParse(value.toString());
    if (parsed == null) {
      throw FormatException('개인 기록의 $field 시간이 올바르지 않습니다.');
    }
    return parsed;
  }

  static String _dateText(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }

  @override
  bool operator ==(Object other) {
    return other is PersonalDevotion &&
        other.id == id &&
        other.personId == personId &&
        other.ownerProfileId == ownerProfileId &&
        other.kind == kind &&
        other.title == title &&
        other.body == body &&
        other.entryDate == entryDate &&
        other.createdAt == createdAt &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        personId,
        ownerProfileId,
        kind,
        title,
        body,
        entryDate,
        createdAt,
        updatedAt,
      );
}

@immutable
class PersonalPrayerDay {
  const PersonalPrayerDay({
    required this.devotionId,
    required this.prayerDate,
    required this.ownerProfileId,
    required this.createdAt,
  });

  final String devotionId;
  final DateTime prayerDate;
  final String ownerProfileId;
  final DateTime? createdAt;

  factory PersonalPrayerDay.fromJson(Map<String, dynamic> json) {
    final dateValue = json['prayer_date'] ?? json['date'];
    return PersonalPrayerDay(
      devotionId: PersonalDevotion._requiredText(
        json['devotion_id'],
        'devotion_id',
      ),
      prayerDate: PersonalDevotion._dateOnly(dateValue, 'prayer_date'),
      ownerProfileId: PersonalDevotion._requiredText(
        json['owner_profile_id'],
        'owner_profile_id',
      ),
      createdAt: PersonalDevotion._optionalDate(
        json['created_at'],
        'created_at',
      ),
    );
  }

  /// Seoul has no daylight-saving transition, so UTC+09 is sufficient for
  /// the client-side calendar indicator.
  static DateTime seoulToday([DateTime? now]) {
    final seoulNow = (now ?? DateTime.now()).toUtc().add(
          const Duration(hours: 9),
        );
    return DateTime(seoulNow.year, seoulNow.month, seoulNow.day);
  }

  static bool isSameDate(DateTime first, DateTime second) {
    return first.year == second.year &&
        first.month == second.month &&
        first.day == second.day;
  }

  @override
  bool operator ==(Object other) {
    return other is PersonalPrayerDay &&
        other.devotionId == devotionId &&
        other.prayerDate == prayerDate &&
        other.ownerProfileId == ownerProfileId &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(
        devotionId,
        prayerDate,
        ownerProfileId,
        createdAt,
      );
}

@immutable
class PersonalDevotionDraft {
  const PersonalDevotionDraft({
    required this.kind,
    required this.title,
    required this.body,
    required this.entryDate,
  });

  final PersonalDevotionKind kind;
  final String title;
  final String body;
  final DateTime entryDate;

  String? get validationMessage {
    if (title.trim().isEmpty) return '제목을 입력해 주세요.';
    if (title.trim().length > 120) return '제목은 120자 이내로 입력해 주세요.';
    if (body.trim().isEmpty) return '내용을 입력해 주세요.';
    if (body.trim().length > 20000) return '내용은 20,000자 이내로 입력해 주세요.';
    return null;
  }

  Map<String, dynamic> toJson() {
    return {
      'kind': kind.databaseValue,
      'title': title.trim(),
      'body': body.trim(),
      'entry_date': _dateText(entryDate),
    };
  }

  static String _dateText(DateTime date) {
    return '${date.year.toString().padLeft(4, '0')}-'
        '${date.month.toString().padLeft(2, '0')}-'
        '${date.day.toString().padLeft(2, '0')}';
  }
}
