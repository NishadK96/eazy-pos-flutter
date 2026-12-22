import '../../../core/theme/font_preferences.dart';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:barcode/barcode.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform, kIsWeb;
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox, WidgetSpan;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'receipt_logo_raster.dart';

typedef _Json = Map<String, dynamic>;

class ConnectorReceiptLayout {
  ConnectorReceiptLayout(this._receipt)
    : _spec = _object(_receipt['local_render']),
      _phaseOneQr = null,
      _useSimplifiedHeading = false,
      anasThermal = false,
      _offlineLogo = null;

  ConnectorReceiptLayout.provisional(
    Map<String, dynamic> spec, {
    String? phaseOneQr,
    bool useSimplifiedHeading = false,
    this.anasThermal = false,
    Uint8List? offlineLogo,
  }) : _receipt = const {},
       _spec = spec,
       _phaseOneQr = phaseOneQr,
       _useSimplifiedHeading = useSimplifiedHeading,
       _offlineLogo = offlineLogo;

  static const designs = {
    'arabic-simple-80mm': 80,
    'ar-recipt': 80,
    'ar-recipt-58': 58,
    'ar-recipt-58-original': 58,
    'arabic-compact': 80,
    'sup-bilingual-aren-80mm': 80,
    'sup-bilingual-aren-58mm': 58,
  };
  static const _features = {
    'stack',
    'row',
    'box',
    'text',
    'separator',
    'spacer',
    'image',
    'qr',
    'barcode',
    'repeat',
    'money',
    'visible_if',
    'script_font_runs',
    'bold_text',
    'money_symbol_image',
    'hard_line_breaks',
  };
  static final _fonts = <String, Future<void>>{};
  static final _arabic = RegExp(r'[\u0600-\u06ff\u0750-\u077f\u08a0-\u08ff]+');

  final String? _phaseOneQr;
  final bool _useSimplifiedHeading;
  final bool anasThermal;
  bool get _compact => anasThermal && !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;
  void Function(String)? onProductStyle;
  static final _labels = _LabelCache();
  int _labelHits = 0;
  final Uint8List? _offlineLogo;
  final _Json _receipt;
  final _Json _spec;
  String? get design => _spec['source_design'] as String?;
  bool get _isSimpleOffline =>
      _spec['contract'] == 'connector-provisional-layout' &&
      _spec['design_version'] == 'arabic-simple-80mm@1';

  bool get _thermalOfflineFinish =>
      _isSimpleOffline ||
      (_spec['contract'] == 'connector-provisional-layout' &&
          _spec['design_version'] == 'sup-bilingual-aren-80mm@1');

  late final _Json _typography = _object(_spec['typography']);
  late final _Json _money = _object(_spec['money']);
  final _families = <String, String>{};
  final _pdfImages = <String, pw.ImageProvider>{};
  final _inlineImages = <String, ui.Image>{};

  static _Json _object(Object? value) => value is _Json ? value : const {};
  static Iterable<_Json> _objects(Object? value) =>
      (value as List).cast<_Json>();
  static double _mm(Object? value) => (value as num?)?.toDouble() ?? 0;
  static double _pt(Object? value) => _mm(value) * PdfPageFormat.mm;

  static String? issuedLayoutId(Map<String, dynamic> receipt) =>
      _object(_object(receipt['layout'])['layout'])['id']?.toString();

  bool supports(String layoutId, String paperFormat) {
    final design = _spec['source_design'];
    final issuedDesign = _object(
      _object(_receipt['layout'])['layout'],
    )['source_design'];
    final width = designs[design];
    final paper = _object(_spec['paper']);
    final features = _spec['required_features'];
    return _receipt['schema_version'] == '1.0' &&
        _receipt['state'] == 'ready' &&
        issuedLayoutId(_receipt) == layoutId &&
        _spec['contract'] == 'eazyerp.receipt-layout' &&
        _spec['contract_version'] == 1 &&
        _spec['state'] == 'available' &&
        (issuedDesign == null || issuedDesign == design) &&
        width != null &&
        _spec['design_version'] == '$design@1' &&
        paperFormat == 'thermal_${width}mm' &&
        paper['profile'] == 'thermal-$width' &&
        paper['paper_width_mm'] == width &&
        features is List &&
        features.every(_features.contains);
  }

  Future<Uint8List> pdf(
    Future<Uint8List?> Function(Map<String, dynamic>) loadAsset, {
    Expando<String>? verifiedHashes,
    void Function(String)? onTiming,
  }) async {
    _labelHits = 0;
    _overrides.clear();
    if (_spec['contract'] == 'connector-provisional-layout') {
      final choice = FontPreferences.current.value;
      for (final entry in {'arabic': choice.arabic, 'latin': choice.english}.entries) {
        final family = entry.value;
        if (family == null) continue;
        for (final bold in [false, true]) {
          final name = 'Offline-$family-$bold';
          try {
            await _fonts.putIfAbsent(name, () async {
              final loader = FontLoader(name)
                ..addFont(rootBundle.load(FontPreferences.asset(family, bold)));
              await loader.load();
            });
            _overrides[(entry.key, bold)] = name;
          } catch (_) {
            _fonts.remove(name);
            // Retain the ERP face if a local font cannot be loaded.
          }
        }
      }
    }
    try {
      await Future.wait(
        _objects(_spec['assets']).map((asset) async {
          final id = asset['id'] as String;
          final bytes = await loadAsset(asset);
          if (bytes == null) {
            if (asset['required'] == true) {
              throw const FormatException(
                'Required receipt asset unavailable.',
              );
            }
            return;
          }
          if (asset['kind'] == 'font') {
            final digest = verifiedHashes?[bytes] ?? sha256.convert(bytes).toString();
            final family = 'Receipt-$digest';
            final loading = _fonts.putIfAbsent(family, () async {
              final loader = FontLoader(family)
                ..addFont(Future.value(ByteData.sublistView(bytes)));
              await loader.load();
            });
            try {
              await loading;
            } catch (_) {
              _fonts.remove(family);
              rethrow;
            }
            _families[id] = family;
          } else {
            _pdfImages[id] = pw.MemoryImage(bytes);
          }
        }),
      );
      final symbol = _object(_money['symbol']);
      if (symbol['type'] == 'image') {
        final id = symbol['asset_id'] as String;
        final codec = await ui.instantiateImageCodec(
          _pdfImages[id] is pw.MemoryImage
              ? (_pdfImages[id] as pw.MemoryImage).bytes
              : throw const FormatException(
                  'Receipt currency symbol unavailable.',
                ),
        );
        try {
          _inlineImages[id] = (await codec.getNextFrame()).image;
        } finally {
          codec.dispose();
        }
      }
      final paper = _object(_spec['paper']);
      final original = _edges(paper['margins_mm'], compact: _compact);
      // Match the POS80ENG printable area before laying out text, so the
      // driver never needs to shrink a finished bitmap to clear the right edge.
      final margins = anasThermal && defaultTargetPlatform == TargetPlatform.windows
          ? pw.EdgeInsets.fromLTRB(
              _pt(2.5), original.top, _pt(9.5), original.bottom,
            )
          : original;
      final width = _pt(paper['paper_width_mm']);
      final printable = math.min(
        _pt(paper['printable_width_mm']),
        width - margins.horizontal,
      );
      if (printable <= 0) throw const FormatException('Invalid receipt width.');
      onTiming?.call('receipt assets ready');
      final widget = await _draw(
        _object(_spec['layout']),
        printable,
        _object(_spec['values']),
      );
      if (_labelHits > 0) onTiming?.call('receipt text reused');
      onTiming?.call('receipt layout ready');
      final logo = _thermalOfflineFinish ? _missingHeaderLogo() : null;
      final document = pw.Document();
      document.addPage(
        pw.Page(
          pageFormat: PdfPageFormat(width, double.infinity),
          margin: margins,
          build: (_) => pw.Align(
            alignment: pw.Alignment.topCenter,
            child: pw.SizedBox(
              width: printable,
              child: _phaseOneQr == null && logo == null
                  ? widget
                  : pw.Column(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [
                        if (logo != null) ...[
                          if (_compact)
                            _anasLogo(logo, printable)
                          else
                            pw.Image(logo, width: _pt(19), height: _pt(16)),
                          pw.SizedBox(height: _pt(1.5)),
                        ],
                        widget,
                        if (_phaseOneQr != null) ...[
                          pw.SizedBox(height: _compact ? 2 : 8),
                          pw.Padding(
                            padding: const pw.EdgeInsets.all(8),
                            child: pw.BarcodeWidget(
                              barcode: pw.Barcode.qrCode(),
                              data: _phaseOneQr,
                              drawText: false,
                              width: 76,
                              height: 76,
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      );
      onTiming?.call('receipt PDF save started');
      final bytes = await document.save();
      if (_logoBounds != null) receiptLogoBounds[bytes] = _logoBounds;
      return bytes;
    } finally {
      for (final image in _inlineImages.values) {
        image.dispose();
      }
      _inlineImages.clear();
    }
  }

  // Keep the Anas wordmark near three quarters of the 80 mm roll.
  // Use the same box for the ERP image and the cached header fallback.
  PdfRect? _logoBounds;

  pw.Widget _anasLogo(pw.ImageProvider image, double available) =>
      pw.Center(
        child: pw.SizedBox(
          width: math.min(available, _pt(64)),
          height: _pt(28),
          child: pw.CustomPaint(
            child: pw.Image(image, fit: pw.BoxFit.contain),
            foregroundPainter: (canvas, size) {
              // Cover the actual fitted image boundary, including hairlines
              // introduced when the PDF renderer samples the bitmap edges.
              final w = image.width;
              final h = image.height;
              if (w == null || h == null || w <= 0 || h <= 0) return;
              final scale = math.min(size.x / w, size.y / h);
              final width = w * scale;
              final height = h * scale;
              final origin = canvas.getTransform().getTranslation();
              _logoBounds = PdfRect(
                origin.x + (size.x - width) / 2,
                origin.y + (size.y - height) / 2,
                width,
                height,
              );
              final edge = _pt(0.30);
              if (width <= 2 * edge || height <= 2 * edge) return;
              canvas
                ..saveContext()
                ..setStrokeColor(PdfColors.white)
                ..setLineWidth(edge * 2)
                ..drawRect((size.x - width) / 2, (size.y - height) / 2, width, height)
                ..strokePath()
                ..restoreContext();
            },
          ),
        ),
      );

  static bool _onlyLogo(_Json node) {
    if (node['type'] == 'image') return node['asset_id'] == 'logo';
    if (node['type'] != 'box' && node['type'] != 'stack') return false;
    final children = _objects(node['children']).where((n) => n['type'] != 'spacer');
    return children.isNotEmpty && children.every(_onlyLogo);
  }

  pw.MemoryImage? _missingHeaderLogo() {
    bool hasLogo(Object? value) {
      if (value is List) return value.any(hasLogo);
      if (value is! Map) return false;
      final asset = value['asset_id'];
      if (value['type'] == 'image' &&
          asset is String &&
          asset.toLowerCase().contains('logo') &&
          _pdfImages.containsKey(asset)) {
        return true;
      }
      return value.values.any(hasLogo);
    }

    final bytes = _offlineLogo;
    if (bytes == null || hasLogo(_spec['layout'])) return null;
    try {
      return pw.MemoryImage(bytes);
    } catch (_) {
      return null;
    }
  }

  static pw.EdgeInsets _edges(Object? value, {bool compact = false}) {
    final edges = _object(value);
    double vertical(Object? mm) => _pt(mm) * (compact ? 0.45 : 1.0);
    return pw.EdgeInsets.fromLTRB(
      _pt(edges['left']),
      vertical(edges['top']),
      _pt(edges['right']),
      vertical(edges['bottom']),
    );
  }

  static Object? _value(_Json scope, Object? path) {
    Object? current = scope;
    for (final key in (path as String).split('.')) {
      current = _object(current)[key];
    }
    return current;
  }

  static bool _present(Object? value) =>
      value != null &&
      value != false &&
      value != '' &&
      (value is! List || value.isNotEmpty);

  static pw.Alignment _alignment(Object? align) => switch (align) {
    'right' => pw.Alignment.topRight,
    'center' => pw.Alignment.topCenter,
    _ => pw.Alignment.topLeft,
  };

  Future<pw.Widget> _children(
    Object? children,
    double width,
    _Json scope,
  ) async => pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
    children: await Future.wait(
      _objects(children).map((child) => _draw(child, width, scope)),
    ),
  );

  Future<pw.Widget> _draw(_Json node, double width, _Json scope) async {
    final condition = _object(node['visible_if']);
    if (condition.containsKey('present') &&
            !_present(_value(scope, condition['present'])) ||
        condition.containsKey('absent') &&
            _present(_value(scope, condition['absent']))) {
      return pw.SizedBox();
    }
    final tighten = _compact && node['type'] != 'qr' && node['type'] != 'barcode';
    final specifiedPadding = _edges(node['padding_mm'], compact: tighten);
    // Keep the amounts and right-aligned labels clear of the printed border.
    final padding = _thermalOfflineFinish && node['type'] == 'box'
        ? pw.EdgeInsets.fromLTRB(
            math.max(specifiedPadding.left, 1.5 * PdfPageFormat.mm),
            math.max(specifiedPadding.top, _pt(0.8)),
            math.max(specifiedPadding.right, _pt(1.5)),
            math.max(specifiedPadding.bottom, _pt(0.8)),
          )
        : specifiedPadding;
    final margin = _edges(node['margin_mm'], compact: tighten);
    final inner = width - padding.horizontal - margin.horizontal;
    if (inner <= 0) throw const FormatException('Invalid receipt node width.');
    pw.Widget content;
    switch (node['type']) {
      case 'stack':
      case 'box':
        content = await _children(node['children'], inner, scope);
      case 'row':
        final cells = _objects(node['cells']).toList();
        final ordered = node['direction'] == 'rtl' ? cells.reversed : cells;
        content = pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: await Future.wait(
            ordered.map((cell) async {
              final size = inner * _mm(cell['width_pct']) / 100;
              final inset = _edges(cell['padding_mm'], compact: _compact);
              final children = _objects(cell['children'])
                  .map(
                    (child) => <String, dynamic>{
                      'align': cell['align'],
                      ...child,
                    },
                  )
                  .toList();
              return pw.SizedBox(
                width: size,
                child: pw.Padding(
                  padding: inset,
                  child: await _children(
                    children,
                    size - inset.horizontal,
                    scope,
                  ),
                ),
              );
            }),
          ),
        );
      case 'repeat':
        final values = _value(scope, node['source']);
        if (values is! List)
          throw const FormatException('Invalid receipt repeat source.');
        content = pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: await Future.wait(
            values.map(
              (value) => _children(node['children'], inner, {
                ...scope,
                node['as'] as String: value,
              }),
            ),
          ),
        );
      case 'text':
        content = await _text(node, inner, scope);
      case 'separator':
        final specifiedThickness = _pt(node['thickness_mm']);
        final thickness = _thermalOfflineFinish
            ? math.max(specifiedThickness, _pt(anasThermal ? 0.32 : 0.22))
            : specifiedThickness;
        content = pw.SizedBox(
          width: inner,
          height: thickness,
          child: pw.CustomPaint(
            painter: (canvas, size) {
              final step = node['style'] == 'solid' ? inner : thickness * 5;
              final length = node['style'] == 'dotted' ? thickness : step * .65;
              canvas.setFillColor(PdfColors.black);
              for (var x = 0.0; x < inner; x += step) {
                canvas.drawRect(
                  x,
                  0,
                  math.min(
                    inner - x,
                    node['style'] == 'solid' ? inner : length,
                  ),
                  thickness,
                );
              }
              canvas.fillPath();
            },
          ),
        );
      case 'spacer':
        final height = _pt(node['height_mm']);
        content = pw.SizedBox(
          height: _compact
              ? math.min(height * 0.45, _pt(1.2))
              : _isSimpleOffline ? math.min(height, _pt(3.2)) : height,
        );
      case 'image':
        final image = _pdfImages[node['asset_id']];
        final compactLogo = _compact && node['asset_id'] == 'logo';
        final imageHeight = _pt(node['height_mm']);
        final maxWidth = node['max_width_mm'] == null
            ? inner
            : math.min(inner, _pt(node['max_width_mm']));
        content = image == null
            ? pw.SizedBox()
            : compactLogo
            ? _anasLogo(image, maxWidth)
            : pw.Align(
                alignment: _alignment(node['align']),
                child: pw.SizedBox(
                  width: maxWidth,
                  height: imageHeight,
                  child: pw.Image(
                    image,
                    fit: switch (node['fit']) {
                      'fill' => pw.BoxFit.fill,
                      'cover' => pw.BoxFit.cover,
                      'none' => pw.BoxFit.none,
                      'scale-down' => pw.BoxFit.scaleDown,
                      _ => pw.BoxFit.contain,
                    },
                  ),
                ),
              );
      case 'qr':
        content = _qr(node, inner);
      case 'barcode':
        if (_spec['contract'] == 'connector-provisional-layout') {
          throw const FormatException('Barcode in provisional receipt layout.');
        }
        content = _barcode(node, inner, scope);
      default:
        throw const FormatException('Unsupported receipt layout node.');
    }
    content = pw.Padding(padding: padding, child: content);
    if (node['type'] == 'box' && !(_compact && _onlyLogo(node))) {
      final border = _object(node['border']);
      final specifiedLine = _pt(border['thickness_mm']);
      final line = _thermalOfflineFinish && specifiedLine > 0
          ? math.max(specifiedLine, _pt(0.22))
          : specifiedLine;
      final radius = _pt(border['radius_mm']);
      content = pw.Stack(
        children: [
          content,
          pw.Positioned.fill(
            child: pw.CustomPaint(
              painter: (canvas, size) {
                if (size.x <= line || size.y <= line) return;
                canvas
                  ..saveContext()
                  ..setStrokeColor(PdfColors.black)
                  ..setLineWidth(line)
                  ..setLineDashPattern(switch (border['style']) {
                    'dashed' => [line * 3, line * 2],
                    'dotted' => [line, line * 2],
                    _ => [],
                  });
                final w = size.x - line;
                final h = size.y - line;
                if (radius > 0) {
                  final corner = math.min(radius, math.min(w, h) / 2);
                  canvas.drawRRect(line / 2, line / 2, w, h, corner, corner);
                } else {
                  canvas.drawRect(line / 2, line / 2, w, h);
                }
                canvas
                  ..strokePath()
                  ..restoreContext();
              },
            ),
          ),
        ],
      );
    }
    return pw.Padding(padding: margin, child: content);
  }

  pw.Widget _barcode(_Json node, double width, _Json scope) {
    final data = _value(scope, node['value']);
    if (node['format'] != 'code128' || data is! String || data.isEmpty) {
      throw const FormatException('Invalid receipt barcode.');
    }
    final barcode = Barcode.code128();
    final unit = barcode
        .make(data, width: 1, height: 1, drawText: false)
        .whereType<BarcodeBar>()
        .map((bar) => bar.width)
        .reduce(math.min);
    final modules = 1 / unit + 20;
    final maxWidth = math.min(width, _pt(node['max_width_mm']));
    final module = math.min(_pt(node['module_width_mm']), maxWidth / modules);
    final size = module * modules;
    return pw.Align(
      alignment: _alignment(node['align']),
      child: pw.BarcodeWidget(
        data: data,
        barcode: barcode,
        width: size,
        height: _pt(node['height_mm']),
        padding: pw.EdgeInsets.symmetric(horizontal: 10 * module),
        drawText: node['show_text'] == true,
        backgroundColor: PdfColors.white,
      ),
    );
  }

  pw.Widget _qr(_Json node, double width) {
    final payload = _object(_receipt['fiscal'])['qr_payload'];
    if (node['source'] != 'fiscal.qr_payload' ||
        payload is! String ||
        payload.isEmpty) {
      throw const FormatException('Issued QR payload unavailable.');
    }
    final barcode = Barcode.qrCode(
      errorCorrectLevel: switch (node['error_correction']) {
        'L' => BarcodeQRCorrectionLevel.low,
        'M' => BarcodeQRCorrectionLevel.medium,
        'Q' => BarcodeQRCorrectionLevel.quartile,
        'H' => BarcodeQRCorrectionLevel.high,
        _ => throw const FormatException('Invalid QR correction level.'),
      },
    );
    final module = barcode
        .make(payload, width: 1, height: 1)
        .whereType<BarcodeBar>()
        .map((bar) => bar.width)
        .reduce(math.min);
    final size = math.min(width, _pt(node['size_mm']));
    final quiet =
        size *
        module *
        _mm(node['quiet_zone_modules']) /
        (1 + 2 * module * _mm(node['quiet_zone_modules']));
    return pw.Align(
      alignment: _alignment(node['align']),
      child: pw.BarcodeWidget(
        data: payload,
        barcode: barcode,
        width: size,
        height: size,
        padding: pw.EdgeInsets.all(quiet),
        drawText: false,
        backgroundColor: PdfColors.white,
      ),
    );
  }

  final _overrides = <(String, bool), String>{};

  String _family(String script, bool bold) {
    final override = _overrides[(script, bold)];
    if (override != null) return override;
    final fonts = _object(_typography['fonts']);
    final assets = _object(_object(fonts[script])['assets']);
    final id = bold ? assets['bold'] ?? assets['regular'] : assets['regular'];
    return _families[id] ??
        (throw const FormatException('Receipt font unavailable.'));
  }

  Future<pw.Widget> _text(_Json node, double width, _Json scope) async {
    final requestedSize = _mm(node['size_pt'] ?? _typography['base_size_pt']);
    final tokens = _objects(node['content']).toList(growable: false);
    final anasProductName = anasThermal &&
        tokens.length == 1 &&
        tokens.single['value'] == 'item.name';
    final anasDetail = anasThermal && tokens.any((token) =>
        const {'item.quantity', 'totals.vat_label', 'tender.label', 'charge.label'}
            .contains(token['value']) ||
        const {
          ' × ', 'المجموع قبل الضريبة', 'المجموع شامل الضريبة',
          'الخصم', 'مصاريف الشحن', 'رسوم التعبئة', 'الباقي', 'المتبقي',
        }.contains(token['literal']));
    final pointSize = anasProductName
        ? math.max(requestedSize, 16.0)
        : anasDetail
        ? math.max(requestedSize, 10.5)
        : _thermalOfflineFinish
        ? math.max(requestedSize, _isSimpleOffline ? 8.75 : 9.25)
        : requestedSize;
    final spans = <InlineSpan>[];
    final placeholders = <PlaceholderDimensions>[];
    final images = <ui.Image>[];
    final color = int.parse(
      (_typography['color'] as String).substring(1),
      radix: 16,
    );

    final centerHeader =
        _thermalOfflineFinish &&
        tokens.any((token) {
          final path = token['value']?.toString() ?? '';
          final literal = token['literal']?.toString() ?? '';
          return (anasThermal &&
                  (path.startsWith('header.') ||
                      path.startsWith('meta.') ||
                      path.startsWith('customer.'))) ||
              path.startsWith('seller.') ||
              path.startsWith('business.') ||
              path.startsWith('merchant.') ||
              const {
                'meta.invoice_no',
                'meta.date',
                'meta.cashier',
              }.contains(path) ||
              const [
                'السجل التجاري',
                'الرقم الضريبي',
                'المرجع المبدئي',
                'رقم الضريبة',
                'الهاتف',
                'الكاشير',
              ].any(literal.contains);
        });
    var centerHeading = centerHeader;
    for (final token in tokens) {
      final money = token.containsKey('money');
      final value =
          token['literal'] ??
          _value(scope, money ? token['money'] : token['value']);
      if (value == null) continue;
      if (value is! String && value is! num) {
        throw const FormatException('Invalid receipt text value.');
      }
      final bold =
          anasDetail ||
          centerHeader ||
          (_isSimpleOffline &&
              tokens.any((part) {
                final path = (part['value'] ?? part['money'])?.toString() ?? '';
                return path == 'totals.total' || path == 'payment.total';
              })) ||
          (_thermalOfflineFinish &&
              (token['value']?.toString().endsWith('.name') == true ||
                  money)) ||
          (money ? _money['weight'] ?? node['weight'] : node['weight']) ==
              'bold';
      // The regular Arabic face loses fine strokes at small thermal sizes.
      final arabic = _family(
        'arabic',
        bold || (_thermalOfflineFinish && requestedSize <= 9.5),
      );
      final latin = _family(
        'latin',
        bold || (_thermalOfflineFinish && requestedSize <= 8.5),
      );
      final preferred = money ? _money['font'] : node['font'];
      void addText(String text, {bool numeric = false}) {
        if (_useSimplifiedHeading && !numeric) {
          text = text
              .replaceAll(
                RegExp(
                  r'provisional\s*[-–—]?\s*pending\s+synchroni[sz]ation',
                  caseSensitive: false,
                ),
                'Simplified Tax invoice',
              )
              .replaceAll(
                RegExp(
                  r'(مستند مبدئي|فاتورة مؤقتة)\s*[-–—]?\s*بانتظار المزامنة',
                ),
                'فاتورة ضريبة مبسطة',
              );
        }
        if (_thermalOfflineFinish &&
            (text.trim().toLowerCase() == 'simplified tax invoice' ||
                text.trim() == 'فاتورة ضريبة مبسطة')) {
          centerHeading = true;
        }
        final arabicRuns = !numeric && preferred != 'latin';
        var offset = 0;
        void addRun(String run, String family) {
          if (run.isEmpty) return;
          spans.add(
            TextSpan(
              text: run,
              style: TextStyle(
                fontFamily: family,
                fontFamilyFallback: [family == latin ? arabic : latin],
                // Each pinned font file is registered as its own family.
                // Avoid synthetic bold on top of the actual bold face.
                fontWeight: bold && !anasProductName && !anasDetail &&
                    (anasThermal || !_thermalOfflineFinish)
                    ? FontWeight.bold
                    : FontWeight.normal,
                fontFeatures: _thermalOfflineFinish && numeric
                    ? const [ui.FontFeature.tabularFigures()]
                    : null,
              ),
            ),
          );
        }

        if (arabicRuns) {
          for (final match in _arabic.allMatches(text)) {
            addRun(text.substring(offset, match.start), latin);
            addRun(match.group(0)!, arabic);
            offset = match.end;
          }
        }
        addRun(text.substring(offset), latin);
      }

      if (money) {
        final symbol = _object(_money['symbol']);
        final direction = _money['direction'] == 'rtl' ? '\u2067' : '\u2066';
        final separator = (_money['separator'] as String).replaceAll(
          ' ',
          _money['no_wrap'] == true ? '\u00a0' : ' ',
        );
        void addSymbol() {
          if (symbol['type'] == 'image') {
            final image = _inlineImages[symbol['asset_id']]!;
            images.add(image);
            placeholders.add(
              PlaceholderDimensions(
                size: Size(_pt(symbol['width_mm']), _pt(symbol['height_mm'])),
                alignment: ui.PlaceholderAlignment.middle,
              ),
            );
            spans.add(const WidgetSpan(child: SizedBox.shrink()));
          } else {
            addText(symbol['text'] as String);
          }
        }

        addText(direction);
        if (_money['symbol_position'] == 'before') {
          addSymbol();
          addText(separator);
        }
        addText('\u2066$value\u2069', numeric: true);
        if (_money['symbol_position'] == 'after') {
          addText(separator);
          addSymbol();
        }
        addText('\u2069');
      } else {
        final rawText = value.toString();
        final numeric =
            token['role'] == 'numeric' ||
            (_thermalOfflineFinish &&
                RegExp(r'^-?[0-9][0-9,.]*$').hasMatch(rawText));
        final direction =
            token['direction'] ??
            (_thermalOfflineFinish && (numeric || rawText.startsWith('OFF-'))
                ? 'ltr'
                : null);
        final text = direction == null
            ? rawText
            : '${direction == 'rtl' ? '\u2067' : '\u2066'}$rawText\u2069';
        addText(text, numeric: numeric);
      }
    }
    if (spans.isEmpty) return pw.SizedBox();
    final painter = TextPainter(
      text: TextSpan(
        children: spans,
        style: TextStyle(
          color: Color(_thermalOfflineFinish ? 0xff000000 : 0xff000000 | color),
          fontSize: pointSize,
          height: _compact
              ? math.min(_mm(_typography['line_height']), 1.20)
              : _mm(_typography['line_height']),
        ),
      ),
      textDirection: node['direction'] == 'rtl'
          ? TextDirection.rtl
          : TextDirection.ltr,
      textAlign: centerHeading
          ? TextAlign.center
          : switch (node['align']) {
              'center' => TextAlign.center,
              'right' => TextAlign.right,
              'left' => TextAlign.left,
              _ when _thermalOfflineFinish && node['direction'] == 'rtl' =>
                TextAlign.right,
              _ => TextAlign.left,
            },
    )..setPlaceholderDimensions(placeholders);
    try {
      final direct = !kIsWeb && defaultTargetPlatform == TargetPlatform.android &&
          _spec['contract'] == 'connector-provisional-layout';
      final doubleStrike = anasThermal && !anasProductName && !anasDetail;
      // Only retain fixed labels and product names. Never cache a sale,
      // customer field, QR, inline image or PDF document across checkouts.
      final cacheable = direct && images.isEmpty &&
          tokens.every((t) => t['value'] == 'item.name' ||
              (t.length == 1 && t['literal'] is String));
      final key = cacheable
          ? (painter.text!, width, painter.textDirection!, painter.textAlign, doubleStrike)
          : null;
      if (key != null) {
        final cached = _labels.lookup(key);
        if (cached != null) {
          _labelHits++;
          return cached.widget(width);
        }
      }
      painter.layout(minWidth: width, maxWidth: width);
      if (painter.height <= 0) return pw.SizedBox();
      final recorder = ui.PictureRecorder();
      final scale = direct ? 203 / PdfPageFormat.inch : (anasThermal ? 5.0 : 3.0);
      final canvas = Canvas(recorder)..scale(scale);
      painter.paint(canvas, Offset.zero);
      if (anasProductName) {
        onProductStyle?.call('item.name ${pointSize}pt native bold single pass');
        onProductStyle = null;
      } else if (doubleStrike) {
        painter.paint(canvas, const Offset(0.18, 0));
      }
      final boxes = painter.inlinePlaceholderBoxes ?? [];
      for (var i = 0; i < boxes.length; i++) {
        final image = images[i];
        canvas.drawImageRect(
          image,
          Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
          boxes[i].toRect(),
          Paint()..filterQuality = ui.FilterQuality.medium,
        );
      }
      final picture = recorder.endRecording();
      try {
        final image = await picture.toImage(
          (width * scale).ceil(),
          (painter.height * scale).ceil(),
        );
        try {
          final data = (await image.toByteData(
            format: direct ? ui.ImageByteFormat.rawStraightRgba : ui.ImageByteFormat.png,
          ))!;
          final pixels = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
          if (key != null) {
            final label = _Label(pixels, image.width, image.height, painter.height);
            _labels.store(key, label);
            return label.widget(width);
          }
          return pw.Image(
            direct ? _ReceiptPixels(pixels, image.width, image.height) : pw.MemoryImage(pixels),
            width: width,
            height: painter.height,
            fit: pw.BoxFit.fill,
          );
        } finally {
          image.dispose();
        }
      } finally {
        picture.dispose();
      }
    } finally {
      painter.dispose();
    }
  }
}

// TextSpan equality includes the resolved text, font digests and styles.
typedef _LabelKey = (InlineSpan, double, TextDirection, TextAlign, bool);

class _Label {
  _Label(this.bytes, this.width, this.height, this.points);
  final Uint8List bytes;
  final int width;
  final int height;
  final double points;

  // Image providers hold document-specific PDF references.
  pw.Widget widget(double available) => pw.Image(
    _ReceiptPixels(bytes, width, height),
    width: available,
    height: points,
    fit: pw.BoxFit.fill,
  );
}

class _LabelCache {
  static const _limit = 2 * 1024 * 1024;
  final _entries = <_LabelKey, _Label>{};
  int _bytes = 0;

  _Label? lookup(_LabelKey key) {
    final value = _entries.remove(key);
    if (value != null) _entries[key] = value;
    return value;
  }

  void store(_LabelKey key, _Label value) {
    final size = value.bytes.lengthInBytes;
    if (size > _limit || _entries.containsKey(key)) return;
    while (_bytes + size > _limit || _entries.length >= 96) {
      _bytes -= _entries.remove(_entries.keys.first)!.bytes.lengthInBytes;
    }
    _entries[key] = value;
    _bytes += size;
  }
}

class _ReceiptPixels extends pw.ImageProvider {
  _ReceiptPixels(this.pixels, this.pixelWidth, this.pixelHeight)
    : super(pixelWidth, pixelHeight, PdfImageOrientation.topLeft, null);

  final Uint8List pixels;
  final int pixelWidth;
  final int pixelHeight;

  @override
  PdfImage buildImage(pw.Context context, {int? width, int? height}) =>
      PdfImage(
        context.document,
        image: pixels,
        width: pixelWidth,
        height: pixelHeight,
      );
}
