import 'package:flutter/material.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/services/ai_request_exception.dart';
import '../../../../core/widgets/app_dialog.dart';

/// Owns the controller for the entire route transition, including dismissal.
class MemoPasteDialog extends StatefulWidget {
  const MemoPasteDialog({super.key, required this.analyze});

  final Future<Map<String, String>> Function(String memo) analyze;

  @override
  State<MemoPasteDialog> createState() => _MemoPasteDialogState();
}

class _MemoPasteDialogState extends State<MemoPasteDialog> {
  final _controller = TextEditingController();
  Map<String, String>? _result;
  final Set<String> _selected = {};
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _analyze() async {
    final memo = _controller.text.trim();
    if (memo.isEmpty) {
      setState(() => _error = '메모를 입력해 주세요.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await widget.analyze(memo);
      if (!mounted) return;
      final matches = Map<String, String>.fromEntries(
          result.entries.where((entry) => entry.value.trim().isNotEmpty));
      setState(() {
        _loading = false;
        if (matches.isEmpty) {
          _error = '일치하는 기도제목을 찾지 못했어요. 메모와 이름을 확인해 주세요.';
        } else {
          _result = matches;
          _selected.addAll(matches.keys);
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error is AIRequestException
            ? error.message
            : '분석하지 못했어요. 메모는 그대로 있으니 다시 시도해 주세요.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppAlertDialog(
      scrollable: true,
      backgroundColor: Colors.white,
      title: Text(_result == null ? '메모에서 불러오기' : '기도제목 확인'),
      content: SizedBox(
        width: 440,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (_loading) ...[
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            const Text('기도제목을 분석하고 있어요.'),
          ] else if (_result == null) ...[
            const Text(
                '한 줄에 “이름: 기도제목” 형식으로 쓰면 외부 전송 없이 불러옵니다. 자유로운 형식은 AI 동의와 분석이 필요해요. 적용 전 내용을 확인할 수 있어요.'),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              autofocus: true,
              minLines: 3,
              maxLines: 7,
              decoration: const InputDecoration(
                labelText: '메모',
                hintText: '예: 홍길동 — 이번 주 면접을 위해',
                alignLabelWithHint: true,
              ),
            ),
          ] else ...[
            const Text('선택한 사람의 기존 기도제목을 바꿉니다. 적용할 항목을 확인해 주세요.'),
            const SizedBox(height: 12),
            for (final entry in _result!.entries)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: AppTheme.actionPrimary,
                title: Text(entry.key),
                subtitle: Text(entry.value),
                value: _selected.contains(entry.key),
                onChanged: (value) => setState(() {
                  if (value == true) {
                    _selected.add(entry.key);
                  } else {
                    _selected.remove(entry.key);
                  }
                }),
              ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: AppTheme.error)),
          ],
        ]),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('취소')),
        if (_result != null)
          TextButton(
              onPressed: () => setState(() {
                    _result = null;
                    _selected.clear();
                    _error = null;
                  }),
              child: const Text('다시 입력')),
        if (!_loading)
          FilledButton(
            onPressed: _result == null
                ? _analyze
                : _selected.isEmpty
                    ? null
                    : () {
                        Navigator.of(context).pop(
                            Map<String, String>.fromEntries(_result!.entries
                                .where(
                                    (entry) => _selected.contains(entry.key))));
                      },
            child: Text(_result == null ? '분석하기' : '${_selected.length}명 적용하기'),
          ),
      ],
    );
  }
}
