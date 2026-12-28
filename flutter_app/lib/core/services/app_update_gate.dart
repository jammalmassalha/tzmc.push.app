import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/http_client.dart';

class AppUpdateGate extends ConsumerStatefulWidget {
  const AppUpdateGate({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<AppUpdateGate> createState() => _AppUpdateGateState();
}

class _AppUpdateGateState extends ConsumerState<AppUpdateGate> {
  bool _updateDialogShown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkForRequiredUpdate());
  }

  Future<void> _checkForRequiredUpdate() async {
    if (kIsWeb) return;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
    if (!isAndroid && !isIOS) return;

    try {
      final httpClient = ref.read(httpClientProvider);
      final response = await httpClient.get<Map<String, dynamic>>(
        '/app/update',
        retryOptions: const RetryOptions(retries: 1, timeout: Duration(seconds: 8)),
      );
      if (!response.isSuccessful || response.data == null) return;

      final packageInfo = await PackageInfo.fromPlatform();
      final buildNumber = int.tryParse(packageInfo.buildNumber) ?? 0;
      final minimumBuild = isAndroid
          ? (response.data!['androidMinimumBuild'] as num?)?.toInt()
          : (response.data!['iosMinimumBuild'] as num?)?.toInt();
      if (minimumBuild == null || buildNumber >= minimumBuild) return;

      final storeUrl = isAndroid
          ? response.data!['androidStoreUrl'] as String?
          : response.data!['iosStoreUrl'] as String?;
      if (!mounted || _updateDialogShown) return;

      _updateDialogShown = true;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('נדרש עדכון'),
            content: const Text(
              'גרסה חדשה של האפליקציה זמינה. יש לעדכן כדי להמשיך ולהשיג את הגרסה האחרונה.',
              textAlign: TextAlign.right,
            ),
            actions: [
              TextButton(
                onPressed: () async {
                  if (storeUrl == null || storeUrl.isEmpty) return;
                  await launchUrl(
                    Uri.parse(storeUrl),
                    mode: LaunchMode.externalApplication,
                  );
                },
                child: const Text('עדכון עכשיו'),
              ),
            ],
          ),
        ),
      );
    } catch (_) {
      // Update checks must never prevent the app from opening.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
