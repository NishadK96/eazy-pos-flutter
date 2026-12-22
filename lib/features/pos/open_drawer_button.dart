import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../shared/widgets/cash_tender_dialog.dart';
import '../../shared/widgets/localized_text.dart';
import '../printers/application/android_bluetooth_printer.dart';
import '../printers/application/printer_controller.dart';
import '../printers/application/windows_raw_thermal_printer.dart';

Future<void> openPosDrawer(BuildContext context, WidgetRef ref) =>
    requestCashDrawer(
      context,
      manualCommand: () async {
        if (AndroidBluetoothPrinter.supported) {
          return await AndroidBluetoothPrinter.hasSunmiPrinter() &&
              await AndroidBluetoothPrinter.openSunmiDrawer();
        }
        if (!WindowsRawThermalPrinter.supported) return false;
        final state = ref.read(printerControllerProvider);
        final paper = state.settings.paperSizes['billing-retail'];
        final primary = state.selectedPrinter;
        final direct =
            primary != null &&
            primary.url.isNotEmpty &&
            primary.url != 'system-print-dialog' &&
            !AndroidBluetoothPrinter.handles(primary) &&
            (paper == '80mm' || paper == '58mm');
        final printer = direct
            ? primary
            : await Printing.pickPrinter(
                context: context,
                title: context.isArabic
                    ? 'اختر طابعة الدرج الحرارية'
                    : 'Select the thermal printer connected to the drawer',
              );
        if (printer == null || !context.mounted) return null;
        // ESC p, pin 2. One pulse only, no feed, cut or receipt.
        return WindowsRawThermalPrinter.submit(
          printer,
          'Open Drawer',
          Uint8List.fromList([0x1b, 0x70, 0, 50, 250]),
        );
      },
    );

class OpenDrawerButton extends ConsumerWidget {
  const OpenDrawerButton({super.key, this.expanded = false});
  final bool expanded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final label = context.tr('Open Drawer');
    const icon = Icon(Icons.point_of_sale_outlined, size: 20);
    void open() => openPosDrawer(context, ref);
    if (expanded) {
      return OutlinedButton.icon(
        onPressed: open,
        icon: icon,
        label: Text(label),
      );
    }
    return IconButton(tooltip: label, onPressed: open, icon: icon);
  }
}
