import 'dart:convert';

import 'package:printing/printing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../shared/models/entities.dart';
import '../domain/kitchen_entities.dart';
import 'anas_offline_kot.dart';

class OfflineTicket {
  OfflineTicket(this.destination, this.template, this.printer);

  final KitchenErpPrinter destination;
  final String template;
  final Printer printer;
  final lines = <CartLine>[];

  KitchenPrintJob job(Sale sale) =>
      offlineKot(sale, lines, destination, template);
}

class OfflineKitchenRoutes {
  OfflineKitchenRoutes(String business, String user, String location)
    : key = 'kot.routes.v1.${jsonEncode([business, user, location])}',
      locationId = location;

  final String key;
  final String locationId;

  Future<void> save(List<KitchenPrinterRoute> routes, String template) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      key,
      jsonEncode([
        for (final route in routes)
          if (route.isActive)
            {
              'id': route.id,
              'scope': route.scope,
              if (route.category != null)
                'category': {'id': route.category!.id},
              if (route.subCategory != null)
                'sub_category': {'id': route.subCategory!.id},
              'printer': {
                'id': route.printer.id,
                'name': route.printer.name,
                'location_id': route.printer.locationId,
              },
              'template': {'key': route.template?.key ?? template},
              'is_active': true,
            },
      ]),
    );
  }

  Future<List<KitchenPrinterRoute>> read() async {
    try {
      final data = (await SharedPreferences.getInstance()).getString(key);
      if (data == null) return [];
      return (jsonDecode(data) as List)
          .map(
            (row) => KitchenPrinterRoute.fromJson(row as Map<String, dynamic>),
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  // Sync suppression applies to the whole sale. Leave incomplete or
  // ambiguous orders entirely to ERP instead of printing partial tickets.
  List<OfflineTicket> plan(
    List<KitchenPrinterRoute> routes,
    List<CartLine> lines,
    Printer? Function(String) paired,
  ) {
    final groups = <(String, String), OfflineTicket>{};
    final active = routes.where((r) => r.isActive).toList();
    for (final line in lines) {
      final category = line.product.categoryId;
      final sub = line.product.editDetails?.subCategoryId ?? '';
      final matches = <(String, String), KitchenErpPrinter>{};
      for (final route in active) {
        if (route.scope != 'all_categories') {
          if (category.isEmpty || (route.category?.id ?? '').isEmpty) return [];
          if (category != route.category!.id) continue;
          if (route.subCategory != null) {
            if (sub.isEmpty) return [];
            if (sub != route.subCategory!.id) continue;
          }
        }
        final printer = route.printer;
        if (printer.id.isEmpty ||
            ((printer.locationId ?? '').isNotEmpty &&
                printer.locationId != locationId))
          return [];
        matches[(printer.id, route.template?.key ?? 'thermal')] = printer;
      }
      if (matches.length != 1) return [];
      final target = matches.keys.single;
      final device = paired(target.$1);
      if (device == null) return [];
      groups
          .putIfAbsent(
            target,
            () => OfflineTicket(matches.values.single, target.$2, device),
          )
          .lines
          .add(line);
    }
    return groups.values.toList();
  }
}
