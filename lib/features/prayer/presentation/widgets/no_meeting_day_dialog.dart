import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart' as lucide;

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';

/// Dialog content for recording why the selected week has no meeting.
///
/// The content is hosted in a bounded list so keyboard insets or a short
/// viewport cannot create an unbounded scroll chain inside the dialog route.
class NoMeetingDayDialog extends StatefulWidget {
  const NoMeetingDayDialog({super.key});

  @override
  State<NoMeetingDayDialog> createState() => _NoMeetingDayDialogState();
}

class _NoMeetingDayDialogState extends State<NoMeetingDayDialog> {
  late final TextEditingController _reasonController;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _reasonController = TextEditingController();
  }

  @override
  void dispose() {
    _reasonController.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _reasonController.text.trim();
    if (reason.isEmpty) {
      setState(() => _errorMessage = '사유를 입력해주세요.');
      return;
    }
    Navigator.of(context).pop(reason);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final availableHeight = media.size.height - media.viewInsets.bottom - 96.0;
    final maxDialogHeight = math.max(
      180.0,
      math.min(560.0, availableHeight),
    );

    return AppDialogSurface(
      padding: EdgeInsets.zero,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 48),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxDialogHeight),
        child: ListView(
          key: const ValueKey('no-meeting-dialog-scroll'),
          primary: false,
          shrinkWrap: true,
          physics: const ClampingScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.zero,
          children: [
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: AppTheme.brandWeak,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.event_busy_rounded,
                          size: 18,
                          color: Color(0xFFF97316),
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          '모임없는 날 지정',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: AppTheme.textMain,
                            fontFamily: 'Pretendard',
                            letterSpacing: -0.5,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('no-meeting-dialog-close'),
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(
                          lucide.LucideIcons.x,
                          size: 18,
                          color: AppTheme.textSub,
                        ),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '이번 주 모임이 없는 사유를 입력해주세요.',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppTheme.textSub,
                      fontFamily: 'Pretendard',
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    key: const ValueKey('no-meeting-dialog-reason'),
                    controller: _reasonController,
                    autofocus: true,
                    maxLength: 50,
                    scrollPadding: const EdgeInsets.all(20),
                    onChanged: (_) {
                      if (_errorMessage != null) {
                        setState(() => _errorMessage = null);
                      }
                    },
                    style: const TextStyle(
                      fontSize: 14,
                      fontFamily: 'Pretendard',
                      color: AppTheme.textMain,
                    ),
                    decoration: const InputDecoration(
                      hintText: '예: 부활절 연합예배, 수련회 등',
                      hintStyle: TextStyle(
                        fontSize: 13,
                        color: AppTheme.textSub,
                        fontFamily: 'Pretendard',
                      ),
                      filled: true,
                      fillColor: AppTheme.secondaryBackground,
                      contentPadding: EdgeInsets.all(14),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(12)),
                        borderSide: BorderSide(color: AppTheme.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(12)),
                        borderSide: BorderSide(color: AppTheme.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(12)),
                        borderSide: BorderSide(
                          color: Color(0xFFF97316),
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                  if (_errorMessage != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        const Icon(
                          lucide.LucideIcons.alertCircle,
                          size: 13,
                          color: AppTheme.error,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _errorMessage!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.error,
                            fontFamily: 'Pretendard',
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const ValueKey('no-meeting-dialog-cancel'),
                          onPressed: () => Navigator.of(context).pop(),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(double.infinity, 48),
                            foregroundColor: AppTheme.textSub,
                            side: const BorderSide(color: AppTheme.border),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            '취소',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              fontFamily: 'Pretendard',
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton(
                          key: const ValueKey('no-meeting-dialog-submit'),
                          onPressed: _submit,
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(double.infinity, 48),
                            backgroundColor: const Color(0xFFF97316),
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            '지정하기',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              fontFamily: 'Pretendard',
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
