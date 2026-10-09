import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/personal_devotion.dart';

abstract interface class PersonalDevotionRepository {
  Future<List<PersonalDevotion>> listDevotions();

  Future<PersonalDevotion> createDevotion(PersonalDevotionDraft draft);

  Future<PersonalDevotion> updateDevotion({
    required String id,
    required PersonalDevotionDraft draft,
  });

  Future<void> deleteDevotion(String id);

  Future<List<PersonalPrayerDay>> listPrayerDays(String devotionId);

  /// Records today's private prayer mark once for the current owner.
  ///
  /// The database supplies the Seoul calendar date and the unique key makes
  /// concurrent/repeated requests safe. A duplicate response re-reads the
  /// existing row so an already successful mark is still reported as success.
  Future<PersonalPrayerDay> markDevotionPrayer(String devotionId);
}

class SupabasePersonalDevotionRepository implements PersonalDevotionRepository {
  SupabasePersonalDevotionRepository({SupabaseClient? client})
      : _client = client ?? Supabase.instance.client;

  static const _devotionColumns =
      'id, owner_profile_id, person_id, kind, title, body, entry_date, '
      'created_at, updated_at';
  static const _prayerDayColumns =
      'devotion_id, prayer_date, owner_profile_id, created_at';

  final SupabaseClient _client;

  @override
  Future<List<PersonalDevotion>> listDevotions() async {
    final response = await _client
        .from('personal_devotions')
        .select(_devotionColumns)
        .order('entry_date', ascending: false)
        .order('updated_at', ascending: false)
        .order('id', ascending: false);

    return List<Map<String, dynamic>>.from(response)
        .map(PersonalDevotion.fromJson)
        .toList(growable: false);
  }

  @override
  Future<PersonalDevotion> createDevotion(PersonalDevotionDraft draft) async {
    _validateDraft(draft);

    // owner_profile_id/person_id are intentionally omitted. The database
    // binds both values from auth.uid() and its canonical profile person.
    final response = await _client
        .from('personal_devotions')
        .insert(draft.toJson())
        .select(_devotionColumns)
        .single();

    return PersonalDevotion.fromJson(response);
  }

  @override
  Future<PersonalDevotion> updateDevotion({
    required String id,
    required PersonalDevotionDraft draft,
  }) async {
    final normalizedId = id.trim();
    if (normalizedId.isEmpty) {
      throw const FormatException('수정할 개인 기록을 찾을 수 없습니다.');
    }
    _validateDraft(draft);

    final response = await _client
        .from('personal_devotions')
        .update(draft.toJson())
        .eq('id', normalizedId)
        .select(_devotionColumns)
        .maybeSingle();

    if (response == null) {
      throw StateError('개인 기록을 수정할 권한이 없거나 기록이 없습니다.');
    }
    return PersonalDevotion.fromJson(response);
  }

  @override
  Future<void> deleteDevotion(String id) async {
    final normalizedId = id.trim();
    if (normalizedId.isEmpty) {
      throw const FormatException('삭제할 개인 기록을 찾을 수 없습니다.');
    }

    final response = await _client
        .from('personal_devotions')
        .delete()
        .eq('id', normalizedId)
        .select('id')
        .maybeSingle();

    if (response == null) {
      throw StateError('개인 기록을 삭제할 권한이 없거나 기록이 없습니다.');
    }
  }

  @override
  Future<List<PersonalPrayerDay>> listPrayerDays(String devotionId) async {
    final normalizedId = _validateDevotionId(devotionId);
    final response = await _client
        .from('personal_devotion_prayer_days')
        .select(_prayerDayColumns)
        .eq('devotion_id', normalizedId)
        .order('prayer_date', ascending: false)
        .order('created_at', ascending: false);

    return List<Map<String, dynamic>>.from(response)
        .map(PersonalPrayerDay.fromJson)
        .toList(growable: false);
  }

  @override
  Future<PersonalPrayerDay> markDevotionPrayer(String devotionId) async {
    final normalizedId = _validateDevotionId(devotionId);

    try {
      // The trigger supplies the current Seoul date. A client cannot backdate
      // this row because prayer_date is not part of the insert grant.
      final response = await _client
          .from('personal_devotion_prayer_days')
          .insert({'devotion_id': normalizedId})
          .select(_prayerDayColumns)
          .single();
      return PersonalPrayerDay.fromJson(response);
    } on PostgrestException catch (error) {
      if (error.code != '23505') rethrow;

      // Another tap/device may have inserted today's unique row first. Read
      // the caller's private rows and treat that result as an idempotent hit.
      final days = await listPrayerDays(normalizedId);
      final today = PersonalPrayerDay.seoulToday();
      for (final day in days) {
        if (PersonalPrayerDay.isSameDate(day.prayerDate, today)) {
          return day;
        }
      }
      rethrow;
    }
  }

  static String _validateDevotionId(String devotionId) {
    final normalizedId = devotionId.trim();
    if (normalizedId.isEmpty) {
      throw const FormatException('기도 기록을 찾을 수 없습니다.');
    }
    return normalizedId;
  }

  static void _validateDraft(PersonalDevotionDraft draft) {
    final message = draft.validationMessage;
    if (message != null) throw FormatException(message);
  }
}
