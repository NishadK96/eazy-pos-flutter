import 'dart:math';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../../shared/widgets/modifier_selection_dialog.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../store/app_store.dart';

class QuotationEditDialog extends ConsumerStatefulWidget {
  const QuotationEditDialog({
    super.key,
    required this.quotation,
    required this.canEditPrice,
  });

  final Sale quotation;
  final bool canEditPrice;

  @override
  ConsumerState<QuotationEditDialog> createState() =>
      _QuotationEditDialogState();
}

class _QuotationEditDialogState extends ConsumerState<QuotationEditDialog> {
  final _form = GlobalKey<FormState>();
  final _quantities = <int, String>{};
  final _prices = <int, String>{};
  final _added = <QuotationEditLine>[];
  final _removed = <int>{};
  final _details = <String, String>{};
  final _dateControllers = <String, TextEditingController>{};
  List<String> _unconfirmed = [];
  int _nextId = -1;
  int _searchRevision = 0;
  bool _picking = false;

  late var _lines = _load();
  Future<int>? _advance;
  int? _savedTotal;
  bool _saving = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _advance = _backend.quotationAvailableAdvance(widget.quotation);
    for (final entry in _detailFields.entries) {
      if (entry.key.endsWith('_date')) {
        _dateControllers[entry.key] = TextEditingController(
          text: entry.value.$2,
        );
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _dateControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Map<String, (String, String)> get _detailFields => {
    'quotation_attention': ('Attention', widget.quotation.quotationAttention),
    'vehicle_number': ('Vehicle number', widget.quotation.vehicleNumber),
    'quotation_validity_date': (
      'Valid until',
      widget.quotation.quotationValidityDate,
    ),
    'quotation_delivery_date': (
      'Expected delivery',
      widget.quotation.quotationDeliveryDate,
    ),
    'quotation_invoice_date': (
      'Expected invoice date',
      widget.quotation.quotationInvoiceDate,
    ),
    'quotation_terms': ('Terms and notes', widget.quotation.quotationTerms),
  };

  Future<void> _addProduct(Product product) async {
    setState(() => _picking = true);
    try {
      final modifiers = await selectProductModifiers(context, product);
      if (!mounted || modifiers == null) return;
      final line = CartLine(product: product);
      setState(() {
        _added.add((
          id: _nextId--,
          newProduct: product,
          name: product.displayName(context.isArabic),
          quantity: '1',
          unitPriceIncludingTax: (line.unitPriceIncludingTax / 100)
              .toStringAsFixed(2),
          modifiers: [
            for (final modifier in modifiers)
              {
                'modifier_group_id': int.parse(modifier.modifierGroupId),
                'variation_id': int.parse(modifier.variationId),
                'quantity': modifier.quantity,
                'unit_price_inc_tax': modifier.unitPrice / 100,
              },
          ],
        ));
      });
    } finally {
      if (mounted) {
        setState(() {
          _picking = false;
          _searchRevision++;
        });
      }
    }
  }

  BackendController get _backend =>
      ref.read(backendControllerProvider.notifier);

  Future<List<QuotationEditLine>> _load() =>
      _backend.loadQuotationEditLines(widget.quotation.serverId!);

  String _decimal(String value) => value.trim().replaceAll(',', '.');

  String? _validate(String? value, {required bool price}) {
    final text = _decimal(value ?? '');
    final number = double.tryParse(text);
    if (!RegExp(r'^\d{1,9}(?:\.\d{1,4})?$').hasMatch(text) ||
        number == null ||
        (price ? number < 0 : number <= 0)) {
      return context.tr(
        price ? 'Enter a valid amount' : 'Enter a valid quantity',
      );
    }
    return null;
  }

  bool _changed(List<QuotationEditLine> lines) => lines.any(
    (line) =>
        double.tryParse(_quantities[line.id] ?? line.quantity) !=
            double.parse(line.quantity) ||
        double.tryParse(_prices[line.id] ?? line.unitPriceIncludingTax) !=
            double.parse(line.unitPriceIncludingTax),
  );

  int _estimatedLineTotal(QuotationEditLine line) {
    final qty = double.tryParse(_quantities[line.id] ?? line.quantity) ?? 0;
    final price =
        double.tryParse(_prices[line.id] ?? line.unitPriceIncludingTax) ?? 0;
    return (qty * price * 100).round();
  }

  Future<void> _save(
    List<QuotationEditLine> original,
    List<QuotationEditLine> lines,
  ) async {
    if (_saving || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final total = await _backend.updateQuotation(
        widget.quotation,
        original,
        [
          for (final line in lines)
            (
              id: line.id,
              newProduct: line.newProduct,
              name: line.name,
              quantity: _quantities[line.id] ?? line.quantity,
              unitPriceIncludingTax:
                  _prices[line.id] ?? line.unitPriceIncludingTax,
              modifiers: line.modifiers,
            ),
        ],
        details: {
          for (final entry in _details.entries)
            if (entry.value != _detailFields[entry.key]!.$2)
              entry.key: entry.value,
        },
        onUnconfirmedDetails: (fields) => _unconfirmed = fields,
      );
      if (!mounted) return;
      setState(() {
        _savedTotal = total;
        _advance = _backend.quotationAvailableAdvance(widget.quotation);
      });
    } catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: FutureBuilder(
      future: _lines,
      builder: (context, snapshot) {
        final original = snapshot.data;
        final lines = [
          ...?original?.where((line) => !_removed.contains(line.id)),
          ..._added.where((line) => !_removed.contains(line.id)),
        ];
        final savedTotal = _savedTotal;
        final hasChanges =
            original != null &&
            ((lines.length != original.length ||
                    _added.isNotEmpty ||
                    _removed.isNotEmpty ||
                    _details.entries.any(
                      (entry) => entry.value != _detailFields[entry.key]!.$2,
                    )) ||
                _changed(lines));
        final estimatedTotal = lines.fold<int>(
          0,
          (sum, line) => sum + _estimatedLineTotal(line),
        );

        return Dialog(
          insetPadding: const EdgeInsets.all(20),
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 740, maxHeight: 820),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.fromLTRB(22, 18, 12, 16),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF7FAF9),
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(18),
                    ),
                    border: Border(
                      bottom: BorderSide(color: Color(0xFFE5EAE8)),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: .12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          savedTotal == null
                              ? Icons.edit_note_rounded
                              : Icons.check_circle_outline_rounded,
                          color: AppColors.primary,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              savedTotal == null
                                  ? 'Edit quotation'
                                  : 'Quotation updated',
                              style: Theme.of(context).textTheme.titleLarge
                                  ?.copyWith(
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: -0.3,
                                  ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${widget.quotation.invoiceNo} • ${widget.quotation.customer.preferredName}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: context.tr('Close'),
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context, savedTotal != null),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),

                // Content
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (savedTotal != null)
                          _balance(savedTotal)
                        else if (snapshot.hasError)
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFDF3F3),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0xFFF0CACA),
                              ),
                            ),
                            child: Text(
                              '${snapshot.error}',
                              style: const TextStyle(color: AppColors.danger),
                            ),
                          )
                        else if (original == null)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 48),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        else ...[
                          _balance(widget.quotation.total, editing: true),
                          const SizedBox(height: 16),
                          if (!widget.canEditPrice) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF4F8F7),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: const Color(0xFFDCE6E3),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.info_outline_rounded,
                                    size: 18,
                                    color: AppColors.primary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      context.tr(
                                        'Your account can change quantities. Price changes require permission.',
                                      ),
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        color: AppColors.ink,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                          ],
                          Form(
                            key: _form,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Line Items Card
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAF9),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: const Color(0xFFE1E8E5),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.shopping_bag_outlined,
                                            size: 18,
                                            color: AppColors.primary,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            context.tr('Items'),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 14,
                                            ),
                                          ),
                                          const Spacer(),
                                          RiyalAmount(
                                            estimatedTotal,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 14,
                                              color: AppColors.primary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 12),
                                      _productSearch(),
                                      const SizedBox(height: 14),
                                      if (lines.isEmpty)
                                        const Padding(
                                          padding: EdgeInsets.symmetric(
                                            vertical: 16,
                                          ),
                                          child: Center(
                                            child: Text(
                                              'Add products to start a quotation.',
                                              style: TextStyle(
                                                color: AppColors.muted,
                                              ),
                                            ),
                                          ),
                                        )
                                      else
                                        for (final line in lines)
                                          _lineCard(line),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 16),

                                // Quotation Details Card
                                Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAF9),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: const Color(0xFFE1E8E5),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.description_outlined,
                                            size: 18,
                                            color: AppColors.primary,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            context.tr('Quotation details'),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w800,
                                              fontSize: 14,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 14),
                                      LayoutBuilder(
                                        builder: (context, constraints) {
                                          final twoCol =
                                              constraints.maxWidth >= 500;
                                          final fieldWidth = twoCol
                                              ? (constraints.maxWidth - 12) / 2
                                              : constraints.maxWidth;
                                          return Wrap(
                                            spacing: 12,
                                            runSpacing: 12,
                                            children: [
                                              for (final entry
                                                  in _detailFields.entries
                                                      .where(
                                                        (e) =>
                                                            e.key !=
                                                            'quotation_terms',
                                                      ))
                                                SizedBox(
                                                  width: fieldWidth,
                                                  child:
                                                      entry.key.endsWith(
                                                        '_date',
                                                      )
                                                      ? _dateField(
                                                          entry.key,
                                                          entry.value.$1,
                                                        )
                                                      : TextFormField(
                                                          initialValue:
                                                              entry.value.$2,
                                                          enabled: !_saving,
                                                          decoration: InputDecoration(
                                                            labelText: context
                                                                .tr(
                                                                  entry
                                                                      .value
                                                                      .$1,
                                                                ),
                                                            isDense: true,
                                                            prefixIcon: Icon(
                                                              entry.key ==
                                                                      'vehicle_number'
                                                                  ? Icons
                                                                        .local_shipping_outlined
                                                                  : Icons
                                                                        .person_outline,
                                                              size: 18,
                                                            ),
                                                          ),
                                                          onChanged: (value) =>
                                                              setState(
                                                                () =>
                                                                    _details[entry
                                                                        .key] = value
                                                                        .trim(),
                                                              ),
                                                        ),
                                                ),
                                            ],
                                          );
                                        },
                                      ),
                                      const SizedBox(height: 12),
                                      TextFormField(
                                        initialValue:
                                            _detailFields['quotation_terms']!
                                                .$2,
                                        enabled: !_saving,
                                        minLines: 2,
                                        maxLines: 4,
                                        decoration: InputDecoration(
                                          labelText: context.tr(
                                            'Terms and notes',
                                          ),
                                          alignLabelWithHint: true,
                                        ),
                                        onChanged: (value) => setState(
                                          () => _details['quotation_terms'] =
                                              value.trim(),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFDF3F3),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: const Color(0xFFF0CACA),
                                ),
                              ),
                              child: Text(
                                '$_error',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),

                // Footer Actions
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
                  decoration: const BoxDecoration(
                    color: Color(0xFFFAFCFB),
                    borderRadius: BorderRadius.vertical(
                      bottom: Radius.circular(18),
                    ),
                    border: Border(top: BorderSide(color: Color(0xFFE5EAE8))),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: _saving
                            ? null
                            : () => Navigator.pop(context, savedTotal != null),
                        child: Text(savedTotal == null ? 'Cancel' : 'Done'),
                      ),
                      if (snapshot.hasError) ...[
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _lines = _load()),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                        ),
                      ],
                      if (savedTotal == null && original != null) ...[
                        const SizedBox(width: 10),
                        FilledButton.icon(
                          onPressed:
                              _saving ||
                                  _picking ||
                                  lines.isEmpty ||
                                  !hasChanges
                              ? null
                              : () => _save(original, lines),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 13,
                            ),
                          ),
                          icon: _saving
                              ? const SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.check_rounded, size: 18),
                          label: Text(_saving ? 'Saving…' : 'Save changes'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );

  Widget _lineCard(QuotationEditLine line) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(11),
      border: Border.all(color: const Color(0xFFE3EAE7)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                line.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                  color: AppColors.ink,
                ),
              ),
            ),
            const SizedBox(width: 8),
            RiyalAmount(
              _estimatedLineTotal(line),
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: AppColors.primary,
              ),
            ),
            IconButton(
              tooltip: context.tr('Remove item'),
              visualDensity: VisualDensity.compact,
              onPressed: _saving
                  ? null
                  : () => setState(() => _removed.add(line.id)),
              icon: const Icon(
                Icons.delete_outline_rounded,
                size: 19,
                color: AppColors.muted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 10,
          children: [
            _field(line, price: false),
            _field(line, price: true),
          ],
        ),
      ],
    ),
  );

  Widget _dateField(String key, String label) {
    final controller = _dateControllers[key]!;
    return TextFormField(
      controller: controller,
      readOnly: true,
      enabled: !_saving,
      onTap: () async {
        final chosen = await showDatePicker(
          context: context,
          initialDate: DateTime.tryParse(controller.text) ?? DateTime.now(),
          firstDate: DateTime.now().subtract(const Duration(days: 365)),
          lastDate: DateTime.now().add(const Duration(days: 3650)),
        );
        if (chosen != null) {
          final formatted = DateFormat('yyyy-MM-dd').format(chosen);
          controller.text = formatted;
          setState(() => _details[key] = formatted);
        }
      },
      decoration: InputDecoration(
        labelText: context.tr(label),
        hintText: 'YYYY-MM-DD',
        isDense: true,
        prefixIcon: const Icon(Icons.calendar_today_outlined, size: 18),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: context.tr('Clear'),
                onPressed: _saving
                    ? null
                    : () {
                        controller.clear();
                        setState(() => _details[key] = '');
                      },
                icon: const Icon(Icons.close_rounded, size: 17),
              ),
      ),
      validator: (value) {
        final text = _details[key];
        if (text == null || text.isEmpty) return null;
        final date = DateTime.tryParse(text);
        if (date == null || date.toIso8601String().split('T').first != text) {
          return context.tr('Enter a date as YYYY-MM-DD');
        }
        return null;
      },
    );
  }

  Widget _productSearch() {
    final products = ref.watch(
      appStoreProvider.select((store) => store.products),
    );
    return Autocomplete<Product>(
      key: ValueKey(_searchRevision),
      displayStringForOption: (product) =>
          product.displayName(context.isArabic),
      optionsBuilder: (value) {
        final query = value.text.trim().toLowerCase();
        if (_saving || _picking || query.isEmpty) return const [];
        return products
            .where(
              (product) =>
                  product.active &&
                  int.tryParse(product.id) != null &&
                  int.tryParse(product.variationId) != null &&
                  [
                    product.name,
                    product.nameAr,
                    product.nameEn,
                    product.sku,
                    product.barcode,
                  ].any((field) => field.toLowerCase().contains(query)),
            )
            .take(12);
      },
      onSelected: _addProduct,
      fieldViewBuilder: (context, controller, focus, submit) => TextField(
        controller: controller,
        focusNode: focus,
        enabled: !_saving && !_picking,
        onSubmitted: (_) => submit(),
        decoration: InputDecoration(
          labelText: context.tr('Search name, SKU or barcode'),
          isDense: true,
          prefixIcon: const Icon(Icons.add_shopping_cart_outlined, size: 19),
        ),
      ),
    );
  }

  Widget _field(QuotationEditLine line, {required bool price}) => SizedBox(
    width: price ? 210 : 120,
    child: TextFormField(
      key: ValueKey((line.id, price)),
      initialValue: price ? line.unitPriceIncludingTax : line.quantity,
      enabled: !_saving && (!price || widget.canEditPrice),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: context.tr(price ? 'Unit price including tax' : 'Quantity'),
        suffixText: price ? 'SAR' : null,
        isDense: true,
        filled: true,
        fillColor: (!_saving && (!price || widget.canEditPrice))
            ? Colors.white
            : const Color(0xFFF3F6F5),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          borderSide: const BorderSide(color: Color(0xFFE1E8E5)),
        ),
      ),
      validator: (value) => price
          ? (_prices.containsKey(line.id)
                ? _validate(value, price: true)
                : null)
          : (_quantities.containsKey(line.id)
                ? _validate(value, price: false)
                : null),
      onChanged: (value) => setState(() {
        (price ? _prices : _quantities)[line.id] = _decimal(value);
      }),
    ),
  );

  Widget _balance(int total, {bool editing = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFEAF4F0),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFFCBE3DA)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _amount(editing ? 'Saved quotation total' : 'Quotation total', total, emphasized: true),
            const SizedBox(height: 8),
            FutureBuilder<int>(
              future: _advance,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return TextButton.icon(
                    onPressed: () => setState(() {
                      _advance = _backend.quotationAvailableAdvance(
                        widget.quotation,
                      );
                    }),
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Advance balance unavailable. Retry'),
                  );
                }
                final advance = snapshot.data;
                if (advance == null) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: LinearProgressIndicator(),
                  );
                }
                return Column(
                  children: [
                    const Divider(height: 16),
                    _amount('Available advance', advance),
                    _amount('Balance due', max(0, total - advance)),
                    if (advance > total)
                      _amount('Unapplied advance', advance - total),
                  ],
                );
              },
            ),
          ],
        ),
      ),
      if (!editing && _unconfirmed.isNotEmpty) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF8EC),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFF3DDB3)),
          ),
          child: Text(
            'The ERP did not confirm changes to: ${_unconfirmed.map((key) => context.tr(_detailFields[key]!.$1)).join(', ')}',
            style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
        ),
      ],
    ],
  );

  Widget _amount(String label, int value, {bool emphasized = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontWeight: emphasized ? FontWeight.w800 : FontWeight.w600,
              fontSize: emphasized ? 15 : 13.5,
              color: emphasized ? AppColors.primaryDark : AppColors.ink,
            ),
          ),
        ),
        RiyalAmount(
          value,
          style: TextStyle(
            fontWeight: emphasized ? FontWeight.w900 : FontWeight.w700,
            fontSize: emphasized ? 16 : 13.5,
            color: emphasized ? AppColors.primary : AppColors.ink,
          ),
        ),
      ],
    ),
  );
}
