import 'dart:math';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../store/app_store.dart';
import '../../../shared/widgets/modifier_selection_dialog.dart';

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
  List<String> _unconfirmed = [];
  int _nextId = -1;
  int _searchRevision = 0;
  bool _picking = false;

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
      if (mounted)
        setState(() {
          _picking = false;
          _searchRevision++;
        });
    }
  }

  late var _lines = _load();
  Future<int>? _advance;
  int? _savedTotal;
  bool _saving = false;
  Object? _error;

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
        return AlertDialog(
          title: Text(
            savedTotal == null ? 'Edit quotation' : 'Quotation updated',
          ),
          scrollable: true,
          content: SizedBox(
            width: 650,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.quotation.invoiceNo),
                Text(widget.quotation.customer.preferredName),
                const SizedBox(height: 12),
                if (savedTotal != null)
                  _balance(savedTotal)
                else if (snapshot.hasError)
                  Text('${snapshot.error}')
                else if (original == null)
                  const Center(child: CircularProgressIndicator())
                else ...[
                  if (!widget.canEditPrice) ...[
                    const Text(
                      'Your account can change quantities. Price changes require permission.',
                    ),
                    const SizedBox(height: 12),
                  ],
                  Form(
                    key: _form,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _productSearch(),
                        const SizedBox(height: 14),
                        for (final line in lines) ...[
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  line.name,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                              IconButton(
                                tooltip: context.tr('Remove item'),
                                onPressed: _saving
                                    ? null
                                    : () =>
                                          setState(() => _removed.add(line.id)),
                                icon: const Icon(Icons.delete_outline),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              _field(line, price: false),
                              _field(line, price: true),
                            ],
                          ),
                          const SizedBox(height: 14),
                        ],
                        const Divider(),
                        for (final entry in _detailFields.entries)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: TextFormField(
                              initialValue: entry.value.$2,
                              enabled: !_saving,
                              maxLines: entry.key == 'quotation_terms' ? 3 : 1,
                              decoration: InputDecoration(
                                labelText: context.tr(entry.value.$1),
                                hintText: entry.key.endsWith('_date')
                                    ? 'YYYY-MM-DD'
                                    : null,
                              ),
                              onChanged: (value) => setState(
                                () => _details[entry.key] = value.trim(),
                              ),
                              validator: (value) {
                                final text = _details[entry.key];
                                if (!entry.key.endsWith('_date') ||
                                    text == null ||
                                    text.isEmpty)
                                  return null;
                                final date = DateTime.tryParse(text);
                                if (date == null ||
                                    date.toIso8601String().split('T').first !=
                                        text) {
                                  return context.tr(
                                    'Enter a date as YYYY-MM-DD',
                                  );
                                }
                                return null;
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_error != null)
                    Text(
                      '$_error',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _saving
                  ? null
                  : () => Navigator.pop(context, savedTotal != null),
              child: Text(savedTotal == null ? 'Cancel' : 'Done'),
            ),
            if (snapshot.hasError)
              OutlinedButton(
                onPressed: () => setState(() => _lines = _load()),
                child: const Text('Retry'),
              ),
            if (savedTotal == null && original != null)
              FilledButton(
                onPressed:
                    _saving ||
                        _picking ||
                        lines.isEmpty ||
                        (!(lines.length != original.length ||
                                _added.isNotEmpty ||
                                _removed.isNotEmpty ||
                                _details.entries.any(
                                  (entry) =>
                                      entry.value !=
                                      _detailFields[entry.key]!.$2,
                                )) &&
                            !_changed(lines))
                    ? null
                    : () => _save(original, lines),
                child: Text(_saving ? 'Saving…' : 'Save changes'),
              ),
          ],
        );
      },
    ),
  );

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
          prefixIcon: const Icon(Icons.add_shopping_cart_outlined),
        ),
      ),
    );
  }

  Widget _field(QuotationEditLine line, {required bool price}) => SizedBox(
    width: price ? 205 : 115,
    child: TextFormField(
      key: ValueKey((line.id, price)),
      initialValue: price ? line.unitPriceIncludingTax : line.quantity,
      enabled: !_saving && (!price || widget.canEditPrice),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
        labelText: context.tr(price ? 'Unit price including tax' : 'Quantity'),
        suffixText: price ? 'SAR' : null,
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

  Widget _balance(int total) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _amount('Quotation total', total),
      if (_unconfirmed.isNotEmpty)
        Text(
          'The ERP did not confirm changes to: ${_unconfirmed.map((key) => context.tr(_detailFields[key]!.$1)).join(', ')}',
        ),
      FutureBuilder<int>(
        future: _advance,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return TextButton(
              onPressed: () => setState(() {
                _advance = _backend.quotationAvailableAdvance(widget.quotation);
              }),
              child: const Text('Advance balance unavailable. Retry'),
            );
          }
          final advance = snapshot.data;
          if (advance == null) return const LinearProgressIndicator();
          return Column(
            children: [
              _amount('Available advance', advance),
              _amount('Balance due', max(0, total - advance)),
              if (advance > total)
                _amount('Unapplied advance', advance - total),
            ],
          );
        },
      ),
    ],
  );

  Widget _amount(String label, int value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        RiyalAmount(value),
      ],
    ),
  );
}
