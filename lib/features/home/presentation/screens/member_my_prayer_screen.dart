import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:intl/intl.dart';
import 'package:grace_note/core/widgets/shadcn_spinner.dart';

class MemberMyPrayerScreen extends ConsumerWidget {
  const MemberMyPrayerScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(ownPrayerHistoryProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: embedded
          ? null
          : AppBar(
              title: const Text('기도 히스토리',
                  style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 20,
                      color: AppTheme.textMain)),
              centerTitle: true,
              backgroundColor: Colors.white,
              elevation: 0,
            ),
      body: history.isLoading && !history.hasValue
          ? const Center(child: ShadcnSpinner())
          : RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(ownPrayerHistoryProvider);
                await ref.read(ownPrayerHistoryProvider.future);
              },
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 40),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('함께 나눈 기도',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: AppTheme.textMain)),
                    const SizedBox(height: 8),
                    const Text('조장이 기록한 내 기도제목을 주차별로 확인해요.',
                        style:
                            TextStyle(fontSize: 14, color: AppTheme.textSub)),
                    const SizedBox(height: 32),
                    _buildTimelineSection(ref),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildTimelineSection(WidgetRef ref) {
    final historyAsync = ref.watch(ownPrayerHistoryProvider);
    return historyAsync.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: false,
      skipError: false,
      data: (history) {
        if (history.isEmpty) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Text('아직 기록된 기도제목이 없습니다.',
                  style: TextStyle(color: AppTheme.textSub)),
            ),
          );
        }

        return ListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: history.length,
          itemBuilder: (context, index) {
            final item = history[index];
            final weekInfo = item['weeks'] as Map<String, dynamic>?;
            if (weekInfo == null) return const SizedBox.shrink();

            final date = DateTime.parse(weekInfo['week_date']);
            final content = (item['content'] ?? '').toString();
            final isLast = index == history.length - 1;

            return Stack(
              children: [
                // Timeline line (Vertical line connecting items)
                if (!isLast)
                  Positioned(
                    left: 9, // dot width(12)/2 + 3 (approx center)
                    top: 24,
                    bottom: 0,
                    child: Container(
                      width: 2,
                      color: AppTheme.divider.withValues(alpha: 0.5),
                    ),
                  ),
                // Item Content
                Padding(
                  padding: const EdgeInsets.only(bottom: 40),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Status Dot
                      Container(
                        width: 12,
                        height: 12,
                        margin: const EdgeInsets.only(top: 4, left: 4),
                        decoration: BoxDecoration(
                          color: index == 0
                              ? AppTheme.chartAccent
                              : AppTheme.divider,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 2),
                          boxShadow: index == 0
                              ? [
                                  BoxShadow(
                                      color: AppTheme.chartAccent
                                          .withValues(alpha: 0.3),
                                      blurRadius: 4,
                                      spreadRadius: 1)
                                ]
                              : null,
                        ),
                      ),
                      const SizedBox(width: 24),
                      // Text Content
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  DateFormat('yyyy. M. d.').format(date),
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w800,
                                      color: index == 0
                                          ? AppTheme.chartAccent
                                          : AppTheme.textSub),
                                ),
                                if (item['recorded_group_name'] != null) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppTheme.chartAccent
                                          .withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                          color: AppTheme.chartAccent
                                              .withValues(alpha: 0.2)),
                                    ),
                                    child: Text(
                                      '${item['recorded_group_name']} 조',
                                      style: const TextStyle(
                                        color: AppTheme.chartAccent,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 12),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                    color: AppTheme.divider
                                        .withValues(alpha: 0.5)),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.02),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Text(
                                content,
                                style: const TextStyle(
                                  fontSize: 15,
                                  height:
                                      1.5, // Reduced slightly for web stability
                                  color: AppTheme.textMain,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
      loading: () => const Center(child: ShadcnSpinner()),
      error: (e, s) => Center(child: Text('히스토리 로딩 실패: $e')),
    );
  }
}
