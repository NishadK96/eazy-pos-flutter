import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../../shared/widgets/localized_text.dart';
import '../../kitchen/application/print_diagnostics.dart';

class PrintDiagnosticsScreen extends StatefulWidget {
  const PrintDiagnosticsScreen({super.key});
  @override
  State<PrintDiagnosticsScreen> createState() => _PrintDiagnosticsScreenState();
}

class _PrintDiagnosticsScreenState extends State<PrintDiagnosticsScreen> {
  static const channel = PrintDiagnostics.channel;
  String header = '';
  List<String> entries = [];
  bool busy = true;
  String get report => [
    'Eazy POS • $header',
    'Local time • elapsed milliseconds • latest first',
    ...entries,
  ].join('\n\n');
  @override
  void initState() {
    super.initState();
    load();
  }

  void notify(String message) {
    if (mounted)
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> load({bool clear = false}) async {
    setState(() => busy = true);
    try {
      if (clear) await channel.invokeMethod<void>('clear');
      final info = await PackageInfo.fromPlatform();
      final model = await channel.invokeMethod<String>('model');
      final raw = await channel.invokeMethod<String>('read') ?? '';
      header = '${info.version} (${info.buildNumber}) • $model';
      entries = raw.split('\n').where((e) => e.isNotEmpty).toList();
    } catch (_) {
      notify('Unable to load print timings');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> share() async {
    try {
      await channel.invokeMethod<void>('share', report);
    } catch (_) {
      notify('Unable to share. Use Copy logs.');
    }
  }

  Future<void> clear() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear print timings?'),
        content: const Text('Orders and printer settings will stay unchanged.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear logs'),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await load(clear: true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Print diagnostics'),
      actions: [
        IconButton(
          onPressed: busy ? null : () => load(),
          icon: const Icon(Icons.refresh),
          tooltip: 'Refresh',
        ),
        IconButton(
          onPressed: busy || entries.isEmpty ? null : clear,
          icon: const Icon(Icons.delete_outline),
          tooltip: 'Clear logs',
        ),
      ],
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(header, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Latest 40 events on this device. Times include printer acceptance, not paper movement.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            children: [
              FilledButton.icon(
                onPressed: busy || entries.isEmpty ? null : share,
                icon: const Icon(Icons.share_outlined),
                label: const Text('Share logs'),
              ),
              OutlinedButton.icon(
                onPressed: busy || entries.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(ClipboardData(text: report));
                        notify('Logs copied');
                      },
                icon: const Icon(Icons.copy),
                label: const Text('Copy logs'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (busy)
            const LinearProgressIndicator()
          else if (entries.isEmpty)
            const Text(
              'Print a kitchen ticket or receipt, then refresh this screen.',
            )
          else
            for (final entry in entries)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.split('  ').first.replaceFirst('T', ' '),
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      const SizedBox(height: 6),
                      SelectableText(
                        entry.split('  ').last.replaceAll(' | ', '\n'),
                        textDirection: TextDirection.ltr,
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    ),
  );
}
