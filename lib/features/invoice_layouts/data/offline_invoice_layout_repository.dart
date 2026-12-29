import 'dart:convert';
import 'package:flutter/foundation.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/invoice_layout_entities.dart';
import '../../../core/storage/windows_cache.dart';

class OfflineInvoiceLayoutRepository {
  static const _legacyPrefix = 'offline_invoice_layout_v1_';
  static const _bundlePrefix = 'offline_invoice_layout_v2_bundle_';
  static const _selectionPrefix = 'offline_invoice_layout_v2_selection_';
  static const _catalogPrefix = 'offline_invoice_layout_v2_catalog_';

  String? _lastEncodedBundle;
  OfflineInvoiceLayoutBundle? _lastDecodedBundle;

  Future<void> _saveIfChanged(SharedPreferences prefs, String key, String value) async {
    if (prefs.getString(key) != value) await prefs.setString(key, value);
  }

  Future<String?> _readCache(String key) async =>
      (await SharedPreferences.getInstance()).getString(key) ?? await readWindowsCache(key);

  Future<void> _saveCache(String key, String value) async {
    if (await _readCache(key) == value) return;
    if (!await writeWindowsCache(key, value)) {
      await (await SharedPreferences.getInstance()).setString(key, value);
    }
  }

  Future<String?> selectedProvisionalLayout(String locationId) async =>
      (await SharedPreferences.getInstance())
          .getString('offline_provisional_layout_v1_$locationId');

  Future<void> selectProvisionalLayout(String locationId, String? layoutId) async {
    final preferences = await SharedPreferences.getInstance();
    final key = 'offline_provisional_layout_v1_$locationId';
    if (layoutId == null) {
      await preferences.remove(key);
    } else {
      await _saveIfChanged(preferences, key, layoutId);
    }
  }

  Future<Uint8List?> loadIssuedAsset(String hash) async {
    final encoded = await _readCache('issued_receipt_asset_v1_$hash');
    if (encoded == null) return null;
    try {
      return base64Decode(encoded);
    } on FormatException {
      return null;
    }
  }

  Future<void> saveIssuedAsset(String hash, Uint8List bytes) async {
    await _saveCache('issued_receipt_asset_v1_$hash', base64Encode(bytes));
  }

  String _scope(String locationId, String documentType) =>
      '${locationId}_$documentType';

  String _legacyKey(String locationId, String documentType) =>
      '$_legacyPrefix${_scope(locationId, documentType)}';

  String _bundleKey(String locationId, String documentType, String layoutId) =>
      '$_bundlePrefix${_scope(locationId, documentType)}_$layoutId';

  String _selectionKey(String locationId, String documentType) =>
      '$_selectionPrefix${_scope(locationId, documentType)}';

  String _catalogKey(String locationId, String documentType) =>
      '$_catalogPrefix${_scope(locationId, documentType)}';

  Future<void> save(
    OfflineInvoiceLayoutBundle bundle, {
    String? layoutId,
    bool selected = true,
  }) async {
    final resolvedLayoutId =
        layoutId ??
        (bundle.manifest['layout'] as Map?)?['id']?.toString() ??
        '';
    if (resolvedLayoutId.isEmpty) return;
    final payload = {
      'manifest': bundle.manifest,
      'assets': bundle.assets.map(
        (key, value) => MapEntry(key, base64Encode(value)),
      ),
    };
    final preferences = await SharedPreferences.getInstance();
    await _saveCache(
      _bundleKey(bundle.locationId, bundle.documentType, resolvedLayoutId),
      jsonEncode(payload),
    );
    if (selected) {
      await _saveIfChanged(
        preferences,
        _selectionKey(bundle.locationId, bundle.documentType),
        resolvedLayoutId,
      );
    }
  }

  Future<OfflineInvoiceLayoutBundle?> load(
    String locationId,
    String documentType,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    final selectedLayoutId = preferences.getString(
      _selectionKey(locationId, documentType),
    );
    if (selectedLayoutId != null && selectedLayoutId.isNotEmpty) {
      return _decode(
        await _readCache(
          _bundleKey(locationId, documentType, selectedLayoutId),
        ),
      );
    }
    return _decode(preferences.getString(_legacyKey(locationId, documentType)));
  }

  Future<OfflineInvoiceLayoutBundle?> loadLayout(
    String locationId,
    String documentType,
    String layoutId,
  ) async => _decode(
    await _readCache(
      _bundleKey(locationId, documentType, layoutId),
    ),
  );

  Future<void> saveCatalog(ErpInvoiceLayoutCatalog catalog) async {
    final payload = {
      'location_id': catalog.locationId,
      'document_type': catalog.documentType,
      'current_layout_id': catalog.currentLayoutId,
      'layouts': catalog.layouts
          .map(
            (layout) => {
              'id': layout.id,
              'name': layout.name,
              'design': layout.design,
              'design_name': layout.designName,
              'is_selected': layout.isSelected,
              'preview_url': layout.previewUrl,
              'offline_supported': layout.offlineSupported,
              'offline_config_url': layout.offlineConfigUrl,
              'renderer_profile': layout.rendererProfile,
              'paper_format': layout.paperFormat,
              'paper_width_mm': layout.paperWidthMm,
            },
          )
          .toList(growable: false),
    };
    await _saveIfChanged(
      await SharedPreferences.getInstance(),
      _catalogKey(catalog.locationId, catalog.documentType),
      jsonEncode(payload),
    );
  }

  Future<ErpInvoiceLayoutCatalog?> loadCatalog(
    String locationId,
    String documentType,
  ) async {
    final text = (await SharedPreferences.getInstance()).getString(
      _catalogKey(locationId, documentType),
    );
    if (text == null) return null;
    try {
      final payload = Map<String, dynamic>.from(jsonDecode(text) as Map);
      final layouts = (payload['layouts'] as List? ?? const [])
          .whereType<Map>()
          .map((raw) {
            final layout = Map<String, dynamic>.from(raw);
            return ErpInvoiceLayout(
              id: layout['id']?.toString() ?? '',
              name: layout['name']?.toString() ?? 'Invoice layout',
              design: layout['design']?.toString() ?? '',
              designName: layout['design_name']?.toString() ?? '',
              isSelected: layout['is_selected'] == true,
              previewUrl: layout['preview_url']?.toString() ?? '',
              offlineSupported: layout['offline_supported'] == true,
              offlineConfigUrl: layout['offline_config_url']?.toString() ?? '',
              rendererProfile: layout['renderer_profile']?.toString() ?? '',
              paperFormat: layout['paper_format']?.toString() ?? 'a4',
              paperWidthMm:
                  int.tryParse(layout['paper_width_mm']?.toString() ?? '') ??
                  210,
            );
          })
          .where((layout) => layout.id.isNotEmpty)
          .toList(growable: false);
      return ErpInvoiceLayoutCatalog(
        locationId: payload['location_id']?.toString() ?? locationId,
        documentType: payload['document_type']?.toString() ?? documentType,
        currentLayoutId: payload['current_layout_id']?.toString(),
        layouts: layouts,
      );
    } catch (_) {
      return null;
    }
  }

  Future<OfflineInvoiceLayoutBundle?> _decode(String? text) async {
    if (text == null) return null;
    if (identical(text, _lastEncodedBundle)) return _lastDecodedBundle;
    final bundle = await compute(_decodeBundle, text);
    _lastEncodedBundle = text;
    _lastDecodedBundle = bundle;
    return bundle;
  }

  static OfflineInvoiceLayoutBundle? _decodeBundle(String text) {
    try {
      final payload = Map<String, dynamic>.from(jsonDecode(text) as Map);
      final assets = Map<String, dynamic>.from(
        payload['assets'] as Map? ?? const {},
      ).map((key, value) => MapEntry(key, base64Decode(value.toString())));
      return OfflineInvoiceLayoutBundle(
        manifest: Map<String, dynamic>.from(payload['manifest'] as Map),
        assets: assets,
      );
    } catch (_) {
      return null;
    }
  }
}
