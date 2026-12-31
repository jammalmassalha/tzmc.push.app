import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:tzmc_push/core/api/http_client.dart';
import 'package:tzmc_push/core/services/client_event_telemetry.dart';

class MockHttpClient extends Mock implements HttpClient {}

void main() {
  test('scanner telemetry sends only a unique id and event type', () async {
    final client = MockHttpClient();
    when(
      () => client.post<Map<String, dynamic>>(any(), data: any(named: 'data')),
    ).thenAnswer(
      (_) async => Response<Map<String, dynamic>>(
        requestOptions: RequestOptions(path: '/api/analytics/client-events'),
        statusCode: 202,
      ),
    );
    final telemetry = ClientEventTelemetry(client);
    await telemetry.record(ClientTelemetryEvent.barcode);
    await telemetry.record(ClientTelemetryEvent.ocr);
    await telemetry.record(ClientTelemetryEvent.pushOpen);
    final sent = verify(
      () => client.post<Map<String, dynamic>>(
        '/api/analytics/client-events',
        data: captureAny(named: 'data'),
      ),
    ).captured.cast<Map<String, String>>();
    expect(sent.length, 3);
    expect(sent[0].keys.toSet(), {'eventId', 'eventType'});
    expect(sent[0]['eventType'], 'barcode');
    expect(sent[1]['eventType'], 'ocr');
    expect(sent[2]['eventType'], 'pushOpen');
    expect(sent[0]['eventId'], matches(RegExp(r'^[a-f0-9]{32}$')));
    expect(sent[1]['eventId'], isNot(sent[0]['eventId']));
  });
}
