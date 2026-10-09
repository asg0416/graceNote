import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const inquiryImageMaxBytes = 10 * 1024 * 1024;
const inquiryImageMimeTypes = <String>{
  'image/jpeg',
  'image/png',
  'image/gif',
  'image/webp',
  'image/heic',
};

const inquiryPrivateImageBucket = 'inquiry-private-images';
const inquiryPrivateImageReferencePrefix =
    'storage://$inquiryPrivateImageBucket/';
const inquiryPrivateSignedUrlTtlSeconds = 120;

String privateInquiryImageReference(String path) =>
    '$inquiryPrivateImageReferencePrefix$path';

String? privateInquiryImagePath(String reference) {
  if (!reference.startsWith(inquiryPrivateImageReferencePrefix)) return null;
  final path = reference.substring(inquiryPrivateImageReferencePrefix.length);
  final segments = path.split('/');
  if (path.isEmpty ||
      path.startsWith('/') ||
      segments.any(
          (segment) => segment.isEmpty || segment == '.' || segment == '..')) {
    throw const FormatException('비공개 문의 사진 경로가 올바르지 않습니다.');
  }
  return path;
}

Future<String> resolveInquiryImageReference({
  required SupabaseClient client,
  required String reference,
  required String ownerId,
}) async {
  final path = privateInquiryImagePath(reference);
  if (path == null) return reference; // Legacy public URLs remain readable.
  if (path.split('/').first != ownerId) {
    throw StateError('본인 문의에 연결된 사진만 열 수 있습니다.');
  }
  return client.storage
      .from(inquiryPrivateImageBucket)
      .createSignedUrl(path, inquiryPrivateSignedUrlTtlSeconds);
}

void ensureMediaOperationCurrent(bool Function() canContinue) {
  if (!canContinue()) {
    throw StateError('화면 또는 로그인 계정이 변경되어 사진 처리를 중단했습니다.');
  }
}

String? _sniffInquiryImageMimeType(Uint8List bytes) {
  // Avoid trusting a picker-provided MIME value or a filename extension alone.
  if (bytes.length >= 3 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xd8 &&
      bytes[2] == 0xff) {
    return 'image/jpeg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0d &&
      bytes[5] == 0x0a &&
      bytes[6] == 0x1a &&
      bytes[7] == 0x0a) {
    return 'image/png';
  }
  if (bytes.length >= 6 &&
      String.fromCharCodes(bytes.sublist(0, 3)) == 'GIF' &&
      (String.fromCharCodes(bytes.sublist(3, 6)) == '87a' ||
          String.fromCharCodes(bytes.sublist(3, 6)) == '89a')) {
    return 'image/gif';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(bytes.sublist(8, 12)) == 'WEBP') {
    return 'image/webp';
  }
  if (bytes.length >= 12 &&
      String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp') {
    final brands = <String>[
      String.fromCharCodes(bytes.sublist(8, 12)),
      if (bytes.length >= 16) ...[
        for (var offset = 16;
            offset + 4 <= bytes.length && offset < 64;
            offset += 4)
          String.fromCharCodes(bytes.sublist(offset, offset + 4)),
      ],
    ];
    if (brands.any((brand) => const {
          'heic',
          'heix',
          'hevc',
          'hevx',
          'mif1',
          'msf1'
        }.contains(brand))) {
      return 'image/heic';
    }
  }
  return null;
}

({String mimeType, String extension}) _validateInquiryImage(
    XFile image, Uint8List bytes) {
  if (bytes.length > inquiryImageMaxBytes) {
    throw const FormatException('문의 사진은 한 장당 10MiB 이하만 첨부할 수 있습니다.');
  }
  final declaredMime = image.mimeType?.split(';').first.trim().toLowerCase();
  final normalizedDeclaredMime =
      declaredMime == 'image/jpg' ? 'image/jpeg' : declaredMime;
  if (normalizedDeclaredMime != null &&
      !inquiryImageMimeTypes.contains(normalizedDeclaredMime)) {
    throw const FormatException(
        '문의 사진은 JPEG, PNG, GIF, WebP 또는 HEIC만 첨부할 수 있습니다.');
  }
  final detectedMime = _sniffInquiryImageMimeType(bytes);
  if (detectedMime == null ||
      (normalizedDeclaredMime != null &&
          normalizedDeclaredMime != detectedMime)) {
    throw const FormatException(
        '사진 파일의 실제 형식을 확인할 수 없습니다. 이미지 파일을 다시 선택해 주세요.');
  }
  final extension = switch (detectedMime) {
    'image/jpeg' => 'jpg',
    'image/png' => 'png',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    'image/heic' => 'heic',
    _ => throw const FormatException('지원하지 않는 사진 형식입니다.'),
  };
  return (mimeType: detectedMime, extension: extension);
}

/// A failed attachment must not become a successful inquiry without that image.
Future<List<String>> uploadInquiryImages({
  required SupabaseClient client,
  required String userId,
  required List<XFile> images,
  required bool Function() canContinue,
}) async {
  final snapshot = List<XFile>.of(images);
  if (snapshot.length > 5) throw ArgumentError('이미지는 최대 5장까지 첨부할 수 있습니다.');
  final storage = client.storage.from(inquiryPrivateImageBucket);
  final operationId = DateTime.now().microsecondsSinceEpoch;
  final urls = <String>[];
  final uploadedPaths = <String>[];
  ensureMediaOperationCurrent(canContinue);
  try {
    for (var i = 0; i < snapshot.length; i++) {
      final image = snapshot[i];
      final bytes = await image.readAsBytes();
      ensureMediaOperationCurrent(canContinue);
      final imageType = _validateInquiryImage(image, bytes);
      final path = '$userId/${operationId}_$i.${imageType.extension}';
      await storage.uploadBinary(path, bytes,
          fileOptions: FileOptions(
            contentType: imageType.mimeType,
            cacheControl: '0',
            upsert: false,
          ));
      uploadedPaths.add(path);
      ensureMediaOperationCurrent(canContinue);
      urls.add(privateInquiryImageReference(path));
    }
    return urls;
  } catch (_) {
    // No inquiry references these paths until the whole batch is returned.
    // Never use a replacement account to clean up the previous account's files.
    if (uploadedPaths.isNotEmpty && canContinue()) {
      try {
        await storage.remove(uploadedPaths);
      } catch (_) {
        // Keep the original upload error and the user's unsent draft intact.
        debugPrint(
            'Inquiry upload failed; temporary attachment cleanup also failed.');
      }
    }
    rethrow;
  }
}
