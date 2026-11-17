/// Shared authenticated image widgets.
///
/// On **all platforms** (web, Android, iOS) this uses the app's Dio [HttpClient]
/// to fetch image bytes and render via [Image.memory]. This ensures that session
/// cookies are automatically included in requests.
///
/// **Why Dio on all platforms:**
/// - On **mobile (Android/iOS)** [Image.network] does not send session cookies
/// - On **web** [Image.network] uses `<img>` tags which do NOT send cookies by
///   default due to CORS restrictions (requires `crossOrigin='use-credentials'`
///   to be set, which Flutter doesn't support for Image.network)
///
/// By using Dio consistently on all platforms, we:
/// 1. Automatically include session cookies in image requests
/// 2. Support authenticated image endpoints
/// 3. Provide consistent behavior across web, iOS, and Android
library;

import 'dart:io' show File, Platform;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api/http_client.dart';
import '../../core/config/environment.dart';
import '../../core/utils/toast_utils.dart';
import '../../core/utils/app_storage.dart';

/// Converts a server-issued relative upload path to an absolute URL.
///
/// Upload paths are stored as absolute-path references such as
/// `/notify/uploads/filename.jpg`. Passing them directly to Dio's [get]
/// concatenates them with the configured `baseUrl`
/// (`https://tzmc.app/notify`), and with the origin resolution we get the
/// correct full URL (`https://tzmc.app/notify/uploads/filename.jpg`).
/// Resolving against the origin ensures we build correct absolute URLs.
String resolveToAbsoluteUrl(String url) {
  if (url.startsWith('http://') || url.startsWith('https://')) return url;
  final origin = Uri.parse(Env.current.baseUrl).origin;
  return origin + (url.startsWith('/') ? url : '/$url');
}

String _extractSaveFilename(String url) {
  try {
    final segment = Uri.parse(url)
        .pathSegments
        .lastWhere((s) => s.isNotEmpty, orElse: () => '');
    final decoded = Uri.decodeComponent(segment);
    if (decoded.isNotEmpty) return decoded;
  } catch (_) {}
  return 'file_${DateTime.now().millisecondsSinceEpoch}';
}

String _sanitizeSaveFilename(String name) {
  final normalized = name.replaceAll('\\', '/');
  final segments = normalized.split('/').where((segment) => segment.isNotEmpty).toList();
  final basename = segments.isNotEmpty ? segments.last : null;
  final candidate = (basename ?? name).replaceAll('\u0000', '');
  final safe = candidate.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
  if (safe.isEmpty || safe == '.' || safe == '..') {
    return 'file_${DateTime.now().millisecondsSinceEpoch}';
  }
  return safe;
}

Future<File> _createUniqueFile(String filename) async {
  final dir = await resolveWritableAppDirectory(subdirectory: 'downloads');
  final safeName = _sanitizeSaveFilename(filename);
  final file = File('${dir.path}/$safeName');
  if (!await file.exists()) return file;

  final dot = safeName.lastIndexOf('.');
  final hasExt = dot > 0 && dot < safeName.length - 1;
  final base = hasExt ? safeName.substring(0, dot) : safeName;
  final ext = hasExt ? safeName.substring(dot) : '';
  final suffix = DateTime.now().millisecondsSinceEpoch;
  return File('${dir.path}/${base}_$suffix$ext');
}

bool isAuthenticatedUploadUrl(String url) {
  final resolved = resolveToAbsoluteUrl(url);
  final uri = Uri.tryParse(resolved);
  if (uri == null) return false;
  final path = uri.path.toLowerCase();
  return path.startsWith('/notify/uploads/') || path.startsWith('/uploads/');
}

Future<bool> openAuthenticatedFileExternally(BuildContext context, String url) async {
  final resolvedUrl = resolveToAbsoluteUrl(url);
  final uri = Uri.tryParse(resolvedUrl);
  if (uri == null) return false;
  if (kIsWeb) {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  if (!isAuthenticatedUploadUrl(resolvedUrl)) {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  // For authenticated upload URLs, never fall back to launchUrl with the
  // server URI. The device browser does not share the app's session cookie, so
  // opening the URL in a browser would return 401 "Authentication required"
  // and the user would see "not authorized". Return false instead so callers
  // can show an appropriate error message.
  try {
    final container = ProviderScope.containerOf(context, listen: false);
    final client = container.read(httpClientProvider);
    final response = await client.get<List<int>>(
      resolvedUrl,
      options: Options(responseType: ResponseType.bytes),
    );
    if (response.statusCode != 200 || response.data == null) {
      return false;
    }
    final file = await _createUniqueFile(_extractSaveFilename(resolvedUrl));
    await file.writeAsBytes(Uint8List.fromList(response.data!), flush: true);
    final isPdf = file.path.toLowerCase().endsWith('.pdf');
    // On iOS, use launchUrl with a file:// URI so the system opens the PDF in
    // the browser / Quick Look viewer directly – always available and fast.
    // On Android 7+, file:// URIs cannot be shared with other apps without a
    // FileProvider, so we use open_filex which handles content:// wrapping.
    // Passing the explicit MIME type for PDFs lets Android offer Chrome as a
    // handler, avoiding "no app found" errors on devices without a PDF viewer.
    bool opened = false;
    if (isPdf && !kIsWeb && Platform.isIOS) {
      try {
        opened = await launchUrl(
          Uri.file(file.path),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {}
    }
    if (!opened) {
      final result = await OpenFilex.open(
        file.path,
        type: isPdf ? 'application/pdf' : null,
      );
      if (result.type != ResultType.done) {
        showTopToast(context, 'הקובץ נשמר ב: ${file.path}');
      }
    }
    return true;
  } catch (e) {
    debugPrint('[openAuthenticatedFileExternally] Download/write/open failed: $e');
    return false;
  }
}

/// Fetches an image from an authenticated endpoint and renders it.
///
/// Uses Dio on all platforms (web, iOS, Android) to include session cookies
/// automatically in the request. This ensures authenticated endpoints work
/// correctly across all platforms.
class AuthenticatedNetworkImage extends ConsumerStatefulWidget {
  final String url;
  final String? localFilePath;
  final double? width;
  final double? height;
  final BoxFit fit;
  final int? cacheWidth;

  const AuthenticatedNetworkImage({
    super.key,
    required this.url,
    this.localFilePath,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.cacheWidth,
  });

  @override
  ConsumerState<AuthenticatedNetworkImage> createState() =>
      _AuthenticatedNetworkImageState();
}

class _AuthenticatedNetworkImageState
    extends ConsumerState<AuthenticatedNetworkImage> {
  Uint8List? _bytes;
  bool _loading = true;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _loadViaDio();
  }

  @override
  void didUpdateWidget(AuthenticatedNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      setState(() {
        _bytes = null;
        _loading = true;
        _error = false;
      });
      _loadViaDio();
    }
  }

  Future<void> _loadViaDio() async {
    try {
      final client = ref.read(httpClientProvider);
      final url = resolveToAbsoluteUrl(widget.url);
      final response = await client.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      if (!mounted) return;
      if (response.statusCode == 200 && response.data != null) {
        setState(() {
          _bytes = Uint8List.fromList(response.data!);
          _loading = false;
        });
      } else {
        setState(() {
          _loading = false;
          _error = true;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width ?? 200;
    final h = widget.height ?? 150;
    final cacheWidth = widget.cacheWidth ??
        (w * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 400).toInt();
    if (!kIsWeb &&
        widget.localFilePath != null &&
        File(widget.localFilePath!).existsSync()) {
      return Image.file(
        File(widget.localFilePath!),
        width: w,
        height: h,
        fit: widget.fit,
        cacheWidth: cacheWidth,
      );
    }

    // On all platforms: render bytes fetched via Dio (includes cookies).
    // Note: Image.network on web does NOT send cookies by default, so we must
    // use Dio for authenticated endpoints to include session cookies.
    if (_loading) {
      return Container(
        width: w,
        height: h,
        color: Colors.grey[200],
        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    if (_error || _bytes == null) {
      return Container(
        width: w,
        height: h,
        color: Colors.grey[300],
        child: const Icon(Icons.broken_image, size: 48),
      );
    }
    return Image.memory(
      _bytes!,
      width: w,
      height: h,
      fit: widget.fit,
      cacheWidth: cacheWidth,
      errorBuilder: (_, __, ___) => Container(
        width: w,
        height: h,
        color: Colors.grey[300],
        child: const Icon(Icons.broken_image, size: 48),
      ),
    );
  }
}

/// A [CircleAvatar]-like widget that loads an image via Dio on all platforms
/// (web, iOS, Android). Falls back to [fallback] when [url] is null/empty or
/// the request fails.
///
/// Uses Dio to ensure session cookies are included in authenticated image
/// requests. This provides consistent behavior across all platforms.
class AuthenticatedCircleAvatar extends ConsumerStatefulWidget {
  final String? url;
  final double radius;
  final Widget fallback;

  const AuthenticatedCircleAvatar({
    super.key,
    required this.url,
    required this.radius,
    required this.fallback,
  });

  @override
  ConsumerState<AuthenticatedCircleAvatar> createState() =>
      _AuthenticatedCircleAvatarState();
}

class _AuthenticatedCircleAvatarState
    extends ConsumerState<AuthenticatedCircleAvatar> {
  Uint8List? _bytes;
  bool _loading = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    final url = widget.url?.trim();
    if (url != null && url.isNotEmpty) {
      _loadViaDio(url);
    }
  }

  @override
  void didUpdateWidget(AuthenticatedCircleAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      setState(() {
        _bytes = null;
        _error = false;
      });
      final url = widget.url?.trim();
      if (url != null && url.isNotEmpty) {
        _loadViaDio(url);
      }
    }
  }

  Future<void> _loadViaDio(String url) async {
    setState(() => _loading = true);
    try {
      final client = ref.read(httpClientProvider);
      final resolved = resolveToAbsoluteUrl(url);
      final response = await client.get<List<int>>(
        resolved,
        options: Options(responseType: ResponseType.bytes),
      );
      if (!mounted) return;
      if (response.statusCode == 200 && response.data != null) {
        setState(() {
          _bytes = Uint8List.fromList(response.data!);
          _loading = false;
        });
      } else {
        setState(() {
          _loading = false;
          _error = true;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final diameter = widget.radius * 2;
    final cacheWidth =
        (diameter * MediaQuery.devicePixelRatioOf(context)).round().clamp(1, 200).toInt();
    final trimmedUrl = widget.url?.trim();

    if (trimmedUrl == null || trimmedUrl.isEmpty) {
      return SizedBox(
        width: diameter,
        height: diameter,
        child: widget.fallback,
      );
    }

    // On web: render bytes fetched via Dio (same as mobile, to include cookies).
    // Note: Image.network on web does NOT send cookies by default, so we must
    // use Dio for authenticated endpoints.
    if (kIsWeb) {
      if (_loading) {
        return SizedBox(
          width: diameter,
          height: diameter,
          child: Container(
            color: Colors.grey[200],
            child: const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        );
      }
      if (_error || _bytes == null) {
        return SizedBox(
          width: diameter,
          height: diameter,
          child: widget.fallback,
        );
      }
      return SizedBox(
        width: diameter,
        height: diameter,
        child: ClipOval(
          child: Image.memory(
            _bytes!,
            width: diameter,
            height: diameter,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth,
            errorBuilder: (_, __, ___) => widget.fallback,
          ),
        ),
      );
    }

    // Mobile: render bytes fetched via Dio.
    return SizedBox(
      width: diameter,
      height: diameter,
      child: ClipOval(
        child: (_error || (_bytes == null && !_loading))
            ? widget.fallback
            : _loading
                ? Container(
                    color: Colors.grey[200],
                    child: const Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : Image.memory(
                    _bytes!,
                    width: diameter,
                    height: diameter,
                    fit: BoxFit.cover,
                    cacheWidth: cacheWidth,
                    errorBuilder: (_, __, ___) => widget.fallback,
                  ),
      ),
    );
  }
}
