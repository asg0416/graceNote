import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class LegalDocumentScreen extends StatefulWidget {
  final String document;
  const LegalDocumentScreen({super.key, required this.document});
  @override
  State<LegalDocumentScreen> createState() => _LegalDocumentScreenState();
}

class _LegalDocumentScreenState extends State<LegalDocumentScreen> {
  AssetBundle? _bundle;
  Future<Map<String, dynamic>>? _policy;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bundle = DefaultAssetBundle.of(context);
    if (!identical(bundle, _bundle)) {
      _bundle = bundle;
      _policy = bundle.loadString('assets/legal/service-policy.json')
          .then((source) => jsonDecode(source) as Map<String, dynamic>);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('서비스 정책')),
    body: FutureBuilder<Map<String, dynamic>>(
      future: _policy,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Center(child: Text('정책을 불러오지 못했습니다.'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final policy = snapshot.data!;
        final doc = (policy['documents'] as Map<String, dynamic>)[widget.document] as Map<String, dynamic>?;
        if (doc == null) return const Center(child: Text('문서를 찾을 수 없습니다.'));
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(doc['title'] as String, style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            Text(doc['summary'] as String),
            const SizedBox(height: 12),
            Text('버전 ${policy['version']} · ${policy['effectiveDate'] ?? '시행일 미확정'}'),
            if (policy['publicationReady'] != true) Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Text(policy['draftNotice'] as String, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
            ),
            Text('운영자: ${policy['operatorName']}\n개인정보 문의 담당: ${policy['privacyOfficer']}\n문의: ${(policy['supportEmail'] as String).isEmpty ? '문의 이메일 준비 중' : policy['supportEmail']}'),
            for (final section in doc['sections'] as List) ...[
              const SizedBox(height: 28),
              Text(section['title'] as String, style: Theme.of(context).textTheme.titleMedium),
              for (final paragraph in section['paragraphs'] as List) Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(paragraph as String, style: const TextStyle(height: 1.65)),
              ),
            ],
          ])),
        );
      },
    ),
  );
}
