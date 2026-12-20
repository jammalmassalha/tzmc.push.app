import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

import 'local_ocr_contract.dart';

LocalOcrService createLocalOcrService() => _MobileLocalOcrService();

class _MobileLocalOcrService implements LocalOcrService {
  @override
  Future<String> extractTextFromBytes(
    Uint8List bytes, {
    required String language,
  }) async {
    if (bytes.isEmpty) {
      throw ArgumentError.value(bytes, 'bytes', 'Must not be empty');
    }
    final temporaryDirectory = await getTemporaryDirectory();
    final imageFile = File(
      p.join(
        temporaryDirectory.path,
        'tzmc_ocr_${DateTime.now().microsecondsSinceEpoch}.img',
      ),
    );
    try {
      await imageFile.writeAsBytes(bytes, flush: true);
      return await extractTextFromFilePath(
        imageFile.path,
        language: language,
      );
    } finally {
      if (await imageFile.exists()) await imageFile.delete();
    }
  }

  @override
  Future<String> extractTextFromFilePath(
    String path, {
    required String language,
  }) {
    validateOcrLanguage(language);
    return TesseractOcr.extractText(
      path,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
      ),
    );
  }

  @override
  Future<void> dispose() async {}
}
