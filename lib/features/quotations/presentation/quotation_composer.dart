import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../../shared/widgets/modifier_selection_dialog.dart';
import '../../../shared/widgets/ui.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../home/module_screens.dart' show PagePad, showCustomerForm;
import '../../pos/pos_screen.dart'
    show showQuotationSaveDialog, showUnitPriceEditor;
import '../../settings/application/pos_operating_mode_controller.dart';
import '../../store/app_store.dart';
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

  final _search = TextEditingController();
  final _quantity = TextEditingController(text: '1');
  final _price = TextEditingController();
  final _searchFocus = FocusNode();
  Product? _selected;
  bool _showSaved = false;

  @override
  void dispose() {
    _search.dispose();
    _quantity.dispose();
    _price.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _resetEntry() {
    _selected = null;
    _query = '';
    _search.clear();
    _quantity.text = '1';
    _price.clear();
  }

  void _select(Product product) {
    setState(() {
      _selected = product;
      _search.text = product.displayName(context.isArabic);
      _price.text = (product.sellingPrice / 100).toStringAsFixed(2);
    });
  }

  Future<void> _add(Product product, {double quantity = 1, int? price}) async {
    if (_busy) return;
    final modifiers = await selectProductModifiers(context, product);
    if (!mounted || modifiers == null || _busy) return;
    final line = CartLine(
      product: product,
      modifiers: modifiers,
      quantity: quantity,
      unitPriceOverride: price,
    );
    final index = _lines.indexWhere(
      (entry) =>
          entry.lineId == line.lineId && entry.unitPriceOverride == price,
    );
    setState(() {
      _resetEntry();
      if (index < 0) {
        _lines.add(line);
      } else {
        _lines[index] = _lines[index].copyWith(
          quantity: _lines[index].quantity + quantity,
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
        _resetEntry();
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
                      if (mounted) {
                        messenger.showSnackBar(
                          SnackBar(
                            content: Text(
                              '${result.reference} • ZATCA ${result.zatcaStatus}',
                            ),
                          ),
                        );
                      }
                    } catch (error) {
                      if (mounted) {
                        messenger.showSnackBar(
                          SnackBar(content: Text('$error')),
                        );
                      }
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
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$error')));
      }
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

    final customerField = _buildCustomerField(store, customer);

    return PagePad(
      child: LayoutBuilder(
        builder: (context, bounds) {
          if (bounds.maxWidth >= 880 && bounds.maxHeight >= 450) {
            return _workspace(draft, customerField, products, canEditPrice);
          }
          return _compactWorkspace(
            store,
            draft,
            customerField,
            products,
            canEditPrice,
          );
        },
      ),
    );
  }

  Future<void> _addCustomer() async {
    final customer = await showCustomerForm(context, ref);
    if (!mounted || customer == null) return;
    setState(() {
      _customer = customer;
      _formRevision++;
    });
  }

  Widget _buildCustomerField(AppState store, Customer? customer) =>
      Autocomplete<Customer>(
        key: ValueKey(_formRevision),
        initialValue: TextEditingValue(text: customer?.preferredName ?? ''),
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
                    ].any((field) => field.toLowerCase().contains(filter)),
              )
              .take(12);
        },
        onSelected: (entry) => setState(() => _customer = entry),
        fieldViewBuilder: (context, controller, focus, submit) => TextField(
          controller: controller,
          focusNode: focus,
          enabled: !_busy,
          onSubmitted: (_) => submit(),
          onChanged: (_) {
            if (_customer != null) setState(() => _customer = null);
          },
          decoration: InputDecoration(
            labelText: context.tr('Select customer'),
            hintText: context.tr('Search by name, phone or business'),
            prefixIcon: Icon(
              customer != null
                  ? Icons.check_circle_rounded
                  : Icons.person_search_outlined,
              color: customer != null ? AppColors.primary : AppColors.muted,
              size: 20,
            ),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (customer != null)
                  IconButton(
                    tooltip: context.tr('Clear'),
                    onPressed: _busy
                        ? null
                        : () {
                            controller.clear();
                            setState(() => _customer = null);
                          },
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                IconButton(
                  tooltip: context.tr('Add customer'),
                  onPressed: _busy ? null : _addCustomer,
                  icon: const Icon(Icons.person_add_alt_1_outlined, size: 20),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _compactWorkspace(
    AppState store,
    AppState draft,
    Widget customerField,
    List<Product> products,
    bool canEditPrice,
  ) {
    final query = _query.trim().toLowerCase();
    final customer = draft.customer;
    return ListView(
      children: [
        PageTitle(
          'Create quotation',
          subtitle: 'Add products and select a customer to prepare a quote.',
          action: OutlinedButton.icon(
            onPressed: _busy ? null : () => context.push('/quotations'),
            icon: const Icon(Icons.list_alt_outlined, size: 18),
            label: const Text('Quotation list'),
          ),
        ),
        const SizedBox(height: 14),
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              customerField,
              if (customer != null && customer.phone.trim().isNotEmpty) ...[
                const SizedBox(height: 8),
                _CustomerPill(customer: customer),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: ValueKey('compact-search-$_formRevision'),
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
                  prefixIcon: const Icon(Icons.search_rounded),
                ),
              ),
              if (query.isNotEmpty && products.isEmpty)
                const EmptyState('No matching products'),
              if (products.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final product in products)
                  _ProductQuickRow(
                    product: product,
                    selected: false,
                    disabled: _busy,
                    onTap: () => _add(product),
                    onQuickAdd: () => _add(product),
                  ),
              ],
              const Divider(height: 24),
              if (_lines.isEmpty)
                const _QuotationEmptyState()
              else ...[
                for (var index = 0; index < _lines.length; index++)
                  _lineTile(index, canEditPrice: canEditPrice),
                const SizedBox(height: 6),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton.icon(
                    onPressed: _busy ? null : () => setState(_lines.clear),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.danger,
                    ),
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('Clear quotation'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        Surface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _TotalsPanel(draft: draft),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _busy || _lines.isEmpty || customer == null
                    ? null
                    : () => _save(draft),
                icon: _busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.request_quote_outlined, size: 19),
                label: const Text('Review and save quotation'),
              ),
              const SizedBox(height: 8),
              Text(
                context.tr('You can record an advance before saving.'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _workspace(
    AppState draft,
    Widget customerField,
    List<Product> matches,
    bool canEditPrice,
  ) {
    final selected = _selected;
    final suggestions = _query.trim().isEmpty
        ? draft.products.where((p) => p.active).take(40).toList()
        : matches;

    void add() {
      final product = selected ?? (matches.length == 1 ? matches.first : null);
      if (product == null) return;
      final qty = double.tryParse(_quantity.text);
      final amount = selected == null || !canEditPrice
          ? product.sellingPrice / 100
          : double.tryParse(_price.text);
      if (qty == null ||
          !qty.isFinite ||
          qty <= 0 ||
          amount == null ||
          !amount.isFinite ||
          amount < 0 ||
          amount > 999999999 ||
          qty > 999999) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Enter a valid quantity and unit price.'),
          ),
        );
        return;
      }
      final price = (amount * 100).round();
      _add(
        product,
        quantity: qty,
        price: price == product.sellingPrice ? null : price,
      );
      _searchFocus.requestFocus();
    }

    final canAddItem = !_busy && (selected != null || matches.length == 1);
    final canSave = !_busy && _lines.isNotEmpty && draft.customer != null;
    final hasEntryInput =
        selected != null || _query.isNotEmpty || _quantity.text != '1';
    final priceEditable = !_busy && selected != null && canEditPrice;

    Widget tableCell(Widget child, int flex) =>
        Expanded(flex: flex, child: child);

    Widget tableRow(List<Widget> values) => Row(
      children: [
        for (final (i, value) in values.indexed)
          tableCell(value, const [5, 30, 10, 17, 15, 16, 7][i]),
      ],
    );

    Widget colHeader(String label, {TextAlign align = TextAlign.start}) => Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      style: const TextStyle(
        color: AppColors.muted,
        fontWeight: FontWeight.w700,
        fontSize: 11.5,
        letterSpacing: 0.2,
      ),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Main Quotation Builder Card
        Expanded(
          child: Surface(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top Header Bar
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 14, 18, 14),
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: Color(0xFFE8ECEA)),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: .1),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: const Icon(
                          Icons.request_quote_outlined,
                          color: AppColors.primary,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    'Create quotation',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge
                                        ?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.3,
                                        ),
                                  ),
                                ),
                                if (_lines.isNotEmpty) ...[
                                  const SizedBox(width: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.primary.withValues(
                                        alpha: .1,
                                      ),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      '${_lines.length}',
                                      style: const TextStyle(
                                        color: AppColors.primary,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 1),
                            Text(
                              context.tr(
                                'Add products and select a customer to prepare a quote.',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(width: 280, child: customerField),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => context.push('/quotations'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.ink,
                          side: const BorderSide(color: Color(0xFFD5DFDC)),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 14,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                        ),
                        icon: const Icon(Icons.list_alt_outlined, size: 18),
                        label: const Text('Quotation list'),
                      ),
                    ],
                  ),
                ),

                // Product Entry Bar
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 12, 18, 12),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF7FAF9),
                    border: Border(
                      bottom: BorderSide(color: Color(0xFFE8ECEA)),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 5,
                        child: TextField(
                          controller: _search,
                          focusNode: _searchFocus,
                          enabled: !_busy,
                          decoration: InputDecoration(
                            labelText: context.tr('Search product'),
                            hintText: context.tr(
                              'Search name, SKU or barcode',
                            ),
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 20,
                            ),
                            isDense: true,
                          ),
                          onChanged: (value) => setState(() {
                            _query = value;
                            _selected = null;
                            _price.clear();
                            _showSaved = false;
                          }),
                          onSubmitted: (_) {
                            final code = _query.trim().toLowerCase();
                            final exact = code.isEmpty
                                ? null
                                : draft.products
                                      .where(
                                        (p) =>
                                            p.active &&
                                            (p.sku.toLowerCase() == code ||
                                                p.barcode.toLowerCase() ==
                                                    code),
                                      )
                                      .firstOrNull;
                            if (exact != null) {
                              _select(exact);
                            } else {
                              add();
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 96,
                        child: TextField(
                          controller: _quantity,
                          enabled: !_busy,
                          textAlign: TextAlign.center,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: context.tr('Qty'),
                            isDense: true,
                          ),
                          onSubmitted: (_) => add(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 136,
                        child: TextField(
                          controller: _price,
                          enabled: priceEditable,
                          textAlign: TextAlign.end,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: context.tr('Unit price'),
                            hintText: '0.00',
                            suffixText: 'SAR',
                            isDense: true,
                            filled: true,
                            fillColor: priceEditable
                                ? Colors.white
                                : const Color(0xFFF0F4F2),
                            disabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(AppRadius.sm),
                              borderSide: const BorderSide(
                                color: Color(0xFFE1E8E5),
                              ),
                            ),
                          ),
                          onSubmitted: (_) => add(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: canAddItem ? add : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFFE4EAE7),
                          disabledForegroundColor: AppColors.muted,
                          minimumSize: const Size(116, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                        ),
                        icon: const Icon(Icons.add_rounded, size: 19),
                        label: const Text('Add item'),
                      ),
                      if (hasEntryInput) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: context.tr('Clear'),
                          onPressed: _busy ? null : () => setState(_resetEntry),
                          style: IconButton.styleFrom(
                            foregroundColor: AppColors.muted,
                          ),
                          icon: const Icon(Icons.close_rounded, size: 19),
                        ),
                      ],
                    ],
                  ),
                ),

                // Table Column Header
                Container(
                  color: const Color(0xFFF4F7F6),
                  padding: const EdgeInsets.symmetric(
                    vertical: 10,
                    horizontal: 20,
                  ),
                  child: tableRow([
                    colHeader('#'),
                    colHeader('Item name'),
                    colHeader('Unit'),
                    colHeader('Qty', align: TextAlign.center),
                    colHeader('Price', align: TextAlign.end),
                    colHeader('Total', align: TextAlign.end),
                    const SizedBox.shrink(),
                  ]),
                ),
                const Divider(height: 1),

                // Line Items Body
                Expanded(
                  child: _lines.isEmpty
                      ? const _QuotationEmptyState()
                      : ListView.builder(
                          itemCount: _lines.length,
                          itemBuilder: (context, index) {
                            final line = _lines[index];
                            final priceWidget = RiyalAmount(
                              line.unitPrice,
                              textAlign: TextAlign.end,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            );
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: index.isOdd
                                    ? const Color(0xFFFAFCFB)
                                    : Colors.white,
                                border: const Border(
                                  bottom: BorderSide(color: Color(0xFFEDF1EF)),
                                ),
                              ),
                              child: tableRow([
                                Text(
                                  '${index + 1}',
                                  style: const TextStyle(
                                    color: AppColors.muted,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12.5,
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 10,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        line.product.displayName(
                                          context.isArabic,
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13.5,
                                          color: AppColors.ink,
                                        ),
                                      ),
                                      if (line.modifiers.isNotEmpty)
                                        Text(
                                          line.modifiers
                                              .map((m) => m.name)
                                              .join(', '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: AppColors.muted,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF1F5F3),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      line.product.unit.isEmpty
                                          ? '—'
                                          : line.product.unit,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        color: AppColors.muted,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                                Center(
                                  child: Container(
                                    height: 32,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF4F7F6),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: const Color(0xFFE1E8E5),
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _stepperButton(index, -1),
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 32,
                                          ),
                                          child: Text(
                                            line.quantity.toStringAsFixed(
                                              line.quantity % 1 == 0 ? 0 : 2,
                                            ),
                                            textAlign: TextAlign.center,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                        _stepperButton(index, 1),
                                      ],
                                    ),
                                  ),
                                ),
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: canEditPrice
                                      ? InkWell(
                                          onTap: _busy
                                              ? null
                                              : () => _editPrice(line),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFF4F7F6),
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              border: Border.all(
                                                color: const Color(0xFFE1E8E5),
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Flexible(child: priceWidget),
                                                const SizedBox(width: 4),
                                                const Icon(
                                                  Icons.edit_outlined,
                                                  size: 13,
                                                  color: AppColors.primary,
                                                ),
                                              ],
                                            ),
                                          ),
                                        )
                                      : priceWidget,
                                ),
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: RiyalAmount(
                                    line.total,
                                    textAlign: TextAlign.end,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13.5,
                                      color: AppColors.ink,
                                    ),
                                  ),
                                ),
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: IconButton(
                                    tooltip: context.tr('Remove'),
                                    onPressed: _busy
                                        ? null
                                        : () => setState(
                                            () => _lines.removeAt(index),
                                          ),
                                    style: IconButton.styleFrom(
                                      foregroundColor: AppColors.muted,
                                      hoverColor: AppColors.danger.withValues(
                                        alpha: .08,
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.delete_outline_rounded,
                                      size: 19,
                                    ),
                                  ),
                                ),
                              ]),
                            );
                          },
                        ),
                ),

                // Footer Action Bar
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
                  decoration: const BoxDecoration(
                    color: Color(0xFFFAFCFB),
                    border: Border(top: BorderSide(color: Color(0xFFE8ECEA))),
                    borderRadius: BorderRadius.vertical(
                      bottom: Radius.circular(AppRadius.md),
                    ),
                  ),
                  child: Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: _busy || _lines.isEmpty
                            ? null
                            : () => setState(_lines.clear),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.danger,
                          side: BorderSide(
                            color: _lines.isEmpty
                                ? const Color(0xFFE3E8E6)
                                : AppColors.danger.withValues(alpha: .35),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 13,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                        ),
                        icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                        label: const Text('Clear cart'),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: _lines.isNotEmpty && draft.customer == null
                            ? Row(
                                children: [
                                  const Icon(
                                    Icons.info_outline_rounded,
                                    size: 16,
                                    color: AppColors.accent,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      context.tr('Select customer'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.muted,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : const SizedBox.shrink(),
                      ),
                      const SizedBox(width: 12),
                      FilledButton.icon(
                        onPressed: canSave ? () => _save(draft) : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFFE4EAE7),
                          disabledForegroundColor: AppColors.muted,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 14,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.sm),
                          ),
                        ),
                        icon: _busy
                            ? const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.check_circle_outline_rounded,
                                size: 19,
                              ),
                        label: const Text('Create quotation'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 14),

        // Right Sidebar: Catalog / Saved Quotations + Totals
        SizedBox(
          width: 316,
          child: Surface(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Pill Segmented Switcher
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F3),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Row(
                      children: [
                        _SidebarTab(
                          label: 'Products',
                          icon: Icons.inventory_2_outlined,
                          selected: !_showSaved,
                          onTap: () => setState(() => _showSaved = false),
                        ),
                        _SidebarTab(
                          label: 'Quotations',
                          icon: Icons.request_quote_outlined,
                          selected: _showSaved,
                          onTap: () => setState(() => _showSaved = true),
                        ),
                      ],
                    ),
                  ),
                ),

                // List Body
                Expanded(
                  child: _showSaved
                      ? _savedQuotationsList()
                      : suggestions.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(20),
                            child: Text(
                              'No matching products',
                              style: TextStyle(color: AppColors.muted),
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
                          itemCount: suggestions.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 6),
                          itemBuilder: (context, index) {
                            final product = suggestions[index];
                            return _ProductQuickRow(
                              product: product,
                              selected: selected?.id == product.id,
                              disabled: _busy,
                              onTap: () => _select(product),
                              onQuickAdd: () => _add(product),
                            );
                          },
                        ),
                ),

                // Elevated Totals Summary Footer
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                  decoration: const BoxDecoration(
                    color: Color(0xFFF7FAF9),
                    border: Border(top: BorderSide(color: Color(0xFFE5EAE8))),
                    borderRadius: BorderRadius.vertical(
                      bottom: Radius.circular(AppRadius.md),
                    ),
                  ),
                  child: _TotalsPanel(draft: draft),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _savedQuotationsList() => ref
      .watch(quotationsProvider)
      .when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => Center(
          child: TextButton.icon(
            onPressed: () => ref.invalidate(quotationsProvider),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Retry'),
          ),
        ),
        data: (sales) => sales.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Text(
                    'No saved quotations',
                    style: TextStyle(color: AppColors.muted),
                  ),
                ),
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
                itemCount: sales.length,
                separatorBuilder: (_, __) => const SizedBox(height: 6),
                itemBuilder: (context, index) {
                  final sale = sales[index];
                  final dateText = context.isArabic
                      ? MaterialLocalizations.of(
                          context,
                        ).formatMediumDate(sale.createdAt)
                      : DateFormat('dd MMM yyyy').format(sale.createdAt);
                  return InkWell(
                    onTap: _busy ? null : () => context.push('/quotations'),
                    borderRadius: BorderRadius.circular(11),
                    child: Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(color: const Color(0xFFE6ECE9)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  sale.invoiceNo.trim().isEmpty
                                      ? '#${sale.serverId ?? sale.localId}'
                                      : sale.invoiceNo.trim(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13,
                                    color: AppColors.ink,
                                  ),
                                ),
                              ),
                              RiyalAmount(
                                sale.total,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                  color: AppColors.primary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  sale.customer.preferredName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                dateText,
                                style: const TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      );

  Widget _stepperButton(int index, int delta) => SizedBox(
    width: 28,
    height: 30,
    child: IconButton(
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 28, height: 30),
      tooltip: context.tr(delta > 0 ? 'Increase quantity' : 'Decrease quantity'),
      onPressed: _busy
          ? null
          : () => setState(() {
              final line = _lines[index];
              final quantity = line.quantity + delta;
              if (quantity <= 0) {
                _lines.removeAt(index);
              } else {
                _lines[index] = line.copyWith(quantity: quantity);
              }
            }),
      icon: Icon(
        delta > 0 ? Icons.add_rounded : Icons.remove_rounded,
        size: 16,
        color: AppColors.ink,
      ),
    ),
  );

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
        '${line.quantity.toStringAsFixed(line.quantity % 1 == 0 ? 0 : 2)} × ${money(line.unitPriceIncludingTax)}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFAFCFB),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: const Color(0xFFE6ECE9)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  line.product.displayName(context.isArabic),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                if (!canEditPrice)
                  Text(
                    price,
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                    ),
                  )
                else
                  InkWell(
                    onTap: _busy ? null : () => _editPrice(line),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          price,
                          style: const TextStyle(
                            color: AppColors.primary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.edit_outlined,
                          size: 13,
                          color: AppColors.primary,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          RiyalAmount(
            line.total,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
          ),
          const SizedBox(width: 8),
          Container(
            height: 30,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFE1E8E5)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _stepperButton(index, -1),
                _stepperButton(index, 1),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarTab extends StatelessWidget {
  const _SidebarTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Expanded(
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: Color(0x1210231F),
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 15,
              color: selected ? AppColors.primary : AppColors.muted,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  color: selected ? AppColors.primary : AppColors.muted,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _ProductQuickRow extends StatelessWidget {
  const _ProductQuickRow({
    required this.product,
    required this.selected,
    required this.disabled,
    required this.onTap,
    required this.onQuickAdd,
  });

  final Product product;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;
  final VoidCallback onQuickAdd;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: disabled ? null : onTap,
    borderRadius: BorderRadius.circular(11),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.fromLTRB(11, 9, 8, 9),
      decoration: BoxDecoration(
        color: selected ? const Color(0xFFEDF7F4) : Colors.white,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: selected ? AppColors.primary : const Color(0xFFE6ECE9),
          width: selected ? 1.3 : 1,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.displayName(context.isArabic),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12.8,
                    color: selected ? AppColors.primaryDark : AppColors.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    RiyalAmount(
                      product.sellingPrice,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                        color: AppColors.primary,
                      ),
                    ),
                    if (product.unit.trim().isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '/ ${product.unit}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Material(
            color: AppColors.primary.withValues(alpha: selected ? .16 : .08),
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              onTap: disabled ? null : onQuickAdd,
              borderRadius: BorderRadius.circular(8),
              child: const SizedBox(
                width: 30,
                height: 30,
                child: Icon(
                  Icons.add_rounded,
                  size: 18,
                  color: AppColors.primary,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _TotalsPanel extends StatelessWidget {
  const _TotalsPanel({required this.draft});

  final AppState draft;

  @override
  Widget build(BuildContext context) {
    final subtotal = draft.cartTotal - draft.cartTax;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _row('Subtotal', subtotal),
        const SizedBox(height: 5),
        _row('VAT', draft.cartTax),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFEAF4F0),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFCBE3DA)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Quotation total',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: AppColors.primaryDark,
                  ),
                ),
              ),
              RiyalAmount(
                draft.cartTotal,
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _row('Amount received', 0, subtle: true),
        const SizedBox(height: 4),
        _row('Balance after advance', draft.cartTotal, subtle: true),
      ],
    );
  }

  Widget _row(String label, int value, {bool subtle = false}) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            color: subtle ? AppColors.muted : AppColors.ink,
            fontSize: subtle ? 12 : 13,
            fontWeight: subtle ? FontWeight.w500 : FontWeight.w600,
          ),
        ),
      ),
      RiyalAmount(
        value,
        style: TextStyle(
          color: subtle ? AppColors.muted : AppColors.ink,
          fontSize: subtle ? 12 : 13,
          fontWeight: subtle ? FontWeight.w600 : FontWeight.w700,
        ),
      ),
    ],
  );
}

class _QuotationEmptyState extends StatelessWidget {
  const _QuotationEmptyState();

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: .08),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.request_quote_outlined,
              size: 28,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Add products to start a quotation.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Search name, SKU or barcode',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.muted, fontSize: 12.5),
          ),
        ],
      ),
    ),
  );
}

class _CustomerPill extends StatelessWidget {
  const _CustomerPill({required this.customer});

  final Customer customer;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    decoration: BoxDecoration(
      color: const Color(0xFFEDF7F4),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: const Color(0xFFCDE3DB)),
    ),
    child: Row(
      children: [
        const Icon(Icons.phone_outlined, size: 14, color: AppColors.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            customer.phone,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.primaryDark,
            ),
          ),
        ),
      ],
    ),
  );
}
