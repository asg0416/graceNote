import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/services/inquiry_image_upload.dart';

void main() {
  const enabled = bool.fromEnvironment('GROO_DEV_STORAGE_TEST');
  test('DEV 실제 Storage에서 실패한 배치만 정리하고 기존 파일은 보존한다', () async {
    const url = String.fromEnvironment('SUPABASE_URL');
    const key = String.fromEnvironment('SUPABASE_ANON_KEY');
    const email = String.fromEnvironment('GROO_TEST_EMAIL');
    const password = String.fromEnvironment('GROO_TEST_PASSWORD');
    const expectedId = String.fromEnvironment('GROO_TEST_USER_ID');
    expect(url, 'https://eftdfxmdiefdduksdpwg.supabase.co');
    expect(email, startsWith('groo-storage-probe-'));
    expect(email, endsWith('@example.invalid'));
    final client = SupabaseClient(url, key);
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=');
    try {
      final auth = await client.auth
          .signInWithPassword(email: email, password: password);
      expect(auth.user?.id, expectedId);
      final storage = client.storage.from('inquiry_images');
      final sentinel = '$expectedId/existing-sentinel.png';
      await storage.uploadBinary(sentinel, png,
          fileOptions: const FileOptions(contentType: 'image/png'));
      try {
        await expectLater(
          uploadInquiryImages(
            client: client,
            userId: expectedId,
            images: [
              XFile.fromData(png, name: 'first.png', mimeType: 'image/png'),
              XFile('/__groo_nonexistent_fixture__/second.png'),
            ],
            canContinue: () => client.auth.currentUser?.id == expectedId,
          ),
          throwsA(isA<FileSystemException>()),
        );
        final remaining = await storage.list(path: expectedId);
        expect(remaining.map((file) => file.name).toList(),
            ['existing-sentinel.png']);
        expect(await storage.download(sentinel), png);
      } finally {
        // This test owns this new synthetic account's entire folder.
        final files = await storage.list(path: expectedId);
        if (files.isNotEmpty) {
          await storage
              .remove(files.map((file) => '$expectedId/${file.name}').toList());
        }
      }
      expect(await storage.list(path: expectedId), isEmpty);
      await client.auth.signOut();
    } finally {
      await client.dispose();
    }
  }, skip: !enabled);
}
