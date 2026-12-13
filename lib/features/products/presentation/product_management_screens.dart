import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:collection/collection.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

import '../../../apis/api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/ui.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../store/app_store.dart';

class ProductFormScreen extends ConsumerStatefulWidget {
  const ProductFormScreen({
    super.key,
    this.product,
    this.quick = false,
    this.returnRoute = '/products',
  });
  final Product? product;
  final bool quick;
  final String returnRoute;

  @override
  ConsumerState<ProductFormScreen> createState() => _ProductFormScreenState();
}

class _ProductFormScreenState extends ConsumerState<ProductFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name,
      _nameAr,
      _sku,
      _purchase,
      _purchaseInc;
  late final TextEditingController _selling, _sellingInc, _margin, _minimum;
  final _description = TextEditingController();
  final _weight = TextEditingController();
  final _preparation = TextEditingController();
  final _opening = TextEditingController(text: '0');
  final _subUnitIds = <String>{};
  String? _unitId, _categoryId, _subCategoryId, _brandId, _taxId;
  String _barcodeType = 'C128', _taxType = 'exclusive';
  final Set<String> _locationIds = {};
  bool _manageStock = true, _serialNumber = false, _notForSelling = false;
  bool _quickAdvanced = false;
  bool _saving = false, _existingImageRemoved = false;
  List<int>? _imageBytes, _brochureBytes;
  String? _imageName, _brochureName;

  @override
  void initState() {
    super.initState();
    final p = widget.product;
    _name = TextEditingController(
      text: p == null
          ? ''
          : p.nameEn.trim().isNotEmpty
          ? p.nameEn
          : p.name,
    );
    _nameAr = TextEditingController(text: p?.nameAr ?? '');
    _sku = TextEditingController(text: p?.sku ?? '');
    final details = p?.editDetails;
    // POS prices include tax; the edit form needs both independent values.
    final multiplier = p == null ? 1.0 : 1 + p.taxPercent / 100;
    final purchaseInc = details?.purchasePriceIncTax ?? p?.purchasePrice;
    final sellingInc = details?.sellingPriceIncTax ?? p?.sellingPrice;
    final purchase =
        details?.purchasePrice ??
        (purchaseInc == null ? null : (purchaseInc / multiplier).round());
    final selling =
        details?.sellingPrice ??
        (sellingInc == null || p?.sellingPriceIncludesTax == false
            ? sellingInc
            : (sellingInc / multiplier).round());
    String priceText(int? cents) =>
        cents == null ? '' : (cents / 100).toStringAsFixed(2);
    _purchase = TextEditingController(text: priceText(purchase));
    _purchaseInc = TextEditingController(text: priceText(purchaseInc));
    _selling = TextEditingController(text: priceText(selling));
    _sellingInc = TextEditingController(text: priceText(sellingInc));
    if (details != null) {
      _brandId = details.brandId.isEmpty ? null : details.brandId;
      _subCategoryId = details.subCategoryId.isEmpty
          ? null
          : details.subCategoryId;
      _barcodeType = details.barcodeType;
      _taxType = details.taxType;
      _manageStock = details.manageStock;
      _serialNumber = details.enableSerialNumber;
      _notForSelling = details.notForSelling;
      _locationIds.addAll(details.locationIds);
      _description.text = details.description;
      _weight.text = details.weight;
      _preparation.text = details.preparationMinutes?.toString() ?? '';
    }
    _margin = TextEditingController(text: _initialMargin(p));
    _minimum = TextEditingController(text: '${p?.minimumStock ?? 0}');
    _unitId = p?.unitId.isNotEmpty == true ? p!.unitId : null;
    _categoryId = p?.categoryId.isNotEmpty == true ? p!.categoryId : null;
    _taxId = p?.taxId.isNotEmpty == true ? p!.taxId : null;
    for (final controller in [
      _name,
      _nameAr,
      _sku,
      _purchase,
      _selling,
      _margin,
      _minimum,
    ]) {
      controller.addListener(_refreshPreview);
    }
  }

  void _refreshPreview() {
    if (mounted) setState(() {});
  }

  String _initialMargin(Product? product) {
    if (product == null || product.purchasePrice <= 0) return '';
    if (product.editDetails?.profitPercent != null) {
      return product.editDetails!.profitPercent!.toStringAsFixed(2);
    }
    final margin =
        (product.sellingPrice - product.purchasePrice) /
        product.purchasePrice *
        100;
    return margin.toStringAsFixed(2);
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _nameAr,
      _sku,
      _purchase,
      _purchaseInc,
      _selling,
      _sellingInc,
      _margin,
      _minimum,
      _opening,
      _description,
      _weight,
      _preparation,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStoreProvider);
    if (widget.product == null) {
      _unitId ??= state.units.isNotEmpty ? state.units.first.id : null;
    }
    if (widget.product == null &&
        _locationIds.isEmpty &&
        state.locations.length == 1) {
      _locationIds.add(state.locations.first.id);
    }
    final editing = widget.product != null;
    return _buildProductWorkspace(state, editing);
  }

  Widget _buildProductWorkspace(AppState state, bool editing) => Form(
    key: _formKey,
    child: Scaffold(
      backgroundColor: const Color(0xFFF7F9F8),
      body: Column(
        children: [
          _productHeader(editing),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final desktop = constraints.maxWidth >= 1080;
                final content = widget.quick
                    ? _quickProductFormContent(state)
                    : _productFormContent(state);
                final sidebar = _productPreview(state);
                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    desktop ? 22 : 14,
                    widget.quick ? 12 : 18,
                    desktop ? 22 : 14,
                    widget.quick ? 16 : 100,
                  ),
                  child: widget.quick
                      ? Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1200),
                            child: content,
                          ),
                        )
                      : desktop
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: content),
                            const SizedBox(width: 16),
                            SizedBox(width: 300, child: sidebar),
                          ],
                        )
                      : Column(
                          children: [
                            content,
                            const SizedBox(height: 16),
                            sidebar,
                          ],
                        ),
                );
              },
            ),
          ),
          _productActions(editing),
        ],
      ),
    ),
  );

  Widget _productHeader(bool editing) => LayoutBuilder(
    builder: (context, constraints) {
      // Keep header actions out of the title row until there is genuinely
      // enough room for both. Browser/Windows display scaling can expose a
      // wider logical viewport than the visible mobile surface.
      final compact = constraints.maxWidth < 900;
      return Container(
        color: Colors.white,
        padding: EdgeInsets.fromLTRB(
          compact ? 8 : 22,
          compact ? 12 : 14,
          compact ? 14 : 22,
          compact ? 12 : 14,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconButton(
              tooltip: context.tr('Back to products'),
              onPressed: () => context.go(widget.returnRoute),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
            SizedBox(width: compact ? 2 : 6),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!compact)
                    Text(
                      widget.quick
                          ? 'Products  /  Quick add'
                          : 'Products  /  Create product',
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  Text(
                    widget.quick
                        ? 'Quick add product'
                        : editing
                        ? 'Edit product'
                        : 'Create product',
                    style: TextStyle(
                      fontSize: compact ? 22 : 25,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.quick
                        ? 'Enter the essential details needed to start selling.'
                        : 'Add product details, pricing, inventory and availability.',
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: compact ? 12 : 13,
                    ),
                  ),
                ],
              ),
            ),
            if (widget.quick) ...[
              Text(
                context.tr('Advanced'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Switch.adaptive(
                value: _quickAdvanced,
                onChanged: (value) => setState(() => _quickAdvanced = value),
              ),
            ] else if (!compact) ...[
              if (!widget.quick) ...[
                OutlinedButton(
                  onPressed: _saving ? null : () => _save(_SaveMode.save),
                  child: const Text('Save draft'),
                ),
                const SizedBox(width: 10),
              ],
              FilledButton.icon(
                onPressed: _saving ? null : () => _save(_SaveMode.save),
                icon: const Icon(Icons.save_outlined),
                label: Text(editing ? 'Save changes' : 'Save product'),
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _quickProductFormContent(AppState state) => Surface(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 840
            ? 3
            : constraints.maxWidth >= 560
            ? 2
            : 1;
        final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
        final sellingIncludesTax = _taxType == 'inclusive';
        Widget cell(Widget child, {int span = 1}) =>
            SizedBox(width: width * span + 12 * (span - 1), child: child);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr('Create new product'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 3),
            Text(
              context.tr('Fill in the essentials, then save or add another.'),
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                cell(_field(_name, 'Product name', required: true)),
                cell(
                  TextFormField(
                    controller: _sku,
                    decoration: InputDecoration(
                      labelText: context.tr('Barcode / SKU'),
                      hintText: context.tr('Leave blank to auto-generate'),
                      suffixIcon: _sku.text.trim().isEmpty
                          ? null
                          : IconButton(
                              tooltip: context.tr('Check availability'),
                              onPressed: _checkSkuAvailability,
                              icon: const Icon(Icons.fact_check_outlined),
                            ),
                    ),
                  ),
                ),
                cell(
                  _dropdown(
                    'Category',
                    _categoryId,
                    state.categories
                        .map((e) => LookupOption(id: e.id, name: e.name))
                        .toList(),
                    (value) => setState(() => _categoryId = value),
                  ),
                ),
                cell(
                  _field(
                    _nameAr,
                    'Product name (Arabic)',
                    textDirection: TextDirection.rtl,
                  ),
                  span: columns,
                ),
                cell(
                  _dropdown(
                    'Unit',
                    _unitId,
                    state.units,
                    _selectBaseUnit,
                    required: true,
                  ),
                ),
                cell(_alternateUnits(state.units), span: columns),
                cell(
                  _priceField(
                    _purchase,
                    'Purchase price',
                    () => _recalculatePrices(state),
                    required: false,
                  ),
                ),
                cell(
                  _dropdown('Applicable tax', _taxId, state.taxes, (value) {
                    setState(() => _taxId = value);
                    final purchase = double.tryParse(_purchase.text);
                    final multiplier = 1 + _taxPercent(state) / 100;
                    if (purchase != null) {
                      _purchaseInc.text = (purchase * multiplier)
                          .toStringAsFixed(2);
                    }
                    if (sellingIncludesTax) {
                      _recalculateSellingExcludingTax(state);
                    } else {
                      _recalculateSellingInc(state);
                    }
                  }),
                ),
                cell(
                  _priceField(
                    sellingIncludesTax ? _sellingInc : _selling,
                    sellingIncludesTax
                        ? 'Selling price (incl. tax)'
                        : 'Selling price',
                    sellingIncludesTax
                        ? () => _recalculateSellingExcludingTax(state)
                        : () => _recalculateSellingInc(state),
                  ),
                ),
                cell(_field(_opening, 'Opening quantity', number: true)),
              ],
            ),
            if (_quickAdvanced) ...[
              const SizedBox(height: 18),
              const Divider(),
              const SizedBox(height: 10),
              Text(
                context.tr('Advanced options'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  cell(
                    _choice(
                      'Selling price tax type',
                      _taxType,
                      const [
                        LookupOption(id: 'exclusive', name: 'Exclusive'),
                        LookupOption(id: 'inclusive', name: 'Inclusive'),
                      ],
                      (value) => setState(() => _taxType = value!),
                    ),
                  ),
                  cell(_field(_margin, 'Margin (%)', number: true)),
                  cell(
                    _field(_minimum, 'Low-stock alert quantity', number: true),
                  ),
                ],
              ),
              _settingRow(
                Icons.inventory_2_outlined,
                'Track inventory',
                'Track quantities and receive low-stock alerts.',
                _manageStock,
                (value) => setState(() => _manageStock = value),
              ),
              if (state.locations.length > 1) ...[
                const SizedBox(height: 10),
                Text(context.tr('Available locations')),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: state.locations
                      .map(
                        (location) => _locationCard(
                          LookupOption(id: location.id, name: location.name),
                        ),
                      )
                      .toList(),
                ),
              ],
            ],
          ],
        );
      },
    ),
  );

  Widget _productFormContent(AppState state) => Column(
    children: [
      _productSection(
        1,
        'Product information',
        'Basic information used to identify this product.',
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 760
                ? 3
                : constraints.maxWidth >= 500
                ? 2
                : 1;
            final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: width,
                  child: _field(
                    _name,
                    'Product name (English)',
                    required: true,
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _field(
                    _nameAr,
                    'Product name (Arabic)',
                    textDirection: TextDirection.rtl,
                  ),
                ),
                SizedBox(
                  width: width,
                  child: TextFormField(
                    controller: _sku,
                    decoration: InputDecoration(
                      labelText: context.tr('SKU'),
                      hintText: context.tr('Leave blank to auto-generate'),
                      suffixIcon: _sku.text.trim().isEmpty
                          ? null
                          : IconButton(
                              tooltip: context.tr('Check SKU availability'),
                              onPressed: _checkSkuAvailability,
                              icon: const Icon(Icons.fact_check_outlined),
                            ),
                    ),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _choice(
                    'Barcode type',
                    _barcodeType,
                    const [
                      LookupOption(id: 'C128', name: 'Code 128 (C128)'),
                      LookupOption(id: 'C39', name: 'Code 39 (C39)'),
                      LookupOption(id: 'EAN13', name: 'EAN-13'),
                    ],
                    (v) => setState(() => _barcodeType = v!),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _dropdown(
                    'Category',
                    _categoryId,
                    state.categories
                        .map((e) => LookupOption(id: e.id, name: e.name))
                        .toList(),
                    (v) => setState(() {
                      _categoryId = v;
                      _subCategoryId = null;
                    }),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _dropdown(
                    'Subcategory',
                    _subCategoryId,
                    _subCategories(state),
                    (v) => setState(() => _subCategoryId = v),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _dropdown(
                    'Brand',
                    _brandId,
                    state.brands,
                    (v) => setState(() => _brandId = v),
                  ),
                ),
                SizedBox(
                  width: width,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: _dropdown(
                          'Unit',
                          _unitId,
                          state.units,
                          _selectBaseUnit,
                          required: true,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Padding(
                        padding: const EdgeInsets.only(top: 9),
                        child: SizedBox.square(
                          dimension: 38,
                          child: IconButton.outlined(
                            tooltip: context.tr('Create unit of measure'),
                            padding: EdgeInsets.zero,
                            style: IconButton.styleFrom(
                              foregroundColor: AppColors.primary,
                              side: const BorderSide(color: Color(0xFFD5DEDB)),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: _showCreateUnitDialog,
                            icon: const Icon(Icons.add_rounded, size: 20),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(width: width, child: _alternateUnits(state.units)),
                SizedBox(width: width, child: _field(_weight, 'Weight')),
                SizedBox(
                  width: width,
                  child: _field(
                    _preparation,
                    'Preparation time (minutes)',
                    number: true,
                  ),
                ),
              ],
            );
          },
        ),
      ),
      const SizedBox(height: 14),
      _productSection(
        2,
        'Product media',
        'Add an image and supporting product documents.',
        Row(
          children: [
            Expanded(
              child: Column(
                children: [
                  _uploadPanel(
                    Icons.image_outlined,
                    'Product image',
                    _imageName ?? 'Upload product image',
                    'PNG, JPG or WEBP • Max 5 MB • 1:1 recommended',
                    _pickImage,
                    image: true,
                  ),
                  if (widget.product?.imageUrl.isNotEmpty == true &&
                      !_existingImageRemoved) ...[
                    const SizedBox(height: 6),
                    TextButton.icon(
                      onPressed: _saving ? null : _removeExistingImage,
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text('Remove existing image'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: _uploadPanel(
                Icons.description_outlined,
                'Product brochure (optional)',
                _brochureName ?? 'Upload brochure',
                'PDF, document, spreadsheet, ZIP or image',
                _pickBrochure,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      _productSection(
        3,
        'Inventory',
        'Configure stock tracking and inventory behaviour.',
        Column(
          children: [
            _settingRow(
              Icons.inventory_2_outlined,
              'Track inventory',
              'Track stock quantities and receive low-stock alerts.',
              _manageStock,
              (v) => setState(() => _manageStock = v),
              trailing: SizedBox(
                width: 210,
                child: _field(
                  _minimum,
                  'Low-stock alert quantity',
                  number: true,
                ),
              ),
            ),
            _settingRow(
              Icons.sell_outlined,
              'Not for selling',
              'Keep this item in inventory but prevent it from being sold through POS.',
              _notForSelling,
              (v) => setState(() => _notForSelling = v),
            ),
            _settingRow(
              Icons.qr_code_2_rounded,
              'Track serial / IMEI numbers',
              'Record a unique serial or IMEI number for each item.',
              _serialNumber,
              (v) => setState(() => _serialNumber = v),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      _productSection(
        4,
        'Product description',
        'Add product details, specifications or internal notes.',
        TextFormField(
          controller: _description,
          minLines: 4,
          maxLines: 7,
          maxLength: 1000,
          decoration: InputDecoration(
            hintText: context.tr(
              'Add product details, specifications or internal notes...',
            ),
          ),
        ),
      ),
      const SizedBox(height: 14),
      _productSection(
        5,
        'Business locations',
        'Choose where this product will be available for sale.',
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: state.locations
              .map(
                (location) => _locationCard(
                  LookupOption(id: location.id, name: location.name),
                ),
              )
              .toList(),
        ),
      ),
      const SizedBox(height: 14),
      _productSection(
        6,
        'Tax & product type',
        'Configure how this product will be taxed and sold.',
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: 260,
              child: _dropdown('Applicable tax', _taxId, state.taxes, (v) {
                setState(() => _taxId = v);
                _recalculatePrices(state);
              }),
            ),
            SizedBox(
              width: 260,
              child: _choice(
                'Selling price tax type',
                _taxType,
                const [
                  LookupOption(id: 'exclusive', name: 'Exclusive'),
                  LookupOption(id: 'inclusive', name: 'Inclusive'),
                ],
                (v) {
                  setState(() => _taxType = v!);
                  _recalculateSellingInc(state);
                },
              ),
            ),
            SizedBox(
              width: 260,
              child: _choice('Product type', 'single', const [
                LookupOption(id: 'single', name: 'Single product'),
              ], (_) {}),
            ),
          ],
        ),
      ),
      const SizedBox(height: 14),
      _productSection(
        7,
        'Pricing',
        'Enter the three values you work with. Tax counterparts are calculated automatically.',
        Column(
          children: [
            const Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 6,
              children: [
                Text('Purchase cost'),
                Icon(Icons.arrow_forward, color: AppColors.primary, size: 19),
                Text('Margin'),
                Icon(Icons.arrow_forward, color: AppColors.primary, size: 19),
                Text('Selling price'),
              ],
            ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) =>
                  _pricingInputs(state, constraints.maxWidth),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Flexible(
                  child: Text(
                    'ⓘ  Estimated profit per unit:',
                    style: TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                RiyalAmount(
                  toPaise(
                    (double.tryParse(_selling.text) ?? 0) -
                        (double.tryParse(_purchase.text) ?? 0),
                  ),
                  style: const TextStyle(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ],
  );

  Widget _productSection(
    int number,
    String title,
    String subtitle,
    Widget child,
  ) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 13,
              backgroundColor: AppColors.primary,
              child: Text(
                '$number',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        child,
      ],
    ),
  );

  Widget _uploadPanel(
    IconData icon,
    String title,
    String label,
    String help,
    VoidCallback action, {
    bool image = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      InkWell(
        onTap: action,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 190,
          width: double.infinity,
          decoration: BoxDecoration(
            border: Border.all(
              color: const Color(0xFFBFD7CF),
              style: BorderStyle.solid,
            ),
            borderRadius: BorderRadius.circular(14),
            color: const Color(0xFFFBFDFC),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (image && _imageBytes != null)
                Image.memory(
                  Uint8List.fromList(_imageBytes!),
                  width: 72,
                  height: 72,
                  fit: BoxFit.cover,
                )
              else
                Icon(icon, size: 34, color: AppColors.primary),
              const SizedBox(height: 12),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 5),
              Text(
                help,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _settingRow(
    IconData icon,
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool> changed, {
    Widget? trailing,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 560 && trailing != null;
      final heading = Row(
        children: [
          CircleAvatar(
            backgroundColor: const Color(0xFFEAF4F1),
            child: Icon(icon, color: AppColors.primary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (!compact && trailing != null) ...[
            trailing,
            const SizedBox(width: 12),
          ],
          Switch.adaptive(value: value, onChanged: changed),
        ],
      );
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Color(0xFFE5EAE8))),
        ),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [heading, const SizedBox(height: 10), trailing],
              )
            : heading,
      );
    },
  );

  Widget _locationCard(LookupOption location) {
    final selected = _locationIds.contains(location.id);
    return InkWell(
      onTap: () => setState(
        () => selected
            ? _locationIds.remove(location.id)
            : _locationIds.add(location.id),
      ),
      child: Container(
        width: 260,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFF2FAF7) : Colors.white,
          border: Border.all(
            color: selected ? AppColors.primary : const Color(0xFFDDE5E2),
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              selected ? Icons.check_box : Icons.check_box_outline_blank,
              color: AppColors.primary,
            ),
            const SizedBox(width: 12),
            const CircleAvatar(child: Icon(Icons.storefront_outlined)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                location.name,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _productPreview(AppState state) => Column(
    children: [
      Surface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Product preview',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 14),
            Container(
              height: 150,
              width: double.infinity,
              decoration: BoxDecoration(
                color: const Color(0xFFF5F6F5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: _imageBytes == null
                  ? const Icon(
                      Icons.storefront_outlined,
                      size: 46,
                      color: Color(0xFFB8BFBC),
                    )
                  : Image.memory(
                      Uint8List.fromList(_imageBytes!),
                      fit: BoxFit.contain,
                    ),
            ),
            const SizedBox(height: 12),
            Text(
              context.isArabic && _nameAr.text.trim().isNotEmpty
                  ? _nameAr.text.trim()
                  : _name.text.trim().isEmpty
                  ? 'Untitled product'
                  : _name.text.trim(),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
            if (_nameAr.text.trim().isNotEmpty && !context.isArabic)
              Text(
                _nameAr.text.trim(),
                textDirection: TextDirection.rtl,
                style: const TextStyle(color: AppColors.muted, fontSize: 13),
              ),
            Text(
              _sku.text.trim().isEmpty ? 'SKU will be generated' : _sku.text,
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
            const SizedBox(height: 14),
            const Divider(),
            const Text(
              'Pricing',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            _previewAmountLine('Purchase cost', _purchase.text),
            _previewAmountLine('Selling price', _selling.text),
            _previewLine('Margin', '${_margin.text}%'),
            const SizedBox(height: 14),
            const Divider(),
            const Text(
              'Inventory',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            _previewLine('Tracking', _manageStock ? 'Enabled' : 'Disabled'),
            _previewLine('Low-stock alert', _minimum.text),
            _previewLine('Locations', '${_locationIds.length}'),
          ],
        ),
      ),
      const SizedBox(height: 14),
      Surface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Product setup',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 12),
            _progressItem(
              'Basic information',
              _name.text.trim().isNotEmpty && _unitId != null,
            ),
            _progressItem(
              'Media',
              _imageBytes != null ||
                  (widget.product?.imageUrl.isNotEmpty ?? false),
            ),
            _progressItem('Inventory', true),
            _progressItem('Location', _locationIds.isNotEmpty),
            _progressItem('Pricing', double.tryParse(_selling.text) != null),
            const SizedBox(height: 10),
            LinearProgressIndicator(value: _completion / 5),
          ],
        ),
      ),
    ],
  );

  int get _completion => [
    _name.text.trim().isNotEmpty && _unitId != null,
    _imageBytes != null || (widget.product?.imageUrl.isNotEmpty ?? false),
    true,
    _locationIds.isNotEmpty,
    double.tryParse(_selling.text) != null,
  ].where((e) => e).length;
  Widget _progressItem(String label, bool done) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Icon(
          done ? Icons.check_circle : Icons.circle_outlined,
          size: 18,
          color: done ? AppColors.primary : AppColors.muted,
        ),
        const SizedBox(width: 9),
        Expanded(child: Text(label)),
      ],
    ),
  );
  Widget _previewLine(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
        ),
        Text(
          value,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
        ),
      ],
    ),
  );
  Widget _previewAmountLine(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
        ),
        RiyalAmount(
          toPaise(double.tryParse(value) ?? 0),
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
        ),
      ],
    ),
  );

  Widget _productActions(bool editing) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 900;
      if (compact) {
        if (widget.quick) {
          return SafeArea(
            top: false,
            child: Container(
              color: Colors.white,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  OutlinedButton(
                    onPressed: _saving
                        ? null
                        : () => context.go(widget.returnRoute),
                    child: Text(context.tr('Cancel')),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.tonal(
                      onPressed: _saving
                          ? null
                          : () => _save(_SaveMode.addAnother),
                      child: Text(
                        context.tr('Save + new'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton(
                      onPressed: _saving ? null : () => _save(_SaveMode.save),
                      child: Text(context.tr('Save')),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        return SafeArea(
          top: false,
          child: Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Row(
              children: [
                OutlinedButton(
                  onPressed: _saving
                      ? null
                      : () => context.go(widget.returnRoute),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48),
                  ),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                if (!editing) ...[
                  PopupMenuButton<_SaveMode>(
                    enabled: !_saving,
                    tooltip: context.tr('More save options'),
                    onSelected: _save,
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: _SaveMode.addAnother,
                        child: ListTile(
                          leading: Icon(Icons.add_circle_outline),
                          title: Text('Save & add another'),
                        ),
                      ),
                      if (!widget.quick)
                        const PopupMenuItem(
                          value: _SaveMode.openingStock,
                          child: ListTile(
                            leading: Icon(Icons.inventory_2_outlined),
                            title: Text('Save & add opening stock'),
                          ),
                        ),
                    ],
                    child: const SizedBox(
                      width: 48,
                      height: 48,
                      child: Icon(Icons.more_horiz_rounded),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _saving ? null : () => _save(_SaveMode.save),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    icon: const Icon(Icons.save_outlined),
                    label: Text(editing ? 'Save changes' : 'Save product'),
                  ),
                ),
              ],
            ),
          ),
        );
      }
      return Container(
        color: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 10,
          runSpacing: 8,
          children: [
            OutlinedButton(
              onPressed: _saving ? null : () => context.go(widget.returnRoute),
              child: const Text('Cancel'),
            ),
            if (!editing)
              FilledButton.tonalIcon(
                onPressed: _saving ? null : () => _save(_SaveMode.addAnother),
                icon: const Icon(Icons.add_circle_outline),
                label: const Text('Save & add another'),
              ),
            if (!editing && !widget.quick)
              FilledButton.tonalIcon(
                onPressed: _saving ? null : () => _save(_SaveMode.openingStock),
                icon: const Icon(Icons.inventory_2_outlined),
                label: const Text('Save & add opening stock'),
              ),
            FilledButton.icon(
              onPressed: _saving ? null : () => _save(_SaveMode.save),
              icon: const Icon(Icons.save_outlined),
              label: Text(editing ? 'Save changes' : 'Save product'),
            ),
          ],
        ),
      );
    },
  );

  // ignore: unused_element
  Widget _legacyBuild(BuildContext context) {
    final state = ref.watch(appStoreProvider);
    _unitId ??= state.units.isNotEmpty ? state.units.first.id : null;
    if (_locationIds.isEmpty && state.locations.length == 1) {
      _locationIds.add(state.locations.first.id);
    }
    final editing = widget.product != null;
    return _Page(
      title: widget.quick
          ? 'Quick add product'
          : editing
          ? 'Edit product'
          : 'Create product',
      subtitle: widget.quick
          ? 'Create a sellable product with optional opening stock.'
          : 'Product details are saved directly to EazyERP.',
      child: Form(
        key: _formKey,
        child: ListView(
          children: [
            _section('Product identity', [
              _field(_name, 'Product name (English)', required: true),
              _field(
                _nameAr,
                'Product name (Arabic)',
                textDirection: TextDirection.rtl,
              ),
              _field(_sku, 'SKU (leave blank to auto-generate)'),
              _choice('Barcode type', _barcodeType, const [
                LookupOption(id: 'C128', name: 'Code 128 (C128)'),
                LookupOption(id: 'C39', name: 'Code 39 (C39)'),
                LookupOption(id: 'EAN13', name: 'EAN-13'),
                LookupOption(id: 'EAN8', name: 'EAN-8'),
                LookupOption(id: 'UPCA', name: 'UPC-A'),
                LookupOption(id: 'UPCE', name: 'UPC-E'),
              ], (v) => setState(() => _barcodeType = v!)),
              _dropdown(
                'Unit',
                _unitId,
                state.units,
                _selectBaseUnit,
                required: true,
              ),
              _alternateUnits(state.units),
              _dropdown(
                'Brand',
                _brandId,
                state.brands,
                (v) => setState(() => _brandId = v),
              ),
              _dropdown(
                'Category',
                _categoryId,
                state.categories
                    .map((e) => LookupOption(id: e.id, name: e.name))
                    .toList(),
                (v) => setState(() {
                  _categoryId = v;
                  _subCategoryId = null;
                }),
              ),
              _dropdown(
                'Sub category',
                _subCategoryId,
                _subCategories(state),
                (v) => setState(() => _subCategoryId = v),
              ),
            ]),
            const SizedBox(height: 16),
            _section('Inventory and description', [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('Manage inventory')),
                value: _manageStock,
                onChanged: (v) => setState(() => _manageStock = v),
              ),
              if (_manageStock)
                _field(_minimum, 'Alert quantity', number: true),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('Enable IMEI or serial number')),
                value: _serialNumber,
                onChanged: (v) => setState(() => _serialNumber = v),
              ),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('Not for selling')),
                value: _notForSelling,
                onChanged: (v) => setState(() => _notForSelling = v),
              ),
              _field(_weight, 'Weight'),
              _field(_preparation, 'Preparation time (minutes)', number: true),
              SizedBox(
                width: 674,
                child: TextFormField(
                  controller: _description,
                  minLines: 4,
                  maxLines: 7,
                  decoration: InputDecoration(
                    labelText: context.tr('Product description'),
                    alignLabelWithHint: true,
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 16),
            Surface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('Business locations'),
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    context.tr(
                      'Select every location where this product can be sold.',
                    ),
                    style: TextStyle(color: AppColors.muted),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 9,
                    runSpacing: 9,
                    children: [
                      for (final location in state.locations)
                        FilterChip(
                          selected: _locationIds.contains(location.id),
                          label: Text(location.name),
                          avatar: const Icon(Icons.store_outlined, size: 18),
                          onSelected: (selected) => setState(
                            () => selected
                                ? _locationIds.add(location.id)
                                : _locationIds.remove(location.id),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _section('Media', [
              _fileButton(
                icon: Icons.add_photo_alternate_outlined,
                label:
                    _imageName ??
                    (editing && widget.product!.imageUrl.isNotEmpty
                        ? 'Replace product image'
                        : 'Choose product image'),
                help: 'Maximum 5 MB • square 1:1 image recommended',
                onPressed: _pickImage,
              ),
              _fileButton(
                icon: Icons.description_outlined,
                label: _brochureName ?? 'Choose product brochure',
                help: 'PDF, document, spreadsheet, ZIP or image',
                onPressed: _pickBrochure,
              ),
            ]),
            const SizedBox(height: 16),
            Surface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('Tax and product type'),
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      SizedBox(
                        width: 330,
                        child: _dropdown(
                          'Applicable tax',
                          _taxId,
                          state.taxes,
                          (v) {
                            setState(() => _taxId = v);
                            _recalculatePrices(state);
                          },
                        ),
                      ),
                      SizedBox(
                        width: 330,
                        child: _choice(
                          'Selling price tax type',
                          _taxType,
                          const [
                            LookupOption(id: 'exclusive', name: 'Exclusive'),
                            LookupOption(id: 'inclusive', name: 'Inclusive'),
                          ],
                          (v) {
                            setState(() => _taxType = v!);
                            _recalculateSellingInc(state);
                          },
                        ),
                      ),
                      SizedBox(
                        width: 330,
                        child: _choice('Product type', 'single', const [
                          LookupOption(id: 'single', name: 'Single product'),
                        ], (_) {}),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF4FAF7),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFD8EAE2)),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                context.tr('Default purchase price'),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                context.tr('Margin (%)'),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                context.tr('Default selling price'),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 2,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: _priceField(
                                      _purchase,
                                      'Excluding tax',
                                      () => _recalculatePrices(state),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _priceField(
                                      _purchaseInc,
                                      'Including tax',
                                      () => _recalculatePurchaseExcludingTax(
                                        state,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _priceField(
                                _margin,
                                'Margin',
                                () => _recalculatePrices(state),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 2,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: _priceField(
                                      _selling,
                                      'Excluding tax',
                                      () => _recalculateSellingInc(state),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _priceField(
                                      _sellingInc,
                                      'Including tax',
                                      () => _recalculateSellingExcludingTax(
                                        state,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (widget.quick) ...[
              const SizedBox(height: 16),
              _section('Opening stock', [
                _field(_opening, 'Opening quantity', number: true),
              ]),
            ],
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 10,
              runSpacing: 10,
              children: [
                OutlinedButton(
                  onPressed: _saving ? null : () => context.go('/products'),
                  child: const Text('Cancel'),
                ),
                if (!editing && !widget.quick)
                  FilledButton.tonalIcon(
                    onPressed: _saving
                        ? null
                        : () => _save(_SaveMode.openingStock),
                    icon: const Icon(Icons.inventory_2_outlined),
                    label: Text(context.tr('Save & add opening stock')),
                  ),
                if (!editing && !widget.quick)
                  FilledButton.tonalIcon(
                    onPressed: _saving
                        ? null
                        : () => _save(_SaveMode.addAnother),
                    icon: const Icon(Icons.add_circle_outline),
                    label: Text(context.tr('Save and add another')),
                  ),
                FilledButton.icon(
                  onPressed: _saving ? null : () => _save(_SaveMode.save),
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined),
                  label: Text(context.tr(editing ? 'Save changes' : 'Save')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(title),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: children
              .map((e) => SizedBox(width: 330, child: e))
              .toList(),
        ),
      ],
    ),
  );

  Widget _field(
    TextEditingController controller,
    String label, {
    bool number = false,
    bool required = false,
    TextDirection? textDirection,
  }) => TextFormField(
    controller: controller,
    textDirection: textDirection,
    keyboardType: number
        ? const TextInputType.numberWithOptions(decimal: true)
        : null,
    decoration: InputDecoration(labelText: context.tr(label)),
    validator: (v) {
      if (required && (v == null || v.trim().isEmpty))
        return '$label is required';
      if (number && v?.isNotEmpty == true && double.tryParse(v!) == null)
        return '${context.tr(label)}: ${context.tr('Enter a valid number')}';
      return null;
    },
  );

  Widget _priceField(
    TextEditingController controller,
    String label,
    VoidCallback? changed, {
    bool required = true,
  }) => TextFormField(
    controller: controller,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    decoration: InputDecoration(
      labelText: context.tr(label),
      prefixIcon: const Padding(
        padding: EdgeInsets.all(14),
        child: RiyalSymbol(size: 16),
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 44, minHeight: 44),
    ),
    onChanged: changed == null ? null : (_) => changed(),
    validator: (value) {
      final text = value?.trim() ?? '';
      if (text.isEmpty) {
        return required
            ? '${context.tr(label)}: ${context.tr('Required')}'
            : null;
      }
      return double.tryParse(text) == null
          ? '${context.tr(label)}: ${context.tr('Enter a valid number')}'
          : null;
    },
  );

  Widget _pricingInputs(AppState state, double availableWidth) {
    final columns = availableWidth >= 760
        ? 3
        : availableWidth >= 500
        ? 2
        : 1;
    final width = (availableWidth - (columns - 1) * 12) / columns;
    final sellingIncludesTax = _taxType == 'inclusive';
    final taxPercent = _taxPercent(state);
    final taxDescription = _taxId == null
        ? 'No tax selected'
        : '${taxPercent.toStringAsFixed(taxPercent % 1 == 0 ? 0 : 2)}% tax';

    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _priceField(
                _purchase,
                'Purchase cost excluding tax',
                () => _recalculatePrices(state),
                required: false,
              ),
              const SizedBox(height: 7),
              _calculatedPrice(
                'Including tax',
                _purchaseInc.text,
                taxDescription,
              ),
            ],
          ),
        ),
        SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _margin,
                keyboardType: const TextInputType.numberWithOptions(
                  signed: true,
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: context.tr('Margin (%) — optional'),
                  suffixText: '%',
                  helperText: context.tr(
                    'Leave empty to enter the selling price directly',
                  ),
                ),
                onChanged: (_) => _recalculatePrices(state),
                validator: (value) {
                  final text = value?.trim() ?? '';
                  if (text.isEmpty) return null;
                  return double.tryParse(text) == null
                      ? context.tr('Enter a valid number')
                      : null;
                },
              ),
            ],
          ),
        ),
        SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _priceField(
                sellingIncludesTax ? _sellingInc : _selling,
                sellingIncludesTax
                    ? 'Selling price including tax'
                    : 'Selling price excluding tax',
                sellingIncludesTax
                    ? () => _recalculateSellingExcludingTax(state)
                    : () => _recalculateSellingInc(state),
              ),
              const SizedBox(height: 7),
              _calculatedPrice(
                sellingIncludesTax ? 'Excluding tax' : 'Including tax',
                sellingIncludesTax ? _selling.text : _sellingInc.text,
                taxDescription,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _calculatedPrice(String label, String value, String taxDescription) {
    final amount = double.tryParse(value);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xFFF4F7F5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFDCE5E0)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.calculate_outlined,
            size: 16,
            color: AppColors.muted,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              '$label · $taxDescription',
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
          ),
          RiyalAmount(
            toPaise(amount ?? 0),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
          ),
        ],
      ),
    );
  }

  void _selectBaseUnit(String? id) {
    if (_unitId == id) return;
    setState(() {
      _unitId = id;
      _subUnitIds.clear();
    });
  }

  Iterable<LookupOption> _eligibleSubUnits(List<LookupOption> units) =>
      units.where((unit) {
        final multiplier = unit.baseUnitMultiplier;
        return _unitId != null &&
            unit.id != _unitId &&
            unit.baseUnitId == _unitId &&
            multiplier != null &&
            multiplier.isFinite &&
            multiplier > 0;
      });

  Widget _alternateUnits(List<LookupOption> units) {
    if (widget.product case final product?) {
      final byId = {for (final unit in units) unit.id: unit};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Alternate selling units'),
          const SizedBox(height: 6),
          if (product.subUnitIds.isEmpty)
            const Text('No alternate selling units assigned.'),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final id in product.subUnitIds)
                Chip(label: Text(_savedUnitLabel(id, byId[id]))),
            ],
          ),
        ],
      );
    }
    final eligible = _eligibleSubUnits(units).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Alternate selling units'),
        const SizedBox(height: 6),
        if (eligible.isEmpty)
          const Text('No alternate units are configured for this base unit.'),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final unit in eligible)
              FilterChip(
                label: Text(
                  '${unit.name} (×${formatQuantity(unit.baseUnitMultiplier!)})',
                ),
                selected: _subUnitIds.contains(unit.id),
                onSelected: (selected) => setState(() {
                  if (selected) {
                    _subUnitIds.add(unit.id);
                  } else {
                    _subUnitIds.remove(unit.id);
                  }
                }),
              ),
          ],
        ),
      ],
    );
  }

  String _savedUnitLabel(String id, LookupOption? unit) {
    final multiplier = unit?.baseUnitMultiplier;
    return multiplier != null && multiplier.isFinite && multiplier > 0
        ? '${unit!.name} (×${formatQuantity(multiplier)})'
        : unit?.name ?? 'Unit #$id';
  }

  Widget _dropdown(
    String label,
    String? value,
    List<LookupOption> options,
    ValueChanged<String?> changed, {
    bool required = false,
  }) => DropdownButtonFormField<String>(
    initialValue: options.any((e) => e.id == value) ? value : null,
    decoration: InputDecoration(labelText: context.tr(label)),
    items: options
        .map((e) => DropdownMenuItem(value: e.id, child: Text(e.name)))
        .toList(),
    onChanged: changed,
    validator: required
        ? (v) => v == null ? context.tr('$label is required') : null
        : null,
  );

  Future<void> _showCreateUnitDialog() async {
    final created = await showDialog<LookupOption>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _CreateUnitDialog(),
    );
    if (created != null && mounted) {
      _selectBaseUnit(created.id);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${created.name} was added and selected.')),
      );
    }
  }

  Widget _choice(
    String label,
    String value,
    List<LookupOption> options,
    ValueChanged<String?> changed,
  ) => DropdownButtonFormField<String>(
    initialValue: value,
    decoration: InputDecoration(labelText: context.tr(label)),
    items: [
      if (!options.any((option) => option.id == value))
        DropdownMenuItem(value: value, child: Text(value)),
      ...options.map((e) => DropdownMenuItem(value: e.id, child: Text(e.name))),
    ],
    onChanged: changed,
  );

  List<LookupOption> _subCategories(AppState state) {
    final category = state.categories
        .where((e) => e.id == _categoryId)
        .firstOrNull;
    return category?.subCategories
            .map((e) => LookupOption(id: e.id, name: e.name))
            .toList() ??
        const [];
  }

  Widget _fileButton({
    required IconData icon,
    required String label,
    required String help,
    required VoidCallback onPressed,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
      ),
      const SizedBox(height: 5),
      Text(help, style: const TextStyle(color: AppColors.muted, fontSize: 12)),
    ],
  );

  Future<void> _pickImage() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
    );
    final file = result?.files.single;
    if (file?.bytes != null)
      setState(() {
        _imageBytes = file!.bytes;
        _imageName = file.name;
      });
  }

  Future<void> _pickBrochure() async {
    final result = await FilePicker.platform.pickFiles(withData: true);
    final file = result?.files.single;
    if (file?.bytes != null)
      setState(() {
        _brochureBytes = file!.bytes;
        _brochureName = file.name;
      });
  }

  Future<void> _checkSkuAvailability() async {
    final sku = _sku.text.trim();
    if (sku.isEmpty) return;
    try {
      final available = await ref
          .read(backendControllerProvider.notifier)
          .checkSku(sku, excludeProductId: widget.product?.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            available ? 'SKU is available.' : 'SKU is already in use.',
          ),
          backgroundColor: available ? AppColors.primary : AppColors.danger,
        ),
      );
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  Future<void> _removeExistingImage() async {
    final product = widget.product;
    if (product == null) return;
    try {
      await ref
          .read(backendControllerProvider.notifier)
          .removeProductImage(product);
      if (!mounted) return;
      setState(() => _existingImageRemoved = true);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Product image removed.')));
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  double _taxPercent(AppState state) {
    return state.taxes.where((e) => e.id == _taxId).firstOrNull?.value ?? 0;
  }

  void _recalculatePrices(AppState state) {
    final purchase = double.tryParse(_purchase.text);
    if (purchase == null) return;
    final tax = _taxPercent(state) / 100;
    _purchaseInc.text = (purchase * (1 + tax)).toStringAsFixed(2);
    final margin = double.tryParse(_margin.text);
    if (margin == null) return;
    final selling = purchase * (1 + margin / 100);
    _selling.text = selling.toStringAsFixed(2);
    _sellingInc.text = (selling * (1 + tax)).toStringAsFixed(2);
  }

  void _recalculateSellingInc(AppState state) {
    final selling = double.tryParse(_selling.text);
    if (selling == null) return;
    _sellingInc.text = (selling * (1 + _taxPercent(state) / 100))
        .toStringAsFixed(2);
    _recalculateMargin();
  }

  void _recalculateMargin() {
    final purchase = double.tryParse(_purchase.text);
    final selling = double.tryParse(_selling.text);
    if (purchase == null || purchase <= 0 || selling == null) {
      _margin.clear();
      return;
    }
    _margin.text = ((selling - purchase) / purchase * 100).toStringAsFixed(2);
  }

  void _recalculatePurchaseExcludingTax(AppState state) {
    final purchaseIncludingTax = double.tryParse(_purchaseInc.text);
    if (purchaseIncludingTax == null) return;
    final taxMultiplier = 1 + _taxPercent(state) / 100;
    if (taxMultiplier <= 0) return;
    _purchase.text = (purchaseIncludingTax / taxMultiplier).toStringAsFixed(2);
    _recalculatePrices(state);
  }

  void _recalculateSellingExcludingTax(AppState state) {
    final sellingIncludingTax = double.tryParse(_sellingInc.text);
    if (sellingIncludingTax == null) return;
    final taxMultiplier = 1 + _taxPercent(state) / 100;
    if (taxMultiplier <= 0) return;
    _selling.text = (sellingIncludingTax / taxMultiplier).toStringAsFixed(2);
    _recalculateMargin();
  }

  int _cents(String value) => ((double.tryParse(value) ?? 0) * 100).round();

  int? _optionalCents(String value) {
    final amount = double.tryParse(value.trim());
    return amount == null ? null : (amount * 100).round();
  }

  Future<void> _save(_SaveMode mode) async {
    if (_saving) return;
    final invalidFields = _formKey.currentState!.validateGranularly();
    if (invalidFields.isNotEmpty || _unitId == null) {
      await _showValidationErrors(invalidFields);
      return;
    }
    if (widget.quick &&
        (double.tryParse(_opening.text) ?? 0) > 0 &&
        _locationIds.isEmpty) {
      setState(() => _quickAdvanced = true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('Select a location for opening stock.')),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final sku = _sku.text.trim();
      if (sku.isNotEmpty && sku != widget.product?.sku.trim()) {
        final available = await ref
            .read(backendControllerProvider.notifier)
            .checkSku(sku, excludeProductId: widget.product?.id);
        if (!mounted) return;
        if (!available) {
          await _showSaveError(context.tr('This SKU is already in use.'));
          return;
        }
      }
      if (mode == _SaveMode.openingStock) {
        final proceed = await _requestOpeningStock();
        if (!proceed || !mounted) return;
      }
      final draft = ProductDraft(
        name: _name.text,
        nameEn: _name.text,
        nameAr: _nameAr.text,
        sku: _sku.text,
        unitId: _unitId!,
        subUnitIds: _eligibleSubUnits(
          ref.read(appStoreProvider).units,
        ).map((unit) => unit.id).where(_subUnitIds.contains).toList(),
        categoryId: _categoryId ?? '',
        subCategoryId: _subCategoryId ?? '',
        brandId: _brandId ?? '',
        taxId: _taxId ?? '',
        barcodeType: _barcodeType,
        taxType: _taxType,
        purchasePrice: _optionalCents(_purchase.text),
        purchasePriceIncTax: _optionalCents(_purchaseInc.text),
        sellingPrice: _optionalCents(_selling.text),
        sellingPriceIncTax: _cents(_sellingInc.text),
        profitPercent: double.tryParse(_margin.text) ?? 0,
        minimumStock: int.tryParse(_minimum.text) ?? 0,
        manageStock: _manageStock,
        locationIds: _locationIds.toList(),
        openingStock: int.tryParse(_opening.text) ?? 0,
        description: _description.text,
        weight: _weight.text,
        preparationMinutes: int.tryParse(_preparation.text),
        enableSerialNumber: _serialNumber,
        notForSelling: _notForSelling,
        imageBytes: _imageBytes,
        imageName: _imageName,
        brochureBytes: _brochureBytes,
        brochureName: _brochureName,
      );
      if (widget.product == null) {
        await ref
            .read(backendControllerProvider.notifier)
            .createProduct(
              draft,
              quick: widget.quick || mode == _SaveMode.openingStock,
            );
      } else {
        await ref
            .read(backendControllerProvider.notifier)
            .updateProduct(widget.product!, draft);
      }
      if (!mounted) return;
      if (mode == _SaveMode.addAnother) {
        _resetForAnother();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Product saved. Add the next product.')),
        );
      } else {
        context.go(widget.returnRoute);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      await _showSaveError(_saveErrorMessage(error));
    } on TimeoutException {
      if (!mounted) return;
      await _showSaveError(
        context.tr(
          'The save request timed out. Check your connection and try again.',
        ),
      );
    } on http.ClientException {
      if (!mounted) return;
      await _showSaveError(
        context.tr('Unable to reach the server. Check your connection.'),
      );
    } on Exception {
      if (!mounted) return;
      await _showSaveError(
        context.tr('An unexpected error prevented saving. Please try again.'),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _saveErrorMessage(ApiException error) {
    const labels = {
      'name': 'Product name',
      'name_en': 'Product name (English)',
      'name_ar': 'Product name (Arabic)',
      'sku': 'SKU',
      'unit_id': 'Unit',
      'category_id': 'Category',
      'sub_category_id': 'Subcategory',
      'brand_id': 'Brand',
      'tax': 'Applicable tax',
      'tax_type': 'Selling price tax type',
      'barcode_type': 'Barcode type',
      'product_locations': 'Business locations',
      'single_dpp': 'Purchase cost excluding tax',
      'single_dpp_inc_tax': 'Purchase cost including tax',
      'single_dsp': 'Selling price excluding tax',
      'single_dsp_inc_tax': 'Selling price including tax',
      'alert_quantity': 'Low-stock alert',
      'image': 'Product image',
      'product_brochure': 'Product brochure',
    };
    final messages = <String>{};
    void collect(String field, dynamic value) {
      if (value is Map) {
        for (final entry in value.entries) {
          collect('$field.${entry.key}', entry.value);
        }
      } else if (value is List) {
        for (final item in value) {
          collect(field, item);
        }
      } else if (value is String && value.trim().isNotEmpty) {
        final label = labels[field.split('.').first] ?? field;
        messages.add('${context.tr(label)}: ${value.trim()}');
      }
    }

    error.validationErrors.forEach(collect);
    return messages.isEmpty ? context.tr(error.message) : messages.join('\n\n');
  }

  Future<void> _showValidationErrors(
    Set<FormFieldState<Object?>> invalidFields,
  ) async {
    final messages = invalidFields
        .map((field) => field.errorText)
        .whereType<String>()
        .toSet();
    if (_unitId == null) messages.add(context.tr('Unit is required'));
    FocusScope.of(context).unfocus();
    final review = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: AppColors.danger),
            const SizedBox(width: 10),
            const Expanded(child: Text('Check product details')),
          ],
        ),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Correct these fields before saving your product.'),
              const SizedBox(height: 16),
              for (final message in messages)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.danger.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: AppColors.danger.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Text(message),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(true),
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Review fields'),
          ),
        ],
      ),
    );
    if (review == true && mounted && invalidFields.isNotEmpty) {
      final firstField = invalidFields.first;
      if (firstField.mounted) {
        await Scrollable.ensureVisible(
          firstField.context,
          alignment: 0.2,
          duration: const Duration(milliseconds: 250),
        );
      }
    }
  }

  Future<void> _showSaveError(String message) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unable to save product'),
        scrollable: true,
        content: SelectableText(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<bool> _requestOpeningStock() async {
    if (_locationIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select a business location first.')),
      );
      return false;
    }
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Add opening stock'),
            content: TextField(
              controller: _opening,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: context.tr('Opening quantity'),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continue'),
              ),
            ],
          ),
        ) ??
        false;
  }

  void _resetForAnother() {
    _subUnitIds.clear();
    for (final controller in [
      _name,
      _nameAr,
      _sku,
      _purchase,
      _purchaseInc,
      _selling,
      _sellingInc,
      _description,
      _weight,
      _preparation,
    ]) {
      controller.clear();
    }
    _margin.clear();
    _minimum.text = '0';
    _opening.text = '0';
    setState(() {
      _imageBytes = null;
      _imageName = null;
      _brochureBytes = null;
      _brochureName = null;
    });
  }
}

class _CreateUnitDialog extends ConsumerStatefulWidget {
  const _CreateUnitDialog();

  @override
  ConsumerState<_CreateUnitDialog> createState() => _CreateUnitDialogState();
}

class _CreateUnitDialogState extends ConsumerState<_CreateUnitDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _shortName = TextEditingController();
  bool _allowDecimal = false;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _shortName.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.white,
    insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 58,
                      height: 58,
                      decoration: const BoxDecoration(
                        color: Color(0xFFF1F5F4),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.straighten_rounded,
                        color: AppColors.primary,
                        size: 29,
                      ),
                    ),
                    const SizedBox(width: 16),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Create unit of measure',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Add a reusable UOM for products and inventory.',
                            style: TextStyle(color: AppColors.muted),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('Close'),
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                const Divider(height: 1),
                const SizedBox(height: 24),
                TextFormField(
                  controller: _name,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(
                    labelText: context.tr('Unit name *'),
                    hintText: context.tr('e.g. Kilogram, Box, Litre'),
                    prefixIcon: Icon(Icons.inventory_2_outlined),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Enter a unit name'
                      : null,
                ),
                const SizedBox(height: 18),
                TextFormField(
                  controller: _shortName,
                  decoration: InputDecoration(
                    labelText: context.tr('Symbol / short name *'),
                    hintText: context.tr('e.g. kg, box, L'),
                    prefixIcon: Icon(Icons.short_text_rounded),
                  ),
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Enter a short name'
                      : null,
                ),
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF7F9F8),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE2E8E6)),
                  ),
                  child: SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: _allowDecimal,
                    onChanged: (value) => setState(() => _allowDecimal = value),
                    title: const Text(
                      'Allow decimal quantities',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      _allowDecimal
                          ? 'Supports quantities such as 0.5 kg or 1.25 L.'
                          : 'Use whole quantities only, such as 1 box or 2 pieces.',
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: AppColors.primary,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'The new UOM will be available across product creation, purchasing and inventory.',
                        style: TextStyle(color: AppColors.muted, fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 26),
                const Divider(height: 1),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.save_outlined),
                      label: Text(_saving ? 'Saving…' : 'Create UOM'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final unit = await ref
          .read(backendControllerProvider.notifier)
          .createUnit(
            name: _name.text.trim(),
            shortName: _shortName.text.trim(),
            allowDecimal: _allowDecimal,
          );
      if (mounted) Navigator.pop(context, unit);
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to create the unit. Try again.')),
      );
    }
  }
}

enum _SaveMode { save, openingStock, addAnother }

class BulkProductUpdateScreen extends ConsumerStatefulWidget {
  const BulkProductUpdateScreen({super.key});
  @override
  ConsumerState<BulkProductUpdateScreen> createState() =>
      _BulkProductUpdateScreenState();
}

class _BulkProductUpdateScreenState
    extends ConsumerState<BulkProductUpdateScreen> {
  final Set<String> selected = {};
  final price = TextEditingController();
  String? categoryId, locationId;
  bool saving = false;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStoreProvider);
    return _Page(
      title: 'Bulk update products',
      subtitle:
          'Apply category, location, or selling price to selected products.',
      child: Row(
        children: [
          Expanded(
            child: Surface(
              child: ListView.builder(
                itemCount: s.products.length,
                itemBuilder: (_, i) {
                  final p = s.products[i];
                  return CheckboxListTile(
                    value: selected.contains(p.id),
                    onChanged: (v) => setState(
                      () => v == true
                          ? selected.add(p.id)
                          : selected.remove(p.id),
                    ),
                    title: Text(p.name),
                    subtitle: Text(p.sku),
                    controlAffinity: ListTileControlAffinity.leading,
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 360,
            child: Surface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${selected.length} selected',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: categoryId,
                    decoration: InputDecoration(
                      labelText: context.tr('New category'),
                    ),
                    items: s.categories
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.id,
                            child: Text(e.name),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => categoryId = v),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: locationId,
                    decoration: InputDecoration(
                      labelText: context.tr('Business location'),
                    ),
                    items: s.locations
                        .map(
                          (e) => DropdownMenuItem(
                            value: e.id,
                            child: Text(e.name),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() => locationId = v),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: price,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: context.tr('New selling price'),
                    ),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: saving ? null : () => _save(s),
                    child: Text(saving ? 'Updating…' : 'Update selected'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _save(AppState s) async {
    final amount = price.text.trim().isEmpty
        ? null
        : ((double.tryParse(price.text) ?? 0) * 100).round();
    if (selected.isEmpty ||
        (categoryId == null && locationId == null && amount == null)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select products and at least one change.'),
        ),
      );
      return;
    }
    setState(() => saving = true);
    try {
      await ref
          .read(backendControllerProvider.notifier)
          .bulkUpdateProducts(
            products: s.products.where((e) => selected.contains(e.id)).toList(),
            categoryId: categoryId,
            locationId: locationId,
            sellingPrice: amount,
          );
      if (mounted) context.go('/products');
    } on ApiException catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }
}

class ProductImportScreen extends ConsumerStatefulWidget {
  const ProductImportScreen({super.key});
  @override
  ConsumerState<ProductImportScreen> createState() =>
      _ProductImportScreenState();
}

class _ProductImportScreenState extends ConsumerState<ProductImportScreen> {
  PlatformFile? file;
  bool importing = false;
  @override
  Widget build(BuildContext context) => _Page(
    title: 'Import products',
    subtitle: 'Upload the EazyERP product spreadsheet template.',
    child: Center(
      child: SizedBox(
        width: 650,
        child: Surface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.upload_file_outlined,
                size: 58,
                color: AppColors.primary,
              ),
              const SizedBox(height: 16),
              const Text(
                'XLS, XLSX, CSV or TXT • maximum 100 MB',
                style: TextStyle(color: AppColors.muted),
              ),
              const SizedBox(height: 8),
              const Text(
                'Required columns: product_name, category, unit, tax, manage_inventory, sku_barcode, sales_price, purchase_price, opening_quantity. Existing SKUs are rejected.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed: _pick,
                icon: const Icon(Icons.folder_open),
                label: Text(file?.name ?? 'Choose spreadsheet'),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: file == null || importing ? null : _import,
                icon: const Icon(Icons.cloud_upload_outlined),
                label: Text(importing ? 'Importing…' : 'Import products'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Future<void> _pick() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['xls', 'xlsx', 'csv', 'txt'],
      withData: true,
    );
    if (result != null) setState(() => file = result.files.single);
  }

  Future<void> _import() async {
    if (file?.bytes == null) return;
    setState(() => importing = true);
    try {
      final products = await ref
          .read(backendControllerProvider.notifier)
          .importProducts(file!.bytes!, file!.name);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${products.length} products imported.')),
        );
        context.go('/products');
      }
    } on ApiException catch (e) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }
}

class _Page extends StatelessWidget {
  const _Page({
    required this.title,
    required this.subtitle,
    required this.child,
  });
  final String title, subtitle;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            IconButton(
              onPressed: () => context.go('/products'),
              icon: const Icon(Icons.arrow_back),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: PageTitle(
                context.tr(title),
                subtitle: context.tr(subtitle),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Expanded(child: child),
      ],
    ),
  );
}
