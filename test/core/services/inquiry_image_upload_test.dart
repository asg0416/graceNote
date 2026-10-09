import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/services/inquiry_image_upload.dart';

void main() {
  XFile photo(String name) => XFile.fromData(
      Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
      name: name,
      mimeType: 'image/png');

  test('문의 사진 일부 실패는 누락된 성공 결과가 아닌 오류가 된다', () async {
    var uploads = 0;
    final removed = <String>[];
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      if (request.method == 'DELETE') {
        removed.addAll(List<String>.from(jsonDecode(request.body)['prefixes']));
        return http.Response('[]', 200);
      }
      uploads++;
      return uploads == 1
          ? http.Response('{"Key":"first"}', 200)
          : http.Response(
              '{"message":"Upload failed","statusCode":"400"}', 400);
    }));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [photo('one.png'), photo('two.png')],
            canContinue: () => true),
        throwsA(isA<StorageException>()));
    expect(uploads, 2);
    expect(removed, hasLength(1));
    expect(removed.single, startsWith('owner-a/'));
    expect(removed.single, endsWith('_0.png'));
    await client.dispose();
  });

  test('처리 시작 전에 계정이 바뀌면 네트워크 전송하지 않는다', () async {
    var uploads = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      uploads++;
      return http.Response('{"Key":"unexpected"}', 200);
    }));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [photo('one.png')],
            canContinue: () => false),
        throwsStateError);
    expect(uploads, 0);
    await client.dispose();
  });

  test('업로드 도중 계정 변경 시 다음 사진과 성공 결과를 중단한다', () async {
    var current = true;
    var uploads = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      uploads++;
      current = false;
      return http.Response('{"Key":"first"}', 200);
    }));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [photo('one.png'), photo('two.png')],
            canContinue: () => current),
        throwsStateError);
    expect(uploads, 1);
    await client.dispose();
  });

  test('사진 목록은 전송 시작 시 고정하고 비공개 객체 참조를 순서대로 반환한다', () async {
    final images = [photo('one.png'), photo('two.png')];
    final paths = <String>[];
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      paths.add(request.url.path);
      expect(
          request.headers['content-type'], startsWith('multipart/form-data;'));
      final body = latin1.decode(request.bodyBytes);
      expect(body, contains('name="cacheControl"'));
      expect(body, contains('\r\n0\r\n'));
      images.clear();
      return http.Response('{"Key":"saved"}', 200);
    }));
    final urls = await uploadInquiryImages(
        client: client,
        userId: 'owner-a',
        images: images,
        canContinue: () => true);
    expect(paths, hasLength(2));
    expect(urls, hasLength(2));
    expect(
        paths
            .every((path) => path.contains('/inquiry-private-images/owner-a/')),
        isTrue);
    expect(urls[0], startsWith('storage://inquiry-private-images/owner-a/'));
    expect(urls[1], startsWith('storage://inquiry-private-images/owner-a/'));
    expect(urls[0], endsWith('_0.png'));
    expect(urls[1], endsWith('_1.png'));
    await client.dispose();
  });

  test('10MiB 초과 사진은 업로드 전에 거부한다', () async {
    var requests = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((_) async {
      requests++;
      return http.Response('{"Key":"unexpected"}', 200);
    }));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [
              XFile.fromData(Uint8List(inquiryImageMaxBytes + 1),
                  name: 'large.png', mimeType: 'image/png')
            ],
            canContinue: () => true),
        throwsA(isA<FormatException>()));
    expect(requests, 0);
    await client.dispose();
  });

  test('지원하지 않는 MIME 또는 선언과 실제 형식이 다른 파일은 거부한다', () async {
    var requests = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((_) async {
      requests++;
      return http.Response('{"Key":"unexpected"}', 200);
    }));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [
              XFile.fromData(Uint8List.fromList([1, 2, 3]),
                  name: 'vector.svg', mimeType: 'image/svg+xml')
            ],
            canContinue: () => true),
        throwsA(isA<FormatException>()));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [
              XFile.fromData(Uint8List.fromList([0xff, 0xd8, 0xff, 0x00]),
                  name: 'image.jpg', mimeType: 'image/png')
            ],
            canContinue: () => true),
        throwsA(isA<FormatException>()));
    expect(requests, 0);
    await client.dispose();
  });
  test('임시 파일 정리 실패는 최초 업로드 오류를 덮어쓰지 않는다', () async {
    var uploads = 0;
    var cleanups = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      if (request.method == 'DELETE') {
        cleanups++;
        return http.Response(
            '{"message":"Cleanup failed","statusCode":"403"}', 403);
      }
      uploads++;
      return uploads == 1
          ? http.Response('{"Key":"first"}', 200)
          : http.Response(
              '{"message":"Original upload failed","statusCode":"400"}', 400);
    }));
    await expectLater(
        uploadInquiryImages(
            client: client,
            userId: 'owner-a',
            images: [photo('one.png'), photo('two.png')],
            canContinue: () => true),
        throwsA(isA<StorageException>().having((error) => error.message,
            'original failure', 'Original upload failed')));
    expect(uploads, 2);
    expect(cleanups, 1);
    await client.dispose();
  });

  test('저장한 비공개 참조는 본인 소유 경로를 120초 signed URL로 새로 발급한다', () async {
    var signedRequests = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      signedRequests++;
      expect(request.method, 'POST');
      expect(request.url.path,
          '/storage/v1/object/sign/inquiry-private-images/owner-a/image.png');
      expect(jsonDecode(request.body), {'expiresIn': 120});
      return http.Response(
          jsonEncode({
            'signedURL':
                '/object/sign/inquiry-private-images/owner-a/image.png?token=short'
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    final reference = privateInquiryImageReference('owner-a/image.png');
    final signedUrl = await resolveInquiryImageReference(
        client: client, reference: reference, ownerId: 'owner-a');
    expect(signedUrl,
        'https://test.invalid/storage/v1/object/sign/inquiry-private-images/owner-a/image.png?token=short');
    expect(signedRequests, 1);
    await client.dispose();
  });

  test('다른 소유자 경로 또는 signing 실패는 공개 URL fallback 없이 거부한다', () async {
    var requests = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      requests++;
      return http.Response(
          '{"message":"Object not found","statusCode":"404"}', 404);
    }));
    await expectLater(
        resolveInquiryImageReference(
            client: client,
            reference: privateInquiryImageReference('owner-b/image.png'),
            ownerId: 'owner-a'),
        throwsStateError);
    expect(requests, 0);
    await expectLater(
        resolveInquiryImageReference(
            client: client,
            reference: privateInquiryImageReference('owner-a/image.png'),
            ownerId: 'owner-a'),
        throwsA(isA<StorageException>()));
    expect(requests, 1);
    await client.dispose();
  });

  test('이전 문의 public URL과 로컬 첨부 fallback은 그대로 유지된다', () async {
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient(
            (_) async => throw StateError('Legacy public URL must not sign')));
    const legacyUrl =
        'https://old.example/storage/public/inquiry_images/old.png';
    expect(
        await resolveInquiryImageReference(
            client: client, reference: legacyUrl, ownerId: 'owner-a'),
        legacyUrl);
    await client.dispose();
  });
}
