import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group.dart';

/// Selects the source group for a new weekly joint recording.
///
/// The list is intentionally kept inside a bounded viewport so the dialog
/// actions stay reachable when a department has many groups or the device is
/// short. Returning null on cancel preserves the caller's current record.
class JointGroupPickerDialog extends StatefulWidget {
  const JointGroupPickerDialog({
    super.key,
    required this.options,
    this.description = '선택한 조의 해당 주차 명단으로 출석과 기도제목을 기록합니다.',
  });

  final List<JointGroupJson> options;
  final String description;

  @override
  State<JointGroupPickerDialog> createState() => _JointGroupPickerDialogState();
}

class _JointGroupPickerDialogState extends State<JointGroupPickerDialog> {
  late final ScrollController _scrollController;
  int? _selectedIndex;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  String _displayName(JointGroupJson option) {
    final name = option['name']?.toString().trim();
    return name == null || name.isEmpty ? '이름 없는 조' : name;
  }

  @override
  Widget build(BuildContext context) {
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final listHeight = math.min(320.0, math.max(160.0, viewportHeight * 0.45));

    return AppAlertDialog(
      title: const Text('합조할 조 선택'),
      content: SizedBox(
        width: 360,
        height: listHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.description,
              style: const TextStyle(
                color: AppTheme.textSub,
                fontSize: 14,
                height: 1.5,
                fontFamily: 'Pretendard',
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: Scrollbar(
                controller: _scrollController,
                thumbVisibility: true,
                trackVisibility: true,
                child: ListView.separated(
                  controller: _scrollController,
                  padding: EdgeInsets.zero,
                  itemCount: widget.options.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, optionIndex) => RadioListTile<int>(
                    value: optionIndex,
                    // Keep compatibility with the app's Dart 3.5 Flutter floor.
                    // ignore: deprecated_member_use
                    groupValue: _selectedIndex,
                    // ignore: deprecated_member_use
                    onChanged: (value) {
                      if (value == null) return;
                      setState(() => _selectedIndex = value);
                    },
                    title: Text(_displayName(widget.options[optionIndex])),
                    activeColor: AppTheme.actionPrimary,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('joint-group-picker-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('취소'),
        ),
        FilledButton(
          key: const ValueKey('joint-group-picker-confirm'),
          onPressed: _selectedIndex == null
              ? null
              : () => Navigator.of(context).pop(
                    widget.options[_selectedIndex!],
                  ),
          child: const Text('확인'),
        ),
      ],
    );
  }
}
