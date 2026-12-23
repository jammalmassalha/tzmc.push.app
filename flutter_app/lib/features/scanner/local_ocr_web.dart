import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'local_ocr_contract.dart';

@JS('tzmcRecognizeText')
external JSPromise<JSString> _recognizeText(
  JSString base64Image,
  JSString language,
);

LocalOcrService createLocalOcrService() => _WebLocalOcrService();

class _WebLocalOcrService implements LocalOcrService {
  @override
  Future<String> extractTextFromBytes(
    Uint8List bytes, {
    required String language,
  }) async {
    validateOcrLanguage(language);
    final result =
        await _recognizeText(base64Encode(bytes).toJS, language.toJS).toDart;
    return result.toDart;
  }

  @override
  Future<String> extractTextFromFilePath(
    String path, {
    required String language,
  }) => Future.error(
        UnsupportedError('Web OCR accepts image bytes, not local file paths.'),
      );

  @override
  Future<void> dispose() async {}
}
