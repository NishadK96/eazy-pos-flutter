import 'package:eazy_pos/features/printers/application/android_bluetooth_printer.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:eazy_pos/features/printers/application/printer_controller.dart';
import 'package:eazy_pos/features/printers/application/printer_document_service.dart';
import 'package:eazy_pos/features/printers/data/printer_settings_repository.dart';
import 'package:eazy_pos/features/printers/domain/printer_settings.dart';
import 'package:eazy_pos/features/kitchen/domain/kitchen_entities.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('saved printers missing from discovery are still removable', () {
    const state = PrinterState(
      settings: PrinterSettings(
        defaultPrinterUrl: 'bluetooth://old',
        defaultPrinterName: 'InnerPrinter',
        additionalPrinters: {'sunmi://built-in': 'Internal', 'usb://2': 'Kitchen'},
      ),
      printers: [Printer(url: 'sunmi://built-in', name: 'SUNMI')],
    );
    expect(state.selectablePrinters.map((p) => p.name),
        ['InnerPrinter', 'SUNMI', 'Kitchen']);
    expect(AndroidBluetoothPrinter.uniqueDestinations(state.selectedPrinters)
        .map((p) => p.url), ['sunmi://built-in', 'usb://2']);
  });

  test('Bluetooth alone and distinct external devices remain selectable', () {
    const inner = Printer(url: 'bluetooth://1', name: 'InnerPrinter');
    const native = Printer(url: 'sunmi://built-in', name: 'SUNMI');
    const external = Printer(url: 'bluetooth://2', name: 'SUNMI');
    expect(AndroidBluetoothPrinter.uniqueDestinations([inner]), [inner]);
    expect(AndroidBluetoothPrinter.uniqueDestinations(
        [native, inner, external, native]), [native, external]);
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('ERP is available for every printer document type', () {
    for (final section in PrinterSection.values) {
      expect(
        PrinterTemplate.optionsFor(section),
        contains(PrinterTemplate.erp),
      );
    }
  });

  test('selected ERP template persists as the profile default', () async {
    final repository = PrinterSettingsRepository();
    const initial = PrinterSettings();
    final templates = Map<String, String>.from(initial.templates)
      ..['billing-retail'] = PrinterTemplate.erp;

    await repository.save(initial.copyWith(templates: templates));
    final restored = await repository.load();

    expect(restored.templateFor('billing-retail'), PrinterTemplate.erp);
    expect(restored.usesErpTemplate('billing-retail'), isTrue);
    expect(
      restored.templateFor('billing-business'),
      PrinterTemplate.detailedTaxInvoice,
    );
  });

  test('POS automatic printing preference persists', () async {
    final repository = PrinterSettingsRepository();

    await repository.save(
      const PrinterSettings().copyWith(posPrintingEnabled: false),
    );
    final restored = await repository.load();

    expect(restored.posPrintingEnabled, isFalse);
  });

  test(
    'one default printer persists globally for every document type',
    () async {
      final repository = PrinterSettingsRepository();
      const printerUrl = r'windows-printer://office-receipt-printer';
      const printerName = 'Office receipt printer';

      await repository.save(
        const PrinterSettings().copyWith(
          defaultPrinterUrl: printerUrl,
          defaultPrinterName: printerName,
        ),
      );
      final restored = await repository.load();

      expect(restored.defaultPrinterUrl, printerUrl);
      expect(restored.defaultPrinterName, printerName);
      for (final section in PrinterSection.values) {
        expect(
          restored.copyWith(section: section).defaultPrinterUrl,
          printerUrl,
        );
      }
      for (final audience in BillingAudience.values) {
        expect(
          restored
              .copyWith(
                section: PrinterSection.billing,
                billingAudience: audience,
              )
              .defaultPrinterUrl,
          printerUrl,
        );
      }
    },
  );

  test('saved Windows printer remains usable before discovery completes', () {
    const printerUrl = r'windows-printer://office-receipt-printer';
    const printerName = 'Office receipt printer';
    final state = PrinterState(
      settings: const PrinterSettings().copyWith(
        defaultPrinterUrl: printerUrl,
        defaultPrinterName: printerName,
      ),
      printers: const <Printer>[],
      loading: false,
    );

    expect(state.selectedPrinter?.url, printerUrl);
    expect(state.selectedPrinter?.name, printerName);
  });

  test('multiple print destinations persist and remain usable', () async {
    const primaryUrl = r'windows-printer://receipt';
    const additionalUrl = r'windows-printer://office-copy';
    final repository = PrinterSettingsRepository();
    await repository.save(
      const PrinterSettings().copyWith(
        defaultPrinterUrl: primaryUrl,
        defaultPrinterName: 'Receipt printer',
        additionalPrinters: const {additionalUrl: 'Office copy'},
      ),
    );

    final restored = await repository.load();
    final state = PrinterState(settings: restored, loading: false);

    expect(restored.additionalPrinters, const {additionalUrl: 'Office copy'});
    expect(state.selectedPrinters.map((printer) => printer.url), [
      primaryUrl,
      additionalUrl,
    ]);
  });

  test('A4 and thermal invoice routes persist independently', () async {
    final repository = PrinterSettingsRepository();
    const a4 = InvoicePrintRoute(
      locationId: '3',
      documentType: 'pos',
      paperFormat: 'a4',
      layoutId: '8',
      layoutName: 'A4 Tax Invoice',
      paperWidthMm: 210,
      printerUrl: r'windows-printer://office-a4',
      printerName: 'Office A4',
    );
    const thermal = InvoicePrintRoute(
      locationId: '3',
      documentType: 'pos',
      paperFormat: 'thermal_80mm',
      layoutId: '9',
      layoutName: '80mm Receipt',
      paperWidthMm: 80,
      printerUrl: r'windows-printer://counter-thermal',
      printerName: 'Counter thermal',
      copies: 2,
    );
    await repository.save(
      const PrinterSettings().copyWith(
        invoicePrintRoutes: {a4.key: a4, thermal.key: thermal},
      ),
    );

    final restored = await repository.load();
    expect(restored.invoicePrintRoutes[a4.key]?.layoutId, '8');
    expect(restored.invoicePrintRoutes[a4.key]?.printerName, 'Office A4');
    expect(restored.invoicePrintRoutes[thermal.key]?.paperWidthMm, 80);
    expect(restored.invoicePrintRoutes[thermal.key]?.copies, 2);
  });

  test('ERP kitchen printers retain their local Windows pairings', () async {
    final repository = PrinterSettingsRepository();
    await repository.save(
      const PrinterSettings().copyWith(
        kitchenPrinterBindings: const {'5': r'windows-printer://hot-kitchen'},
        kitchenPrinterBindingNames: const {'5': 'Hot kitchen printer'},
      ),
    );

    final restored = await repository.load();
    final state = PrinterState(settings: restored, loading: false);

    expect(state.kitchenPrinter('5')?.url, r'windows-printer://hot-kitchen');
    expect(state.kitchenPrinter('5')?.name, 'Hot kitchen printer');
    expect(state.kitchenPrinter('99'), isNull);
  });

  test(
    'durable kitchen payload renders as a printable Arabic-safe PDF',
    () async {
      final bytes = await PrinterDocumentService.kitchenTicket(
        const KitchenPrintJob(
          id: '101',
          status: 'pending',
          transactionId: '145',
          locationId: '3',
          template: 'food_preparation',
          printer: KitchenErpPrinter(id: '5', name: 'Hot kitchen'),
          attempts: 0,
          htmlContent:
              '<div class="kitchen-order__business">Eazy Restaurant</div>'
              '<div class="kitchen-order__number">#INV-0145</div>',
          items: [
            KitchenJobItem(
              productName: 'برجر دجاج',
              quantity: 2,
              note: 'بدون بصل',
            ),
          ],
        ),
      );

      expect(bytes.take(4), [0x25, 0x50, 0x44, 0x46]);
      expect(bytes.length, greaterThan(500));
    },
  );

  test('compact KOT keeps Arabic modifiers and notes under each item', () async {
    final bytes = await PrinterDocumentService.kitchenTicket(
      const KitchenPrintJob(
        id: 'offline',
        status: 'pending',
        transactionId: '74-000026',
        locationId: '74',
        template: 'thermal',
        printer: KitchenErpPrinter(id: '11', name: 'KITCHEN KOT'),
        attempts: 0,
        items: [
          KitchenJobItem(productName: 'المساء', quantity: 1, note: 'hsa'),
          KitchenJobItem(productName: 'بيض مسلوق حبات', quantity: 1),
          KitchenJobItem(productName: 'برجر زنجر', quantity: 1, modifiers: [
            KitchenJobItem(productName: 'بدون مايونيز', quantity: 1),
          ]),
          KitchenJobItem(productName: 'بيبسي', quantity: 1),
          KitchenJobItem(productName: 'بطاطس كبير', quantity: 1, modifiers: [
            KitchenJobItem(productName: 'بدون كاتشب', quantity: 1),
          ]),
        ],
      ),
      offlineMetadata: '2026-12-20 17:59\nTakeaway · Pax 1',
    );
    expect(bytes.take(4), [0x25, 0x50, 0x44, 0x46]);
    expect(String.fromCharCodes(bytes).contains('NotoSansArabic-Regular'), isTrue);
  });

  test('offline KOT renders multiple Arabic and wrapped modifiers', () async {
    final bytes = await PrinterDocumentService.kitchenTicket(
      const KitchenPrintJob(
        id: 'offline',
        status: 'pending',
        transactionId: '74-000003',
        locationId: '74',
        template: 'thermal',
        printer: KitchenErpPrinter(id: '11', name: 'KITCHEN KOT'),
        attempts: 0,
        items: [
          KitchenJobItem(
            productName: 'بطاطس كبير',
            quantity: 1,
            note: 'Jubn koduthal',
            modifiers: [
              KitchenJobItem(productName: 'بدون مايونيز', quantity: 1),
              KitchenJobItem(productName: 'بدون سلطة', quantity: 1),
              KitchenJobItem(
                productName: 'بدون مايونيز بطاطس مع صلصة إضافية على الجانب',
                quantity: 2,
              ),
            ],
          ),
        ],
      ),
      offlineMetadata: 'Takeaway',
    );
    expect(bytes.take(4), [0x25, 0x50, 0x44, 0x46]);
  });

  test('billing templates generate distinct print layouts', () async {
    Future<List<int>> build(String template) {
      const defaults = PrinterSettings();
      final templates = Map<String, String>.from(defaults.templates)
        ..['billing-retail'] = template;
      return PrinterDocumentService.sample(
        defaults.copyWith(templates: templates),
        PdfPageFormat.a4,
      );
    }

    final erp = await build(PrinterTemplate.erp);
    final bilingual = await build(PrinterTemplate.bilingualReceipt);
    final detailed = await build(PrinterTemplate.detailedTaxInvoice);

    expect(erp.length, greaterThan(500));
    expect(bilingual.length, greaterThan(500));
    expect(detailed.length, greaterThan(500));
    expect(listEquals(erp, bilingual), isFalse);
    expect(listEquals(erp, detailed), isFalse);
    expect(listEquals(bilingual, detailed), isFalse);
  });

  test('a billing template can be applied consistently to B2C and B2B', () {
    final settings = const PrinterSettings().withTemplateForCurrentSection(
      PrinterTemplate.bilingualReceipt,
    );

    expect(
      settings.templateFor('billing-retail'),
      PrinterTemplate.bilingualReceipt,
    );
    expect(
      settings.templateFor('billing-business'),
      PrinterTemplate.bilingualReceipt,
    );
  });
}
