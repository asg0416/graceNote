import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart' as lucide;

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/utils/record_completion_status.dart';

/// Shared Sunday based calendar used by the record and prayer week pickers.
///
/// Callers keep ownership of the selectable-week rules and month navigation,
/// while the grid, typography, selection surface, and completion markers stay
/// visually consistent across the app.
class AppWeekCalendar extends StatelessWidget {
  const AppWeekCalendar({
    super.key,
    required this.visibleMonth,
    required this.selectedDate,
    required this.isSelectable,
    required this.onPreviousMonth,
    required this.onNextMonth,
    required this.onDateSelected,
    this.statusesByDate = const <String, RecordCompletionStatus>{},
  });

  final DateTime visibleMonth;
  final DateTime selectedDate;
  final Map<String, RecordCompletionStatus> statusesByDate;
  final bool Function(DateTime date) isSelectable;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;
  final ValueChanged<DateTime> onDateSelected;

  String _dateKey(DateTime value) {
    final date = DateTime(value.year, value.month, value.day);
    final sunday = date.subtract(Duration(days: date.weekday % 7));
    return '${sunday.year}-${sunday.month.toString().padLeft(2, '0')}-${sunday.day.toString().padLeft(2, '0')}';
  }

  Color _statusColor(RecordCompletionStatus status) {
    return switch (status) {
      RecordCompletionStatus.attendanceMissing => const Color(0xFFEF4444),
      RecordCompletionStatus.prayerMissing => const Color(0xFFF59E0B),
      RecordCompletionStatus.normal => AppTheme.chartAccent,
    };
  }

  Color _textColor({
    required bool selected,
    required bool selectable,
    required bool inMonth,
    required bool isSunday,
  }) {
    if (!selectable) return const Color(0xFFCBD5E1);
    if (selected) return Colors.white;
    if (!isSunday) return const Color(0xFFCBD5E1);
    return inMonth ? AppTheme.textMain : AppTheme.textSub;
  }

  @override
  Widget build(BuildContext context) {
    final firstOfMonth = DateTime(visibleMonth.year, visibleMonth.month, 1);
    final gridStart =
        firstOfMonth.subtract(Duration(days: firstOfMonth.weekday % 7));
    final days =
        List.generate(42, (index) => gridStart.add(Duration(days: index)));
    const weekdayLabels = ['일', '월', '화', '수', '목', '금', '토'];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            IconButton(
              onPressed: onPreviousMonth,
              icon: const Icon(lucide.LucideIcons.chevronLeft, size: 18),
              color: AppTheme.textSub,
              splashRadius: 20,
              tooltip: '이전 달',
            ),
            Expanded(
              child: Text(
                DateFormat('yyyy년 M월').format(visibleMonth),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.textMain,
                  fontFamily: 'Pretendard',
                ),
              ),
            ),
            IconButton(
              onPressed: onNextMonth,
              icon: const Icon(lucide.LucideIcons.chevronRight, size: 18),
              color: AppTheme.textSub,
              splashRadius: 20,
              tooltip: '다음 달',
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: weekdayLabels
              .map(
                (label) => Expanded(
                  child: Center(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: label == '일'
                            ? AppTheme.primaryViolet
                            : AppTheme.textSub.withValues(alpha: 0.55),
                        fontFamily: 'Pretendard',
                      ),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 8),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: days.length,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
          ),
          itemBuilder: (context, index) {
            final day = days[index];
            final inMonth = day.month == visibleMonth.month;
            final isSunday = day.weekday == DateTime.sunday;
            final selectable = isSelectable(day);
            final selected = DateUtils.isSameDay(day, selectedDate);
            final status = isSunday
                ? statusesByDate[_dateKey(day)] ?? RecordCompletionStatus.normal
                : RecordCompletionStatus.normal;
            final hasIssue = status != RecordCompletionStatus.normal;
            final bgColor = selected
                ? (hasIssue ? _statusColor(status) : AppTheme.primaryViolet)
                : Colors.transparent;
            final textColor = _textColor(
              selected: selected,
              selectable: selectable,
              inMonth: inMonth,
              isSunday: isSunday,
            );

            return Opacity(
              opacity: inMonth ? 1 : 0.38,
              child: InkWell(
                onTap: selectable ? () => onDateSelected(day) : null,
                borderRadius: BorderRadius.circular(12),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  decoration: BoxDecoration(
                    color: selectable ? bgColor : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Text(
                        day.day.toString(),
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              isSunday ? FontWeight.w800 : FontWeight.w600,
                          color: textColor,
                          fontFamily: 'Pretendard',
                        ),
                      ),
                      if (isSunday && hasIssue && !selected)
                        Positioned(
                          bottom: 5,
                          child: _WeekCalendarStatusDot(
                            color: _statusColor(status),
                            size: 5,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _WeekCalendarStatusDot extends StatelessWidget {
  const _WeekCalendarStatusDot({
    required this.color,
    this.size = 6,
  });

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}
