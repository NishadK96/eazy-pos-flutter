import 'package:eazy_pos/features/kitchen/application/anas_offline_kot.dart';
import 'package:eazy_pos/features/printers/application/printer_document_service.dart';

import 'package:eazy_pos/features/offline_pos/data/offline_pos_storage.dart';
import 'package:eazy_pos/features/offline_pos/domain/offline_pos_entities.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/core/network/api_provider.dart';
import 'package:eazy_pos/features/auth/auth_controller.dart';
import 'package:eazy_pos/features/offline_pos/presentation/offline_pos_controller.dart';
import 'package:eazy_pos/features/store/app_store.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAuthController extends AuthController {
  @override
  Future<String?> build() async => 'test-access-token';
}

class _OfflineApi extends Api {
  _OfflineApi();

  int syncCalls = 0;
  final kitchenSales = <Map<String,dynamic>>[];
  @override
  Future<Map<String,dynamic>> createSalePayload({
    required String accessToken,
    required Map<String,dynamic> sell,
    bool requestKitchenReceipt = false,
  }) async {
    kitchenSales.add(sell);
    return {'transaction_id': 555};
  }


  @override
  Future<List<PaymentOption>> paymentOptions(String token) async => const [
    PaymentOption(code: 'cash', label: 'Cash'),
    PaymentOption(code: 'bank_transfer', label: 'Bank transfer'),
  ];

  @override
  Future<Map<String, dynamic>> offlineBootstrap({
    required String accessToken,
    required String locationId,
    required String cashRegisterId,
    String? contextId,
    int productCursor = 0,
    int customerCursor = 0,
  }) async => {
    'context': {
      'id': 'context-1',
      'location_id': 1,
      'cash_register_id': 12,
      'business_id': 7,
      'user_id': 3,
      'authorized_until': DateTime.now()
          .add(const Duration(days: 2))
          .toIso8601String(),
    },
    'bootstrap': {
      'products': {
        'items': [
          {
            'id': 88,
            'name': 'Coffee',
            'sku': 'SKU-88',
            'unit_id': 1,
            'tax_id': 4,
            'variations': [
              {
                'id': 91,
                'sub_sku': 'SKU-88',
                'sell_price_inc_tax': 11.50,
                'stock': 9,
              },
            ],
          },
        ],
        'next_cursor': 88,
        'has_more': false,
      },
      'customers': {
        'items': [
          {'id': 25, 'name': 'Walk-in Customer'},
        ],
        'next_cursor': 25,
        'has_more': false,
      },
      'locations': [
        {'id': 1, 'name': 'Main'},
      ],
      'payment_methods': {'cash': 'Cash', 'card': 'Card'},
      'taxes': [
        {'id': 4, 'name': 'VAT', 'amount': 15},
      ],
      'changes_cursor': 1402,
    },
  };

  @override
  Future<Map<String, dynamic>> syncOfflineSales({
    required String accessToken,
    required String contextId,
    required List<Map<String, dynamic>> batch,
  }) async {
    syncCalls++;
    return {
      'data': [
        {
          'client_transaction_id': batch.single['client_transaction_id'],
          'status': 'synchronized',
          'server_transaction_id': 501,
          'official_invoice_no': 'INV-00501',
          'zatca_status': 'ACCEPTED',
        },
      ],
    };
  }
}

ProviderContainer _container(_OfflineApi api) => ProviderContainer(
  overrides: [
    apiProvider.overrideWithValue(api),
    authControllerProvider.overrideWith(_FakeAuthController.new),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Anas reserves one offline KOT before printing and skips it after restart', () async {
    final api = _OfflineApi();
    final context = OfflinePosContext(id:'anas',locationId:'74',cashRegisterId:'12',
        businessId:'70',userId:'3',authorizedUntil:DateTime.now().add(const Duration(days:1)));
    await OfflinePosStorage().save(OfflinePosState(context:context, catalog:const OfflineCatalog()));
    Future<ProviderContainer> start() async {
      final c = _container(api);
      addTearDown(c.dispose);

      await c.read(offlinePosControllerProvider.future);
      return c;
    }
    final c = await start();
    const product = Product(id:'88',variationId:'91',name:'Coffee',sku:'coffee',
        barcode:'',categoryId:'',purchasePrice:0,sellingPrice:100,stock:1,minimumStock:0);
    var tickets = 0;
    final sale = await c.read(offlinePosControllerProvider.notifier).queueKitchenOrder(
      locationId:'74',customer:const Customer(id:'1',name:'Walk-in',phone:''),
      lines:[CartLine(product:product,itemNote:'No sugar')],
      clientTransactionId:'test-local',saleNote:'Takeaway',status:'final',
      onLocalKotReserved: () { tickets++; });
    expect(tickets,1);
    expect(api.kitchenSales,isEmpty);
    final job = anasOfflineKot(sale);
    expect(job.printer.id,'11');
    expect(job.transactionId,'74-000001');
    expect(sale.invoiceNo, startsWith('OFF-K-'));
    expect(sale.copyWith().offlinePrintRef, job.transactionId);
    expect(job.items.single.note,'No sugar');
    expect(await PrinterDocumentService.kitchenTicket(job),isNotEmpty);
    final restarted = await start();
    expect(restarted.read(offlinePosControllerProvider).requireValue.queue.single.payload['_skip_kitchen_print'],true);
    final ctrl = restarted.read(offlinePosControllerProvider.notifier);
    await ctrl.syncNow();
    await ctrl.syncNow();
    expect(api.kitchenSales,hasLength(1));
    expect(api.kitchenSales.single.containsKey('_local_kot'),false);
    expect(restarted.read(offlinePosControllerProvider).requireValue.queue.single.status,'synchronized');
  });



  test(
    'dismisses only confirmed kitchen print requests and persists the queue',
    () async {
      OfflineSaleRecord order(String id, String status, {String? serverId}) =>
          OfflineSaleRecord(
            localSaleId: id,
            clientTransactionId: id,
            provisionalInvoiceRef: id,
            createdAt: DateTime(2026),
            payload: const {'_kind': 'kitchen'},
            status: status,
            message: 'Previous attempt failed',
            serverId: serverId,
          );

      final storage = OfflinePosStorage();
      await storage.saveQueue([
        order('confirmed', 'print_pending', serverId: '123'),
        order('unsynced', 'temp_retry'),
        order('legacy', 'print_pending'),
      ]);
      final container = _container(_OfflineApi());
      addTearDown(container.dispose);
      await container.read(offlinePosControllerProvider.future);
      await container
          .read(offlinePosControllerProvider.notifier)
          .dismissSyncedKitchenTickets({'confirmed', 'unsynced', 'legacy'});

      final saved = await storage.load();
      expect(saved.queue.map((item) => item.status), [
        'synchronized',
        'temp_retry',
        'synchronized',
      ]);
      expect(saved.queue.first.serverId, '123');
      expect(saved.queue.first.message, isNull);
      expect(saved.awaitingSyncCount, 1);
    },
  );

  test(
    'checkout mode persists and online mode refreshes ERP methods',
    () async {
      final api = _OfflineApi();
      final first = _container(api);
      addTearDown(first.dispose);
      await first.read(offlinePosControllerProvider.future);
      final checkout = first.read(offlinePosControllerProvider.notifier);
      await checkout.prepare(locationId: '1', cashRegisterId: '12');
      await checkout.setOfflineCheckout(true);

      final restarted = _container(api);
      addTearDown(restarted.dispose);
      expect(
        (await restarted.read(
          offlinePosControllerProvider.future,
        )).offlineCheckout,
        isTrue,
      );
      await restarted
          .read(offlinePosControllerProvider.notifier)
          .resumeOnlineCheckout();
      expect(
        restarted
            .read(offlinePosControllerProvider)
            .requireValue
            .offlineCheckout,
        isFalse,
      );
      expect(
        restarted
            .read(appStoreProvider)
            .checkoutPaymentOptions
            .map((option) => option.code),
        contains('bank_transfer'),
      );
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getBool(kitchenOfflineCheckoutPreference), isFalse);
    },
  );

  test('prepare, offline checkout, cold restart, and reconnect sync', () async {
    final api = _OfflineApi();
    final firstRun = _container(api);
    addTearDown(firstRun.dispose);

    await firstRun.read(offlinePosControllerProvider.future);
    await firstRun
        .read(offlinePosControllerProvider.notifier)
        .prepare(locationId: '1', cashRegisterId: '12');

    final prepared = firstRun.read(offlinePosControllerProvider).requireValue;
    expect(prepared.ready, isTrue);
    expect(prepared.catalog.products.single.name, 'Coffee');
    expect(prepared.catalog.changesCursor, 1402);
    expect(
      prepared.catalog.paymentOptions.map((option) => option.code),
      containsAll(['cash', 'card', 'credit']),
    );

    final store = firstRun.read(appStoreProvider.notifier);
    store.addToCart(firstRun.read(appStoreProvider).products.single);
    final provisional = await firstRun
        .read(offlinePosControllerProvider.notifier)
        .queueCurrentSale(paymentMethod: 'card');

    expect(provisional.invoiceNo, startsWith('OFF-'));
    expect(provisional.syncStatus.name, 'pending');
    final queuedPayload = firstRun
        .read(offlinePosControllerProvider)
        .requireValue
        .queue
        .single
        .payload;
    expect(queuedPayload['payments'], [
      {'method': 'card', 'amount': provisional.total / 100},
    ]);
    expect(
      queuedPayload['client_calculation']['final_total'],
      (provisional.total / 100).toStringAsFixed(2),
    );
    expect(queuedPayload['client_calculation']['lines'], hasLength(1));
    expect(
      firstRun.read(offlinePosControllerProvider).requireValue.pendingCount,
      1,
    );

    firstRun.dispose();

    final restarted = _container(api);
    addTearDown(restarted.dispose);
    final restored = await restarted.read(offlinePosControllerProvider.future);
    expect(restored.ready, isTrue);
    expect(restored.catalog.products.single.id, '88');
    expect(restored.pendingCount, 1);

    await restarted.read(offlinePosControllerProvider.notifier).syncNow();
    final synchronized = restarted
        .read(offlinePosControllerProvider)
        .requireValue;
    expect(api.syncCalls, 1);
    expect(synchronized.pendingCount, 0);
    expect(synchronized.queue.single.status, 'synchronized');
  });

  test('offline credit sale omits payments and is stored as due', () async {
    final container = _container(_OfflineApi());
    addTearDown(container.dispose);
    await container.read(offlinePosControllerProvider.future);
    await container
        .read(offlinePosControllerProvider.notifier)
        .prepare(locationId: '1', cashRegisterId: '12');
    final store = container.read(appStoreProvider.notifier);
    store.addToCart(container.read(appStoreProvider).products.single);

    final sale = await container
        .read(offlinePosControllerProvider.notifier)
        .queueCurrentSale(paymentMethod: 'credit');
    final payload = container
        .read(offlinePosControllerProvider)
        .requireValue
        .queue
        .single
        .payload;

    expect(sale.paymentMethod, 'due');
    expect(payload['payments'], isEmpty);
    expect(payload.containsKey('unpaid_balance'), isFalse);
  });

  test(
    'kitchen draft persists its order context and can be revised offline',
    () async {
      final container = _container(_OfflineApi());
      addTearDown(container.dispose);
      await container.read(offlinePosControllerProvider.future);
      await container
          .read(offlinePosControllerProvider.notifier)
          .prepare(locationId: '1', cashRegisterId: '12');
      final app = container.read(appStoreProvider);
      final offline = container.read(offlinePosControllerProvider.notifier);
      final first = await offline.queueKitchenOrder(
        locationId: '1',
        customer: app.customers.first,
        lines: [CartLine(product: app.products.first)],
        clientTransactionId: 'kitchen-order-1',
        saleNote: 'Takeaway · Pax 1',
        status: 'draft',
      );
      expect(first.isKitchenOrder, isTrue);
      expect(first.invoiceNo, startsWith('OFF-K-'));
      expect(
        container.read(offlinePosControllerProvider).requireValue.pendingCount,
        1,
      );

      await offline.queueKitchenOrder(
        locationId: '1',
        customer: app.customers.first,
        lines: [CartLine(product: app.products.first, quantity: 2)],
        clientTransactionId: 'kitchen-order-1',
        saleNote: 'Takeaway · Pax 1',
        status: 'final',
      );
      final queued = container
          .read(offlinePosControllerProvider)
          .requireValue
          .queue
          .single;
      expect(queued.payload['sell']['is_kitchen_order'], 1);
      expect(queued.payload['sell']['status'], 'final');
      expect(queued.payload['sell']['products'][0]['quantity'], '2.0000');
      expect(
        queued.payload['sell']['products'][0]['unit_price_inc_tax'],
        '11.50',
      );
      expect(queued.payload['sell'].containsKey('payments'), isFalse);
      expect(queued.provisionalInvoiceRef, first.invoiceNo);
      expect(
        container.read(offlinePosControllerProvider).requireValue.pendingCount,
        1,
      );
      container.dispose();
      final restarted = _container(_OfflineApi());
      addTearDown(restarted.dispose);
      await restarted.read(offlinePosControllerProvider.future);
      final restored = restarted.read(appStoreProvider).sales.single;
      expect(restored.isKitchenOrder, isTrue);
      expect(restored.items.single.quantity, 2);
      expect(restored.status, 'final');
    },
  );

  test(
    'paid kitchen order preserves payment for offline synchronization',
    () async {
      final container = _container(_OfflineApi());
      addTearDown(container.dispose);
      await container.read(offlinePosControllerProvider.future);
      await container
          .read(offlinePosControllerProvider.notifier)
          .prepare(locationId: '1', cashRegisterId: '12');
      final app = container.read(appStoreProvider);

      final sale = await container
          .read(offlinePosControllerProvider.notifier)
          .queueKitchenOrder(
            locationId: '1',
            customer: app.customers.first,
            lines: [CartLine(product: app.products.first)],
            clientTransactionId: 'paid-kitchen-order-1',
            saleNote: 'Takeaway · Pax 1',
            status: 'final',
            paymentMethod: 'cash',
            cashRegisterId: '12',
          );
      final sell =
          container
                  .read(offlinePosControllerProvider)
                  .requireValue
                  .queue
                  .single
                  .payload['sell']
              as Map;

      expect(sale.paymentMethod, 'cash');
      expect(sale.paymentStatus, 'paid');
      expect(sell['cash_register_id'], 12);
      expect(sell['payments'], [
        {'amount': sale.total / 100, 'method': 'cash'},
      ]);
    },
  );
}
