import 'package:flutter_test/flutter_test.dart';
import 'package:tzmc_push/core/models/helpdesk_models.dart';

void main() {
  group('HelpdeskUser status parsing', () {
    HelpdeskUser parseWithStatus(Object? status) => HelpdeskUser.fromJson({
          'id': 1,
          'username': '0546799693',
          'role': 'Admin',
          'department': 'מערכות מידע',
          'status': status,
        });

    test('parses active status representations as active', () {
      expect(parseWithStatus('Active').isActive, isTrue);
      expect(parseWithStatus('פעיל').isActive, isTrue);
      expect(parseWithStatus(true).isActive, isTrue);
      expect(parseWithStatus(1).isActive, isTrue);
    });

    test('parses inactive status representations as inactive', () {
      expect(parseWithStatus('Inactive').isActive, isFalse);
      expect(parseWithStatus('לא פעיל').isActive, isFalse);
      expect(parseWithStatus(false).isActive, isFalse);
      expect(parseWithStatus(0).isActive, isFalse);
    });

    test('defaults a missing status to the backend default of active', () {
      final user = HelpdeskUser.fromJson({
        'id': 1,
        'username': '0546799693',
        'role': 'Admin',
        'department': 'מערכות מידע',
      });

      expect(user.isActive, isTrue);
    });
  });
}
