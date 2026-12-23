import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'local_ocr_service.dart';

final localOcrServiceProvider = Provider<LocalOcrService>((ref) {
  final service = _createPlatformOcrService();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});

LocalOcrService _createPlatformOcrService() {
  if (kIsWeb) {
    return createLocalOcrService();
  }

  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      return createLocalOcrService();
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
      return UnsupportedLocalOcrService();
  }
}
