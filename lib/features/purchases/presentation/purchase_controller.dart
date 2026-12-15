import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../apis/api.dart';
import '../../../shared/models/entities.dart';
import '../../auth/auth_controller.dart';
import '../../cash_register/presentation/cash_register_controller.dart';
import '../../offline_pos/presentation/offline_pos_controller.dart';
import '../data/eazyerp_purchase_repository.dart';
import '../domain/purchase_entities.dart';

class PurchaseWorkspaceState {
  const PurchaseWorkspaceState({
    this.orders = const [],
    this.invoices = const [],
    this.returns = const [],
    this.suppliers = const [],
    this.paymentAccounts = const [],
  });
  final List<PurchaseDocument> orders, invoices, returns;
  final List<Supplier> suppliers;
  final List<LookupOption> paymentAccounts;
  List<PurchaseDocument> forType(PurchaseDocumentType type) => switch (type) {
    PurchaseDocumentType.order => orders,
    PurchaseDocumentType.invoice => invoices,
    PurchaseDocumentType.purchaseReturn => returns,
  };
}

final purchaseControllerProvider =
    AsyncNotifierProvider<PurchaseController, PurchaseWorkspaceState>(
      PurchaseController.new,
    );

final supplierDirectoryProvider = FutureProvider<List<Supplier>>((ref) async {
  const tokenTimeout = Duration(seconds: 8);
  const requestTimeout = Duration(seconds: 20);
  final auth = ref.watch(authControllerProvider);
  final token =
      auth.asData?.value ??
      await ref
          .watch(authControllerProvider.future)
          .timeout(tokenTimeout, onTimeout: () => null);
  if (token == null || token.isEmpty) {
    throw const ApiException('Your session has expired. Please sign in.');
  }
  try {
    return await ref
        .watch(purchaseRepositoryProvider)
        .suppliers(token)
        .timeout(requestTimeout);
  } on TimeoutException {
    throw const ApiException(
      'The supplier service did not respond in time. Please try again.',
    );
  }
});

class PurchaseController extends AsyncNotifier<PurchaseWorkspaceState> {
  @override
  Future<PurchaseWorkspaceState> build() async {
    final token = await _token();
    final repository = ref.read(purchaseRepositoryProvider);
    final result = await Future.wait<Object>([
      repository.list(token, PurchaseDocumentType.order),
      repository.list(token, PurchaseDocumentType.invoice),
      repository.list(token, PurchaseDocumentType.purchaseReturn),
      ref.watch(supplierDirectoryProvider.future),
      repository.paymentAccounts(token),
    ]);
    return PurchaseWorkspaceState(
      orders: result[0] as List<PurchaseDocument>,
      invoices: result[1] as List<PurchaseDocument>,
      returns: result[2] as List<PurchaseDocument>,
      suppliers: result[3] as List<Supplier>,
      paymentAccounts: result[4] as List<LookupOption>,
    );
  }

  Future<PurchaseDocument> detail(PurchaseDocumentType type, String id) async =>
      ref.read(purchaseRepositoryProvider).get(await _token(), type, id);

  Future<void> save(PurchaseDraft draft, {String? id}) async {
    final token = await _token();
    if (token == 'offline-local-session' ||
        ref.read(offlinePosControllerProvider).value?.offlineCheckout == true) {
      throw const ApiException(
        'Purchases require an online ERP connection. Switch to online checkout before saving this purchase.',
      );
    }
    state = const AsyncLoading();
    try {
      final repository = ref.read(purchaseRepositoryProvider);
      if (id == null) {
        await repository.create(token, draft);
      } else {
        await repository.update(token, id, draft);
      }
      ref.invalidate(cashRegisterControllerProvider);
      state = AsyncData(await build());
    } catch (error, stackTrace) {
      state = AsyncError(error, stackTrace);
      rethrow;
    }
  }

  Future<Supplier> createSupplier({
    required String businessName,
    required String contactName,
    String businessNameAr = '',
    String contactNameAr = '',
    required String mobile,
    String email = '',
    String taxNumber = '',
    String addressLine1 = '',
    String addressLine2 = '',
    String city = '',
    String state = '',
    String country = '',
    String zipCode = '',
    String landmark = '',
    String streetName = '',
    String buildingNumber = '',
    String additionalNumber = '',
    int? payTermNumber,
    String payTermType = 'days',
  }) async {
    final supplier = await ref
        .read(purchaseRepositoryProvider)
        .createSupplier(
          await _token(),
          businessName: businessName,
          contactName: contactName,
          businessNameAr: businessNameAr,
          contactNameAr: contactNameAr,
          mobile: mobile,
          email: email,
          taxNumber: taxNumber,
          addressLine1: addressLine1,
          addressLine2: addressLine2,
          city: city,
          state: state,
          country: country,
          zipCode: zipCode,
          landmark: landmark,
          streetName: streetName,
          buildingNumber: buildingNumber,
          additionalNumber: additionalNumber,
          payTermNumber: payTermNumber,
          payTermType: payTermType,
        );
    ref.invalidateSelf();
    return supplier;
  }

  Future<void> remove(PurchaseDocument document) async {
    await ref
        .read(purchaseRepositoryProvider)
        .delete(await _token(), document.type, document.id);
    ref.invalidateSelf();
  }

  Future<void> changeOrderStatus(String id, String status) async {
    await ref
        .read(purchaseRepositoryProvider)
        .updateOrderStatus(await _token(), id, status);
    ref.invalidateSelf();
  }

  Future<String> _token() async {
    final token = await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty) {
      throw const ApiException('Your session has expired. Please sign in.');
    }
    return token;
  }
}
