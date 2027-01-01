import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';

import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../../shared/widgets/ui.dart';
import '../../home/module_screens.dart' show PagePad;
import '../../printers/application/barcode_labels.dart';
import '../../printers/application/printer_controller.dart';
import '../../printers/domain/printer_settings.dart';
import '../../store/app_store.dart';

class BarcodePrintingScreen extends ConsumerStatefulWidget {
  const BarcodePrintingScreen({super.key});

  @override
  ConsumerState<BarcodePrintingScreen> createState() =>
      _BarcodePrintingScreenState();
}

class _BarcodePrintingScreenState extends ConsumerState<BarcodePrintingScreen> {
  String query = '';
  String? selectedId;
  String? size;
  bool sheet = false;
  bool busy = false;
  DateTime? manufactured;
  DateTime? expiry;
  bool? showPrintDate;
  final batch = TextEditingController();
  final copies = TextEditingController(text: '1');

  @override
  void dispose() {
    copies.dispose();
    batch.dispose();
    super.dispose();
  }

  void selectProduct(String id) {
    if (selectedId == id) return;
    setState(() {
      selectedId = id;
      manufactured = null;
      expiry = null;
      batch.clear();
    });
  }

  Widget dateField(
    String label,
    DateTime? value,
    ValueChanged<DateTime?> update,
  ) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(label),
      subtitle: Text(
        value == null
            ? context.tr('Optional')
            : MaterialLocalizations.of(context).formatMediumDate(value),
      ),
      trailing: value == null
          ? const Icon(Icons.calendar_today_outlined, size: 18)
          : IconButton(
              tooltip: context.tr('Clear'),
              onPressed: () => setState(() => update(null)),
              icon: const Icon(Icons.clear),
            ),
      onTap: () async {
        final picked = await showDatePicker(
          context: context,
          initialDate: value ?? DateTime.now(),
          firstDate: DateTime(1900),
          lastDate: DateTime(2200),
        );
        if (mounted && picked != null) setState(() => update(picked));
      },
    );
  }

  Future<void> preview(
    Product product,
    PrinterSettings settings,
    String paper,
    String store,
  ) async {
    final count = int.tryParse(copies.text);
    if (count == null || count < 1 || count > 500) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter between 1 and 500 copies.')),
      );
      return;
    }
    setState(() => busy = true);
    try {
      final bytes = await buildBarcodeLabels(
        settings: settings,
        size: paper,
        name: product.displayName(context.isArabic),
        code: product.barcode.trim(),
        price: product.sellingPrice,
        store: store,
        copies: count,
        sheet: sheet,
        manufactured: manufactured,
        expiry: expiry,
        batch: batch.text,
        showPrintDate: showPrintDate,
        type: product.editDetails?.barcodeType ?? 'C128',
      );
      if (!mounted) return;
      final format = sheet ? PdfPageFormat.a4 : barcodeFormat(paper);
      final print = await showDialog<bool>(
        context: context,
        builder: (dialog) => Dialog(
          child: SizedBox(
            width: 720,
            height: 680,
            child: Column(
              children: [
                ListTile(
                  title: Text(
                    '$paper · $count × ${product.displayName(context.isArabic)}',
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(dialog),
                  ),
                ),
                Expanded(
                  child: PdfPreview(
                    initialPageFormat: format,
                    build: (_) => bytes,
                    canChangePageFormat: false,
                    canChangeOrientation: false,
                    canDebug: false,
                    allowSharing: false,
                    useActions: false,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: FilledButton.icon(
                    icon: const Icon(Icons.print_outlined),
                    label: const Text('Print labels'),
                    onPressed: () => Navigator.pop(dialog, true),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      if (print == true && mounted) {
        await Printing.layoutPdf(
          name: 'Barcode labels',
          format: format,
          dynamicLayout: false,
          onLayout: (_) async => bytes,
        );
      }
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${context.tr("Could not prepare barcode labels")} · $error',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(appStoreProvider);
    final settings = ref.watch(printerControllerProvider).settings;
    final saved = settings.paperSizes['barcode'];
    final paper =
        size ??
        (barcodePaperSizes.containsKey(saved)
            ? saved!
            : barcodePaperSizes.keys.first);
    final selected = store.products
        .where((p) => p.id == selectedId)
        .firstOrNull;
    final needle = query.trim().toLowerCase();
    final results = store.products
        .where(
          (p) =>
              p.active &&
              [
                p.name,
                p.nameAr,
                p.nameEn,
                p.sku,
                p.barcode,
              ].any((v) => v.toLowerCase().contains(needle)),
        )
        .take(100)
        .toList();
    final products = Surface(
      child: Column(
        children: [
          TextField(
            decoration: InputDecoration(
              labelText: context.tr('Search name, SKU or barcode'),
              prefixIcon: const Icon(Icons.search),
            ),
            onChanged: (value) => setState(() => query = value),
            onSubmitted: (value) {
              final exact = results
                  .where(
                    (p) => p.barcode == value.trim() || p.sku == value.trim(),
                  )
                  .firstOrNull;
              if (exact != null) selectProduct(exact.id);
            },
          ),
          const SizedBox(height: 8),
          Expanded(
            child: results.isEmpty
                ? const Center(child: Text('No matching products'))
                : ListView.builder(
                    itemCount: results.length,
                    itemBuilder: (_, i) {
                      final product = results[i];
                      return ListTile(
                        selected: product.id == selectedId,
                        leading: const Icon(Icons.qr_code_2_outlined),
                        title: Text(
                          product.displayName(context.isArabic),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(product.barcode),
                        trailing: RiyalAmount(product.sellingPrice),
                        onTap: () => selectProduct(product.id),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
    final options = Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (selected != null) ...[
            Text(
              selected.displayName(context.isArabic),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(selected.barcode),
            const SizedBox(height: 12),
          ],
          DropdownButtonFormField<String>(
            initialValue: paper,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.tr('Label size')),
            items: [
              for (final value in barcodePaperSizes.keys)
                DropdownMenuItem(value: value, child: Text(value)),
            ],
            onChanged: (value) => setState(() => size = value),
          ),
          const SizedBox(height: 12),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Roll')),
              ButtonSegment(value: true, label: Text('A4 sheet')),
            ],
            selected: {sheet},
            onSelectionChanged: (value) => setState(() => sheet = value.first),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: copies,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: context.tr('Copies'),
              helperText: '1–500',
            ),
          ),
          const SizedBox(height: 12),
          dateField(
            'Manufacturing date',
            manufactured,
            (value) => manufactured = value,
          ),
          dateField('Expiry date', expiry, (value) => expiry = value),
          if (manufactured != null &&
              expiry != null &&
              expiry!.isBefore(manufactured!))
            Text(
              'Expiry cannot precede manufacturing.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          TextField(
            controller: batch,
            maxLength: 32,
            decoration: InputDecoration(
              labelText: context.tr('Batch number'),
              hintText: context.tr('Optional'),
              counterText: '',
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Print date'),
            value: showPrintDate ?? settings.showDate,
            onChanged: (value) => setState(() => showPrintDate = value),
          ),
          FilledButton.icon(
            onPressed:
                busy ||
                    selected == null ||
                    selected.barcode.trim().isEmpty ||
                    (manufactured != null &&
                        expiry != null &&
                        expiry!.isBefore(manufactured!))
                ? null
                : () => preview(
                    selected,
                    settings,
                    paper,
                    store.business?.name ?? '',
                  ),
            icon: const Icon(Icons.preview_outlined),
            label: const Text('Preview labels'),
          ),
          if (selected != null && selected.barcode.trim().isEmpty)
            const Text('Missing barcode'),
        ],
      ),
    );
    return PagePad(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const PageTitle('Barcode printing'),
          const SizedBox(height: 12),
          Expanded(
            child: LayoutBuilder(
              builder: (_, bounds) {
                if (bounds.maxWidth >= 740) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: products),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 330,
                        child: SingleChildScrollView(child: options),
                      ),
                    ],
                  );
                }
                return ListView(
                  children: [
                    SizedBox(height: 300, child: products),
                    const SizedBox(height: 12),
                    options,
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
