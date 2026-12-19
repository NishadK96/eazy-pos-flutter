import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/money.dart';
import '../../shared/models/entities.dart';
import '../../shared/widgets/cash_tender_dialog.dart';
import '../../core/localization/app_localizations.dart';
import 'rear_customer_display.dart';
import '../printers/application/android_bluetooth_printer.dart';

const _customerDisplayKey = 'eazy_pos_customer_display_enabled';

Future<void> showCustomerDisplay(
  NavigatorState navigator,
  Sale? sale, {
  bool offerCashChange = false,
}) async {
  if (sale == null || sale.items.isEmpty) return;
  final canCalculateChange =
      offerCashChange && sale.paymentMethod.trim().toLowerCase() == 'cash';
  var showFrontDisplay = false;
  try {
    final preferences = await SharedPreferences.getInstance();
    // Android's cashier summary and live customer-facing screen are
    // independent. Preserve the existing Windows second-monitor behavior.
    showFrontDisplay = preferences.getBool(_customerDisplayKey) == true;
    if (showFrontDisplay &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.windows &&
        preferences.getBool(rearCustomerDisplayKey) == true) {
      showFrontDisplay = !await isRearCustomerDisplayShowing();
    }
  } on Exception {
    // The cashier can still calculate change if display settings are unavailable.
  }
  if (!navigator.mounted) return;
  if (showFrontDisplay) {
    await navigator.push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => _CustomerDisplay(
          sale: sale,
          canCalculateChange: canCalculateChange,
        ),
      ),
    );
  }
}

class CustomerDisplaySetting extends StatefulWidget {
  const CustomerDisplaySetting({super.key});

  @override
  State<CustomerDisplaySetting> createState() => _CustomerDisplaySettingState();
}

class _CustomerDisplaySettingState extends State<CustomerDisplaySetting> {
  late final _preferences = SharedPreferences.getInstance();
  bool _saving = false;

  Future<void> _save(
    SharedPreferences preferences,
    String key,
    bool value,
  ) async {
    setState(() => _saving = true);
    try {
      if (!await preferences.setBool(key, value)) {
        throw StateError('Preference could not be saved');
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.tr('Unable to save customer display setting.')),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<SharedPreferences>(
      future: _preferences,
      builder: (context, snapshot) {
        final preferences = snapshot.data;
        final frontDisplay = SwitchListTile(
          secondary: const Icon(Icons.desktop_windows_outlined),
          title: Text(context.tr('Customer display')),
          subtitle: Text(
            context.tr(
              snapshot.hasError
                  ? 'Customer display setting unavailable'
                  : 'Show the cart and total after an order on this device.',
            ),
          ),
          value: preferences?.getBool(_customerDisplayKey) ?? false,
          onChanged: preferences == null || _saving
              ? null
              : (value) => _save(preferences, _customerDisplayKey, value),
        );
        if (!supportsRearCustomerDisplay) return frontDisplay;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            frontDisplay,
            const Divider(height: 1),
            SwitchListTile(
              secondary: const Icon(Icons.connected_tv_outlined),
              title: Text(context.tr('Live rear display')),
              subtitle: Text(
                context.tr('Show the live cart on the rear screen.'),
              ),
              value: preferences?.getBool(rearCustomerDisplayKey) ?? false,
              onChanged: preferences == null || _saving
                  ? null
                  : (value) =>
                        _save(preferences, rearCustomerDisplayKey, value),
            ),
            ListTile(
              leading: const Icon(Icons.visibility_outlined),
              title: Text(context.tr('Preview rear display')),
              onTap: () async {
                final opened = await openRearCustomerDisplayPreview(
                  arabic: context.isArabic,
                );
                if (opened || !context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      context.tr('Rear display preview unavailable'),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

class _CustomerDisplay extends StatelessWidget {
  const _CustomerDisplay({
    required this.sale,
    required this.canCalculateChange,
  });

  final Sale sale;
  final bool canCalculateChange;

  @override
  Widget build(BuildContext context) {
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    final quantity = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toLanguageTag(),
    )..maximumFractionDigits = 4;
    final totalUnits = sale.items.fold<double>(
      0,
      (sum, line) => sum + line.quantity,
    );
    final itemsSubtotal = sale.items.fold<int>(
      0,
      (sum, line) => sum + line.total,
    );

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F4),
      bottomNavigationBar: _SaleActions(
        total: sale.total,
        canCalculateChange: canCalculateChange,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide =
              constraints.maxWidth >= 820 && constraints.maxHeight >= 460;
          final isTiny = constraints.maxHeight < 420;
          if (isWide) {
            return _WideCustomerDisplay(
              sale: sale,
              arabic: arabic,
              quantity: quantity,
              totalUnits: totalUnits,
              itemsSubtotal: itemsSubtotal,
            );
          }
          return _CompactCustomerDisplay(
            sale: sale,
            arabic: arabic,
            quantity: quantity,
            totalUnits: totalUnits,
            itemsSubtotal: itemsSubtotal,
            isTiny: isTiny,
          );
        },
      ),
    );
  }
}

class _SaleActions extends StatefulWidget {
  const _SaleActions({required this.total, required this.canCalculateChange});

  final int total;
  final bool canCalculateChange;

  @override
  State<_SaleActions> createState() => _SaleActionsState();
}

class _SaleActionsState extends State<_SaleActions> {
  late final _sunmi = AndroidBluetoothPrinter.hasSunmiPrinter();
  bool _opening = false;

  Future<void> _openDrawer() async {
    if (_opening) return;
    setState(() => _opening = true);
    await requestCashDrawer(context);
    if (mounted) setState(() => _opening = false);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _sunmi,
    builder: (context, snapshot) {
      final showDrawer = snapshot.data == true;
      if (!showDrawer && !widget.canCalculateChange) {
        return const SizedBox.shrink();
      }
      return SafeArea(
        minimum: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 10,
          runSpacing: 4,
          children: [
            if (showDrawer)
              FilledButton.icon(
                onPressed: _opening ? null : _openDrawer,
                icon: const Icon(Icons.point_of_sale_outlined),
                label: Text(context.tr('Open Drawer')),
              ),
            if (widget.canCalculateChange)
              OutlinedButton.icon(
                onPressed: () => showCashChange(context, widget.total),
                icon: const Icon(Icons.calculate_outlined),
                label: Text(cashChangeLabel(context)),
              ),
          ],
        ),
      );
    },
  );
}

class _WideCustomerDisplay extends StatelessWidget {
  const _WideCustomerDisplay({
    required this.sale,
    required this.arabic,
    required this.quantity,
    required this.totalUnits,
    required this.itemsSubtotal,
  });

  final Sale sale;
  final bool arabic;
  final NumberFormat quantity;
  final double totalUnits;
  final int itemsSubtotal;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 58,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFFEEF5F3),
                  Color(0xFFF6F9F8),
                  Color(0xFFEBF3F0),
                ],
              ),
            ),
            child: SafeArea(
              right: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(36, 28, 32, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _OrderHeader(
                      sale: sale,
                      quantity: quantity,
                      totalUnits: totalUnits,
                      showCloseButton: false,
                      compact: false,
                    ),
                    const SizedBox(height: 22),
                    Expanded(
                      child: _OrderItemsCard(
                        sale: sale,
                        arabic: arabic,
                        quantity: quantity,
                        compact: false,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          flex: 42,
          child: _HeroTotalPanel(
            sale: sale,
            quantity: quantity,
            totalUnits: totalUnits,
            itemsSubtotal: itemsSubtotal,
          ),
        ),
      ],
    );
  }
}

class _CompactCustomerDisplay extends StatelessWidget {
  const _CompactCustomerDisplay({
    required this.sale,
    required this.arabic,
    required this.quantity,
    required this.totalUnits,
    required this.itemsSubtotal,
    required this.isTiny,
  });

  final Sale sale;
  final bool arabic;
  final NumberFormat quantity;
  final double totalUnits;
  final int itemsSubtotal;
  final bool isTiny;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFEEF5F3), Color(0xFFF6F9F8)],
        ),
      ),
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isTiny ? 10 : 18,
                isTiny ? 8 : 16,
                isTiny ? 10 : 18,
                isTiny ? 10 : 18,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _OrderHeader(
                    sale: sale,
                    quantity: quantity,
                    totalUnits: totalUnits,
                    showCloseButton: true,
                    compact: isTiny,
                  ),
                  SizedBox(height: isTiny ? 8 : 14),
                  Expanded(
                    child: _OrderItemsCard(
                      sale: sale,
                      arabic: arabic,
                      quantity: quantity,
                      compact: isTiny,
                    ),
                  ),
                  SizedBox(height: isTiny ? 8 : 14),
                  _CompactTotalBanner(
                    sale: sale,
                    itemsSubtotal: itemsSubtotal,
                    isTiny: isTiny,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OrderHeader extends StatelessWidget {
  const _OrderHeader({
    required this.sale,
    required this.quantity,
    required this.totalUnits,
    required this.showCloseButton,
    required this.compact,
  });

  final Sale sale;
  final NumberFormat quantity;
  final double totalUnits;
  final bool showCloseButton;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final invoice = sale.invoiceNo.trim();
    return Row(
      children: [
        if (!compact) ...[
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: const Color(0xFFDCE7E3)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x120E332C),
                  blurRadius: 12,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            padding: const EdgeInsets.all(5),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.asset(
                'assets/branding/eazy_pos_icon.png',
                fit: BoxFit.cover,
                filterQuality: FilterQuality.high,
                errorBuilder: (_, _, _) => const Icon(
                  Icons.receipt_long_rounded,
                  color: Color(0xFF065E51),
                  size: 22,
                ),
              ),
            ),
          ),
          const SizedBox(width: 14),
        ],
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  context.tr('Your order'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: const Color(0xFF10231F),
                    fontSize: compact ? 18 : 26,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 11,
                  vertical: compact ? 3 : 5,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFE2F2EE),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: const Color(0xFFC5E3DC)),
                ),
                child: Text(
                  '${quantity.format(totalUnits)} ${context.tr('Items')}',
                  style: TextStyle(
                    color: const Color(0xFF065E51),
                    fontSize: compact ? 11 : 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!compact && invoice.isNotEmpty) ...[
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFDFE8E5)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.tag_rounded,
                  size: 14,
                  color: Color(0xFF647974),
                ),
                const SizedBox(width: 4),
                Text(
                  invoice,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                    color: Color(0xFF394C48),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
        if (showCloseButton) ...[
          const SizedBox(width: 8),
          Material(
            color: Colors.white,
            shape: CircleBorder(
              side: BorderSide(color: const Color(0xFFDCE6E3)),
            ),
            child: IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              visualDensity: compact
                  ? VisualDensity.compact
                  : VisualDensity.standard,
              onPressed: () => Navigator.of(context).pop(),
              icon: Icon(
                Icons.close,
                size: compact ? 18 : 20,
                color: const Color(0xFF283A36),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _OrderItemsCard extends StatelessWidget {
  const _OrderItemsCard({
    required this.sale,
    required this.arabic,
    required this.quantity,
    required this.compact,
  });

  final Sale sale;
  final bool arabic;
  final NumberFormat quantity;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(compact ? 16 : 24),
        border: Border.all(color: const Color(0xFFE1EAE7)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0E0E332C),
            blurRadius: 28,
            offset: Offset(0, 12),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Scrollbar(
        child: ListView.separated(
          primary: true,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 20,
            vertical: compact ? 6 : 12,
          ),
          itemCount: sale.items.length,
          separatorBuilder: (_, _) =>
              const Divider(height: 1, thickness: 1, color: Color(0xFFF0F4F3)),
          itemBuilder: (context, index) {
            final line = sale.items[index];
            final name = line.product.displayName(arabic);
            final qtyText = quantity.format(line.quantity);
            final lineTotal = line.total;
            final showLinePrice =
                lineTotal != sale.total || sale.items.length > 1;
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 4 : 8,
                vertical: compact ? 8 : 14,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      constraints: BoxConstraints(
                        minWidth: compact ? 38 : 48,
                        minHeight: compact ? 34 : 44,
                      ),
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 8 : 12,
                        vertical: compact ? 6 : 9,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFFE6F5F1), Color(0xFFD5ECE6)],
                        ),
                        borderRadius: BorderRadius.circular(compact ? 9 : 12),
                        border: Border.all(color: const Color(0xFFC3E2DA)),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '×$qtyText',
                        style: TextStyle(
                          color: const Color(0xFF055A4E),
                          fontSize: compact ? 12.5 : 14.5,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: compact ? 10 : 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          semanticsLabel: '$qtyText × $name',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: const Color(0xFF10231F),
                            fontSize: compact ? 14 : 17,
                            fontWeight: FontWeight.w700,
                            height: 1.25,
                          ),
                        ),
                        if (line.modifiers.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            line.modifiers
                                .map((modifier) => modifier.name)
                                .join(' · '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: const Color(0xFF5D706C),
                              fontSize: compact ? 11.5 : 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (showLinePrice) ...[
                    const SizedBox(width: 12),
                    Text(
                      money(lineTotal),
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        color: lineTotal > 0
                            ? const Color(0xFF162B27)
                            : const Color(0xFF839691),
                        fontSize: compact ? 13 : 16,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _HeroTotalPanel extends StatelessWidget {
  const _HeroTotalPanel({
    required this.sale,
    required this.quantity,
    required this.totalUnits,
    required this.itemsSubtotal,
  });

  final Sale sale;
  final NumberFormat quantity;
  final double totalUnits;
  final int itemsSubtotal;

  @override
  Widget build(BuildContext context) {
    final showBreakdown =
        (sale.discount > 0 || sale.tax > 0) && itemsSubtotal != sale.total;
    final paymentLabel = _formatPaymentMethod(sale.paymentMethod);

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF03453B), Color(0xFF065E51), Color(0xFF043D34)],
          stops: [0.0, 0.52, 1.0],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            top: -100,
            right: -80,
            child: IgnorePointer(
              child: Container(
                width: 320,
                height: 320,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [Color(0x3030E6BE), Color(0x0030E6BE)],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: -120,
            left: -90,
            child: IgnorePointer(
              child: Container(
                width: 340,
                height: 340,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [Color(0x2200C79E), Color(0x0000C79E)],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 56,
            right: -54,
            child: IgnorePointer(
              child: Container(
                width: 190,
                height: 190,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.06),
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            left: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(36, 28, 36, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.18),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.check_circle_rounded,
                              size: 17,
                              color: Color(0xFF7FF2D9),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              context.tr('Thank you'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Spacer(),
                      Material(
                        color: Colors.white.withValues(alpha: 0.12),
                        shape: CircleBorder(
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.22),
                          ),
                        ),
                        child: IconButton(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).closeButtonTooltip,
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(
                            Icons.close,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (showBreakdown || paymentLabel.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Column(
                        children: [
                          if (showBreakdown)
                            _SummaryMetricRow(
                              label: context.tr('Subtotal'),
                              value: money(itemsSubtotal),
                            ),
                          if (sale.discount > 0) ...[
                            if (showBreakdown) const SizedBox(height: 12),
                            _SummaryMetricRow(
                              label: context.tr('Discount'),
                              value: '-${money(sale.discount)}',
                              accent: true,
                            ),
                          ],
                          if (sale.tax > 0) ...[
                            const SizedBox(height: 12),
                            _SummaryMetricRow(
                              label: context.tr('Tax'),
                              value: money(sale.tax),
                            ),
                          ],
                          if (paymentLabel.isNotEmpty) ...[
                            if (showBreakdown ||
                                sale.discount > 0 ||
                                sale.tax > 0) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                                child: Divider(
                                  height: 1,
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                            ],
                            Row(
                              children: [
                                Text(
                                  context.tr('Payment'),
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.72),
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const Spacer(),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    paymentLabel,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                  Container(
                    padding: const EdgeInsets.fromLTRB(26, 22, 26, 24),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.11),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: const Color(0xFF7FF2D9).withValues(alpha: 0.32),
                        width: 1.2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.16),
                          blurRadius: 24,
                          offset: const Offset(0, 12),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              context.tr('Total'),
                              style: const TextStyle(
                                color: Color(0xFF9DEBD8),
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                              ),
                            ),
                            const Spacer(),
                            Icon(
                              Icons.payments_outlined,
                              size: 19,
                              color: const Color(
                                0xFF9DEBD8,
                              ).withValues(alpha: 0.85),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 76,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(
                              money(sale.total),
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 58,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -1.2,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.verified_outlined,
                        size: 15,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        'EAZY POS',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.62),
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2.0,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryMetricRow extends StatelessWidget {
  const _SummaryMetricRow({
    required this.label,
    required this.value,
    this.accent = false,
  });

  final String label;
  final String value;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.72),
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        const Spacer(),
        Text(
          value,
          textDirection: TextDirection.ltr,
          style: TextStyle(
            color: accent ? const Color(0xFF8FF3DC) : Colors.white,
            fontSize: 15,
            fontWeight: FontWeight.w700,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _CompactTotalBanner extends StatelessWidget {
  const _CompactTotalBanner({
    required this.sale,
    required this.itemsSubtotal,
    required this.isTiny,
  });

  final Sale sale;
  final int itemsSubtotal;
  final bool isTiny;

  @override
  Widget build(BuildContext context) {
    final showBreakdown =
        !isTiny &&
        (sale.discount > 0 || sale.tax > 0) &&
        itemsSubtotal != sale.total;
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF03453B), Color(0xFF065E51)],
        ),
        borderRadius: BorderRadius.circular(isTiny ? 14 : 20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x28044239),
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      padding: EdgeInsets.symmetric(
        horizontal: isTiny ? 14 : 22,
        vertical: isTiny ? 10 : 18,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showBreakdown) ...[
            _SummaryMetricRow(
              label: context.tr('Subtotal'),
              value: money(itemsSubtotal),
            ),
            if (sale.discount > 0) ...[
              const SizedBox(height: 6),
              _SummaryMetricRow(
                label: context.tr('Discount'),
                value: '-${money(sale.discount)}',
                accent: true,
              ),
            ],
            if (sale.tax > 0) ...[
              const SizedBox(height: 6),
              _SummaryMetricRow(
                label: context.tr('Tax'),
                value: money(sale.tax),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Divider(
                height: 1,
                color: Colors.white.withValues(alpha: 0.14),
              ),
            ),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.tr('Total'),
                      style: TextStyle(
                        color: const Color(0xFF9DEBD8),
                        fontSize: isTiny ? 11.5 : 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                    SizedBox(
                      height: isTiny ? 34 : 56,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          money(sale.total),
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: isTiny ? 28 : 44,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.8,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (!isTiny)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.18),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.check_circle_rounded,
                        size: 15,
                        color: Color(0xFF7FF2D9),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        context.tr('Thank you'),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String _formatPaymentMethod(String method) {
  final trimmed = method.trim();
  if (trimmed.isEmpty) return '';
  return trimmed
      .split(RegExp(r'[_\s-]+'))
      .where((part) => part.isNotEmpty)
      .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
      .join(' ');
}
