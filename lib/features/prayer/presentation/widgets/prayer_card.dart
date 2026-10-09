import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:grace_note/core/utils/snack_bar_util.dart';
import 'package:grace_note/core/widgets/groo_avatar.dart';
import 'package:lucide_icons/lucide_icons.dart' as lucide;
import 'package:supabase_flutter/supabase_flutter.dart';

class PrayerCard extends ConsumerStatefulWidget {
  final String prayerId;
  final String groupName;
  final String name;
  final String profileId; // Author profile ID
  final String content;
  final bool isDraft;
  final int togetherCount;
  final String? date;
  final Function(String type, bool isPositive)? onInteractionToggle;
  final VoidCallback? onPrayerUpdated;
  final Color? groupColor; // [NEW] 조 색상
  final String? avatarUrl;

  const PrayerCard({
    super.key,
    required this.prayerId,
    required this.groupName,
    required this.name,
    required this.profileId,
    required this.content,
    this.isDraft = false,
    this.togetherCount = 0,
    this.date,
    this.onInteractionToggle,
    this.onPrayerUpdated,
    this.groupColor,
    this.avatarUrl,
  });

  @override
  ConsumerState<PrayerCard> createState() => _PrayerCardState();
}

class _PrayerCardState extends ConsumerState<PrayerCard> {
  bool _isExpanded = false;
  final Map<({String profileId, String prayerId}), _PrayerInteractionMutation>
      _interactionMutations = {};

  String? _snapshotProfileId;
  String? _snapshotPrayerId;
  String? _activeProfileId;
  bool _hasInteractionSnapshot = false;
  bool _lastActualPraying = false;
  bool _lastActualSaved = false;

  void _acceptServerInteractions(
    _PrayerInteractionMutation mutation,
    String prayerId,
    List<Map<String, dynamic>> interactions,
  ) {
    final praying = interactions.any((interaction) =>
        interaction['prayer_id'] == prayerId &&
        interaction['interaction_type'] == 'pray');
    final saved = interactions.any((interaction) =>
        interaction['prayer_id'] == prayerId &&
        interaction['interaction_type'] == 'save');

    if (!mutation.initialized) {
      mutation.initialized = true;
      mutation.praying = praying;
      mutation.saved = saved;
      mutation.desiredPraying =
          mutation.pendingPrayToggles.isOdd ? !praying : null;
      mutation.desiredSaved = mutation.pendingSaveToggles.isOdd ? !saved : null;
      mutation.pendingPrayToggles = 0;
      mutation.pendingSaveToggles = 0;
      mutation.countBaselinePraying ??= praying;
      return;
    }

    if (mutation.syncing) return;

    mutation.praying = praying;
    mutation.saved = saved;
    mutation.desiredPraying = null;
    mutation.desiredSaved = null;
    mutation.countBaselinePraying ??= praying;
  }

  void _toggleInteraction(String type) {
    final profile = ref.read(userProfileProvider).valueOrNull;
    if (profile == null) return;

    final key = (profileId: profile.id, prayerId: widget.prayerId);
    final mutation = _interactionMutations.putIfAbsent(
      key,
      _PrayerInteractionMutation.new,
    );
    final interactionsAsync = ref.read(prayerInteractionsProvider(profile.id));
    final interactions =
        interactionsAsync.isLoading ? null : interactionsAsync.valueOrNull;
    if (interactions != null) {
      _acceptServerInteractions(mutation, key.prayerId, interactions);
    }

    final actualPraying = interactions != null
        ? interactions.any((interaction) =>
            interaction['prayer_id'] == widget.prayerId &&
            interaction['interaction_type'] == 'pray')
        : (_snapshotProfileId == profile.id &&
                _snapshotPrayerId == widget.prayerId &&
                _hasInteractionSnapshot
            ? _lastActualPraying
            : false);
    final actualSaved = interactions != null
        ? interactions.any((interaction) =>
            interaction['prayer_id'] == widget.prayerId &&
            interaction['interaction_type'] == 'save')
        : (_snapshotProfileId == profile.id &&
                _snapshotPrayerId == widget.prayerId &&
                _hasInteractionSnapshot
            ? _lastActualSaved
            : false);

    mutation.countBaselineCount ??= widget.togetherCount;
    mutation.countBaselinePraying ??= mutation.praying ?? actualPraying;

    if (type == 'pray') {
      final current =
          mutation.desiredPraying ?? mutation.praying ?? actualPraying;
      if (!mutation.initialized) mutation.pendingPrayToggles++;
      mutation.desiredPraying = !current;
    } else {
      final current = mutation.desiredSaved ?? mutation.saved ?? actualSaved;
      if (!mutation.initialized) mutation.pendingSaveToggles++;
      mutation.desiredSaved = !current;
    }

    if (mounted) setState(() {});
    _startInteractionSync(key, mutation);
  }

  void _startInteractionSync(
    ({String profileId, String prayerId}) key,
    _PrayerInteractionMutation mutation,
  ) {
    if (mutation.syncing) return;

    final container = ProviderScope.containerOf(context, listen: false);
    final repository = container.read(repositoryProvider);
    final interactionsFuture =
        container.read(prayerInteractionsProvider(key.profileId).future);
    mutation.syncing = true;
    if (mounted && _isCurrentCard(key)) setState(() {});

    late final Future<void> worker;
    worker = _drainInteractionMutations(
      key: key,
      mutation: mutation,
      container: container,
      repository: repository,
      interactionsFuture: interactionsFuture,
    ).whenComplete(() {
      if (identical(mutation.worker, worker)) {
        mutation.worker = null;
        mutation.syncing = false;
      }
      if (mounted && _isCurrentCard(key)) setState(() {});
    });
    mutation.worker = worker;

    unawaited(worker.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (!mounted || !_isCurrentCard(key)) return;
        SnackBarUtil.showSnackBar(
          context,
          message: '동작에 실패했습니다.',
          isError: true,
          technicalDetails: error.toString(),
        );
      },
    ));
  }

  Future<void> _drainInteractionMutations({
    required ({String profileId, String prayerId}) key,
    required _PrayerInteractionMutation mutation,
    required ProviderContainer container,
    required GraceNoteRepository repository,
    required Future<List<Map<String, dynamic>>> interactionsFuture,
  }) async {
    var prayerChanged = false;
    var savedChanged = false;

    try {
      if (!mutation.initialized) {
        final interactions = await interactionsFuture;
        _acceptServerInteractions(mutation, key.prayerId, interactions);
        if (mounted && _isCurrentCard(key)) setState(() {});
      }

      while (true) {
        final activeProfile =
            container.read(userProfileProvider).valueOrNull?.id;
        if (activeProfile != key.profileId) {
          mutation.desiredPraying = mutation.praying;
          mutation.desiredSaved = mutation.saved;
          mutation.pendingPrayToggles = 0;
          mutation.pendingSaveToggles = 0;
          break;
        }

        final type = _nextInteractionType(mutation);
        if (type == null) break;
        final target =
            type == 'pray' ? mutation.desiredPraying! : mutation.desiredSaved!;

        await repository.togglePrayerInteraction(
          prayerId: key.prayerId,
          profileId: key.profileId,
          type: type,
        );

        if (type == 'pray') {
          prayerChanged = true;
          final responseProfile =
              container.read(userProfileProvider).valueOrNull?.id;
          if (responseProfile == key.profileId) {
            mutation.praying = target;
            if (mutation.desiredPraying == target) {
              mutation.desiredPraying = null;
            }
          } else {
            mutation.desiredPraying = mutation.praying;
            mutation.desiredSaved = mutation.saved;
            break;
          }
        } else {
          savedChanged = true;
          final responseProfile =
              container.read(userProfileProvider).valueOrNull?.id;
          if (responseProfile == key.profileId) {
            mutation.saved = target;
            if (mutation.desiredSaved == target) {
              mutation.desiredSaved = null;
            }
          } else {
            mutation.desiredPraying = mutation.praying;
            mutation.desiredSaved = mutation.saved;
            break;
          }
        }

        if (mounted && _isCurrentCard(key)) setState(() {});
      }

      if (prayerChanged || savedChanged) {
        // Keep the current list mounted. Only refresh interaction details and
        // the saved-prayer destination; weekly list queries cause card flicker.
        container.invalidate(prayerInteractionsProvider(key.profileId));
        if (savedChanged) {
          container.invalidate(savedPrayersProvider(key.profileId));
        }

        if (mounted && _isCurrentCard(key)) {
          if (prayerChanged) {
            widget.onInteractionToggle?.call(
              'pray',
              mutation.praying ?? false,
            );
          }
          if (savedChanged) {
            widget.onInteractionToggle?.call(
              'save',
              mutation.saved ?? false,
            );
          }
        }
      }
    } catch (_) {
      mutation.desiredPraying = mutation.praying;
      mutation.desiredSaved = mutation.saved;
      mutation.pendingPrayToggles = 0;
      mutation.pendingSaveToggles = 0;

      if (prayerChanged || savedChanged) {
        container.invalidate(prayerInteractionsProvider(key.profileId));
        if (savedChanged) {
          container.invalidate(savedPrayersProvider(key.profileId));
        }
      }
      rethrow;
    }
  }

  String? _nextInteractionType(_PrayerInteractionMutation mutation) {
    if (mutation.desiredPraying != null &&
        mutation.desiredPraying != mutation.praying) {
      return 'pray';
    }
    if (mutation.desiredSaved != null &&
        mutation.desiredSaved != mutation.saved) {
      return 'save';
    }
    return null;
  }

  bool _isCurrentCard(({String profileId, String prayerId}) key) =>
      _activeProfileId == key.profileId && widget.prayerId == key.prayerId;

  Color _getGroupColor(String groupName) {
    // [FIX] Admin에서 설정한 색상이 있으면 우선 적용
    if (widget.groupColor != null) return widget.groupColor!;

    // Fallback logic
    if (groupName.contains('효석') || groupName.contains('해비'))
      return const Color(0xFFEF4444); // Red
    if (groupName.contains('인철') || groupName.contains('호산나'))
      return const Color(0xFFF59E0B); // Orange
    if (groupName.contains('Re-born') || groupName.contains('새가족'))
      return const Color(0xFF14B8A6); // Teal/Mint
    return AppTheme.chartAccent; // Default
  }

  Future<void> _showEditBottomSheet() async {
    final controller = TextEditingController(text: widget.content);
    final newContent = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        padding: EdgeInsets.fromLTRB(
            24, 20, 24, 20 + MediaQuery.of(context).viewInsets.bottom),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: AppTheme.divider,
                    borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('기도제목 수정',
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: AppTheme.textMain)),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon:
                      const Icon(Icons.close_rounded, color: AppTheme.textSub),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              maxLines: 8,
              style: const TextStyle(fontSize: 16, height: 1.6),
              decoration: InputDecoration(
                filled: true,
                fillColor: AppTheme.background,
                hintText: '내용을 입력해주세요',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(20),
                    borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, controller.text),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 56),
                backgroundColor: AppTheme.chartAccent,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20)),
              ),
              child: const Text('저장하기',
                  style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16)),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );

    if (newContent != null && newContent.trim() != widget.content.trim()) {
      try {
        await Supabase.instance.client.from('prayer_entries').update({
          'content': newContent.trim(),
        }).eq('id', widget.prayerId);

        if (!mounted) return;
        SnackBarUtil.showSnackBar(context, message: '수정되었습니다.');
        if (widget.onPrayerUpdated != null) {
          widget.onPrayerUpdated!();
        } else {
          ref.invalidate(weeklyDataProvider);
          ref.invalidate(departmentWeeklyDataProvider);
          ref.invalidate(weeklyPrayerFeedDataProvider);
          ref.invalidate(departmentPrayerFeedDataProvider);
        }
      } catch (e) {
        if (!mounted) return;
        SnackBarUtil.showSnackBar(
          context,
          message: '수정에 실패했습니다.',
          isError: true,
          technicalDetails: e.toString(),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(userProfileProvider).valueOrNull;
    _activeProfileId = profile?.id;
    final interactionsAsync = profile != null
        ? ref.watch(prayerInteractionsProvider(profile.id))
        : const AsyncValue<List<Map<String, dynamic>>>.data([]);

    if (_snapshotProfileId != profile?.id ||
        _snapshotPrayerId != widget.prayerId) {
      _snapshotProfileId = profile?.id;
      _snapshotPrayerId = widget.prayerId;
      _hasInteractionSnapshot = false;
      _lastActualPraying = false;
      _lastActualSaved = false;
    }

    final mutationKey = profile == null
        ? null
        : (profileId: profile.id, prayerId: widget.prayerId);
    final mutation =
        mutationKey == null ? null : _interactionMutations[mutationKey];
    final interactions =
        interactionsAsync.isLoading ? null : interactionsAsync.valueOrNull;
    if (profile != null && interactions != null) {
      _lastActualPraying = interactions.any((interaction) =>
          interaction['prayer_id'] == widget.prayerId &&
          interaction['interaction_type'] == 'pray');
      _lastActualSaved = interactions.any((interaction) =>
          interaction['prayer_id'] == widget.prayerId &&
          interaction['interaction_type'] == 'save');
      _hasInteractionSnapshot = true;
      if (mutation != null) {
        _acceptServerInteractions(mutation, widget.prayerId, interactions);
      }
    }

    final bool actualPraying = _hasInteractionSnapshot &&
            _snapshotProfileId == profile?.id &&
            _snapshotPrayerId == widget.prayerId
        ? _lastActualPraying
        : false;
    final bool actualSaved = _hasInteractionSnapshot &&
            _snapshotProfileId == profile?.id &&
            _snapshotPrayerId == widget.prayerId
        ? _lastActualSaved
        : false;
    final bool displayPraying =
        mutation?.desiredPraying ?? mutation?.praying ?? actualPraying;
    final bool displaySaved =
        mutation?.desiredSaved ?? mutation?.saved ?? actualSaved;

    if (mutation != null &&
        mutation.countBaselineCount != null &&
        mutation.countBaselineCount != widget.togetherCount) {
      mutation.countBaselineCount = widget.togetherCount;
      mutation.countBaselinePraying =
          mutation.desiredPraying ?? mutation.praying ?? actualPraying;
    }
    final countBaselinePraying =
        mutation?.countBaselinePraying ?? actualPraying;
    final countDelta =
        displayPraying == countBaselinePraying ? 0 : (displayPraying ? 1 : -1);
    final int displayCount = math.max(0, widget.togetherCount + countDelta);

    final String content = widget.content;
    final bool isOwner = profile?.id == widget.profileId;

    // [FIX] 더보기 버튼 표시를 글자 수가 아닌 실제 렌더링 오버플로우 여부로 판단
    const contentStyle = TextStyle(
        fontSize: 14.5,
        height: 1.6,
        color: AppTheme.textMain,
        fontFamily: 'Pretendard');
    const int maxLines = 3;

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppTheme.divider),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.03),
              blurRadius: 15,
              offset: const Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Row(
              children: [
                GrooAvatar(
                  imageUrl: widget.avatarUrl,
                  radius: 20,
                  backgroundColor: AppTheme.chartAccent.withOpacity(0.1),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(widget.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14.5,
                                  fontFamily: 'Pretendard')),
                          const SizedBox(width: 8),
                          if (widget.date != null)
                            Text(widget.date!,
                                style: const TextStyle(
                                    color: AppTheme.textSub,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'Pretendard')),
                          if (widget.isDraft) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppTheme.brandInk.withOpacity(0.08),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                    color: AppTheme.brandInk.withOpacity(0.2)),
                              ),
                              child: const Text(
                                '작성 중',
                                style: TextStyle(
                                    color: AppTheme.brandInk,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (widget.groupName.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 4),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: _getGroupColor(widget.groupName)
                                .withOpacity(0.08),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: _getGroupColor(widget.groupName)
                                    .withOpacity(0.1)),
                          ),
                          child: Text(widget.groupName,
                              style: TextStyle(
                                color: _getGroupColor(widget.groupName),
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                fontFamily: 'Pretendard',
                              )),
                        ),
                    ],
                  ),
                ),
                if (isOwner)
                  IconButton(
                    onPressed: _showEditBottomSheet,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: const Icon(lucide.LucideIcons.moreHorizontal,
                        size: 20, color: Color(0xFF94A3B8)),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final textPainter = TextPainter(
                  text: TextSpan(text: content, style: contentStyle),
                  maxLines: maxLines,
                  textDirection: TextDirection.ltr,
                )..layout(maxWidth: constraints.maxWidth);

                final bool isOverflowing = textPainter.didExceedMaxLines;

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      content,
                      maxLines: _isExpanded ? null : maxLines,
                      overflow: _isExpanded ? null : TextOverflow.ellipsis,
                      style: contentStyle,
                    ),
                    if (isOverflowing)
                      GestureDetector(
                        onTap: () => setState(() => _isExpanded = !_isExpanded),
                        child: Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            _isExpanded ? '접기' : '더보기',
                            style: const TextStyle(
                                color: AppTheme.chartAccent,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                fontFamily: 'Pretendard'),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          const Divider(height: 1, color: Color(0xFFF1F5F9)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                InkWell(
                  onTap: () => _toggleInteraction('pray'),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          displayPraying
                              ? Icons.favorite
                              : lucide.LucideIcons.heart,
                          size: 18,
                          color: displayPraying
                              ? AppTheme.chartAccent
                              : const Color(0xFF94A3B8),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          displayPraying ? '함께 기도 중' : '함께 기도하기',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: displayPraying
                                ? AppTheme.chartAccent
                                : const Color(0xFF94A3B8),
                            fontWeight: FontWeight.w600,
                            fontFamily: 'Pretendard',
                          ),
                        ),
                        if (displayCount > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: displayPraying
                                  ? AppTheme.chartAccent
                                  : const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text('$displayCount',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: displayPraying
                                      ? Colors.white
                                      : const Color(0xFF64748B),
                                  fontWeight: FontWeight.w800,
                                  fontFamily: 'Pretendard',
                                )),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: () => _toggleInteraction('save'),
                  borderRadius: BorderRadius.circular(16),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          displaySaved
                              ? Icons.bookmark
                              : lucide.LucideIcons.bookmark,
                          size: 18,
                          color: displaySaved
                              ? AppTheme.chartAccent
                              : const Color(0xFF94A3B8),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          displaySaved ? '보관 중' : '보관하기',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: displaySaved
                                ? AppTheme.chartAccent
                                : const Color(0xFF94A3B8),
                            fontWeight: FontWeight.w600,
                            fontFamily: 'Pretendard',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PrayerInteractionMutation {
  bool initialized = false;
  bool syncing = false;
  bool? praying;
  bool? saved;
  bool? desiredPraying;
  bool? desiredSaved;
  int pendingPrayToggles = 0;
  int pendingSaveToggles = 0;
  int? countBaselineCount;
  bool? countBaselinePraying;
  Future<void>? worker;
}
