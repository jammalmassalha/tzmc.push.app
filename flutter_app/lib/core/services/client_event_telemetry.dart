import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/http_client.dart';

enum ClientTelemetryEvent { barcode, ocr, pushOpen, pushForegroundReceived }

final clientEventTelemetryProvider = Provider<ClientEventTelemetry>((ref) {
  return ClientEventTelemetry(ref.watch(httpClientProvider));
});

class ClientEventTelemetry {
  ClientEventTelemetry(this._client);

  final HttpClient _client;

  Future<void> record(ClientTelemetryEvent event) async {
    try {
      final random = Random.secure();
      final eventId = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      final response = await _client.post<Map<String, dynamic>>(
        '/api/analytics/client-events',
        data: {'eventId': eventId, 'eventType': event.name},
      );
      if (!response.isSuccessful) {
        debugPrint(
          '[ANALYTICS] Client event not recorded: ${response.statusCode}',
        );
      }
    } catch (error) {
      debugPrint('[ANALYTICS] Client event not recorded: $error');
    }
  }
}
