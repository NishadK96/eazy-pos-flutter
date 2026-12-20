import 'package:eazy_pos/features/settings/application/payment_method_settings_controller.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const standard = [
    PaymentOption(code: 'cash', label: 'Cash'),
    PaymentOption(code: 'card', label: 'Card'),
    PaymentOption(code: 'cheque', label: 'Cheque'),
    PaymentOption(code: 'bank_transfer', label: 'Bank Transfer'),
    PaymentOption(code: 'other', label: 'Other'),
    PaymentOption(code: 'credit', label: 'Credit sale'),
    PaymentOption(code: 'due', label: 'Due'),
  ];
  final offline = [
    ...standard,
    for (var i = 1; i <= 7; i++)
      PaymentOption(code: 'custom_pay_$i', label: 'Custom Payment $i'),
  ];

  test('first kitchen checkout restores saved filters in both modes', () async {
    SharedPreferences.setMockInitialValues({
      'eazy_pos_payment_method_settings':
          '{"disabled_codes":["cheque","bank_transfer","other"]}',
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(paymentMethodSettingsProvider.notifier);
    final settings = await controller.loadedSettings();
    for (final options in [standard, offline]) {
      expect(settings.kitchenPaymentOptions(options).map((p) => p.code), [
        'cash',
        'card',
      ]);
    }
    await controller.setEnabled('card', false);
    final updated = await controller.loadedSettings();
    expect(updated.kitchenPaymentOptions(offline).single.code, 'cash');
  });

  test('preserves names and order without adding unavailable methods', () {
    const settings = PaymentMethodSettings(
      order: ['card', 'cash'],
      labels: {'card': 'Mada'},
      disabledCodes: {'cheque', 'bank_transfer', 'other'},
    );
    expect(settings.kitchenPaymentOptions(offline).map((p) => p.label), [
      'Mada',
      'Cash',
    ]);
    expect(
      settings.kitchenPaymentOptions([standard.first]).single.code,
      'cash',
    );
    expect(settings.kitchenPaymentOptions(offline.skip(2).toList()), isEmpty);
  });
}
