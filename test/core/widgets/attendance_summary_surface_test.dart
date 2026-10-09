import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/widgets/attendance_summary_surface.dart';

void main() {
  testWidgets('좁은 폭 큰 글씨에서도 지표와 미제출 안내가 넘치지 않는다', (tester) async {
    final errors = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = errors.add;

    try {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 1200),
                  textScaler: TextScaler.linear(1.6),
                ),
                child: const SizedBox(
                  width: 360,
                  child: Column(
                    children: [
                      AttendanceSummarySurface(
                        title: '우리 조 출석 요약',
                        icon: Icons.bar_chart_rounded,
                        child: AttendanceSummaryMetrics(
                          items: [
                            AttendanceSummaryMetricData(
                              label: '선택 주차',
                              value: '12명',
                              icon: Icons.calendar_today_rounded,
                            ),
                            AttendanceSummaryMetricData(
                              label: '평균 출석',
                              value: '10.5명',
                              icon: Icons.people_alt_rounded,
                            ),
                            AttendanceSummaryMetricData(
                              label: '기록 주차',
                              value: '4회',
                              icon: Icons.history_rounded,
                            ),
                          ],
                        ),
                      ),
                      AttendanceSummarySurface(
                        title: '관리자 출석 요약',
                        icon: Icons.bar_chart_rounded,
                        child: AttendanceSummaryProgress(
                          title: '아직 모든 조의 출석이 입력되지 않았습니다. 긴 안내 문구도 유지합니다.',
                          label: '출석 입력 현황:',
                          value: '123 / 123456789조 완료',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    } finally {
      FlutterError.onError = previousOnError;
    }

    expect(find.text('선택 주차'), findsOneWidget);
    expect(find.text('평균 출석'), findsOneWidget);
    expect(find.text('기록 주차'), findsOneWidget);
    expect(find.textContaining('긴 안내 문구'), findsOneWidget);
    expect(find.text('출석 입력 현황:'), findsOneWidget);
    expect(errors, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
