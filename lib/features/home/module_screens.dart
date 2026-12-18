import 'dart:math' as math;
import 'package:flutter/material.dart' hide Text;
import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../apis/api.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/money.dart';
import '../../core/utils/pdf_fonts.dart';
import '../../shared/models/entities.dart';
import '../../shared/widgets/ui.dart';
import '../../shared/widgets/document_preview_actions.dart';
import '../store/app_store.dart';
import '../pos/customer_display.dart';
import '../backend/presentation/backend_controller.dart';
import '../printers/application/printer_controller.dart';
import '../printers/application/printer_document_service.dart';
import '../zatca/presentation/zatca_screen.dart';
import '../zatca/presentation/zatca_controller.dart';
import '../invoice_layouts/presentation/invoice_layout_controller.dart';
import '../cash_register/presentation/cash_register_controller.dart';
import '../offline_pos/presentation/offline_pos_controller.dart';
import '../../core/network/api_provider.dart';
import '../auth/auth_controller.dart';
import '../auth/account_menu.dart';
import '../settings/application/pos_operating_mode_controller.dart';
import '../settings/application/payment_method_settings_controller.dart';
import '../settings/application/order_type_settings_controller.dart';
import '../app_update/presentation/app_update_settings_card.dart';

final saleReturnsProvider = FutureProvider.autoDispose<List<SaleReturnRecord>>(
  (ref) => ref.watch(backendControllerProvider.notifier).saleReturns(),
);

Future<String?> showSaleReturnDialog(BuildContext context, Sale sale) =>
    sale.hasCustomerAdvance
    ? showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Return unavailable'),
          content: const Text(
            'Returns on sales funded by a customer advance are not currently supported.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
          ],
        ),
      )
    : showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _SaleReturnDialog(sale: sale),
      );

class PagePad extends StatelessWidget {
  const PagePad({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    return Padding(
      padding: EdgeInsets.all(width < 600 ? 12 : 20),
      child: child,
    );
  }
}

class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appStoreProvider);
    final preferredPosMode = ref.watch(posOperatingModeProvider);
    final posMode = ref
        .watch(posRoleAccessProvider)
        .asData
        ?.value
        .effectiveMode(preferredPosMode);
    final now = DateTime.now();
    final today = state.sales
        .where((sale) => _sameDay(sale.createdAt, now))
        .toList();
    final todaySales = today.fold<int>(0, (sum, sale) => sum + sale.total);
    final lowStock =
        state.products
            .where((product) => product.stock <= product.minimumStock)
            .toList()
          ..sort((a, b) => a.stock.compareTo(b.stock));

    return PagePad(
      child: ListView(
        children: [
          _DashboardHero(state: state, posRoute: posMode?.route ?? '/settings'),
          const SizedBox(height: 16),
          const Text('Sales figures and charts are based on recent invoices.'),
          LayoutBuilder(
            builder: (context, constraints) => GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: constraints.maxWidth > 1120
                  ? 6
                  : constraints.maxWidth > 720
                  ? 3
                  : 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: constraints.maxWidth > 1120 ? 1.7 : 1.85,
              children: [
                _DashboardMetric(
                  label: "Today's sales",
                  amount: todaySales,
                  detail: 'Today',
                  icon: Icons.trending_up_rounded,
                  tint: const Color(0xFF16885F),
                ),
                _DashboardMetric(
                  label: 'Transactions',
                  value: '${today.length}',
                  detail: 'Completed today',
                  icon: Icons.receipt_long_outlined,
                  tint: const Color(0xFF2679B8),
                ),
                _DashboardMetric(
                  label: 'Gross profit',
                  amount: state.profitLoss?.grossProfit ?? 0,
                  detail: 'Current period',
                  icon: Icons.savings_outlined,
                  tint: AppColors.primary,
                ),
                _DashboardMetric(
                  label: 'Low stock',
                  value: '${lowStock.length}',
                  detail: 'View details',
                  icon: Icons.warning_amber_rounded,
                  tint: const Color(0xFFE97324),
                  onTap: () => context.go('/inventory'),
                ),
                _DashboardMetric(
                  label: 'Expenses',
                  amount: state.profitLoss?.totalExpenses ?? 0,
                  detail: 'View details',
                  icon: Icons.payments_outlined,
                  tint: AppColors.primary,
                  onTap: () => context.go('/reports'),
                ),
                _DashboardMetric(
                  label: 'Total purchases',
                  amount: state.profitLoss?.totalPurchases ?? 0,
                  detail: 'View details',
                  icon: Icons.local_shipping_outlined,
                  tint: const Color(0xFF7650C8),
                  onTap: () => context.go('/purchases'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final recent = _DashboardListPanel(
                title: 'Recent sales',
                icon: Icons.receipt_long_outlined,
                onViewAll: () => context.go('/sales'),
                child: state.sales.isEmpty
                    ? const EmptyState('No sales yet')
                    : Column(
                        children: state.sales
                            .take(5)
                            .map(
                              (sale) => _SaleRow(
                                sale: sale,
                                onTap: () => context.go('/sales'),
                              ),
                            )
                            .toList(),
                      ),
              );
              final stock = _DashboardListPanel(
                title: 'Low stock',
                icon: Icons.warning_amber_rounded,
                iconColor: const Color(0xFFE97324),
                onViewAll: () => context.go('/inventory'),
                child: lowStock.isEmpty
                    ? const EmptyState('Stock levels look good')
                    : Column(
                        children: lowStock
                            .take(5)
                            .map((product) => _LowStockRow(product: product))
                            .toList(),
                      ),
              );
              if (constraints.maxWidth <= 820) {
                return Column(
                  children: [recent, const SizedBox(height: 14), stock],
                );
              }
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 11, child: recent),
                    const SizedBox(width: 14),
                    Expanded(flex: 10, child: stock),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final cards = <Widget>[
                _SalesOverviewCard(sales: state.sales),
                _TopProductsCard(sales: state.sales),
                _PaymentMethodsCard(sales: state.sales),
              ];
              if (constraints.maxWidth <= 1000) {
                return Column(
                  children: [
                    for (var i = 0; i < cards.length; i++) ...[
                      cards[i],
                      if (i < cards.length - 1) const SizedBox(height: 14),
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    Expanded(child: cards[i]),
                    if (i < cards.length - 1) const SizedBox(width: 14),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  static bool _sameDay(DateTime left, DateTime right) =>
      left.year == right.year &&
      left.month == right.month &&
      left.day == right.day;
}

class _DashboardHero extends StatelessWidget {
  const _DashboardHero({required this.state, required this.posRoute});
  final AppState state;
  final String posRoute;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 700 ? 16 : 26),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0C493F), Color(0xFF07362F)],
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x2410231F),
            blurRadius: 26,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final intro = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              StatusBadge(
                context.tr('Store open'),
                color: const Color(0xFF4ED49A),
              ),
              SizedBox(
                height: MediaQuery.sizeOf(context).width < 600 ? 11 : 17,
              ),
              Text(
                '${context.tr('Good morning')}, ${state.user?.name ?? ''} 👋',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                context.tr('Your store is on track. Here’s today at a glance.'),
                style: const TextStyle(color: Colors.white70, fontSize: 14),
              ),
            ],
          );
          final actions = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _HeroAction(
                label: 'New sale',
                icon: Icons.point_of_sale_outlined,
                strong: true,
                onTap: () => context.go(posRoute),
              ),
              const SizedBox(width: 10),
              _HeroAction(
                label: 'Inventory',
                icon: Icons.inventory_2_outlined,
                onTap: () => context.go('/inventory'),
              ),
              const SizedBox(width: 10),
              _HeroAction(
                label: 'Reports',
                icon: Icons.bar_chart_rounded,
                onTap: () => context.go('/reports'),
              ),
            ],
          );
          if (constraints.maxWidth < 720) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                intro,
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _HeroAction(
                        label: 'New sale',
                        icon: Icons.point_of_sale_outlined,
                        strong: true,
                        compact: true,
                        onTap: () => context.go(posRoute),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _HeroAction(
                        label: 'Inventory',
                        icon: Icons.inventory_2_outlined,
                        compact: true,
                        onTap: () => context.go('/inventory'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _HeroAction(
                        label: 'Reports',
                        icon: Icons.bar_chart_rounded,
                        compact: true,
                        onTap: () => context.go('/reports'),
                      ),
                    ),
                  ],
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: intro),
              actions,
            ],
          );
        },
      ),
    );
  }
}

class _HeroAction extends StatelessWidget {
  const _HeroAction({
    required this.label,
    required this.icon,
    required this.onTap,
    this.strong = false,
    this.compact = false,
  });
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool strong;
  final bool compact;

  @override
  Widget build(BuildContext context) => Material(
    color: strong ? AppColors.accent : Colors.white.withValues(alpha: .09),
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 18,
          vertical: compact ? 12 : 15,
        ),
        child: Column(
          children: [
            Icon(icon, color: strong ? AppColors.navy : Colors.white),
            const SizedBox(height: 6),
            Text(
              context.tr(label),
              style: TextStyle(
                color: strong ? AppColors.navy : Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _DashboardMetric extends StatelessWidget {
  const _DashboardMetric({
    required this.label,
    required this.detail,
    required this.icon,
    required this.tint,
    this.onTap,
    this.value,
    this.amount,
  });
  final String label, detail;
  final String? value;
  final int? amount;
  final IconData icon;
  final Color tint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Surface(
    padding: const EdgeInsets.all(14),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: .11),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: tint, size: 22),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr(label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.muted, fontSize: 11),
                ),
                const SizedBox(height: 2),
                if (amount != null)
                  RiyalAmount(
                    amount!,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 18,
                    ),
                  )
                else
                  Text(
                    value ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 18,
                    ),
                  ),
                Text(
                  context.tr(detail),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: onTap == null ? AppColors.muted : AppColors.primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _DashboardListPanel extends StatelessWidget {
  const _DashboardListPanel({
    required this.title,
    required this.icon,
    required this.onViewAll,
    required this.child,
    this.iconColor = AppColors.primary,
  });
  final String title;
  final IconData icon;
  final Color iconColor;
  final VoidCallback onViewAll;
  final Widget child;

  @override
  Widget build(BuildContext context) => Surface(
    padding: EdgeInsets.zero,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 11),
          child: Row(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: iconColor.withValues(alpha: .1),
                child: Icon(icon, color: iconColor, size: 17),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  context.tr(title),
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
                  ),
                ),
              ),
              OutlinedButton(
                onPressed: onViewAll,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 33),
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                ),
                child: Text(context.tr('View all')),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        child,
      ],
    ),
  );
}

class _SaleRow extends StatelessWidget {
  const _SaleRow({required this.sale, required this.onTap});
  final Sale sale;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 58),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFFE8ECEA))),
      ),
      child: Row(
        children: [
          const CircleAvatar(
            radius: 18,
            backgroundColor: Color(0xFFE3F3EE),
            child: Icon(
              Icons.receipt_long_outlined,
              color: AppColors.primary,
              size: 18,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sale.invoiceNo,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  sale.customer.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.muted, fontSize: 11),
                ),
              ],
            ),
          ),
          Text(
            '${sale.createdAt.hour.toString().padLeft(2, '0')}:${sale.createdAt.minute.toString().padLeft(2, '0')}',
            style: const TextStyle(color: AppColors.muted, fontSize: 11),
          ),
          const SizedBox(width: 20),
          SizedBox(
            width: 78,
            child: RiyalAmount(
              sale.total,
              textAlign: TextAlign.end,
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
          const SizedBox(width: 6),
          const Icon(Icons.chevron_right, size: 18),
        ],
      ),
    ),
  );
}

class _LowStockRow extends StatelessWidget {
  const _LowStockRow({required this.product});
  final Product product;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 58),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: Color(0xFFE8ECEA))),
    ),
    child: Row(
      children: [
        SizedBox(width: 38, height: 38, child: ProductImage(product.imageUrl)),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                product.displayName(context.isArabic),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              Text(
                '${context.tr('Minimum')} ${product.minimumStock}',
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
            ],
          ),
        ),
        StatusBadge(
          '${formatQuantity(product.stock)} left',
          color: AppColors.danger,
        ),
      ],
    ),
  );
}

class _AnalyticsCard extends StatelessWidget {
  const _AnalyticsCard({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                context.tr(title),
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFFDDE4E1)),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                context.tr('This week'),
                style: const TextStyle(fontSize: 11),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        child,
      ],
    ),
  );
}

class _SalesOverviewCard extends StatelessWidget {
  const _SalesOverviewCard({required this.sales});
  final List<Sale> sales;

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final values = List<int>.generate(7, (index) {
      final day = DateTime(
        today.year,
        today.month,
        today.day,
      ).subtract(Duration(days: 6 - index));
      return sales
          .where(
            (sale) =>
                sale.createdAt.year == day.year &&
                sale.createdAt.month == day.month &&
                sale.createdAt.day == day.day,
          )
          .fold<int>(0, (sum, sale) => sum + sale.total);
    });
    return _AnalyticsCard(
      title: 'Sales overview',
      child: SizedBox(
        height: 145,
        child: CustomPaint(painter: _SalesLinePainter(values)),
      ),
    );
  }
}

class _SalesLinePainter extends CustomPainter {
  const _SalesLinePainter(this.values);
  final List<int> values;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = const Color(0xFFE8ECEA);
    for (var i = 0; i < 4; i++) {
      final y = 8 + (size.height - 20) * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final maximum = math.max(1, values.fold<int>(0, math.max));
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - 12 - (size.height - 28) * values[i] / maximum;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.primary
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SalesLinePainter oldDelegate) =>
      oldDelegate.values != values;
}

class _TopProductsCard extends StatelessWidget {
  const _TopProductsCard({required this.sales});
  final List<Sale> sales;

  @override
  Widget build(BuildContext context) {
    final totals = <String, ({Product product, int value})>{};
    for (final sale in sales) {
      for (final line in sale.items) {
        final current = totals[line.product.id];
        totals[line.product.id] = (
          product: line.product,
          value: (current?.value ?? 0) + line.total,
        );
      }
    }
    final rows = totals.values.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final maximum = rows.isEmpty ? 1 : math.max(1, rows.first.value);
    return _AnalyticsCard(
      title: 'Top selling products',
      child: SizedBox(
        height: 145,
        child: rows.isEmpty
            ? const EmptyState('No sales yet')
            : Column(
                children: rows.take(3).map((row) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 36,
                          height: 36,
                          child: ProductImage(row.product.imageUrl),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      row.product.displayName(context.isArabic),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    money(row.value),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              LinearProgressIndicator(
                                value: row.value / maximum,
                                minHeight: 5,
                                borderRadius: BorderRadius.circular(10),
                                backgroundColor: const Color(0xFFE7ECEA),
                                color: AppColors.primary,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
      ),
    );
  }
}

class _PaymentMethodsCard extends StatelessWidget {
  const _PaymentMethodsCard({required this.sales});
  final List<Sale> sales;

  @override
  Widget build(BuildContext context) {
    final totals = <String, int>{};
    for (final sale in sales) {
      totals.update(
        sale.paymentMethod,
        (value) => value + sale.total,
        ifAbsent: () => sale.total,
      );
    }
    final entries = totals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final total = math.max(
      1,
      entries.fold<int>(0, (sum, item) => sum + item.value),
    );
    const colors = [
      AppColors.primary,
      Color(0xFF4E7EB8),
      Color(0xFF66C4A4),
      AppColors.accent,
    ];
    return _AnalyticsCard(
      title: 'Payment methods',
      child: SizedBox(
        height: 145,
        child: entries.isEmpty
            ? const EmptyState('No payments yet')
            : Row(
                children: [
                  SizedBox(
                    width: 110,
                    height: 110,
                    child: CustomPaint(
                      painter: _DonutPainter(
                        values: entries.map((entry) => entry.value).toList(),
                        colors: colors,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (var i = 0; i < math.min(entries.length, 4); i++)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 5),
                            child: Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: colors[i],
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    context.tr(entries[i].key),
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ),
                                Text(
                                  '${(entries[i].value * 100 / total).round()}%',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  const _DonutPainter({required this.values, required this.colors});
  final List<int> values;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final total = math.max(1, values.fold<int>(0, (sum, value) => sum + value));
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = math.pi * 2 * values[i] / total;
      canvas.drawArc(
        (Offset.zero & size).deflate(12),
        start,
        sweep,
        false,
        Paint()
          ..color = colors[i % colors.length]
          ..style = PaintingStyle.stroke
          ..strokeWidth = 18,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter oldDelegate) =>
      oldDelegate.values != values;
}

class ProductsScreen extends ConsumerStatefulWidget {
  const ProductsScreen({super.key});
  @override
  ConsumerState<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends ConsumerState<ProductsScreen> {
  final _searchController = TextEditingController();
  final _minStockController = TextEditingController();
  final _maxStockController = TextEditingController();
  final _minPriceController = TextEditingController();
  final _maxPriceController = TextEditingController();
  String query = '';
  String categoryId = 'all';
  String status = 'all';
  String sortBy = 'name';
  bool onlyActive = false;
  int page = 0;
  static const pageSize = 9;

  @override
  void dispose() {
    _searchController.dispose();
    _minStockController.dispose();
    _maxStockController.dispose();
    _minPriceController.dispose();
    _maxPriceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStoreProvider);
    final vanCatalogOnly =
        ref.watch(posRoleAccessProvider).asData?.value.isVanSalesUser == true;
    final normalizedQuery = query.trim().toLowerCase();
    final minStock = int.tryParse(_minStockController.text);
    final maxStock = int.tryParse(_maxStockController.text);
    final minPrice = double.tryParse(_minPriceController.text);
    final maxPrice = double.tryParse(_maxPriceController.text);
    final rows = s.products.where((product) {
      final matchesQuery =
          normalizedQuery.isEmpty ||
          product.name.toLowerCase().contains(normalizedQuery) ||
          product.nameEn.toLowerCase().contains(normalizedQuery) ||
          product.nameAr.toLowerCase().contains(normalizedQuery) ||
          product.sku.toLowerCase().contains(normalizedQuery) ||
          product.barcode.toLowerCase().contains(normalizedQuery);
      final matchesCategory =
          categoryId == 'all' || product.categoryId == categoryId;
      final matchesStatus = switch (status) {
        'active' => product.active,
        'inactive' => !product.active,
        'low' => product.stock > 0 && product.stock <= product.minimumStock,
        'out' => product.stock <= 0,
        _ => true,
      };
      final matchesStock =
          (minStock == null || product.stock >= minStock) &&
          (maxStock == null || product.stock <= maxStock);
      final matchesPrice =
          (minPrice == null || product.sellingPrice >= minPrice) &&
          (maxPrice == null || product.sellingPrice <= maxPrice);
      return matchesQuery &&
          matchesCategory &&
          matchesStatus &&
          matchesStock &&
          matchesPrice &&
          (!onlyActive || product.active);
    }).toList();
    rows.sort(switch (sortBy) {
      'price_low' => (a, b) => a.sellingPrice.compareTo(b.sellingPrice),
      'price_high' => (a, b) => b.sellingPrice.compareTo(a.sellingPrice),
      'stock_low' => (a, b) => a.stock.compareTo(b.stock),
      _ =>
        (a, b) => a
            .displayName(context.isArabic)
            .toLowerCase()
            .compareTo(b.displayName(context.isArabic).toLowerCase()),
    });
    final totalPages = rows.isEmpty ? 1 : (rows.length / pageSize).ceil();
    final safePage = page.clamp(0, totalPages - 1);
    final start = safePage * pageSize;
    final visibleRows = rows.skip(start).take(pageSize).toList(growable: false);
    final lowStock = s.products
        .where(
          (product) =>
              product.stock > 0 && product.stock <= product.minimumStock,
        )
        .length;
    final outOfStock = s.products.where((product) => product.stock <= 0).length;
    final stockValue = s.products.fold<int>(
      0,
      (value, product) =>
          value +
          (product.purchasePrice * (product.stock > 0 ? product.stock : 0))
              .round(),
    );
    final mobile = MediaQuery.sizeOf(context).width < 700;

    final productGrid = _productGrid(
      rows,
      visibleRows,
      catalogOnly: vanCatalogOnly,
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mobile)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(
                child: PageTitle(
                  'Products',
                  subtitle: 'Manage pricing, stock and barcodes.',
                ),
              ),
              const SizedBox(width: 10),
              if (!vanCatalogOnly)
                FilledButton.icon(
                  onPressed: () => context.go('/products/create'),
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(context.tr('New product')),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                ),
            ],
          )
        else
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 12,
            children: [
              const PageTitle(
                'Products',
                subtitle: 'Manage pricing, stock and barcodes.',
              ),
              if (!vanCatalogOnly)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => context.go('/products/import'),
                      icon: const Icon(Icons.upload_file_outlined),
                      label: Text(context.tr('Import')),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => context.go('/products/bulk'),
                      icon: const Icon(Icons.edit_note_outlined),
                      label: Text(context.tr('Bulk update')),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => context.go('/products/quick'),
                      icon: const Icon(Icons.bolt_outlined),
                      label: Text(context.tr('Quick add')),
                    ),
                    FilledButton.icon(
                      onPressed: () => context.go('/products/create'),
                      icon: const Icon(Icons.add),
                      label: Text(context.tr('New product')),
                    ),
                  ],
                ),
            ],
          ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = mobile
                ? 4
                : constraints.maxWidth >= 900
                ? 4
                : constraints.maxWidth >= 520
                ? 2
                : 1;
            final cardWidth =
                (constraints.maxWidth - ((columns - 1) * 10)) / columns;
            return GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: columns,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: cardWidth / (mobile ? 86 : 72),
              children: [
                _productMetric(
                  'Total Products',
                  '${s.products.length}',
                  Icons.inventory_2_outlined,
                  AppColors.primary,
                ),
                _productMetric(
                  'Low Stock',
                  '$lowStock',
                  Icons.warning_amber_rounded,
                  const Color(0xFFD88900),
                ),
                _productMetric(
                  'Out of Stock',
                  '$outOfStock',
                  Icons.remove_shopping_cart_outlined,
                  AppColors.danger,
                ),
                _productMetric(
                  'Total Stock Value',
                  money(stockValue),
                  Icons.account_balance_wallet_outlined,
                  const Color(0xFF286B9B),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 14),
        Surface(
          padding: const EdgeInsets.all(12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 760;
              final search = TextField(
                controller: _searchController,
                onChanged: (value) => setState(() {
                  query = value;
                  page = 0;
                }),
                decoration: InputDecoration(
                  hintText: context.tr('Search name, SKU or barcode'),
                  prefixIcon: const Icon(Icons.search_rounded),
                  isDense: true,
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: context.tr('Clear search'),
                          onPressed: () => setState(() {
                            _searchController.clear();
                            query = '';
                            page = 0;
                          }),
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              );
              final filters = Row(
                children: [
                  Expanded(child: _categoryFilter(s)),
                  const SizedBox(width: 8),
                  Expanded(child: _statusFilter()),
                ],
              );
              if (mobile) {
                return Column(
                  children: [
                    search,
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _mobileFilterButton(
                            Icons.category_outlined,
                            categoryId == 'all'
                                ? 'Categories'
                                : _categoryName(s),
                            () => _showMobileFilters(s),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _mobileFilterButton(
                            Icons.check_circle_outline,
                            status == 'all' ? 'Status' : _statusName(status),
                            () => _showMobileFilters(s),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _mobileFilterButton(
                            Icons.filter_alt_outlined,
                            'Filters',
                            () => _showMobileFilters(s),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              }
              return compact
                  ? Column(
                      children: [search, const SizedBox(height: 9), filters],
                    )
                  : Row(
                      children: [
                        Expanded(flex: 3, child: search),
                        const SizedBox(width: 10),
                        Expanded(flex: 2, child: filters),
                      ],
                    );
            },
          ),
        ),
        const SizedBox(height: 14),
        if (mobile)
          SizedBox(
            height: rows.isEmpty
                ? 180
                : (((visibleRows.length / 2).ceil() * 222) - 12).toDouble(),
            child: productGrid,
          )
        else
          Expanded(child: productGrid),
        const SizedBox(height: 12),
        _pagination(rows.length, safePage, totalPages, mobile: mobile),
      ],
    );

    return Padding(
      padding: EdgeInsets.all(mobile ? 12 : 20),
      child: mobile ? SingleChildScrollView(child: content) : content,
    );
  }

  Widget _productGrid(
    List<Product> rows,
    List<Product> visibleRows, {
    required bool catalogOnly,
  }) {
    if (rows.isEmpty) {
      return const EmptyState('No products match these filters');
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final mobile = MediaQuery.sizeOf(context).width < 700;
        final columns = mobile
            ? 2
            : constraints.maxWidth >= 900
            ? 3
            : constraints.maxWidth >= 580
            ? 2
            : 1;
        return GridView.builder(
          padding: EdgeInsets.zero,
          physics: MediaQuery.sizeOf(context).width < 700
              ? const NeverScrollableScrollPhysics()
              : null,
          itemCount: visibleRows.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisExtent: mobile ? 210 : (columns == 1 ? 178 : 160),
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
          ),
          itemBuilder: (_, index) => mobile
              ? _mobileProductCard(visibleRows[index], catalogOnly: catalogOnly)
              : _productCard(visibleRows[index], catalogOnly: catalogOnly),
        );
      },
    );
  }

  Widget _productMetric(
    String label,
    String value,
    IconData icon,
    Color color,
  ) {
    final mobile = MediaQuery.sizeOf(context).width < 700;
    return Surface(
      padding: EdgeInsets.symmetric(
        horizontal: mobile ? 7 : 12,
        vertical: mobile ? 7 : 9,
      ),
      child: Flex(
        direction: mobile ? Axis.vertical : Axis.horizontal,
        mainAxisAlignment: mobile
            ? MainAxisAlignment.center
            : MainAxisAlignment.start,
        crossAxisAlignment: mobile
            ? CrossAxisAlignment.start
            : CrossAxisAlignment.center,
        children: [
          Container(
            width: mobile ? 28 : 34,
            height: mobile ? 28 : 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, color: color, size: mobile ? 15 : 18),
          ),
          SizedBox(width: mobile ? 0 : 9, height: mobile ? 4 : 0),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: mobile ? 12 : 17,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: mobile ? 7 : 10,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _categoryName(AppState state) {
    for (final category in state.categories) {
      if (category.id == categoryId) return context.tr(category.name);
    }
    return 'Categories';
  }

  String _statusName(String value) => switch (value) {
    'active' => 'Active',
    'inactive' => 'Inactive',
    'low' => 'Low stock',
    'out' => 'Out of stock',
    _ => 'Status',
  };

  Widget _mobileFilterButton(
    IconData icon,
    String label,
    VoidCallback onPressed,
  ) => OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 8),
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 17),
        const SizedBox(width: 5),
        Flexible(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 2),
        const Icon(Icons.keyboard_arrow_down, size: 16),
      ],
    ),
  );

  Widget _categoryFilter(AppState state) => DropdownButtonFormField<String>(
    initialValue: categoryId,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: context.tr('Category'),
      prefixIcon: Icon(Icons.category_outlined, size: 19),
      isDense: true,
    ),
    items: [
      const DropdownMenuItem(value: 'all', child: Text('All categories')),
      for (final category in state.categories)
        DropdownMenuItem(
          value: category.id,
          child: Text(context.tr(category.name)),
        ),
    ],
    onChanged: (value) => setState(() {
      categoryId = value ?? 'all';
      page = 0;
    }),
  );

  Widget _statusFilter() => DropdownButtonFormField<String>(
    initialValue: status,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: context.tr('Status'),
      prefixIcon: Icon(Icons.flag_outlined, size: 19),
      isDense: true,
    ),
    items: const [
      DropdownMenuItem(value: 'all', child: Text('All statuses')),
      DropdownMenuItem(value: 'active', child: Text('Active')),
      DropdownMenuItem(value: 'inactive', child: Text('Inactive')),
      DropdownMenuItem(value: 'low', child: Text('Low stock')),
      DropdownMenuItem(value: 'out', child: Text('Out of stock')),
    ],
    onChanged: (value) => setState(() {
      status = value ?? 'all';
      page = 0;
    }),
  );

  Widget _mobileProductCard(Product product, {required bool catalogOnly}) {
    final out = product.stock <= 0;
    final low = !out && product.stock <= product.minimumStock;
    final stockColor = !product.active
        ? AppColors.muted
        : out
        ? AppColors.danger
        : low
        ? const Color(0xFFD88900)
        : const Color(0xFF16814E);
    final statusLabel = !product.active
        ? 'Inactive'
        : out
        ? 'Out of stock'
        : low
        ? 'Low stock'
        : 'In stock';
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(13),
        side: const BorderSide(color: Color(0xFFE1E8E5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: catalogOnly
            ? null
            : () => context.go('/products/edit', extra: product),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Stack(
                children: [
                  Center(
                    child: ProductImage(
                      product.imageUrl,
                      width: 78,
                      height: 78,
                      fit: BoxFit.contain,
                    ),
                  ),
                  if (!catalogOnly)
                    PositionedDirectional(
                      end: -8,
                      top: -8,
                      child: PopupMenuButton<String>(
                        tooltip: context.tr('Product actions'),
                        onSelected: (action) => _productAction(product, action),
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'edit',
                            child: Text('Edit'),
                          ),
                          PopupMenuItem(
                            value: 'status',
                            child: Text(
                              product.active ? 'Deactivate' : 'Activate',
                            ),
                          ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('Delete product'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              Text(
                product.displayName(context.isArabic),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                'SKU: ${product.sku}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.muted, fontSize: 8),
              ),
              const SizedBox(height: 7),
              Row(
                children: [
                  Expanded(
                    child: RiyalAmount(
                      product.sellingPrice,
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: stockColor.withValues(alpha: .1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${formatQuantity(product.stock)} ${product.unit}',
                      style: TextStyle(
                        color: stockColor,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: stockColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        color: stockColor,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        context.go('/products/edit', extra: product),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      backgroundColor: const Color(0xFFEAF5F1),
                    ),
                    child: const Text('View', style: TextStyle(fontSize: 9)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showMobileFilters(AppState state) async {
    var draftCategory = categoryId;
    var draftStatus = status;
    var draftSort = sortBy;
    var draftOnlyActive = onlyActive;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => FractionallySizedBox(
          heightFactor: .9,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFCBD4D0),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 10, 14, 8),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.arrow_back),
                    ),
                    const Text(
                      'Filters',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setSheetState(() {
                        draftCategory = 'all';
                        draftStatus = 'all';
                        draftSort = 'name';
                        draftOnlyActive = false;
                        _minStockController.clear();
                        _maxStockController.clear();
                        _minPriceController.clear();
                        _maxPriceController.clear();
                      }),
                      child: const Text('Reset'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Categories',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        initialValue: draftCategory,
                        items: [
                          const DropdownMenuItem(
                            value: 'all',
                            child: Text('All categories'),
                          ),
                          for (final category in state.categories)
                            DropdownMenuItem(
                              value: category.id,
                              child: Text(context.tr(category.name)),
                            ),
                        ],
                        onChanged: (value) =>
                            setSheetState(() => draftCategory = value ?? 'all'),
                      ),
                      const SizedBox(height: 22),
                      const Text(
                        'Status',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      RadioGroup<String>(
                        groupValue: draftStatus,
                        onChanged: (value) =>
                            setSheetState(() => draftStatus = value ?? 'all'),
                        child: Column(
                          children: [
                            for (final option in const [
                              ('all', 'All'),
                              ('active', 'In stock'),
                              ('low', 'Low stock'),
                              ('out', 'Out of stock'),
                            ])
                              RadioListTile<String>(
                                value: option.$1,
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                title: Text(option.$2),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      _rangeFields(
                        'Stock range',
                        _minStockController,
                        _maxStockController,
                      ),
                      const SizedBox(height: 18),
                      _rangeFields(
                        'Price range',
                        _minPriceController,
                        _maxPriceController,
                      ),
                      const SizedBox(height: 18),
                      const Text(
                        'Sort by',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        initialValue: draftSort,
                        items: const [
                          DropdownMenuItem(
                            value: 'name',
                            child: Text('Name (A to Z)'),
                          ),
                          DropdownMenuItem(
                            value: 'price_low',
                            child: Text('Price: Low to high'),
                          ),
                          DropdownMenuItem(
                            value: 'price_high',
                            child: Text('Price: High to low'),
                          ),
                          DropdownMenuItem(
                            value: 'stock_low',
                            child: Text('Stock: Low to high'),
                          ),
                        ],
                        onChanged: (value) =>
                            setSheetState(() => draftSort = value ?? 'name'),
                      ),
                      const SizedBox(height: 14),
                      CheckboxListTile(
                        value: draftOnlyActive,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Only active products'),
                        onChanged: (value) => setSheetState(
                          () => draftOnlyActive = value ?? false,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(sheetContext),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () {
                          setState(() {
                            categoryId = draftCategory;
                            status = draftStatus;
                            sortBy = draftSort;
                            onlyActive = draftOnlyActive;
                            page = 0;
                          });
                          Navigator.pop(sheetContext);
                        },
                        child: const Text('Apply filters'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rangeFields(
    String label,
    TextEditingController minimum,
    TextEditingController maximum,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: minimum,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(hintText: context.tr('Min')),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: Text('–'),
          ),
          Expanded(
            child: TextField(
              controller: maximum,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(hintText: context.tr('Max')),
            ),
          ),
        ],
      ),
    ],
  );

  Widget _productCard(Product product, {required bool catalogOnly}) {
    final out = product.stock <= 0;
    final low = !out && product.stock <= product.minimumStock;
    final stockColor = !product.active
        ? AppColors.muted
        : out
        ? AppColors.danger
        : low
        ? const Color(0xFFD88900)
        : const Color(0xFF16814E);
    final statusLabel = !product.active
        ? 'Inactive'
        : out
        ? 'Out of stock'
        : low
        ? 'Low stock'
        : 'In stock';

    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE1E8E5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: catalogOnly
            ? null
            : () => context.go('/products/edit', extra: product),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 68,
                    height: 68,
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF7F9F8),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: ProductImage(
                      product.imageUrl,
                      width: 58,
                      height: 58,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          product.displayName(context.isArabic),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'SKU: ${product.sku}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 10,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          money(product.sellingPrice),
                          style: const TextStyle(
                            color: AppColors.primary,
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: context.tr('Product actions'),
                    padding: EdgeInsets.zero,
                    onSelected: (action) => _productAction(product, action),
                    itemBuilder: (_) => [
                      const PopupMenuItem(value: 'edit', child: Text('Edit')),
                      PopupMenuItem(
                        value: 'status',
                        child: Text(product.active ? 'Deactivate' : 'Activate'),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete product'),
                      ),
                    ],
                  ),
                ],
              ),
              const Spacer(),
              const Divider(height: 16),
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: stockColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    statusLabel,
                    style: TextStyle(
                      color: stockColor,
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${formatQuantity(product.stock)} ${product.unit}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(width: 9),
                  if (!catalogOnly)
                    IconButton(
                      tooltip: context.tr('Edit product'),
                      onPressed: () =>
                          context.go('/products/edit', extra: product),
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pagination(
    int total,
    int currentPage,
    int totalPages, {
    bool mobile = false,
  }) => Container(
    height: mobile ? 96 : 48,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: const Color(0xFFE1E8E5)),
      borderRadius: BorderRadius.circular(12),
    ),
    child: mobile
        ? Column(
            children: [
              Text(
                total == 0
                    ? '0 products'
                    : 'Showing ${currentPage * pageSize + 1}–${(currentPage * pageSize + pageSize).clamp(0, total)} of $total products',
                style: const TextStyle(color: AppColors.muted, fontSize: 10),
              ),
              const SizedBox(height: 5),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _pageButton(
                    Icons.first_page_rounded,
                    currentPage == 0 ? null : () => setState(() => page = 0),
                  ),
                  _pageButton(
                    Icons.chevron_left_rounded,
                    currentPage == 0
                        ? null
                        : () => setState(() => page = currentPage - 1),
                  ),
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${currentPage + 1}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    child: Text(
                      'of $totalPages',
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                  _pageButton(
                    Icons.chevron_right_rounded,
                    currentPage >= totalPages - 1
                        ? null
                        : () => setState(() => page = currentPage + 1),
                  ),
                  _pageButton(
                    Icons.last_page_rounded,
                    currentPage >= totalPages - 1
                        ? null
                        : () => setState(() => page = totalPages - 1),
                  ),
                ],
              ),
            ],
          )
        : Row(
            children: [
              Text(
                total == 0
                    ? '0 products'
                    : 'Showing ${currentPage * pageSize + 1}–${(currentPage * pageSize + pageSize).clamp(0, total)} of $total',
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
              const Spacer(),
              IconButton(
                tooltip: context.tr('Previous page'),
                onPressed: currentPage == 0
                    ? null
                    : () => setState(() => page = currentPage - 1),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFEAF5F1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${currentPage + 1} / $totalPages',
                  style: const TextStyle(
                    color: AppColors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                tooltip: context.tr('Next page'),
                onPressed: currentPage >= totalPages - 1
                    ? null
                    : () => setState(() => page = currentPage + 1),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
  );

  Widget _pageButton(IconData icon, VoidCallback? onPressed) => IconButton(
    visualDensity: VisualDensity.compact,
    onPressed: onPressed,
    icon: Icon(icon, size: 19),
  );

  Future<void> _productAction(Product product, String action) async {
    if (action == 'edit') {
      context.go('/products/edit', extra: product);
      return;
    }
    if (action == 'status') {
      try {
        await ref
            .read(backendControllerProvider.notifier)
            .updateProductStatus(product, !product.active);
        if (mounted)
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                product.active ? 'Product deactivated.' : 'Product activated.',
              ),
            ),
          );
      } on ApiException catch (error) {
        if (mounted)
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(error.message)));
      }
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete product?'),
        content: Text(
          '“${product.name}” can only be deleted if it has no transaction history. Otherwise deactivate it instead.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(backendControllerProvider.notifier).deleteProduct(product);
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Product deleted.')));
    } on ApiException catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }
}

class CategoriesScreen extends ConsumerStatefulWidget {
  const CategoriesScreen({super.key});
  @override
  ConsumerState<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends ConsumerState<CategoriesScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStoreProvider);
    return PagePad(
      child: Column(
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 10,
            children: [
              const PageTitle(
                'Categories',
                subtitle: 'Organize products for faster checkout.',
              ),
              OutlinedButton.icon(
                onPressed: _busy || s.categories.length < 2
                    ? null
                    : () => _showCategoryOrder(),
                icon: const Icon(Icons.swap_vert_rounded),
                label: const Text('Reorder'),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : () => _showEditor(),
                icon: const Icon(Icons.add_rounded),
                label: const Text('New category'),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: LayoutBuilder(
              builder: (_, c) => GridView.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: c.maxWidth > 900
                      ? 4
                      : c.maxWidth > 500
                      ? 3
                      : 2,
                  mainAxisExtent: 130,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                ),
                itemCount: s.categories.length,
                itemBuilder: (_, i) {
                  final cat = s.categories[i];
                  final count = s.products
                      .where((p) => p.categoryId == cat.id)
                      .length;
                  return Surface(
                    child: Stack(
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.category_outlined, size: 26),
                            const Spacer(),
                            Text(
                              context.tr(cat.name),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              '$count products • ${cat.subCategories.length} subcategories',
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        Positioned(
                          right: -8,
                          top: -10,
                          child: PopupMenuButton<String>(
                            onSelected: (action) {
                              if (action == 'manage') _showSubcategories(cat);
                              if (action == 'sub') _showEditor(parent: cat);
                              if (action == 'edit') _showEditor(category: cat);
                              if (action == 'delete') _deleteCategory(cat);
                            },
                            itemBuilder: (_) => [
                              if (cat.subCategories.isNotEmpty)
                                const PopupMenuItem(
                                  value: 'manage',
                                  child: Text('Manage subcategories'),
                                ),
                              PopupMenuItem(
                                value: 'sub',
                                child: Text('Add subcategory'),
                              ),
                              PopupMenuItem(value: 'edit', child: Text('Edit')),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text('Delete / replace'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showCategoryOrder({Category? parent}) async {
    final current = ref.read(appStoreProvider).categories;
    final items = parent == null
        ? current
        : current.firstWhere((item) => item.id == parent.id).subCategories;
    final ordered = await showDialog<List<Category>>(
      context: context,
      builder: (_) => _CategoryOrderDialog(
        title: parent == null
            ? 'Reorder categories'
            : 'Reorder ${_categoryLabel(parent)} subcategories',
        categories: items,
      ),
    );
    if (ordered == null || !mounted) return;
    final previous = ref.read(appStoreProvider).categories;
    final optimistic = parent == null
        ? [
            for (var i = 0; i < ordered.length; i++)
              ordered[i].copyWith(sortOrder: i),
          ]
        : [
            for (final category in previous)
              category.id == parent.id
                  ? category.copyWith(
                      subCategories: [
                        for (var i = 0; i < ordered.length; i++)
                          ordered[i].copyWith(sortOrder: i),
                      ],
                    )
                  : category,
          ];
    ref.read(appStoreProvider.notifier).replaceCategories(optimistic);
    setState(() => _busy = true);
    try {
      final version = items.isEmpty ? 1 : items.first.orderVersion;
      final nextVersion = await _withToken(
        (token) => ref
            .read(apiProvider)
            .reorderCategories(
              accessToken: token,
              parentId: parent?.id,
              orderedIds: ordered.map((item) => item.id).toList(),
              expectedVersion: version,
            ),
      );
      final saved = parent == null
          ? [
              for (var i = 0; i < ordered.length; i++)
                ordered[i].copyWith(sortOrder: i, orderVersion: nextVersion),
            ]
          : [
              for (final category in optimistic)
                category.id == parent.id
                    ? category.copyWith(
                        subCategories: [
                          for (var i = 0; i < ordered.length; i++)
                            ordered[i].copyWith(
                              sortOrder: i,
                              orderVersion: nextVersion,
                            ),
                        ],
                      )
                    : category,
            ];
      ref.read(appStoreProvider.notifier).replaceCategories(saved);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Category order saved.')));
      }
    } catch (error) {
      ref.read(appStoreProvider.notifier).replaceCategories(previous);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save category order: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<T> _withToken<T>(Future<T> Function(String token) action) async {
    final token = await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty || token == 'offline-local-session') {
      throw const ApiException('Category ordering requires an online session.');
    }
    try {
      return await action(token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      return action(
        await ref.read(authControllerProvider.notifier).refreshAccessToken(),
      );
    }
  }

  Future<void> _showEditor({Category? category, Category? parent}) async {
    final name = TextEditingController(
      text: category?.nameEn.isNotEmpty == true
          ? category!.nameEn
          : category?.name ?? '',
    );
    final arabic = TextEditingController(text: category?.nameAr ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          category == null
              ? (parent == null ? 'Create category' : 'Create subcategory')
              : 'Edit category',
        ),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: context.tr('English name *'),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: arabic,
                textDirection: TextDirection.rtl,
                decoration: InputDecoration(
                  labelText: context.tr('Arabic name (optional)'),
                ),
              ),
              if (parent != null)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Parent: ${parent.name}',
                      style: const TextStyle(color: AppColors.muted),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (saved != true || name.text.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final controller = ref.read(backendControllerProvider.notifier);
      if (category == null) {
        await controller.createCategory(
          name: name.text.trim(),
          nameAr: arabic.text.trim(),
          parentId: parent?.id,
        );
      } else {
        await controller.updateCategory(
          id: category.id,
          name: name.text.trim(),
          nameAr: arabic.text.trim(),
        );
      }
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Category saved.')));
    } on ApiException catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
      name.dispose();
      arabic.dispose();
    }
  }

  Future<void> _deleteCategory(Category category) async {
    final state = ref.read(appStoreProvider);
    final parent = state.categories
        .where((item) => item.subCategories.any((sub) => sub.id == category.id))
        .firstOrNull;
    final options = (parent?.subCategories ?? state.categories)
        .where((item) => item.id != category.id)
        .toList();
    String? replacementId;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (_, setDialogState) => AlertDialog(
          title: const Text('Delete or replace category'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Delete “${category.name}”. If it is in use, select a compatible replacement.',
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: replacementId,
                  decoration: InputDecoration(
                    labelText: context.tr('Replacement (if required)'),
                  ),
                  items: options
                      .map(
                        (item) => DropdownMenuItem(
                          value: item.id,
                          child: Text(item.name),
                        ),
                      )
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => replacementId = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              child: const Text('Delete'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(backendControllerProvider.notifier)
          .deleteCategory(id: category.id, replacementId: replacementId);
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Category deleted.')));
    } on ApiException catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showSubcategories(Category parent) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${_categoryLabel(parent)} subcategories'),
        content: SizedBox(
          width: 480,
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: parent.subCategories.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, index) {
              final sub = parent.subCategories[index];
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_categoryLabel(sub)),
                trailing: PopupMenuButton<String>(
                  onSelected: (action) {
                    Navigator.pop(dialogContext);
                    if (action == 'edit') _showEditor(category: sub);
                    if (action == 'delete') _deleteCategory(sub);
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Edit')),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete / replace'),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          if (parent.subCategories.length > 1)
            TextButton.icon(
              onPressed: () {
                Navigator.pop(dialogContext);
                _showCategoryOrder(parent: parent);
              },
              icon: const Icon(Icons.swap_vert_rounded),
              label: const Text('Reorder'),
            ),
          TextButton.icon(
            onPressed: () {
              Navigator.pop(dialogContext);
              _showEditor(parent: parent);
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add subcategory'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  String _categoryLabel(Category category) {
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    if (arabic && category.nameAr.trim().isNotEmpty) return category.nameAr;
    if (category.nameEn.trim().isNotEmpty) return category.nameEn;
    return context.tr(category.name);
  }
}

class _CategoryOrderDialog extends StatefulWidget {
  const _CategoryOrderDialog({required this.title, required this.categories});

  final String title;
  final List<Category> categories;

  @override
  State<_CategoryOrderDialog> createState() => _CategoryOrderDialogState();
}

class _CategoryOrderDialogState extends State<_CategoryOrderDialog> {
  late final List<Category> _items = [...widget.categories];

  void _move(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex--;
      final item = _items.removeAt(oldIndex);
      _items.insert(newIndex.clamp(0, _items.length), item);
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 520,
      height: math.min(520, 76.0 * _items.length),
      child: ReorderableListView.builder(
        buildDefaultDragHandles: false,
        itemCount: _items.length,
        onReorder: _move,
        itemBuilder: (_, index) {
          final item = _items[index];
          return ListTile(
            key: ValueKey(item.id),
            contentPadding: EdgeInsets.zero,
            leading: ReorderableDragStartListener(
              index: index,
              child: const Padding(
                padding: EdgeInsets.all(10),
                child: Icon(Icons.drag_indicator_rounded),
              ),
            ),
            title: Text(item.name),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Move up',
                  onPressed: index == 0 ? null : () => _move(index, index - 1),
                  icon: const Icon(Icons.keyboard_arrow_up),
                ),
                IconButton(
                  tooltip: 'Move down',
                  onPressed: index == _items.length - 1
                      ? null
                      : () => _move(index, index + 2),
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
              ],
            ),
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _items),
        child: const Text('Save order'),
      ),
    ],
  );
}

class LegacyPurchasesScreen extends ConsumerWidget {
  const LegacyPurchasesScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStoreProvider);
    return PagePad(
      child: Column(
        children: [
          const PageTitle(
            'Purchases',
            subtitle: 'Purchase APIs are not available in Connector.',
          ),
          const SizedBox(height: 18),
          Expanded(
            child: Surface(
              child: s.purchases.isEmpty
                  ? const EmptyState(
                      'BACKEND CHANGE REQUIRED: No purchase API is available.',
                    )
                  : ListView.separated(
                      itemCount: s.purchases.length,
                      separatorBuilder: (_, __) => const Divider(),
                      itemBuilder: (_, i) {
                        final p = s.purchases[i];
                        return ListTile(
                          title: Text(
                            p.invoiceNo,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            '${p.supplier.name} • ${p.items.length} lines',
                          ),
                          trailing: Text(
                            money(p.total),
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

final _inventoryPageProvider = FutureProvider.autoDispose
    .family<({List<StockItem> items, int lastPage}), int>((ref, page) {
      return ref
          .read(backendControllerProvider.notifier)
          .loadStockReportPage(page);
    });

class InventoryScreen extends ConsumerStatefulWidget {
  const InventoryScreen({super.key});
  @override
  ConsumerState<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends ConsumerState<InventoryScreen> {
  String filter = 'All';
  int page = 1;
  @override
  Widget build(BuildContext context) {
    final result = ref.watch(_inventoryPageProvider(page));
    final data = result.asData?.value;
    final items = data?.items ?? const <StockItem>[];
    final low = items.where((p) => p.stock <= p.minimumStock).length,
        out = items.where((p) => p.stock == 0).length;
    final rows = items
        .where(
          (p) =>
              filter == 'All' ||
              filter == 'Low stock' && p.stock <= p.minimumStock ||
              filter == 'Out of stock' && p.stock == 0,
        )
        .toList();
    return PagePad(
      child: Column(
        children: [
          PageTitle(
            'Inventory',
            subtitle: 'Counts and filters apply to the current page.',
            action: IconButton(
              tooltip: context.tr('Refresh'),
              onPressed: result.isLoading
                  ? null
                  : () => ref.invalidate(_inventoryPageProvider(page)),
              icon: const Icon(Icons.refresh),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: MetricCard(
                  label: 'Products',
                  value: data == null ? '—' : '${items.length}',
                  icon: Icons.inventory_2,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: MetricCard(
                  label: 'Low stock',
                  value: data == null ? '—' : '$low',
                  icon: Icons.warning_amber,
                  tint: AppColors.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: MetricCard(
                  label: 'Out of stock',
                  value: data == null ? '—' : '$out',
                  icon: Icons.remove_shopping_cart,
                  tint: AppColors.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'All', label: Text(context.tr('All'))),
                ButtonSegment(
                  value: 'Low stock',
                  label: Text(context.tr('Low stock')),
                ),
                ButtonSegment(
                  value: 'Out of stock',
                  label: Text(context.tr('Out of stock')),
                ),
              ],
              selected: {filter},
              onSelectionChanged: (v) => setState(() => filter = v.first),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Surface(
              child: result.isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : result.hasError
                  ? const EmptyState(
                      'Unable to load stock. Use Refresh to try again.',
                    )
                  : rows.isEmpty
                  ? const EmptyState('No matching stock on this page.')
                  : ListView.separated(
                      itemCount: rows.length,
                      separatorBuilder: (_, __) => const Divider(),
                      itemBuilder: (_, i) {
                        final p = rows[i];
                        return ListTile(
                          title: Text(
                            context.tr(p.name),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            'Min ${p.minimumStock} • ${p.locationName} • ${money(p.unitPrice)}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              StatusBadge(
                                p.stock == 0
                                    ? 'Out of stock'
                                    : p.stock <= p.minimumStock
                                    ? 'Low: ${p.stock}'
                                    : 'In stock: ${p.stock}',
                                color: p.stock <= p.minimumStock
                                    ? AppColors.danger
                                    : AppColors.primary,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: context.tr('Previous page'),
                onPressed: page <= 1 || result.isLoading
                    ? null
                    : () => setState(() => page--),
                icon: const Icon(Icons.navigate_before),
              ),
              Text(
                '${context.tr('Page')} $page${data == null ? '' : ' / ${data.lastPage}'}',
              ),
              IconButton(
                tooltip: context.tr('Next page'),
                onPressed:
                    data == null || result.isLoading || page >= data.lastPage
                    ? null
                    : () => setState(() => page++),
                icon: const Icon(Icons.navigate_next),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class CustomersScreen extends ConsumerStatefulWidget {
  const CustomersScreen({super.key});
  @override
  ConsumerState<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends ConsumerState<CustomersScreen> {
  String query = '';
  String? loadingCustomerId;

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(appStoreProvider);
    final customers = s.customers
        .where(
          (customer) =>
              customer.name.toLowerCase().contains(query.toLowerCase()) ||
              customer.preferredName.toLowerCase().contains(
                query.toLowerCase(),
              ) ||
              customer.businessName.toLowerCase().contains(
                query.toLowerCase(),
              ) ||
              customer.phone.contains(query) ||
              customer.email.toLowerCase().contains(query.toLowerCase()),
        )
        .toList(growable: false);
    return PagePad(
      child: Column(
        children: [
          PageTitle(
            'Customers',
            subtitle: 'Customer profiles for faster billing.',
            action: FilledButton.icon(
              onPressed: () => _customerForm(context, ref),
              icon: const Icon(Icons.person_add_alt_1),
              label: Text(context.tr('Add customer')),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            onChanged: (value) => setState(() => query = value),
            decoration: InputDecoration(
              hintText: context.tr('Search customers'),
              prefixIcon: const Icon(Icons.search),
            ),
          ),
          const SizedBox(height: 18),
          Expanded(
            child: Surface(
              child: ListView.separated(
                itemCount: customers.length,
                separatorBuilder: (_, __) => const Divider(),
                itemBuilder: (_, i) {
                  final c = customers[i];
                  return ListTile(
                    onTap: loadingCustomerId == null
                        ? () => _editCustomer(c)
                        : null,
                    leading: CircleAvatar(
                      child: Icon(
                        c.isBusiness
                            ? Icons.storefront_outlined
                            : Icons.person_outline,
                      ),
                    ),
                    title: Text(
                      c.preferredName.isNotEmpty
                          ? c.preferredName
                          : context.tr('Unnamed customer'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            if (c.phone.isNotEmpty) c.phone,
                            if (c.isBusiness && c.name.isNotEmpty)
                              '${context.tr('Contact person')}: ${c.name}',
                            c.isBusiness ? 'B2B' : 'B2C',
                          ].join('  •  '),
                        ),
                        if (c.commercialRegistrationNumber.isNotEmpty)
                          Text(
                            '${context.tr('Commercial registration number')}: '
                            '${c.commercialRegistrationNumber}',
                          ),
                      ],
                    ),
                    trailing: loadingCustomerId == c.id
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editCustomer(Customer summary) async {
    setState(() => loadingCustomerId = summary.id);
    try {
      final detail = await ref
          .read(backendControllerProvider.notifier)
          .customerDetail(summary.id);
      final customer = detail.mergeMissingFrom(summary);
      if (!mounted) return;
      ref.read(appStoreProvider.notifier).updateCustomer(customer);
      await _customerForm(context, ref, customer);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(
              'Complete customer details could not be loaded. Please try again.',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => loadingCustomerId = null);
    }
  }

  Future<void> _customerForm(
    BuildContext context,
    WidgetRef ref, [
    Customer? existing,
  ]) async {
    final name = TextEditingController(text: existing?.name);
    final mobile = TextEditingController(text: existing?.phone);
    final email = TextEditingController(text: existing?.email);
    final businessName = TextEditingController(text: existing?.businessName);
    final taxNumber = TextEditingController(text: existing?.taxNumber);
    final registrationNumber = TextEditingController(
      text: existing?.commercialRegistrationNumber,
    );
    final addressLine1 = TextEditingController(text: existing?.addressLine1);
    final addressLine2 = TextEditingController(text: existing?.addressLine2);
    final city = TextEditingController(text: existing?.city);
    final state = TextEditingController(text: existing?.state);
    final country = TextEditingController(
      text: existing?.country.isNotEmpty == true
          ? existing!.country
          : 'Saudi Arabia',
    );
    final zipCode = TextEditingController(text: existing?.zipCode);
    final landmark = TextEditingController(text: existing?.landmark);
    final streetName = TextEditingController(text: existing?.streetName);
    final buildingNumber = TextEditingController(
      text: existing?.buildingNumber,
    );
    final additionalNumber = TextEditingController(
      text: existing?.additionalNumber,
    );
    final customField1 = TextEditingController(text: existing?.customField1);
    final customField2 = TextEditingController(text: existing?.customField2);
    final customField3 = TextEditingController(text: existing?.customField3);
    final customField4 = TextEditingController(text: existing?.customField4);
    final contactId = TextEditingController(text: existing?.contactId);
    final prefix = TextEditingController(text: existing?.prefix);
    final middleName = TextEditingController(text: existing?.middleName);
    final lastName = TextEditingController(text: existing?.lastName);
    final alternateNumber = TextEditingController(
      text: existing?.alternateNumber,
    );
    final landline = TextEditingController(text: existing?.landline);
    final dateOfBirth = TextEditingController(text: existing?.dateOfBirth);
    final customerGroupId = TextEditingController(
      text: existing?.customerGroupId,
    );
    final payTermNumber = TextEditingController(text: existing?.payTermNumber);
    final shippingAddress = TextEditingController(
      text: existing?.shippingAddress,
    );
    final position = TextEditingController(text: existing?.position);
    final formKey = GlobalKey<FormState>();
    var isBusiness = existing?.isBusiness ?? false;
    var payTermType = existing?.payTermType.isNotEmpty == true
        ? existing!.payTermType
        : 'days';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final screenSize = MediaQuery.sizeOf(dialogContext);
        final compactDialog = screenSize.width < 600;
        final dialogWidth = math.min(
          760.0,
          math.max(280.0, screenSize.width - (compactDialog ? 36 : 84)),
        );
        final dialogHeight = math.min(
          compactDialog ? 720.0 : 650.0,
          screenSize.height - (compactDialog ? 150 : 180),
        );
        var saving = false;
        String? error;
        return StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 20,
            ),
            titlePadding: EdgeInsets.fromLTRB(
              compactDialog ? 16 : 24,
              compactDialog ? 14 : 22,
              compactDialog ? 8 : 16,
              compactDialog ? 6 : 12,
            ),
            contentPadding: EdgeInsets.fromLTRB(
              compactDialog ? 16 : 24,
              compactDialog ? 4 : 8,
              compactDialog ? 16 : 24,
              compactDialog ? 8 : 12,
            ),
            title: Row(
              children: [
                Container(
                  width: compactDialog ? 38 : 44,
                  height: compactDialog ? 38 : 44,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: .10),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isBusiness
                        ? Icons.storefront_outlined
                        : Icons.person_outline,
                    color: AppColors.primary,
                  ),
                ),
                SizedBox(width: compactDialog ? 9 : 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr(
                          existing == null ? 'Add customer' : 'Edit customer',
                        ),
                        style: TextStyle(
                          fontSize: compactDialog ? 19 : null,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isBusiness
                            ? 'Create a ZATCA-ready business customer'
                            : 'Create a customer for simplified invoices',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: AppColors.muted,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.tr('Close'),
                  onPressed: saving ? null : () => Navigator.pop(dialogContext),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            content: Form(
              key: formKey,
              child: SizedBox(
                width: dialogWidth,
                height: dialogHeight,
                child: SingleChildScrollView(
                  child: Builder(
                    builder: (context) {
                      final fieldWidth = dialogWidth >= 680
                          ? (dialogWidth - 12) / 2
                          : dialogWidth;
                      Widget field(
                        TextEditingController controller,
                        String label,
                        IconData icon, {
                        String? hint,
                        TextInputType? keyboardType,
                        String? Function(String?)? validator,
                      }) => SizedBox(
                        width: fieldWidth,
                        child: TextFormField(
                          controller: controller,
                          keyboardType: keyboardType,
                          decoration: InputDecoration(
                            labelText: context.tr(label),
                            hintText: hint,
                            prefixIcon: Icon(icon, size: 20),
                          ),
                          validator: validator,
                        ),
                      );
                      String? requiredValue(String? value) =>
                          value == null || value.trim().isEmpty
                          ? context.tr('Required')
                          : null;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Invoice customer type',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<bool>(
                              segments: const [
                                ButtonSegment(
                                  value: false,
                                  icon: Icon(Icons.person_outline),
                                  label: Text('Individual (B2C)'),
                                ),
                                ButtonSegment(
                                  value: true,
                                  icon: Icon(Icons.storefront_outlined),
                                  label: Text('Business (B2B)'),
                                ),
                              ],
                              selected: {isBusiness},
                              onSelectionChanged: saving
                                  ? null
                                  : (selection) => setState(
                                      () => isBusiness = selection.first,
                                    ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: .06),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(
                                  Icons.info_outline,
                                  size: 19,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    isBusiness
                                        ? 'B2B invoices use the company VAT and registered address for ZATCA clearance.'
                                        : 'B2C customers use the simplified invoice flow. Business tax fields are not required.',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              const Icon(
                                Icons.badge_outlined,
                                color: AppColors.primary,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'Contact type',
                                style: TextStyle(fontWeight: FontWeight.w800),
                              ),
                              const Spacer(),
                              Chip(
                                avatar: const Icon(
                                  Icons.person_outline,
                                  size: 17,
                                ),
                                label: const Text('Customer'),
                                side: BorderSide.none,
                                backgroundColor: AppColors.primary.withValues(
                                  alpha: .08,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          const _CustomerFormSectionTitle(
                            icon: Icons.person_outline,
                            title: 'Contact details',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              field(
                                name,
                                isBusiness ? 'Contact person' : 'First name',
                                Icons.person_outline,
                                validator: requiredValue,
                              ),
                              if (!isBusiness)
                                field(
                                  prefix,
                                  'Prefix',
                                  Icons.person_outline,
                                  hint: 'Mr / Mrs / Miss',
                                ),
                              if (!isBusiness)
                                field(
                                  middleName,
                                  'Middle name',
                                  Icons.person_outline,
                                ),
                              if (!isBusiness)
                                field(
                                  lastName,
                                  'Last name',
                                  Icons.person_outline,
                                ),
                              field(
                                mobile,
                                'Mobile',
                                Icons.phone_outlined,
                                keyboardType: TextInputType.phone,
                                validator: requiredValue,
                              ),
                              field(
                                alternateNumber,
                                'Alternate contact number',
                                Icons.phone_outlined,
                                keyboardType: TextInputType.phone,
                              ),
                              field(
                                landline,
                                'Landline',
                                Icons.call_outlined,
                                keyboardType: TextInputType.phone,
                              ),
                              field(
                                email,
                                'Email',
                                Icons.email_outlined,
                                keyboardType: TextInputType.emailAddress,
                                validator: (value) {
                                  final text = value?.trim() ?? '';
                                  if (text.isNotEmpty && !text.contains('@')) {
                                    return 'Enter a valid email address';
                                  }
                                  return null;
                                },
                              ),
                            ],
                          ),
                          if (isBusiness) ...[
                            const SizedBox(height: 22),
                            const Divider(),
                            const SizedBox(height: 14),
                            const _CustomerFormSectionTitle(
                              icon: Icons.business_outlined,
                              title: 'Business & ZATCA details',
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Fields marked required are used to produce a standard B2B tax invoice.',
                              style: TextStyle(
                                color: AppColors.muted,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                field(
                                  businessName,
                                  'Business name',
                                  Icons.storefront_outlined,
                                  validator: requiredValue,
                                ),
                                field(
                                  taxNumber,
                                  'VAT number',
                                  Icons.receipt_long_outlined,
                                  hint: '15 digits, starts and ends with 3',
                                  keyboardType: TextInputType.number,
                                  validator: (value) {
                                    final vat = value?.trim() ?? '';
                                    if (vat.isEmpty)
                                      return context.tr('Required');
                                    if (!RegExp(r'^3\d{13}3$').hasMatch(vat)) {
                                      return 'Enter a valid 15-digit Saudi VAT number';
                                    }
                                    return null;
                                  },
                                ),
                                field(
                                  registrationNumber,
                                  'Commercial registration number',
                                  Icons.badge_outlined,
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 20),
                          const _CustomerFormSectionTitle(
                            icon: Icons.location_on_outlined,
                            title: 'Address details',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              field(
                                addressLine1,
                                'Address line 1',
                                Icons.location_on_outlined,
                                validator: isBusiness ? requiredValue : null,
                              ),
                              field(
                                addressLine2,
                                'Address line 2',
                                Icons.location_on_outlined,
                              ),
                              field(
                                city,
                                'City',
                                Icons.location_city_outlined,
                                validator: isBusiness ? requiredValue : null,
                              ),
                              field(
                                state,
                                'State / Province',
                                Icons.map_outlined,
                              ),
                              field(
                                country,
                                'Country',
                                Icons.public_outlined,
                                validator: isBusiness ? requiredValue : null,
                              ),
                              field(
                                zipCode,
                                'Zip / postal code',
                                Icons.markunread_mailbox_outlined,
                                keyboardType: TextInputType.number,
                              ),
                              field(landmark, 'Landmark', Icons.place_outlined),
                              field(
                                streetName,
                                'Street name',
                                Icons.signpost_outlined,
                              ),
                              field(
                                buildingNumber,
                                'Building number',
                                Icons.apartment_outlined,
                                keyboardType: TextInputType.number,
                              ),
                              field(
                                additionalNumber,
                                'Additional / secondary number',
                                Icons.numbers_outlined,
                                keyboardType: TextInputType.number,
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          const _CustomerFormSectionTitle(
                            icon: Icons.tune_outlined,
                            title: 'Custom fields',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              field(
                                customField1,
                                'Custom field 1',
                                Icons.edit_note,
                              ),
                              field(
                                customField2,
                                'Custom field 2',
                                Icons.edit_note,
                              ),
                              field(
                                customField3,
                                'Custom field 3',
                                Icons.edit_note,
                              ),
                              field(
                                customField4,
                                'Custom field 4',
                                Icons.edit_note,
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          const Divider(),
                          const SizedBox(height: 8),
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            childrenPadding: const EdgeInsets.only(bottom: 8),
                            leading: const Icon(
                              Icons.more_horiz,
                              color: AppColors.primary,
                            ),
                            title: const Text(
                              'More information',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                            subtitle: const Text(
                              'Optional identifiers, terms and delivery details',
                            ),
                            children: [
                              Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  field(
                                    contactId,
                                    'Contact ID',
                                    Icons.badge_outlined,
                                    hint: 'Leave blank to auto-generate',
                                  ),
                                  field(
                                    customerGroupId,
                                    'Customer group ID',
                                    Icons.groups_outlined,
                                    keyboardType: TextInputType.number,
                                  ),
                                  if (!isBusiness)
                                    field(
                                      dateOfBirth,
                                      'Date of birth',
                                      Icons.cake_outlined,
                                      hint: 'YYYY-MM-DD',
                                      keyboardType: TextInputType.datetime,
                                      validator: (value) {
                                        final text = value?.trim() ?? '';
                                        if (text.isNotEmpty &&
                                            !RegExp(
                                              r'^\d{4}-\d{2}-\d{2}$',
                                            ).hasMatch(text)) {
                                          return 'Use YYYY-MM-DD';
                                        }
                                        return null;
                                      },
                                    ),
                                  field(
                                    position,
                                    'Position / designation',
                                    Icons.work_outline,
                                  ),
                                  field(
                                    payTermNumber,
                                    'Payment term',
                                    Icons.calendar_month_outlined,
                                    hint: 'e.g. 30',
                                    keyboardType: TextInputType.number,
                                  ),
                                  SizedBox(
                                    width: fieldWidth,
                                    child: DropdownButtonFormField<String>(
                                      initialValue: payTermType,
                                      decoration: InputDecoration(
                                        labelText: context.tr(
                                          'Payment term unit',
                                        ),
                                        prefixIcon: Icon(
                                          Icons.schedule_outlined,
                                          size: 20,
                                        ),
                                      ),
                                      items: const [
                                        DropdownMenuItem(
                                          value: 'days',
                                          child: Text('Days'),
                                        ),
                                        DropdownMenuItem(
                                          value: 'months',
                                          child: Text('Months'),
                                        ),
                                      ],
                                      onChanged: saving
                                          ? null
                                          : (value) => setState(
                                              () =>
                                                  payTermType = value ?? 'days',
                                            ),
                                    ),
                                  ),
                                  field(
                                    shippingAddress,
                                    'Shipping address',
                                    Icons.local_shipping_outlined,
                                  ),
                                ],
                              ),
                            ],
                          ),
                          Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(top: 8),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.orange.withValues(alpha: .08),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Text(
                              'Assigned user and additional contact persons require dedicated backend endpoints. They are not added as unsaved placeholder fields.',
                              style: TextStyle(
                                color: AppColors.muted,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          if (error != null) ...[
                            const SizedBox(height: 14),
                            Text(
                              error!,
                              style: const TextStyle(color: AppColors.danger),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialogContext),
                child: Text(context.tr('Cancel')),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        if (!formKey.currentState!.validate()) return;
                        setState(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          final controller = ref.read(
                            backendControllerProvider.notifier,
                          );
                          if (existing == null) {
                            await controller.createCustomer(
                              name: name.text.trim(),
                              mobile: mobile.text.trim(),
                              email: email.text.trim(),
                              taxNumber: isBusiness
                                  ? taxNumber.text.trim()
                                  : '',
                              businessName: isBusiness
                                  ? businessName.text.trim()
                                  : '',
                              commercialRegistrationNumber: isBusiness
                                  ? registrationNumber.text.trim()
                                  : '',
                              addressLine1: addressLine1.text.trim(),
                              addressLine2: addressLine2.text.trim(),
                              city: city.text.trim(),
                              state: state.text.trim(),
                              country: country.text.trim(),
                              zipCode: zipCode.text.trim(),
                              landmark: landmark.text.trim(),
                              streetName: streetName.text.trim(),
                              buildingNumber: buildingNumber.text.trim(),
                              additionalNumber: additionalNumber.text.trim(),
                              customField1: customField1.text.trim(),
                              customField2: customField2.text.trim(),
                              customField3: customField3.text.trim(),
                              customField4: customField4.text.trim(),
                              contactId: contactId.text.trim(),
                              prefix: isBusiness ? '' : prefix.text.trim(),
                              middleName: isBusiness
                                  ? ''
                                  : middleName.text.trim(),
                              lastName: isBusiness ? '' : lastName.text.trim(),
                              alternateNumber: alternateNumber.text.trim(),
                              landline: landline.text.trim(),
                              dateOfBirth: isBusiness
                                  ? ''
                                  : dateOfBirth.text.trim(),
                              customerGroupId: customerGroupId.text.trim(),
                              payTermNumber: payTermNumber.text.trim(),
                              payTermType: payTermType,
                              shippingAddress: shippingAddress.text.trim(),
                              position: position.text.trim(),
                            );
                          } else {
                            await controller.updateCustomer(
                              customer: existing,
                              name: name.text.trim(),
                              mobile: mobile.text.trim(),
                              email: email.text.trim(),
                              taxNumber: isBusiness
                                  ? taxNumber.text.trim()
                                  : '',
                              businessName: isBusiness
                                  ? businessName.text.trim()
                                  : '',
                              commercialRegistrationNumber: isBusiness
                                  ? registrationNumber.text.trim()
                                  : '',
                              addressLine1: addressLine1.text.trim(),
                              addressLine2: addressLine2.text.trim(),
                              city: city.text.trim(),
                              state: state.text.trim(),
                              country: country.text.trim(),
                              zipCode: zipCode.text.trim(),
                              landmark: landmark.text.trim(),
                              streetName: streetName.text.trim(),
                              buildingNumber: buildingNumber.text.trim(),
                              additionalNumber: additionalNumber.text.trim(),
                              customField1: customField1.text.trim(),
                              customField2: customField2.text.trim(),
                              customField3: customField3.text.trim(),
                              customField4: customField4.text.trim(),
                              contactId: contactId.text.trim(),
                              prefix: isBusiness ? '' : prefix.text.trim(),
                              middleName: isBusiness
                                  ? ''
                                  : middleName.text.trim(),
                              lastName: isBusiness ? '' : lastName.text.trim(),
                              alternateNumber: alternateNumber.text.trim(),
                              landline: landline.text.trim(),
                              dateOfBirth: isBusiness
                                  ? ''
                                  : dateOfBirth.text.trim(),
                              customerGroupId: customerGroupId.text.trim(),
                              payTermNumber: payTermNumber.text.trim(),
                              payTermType: payTermType,
                              shippingAddress: shippingAddress.text.trim(),
                              position: position.text.trim(),
                            );
                          }
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext);
                          }
                        } catch (exception) {
                          if (!dialogContext.mounted) return;
                          setState(() {
                            saving = false;
                            error = _customerSaveError(exception);
                          });
                        }
                      },
                child: saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(context.tr('Save')),
              ),
            ],
          ),
        );
      },
    );
    name.dispose();
    mobile.dispose();
    email.dispose();
    businessName.dispose();
    taxNumber.dispose();
    registrationNumber.dispose();
    addressLine1.dispose();
    addressLine2.dispose();
    city.dispose();
    state.dispose();
    country.dispose();
    zipCode.dispose();
    landmark.dispose();
    streetName.dispose();
    buildingNumber.dispose();
    additionalNumber.dispose();
    customField1.dispose();
    customField2.dispose();
    customField3.dispose();
    customField4.dispose();
    contactId.dispose();
    prefix.dispose();
    middleName.dispose();
    lastName.dispose();
    alternateNumber.dispose();
    landline.dispose();
    dateOfBirth.dispose();
    customerGroupId.dispose();
    payTermNumber.dispose();
    shippingAddress.dispose();
    position.dispose();
  }
}

String _customerSaveError(Object exception) {
  if (exception is! ApiException) {
    return 'Unable to save this customer. Please try again.';
  }
  final validationMessages = <String>[];
  void collect(dynamic value) {
    if (value is Iterable) {
      for (final item in value) {
        collect(item);
      }
    } else if (value is Map) {
      for (final item in value.values) {
        collect(item);
      }
    } else if (value != null && value.toString().trim().isNotEmpty) {
      validationMessages.add(value.toString().trim());
    }
  }

  collect(exception.validationErrors);
  if (validationMessages.isNotEmpty) {
    return validationMessages.toSet().join('\n');
  }
  final message = exception.message.trim();
  return message.isEmpty
      ? 'Unable to save this customer. Please try again.'
      : message;
}

class _CustomerFormSectionTitle extends StatelessWidget {
  const _CustomerFormSectionTitle({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 20, color: AppColors.primary),
      const SizedBox(width: 8),
      Text(
        context.tr(title),
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
    ],
  );
}

final _salesHistorySummaryProvider = FutureProvider.autoDispose
    .family<({int total, int invoices}), ({String? start, String? end})>(
      (ref, dates) => ref
          .read(backendControllerProvider.notifier)
          .loadSalesHistorySummary(startDate: dates.start, endDate: dates.end),
    );

class SalesScreen extends ConsumerStatefulWidget {
  const SalesScreen({super.key});
  @override
  ConsumerState<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends ConsumerState<SalesScreen> {
  bool showingReturns = false;
  String period = 'All sales';
  String query = '';
  String paymentFilter = 'All';
  String syncFilter = 'All';
  String customerFilter = 'All';
  String sortFilter = 'Newest first';
  int? minimumAmount;
  int? maximumAmount;
  DateTimeRange? customRange;
  int page = 1;
  int rowsPerPage = 10;
  String? printingReturnId;
  bool loadingSales = false;
  String? salesLoadError;
  List<Sale>? _invoicePage;
  int _serverPage = 1;
  int _lastServerPage = 1;
  int _salesRequest = 0;
  ({String? start, String? end})? _requestedSalesDates;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshSales());
  }

  Future<void> _refreshSales({int? targetPage, int? pageSize}) async {
    if (!mounted) return;
    final request = ++_salesRequest;
    final dates = _salesDates(_periodRange(DateTime.now()));
    _requestedSalesDates = dates;
    final requestedPage = targetPage ?? _serverPage;
    final requestedSize = pageSize ?? rowsPerPage;
    setState(() {
      loadingSales = true;
      salesLoadError = null;
    });
    try {
      final result = await ref
          .read(backendControllerProvider.notifier)
          .loadSalesPage(
            requestedPage,
            requestedSize,
            startDate: dates.start,
            endDate: dates.end,
          );
      if (!mounted || request != _salesRequest) return;
      setState(() {
        _invoicePage = result.items;
        _serverPage = requestedPage;
        _lastServerPage = result.lastPage;
        rowsPerPage = requestedSize;
      });
    } catch (error) {
      if (mounted && request == _salesRequest) {
        setState(() => salesLoadError = error.toString());
      }
    } finally {
      if (mounted && request == _salesRequest) {
        setState(() => loadingSales = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appStoreProvider);
    final mobile = MediaQuery.sizeOf(context).width < 600;
    if (showingReturns) return _buildReturnsPage(context, mobile);
    final now = DateTime.now();
    final range = _periodRange(now);
    final summaryProvider = _salesHistorySummaryProvider(_salesDates(range));
    final summaryState = ref.watch(summaryProvider);
    final summary = summaryState.asData?.value;
    final summaryPlaceholder = context.tr(
      summaryState.isLoading ? 'Loading…' : 'Unavailable',
    );
    final normalizedQuery = query.trim().toLowerCase();
    final sales =
        (_invoicePage ??
                (period == 'All sales' ? state.sales : const <Sale>[])
                    .where(
                      (sale) => !sale.isQuotation && sale.status == 'final',
                    )
                    .take(rowsPerPage))
            .where((sale) {
              final matchesQuery =
                  normalizedQuery.isEmpty ||
                  sale.invoiceNo.toLowerCase().contains(normalizedQuery) ||
                  sale.customer.name.toLowerCase().contains(normalizedQuery) ||
                  sale.paymentMethod.toLowerCase().contains(normalizedQuery) ||
                  (sale.total / 100)
                      .toStringAsFixed(2)
                      .contains(normalizedQuery);
              final matchesPayment =
                  paymentFilter == 'All' ||
                  sale.paymentMethod.toLowerCase() ==
                      paymentFilter.toLowerCase();
              final matchesSync =
                  syncFilter == 'All' ||
                  sale.syncStatus.name.toLowerCase() ==
                      syncFilter.toLowerCase();
              final matchesCustomer =
                  customerFilter == 'All' || sale.customer.id == customerFilter;
              final matchesAmount =
                  (minimumAmount == null || sale.total >= minimumAmount!) &&
                  (maximumAmount == null || sale.total <= maximumAmount!);
              return matchesQuery &&
                  matchesPayment &&
                  matchesSync &&
                  matchesCustomer &&
                  matchesAmount;
            })
            .toList();
    switch (sortFilter) {
      case 'Oldest first':
        sales.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      case 'Amount high to low':
        sales.sort((a, b) => b.total.compareTo(a.total));
      case 'Amount low to high':
        sales.sort((a, b) => a.total.compareTo(b.total));
      default:
        sales.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    }
    final lowStock =
        state.products
            .where((product) => product.stock <= product.minimumStock)
            .toList()
          ..sort((a, b) => a.stock.compareTo(b.stock));
    final customers = sales.map((sale) => sale.customer.id).toSet().length;
    final average = summary == null || summary.invoices == 0
        ? 0
        : summary.total ~/ summary.invoices;
    final visibleSales = sales;

    return PagePad(
      child: ListView(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: PageTitle(
                  'Sales history',
                  subtitle:
                      context.tr(
                    'Totals cover the selected period. Search, table filters and export apply to the current page.',
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: context.tr('Export'),
                onSelected: (_) => _exportSales(sales),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'pdf', child: Text('Export PDF')),
                ],
                child: IgnorePointer(
                  child: _SalesToolbarButton(
                    icon: Icons.ios_share_outlined,
                    label: context.tr('Export'),
                    trailing: Icons.keyboard_arrow_down,
                    onTap: () {},
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.outlined(
                tooltip: 'Refresh sales',
                onPressed: loadingSales
                    ? null
                    : () {
                        ref.invalidate(summaryProvider);
                        _refreshSales();
                      },
                icon: loadingSales
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          if (salesLoadError != null) ...[
            const SizedBox(height: 12),
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      color: Theme.of(context).colorScheme.onErrorContainer,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Unable to load sales: $salesLoadError',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: loadingSales ? null : _refreshSales,
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          _SalesHistoryTabs(
            showingReturns: false,
            onChanged: _changeSalesTab,
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (context, constraints) {
              final periodButtons = <Widget>[
                for (final value in const [
                  'All sales',
                  'Today',
                  'Yesterday',
                  'This week',
                  'This month',
                  'Custom range',
                ])
                  _SalesPeriodButton(
                    label: context.tr(value),
                    selected: period == value,
                    icon: value == 'Today'
                        ? Icons.calendar_today_outlined
                        : value == 'Custom range'
                        ? Icons.date_range_outlined
                        : null,
                    onTap: () => _selectPeriod(value),
                  ),
              ];
              final periods = mobile
                  ? Wrap(spacing: 8, runSpacing: 8, children: periodButtons)
                  : SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final button in periodButtons) ...[
                            button,
                            const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    );
              final searchAndFilter = Row(
                children: [
                  _SalesToolbarButton(
                    icon: Icons.filter_alt_outlined,
                    label: context.tr('Filters'),
                    trailing: Icons.keyboard_arrow_down,
                    onTap: _showFilters,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      onChanged: (value) => setState(() {
                        query = value;
                        page = 1;
                      }),
                      decoration: InputDecoration(
                        hintText: context.tr(
                          'Search invoice, customer or amount...',
                        ),
                        prefixIcon: const Icon(Icons.search),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              );
              if (constraints.maxWidth < 850) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    periods,
                    const SizedBox(height: 10),
                    searchAndFilter,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: periods),
                  const SizedBox(width: 16),
                  SizedBox(width: 480, child: searchAndFilter),
                ],
              );
            },
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (_, constraints) => GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: constraints.maxWidth >= 980 ? 4 : 2,
              childAspectRatio: constraints.maxWidth < 550 ? 1.55 : 2.35,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              children: [
                _SalesSummaryCard(
                  label: 'Total sales',
                  value: summary == null ? summaryPlaceholder : money(summary.total),
                  icon: Icons.trending_up,
                  tint: const Color(0xFFE0F6DF),
                  iconColor: const Color(0xFF159447),
                ),
                _SalesSummaryCard(
                  label: 'Total invoices',
                  value: summary?.invoices.toString() ?? summaryPlaceholder,
                  icon: Icons.receipt_long_outlined,
                  tint: const Color(0xFFE7EEFF),
                  iconColor: const Color(0xFF2867E8),
                ),
                _SalesSummaryCard(
                  label: 'Customers on this page',
                  value: customers.toString(),
                  icon: Icons.people_alt_outlined,
                  tint: const Color(0xFFF1E4FF),
                  iconColor: const Color(0xFF7A31C7),
                ),
                _SalesSummaryCard(
                  label: 'Average order value',
                  value: summary == null ? summaryPlaceholder : money(average),
                  icon: Icons.monetization_on_outlined,
                  tint: const Color(0xFFFFEDD9),
                  iconColor: const Color(0xFFE97513),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Surface(
            padding: EdgeInsets.zero,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 820;
                return Column(
                  children: [
                    if (compact)
                      _SalesMobileSectionHeader(
                        title: 'Recent sales',
                        icon: Icons.receipt_long_outlined,
                        count: sales.length,
                      ),
                    if (!compact) const _SalesTableHeader(),
                    if (visibleSales.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 56),
                        child: const EmptyState(
                          'No sales found. Try changing the date range or active filters.',
                        ),
                      )
                    else
                      for (final sale in visibleSales)
                        _SalesTransactionRow(
                          sale: sale,
                          compact: compact,
                          onTap: () => _details(context, sale),
                        ),
                    _SalesPagination(
                      total: sales.length,
                      page: _serverPage,
                      pageCount: _lastServerPage,
                      rowsPerPage: rowsPerPage,
                      onPageChanged: (value) =>
                          _refreshSales(targetPage: value),
                      onRowsChanged: (value) =>
                          _refreshSales(targetPage: 1, pageSize: value),
                    ),
                  ],
                );
              },
            ),
          ),
          if (mobile) ...[
            const SizedBox(height: 14),
            Surface(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  _SalesMobileSectionHeader(
                    title: 'Low stock',
                    icon: Icons.warning_amber_rounded,
                    iconColor: const Color(0xFFE97324),
                    count: lowStock.length,
                    onTap: () => context.go('/inventory'),
                  ),
                  if (lowStock.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: EmptyState('Stock levels look good'),
                    )
                  else
                    for (final product in lowStock.take(5))
                      _LowStockRow(product: product),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _buildReturnsPage(BuildContext context, bool mobile) {
    final returnsAsync = ref.watch(saleReturnsProvider);
    final now = DateTime.now();
    final range = _periodRange(now);
    final normalizedQuery = query.trim().toLowerCase();
    return PagePad(
      child: ListView(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(
                child: PageTitle(
                  'Sales returns',
                  subtitle: 'Invoice-linked refunds synchronized with EazyERP.',
                ),
              ),
              IconButton.outlined(
                tooltip: context.tr('Refresh'),
                onPressed: () => ref.invalidate(saleReturnsProvider),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _SalesHistoryTabs(
            showingReturns: true,
            onChanged: _changeSalesTab,
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final periods = Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final value in const [
                    'Today',
                    'Yesterday',
                    'This week',
                    'This month',
                    'Custom range',
                  ])
                    _SalesPeriodButton(
                      label: context.tr(value),
                      selected: period == value,
                      icon: value == 'Custom range'
                          ? Icons.date_range_outlined
                          : null,
                      onTap: () => _selectPeriod(value),
                    ),
                ],
              );
              final search = TextField(
                onChanged: (value) => setState(() => query = value),
                decoration: InputDecoration(
                  hintText: context.tr(
                    'Search return, original invoice or customer...',
                  ),
                  prefixIcon: const Icon(Icons.search),
                  isDense: true,
                ),
              );
              if (constraints.maxWidth < 850) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [periods, const SizedBox(height: 10), search],
                );
              }
              return Row(
                children: [
                  Expanded(child: periods),
                  const SizedBox(width: 16),
                  SizedBox(width: 430, child: search),
                ],
              );
            },
          ),
          const SizedBox(height: 18),
          returnsAsync.when(
            loading: () => const Surface(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 56),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
            error: (error, _) => Surface(
              child: Column(
                children: [
                  const Icon(
                    Icons.cloud_off_outlined,
                    size: 42,
                    color: AppColors.danger,
                  ),
                  const SizedBox(height: 10),
                  Text(error.toString(), textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () => ref.invalidate(saleReturnsProvider),
                    icon: const Icon(Icons.refresh),
                    label: Text(context.tr('Retry')),
                  ),
                ],
              ),
            ),
            data: (records) {
              final filtered = records.where((record) {
                final inRange =
                    !record.createdAt.isBefore(range.start) &&
                    record.createdAt.isBefore(range.end);
                final matchesQuery =
                    normalizedQuery.isEmpty ||
                    record.invoiceNo.toLowerCase().contains(normalizedQuery) ||
                    record.parentInvoiceNo.toLowerCase().contains(
                      normalizedQuery,
                    ) ||
                    record.customerName.toLowerCase().contains(normalizedQuery);
                return inRange && matchesQuery;
              }).toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
              final total = filtered.fold<int>(
                0,
                (sum, record) => sum + record.total,
              );
              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _SalesSummaryCard(
                          label: 'Return documents',
                          value: filtered.length.toString(),
                          icon: Icons.assignment_return_outlined,
                          tint: const Color(0xFFFFEDD9),
                          iconColor: const Color(0xFFE97513),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _SalesSummaryCard(
                          label: 'Refund total',
                          value: money(total),
                          icon: Icons.currency_exchange_outlined,
                          tint: const Color(0xFFE7EEFF),
                          iconColor: const Color(0xFF2867E8),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Surface(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        _SalesMobileSectionHeader(
                          title: 'Return history',
                          icon: Icons.assignment_return_outlined,
                          count: filtered.length,
                        ),
                        if (filtered.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 56),
                            child: EmptyState(
                              'No sales returns match this date range.',
                            ),
                          )
                        else
                          for (final record in filtered)
                            _SaleReturnHistoryRow(
                              record: record,
                              compact: mobile,
                              printing: printingReturnId == record.id,
                              onPrint: () => _previewReturn(record),
                              onZatca: () =>
                                  showZatcaReturnDialog(context, ref, record),
                            ),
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
    );
  }

  Future<void> _previewReturn(SaleReturnRecord record) async {
    if (printingReturnId != null) return;
    setState(() => printingReturnId = record.id);
    Object? failure;
    try {
      final file = await ref
          .read(zatcaControllerProvider.notifier)
          .downloadReturnPdf(record.id);
      if (!mounted) return;
      await showDocumentPreviewPrintAction(
        context,
        title: record.invoiceNo.isEmpty
            ? 'Return #${record.id}'
            : record.invoiceNo,
        bytes: file.bytes,
        onPrint: () async {
          final printers = ref.read(printerControllerProvider).selectedPrinters;
          await PrinterDocumentService.printPdfBytes(
            file.bytes,
            name: file.fileName,
            printers: printers,
          );
        },
      );
    } catch (error) {
      failure = error;
    } finally {
      if (mounted) setState(() => printingReturnId = null);
    }
    if (failure != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${context.tr('Preview failed')}: $failure')),
      );
    }
  }

  ({String? start, String? end}) _salesDates(DateTimeRange range) {
    if (period == 'All sales') return (start: null, end: null);
    final format = DateFormat('yyyy-MM-dd', 'en');
    final end = range.end;
    return (
      start: format.format(range.start),
      end: format.format(DateTime(end.year, end.month, end.day - 1)),
    );
  }

  void _changeSalesTab(bool returns) {
    setState(() => showingReturns = returns);
    if (!returns &&
        _requestedSalesDates != _salesDates(_periodRange(DateTime.now()))) {
      _reloadInvoicePeriod();
    }
  }

  void _reloadInvoicePeriod() {
    setState(() {
      _invoicePage = null;
      _serverPage = 1;
      _lastServerPage = 1;
    });
    _refreshSales(targetPage: 1);
  }

  DateTimeRange _periodRange(DateTime now) {
    if (period == 'Custom range' && customRange != null) {
      return DateTimeRange(
        start: DateTime(
          customRange!.start.year,
          customRange!.start.month,
          customRange!.start.day,
        ),
        end: DateTime(
          customRange!.end.year,
          customRange!.end.month,
          customRange!.end.day + 1,
        ),
      );
    }
    final today = DateTime(now.year, now.month, now.day);
    return switch (period) {
      'All sales' => DateTimeRange(
        start: DateTime(2020),
        end: today.add(const Duration(days: 1)),
      ),
      'Yesterday' => DateTimeRange(
        start: today.subtract(const Duration(days: 1)),
        end: today,
      ),
      'This week' => DateTimeRange(
        start: today.subtract(Duration(days: now.weekday - 1)),
        end: today.add(const Duration(days: 1)),
      ),
      'This month' => DateTimeRange(
        start: DateTime(now.year, now.month),
        end: today.add(const Duration(days: 1)),
      ),
      _ => DateTimeRange(start: today, end: today.add(const Duration(days: 1))),
    };
  }

  Future<void> _selectPeriod(String value) async {
    if (value != 'Custom range') {
      setState(() {
        period = value;
        page = 1;
      });
      if (!showingReturns) _reloadInvoicePeriod();
      return;
    }
    final selected = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: customRange,
    );
    if (selected != null && mounted) {
      setState(() {
        customRange = selected;
        period = value;
        page = 1;
      });
      if (!showingReturns) _reloadInvoicePeriod();
    }
  }

  Future<void> _showFilters() async {
    var payment = paymentFilter;
    var sync = syncFilter;
    var customer = customerFilter;
    var selectedPeriod = period;
    var selectedRange = customRange;
    var minimum = minimumAmount == null
        ? ''
        : (minimumAmount! / 100).toStringAsFixed(2);
    var maximum = maximumAmount == null
        ? ''
        : (maximumAmount! / 100).toStringAsFixed(2);
    var sort = sortFilter;
    final customers = ref
        .read(appStoreProvider)
        .sales
        .map((sale) => sale.customer)
        .fold<Map<String, Customer>>({}, (items, item) {
          items[item.id] = item;
          return items;
        })
        .values
        .toList();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => FractionallySizedBox(
          heightFactor: .92,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10),
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD7DFDC),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 12, 8),
                child: Row(
                  children: [
                    IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.arrow_back),
                    ),
                    Expanded(
                      child: Text(
                        context.tr('Filters'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    TextButton(
                      onPressed: () => setSheetState(() {
                        payment = 'All';
                        sync = 'All';
                        customer = 'All';
                        selectedPeriod = 'Today';
                        selectedRange = null;
                        minimum = '';
                        maximum = '';
                        sort = 'Newest first';
                      }),
                      child: Text(context.tr('Reset')),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
                  children: [
                    const _SalesFilterLabel('Date range'),
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final value in const [
                          'Today',
                          'Yesterday',
                          'This week',
                          'This month',
                          'Custom range',
                        ])
                          _SalesPeriodButton(
                            label: context.tr(value),
                            selected: selectedPeriod == value,
                            icon: value == 'Custom range'
                                ? Icons.date_range_outlined
                                : null,
                            onTap: () async {
                              if (value == 'Custom range') {
                                final range = await showDateRangePicker(
                                  context: context,
                                  firstDate: DateTime(2020),
                                  lastDate: DateTime.now().add(
                                    const Duration(days: 1),
                                  ),
                                  initialDateRange: selectedRange,
                                );
                                if (range == null) return;
                                selectedRange = range;
                              }
                              setSheetState(() => selectedPeriod = value);
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const _SalesFilterLabel('Customer'),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: customer,
                      items: [
                        DropdownMenuItem(
                          value: 'All',
                          child: Text(context.tr('All customers')),
                        ),
                        ...customers.map(
                          (item) => DropdownMenuItem(
                            value: item.id,
                            child: Text(item.name),
                          ),
                        ),
                      ],
                      onChanged: (value) =>
                          setSheetState(() => customer = value ?? 'All'),
                    ),
                    const SizedBox(height: 20),
                    const _SalesFilterLabel('Payment method'),
                    const SizedBox(height: 6),
                    RadioGroup<String>(
                      groupValue: payment,
                      onChanged: (value) =>
                          setSheetState(() => payment = value ?? 'All'),
                      child: Column(
                        children: [
                          for (final value in const [
                            'All',
                            'Cash',
                            'Card',
                            'UPI',
                            'Credit',
                            'Other',
                          ])
                            RadioListTile<String>(
                              value: value,
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: Text(context.tr(value)),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    const _SalesFilterLabel('Sync status'),
                    const SizedBox(height: 6),
                    RadioGroup<String>(
                      groupValue: sync,
                      onChanged: (value) =>
                          setSheetState(() => sync = value ?? 'All'),
                      child: Column(
                        children: [
                          for (final value in [
                            'All',
                            ...SyncStatus.values.map((item) => item.name),
                          ])
                            RadioListTile<String>(
                              value: value,
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              title: Text(context.tr(value)),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    const _SalesFilterLabel('Amount range'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            initialValue: minimum,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              hintText: context.tr('Min amount'),
                            ),
                            onChanged: (value) => minimum = value,
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 9),
                          child: Text('–'),
                        ),
                        Expanded(
                          child: TextFormField(
                            initialValue: maximum,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: InputDecoration(
                              hintText: context.tr('Max amount'),
                            ),
                            onChanged: (value) => maximum = value,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const _SalesFilterLabel('Sort by'),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: sort,
                      items:
                          const [
                                'Newest first',
                                'Oldest first',
                                'Amount high to low',
                                'Amount low to high',
                              ]
                              .map(
                                (value) => DropdownMenuItem(
                                  value: value,
                                  child: Text(value),
                                ),
                              )
                              .toList(),
                      onChanged: (value) =>
                          setSheetState(() => sort = value ?? 'Newest first'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  22,
                  12,
                  22,
                  14 + MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(sheetContext),
                        child: Text(context.tr('Cancel')),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () {
                          final periodChanged =
                              period != selectedPeriod ||
                              customRange != selectedRange;
                          setState(() {
                            period = selectedPeriod;
                            customRange = selectedRange;
                            paymentFilter = payment;
                            syncFilter = sync;
                            customerFilter = customer;
                            minimumAmount = _amountFromInput(minimum);
                            maximumAmount = _amountFromInput(maximum);
                            sortFilter = sort;
                            page = 1;
                          });
                          Navigator.pop(sheetContext);
                          if (periodChanged && !showingReturns) {
                            _reloadInvoicePeriod();
                          }
                        },
                        child: Text(context.tr('Apply filters')),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  int? _amountFromInput(String value) {
    final parsed = double.tryParse(value.trim());
    return parsed == null ? null : (parsed * 100).round();
  }

  Future<void> _exportSales(List<Sale> sales) async {
    final document = pw.Document(title: 'Eazy POS Sales History');
    final theme = await PdfFonts.arabicTheme();
    document.addPage(
      pw.MultiPage(
        theme: theme,
        build: (_) => [
          pw.Text(
            'Eazy POS - Sales History',
            style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 18),
          pw.TableHelper.fromTextArray(
            headers: const [
              'Invoice',
              'Customer',
              'Date',
              'Items',
              'Payment',
              'Total',
              'Sync',
            ],
            data: sales
                .map(
                  (sale) => [
                    sale.invoiceNo,
                    sale.customer.name,
                    _dateTime(sale.createdAt),
                    sale.items.length.toString(),
                    sale.paymentMethod,
                    money(sale.total),
                    sale.syncStatus.name,
                  ],
                )
                .toList(),
          ),
        ],
      ),
    );
    await Printing.sharePdf(
      bytes: await document.save(),
      filename: 'eazy_pos-sales-history.pdf',
    );
  }

  static String _date(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}/${value.month.toString().padLeft(2, '0')}/${value.year}';
  static String _time(DateTime value) {
    final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
    return '${hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')} ${value.hour >= 12 ? 'PM' : 'AM'}';
  }

  static String _dateTime(DateTime value) => '${_date(value)} ${_time(value)}';

  Future<void> _previewSaleDocument(Sale sale) async {
    try {
      final file = await ref
          .read(invoiceLayoutControllerProvider.notifier)
          .salePdf(
            sale: sale,
            businessName:
                ref
                    .read(appStoreProvider)
                    .business
                    ?.displayName(context.isArabic) ??
                'Eazy POS',
            settings: ref.read(printerControllerProvider).settings,
            arabic: ref.read(localeProvider).languageCode == 'ar',
          );
      if (!mounted) return;
      await showDocumentPreviewPrintAction(
        context,
        title: sale.invoiceNo,
        bytes: file.bytes,
        onPrint: () => _printSaleDocument(sale),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Preview failed: $error')));
      }
    }
  }

  Future<void> _printSaleDocument(Sale sale) async {
    final printerState = ref.read(printerControllerProvider);
    try {
      await ref
          .read(invoiceLayoutControllerProvider.notifier)
          .printSale(
            sale: sale,
            lookupIssuedReceipt: true,
            businessName:
                ref
                    .read(appStoreProvider)
                    .business
                    ?.displayName(context.isArabic) ??
                'Eazy POS',
            settings: printerState.settings,
            printers: printerState.selectedPrinters,
            arabic: ref.read(localeProvider).languageCode == 'ar',
          );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Print failed: $error')));
      }
    }
  }

  Future<void> _exportSalePdf(Sale sale, {required bool share}) async {
    try {
      final file = await ref
          .read(invoiceLayoutControllerProvider.notifier)
          .salePdf(
            sale: sale,
            businessName:
                ref
                    .read(appStoreProvider)
                    .business
                    ?.displayName(context.isArabic) ??
                'Eazy POS',
            settings: ref.read(printerControllerProvider).settings,
            arabic: ref.read(localeProvider).languageCode == 'ar',
          );
      final name = sale.invoiceNo.trim().isEmpty
          ? sale.serverId ?? 'sale'
          : sale.invoiceNo.trim();
      final filename =
          'invoice-${name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '-')}.pdf';
      if (share) {
        await Printing.sharePdf(bytes: file.bytes, filename: filename);
      } else {
        await FilePicker.platform.saveFile(
          dialogTitle: 'Save invoice PDF',
          fileName: filename,
          type: FileType.custom,
          allowedExtensions: const ['pdf'],
          bytes: file.bytes,
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to prepare invoice PDF: $error')),
        );
      }
    }
  }

  void _details(BuildContext context, Sale sale) => showDialog(
    context: context,
    builder: (dialogContext) => _SaleDetailsDialog(
      sale: sale,
      onPreview: () => _previewSaleDocument(sale),
      onPrint: () => _printSaleDocument(sale),
      onDownloadPdf: () => _exportSalePdf(sale, share: false),
      onSharePdf: () => _exportSalePdf(sale, share: true),
      onReturn:
          sale.serverId == null ||
              sale.items.every(
                (line) =>
                    line.sellLineId == null || line.returnableQuantity <= 0,
              )
          ? null
          : () {
              Navigator.pop(dialogContext);
              _showSaleReturn(context, sale);
            },
      onZatca: sale.serverId == null
          ? null
          : () {
              Navigator.pop(dialogContext);
              showZatcaInvoiceDialog(context, ref, sale);
            },
    ),
  );

  Future<void> _showSaleReturn(BuildContext context, Sale sale) async {
    final returnId = await showSaleReturnDialog(context, sale);
    if (!mounted) return;
    if (returnId != null) {
      ScaffoldMessenger.of(this.context).showSnackBar(
        const SnackBar(content: Text('Sale return created successfully.')),
      );
      await _printCreatedReturn(returnId);
    }
  }

  Future<void> _printCreatedReturn(String returnId) async {
    Object? failure;
    try {
      final file = await ref
          .read(zatcaControllerProvider.notifier)
          .downloadReturnPdf(returnId);
      final printers = ref.read(printerControllerProvider).selectedPrinters;
      await PrinterDocumentService.printPdfBytes(
        file.bytes,
        name: file.fileName,
        printers: printers,
      );
    } catch (error) {
      failure = error;
    }
    if (failure != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${context.tr('Print failed')}: $failure')),
      );
    }
  }
}

class _SalesHistoryTabs extends StatelessWidget {
  const _SalesHistoryTabs({
    required this.showingReturns,
    required this.onChanged,
  });

  final bool showingReturns;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: const Color(0xFFEAF2EF),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _SalesHistoryTab(
          label: context.tr('Sales'),
          icon: Icons.receipt_long_outlined,
          selected: !showingReturns,
          onTap: () => onChanged(false),
        ),
        _SalesHistoryTab(
          label: context.tr('Returns'),
          icon: Icons.assignment_return_outlined,
          selected: showingReturns,
          onTap: () => onChanged(true),
        ),
      ],
    ),
  );
}

class _SalesHistoryTab extends StatelessWidget {
  const _SalesHistoryTab({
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
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(9),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      decoration: BoxDecoration(
        color: selected ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        boxShadow: selected
            ? const [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 18,
            color: selected ? AppColors.primary : AppColors.muted,
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: selected ? AppColors.primary : AppColors.muted,
            ),
          ),
        ],
      ),
    ),
  );
}

class _SaleReturnHistoryRow extends StatelessWidget {
  const _SaleReturnHistoryRow({
    required this.record,
    required this.compact,
    required this.printing,
    required this.onPrint,
    required this.onZatca,
  });

  final SaleReturnRecord record;
  final bool compact;
  final bool printing;
  final VoidCallback onPrint;
  final VoidCallback onZatca;

  @override
  Widget build(BuildContext context) {
    final date = record.createdAt;
    final dateText =
        '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year} '
        '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
    final statusColor = record.paymentStatus.toLowerCase() == 'paid'
        ? AppColors.primary
        : const Color(0xFFB76E00);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 20,
        vertical: compact ? 14 : 16,
      ),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFFE0E7E4))),
      ),
      child: compact
          ? Row(
              children: [
                const CircleAvatar(
                  backgroundColor: Color(0xFFFFEDD9),
                  foregroundColor: Color(0xFFE97513),
                  child: Icon(Icons.assignment_return_outlined),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        record.invoiceNo.isEmpty
                            ? 'Return #${record.id}'
                            : record.invoiceNo,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${record.parentInvoiceNo.isEmpty ? 'Original sale' : record.parentInvoiceNo} • ${record.customerName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: AppColors.muted),
                      ),
                      const SizedBox(height: 4),
                      Text(dateText, style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      money(record.total),
                      style: const TextStyle(
                        color: AppColors.primary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      record.paymentStatus.toUpperCase(),
                      style: TextStyle(
                        color: statusColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton.outlined(
                          tooltip: context.tr('Preview'),
                          visualDensity: VisualDensity.compact,
                          onPressed: printing ? null : onPrint,
                          icon: printing
                              ? const SizedBox.square(
                                  dimension: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.preview_outlined, size: 18),
                        ),
                        const SizedBox(width: 6),
                        IconButton.outlined(
                          tooltip: context.tr('Submit return to ZATCA'),
                          visualDensity: VisualDensity.compact,
                          onPressed: printing ? null : onZatca,
                          icon: const Icon(
                            Icons.verified_user_outlined,
                            size: 18,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            )
          : Row(
              children: [
                const SizedBox(
                  width: 48,
                  child: CircleAvatar(
                    backgroundColor: Color(0xFFFFEDD9),
                    foregroundColor: Color(0xFFE97513),
                    child: Icon(Icons.assignment_return_outlined),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: _ReturnCell(
                    primary: record.invoiceNo.isEmpty
                        ? 'Return #${record.id}'
                        : record.invoiceNo,
                    secondary: 'Original: ${record.parentInvoiceNo}',
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: _ReturnCell(
                    primary: record.customerName,
                    secondary: dateText,
                  ),
                ),
                Expanded(
                  child: _ReturnCell(
                    primary: record.paymentMethod.toUpperCase(),
                    secondary: record.paymentStatus.toUpperCase(),
                    secondaryColor: statusColor,
                  ),
                ),
                SizedBox(
                  width: 130,
                  child: Text(
                    money(record.total),
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                      color: AppColors.primary,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                OutlinedButton.icon(
                  onPressed: printing ? null : onPrint,
                  icon: printing
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.print_outlined, size: 18),
                  label: Text(context.tr(printing ? 'Loading…' : 'Preview')),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: printing ? null : onZatca,
                  icon: const Icon(Icons.verified_user_outlined, size: 18),
                  label: const Text('ZATCA'),
                ),
              ],
            ),
    );
  }
}

class _ReturnCell extends StatelessWidget {
  const _ReturnCell({
    required this.primary,
    required this.secondary,
    this.secondaryColor = AppColors.muted,
  });

  final String primary;
  final String secondary;
  final Color secondaryColor;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          primary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 3),
        Text(
          secondary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: secondaryColor, fontSize: 12),
        ),
      ],
    ),
  );
}

class _SaleReturnDialog extends ConsumerStatefulWidget {
  const _SaleReturnDialog({required this.sale});
  final Sale sale;

  @override
  ConsumerState<_SaleReturnDialog> createState() => _SaleReturnDialogState();
}

class _SaleReturnDialogState extends ConsumerState<_SaleReturnDialog> {
  late final Map<String, int> quantities = {
    for (final line in widget.sale.items)
      if (line.sellLineId != null) line.sellLineId!: 0,
  };
  bool submitting = false;
  String? error;

  int get refundTotal => widget.sale.items.fold(0, (total, line) {
    final quantity = quantities[line.sellLineId] ?? 0;
    if (quantity <= 0) return total;
    return total + (line.returnUnitPrice * quantity);
  });

  @override
  Widget build(BuildContext context) {
    final mobile = MediaQuery.sizeOf(context).width < 600;
    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: mobile ? 12 : 40,
        vertical: mobile ? 18 : 32,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 18, 12, 14),
              child: Row(
                children: [
                  const CircleAvatar(
                    backgroundColor: Color(0xFFE3F5EF),
                    child: Icon(
                      Icons.keyboard_return_rounded,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Return ${widget.sale.invoiceNo}',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const Text(
                          'Select the items and quantities being returned.',
                          style: TextStyle(color: AppColors.muted),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: submitting ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                padding: const EdgeInsets.all(18),
                itemCount: widget.sale.items.length,
                separatorBuilder: (_, __) => const Divider(height: 24),
                itemBuilder: (context, index) {
                  final line = widget.sale.items[index];
                  final lineId = line.sellLineId;
                  final available = line.returnableQuantity;
                  final quantity = quantities[lineId] ?? 0;
                  return Row(
                    children: [
                      ProductImage(
                        line.product.imageUrl,
                        width: 52,
                        height: 52,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              line.product.displayName(context.isArabic),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              lineId == null
                                  ? 'Return unavailable for this line'
                                  : '$available of ${line.quantity} available',
                              style: TextStyle(
                                color: lineId == null || available == 0
                                    ? AppColors.danger
                                    : AppColors.muted,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        money(line.returnUnitPrice * quantity),
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(width: 12),
                      Container(
                        decoration: BoxDecoration(
                          border: Border.all(color: const Color(0xFFD7DFDC)),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed: quantity <= 0 || submitting
                                  ? null
                                  : () => setState(
                                      () => quantities[lineId!] = quantity - 1,
                                    ),
                              icon: const Icon(Icons.remove, size: 18),
                            ),
                            SizedBox(
                              width: 24,
                              child: Text(
                                '$quantity',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              onPressed:
                                  lineId == null ||
                                      quantity >= available ||
                                      submitting
                                  ? null
                                  : () => setState(
                                      () => quantities[lineId] = quantity + 1,
                                    ),
                              icon: const Icon(Icons.add, size: 18),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
              decoration: const BoxDecoration(
                color: Color(0xFFF7FAF9),
                border: Border(top: BorderSide(color: Color(0xFFE1E7E5))),
              ),
              child: Column(
                children: [
                  if (error != null) ...[
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        error!,
                        style: const TextStyle(color: AppColors.danger),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      const Text(
                        'Refund total',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const Spacer(),
                      Text(
                        money(refundTotal),
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: submitting
                              ? null
                              : () => Navigator.pop(context),
                          child: Text(context.tr('Cancel')),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: refundTotal <= 0 || submitting
                              ? null
                              : _submit,
                          icon: submitting
                              ? const SizedBox.square(
                                  dimension: 17,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.keyboard_return_rounded),
                          label: Text(
                            submitting ? 'Creating return...' : 'Create return',
                          ),
                        ),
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

  Future<void> _submit() async {
    setState(() {
      submitting = true;
      error = null;
    });
    try {
      final returnId = await ref
          .read(backendControllerProvider.notifier)
          .createSaleReturn(sale: widget.sale, quantities: quantities);
      ref.invalidate(saleReturnsProvider);
      if (mounted) Navigator.pop(context, returnId);
    } on ApiException catch (exception) {
      if (mounted) {
        setState(() {
          submitting = false;
          error = exception.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          submitting = false;
          error = 'Unable to create the sale return. Please retry.';
        });
      }
    }
  }
}

class _SalesPeriodButton extends StatelessWidget {
  const _SalesPeriodButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? AppColors.primary : Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(9),
      side: BorderSide(
        color: selected ? AppColors.primary : const Color(0xFFE1E7E5),
      ),
    ),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 17,
                color: selected ? Colors.white : AppColors.ink,
              ),
              const SizedBox(width: 7),
            ],
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : AppColors.ink,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SalesFilterLabel extends StatelessWidget {
  const _SalesFilterLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) => Text(
    context.tr(label),
    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
  );
}

class _SalesToolbarButton extends StatelessWidget {
  const _SalesToolbarButton({
    required this.icon,
    required this.label,
    this.trailing,
    this.onTap,
  });
  final IconData icon;
  final IconData? trailing;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: onTap,
    icon: Icon(icon, size: 18),
    label: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label),
        if (trailing != null) ...[
          const SizedBox(width: 6),
          Icon(trailing, size: 18),
        ],
      ],
    ),
    style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
    ),
  );
}

class _SalesSummaryCard extends StatelessWidget {
  const _SalesSummaryCard({
    required this.label,
    required this.value,
    required this.icon,
    required this.tint,
    required this.iconColor,
  });
  final String label, value;
  final IconData icon;
  final Color tint, iconColor;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 240;
      return Surface(
        padding: EdgeInsets.all(compact ? 10 : 16),
        child: Row(
          children: [
            Container(
              width: compact ? 38 : 48,
              height: compact ? 38 : 48,
              decoration: BoxDecoration(color: tint, shape: BoxShape.circle),
              child: Icon(icon, color: iconColor, size: compact ? 20 : 24),
            ),
            SizedBox(width: compact ? 9 : 13),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr(label),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.muted,
                      fontSize: compact ? 11 : null,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 3),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      value,
                      style: TextStyle(
                        fontSize: compact ? 18 : 22,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _SalesTableHeader extends StatelessWidget {
  const _SalesTableHeader();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: Color(0xFFE1E7E5))),
    ),
    child: const Row(
      children: [
        Expanded(flex: 16, child: Text('Invoice')),
        Expanded(flex: 19, child: Text('Customer')),
        Expanded(flex: 16, child: Text('Date & time')),
        Expanded(flex: 9, child: Text('Items')),
        Expanded(flex: 13, child: Text('Total amount')),
        Expanded(flex: 15, child: Text('Payment / sync')),
        SizedBox(width: 64, child: Text('Actions')),
      ],
    ),
  );
}

class _SalesTransactionRow extends StatelessWidget {
  const _SalesTransactionRow({
    required this.sale,
    required this.compact,
    required this.onTap,
  });
  final Sale sale;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final synced = sale.syncStatus != SyncStatus.pending;
    if (compact) {
      return InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xFFE1E7E5))),
          ),
          child: Row(
            children: [
              const CircleAvatar(
                backgroundColor: Color(0xFFE3F5EF),
                child: Icon(
                  Icons.receipt_long_outlined,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sale.invoiceNo,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${sale.customer.name} • ${_SalesScreenState._dateTime(sale.createdAt)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: [
                        _SalePaymentBadge(sale: sale),
                        StatusBadge(
                          synced ? 'Synced' : 'Pending',
                          color: synced ? AppColors.primary : AppColors.accent,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    money(sale.total),
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                  Text(
                    '${sale.items.length} ${context.tr('items')}',
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: Color(0xFFE1E7E5))),
        ),
        child: Row(
          children: [
            Expanded(flex: 16, child: _invoice()),
            Expanded(flex: 19, child: _customer()),
            Expanded(
              flex: 16,
              child: Text(
                '${_SalesScreenState._date(sale.createdAt)}\n${_SalesScreenState._time(sale.createdAt)}',
              ),
            ),
            Expanded(
              flex: 9,
              child: Text('${sale.items.length}\n${context.tr('items')}'),
            ),
            Expanded(
              flex: 13,
              child: Text(
                money(sale.total),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            Expanded(
              flex: 15,
              child: Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  _SalePaymentBadge(sale: sale),
                  StatusBadge(
                    synced ? 'Synced' : 'Pending sync',
                    color: synced ? AppColors.primary : AppColors.accent,
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 64,
              child: IconButton(
                onPressed: onTap,
                icon: const Icon(Icons.more_vert),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _invoice() => Row(
    children: [
      const CircleAvatar(
        backgroundColor: Color(0xFFE3F5EF),
        child: Icon(Icons.receipt_long_outlined, color: AppColors.primary),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          sale.invoiceNo,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
    ],
  );

  Widget _customer() =>
      Text(sale.customer.name, maxLines: 2, overflow: TextOverflow.ellipsis);
}

class _SaleDetailsDialog extends StatelessWidget {
  const _SaleDetailsDialog({
    required this.sale,
    required this.onPreview,
    required this.onPrint,
    required this.onDownloadPdf,
    required this.onSharePdf,
    required this.onReturn,
    required this.onZatca,
  });

  final Sale sale;
  final VoidCallback onPreview;
  final VoidCallback onPrint;
  final VoidCallback onDownloadPdf;
  final VoidCallback onSharePdf;
  final VoidCallback? onReturn;
  final VoidCallback? onZatca;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 600;
    return SafeArea(
      child: Dialog(
        insetPadding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 32,
          vertical: compact ? 12 : 28,
        ),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: compact ? 0 : 560,
            maxWidth: 640,
            maxHeight: size.height - (compact ? 24 : 56),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(context, compact),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    compact ? 14 : 22,
                    compact ? 14 : 18,
                    compact ? 14 : 22,
                    compact ? 12 : 18,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _status(context, compact),
                      const SizedBox(height: 14),
                      _items(context),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 16,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF0F7F4),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Text(
                              context.tr('Total'),
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const Spacer(),
                            RiyalAmount(
                              sale.total,
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: 24,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final twoColumns = constraints.maxWidth < 470;
                          final width = twoColumns
                              ? (constraints.maxWidth - 10) / 2
                              : (constraints.maxWidth - 30) / 4;
                          return Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              _action(
                                context,
                                width,
                                Icons.visibility_outlined,
                                'Preview',
                                onPreview,
                                compact: compact,
                              ),
                              _action(
                                context,
                                width,
                                Icons.print_outlined,
                                'Print',
                                onPrint,
                                primary: true,
                                compact: compact,
                              ),
                              _action(
                                context,
                                width,
                                Icons.download_outlined,
                                'Download PDF',
                                onDownloadPdf,
                                compact: compact,
                              ),
                              _action(
                                context,
                                width,
                                Icons.share_outlined,
                                'Share PDF',
                                onSharePdf,
                                compact: compact,
                              ),
                              _action(
                                context,
                                width,
                                Icons.keyboard_return_rounded,
                                'Return',
                                onReturn,
                                compact: compact,
                              ),
                              _action(
                                context,
                                width,
                                Icons.verified_user_outlined,
                                'ZATCA',
                                onZatca,
                                compact: compact,
                              ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 16),
                      const Divider(height: 1),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(context.tr('Close')),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _status(BuildContext context, bool compact) {
    final credit = _isCreditSale(sale);
    final color = credit ? const Color(0xFF9A5B00) : AppColors.primary;
    return Container(
      padding: EdgeInsets.all(compact ? 14 : 18),
      decoration: BoxDecoration(
        color: credit ? const Color(0xFFFFF9ED) : const Color(0xFFF3FAF7),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: credit ? const Color(0xFFE5B45B) : const Color(0xFFB8DDD0),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: compact ? 46 : 54,
            height: compact ? 46 : 54,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(
              credit ? Icons.schedule_rounded : Icons.check_rounded,
              color: Colors.white,
              size: compact ? 27 : 31,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  credit ? context.tr('Credit sale') : context.tr('Paid sale'),
                  style: TextStyle(
                    fontSize: compact ? 17 : 19,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  credit
                      ? '${context.tr('Outstanding')}: ${money(sale.total)}'
                      : _salePaymentLabel(context, sale),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.muted),
                ),
              ],
            ),
          ),
          if (!compact) _SalePaymentBadge(sale: sale),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, bool compact) => Container(
    padding: EdgeInsets.fromLTRB(
      compact ? 16 : 26,
      compact ? 16 : 24,
      compact ? 10 : 18,
      compact ? 16 : 24,
    ),
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        colors: [Color(0xFFE8F7F2), Colors.white],
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
      ),
    ),
    child: Row(
      children: [
        Container(
          width: compact ? 56 : 76,
          height: compact ? 56 : 76,
          decoration: const BoxDecoration(
            color: Color(0xFFD4F0E7),
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.receipt_long_rounded,
            color: AppColors.primary,
            size: compact ? 29 : 36,
          ),
        ),
        SizedBox(width: compact ? 12 : 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('SALE NO.'),
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: .7,
                ),
              ),
              Text(
                sale.invoiceNo,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 23 : 28,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFDFF2EC),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.person_rounded,
                      color: AppColors.primary,
                      size: 17,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        sale.customer.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        IconButton.outlined(
          tooltip: context.tr('Close'),
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    ),
  );

  Widget _items(BuildContext context) => Container(
    decoration: BoxDecoration(
      border: Border.all(color: const Color(0xFFE1E7E5)),
      borderRadius: BorderRadius.circular(14),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        Container(
          color: const Color(0xFFFAFBFB),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              const SizedBox(width: 36, child: Text('#')),
              Expanded(child: Text(context.tr('Item'))),
              Text(context.tr('Price')),
            ],
          ),
        ),
        for (final entry in sale.items.asMap().entries)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            child: Row(
              children: [
                SizedBox(width: 36, child: Text('${entry.key + 1}')),
                Expanded(
                  child: Text(
                    entry.value.product.displayName(context.isArabic),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 10),
                RiyalAmount(entry.value.total),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _action(
    BuildContext context,
    double width,
    IconData icon,
    String label,
    VoidCallback? onPressed, {
    bool primary = false,
    bool compact = false,
  }) => SizedBox(
    width: width,
    height: compact ? 66 : 74,
    child: primary
        ? FilledButton(
            onPressed: onPressed,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 25),
                const SizedBox(height: 5),
                Text(context.tr(label)),
              ],
            ),
          )
        : OutlinedButton(
            onPressed: onPressed,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 25),
                const SizedBox(height: 5),
                Text(context.tr(label)),
              ],
            ),
          ),
  );
}

bool _isCreditSale(Sale sale) {
  final method = sale.paymentMethod.trim().toLowerCase();
  return method == 'due' || method == 'credit';
}

String _salePaymentLabel(BuildContext context, Sale sale) {
  if (_isCreditSale(sale)) return context.tr('Payment due');
  final method = sale.paymentMethod.trim();
  if (method.isEmpty) return context.tr('Paid');
  return '${context.tr('Paid')} • ${context.tr(method)}';
}

class _SalePaymentBadge extends StatelessWidget {
  const _SalePaymentBadge({required this.sale});
  final Sale sale;

  @override
  Widget build(BuildContext context) {
    final credit = _isCreditSale(sale);
    return StatusBadge(
      _salePaymentLabel(context, sale),
      color: credit ? const Color(0xFFB7791F) : AppColors.primary,
    );
  }
}

class _SalesMobileSectionHeader extends StatelessWidget {
  const _SalesMobileSectionHeader({
    required this.title,
    required this.icon,
    required this.count,
    this.iconColor = AppColors.primary,
    this.onTap,
  });

  final String title;
  final IconData icon;
  final int count;
  final Color iconColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(14, 11, 10, 10),
    decoration: const BoxDecoration(
      border: Border(bottom: BorderSide(color: Color(0xFFE1E7E5))),
    ),
    child: Row(
      children: [
        CircleAvatar(
          radius: 15,
          backgroundColor: iconColor.withValues(alpha: .1),
          child: Icon(icon, size: 17, color: iconColor),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            context.tr(title),
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
          ),
        ),
        if (count > 0)
          Text(
            '$count',
            style: const TextStyle(color: AppColors.muted, fontSize: 12),
          ),
        if (onTap != null) ...[
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 11),
            ),
            child: Text(context.tr('View all')),
          ),
        ],
      ],
    ),
  );
}

class _SalesPagination extends StatelessWidget {
  const _SalesPagination({
    required this.total,
    required this.page,
    required this.pageCount,
    required this.rowsPerPage,
    required this.onPageChanged,
    required this.onRowsChanged,
  });
  final int total, page, pageCount, rowsPerPage;
  final ValueChanged<int> onPageChanged, onRowsChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: LayoutBuilder(
      builder: (_, constraints) => Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 10,
        children: [
          Text(
            total == 0
                ? context.tr('No transactions')
                : '${context.tr('Invoices on this page')}: $total',
            style: const TextStyle(color: AppColors.muted),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton.outlined(
                onPressed: page > 1 ? () => onPageChanged(page - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              const SizedBox(width: 8),
              StatusBadge('$page / $pageCount', color: AppColors.primary),
              const SizedBox(width: 8),
              IconButton.outlined(
                onPressed: page < pageCount
                    ? () => onPageChanged(page + 1)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
              if (constraints.maxWidth > 520) ...[
                const SizedBox(width: 16),
                Text(context.tr('Rows per page')),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: rowsPerPage,
                  items: const [10, 20, 50]
                      .map(
                        (value) => DropdownMenuItem(
                          value: value,
                          child: Text('$value'),
                        ),
                      )
                      .toList(),
                  onChanged: (value) {
                    if (value != null) onRowsChanged(value);
                  },
                ),
              ],
            ],
          ),
        ],
      ),
    ),
  );
}

class LegacyReportsScreen extends ConsumerWidget {
  const LegacyReportsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStoreProvider);
    final report = s.profitLoss;
    final total = report?.totalSales ?? 0;
    final trend = s.sales.take(10).toList().reversed.toList();
    final maxSale = trend.fold<int>(
      0,
      (maximum, sale) => sale.total > maximum ? sale.total : maximum,
    );
    final units = <String, double>{};
    for (final sale in s.sales) {
      for (final item in sale.items) {
        units.update(
          item.product.displayName(context.isArabic),
          (v) => v + item.quantity,
          ifAbsent: () => item.quantity,
        );
      }
    }
    final top = units.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return PagePad(
      child: ListView(
        children: [
          const PageTitle(
            'Sales report',
            subtitle: 'Performance reported by EazyERP.',
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (_, c) => GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: c.maxWidth > 800 ? 4 : 2,
              childAspectRatio: 1.8,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              children: [
                MetricCard(
                  label: 'Total sales',
                  value: money(total),
                  icon: Icons.trending_up,
                ),
                MetricCard(
                  label: 'Total orders',
                  value: '${s.sales.length}',
                  icon: Icons.receipt,
                ),
                MetricCard(
                  label: 'Gross profit',
                  value: money(report?.grossProfit ?? 0),
                  icon: Icons.analytics_outlined,
                ),
                MetricCard(
                  label: 'Net profit',
                  value: money(report?.netProfit ?? 0),
                  icon: Icons.account_balance_outlined,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('Sales trend'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  height: 180,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final sale in trend)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            child: Container(
                              height: maxSale == 0
                                  ? 0
                                  : 160 * sale.total / maxSale,
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: .22),
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(6),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('Top selling products'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                for (final e in top.take(5))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(e.key),
                    trailing: StatusBadge('${e.value} sold'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SyncScreen extends ConsumerWidget {
  const SyncScreen({super.key});
  Future<void> _dismissKitchenTickets(
    BuildContext context,
    WidgetRef ref,
    Set<String> ids,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Dismiss pending kitchen tickets?'),
        content: Text(
          'Dismiss ${ids.length} pending print requests for sales already in ERP. '
          'Sales waiting to sync will stay in the queue.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Dismiss tickets'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref
          .read(offlinePosControllerProvider.notifier)
          .dismissSyncedKitchenTickets(ids);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.toString())),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(appStoreProvider);
    final offline = ref.watch(offlinePosControllerProvider);
    final register = ref.watch(cashRegisterControllerProvider).value;
    final offlineState = offline.value;
    final offlineCheckout = offlineState?.offlineCheckout == true ||
        ref.watch(authControllerProvider).asData?.value == 'offline-local-session';
    final dismissibleTicketIds = <String>{
      for (final order in offlineState?.queue ?? const [])
        if (order.canDismissKitchenTicket) order.clientTransactionId,
    };
    final pendingMessages = {
      for (final order in offlineState?.queue ?? const [])
        if (order.pending && order.message != null) order.message!,
    };
    return PagePad(
      child: ListView(
        children: [
          const PageTitle(
            'Synchronization',
            subtitle: 'Refresh data directly from EazyERP.',
          ),
          const SizedBox(height: 18),
          LayoutBuilder(
            builder: (_, c) => GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 3,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: c.maxWidth > 700 ? 2.3 : .95,
              children: [
                const MetricCard(
                  label: 'Internet status',
                  value: 'Online',
                  icon: Icons.wifi,
                ),
                MetricCard(
                  label: 'Products',
                  value: '${s.products.length}',
                  icon: Icons.inventory_2_outlined,
                ),
                MetricCard(
                  label: 'Customers',
                  value: '${s.customers.length}',
                  icon: Icons.people_outline,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Offline POS readiness',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    StatusBadge(
                      offlineState?.ready == true ? 'Ready' : 'Not prepared',
                      color: offlineState?.ready == true
                          ? AppColors.primary
                          : AppColors.danger,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  offlineState?.ready == true
                      ? '${offlineState!.awaitingSyncCount} order(s) waiting to sync. ${offlineState.kitchenPrintCount} synced order(s) waiting for kitchen printing. ${offlineState.catalog.products.length} products cached. Authorization expires ${DateFormat('dd MMM yyyy, HH:mm').format(offlineState.context!.authorizedUntil.toLocal())}.'
                      : 'Connect once with an open register to authorize this device for offline sales.',
                  style: const TextStyle(color: AppColors.muted),
                ),
                if (offlineState?.queue.any(
                      (item) => item.status == 'print_pending',
                    ) ==
                    true) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'A kitchen order reached the server but its ticket has not printed. Check printer routes, then retry sync.',
                    style: TextStyle(color: AppColors.danger),
                  ),
                ],
                for (final message in pendingMessages.take(3)) ...[
                  const SizedBox(height: 8),
                  Text(
                    message,
                    style: const TextStyle(color: AppColors.danger),
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Chip(
                      avatar: Icon(offlineCheckout
                          ? Icons.offline_bolt_outlined
                          : Icons.cloud_done_outlined),
                      label: Text(offlineCheckout
                          ? 'Offline checkout active'
                          : 'Online checkout active'),
                    ),
                    FilledButton.icon(
                      onPressed:
                          offline.isLoading ||
                              register == null ||
                              s.locations.isEmpty
                          ? null
                          : () async {
                              try {
                                await ref
                                    .read(offlinePosControllerProvider.notifier)
                                    .prepare(
                                      locationId: register.locationId,
                                      cashRegisterId: register.id,
                                    );
                                await ref
                                    .read(offlinePosControllerProvider.notifier)
                                    .setOfflineCheckout(true);
                                try {
                                  await ref
                                      .read(
                                        invoiceLayoutControllerProvider
                                            .notifier,
                                      )
                                      .downloadOfflinePosLayouts(
                                        register.locationId,
                                      );
                                } catch (_) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Offline sales are ready. ERP layouts could not be downloaded for this location.',
                                        ),
                                      ),
                                    );
                                  }
                                  return;
                                }
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Offline POS is ready on this device.',
                                      ),
                                    ),
                                  );
                                }
                              } catch (error) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(error.toString())),
                                  );
                                }
                              }
                            },
                      icon: const Icon(Icons.offline_bolt_outlined),
                      label: const Text('Prepare and use offline checkout'),
                    ),
                    if (offlineState?.ready == true && !offlineCheckout)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.offline_bolt_outlined),
                        label: const Text('Use prepared offline checkout'),
                        onPressed: () async {
                          try {
                            await ref
                                .read(offlinePosControllerProvider.notifier)
                                .setOfflineCheckout(true);
                          } catch (error) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(error.toString())),
                              );
                            }
                          }
                        },
                      ),
                    if (offlineState?.context != null ||
                        ref.watch(authControllerProvider).asData?.value == 'offline-local-session')
                      OutlinedButton.icon(
                        icon: const Icon(Icons.cloud_done_outlined),
                        label: const Text('Use online checkout'),
                        onPressed: !offlineCheckout ? null : () async {
                          try {
                            await ref
                                .read(offlinePosControllerProvider.notifier)
                                .resumeOnlineCheckout();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Online checkout selected.'),
                                ),
                              );
                            }
                          } catch (error) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(error.toString())),
                              );
                            }
                          }
                        },
                      ),
                    OutlinedButton.icon(
                      onPressed:
                          (offlineState?.awaitingSyncCount ?? 0) == 0 ||
                              offlineState?.syncing == true
                          ? null
                          : () async {
                              try {
                                await ref
                                    .read(offlinePosControllerProvider.notifier)
                                    .syncNow();
                              } catch (error) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(error.toString())),
                                  );
                                }
                              }
                            },
                      icon: offlineState?.syncing == true
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.cloud_sync_outlined),
                      label: Text(
                        'Sync queued orders (${offlineState?.awaitingSyncCount ?? 0})',
                      ),
                    ),
                    if ((offlineState?.kitchenPrintCount ?? 0) > 0)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.print_outlined),
                        label: Text(
                          'Retry kitchen tickets (${offlineState!.kitchenPrintCount})',
                        ),
                        onPressed: offlineState.syncing
                            ? null
                            : () async {
                                try {
                                  await ref
                                      .read(
                                        offlinePosControllerProvider.notifier,
                                      )
                                      .syncNow(retryKitchenPrints: true);
                                } catch (error) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text(error.toString())),
                                    );
                                  }
                                }
                              },
                      ),
                    if (dismissibleTicketIds.isNotEmpty)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.block_outlined),
                        label: Text(
                          'Dismiss pending kitchen tickets (${dismissibleTicketIds.length})',
                        ),
                        onPressed: offlineState?.syncing == true
                            ? null
                            : () => _dismissKitchenTickets(
                                context,
                                ref,
                                dismissibleTicketIds,
                              ),
                      ),
                    OutlinedButton.icon(
                      onPressed:
                          offlineState?.ready != true || offline.isLoading
                          ? null
                          : () async {
                              try {
                                await ref
                                    .read(offlinePosControllerProvider.notifier)
                                    .refreshCatalogChanges();
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Offline catalog is up to date.',
                                      ),
                                    ),
                                  );
                                }
                              } catch (error) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text(error.toString())),
                                  );
                                }
                              }
                            },
                      icon: const Icon(Icons.inventory_2_outlined),
                      label: const Text('Update offline catalog'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.tr('Backend data'),
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: () =>
                          ref.invalidate(backendControllerProvider),
                      icon: const Icon(Icons.sync),
                      label: Text(context.tr('Sync now')),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.cloud_done_outlined),
                  title: Text('API-backed mode'),
                  subtitle: Text(
                    'Products, categories, customers, sales, stock, and reports are loaded from EazyERP.',
                  ),
                  trailing: StatusBadge('Connected'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appStoreProvider);
    final preferredPosMode = ref.watch(posOperatingModeProvider);
    final roleAccess = ref.watch(posRoleAccessProvider).asData?.value;
    if (roleAccess?.isVanSalesUser == true) {
      return const _VanSalesSettings();
    }
    final posMode =
        roleAccess?.effectiveMode(preferredPosMode) ?? preferredPosMode;
    final business = state.business;
    final user = state.user;
    final locationNames = state.locations.map((item) => item.name).join(', ');
    final sections = [
      (
        'Business profile',
        '${business?.name ?? ''} • ${business?.currencyCode ?? ''} • ${business?.timeZone ?? ''}',
        Icons.store_outlined,
        '/settings/business',
      ),
      (
        'Tax settings',
        business?.taxLabel.isNotEmpty == true
            ? business!.taxLabel
            : 'No default business tax',
        Icons.percent,
        '/settings/taxes',
      ),
      ('Business locations', locationNames, Icons.location_on_outlined, null),
      (
        'User & profile',
        '${user?.name ?? ''} • ${user?.isAdmin == true ? 'Administrator' : user?.username ?? ''}',
        Icons.person_outline,
        null,
      ),
      (
        'Subscription & users',
        'View your package, included users and available seats',
        Icons.workspace_premium_outlined,
        '/settings/subscription',
      ),
      (
        'ZATCA e-invoicing',
        'Device onboarding, compliance status and invoice submissions',
        Icons.verified_user_outlined,
        '/zatca',
      ),
      (
        'Printers & documents',
        'Billing, quotation, kitchen and barcode printer profiles',
        Icons.print_outlined,
        '/settings/printers',
      ),
    ];
    return PagePad(
      child: ListView(
        children: [
          const PageTitle(
            'Settings',
            subtitle: 'Configure your business and connected services.',
          ),
          const SizedBox(height: 18),
          const AppUpdateSettingsCard(),
          const SizedBox(height: 10),
          _PosOperatingModeSettings(
            mode: posMode,
            roleAccess: roleAccess,
            onChanged: (mode) async {
              await ref.read(posOperatingModeProvider.notifier).setMode(mode);
              if (context.mounted) {
                ScaffoldMessenger.of(context)
                  ..clearSnackBars()
                  ..showSnackBar(
                    SnackBar(
                      duration: const Duration(seconds: 3),
                      showCloseIcon: true,
                      content: Text(
                        '${context.tr(mode.label)} ${context.tr('is now the default POS for this device.')}',
                      ),
                    ),
                  );
              }
            },
          ),
          const SizedBox(height: 10),
          _BusinessSaleSettings(
            allowOverselling: state.allowOverselling,
            onChanged: (value) async {
              try {
                await ref
                    .read(backendControllerProvider.notifier)
                    .updateAllowOverselling(value);
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        value
                            ? 'Overselling is enabled for POS sales.'
                            : 'Overselling is disabled for POS sales.',
                      ),
                    ),
                  );
                }
              } catch (error) {
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(error.toString())));
                }
              }
            },
          ),
          const SizedBox(height: 10),
          _PaymentMethodSettings(options: state.posPaymentOptions),
          const SizedBox(height: 10),
          const _UpiIdSettings(),
          const SizedBox(height: 10),
          const _OrderTypeSettings(),
          const SizedBox(height: 10),
          const Surface(child: CustomerDisplaySetting()),
          const SizedBox(height: 10),
          for (final section in sections)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Surface(
                child: ListTile(
                  onTap: section.$4 == null
                      ? null
                      : () => context.go(section.$4!),
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(child: Icon(section.$3)),
                  title: Text(
                    context.tr(section.$1),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(context.tr(section.$2)),
                  trailing: section.$4 == null
                      ? null
                      : const Icon(Icons.chevron_right),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _VanSalesSettings extends ConsumerWidget {
  const _VanSalesSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider).languageCode;
    return PagePad(
      child: ListView(
        children: [
          const PageTitle(
            'Settings',
            subtitle: 'Essential settings for this van sales device.',
          ),
          const SizedBox(height: 18),
          const Surface(child: CustomerDisplaySetting()),
          const SizedBox(height: 10),
          const AppUpdateSettingsCard(),
          const SizedBox(height: 10),
          Surface(
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(child: Icon(Icons.language)),
                  title: Text(
                    context.tr('Language'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(locale == 'ar' ? 'العربية' : 'English'),
                  trailing: DropdownButton<String>(
                    value: locale,
                    underline: const SizedBox.shrink(),
                    items: const [
                      DropdownMenuItem(value: 'en', child: Text('English')),
                      DropdownMenuItem(value: 'ar', child: Text('العربية')),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        ref.read(localeProvider.notifier).setLanguage(value);
                      }
                    },
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    child: Icon(Icons.print_outlined),
                  ),
                  title: Text(
                    context.tr('Printers & documents'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    context.tr('Configure invoice layouts and printers'),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.go('/settings/printers'),
                ),
                const Divider(height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(child: Icon(Icons.sync)),
                  title: Text(
                    context.tr('Sync & status'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    context.tr('Review connection and pending sales'),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.go('/sync'),
                ),
                const Divider(height: 1),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const CircleAvatar(
                    child: Icon(Icons.account_circle_outlined),
                  ),
                  title: Text(
                    context.tr('Account & logout'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    context.tr('Switch cashier or end this session'),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showAccountMenu(context, ref),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderTypeSettings extends ConsumerWidget {
  const _OrderTypeSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(orderTypeSettingsProvider).apply();
    return Surface(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const CircleAvatar(child: Icon(Icons.restaurant_menu_rounded)),
        title: Text(
          context.tr('POS order types'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          enabled.map((item) => context.tr(item.label)).join(' • '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showDialog<void>(
          context: context,
          builder: (_) => const _OrderTypeSettingsDialog(),
        ),
      ),
    );
  }
}

class _OrderTypeSettingsDialog extends ConsumerWidget {
  const _OrderTypeSettingsDialog();

  IconData _icon(String code) => switch (code) {
    'Dine in' => Icons.restaurant_outlined,
    'Delivery' => Icons.local_shipping_outlined,
    _ => Icons.shopping_bag_outlined,
  };

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    PosOrderType option,
  ) async {
    final controller = TextEditingController(text: option.label);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Order type name')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 30,
          decoration: InputDecoration(labelText: context.tr('Display name')),
          onSubmitted: (value) => Navigator.pop(context, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text),
            child: Text(context.tr('Save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value != null) {
      await ref
          .read(orderTypeSettingsProvider.notifier)
          .rename(option.code, value);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(orderTypeSettingsProvider);
    final ordered = settings.copyWith(disabledCodes: const {}).apply();
    final enabledCount = ordered
        .where((item) => !settings.disabledCodes.contains(item.code))
        .length;
    return AlertDialog(
      title: Text(context.tr('POS order types')),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr(
                'Choose which order types appear in POS, rename them, and set their order.',
              ),
              style: const TextStyle(color: AppColors.muted),
            ),
            const SizedBox(height: 12),
            if (enabledCount > 0) ...[
              Text(context.tr('Default Kitchen POS order type')),
              DropdownButton<String>(
                isExpanded: true,
                value: settings.kitchenDefault,
                items: [
                  for (final option in settings.apply())
                    DropdownMenuItem(
                      value: option.code,
                      child: Text(context.tr(option.label)),
                    ),
                ],
                onChanged: (code) {
                  if (code != null) {
                    ref.read(orderTypeSettingsProvider.notifier)
                        .setKitchenDefault(code);
                  }
                },
              ),
            ],
            for (var index = 0; index < ordered.length; index++) ...[
              if (index > 0) const Divider(height: 1),
              Builder(
                builder: (context) {
                  final option = ordered[index];
                  final enabled = !settings.disabledCodes.contains(option.code);
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(_icon(option.code), color: AppColors.primary),
                    title: Text(
                      context.tr(option.label),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(option.code),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: context.tr('Move up'),
                          onPressed: index == 0
                              ? null
                              : () => ref
                                    .read(orderTypeSettingsProvider.notifier)
                                    .move(ordered, index, index - 1),
                          icon: const Icon(Icons.keyboard_arrow_up),
                        ),
                        IconButton(
                          tooltip: context.tr('Move down'),
                          onPressed: index == ordered.length - 1
                              ? null
                              : () => ref
                                    .read(orderTypeSettingsProvider.notifier)
                                    .move(ordered, index, index + 1),
                          icon: const Icon(Icons.keyboard_arrow_down),
                        ),
                        IconButton(
                          tooltip: context.tr('Rename'),
                          onPressed: () => _rename(context, ref, option),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                        Switch(
                          value: enabled,
                          onChanged: enabled && enabledCount == 1
                              ? null
                              : (value) => ref
                                    .read(orderTypeSettingsProvider.notifier)
                                    .setEnabled(option.code, value),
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
      actions: [
        TextButton(
          onPressed: () => ref.read(orderTypeSettingsProvider.notifier).reset(),
          child: Text(context.tr('Reset defaults')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Done')),
        ),
      ],
    );
  }
}

class _PaymentMethodSettings extends ConsumerWidget {
  const _PaymentMethodSettings({required this.options});

  final List<PaymentOption> options;

  IconData _iconFor(String code) => switch (code.toLowerCase()) {
    'cash' => Icons.payments_outlined,
    'card' => Icons.credit_card_outlined,
    'cheque' => Icons.account_balance_wallet_outlined,
    'bank_transfer' => Icons.account_balance_outlined,
    'credit' => Icons.wallet_outlined,
    _ => Icons.more_horiz,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(paymentMethodSettingsProvider);
    final enabled = settings.apply(options);
    return Surface(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const CircleAvatar(child: Icon(Icons.point_of_sale_outlined)),
        title: Text(
          context.tr('POS payment methods'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          enabled.isEmpty
              ? context.tr('No payment methods enabled')
              : enabled.map((option) => context.tr(option.label)).join(' • '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: options.isEmpty
            ? null
            : () => showDialog<void>(
                context: context,
                builder: (_) => _PaymentMethodSettingsDialog(
                  options: options,
                  iconFor: _iconFor,
                ),
              ),
      ),
    );
  }
}

class _UpiIdSettings extends ConsumerWidget {
  const _UpiIdSettings();

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    String current,
  ) async {
    final value = await showDialog<String>(
      context: context,
      builder: (context) => _UpiIdDialog(current: current),
    );
    if (value != null) {
      await ref.read(paymentMethodSettingsProvider.notifier).setUpiId(value);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final upiId = ref.watch(paymentMethodSettingsProvider).upiId;
    return Surface(
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const CircleAvatar(child: Icon(Icons.qr_code_2)),
        title: Text(
          context.tr('UPI payment QR'),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          upiId.isEmpty ? context.tr('Not configured') : upiId,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _edit(context, ref, upiId),
      ),
    );
  }
}

class _UpiIdDialog extends StatefulWidget {
  const _UpiIdDialog({required this.current});

  final String current;

  @override
  State<_UpiIdDialog> createState() => _UpiIdDialogState();
}

class _UpiIdDialogState extends State<_UpiIdDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.current);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.tr('UPI payment QR')),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr(
              'Add the UPI ID used to generate payment QR codes. UPI supports INR payments only.',
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            decoration: InputDecoration(
              labelText: context.tr('UPI ID'),
              hintText: 'merchant@bank',
              prefixIcon: const Icon(Icons.qr_code_2),
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (value) => Navigator.pop(context, value.trim()),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      if (widget.current.isNotEmpty)
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: Text(context.tr('Remove')),
        ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _controller.text.trim()),
        child: Text(context.tr('Save')),
      ),
    ],
  );
}

class _PaymentMethodSettingsDialog extends ConsumerWidget {
  const _PaymentMethodSettingsDialog({
    required this.options,
    required this.iconFor,
  });

  final List<PaymentOption> options;
  final IconData Function(String code) iconFor;

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    PaymentOption option,
    String currentLabel,
  ) async {
    final controller = TextEditingController(text: currentLabel);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('Payment method name')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: InputDecoration(labelText: context.tr('Display name')),
          onSubmitted: (value) => Navigator.pop(context, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(context.tr('Save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value != null) {
      await ref
          .read(paymentMethodSettingsProvider.notifier)
          .rename(option.code, value == option.label ? null : value);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(paymentMethodSettingsProvider);
    final ordered = settings.copyWith(disabledCodes: const {}).apply(options);
    final enabledCount = ordered
        .where(
          (option) =>
              !settings.disabledCodes.contains(option.code.toLowerCase()),
        )
        .length;
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 8, 10),
      title: Row(
        children: [
          const Expanded(child: Text('POS payment methods')),
          IconButton(
            tooltip: context.tr('Close'),
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr(
                'Choose which methods appear at checkout, change their display names, and set their order.',
              ),
              style: const TextStyle(color: AppColors.muted),
            ),
            const SizedBox(height: 14),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: ordered.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final option = ordered[index];
                  final code = option.code.toLowerCase();
                  final isEnabled = !settings.disabledCodes.contains(code);
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(iconFor(code), color: AppColors.primary),
                    title: Text(
                      option.label,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(code),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: context.tr('Move up'),
                          onPressed: index == 0
                              ? null
                              : () => ref
                                    .read(
                                      paymentMethodSettingsProvider.notifier,
                                    )
                                    .move(ordered, index, index - 1),
                          icon: const Icon(Icons.keyboard_arrow_up),
                        ),
                        IconButton(
                          tooltip: context.tr('Move down'),
                          onPressed: index == ordered.length - 1
                              ? null
                              : () => ref
                                    .read(
                                      paymentMethodSettingsProvider.notifier,
                                    )
                                    .move(ordered, index, index + 1),
                          icon: const Icon(Icons.keyboard_arrow_down),
                        ),
                        IconButton(
                          tooltip: context.tr('Rename'),
                          onPressed: () => _rename(
                            context,
                            ref,
                            options.firstWhere(
                              (item) => item.code.toLowerCase() == code,
                            ),
                            option.label,
                          ),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                        Switch(
                          value: isEnabled,
                          onChanged: isEnabled && enabledCount == 1
                              ? null
                              : (value) => ref
                                    .read(
                                      paymentMethodSettingsProvider.notifier,
                                    )
                                    .setEnabled(code, value),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              ref.read(paymentMethodSettingsProvider.notifier).reset(),
          child: Text(context.tr('Reset defaults')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Done')),
        ),
      ],
    );
  }
}

class _PosOperatingModeSettings extends StatelessWidget {
  const _PosOperatingModeSettings({
    required this.mode,
    required this.roleAccess,
    required this.onChanged,
  });

  final PosOperatingMode mode;
  final PosRoleAccess? roleAccess;
  final Future<void> Function(PosOperatingMode mode) onChanged;

  @override
  Widget build(BuildContext context) => Surface(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const CircleAvatar(child: Icon(Icons.devices_outlined)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('POS operating mode'),
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    context.tr(
                      'Choose which sales workspace this device opens from POS and New sale actions.',
                    ),
                    style: const TextStyle(color: AppColors.muted),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 560;
            final options = [
              if (roleAccess?.allows(PosOperatingMode.retail) == true)
                _PosModeOption(
                  mode: PosOperatingMode.retail,
                  selected: mode == PosOperatingMode.retail,
                  icon: Icons.point_of_sale_outlined,
                  title: 'Retail POS',
                  subtitle: 'Products, cart, payment and customer checkout',
                  onTap: onChanged,
                ),
              if (roleAccess?.allows(PosOperatingMode.kitchen) == true)
                _PosModeOption(
                  mode: PosOperatingMode.kitchen,
                  selected: mode == PosOperatingMode.kitchen,
                  icon: Icons.soup_kitchen_outlined,
                  title: 'Kitchen POS',
                  subtitle:
                      'Tables, guests, modifiers, KOT and kitchen routing',
                  onTap: onChanged,
                ),
              if (fuelPosEnabled &&
                  roleAccess?.allows(PosOperatingMode.fuel) == true)
                _PosModeOption(
                  mode: PosOperatingMode.fuel,
                  selected: mode == PosOperatingMode.fuel,
                  icon: Icons.local_gas_station_outlined,
                  title: 'Fuel POS',
                  subtitle: 'Litres or amount billing for fuel stations',
                  onTap: onChanged,
                ),
              if (roleAccess?.allows(PosOperatingMode.van) == true)
                _PosModeOption(
                  mode: PosOperatingMode.van,
                  selected: mode == PosOperatingMode.van,
                  icon: Icons.local_shipping_outlined,
                  title: 'Van POS',
                  subtitle: 'Mobile route sales from the selected van location',
                  onTap: onChanged,
                ),
            ];
            if (options.isEmpty) {
              return const Text(
                'No POS workspace is assigned to this account. Ask an administrator to assign a Retail, Kitchen, Fuel, or Van role.',
                style: TextStyle(color: AppColors.muted),
              );
            }
            if (compact) {
              return Column(
                children: [
                  for (final option in options) ...[
                    option,
                    const SizedBox(height: 8),
                  ],
                ],
              );
            }
            return Row(
              children: [
                for (final option in options) ...[
                  Expanded(child: option),
                  const SizedBox(width: 10),
                ],
              ],
            );
          },
        ),
      ],
    ),
  );
}

class _PosModeOption extends StatelessWidget {
  const _PosModeOption({
    required this.mode,
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final PosOperatingMode mode;
  final bool selected;
  final IconData icon;
  final String title, subtitle;
  final Future<void> Function(PosOperatingMode mode) onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? const Color(0xFFE1F1EC) : Colors.white,
    shape: RoundedRectangleBorder(
      side: BorderSide(
        color: selected ? AppColors.primary : const Color(0xFFDCE5E2),
        width: selected ? 1.5 : 1,
      ),
      borderRadius: BorderRadius.circular(10),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: selected ? null : () => onTap(mode),
      child: Padding(
        padding: const EdgeInsets.all(13),
        child: Row(
          children: [
            Icon(icon, color: AppColors.primary),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr(title),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    context.tr(subtitle),
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked,
              color: selected ? AppColors.primary : AppColors.muted,
            ),
          ],
        ),
      ),
    ),
  );
}

class BusinessSettingsScreen extends ConsumerStatefulWidget {
  const BusinessSettingsScreen({super.key});

  @override
  ConsumerState<BusinessSettingsScreen> createState() =>
      _BusinessSettingsScreenState();
}

class _BusinessSettingsScreenState
    extends ConsumerState<BusinessSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _taxNumber = TextEditingController();
  final _crn = TextEditingController();
  final _defaultPhone = TextEditingController();
  final _defaultAddressEn = TextEditingController();
  final _defaultAddressAr = TextEditingController();
  final _locationPhone = TextEditingController();
  final _locationAddressEn = TextEditingController();
  final _locationAddressAr = TextEditingController();
  bool _identityEnabled = false;
  bool _showBusinessName = true;
  bool _showVat = true;
  bool _showCrn = true;
  bool _showPhone = true;
  bool _showAddress = true;
  String? _locationId;
  LocationInvoiceIdentity? _locationIdentity;
  bool _loadingLocation = false;
  ConnectorAccess? _access;
  bool _loading = true;
  bool _saving = false;
  Object? _error;

  bool get _canEdit => _access?.allows('business_settings.access') == true;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  void dispose() {
    _name.dispose();
    _taxNumber.dispose();
    _crn.dispose();
    _defaultPhone.dispose();
    _defaultAddressEn.dispose();
    _defaultAddressAr.dispose();
    _locationPhone.dispose();
    _locationAddressEn.dispose();
    _locationAddressAr.dispose();
    super.dispose();
  }

  Future<T> _authorized<T>(
    Future<T> Function(Api api, String token) request,
  ) async {
    var token = await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty || token == 'offline-local-session') {
      throw const ApiException('Business settings require an online session.');
    }
    final api = ref.read(apiProvider);
    try {
      return await request(api, token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      token = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return request(api, token);
    }
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await _authorized(
        (api, token) => Future.wait<Object>([
          api.businessSettings(token),
          api.connectorAccess(token),
        ]),
      );
      if (!mounted) return;
      final settings = results[0] as BusinessSettings;
      _access = results[1] as ConnectorAccess;
      _name.text = settings.name;
      _taxNumber.text = settings.taxNumber;
      final identity = settings.invoiceIdentity;
      _identityEnabled = identity.enabled;
      _crn.text = identity.commercialRegistrationNumber;
      _defaultPhone.text = identity.defaultPhone;
      _defaultAddressEn.text = identity.defaultAddressEn;
      _defaultAddressAr.text = identity.defaultAddressAr;
      _showBusinessName = identity.showBusinessName;
      _showVat = identity.showVatNumber;
      _showCrn = identity.showCrn;
      _showPhone = identity.showPhone;
      _showAddress = identity.showAddress;
      final locations = ref.read(appStoreProvider).locations;
      _locationId ??= locations.firstOrNull?.id;
      if (_locationId != null) await _loadLocation(_locationId!);
    } catch (error) {
      if (mounted) _error = error;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!_canEdit || _saving || !_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      final settings = await ref
          .read(backendControllerProvider.notifier)
          .updateBusinessSettings(
            name: _name.text.trim(),
            taxNumber: _taxNumber.text.trim(),
            invoiceIdentity: InvoiceIdentitySettings(
              enabled: _identityEnabled,
              commercialRegistrationNumber: _crn.text.trim(),
              defaultPhone: _defaultPhone.text.trim(),
              defaultAddressEn: _defaultAddressEn.text.trim(),
              defaultAddressAr: _defaultAddressAr.text.trim(),
              showBusinessName: _showBusinessName,
              showVatNumber: _showVat,
              showCrn: _showCrn,
              showPhone: _showPhone,
              showAddress: _showAddress,
            ),
          );
      if (!mounted) return;
      _name.text = settings.name;
      _taxNumber.text = settings.taxNumber;
      final identity = settings.invoiceIdentity;
      _identityEnabled = identity.enabled;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Business settings updated.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _loadLocation(String locationId) async {
    if (mounted) setState(() => _loadingLocation = true);
    try {
      final identity = await _authorized(
        (api, token) => api.locationInvoiceIdentity(
          accessToken: token,
          locationId: locationId,
        ),
      );
      if (!mounted || _locationId != locationId) return;
      _locationIdentity = identity;
      _locationPhone.text = identity.phoneOverride;
      _locationAddressEn.text = identity.addressEnOverride;
      _locationAddressAr.text = identity.addressArOverride;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _loadingLocation = false);
    }
  }

  Future<void> _saveLocation() async {
    final locationId = _locationId;
    if (!_canEdit || _saving || locationId == null) return;
    setState(() => _saving = true);
    try {
      final identity = await _authorized(
        (api, token) => api.updateLocationInvoiceIdentity(
          accessToken: token,
          locationId: locationId,
          phone: _locationPhone.text,
          addressEn: _locationAddressEn.text,
          addressAr: _locationAddressAr.text,
        ),
      );
      if (!mounted) return;
      setState(() => _locationIdentity = identity);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Location invoice identity updated.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PagePad(
    child: ListView(
      children: [
        Row(
          children: [
            IconButton(
              onPressed: () => context.go('/settings'),
              tooltip: context.tr('Settings'),
              icon: const Icon(Icons.arrow_back),
            ),
            const Expanded(
              child: PageTitle(
                'Business settings',
                subtitle: 'Update the company details shown on documents.',
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (_loading)
          const Center(child: CircularProgressIndicator())
        else if (_error != null)
          Surface(
            child: Column(
              children: [
                const Icon(Icons.cloud_off_outlined, size: 38),
                const SizedBox(height: 10),
                Text(_error.toString(), textAlign: TextAlign.center),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _load,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ],
            ),
          )
        else ...[
          if (!_canEdit) ...[
            Surface(
              child: const Row(
                children: [
                  Icon(Icons.lock_outline, color: Color(0xFF9A5B00)),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'You can view these details, but Business Settings permission is required to change them.',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          Surface(
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Company information',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'These values are stored in EazyERP and may appear on invoices and receipts.',
                    style: TextStyle(color: AppColors.muted),
                  ),
                  const SizedBox(height: 18),
                  TextFormField(
                    controller: _name,
                    enabled: _canEdit && !_saving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Company name',
                      prefixIcon: Icon(Icons.store_outlined),
                    ),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? 'Company name is required.'
                        : null,
                  ),
                  const SizedBox(height: 14),
                  TextFormField(
                    controller: _taxNumber,
                    enabled: _canEdit && !_saving,
                    textInputAction: TextInputAction.done,
                    onFieldSubmitted: (_) => _save(),
                    decoration: const InputDecoration(
                      labelText: 'Tax number',
                      hintText: 'Leave empty to remove it',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'The tax number is validated using the business country configured in EazyERP.',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                  const SizedBox(height: 22),
                  const Divider(),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Use shared invoice identity'),
                    subtitle: const Text(
                      'When enabled, these details and visibility settings override identity fields in invoice layouts.',
                    ),
                    value: _identityEnabled,
                    onChanged: _canEdit && !_saving
                        ? (value) => setState(() => _identityEnabled = value)
                        : null,
                  ),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      SizedBox(
                        width: 330,
                        child: TextFormField(
                          controller: _crn,
                          enabled: _canEdit && !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Commercial registration number',
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 330,
                        child: TextFormField(
                          controller: _defaultPhone,
                          enabled: _canEdit && !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Default phone',
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 430,
                        child: TextFormField(
                          controller: _defaultAddressEn,
                          enabled: _canEdit && !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Default address (English)',
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 430,
                        child: TextFormField(
                          controller: _defaultAddressAr,
                          enabled: _canEdit && !_saving,
                          textDirection: TextDirection.rtl,
                          decoration: const InputDecoration(
                            labelText: 'Default address (Arabic)',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Fields shown on invoices',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilterChip(
                        label: const Text('Business name'),
                        selected: _showBusinessName,
                        onSelected: _canEdit && !_saving
                            ? (value) =>
                                  setState(() => _showBusinessName = value)
                            : null,
                      ),
                      FilterChip(
                        label: const Text('VAT number'),
                        selected: _showVat,
                        onSelected: _canEdit && !_saving
                            ? (value) => setState(() => _showVat = value)
                            : null,
                      ),
                      FilterChip(
                        label: const Text('CRN'),
                        selected: _showCrn,
                        onSelected: _canEdit && !_saving
                            ? (value) => setState(() => _showCrn = value)
                            : null,
                      ),
                      FilterChip(
                        label: const Text('Phone'),
                        selected: _showPhone,
                        onSelected: _canEdit && !_saving
                            ? (value) => setState(() => _showPhone = value)
                            : null,
                      ),
                      FilterChip(
                        label: const Text('Address'),
                        selected: _showAddress,
                        onSelected: _canEdit && !_saving
                            ? (value) => setState(() => _showAddress = value)
                            : null,
                      ),
                    ],
                  ),
                  if (_canEdit) ...[
                    const SizedBox(height: 20),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox.square(
                                dimension: 17,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_outlined),
                        label: Text(_saving ? 'Saving…' : 'Save changes'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Surface(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Location invoice identity',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Optional phone and address overrides for one business location. Empty values use the shared defaults.',
                  style: TextStyle(color: AppColors.muted),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  key: ValueKey(_locationId),
                  initialValue: _locationId,
                  decoration: const InputDecoration(
                    labelText: 'Business location',
                  ),
                  items: ref
                      .watch(appStoreProvider)
                      .locations
                      .map(
                        (location) => DropdownMenuItem(
                          value: location.id,
                          child: Text(location.name),
                        ),
                      )
                      .toList(),
                  onChanged: _loadingLocation
                      ? null
                      : (value) {
                          if (value == null) return;
                          setState(() => _locationId = value);
                          _loadLocation(value);
                        },
                ),
                const SizedBox(height: 14),
                if (_loadingLocation)
                  const LinearProgressIndicator()
                else ...[
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      SizedBox(
                        width: 330,
                        child: TextFormField(
                          controller: _locationPhone,
                          enabled: _canEdit && !_saving,
                          decoration: InputDecoration(
                            labelText: 'Phone override',
                            hintText: _locationIdentity?.effectivePhone,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 430,
                        child: TextFormField(
                          controller: _locationAddressEn,
                          enabled: _canEdit && !_saving,
                          decoration: InputDecoration(
                            labelText: 'Address override (English)',
                            hintText: _locationIdentity?.effectiveAddressEn,
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 430,
                        child: TextFormField(
                          controller: _locationAddressAr,
                          enabled: _canEdit && !_saving,
                          textDirection: TextDirection.rtl,
                          decoration: InputDecoration(
                            labelText: 'Address override (Arabic)',
                            hintText: _locationIdentity?.effectiveAddressAr,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_canEdit) ...[
                    const SizedBox(height: 18),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: FilledButton.icon(
                        onPressed: _saving ? null : _saveLocation,
                        icon: const Icon(Icons.save_outlined),
                        label: const Text('Save location override'),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ],
      ],
    ),
  );
}

class TaxSettingsScreen extends ConsumerStatefulWidget {
  const TaxSettingsScreen({super.key});

  @override
  ConsumerState<TaxSettingsScreen> createState() => _TaxSettingsScreenState();
}

class _TaxSettingsScreenState extends ConsumerState<TaxSettingsScreen> {
  List<LookupOption> _taxes = const [];
  ConnectorAccess? _access;
  bool _loading = true;
  bool _saving = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  Future<T> _authorized<T>(
    Future<T> Function(Api api, String token) request,
  ) async {
    var token = await ref.read(authControllerProvider.future);
    if (token == null || token.isEmpty || token == 'offline-local-session') {
      throw const ApiException('Tax settings require an online session.');
    }
    final api = ref.read(apiProvider);
    try {
      return await request(api, token);
    } on ApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      token = await ref
          .read(authControllerProvider.notifier)
          .refreshAccessToken();
      return request(api, token);
    }
  }

  Future<void> _load() async {
    if (mounted)
      setState(() {
        _loading = true;
        _error = null;
      });
    try {
      final results = await _authorized(
        (api, token) =>
            Future.wait<Object>([api.taxes(token), api.connectorAccess(token)]),
      );
      if (!mounted) return;
      _taxes = results[0] as List<LookupOption>;
      _access = results[1] as ConnectorAccess;
      ref.read(appStoreProvider.notifier).replaceTaxes(_taxes);
    } catch (error) {
      if (mounted) _error = error;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _allows(String permission) => _access?.allows(permission) == true;

  Future<void> _edit([LookupOption? tax]) async {
    final canSave = _allows(
      tax == null ? 'tax_rate.create' : 'tax_rate.update',
    );
    if (!canSave || _saving) return;
    final name = TextEditingController(text: tax?.name ?? '');
    final amount = TextEditingController(text: tax?.value?.toString() ?? '');
    final result = await showDialog<({String name, double amount})>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(tax == null ? 'Add tax rate' : 'Edit tax rate'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Tax name'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Rate',
                  suffixText: '%',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = double.tryParse(amount.text.trim());
              if (name.text.trim().isEmpty ||
                  value == null ||
                  value < 0 ||
                  value > 100)
                return;
              Navigator.pop(dialogContext, (
                name: name.text.trim(),
                amount: value,
              ));
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    name.dispose();
    amount.dispose();
    if (result == null) return;
    await _mutate(
      (api, token) => tax == null
          ? api.createTax(
              accessToken: token,
              name: result.name,
              amount: result.amount,
            )
          : api.updateTax(
              accessToken: token,
              id: tax.id,
              name: result.name,
              amount: result.amount,
            ),
    );
  }

  Future<void> _delete(LookupOption tax) async {
    if (!_allows('tax_rate.delete') || _saving) return;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Delete tax rate?'),
            content: Text(
              'Delete ${tax.name}? Existing transactions will not be changed.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Delete'),
              ),
            ],
          ),
        ) ==
        true;
    if (confirmed)
      await _mutate(
        (api, token) => api.deleteTax(accessToken: token, id: tax.id),
      );
  }

  Future<void> _mutate(
    Future<void> Function(Api api, String token) action,
  ) async {
    setState(() => _saving = true);
    try {
      await _authorized(action);
      await _load();
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Tax settings updated.')));
    } catch (error) {
      if (mounted)
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PagePad(
      child: ListView(
        children: [
          Row(
            children: [
              IconButton(
                onPressed: () => context.go('/settings'),
                tooltip: context.tr('Settings'),
                icon: const Icon(Icons.arrow_back),
              ),
              const Expanded(child: PageTitle('Tax settings')),
            ],
          ),
          const SizedBox(height: 16),
          Surface(
            child: Text(
              _access == null
                  ? 'Tax rates are synchronized with EazyERP.'
                  : 'Your EazyERP permissions control which tax rates you can create, edit, or delete.',
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Center(child: CircularProgressIndicator())
          else if (_error != null)
            Surface(
              child: Column(
                children: [
                  Text(_error.toString()),
                  TextButton(onPressed: _load, child: const Text('Retry')),
                ],
              ),
            )
          else if (_taxes.isEmpty)
            const EmptyState('No tax rates are available.')
          else
            for (final tax in _taxes)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Surface(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.percent),
                    title: Text(tax.name),
                    onTap: _allows('tax_rate.update') ? () => _edit(tax) : null,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${tax.value ?? 0}%',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        if (_allows('tax_rate.update'))
                          IconButton(
                            onPressed: _saving ? null : () => _edit(tax),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                        if (_allows('tax_rate.delete'))
                          IconButton(
                            onPressed: _saving ? null : () => _delete(tax),
                            icon: const Icon(Icons.delete_outline),
                            color: AppColors.danger,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          const SizedBox(height: 12),
          if (_allows('tax_rate.create'))
            FilledButton.icon(
              onPressed: _saving ? null : () => _edit(),
              icon: const Icon(Icons.add),
              label: const Text('Add tax rate'),
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () =>
                context.go(ref.read(posOperatingModeProvider).route),
            icon: const Icon(Icons.point_of_sale),
            label: const Text('Open POS'),
          ),
        ],
      ),
    );
  }
}

class _BusinessSaleSettings extends StatefulWidget {
  const _BusinessSaleSettings({
    required this.allowOverselling,
    required this.onChanged,
  });

  final bool allowOverselling;
  final Future<void> Function(bool value) onChanged;

  @override
  State<_BusinessSaleSettings> createState() => _BusinessSaleSettingsState();
}

class _BusinessSaleSettingsState extends State<_BusinessSaleSettings> {
  bool saving = false;

  @override
  Widget build(BuildContext context) => Surface(
    child: SwitchListTile.adaptive(
      value: widget.allowOverselling,
      onChanged: saving
          ? null
          : (value) async {
              setState(() => saving = true);
              try {
                await widget.onChanged(value);
              } finally {
                if (mounted) setState(() => saving = false);
              }
            },
      contentPadding: EdgeInsets.zero,
      secondary: saving
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const CircleAvatar(child: Icon(Icons.inventory_outlined)),
      title: const Text(
        'Allow overselling',
        style: TextStyle(fontWeight: FontWeight.w800),
      ),
      subtitle: const Text(
        'When enabled, POS users can complete a sale even when available stock is zero. This changes the ERP business setting for all POS users.',
      ),
    ),
  );
}
