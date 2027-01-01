import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:printing/printing.dart';

import '../../../apis/api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/document_preview_actions.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../../shared/widgets/ui.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../home/module_screens.dart' show PagePad;
import '../../invoice_layouts/domain/invoice_layout_entities.dart';
import '../../invoice_layouts/presentation/invoice_layout_controller.dart';
import '../../printers/application/printer_controller.dart';
import '../../printers/application/printer_document_service.dart';
import '../../settings/application/pos_operating_mode_controller.dart';
import 'quotation_edit_dialog.dart';

final quotationsProvider = FutureProvider.autoDispose<List<Sale>>(
  (ref) => ref.read(backendControllerProvider.notifier).loadQuotations(),
);

enum _ValidityFilter { all, active, expired }

class QuotationsScreen extends ConsumerStatefulWidget {
  const QuotationsScreen({super.key});

  @override
  ConsumerState<QuotationsScreen> createState() => _QuotationsScreenState();
}

class _QuotationsScreenState extends ConsumerState<QuotationsScreen> {
  final searchController = TextEditingController();
  String query = '';
  String? preparingId;
  _ValidityFilter _filter = _ValidityFilter.all;

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  bool _isExpired(Sale sale) {
    final raw = sale.quotationValidityDate.trim();
    if (raw.isEmpty) return false;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return false;
    final today = DateUtils.dateOnly(DateTime.now());
    return DateUtils.dateOnly(parsed).isBefore(today);
  }

  @override
  Widget build(BuildContext context) {
    final result = ref.watch(quotationsProvider);
    ref.watch(posRoleAccessProvider);
    final compact = MediaQuery.sizeOf(context).width < 840;
    return PagePad(
      child: RefreshIndicator(
        onRefresh: () => ref.refresh(quotationsProvider.future),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            PageTitle(
              'Quotations',
              subtitle: 'View, print and share saved customer quotations.',
              action: Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  IconButton.outlined(
                    tooltip: context.tr('Refresh quotations'),
                    onPressed: result.isLoading
                        ? null
                        : () => ref.invalidate(quotationsProvider),
                    style: IconButton.styleFrom(
                      side: const BorderSide(color: Color(0xFFD5DFDC)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                      ),
                    ),
                    icon: result.isLoading
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 20),
                  ),
                  FilledButton.icon(
                    onPressed: () => context.push('/quotations/new'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 13,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                      ),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 19),
                    label: const Text('Create quotation'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            result.when(
              loading: () => const _LoadingQuotations(),
              error: (error, _) => _QuotationError(
                message: error is ApiException && error.statusCode == 403
                    ? context.tr(
                        'Access denied. Ask your administrator to check your quotation viewing permission and location access.',
                      )
                    : error.toString(),
                onRetry: () => ref.invalidate(quotationsProvider),
              ),
              data: (all) {
                final normalized = query.trim().toLowerCase();
                final quotations =
                    all.where((sale) {
                      if (_filter == _ValidityFilter.expired &&
                          !_isExpired(sale)) {
                        return false;
                      }
                      if (_filter == _ValidityFilter.active &&
                          _isExpired(sale)) {
                        return false;
                      }
                      if (normalized.isEmpty) return true;
                      return sale.invoiceNo.toLowerCase().contains(
                            normalized,
                          ) ||
                          sale.customer.name.toLowerCase().contains(
                            normalized,
                          ) ||
                          sale.customer.phone.toLowerCase().contains(
                            normalized,
                          ) ||
                          sale.vehicleNumber.toLowerCase().contains(
                            normalized,
                          ) ||
                          sale.quotationAttention.toLowerCase().contains(
                            normalized,
                          );
                    }).toList()..sort(
                      (left, right) =>
                          right.createdAt.compareTo(left.createdAt),
                    );
                final total = all.fold<int>(
                  0,
                  (sum, quotation) => sum + quotation.total,
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _Summary(quotations: all, total: total),
                    const SizedBox(height: 14),
                    Surface(
                      padding: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Search & Filter Toolbar
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: const BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: Color(0xFFE8ECEA)),
                              ),
                            ),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final stack = constraints.maxWidth < 680;
                                final searchBox = TextField(
                                  controller: searchController,
                                  onChanged: (value) =>
                                      setState(() => query = value),
                                  decoration: InputDecoration(
                                    hintText: context.tr(
                                      'Search quotation, customer, phone or vehicle',
                                    ),
                                    prefixIcon: const Icon(
                                      Icons.search_rounded,
                                      size: 20,
                                    ),
                                    isDense: true,
                                    suffixIcon: query.isEmpty
                                        ? null
                                        : IconButton(
                                            tooltip: context.tr('Clear search'),
                                            onPressed: () {
                                              searchController.clear();
                                              setState(() => query = '');
                                            },
                                            icon: const Icon(
                                              Icons.close_rounded,
                                              size: 18,
                                            ),
                                          ),
                                  ),
                                );
                                final filters = Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    _FilterChip(
                                      label: 'All',
                                      count: all.length,
                                      selected: _filter == _ValidityFilter.all,
                                      onTap: () => setState(
                                        () => _filter = _ValidityFilter.all,
                                      ),
                                    ),
                                    _FilterChip(
                                      label: 'Active',
                                      count: all
                                          .where((s) => !_isExpired(s))
                                          .length,
                                      selected:
                                          _filter == _ValidityFilter.active,
                                      onTap: () => setState(
                                        () => _filter = _ValidityFilter.active,
                                      ),
                                    ),
                                    _FilterChip(
                                      label: 'Expired',
                                      count: all.where(_isExpired).length,
                                      selected:
                                          _filter == _ValidityFilter.expired,
                                      onTap: () => setState(
                                        () => _filter = _ValidityFilter.expired,
                                      ),
                                    ),
                                  ],
                                );
                                if (stack) {
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      searchBox,
                                      const SizedBox(height: 10),
                                      filters,
                                    ],
                                  );
                                }
                                return Row(
                                  children: [
                                    Expanded(child: searchBox),
                                    const SizedBox(width: 14),
                                    filters,
                                  ],
                                );
                              },
                            ),
                          ),

                          // Table or Mobile Cards
                          if (quotations.isEmpty)
                            EmptyState(
                              query.isEmpty && _filter == _ValidityFilter.all
                                  ? 'No quotations have been saved yet.'
                                  : 'No quotations match your search.',
                            )
                          else if (compact)
                            Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                children: quotations.map(_mobileCard).toList(),
                              ),
                            )
                          else
                            _table(quotations),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _table(List<Sale> quotations) {
    Widget cell(Widget child, int flex) => Expanded(flex: flex, child: child);
    Widget row(List<Widget> values) => Row(
      children: [
        for (final (i, value) in values.indexed)
          cell(value, const [16, 22, 12, 13, 13, 9, 15][i]),
      ],
    );
    Widget header(String label, {TextAlign align = TextAlign.start}) => Text(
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: const Color(0xFFF4F7F6),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          child: row([
            header('Quotation'),
            header('Customer'),
            header('Date'),
            header('Valid until'),
            header('Amount', align: TextAlign.end),
            header('Status', align: TextAlign.center),
            header('Actions', align: TextAlign.end),
          ]),
        ),
        const Divider(height: 1),
        for (var i = 0; i < quotations.length; i++)
          _tableRow(quotations[i], i, row),
      ],
    );
  }

  Widget _tableRow(
    Sale sale,
    int index,
    Widget Function(List<Widget>) rowBuilder,
  ) {
    final busy = preparingId == sale.localId;
    final expired = _isExpired(sale);
    return InkWell(
      onTap: () => _showDetails(sale),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          color: index.isOdd ? const Color(0xFFFAFCFB) : Colors.white,
          border: const Border(bottom: BorderSide(color: Color(0xFFEDF1EF))),
        ),
        child: rowBuilder([
          // Quotation #
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F3),
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: const Color(0xFFE3EAE7)),
              ),
              child: Text(
                _quotationNumber(sale),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                  color: AppColors.ink,
                ),
              ),
            ),
          ),
          // Customer
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  sale.customer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: AppColors.ink,
                  ),
                ),
                if (sale.customer.phone.trim().isNotEmpty)
                  Text(
                    sale.customer.phone,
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
          // Date
          Text(
            _date(context, sale.createdAt),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: AppColors.ink),
          ),
          // Valid until
          Row(
            children: [
              if (sale.quotationValidityDate.trim().isNotEmpty)
                Container(
                  width: 7,
                  height: 7,
                  margin: const EdgeInsetsDirectional.only(end: 6),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: expired ? AppColors.danger : AppColors.primary,
                  ),
                ),
              Expanded(
                child: Text(
                  _displayDate(context, sale.quotationValidityDate),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: expired ? AppColors.danger : AppColors.ink,
                    fontWeight: expired ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
          // Amount
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 10),
            child: RiyalAmount(
              sale.total,
              textAlign: TextAlign.end,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13.5,
                color: AppColors.ink,
              ),
            ),
          ),
          // Status
          Center(
            child: StatusBadge(
              expired ? 'Expired' : 'Draft',
              color: expired ? AppColors.danger : AppColors.primary,
            ),
          ),
          // Actions
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: _Actions(
              busy: busy,
              onView: () => _showDetails(sale),
              onEdit: () => _edit(sale),
              onPreview: () => _preview(sale),
              onPrint: () => _print(sale),
              onDownload: () => _export(sale, share: false),
              onShare: () => _export(sale, share: true),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _mobileCard(Sale sale) {
    final busy = preparingId == sale.localId;
    final expired = _isExpired(sale);
    return InkWell(
      onTap: () => _showDetails(sale),
      borderRadius: BorderRadius.circular(13),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xFFE3E9E6)),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F5F3),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(
                    _quotationNumber(sale),
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                const Spacer(),
                StatusBadge(
                  expired ? 'Expired' : 'Draft',
                  color: expired ? AppColors.danger : AppColors.primary,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              sale.customer.name,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            if (sale.customer.phone.trim().isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                sale.customer.phone,
                style: const TextStyle(color: AppColors.muted, fontSize: 12),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF7FAF9),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: _SmallValue(
                      label: 'Date',
                      value: _date(context, sale.createdAt),
                    ),
                  ),
                  Expanded(
                    child: _SmallValue(
                      label: 'Valid until',
                      value: _displayDate(context, sale.quotationValidityDate),
                      highlightDanger: expired,
                    ),
                  ),
                  RiyalAmount(
                    sale.total,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 14.5,
                      color: AppColors.primary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _Actions(
                busy: busy,
                onView: () => _showDetails(sale),
                onEdit: () => _edit(sale),
                onPreview: () => _preview(sale),
                onPrint: () => _print(sale),
                onDownload: () => _export(sale, share: false),
                onShare: () => _export(sale, share: true),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(Sale sale) async {
    final access = ref.read(posRoleAccessProvider).asData?.value.access;
    final reason = switch (access) {
      _ when sale.serverId?.isNotEmpty != true || sale.status != 'draft' =>
        'Only saved draft quotations can be edited.',
      null => 'Quotation permissions are unavailable. Refresh and try again.',
      _ when !access.allowsLocation(sale.locationId) =>
        'Your account does not have access to edit at this quotation’s location.',
      _
          when !access.allows('quotation.update') &&
              !access.allows('sell.update') =>
        'Ask your administrator for Quotation Update or Sell Update permission.',
      _ => null,
    };
    if (reason != null) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Edit quotation'),
          content: Text(reason),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      );
      return;
    }
    final updated = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => QuotationEditDialog(
        quotation: sale,
        canEditPrice:
            access?.allows('edit_product_price_from_pos_screen') ?? false,
      ),
    );
    if (mounted && updated == true) ref.invalidate(quotationsProvider);
  }

  Future<void> _showDetails(Sale sale) => showDialog<void>(
    context: context,
    builder: (dialogContext) => _QuotationDetails(
      sale: sale,
      expired: _isExpired(sale),
      onEdit: () {
        Navigator.pop(dialogContext);
        _edit(sale);
      },
      onPreview: () {
        Navigator.pop(dialogContext);
        _preview(sale);
      },
      onPrint: () {
        Navigator.pop(dialogContext);
        _print(sale);
      },
      onDownload: () => _export(sale, share: false),
      onShare: () => _export(sale, share: true),
    ),
  );

  Sale? _cachedQuotation;
  ErpInvoicePdf? _cachedPdf;

  Future<ErpInvoicePdf> _pdf(Sale sale) async {
    final cached = _cachedPdf;
    if (identical(_cachedQuotation, sale) && cached != null) return cached;
    final file = await ref
        .read(invoiceLayoutControllerProvider.notifier)
        .quotationPdf(sale.serverId ?? '');
    _cachedQuotation = sale;
    _cachedPdf = file;
    return file;
  }

  Future<void> _preview(Sale sale) async {
    if (preparingId != null) return;
    setState(() => preparingId = sale.localId);
    try {
      final file = await _pdf(sale);
      if (!mounted) return;
      await showDocumentPreviewPrintAction(
        context,
        title: _quotationNumber(sale),
        bytes: file.bytes,
        onPrint: () => _printBytes(file.bytes, file.fileName),
      );
    } catch (error) {
      _showFailure('Unable to preview quotation', error);
    } finally {
      if (mounted) setState(() => preparingId = null);
    }
  }

  Future<void> _print(Sale sale) async {
    if (preparingId != null) return;
    setState(() => preparingId = sale.localId);
    try {
      final file = await _pdf(sale);
      await _printBytes(file.bytes, file.fileName);
    } catch (error) {
      _showFailure('Unable to print quotation', error);
    } finally {
      if (mounted) setState(() => preparingId = null);
    }
  }

  Future<void> _printBytes(Uint8List bytes, String name) async {
    final printers = ref.read(printerControllerProvider).selectedPrinters;
    await PrinterDocumentService.printPdfBytes(
      bytes,
      name: name,
      printers: printers,
    );
  }

  Future<void> _export(Sale sale, {required bool share}) async {
    if (preparingId != null) return;
    final saveDialogTitle = context.tr('Save quotation PDF');
    setState(() => preparingId = sale.localId);
    try {
      final file = await _pdf(sale);
      final number = _quotationNumber(
        sale,
      ).replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '-');
      final filename = 'quotation-$number.pdf';
      if (share) {
        await Printing.sharePdf(bytes: file.bytes, filename: filename);
      } else {
        await FilePicker.platform.saveFile(
          dialogTitle: saveDialogTitle,
          fileName: filename,
          type: FileType.custom,
          allowedExtensions: const ['pdf'],
          bytes: file.bytes,
        );
      }
    } catch (error) {
      _showFailure('Unable to prepare quotation PDF', error);
    } finally {
      if (mounted) setState(() => preparingId = null);
    }
  }

  void _showFailure(String message, Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          error is ApiException && error.statusCode == 403
              ? context.tr(
                  'Access denied. Ask your administrator to check your quotation viewing, location, and Print Invoice permissions.',
                )
              : '${context.tr(message)}: $error',
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(20),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: selected ? AppColors.primary : const Color(0xFFF3F6F5),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: selected ? AppColors.primary : const Color(0xFFE1E8E5),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: selected ? Colors.white : AppColors.ink,
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: selected
                  ? Colors.white.withValues(alpha: .22)
                  : Colors.white,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: selected ? Colors.white : AppColors.muted,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Summary extends StatelessWidget {
  const _Summary({required this.quotations, required this.total});
  final List<Sale> quotations;
  final int total;

  @override
  Widget build(BuildContext context) {
    final valueText = context.isArabic
        ? NumberFormat.currency(
            locale: 'ar',
            symbol: 'ر.س.',
            decimalDigits: 2,
          ).format(total / 100)
        : money(total);
    final customerCount =
        '${quotations.map((item) => item.customer.id).toSet().length}';
    return LayoutBuilder(
      builder: (context, constraints) {
        final cards = [
          MetricCard(
            label: 'Saved quotations',
            value: '${quotations.length}',
            icon: Icons.request_quote_outlined,
          ),
          MetricCard(
            label: 'Quotation value',
            value: valueText,
            icon: Icons.payments_outlined,
            tint: const Color(0xFF2E6B8A),
          ),
          MetricCard(
            label: 'Customers',
            value: customerCount,
            icon: Icons.people_outline,
            tint: const Color(0xFFB36B2C),
          ),
        ];
        if (constraints.maxWidth < 680) {
          return Column(
            children: [
              Row(
                children: [
                  Expanded(child: cards[0]),
                  const SizedBox(width: 10),
                  Expanded(child: cards[2]),
                ],
              ),
              const SizedBox(height: 10),
              cards[1],
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: cards[0]),
            const SizedBox(width: 12),
            Expanded(child: cards[1]),
            const SizedBox(width: 12),
            Expanded(child: cards[2]),
          ],
        );
      },
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.busy,
    required this.onView,
    required this.onEdit,
    required this.onPreview,
    required this.onPrint,
    required this.onDownload,
    required this.onShare,
  });
  final bool busy;
  final VoidCallback onEdit;
  final VoidCallback onView, onPreview, onPrint, onDownload, onShare;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (busy)
        const Padding(
          padding: EdgeInsets.all(10),
          child: SizedBox.square(
            dimension: 17,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        )
      else ...[
        IconButton(
          tooltip: context.tr('View details'),
          visualDensity: VisualDensity.compact,
          onPressed: onView,
          icon: const Icon(
            Icons.visibility_outlined,
            size: 19,
            color: AppColors.ink,
          ),
        ),
        IconButton(
          tooltip: context.tr('Preview'),
          visualDensity: VisualDensity.compact,
          onPressed: onPreview,
          icon: const Icon(
            Icons.picture_as_pdf_outlined,
            size: 19,
            color: AppColors.primary,
          ),
        ),
        IconButton(
          tooltip: context.tr('Print'),
          visualDensity: VisualDensity.compact,
          onPressed: onPrint,
          icon: const Icon(
            Icons.print_outlined,
            size: 19,
            color: AppColors.ink,
          ),
        ),
        PopupMenuButton<String>(
          tooltip: context.tr('More actions'),
          icon: const Icon(
            Icons.more_vert_rounded,
            size: 19,
            color: AppColors.muted,
          ),
          onSelected: (value) => switch (value) {
            'edit' => onEdit(),
            'download' => onDownload(),
            _ => onShare(),
          },
          itemBuilder: (_) => [
            const PopupMenuItem(
              value: 'edit',
              child: Row(
                children: [
                  Icon(Icons.edit_outlined, size: 18),
                  SizedBox(width: 10),
                  Text('Edit quotation'),
                ],
              ),
            ),
            const PopupMenuItem(
              value: 'download',
              child: Row(
                children: [
                  Icon(Icons.download_outlined, size: 18),
                  SizedBox(width: 10),
                  Text('Download PDF'),
                ],
              ),
            ),
            const PopupMenuItem(
              value: 'share',
              child: Row(
                children: [
                  Icon(Icons.share_outlined, size: 18),
                  SizedBox(width: 10),
                  Text('Share PDF'),
                ],
              ),
            ),
          ],
        ),
      ],
    ],
  );
}

class _QuotationDetails extends StatelessWidget {
  const _QuotationDetails({
    required this.sale,
    required this.expired,
    required this.onEdit,
    required this.onPreview,
    required this.onPrint,
    required this.onDownload,
    required this.onShare,
  });
  final Sale sale;
  final bool expired;
  final VoidCallback onEdit, onPreview, onPrint, onDownload, onShare;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(20),
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 780, maxHeight: 800),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(22, 18, 12, 16),
            decoration: const BoxDecoration(
              color: Color(0xFFF7FAF9),
              borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
              border: Border(bottom: BorderSide(color: Color(0xFFE5EAE8))),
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
                  child: const Icon(
                    Icons.request_quote_outlined,
                    color: AppColors.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _quotationNumber(sale),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sale.customer.phone.trim().isEmpty
                            ? sale.customer.name
                            : '${sale.customer.name} • ${sale.customer.phone}',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
                StatusBadge(
                  expired ? 'Expired' : 'Draft',
                  color: expired ? AppColors.danger : AppColors.primary,
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: context.tr('Close'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),

          // Body
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Metadata Tiles
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      _DetailTile(
                        icon: Icons.calendar_today_outlined,
                        label: 'Created',
                        value: _date(context, sale.createdAt),
                      ),
                      _DetailTile(
                        icon: Icons.event_available_outlined,
                        label: 'Valid until',
                        value: _displayDate(
                          context,
                          sale.quotationValidityDate,
                        ),
                        danger: expired,
                      ),
                      if (sale.quotationDeliveryDate.isNotEmpty)
                        _DetailTile(
                          icon: Icons.local_shipping_outlined,
                          label: 'Delivery date',
                          value: _displayDate(
                            context,
                            sale.quotationDeliveryDate,
                          ),
                        ),
                      if (sale.quotationAttention.isNotEmpty)
                        _DetailTile(
                          icon: Icons.person_outline,
                          label: 'Attention',
                          value: sale.quotationAttention,
                        ),
                      if (sale.vehicleNumber.isNotEmpty)
                        _DetailTile(
                          icon: Icons.directions_car_outlined,
                          label: 'Vehicle number',
                          value: sale.vehicleNumber,
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Items Table
                  Row(
                    children: [
                      Text(
                        context.tr('Items'),
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F3),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          '${sale.items.length}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: AppColors.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: const Color(0xFFE5EAE8)),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        Container(
                          color: const Color(0xFFF4F7F6),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 9,
                          ),
                          child: const Row(
                            children: [
                              Expanded(
                                flex: 5,
                                child: Text(
                                  'Item name',
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: Text(
                                  'Qty',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  'Price',
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                              Expanded(
                                flex: 3,
                                child: Text(
                                  'Total',
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        for (var i = 0; i < sale.items.length; i++) ...[
                          const Divider(height: 1),
                          Builder(
                            builder: (context) {
                              final line = sale.items[i];
                              final unitPrice =
                                  line.saleUnitPriceIncTax ?? line.unitPrice;
                              final lineTotal = (unitPrice * line.quantity)
                                  .round();
                              return Container(
                                color: i.isOdd
                                    ? const Color(0xFFFAFCFB)
                                    : Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      flex: 5,
                                      child: Text(
                                        line.product.name,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        line.quantity.toStringAsFixed(
                                          line.quantity % 1 == 0 ? 0 : 2,
                                        ),
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      child: RiyalAmount(
                                        unitPrice,
                                        textAlign: TextAlign.end,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          color: AppColors.muted,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 3,
                                      child: RiyalAmount(
                                        lineTotal,
                                        textAlign: TextAlign.end,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Total Highlight Card
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 13,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEAF4F0),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFCBE3DA)),
                    ),
                    child: Row(
                      children: [
                        Text(
                          context.tr('Quotation total'),
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: AppColors.primaryDark,
                              ),
                        ),
                        const Spacer(),
                        RiyalAmount(
                          sale.total,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                fontWeight: FontWeight.w900,
                                color: AppColors.primary,
                              ),
                        ),
                      ],
                    ),
                  ),

                  if (sale.quotationTerms.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAF9),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFE5EAE8)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr('Terms'),
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            sale.quotationTerms,
                            style: const TextStyle(fontSize: 13, height: 1.45),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // Footer
          Container(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
            decoration: const BoxDecoration(
              color: Color(0xFFFAFCFB),
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(18)),
              border: Border(top: BorderSide(color: Color(0xFFE5EAE8))),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: onEdit,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('Edit quotation'),
                    ),
                    TextButton.icon(
                      onPressed: onDownload,
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: const Text('Download'),
                    ),
                    TextButton.icon(
                      onPressed: onShare,
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: const Text('Share'),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: onPrint,
                      icon: const Icon(Icons.print_outlined, size: 18),
                      label: const Text('Print'),
                    ),
                    FilledButton.icon(
                      onPressed: onPreview,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      label: const Text('Preview'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _DetailTile extends StatelessWidget {
  const _DetailTile({
    required this.icon,
    required this.label,
    required this.value,
    this.danger = false,
  });

  final IconData icon;
  final String label, value;
  final bool danger;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 165),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: danger ? const Color(0xFFFDF3F3) : const Color(0xFFF7FAF9),
      borderRadius: BorderRadius.circular(10),
      border: Border.all(
        color: danger ? const Color(0xFFF0CACA) : const Color(0xFFE5EAE8),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: 16,
          color: danger ? AppColors.danger : AppColors.primary,
        ),
        const SizedBox(width: 9),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr(label),
              style: const TextStyle(
                color: AppColors.muted,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: danger ? AppColors.danger : AppColors.ink,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _SmallValue extends StatelessWidget {
  const _SmallValue({
    required this.label,
    required this.value,
    this.highlightDanger = false,
  });
  final String label, value;
  final bool highlightDanger;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        context.tr(label),
        style: const TextStyle(color: AppColors.muted, fontSize: 11),
      ),
      Text(
        value,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 12.5,
          color: highlightDanger ? AppColors.danger : AppColors.ink,
        ),
      ),
    ],
  );
}

class _LoadingQuotations extends StatelessWidget {
  const _LoadingQuotations();
  @override
  Widget build(BuildContext context) => const Surface(
    child: SizedBox(
      height: 260,
      child: Center(child: CircularProgressIndicator()),
    ),
  );
}

class _QuotationError extends StatelessWidget {
  const _QuotationError({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Surface(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
      child: Column(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: AppColors.danger.withValues(alpha: .08),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.cloud_off_outlined,
              size: 28,
              color: AppColors.danger,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            context.tr('Unable to load quotations'),
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
          ),
          const SizedBox(height: 5),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.muted),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Try again'),
          ),
        ],
      ),
    ),
  );
}

String _quotationNumber(Sale sale) => sale.invoiceNo.trim().isEmpty
    ? 'Quotation #${sale.serverId ?? sale.localId}'
    : sale.invoiceNo.trim();

String _date(BuildContext context, DateTime value) => context.isArabic
    ? MaterialLocalizations.of(context).formatMediumDate(value)
    : DateFormat('dd MMM yyyy').format(value);

String _displayDate(BuildContext context, String value) {
  if (value.trim().isEmpty) return '—';
  final parsed = DateTime.tryParse(value);
  return parsed == null ? value : _date(context, parsed);
}
