import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/utils/snack_bar_util.dart';

import '../../domain/personal_devotion.dart';
import '../providers/personal_devotion_providers.dart';

/// 개인기도 기록에 오늘 한 번 표시하고 누적 일수를 보여 주는 위젯입니다.
///
/// 공개 기도제목의 상호작용이나 누적 인원은 이 위젯의 책임이 아닙니다.
class PersonalPrayerMarkButton extends ConsumerStatefulWidget {
  const PersonalPrayerMarkButton({
    super.key,
    required this.devotionId,
    this.initialDays = const <PersonalPrayerDay>[],
    this.compact = false,
  });

  final String devotionId;
  final List<PersonalPrayerDay> initialDays;
  final bool compact;

  @override
  ConsumerState<PersonalPrayerMarkButton> createState() =>
      _PersonalPrayerMarkButtonState();
}

class _PersonalPrayerMarkButtonState
    extends ConsumerState<PersonalPrayerMarkButton> {
  late List<PersonalPrayerDay> _localDays;
  bool _isSubmitting = false;
  bool _optimisticToday = false;

  @override
  void initState() {
    super.initState();
    _localDays = List<PersonalPrayerDay>.from(widget.initialDays);
  }

  @override
  void didUpdateWidget(covariant PersonalPrayerMarkButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.devotionId != widget.devotionId) {
      _localDays = List<PersonalPrayerDay>.from(widget.initialDays);
      _optimisticToday = false;
      return;
    }
    if (!_isSubmitting && oldWidget.initialDays != widget.initialDays) {
      _localDays = List<PersonalPrayerDay>.from(widget.initialDays);
      _optimisticToday = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final daysAsync = ref.watch(personalPrayerDaysProvider(widget.devotionId));
    final serverDays = daysAsync.valueOrNull ?? const <PersonalPrayerDay>[];
    final days = _mergeDays(serverDays, _localDays);
    final today = PersonalPrayerDay.seoulToday();
    final hasPrayedToday = _optimisticToday ||
        days.any(
          (day) => PersonalPrayerDay.isSameDate(day.prayerDate, today),
        );
    final activeColor =
        hasPrayedToday ? AppTheme.success : AppTheme.primaryViolet;
    final backgroundColor = hasPrayedToday
        ? AppTheme.success.withValues(alpha: 0.10)
        : AppTheme.primaryViolet.withValues(alpha: 0.08);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          enabled: !hasPrayedToday && !_isSubmitting,
          label: hasPrayedToday ? '오늘 기도했어요' : '오늘 기도하기',
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 40),
            child: Material(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(widget.compact ? 14 : 16),
              child: InkWell(
                onTap: hasPrayedToday || _isSubmitting ? null : _markPrayer,
                borderRadius: BorderRadius.circular(widget.compact ? 14 : 16),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: widget.compact ? 12 : 14,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        transitionBuilder: (child, animation) =>
                            ScaleTransition(
                          scale: animation,
                          child: FadeTransition(
                            opacity: animation,
                            child: child,
                          ),
                        ),
                        child: _isSubmitting
                            ? SizedBox(
                                key: const ValueKey('loading'),
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: activeColor,
                                ),
                              )
                            : Icon(
                                hasPrayedToday
                                    ? Icons.check_circle_rounded
                                    : Icons.volunteer_activism_rounded,
                                key: ValueKey(hasPrayedToday),
                                color: activeColor,
                                size: 19,
                              ),
                      ),
                      const SizedBox(width: 7),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        transitionBuilder: (child, animation) => FadeTransition(
                          opacity: animation,
                          child: ScaleTransition(
                            scale: animation,
                            child: child,
                          ),
                        ),
                        child: Text(
                          hasPrayedToday ? '오늘 기도했어요' : '오늘 기도하기',
                          key: ValueKey(hasPrayedToday),
                          style: TextStyle(
                            color: activeColor,
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            fontFamily: 'Pretendard',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          '누적 ${days.length}일 · 최근 7일',
          style: const TextStyle(
            color: AppTheme.textSub,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            fontFamily: 'Pretendard',
          ),
        ),
        const SizedBox(height: 5),
        _RecentPrayerDays(days: days, today: today),
      ],
    );
  }

  Future<void> _markPrayer() async {
    if (_isSubmitting) return;

    setState(() {
      _isSubmitting = true;
      // Give immediate feedback while the request is in flight. The local
      // value is cleared if the database rejects the write.
      _optimisticToday = true;
    });

    try {
      final day = await ref
          .read(personalDevotionRepositoryProvider)
          .markDevotionPrayer(widget.devotionId);
      if (!mounted) return;
      setState(() {
        _localDays = _mergeDays(_localDays, <PersonalPrayerDay>[day]);
        _optimisticToday = false;
        _isSubmitting = false;
      });
      ref.invalidate(personalPrayerDaysProvider(widget.devotionId));
      SnackBarUtil.showSnackBar(context, message: '오늘 기도했어요.');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _optimisticToday = false;
        _isSubmitting = false;
      });
      SnackBarUtil.showSnackBar(
        context,
        message: '기도 표시를 저장하지 못했어요. 다시 시도해 주세요.',
        isError: true,
        technicalDetails: error.toString(),
      );
    }
  }

  static List<PersonalPrayerDay> _mergeDays(
    Iterable<PersonalPrayerDay> first,
    Iterable<PersonalPrayerDay> second,
  ) {
    final merged = <PersonalPrayerDay>[];
    for (final day in <PersonalPrayerDay>[...first, ...second]) {
      final alreadyIncluded = merged.any(
        (item) => PersonalPrayerDay.isSameDate(
          item.prayerDate,
          day.prayerDate,
        ),
      );
      if (!alreadyIncluded) merged.add(day);
    }
    merged.sort((a, b) => b.prayerDate.compareTo(a.prayerDate));
    return merged;
  }
}

class _RecentPrayerDays extends StatelessWidget {
  const _RecentPrayerDays({required this.days, required this.today});

  final List<PersonalPrayerDay> days;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: List<Widget>.generate(7, (index) {
        final date = today.subtract(Duration(days: 6 - index));
        final marked = days.any(
          (day) => PersonalPrayerDay.isSameDate(day.prayerDate, date),
        );
        final label = _weekdayLabels[date.weekday];
        return Expanded(
          child: Semantics(
            label:
                '${date.month}월 ${date.day}일 $label요일 ${marked ? '기도함' : '미기록'}',
            child: Column(
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    color: AppTheme.textSub,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Pretendard',
                  ),
                ),
                const SizedBox(height: 3),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: marked
                        ? AppTheme.success.withValues(alpha: 0.16)
                        : AppTheme.secondaryBackground,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: marked ? AppTheme.success : AppTheme.border,
                    ),
                  ),
                  child: marked
                      ? const Icon(
                          Icons.check_rounded,
                          color: AppTheme.success,
                          size: 14,
                        )
                      : null,
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  static const _weekdayLabels = <String>[
    '',
    '월',
    '화',
    '수',
    '목',
    '금',
    '토',
    '일',
  ];
}
