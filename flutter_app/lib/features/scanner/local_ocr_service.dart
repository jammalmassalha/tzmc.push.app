export 'local_ocr_contract.dart';
export 'local_ocr_stub.dart'
    if (dart.library.io) 'local_ocr_mobile.dart'
    if (dart.library.js_interop) 'local_ocr_web.dart';
