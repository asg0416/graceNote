import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/providers/data_providers.dart';

import '../../data/personal_devotion_repository.dart';
import '../../domain/personal_devotion.dart';

final personalDevotionRepositoryProvider =
    Provider<PersonalDevotionRepository>((ref) {
  return SupabasePersonalDevotionRepository();
});

final personalDevotionsProvider =
    FutureProvider.autoDispose<List<PersonalDevotion>>((ref) async {
  // Auth changes must never leave the previous account's private notes on
  // screen. The provider is also auto-disposed when the feature is closed.
  ref.watch(authStateProvider);
  return ref.watch(personalDevotionRepositoryProvider).listDevotions();
});

final personalPrayerDaysProvider = FutureProvider.autoDispose
    .family<List<PersonalPrayerDay>, String>((ref, devotionId) async {
  // Private day rows must be discarded when the signed-in account changes.
  ref.watch(authStateProvider);
  return ref
      .watch(personalDevotionRepositoryProvider)
      .listPrayerDays(devotionId);
});
