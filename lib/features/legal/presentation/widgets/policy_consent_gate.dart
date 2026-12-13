import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/providers/data_providers.dart';

final policyConsentStateProvider =
    FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  ref.watch(authStateProvider);
  final policy = jsonDecode(
          await rootBundle.loadString('assets/legal/service-policy.json'))
      as Map<String, dynamic>;
  final client = Supabase.instance.client;
  final user = client.auth.currentUser;
  if (user == null) return {'policy': policy, 'accepted': false};
  final consent = await client
      .from('user_policy_consents')
      .select(
          'policy_version,age_confirmed,terms_accepted,privacy_accepted,sensitive_accepted,ai_accepted')
      .eq('user_id', user.id)
      .order('recorded_at', ascending: false)
      .limit(1)
      .maybeSingle();
  return {
    'policy': policy,
    'consent': consent,
    'accepted': consent?['policy_version'] == policy['version'] &&
        consent?['age_confirmed'] == true &&
        consent?['terms_accepted'] == true &&
        consent?['privacy_accepted'] == true
  };
});

class PolicyConsentGate extends ConsumerWidget {
  final Widget child;
  const PolicyConsentGate({super.key, required this.child});
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(policyConsentStateProvider)
      .when(
        loading: () =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (_, __) => Scaffold(
            body: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('이용 동의를 확인하지 못했습니다.'),
          TextButton(
              onPressed: () => ref.invalidate(policyConsentStateProvider),
              child: const Text('다시 확인')),
        ]))),
        data: (state) => state['accepted'] == true
            ? child
            : _ConsentForm(policy: state['policy'] as Map<String, dynamic>),
      );
}

class PolicyConsentSettingsScreen extends ConsumerWidget {
  const PolicyConsentSettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(policyConsentStateProvider)
      .when(
        loading: () =>
            const Scaffold(body: Center(child: CircularProgressIndicator())),
        error: (_, __) => Scaffold(
            body: Center(
                child: TextButton(
                    onPressed: () => ref.invalidate(policyConsentStateProvider),
                    child: const Text('다시 확인')))),
        data: (state) => _ConsentForm(
            policy: state['policy'] as Map<String, dynamic>,
            initial: state['consent'] as Map<String, dynamic>?,
            editing: true),
      );
}

class _ConsentForm extends ConsumerStatefulWidget {
  final Map<String, dynamic> policy;
  final Map<String, dynamic>? initial;
  final bool editing;
  const _ConsentForm(
      {required this.policy, this.initial, this.editing = false});
  @override
  ConsumerState<_ConsentForm> createState() => _ConsentFormState();
}

class _ConsentFormState extends ConsumerState<_ConsentForm> {
  bool _age = false,
      _terms = false,
      _privacy = false,
      _sensitive = false,
      _ai = false,
      _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    final saved = widget.initial;
    _age = saved?['age_confirmed'] == true;
    _terms = saved?['terms_accepted'] == true;
    _privacy = saved?['privacy_accepted'] == true;
    _sensitive = saved?['sensitive_accepted'] == true;
    _ai = saved?['ai_accepted'] == true;
  }

  Future<void> _save() async {
    if (_busy || !_age || !_terms || !_privacy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.rpc('record_policy_consents', params: {
        'p_version': widget.policy['version'],
        'p_age_confirmed': _age,
        'p_terms_accepted': _terms,
        'p_privacy_accepted': _privacy,
        'p_sensitive_accepted': _sensitive,
        'p_ai_accepted': _ai,
      });
      ref.invalidate(policyConsentStateProvider);
      if (widget.editing && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('동의 설정을 저장했습니다.')));
        if (context.canPop()) context.pop();
      }
    } catch (_) {
      if (mounted)
        setState(() => _error = '동의를 저장하지 못했습니다. 문서 버전과 연결을 확인한 뒤 다시 시도해 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _choice(String label, bool value, ValueChanged<bool> change) =>
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label, style: const TextStyle(fontSize: 14, height: 1.5)),
        value: value,
        onChanged: _busy ? null : (v) => setState(() => change(v ?? false)),
      );
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('그루 이용 안내')),
        body: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.editing ? '이용 동의 설정' : '이용을 시작하기 전에',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 12),
              const Text('만 14세 이상만 직접 가입할 수 있습니다. 필수 동의와 선택 동의를 각각 확인해 주세요.'),
              if (widget.policy['publicationReady'] != true)
                Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(widget.policy['draftNotice'] as String)),
              Wrap(spacing: 8, children: [
                TextButton(
                    onPressed: () => context.push('/legal/terms'),
                    child: const Text('이용약관 읽기')),
                TextButton(
                    onPressed: () => context.push('/legal/privacy'),
                    child: const Text('개인정보처리방침 읽기')),
                TextButton(
                    onPressed: () => context.push('/legal/deletion'),
                    child: const Text('계정 삭제 안내')),
                TextButton(
                    onPressed: () => context.push('/account-deletion'),
                    child: const Text('계정 삭제 요청')),
              ]),
              Container(
                margin: const EdgeInsets.only(top: 8, bottom: 4),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    '전체 동의하기 (필수·선택 항목 모두 포함)',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  value: _age && _terms && _privacy && _sensitive && _ai,
                  onChanged: _busy
                      ? null
                      : (v) {
                          final checked = v ?? false;
                          setState(() {
                            _age = checked;
                            _terms = checked;
                            _privacy = checked;
                            _sensitive = checked;
                            _ai = checked;
                          });
                        },
                ),
              ),
              const Divider(height: 16),
              _choice('[필수] 만 14세 이상입니다.', _age, (v) => _age = v),
              _choice('[필수] 이용약관에 동의합니다.', _terms, (v) => _terms = v),
              _choice('[필수] 계정·인증·서비스 제공을 위한 개인정보 수집·이용에 동의합니다.', _privacy,
                  (v) => _privacy = v),
              _choice('[선택] 교회 공동체 기능을 위한 신념·기도 등 민감정보 처리에 동의합니다.', _sensitive,
                  (v) => _sensitive = v),
              _choice('[선택] 직접 선택한 내용을 외부 AI로 전송해 문장을 정리하는 데 동의합니다.', _ai,
                  (v) => _ai = v),
              const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                      '선택 항목은 기본으로 동의하지 않으며 해당 기능을 사용하기 전에 다시 안내합니다. 동의 버전과 서버 기록 시각을 저장합니다.',
                      style: TextStyle(fontSize: 12, height: 1.5))),
              if (_error != null)
                Text(_error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                      onPressed:
                          _busy || !_age || !_terms || !_privacy ? null : _save,
                      child: Text(_busy ? '저장 중…' : '동의하고 계속'))),
              Center(
                  child: TextButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              await ref.read(repositoryProvider).signOut();
                              if (context.mounted) context.go('/login');
                            },
                      child: Text(widget.editing ? '로그아웃' : '동의하지 않고 로그아웃'))),
            ])),
      );
}
