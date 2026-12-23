import 'dart:typed_data';

abstract interface class LocalOcrService {
  Future<String> extractTextFromBytes(
    Uint8List bytes, {
    required String language,
  });

  Future<String> extractTextFromFilePath(
    String path, {
    required String language,
  });

  Future<void> dispose();
}

void validateOcrLanguage(String language) {
  const supportedLanguages = {'eng', 'heb', 'ara'};
  final languages = language.split('+');
  if (languages.isEmpty ||
      languages.any((code) => !supportedLanguages.contains(code))) {
    throw ArgumentError.value(
      language,
      'language',
      'Unsupported OCR language',
    );
  }
}

class UnsupportedLocalOcrService implements LocalOcrService {
  @override
  Future<String> extractTextFromBytes(
    Uint8List bytes, {
    required String language,
  }) => Future.error(
        UnsupportedError('On-device OCR is supported on web and mobile only.'),
      );

  @override
  Future<String> extractTextFromFilePath(
    String path, {
    required String language,
  }) => Future.error(
        UnsupportedError('On-device OCR is supported on web and mobile only.'),
      );

  @override
  Future<void> dispose() async {}
}
