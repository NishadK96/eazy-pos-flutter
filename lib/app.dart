import 'core/theme/font_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'core/localization/app_localizations.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/login_screen.dart';
import 'features/auth/auth_gate.dart';
import 'features/home/module_screens.dart';
import 'features/pos/pos_screen.dart';
import 'features/kitchen/presentation/kitchen_pos_screen.dart';
import 'features/fuel/presentation/fuel_pos_screen.dart';
import 'features/van/presentation/van_pos_preview_screen.dart';
import 'features/van/presentation/van_pos_screen.dart';
import 'features/settings/application/pos_operating_mode_controller.dart';
import 'features/kitchen/presentation/restaurant_screen.dart';
import 'features/products/presentation/product_management_screens.dart';
import 'features/products/presentation/barcode_printing_screen.dart';
import 'features/purchases/presentation/purchase_screens.dart';
import 'features/purchases/presentation/suppliers_screen.dart';
import 'features/printers/presentation/printer_settings_screen.dart';
import 'shared/models/entities.dart';
import 'features/sales/receipt_screen.dart';
import 'features/zatca/presentation/zatca_screen.dart';
import 'features/subscription/presentation/subscription_screen.dart';
import 'features/reports/presentation/reports_screen.dart';
import 'features/app_update/presentation/windows_update_gate.dart';
import 'features/app_update/presentation/app_update_settings_preview_screen.dart';
import 'features/vouchers/presentation/vouchers_screen.dart';
import 'features/quotations/presentation/quotations_screen.dart';
import 'features/quotations/presentation/quotation_composer.dart';

Page<void> _instantPage(GoRouterState state, Widget child) =>
    NoTransitionPage<void>(key: state.pageKey, child: child);

class _PosModeGate extends ConsumerWidget {
  const _PosModeGate({required this.mode, required this.child});
  final PosOperatingMode mode;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(posRoleAccessProvider)
      .when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => Center(
          child: Text(
            AppLocalizations.of(
              context,
            ).tr('Unable to verify POS access. Please reconnect and retry.'),
          ),
        ),
        data: (access) => access.allows(mode)
            ? child
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '${AppLocalizations.of(context).tr('Your role does not have access to')} ${AppLocalizations.of(context).tr(mode.label)}.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
      );
}

final _router = GoRouter(
  initialLocation: '/login',
  routes: [
    if (kDebugMode)
      GoRoute(
        path: '/update-preview',
        pageBuilder: (_, state) =>
            _instantPage(state, const UpdateDialogPreviewScreen()),
      ),
    if (kDebugMode)
      GoRoute(
        path: '/settings-update-preview',
        pageBuilder: (_, state) =>
            _instantPage(state, const AppUpdateSettingsPreviewScreen()),
      ),
    if (kDebugMode)
      GoRoute(
        path: '/pos-customer-preview',
        pageBuilder: (_, state) =>
            _instantPage(state, const PosCustomerSelectorPreviewScreen()),
      ),
    if (kDebugMode)
      GoRoute(
        path: '/van-pos-preview',
        pageBuilder: (_, state) =>
            _instantPage(state, const VanPosPreviewScreen()),
      ),
    GoRoute(
      path: '/login',
      pageBuilder: (_, state) => _instantPage(state, const LoginScreen()),
    ),
    ShellRoute(
      builder: (_, __, child) => AuthGate(child: child),
      routes: [
        GoRoute(
          path: '/dashboard',
          pageBuilder: (_, state) =>
              _instantPage(state, const DashboardScreen()),
        ),
        GoRoute(
          path: '/pos',
          pageBuilder: (_, state) => _instantPage(
            state,
            const _PosModeGate(
              mode: PosOperatingMode.retail,
              child: PosScreen(),
            ),
          ),
        ),
        GoRoute(
          path: '/kitchen-pos',
          pageBuilder: (_, state) => _instantPage(
            state,
            const _PosModeGate(
              mode: PosOperatingMode.kitchen,
              child: KitchenPosScreen(),
            ),
          ),
        ),
        GoRoute(
          path: '/fuel-pos',
          pageBuilder: (_, state) => _instantPage(
            state,
            const _PosModeGate(
              mode: PosOperatingMode.fuel,
              child: FuelPosScreen(),
            ),
          ),
        ),
        GoRoute(
          path: '/van-pos',
          pageBuilder: (_, state) => _instantPage(
            state,
            const _PosModeGate(
              mode: PosOperatingMode.van,
              child: VanPosScreen(),
            ),
          ),
        ),
        GoRoute(
          path: '/barcode-printing',
          pageBuilder: (_, state) =>
              _instantPage(state, const BarcodePrintingScreen()),
        ),
        GoRoute(
          path: '/products',
          pageBuilder: (_, state) =>
              _instantPage(state, const ProductsScreen()),
        ),
        GoRoute(
          path: '/products/create',
          pageBuilder: (_, state) =>
              _instantPage(state, const ProductFormScreen()),
        ),
        GoRoute(
          path: '/products/quick',
          pageBuilder: (_, state) => _instantPage(
            state,
            ProductFormScreen(
              quick: true,
              returnRoute: state.uri.queryParameters['return'] ?? '/products',
            ),
          ),
        ),
        GoRoute(
          path: '/products/edit',
          pageBuilder: (_, state) => _instantPage(
            state,
            ProductFormScreen(
              product: state.extra! as Product,
              returnRoute: state.uri.queryParameters['return'] ?? '/products',
            ),
          ),
        ),
        GoRoute(
          path: '/products/bulk',
          pageBuilder: (_, state) =>
              _instantPage(state, const BulkProductUpdateScreen()),
        ),
        GoRoute(
          path: '/products/import',
          pageBuilder: (_, state) =>
              _instantPage(state, const ProductImportScreen()),
        ),
        GoRoute(
          path: '/categories',
          pageBuilder: (_, state) =>
              _instantPage(state, const CategoriesScreen()),
        ),
        GoRoute(
          path: '/purchases',
          pageBuilder: (_, state) =>
              _instantPage(state, const PurchasesScreen()),
        ),
        GoRoute(
          path: '/suppliers',
          pageBuilder: (_, state) =>
              _instantPage(state, const SuppliersScreen()),
        ),
        GoRoute(
          path: '/inventory',
          pageBuilder: (_, state) =>
              _instantPage(state, const InventoryScreen()),
        ),
        GoRoute(
          path: '/customers',
          pageBuilder: (_, state) =>
              _instantPage(state, const CustomersScreen()),
        ),
        GoRoute(
          path: '/sales',
          pageBuilder: (_, state) => _instantPage(state, const SalesScreen()),
        ),
        GoRoute(
          path: '/quotations',
          pageBuilder: (_, state) =>
              _instantPage(state, const QuotationsScreen()),
          routes: [
            GoRoute(
              path: 'new',
              pageBuilder: (_, state) =>
                  _instantPage(state, const QuotationComposer()),
            ),
          ],
        ),
        GoRoute(
          path: '/reports',
          pageBuilder: (_, state) => _instantPage(state, const ReportsScreen()),
        ),
        GoRoute(
          path: '/vouchers',
          pageBuilder: (_, state) =>
              _instantPage(state, const VouchersScreen()),
        ),
        GoRoute(
          path: '/restaurant',
          pageBuilder: (_, state) =>
              _instantPage(state, const RestaurantScreen()),
        ),
        GoRoute(
          path: '/sync',
          pageBuilder: (_, state) => _instantPage(state, const SyncScreen()),
        ),
        GoRoute(
          path: '/settings',
          pageBuilder: (_, state) =>
              _instantPage(state, const SettingsScreen()),
        ),
        GoRoute(
          path: '/settings/printers',
          pageBuilder: (_, state) =>
              _instantPage(state, const PrinterSettingsScreen()),
        ),
        GoRoute(
          path: '/settings/taxes',
          pageBuilder: (context, state) =>
              _instantPage(state, const TaxSettingsScreen()),
        ),
        GoRoute(
          path: '/settings/business',
          pageBuilder: (_, state) =>
              _instantPage(state, const BusinessSettingsScreen()),
        ),
        GoRoute(
          path: '/settings/subscription',
          pageBuilder: (_, state) =>
              _instantPage(state, const SubscriptionScreen()),
        ),
        GoRoute(
          path: '/zatca',
          pageBuilder: (_, state) => _instantPage(state, const ZatcaScreen()),
        ),
      ],
    ),
    GoRoute(
      path: '/receipt',
      pageBuilder: (_, state) => _instantPage(state, const ReceiptScreen()),
    ),
  ],
);

class EazyPosApp extends ConsumerWidget {
  const EazyPosApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locale = ref.watch(localeProvider);
    return ValueListenableBuilder<FontChoice>(
      valueListenable: FontPreferences.current,
      builder: (context, fonts, _) => _application(locale, fonts),
    );
  }

  Widget _application(Locale? locale, FontChoice fonts) {
    final desktopTheme = buildTheme(fonts: fonts);
    final mobileTheme = buildTheme(compact: true, fonts: fonts);
    return MaterialApp.router(
      title: 'Eazy POS',
      debugShowCheckedModeBanner: false,
      theme: desktopTheme,
      builder: (context, child) {
        final media = MediaQuery.of(context);
        if (media.size.width >= 600) return child ?? const SizedBox.shrink();
        return Theme(
          data: mobileTheme,
          child: MediaQuery(
            data: media.copyWith(
              textScaler: media.textScaler.clamp(
                minScaleFactor: .9,
                maxScaleFactor: 1.15,
              ),
            ),
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('ar')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: _router,
    );
  }
}
