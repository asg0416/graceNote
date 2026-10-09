import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/constants/app_constants.dart';
import 'package:grace_note/features/legal/account_erasure.dart';
import 'package:grace_note/core/services/prayer_widget_service.dart';

final accountErasureEnabledProvider =
    FutureProvider.autoDispose<bool>((ref) async {
  ref.watch(authStateProvider);
  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return false;
  if (AppConstants.supabaseUrl == 'https://eftdfxmdiefdduksdpwg.supabase.co') {
    return user.appMetadata['groo_erasure_test'] == true;
  }
  final policy = jsonDecode(
      await rootBundle.loadString('assets/legal/service-policy.json')) as Map;
  return policy['publicationReady'] == true;
});

final accountErasureExecutionProvider =
    Provider<Future<AccountErasureReceipt> Function(String, bool)>((ref) {
  return (requestId, confirmed) =>
      executeAccountErasure(Supabase.instance.client, requestId, confirmed);
});

final accountDeletionRequestProvider =
    FutureProvider.autoDispose<Map<String, dynamic>?>((ref) async {
  ref.watch(authStateProvider);
  final client = Supabase.instance.client;
  final user = client.auth.currentUser;
  if (user == null) return null;
  return client
      .from('account_deletion_requests')
      .select('id,status,requested_at')
      .eq('user_id', user.id)
      .order('requested_at', ascending: false)
      .limit(1)
      .maybeSingle();
});

class AccountDeletionScreen extends ConsumerStatefulWidget {
  const AccountDeletionScreen({super.key});
  @override
  ConsumerState<AccountDeletionScreen> createState() =>
      _AccountDeletionScreenState();
}

class _AccountDeletionScreenState extends ConsumerState<AccountDeletionScreen> {
  bool _confirmed = false, _busy = false;
  bool _executionConfirmed = false;
  AccountErasureReceipt? _completedReceipt;
  String? _error;
  Future<void> _execute(String requestId) async {
    if (_busy ||
        !_executionConfirmed ||
        ref.read(accountErasureEnabledProvider).value != true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final receipt = await ref.read(accountErasureExecutionProvider)(
          requestId, _executionConfirmed);
      // Account erasure has already succeeded. A local widget cleanup failure
      // must not turn its irreversible success into a misleading retry error.
      try {
        final profileId = Supabase.instance.client.auth.currentUser?.id;
        if (profileId != null) {
          await PrayerWidgetService.instance.clearForProfile(profileId);
        }
      } catch (error) {
        debugPrint('Prayer widget cleanup after account erasure failed: $error');
      }
      if (mounted) setState(() => _completedReceipt = receipt);
    } catch (e) {
      if (mounted) ref.invalidate(accountDeletionRequestProvider);
      if (mounted)
        setState(() => _error =
            e is StateError ? e.message.toString() : '진행 상태를 확인하지 못했습니다.');
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _executionConfirmed = false;
        });
    }
  }

  Future<void> _submit({String? cancelId}) async {
    if (_busy || (cancelId == null && !_confirmed)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.rpc(
        cancelId == null
            ? 'request_account_deletion'
            : 'cancel_account_deletion',
        params:
            cancelId == null ? {'p_confirm': true} : {'p_request_id': cancelId},
      );
      ref.invalidate(accountDeletionRequestProvider);
      if (mounted) setState(() => _confirmed = false);
    } catch (_) {
      if (mounted) setState(() => _error = '처리하지 못했습니다. 요청 상태를 다시 확인해 주세요.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canExecute = ref.watch(accountErasureEnabledProvider).value == true;
    ref.listen(accountDeletionRequestProvider, (previous, next) {
      if (previous?.value?['id'] != next.value?['id']) {
        setState(() => _executionConfirmed = false);
      }
    });
    if (_completedReceipt != null)
      return Scaffold(
        appBar: AppBar(
            title: const Text('계정 삭제 완료'), automaticallyImplyLeading: false),
        body: Padding(
            padding: const EdgeInsets.all(24),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('계정 삭제 처리가 완료되었습니다. 삭제한 계정으로는 다시 로그인할 수 없습니다.',
                  style: TextStyle(height: 1.6)),
              const SizedBox(height: 16),
              SelectableText('요청 번호: ${_completedReceipt!.requestId}'),
              const SizedBox(height: 16),
              Text(
                accountErasureCacheStatusMessage(_completedReceipt!),
                style: const TextStyle(height: 1.6),
              ),
              const SizedBox(height: 16),
              const Text('공유 콘텐츠·백업의 처리 범위와 기간은 계정 삭제 안내에서 확인할 수 있습니다.'),
              TextButton(
                  onPressed: () => context.push('/legal/deletion'),
                  child: const Text('계정 삭제 안내')),
              FilledButton(
                  onPressed: () async {
                    await Supabase.instance.client.auth
                        .signOut(scope: SignOutScope.local);
                    if (context.mounted) context.go('/login');
                  },
                  child: const Text('로그인 화면으로')),
            ])),
      );
    return Scaffold(
      appBar: AppBar(title: const Text('계정 삭제 요청')),
      body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
                '앱을 삭제하거나 교회 명부에서 나가는 것과 계정 삭제는 다릅니다. 본인 계정으로 요청하고 처리 상태를 확인하세요.',
                style: TextStyle(height: 1.6)),
            TextButton(
                onPressed: () => context.push('/legal/deletion'),
                child: const Text('계정 삭제 안내 읽기')),
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                    canExecute
                        ? '요청 접수만으로 삭제가 시작되지는 않습니다. 아래에서 별도로 확인하고 실행하면 되돌릴 수 없는 삭제가 시작됩니다.'
                        : '개발 검증 단계입니다. 현재 화면은 요청을 접수하며 계정과 기록을 자동 삭제하지 않습니다. 실제 삭제 처리와 결과 통지는 출시 전 검증 중입니다.',
                    style: const TextStyle(height: 1.6))),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ref.watch(accountDeletionRequestProvider).when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (_, __) => TextButton(
                      onPressed: () =>
                          ref.invalidate(accountDeletionRequestProvider),
                      child: const Text('요청 상태를 다시 확인')),
                  data: (request) {
                    final status = request?['status'] as String?;
                    const labels = {
                      'requested': '요청 접수',
                      'needs_handoff': '요청 접수 · 권한 이관 확인 필요',
                      'processing': '삭제 처리 중',
                      'completed': '삭제 완료',
                      'cancelled': '요청 취소'
                    };
                    final open = ['requested', 'needs_handoff', 'processing']
                        .contains(status);
                    return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (request != null) ...[
                            Text(labels[status] ?? '상태 확인 필요',
                                style: Theme.of(context).textTheme.titleMedium),
                            Text(
                                '접수: ${DateTime.parse(request['requested_at'] as String).toLocal()}'),
                            SelectableText('요청 번호: ${request['id']}'),
                            if (status == 'needs_handoff')
                              const Padding(
                                  padding: EdgeInsets.only(top: 12),
                                  child: Text(
                                      '삭제 요청은 접수되었습니다. 관리자 권한 또는 교회 공용 파일의 인계 확인이 필요합니다.')),
                            if (['requested', 'needs_handoff'].contains(status))
                              TextButton(
                                  onPressed: _busy
                                      ? null
                                      : () => _submit(
                                          cancelId: request['id'] as String),
                                  child: const Text('요청 취소')),
                          ],
                          if (request != null &&
                              canExecute &&
                              ['requested', 'needs_handoff', 'processing']
                                  .contains(status)) ...[
                            const SizedBox(height: 16),
                            const Text(
                                '실행하면 모든 로그인 세션이 종료되고 계정·연락처·본인 기록이 삭제됩니다. 이미 삭제된 정보는 취소로 복구할 수 없습니다.'),
                            CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: const Text(
                                    '삭제 범위와 복구 불가 안내를 확인했으며 실제 삭제를 실행합니다.'),
                                value: _executionConfirmed,
                                onChanged: _busy
                                    ? null
                                    : (v) => setState(() =>
                                        _executionConfirmed = v ?? false)),
                            FilledButton(
                                onPressed: _busy || !_executionConfirmed
                                    ? null
                                    : () => _execute(request['id'] as String),
                                child: Text(_busy
                                    ? '처리 중…'
                                    : status == 'needs_handoff'
                                        ? '인계 상태 확인 후 삭제 재시도'
                                        : status == 'processing'
                                            ? '같은 삭제 요청 재시도'
                                            : '계정 영구 삭제 실행')),
                          ],
                          if (!open && status != 'completed') ...[
                            CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: const Text(
                                    '삭제 안내를 확인했으며 본인 계정의 삭제를 요청합니다.'),
                                value: _confirmed,
                                onChanged: _busy
                                    ? null
                                    : (v) => setState(
                                        () => _confirmed = v ?? false)),
                            SizedBox(
                                width: double.infinity,
                                child: FilledButton(
                                    onPressed: _busy || !_confirmed
                                        ? null
                                        : () => _submit(),
                                    child: Text(_busy ? '처리 중…' : '삭제 요청 접수'))),
                          ],
                          TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => ref.invalidate(
                                      accountDeletionRequestProvider),
                              child: const Text('진행 상태 새로 확인')),
                        ]);
                  },
                ),
          ])),
    );
  }
}
