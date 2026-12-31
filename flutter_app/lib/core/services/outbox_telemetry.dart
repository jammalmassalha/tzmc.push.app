import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/http_client.dart';
import '../database/chat_database.dart';
import '../utils/device_id.dart';

final outboxTelemetryProvider = Provider<OutboxTelemetry>((ref) {
  return OutboxTelemetry(
    ref.watch(chatDatabaseProvider),
    ref.watch(httpClientProvider),
  );
});

class OutboxTelemetry {
  OutboxTelemetry(this._database, this._client);

  final ChatDatabase _database;
  final HttpClient _client;

  Future<void> report() async {
    try {
      final deviceId = await ensureDeviceId();
      if (deviceId.isEmpty) {
        debugPrint('[ANALYTICS] Outbox report omitted: device id unavailable');
        return;
      }
      final counts = await _database.getOutboxCounts();
      final response = await _client.post<Map<String, dynamic>>(
        '/api/analytics/client-outbox',
        data: {
          'deviceId': deviceId,
          'pending': counts.pending,
          'retrying': counts.retrying,
        },
      );
      if (!response.isSuccessful) {
        debugPrint('[ANALYTICS] Outbox report failed: ${response.statusCode}');
      }
    } catch (error) {
      debugPrint('[ANALYTICS] Outbox report failed: $error');
    }
  }
}
