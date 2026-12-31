import 'package:eazy_pos/features/kitchen/application/offline_kitchen_routes.dart';
import 'package:eazy_pos/features/kitchen/domain/kitchen_entities.dart';
import 'package:printing/printing.dart' show Printer;
import 'dart:convert';
import 'package:eazy_pos/features/kitchen/application/anas_offline_kot.dart';
import 'package:eazy_pos/features/printers/application/printer_document_service.dart';

import 'package:eazy_pos/features/offline_pos/data/offline_pos_storage.dart';
import 'package:eazy_pos/features/offline_pos/domain/offline_pos_entities.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/features/cash_register/domain/cash_register_entities.dart';
import 'package:eazy_pos/core/network/api_provider.dart';
import 'package:eazy_pos/features/auth/auth_controller.dart';
import 'package:eazy_pos/features/offline_pos/presentation/offline_pos_controller.dart';
import 'package:eazy_pos/features/store/app_store.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAuthController extends AuthController {
  void changeAccount() {
    other = true;
    state = const AsyncData('second-test-session');
  }
  bool other = false;
  bool van1 = false;
  bool anas = false;
  @override
  SavedAccountProfile get activeProfile => anas ? const SavedAccountProfile(
    id:'3',businessId:'70',username:'anas',name:'Anas',
  ) : van1 ? const SavedAccountProfile(
    id:'3',businessId:'3',username:'van',name:'VAN1',
  ) : other ? const SavedAccountProfile(
    id: '9', businessId: '8', username: 'other', name: 'Other',
  ) : const SavedAccountProfile(
    id: '3', businessId: '7', username: 'test', name: 'Test',
  );
  @override
  Future<String?> build() async => 'test-access-token';
}

class _OfflineApi extends Api {
  _OfflineApi();

  int syncCalls = 0;
  ApiException? kitchenFailure;
  @override
  Future<CashRegister?> currentCashRegister(String token) async => null;
  final kitchenSales = <Map<String,dynamic>>[];
  @override
  Future<Map<String,dynamic>> createSalePayload({
    required String accessToken,
    required Map<String,dynamic> sell,
    bool requestKitchenReceipt = false,
  }) async {
    kitchenSales.add(sell);
    if (kitchenFailure != null) throw kitchenFailure!;
    return {'transaction_id': 555};
  }
  Future<void> Function()? duringSync;
  final sent = <Map<String, dynamic>>[];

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
    sent.addAll(batch);
    await duringSync?.call();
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
  test('Anas kitchen payment selection is scoped to its business and location', () {
    expect(isAnasKitchen('70', '74'), isTrue);
    expect(isAnasKitchen('70', '75'), isFalse);
    expect(isAnasKitchen('71', '74'), isFalse);
    expect(isAnasKitchen(null, '74'), isFalse);
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('offline routes isolate users, group stations and defer incomplete orders', () async {
    final cache = OfflineKitchenRoutes('7','3','1');
    KitchenPrinterRoute route(String id) => KitchenPrinterRoute(
      id:id, scope:'category', category:KitchenCategoryOption(id:id,name:id),
      printer:KitchenErpPrinter(id:id,name:id), priority:0,isActive:true);
    await cache.save([route('a'),route('b')], 'thermal');
    expect(await OfflineKitchenRoutes('8','3','1').read(),isEmpty);
    expect(await OfflineKitchenRoutes('7','4','1').read(),isEmpty);
    expect(await OfflineKitchenRoutes('7','3','2').read(),isEmpty);
    final routes = await cache.read();
    CartLine line(String id) => CartLine(product:Product(id:id,variationId:id,
      name:id,sku:id,barcode:'',categoryId:id,purchasePrice:0,sellingPrice:100,
      stock:1,minimumStock:0));
    Printer device(String id) => Printer(url:id,name:id);
    final lines = [line('a'),line('b'),line('a')];
    final tickets = cache.plan(routes,lines,device);
    expect(tickets.map((t)=>t.lines.length),[2,1]);
    expect(cache.plan(routes,lines,(id)=>id=='a'?device(id):null),isEmpty);
    expect(cache.plan(routes,[line('c')],device),isEmpty);
    await cache.save([], 'thermal');
    expect(await cache.read(),isEmpty);
  });

  test('another business reserves a local KOT once and syncs only the sale', () async {
    final api = _OfflineApi();
    final c = _container(api);
    addTearDown(c.dispose);
    await c.read(offlinePosControllerProvider.future);
    final ctrl = c.read(offlinePosControllerProvider.notifier);
    await ctrl.prepare(locationId:'1',cashRegisterId:'12');
    const product = Product(id:'88',variationId:'91',name:'Coffee',sku:'coffee',
        barcode:'',categoryId:'',purchasePrice:0,sellingPrice:100,stock:1,minimumStock:0);
    var tickets = 0;
    final stages = <String>[];
    final sale = await ctrl.queueKitchenOrder(
      locationId:'1',customer:const Customer(id:'1',name:'Walk-in',phone:''),
      lines:[CartLine(product:product)],clientTransactionId:'other-local',
      saleNote:'Takeaway',status:'final',paymentMethod:'cash',
      onSaveTiming: stages.add,
      onPrepareLocalKot: (sale) => stages.add('render ${sale.offlinePrintRef}'),
      localKotOwner: ('7','3'),onLocalKotReserved: () {
        stages.add('reserved');
        tickets++;
      });
    expect(stages, containsAllInOrder([
      'queue write start', 'render 1-000001', 'queue durable', 'reserved',
    ]));
    expect(tickets,1);
    expect(sale.offlinePrintRef,'1-000001');
    final restarted = _container(api);
    addTearDown(restarted.dispose);
    final stored = await restarted.read(offlinePosControllerProvider.future);
    expect(stored.queue.single.payload['_skip_kitchen_print'],true);
    await restarted.read(offlinePosControllerProvider.notifier).syncNow();
    expect(api.kitchenSales,hasLength(1));
    expect(restarted.read(offlinePosControllerProvider).requireValue.queue.single.status,'synchronized');
  });
  test('Anas reserves one offline KOT before printing and skips it after restart', () async {
    final api = _OfflineApi();
    final context = OfflinePosContext(id:'anas',locationId:'74',cashRegisterId:'12',
        businessId:'70',userId:'3',authorizedUntil:DateTime.now().add(const Duration(days:1)));
    await OfflinePosStorage().save(OfflinePosState(context:context, catalog:const OfflineCatalog()),persistQueue:false);
    Future<ProviderContainer> start() async {
      final c = _container(api);
      addTearDown(c.dispose);
      (c.read(authControllerProvider.notifier) as _FakeAuthController).anas = true;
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
      paymentMethod: 'card',
      onLocalKotReserved: () { tickets++; });
    expect(sale.paymentMethod, 'card');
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

  test('VAN1 blocks new out-of-catalog orders without changing its queue', () async {
    final api = _OfflineApi();
    final container = _container(api);
    addTearDown(container.dispose);
    final prefs = await SharedPreferences.getInstance();
    const key = 'offline_pos_queue_v1';
    final row = OfflineSaleRecord(
      localSaleId: 'pending', clientTransactionId: 'pending',
      provisionalInvoiceRef: 'pending', createdAt: DateTime(2026),
      payload: const {'location_id': 48},
    );
    final raw = jsonEncode([row.toJson()]);
    await prefs.setString(key,raw);
    final context = OfflinePosContext(id:'van',locationId:'48',cashRegisterId:'12',
      businessId:'3',userId:'3',authorizedUntil:DateTime.now().add(const Duration(days:1)));
    final stored = OfflinePosState(context:context, catalog: const OfflineCatalog());
    expect(stored.isMoyasirVan1,isTrue);
    expect(stored.copyWith(context:OfflinePosContext(id:'other',locationId:'48',
      cashRegisterId:'12',businessId:'70',userId:'3',authorizedUntil:context.authorizedUntil)).isMoyasirVan1,isFalse);
    await OfflinePosStorage().save(stored,persistQueue:false);
    final auth = container.read(authControllerProvider.notifier) as _FakeAuthController;
    auth.van1 = true;
    await container.read(offlinePosControllerProvider.future);
    const product = Product(id:'6580',variationId:'6580',name:'Card',sku:'card',barcode:'',categoryId:'',purchasePrice:0,sellingPrice:100,stock:1,minimumStock:0);
    expect(stored.hasPreparedProduct(product),isFalse);
    expect(stored.copyWith(catalog:const OfflineCatalog(products:[product])).hasPreparedProduct(product),isTrue);
    await expectLater(container.read(offlinePosControllerProvider.notifier).queueKitchenOrder(
      locationId:'48',customer:const Customer(id:'1',name:'Walk-in',phone:''),lines:[CartLine(product:product)],
      clientTransactionId:'new',saleNote:'',status:'final'),throwsA(isA<ApiException>().having((e)=>e.message,'reason',contains('VAN1'))));
    expect(prefs.getString(key),raw);
    expect(api.syncCalls,0);
  });

  test('a late sync result cannot replace the next account view', () async {
    final api = _OfflineApi();
    final container = _container(api);
    addTearDown(container.dispose);
    await container.read(offlinePosControllerProvider.future);
    final ctrl = container.read(offlinePosControllerProvider.notifier);
    await ctrl.prepare(locationId: '1', cashRegisterId: '12');
    final store = container.read(appStoreProvider.notifier);
    store.addToCart(container.read(appStoreProvider).products.single);
    await ctrl.queueCurrentSale(paymentMethod: 'card');
    api.duringSync = () async {
      (container.read(authControllerProvider.notifier) as _FakeAuthController).changeAccount();
      await container.read(offlinePosControllerProvider.future);
    };
    await ctrl.syncNow();
    expect(container.read(offlinePosControllerProvider).requireValue.queue, isEmpty);
    final saved = (await OfflinePosStorage().load()).queue.single;
    expect(saved.ownerBusinessId, '7');
    expect(saved.ownerUserId, '3');
    expect(saved.status, 'synchronized');
    expect(api.sent.single.containsKey('owner_user_id'), isFalse);
  });

  for (final failure in [
    const SaleConfirmationMissing('No response'),
    const ApiException('No open cash register is available for this sale.'),
  ]) {
    test('pause kitchen sync on $failure and retry with original IDs', () async {
      final api = _OfflineApi()..kitchenFailure = failure;
      final container = _container(api);
      addTearDown(container.dispose);
      await container.read(offlinePosControllerProvider.future);
      final controller = container.read(offlinePosControllerProvider.notifier);
      final prefs = await SharedPreferences.getInstance();
      const key = 'offline_pos_queue_v1';
      final rows = [
        for (final id in ['first', 'second'])
          OfflineSaleRecord(
            localSaleId: id,
            clientTransactionId: id,
            provisionalInvoiceRef: id,
            createdAt: DateTime(2026),
            payload: {
              '_kind': 'kitchen',
              '_skip_kitchen_print': true,
              'sell': {'location_id': 1, 'client_transaction_id': id},
            },
          ).toJson(),
      ];
      await prefs.setString(key, jsonEncode(rows));
      await controller.prepare(locationId: '1', cashRegisterId: '12');
      await controller.syncNow();
      expect(api.kitchenSales, hasLength(1));
      final saved = jsonDecode(prefs.getString(key)!) as List;
      expect(saved.first['status'], 'temp_retry');
      expect(saved.last, rows.last);
      api.kitchenFailure = null;
      await controller.syncNow();
      expect(api.kitchenSales.map((s) => s['client_transaction_id']),
          ['first', 'first', 'second']);
      expect(container.read(offlinePosControllerProvider).requireValue.awaitingSyncCount, 0);
    });
  }

  test('renew expired access online without sending or changing queued IDs', () async {
    final api = _OfflineApi();
    final container = _container(api);
    addTearDown(container.dispose);
    final expired = OfflinePosContext(
      id: 'expired', businessId: '7', userId: '3', locationId: '1',
      cashRegisterId: '9', authorizedUntil: DateTime(2020),
    );
    final rows = [
      for (var i = 1; i <= 4; i++)
        OfflineSaleRecord(
          localSaleId: 'sale-$i', clientTransactionId: 'order-$i',
          provisionalInvoiceRef: 'ref-$i', createdAt: DateTime(2026),
          payload: {'location_id': 1, 'client_transaction_id': 'order-$i'},
        ),
    ];
    await OfflinePosStorage().save(OfflinePosState(context: expired, queue: rows));
    await container.read(offlinePosControllerProvider.future);
    final controller = container.read(offlinePosControllerProvider.notifier);
    for (final pair in [('2', '12'), ('1', '13')]) {
      await expectLater(controller.prepare(locationId: pair.$1,
          cashRegisterId: pair.$2, renewFor: expired), throwsA(isA<ApiException>()));
      expect((await OfflinePosStorage().load()).context?.id, 'expired');
    }
    await controller.prepare(locationId: '1', cashRegisterId: '12', renewFor: expired);
    final restored = await OfflinePosStorage().load();
    expect(restored.context?.id, 'context-1');
    expect(restored.queue.map((r) => r.toJson()), rows.map((r) => r.toJson()));
    expect(container.read(offlinePosControllerProvider).requireValue.offlineCheckout, false);
    expect(api.sent, isEmpty);
  });

  test('sync and ticket dismissal cannot cross account or location boundaries', () async {
    final api = _OfflineApi();
    final container = _container(api);
    addTearDown(container.dispose);
    await container.read(offlinePosControllerProvider.future);
    final controller = container.read(offlinePosControllerProvider.notifier);
    Map<String, dynamic> row(String id,int? location,{String? owner,String? cashier,bool ticket=false}) =>
      OfflineSaleRecord(
        localSaleId:id,clientTransactionId:ticket?'ticket':'same',
        provisionalInvoiceRef:id,createdAt:DateTime(2026),
        ownerBusinessId:owner,ownerUserId:cashier,
        status:ticket?'print_pending':'pending',
        serverId:ticket?'42':null,
        payload:ticket?{'_kind':'kitchen','sell':{'location_id':location}}:
            {'client_transaction_id':'same','location_id':location},
      ).toJson();
    final rows=[
      row('retail',1),row('ticket1',1,ticket:true),
      row('otherLocation',2),row('otherTicket',2,ticket:true),
      row('otherBusiness',1,owner:'8'),row('otherCashier',1,cashier:'9'),
      row('unknown',null),
    ];
    final prefs=await SharedPreferences.getInstance();
    const key='offline_pos_queue_v1';
    await prefs.setString(key,jsonEncode(rows));
    await controller.prepare(locationId:'1',cashRegisterId:'12');
    final active=container.read(offlinePosControllerProvider).requireValue;
    expect(active.awaitingSyncCount,1);
    expect(active.kitchenPrintCount,1);
    await controller.syncNow();
    expect(api.sent.single,rows.first['payload']);
    await controller.dismissSyncedKitchenTickets({'ticket'});
    final saved=jsonDecode(prefs.getString(key)!) as List;
    expect(saved.length,rows.length);
    expect(saved.skip(2).toList(),rows.skip(2).toList());
    expect(saved[0]['status'],'synchronized');
    expect(saved[1]['status'],'synchronized');
    final auth=container.read(authControllerProvider.notifier) as _FakeAuthController;
    auth.changeAccount();
    final changed=await container.read(offlinePosControllerProvider.future);
    expect(changed.queue,isEmpty);
    expect(changed.ready,isFalse);
    await controller.syncNow();
    expect(api.syncCalls,1);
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
            payload: const {'_kind': 'kitchen', 'sell': {'location_id': 1}},
            status: status,
            message: 'Previous attempt failed',
            serverId: serverId,
          );

      final storage = OfflinePosStorage();
      await storage.save(OfflinePosState(
        context: OfflinePosContext(id: 'context-1', businessId: '7', userId: '3',
          locationId: '1', cashRegisterId: '12', authorizedUntil: DateTime.now().add(const Duration(days: 1))),
        queue: [
        order('confirmed', 'print_pending', serverId: '123'),
        order('unsynced', 'temp_retry'),
        order('legacy', 'print_pending'),
      ]));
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
