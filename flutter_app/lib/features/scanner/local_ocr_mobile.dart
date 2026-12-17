import 'dart:io';
import 'dart:typed_data';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

import 'local_ocr_contract.dart';

LocalOcrService createLocalOcrService() => _MobileLocalOcrService();

class _MobileLocalOcrService implements LocalOcrService {
  final TextRecognizer _recognizer =
      TextRecognizer(script: TextRecognitionScript.latin);

  @override
  Future<String> extractTextFromBytes(Uint8List bytes) async {
    final directory = await getTemporaryDirectory();
    final imageFile = File(
      '${directory.path}${Platform.pathSeparator}tzmc_ocr_${DateTime.now().microsecondsSinceEpoch}.jpg',
    );
    try {
      await imageFile.writeAsBytes(bytes, flush: true);
      return await extractTextFromFilePath(imageFile.path);
    } finally {
      if (await imageFile.exists()) {
        await imageFile.delete();
      }
    }
  }

  @override
  Future<String> extractTextFromFilePath(String path) async {
    final inputImage = InputImage.fromFilePath(path);
    final recognizedText = await _recognizer.processImage(inputImage);
    return recognizedText.text;
  }

  @override
  Future<void> dispose() => _recognizer.close();
}
