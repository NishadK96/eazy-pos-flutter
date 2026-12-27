import 'package:eazy_pos/core/localization/app_localizations.dart';
import 'package:eazy_pos/core/theme/app_theme.dart';
import 'package:eazy_pos/features/auth/auth_controller.dart';
import 'package:eazy_pos/features/cash_register/domain/cash_register_entities.dart';
import 'package:eazy_pos/features/cash_register/presentation/cash_register_controller.dart';
import 'package:eazy_pos/features/home/module_screens.dart';
import 'package:eazy_pos/features/offline_pos/domain/offline_pos_entities.dart';
import 'package:eazy_pos/features/offline_pos/presentation/offline_pos_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Auth extends AuthController {
  @override
  Future<String?> build() async => 'mock';
}

class _Register extends CashRegisterController {
  @override
  Future<CashRegister?> build() async => CashRegister(
    id: '1', locationId: '1', status: 'open', createdAt: DateTime(2026),
    transactions: const [],
  );
}

class _Orders extends OfflinePosController {
  int sends = 0;
  int renewals = 0;
  @override
  Future<void> prepare({
    required String locationId,
    required String cashRegisterId,
    OfflinePosContext? renewFor,
  }) async {
    expect(renewFor?.id, 'mock');
    renewals++;
  }
  @override
  Future<void> syncNow({bool retryKitchenPrints = false}) async {
    sends++;
    throw Exception('Offline context does not belong to this session');
  }

  @override
  Future<OfflinePosState> build() async => OfflinePosState(
    offlineCheckout: true,
    context: OfflinePosContext(
      id: 'mock',
      locationId: '1',
      userId: '3',
      businessId: '7',
      cashRegisterId: '1',
      authorizedUntil: DateTime(2050),
    ),
    queue: [
      for (final status in ['pending', 'print_pending'])
        OfflineSaleRecord(
          localSaleId: status,
          clientTransactionId: status,
          provisionalInvoiceRef: status,
          createdAt: DateTime(2026),
          status: status,
          payload: const {
            '_kind': 'kitchen',
            'sell': {'location_id': 1},
          },
        ),
    ],
  );
}

void main() {
  for (final ar in [false, true]) {
    for (final width in [360.0, 1280.0]) {
      testWidgets('Sync order confirmation $width Arabic=$ar', (tester) async {
        tester.view.physicalSize = Size(width, 840);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final orders = _Orders();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authControllerProvider.overrideWith(_Auth.new),
              cashRegisterControllerProvider.overrideWith(_Register.new),
              offlinePosControllerProvider.overrideWith(() => orders),
            ],
            child: MaterialApp(
              theme: buildTheme(),
              locale: Locale(ar ? 'ar' : 'en'),
              supportedLocales: const [Locale('ar'), Locale('en')],
              localizationsDelegates: const [
                AppLocalizations.delegate,
                ...GlobalMaterialLocalizations.delegates,
              ],
              home: const Scaffold(body: SyncScreen()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text(ar ? 'تحديث بيانات المنشأة' : 'Refresh business data'),
          findsOneWidget,
        );
        final button = find.text(
          ar ? 'إرسال الطلبات إلى EazyERP' : 'Send orders to EazyERP',
        );
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(orders.sends, 0);
        Navigator.pop(tester.element(find.byType(AlertDialog)), false);
        await tester.pumpAndSettle();
        expect(orders.sends, 0);
        expect(tester.takeException(), isNull);
        if (!ar && width == 1280) {
          await tester.tap(button);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Send orders'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(seconds: 6));
          await tester.pumpAndSettle();
          expect(find.textContaining('Offline context does not belong'), findsOneWidget);
          await tester.tap(find.text('Renew saved order access'));
          await tester.pumpAndSettle();
          expect(orders.renewals, 1);
          expect(orders.sends, 1);
        }
      });
    }
  }
}
