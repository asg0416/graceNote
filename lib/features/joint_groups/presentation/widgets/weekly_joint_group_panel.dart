import 'package:flutter/material.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../attendance/presentation/widgets/prayer_record_card.dart';

import '../../domain/weekly_joint_group.dart';

/// Standalone UI for an explicit one-week cross-group recording flow.
///
/// The parent screen decides how to obtain the agreement and roster. This
/// widget only emits a draft to the dedicated gateway callback.
class WeeklyJointGroupPanel extends StatefulWidget {
  const WeeklyJointGroupPanel({
    super.key,
    required this.actingGroupName,
    required this.sourceGroupName,
    required this.weekDate,
    required this.roster,
    this.jointGroup,
    this.canCreate = false,
    this.canSubmit = false,
    this.isBusy = false,
    this.onCreate,
    this.onSubmit,
    this.errorText,
    this.editorOnly = false,
    this.onDraftChanged,
  });

  final String actingGroupName;
  final String sourceGroupName;
  final DateTime weekDate;
  final List<WeeklyJointRosterMember> roster;
  final WeeklyJointGroup? jointGroup;
  final bool canCreate;
  final bool canSubmit;
  final bool isBusy;
  final Future<void> Function()? onCreate;
  final Future<void> Function(WeeklyJointGroupRecordDraft draft)? onSubmit;
  final String? errorText;
  final bool editorOnly;
  final ValueChanged<List<WeeklyJointRosterMember>>? onDraftChanged;

  @override
  State<WeeklyJointGroupPanel> createState() => _WeeklyJointGroupPanelState();
}

class _WeeklyJointGroupPanelState extends State<WeeklyJointGroupPanel> {
  final _attendanceStatuses = <String, String>{};
  final _prayerControllers = <String, TextEditingController>{};
  String _prayerStatus = 'published';
  String? _localError;
  bool _localBusy = false;

  @override
  void initState() {
    super.initState();
    _syncRoster();
  }

  @override
  void didUpdateWidget(covariant WeeklyJointGroupPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncRoster(previousRoster: oldWidget.roster);
  }

  void _syncRoster({List<WeeklyJointRosterMember> previousRoster = const []}) {
    final previousByMembership = {
      for (final member in previousRoster) member.membershipId: member,
    };
    final ids = widget.roster.map((member) => member.membershipId).toSet();
    for (final id in _prayerControllers.keys.toList()) {
      if (!ids.contains(id)) {
        _prayerControllers.remove(id)?.dispose();
        _attendanceStatuses.remove(id);
      }
    }
    for (final member in widget.roster) {
      final membershipId = member.membershipId;
      final incomingStatus = _normaliseAttendanceStatus(
        member.attendanceStatus,
      );
      final previous = previousByMembership[membershipId];
      final existingStatus = _attendanceStatuses[membershipId];
      if (existingStatus == null ||
          previous == null ||
          existingStatus ==
              _normaliseAttendanceStatus(previous.attendanceStatus)) {
        _attendanceStatuses[membershipId] = incomingStatus;
      }

      final controller = _prayerControllers[membershipId];
      if (controller == null) {
        _prayerControllers[membershipId] =
            TextEditingController(text: member.prayerContent);
      } else if (previous == null ||
          controller.text == previous.prayerContent) {
        // A refresh should expose B's edits unless A has unsaved local text.
        controller.text = member.prayerContent;
      }
    }
  }

  String _normaliseAttendanceStatus(String status) {
    return jointAttendanceStatuses.contains(status) ? status : 'absent';
  }

  @override
  void dispose() {
    for (final controller in _prayerControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _createJointGroup() async {
    final callback = widget.onCreate;
    if (callback == null || widget.isBusy || _localBusy) return;
    setState(() {
      _localBusy = true;
      _localError = null;
    });
    try {
      await callback();
    } catch (error) {
      if (mounted) setState(() => _localError = error.toString());
    } finally {
      if (mounted) setState(() => _localBusy = false);
    }
  }

  Future<void> _submit() async {
    final jointGroup = widget.jointGroup;
    final callback = widget.onSubmit;
    if (jointGroup == null || callback == null || widget.isBusy || _localBusy) {
      return;
    }

    final members = widget.roster
        .map(
          (member) => member.copyWith(
            attendanceStatus: _attendanceStatuses[member.membershipId],
            prayerContent: _prayerControllers[member.membershipId]?.text ?? '',
          ),
        )
        .toList(growable: false);
    final draft = WeeklyJointGroupRecordDraft(
      jointGroup: jointGroup,
      members: members,
      prayerStatus: _prayerStatus,
    );

    setState(() {
      _localBusy = true;
      _localError = null;
    });
    try {
      await callback(draft);
    } catch (error) {
      if (mounted) setState(() => _localError = error.toString());
    } finally {
      if (mounted) setState(() => _localBusy = false);
    }
  }

  List<WeeklyJointRosterMember> _currentRoster() => widget.roster
      .map((member) => member.copyWith(
          attendanceStatus: _attendanceStatuses[member.membershipId],
          prayerContent: _prayerControllers[member.membershipId]?.text))
      .toList();

  Future<void> _openEditor() async {
    if (widget.jointGroup == null) {
      await _createJointGroup();
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && widget.jointGroup != null) await _openEditor();
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => WeeklyJointGroupPanel(
        actingGroupName: widget.actingGroupName,
        sourceGroupName: widget.sourceGroupName,
        weekDate: widget.weekDate,
        roster: _currentRoster(),
        jointGroup: widget.jointGroup,
        canSubmit: widget.canSubmit,
        onSubmit: widget.onSubmit,
        editorOnly: true,
        onDraftChanged: (members) {
          if (!mounted) return;
          setState(() {
            for (final member in members) {
              _attendanceStatuses[member.membershipId] =
                  member.attendanceStatus;
              _prayerControllers[member.membershipId]?.text =
                  member.prayerContent;
            }
          });
        },
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = widget.isBusy || _localBusy;
    final error = widget.errorText ?? _localError;
    final joint = widget.jointGroup;
    if (widget.editorOnly && joint != null) {
      return PopScope(
        onPopInvokedWithResult: (didPop, result) {
          if (didPop) widget.onDraftChanged?.call(_currentRoster());
        },
        child: Scaffold(
          backgroundColor: Colors.white,
          appBar: AppBar(
              title: Text(widget.sourceGroupName),
              backgroundColor: Colors.white,
              surfaceTintColor: Colors.transparent),
          body: SafeArea(
              child: SingleChildScrollView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child:
                      _buildRecordState(context, theme, busy, error, joint))),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Material(
          color: AppTheme.brandWeak,
          borderRadius: BorderRadius.circular(12),
          child: ListTile(
            key: const ValueKey('weekly-joint-toggle'),
            leading: const Icon(Icons.groups_outlined,
                color: AppTheme.brandInk, size: 22),
            title: Text(
                joint == null
                    ? '다른 조 함께 기록'
                    : '${widget.sourceGroupName} 함께 기록',
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            subtitle: Text(
                joint == null
                    ? '조장이 없는 조의 이번 주 기록을 도와요'
                    : _formatDate(widget.weekDate),
                style: const TextStyle(fontSize: 12, color: AppTheme.textSub)),
            trailing: const Icon(Icons.chevron_right, size: 20),
            onTap: busy || (joint == null && !widget.canCreate)
                ? null
                : _openEditor,
          )),
      if (error != null) _errorMessage(error),
    ]);
  }

  Widget _buildRecordState(
    BuildContext context,
    ThemeData theme,
    bool busy,
    String? error,
    WeeklyJointGroup jointGroup,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(_formatDate(widget.weekDate), style: theme.textTheme.titleSmall),
        const SizedBox(height: 8),
        const Text('이 조의 출석과 기도제목을 함께 기록해요. 원래 조장도 확인하고 수정할 수 있어요.',
            style: TextStyle(fontSize: 13, color: AppTheme.textSub)),
        const SizedBox(height: 16),
        if (widget.roster.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('합조 대상 조의 해당 주차 명단이 없습니다.'),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: widget.roster.length,
            separatorBuilder: (_, __) => const SizedBox(height: 16),
            itemBuilder: (context, index) {
              final member = widget.roster[index];
              return _buildRosterMember(context, theme, member);
            },
          ),
        const SizedBox(height: 20),
        if (error != null) _errorMessage(error),
        Row(children: [
          Expanded(
              child: OutlinedButton(
                  onPressed:
                      widget.canSubmit && !busy && widget.roster.isNotEmpty
                          ? () async {
                              _prayerStatus = 'draft';
                              await _submit();
                            }
                          : null,
                  style:
                      OutlinedButton.styleFrom(minimumSize: const Size(0, 50)),
                  child: const Text('임시 저장'))),
          const SizedBox(width: 12),
          Expanded(
              flex: 2,
              child: FilledButton(
                  onPressed:
                      widget.canSubmit && !busy && widget.roster.isNotEmpty
                          ? () async {
                              _prayerStatus = 'published';
                              await _submit();
                            }
                          : null,
                  style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.actionPrimary,
                      minimumSize: const Size(0, 50)),
                  child: Text(busy ? '저장 중...' : '최종 등록하기'))),
        ]),
      ],
    );
  }

  Widget _buildRosterMember(
    BuildContext context,
    ThemeData theme,
    WeeklyJointRosterMember member,
  ) {
    final status = _attendanceStatuses[member.membershipId] ?? 'absent';
    final busy = widget.isBusy || _localBusy || !widget.canSubmit;
    const labels = {
      'present': '참석',
      'absent': '미참석',
      'late': '지각',
      'excused': '사유 결석'
    };
    return PrayerRecordCard(
      name: member.displayName,
      isPresent: status == 'present',
      controller: _prayerControllers[member.membershipId],
      inputKey: ValueKey('weekly-joint-prayer-${member.membershipId}'),
      readOnly: busy,
      trailing: Text(_roleLabel(member.role), style: theme.textTheme.bodySmall),
      statusControl: PopupMenuButton<String>(
        key: ValueKey('weekly-joint-present-${member.membershipId}'),
        enabled: !busy,
        tooltip: '출석 상태 변경',
        initialValue: status,
        onSelected: (value) =>
            setState(() => _attendanceStatuses[member.membershipId] = value),
        itemBuilder: (_) => labels.entries
            .map((entry) =>
                PopupMenuItem(value: entry.key, child: Text(entry.value)))
            .toList(),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
              color: status == 'present'
                  ? AppTheme.completionSurface
                  : AppTheme.selectionSurface,
              borderRadius: BorderRadius.circular(6)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(labels[status]!,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: status == 'present'
                        ? AppTheme.chartAccent
                        : AppTheme.textMain)),
            const Icon(Icons.expand_more, size: 14),
          ]),
        ),
      ),
    );
  }

  Widget _errorMessage(String error) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        error,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    );
  }
}

String _roleLabel(String role) {
  switch (role) {
    case 'leader':
      return '조장';
    case 'teacher':
      return '교사';
    case 'assistant':
      return '부조장';
    default:
      return '성도';
  }
}

String _formatDate(DateTime date) {
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}.$month.$day 주간';
}
