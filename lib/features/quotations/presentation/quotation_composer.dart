import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../../shared/widgets/modifier_selection_dialog.dart';
import '../../../shared/widgets/ui.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../home/module_screens.dart' show PagePad;
import '../../pos/pos_screen.dart'
    show showQuotationSaveDialog, showUnitPriceEditor;
import '../../store/app_store.dart';
import '../../settings/application/pos_operating_mode_controller.dart';
import 'quotations_screen.dart';

class QuotationComposer extends ConsumerStatefulWidget {
  const QuotationComposer({super.key});

  @override
  ConsumerState<QuotationComposer> createState() => _QuotationComposerState();
}

class _QuotationComposerState extends ConsumerState<QuotationComposer> {
  final _lines = <CartLine>[];
  Customer? _customer;
  String _query = '';
  int _formRevision = 0;
  bool _busy = false;

  Future<void> _add(Product product) async {
    final modifiers = await selectProductModifiers(context, product);
    if (!mounted || modifiers == null || _busy) return;
    final line = CartLine(product: product, modifiers: modifiers);
    final index = _lines.indexWhere(
      (entry) => entry.lineId == line.lineId && entry.unitPriceOverride == null,
    );
    setState(() {
      if (index < 0) {
        _lines.add(line);
      } else {
        _lines[index] = _lines[index].copyWith(
          quantity: _lines[index].quantity + 1,
        );
      }
    });
  }

  Future<void> _save(AppState draft) async {
    setState(() => _busy = true);
    try {
      final saved = await showQuotationSaveDialog(context, ref, draft);
      if (!mounted || saved == null) return;
      final advance = saved.customerAdvance;
      final received = ((double.tryParse(advance?.amount ?? '') ?? 0) * 100)
          .round();
      setState(() {
        _lines.clear();
        _customer = null;
        _query = '';
        _formRevision++;
      });
      ref.invalidate(quotationsProvider);
      final messenger = ScaffoldMessenger.of(context);
      final router = GoRouter.of(context);
      messenger.showSnackBar(
        SnackBar(
          persist: false,
          showCloseIcon: true,
          duration: const Duration(seconds: 12),
          content: Text(
            '${context.tr('Quotation saved')} ${saved.invoiceNo}'
            '${advance == null ? '' : '\n${context.tr('Amount received')}: ${money(received)} • ${context.tr('Balance after advance')}: ${money(draft.cartTotal - received)}\n${advance.reference} • ZATCA ${advance.isZatcaRequired ? advance.zatcaStatus : context.tr('Not required')}'}',
          ),
          action: advance != null && advance.canRetryZatca
              ? SnackBarAction(
                  label: context.tr('Retry ZATCA'),
                  onPressed: () async {
                    try {
                      final result = await ref
                          .read(backendControllerProvider.notifier)
                          .syncCustomerAdvance(advance.id);
                      if (mounted)
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              '${result.reference} • ZATCA ${result.zatcaStatus}',
                            ),
                          ),
                        );
                    } catch (error) {
                      if (mounted)
                        messenger.showSnackBar(
                          SnackBar(content: Text('$error')),
                        );
                    }
                  },
                )
              : SnackBarAction(
                  label: context.tr('View quotations'),
                  onPressed: () => router.go('/quotations'),
                ),
        ),
      );
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(appStoreProvider);
    final canEditPrice =
        ref
            .watch(posRoleAccessProvider)
            .asData
            ?.value
            .access
            .allows('edit_product_price_from_pos_screen') ??
        false;
    final customer = store.customers
        .where((entry) => entry.id == _customer?.id)
        .firstOrNull;
    final draft = store.copyWith(
      cart: List.unmodifiable(_lines),
      customer: customer,
      clearCustomer: customer == null,
      grossDiscount: 0,
      grossDiscountType: 'fixed',
      grossDiscountRate: 0,
      orderTaxId: '',
    );
    final query = _query.trim().toLowerCase();
    final products = query.isEmpty
        ? const <Product>[]
        : store.products
              .where(
                (product) =>
                    product.active &&
                    [
                      product.name,
                      product.nameAr,
                      product.nameEn,
                      product.sku,
                      product.barcode,
                    ].any((value) => value.toLowerCase().contains(query)),
              )
              .take(8)
              .toList();
    return PagePad(
      child: ListView(
        children: [
          PageTitle(
            'Create quotation',
            action: OutlinedButton.icon(
              onPressed: _busy ? null : () => context.push('/quotations'),
              icon: const Icon(Icons.list_alt_outlined),
              label: const Text('Quotation list'),
            ),
          ),
          const SizedBox(height: 16),
          Surface(
            child: Autocomplete<Customer>(
              key: ValueKey(_formRevision),
              displayStringForOption: (entry) => entry.preferredName,
              optionsBuilder: (value) {
                final filter = value.text.trim().toLowerCase();
                return store.customers
                    .where(
                      (entry) =>
                          entry.hasValidBackendId &&
                          [
                            entry.name,
                            entry.businessName,
                            entry.phone,
                            entry.email,
                          ].any(
                            (field) => field.toLowerCase().contains(filter),
                          ),
                    )
                    .take(12);
              },
              onSelected: (entry) => setState(() => _customer = entry),
              fieldViewBuilder: (context, controller, focus, submit) =>
                  TextField(
                    controller: controller,
                    focusNode: focus,
                    enabled: !_busy,
                    onSubmitted: (_) => submit(),
                    onChanged: (_) {
                      if (_customer != null) setState(() => _customer = null);
                    },
                    decoration: InputDecoration(
                      labelText: context.tr('Select customer'),
                      prefixIcon: const Icon(Icons.person_search_outlined),
                    ),
                  ),
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final items = Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: ValueKey(_formRevision),
                      enabled: !_busy,
                      onChanged: (value) => setState(() => _query = value),
                      onSubmitted: (value) {
                        final code = value.trim().toLowerCase();
                        if (code.isEmpty) return;
                        final exact = store.products
                            .where(
                              (product) =>
                                  product.active &&
                                  (product.barcode.toLowerCase() == code ||
                                      product.sku.toLowerCase() == code),
                            )
                            .firstOrNull;
                        if (exact != null) _add(exact);
                      },
                      decoration: InputDecoration(
                        labelText: context.tr('Search name, SKU or barcode'),
                        prefixIcon: const Icon(Icons.search),
                      ),
                    ),
                    if (query.isNotEmpty && products.isEmpty)
                      const EmptyState('No matching products'),
                    for (final product in products)
                      ListTile(
                        title: Text(product.displayName(context.isArabic)),
                        subtitle: RiyalAmount(product.sellingPrice),
                        trailing: IconButton(
                          tooltip: context.tr('Add item'),
                          onPressed: _busy ? null : () => _add(product),
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                      ),
                    const Divider(),
                    if (_lines.isEmpty)
                      const EmptyState('Add products to start a quotation.'),
                    for (var index = 0; index < _lines.length; index++)
                      _lineTile(index, canEditPrice: canEditPrice),
                    if (_lines.isNotEmpty)
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: TextButton(
                          onPressed: _busy
                              ? null
                              : () => setState(_lines.clear),
                          child: const Text('Clear quotation'),
                        ),
                      ),
                  ],
                ),
              );
              final summary = Surface(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _amount('Subtotal', draft.cartTotal - draft.cartTax),
                    _amount('VAT', draft.cartTax),
                    const Divider(),
                    _amount('Quotation total', draft.cartTotal),
                    _amount('Amount received', 0),
                    _amount('Balance after advance', draft.cartTotal),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _busy || _lines.isEmpty || customer == null
                          ? null
                          : () => _save(draft),
                      icon: _busy
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.request_quote_outlined),
                      label: const Text('Review and save quotation'),
                    ),
                    const SizedBox(height: 8),
                    const Text('You can record an advance before saving.'),
                  ],
                ),
              );
              if (constraints.maxWidth < 850)
                return Column(
                  children: [items, const SizedBox(height: 12), summary],
                );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: items),
                  const SizedBox(width: 16),
                  SizedBox(width: 320, child: summary),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _editPrice(CartLine line) async {
    final amount = await showUnitPriceEditor(
      context,
      line,
      priceLabel: line.product.sellingPriceIncludesTax
          ? 'Unit price including tax'
          : 'Unit price excluding tax',
    );
    if (!mounted || _busy || amount == null) return;
    final index = _lines.indexOf(line);
    if (index == -1) return;
    setState(() {
      _lines[index] = line.copyWith(
        unitPriceOverride: amount < 0 ? null : amount,
        clearUnitPriceOverride: amount < 0,
      );
    });
  }

  Widget _lineTile(int index, {required bool canEditPrice}) {
    final line = _lines[index];
    final price =
        '${line.quantity.toStringAsFixed(0)} × ${money(line.unitPriceIncludingTax)}';
    return ListTile(
      title: Text(line.product.displayName(context.isArabic)),
      subtitle: !canEditPrice
          ? Text(price)
          : Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: _busy ? null : () => _editPrice(line),
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: Text(price),
                style: TextButton.styleFrom(padding: EdgeInsets.zero),
              ),
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          RiyalAmount(line.total),
          IconButton(
            tooltip: context.tr('Decrease quantity'),
            onPressed: _busy
                ? null
                : () => setState(() {
                    if (line.quantity <= 1) {
                      _lines.removeAt(index);
                    } else {
                      _lines[index] = line.copyWith(
                        quantity: line.quantity - 1,
                      );
                    }
                  }),
            icon: const Icon(Icons.remove_circle_outline),
          ),
          IconButton(
            tooltip: context.tr('Increase quantity'),
            onPressed: _busy
                ? null
                : () => setState(() {
                    _lines[index] = line.copyWith(quantity: line.quantity + 1);
                  }),
            icon: const Icon(Icons.add_circle_outline),
          ),
        ],
      ),
    );
  }

  Widget _amount(String label, int value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        RiyalAmount(value),
      ],
    ),
  );
}
