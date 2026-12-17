import 'dart:typed_data';

class ErpInvoiceDesign {
  const ErpInvoiceDesign({required this.key, required this.name});
  factory ErpInvoiceDesign.fromJson(Map<String, dynamic> json) {
    final key = (json['design'] ?? json['key'] ?? json['id'] ?? '').toString();
    return ErpInvoiceDesign(
      key: key,
      name: (json['design_name'] ?? json['name'] ?? json['label'] ?? key)
          .toString(),
    );
  }
  final String key;
  final String name;
}

class ErpInvoiceLayout {
  const ErpInvoiceLayout({
    required this.id,
    required this.name,
    required this.design,
    required this.designName,
    required this.isSelected,
    required this.previewUrl,
    this.offlineSupported = false,
    this.offlineConfigUrl = '',
    this.rendererProfile = '',
    this.paperFormat = 'a4',
    this.paperWidthMm = 210,
  });

  final String id;
  final String name;
  final String design;
  final String designName;
  final bool isSelected;
  final String previewUrl;
  final bool offlineSupported;
  final String offlineConfigUrl;
  final String rendererProfile;
  final String paperFormat;
  final int paperWidthMm;

  bool get isThermal => paperFormat.startsWith('thermal_');

  String get paperLabel => switch (paperFormat) {
    'thermal_80mm' => 'Thermal 80 mm',
    'thermal_58mm' => 'Thermal 58 mm',
    _ => 'A4',
  };
}

class OfflineInvoiceLayoutBundle {
  const OfflineInvoiceLayoutBundle({
    required this.manifest,
    this.assets = const {},
  });

  final Map<String, dynamic> manifest;
  final Map<String, Uint8List> assets;

  String get rendererProfile =>
      (manifest['layout'] as Map?)?['renderer_profile']?.toString() ??
      manifest['renderer_profile']?.toString() ??
      '';

  String get revision =>
      (manifest['layout'] as Map?)?['revision']?.toString() ?? '';
  String get locationId =>
      (manifest['layout'] as Map?)?['location_id']?.toString() ?? '';
  String get documentType =>
      (manifest['layout'] as Map?)?['document_type']?.toString() ?? 'pos';
}

class ErpInvoiceLayoutCatalog {
  const ErpInvoiceLayoutCatalog({
    required this.locationId,
    required this.documentType,
    required this.currentLayoutId,
    required this.layouts,
  });

  final String locationId;
  final String documentType;
  final String? currentLayoutId;
  final List<ErpInvoiceLayout> layouts;

  ErpInvoiceLayout? get selectedLayout {
    for (final layout in layouts) {
      if (layout.id == currentLayoutId || layout.isSelected) return layout;
    }
    return null;
  }
}

class ErpInvoicePdf {
  const ErpInvoicePdf({
    required this.bytes,
    required this.fileName,
    this.paperWidthMm,
    this.useWindowsDriver = false,
  });

  final bool useWindowsDriver;

  final Uint8List bytes;
  final String fileName;
  final int? paperWidthMm;
}
