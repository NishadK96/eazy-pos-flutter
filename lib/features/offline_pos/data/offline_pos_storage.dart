import 'dart:convert';
import 'package:flutter/services.dart' show MethodChannel;

import 'package:flutter/foundation.dart' show compute;
import 'package:shared_preferences/shared_preferences.dart';
import '../../../shared/models/entities.dart';
import '../domain/offline_pos_entities.dart';
import 'windows_sale_queue_stub.dart'
    if (dart.library.io) 'windows_sale_queue_io.dart';

class OfflinePosStorage {
  OfflinePosStorage({MethodChannel? androidStorage})
      : _android = androidStorage ?? (useAndroidCheckoutStorage
            ? const MethodChannel('com.eazy.pos/checkout_storage') : null);

  final MethodChannel? _android;

  Future<String?> _readQueue() async => _android != null
      ? _android.invokeMethod<String>('read')
      : readWindowsSaleQueue();

  Future<int> nextAnasSequence() => nextKitchenSequence('70', '74');

  Future<int> nextKitchenSequence(String business, String location) async {
    final key = 'offline_print_sequence_${business}_$location';
    final prefs = await SharedPreferences.getInstance();
    final floor = prefs.getInt(key) ?? 0;
    if (_android != null) {
      final next = await _android.invokeMethod<int>('next',
          business == '70' && location == '74' ? floor :
          {'business': business, 'location': location, 'floor': floor});
      if (next == null || next <= floor) throw StateError('Invoice sequence unavailable.');
      return next;
    }
    if (!await prefs.setInt(key, floor + 1)) throw StateError('Invoice sequence unavailable.');
    return floor + 1;
  }

  static const _contextKey = 'offline_pos_context_v1';
  static const _queueKey = 'offline_pos_queue_v1';
  static const _catalogKey = 'offline_pos_catalog_v1';
  static const _resumeAllowedKey = 'offline_pos_resume_allowed_v1';

  Future<OfflinePosContext?> preparedContext() async {
    final raw = (await SharedPreferences.getInstance()).getString(_contextKey);
    if (raw == null) return null;
    return OfflinePosContext.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<OfflinePosState> load() async {
    await _writes;
    final preferences = await SharedPreferences.getInstance();
    return compute(_decodeState, (
      context: preferences.getString(_contextKey),
      queue: await _readQueue() ?? preferences.getString(_queueKey),
      catalog: preferences.getString(_catalogKey),
    ));
  }

  static OfflinePosState _decodeState(
    ({String? context, String? queue, String? catalog}) snapshot,
  ) {
    final (context: contextText, queue: queueText, catalog: catalogText) =
        snapshot;
    final queueJson = queueText == null ? const [] : jsonDecode(queueText);
    final context = contextText == null
        ? null
        : OfflinePosContext.fromJson(
            Map<String, dynamic>.from(jsonDecode(contextText) as Map),
          );
    return OfflinePosState(
      context: context,
      catalog: catalogText == null
          ? const OfflineCatalog()
          : _catalogFromJson(
              Map<String, dynamic>.from(jsonDecode(catalogText) as Map),
            ),
      queue: context != null && queueJson is List
          ? queueJson
                .whereType<Map>()
                .map(
                  (item) => OfflineSaleRecord.fromJson(
                    Map<String, dynamic>.from(item),
                  ),
                )
                .where((item) => item.belongsTo(context))
                .toList(growable: false)
          : const [],
    );
  }

  Future<List<OfflineSaleRecord>> queueFor(OfflinePosContext context) async {
    await _writes;
    final prefs = await SharedPreferences.getInstance();
    final raw = await _readQueue() ?? prefs.getString(_queueKey);
    return _decodeState((context: jsonEncode(context.toJson()), queue: raw, catalog: null)).queue;
  }

  // Serialize read/merge/write across provider rebuilds and account changes.
  // A scoped list must never replace the entire shared queue.
  static Future<void> _writes = Future.value();

  Future<void> saveQueue(List<OfflineSaleRecord> queue, {required OfflinePosContext context}) {
    final snapshot = List<OfflineSaleRecord>.of(queue);
    final write = _writes.then((_) => _mergeQueue(snapshot, context));
    _writes = write.catchError((Object _) {});
    return write;
  }

  Future<void> _mergeQueue(List<OfflineSaleRecord> queue, OfflinePosContext context) async {
    final prefs = await SharedPreferences.getInstance();
    final previous = await _readQueue();
    final raw = previous ?? prefs.getString(_queueKey);
    final input = (raw: raw, queue: queue, context: context);
    final payload = (raw?.length ?? 0) >= 65536
        ? await compute(_mergeRows, input)
        : _mergeRows(input);
    if (_android != null) {
      if (payload == previous) return;
      final saved = await _android.invokeMethod<bool>('write', {
        'previous': previous, 'payload': payload,
      });
      if (saved != true) throw StateError('Offline queue write was not confirmed.');
      return;
    }
    if (await writeWindowsSaleQueue(payload)) return;
    final saved = await prefs.setString(_queueKey, payload);
    if (!saved) throw StateError('Unable to save the offline sale queue.');
  }

  static String _mergeRows(
    ({String? raw, List<OfflineSaleRecord> queue, OfflinePosContext context}) input,
  ) {
    final (:raw, :queue, :context) = input;
    final rows = raw == null ? <dynamic>[] : jsonDecode(raw) as List;
    final updates = <(String, String), OfflineSaleRecord>{};
    for (final record in queue) {
      final key = (record.clientTransactionId, record.localSaleId);
      if (!record.belongsTo(context) || updates.containsKey(key)) {
        throw StateError('Offline order ownership or identity mismatch.');
      }
      updates[key] = record;
    }
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i] as Map<String, dynamic>;
      if (!updates.containsKey(('${row['client_transaction_id']}', '${row['local_sale_id']}'))) continue;
      final old = OfflineSaleRecord.fromJson(row);
      if (!old.belongsTo(context)) continue;
      final replacement = updates.remove((old.clientTransactionId, old.localSaleId));
      if (replacement == null) continue;
      final merged = {...row, ...replacement.toJson()};
      if (replacement.message == null) merged.remove('message');
      rows[i] = merged;
    }
    rows.addAll(updates.values.map((record) => record.toJson()));
    return jsonEncode(rows);
  }

  Future<void> save(OfflinePosState state, {bool persistQueue = true}) async {
    final preferences = await SharedPreferences.getInstance();
    final context = state.context;
    if (context != null) {
      await preferences.setString(_contextKey, jsonEncode(context.toJson()));
    }
    if (persistQueue && context != null && state.queue.isNotEmpty) {
      await saveQueue(state.queue, context: context);
    }
    await preferences.setString(
      _catalogKey,
      await compute(_encodeCatalog, state.catalog),
    );
    if (state.context?.active == true && state.catalog.isNotEmpty) {
      await preferences.setBool(_resumeAllowedKey, true);
    }
  }

  Future<bool> canResumeOffline() async {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_resumeAllowedKey) != true) return false;
    final state = await load();
    return state.ready && state.catalog.isNotEmpty;
  }

  Future<void> disableOfflineResume() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_resumeAllowedKey, false);
  }

  Future<void> clearCatalog() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_contextKey);
    await preferences.remove(_catalogKey);
    await preferences.setBool(_resumeAllowedKey, false);
  }

  static String _encodeCatalog(OfflineCatalog catalog) =>
      jsonEncode(_catalogToJson(catalog));

  static Map<String, dynamic> _catalogToJson(OfflineCatalog catalog) => {
    'changes_cursor': catalog.changesCursor,
    'allow_overselling': catalog.allowOverselling,
    'cached_at': catalog.cachedAt?.toIso8601String(),
    'products': catalog.products
        .map(
          (product) => {
            'id': product.id,
            'name': product.name,
            'name_en': product.nameEn,
            'name_ar': product.nameAr,
            'sku': product.sku,
            'barcode': product.barcode,
            'category_id': product.categoryId,
            'sub_category_id': product.editDetails?.subCategoryId,
            'purchase_price': product.purchasePrice,
            'selling_price': product.sellingPrice,
            'stock': product.stock,
            'minimum_stock': product.minimumStock,
            'variation_id': product.variationId,
            'tax_percent': product.taxPercent,
            'selling_price_includes_tax': product.sellingPriceIncludesTax,
            'unit': product.unit,
            'unit_id': product.unitId,
            'tax_id': product.taxId,
            'active': product.active,
            'image_url': product.imageUrl,
            'modifier_groups': product.modifierGroups
                .map(
                  (group) => {
                    'id': group.id,
                    'name': group.name,
                    'is_active': group.isActive,
                    'is_required': group.isRequired,
                    'min_selections': group.minSelections,
                    'max_selections': group.maxSelections,
                    'sort_order': group.sortOrder,
                    'order_version': group.orderVersion,
                    'options_order_version': group.optionsOrderVersion,
                    'options': group.options
                        .map(
                          (option) => {
                            'variation_id': option.variationId,
                            'name': option.name,
                            'sub_sku': option.subSku,
                            'is_active': option.isActive,
                            'is_available': option.isAvailable,
                            'price_adjustment': option.priceAdjustment,
                            'price_includes_tax': option.priceIncludesTax,
                            'sort_order': option.sortOrder,
                          },
                        )
                        .toList(),
                  },
                )
                .toList(),
            'modifier_groups_order_version': product.modifierGroupsOrderVersion,
          },
        )
        .toList(),
    'categories': catalog.categories.map(_categoryToJson).toList(),
    'customers': catalog.customers
        .map(
          (customer) => {
            'id': customer.id,
            'name': customer.name,
            'phone': customer.phone,
            'email': customer.email,
            'address': customer.address,
            'tax_number': customer.taxNumber,
            'business_name': customer.businessName,
            'contact_id': customer.contactId,
            'pay_term_number': customer.payTermNumber,
            'pay_term_type': customer.payTermType,
          },
        )
        .toList(),
    'locations': catalog.locations
        .map((item) => {'id': item.id, 'name': item.name})
        .toList(),
    'payment_options': catalog.paymentOptions
        .map((item) => {'code': item.code, 'label': item.label})
        .toList(),
    'taxes': catalog.taxes
        .map((item) => {'id': item.id, 'name': item.name, 'value': item.value})
        .toList(),
  };

  static OfflineCatalog _catalogFromJson(
    Map<String, dynamic> json,
  ) => OfflineCatalog(
    changesCursor: (json['changes_cursor'] as num?)?.toInt() ?? 0,
    allowOverselling: json['allow_overselling'] == true,
    cachedAt: DateTime.tryParse('${json['cached_at'] ?? ''}'),
    products: (json['products'] as List? ?? const [])
        .whereType<Map>()
        .map((raw) {
          final item = Map<String, dynamic>.from(raw);
          return Product(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            nameEn: '${item['name_en'] ?? ''}',
            nameAr: '${item['name_ar'] ?? ''}',
            sku: '${item['sku'] ?? ''}',
            barcode: '${item['barcode'] ?? ''}',
            editDetails: item['sub_category_id'] == null ? null
                : ProductEditDetails(subCategoryId: item['sub_category_id'].toString()),
            categoryId: '${item['category_id'] ?? ''}',
            purchasePrice: (item['purchase_price'] as num?)?.toInt() ?? 0,
            sellingPrice: (item['selling_price'] as num?)?.toInt() ?? 0,
            stock: (item['stock'] as num?)?.toDouble() ?? 0,
            minimumStock: (item['minimum_stock'] as num?)?.toInt() ?? 0,
            variationId: '${item['variation_id'] ?? ''}',
            taxPercent: (item['tax_percent'] as num?)?.toDouble() ?? 0,
            // Cached catalog prices have always used sell_price_inc_tax. Treat
            // older records without this marker as inclusive during migration.
            sellingPriceIncludesTax:
                item['selling_price_includes_tax'] != false,
            unit: '${item['unit'] ?? 'pc'}',
            unitId: '${item['unit_id'] ?? ''}',
            taxId: '${item['tax_id'] ?? ''}',
            active: item['active'] != false,
            imageUrl: '${item['image_url'] ?? ''}',
            modifierGroups: (item['modifier_groups'] as List? ?? const [])
                .whereType<Map>()
                .map((rawGroup) {
                  final group = Map<String, dynamic>.from(rawGroup);
                  return ModifierGroup(
                    id: '${group['id'] ?? ''}',
                    name: '${group['name'] ?? ''}',
                    isActive: group['is_active'] != false,
                    isRequired: group['is_required'] == true,
                    minSelections:
                        (group['min_selections'] as num?)?.toInt() ?? 0,
                    maxSelections: (group['max_selections'] as num?)?.toInt(),
                    sortOrder: (group['sort_order'] as num?)?.toInt() ?? 0,
                    orderVersion:
                        (group['order_version'] as num?)?.toInt() ?? 1,
                    optionsOrderVersion:
                        (group['options_order_version'] as num?)?.toInt() ?? 1,
                    options: (group['options'] as List? ?? const [])
                        .whereType<Map>()
                        .map((rawOption) {
                          final option = Map<String, dynamic>.from(rawOption);
                          return ModifierOption(
                            variationId: '${option['variation_id'] ?? ''}',
                            name: '${option['name'] ?? ''}',
                            subSku: '${option['sub_sku'] ?? ''}',
                            isActive: option['is_active'] != false,
                            isAvailable: option['is_available'] != false,
                            priceAdjustment:
                                (option['price_adjustment'] as num?)?.toInt() ??
                                0,
                            priceIncludesTax:
                                option['price_includes_tax'] != false,
                            sortOrder:
                                (option['sort_order'] as num?)?.toInt() ?? 0,
                          );
                        })
                        .toList(growable: false),
                  );
                })
                .toList(growable: false),
            modifierGroupsOrderVersion:
                (item['modifier_groups_order_version'] as num?)?.toInt() ?? 1,
          );
        })
        .toList(growable: false),
    categories: (json['categories'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => _categoryFromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false),
    customers: (json['customers'] as List? ?? const [])
        .whereType<Map>()
        .map((raw) {
          final item = Map<String, dynamic>.from(raw);
          return Customer(
            id: '${item['id'] ?? ''}',
            name: '${item['name'] ?? ''}',
            phone: '${item['phone'] ?? ''}',
            email: '${item['email'] ?? ''}',
            address: '${item['address'] ?? ''}',
            taxNumber: item['tax_number']?.toString(),
            businessName: '${item['business_name'] ?? ''}',
            contactId: '${item['contact_id'] ?? ''}',
            payTermNumber: '${item['pay_term_number'] ?? ''}',
            payTermType: '${item['pay_term_type'] ?? 'days'}',
          );
        })
        .toList(growable: false),
    locations: (json['locations'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (item) =>
              BusinessLocation(id: '${item['id']}', name: '${item['name']}'),
        )
        .toList(growable: false),
    paymentOptions: (json['payment_options'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (item) =>
              PaymentOption(code: '${item['code']}', label: '${item['label']}'),
        )
        .toList(growable: false),
    taxes: (json['taxes'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (item) => LookupOption(
            id: '${item['id']}',
            name: '${item['name']}',
            value: (item['value'] as num?)?.toDouble(),
          ),
        )
        .toList(growable: false),
  );

  static Map<String, dynamic> _categoryToJson(Category category) => {
    'id': category.id,
    'name': category.name,
    'name_en': category.nameEn,
    'name_ar': category.nameAr,
    'icon': category.icon,
    'active': category.active,
    'sort_order': category.sortOrder,
    'order_version': category.orderVersion,
    'subcategories': category.subCategories.map(_categoryToJson).toList(),
  };

  static Category _categoryFromJson(Map<String, dynamic> json) => Category(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    nameEn: '${json['name_en'] ?? ''}',
    nameAr: '${json['name_ar'] ?? ''}',
    icon: '${json['icon'] ?? ''}',
    active: json['active'] != false,
    sortOrder: (json['sort_order'] as num?)?.toInt() ?? 0,
    orderVersion: (json['order_version'] as num?)?.toInt() ?? 1,
    subCategories: (json['subcategories'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => _categoryFromJson(Map<String, dynamic>.from(item)))
        .toList(growable: false),
  );
}
