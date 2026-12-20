import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

import 'local_ocr_contract.dart';

LocalOcrService createLocalOcrService() => _MobileLocalOcrService();

class _MobileLocalOcrService implements LocalOcrService {
  static const _modelBaseUrl =
      'https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/main';
  static Future<Directory>? _tessdataDirectory;

  @override
  Future<String> extractTextFromBytes(
    Uint8List bytes, {
    required String language,
  }) async {
    final temporaryDirectory = await getTemporaryDirectory();
    final imageFile = File(
      '${temporaryDirectory.path}${Platform.pathSeparator}'
      'tzmc_ocr_${DateTime.now().microsecondsSinceEpoch}.img',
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
  }) async {
    final tessdataDirectory = await _ensureLanguageModels(language);
    return TesseractOcr.extractText(
      path,
      config: OCRConfig(
        language: language,
        engine: OCREngine.tesseract,
        tessDataPath: tessdataDirectory.parent.path,
      ),
    );
  }

  @override
  Future<void> dispose() async {}

  Future<Directory> _ensureLanguageModels(String language) async {
    validateOcrLanguage(language);
    final languages = language.split('+');
    final directoryFuture = _tessdataDirectory ??= _createTessdataDirectory();
    final tessdataDirectory = await directoryFuture;
    for (final code in languages) {
      final model = File(p.join(tessdataDirectory.path, '$code.traineddata'));
      if (await model.exists() && await model.length() > 0) continue;

      final temporaryModel = File('${model.path}.download');
      final client = HttpClient();
      try {
        client.connectionTimeout = const Duration(seconds: 20);
        final uri = Uri.parse('$_modelBaseUrl/$code.traineddata');
        final request = await client.getUrl(uri);
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          throw HttpException(
            'Could not download OCR language model $code '
            '(HTTP ${response.statusCode}).',
            uri: uri,
          );
        }
        await response
            .timeout(const Duration(minutes: 2))
            .pipe(temporaryModel.openWrite());
        final downloadedLength = await temporaryModel.length();
        if (downloadedLength == 0 ||
            (response.contentLength >= 0 &&
                downloadedLength != response.contentLength)) {
          throw HttpException(
            'Downloaded OCR language model $code is empty or incomplete.',
          );
        }
        if (await model.exists()) await model.delete();
        await temporaryModel.rename(model.path);
      } finally {
        client.close(force: true);
        if (await temporaryModel.exists()) await temporaryModel.delete();
      }
    }
    return tessdataDirectory;
  }

  Future<Directory> _createTessdataDirectory() async {
    final appDirectory = await getApplicationSupportDirectory();
    final directory =
        Directory(p.join(appDirectory.path, 'ocr', 'tessdata'));
    await directory.create(recursive: true);
    return directory;
  }
}
