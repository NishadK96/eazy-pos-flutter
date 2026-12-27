import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eazy_pos/features/offline_pos/data/offline_pos_storage.dart';
import 'package:eazy_pos/features/offline_pos/domain/offline_pos_entities.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('offline catalog and pending sale survive a cold restart', () async {
    final storage = OfflinePosStorage();
    final expires = DateTime.now().add(const Duration(days: 2));
    final state = OfflinePosState(
      context: OfflinePosContext(
        id: 'context-1',
        locationId: '1',
        cashRegisterId: '12',
        authorizedUntil: expires,
        businessId: '7',
        userId: '3',
      ),
      catalog: OfflineCatalog(
        products: const [
          Product(
            id: '88',
            name: 'Coffee',
            sku: 'SKU-88',
            barcode: 'SKU-88',
            categoryId: '',
            purchasePrice: 0,
            sellingPrice: 1150,
            stock: 9,
            minimumStock: 0,
            variationId: '91',
            taxPercent: 15,
            taxId: '4',
            modifierGroups: [
              ModifierGroup(
                id: '78',
                name: 'Milk',
                isRequired: true,
                minSelections: 1,
                maxSelections: 1,
                options: [
                  ModifierOption(
                    variationId: '401',
                    name: 'Oat milk',
                    priceAdjustment: 250,
                  ),
                ],
              ),
            ],
          ),
        ],
        customers: const [Customer(id: '25', name: 'Walk-in Customer')],
        locations: const [BusinessLocation(id: '1', name: 'Main')],
        paymentOptions: const [PaymentOption(code: 'cash', label: 'Cash')],
        taxes: const [LookupOption(id: '4', name: 'VAT', value: 15)],
        changesCursor: 1402,
        allowOverselling: true,
        cachedAt: DateTime(2026, 8, 27),
      ),
      queue: [
        OfflineSaleRecord(
          localSaleId: 'sale-1',
          clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a001',
          provisionalInvoiceRef: 'OFF-000001',
          createdAt: DateTime(2026, 8, 27),
          payload: const {'document_type': 'sale', 'location_id': 1},
        ),
      ],
    );

    await storage.save(state);
    expect(await storage.canResumeOffline(), isTrue);
    const channel = MethodChannel('test/checkout');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('offline_print_sequence_70_74', 42);
    final old = prefs.getString('offline_pos_queue_v1')!;
    final rows = jsonDecode(old) as List;
    rows.add({
      ...rows.first as Map,
      'local_sale_id': 'other',
      'unknown': 'preserve',
    });
    await prefs.setString('offline_pos_queue_v1', jsonEncode(rows));
    String? disk;
    var fail = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'next') return (call.arguments as int) + 1;
          if (call.method == 'read') return disk;
          if (fail) return false;
          expect(call.arguments['previous'], disk);
          disk = call.arguments['payload'] as String;
          return true;
        });
    final android = OfflinePosStorage(androidStorage: channel);
    expect(await android.nextAnasSequence(), 43);
    await android.saveQueue(state.queue, context: state.context!);
    expect((jsonDecode(disk!) as List).last['unknown'], 'preserve');
    expect(prefs.getString('offline_pos_queue_v1'), jsonEncode(rows));
    expect(
      (await OfflinePosStorage(androidStorage: channel).load()).queue.length,
      2,
    );
    fail = true;
    final previous = disk;
    disk = '[]';
    await expectLater(
      android.saveQueue(state.queue, context: state.context!),
      throwsStateError,
    );
    expect(disk, '[]');
    disk = previous;
    fail = false;
    final backlog = [
      for (var i = 0; i < 418; i++)
        {
          ...rows.first as Map,
          'local_sale_id': 'pending-$i',
          'client_transaction_id': 'client-$i',
          'unknown': 'preserve-$i',
        },
    ];
    disk = jsonEncode(backlog);
    expect(disk!.length, greaterThan(65536));
    await android.saveQueue(state.queue, context: state.context!);
    final after = jsonDecode(disk!) as List;
    expect(after.take(418), backlog);
    expect(after.last['client_transaction_id'], state.queue.single.clientTransactionId);
    disk = previous;
    await prefs.setString('offline_pos_queue_v1', old);
    final restored = await OfflinePosStorage().load();

    expect(restored.context?.id, 'context-1');
    expect(restored.context?.active, isTrue);
    expect(restored.catalog.products.single.name, 'Coffee');
    expect(restored.catalog.products.single.sellingPrice, 1150);
    expect(
      restored
          .catalog
          .products
          .single
          .modifierGroups
          .single
          .options
          .single
          .name,
      'Oat milk',
    );
    expect(
      restored
          .catalog
          .products
          .single
          .modifierGroups
          .single
          .options
          .single
          .priceAdjustment,
      250,
    );
    expect(restored.catalog.customers.single.id, '25');
    expect(restored.catalog.changesCursor, 1402);
    expect(restored.catalog.allowOverselling, isTrue);
    expect(restored.queue.single.provisionalInvoiceRef, 'OFF-000001');
    expect(restored.pendingCount, 1);

    await storage.disableOfflineResume();
    expect(await storage.canResumeOffline(), isFalse);
    expect((await storage.load()).queue, hasLength(1));
  });
}
