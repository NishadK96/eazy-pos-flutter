import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import '../../core/utils/money.dart';
import '../../features/printers/application/android_bluetooth_printer.dart';
import 'localized_text.dart';

String cashChangeLabel(BuildContext context) =>
    context.isArabic ? 'حساب الباقي' : 'Calculate change';

Future<void> showCashChange(BuildContext context, int total) async {
  final done = await showDialog<bool>(
    context: context,
    builder: (_) => _CashTenderDialog(total: total),
  );
  if (done == true && context.mounted) {
    await requestCashDrawer(context);
  }
}

// All cashier entry points share one in-flight command and cooldown.
bool _openingDrawer = false;

Future<void> requestCashDrawer(BuildContext context, {
  Future<bool?> Function()? manualCommand,
}) async {
  if (_openingDrawer || (manualCommand == null && !AndroidBluetoothPrinter.supported)) return;
  _openingDrawer = true;
  try {
    var sent = false;
    try {
      if (manualCommand != null) {
        final result = await manualCommand();
        if (result == null) return;
        sent = result;
      } else {
        if (!await AndroidBluetoothPrinter.hasSunmiPrinter()) return;
        sent = await AndroidBluetoothPrinter.openSunmiDrawer();
      }
    } on Exception {
      // A disconnected service must not change or retry the sale.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(context.tr(sent
              ? 'Drawer command sent.'
              : 'Unable to open drawer. Check the drawer connection.')),
        ),
      );
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  } finally {
    _openingDrawer = false;
  }
}

class _CashTenderDialog extends StatefulWidget {
  const _CashTenderDialog({required this.total});

  final int total;

  @override
  State<_CashTenderDialog> createState() => _CashTenderDialogState();
}

class _CashTenderDialogState extends State<_CashTenderDialog> {
  static const _denominations = [5, 10, 20, 50, 100, 200, 500];
  static final _amountPattern = RegExp(r'^\d{0,9}(?:[.,]\d{0,2})?$');
  final _controller = TextEditingController();

  int get _received {
    final parts = _controller.text.replaceAll(',', '.').split('.');
    final whole = int.tryParse(parts.first) ?? 0;
    final cents = parts.length == 2
        ? int.tryParse(parts.last.padRight(2, '0')) ?? 0
        : 0;
    return whole * 100 + cents;
  }

  void _setAmount(int amount) {
    final value = (amount / 100).toStringAsFixed(2);
    if (!_amountPattern.hasMatch(value)) return;
    setState(() {
      _controller.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final difference = _received - widget.total;
    final arabic = context.isArabic;
    return AlertDialog(
      title: Text(cashChangeLabel(context)),
      scrollable: true,
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _amountRow(context.tr('Total'), widget.total),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              textDirection: TextDirection.ltr,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                TextInputFormatter.withFunction(
                  (previous, next) =>
                      _amountPattern.hasMatch(next.text) ? next : previous,
                ),
              ],
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: context.tr('Amount received'),
                hintText: '0.00',
                suffixText: 'SAR',
                suffixIcon: IconButton(
                  tooltip: context.tr('Clear'),
                  onPressed: _controller.text.isEmpty
                      ? null
                      : () => setState(_controller.clear),
                  icon: const Icon(Icons.clear),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final value in _denominations)
                  OutlinedButton(
                    onPressed: () => _setAmount(_received + value * 100),
                    child: Text('+$value', textDirection: TextDirection.ltr),
                  ),
                TextButton(
                  onPressed: () => _setAmount(widget.total),
                  child: Text(arabic ? 'المبلغ بالضبط' : 'Exact amount'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            const Divider(),
            _amountRow(
              difference < 0
                  ? (arabic ? 'المبلغ المتبقي نقداً' : 'Cash still needed')
                  : (arabic ? 'الباقي للعميل' : 'Change due'),
              difference.abs(),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Done'),
        ),
      ],
    );
  }

  Widget _amountRow(String label, int amount) => Row(
    children: [
      Expanded(child: Text(label)),
      RiyalAmount(amount, style: const TextStyle(fontWeight: FontWeight.w700)),
    ],
  );
}
