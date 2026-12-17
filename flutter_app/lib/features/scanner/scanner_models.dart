enum ScanKind { barcode, ocr }

class ScanResult {
  final ScanKind kind;
  final String value;
  final String format;
  final DateTime capturedAt;

  const ScanResult({
    required this.kind,
    required this.value,
    required this.format,
    required this.capturedAt,
  });
}
