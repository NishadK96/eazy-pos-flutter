import '../../../shared/models/entities.dart';
import '../../offline_pos/domain/provisional_receipt_qr.dart';
import '../domain/kitchen_entities.dart';

// Anas Buffet's single KOT destination at location 74. The local device
// binding is resolved at checkout, never inferred from the billing printer.
const anasKotPrinterId = '11';

bool isAnasKitchen(String? businessId, String? locationId) =>
    businessId == '70' && locationId == '74';

KitchenPrintJob anasOfflineKot(Sale sale) => offlineKot(sale, sale.items,
  const KitchenErpPrinter(id: anasKotPrinterId, name: 'KITCHEN KOT'), 'thermal');

KitchenPrintJob offlineKot(Sale sale, List<CartLine> lines,
    KitchenErpPrinter printer, String template) => KitchenPrintJob(
  id: 'offline',
  transactionId: sale.offlinePrintRef ?? compactOfflineBillReference(sale.invoiceNo),
  locationId: sale.locationId,
  template: template,
  printer: printer,
  status: 'pending',
  attempts: 0,
  items: [
    for (final line in lines)
      KitchenJobItem(
        productName: line.product.nameAr.trim().isEmpty
            ? line.product.name : line.product.nameAr,
        quantity: line.quantity,
        note: line.itemNote,
        modifiers: [
          for (final extra in line.modifiers)
            KitchenJobItem(productName: extra.name, quantity: extra.quantity.toDouble()),
        ],
      ),
  ],
);
