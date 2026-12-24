import 'print_diagnostics_screen.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import '../../../apis/api.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/desktop_pdf_preview.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/ui.dart';
import '../../invoice_layouts/domain/invoice_layout_entities.dart';
import '../../invoice_layouts/application/offline_template_catalog.dart';
import '../../invoice_layouts/presentation/invoice_layout_controller.dart';
import '../../kitchen/presentation/kitchen_settings_panel.dart';
import '../../offline_pos/presentation/offline_pos_controller.dart';
import '../../store/app_store.dart';
import '../application/printer_controller.dart';
import '../application/printer_document_service.dart';
import '../domain/printer_settings.dart';

class PrinterSettingsScreen extends ConsumerWidget {
  const PrinterSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(printerControllerProvider);
    final layoutState = ref.watch(invoiceLayoutControllerProvider);
    final controller = ref.read(printerControllerProvider.notifier);
    final layoutController = ref.read(invoiceLayoutControllerProvider.notifier);
    final appState = ref.watch(appStoreProvider);
    final locations = appState.locations;
    final previewTransactionId = _latestFinalizedTransactionId(appState.sales);
    final settings = state.settings;
    return Scaffold(
      body: SafeArea(
        child: state.loading
            ? Center(
                child: state.message == null
                    ? const CircularProgressIndicator()
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(state.message!),
                        TextButton(onPressed: controller.load, child: const Text('Retry')),
                        if (controller.canRecover)
                          OutlinedButton(
                            onPressed: controller.recover,
                            child: const Text('Open with defaults (keep original settings)'),
                          ),
                      ]),
              )
            : LayoutBuilder(
                builder: (context, constraints) => ListView(
                  padding: EdgeInsets.all(constraints.maxWidth < 600 ? 16 : 24),
                  children: [
                    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
                      Card(child: ListTile(
                        leading: const Icon(Icons.timer_outlined),
                        title: const Text('Print diagnostics'),
                        subtitle: const Text('Review and share recent print timings'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PrintDiagnosticsScreen())),
                      )),
                    _Header(
                      onPreview: () async {
                        try {
                          if (settings.section == PrinterSection.billing) {
                            final selected =
                                layoutState.asData?.value?.selectedLayout;
                            if (selected == null) {
                              throw const ApiException(
                                'Select an ERP layout before previewing.',
                              );
                            }
                            final offlineFile = await layoutController
                                .previewOfflineLayout(selected);
                            if (offlineFile != null) {
                              await PrinterDocumentService.previewPdfBytes(
                                offlineFile.bytes,
                                name: offlineFile.fileName,
                                format:
                                    PrinterDocumentService.formatForPaperMetadata(
                                      selected.paperFormat,
                                      selected.paperWidthMm,
                                    ),
                              );
                              return;
                            }
                            if (previewTransactionId == null) {
                              await PrinterDocumentService.previewSample(
                                settings,
                              );
                              return;
                            }
                            final file = await layoutController.preview(
                              selected.id,
                              transactionId: previewTransactionId,
                            );
                            await PrinterDocumentService.previewPdfBytes(
                              file.bytes,
                              name: file.fileName,
                            );
                          } else {
                            await PrinterDocumentService.previewSample(
                              settings,
                            );
                          }
                        } catch (error) {
                          if (context.mounted) {
                            _message(context, 'Preview failed: $error');
                          }
                        }
                      },
                      onTest: () async {
                        try {
                          if (settings.section == PrinterSection.billing) {
                            final catalog = layoutState.asData?.value;
                            final selected = catalog?.selectedLayout;
                            if (selected == null) {
                              throw const ApiException(
                                'Select an ERP invoice layout before previewing.',
                              );
                            }
                            if (previewTransactionId == null) {
                              await PrinterDocumentService.printSampleTo(
                                settings,
                                printers: state.selectedPrinters,
                              );
                              return;
                            }
                            final file = await layoutController.preview(
                              selected.id,
                              transactionId: previewTransactionId,
                            );
                            await PrinterDocumentService.printPdfBytes(
                              file.bytes,
                              name: file.fileName,
                              printers: state.selectedPrinters,
                            );
                            return;
                          }
                          await PrinterDocumentService.printSampleTo(
                            settings,
                            printers: state.selectedPrinters,
                          );
                        } catch (error) {
                          if (context.mounted)
                            _message(context, 'Print failed: $error');
                        }
                      },
                      onReload: controller.load,
                      onClear: controller.clearDefaults,
                    ),
                    const SizedBox(height: 18),
                    _SectionTabs(
                      settings: settings,
                      onChanged: controller.update,
                    ),
                    const SizedBox(height: 14),
                    if (settings.section == PrinterSection.billing)
                      _AudienceTabs(
                        settings: settings,
                        onChanged: controller.update,
                      ),
                    if (settings.section == PrinterSection.billing)
                      const SizedBox(height: 14),
                    if (settings.section == PrinterSection.billing) ...[
                      _ErpInvoiceLayoutsPanel(
                        state: layoutState,
                        locations: locations,
                        onLocationChanged: layoutController.selectLocation,
                        onDocumentTypeChanged:
                            layoutController.selectDocumentType,
                        onRefresh: layoutController.refresh,
                        onPreview: (layout) async {
                          await _showErpInvoicePreview(
                            context,
                            layout: layout,
                            load: () async {
                              final offlineFile = await layoutController
                                  .previewOfflineLayout(layout);
                              if (offlineFile != null) return offlineFile;
                              if (previewTransactionId == null) {
                                throw const ApiException(
                                  'This ERP layout has no offline preview. Synchronize a sale or choose a bundled offline template.',
                                );
                              }
                              return layoutController.preview(
                                layout.id,
                                transactionId: previewTransactionId,
                              );
                            },
                          );
                        },
                        onAssign: (layout) async {
                          try {
                            await layoutController.assign(layout.id);
                            final templates =
                                Map<String, String>.from(settings.templates)
                                  ..['billing-retail'] = PrinterTemplate.erp
                                  ..['billing-business'] = PrinterTemplate.erp;
                            await controller.update(
                              settings.copyWith(templates: templates),
                            );
                            if (context.mounted) {
                              _message(
                                context,
                                '${layout.name} is now the default ERP invoice layout.',
                              );
                            }
                          } catch (error) {
                            if (context.mounted) {
                              _message(context, error.toString());
                            }
                          }
                        },
                      ),
                      const SizedBox(height: 14),
                      const _InvoiceDesignsPanel(key: ValueKey('offline-layouts')),
                      const SizedBox(height: 14),
                      _InvoicePrintRoutesPanel(
                        catalog: layoutState.asData?.value,
                        settings: settings,
                        printers: state.printers,
                        onChanged: controller.update,
                        onTest: (route) async {
                          try {
                            if (!route.isConfigured) {
                              throw const ApiException(
                                'Select an ERP layout and physical printer first.',
                              );
                            }
                            if (previewTransactionId == null) {
                              final format =
                                  PrinterDocumentService.formatForPaperMetadata(
                                    route.paperFormat,
                                    route.paperWidthMm,
                                  );
                              final bytes = await PrinterDocumentService.sample(
                                settings,
                                format,
                              );
                              await PrinterDocumentService.printPdfBytes(
                                bytes,
                                name: 'Eazy POS offline test.pdf',
                                printer: Printer(
                                  url: route.printerUrl,
                                  name: route.printerName,
                                ),
                                format: format,
                                fitThermalPrintableWidth: route.paperFormat
                                    .startsWith('thermal_'),
                              );
                              return;
                            }
                            final file = await layoutController.preview(
                              route.layoutId,
                              transactionId: previewTransactionId,
                            );
                            await PrinterDocumentService.printPdfBytes(
                              file.bytes,
                              name: file.fileName,
                              printer: Printer(
                                url: route.printerUrl,
                                name: route.printerName,
                              ),
                              format:
                                  PrinterDocumentService.formatForPaperMetadata(
                                    route.paperFormat,
                                    route.paperWidthMm,
                                  ),
                              fitThermalPrintableWidth: route.paperFormat
                                  .startsWith('thermal_'),
                            );
                          } catch (error) {
                            if (context.mounted) {
                              _message(context, 'Test print failed: $error');
                            }
                          }
                        },
                      ),
                      const SizedBox(height: 14),
                      _DocumentSettings(
                        settings: settings,
                        onChanged: (updated) async {
                          await controller.update(updated);
                          if (context.mounted) await layoutController.selectBillingFallback();
                        },
                        billingFallback: true,
                      ),
                    ] else if (settings.section == PrinterSection.kitchen)
                      KitchenSettingsPanel(locations: locations)
                    else
                      _DocumentSettings(
                        settings: settings,
                        onChanged: controller.update,
                      ),
                    if (settings.section == PrinterSection.barcode) ...[
                      const SizedBox(height: 14),
                      _BarcodeSettings(
                        settings: settings,
                        onChanged: controller.update,
                      ),
                    ],
                    const SizedBox(height: 14),
                    _PrinterList(
                      printers: state.printers,
                      settings: settings,
                      scanning: state.scanning,
                      message: state.message,
                      onScan: controller.scan,
                      onToggle: controller.toggleAdditionalPrinter,
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  static void _message(BuildContext context, String message) =>
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));

  static String? _latestFinalizedTransactionId(List<Sale> sales) {
    Sale? latest;
    for (final sale in sales) {
      if (sale.serverId == null || sale.serverId!.trim().isEmpty) continue;
      if (latest == null || sale.createdAt.isAfter(latest.createdAt)) {
        latest = sale;
      }
    }
    return latest?.serverId;
  }
}

class _ErpInvoiceLayoutsPanel extends StatelessWidget {
  const _ErpInvoiceLayoutsPanel({
    required this.state,
    required this.locations,
    required this.onLocationChanged,
    required this.onDocumentTypeChanged,
    required this.onRefresh,
    required this.onPreview,
    required this.onAssign,
  });

  final AsyncValue<ErpInvoiceLayoutCatalog?> state;
  final List<BusinessLocation> locations;
  final ValueChanged<String> onLocationChanged;
  final ValueChanged<String> onDocumentTypeChanged;
  final VoidCallback onRefresh;
  final Future<void> Function(ErpInvoiceLayout) onPreview;
  final ValueChanged<ErpInvoiceLayout> onAssign;

  @override
  Widget build(BuildContext context) {
    final catalog = state.asData?.value;
    final selected = catalog?.layouts
        .where((layout) => layout.id == catalog.currentLayoutId)
        .firstOrNull;
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const CircleAvatar(
              backgroundColor: Color(0xFFEAF6F2),
              child: Icon(Icons.cloud_done_outlined, color: AppColors.primary),
            ),
            title: Text(
              context.tr('Official invoice layout'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            subtitle: Text(
              selected == null
                  ? context.tr('Managed in EazyERP. This layout and its paper format are used for synchronized sales and reprints at this location.')
                  : '${context.tr('Default')}: ${selected.name}',
              style: const TextStyle(color: AppColors.muted),
            ),
            trailing: IconButton.outlined(
              tooltip: context.tr('Reload ERP layouts'),
              onPressed: state.isLoading ? null : onRefresh,
              icon: const Icon(Icons.refresh),
            ),
          ),
          const SizedBox(height: 16),
          if (locations.isNotEmpty)
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: 380,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey(state.asData?.value?.locationId),
                    initialValue:
                        state.asData?.value?.locationId ?? locations.first.id,
                    decoration: InputDecoration(
                      labelText: context.tr('Business location'),
                    ),
                    items: locations
                        .map(
                          (location) => DropdownMenuItem(
                            value: location.id,
                            child: Tooltip(
                              message: location.name,
                              child: Text(location.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ),
                          ),
                        )
                        .toList(growable: false),
                    onChanged: state.isLoading
                        ? null
                        : (value) {
                            if (value != null) onLocationChanged(value);
                          },
                  ),
                ),
                SizedBox(
                  width: 220,
                  child: DropdownButtonFormField<String>(
                    isExpanded: true,
                    key: ValueKey(state.asData?.value?.documentType),
                    initialValue: state.asData?.value?.documentType ?? 'pos',
                    decoration: InputDecoration(
                      labelText: context.tr('Document type'),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'pos', child: Text('POS sale')),
                      DropdownMenuItem(
                        value: 'direct_sale',
                        child: Text('Direct sale'),
                      ),
                    ],
                    onChanged: state.isLoading
                        ? null
                        : (value) {
                            if (value != null) onDocumentTypeChanged(value);
                          },
                  ),
                ),
              ],
            ),
          const SizedBox(height: 14),
          ExpansionTile(
            key: const ValueKey('erp-layouts-toggle'),
            tilePadding: EdgeInsets.zero,
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text(Localizations.localeOf(context).languageCode == 'ar'
                ? 'عرض قوالب الفواتير'
                : 'Browse invoice layouts'),
            children: [
              state.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (error, _) => Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF2F2),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFF1C7C7)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.cloud_off_outlined, color: Color(0xFFC94B4B)),
                      const SizedBox(width: 10),
                      Expanded(child: Text(error.toString())),
                      TextButton(onPressed: onRefresh, child: const Text('Retry')),
                    ],
                  ),
                ),
                data: (catalog) {
                  if (catalog == null || catalog.layouts.isEmpty) {
                    return const EmptyState(
                      'No ERP invoice layouts are available for this location.',
                    );
                  }
                  return LayoutBuilder(
                    builder: (_, constraints) {
                      final columns = constraints.maxWidth >= 980
                          ? 3
                          : constraints.maxWidth >= 640
                          ? 2
                          : 1;
                      final width =
                          (constraints.maxWidth - (columns - 1) * 12) / columns;
                      return Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: catalog.layouts
                            .map(
                              (layout) => SizedBox(
                                width: width,
                                child: _ErpLayoutCard(
                                  layout: layout,
                                  selected: layout.id == catalog.currentLayoutId,
                                  onPreview: () => onPreview(layout),
                                  onAssign: () => onAssign(layout),
                                ),
                              ),
                            )
                            .toList(growable: false),
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InvoicePrintRoutesPanel extends StatelessWidget {
  const _InvoicePrintRoutesPanel({
    required this.catalog,
    required this.settings,
    required this.printers,
    required this.onChanged,
    required this.onTest,
  });

  final ErpInvoiceLayoutCatalog? catalog;
  final PrinterSettings settings;
  final List<Printer> printers;
  final ValueChanged<PrinterSettings> onChanged;
  final Future<void> Function(InvoicePrintRoute) onTest;

  @override
  Widget build(BuildContext context) {
    final value = catalog;
    if (value == null) return const SizedBox.shrink();
    const formatOrder = ['a4', 'thermal_80mm', 'thermal_58mm'];
    final savedRoutes = {
      for (final route in settings.invoicePrintRoutes.values)
        if (route.locationId == value.locationId &&
            route.documentType == value.documentType)
          route.paperFormat: route,
    };
    final formats = {...formatOrder, ...savedRoutes.keys}
        .where(
          (format) =>
              savedRoutes.containsKey(format) ||
              value.layouts.any((layout) => layout.paperFormat == format),
        )
        .toList(growable: false);
    if (formats.isEmpty) return const SizedBox.shrink();

    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const CircleAvatar(
                backgroundColor: Color(0xFFEAF6F2),
                child: Icon(Icons.alt_route_rounded, color: AppColors.primary),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Automatic invoice routing',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      'Map each ERP paper format to its physical printer. Enable A4, thermal, or both.',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 1000
                  ? formats.length.clamp(1, 3)
                  : constraints.maxWidth >= 650
                  ? 2
                  : 1;
              final width =
                  (constraints.maxWidth - ((columns - 1) * 12)) / columns;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: formats
                    .map((format) {
                      final layouts = value.layouts
                          .where((layout) => layout.paperFormat == format)
                          .toList(growable: false);
                      final existing = savedRoutes[format];
                      final route =
                          existing ??
                          InvoicePrintRoute(
                            locationId: value.locationId,
                            documentType: value.documentType,
                            paperFormat: format,
                            enabled: false,
                            paperWidthMm: layouts.first.paperWidthMm,
                          );
                      return SizedBox(
                        width: width,
                        child: _InvoicePrintRouteCard(
                          route: route,
                          layouts: layouts,
                          printers: printers,
                          onTest: onTest,
                          onChanged: (updated) {
                            final routes = Map<String, InvoicePrintRoute>.from(
                              settings.invoicePrintRoutes,
                            )..[updated.key] = updated;
                            onChanged(
                              settings.copyWith(invoicePrintRoutes: routes),
                            );
                          },
                        ),
                      );
                    })
                    .toList(growable: false),
              );
            },
          ),
          const SizedBox(height: 12),
          const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 18, color: AppColors.muted),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Printer assignments are stored on this device. ERP layouts remain managed in the web ERP.',
                  style: TextStyle(color: AppColors.muted, fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InvoicePrintRouteCard extends StatelessWidget {
  const _InvoicePrintRouteCard({
    required this.route,
    required this.layouts,
    required this.printers,
    required this.onChanged,
    required this.onTest,
  });

  final InvoicePrintRoute route;
  final List<ErpInvoiceLayout> layouts;
  final List<Printer> printers;
  final ValueChanged<InvoicePrintRoute> onChanged;
  final Future<void> Function(InvoicePrintRoute) onTest;

  String get _title => switch (route.paperFormat) {
    'thermal_80mm' => 'Thermal · 80 mm',
    'thermal_58mm' => 'Thermal · 58 mm',
    _ => 'A4 invoice',
  };

  @override
  Widget build(BuildContext context) {
    final availablePrinters = <String, Printer>{
      for (final printer in printers) printer.url: printer,
      if (route.printerUrl.isNotEmpty &&
          !printers.any((printer) => printer.url == route.printerUrl))
        route.printerUrl: Printer(
          url: route.printerUrl,
          name: route.printerName.isEmpty
              ? route.printerUrl
              : route.printerName,
        ),
    }.values.toList(growable: false);
    final selectedLayout = layouts.any((item) => item.id == route.layoutId)
        ? route.layoutId
        : null;
    final selectedPrinter =
        availablePrinters.any((item) => item.url == route.printerUrl)
        ? route.printerUrl
        : null;
    final layoutUnavailable =
        layouts.isEmpty || (route.layoutId.isNotEmpty && selectedLayout == null);
    final ready = selectedLayout != null && selectedPrinter != null;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: route.enabled ? const Color(0xFFF5FAF8) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: route.enabled
              ? const Color(0xFF9CCEC0)
              : const Color(0xFFDDE5E1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                route.paperFormat == 'a4'
                    ? Icons.description_outlined
                    : Icons.receipt_long_outlined,
                color: AppColors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _title,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              Switch.adaptive(
                value: route.enabled,
                onChanged: layoutUnavailable && !route.enabled
                    ? null
                    : (enabled) => onChanged(route.copyWith(enabled: enabled)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('${route.key}-layout-$selectedLayout'),
            initialValue: selectedLayout,
            decoration: const InputDecoration(labelText: 'ERP layout'),
            items: layouts
                .map(
                  (layout) => DropdownMenuItem(
                    value: layout.id,
                    child: Text(
                      layout.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(growable: false),
            onChanged: (id) {
              if (id == null) return;
              final layout = layouts.firstWhere((item) => item.id == id);
              onChanged(
                route.copyWith(
                  layoutId: layout.id,
                  layoutName: layout.name,
                  paperWidthMm: layout.paperWidthMm,
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('${route.key}-printer-$selectedPrinter'),
            initialValue: selectedPrinter,
            decoration: const InputDecoration(labelText: 'Physical printer'),
            items: availablePrinters
                .map(
                  (printer) => DropdownMenuItem(
                    value: printer.url,
                    child: Text(
                      printer.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(growable: false),
            onChanged: (url) {
              if (url == null) return;
              final printer = availablePrinters.firstWhere(
                (item) => item.url == url,
              );
              onChanged(
                route.copyWith(
                  printerUrl: printer.url,
                  printerName: printer.name,
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(
            initialValue: route.copies,
            decoration: const InputDecoration(labelText: 'Copies'),
            items: const [1, 2, 3]
                .map(
                  (copies) =>
                      DropdownMenuItem(value: copies, child: Text('$copies')),
                )
                .toList(growable: false),
            onChanged: (copies) {
              if (copies != null) onChanged(route.copyWith(copies: copies));
            },
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Icon(
                !route.enabled
                    ? Icons.pause_circle_outline
                    : ready
                    ? Icons.check_circle_outline
                    : Icons.warning_amber_rounded,
                size: 17,
                color: !route.enabled
                    ? AppColors.muted
                    : ready
                    ? AppColors.primary
                    : AppColors.danger,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  layoutUnavailable
                      ? 'ERP layout unavailable'
                      : !route.enabled
                      ? 'Route disabled'
                      : ready
                      ? 'Ready for automatic printing'
                      : 'Select a layout and printer',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: !route.enabled
                        ? AppColors.muted
                        : ready
                        ? AppColors.primary
                        : AppColors.danger,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: ready ? () => onTest(route) : null,
              icon: const Icon(Icons.print_outlined, size: 18),
              label: const Text('Test this route'),
            ),
          ),
        ],
      ),
    );
  }
}

class _InvoiceDesignsPanel extends ConsumerStatefulWidget {
  const _InvoiceDesignsPanel({super.key});

  @override
  ConsumerState<_InvoiceDesignsPanel> createState() =>
      _InvoiceDesignsPanelState();
}

class _InvoiceDesignsPanelState extends ConsumerState<_InvoiceDesignsPanel> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final selectedTemplate = ref.watch(selectedOfflineInvoiceTemplateProvider);
    final layouts = ref.watch(invoiceLayoutControllerProvider);
    final controller = ref.read(invoiceLayoutControllerProvider.notifier);
    final offlineContext = ref
        .watch(offlinePosControllerProvider)
        .value
        ?.context;
    final locationId = offlineContext?.locationId ?? layouts.value?.locationId;
    final locations = ref.watch(
      appStoreProvider.select((store) => store.locations),
    );
    final branchName =
        locations
            .where((location) => location.id == locationId)
            .firstOrNull
            ?.name ??
        locationId;
    final cachedState = locationId == null
        ? null
        : ref.watch(offlineProvisionalLayoutsProvider(locationId));
    final cached = cachedState?.value;
    final selectedTemplateId = cached == null
        ? selectedTemplate.asData?.value
        : cached.$2 ?? (locationId == layouts.value?.locationId
            ? selectedTemplate.asData?.value : null);
    OfflineTemplatePreset? selectedPreset;
    for (final preset in OfflineTemplateCatalog.presets) {
      if (preset.id == selectedTemplateId) {
        selectedPreset = preset;
        break;
      }
    }
    final selectedName = cached?.$1
            .where((layout) => layout.id == cached.$2)
            .firstOrNull
            ?.name ??
        selectedPreset?.name;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, _expanded ? 16 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              key: const ValueKey('invoice-designs-toggle'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE9F5F1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.dashboard_customize_outlined,
                        color: AppColors.primary,
                        size: 21,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Offline invoice templates',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            !_expanded && selectedName != null
                                ? '${context.tr('Default')}: ${context.tr(selectedName)}'
                                : 'All ${OfflineTemplateCatalog.presets.length} bundled templates are available without an internet connection.',
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      color: AppColors.muted,
                    ),
                  ],
                ),
              ),
            ),
            if (locationId != null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Download offline ERP layouts'),
                  onPressed: () async {
                    try {
                      final count = await controller.downloadOfflinePosLayouts(locationId);
                      if (context.mounted) {
                        PrinterSettingsScreen._message(context, '$count ERP layout(s) available offline.');
                      }
                    } catch (error) {
                      if (context.mounted) {
                        PrinterSettingsScreen._message(context, error.toString());
                      }
                    }
                  },
                ),
              ),
            if (cachedState?.asData?.value.$1.isEmpty == true)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No ERP layouts are cached for this location. Prepare offline mode while connected to download them, or choose a bundled template below.',
                ),
              ),
            if (locationId != null && cached != null && cached.$1.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: DropdownButtonFormField<String>(
                  key: ValueKey('offline-erp-$locationId-${cached.$2}'),
                  isExpanded: true,
                  initialValue: cached.$1.any((layout) => layout.id == cached.$2)
                      ? cached.$2 : '',
                  decoration: InputDecoration(
                    labelText: 'Offline ERP layout',
                    helperText: branchName,
                  ),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Use default offline layout')),
                    for (final layout in cached.$1)
                      DropdownMenuItem(
                        value: layout.id,
                        child: Text(layout.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (id) async {
                    await ref.read(offlineInvoiceLayoutRepositoryProvider)
                        .selectProvisionalLayout(locationId, id == '' ? null : id);
                    if (mounted) {
                      ref.invalidate(offlineProvisionalLayoutsProvider(locationId));
                      ref.invalidate(selectedOfflineInvoiceTemplateProvider);
                    }
                  },
                ),
              ),
            if (_expanded) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'These templates are stored on this device. Preview and selection work without an internet connection.',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              selectedTemplate.when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (error, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(error.toString()),
                    TextButton(
                      onPressed: () => ref.invalidate(
                        selectedOfflineInvoiceTemplateProvider,
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
                data: (selectedId) => LayoutBuilder(
                  builder: (_, constraints) {
                    final columns = constraints.maxWidth >= 980
                        ? 3
                        : constraints.maxWidth >= 640
                        ? 2
                        : 1;
                    final width =
                        (constraints.maxWidth - (columns - 1) * 12) / columns;
                    return Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: OfflineTemplateCatalog.presets.map((design) {
                        final selected = selectedId == design.id;
                        final layout = ErpInvoiceLayout(
                          id: design.id,
                          name: design.name,
                          design: design.profile,
                          designName: design.name,
                          isSelected: selected,
                          previewUrl: '',
                          offlineSupported: true,
                          rendererProfile: design.profile,
                          paperFormat: design.paperFormat,
                          paperWidthMm: design.widthMm,
                        );
                        return SizedBox(
                          width: width,
                          child: AbsorbPointer(
                            absorbing: layouts.isLoading,
                            child: _ErpLayoutCard(
                              layout: layout,
                              selected: selected,
                              showOfflineStatus: true,
                              onPreview: () => _showErpInvoicePreview(
                                context,
                                layout: layout,
                                load: () => controller.previewOfflineTemplate(
                                  design.id,
                                ),
                              ),
                              onAssign: () async {
                                try {
                                  await controller.selectOfflineTemplate(
                                    design.id,
                                    locationId: locationId,
                                  );
                                  if (context.mounted) {
                                    PrinterSettingsScreen._message(
                                      context,
                                      '${design.name} is now the default offline invoice template.',
                                    );
                                  }
                                } catch (error) {
                                  if (context.mounted) {
                                    PrinterSettingsScreen._message(
                                      context,
                                      error.toString(),
                                    );
                                  }
                                }
                              },
                            ),
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ErpLayoutCard extends StatelessWidget {
  const _ErpLayoutCard({
    required this.layout,
    required this.selected,
    required this.onPreview,
    required this.onAssign,
    this.showOfflineStatus = true,
  });

  final ErpInvoiceLayout layout;
  final bool selected;
  final VoidCallback onPreview;
  final VoidCallback onAssign;
  final bool showOfflineStatus;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: selected ? const Color(0xFFF0F8F5) : Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: selected ? AppColors.primary : const Color(0xFFDDE5E1),
        width: selected ? 1.5 : 1,
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              selected ? Icons.check_circle : Icons.description_outlined,
              color: selected ? AppColors.primary : AppColors.muted,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                layout.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        Text(
          layout.designName.isEmpty ? layout.design : layout.designName,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: AppColors.muted, fontSize: 12),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xFFF1F5F3),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Text(
            layout.paperLabel,
            style: const TextStyle(
              color: AppColors.primary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (showOfflineStatus)
          Row(
            children: [
              Icon(
                layout.offlineSupported
                    ? Icons.offline_pin_outlined
                    : Icons.cloud_outlined,
                size: 16,
                color: layout.offlineSupported
                    ? AppColors.primary
                    : AppColors.muted,
              ),
              const SizedBox(width: 5),
              Text(
                layout.offlineSupported ? 'Available offline' : 'Online only',
                style: TextStyle(
                  color: layout.offlineSupported
                      ? AppColors.primary
                      : AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        const SizedBox(height: 13),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onPreview,
                icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                label: const Text('Preview'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                onPressed: selected ? null : onAssign,
                child: Text(selected ? 'Default' : 'Set default'),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

Future<void> _showErpInvoicePreview(
  BuildContext context, {
  required ErpInvoiceLayout layout,
  required Future<ErpInvoicePdf> Function() load,
}) => showDialog<void>(
  context: context,
  barrierColor: const Color(0xCC17201D),
  builder: (_) => _ErpInvoicePreviewDialog(layout: layout, load: load),
);

class _ErpInvoicePreviewDialog extends StatefulWidget {
  const _ErpInvoicePreviewDialog({required this.layout, required this.load});

  final ErpInvoiceLayout layout;
  final Future<ErpInvoicePdf> Function() load;

  @override
  State<_ErpInvoicePreviewDialog> createState() =>
      _ErpInvoicePreviewDialogState();
}

class _ErpInvoicePreviewDialogState extends State<_ErpInvoicePreviewDialog> {
  late Future<ErpInvoicePdf> _preview;

  @override
  void initState() {
    super.initState();
    _preview = widget.load();
  }

  void _retry() => setState(() {
    _preview = widget.load();
  });

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final compact = screen.width < 720;
    final designName = widget.layout.designName.isEmpty
        ? widget.layout.design
        : widget.layout.designName;

    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 32,
        vertical: compact ? 12 : 24,
      ),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 1180,
          maxHeight: screen.height - (compact ? 24 : 48),
        ),
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                compact ? 16 : 22,
                15,
                compact ? 8 : 12,
                14,
              ),
              child: Row(
                children: [
                  const CircleAvatar(
                    radius: 20,
                    backgroundColor: Color(0xFFE5F4EF),
                    child: Icon(
                      Icons.preview_outlined,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.layout.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          designName.isEmpty
                              ? 'EazyERP invoice preview'
                              : '$designName • EazyERP preview',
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
                  if (!compact)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0F8F5),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.visibility_outlined,
                            size: 16,
                            color: AppColors.primary,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Preview only • Nothing will print',
                            style: TextStyle(
                              color: AppColors.primary,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: context.tr('Close preview'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ColoredBox(
                color: const Color(0xFF555B59),
                child: FutureBuilder<ErpInvoicePdf>(
                  future: _preview,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const _InvoicePreviewLoading();
                    }
                    if (snapshot.hasError || !snapshot.hasData) {
                      return _InvoicePreviewError(
                        message:
                            snapshot.error?.toString() ??
                            'The invoice preview could not be generated.',
                        onRetry: _retry,
                      );
                    }
                    final file = snapshot.requireData;
                    if (!kIsWeb &&
                        defaultTargetPlatform == TargetPlatform.windows) {
                      return _WindowsErpPreview(file: file);
                    }
                    return _EmbeddedInvoicePreview(
                      bytes: file.bytes,
                      compact: compact,
                      onRetry: _retry,
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmbeddedInvoicePreview extends StatefulWidget {
  const _EmbeddedInvoicePreview({
    required this.bytes,
    required this.compact,
    required this.onRetry,
  });

  final Uint8List bytes;
  final bool compact;
  final VoidCallback onRetry;

  @override
  State<_EmbeddedInvoicePreview> createState() =>
      _EmbeddedInvoicePreviewState();
}

class _EmbeddedInvoicePreviewState extends State<_EmbeddedInvoicePreview> {
  late Future<List<Uint8List>> _pages;

  @override
  void initState() {
    super.initState();
    _pages = _renderPages();
  }

  @override
  void didUpdateWidget(covariant _EmbeddedInvoicePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) _pages = _renderPages();
  }

  Future<List<Uint8List>> _renderPages() async {
    try {
      final pages = <Uint8List>[];
      await for (final page in Printing.raster(widget.bytes, dpi: 120)) {
        pages.add(await page.toPng());
      }
      if (pages.isEmpty) {
        throw StateError('The invoice PDF does not contain any pages.');
      }
      return pages;
    } catch (error, stackTrace) {
      debugPrint('Invoice preview rasterization failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Uint8List>>(
    future: _pages,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const _InvoicePreviewLoading();
      }
      if (snapshot.hasError || !snapshot.hasData) {
        return _InvoicePreviewError(
          message:
              snapshot.error?.toString() ??
              'The invoice pages could not be rendered.',
          onRetry: widget.onRetry,
        );
      }
      final pages = snapshot.requireData;
      return ListView.separated(
        padding: EdgeInsets.all(widget.compact ? 12 : 24),
        itemCount: pages.length,
        separatorBuilder: (_, __) => const SizedBox(height: 18),
        itemBuilder: (_, index) => Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 940),
            decoration: const BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Color(0x59000000),
                  blurRadius: 14,
                  offset: Offset(0, 5),
                ),
              ],
            ),
            child: Image.memory(
              pages[index],
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, error, __) => _InvoicePreviewError(
                message: error.toString(),
                onRetry: widget.onRetry,
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _WindowsErpPreview extends StatefulWidget {
  const _WindowsErpPreview({required this.file});

  final ErpInvoicePdf file;

  @override
  State<_WindowsErpPreview> createState() => _WindowsErpPreviewState();
}

class _WindowsErpPreviewState extends State<_WindowsErpPreview> {
  bool _opening = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  Future<void> _open() async {
    if (mounted)
      setState(() {
        _opening = true;
        _error = null;
      });
    try {
      final opened = await openDesktopPdfPreview(
        widget.file.bytes,
        fileName: widget.file.fileName,
      );
      if (!opened) throw StateError('Windows PDF viewer is unavailable.');
      if (mounted) setState(() => _opening = false);
    } catch (error) {
      if (mounted)
        setState(() {
          _opening = false;
          _error = error.toString();
        });
    }
  }

  @override
  Widget build(BuildContext context) => Center(
    child: Card(
      margin: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_opening)
                const CircularProgressIndicator()
              else
                Icon(
                  _error == null
                      ? Icons.open_in_new_rounded
                      : Icons.error_outline_rounded,
                  size: 42,
                  color: _error == null ? AppColors.primary : AppColors.danger,
                ),
              const SizedBox(height: 16),
              Text(
                _opening
                    ? 'Opening invoice preview…'
                    : _error == null
                    ? 'Preview opened in your Windows PDF viewer'
                    : 'Unable to open the Windows PDF viewer',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error ??
                    'This uses the native Windows viewer to reliably display the ERP invoice. Nothing is printed automatically.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted),
              ),
              if (!_opening) ...[
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: _open,
                  icon: const Icon(Icons.open_in_new_rounded),
                  label: const Text('Open preview again'),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _InvoicePreviewLoading extends StatelessWidget {
  const _InvoicePreviewLoading();

  @override
  Widget build(BuildContext context) => const Center(
    child: Card(
      margin: EdgeInsets.all(24),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text(
              'Generating EazyERP preview…',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            SizedBox(height: 4),
            Text(
              'Loading the selected layout, labels and invoice fields.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ],
        ),
      ),
    ),
  );
}

class _InvoicePreviewError extends StatelessWidget {
  const _InvoicePreviewError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Card(
      margin: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 42,
                color: AppColors.danger,
              ),
              const SizedBox(height: 12),
              const Text(
                'Unable to load preview',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 7),
              Text(
                message,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry preview'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({
    required this.onPreview,
    required this.onTest,
    required this.onReload,
    required this.onClear,
  });
  final VoidCallback onPreview, onTest, onReload, onClear;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Wrap(
      alignment: WrapAlignment.spaceBetween,
      runSpacing: 12,
      spacing: 16,
      children: [
        SizedBox(
          width: constraints.maxWidth < 760 ? constraints.maxWidth : 520,
          child: const PageTitle(
            'Printer settings',
            subtitle:
                'Choose the official ERP invoice layout, local fallbacks and default printer.',
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onPreview,
              icon: const Icon(Icons.preview_outlined),
              label: const Text('Preview test'),
            ),
            OutlinedButton.icon(
              onPressed: onTest,
              icon: const Icon(Icons.print_outlined),
              label: const Text('Test print'),
            ),
            OutlinedButton.icon(
              onPressed: onReload,
              icon: const Icon(Icons.sync),
              label: const Text('Reload config'),
            ),
            TextButton.icon(
              onPressed: onClear,
              icon: const Icon(Icons.layers_clear_outlined),
              label: const Text('Clear defaults'),
            ),
          ],
        ),
      ],
    ),
  );
}

class _SectionTabs extends StatelessWidget {
  const _SectionTabs({required this.settings, required this.onChanged});
  final PrinterSettings settings;
  final ValueChanged<PrinterSettings> onChanged;
  @override
  Widget build(BuildContext context) => Surface(
    padding: const EdgeInsets.all(6),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedButton<PrinterSection>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(
            value: PrinterSection.billing,
            icon: Icon(Icons.receipt_long_outlined),
            label: Text('Billing printer'),
          ),
          ButtonSegment(
            value: PrinterSection.quotation,
            icon: Icon(Icons.description_outlined),
            label: Text('Quotation printer'),
          ),
          ButtonSegment(
            value: PrinterSection.kitchen,
            icon: Icon(Icons.restaurant_outlined),
            label: Text('Kitchen printer'),
          ),
          ButtonSegment(
            value: PrinterSection.barcode,
            icon: Icon(Icons.qr_code_2),
            label: Text('Barcode printer'),
          ),
        ],
        selected: {settings.section},
        onSelectionChanged: (value) =>
            onChanged(settings.copyWith(section: value.first)),
      ),
    ),
  );
}

class _AudienceTabs extends StatelessWidget {
  const _AudienceTabs({required this.settings, required this.onChanged});
  final PrinterSettings settings;
  final ValueChanged<PrinterSettings> onChanged;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: SegmentedButton<BillingAudience>(
      segments: const [
        ButtonSegment(
          value: BillingAudience.retail,
          label: Text('B2C · Retail'),
        ),
        ButtonSegment(
          value: BillingAudience.business,
          label: Text('B2B · Business'),
        ),
      ],
      selected: {settings.billingAudience},
      onSelectionChanged: (value) =>
          onChanged(settings.copyWith(billingAudience: value.first)),
    ),
  );
}

class _DocumentSettings extends StatelessWidget {
  const _DocumentSettings({
    required this.settings,
    required this.onChanged,
    this.billingFallback = false,
  });
  final PrinterSettings settings;
  final ValueChanged<PrinterSettings> onChanged;
  final bool billingFallback;
  @override
  Widget build(BuildContext context) {
    final key = settings.profileKey;
    final papers = settings.section == PrinterSection.barcode
        ? const ['50 × 25 mm', '40 × 30 mm']
        : const ['58mm', '80mm', 'A4'];
    final currentPaper = papers.contains(settings.paperSizes[key])
        ? settings.paperSizes[key]!
        : papers.first;
    final templates = PrinterTemplate.optionsFor(settings.section);
    final currentTemplate = templates.contains(settings.templates[key])
        ? settings.templates[key]!
        : templates.first;
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            billingFallback ? 'Offline receipt fallback' : 'Document settings',
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          if (billingFallback) ...[
            const SizedBox(height: 4),
            const Text(
              'Used only for a provisional receipt when a sale has not yet synchronized. The official invoice is always generated by EazyERP.',
              style: TextStyle(color: AppColors.muted),
            ),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 16,
            runSpacing: 14,
            children: [
              SizedBox(
                width: 300,
                child: DropdownButtonFormField<String>(
                  initialValue: currentPaper,
                  decoration: InputDecoration(
                    labelText: context.tr('Paper / label size'),
                  ),
                  items: papers
                      .map(
                        (item) =>
                            DropdownMenuItem(value: item, child: Text(item)),
                      )
                      .toList(),
                  onChanged: (value) {
                    final map = Map<String, String>.from(settings.paperSizes)
                      ..[key] = value!;
                    onChanged(settings.copyWith(paperSizes: map));
                  },
                ),
              ),
              SizedBox(
                width: 340,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('$key-$currentTemplate'),
                  initialValue: currentTemplate,
                  decoration: InputDecoration(
                    labelText: context.tr('Default print template'),
                    helperText: context.tr(
                      'Used automatically for this document type',
                    ),
                  ),
                  items: templates
                      .map(
                        (item) => DropdownMenuItem(
                          value: item,
                          child: Row(
                            children: [
                              if (item == PrinterTemplate.erp) ...[
                                const Icon(Icons.cloud_done_outlined, size: 17),
                                const SizedBox(width: 8),
                              ],
                              Text(item),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value == null) return;
                    onChanged(settings.withTemplateForCurrentSection(value));
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF6F2),
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: const Color(0xFFB8D9CF)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: AppColors.primary,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    billingFallback
                        ? '$currentTemplate on $currentPaper is used only for provisional offline receipts.'
                        : '$currentTemplate is the default for ${_profileLabel(settings)}.',
                    style: const TextStyle(
                      color: AppColors.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _profileLabel(PrinterSettings settings) => switch (settings.section) {
    PrinterSection.billing =>
      settings.billingAudience == BillingAudience.retail
          ? 'B2C billing'
          : 'B2B billing',
    PrinterSection.quotation => 'quotations',
    PrinterSection.kitchen => 'kitchen tickets',
    PrinterSection.barcode => 'barcode labels',
  };
}

class _BarcodeSettings extends StatelessWidget {
  const _BarcodeSettings({required this.settings, required this.onChanged});
  final PrinterSettings settings;
  final ValueChanged<PrinterSettings> onChanged;
  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Barcode sticker layout',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            TextButton.icon(
              onPressed: () => onChanged(
                const PrinterSettings(section: PrinterSection.barcode),
              ),
              icon: const Icon(Icons.restart_alt),
              label: const Text('Reset'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _SliderRow(
          label: 'Stickers per row',
          value: settings.barcodeColumns.toDouble(),
          min: 1,
          max: 5,
          divisions: 4,
          suffix: '${settings.barcodeColumns}',
          onChanged: (value) =>
              onChanged(settings.copyWith(barcodeColumns: value.round())),
        ),
        _SliderRow(
          label: 'Barcode height',
          value: settings.barcodeHeight.toDouble(),
          min: 30,
          max: 100,
          divisions: 14,
          suffix: '${settings.barcodeHeight} px',
          onChanged: (value) =>
              onChanged(settings.copyWith(barcodeHeight: value.round())),
        ),
        _SliderRow(
          label: 'Barcode width',
          value: settings.barcodeWidthPercent.toDouble(),
          min: 40,
          max: 100,
          divisions: 12,
          suffix: '${settings.barcodeWidthPercent}%',
          onChanged: (value) =>
              onChanged(settings.copyWith(barcodeWidthPercent: value.round())),
        ),
        Wrap(
          spacing: 18,
          children: [
            FilterChip(
              label: const Text('Store name'),
              selected: settings.showStoreName,
              onSelected: (value) =>
                  onChanged(settings.copyWith(showStoreName: value)),
            ),
            FilterChip(
              label: const Text('Price'),
              selected: settings.showPrice,
              onSelected: (value) =>
                  onChanged(settings.copyWith(showPrice: value)),
            ),
            FilterChip(
              label: const Text('Print date'),
              selected: settings.showDate,
              onSelected: (value) =>
                  onChanged(settings.copyWith(showDate: value)),
            ),
          ],
        ),
      ],
    ),
  );
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.suffix,
    required this.onChanged,
  });
  final String label, suffix;
  final double value, min, max;
  final int divisions;
  final ValueChanged<double> onChanged;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final slider = Slider(
        value: value,
        min: min,
        max: max,
        divisions: divisions,
        onChanged: onChanged,
      );
      if (constraints.maxWidth < 430) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(suffix),
              ],
            ),
            slider,
          ],
        );
      }
      return Row(
        children: [
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(child: slider),
          SizedBox(width: 64, child: Text(suffix, textAlign: TextAlign.end)),
        ],
      );
    },
  );
}

class _PrinterList extends StatelessWidget {
  const _PrinterList({
    required this.printers,
    required this.settings,
    required this.scanning,
    required this.message,
    required this.onScan,
    required this.onToggle,
  });
  final List<Printer> printers;
  final PrinterSettings settings;
  final bool scanning;
  final String? message;
  final VoidCallback onScan;
  final ValueChanged<Printer> onToggle;
  @override
  Widget build(BuildContext context) {
    final choices = PrinterState(settings: settings, printers: printers).selectablePrinters;
    final discovered = printers.map((p) => p.url).toSet();
    final selectedUrl = settings.defaultPrinterUrl;
    final selectedCount = {
      if (selectedUrl != null) selectedUrl,
      ...settings.additionalPrinters.keys,
    }.length;
    return Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Select printers',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const Text(
                      'Choose every printer that should receive your documents.',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: scanning ? null : onScan,
                icon: scanning
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.radar),
                label: const Text('Scan for printers'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: selectedCount == 0
                  ? const Color(0xFFFFF8E8)
                  : const Color(0xFFEAF6F2),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selectedCount == 0
                    ? const Color(0xFFF0D49A)
                    : const Color(0xFFB8D9CF),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  selectedCount == 0
                      ? Icons.info_outline
                      : Icons.check_circle_outline,
                  color: selectedCount == 0
                      ? const Color(0xFFB96A00)
                      : AppColors.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    selectedCount == 0
                        ? context.tr(
                            'No printer selected. Select at least one printer to enable direct printing.',
                          )
                        : context.isArabic
                        ? 'تم اختيار $selectedCount. راجع الطابعات المحفوظة أدناه. تتم الطباعة مرة واحدة لطابعة SUNMI المدمجة.'
                        : '$selectedCount selected. Check saved printers below. Built-in SUNMI aliases share one output.',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          if (message != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF8E8),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline, color: Color(0xFFB96A00)),
                  const SizedBox(width: 10),
                  Expanded(child: Text(message!)),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          for (final printer in choices)
            Builder(
              builder: (context) {
                final missing = !discovered.contains(printer.url);
                final primary = selectedUrl == printer.url;
                final additional = settings.additionalPrinters.containsKey(
                  printer.url,
                );
                final selected = primary || additional;
                return Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    border: Border.all(color: const Color(0xFFDDE5E2)),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final identity = Row(
                        children: [
                          const CircleAvatar(
                            backgroundColor: Color(0xFFE4F2EE),
                            child: Icon(
                              Icons.print_outlined,
                              color: AppColors.primary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  printer.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                if (missing)
                                  Text(context.isArabic
                                      ? 'محفوظة ولم تظهر في البحث الأخير'
                                      : 'Saved printer · Not found in latest scan'),
                                if (printer.model?.isNotEmpty == true)
                                  Text(
                                    printer.model!,
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      );
                      final actions = Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(
                            value: selected,
                            onChanged: (_) => onToggle(printer),
                          ),
                          TextButton(
                            onPressed: () => onToggle(printer),
                            child: Text(
                              missing && selected
                                  ? (context.isArabic ? 'إزالة' : 'Remove printer')
                                  : selected
                                  ? 'Selected for printing'
                                  : 'Select printer',
                            ),
                          ),
                        ],
                      );
                      if (constraints.maxWidth < 560) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            identity,
                            const SizedBox(height: 8),
                            Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: actions,
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: identity),
                          const SizedBox(width: 12),
                          actions,
                        ],
                      );
                    },
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
