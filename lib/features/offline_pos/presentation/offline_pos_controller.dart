import 'dart:math';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../apis/api.dart';
import '../../../core/network/api_provider.dart';
import '../../../shared/models/entities.dart';
import '../../auth/auth_controller.dart';
import '../../kitchen/domain/kitchen_entities.dart';
import '../../kitchen/presentation/kitchen_printing_controller.dart';
import '../../pos/domain/client_sale_calculation.dart';
import '../../store/app_store.dart';
import '../data/offline_pos_storage.dart';
import '../domain/offline_pos_entities.dart';

const kitchenOfflineCheckoutPreference = 'kitchen_pos_save_sales_offline';

final offlinePosControllerProvider =
    AsyncNotifierProvider<OfflinePosController, OfflinePosState>(
      OfflinePosController.new,
    );

class _RegisterRequired extends ApiException {
  const _RegisterRequired(super.message);
}

class OfflinePosController extends AsyncNotifier<OfflinePosState> {
  final _storage = OfflinePosStorage();

  bool _matches(OfflinePosContext context) {
    final session = ref.read(authControllerProvider).asData?.value;
    if (session == null || session.isEmpty) return false;
    final profile = ref.read(authControllerProvider.notifier).activeProfile;
    if (profile == null) return session == 'offline-local-session';
    return profile.businessId.isNotEmpty && profile.businessId == context.businessId &&
        profile.id.isNotEmpty && profile.id == context.userId;
  }

  void _requireAccount(OfflinePosContext context) {
    if (!ref.mounted || !_matches(context)) {
      throw const ApiException('Prepare offline mode for the current account before continuing.');
    }
  }

  @override
  Future<OfflinePosState> build() async {
    await ref.read(authControllerProvider.future);
    if (!ref.mounted) return const OfflinePosState();
    final auth = ref.read(authControllerProvider.notifier);
    await auth.resolveActiveProfile();
    if (!ref.mounted) return const OfflinePosState();
    ref.watch(authControllerProvider.select((session) => (
      session.asData?.value != null, auth.sessionRevision,
      auth.activeProfile?.businessId, auth.activeProfile?.id,
    )));
    final session = ref.read(authControllerProvider).asData?.value;
    if (session == null) return const OfflinePosState();
    final cached = await _storage.load();
    final context = cached.context;
    if (!ref.mounted) return const OfflinePosState();
    if (context == null || !_matches(context)) {
      ref.read(appStoreProvider.notifier).retainScopedOfflineSales(const {});
      return const OfflinePosState();
    }
    _hydrate(cached.catalog);
    _restoreQueuedKitchenSales(cached);
    final preferences = await SharedPreferences.getInstance();
    return cached.copyWith(
      offlineCheckout:
          preferences.getBool(kitchenOfflineCheckoutPreference) ?? false,
    );
  }

  Future<void> resumeOnlineCheckout() async {
    final auth = ref.read(authControllerProvider.notifier);
    final token = ref.read(authControllerProvider).asData?.value ==
            'offline-local-session'
        ? await auth.refreshAccessToken()
        : await _token();
    final methods = await ref.read(apiProvider).paymentOptions(token);
    await setOfflineCheckout(false);
    ref.read(appStoreProvider.notifier).setCheckoutPaymentOptions(methods);
  }

  Future<void> setOfflineCheckout(bool enabled) async {
    final current = state.asData?.value ?? await future;
    if (enabled && !current.ready) {
      throw StateError('Prepare offline mode before switching checkout.');
    }
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setBool(kitchenOfflineCheckoutPreference, enabled)) {
      throw StateError('Unable to change checkout mode.');
    }
    state = AsyncData((state.value ?? current).copyWith(offlineCheckout: enabled));
  }

  Future<void> prepare({
    required String locationId,
    required String cashRegisterId,
    OfflinePosContext? renewFor,
  }) async {
    void checkScope() {
      if (renewFor == null) return;
      _requireAccount(renewFor);
      final current = state.asData?.value;
      if (current?.context?.id != renewFor.id ||
          current?.syncing != false ||
          locationId != renewFor.locationId ||
          cashRegisterId.isEmpty) {
        throw const ApiException('Check the original location and register before renewing access.');
      }
    }
    checkScope();
    final token = await _token();
    await ref.read(authControllerProvider.notifier).resolveActiveProfile();
    checkScope();
    var response = await ref
        .read(apiProvider)
        .offlineBootstrap(
          accessToken: token,
          locationId: locationId,
          cashRegisterId: cashRegisterId,
        );
    final firstBootstrap = _map(response['bootstrap']);
    final contextJson = _map(response['context'] ?? firstBootstrap['context']);
    final context = OfflinePosContext.fromJson(contextJson);
    _requireAccount(context);
    if (renewFor != null &&
        (context.businessId != renewFor.businessId ||
         context.userId != renewFor.userId ||
         context.cashRegisterId != cashRegisterId)) {
      throw const ApiException('ERP returned a different business, cashier or register. Saved orders were not sent.');
    }
    if (!context.active || context.locationId != locationId) {
      throw const ApiException(
        'ERP did not authorize offline sales for this device. '
        'Ask your ERP administrator to check offline POS access.',
      );
    }
    var page = firstBootstrap.isNotEmpty ? firstBootstrap : response;
    final productJson = <Map<String, dynamic>>[];
    final customerJson = <Map<String, dynamic>>[];
    void collect(Map<String, dynamic> source) {
      productJson.addAll(_items(_map(source['products'])['items']));
      customerJson.addAll(_items(_map(source['customers'])['items']));
    }

    collect(page);
    var productCursor =
        (_map(page['products'])['next_cursor'] as num?)?.toInt() ?? 0;
    var customerCursor =
        (_map(page['customers'])['next_cursor'] as num?)?.toInt() ?? 0;
    while (_map(page['products'])['has_more'] == true ||
        _map(page['customers'])['has_more'] == true) {
      response = await ref
          .read(apiProvider)
          .offlineBootstrap(
            accessToken: token,
            locationId: locationId,
            cashRegisterId: cashRegisterId,
            contextId: context.id,
            productCursor: productCursor,
            customerCursor: customerCursor,
          );
      page = response;
      collect(page);
      productCursor =
          (_map(page['products'])['next_cursor'] as num?)?.toInt() ??
          productCursor;
      customerCursor =
          (_map(page['customers'])['next_cursor'] as num?)?.toInt() ??
          customerCursor;
    }
    final metadata = firstBootstrap.isNotEmpty ? firstBootstrap : page;
    final catalog = _catalog(
      products: productJson,
      customers: customerJson,
      metadata: metadata,
      changesCursor:
          (page['changes_cursor'] as num?)?.toInt() ??
          (metadata['changes_cursor'] as num?)?.toInt() ??
          0,
    );
    final queue = await _storage.queueFor(context);
    checkScope();
    _requireAccount(context);
    final updated = OfflinePosState(
      context: context, catalog: catalog, queue: queue,
      offlineCheckout: state.value?.offlineCheckout ?? false,
    );
    await _storage.save(updated, persistQueue: false);
    _requireAccount(context);
    state = AsyncData(updated);
    _hydrate(catalog);
    _restoreQueuedKitchenSales(updated);
  }

  Future<void> refreshCatalogChanges() async {
    final current = state.asData?.value ?? await future;
    final context = current.context;
    if (context == null || !context.active || !current.catalog.isNotEmpty)
      return;
    _requireAccount(context);
    var catalog = current.catalog;
    var cursor = catalog.changesCursor;
    var hasMore = true;
    final token = await _token();
    while (hasMore) {
      final page = await ref
          .read(apiProvider)
          .offlineChanges(
            accessToken: token,
            contextId: context.id,
            cursor: cursor,
          );
      catalog = _applyChanges(catalog, _items(page['items']));
      cursor = (page['next_cursor'] as num?)?.toInt() ?? cursor;
      catalog = catalog.copyWith(
        changesCursor: cursor,
        cachedAt: DateTime.now(),
      );
      final updated = current.copyWith(catalog: catalog);
      state = AsyncData(updated);
      await _storage.save(updated, persistQueue: false);
      hasMore = page['has_more'] == true;
    }
    _hydrate(catalog);
  }

  void restoreCachedCatalog() {
    final cached = state.value;
    if (cached != null) _hydrate(cached.catalog);
  }

  Future<Sale> queueCurrentSale({
    String? clientTransactionId,
    String paymentMethod = 'cash',
  }) async {
    final current = state.asData?.value ?? await future;
    final context = current.context;
    if (context == null || !context.active) {
      throw const ApiException(
        'Offline POS is not prepared. Connect once and prepare offline mode from Sync.',
      );
    }
    _requireAccount(context);
    final appState = ref.read(appStoreProvider);
    if (appState.cart.isEmpty) throw const ApiException('The cart is empty.');
    if (current.isMoyasirVan1 &&
        appState.cart.any((line) => !current.hasPreparedProduct(line.product))) {
      throw const ApiException('This cart includes products outside the VAN1 offline catalog. Use online checkout or update the catalog.');
    }
    final customer =
        appState.customer ??
        (appState.customers.isEmpty ? null : appState.customers.first);
    if (customer == null ||
        int.tryParse(customer.id) == null ||
        appState.cart.any(
          (line) =>
              int.tryParse(line.product.id) == null ||
              int.tryParse(line.product.variationId) == null,
        )) {
      throw const ApiException(
        'This cart contains local-only data and cannot be synchronized offline.',
      );
    }
    final normalizedMethod = paymentMethod.toLowerCase() == 'credit'
        ? 'due'
        : paymentMethod.toLowerCase();
    final allowedMethods = current.catalog.paymentOptions
        .map((option) => option.code.toLowerCase())
        .toSet();
    if (normalizedMethod != 'due' &&
        !allowedMethods.contains(normalizedMethod)) {
      throw const ApiException(
        'This payment method is not enabled for offline sales at this location.',
      );
    }
    final sale = ref.read(appStoreProvider.notifier).checkout(normalizedMethod);
    final clientId = clientTransactionId ?? _uuid();
    final provisional =
        'OFF-${sale.createdAt.millisecondsSinceEpoch.toString().substring(5)}';
    ref
        .read(appStoreProvider.notifier)
        .applyOfflineSyncOutcome(
          localSaleId: sale.localId,
          status: SyncStatus.pending,
          invoiceNo: provisional,
        );
    final queuedSale = ref.read(appStoreProvider).lastSale!;
    final record = OfflineSaleRecord(
      ownerBusinessId: context.businessId,
      ownerUserId: context.userId,
      localSaleId: queuedSale.localId,
      clientTransactionId: clientId,
      provisionalInvoiceRef: provisional,
      createdAt: queuedSale.createdAt,
      payload: {
        ..._salePayload(
          queuedSale,
          context,
          clientId,
          provisional,
          paymentMethod: normalizedMethod,
        ),
        'tax_rate_id': appState.orderTaxId.isEmpty
            ? null
            : int.parse(appState.orderTaxId),
      },
    );
    final updated = current.copyWith(queue: [...current.queue, record]);
    state = AsyncData(updated);
    await _storage.save(updated);
    return queuedSale;
  }

  Future<Sale> queueKitchenOrder({
    required String locationId,
    required Customer customer,
    required List<CartLine> lines,
    required String clientTransactionId,
    required String saleNote,
    required String status,
    String? tableId,
    String? serviceStaffId,
    String? serviceTypeId,
    int grossDiscount = 0,
    String paymentMethod = 'due',
    String? cashRegisterId,
    bool printKitchenTicketOnSync = true,
    void Function()? onLocalKotReserved,
    void Function(Sale sale)? onPrepareLocalKot,
    (String, String)? localKotOwner,
    void Function(String)? onSaveTiming,
  }) async {
    final current = state.asData?.value ?? await future;
    final context = current.context;
    if (context == null ||
        !context.active ||
        context.locationId != locationId) {
      throw const ApiException(
        'Prepare offline mode for this location from Sync while connected.',
      );
    }
    if (lines.isEmpty ||
        int.tryParse(customer.id) == null ||
        lines.any(
          (line) =>
              int.tryParse(line.product.id) == null ||
              int.tryParse(line.product.variationId) == null,
        )) {
      throw const ApiException(
        'This kitchen order contains local-only data and cannot sync.',
      );
    }
    _requireAccount(context);
    final existingIndex = current.queue.indexWhere(
      (item) => item.clientTransactionId == clientTransactionId,
    );
    if (current.isMoyasirVan1 && existingIndex < 0 &&
        lines.any((line) => !current.hasPreparedProduct(line.product))) {
      throw const ApiException('This cart includes products outside the VAN1 offline catalog. Use online checkout or update the catalog.');
    }
    if (existingIndex >= 0 &&
        (current.queue[existingIndex].payload['_kind'] != 'kitchen' ||
            !current.queue[existingIndex].pending ||
            current.queue[existingIndex].status == 'print_pending')) {
      throw const ApiException(
        'This kitchen order is already synchronizing. Wait for sync before editing it.',
      );
    }
    final now = DateTime.now();
    // Reserve a single local submission in the same durable write as the
    // sale. Never convert a previously queued final order on an edit.
    final previous = existingIndex < 0 ? null : current.queue[existingIndex];
    final localKot = onLocalKotReserved != null &&
        previous?.payload['_local_kot'] != true &&
        (localKotOwner == (context.businessId, context.userId) ||
            (localKotOwner == null && context.businessId == '70' && locationId == '74')) &&
        status == 'final' && printKitchenTicketOnSync &&
        (previous == null || (previous.payload['sell'] as Map?)?['status'] == 'draft');
    // Printed reference only. Keep the full transaction ID for ERP.
    String? printRef = previous?.payload['_offline_print_ref'] as String?;
    if (status == 'final' && printRef == null &&
        (previous == null || (previous.payload['sell'] as Map?)?['status'] == 'draft')) {
      onSaveTiming?.call('sequence start');
      final next = await _storage.nextKitchenSequence(context.businessId, locationId);
      printRef = '$locationId-${next.toString().padLeft(6, '0')}';
      _requireAccount(context);
    }
    onSaveTiming?.call('sequence complete');
    final alreadyReserved = previous?.payload['_local_kot'] == true;
    final provisional = existingIndex >= 0
        ? current.queue[existingIndex].provisionalInvoiceRef
        : 'OFF-K-${now.microsecondsSinceEpoch}';
    final total = max(
      0,
      lines.fold<int>(0, (sum, line) => sum + line.total) - grossDiscount,
    );
    final normalizedPaymentMethod = paymentMethod.toLowerCase() == 'credit'
        ? 'due'
        : paymentMethod.toLowerCase();
    final isPaid = normalizedPaymentMethod != 'due';
    final sale = Sale(
      offlinePrintRef: printRef,
      localId: 'kitchen-$clientTransactionId',
      invoiceNo: provisional,
      createdAt: now,
      updatedAt: now,
      customer: customer,
      items: lines,
      paymentMethod: normalizedPaymentMethod,
      total: total,
      tax: lines.fold<int>(0, (sum, line) => sum + line.tax),
      discount: grossDiscount,
      syncStatus: SyncStatus.pending,
      status: status,
      paymentStatus: isPaid ? 'paid' : 'due',
      locationId: locationId,
      tableId: tableId ?? '',
      waiterId: serviceStaffId ?? '',
      serviceTypeId: serviceTypeId ?? '',
      saleNote: saleNote,
      isKitchenOrder: true,
    );
    final sell = <String, dynamic>{
      'client_transaction_id': clientTransactionId,
      'location_id': int.parse(locationId),
      'contact_id': int.parse(customer.id),
      'transaction_date': now.toIso8601String(),
      'status': status,
      'is_kitchen_order': 1,
      if (cashRegisterId?.isNotEmpty == true)
        'cash_register_id': int.parse(cashRegisterId!),
      if (status == 'draft') 'is_suspend': 1,
      if (tableId?.isNotEmpty == true) 'table_id': int.parse(tableId!),
      if (serviceStaffId?.isNotEmpty == true)
        'service_staff_id': int.parse(serviceStaffId!),
      if (serviceTypeId?.isNotEmpty == true)
        'types_of_service_id': int.parse(serviceTypeId!),
      if (saleNote.trim().isNotEmpty) 'sale_note': saleNote.trim(),
      'discount_type': 'fixed',
      'discount_amount': (grossDiscount / 100).toStringAsFixed(2),
      'products': [
        for (final line in lines)
          {
            'product_id': int.parse(line.product.id),
            'variation_id': int.parse(line.product.variationId),
            'quantity': line.quantity.toStringAsFixed(4),
            'unit_price_inc_tax': (line.unitPriceIncludingTax / 100)
                .toStringAsFixed(2),
            'tax_rate_id': int.tryParse(line.product.taxId),
            'discount_type': 'fixed',
            'discount_amount': (line.discount / 100).toStringAsFixed(2),
            if (line.itemNote.trim().isNotEmpty) 'note': line.itemNote.trim(),
            if (line.modifiers.isNotEmpty)
              'modifiers': [
                for (final modifier in line.modifiers)
                  {
                    'modifier_group_id': int.parse(modifier.modifierGroupId),
                    'variation_id': int.parse(modifier.variationId),
                    'quantity': modifier.quantity,
                    'unit_price_inc_tax': modifier.unitPrice / 100,
                  },
              ],
          },
      ],
      if (isPaid)
        'payments': [
          {'amount': total / 100, 'method': normalizedPaymentMethod},
        ],
    };
    final record = OfflineSaleRecord(
      ownerBusinessId: context.businessId,
      ownerUserId: context.userId,
      localSaleId: sale.localId,
      clientTransactionId: clientTransactionId,
      provisionalInvoiceRef: provisional,
      createdAt: now,
      payload: {
        '_kind': 'kitchen',
        if (printRef != null) '_offline_print_ref': printRef,
        if (localKot || alreadyReserved) '_local_kot': true,
        if (!printKitchenTicketOnSync || localKot || alreadyReserved)
          '_skip_kitchen_print': true,
        'sell': sell,
        '_snapshot': {
          'total': total,
          'tax': sale.tax,
          'discount': grossDiscount,
          'lines': [
            for (final line in lines)
              {
                'product_id': line.product.id,
                'variation_id': line.product.variationId,
                'quantity': line.quantity,
                'unit_price_override': line.unitPriceOverride,
                'discount': line.discount,
                'note': line.itemNote,
                'instance_id': line.instanceId,
                'modifiers': [
                  for (final modifier in line.modifiers)
                    {
                      'group_id': modifier.modifierGroupId,
                      'group_name': modifier.modifierGroupName,
                      'variation_id': modifier.variationId,
                      'name': modifier.name,
                      'quantity': modifier.quantity,
                      'unit_price': modifier.unitPrice,
                      'price_includes_tax': modifier.priceIncludesTax,
                    },
                ],
              },
          ],
        },
      },
    );
    final queue = [...current.queue];
    if (existingIndex >= 0) {
      queue[existingIndex] = record;
    } else {
      queue.add(record);
    }
    final updated = current.copyWith(queue: queue);
    onSaveTiming?.call('queue write start');
    if (localKot) onPrepareLocalKot?.call(sale);
    await _storage.saveQueue([record], context: context);
    onSaveTiming?.call('queue durable');
    _requireAccount(context);
    state = AsyncData(updated);
    ref.read(appStoreProvider.notifier).addQueuedKitchenSale(sale);
    if (localKot) onLocalKotReserved();
    return sale;
  }

  Future<void> dismissSyncedKitchenTickets(Set<String> confirmedIds) async {
    final current = state.asData?.value ?? await future;
    final context = current.context;
    if (current.syncing || confirmedIds.isEmpty || context == null) return;
    _requireAccount(context);

    final queue = [
      for (final record in current.queue)
        if (record.belongsTo(context) && record.canDismissKitchenTicket &&
            confirmedIds.contains(record.clientTransactionId))
          record.copyWith(status: 'synchronized', clearMessage: true)
        else
          record,
    ];
    state = AsyncData(current.copyWith(syncing: true));
    try {
      await _storage.saveQueue(queue, context: context);
      if (_matches(context)) state = AsyncData(current.copyWith(queue: queue));
    } catch (_) {
      if (_matches(context)) state = AsyncData(current);
      rethrow;
    }
  }

  Future<void> syncNow({bool retryKitchenPrints = false}) async {
    final current = state.asData?.value ?? await future;
    if (current.syncing) return;
    final context = current.context;
    if (context == null) return;
    _requireAccount(context);
    final operation = ref;
    bool active() => operation.mounted && _matches(context) &&
        state.asData?.value.context?.id == context.id;
    final pending = current.queue
        .where(
          (item) =>
              item.belongsTo(context) && item.pending &&
              (item.status == 'print_pending') == retryKitchenPrints,
        )
        .toList();
    if (pending.isEmpty) return;
    state = AsyncData(current.copyWith(syncing: true));
    var queue = [...current.queue];
    try {
      final token = await _token();
      final retailPending = pending
          .where((item) => item.payload['_kind'] != 'kitchen')
          .toList();
      for (var offset = 0; offset < retailPending.length; offset += 25) {
        if (!active()) return;
        final batch = retailPending.skip(offset).take(25).toList();
        final response = await ref
            .read(apiProvider)
            .syncOfflineSales(
              accessToken: token,
              contextId: context.id,
              batch: batch.map((item) => item.payload).toList(),
            );
        final outcomes = response['data'] as List? ?? const [];
        for (final raw in outcomes.whereType<Map>()) {
          final outcome = Map<String, dynamic>.from(raw);
          final clientId = '${outcome['client_transaction_id'] ?? ''}';
          final index = queue.indexWhere(
            (item) => item.clientTransactionId == clientId,
          );
          if (index < 0 || !batch.any((item) => item.clientTransactionId == clientId)) continue;
          final status = '${outcome['status'] ?? 'temp_retry'}';
          queue[index] = queue[index].copyWith(
            status: status,
            message: outcome['message']?.toString(),
          );
          if (!active()) continue;
          final success =
              status == 'synchronized' || status == 'already_synchronized';
          ref
              .read(appStoreProvider.notifier)
              .applyOfflineSyncOutcome(
                localSaleId: queue[index].localSaleId,
                status: success
                    ? SyncStatus.synced
                    : status == 'conflicted'
                    ? SyncStatus.conflict
                    : status == 'rejected'
                    ? SyncStatus.failed
                    : SyncStatus.pending,
                serverId: outcome['server_transaction_id']?.toString(),
                invoiceNo: outcome['official_invoice_no']?.toString(),
                zatcaStatus: outcome['zatca_status']?.toString(),
              );
        }
        await _storage.saveQueue(queue, context: context);
        if (!active()) return;
      }
      for (final record in pending.where(
        (item) => item.payload['_kind'] == 'kitchen',
      )) {
        final index = queue.indexWhere(
          (item) => item.clientTransactionId == record.clientTransactionId,
        );
        if (index < 0) continue;
        if (!active()) return;
        try {
          final sell = Map<String, dynamic>.from(record.payload['sell'] as Map);
          Map<String, dynamic>? newSale;
          var transactionId = record.serverId;
          String? invoiceNo;
          if (transactionId == null || transactionId.isEmpty) {
            // Older print-pending records did not store the ERP ID. Recover it
            // by retrying with the original idempotent client transaction ID.
            final response = await _submitQueuedKitchenSale(token, sell);
            transactionId =
                '${response['transaction_id'] ?? response['server_transaction_id'] ?? response['id'] ?? ''}';
            invoiceNo = response['invoice_no']?.toString();
            if (record.status != 'print_pending') newSale = response;
          }
          if (transactionId.isEmpty) {
            throw const ApiException(
              'ERP did not return an order ID. Retry with the same order.',
            );
          }
          final isDraft = sell['status'] == 'draft';
          final shouldPrint = !isDraft &&
              record.payload['_skip_kitchen_print'] != true;
          queue[index] = queue[index].copyWith(
            status: shouldPrint ? 'print_pending' : 'synchronized',
            serverId: transactionId,
            clearMessage: true,
          );
          await _storage.saveQueue([queue[index]], context: context);
          if (!active()) return;
          state = AsyncData(current.copyWith(queue: [...queue], syncing: true));
          ref
              .read(appStoreProvider.notifier)
              .applyOfflineSyncOutcome(
                localSaleId: record.localSaleId,
                status: SyncStatus.synced,
                serverId: transactionId,
                invoiceNo: invoiceNo,
              );
          if (shouldPrint) {
            if (!active()) return;
            // Prefer tickets returned with this sale. Retries must fetch live
            // statuses so a previously printed ticket is never replayed.
            final jobs = newSale == null
                ? null
                : KitchenJobsResult.fromSaleResponse(newSale);
            await ref
                .read(kitchenPrintingControllerProvider.notifier)
                .refresh();
            if (!active()) return;
            await ref
                .read(kitchenPrintingControllerProvider.notifier)
                .processTransaction(
                  transactionId,
                  saleJobs: jobs != null && jobs.jobs.isNotEmpty &&
                          jobs.jobs.every((j) => j.transactionId == transactionId)
                      ? jobs
                      : null,
                  locationId:
                      sell['location_id']?.toString() ?? context.locationId,
                );
            queue[index] = queue[index].copyWith(
              status: 'synchronized',
              clearMessage: true,
            );
            await _storage.saveQueue([queue[index]], context: context);
          }
        } catch (error) {
          queue[index] = queue[index].copyWith(
            status: queue[index].status == 'print_pending'
                ? 'print_pending'
                : 'temp_retry',
            message: error.toString(),
          );
          final interim = current.copyWith(queue: queue, syncing: true);
          if (active()) state = AsyncData(interim);
          await _storage.saveQueue([queue[index]], context: context);
          if (error is _RegisterRequired || error is SaleConfirmationMissing) {
            // Leave the remaining orders untouched until the cashier checks ERP.
            break;
          }
        }
      }
      final updated = current.copyWith(queue: queue, syncing: false);
      if (active()) state = AsyncData(updated);
      // Each retail batch and kitchen outcome was persisted above.
    } catch (_) {
      if (active()) state = AsyncData(current.copyWith(queue: queue, syncing: false));
      rethrow;
    }
  }

  Map<String, dynamic> _salePayload(
    Sale sale,
    OfflinePosContext context,
    String clientId,
    String provisional, {
    required String paymentMethod,
  }) {
    final lineDiscounts = sale.items.fold<int>(
      0,
      (total, line) => total + line.discount,
    );
    final grossDiscount = (sale.discount - lineDiscounts).clamp(
      0,
      sale.discount,
    );
    return {
      'client_transaction_id': clientId,
      'revision': 1,
      'provisional_invoice_ref': provisional,
      'document_type': 'sale',
      'location_id': int.parse(context.locationId),
      'contact_id': int.parse(sale.customer.id),
      'transaction_date': sale.createdAt.toIso8601String(),
      'discount_type': sale.grossDiscountType,
      'discount_amount': sale.grossDiscountType == 'percentage'
          ? sale.grossDiscountRate
          : grossDiscount / 100,
      'products': [
        for (final line in sale.items)
          {
            'product_id': int.parse(line.product.id),
            'variation_id': int.parse(line.product.variationId),
            'quantity': line.quantity,
            'unit_price': line.unitPriceExcludingTax / 100,
            'unit_price_inc_tax': line.unitPriceIncludingTax / 100,
            'item_tax': line.unitTax / 100,
            'line_discount_type': 'fixed',
            'line_discount_amount': line.discount / line.quantity / 100,
            if (line.itemNote.trim().isNotEmpty) 'note': line.itemNote.trim(),
            if (line.product.taxId.isNotEmpty)
              'tax_id': int.tryParse(line.product.taxId),
            'cached_price': {
              'unit_price_inc_tax': line.unitPriceIncludingTax / 100,
            },
            if (line.modifiers.isNotEmpty)
              'modifiers': [
                for (final modifier in line.modifiers)
                  {
                    'modifier_group_id': int.parse(modifier.modifierGroupId),
                    'variation_id': int.parse(modifier.variationId),
                    'quantity': modifier.quantity,
                    'unit_price_inc_tax': modifier.unitPrice / 100,
                  },
              ],
          },
      ],
      'client_calculation': ClientSaleCalculation.fromCart(
        lines: sale.items,
        orderDiscount: grossDiscount,
        finalTotal: sale.total,
      ),
      'payments': paymentMethod == 'due'
          ? <Map<String, dynamic>>[]
          : [
              {'method': paymentMethod, 'amount': sale.total / 100},
            ],
    };
  }

  Future<Map<String, dynamic>> _submitQueuedKitchenSale(
    String token,
    Map<String, dynamic> sell,
  ) async {
    final api = ref.read(apiProvider);
    try {
      return await api.createSalePayload(accessToken: token, sell: sell);
    } on ApiException catch (error) {
      // A missing response can mean ERP already accepted the sale. Change
      // the register only after ERP explicitly rejects the original one.
      if (error.message.trim().toLowerCase().replaceFirst(RegExp(r'\.$'), '') !=
          'no open cash register is available for this sale') {
        rethrow;
      }

      final locationId = sell['location_id']?.toString();
      final register = await api.currentCashRegister(token);
      final registerId = int.tryParse(register?.id ?? '');
      if (locationId == null ||
          locationId.isEmpty ||
          register?.status.toLowerCase() != 'open' ||
          register?.locationId != locationId ||
          registerId == null ||
          registerId <= 0) {
        throw _RegisterRequired(
          locationId == null || locationId.isEmpty
              ? error.message
              : 'Open an ERP cash register for the queued sale’s original location (ID $locationId), then retry sync.',
        );
      }
      if (sell['cash_register_id']?.toString() == registerId.toString()) {
        rethrow;
      }
      return api.createSalePayload(
        accessToken: token,
        sell: {...sell, 'cash_register_id': registerId},
      );
    }
  }

  Future<String> _token() async {
    var token = await ref.read(authControllerProvider.future);
    if (token == 'offline-local-session') {
      token = await ref.read(authControllerProvider.notifier).refreshAccessToken();
    }
    if (token == null || token.isEmpty || token == 'offline-local-session') {
      throw const ApiException('Your session has expired.');
    }
    return token;
  }

  Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};

  List<Map<String, dynamic>> _items(dynamic value) =>
      (value as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(growable: false);

  OfflineCatalog _catalog({
    required List<Map<String, dynamic>> products,
    required List<Map<String, dynamic>> customers,
    required Map<String, dynamic> metadata,
    required int changesCursor,
  }) {
    final taxes = _items(metadata['taxes'])
        .map(
          (item) => LookupOption(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            value: _number(item['amount']),
          ),
        )
        .toList(growable: false);
    final taxAmounts = {for (final tax in taxes) tax.id: tax.value ?? 0};
    final onlineProducts = {
      for (final product in ref.read(appStoreProvider).products)
        product.id: product,
    };
    final paymentOptions = _map(metadata['payment_methods']).entries
        .map((entry) => PaymentOption(code: entry.key, label: '${entry.value}'))
        .toList(growable: true);
    if (!paymentOptions.any(
      (option) => option.code.toLowerCase() == 'credit',
    )) {
      paymentOptions.add(
        const PaymentOption(code: 'credit', label: 'Credit sale'),
      );
    }
    return OfflineCatalog(
      products: products
          .map(
            (item) => _product(
              item,
              taxAmounts,
              existing: onlineProducts['${item['id'] ?? ''}'],
            ),
          )
          .whereType<Product>()
          .toList(growable: false),
      categories: ref.read(appStoreProvider).categories,
      customers: customers.map(_customer).toList(growable: false),
      locations: _items(metadata['locations'])
          .map(
            (item) => BusinessLocation(
              id: '${item['id'] ?? ''}',
              name: '${item['name'] ?? ''}',
            ),
          )
          .toList(growable: false),
      paymentOptions: List.unmodifiable(paymentOptions),
      taxes: taxes,
      changesCursor: changesCursor,
      cachedAt: DateTime.now(),
      allowOverselling:
          ref.read(appStoreProvider).business?.allowOverselling ??
          ref.read(appStoreProvider).allowOverselling,
    );
  }

  Product? _product(
    Map<String, dynamic> item,
    Map<String, double> taxAmounts, {
    Product? existing,
  }) {
    final variations = _items(item['variations']);
    if (variations.isEmpty) return null;
    final variation = variations.first;
    final taxId = '${item['tax_id'] ?? ''}';
    return Product(
      id: '${item['id'] ?? ''}',
      name: '${item['name'] ?? ''}',
      sku: '${item['sku'] ?? variation['sub_sku'] ?? ''}',
      barcode:
          existing?.barcode ?? '${item['sku'] ?? variation['sub_sku'] ?? ''}',
      categoryId: existing?.categoryId ?? '',
      purchasePrice: existing?.purchasePrice ?? 0,
      sellingPrice: (_number(variation['sell_price_inc_tax']) * 100).round(),
      stock: _number(variation['stock']),
      minimumStock: existing?.minimumStock ?? 0,
      variationId: '${variation['id'] ?? ''}',
      taxPercent: taxAmounts[taxId] ?? 0,
      sellingPriceIncludesTax: true,
      unit: existing?.unit ?? 'pc',
      unitId: '${item['unit_id'] ?? existing?.unitId ?? ''}',
      taxId: taxId,
      active: true,
      imageUrl: existing?.imageUrl ?? '',
      nameEn: existing?.nameEn ?? '',
      nameAr: existing?.nameAr ?? '',
      modifierGroupsOrderVersion: _number(
        item['modifier_groups_order_version'],
      ).round().clamp(1, 1 << 31),
      modifierGroups: _modifierGroups(item['modifier_groups']),
    );
  }

  List<ModifierGroup> _modifierGroups(dynamic value) => _items(value)
      .map(
        (group) => ModifierGroup(
          id: '${group['id'] ?? ''}',
          name: '${group['name'] ?? ''}',
          isActive: _flag(group['is_active'], fallback: true),
          isRequired: _flag(group['is_required']),
          minSelections: _number(group['min_selections']).round(),
          maxSelections: group['max_selections'] == null
              ? null
              : _number(group['max_selections']).round(),
          sortOrder: _number(group['sort_order']).round(),
          orderVersion: _number(
            group['order_version'],
          ).round().clamp(1, 1 << 31),
          optionsOrderVersion: _number(
            group['options_order_version'],
          ).round().clamp(1, 1 << 31),
          options: _items(group['options'])
              .map(
                (option) => ModifierOption(
                  variationId: '${option['variation_id'] ?? ''}',
                  name: '${option['name'] ?? ''}',
                  subSku: '${option['sub_sku'] ?? ''}',
                  isActive: _flag(option['is_active'], fallback: true),
                  isAvailable: _flag(option['is_available'], fallback: true),
                  priceAdjustment: (_number(option['price_adjustment']) * 100)
                      .round(),
                  priceIncludesTax: _flag(
                    option['price_includes_tax'],
                    fallback: true,
                  ),
                  sortOrder: _number(option['sort_order']).round(),
                ),
              )
              .toList(growable: false),
        ),
      )
      .where((group) => group.id.isNotEmpty)
      .toList(growable: false);

  bool _flag(dynamic value, {bool fallback = false}) {
    if (value == null) return fallback;
    if (value is bool) return value;
    if (value is num) return value != 0;
    return const {'true', '1', 'yes'}.contains(value.toString().toLowerCase());
  }

  Customer _customer(Map<String, dynamic> item) => Customer(
    id: '${item['id'] ?? ''}',
    name: '${item['name'] ?? item['supplier_business_name'] ?? 'Customer'}',
    phone: '${item['mobile'] ?? ''}',
    taxNumber: item['tax_number']?.toString(),
    businessName: '${item['supplier_business_name'] ?? ''}',
    contactId: '${item['contact_id'] ?? ''}',
    payTermNumber: '${item['pay_term_number'] ?? ''}',
    payTermType: '${item['pay_term_type'] ?? 'days'}',
  );

  OfflineCatalog _applyChanges(
    OfflineCatalog catalog,
    List<Map<String, dynamic>> changes,
  ) {
    final products = {for (final item in catalog.products) item.id: item};
    final customers = {for (final item in catalog.customers) item.id: item};
    final taxAmounts = {
      for (final tax in catalog.taxes) tax.id: tax.value ?? 0,
    };
    for (final change in changes) {
      final id = '${change['entity_id'] ?? ''}';
      final deleted = change['operation'] == 'delete' || change['data'] is! Map;
      if (change['entity_type'] == 'product') {
        if (deleted) {
          products.remove(id);
        } else {
          final product = _product(
            _map(change['data']),
            taxAmounts,
            existing: products[id],
          );
          if (product != null) products[id] = product;
        }
      } else if (change['entity_type'] == 'customer') {
        if (deleted) {
          customers.remove(id);
        } else {
          customers[id] = _customer(_map(change['data']));
        }
      }
    }
    return catalog.copyWith(
      products: products.values.toList(growable: false),
      customers: customers.values.toList(growable: false),
    );
  }

  void _hydrate(OfflineCatalog catalog) {
    if (!catalog.isNotEmpty) return;
    if (ref.read(appStoreProvider).products.isNotEmpty) return;
    ref
        .read(appStoreProvider.notifier)
        .restoreOfflineCatalog(
          products: catalog.products,
          categories: catalog.categories,
          customers: catalog.customers,
          locations: catalog.locations,
          paymentOptions: catalog.paymentOptions,
          taxes: catalog.taxes,
          allowOverselling: catalog.allowOverselling,
        );
  }

  void _restoreQueuedKitchenSales(OfflinePosState cached) {
    ref.read(appStoreProvider.notifier).retainScopedOfflineSales(
      cached.queue.map((order) => order.localSaleId).toSet(),
    );
    final store = ref.read(appStoreProvider);
    for (final record in cached.queue.where(
      (item) => item.payload['_kind'] == 'kitchen' && item.pending,
    )) {
      if (store.sales.any((sale) => sale.localId == record.localSaleId))
        continue;
      final sell = _map(record.payload['sell']);
      final snapshot = _map(record.payload['_snapshot']);
      final customer = cached.catalog.customers
          .where((item) => item.id == '${sell['contact_id']}')
          .firstOrNull;
      if (customer == null) continue;
      final lines = <CartLine>[];
      for (final raw in _items(snapshot['lines'])) {
        final product = cached.catalog.products
            .where(
              (item) =>
                  item.id == '${raw['product_id']}' &&
                  item.variationId == '${raw['variation_id']}',
            )
            .firstOrNull;
        if (product == null) continue;
        lines.add(
          CartLine(
            product: product,
            quantity: (raw['quantity'] as num?)?.toDouble() ?? 1,
            unitPriceOverride: (raw['unit_price_override'] as num?)?.toInt(),
            discount: (raw['discount'] as num?)?.toInt() ?? 0,
            itemNote: '${raw['note'] ?? ''}',
            instanceId: raw['instance_id']?.toString(),
            modifiers: _items(raw['modifiers'])
                .map(
                  (modifier) => SelectedModifier(
                    modifierGroupId: '${modifier['group_id'] ?? ''}',
                    modifierGroupName: '${modifier['group_name'] ?? ''}',
                    variationId: '${modifier['variation_id'] ?? ''}',
                    name: '${modifier['name'] ?? ''}',
                    quantity: (modifier['quantity'] as num?)?.toInt() ?? 1,
                    unitPrice: (modifier['unit_price'] as num?)?.toInt() ?? 0,
                    priceIncludesTax: modifier['price_includes_tax'] != false,
                  ),
                )
                .toList(growable: false),
          ),
        );
      }
      if (lines.isEmpty) continue;
      ref
          .read(appStoreProvider.notifier)
          .addQueuedKitchenSale(
            Sale(
              localId: record.localSaleId,
              offlinePrintRef: record.payload['_offline_print_ref'] as String?,
              invoiceNo: record.provisionalInvoiceRef,
              createdAt: record.createdAt,
              updatedAt: record.createdAt,
              customer: customer,
              items: lines,
              paymentMethod: 'due',
              total: (snapshot['total'] as num?)?.toInt() ?? 0,
              tax: (snapshot['tax'] as num?)?.toInt() ?? 0,
              discount: (snapshot['discount'] as num?)?.toInt() ?? 0,
              syncStatus: SyncStatus.pending,
              status: '${sell['status'] ?? 'final'}',
              paymentStatus: 'due',
              locationId: '${sell['location_id'] ?? ''}',
              tableId: '${sell['table_id'] ?? ''}',
              waiterId: '${sell['service_staff_id'] ?? ''}',
              serviceTypeId: '${sell['types_of_service_id'] ?? ''}',
              saleNote: '${sell['sale_note'] ?? ''}',
              isKitchenOrder: true,
            ),
          );
    }
  }

  double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  String _uuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }
}
