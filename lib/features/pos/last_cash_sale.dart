import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/money.dart';
import '../../shared/models/entities.dart';
import '../../shared/widgets/cash_tender_dialog.dart';
import '../../core/localization/app_localizations.dart';
import '../store/app_store.dart';

final lastCashSaleProvider = NotifierProvider<LastCashSale, int?>(
  LastCashSale.new,
);

class LastCashSale extends Notifier<int?> {
  @override
  int? build() {
    ref.watch(appStoreProvider.select((store) => store.user?.username));
    return null;
  }

  void record(Sale sale) {
    if (sale.paymentMethod.trim().toLowerCase() == 'cash') state = sale.total;
  }
}

class LastCashSaleButton extends ConsumerWidget {
  const LastCashSaleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final total = ref.watch(lastCashSaleProvider);
    if (total == null) return const SizedBox.shrink();
    final label = context.isArabic ? 'آخر بيع نقدي' : 'Last cash sale';
    return IconButton(
      tooltip: '$label · ${money(total)}',
      onPressed: () => showCashChange(context, total),
      icon: const Icon(Icons.calculate_outlined),
    );
  }
}
