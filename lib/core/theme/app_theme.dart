import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

class AppTheme {
  // Shared GROO roles: orange actions, teal completion, neutral content.
  static const Color brandSolid = Color(0xFFD2470D);
  static const Color brandPressed = Color(0xFFCA4610);
  static const Color brandWeak = Color(0xFFF6F8FA);
  static const Color brandMuted = Color(0xFFDFE6E9);
  static const Color brandInk = Color(0xFFD2470D);
  static const Color completionSurface = Color(0xFFE8F6F2);
  static const Color neutralSolid = Color(0xFF2A3038);
  static const Color neutralPressed = Color(0xFF555D6D);
  static const Color focusRing = Color(0xFF16877A);
  static const Color chartAccent = Color(0xFF16877A);
  static const Color informationAccent = Color(0xFF0284C7);

  // Remap legacy display colors without rewriting stored group history.
  static Color displayGroupColor(Color color) {
    final hsv = HSVColor.fromColor(color);
    final delta = hsv.value * hsv.saturation;
    if (delta < 0.08 || hsv.hue < 235 || hsv.hue > 295) return color;
    return (hsv.hue < 250 ? chartAccent : informationAccent)
        .withValues(alpha: color.a);
  }

  // Primary actions use the brand color; completion uses teal and content uses textMain.
  static const Color actionPrimary = brandSolid;
  static const Color selectionSurface = Color(0xFFF1F3F5);
  // Legacy name kept for source compatibility; all primary actions now use
  // the shared orange action role.
  static const Color primaryViolet = actionPrimary;
  static const Color accentViolet = selectionSurface;
  static const Color background = Color(0xFFFFFFFF);
  static const Color secondaryBackground = Color(0xFFF8FAFC);
  static const Color border = Color(0xFFE2E8F0); // v1 darker border
  static const Color borderMedium =
      Color(0xFFCBD5E1); // v1 darker medium border

  static const Color textMain = Color(0xFF1A1A1A);
  static const Color textSub = Color(0xFF64748B);
  static const Color success = Color(0xFF16877A);
  static const Color warning = Color(0xFFF59E0B);
  static const Color error = Color(0xFFEF4444);
  static const Color dialogBarrier = Color(0x660F172A);

  static const Color divider = border;
  static const Color textLight = textSub;
  static const Color primaryIndigo = primaryViolet;

  // [NEW] shadcn_ui 전역 테마 설정
  static ShadThemeData get graceNoteTheme {
    return ShadThemeData(
      brightness: Brightness.light,
      colorScheme: ShadColorScheme(
        background: background,
        foreground: textMain,
        card: background,
        cardForeground: textMain,
        popover: background,
        popoverForeground: textMain,
        primary: actionPrimary,
        primaryForeground: Colors.white,
        secondary: secondaryBackground,
        secondaryForeground: textMain,
        muted: const Color(0xFFF1F5F9),
        mutedForeground: textSub,
        accent: accentViolet,
        accentForeground: textMain,
        destructive: error,
        destructiveForeground: Colors.white,
        border: border,
        input: border,
        ring: focusRing,
        selection: actionPrimary.withValues(alpha: .2),
      ),
      // 폰트 설정: Pretendard 적용 (실패 대비)
      textTheme: ShadTextTheme(
        family: 'Pretendard',
      ),
      // 모든 컴포넌트 곡률 12px 통일
      radius: BorderRadius.circular(12),
      primaryDialogTheme: ShadDialogTheme(
        radius: BorderRadius.circular(20),
        backgroundColor: background,
        border: Border.all(color: border),
        padding: const EdgeInsets.all(24),
        gap: 12,
        constraints: const BoxConstraints(maxWidth: 520),
        titleStyle: const TextStyle(
          color: textMain,
          fontSize: 18,
          fontWeight: FontWeight.w800,
          fontFamily: 'Pretendard',
          letterSpacing: -0.4,
        ),
        descriptionStyle: const TextStyle(
          color: textSub,
          fontSize: 14,
          height: 1.5,
          fontFamily: 'Pretendard',
        ),
      ),
      alertDialogTheme: ShadDialogTheme(
        radius: BorderRadius.circular(20),
        backgroundColor: background,
        border: Border.all(color: border),
        padding: const EdgeInsets.all(24),
        gap: 12,
        constraints: const BoxConstraints(maxWidth: 520),
        titleStyle: const TextStyle(
          color: textMain,
          fontSize: 18,
          fontWeight: FontWeight.w800,
          fontFamily: 'Pretendard',
          letterSpacing: -0.4,
        ),
        descriptionStyle: const TextStyle(
          color: textSub,
          fontSize: 14,
          height: 1.5,
          fontFamily: 'Pretendard',
        ),
      ),
      calendarTheme: ShadCalendarTheme(
        gridMainAxisSpacing: 8,
        gridCrossAxisSpacing: 8,
        dayButtonTextStyle: const TextStyle(
          color: textMain,
          fontWeight: FontWeight.w800,
          fontSize: 14,
          fontFamily: 'Pretendard',
          letterSpacing: -0.5,
        ),
        selectedDayButtonTextStyle: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          fontSize: 14,
          fontFamily: 'Pretendard',
          letterSpacing: -0.5,
        ),
        weekdaysTextStyle: const TextStyle(
          color: textSub,
          fontWeight: FontWeight.w600,
          fontSize: 12,
          fontFamily: 'Pretendard',
          letterSpacing: -0.5,
        ),
      ),
    );
  }

  // 기존 Material ThemeData (호환성을 위해 유지하되 스타일 업데이트)
  static ThemeData get light {
    return ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: background,
      primaryColor: actionPrimary,
      colorScheme: ColorScheme.fromSeed(
        seedColor: neutralSolid,
        primary: actionPrimary,
        surface: background,
        onSurface: textMain,
        error: error,
      ),
      // Material 텍스트 테마 초정밀 교정 (Pretendard 로컬 폰트 강제)
      textTheme: const TextTheme(
        displayLarge: TextStyle(
            fontWeight: FontWeight.bold,
            color: textMain,
            letterSpacing: -0.5,
            fontFamily: 'Pretendard'),
        titleLarge: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: textMain,
            letterSpacing: -0.5,
            fontFamily: 'Pretendard'),
        bodyLarge: TextStyle(
            fontSize: 14,
            color: textMain,
            height: 1.5,
            letterSpacing: -0.5,
            fontFamily: 'Pretendard'), // 이름 등
        bodyMedium: TextStyle(
            fontSize: 13,
            color: textSub,
            height: 1.4,
            letterSpacing: -0.5,
            fontFamily: 'Pretendard'), // 보조텍스트
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        elevation: 0,
        centerTitle: true,
        scrolledUnderElevation: 0,
        toolbarHeight: 52,
        titleTextStyle: TextStyle(
          color: textMain,
          fontSize: 16, // v0 정밀 축소
          fontWeight: FontWeight.w700, // Bold(700)
          fontFamily: 'Pretendard',
          letterSpacing: -0.5,
        ),
        iconTheme: IconThemeData(color: textMain, size: 22),
        shape: Border(
          bottom:
              BorderSide(color: border, width: 1), // [STYLE] 전역 앱바 하단 구분선 추가
        ),
      ),
      cardTheme: CardThemeData(
        color: background,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: borderMedium, width: 1),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        barrierColor: dialogBarrier,
        elevation: 12,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: border),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        titleTextStyle: const TextStyle(
          color: textMain,
          fontSize: 18,
          fontWeight: FontWeight.w800,
          fontFamily: 'Pretendard',
          letterSpacing: -0.4,
        ),
        contentTextStyle: const TextStyle(
          color: textSub,
          fontSize: 14,
          height: 1.5,
          fontFamily: 'Pretendard',
        ),
        actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        modalBackgroundColor: background,
        elevation: 12,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        clipBehavior: Clip.antiAlias,
        showDragHandle: true,
        dragHandleColor: borderMedium,
        dragHandleSize: Size(36, 4),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: background,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: border),
        ),
        textStyle: const TextStyle(
          color: textMain,
          fontSize: 14,
          fontFamily: 'Pretendard',
        ),
        position: PopupMenuPosition.under,
      ),
      datePickerTheme: DatePickerThemeData(
        backgroundColor: background,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: border),
        ),
        headerBackgroundColor: background,
        headerForegroundColor: textMain,
        headerHeadlineStyle: const TextStyle(
          color: textMain,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          fontFamily: 'Pretendard',
          letterSpacing: -0.5,
        ),
        headerHelpStyle: const TextStyle(
          color: textSub,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          fontFamily: 'Pretendard',
        ),
        weekdayStyle: const TextStyle(
          color: textSub,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          fontFamily: 'Pretendard',
        ),
        dayStyle: const TextStyle(
          color: textMain,
          fontSize: 14,
          fontWeight: FontWeight.w600,
          fontFamily: 'Pretendard',
        ),
        yearStyle: const TextStyle(
          color: textMain,
          fontSize: 14,
          fontWeight: FontWeight.w700,
          fontFamily: 'Pretendard',
        ),
        dayForegroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return textSub.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) return Colors.white;
          return textMain;
        }),
        dayBackgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return actionPrimary;
          return Colors.transparent;
        }),
        todayForegroundColor: const WidgetStatePropertyAll(actionPrimary),
        todayBorder: const BorderSide(color: actionPrimary),
        cancelButtonStyle: TextButton.styleFrom(
          foregroundColor: textSub,
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            fontFamily: 'Pretendard',
          ),
        ),
        confirmButtonStyle: TextButton.styleFrom(
          foregroundColor: actionPrimary,
          textStyle: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            fontFamily: 'Pretendard',
          ),
        ),
      ),
      timePickerTheme: TimePickerThemeData(
        backgroundColor: background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: border),
        ),
        hourMinuteColor: selectionSurface,
        hourMinuteTextColor: textMain,
        dialHandColor: actionPrimary,
        dialBackgroundColor: selectionSurface,
        entryModeIconColor: actionPrimary,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: neutralSolid,
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w600,
          fontFamily: 'Pretendard',
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        behavior: SnackBarBehavior.floating,
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: actionPrimary,
          foregroundColor: Colors.white,
          minimumSize: const Size(64, 44),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              fontFamily: 'Pretendard'),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: actionPrimary,
          foregroundColor: Colors.white,
          elevation: 0,
          minimumSize: const Size(double.infinity, 52),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.2,
              fontFamily: 'Pretendard'),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: secondaryBackground,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: focusRing, width: 2),
        ),
        hintStyle: const TextStyle(
            color: textSub, fontSize: 14, fontFamily: 'Pretendard'),
      ),
    );
  }
}
