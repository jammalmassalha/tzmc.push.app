import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'local_ocr_contract.dart';

@JS('tzmcRecognizeText')
external JSPromise<JSString> _recognizeText(JSString base64Image);

LocalOcrService createLocalOcrService() => _WebLocalOcrService();

class _WebLocalOcrService implements LocalOcrService {
  @override
  Future<String> extractTextFromBytes(Uint8List bytes) async {
    final result = await _recognizeText(base64Encode(bytes).toJS).toDart;
    return result.toDart;
  }

  @override
  Future<String> extractTextFromFilePath(String path) => Future.error(
        UnsupportedError('Web OCR accepts image bytes, not local file paths.'),
      );

  @override
  Future<void> dispose() async {}
}
