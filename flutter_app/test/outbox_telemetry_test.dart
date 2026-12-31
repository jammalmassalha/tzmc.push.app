import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tzmc_push/core/api/http_client.dart';
import 'package:tzmc_push/core/database/chat_database.dart';
import 'package:tzmc_push/core/services/outbox_telemetry.dart';
import 'package:tzmc_push/core/utils/device_id.dart';

class MockHttpClient extends Mock implements HttpClient {}

class MockDatabase extends Mock implements ChatDatabase {}

void main() {
  test(
    'outbox reports contain counts and installation id but no message content',
    () async {
      SharedPreferences.setMockInitialValues({
        kDeviceIdStorageKey: 'dev_1798632000000_0123456789abcdef',
      });
      resetDeviceIdCacheForTesting();
      final client = MockHttpClient();
      final database = MockDatabase();
      when(
        () => database.getOutboxCounts(),
      ).thenAnswer((_) async => (pending: 4, retrying: 2));
      when(
        () =>
            client.post<Map<String, dynamic>>(any(), data: any(named: 'data')),
      ).thenAnswer(
        (_) async => Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: '/api/analytics/client-outbox'),
          statusCode: 202,
        ),
      );
      await OutboxTelemetry(database, client).report();
      final data = verify(
        () => client.post<Map<String, dynamic>>(
          '/api/analytics/client-outbox',
          data: captureAny(named: 'data'),
        ),
      ).captured.single;
      expect(data, {
        'deviceId': 'dev_1798632000000_0123456789abcdef',
        'pending': 4,
        'retrying': 2,
      });
      resetDeviceIdCacheForTesting();
    },
  );
}
