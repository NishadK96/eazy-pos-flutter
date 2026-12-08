import 'dart:async';
import 'package:flutter/material.dart' hide Text;
import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/theme/app_theme.dart';
import '../../core/platform/app_fullscreen.dart';
import '../../shared/widgets/ui.dart';
import '../cash_register/domain/cash_register_entities.dart';
import '../cash_register/presentation/cash_register_controller.dart';
import '../cash_register/presentation/cash_register_dialog.dart';
import '../auth/account_menu.dart';
import '../store/app_store.dart';
import '../invoice_layouts/presentation/invoice_layout_controller.dart';
import '../kitchen/presentation/kitchen_printing_controller.dart';
import '../settings/application/pos_operating_mode_controller.dart';
import '../zatca/presentation/zatca_controller.dart';
import '../zatca/domain/zatca_entities.dart';
import '../pos/pos_screen.dart' show showPosCustomerSelector;
import '../pos/last_cash_sale.dart';

const destinations = [
  ('/pos', 'POS', Icons.point_of_sale_outlined),
  ('/dashboard', 'Dashboard', Icons.space_dashboard_outlined),
  ('/products', 'Products', Icons.inventory_2_outlined),
  ('/categories', 'Categories', Icons.category_outlined),
  ('/purchases', 'Purchases', Icons.shopping_cart_checkout),
  ('/suppliers', 'Suppliers', Icons.local_shipping_outlined),
  ('/inventory', 'Inventory', Icons.warehouse_outlined),
  ('/customers', 'Customers', Icons.people_outline),
  ('/sales', 'Sales', Icons.receipt_long_outlined),
  ('/quotations', 'Quotations', Icons.request_quote_outlined),
  ('/vouchers', 'Vouchers', Icons.account_balance_wallet_outlined),
  ('/reports', 'Reports', Icons.query_stats),
  ('/restaurant', 'Restaurant', Icons.restaurant_outlined),
  ('/sync', 'Sync', Icons.sync),
  ('/zatca', 'ZATCA', Icons.verified_user_outlined),
  ('/settings', 'Settings', Icons.settings_outlined),
];

class _ZatcaPhaseBadge extends StatelessWidget {
  const _ZatcaPhaseBadge({required this.status, this.compact = false});

  final AsyncValue<ZatcaIntegrationStatus> status;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final data = status.asData?.value;
    final configured = data?.locations.any((item) => item.configured) ?? false;
    final phaseTwo =
        data?.installed == true &&
        data?.subscriptionEnabled == true &&
        configured;
    final loading = status.isLoading;
    final unavailable = status.hasError;
    final label = loading
        ? 'ZATCA…'
        : unavailable
        ? 'ZATCA status'
        : phaseTwo
        ? (compact ? 'ZATCA P2' : 'ZATCA Phase 2')
        : (compact ? 'ZATCA P1' : 'ZATCA Phase 1');
    final color = phaseTwo
        ? AppColors.primary
        : unavailable
        ? AppColors.muted
        : const Color(0xFF356A8A);
    final detail = phaseTwo
        ? 'Phase 2 integrated'
        : unavailable
        ? 'Status unavailable'
        : 'Phase 1 QR invoicing';

    return Tooltip(
      message: context.tr(detail),
      child: InkWell(
        onTap: () => context.go('/zatca'),
        borderRadius: BorderRadius.circular(9),
        child: Container(
          height: compact ? 30 : 38,
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
          decoration: BoxDecoration(
            color: color.withValues(alpha: .09),
            border: Border.all(color: color.withValues(alpha: .24)),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (loading)
                SizedBox(
                  width: compact ? 12 : 14,
                  height: compact ? 12 : 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              else
                Icon(
                  phaseTwo
                      ? Icons.verified_user_rounded
                      : Icons.gpp_maybe_outlined,
                  size: compact ? 14 : 16,
                  color: color,
                ),
              const SizedBox(width: 6),
              Text(
                context.tr(label),
                style: TextStyle(
                  color: color,
                  fontSize: compact ? 9.5 : 11,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _FullscreenButton extends StatefulWidget {
  const _FullscreenButton({this.compact = false});

  final bool compact;

  @override
  State<_FullscreenButton> createState() => _FullscreenButtonState();
}

class _FullscreenButtonState extends State<_FullscreenButton> {
  final controller = AppFullscreenController();
  StreamSubscription<bool>? subscription;
  bool fullscreen = false;

  @override
  void initState() {
    super.initState();
    fullscreen = controller.isFullscreen;
    subscription = controller.changes.listen((value) {
      if (mounted) setState(() => fullscreen = value);
    });
  }

  @override
  void dispose() {
    subscription?.cancel();
    super.dispose();
  }

  Future<void> _toggle() async {
    try {
      await controller.toggle();
      if (mounted) setState(() => fullscreen = controller.isFullscreen);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('Fullscreen mode is unavailable.'))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!controller.supported) return const SizedBox.shrink();
    return IconButton(
      tooltip: context.tr(fullscreen ? 'Exit fullscreen' : 'Enter fullscreen'),
      onPressed: _toggle,
      visualDensity: widget.compact ? VisualDensity.compact : null,
      icon: Icon(
        fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      ),
    );
  }
}

class _AppShellState extends ConsumerState<AppShell> {
  final scaffoldKey = GlobalKey<ScaffoldState>();
  bool expanded = true;
  bool sidebarInitialized = false;
  late final Timer timer;
  DateTime now = DateTime.now();
  @override
  void initState() {
    super.initState();
    _loadSidebarPreference();
    timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() => now = DateTime.now());
    });
  }

  Future<void> _loadSidebarPreference() async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getBool('eazy_pos_sidebar_expanded');
    if (!mounted || saved == null) return;
    setState(() {
      expanded = saved;
      sidebarInitialized = true;
    });
  }

  Future<void> _setExpanded(bool value) async {
    setState(() => expanded = value);
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool('eazy_pos_sidebar_expanded', value);
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  bool _matchesRoute(String path, String route) =>
      path == route || path.startsWith('$route/');

  bool _vanRouteAllowed(String path, {required bool allowSuppliers}) {
    if (path == '/van-pos' ||
        path == '/products' ||
        path == '/customers' ||
        path == '/sales' ||
        path == '/quotations' ||
        path == '/quotations/new' ||
        path == '/sync' ||
        path == '/settings' ||
        path == '/settings/printers' ||
        path == '/receipt') {
      return true;
    }
    return allowSuppliers && path == '/suppliers';
  }

  @override
  Widget build(BuildContext context) {
    final appState = ref.watch(appStoreProvider);
    final preferredPosMode = ref.watch(posOperatingModeProvider);
    final roleAccess = ref.watch(posRoleAccessProvider).asData?.value;
    final posMode = roleAccess?.effectiveMode(preferredPosMode);
    final posRoute = posMode?.route ?? '/settings';
    final zatcaStatus = ref.watch(zatcaControllerProvider);
    final allShellDestinations = [
      (
        posRoute,
        posMode?.label ?? 'POS access',
        posMode == null ? Icons.lock_outline : Icons.point_of_sale_outlined,
      ),
      ...destinations.skip(1),
    ];
    final isVanSalesUser = roleAccess?.isVanSalesUser == true;
    final allowVanSuppliers = roleAccess?.canViewVanSuppliers == true;
    final canViewVouchers =
        roleAccess?.access.isAdmin == true ||
        roleAccess?.allowsAny(const {
              'accounting.view_receipt_voucher',
              'accounting.view_payment_voucher',
              'accounting.view_contra_voucher',
            }) ==
            true;
    final permittedDestinations = allShellDestinations
        .where((item) => item.$1 != '/vouchers' || canViewVouchers)
        .toList(growable: false);
    final shellDestinations = isVanSalesUser
        ? [
            permittedDestinations.first,
            permittedDestinations.firstWhere((item) => item.$1 == '/products'),
            permittedDestinations.firstWhere((item) => item.$1 == '/sales'),
            permittedDestinations.firstWhere(
              (item) => item.$1 == '/quotations',
            ),
            permittedDestinations.firstWhere((item) => item.$1 == '/customers'),
            if (allowVanSuppliers)
              permittedDestinations.firstWhere(
                (item) => item.$1 == '/suppliers',
              ),
            permittedDestinations.firstWhere((item) => item.$1 == '/sync'),
            permittedDestinations.firstWhere((item) => item.$1 == '/settings'),
          ]
        : permittedDestinations;
    // Keep the selected ERP layout manifest and its authenticated assets warm
    // while online so provisional receipts remain available without a network.
    ref.watch(invoiceLayoutControllerProvider);
    ref.watch(kitchenPrintingControllerProvider);
    final businessName = appState.business?.displayName(context.isArabic) ?? '';
    final userName = appState.user?.name ?? '';
    final access = roleAccess?.access;
    final visibleLocations = appState.locations
        .where((item) => access?.allowsLocation(item.id) == true)
        .toList(growable: false);
    final locationName =
        visibleLocations
            .where((item) => item.id == access?.defaultLocationId)
            .firstOrNull
            ?.name ??
        visibleLocations.firstOrNull?.name ??
        '';
    final width = MediaQuery.sizeOf(context).width;
    final desktop = width > 1100;
    if (desktop && !sidebarInitialized) {
      expanded = width >= 1280;
      sidebarInitialized = true;
    }
    final path = GoRouterState.of(context).uri.path;
    if (isVanSalesUser &&
        !_vanRouteAllowed(path, allowSuppliers: allowVanSuppliers)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) context.go('/van-pos');
      });
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final showLastCashSale = path == '/pos' || path == '/kitchen-pos';
    final compactPosSidebar =
        path == '/pos' ||
        path == '/kitchen-pos' ||
        path == '/fuel-pos' ||
        path == '/van-pos';
    final navExpanded = !compactPosSidebar && expanded;
    final usesCashRegister =
        path == '/pos' ||
        path == '/kitchen-pos' ||
        path == '/fuel-pos' ||
        path == '/van-pos';
    final AsyncValue<CashRegister?> registerState = usesCashRegister
        ? ref.watch(cashRegisterControllerProvider)
        : const AsyncData(null);
    final register = registerState.asData?.value;
    final activeLocationName =
        visibleLocations
            .where((item) => item.id == register?.locationId)
            .firstOrNull
            ?.name ??
        locationName;
    final registerLabel = registerState.isLoading
        ? context.tr('Register…')
        : register == null
        ? context.tr('Open register')
        : '${context.tr('Register')} ${register.id}';
    if (!desktop) {
      final mobile = isVanSalesUser
          ? [
              shellDestinations.firstWhere((item) => item.$1 == '/van-pos'),
              shellDestinations.firstWhere((item) => item.$1 == '/products'),
              shellDestinations.firstWhere((item) => item.$1 == '/sales'),
              shellDestinations.firstWhere((item) => item.$1 == '/customers'),
              ('/settings', 'More', Icons.more_horiz),
            ]
          : [
              shellDestinations.first,
              shellDestinations.firstWhere((item) => item.$1 == '/products'),
              shellDestinations.firstWhere((item) => item.$1 == '/sales'),
              shellDestinations.firstWhere((item) => item.$1 == '/suppliers'),
              ('/settings', 'More', Icons.more_horiz),
            ];
      final phone = width < 700;
      final mobileIndex = mobile.indexWhere((e) => path.startsWith(e.$1));
      return Scaffold(
        key: scaffoldKey,
        drawer: _MobileNavigationDrawer(
          currentPath: path,
          businessName: businessName,
          userName: userName,
          destinations: shellDestinations,
          onAccountTap: () => showAccountMenu(context, ref),
          onSelected: (destination) {
            Navigator.pop(context);
            context.go(destination);
          },
        ),
        appBar: phone
            ? PreferredSize(
                preferredSize: const Size.fromHeight(96),
                child: SafeArea(
                  bottom: false,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(10, 5, 8, 6),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      border: Border(
                        bottom: BorderSide(color: Color(0xFFE4EAE7)),
                      ),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            IconButton(
                              tooltip: context.tr('Menu'),
                              onPressed: () =>
                                  scaffoldKey.currentState?.openDrawer(),
                              icon: const Icon(Icons.menu_rounded),
                            ),
                            const _EazyPosIcon(size: 36, radius: 9),
                            const SizedBox(width: 8),
                            if (usesCashRegister)
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () =>
                                      showCashRegisterDialog(context, ref),
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 38),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          registerLabel,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      const Icon(
                                        Icons.keyboard_arrow_down,
                                        size: 16,
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      businessName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                    Text(
                                      context.tr('Point of Sale'),
                                      style: const TextStyle(
                                        color: AppColors.muted,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            const SizedBox(width: 2),
                            const _FullscreenButton(compact: true),
                            if (showLastCashSale) const LastCashSaleButton(),
                            IconButton(
                              tooltip: context.tr('Account menu'),
                              onPressed: () => showAccountMenu(context, ref),
                              icon: const Icon(Icons.account_circle_outlined),
                            ),
                            IconButton(
                              tooltip: context.tr('Notifications'),
                              onPressed: () {},
                              icon: const Icon(Icons.notifications_none),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            if (!isVanSalesUser) ...[
                              _ZatcaPhaseBadge(
                                status: zatcaStatus,
                                compact: true,
                              ),
                              const SizedBox(width: 7),
                            ],
                            StatusBadge(context.tr('Online')),
                            const SizedBox(width: 7),
                            StatusBadge(context.tr('Synced')),
                            const Spacer(),
                            PopupMenuButton<String>(
                              tooltip: context.tr('Language'),
                              onSelected: (code) => ref
                                  .read(localeProvider.notifier)
                                  .setLanguage(code),
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                  value: 'en',
                                  child: Text('English'),
                                ),
                                PopupMenuItem(
                                  value: 'ar',
                                  child: Text('العربية'),
                                ),
                              ],
                              child: Row(
                                children: [
                                  const Icon(Icons.language, size: 16),
                                  const SizedBox(width: 5),
                                  Text(
                                    context.isArabic ? 'العربية' : 'English',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              )
            : AppBar(
                leading: IconButton(
                  tooltip: context.tr('Menu'),
                  onPressed: () => scaffoldKey.currentState?.openDrawer(),
                  icon: const Icon(Icons.menu_rounded),
                ),
                title: Text(
                  context.tr('Eazy POS'),
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
                actions: [
                  if (usesCashRegister)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: OutlinedButton.icon(
                        onPressed: () => showCashRegisterDialog(context, ref),
                        icon: Icon(
                          Icons.point_of_sale_rounded,
                          size: 18,
                          color: register == null
                              ? const Color(0xFFB7791F)
                              : const Color(0xFF15945B),
                        ),
                        label: Text(registerLabel),
                      ),
                    ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.language),
                    onSelected: (code) =>
                        ref.read(localeProvider.notifier).setLanguage(code),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'en', child: Text('English')),
                      PopupMenuItem(value: 'ar', child: Text('العربية')),
                    ],
                  ),
                  if (!isVanSalesUser) ...[
                    _ZatcaPhaseBadge(status: zatcaStatus, compact: true),
                    const SizedBox(width: 7),
                  ],
                  StatusBadge(context.tr('Online')),
                  const _FullscreenButton(compact: true),
                  if (showLastCashSale) const LastCashSaleButton(),
                  IconButton(
                    onPressed: () => context.go(posRoute),
                    icon: const Icon(Icons.add_shopping_cart),
                  ),
                ],
              ),
        body: widget.child,
        bottomNavigationBar: NavigationBar(
          height: phone ? 60 : 72,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          selectedIndex: mobileIndex < 0 ? 4 : mobileIndex,
          onDestinationSelected: (i) {
            if (i == 4) {
              scaffoldKey.currentState?.openDrawer();
            } else {
              context.go(mobile[i].$1);
            }
          },
          destinations: [
            for (final d in mobile)
              NavigationDestination(icon: Icon(d.$3), label: context.tr(d.$2)),
          ],
        ),
      );
    }
    return Scaffold(
      body: Row(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            width: navExpanded ? 244 : (compactPosSidebar ? 64 : 82),
            color: AppColors.navy,
            child: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: compactPosSidebar
                        ? const EdgeInsets.fromLTRB(11, 16, 11, 18)
                        : const EdgeInsets.fromLTRB(16, 16, 12, 18),
                    child: Row(
                      children: [
                        const _EazyPosIcon(size: 42, radius: 13),
                        if (navExpanded) ...[
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  businessName,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1,
                                  ),
                                ),
                                Text(
                                  context.tr('Point of Sale'),
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (navExpanded)
                          IconButton(
                            onPressed: () => _setExpanded(false),
                            icon: const Icon(
                              Icons.keyboard_double_arrow_left,
                              color: Colors.white54,
                            ),
                          )
                        else
                          const SizedBox.shrink(),
                      ],
                    ),
                  ),
                  if (!navExpanded && !compactPosSidebar)
                    IconButton(
                      onPressed: () => _setExpanded(true),
                      icon: const Icon(
                        Icons.keyboard_double_arrow_right,
                        color: Colors.white54,
                      ),
                    ),
                  if (navExpanded)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'WORKSPACE',
                          style: TextStyle(
                            color: Colors.white38,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.4,
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      children: [
                        for (int i = 0; i < shellDestinations.length; i++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Tooltip(
                              message: context.tr(shellDestinations[i].$2),
                              child: Material(
                                color:
                                    _matchesRoute(path, shellDestinations[i].$1)
                                    ? const Color(0xFF245148)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(11),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(11),
                                  onTap: () =>
                                      context.go(shellDestinations[i].$1),
                                  child: SizedBox(
                                    height: 46,
                                    child: Row(
                                      children: [
                                        if (navExpanded)
                                          SizedBox(
                                            width: 58,
                                            child: Icon(
                                              shellDestinations[i].$3,
                                              color:
                                                  _matchesRoute(
                                                    path,
                                                    shellDestinations[i].$1,
                                                  )
                                                  ? Colors.white
                                                  : Colors.white54,
                                              size: 21,
                                            ),
                                          )
                                        else
                                          Expanded(
                                            child: Icon(
                                              shellDestinations[i].$3,
                                              color:
                                                  _matchesRoute(
                                                    path,
                                                    shellDestinations[i].$1,
                                                  )
                                                  ? Colors.white
                                                  : Colors.white54,
                                              size: 21,
                                            ),
                                          ),
                                        if (navExpanded)
                                          Text(
                                            context.tr(shellDestinations[i].$2),
                                            style: TextStyle(
                                              color:
                                                  _matchesRoute(
                                                    path,
                                                    shellDestinations[i].$1,
                                                  )
                                                  ? Colors.white
                                                  : Colors.white70,
                                              fontWeight:
                                                  _matchesRoute(
                                                    path,
                                                    shellDestinations[i].$1,
                                                  )
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.all(compactPosSidebar ? 8 : 12),
                    child: InkWell(
                      onTap: () => showAccountMenu(context, ref),
                      borderRadius: BorderRadius.circular(13),
                      child: Container(
                        padding: EdgeInsets.all(compactPosSidebar ? 5 : 10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .06),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 18,
                              backgroundColor: AppColors.accent,
                              child: Text(
                                userName.isEmpty
                                    ? '?'
                                    : userName
                                          .split(' ')
                                          .where((part) => part.isNotEmpty)
                                          .take(2)
                                          .map((part) => part[0])
                                          .join()
                                          .toUpperCase(),
                                style: const TextStyle(
                                  color: AppColors.navy,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            if (navExpanded) ...[
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      userName,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      context.tr('Administrator'),
                                      style: const TextStyle(
                                        color: Colors.white54,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(
                                Icons.more_vert,
                                color: Colors.white38,
                                size: 18,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                Container(
                  height: 68,
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    border: Border(
                      bottom: BorderSide(color: Color(0xFFE7ECEA)),
                    ),
                  ),
                  child: Row(
                    children: [
                      if (usesCashRegister) ...[
                        OutlinedButton.icon(
                          onPressed: () => showCashRegisterDialog(context, ref),
                          icon: const Icon(
                            Icons.point_of_sale_rounded,
                            size: 17,
                          ),
                          label: Text(registerLabel),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 42),
                          ),
                        ),
                        const SizedBox(width: 14),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.circle,
                                  size: 8,
                                  color: register == null
                                      ? const Color(0xFFB7791F)
                                      : const Color(0xFF15945B),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  register == null
                                      ? 'Shift closed'
                                      : 'Shift open',
                                  style: const TextStyle(
                                    color: AppColors.primary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              register == null
                                  ? 'Open the register to start selling'
                                  : 'Cash register active',
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                      ] else ...[
                        Text(
                          businessName,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.canvas,
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            activeLocationName.toUpperCase(),
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: AppColors.muted,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (!isVanSalesUser) ...[
                        _ZatcaPhaseBadge(status: zatcaStatus),
                        const SizedBox(width: 10),
                      ],
                      PopupMenuButton<String>(
                        tooltip: context.tr('Language'),
                        onSelected: (code) =>
                            ref.read(localeProvider.notifier).setLanguage(code),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'en',
                            child: Text('🇬🇧  ${context.tr('English')}'),
                          ),
                          PopupMenuItem(
                            value: 'ar',
                            child: Text('🇸🇦  ${context.tr('Arabic')}'),
                          ),
                        ],
                        child: Container(
                          height: 38,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: Border.all(color: const Color(0xFFDCE4E1)),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.language, size: 17),
                              const SizedBox(width: 7),
                              Text(context.isArabic ? 'العربية' : 'English'),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        height: 38,
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F7F5),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: const BoxDecoration(
                                color: AppColors.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              context.tr('Online'),
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(width: 10),
                            const Icon(
                              Icons.check_circle_outline_rounded,
                              size: 15,
                              color: AppColors.primary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              context.tr('Synced'),
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (width >= 1320) ...[
                        const SizedBox(width: 14),
                        Text(
                          '${now.day}/${now.month}/${now.year}  ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      const SizedBox(width: 14),
                      const _FullscreenButton(),
                      if (showLastCashSale) const LastCashSaleButton(),
                      FilledButton(
                        onPressed: () => context.go(posRoute),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 13),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.receipt_long_outlined, size: 18),
                            const SizedBox(width: 7),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  context.tr('New Sale'),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                Text(
                                  '#INV-${(appState.sales.length + 1).toString().padLeft(6, '0')}',
                                  style: const TextStyle(fontSize: 8),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (path == '/pos') ...[
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () =>
                              showPosCustomerSelector(context, ref, appState),
                          borderRadius: BorderRadius.circular(9),
                          child: Tooltip(
                            message: context.tr('Select or add customer'),
                            child: Container(
                              height: 42,
                              constraints: const BoxConstraints(maxWidth: 165),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF2F7FF),
                                border: Border.all(
                                  color: const Color(0xFFD7E2EF),
                                ),
                                borderRadius: BorderRadius.circular(9),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.person_rounded,
                                    size: 17,
                                    color: Colors.blue.shade700,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      appState.customer?.name ??
                                          context.tr('Walk-in Customer'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.blue.shade700,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                  const Icon(
                                    Icons.arrow_drop_down_rounded,
                                    size: 18,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 12),
                      IconButton(
                        tooltip: context.tr('Account menu'),
                        onPressed: () => showAccountMenu(context, ref),
                        icon: const Icon(Icons.account_circle_outlined),
                      ),
                      IconButton(
                        onPressed: () {},
                        icon: const Badge(
                          smallSize: 7,
                          child: Icon(Icons.notifications_none_rounded),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(child: widget.child),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileNavigationDrawer extends StatelessWidget {
  const _MobileNavigationDrawer({
    required this.currentPath,
    required this.businessName,
    required this.userName,
    required this.destinations,
    required this.onSelected,
    required this.onAccountTap,
  });

  final String currentPath;
  final String businessName;
  final String userName;
  final List<(String, String, IconData)> destinations;
  final ValueChanged<String> onSelected;
  final VoidCallback onAccountTap;

  @override
  Widget build(BuildContext context) => Drawer(
    width: MediaQuery.sizeOf(context).width.clamp(280, 340).toDouble(),
    child: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 14, 16),
            child: Row(
              children: [
                const _EazyPosIcon(size: 46, radius: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        businessName.isEmpty ? 'Eazy POS' : businessName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        context.tr('All sections'),
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.tr('Close'),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              itemCount: destinations.length,
              itemBuilder: (context, index) {
                final destination = destinations[index];
                final selected = currentPath.startsWith(destination.$1);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: ListTile(
                    selected: selected,
                    selectedTileColor: const Color(0xFFE1F1EC),
                    selectedColor: AppColors.primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    leading: Icon(destination.$3),
                    title: Text(
                      context.tr(destination.$2),
                      style: TextStyle(
                        fontWeight: selected
                            ? FontWeight.w800
                            : FontWeight.w600,
                      ),
                    ),
                    trailing: selected
                        ? const Icon(Icons.check_rounded, size: 19)
                        : null,
                    onTap: () => onSelected(destination.$1),
                  ),
                );
              },
            ),
          ),
          if (userName.isNotEmpty) ...[
            const Divider(height: 1),
            ListTile(
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFF4A62A),
                child: Icon(Icons.person_outline, color: Colors.black87),
              ),
              title: Text(
                userName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text(context.tr('Signed in user')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () {
                Navigator.pop(context);
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => onAccountTap(),
                );
              },
            ),
          ],
        ],
      ),
    ),
  );
}

class _EazyPosIcon extends StatelessWidget {
  const _EazyPosIcon({required this.size, required this.radius});

  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(radius),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(radius - 2),
      child: Image.asset(
        'assets/branding/eazy_pos_icon.png',
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
      ),
    ),
  );
}
