import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/utils/snack_bar_util.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';

import '../../domain/personal_devotion.dart';
import '../providers/personal_devotion_providers.dart';
import '../widgets/personal_prayer_mark_button.dart';

class PersonalDevotionScreen extends ConsumerStatefulWidget {
  const PersonalDevotionScreen({super.key, this.embedded = false});
  final bool embedded;

  @override
  ConsumerState<PersonalDevotionScreen> createState() =>
      _PersonalDevotionScreenState();
}

enum _DevotionFilter { prayer, sermonNote }

class _PersonalDevotionScreenState
    extends ConsumerState<PersonalDevotionScreen> {
  _DevotionFilter _filter = _DevotionFilter.prayer;
  bool _isSaving = false;
  final Set<String> _busyDeleteIds = <String>{};

  @override
  Widget build(BuildContext context) {
    final devotionsAsync = ref.watch(personalDevotionsProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: widget.embedded ? null : AppBar(title: const Text('개인 기록')),
      body: RefreshIndicator(
        color: AppTheme.chartAccent,
        onRefresh: () => ref.refresh(personalDevotionsProvider.future),
        child: devotionsAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (error, _) => _ErrorState(
            onRetry: () => ref.invalidate(personalDevotionsProvider),
          ),
          data: (devotions) => _buildContent(context, devotions),
        ),
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    List<PersonalDevotion> devotions,
  ) {
    final filtered = devotions.where((devotion) {
      return switch (_filter) {
        _DevotionFilter.prayer => devotion.kind == PersonalDevotionKind.prayer,
        _DevotionFilter.sermonNote =>
          devotion.kind == PersonalDevotionKind.sermonNote,
      };
    }).toList(growable: false);

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(
        parent: BouncingScrollPhysics(),
      ),
      slivers: [
        SliverToBoxAdapter(child: _buildIntroCard()),
        SliverToBoxAdapter(child: _buildFilterBar(devotions)),
        SliverToBoxAdapter(child: _buildCreateActions()),
        if (filtered.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: _EmptyState(filter: _filter),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
            sliver: SliverList.builder(
              itemCount: filtered.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _DevotionCard(
                  devotion: filtered[index],
                  isDeleting: _busyDeleteIds.contains(filtered[index].id),
                  onEdit: () => _openEditor(devotion: filtered[index]),
                  onDelete: () => _confirmDelete(filtered[index]),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildIntroCard() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
        decoration: BoxDecoration(
          color: AppTheme.completionSurface,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 18,
              offset: const Offset(0, 7),
            ),
          ],
        ),
        child: const Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.lock_outline_rounded,
              color: AppTheme.textSub,
              size: 21,
            ),
            SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '나만 보는 기록',
                    style: TextStyle(
                      color: AppTheme.textMain,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      fontFamily: 'Pretendard',
                    ),
                  ),
                  SizedBox(height: 5),
                  Text(
                    '기도와 예배 기록은 나만 볼 수 있어요.',
                    style: TextStyle(
                      color: AppTheme.textSub,
                      fontSize: 12,
                      height: 1.45,
                      fontWeight: FontWeight.w600,
                      fontFamily: 'Pretendard',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(List<PersonalDevotion> devotions) {
    final prayerCount = devotions
        .where((devotion) => devotion.kind == PersonalDevotionKind.prayer)
        .length;
    final sermonCount = devotions
        .where((devotion) => devotion.kind == PersonalDevotionKind.sermonNote)
        .length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 18),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _FilterChip(
              label: '기도 $prayerCount',
              selected: _filter == _DevotionFilter.prayer,
              selectedColor: AppTheme.chartAccent,
              selectedSurface: AppTheme.completionSurface,
              onSelected: () =>
                  setState(() => _filter = _DevotionFilter.prayer),
            ),
            const SizedBox(width: 8),
            _FilterChip(
              label: '예배 $sermonCount',
              selected: _filter == _DevotionFilter.sermonNote,
              selectedColor: AppTheme.informationAccent,
              selectedSurface:
                  AppTheme.informationAccent.withValues(alpha: 0.09),
              onSelected: () =>
                  setState(() => _filter = _DevotionFilter.sermonNote),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCreateActions() {
    final kind = switch (_filter) {
      _DevotionFilter.prayer => PersonalDevotionKind.prayer,
      _DevotionFilter.sermonNote => PersonalDevotionKind.sermonNote,
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      child: SizedBox(
        width: double.infinity,
        child: _CreateActionButton(
          kind: kind,
          onPressed: _isSaving ? null : () => _openEditor(kind: kind),
        ),
      ),
    );
  }

  Future<void> _openEditor({
    PersonalDevotion? devotion,
    PersonalDevotionKind? kind,
  }) async {
    if (_isSaving) return;
    final initialKind = devotion?.kind ?? kind ?? PersonalDevotionKind.prayer;
    final draft = await showModalBottomSheet<PersonalDevotionDraft>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => PersonalDevotionEditorSheet(
        initial: devotion,
        initialKind: initialKind,
      ),
    );
    if (draft == null || !mounted || _isSaving) return;

    setState(() => _isSaving = true);
    try {
      final repository = ref.read(personalDevotionRepositoryProvider);
      if (devotion == null) {
        await repository.createDevotion(draft);
      } else {
        await repository.updateDevotion(id: devotion.id, draft: draft);
      }

      ref.invalidate(personalDevotionsProvider);
      try {
        await ref.read(personalDevotionsProvider.future);
      } catch (_) {
        // The write succeeded. A later pull-to-refresh can recover a failed
        // read without telling the member that the record was lost.
      }
      if (!mounted) return;
      SnackBarUtil.showSnackBar(
        context,
        message: devotion == null ? '개인 기록을 저장했어요.' : '개인 기록을 수정했어요.',
      );
    } catch (error) {
      if (!mounted) return;
      SnackBarUtil.showSnackBar(
        context,
        message: '개인 기록을 저장하지 못했어요. 다시 시도해 주세요.',
        isError: true,
        technicalDetails: error.toString(),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _confirmDelete(PersonalDevotion devotion) async {
    if (_busyDeleteIds.contains(devotion.id)) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppAlertDialog(
        title: const Text('기록을 삭제할까요?'),
        content: const Text('삭제한 개인 기록은 다시 복구할 수 없습니다.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.error,
              foregroundColor: Colors.white,
            ),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyDeleteIds.add(devotion.id));
    try {
      await ref
          .read(personalDevotionRepositoryProvider)
          .deleteDevotion(devotion.id);
      ref.invalidate(personalDevotionsProvider);
      try {
        await ref.read(personalDevotionsProvider.future);
      } catch (_) {
        // Keep the successful delete result and allow a later refresh.
      }
      if (!mounted) return;
      SnackBarUtil.showSnackBar(context, message: '개인 기록을 삭제했어요.');
    } catch (error) {
      if (!mounted) return;
      SnackBarUtil.showSnackBar(
        context,
        message: '개인 기록을 삭제하지 못했어요. 다시 시도해 주세요.',
        isError: true,
        technicalDetails: error.toString(),
      );
    } finally {
      if (mounted) setState(() => _busyDeleteIds.remove(devotion.id));
    }
  }
}

class PersonalDevotionEditorSheet extends StatefulWidget {
  const PersonalDevotionEditorSheet({
    super.key,
    this.initial,
    this.initialKind,
  });

  final PersonalDevotion? initial;
  final PersonalDevotionKind? initialKind;

  @override
  State<PersonalDevotionEditorSheet> createState() =>
      _PersonalDevotionEditorSheetState();
}

class _PersonalDevotionEditorSheetState
    extends State<PersonalDevotionEditorSheet> {
  late final TextEditingController _titleController;
  late final TextEditingController _bodyController;
  late PersonalDevotionKind _kind;
  late DateTime _entryDate;
  bool _submitted = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.initial?.title ?? '');
    _bodyController = TextEditingController(text: widget.initial?.body ?? '');
    _kind = widget.initial?.kind ??
        widget.initialKind ??
        PersonalDevotionKind.prayer;
    final initialDate = widget.initial?.entryDate;
    _entryDate = initialDate == null
        ? DateTime.now()
        : DateTime(initialDate.year, initialDate.month, initialDate.day);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final isPrayer = _kind == PersonalDevotionKind.prayer;
    final kindLabel = isPrayer ? '기도' : '예배';
    final kindColor =
        isPrayer ? AppTheme.chartAccent : AppTheme.informationAccent;
    final kindSurface = isPrayer
        ? AppTheme.completionSurface
        : AppTheme.informationAccent.withValues(alpha: 0.08);
    final editorTitle = widget.initial == null
        ? (isPrayer ? '기도 쓰기' : '예배 기록하기')
        : (isPrayer ? '기도 기록 수정' : '예배 기록 수정');
    return Material(
      color: Colors.white,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 16 + bottomInset),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.borderMedium,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      editorTitle,
                      style: const TextStyle(
                        color: AppTheme.textMain,
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        fontFamily: 'Pretendard',
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '닫기',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: kindSurface,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    Icon(
                      isPrayer
                          ? Icons.volunteer_activism_rounded
                          : Icons.menu_book_rounded,
                      color: kindColor,
                      size: 19,
                    ),
                    const SizedBox(width: 9),
                    Text(
                      '$kindLabel 기록',
                      style: TextStyle(
                        color: kindColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        fontFamily: 'Pretendard',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _titleController,
                maxLength: 120,
                textInputAction: TextInputAction.next,
                decoration: _inputDecoration(
                  '제목',
                  isPrayer ? '예: 오늘 감사한 일' : '예: 주일 예배',
                ),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: _bodyController,
                maxLength: 20000,
                minLines: 6,
                maxLines: 10,
                textInputAction: TextInputAction.newline,
                decoration: _inputDecoration(
                  '내용',
                  isPrayer
                      ? '기도할 내용을 자유롭게 적어 보세요.'
                      : '말씀 본문, 설교 내용과 마음에 남은 생각을 적어 보세요.',
                ),
              ),
              const SizedBox(height: 4),
              _DateField(
                date: _entryDate,
                onTap: _pickDate,
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: const TextStyle(
                    color: AppTheme.error,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Pretendard',
                  ),
                ),
              ],
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton.icon(
                  onPressed: _submitted ? null : _submit,
                  icon: const Icon(Icons.check_rounded),
                  label: Text(widget.initial == null ? '저장하기' : '수정하기'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.actionPrimary,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor:
                        AppTheme.actionPrimary.withValues(alpha: 0.45),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    textStyle: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      fontFamily: 'Pretendard',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(String label, String hint) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      alignLabelWithHint: label == '내용',
      filled: true,
      fillColor: AppTheme.secondaryBackground,
      counterStyle: const TextStyle(
        color: AppTheme.textSub,
        fontSize: 11,
        fontFamily: 'Pretendard',
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: AppTheme.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: AppTheme.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: AppTheme.focusRing, width: 2),
      ),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _entryDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: '기록 날짜 선택',
      cancelText: '취소',
      confirmText: '선택',
    );
    if (picked == null || !mounted) return;
    setState(
        () => _entryDate = DateTime(picked.year, picked.month, picked.day));
  }

  void _submit() {
    final draft = PersonalDevotionDraft(
      kind: _kind,
      title: _titleController.text,
      body: _bodyController.text,
      entryDate: _entryDate,
    );
    final validationMessage = draft.validationMessage;
    if (validationMessage != null) {
      setState(() => _errorMessage = validationMessage);
      return;
    }
    setState(() => _submitted = true);
    Navigator.pop(context, draft);
  }
}

class _CreateActionButton extends StatelessWidget {
  const _CreateActionButton({
    required this.kind,
    required this.onPressed,
  });

  final PersonalDevotionKind kind;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final isPrayer = kind == PersonalDevotionKind.prayer;
    final label = isPrayer ? '기도 쓰기' : '예배 기록하기';
    final icon =
        isPrayer ? Icons.volunteer_activism_rounded : Icons.menu_book_rounded;

    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text(label),
      style: FilledButton.styleFrom(
        backgroundColor: AppTheme.actionPrimary,
        foregroundColor: Colors.white,
        minimumSize: const Size.fromHeight(50),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(15),
        ),
        textStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w800,
          fontFamily: 'Pretendard',
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.selectedColor,
    required this.selectedSurface,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final Color selectedColor;
  final Color selectedSurface;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onSelected,
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? selectedSurface : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? selectedColor : AppTheme.border,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: selectedColor.withValues(alpha: 0.10),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? selectedColor : AppTheme.textSub,
              fontSize: 12,
              fontWeight: FontWeight.w800,
              fontFamily: 'Pretendard',
            ),
          ),
        ),
      ),
    );
  }
}

class _DevotionCard extends StatelessWidget {
  const _DevotionCard({
    required this.devotion,
    required this.isDeleting,
    required this.onEdit,
    required this.onDelete,
  });

  final PersonalDevotion devotion;
  final bool isDeleting;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isPrayer = devotion.kind == PersonalDevotionKind.prayer;
    final kindColor =
        isPrayer ? AppTheme.chartAccent : AppTheme.informationAccent;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: isDeleting ? null : onEdit,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.fromLTRB(17, 16, 12, 15),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppTheme.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.035),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: kindColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      isPrayer
                          ? Icons.volunteer_activism_rounded
                          : Icons.menu_book_rounded,
                      color: kindColor,
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      devotion.kind.label,
                      style: TextStyle(
                        color: kindColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        fontFamily: 'Pretendard',
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '수정',
                    onPressed: isDeleting ? null : onEdit,
                    icon: const Icon(Icons.edit_outlined, size: 19),
                    color: AppTheme.textSub,
                    constraints:
                        const BoxConstraints(minWidth: 40, minHeight: 40),
                    padding: EdgeInsets.zero,
                  ),
                  IconButton(
                    tooltip: '삭제',
                    onPressed: isDeleting ? null : onDelete,
                    icon: isDeleting
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.delete_outline_rounded, size: 20),
                    color: AppTheme.textSub,
                    constraints:
                        const BoxConstraints(minWidth: 40, minHeight: 40),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
              const SizedBox(height: 11),
              Text(
                devotion.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppTheme.textMain,
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  height: 1.3,
                  fontFamily: 'Pretendard',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                devotion.body,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppTheme.textSub,
                  fontSize: 13,
                  height: 1.55,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'Pretendard',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(
                    Icons.calendar_today_outlined,
                    size: 14,
                    color: AppTheme.textSub,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    DateFormat('yyyy. M. d.').format(devotion.entryDate),
                    style: const TextStyle(
                      color: AppTheme.textSub,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      fontFamily: 'Pretendard',
                    ),
                  ),
                ],
              ),
              if (isPrayer) ...[
                const SizedBox(height: 13),
                PersonalPrayerMarkButton(
                  devotionId: devotion.id,
                  compact: true,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField({required this.date, required this.onTap});

  final DateTime date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.secondaryBackground,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.border),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.event_outlined,
              size: 19,
              color: AppTheme.textSub,
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                '기록 날짜',
                style: TextStyle(
                  color: AppTheme.textSub,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'Pretendard',
                ),
              ),
            ),
            Text(
              DateFormat('yyyy. M. d.').format(date),
              style: const TextStyle(
                color: AppTheme.textMain,
                fontSize: 13,
                fontWeight: FontWeight.w800,
                fontFamily: 'Pretendard',
              ),
            ),
            const SizedBox(width: 4),
            const Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: AppTheme.textSub,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.filter});

  final _DevotionFilter filter;

  @override
  Widget build(BuildContext context) {
    final message = switch (filter) {
      _DevotionFilter.prayer => '아직 남긴 기도 기록이 없습니다.',
      _DevotionFilter.sermonNote => '아직 남긴 예배 기록이 없습니다.',
    };
    final hint = switch (filter) {
      _DevotionFilter.prayer => '감사한 일이나 기도할 내용을 적어 보세요.',
      _DevotionFilter.sermonNote => '말씀이나 예배에서 기억할 내용을 적어 보세요.',
    };
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(30, 16, 30, 80),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppTheme.completionSurface,
                borderRadius: BorderRadius.circular(22),
              ),
              child: const Icon(
                Icons.auto_stories_outlined,
                size: 34,
                color: AppTheme.chartAccent,
              ),
            ),
            const SizedBox(height: 17),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppTheme.textMain,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                fontFamily: 'Pretendard',
              ),
            ),
            const SizedBox(height: 8),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppTheme.textSub,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFamily: 'Pretendard',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              color: AppTheme.textSub,
              size: 40,
            ),
            const SizedBox(height: 14),
            const Text(
              '개인 기록을 불러오지 못했어요.',
              style: TextStyle(
                color: AppTheme.textMain,
                fontWeight: FontWeight.w800,
                fontFamily: 'Pretendard',
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: onRetry,
              child: const Text('다시 시도'),
            ),
          ],
        ),
      ),
    );
  }
}
