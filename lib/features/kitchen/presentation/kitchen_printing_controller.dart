import '../application/print_diagnostics.dart';
import '../application/offline_kitchen_routes.dart';
import '../application/checkout_timing_stub.dart'
    if (dart.library.io) '../application/checkout_timing_io.dart';
import 'package:flutter/material.dart' as ui;
import 'usb_ticket_guard.dart';
import '../../printers/application/android_bluetooth_printer.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../apis/api.dart';
import '../../../core/network/api_provider.dart';
import '../../auth/auth_controller.dart';
import '../../printers/application/printer_controller.dart';
import '../../printers/application/printer_document_service.dart';
import '../../store/app_store.dart';
import '../../../shared/models/entities.dart';
import '../domain/kitchen_entities.dart';
import '../../settings/application/pos_operating_mode_controller.dart';

class KitchenPrintSummary {
  const KitchenPrintSummary({
    required this.jobCount,
    required this.printedCount,
    required this.unassignedCount,
  });

  final int jobCount;
  final int printedCount;
  final int unassignedCount;
}

class KitchenPrintingState {
  const KitchenPrintingState({
    this.locationId = '',
    this.settings,
    this.options,
    this.routes = const [],
    this.jobs = const [],
    this.jobsAccessDenied = false,
    this.canManageSettings = false,
    this.unassignedItems = const [],
    this.busy = false,
    this.message,
  });

  final String locationId;
  final RestaurantSettings? settings;
  final KitchenPrinterOptions? options;
  final List<KitchenPrinterRoute> routes;
  final List<KitchenPrintJob> jobs;
  final bool jobsAccessDenied;
  final bool canManageSettings;
  final List<KitchenJobItem> unassignedItems;
  final bool busy;
  final String? message;

  bool get hasActiveRoutes => routes.any((route) => route.isActive);

  KitchenPrintingState copyWith({
    String? locationId,
    RestaurantSettings? settings,
    KitchenPrinterOptions? options,
    List<KitchenPrinterRoute>? routes,
    List<KitchenPrintJob>? jobs,
    bool? jobsAccessDenied,
    bool? canManageSettings,
    List<KitchenJobItem>? unassignedItems,
    bool? busy,
    String? message,
    bool clearMessage = false,
  }) => KitchenPrintingState(
    locationId: locationId ?? this.locationId,
    settings: settings ?? this.settings,
    options: options ?? this.options,
    routes: routes ?? this.routes,
    jobs: jobs ?? this.jobs,
    jobsAccessDenied: jobsAccessDenied ?? this.jobsAccessDenied,
    canManageSettings: canManageSettings ?? this.canManageSettings,
    unassignedItems: unassignedItems ?? this.unassignedItems,
    busy: busy ?? this.busy,
    message: clearMessage ? null : message ?? this.message,
  );
}

final kitchenPrintingControllerProvider =
    AsyncNotifierProvider<KitchenPrintingController, KitchenPrintingState>(
      KitchenPrintingController.new,
      retry: (_, _) => null,
    );

class KitchenPrintingController extends AsyncNotifier<KitchenPrintingState> {
  @override
  Future<KitchenPrintingState> build() async {
    final locations = ref.watch(
      appStoreProvider.select((state) => state.locations),
    );
    final access = (await ref.watch(posRoleAccessProvider.future)).access;
    final allowed = locations
        .where((item) => access.allowsLocation(item.id))
        .toList(growable: false);
    if (allowed.isEmpty) return const KitchenPrintingState();
    final locationId =
        allowed.any((item) => item.id == access.defaultLocationId)
        ? access.defaultLocationId!
        : allowed.first.id;
    return _load(locationId);
  }

  Future<void> selectLocation(String locationId) async {
    final access = (await ref.read(posRoleAccessProvider.future)).access;
    if (!access.allowsLocation(locationId)) {
      throw const ApiException(
        'This POS location is not assigned to your account.',
      );
    }
    if (locationId == state.asData?.value.locationId) return;
    state = const AsyncLoading();
    state = await AsyncValue.guard(() => _load(locationId));
  }

  Future<void> refresh() async {
    final current = state.asData?.value;
    final access = (await ref.read(posRoleAccessProvider.future)).access;
    final locations = ref
        .read(appStoreProvider)
        .locations
        .where((item) => access.allowsLocation(item.id))
        .toList(growable: false);
    final locationId =
        current?.locationId.isNotEmpty == true &&
            access.allowsLocation(current!.locationId)
        ? current.locationId
        : (locations.any((item) => item.id == access.defaultLocationId)
              ? access.defaultLocationId
              : locations.firstOrNull?.id);
    if (locationId == null || locationId.isEmpty) return;
    state = const AsyncLoading();
    state = await AsyncValue.guard(() => _load(locationId));
  }

  void clearTransientMessage() {
    final current = state.asData?.value;
    if (current == null || current.message == null) return;
    _set(current.copyWith(clearMessage: true));
  }

  Future<void> updateSettings(Map<String, dynamic> changes) async {
    final current = _current;
    final cache = _routeCache(current.locationId);
    _set(current.copyWith(busy: true, clearMessage: true));
    try {
      final settings = await _authorized(
        (token) => ref
            .read(apiProvider)
            .updateRestaurantSettings(
              accessToken: token,
              locationId: current.locationId,
              changes: changes,
            ),
      );
      await _remember(cache, current.routes, settings);
      _set(current.copyWith(settings: settings, busy: false));
    } catch (error) {
      _set(current.copyWith(busy: false, message: error.toString()));
      rethrow;
    }
  }

  Future<void> saveRoute({
    String? routeId,
    required String? categoryId,
    String? subCategoryId,
    required String printerId,
    String? templateKey,
    int priority = 0,
    bool isActive = true,
  }) async {
    final current = _current;
    final cache = _routeCache(current.locationId);
    _set(current.copyWith(busy: true, clearMessage: true));
    try {
      await _authorized(
        (token) => ref
            .read(apiProvider)
            .saveKitchenPrinterRoute(
              accessToken: token,
              locationId: current.locationId,
              routeId: routeId,
              values: {
                'category_id': categoryId == null
                    ? null
                    : int.tryParse(categoryId) ?? categoryId,
                'sub_category_id': subCategoryId == null
                    ? null
                    : int.tryParse(subCategoryId) ?? subCategoryId,
                'printer_id': int.tryParse(printerId) ?? printerId,
                'template_key': templateKey,
                'priority': priority,
                'is_active': isActive,
              },
            ),
      );
      final routes = await _routes(current.locationId);
      await _remember(cache, routes, current.settings);
      _set(current.copyWith(routes: routes, busy: false));
    } catch (error) {
      _set(current.copyWith(busy: false, message: error.toString()));
      rethrow;
    }
  }

  Future<void> deleteRoute(String routeId) async {
    final current = _current;
    final cache = _routeCache(current.locationId);
    _set(current.copyWith(busy: true, clearMessage: true));
    try {
      await _authorized(
        (token) => ref
            .read(apiProvider)
            .deleteKitchenPrinterRoute(
              accessToken: token,
              locationId: current.locationId,
              routeId: routeId,
            ),
      );
      final remaining = current.routes.where((route) => route.id != routeId).toList();
      await _remember(cache, remaining, current.settings);
      _set(
        current.copyWith(
          routes: remaining,
          busy: false,
        ),
      );
    } catch (error) {
      _set(current.copyWith(busy: false, message: error.toString()));
      rethrow;
    }
  }

  Future<String> previewTemplate(String template) => _authorized(
    (token) => ref
        .read(apiProvider)
        .kitchenTemplatePreview(
          accessToken: token,
          locationId: _current.locationId,
          template: template,
        ),
  );

  Future<void> refreshJobs({String? status}) async {
    final current = _current;
    try {
      final result = await _authorized(
        (token) => ref
            .read(apiProvider)
            .kitchenPrintJobs(
              accessToken: token,
              locationId: current.locationId,
              status: status,
            ),
      );
      _set(
        current.copyWith(
          jobs: result.jobs,
          jobsAccessDenied: false,
          clearMessage: true,
        ),
      );
    } on ApiException catch (error) {
      if (error.statusCode != 403) rethrow;
      _set(current.copyWith(jobs: const [], jobsAccessDenied: true));
    }
  }

  Future<String> createKitchenOrder({
    required String locationId,
    void Function(KitchenJobsResult?)? onPrintJobs,
    void Function(Map<String, dynamic>)? onIssuedReceipt,
    String? cashRegisterId,
    required Customer customer,
    required List<CartLine> lines,
    required String clientTransactionId,
    String? saleNote,
    String status = 'final',
    String? tableId,
    String? serviceStaffId,
    String? serviceTypeId,
    bool suspended = false,
    String? paymentMethod,
    int grossDiscount = 0,
  }) async {
    final response = await _authorized(
      (token) => ref
          .read(apiProvider)
          .createSale(
            accessToken: token,
            locationId: locationId,
            cashRegisterId: cashRegisterId,
            customer: customer,
            lines: lines,
            total: lines.fold<int>(0, (total, line) => total + line.subtotal),
            grossDiscount: grossDiscount,
            clientTransactionId: clientTransactionId,
            isKitchenOrder: true,
            saleNote: saleNote,
            status: status,
            tableId: tableId,
            serviceStaffId: serviceStaffId,
            serviceTypeId: serviceTypeId,
            isSuspended: suspended,
            paymentMethod: paymentMethod,
            requestKitchenReceipt: onIssuedReceipt != null,
          ),
    );
    final transactionId =
        (response['transaction_id'] ??
                response['server_transaction_id'] ??
                response['id'])
            ?.toString() ??
        '';
    if (transactionId.isEmpty) {
      throw const ApiException(
        'The kitchen sale response did not include a transaction ID. Retry with the same order.',
      );
    }
    onPrintJobs?.call(KitchenJobsResult.fromSaleResponse(response));
    if (response['receipt'] case final Map<String, dynamic> receipt) {
      onIssuedReceipt?.call(receipt);
    }
    return transactionId;
  }

  Future<Map<String, dynamic>> lookupIssuedReceipt(String transactionId) =>
      _authorized(
        (token) => ref
            .read(apiProvider)
            .issuedSaleReceipt(token, transactionId: transactionId),
      );

  Future<void> deleteKitchenOrder(String transactionId) => _authorized(
    (token) => ref
        .read(apiProvider)
        .deleteSale(accessToken: token, transactionId: transactionId),
  );

  Future<KitchenJobsResult?> updateKitchenOrder({
    required String transactionId,
    required String locationId,
    required Customer customer,
    required List<CartLine> lines,
    required String status,
    String? tableId,
    String? serviceStaffId,
    String? serviceTypeId,
    String? saleNote,
    int grossDiscount = 0,
    String? paymentMethod,
    bool suspended = false,
    String? finalizationKey,
    void Function(Map<String, dynamic>)? onIssuedReceipt,
  }) => _authorized(
    (token) => ref
        .read(apiProvider)
        .updateKitchenOrder(
          accessToken: token,
          transactionId: transactionId,
          locationId: locationId,
          customer: customer,
          lines: lines,
          status: status,
          tableId: tableId,
          serviceStaffId: serviceStaffId,
          serviceTypeId: serviceTypeId,
          saleNote: saleNote,
          grossDiscount: grossDiscount,
          paymentMethod: paymentMethod,
          suspended: suspended,
          finalizationKey: finalizationKey,
        )
        .then((response) {
          if (response['receipt'] case final Map<String, dynamic> receipt) {
            onIssuedReceipt?.call(receipt);
          }
          return KitchenJobsResult.fromSaleResponse(response);
        }),
  );

  Future<KitchenPrintSummary> processTransaction(
    String transactionId, {
    String? locationId,
    KitchenJobsResult? saleJobs,
  }) async {
    if (transactionId.isEmpty) {
      throw const ApiException('Kitchen transaction ID is missing.');
    }
    final current = _current;
    late final KitchenJobsResult result;
    try {
      result =
          saleJobs ??
          await _authorized(
            (token) => ref
                .read(apiProvider)
                .generateKitchenPrintJobs(
                  accessToken: token,
                  transactionId: transactionId,
                  locationId: locationId ?? current.locationId,
                ),
          );
    } catch (error) {
      _set(
        current.copyWith(
          message:
              'Kitchen order saved, but jobs could not be generated: $error',
        ),
      );
      rethrow;
    }
    _set(
      current.copyWith(
        jobs: _mergeJobs(current.jobs, result.jobs),
        unassignedItems: result.unassignedItems,
        message: result.unassignedItems.isEmpty
            ? null
            : '${result.unassignedItems.length} kitchen item(s) have no printer route.',
        clearMessage: result.unassignedItems.isEmpty,
      ),
    );
    final failures = <String>[];
    var printedCount = result.jobs
        .where((job) => job.status == 'printed')
        .length;
    final pendingJobs = result.jobs.where(
      (job) => job.status == 'pending' || job.status == 'failed',
    );
    for (final job in pendingJobs) {
      try {
        await printJob(job, refreshAfterPrint: false);
        printedCount++;
      } catch (error) {
        failures.add('${job.printer.name}: $error');
      }
    }
    if (pendingJobs.isNotEmpty) {
      try {
        await refreshJobs();
      } catch (error) {
        debugPrint('Unable to refresh kitchen print jobs: $error');
      }
    }
    if (failures.isNotEmpty) {
      _set(
        _current.copyWith(
          message:
              'Kitchen order saved, but ${failures.length} print job(s) failed. Retry printing or open Printer settings.',
        ),
      );
      throw StateError('Printing failed for ${failures.join(', ')}');
    }
    if (result.jobs.isEmpty || result.unassignedItems.isNotEmpty) {
      final message = result.jobs.isEmpty
          ? 'Kitchen order saved, but no printer jobs were generated.'
          : 'Kitchen order saved, but ${result.unassignedItems.length} item(s) have no printer route.';
      _set(_current.copyWith(message: message));
      throw StateError(message);
    }
    if (printedCount != result.jobs.length) {
      const message =
          'Some kitchen jobs are still marked as printing. Check their printer status before retrying to avoid duplicate tickets.';
      _set(_current.copyWith(message: message));
      throw StateError(message);
    }
    return KitchenPrintSummary(
      jobCount: result.jobs.length,
      printedCount: printedCount,
      unassignedCount: result.unassignedItems.length,
    );
  }

  /// Reprints every routed ticket for an existing order, including jobs that
  /// are already marked as printed. Durable job statuses are deliberately not
  /// changed: the backend treats `printed` as terminal and this is a manual
  /// duplicate requested by the operator, not a retry of the original attempt.
  Future<KitchenPrintSummary> reprintTransaction(
    String transactionId, {
    String? locationId,
    ui.BuildContext? confirmationContext,
  }) async {
    if (transactionId.isEmpty) {
      throw const ApiException('Kitchen transaction ID is missing.');
    }
    final current = _current;
    final result = await _authorized(
      (token) => ref
          .read(apiProvider)
          .generateKitchenPrintJobs(
            accessToken: token,
            transactionId: transactionId,
            locationId: locationId ?? current.locationId,
          ),
    );
    _set(
      current.copyWith(
        jobs: _mergeJobs(current.jobs, result.jobs),
        unassignedItems: result.unassignedItems,
        clearMessage: result.unassignedItems.isEmpty,
        message: result.unassignedItems.isEmpty
            ? null
            : '${result.unassignedItems.length} kitchen item(s) have no printer route.',
      ),
    );
    if (result.jobs.isEmpty) {
      throw StateError(
        result.unassignedItems.isEmpty
            ? 'No kitchen printer jobs are available for this order.'
            : '${result.unassignedItems.length} item(s) have no kitchen printer route.',
      );
    }

    final failures = <String>[];
    var printedCount = 0;
    for (final job in result.jobs) {
      try {
        if (confirmationContext != null && !confirmationContext.mounted) {
          throw StateError('Reprint cancelled.');
        }
        await printJob(
          job,
          acknowledge: false,
          confirmationContext: confirmationContext,
        );
        printedCount++;
      } catch (error) {
        failures.add('${job.printer.name}: $error');
      }
    }
    if (failures.isNotEmpty) {
      throw StateError('Reprinting failed for ${failures.join(', ')}');
    }
    return KitchenPrintSummary(
      jobCount: result.jobs.length,
      printedCount: printedCount,
      unassignedCount: result.unassignedItems.length,
    );
  }

  Future<void> printJob(
    KitchenPrintJob job, {
    bool acknowledge = true,
    bool refreshAfterPrint = true,
    ui.BuildContext? confirmationContext,
  }) async {
    final localPrinter = ref
        .read(printerControllerProvider)
        .kitchenPrinter(job.printer.id);
    if (localPrinter == null) {
      final message =
          'Pair ERP printer "${job.printer.name}" with a local printer first.';
      if (acknowledge) {
        await _reportFailure(job, _attemptId(job), message);
      }
      throw StateError(message);
    }
    final attemptId = _attemptId(job);
    Future<void> submit(Future<void> Function() reserve) async {
      final watch = Stopwatch()..start();
      final stages = <String>[PrintDiagnostics.tag(job.transactionId), '0ms online KOT start'];
      void mark(String stage) => stages.add('${watch.elapsedMilliseconds}ms $stage');
      try {
        late Uint8List bytes;
        await Future.wait<void>([
          if (acknowledge) _status(job.id, 'printing', attemptId),
          _printDocument(job).then<void>((document) => bytes = document),
        ]);
        mark('KOT document ready');
        await reserve();
        final printed = await PrinterDocumentService.printPdfBytes(
          bytes,
          name: 'Kitchen order ${job.transactionId} - ${job.printer.name}',
          printer: localPrinter,
          onTiming: mark,
          format: PrinterDocumentService.kitchenFormat(job.template),
        );
        if (!printed)
          throw StateError('The printer rejected the kitchen ticket.');
        mark('KOT accepted');
        if(checkoutTimingEnabled) writeCheckoutTiming(stages.join(' | '));
      } catch (error) {
        mark('KOT failed');
        if(checkoutTimingEnabled) writeCheckoutTiming(stages.join(' | '));
        if (acknowledge) {
          await _reportFailure(job, attemptId, error.toString());
        }
        rethrow;
      }
    }

    if (localPrinter.url.startsWith(AndroidBluetoothPrinter.usbUrlPrefix)) {
      final business = ref
          .read(authControllerProvider.notifier)
          .activeProfile
          ?.businessId;
      await UsbTicketGuard.send(
        [
          business ?? '',
          job.locationId,
          job.transactionId,
          job.printer.id,
          job.id,
        ],
        needsCheck: !acknowledge || job.status != 'pending' || job.attempts > 0,
        confirm: confirmationContext == null
            ? null
            : () async {
                if (!confirmationContext.mounted) return false;
                return await ui.showDialog<bool>(
                      context: confirmationContext,
                      builder: (context) => ui.AlertDialog(
                        title: ui.Text('Check ${job.printer.name}'),
                        content: ui.Text(
                          'Order #${job.transactionId} may already have printed. Only send another ticket if the kitchen did not receive a complete copy.',
                        ),
                        actions: [
                          ui.TextButton(
                            onPressed: () => ui.Navigator.pop(context, false),
                            child: const ui.Text('Cancel'),
                          ),
                          ui.FilledButton(
                            onPressed: () => ui.Navigator.pop(context, true),
                            child: const ui.Text('Send missing ticket'),
                          ),
                        ],
                      ),
                    ) ??
                    false;
              },
        submit: submit,
      );
    } else {
      await submit(() async {});
    }
    // Once submitted, an ERP acknowledgement or refresh failure must
    // never mark this job failed and make it eligible for another print.
    if (acknowledge) {
      await _status(job.id, 'printed', attemptId);
      if (refreshAfterPrint) await refreshJobs();
    }
  }

  Future<Uint8List> _printDocument(KitchenPrintJob job) async {
    if (job.pdfUrl.trim().isNotEmpty) {
      try {
        final bytes = await _authorized(
          (token) => ref
              .read(apiProvider)
              .authenticatedAsset(token, job.pdfUrl.trim()),
        );
        if (_isPdf(bytes)) return bytes;
        throw const FormatException(
          'The kitchen print-job PDF response was not a valid PDF.',
        );
      } catch (error) {
        if (job.htmlContent.trim().isEmpty) rethrow;
        // Older deployments and transient PDF endpoint failures can still use
        // the durable HTML payload without creating another sale or print job.
      }
    }
    return PrinterDocumentService.kitchenTicket(job);
  }

  bool _isPdf(Uint8List bytes) =>
      bytes.length >= 5 &&
      bytes[0] == 0x25 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x44 &&
      bytes[3] == 0x46 &&
      bytes[4] == 0x2D;

  OfflineKitchenRoutes? _routeCache(String locationId) {
    final profile = ref.read(authControllerProvider.notifier).activeProfile;
    if (profile == null || profile.businessId.isEmpty || profile.id.isEmpty) return null;
    return OfflineKitchenRoutes(profile.businessId, profile.id, locationId);
  }

  Future<void> _remember(OfflineKitchenRoutes? cache,
      List<KitchenPrinterRoute> routes, RestaurantSettings? settings) async {
    if (cache == null || _routeCache(cache.locationId)?.key != cache.key) return;
    try {
      await cache.save(routes, settings?.selectedTemplate ?? 'thermal');
    } catch (error) {
      debugPrint('Offline kitchen routes unavailable: $error');
    }
  }

  Future<KitchenPrintingState> _load(String locationId) async {
    final cache = _routeCache(locationId);
    final values = await Future.wait([
      _authorized(
        (token) => ref
            .read(apiProvider)
            .restaurantSettings(accessToken: token, locationId: locationId),
      ),
      _authorized(
        (token) => ref
            .read(apiProvider)
            .kitchenPrinterOptions(accessToken: token, locationId: locationId),
      ),
      _routes(locationId),
    ]);
    await _remember(cache, values[2] as List<KitchenPrinterRoute>, values[0] as RestaurantSettings);
    var jobs = const <KitchenPrintJob>[];
    var jobsAccessDenied = false;
    var canManageSettings = false;
    try {
      final access = await _authorized(
        (token) => ref.read(apiProvider).connectorAccess(token),
      );
      canManageSettings = access.allows('business_settings.access');
    } on ApiException {
      // Reading settings remains useful when the permission feed is unavailable.
    }
    try {
      final result = await _authorized(
        (token) => ref
            .read(apiProvider)
            .kitchenPrintJobs(accessToken: token, locationId: locationId),
      );
      jobs = result.jobs;
    } on ApiException catch (error) {
      if (error.statusCode != 403) rethrow;
      jobsAccessDenied = true;
    }
    return KitchenPrintingState(
      locationId: locationId,
      settings: values[0] as RestaurantSettings,
      options: values[1] as KitchenPrinterOptions,
      routes: values[2] as List<KitchenPrinterRoute>,
      jobs: jobs,
      jobsAccessDenied: jobsAccessDenied,
      canManageSettings: canManageSettings,
    );
  }

  Future<List<KitchenPrinterRoute>> _routes(String locationId) => _authorized(
    (token) => ref
        .read(apiProvider)
        .kitchenPrinterRoutes(accessToken: token, locationId: locationId),
  );

  Future<void> _status(
    String jobId,
    String status,
    String attemptId, {
    String? error,
  }) => _authorized(
    (token) => ref
        .read(apiProvider)
        .updateKitchenPrintJobStatus(
          accessToken: token,
          jobId: jobId,
          status: status,
          clientPrintId: attemptId,
          error: error,
        ),
  );

  Future<void> _reportFailure(
    KitchenPrintJob job,
    String attemptId,
    String error,
  ) async {
    try {
      await _status(job.id, 'failed', attemptId, error: error);
      await refreshJobs();
    } catch (_) {
      // The original printer error remains the useful failure to surface.
    }
  }

  String _attemptId(KitchenPrintJob job) =>
      'eazy-pos-${job.id}-${DateTime.now().microsecondsSinceEpoch}';

  List<KitchenPrintJob> _mergeJobs(
    List<KitchenPrintJob> existing,
    List<KitchenPrintJob> incoming,
  ) {
    final values = {for (final job in existing) job.id: job};
    for (final job in incoming) values[job.id] = job;
    return values.values.toList(growable: false);
  }

  KitchenPrintingState get _current =>
      state.asData?.value ?? const KitchenPrintingState();

  void _set(KitchenPrintingState value) => state = AsyncData(value);

  Future<T> _authorized<T>(Future<T> Function(String token) request) async {
    final auth = ref.read(authControllerProvider);
    final token =
        auth.asData?.value ?? await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty || token == 'offline-local-session') {
      throw const ApiException('Kitchen settings require an online session.');
    }
    try {
      return await request(token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      final refreshed = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return request(refreshed);
    }
  }
}
