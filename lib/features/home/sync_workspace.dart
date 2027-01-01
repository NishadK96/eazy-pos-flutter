part of 'module_screens.dart';

class _SyncWorkspace extends ConsumerStatefulWidget {
  const _SyncWorkspace(this.screen);
  final SyncScreen screen;
  @override
  ConsumerState<_SyncWorkspace> createState() => _SyncWorkspaceState();
}

class _SyncWorkspaceState extends ConsumerState<_SyncWorkspace> {
  String? _working;
  String? _orderMessage;

  Future<void> _run(
    String key,
    Future<void> Function() task, [
    String? success,
  ]) async {
    if (_working != null) return;
    final orderAction = key == 'send' || key == 'renew';
    setState(() {
      _working = key;
      if (orderAction) _orderMessage = null;
    });
    String? message = success;
    try {
      await task();
    } catch (e) {
      message = syncErrorMessage(e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _working = null;
          if (orderAction) _orderMessage = message;
        });
        if (message != null) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
      }
    }
  }

  Widget _icon(String key, IconData icon) => _working == key
      ? const SizedBox.square(
          dimension: 17,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
      : Icon(icon, size: 19);

  Widget _section(
    IconData icon,
    String title,
    List<Widget> children, {
    bool attention = false,
  }) {
    return Surface(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: attention
                      ? const Color(0xfffff2db)
                      : const Color(0xffe8f5f1),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  icon,
                  size: 21,
                  color: attention
                      ? const Color(0xff955309)
                      : AppColors.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  Widget _hint(String text) => Text(
    text,
    style: const TextStyle(
      fontSize: 14,
      height: 1.48,
      color: Color(0xff4b605a),
    ),
  );

  Widget _fact(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Expanded(
          child: Text(label, style: const TextStyle(color: AppColors.muted)),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(appStoreProvider);
    final async = ref.watch(offlinePosControllerProvider);
    final data = async.asData?.value;
    final register = ref.watch(cashRegisterControllerProvider).asData?.value;
    final localSession =
        ref.watch(authControllerProvider).asData?.value ==
        'offline-local-session';
    final offline = localSession || data?.offlineCheckout == true;
    final ready = data?.ready == true;
    final waiting = data?.awaitingSyncCount ?? 0;
    final tickets = data?.kitchenPrintCount ?? 0;
    final ids = {
      for (final r in data?.queue ?? const [])
        if (r.canDismissKitchenTicket) r.clientTransactionId as String,
    };
    final van1 = data?.isMoyasirVan1 == true;
    final setup = van1 && tickets > 0 ? ref.watch(_van1PrinterCheck) : null;
    final issue = setup?.asData?.value;
    final blocked =
        _working != null || async.isLoading || data?.syncing == true;
    final locationId = data?.context?.locationId ?? register?.locationId;
    final location =
        store.locations.where((l) => l.id == locationId).firstOrNull?.name ??
        data?.catalog.locations
            .where((l) => l.id == locationId)
            .firstOrNull
            ?.name;
    final scope = [
      store.business?.name,
      location,
    ].whereType<String>().where((s) => s.isNotEmpty).join('   ·   ');
    final title = scope.isEmpty ? context.tr('This device') : scope;
    final controller = ref.read(offlinePosControllerProvider.notifier);
    final canPrepare =
        register != null && store.locations.isNotEmpty && !localSession;
    final expiry = data?.context?.authorizedUntil.toLocal();
    final ar = context.isArabic;
    final queueErrors = <String>{};
    final ticketErrors = <String>{};
    for (final r in data?.queue ?? const []) {
      if (!r.pending || r.message == null) continue;
      final msg = syncErrorMessage(
        r.message as String,
      ).replaceFirst('Bad state: ', '');
      if (r.status == 'print_pending') {
        if (issue == null || !msg.contains('no printer jobs were generated'))
          ticketErrors.add(msg);
      } else {
        queueErrors.add(msg);
      }
    }

    Future<void> prepare() async {
      if (register == null) return;
      await controller.prepare(
        locationId: register.locationId,
        cashRegisterId: register.id,
      );
      if (!mounted) return;
      await controller.setOfflineCheckout(true);
      if (!mounted) return;
      try {
        await ref
            .read(invoiceLayoutControllerProvider.notifier)
            .downloadOfflinePosLayouts(register.locationId);
      } catch (_) {
        throw const ApiException(
          'Offline sales are ready. ERP layouts could not be downloaded for this location.',
        );
      }
    }

    Future<void> send() async {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Send saved orders to EazyERP?'),
          content: Text(
            ar
                ? 'سيتم إرسال الطلبات المحفوظة ($waiting) من $title. قد تُطبع تذاكر المطبخ.'
                : "Send $waiting saved ${waiting == 1 ? 'order' : 'orders'} from $title. Kitchen tickets may print.",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Send orders'),
            ),
          ],
        ),
      );
      if (!mounted || approved != true) return;
      final current = ref.read(offlinePosControllerProvider).asData?.value;
      if (current?.context?.id != data?.context?.id ||
          current?.awaitingSyncCount != waiting ||
          current?.syncing == true) {
        setState(() => _orderMessage = 'Saved orders changed. Review the count before sending again.');
        return;
      }
      await _run('send', () async {
        await controller.syncNow();
        if (!mounted) return;
        final after = ref.read(offlinePosControllerProvider).asData?.value;
        if (after?.context?.id == data?.context?.id &&
            after?.awaitingSyncCount == waiting) {
          throw StateError('No orders were confirmed. Check ERP Sales and the saved order details below before retrying.');
        }
      });
    }

    final savedContext = data?.context;
    final sameLocation = register != null &&
        register.locationId == savedContext?.locationId &&
        register.status.toLowerCase() == 'open' && !localSession;
    final orderPanel = Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xff103f38), Color(0xff126657)],
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.cloud_upload_outlined,
                color: Color(0xffb6eddb),
                size: 23,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Saved orders',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Text(
                '$waiting',
                style: const TextStyle(
                  fontSize: 42,
                  height: 1.1,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  waiting == 0 ? 'No orders waiting' : 'Waiting to send',
                  style: const TextStyle(
                    fontSize: 17,
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            waiting > 0
                ? 'These orders are saved on this device. Send them when you have internet access.'
                : 'New offline orders will appear here until you send them.',
            style: const TextStyle(
              fontSize: 14,
              height: 1.45,
              color: Color(0xffdcf3ee),
            ),
          ),
          if (waiting > 0) ...[
            const SizedBox(height: 18),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: AppColors.primaryDark,
                  disabledBackgroundColor: Colors.white70,
                  disabledForegroundColor: AppColors.primaryDark,
                  minimumSize: const Size(0, 44),
                ),
                onPressed: blocked ? null : send,
                icon: _icon('send', Icons.arrow_upward_rounded),
                label: Text(
                  _working == 'send'
                      ? 'Sending orders…'
                      : 'Send orders to EazyERP',
                ),
              ),
            ),
          ],
          if (_orderMessage != null) ...[
            const SizedBox(height: 12),
            SelectableText(_orderMessage!, style: const TextStyle(color: Colors.white)),
          ],
          if (waiting > 0 && savedContext != null &&
              (!savedContext.active || _orderMessage != null || queueErrors.isNotEmpty)) ...[
            const SizedBox(height: 12),
            Text(
              sameLocation
                  ? 'If ERP rejects the offline context, renew access as the original cashier. This keeps your checkout mode and does not send orders.'
                  : 'Sign in online as the original cashier and open a register at location ${savedContext.locationId} to renew access.',
              style: const TextStyle(color: Colors.white),
            ),
            if (sameLocation)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: Colors.white),
                  icon: _icon('renew', Icons.refresh),
                  label: const Text('Renew saved order access'),
                  onPressed: blocked ? null : () => _run(
                    'renew',
                    () => controller.prepare(
                      locationId: register.locationId,
                      cashRegisterId: register.id,
                      renewFor: savedContext,
                    ),
                    'Access renewed. Check ERP Sales before sending the remaining orders.',
                  ),
                ),
              ),
          ],
          for (final msg in queueErrors.take(3))
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                msg,
                style: const TextStyle(color: Color(0xffffe3ac)),
              ),
            ),
        ],
      ),
    );

    final modePanel = _section(
      offline ? Icons.offline_bolt_outlined : Icons.cloud_done_outlined,
      offline ? 'Offline checkout is on' : 'Online checkout is on',
      [
        _hint(
          offline
              ? 'New sales stay on this device until you send them. Switching modes keeps saved orders here.'
              : 'New sales go directly to EazyERP. Previously saved orders still need to be sent.',
        ),
        const SizedBox(height: 14),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            icon: _icon('mode', Icons.swap_horiz_rounded),
            onPressed: blocked || (!offline && !ready && !canPrepare)
                ? null
                : () => _run(
                    'mode',
                    offline
                        ? controller.resumeOnlineCheckout
                        : ready
                        ? () => controller.setOfflineCheckout(true)
                        : prepare,
                    offline
                        ? 'Online checkout selected.'
                        : 'Offline POS is ready on this device.',
                  ),
            label: Text(
              offline
                  ? 'Switch to online checkout'
                  : ready
                  ? 'Switch to offline checkout'
                  : 'Set up offline checkout',
            ),
          ),
        ),
        if (!ready && !canPrepare && !localSession) ...[
          const SizedBox(height: 10),
          _hint('Open a register while connected to set up offline checkout.'),
        ],
      ],
    );
    final catalogPanel = _section(Icons.inventory_2_outlined, 'Offline catalog', [
      if (ready || expiry != null) ...[
        _fact(
          'Products on this device',
          '${data?.catalog.products.length ?? 0}',
        ),
        _fact(
          'Customers on this device',
          '${data?.catalog.customers.length ?? 0}',
        ),
        if (expiry != null)
          _fact(
            ready ? 'Offline access until' : 'Access expired',
            DateFormat('dd MMM yyyy, HH:mm').format(expiry),
          ),
        const Divider(height: 24),
        _hint(
          van1
              ? 'Only products assigned to VAN1 are included.'
              : 'Refresh products and customers available for offline sales at this location.',
        ),
      ] else
        _hint(
          'Download products and customers before working without internet.',
        ),
      if (ready || offline) ...[
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            if (ready)
              OutlinedButton.icon(
                onPressed: blocked
                    ? null
                    : () => _run(
                        'catalog',
                        controller.refreshCatalogChanges,
                        'Offline catalog is up to date.',
                      ),
                icon: _icon('catalog', Icons.download_outlined),
                label: const Text('Update offline catalog'),
              ),
            if (offline)
              TextButton.icon(
                onPressed: blocked || !canPrepare
                    ? null
                    : () => _run(
                        'prepare',
                        prepare,
                        'Offline POS is ready on this device.',
                      ),
                icon: _icon('prepare', Icons.event_repeat_outlined),
                label: const Text('Renew offline access'),
              ),
          ],
        ),
      ],
    ]);

    final kitchenPanel = _section(
      Icons.print_outlined,
      ar
          ? 'تذاكر المطبخ المعلقة ($tickets)'
          : 'Pending kitchen tickets ($tickets)',
      [
        _hint(
          'These orders are already in EazyERP. Check the printer before retrying to avoid duplicate tickets.',
        ),
        if (issue != null ||
            setup?.isLoading == true ||
            ticketErrors.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xfffff7e7),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final msg in [
                  if (issue != null) issue,
                  if (setup?.isLoading == true)
                    'Checking VAN1 kitchen printer setup…',
                  ...ticketErrors.take(2),
                ])
                  Text(
                    msg,
                    style: const TextStyle(
                      color: Color(0xff734509),
                      height: 1.45,
                    ),
                  ),
                if (issue != null)
                  Wrap(
                    spacing: 10,
                    runSpacing: 5,
                    children: [
                      TextButton.icon(
                        onPressed: () => context.push('/settings/printers'),
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: const Text('Printer settings'),
                      ),
                      TextButton.icon(
                        onPressed: blocked
                            ? null
                            : () => ref.invalidate(_van1PrinterCheck),
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('Recheck printer setup'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 6,
          children: [
            if (issue == null && setup?.isLoading != true)
              OutlinedButton.icon(
                onPressed: blocked
                    ? null
                    : () => _run(
                        'print',
                        () => controller.syncNow(retryKitchenPrints: true),
                      ),
                icon: _icon('print', Icons.print_outlined),
                label: const Text('Retry kitchen printing'),
              ),
            if (ids.isNotEmpty)
              TextButton(
                onPressed: blocked
                    ? null
                    : () => widget.screen._dismissKitchenTickets(
                        context,
                        ref,
                        ids,
                      ),
                child: const Text('Already printed? Dismiss requests'),
              ),
          ],
        ),
      ],
      attention: true,
    );
    final businessPanel = _section(
      Icons.cloud_download_outlined,
      'Business data',
      [
        _hint(
          'Get the latest products, customers, stock and reports from EazyERP. This does not send saved orders.',
        ),
        const SizedBox(height: 8),
        _fact('Products across the business', '${store.products.length}'),
        _fact('Customers across the business', '${store.customers.length}'),
        const SizedBox(height: 12),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: blocked || localSession
                ? null
                : () => _run('refresh', () async {
                    await ref.read(backendControllerProvider.notifier).refreshBusinessData();
                  }),
            icon: _icon('refresh', Icons.refresh_rounded),
            label: const Text('Refresh business data'),
          ),
        ),
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
          ValueListenableBuilder<List<String>>(
            valueListenable: ref.watch(backendControllerProvider.notifier).productSyncHistory,
            builder: (context, entries, _) => Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: entries.isEmpty ? null : () async {
                  await Clipboard.setData(ClipboardData(text: entries.join('\n')));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Product sync diagnostics copied')),
                    );
                  }
                },
                icon: const Icon(Icons.copy_outlined),
                label: const Text('Copy product sync diagnostics'),
              ),
            ),
          ),
      ],
    );

    if (data == null)
      return Center(
        child: async.hasError
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Unable to load saved orders.'),
                  TextButton(
                    onPressed: () =>
                        ref.invalidate(offlinePosControllerProvider),
                    child: const Text('Retry'),
                  ),
                ],
              )
            : const CircularProgressIndicator(),
      );
    const gap = SizedBox(height: 16);
    return PagePad(
      child: SingleChildScrollView(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1220),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PageTitle('Sync & checkout', subtitle: title),
                const SizedBox(height: 20),
                LayoutBuilder(
                  builder: (context, box) {
                    if (box.maxWidth < 820)
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          orderPanel,
                          gap,
                          modePanel,
                          if (tickets > 0) ...[gap, kitchenPanel],
                          gap,
                          catalogPanel,
                          gap,
                          businessPanel,
                        ],
                      );
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 6,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              orderPanel,
                              if (tickets > 0) ...[gap, kitchenPanel],
                              gap,
                              businessPanel,
                            ],
                          ),
                        ),
                        const SizedBox(width: 18),
                        Expanded(
                          flex: 5,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [modePanel, gap, catalogPanel],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                gap,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
