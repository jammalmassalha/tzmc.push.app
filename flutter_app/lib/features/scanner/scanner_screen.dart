import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'scanner_models.dart';
import 'scanner_providers.dart';
import '../../core/services/client_event_telemetry.dart';

class ScannerScreen extends ConsumerStatefulWidget {
  final ValueChanged<ScanResult>? onResult;

  const ScannerScreen({super.key, this.onResult});

  @override
  ConsumerState<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends ConsumerState<ScannerScreen> {
  final MobileScannerController _scannerController = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  final ImagePicker _imagePicker = ImagePicker();
  String? _barcodeValue;
  String _barcodeFormat = '';
  String _recognizedText = '';
  String _selectedOcrLanguage = 'heb+eng';
  Uint8List? _imageBytes;
  bool _isRecognizing = false;

  @override
  void dispose() {
    unawaited(_scannerController.dispose());
    super.dispose();
  }

  void _handleBarcodeCapture(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue?.trim();
      if (value == null || value.isEmpty || value == _barcodeValue) continue;
      setState(() {
        _barcodeValue = value;
        _barcodeFormat = barcode.format.name;
      });
      unawaited(
        ref
            .read(clientEventTelemetryProvider)
            .record(ClientTelemetryEvent.barcode),
      );
      break;
    }
  }

  Future<void> _toggleTorch() async {
    try {
      await _scannerController.toggleTorch();
    } catch (error) {
      _showMessage('לא ניתן להפעיל את הפנס: $error');
    }
  }

  Future<void> _switchCamera() async {
    try {
      await _scannerController.switchCamera();
    } catch (error) {
      _showMessage('לא ניתן להחליף מצלמה: $error');
    }
  }

  Future<void> _setScannerActive(bool active) async {
    final scannerState = _scannerController.value;
    if (active
        ? scannerState.isRunning || scannerState.isStarting
        : !scannerState.isRunning) {
      return;
    }

    try {
      if (active) {
        await _scannerController.start();
      } else {
        await _scannerController.stop();
      }
    } catch (error) {
      if (mounted) _showMessage('לא ניתן לעדכן את מצב המצלמה: $error');
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final image = await _imagePicker.pickImage(source: source);
      if (image == null || !mounted) return;

      setState(() {
        _isRecognizing = true;
        _recognizedText = '';
      });

      final bytes = await image.readAsBytes();
      final service = ref.read(localOcrServiceProvider);
      final text = kIsWeb
          ? await service.extractTextFromBytes(
              bytes,
              language: _selectedOcrLanguage,
            )
          : await service.extractTextFromFilePath(
              image.path,
              language: _selectedOcrLanguage,
            );
      if (!mounted) return;
      unawaited(
        ref.read(clientEventTelemetryProvider).record(ClientTelemetryEvent.ocr),
      );
      setState(() {
        _imageBytes = bytes;
        _recognizedText = text.trim();
      });
      if (_recognizedText.isEmpty) {
        _showMessage('לא זוהה טקסט בתמונה.');
      }
    } catch (error) {
      if (mounted) _showMessage('זיהוי הטקסט נכשל: $error');
    } finally {
      if (mounted) {
        setState(() {
          _isRecognizing = false;
        });
      }
    }
  }

  Future<void> _copyText(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) _showMessage('הטקסט הועתק.');
  }

  void _returnResult(ScanResult result) {
    final onResult = widget.onResult;
    if (onResult != null) {
      onResult(result);
      return;
    }
    Navigator.of(context).pop(result);
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: DefaultTabController(
        length: 2,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('סריקת ברקוד וזיהוי טקסט'),
            bottom: TabBar(
              onTap: (index) => unawaited(_setScannerActive(index == 0)),
              tabs: [
                Tab(text: 'ברקוד / QR', icon: Icon(Icons.qr_code_scanner)),
                Tab(
                  text: 'זיהוי טקסט',
                  icon: Icon(Icons.document_scanner_outlined),
                ),
              ],
            ),
          ),
          body: SafeArea(
            bottom: true,
            child: TabBarView(children: [_buildBarcodeTab(), _buildOcrTab()]),
          ),
        ),
      ),
    );
  }

  Widget _buildBarcodeTab() {
    return Column(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: MobileScanner(
              controller: _scannerController,
              onDetect: _handleBarcodeCapture,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!kIsWeb)
                    IconButton.filledTonal(
                      tooltip: 'פנס',
                      onPressed: _toggleTorch,
                      icon: const Icon(Icons.flashlight_on_outlined),
                    ),
                  const SizedBox(width: 12),
                  IconButton.filledTonal(
                    tooltip: 'החלפת מצלמה',
                    onPressed: _switchCamera,
                    icon: const Icon(Icons.flip_camera_android_outlined),
                  ),
                ],
              ),
              if (_barcodeValue case final value?) ...[
                const SizedBox(height: 8),
                SelectableText(
                  '$_barcodeFormat: $value',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _copyText(value),
                      icon: const Icon(Icons.copy),
                      label: const Text('העתקה'),
                    ),
                    FilledButton.icon(
                      onPressed: () => _returnResult(
                        ScanResult(
                          kind: ScanKind.barcode,
                          value: value,
                          format: _barcodeFormat,
                          capturedAt: DateTime.now(),
                        ),
                      ),
                      icon: const Icon(Icons.check),
                      label: const Text('השתמש בערך'),
                    ),
                  ],
                ),
              ] else
                const Text(
                  'כוונו את המצלמה אל ברקוד או קוד QR.',
                  textAlign: TextAlign.center,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOcrTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'זיהוי OCR תומך בטקסט Unicode (UTF-8) בעברית, בערבית ובאנגלית. '
          'מודלי השפה כלולים באפליקציה ועיבוד התמונה מתבצע במכשיר או בדפדפן; '
          'התמונה אינה נשלחת לשרת.',
          style: Theme.of(context).textTheme.bodyMedium,
          textAlign: TextAlign.start,
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: _selectedOcrLanguage,
          decoration: const InputDecoration(
            labelText: 'שפת זיהוי',
            border: OutlineInputBorder(),
          ),
          items: const [
            DropdownMenuItem(value: 'heb+eng', child: Text('עברית ואנגלית')),
            DropdownMenuItem(value: 'eng', child: Text('English')),
            DropdownMenuItem(value: 'ara', child: Text('العربية')),
            DropdownMenuItem(
              value: 'ara+eng',
              child: Text('العربية والإنجليزية'),
            ),
          ],
          onChanged: _isRecognizing
              ? null
              : (language) {
                  if (language == null) return;
                  setState(() {
                    _selectedOcrLanguage = language;
                  });
                },
        ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _isRecognizing
                  ? null
                  : () => _pickImage(ImageSource.camera),
              icon: const Icon(Icons.camera_alt_outlined),
              label: const Text('צילום תמונה'),
            ),
            OutlinedButton.icon(
              onPressed: _isRecognizing
                  ? null
                  : () => _pickImage(ImageSource.gallery),
              icon: const Icon(Icons.photo_library_outlined),
              label: const Text('בחירת תמונה'),
            ),
          ],
        ),
        if (_isRecognizing) ...[
          const SizedBox(height: 20),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 8),
          const Text('מזהה טקסט מקומית…', textAlign: TextAlign.center),
        ],
        if (_imageBytes case final bytes?) ...[
          const SizedBox(height: 16),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.memory(bytes, height: 200, fit: BoxFit.contain),
          ),
        ],
        if (_recognizedText.isNotEmpty) ...[
          const SizedBox(height: 16),
          Directionality(
            textDirection:
                _selectedOcrLanguage.startsWith('heb') ||
                    _selectedOcrLanguage.startsWith('ara')
                ? TextDirection.rtl
                : TextDirection.ltr,
            child: SelectionArea(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(_recognizedText),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _copyText(_recognizedText),
                icon: const Icon(Icons.copy),
                label: const Text('העתקה'),
              ),
              FilledButton.icon(
                onPressed: () => _returnResult(
                  ScanResult(
                    kind: ScanKind.ocr,
                    value: _recognizedText,
                    format: 'text',
                    capturedAt: DateTime.now(),
                  ),
                ),
                icon: const Icon(Icons.check),
                label: const Text('השתמש בטקסט'),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
