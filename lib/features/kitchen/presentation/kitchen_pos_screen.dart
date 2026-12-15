import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart' hide Text;
import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../apis/api.dart';
import '../../../core/network/api_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/money.dart';
import '../../../shared/models/entities.dart';
import '../../../shared/widgets/product_card_style_picker.dart';
import '../../../shared/widgets/modifier_selection_dialog.dart';
import '../../../shared/widgets/ui.dart' show ProductImage;
import '../../store/app_store.dart';
import '../../pos/customer_display.dart';
import '../../pos/last_cash_sale.dart';
import '../../pos/rear_customer_display.dart';
import '../../auth/auth_controller.dart';
import '../../backend/presentation/backend_controller.dart';
import '../../cash_register/domain/cash_register_entities.dart';
import '../../cash_register/presentation/cash_register_controller.dart';
import '../../cash_register/presentation/cash_register_dialog.dart';
import '../../invoice_layouts/presentation/invoice_layout_controller.dart';
import '../domain/kitchen_entities.dart';
import '../../offline_pos/presentation/offline_pos_controller.dart';
import '../../printers/application/android_bluetooth_printer.dart';
import '../../printers/application/printer_controller.dart';
import '../../settings/application/order_type_settings_controller.dart';
import '../../settings/application/payment_method_settings_controller.dart';
import '../../settings/application/pos_operating_mode_controller.dart';
import 'kitchen_printing_controller.dart';
import 'kitchen_action_panel.dart';
import '../application/checkout_timing_stub.dart'
    if (dart.library.io) '../application/checkout_timing_io.dart';

typedef _RestaurantContext = ({
  List<RestaurantTable> tables,
  List<LookupOption> staff,
  List<LookupOption> serviceTypes,
});

final kitchenRestaurantContextProvider = FutureProvider.autoDispose
    .family<_RestaurantContext, String>((ref, locationId) async {
      Future<_RestaurantContext> load(String token) async {
        final api = ref.read(apiProvider);
        final results = await Future.wait<Object>([
          api.restaurantTables(token, locationId),
          api.restaurantServiceStaff(token),
          api.restaurantServiceTypes(token),
        ]);
        return (
          tables: results[0] as List<RestaurantTable>,
          staff: results[1] as List<LookupOption>,
          serviceTypes: results[2] as List<LookupOption>,
        );
      }

      var token = await ref.watch(authControllerProvider.future);
      if (token == null || token.isEmpty || token == 'offline-local-session') {
        throw const ApiException(
          'Restaurant order details require an online session.',
        );
      }
      try {
        return await load(token);
      } on ApiException catch (error) {
        if (error.statusCode != 401) rethrow;
        token = await ref
            .read(authControllerProvider.notifier)
            .refreshAccessToken();
        return load(token);
      }
    });

final kitchenOrdersProvider = FutureProvider.autoDispose
    .family<List<Sale>, String>((ref, locationId) async {
      // Capture provider dependencies before the first async gap. This provider
      // is refreshed explicitly, so its Ref can be disposed while an older
      // request is still completing.
      final api = ref.read(apiProvider);
      final store = ref.read(appStoreProvider);
      final auth = ref.read(authControllerProvider.notifier);
      final authFuture = ref.watch(authControllerProvider.future);

      Future<List<Sale>> load(String token) {
        return api.kitchenOrders(
          accessToken: token,
          products: store.products,
          customers: store.customers,
          locationId: locationId,
        );
      }

      var token = await authFuture;
      if (token == null || token.isEmpty || token == 'offline-local-session') {
        throw const ApiException(
          'Recent kitchen orders require an online session.',
        );
      }
      try {
        return await load(token);
      } on ApiException catch (error) {
        if (error.statusCode != 401) rethrow;
        token = await auth.refreshAccessToken();
        return load(token);
      }
    });

/// A restaurant-focused order entry surface. Its draft is deliberately separate
/// from the retail POS cart so switching modes cannot change an open sale.
class KitchenPosScreen extends ConsumerStatefulWidget {
  const KitchenPosScreen({super.key});

  @override
  ConsumerState<KitchenPosScreen> createState() => _KitchenPosScreenState();
}

class _KitchenResizeHandle extends StatelessWidget {
  const _KitchenResizeHandle({required this.onDrag});

  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeLeftRight,
    child: Semantics(
      button: true,
      label: 'Resize current order panel',
      hint: 'Drag left or right to resize',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (details) => onDrag(details.delta.dx),
        child: SizedBox(
          width: 18,
          child: Center(
            child: Container(
              width: 6,
              height: 58,
              decoration: BoxDecoration(
                color: const Color(0xFFD3E1DC),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.drag_indicator_rounded,
                size: 13,
                color: AppColors.primary,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _KitchenCategoryOrderDialog extends StatefulWidget {
  const _KitchenCategoryOrderDialog({
    required this.categories,
    required this.dark,
  });

  final List<Category> categories;
  final bool dark;

  @override
  State<_KitchenCategoryOrderDialog> createState() =>
      _KitchenCategoryOrderDialogState();
}

class _KitchenCategoryOrderDialogState
    extends State<_KitchenCategoryOrderDialog> {
  late final List<Category> _items = [...widget.categories];

  void _move(int oldIndex, int newIndex) {
    final target = newIndex > oldIndex ? newIndex - 1 : newIndex;
    if (target == oldIndex) return;
    setState(() => _items.insert(target, _items.removeAt(oldIndex)));
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final colors = dark
        ? const ColorScheme.dark(
            surface: Color(0xFF10232D),
            onSurface: Colors.white,
            onSurfaceVariant: Color(0xFFA8B7BE),
            primary: Color(0xFF2BC5A0),
            onPrimary: Color(0xFF092820),
          )
        : Theme.of(context).colorScheme;
    final card = dark ? const Color(0xFF172C37) : const Color(0xFFF5F9F8);
    final border = dark ? const Color(0xFF314752) : const Color(0xFFDCE5E2);
    final changed = _items.asMap().entries.any(
      (entry) => entry.value.id != widget.categories[entry.key].id,
    );
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    return Theme(
      data: Theme.of(context).copyWith(colorScheme: colors),
      child: AlertDialog(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: border),
        ),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
        contentPadding: const EdgeInsets.symmetric(horizontal: 18),
        actionsPadding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
        title: Row(
          children: [
            Icon(Icons.reorder_rounded, color: colors.primary),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                'Reorder kitchen categories',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: colors.onSurface,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 460,
          height: min(370, MediaQuery.sizeOf(context).height * .48),
          child: Column(
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.drag_indicator_rounded, color: colors.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Drag the dotted handle up or down, or use the arrows. Then select Save order.',
                        style: TextStyle(fontSize: 12, color: colors.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: _items.length,
                  onReorder: _move,
                  itemBuilder: (_, index) {
                    final category = _items[index];
                    final name = arabic && category.nameAr.trim().isNotEmpty
                        ? category.nameAr
                        : !arabic && category.nameEn.trim().isNotEmpty
                        ? category.nameEn
                        : category.name;
                    return Container(
                      key: ValueKey(category.id),
                      margin: const EdgeInsets.only(bottom: 5),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: card,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: border),
                      ),
                      child: Row(
                        children: [
                          ReorderableDragStartListener(
                            index: index,
                            child: MouseRegion(
                              cursor: SystemMouseCursors.grab,
                              child: Tooltip(
                                message: context.tr('Drag to reorder'),
                                child: SizedBox.square(
                                  dimension: 40,
                                  child: Icon(
                                    Icons.drag_indicator_rounded,
                                    color: colors.primary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 27,
                            child: Text(
                              '${index + 1}',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: colors.onSurface,
                                    ),
                                  ),
                                  if (!category.active)
                                    Text(
                                      'Inactive',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: context.tr('Move up'),
                            onPressed: index == 0
                                ? null
                                : () => _move(index, index - 1),
                            icon: const Icon(Icons.keyboard_arrow_up),
                          ),
                          IconButton(
                            tooltip: context.tr('Move down'),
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
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: changed ? () => Navigator.pop(context, _items) : null,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('Save order'),
          ),
        ],
      ),
    );
  }
}

enum _KitchenLayout { modern, light, classic }

enum _KitchenCardSize {
  compact('Compact', .76),
  small('Small', .88),
  standard('Standard', 1),
  large('Large', 1.2);

  const _KitchenCardSize(this.label, this.scale);

  final String label;
  final double scale;
}

class _KitchenPosScreenState extends ConsumerState<KitchenPosScreen> {
  static const _border = Color(0xFFDCE5E2);
  static const _cardSizePreference = 'kitchen_pos_product_card_size';
  Color get _desktopCanvas =>
      _lightLayout ? const Color(0xFFEDF4F2) : const Color(0xFF091720);
  Color get _desktopSurface =>
      _lightLayout ? const Color(0xFFFFFFFF) : const Color(0xFF10232D);
  Color get _desktopSurfaceRaised =>
      _lightLayout ? const Color(0xFFF5F9F8) : const Color(0xFF172C37);
  Color get _desktopBorder =>
      _lightLayout ? const Color(0xFFCCDCD7) : const Color(0xFF314752);
  Color get _desktopTextMuted =>
      _lightLayout ? const Color(0xFF506762) : const Color(0xFFA8B7BE);
  Color get _desktopAccent =>
      _lightLayout ? const Color(0xFF08745D) : const Color(0xFF2BC5A0);
  static const _categoryBackgrounds = <Color>[
    Color(0xFFE8F7ED),
    Color(0xFFE9F3FF),
    Color(0xFFFFF1E7),
    Color(0xFFF2ECFF),
    Color(0xFFFFEAF1),
    Color(0xFFE8FAF7),
  ];
  static const _categoryBorders = <Color>[
    Color(0xFFBDE4C9),
    Color(0xFFBEDAF7),
    Color(0xFFF4CBAE),
    Color(0xFFD8C8F3),
    Color(0xFFF1BED0),
    Color(0xFFB8E8E0),
  ];
  static const _productBackgrounds = <Color>[
    Color(0xFFFFF8E3),
    Color(0xFFEAF6FF),
    Color(0xFFFFEDF3),
    Color(0xFFEBF8ED),
    Color(0xFFFFF0E6),
    Color(0xFFF2EDFF),
  ];
  static const _productBorders = <Color>[
    Color(0xFFF1D797),
    Color(0xFFB9DDF3),
    Color(0xFFF2C2D2),
    Color(0xFFBFE1C5),
    Color(0xFFF0C8AD),
    Color(0xFFD6C8F0),
  ];
  final _search = TextEditingController();
  final _focus = FocusNode();
  final Map<String, CartLine> _lines = {};
  String _category = '';
  String? _selectedService;
  String get _service {
    final settings = ref.read(orderTypeSettingsProvider);
    final selected = _selectedService;
    return selected != null &&
            settings.apply().any((item) => item.code == selected)
        ? selected
        : settings.kitchenDefault;
  }

  String? _tableId;
  String? _waiterId;
  String? _savedServiceTypeId;
  String? get _serviceTypeId {
    final service = _service;
    if (_selectedService == service && _savedServiceTypeId != null) {
      return _savedServiceTypeId;
    }
    final locationId = _locationId(ref.read(appStoreProvider));
    if (locationId == null || locationId.isEmpty) return null;
    final serviceTypes = ref
        .read(kitchenRestaurantContextProvider(locationId))
        .asData
        ?.value
        .serviceTypes;
    final code = service.toLowerCase().replaceAll(' ', '');
    return serviceTypes
        ?.where((option) {
          final name = option.name.toLowerCase().replaceAll(' ', '');
          return name.isNotEmpty &&
              (name.contains(code) || code.contains(name));
        })
        .firstOrNull
        ?.id;
  }

  String _note = '';
  int _guests = 1;
  int _grossDiscount = 0;
  int _addQuantity = 1;
  String? _selectedLineId;
  String _keypadInput = '';
  String _keypadMode = 'qty';
  bool _showMobileOrder = false;
  static const _separateItemsPreference = 'kitchen_pos_separate_items';
  bool _separateItems = false;
  _KitchenLayout _layout = _KitchenLayout.modern;
  _KitchenCardSize _cardSize = _KitchenCardSize.standard;
  bool get _modernLayout => _layout != _KitchenLayout.classic;
  bool get _lightLayout => _layout == _KitchenLayout.light;
  Color get _desktopText => _lightLayout ? AppColors.ink : Colors.white;
  bool _sending = false;
  bool _paymentFlowOpen = false;
  bool _savingCategoryOrder = false;
  double _classicOrderPanelWidth = 360;
  double _categoryPanelWidth = 148;
  String? _pendingClientTransactionId;
  String? _offlineDraftClientId;
  String? _savedTransactionId;
  Sale? _activeOrder;

  bool get _orderLocked => _pendingClientTransactionId != null;

  bool _useModernDesktop(BuildContext context) =>
      _modernLayout && MediaQuery.sizeOf(context).width >= 1100;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLayoutPreference());
  }

  Future<void> _loadLayoutPreference() async {
    final preferences = await SharedPreferences.getInstance();
    if (!mounted) return;
    final cardSizeName = preferences.getString(_cardSizePreference);
    setState(() {
      _separateItems = preferences.getBool(_separateItemsPreference) ?? false;
      _cardSize = _KitchenCardSize.values.firstWhere(
        (size) => size.name == cardSizeName,
        orElse: () => _KitchenCardSize.standard,
      );
      _layout = preferences.getBool('kitchen_pos_light_layout') == true
          ? _KitchenLayout.light
          : preferences.getBool('kitchen_pos_modern_layout') == false
          ? _KitchenLayout.classic
          : _KitchenLayout.modern;
    });
  }

  Future<void> _setSeparateItems(bool enabled) async {
    final preferences = await SharedPreferences.getInstance();
    if (await preferences.setBool(_separateItemsPreference, enabled)) {
      if (mounted) setState(() => _separateItems = enabled);
    }
  }

  Future<void> _selectCardSize(_KitchenCardSize size) async {
    if (_cardSize == size) return;
    setState(() => _cardSize = size);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_cardSizePreference, size.name);
  }

  Future<void> _selectLayout(_KitchenLayout layout) async {
    if (_layout == layout) return;
    setState(() => _layout = layout);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(
      'kitchen_pos_light_layout',
      layout == _KitchenLayout.light,
    );
    await preferences.setBool(
      'kitchen_pos_modern_layout',
      layout != _KitchenLayout.classic,
    );
  }

  bool get _offlineSession =>
      ref.read(authControllerProvider).asData?.value == 'offline-local-session';

      if (mounted) {
