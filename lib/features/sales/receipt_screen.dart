import 'package:flutter/material.dart' hide Text;
import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/money.dart';
import '../../shared/models/entities.dart';
import '../../shared/widgets/ui.dart';
import '../../shared/widgets/document_preview_actions.dart';
import '../store/app_store.dart';
import '../zatca/presentation/zatca_screen.dart';
import '../invoice_layouts/presentation/invoice_layout_controller.dart';
import '../printers/application/printer_controller.dart';

class ReceiptScreen extends ConsumerStatefulWidget {
  const ReceiptScreen({super.key});

  @override
  ConsumerState<ReceiptScreen> createState() => _ReceiptScreenState();
}

class _ReceiptScreenState extends ConsumerState<ReceiptScreen> {
  bool _printing = false;

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(appStoreProvider);
    final sale = store.lastSale;
    if (sale == null)
      return Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () => context.go('/pos'),
            child: Text(context.tr('Start a sale')),
          ),
        ),
      );
    String itemQuantity(CartLine line) {
      final unit =
          line.sellingUnit ??
          store.units
              .where((unit) => unit.id == line.recordedSubUnitId)
              .firstOrNull;
      final multiplier = unit?.baseUnitMultiplier;
      if (unit == null ||
          multiplier == null ||
          !multiplier.isFinite ||
          multiplier <= 0) {
        return formatQuantity(line.quantity);
      }
      final quantity = line.sellingUnit == null
          ? line.quantity / multiplier
          : line.quantity;
      return '${formatQuantity(quantity)} ${unit.name}';
    }

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                children: [
                  const CircleAvatar(
                    radius: 36,
                    backgroundColor: Color(0xFFDDEFEA),
                    child: Icon(
                      Icons.check_rounded,
                      size: 42,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    sale.syncStatus == SyncStatus.pending
                        ? 'Offline sale saved'
                        : context.tr('Sale complete'),
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    sale.syncStatus == SyncStatus.pending
                        ? '${sale.invoiceNo} • Waiting to synchronize'
                        : '${sale.invoiceNo} • Saved to EazyERP',
                    style: const TextStyle(color: AppColors.muted),
                  ),
                  const SizedBox(height: 22),
                  Surface(
                    child: Column(
                      children: [
                        Text(
                          (ref
                                      .watch(appStoreProvider)
                                      .business
                                      ?.displayName(context.isArabic) ??
                                  '')
                              .toUpperCase(),
                          style: const TextStyle(
                            fontWeight: FontWeight.w900,
                            letterSpacing: 2,
                          ),
                        ),
                        Text(
                          context.tr('Thank you for shopping with us'),
                          style: const TextStyle(color: AppColors.muted),
                        ),
                        const Divider(height: 28),
                        Row(
                          children: [
                            Text(sale.customer.name),
                            const Spacer(),
                            Text(sale.paymentMethod.toUpperCase()),
                          ],
                        ),
                        const SizedBox(height: 12),
                        for (final line in sale.items)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${itemQuantity(line)} × ${line.product.displayName(context.isArabic)}',
                                  ),
                                ),
                                RiyalAmount(line.total),
                              ],
                            ),
                          ),
                        const Divider(height: 28),
                        _row(
                          context,
                          'Subtotal',
                          sale.items.fold(0, (v, e) => v + e.subtotal),
                        ),
                        _row(context, 'Tax', sale.tax),
                        _row(context, 'Discount', -sale.discount),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Text(
                              'TOTAL',
                              style: TextStyle(fontWeight: FontWeight.w900),
                            ),
                            const Spacer(),
                            RiyalAmount(
                              sale.total,
                              style: const TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 24,
                                color: AppColors.primary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        StatusBadge(
                          sale.syncStatus == SyncStatus.pending
                              ? 'Provisional • Pending sync'
                              : sale.zatcaStatus == 'success'
                              ? 'Synchronized • ZATCA accepted'
                              : 'Synchronized',
                          color: sale.syncStatus == SyncStatus.pending
                              ? const Color(0xFFB7791F)
                              : AppColors.primary,
                        ),
                        if (sale.syncStatus == SyncStatus.pending) ...[
                          const SizedBox(height: 10),
                          const Text(
                            'This is a provisional offline receipt, not a final ZATCA invoice. The official invoice number and ZATCA documents become available after synchronization.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 11,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _printing
                              ? null
                              : () => _previewSale(sale),
                          icon: const Icon(Icons.preview_outlined),
                          label: Text(context.tr('Preview')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _printing ? null : () => _printSale(sale),
                          icon: _printing
                              ? const SizedBox.square(
                                  dimension: 17,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.print_outlined),
                          label: Text(context.tr('Print')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () =>
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Sharing adapter is ready for Phase 2.',
                                  ),
                                ),
                              ),
                          icon: const Icon(Icons.share_outlined),
                          label: Text(context.tr('Share')),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  FilledButton(
                    onPressed: () => context.go('/pos'),
                    child: SizedBox(
                      width: double.infinity,
                      child: Center(child: Text(context.tr('Start new sale'))),
                    ),
                  ),
                  if (sale.serverId != null) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            showZatcaInvoiceDialog(context, ref, sale),
                        icon: const Icon(Icons.verified_user_outlined),
                        label: Text(
                          context.tr('ZATCA invoice status & documents'),
                        ),
                      ),
                    ),
                  ],
                  TextButton(
                    onPressed: () => context.go('/sales'),
                    child: Text(context.tr('View sales history')),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _printSale(Sale sale) async {
    if (_printing) return;
    final isArabic = context.isArabic;
    final businessName =
        ref.read(appStoreProvider).business?.displayName(isArabic) ??
        'Eazy POS';
    setState(() => _printing = true);
    final printerState = ref.read(printerControllerProvider);
    Object? failure;
    try {
      await ref
          .read(invoiceLayoutControllerProvider.notifier)
          .printSale(
            sale: sale,
            businessName: businessName,
            settings: printerState.settings,
            printers: printerState.selectedPrinters,
            arabic: isArabic,
          );
    } catch (error) {
      failure = error;
    } finally {
      if (mounted) setState(() => _printing = false);
    }
    if (failure != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${context.tr('Print failed')}: $failure')),
      );
    }
  }

  Future<void> _previewSale(Sale sale) async {
    if (_printing) return;
    final isArabic = context.isArabic;
    final businessName =
        ref.read(appStoreProvider).business?.displayName(isArabic) ??
        'Eazy POS';
    setState(() => _printing = true);
    Object? failure;
    try {
      final file = await ref
          .read(invoiceLayoutControllerProvider.notifier)
          .salePdf(
            sale: sale,
            businessName: businessName,
            settings: ref.read(printerControllerProvider).settings,
            arabic: isArabic,
          );
      if (!mounted) return;
      setState(() => _printing = false);
      await showDocumentPreviewPrintAction(
        context,
        title: sale.invoiceNo,
        bytes: file.bytes,
        onPrint: () => _printSale(sale),
      );
    } catch (error) {
      failure = error;
    } finally {
      if (mounted) setState(() => _printing = false);
    }
    if (failure != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${context.tr('Preview failed')}: $failure')),
      );
    }
  }

  Widget _row(BuildContext context, String label, int value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        Text(context.tr(label), style: const TextStyle(color: AppColors.muted)),
        const Spacer(),
        RiyalAmount(value),
      ],
    ),
  );
}
