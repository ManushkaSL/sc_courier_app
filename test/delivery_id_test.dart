import 'package:flutter_test/flutter_test.dart';
import 'package:sc_courier/services/supabase_service.dart';

void main() {
  group('SupabaseService.parseDeliveryId', () {
    test('a bare id is a delivery.del_id', () {
      final ref = SupabaseService.parseDeliveryId('5');
      expect(ref.isPersonal, isFalse);
      expect(ref.key, '5');
    });

    test('a PD- id is a personal_delivery.pd_id', () {
      final ref = SupabaseService.parseDeliveryId('PD-5');
      expect(ref.isPersonal, isTrue);
      expect(ref.key, '5');
    });

    test('the same number from each table never collides', () {
      final legacy = SupabaseService.parseDeliveryId('5');
      final personal = SupabaseService.parseDeliveryId(
        SupabaseService.personalDeliveryAppId(5),
      );
      expect(legacy.isPersonal, isNot(personal.isPersonal));
      expect(legacy.key, personal.key);
    });

    test('prefix match ignores case and surrounding spaces', () {
      final ref = SupabaseService.parseDeliveryId('  pd-12 ');
      expect(ref.isPersonal, isTrue);
      expect(ref.key, '12');
    });

    test('a prefix with no number yields an empty key', () {
      expect(SupabaseService.parseDeliveryId('PD-').key, isEmpty);
    });
  });
}
