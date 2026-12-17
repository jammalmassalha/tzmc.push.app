import 'dart:typed_data';

abstract interface class LocalOcrService {
  Future<String> extractTextFromBytes(Uint8List bytes);

  Future<String> extractTextFromFilePath(String path);

  Future<void> dispose();
}

class UnsupportedLocalOcrService implements LocalOcrService {
  @override
  Future<String> extractTextFromBytes(Uint8List bytes) => Future.error(
        UnsupportedError('On-device OCR is supported on web and mobile only.'),
      );

  @override
  Future<String> extractTextFromFilePath(String path) => Future.error(
        UnsupportedError('On-device OCR is supported on web and mobile only.'),
      );

  @override
  Future<void> dispose() async {}
}
