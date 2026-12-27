import 'dart:async';
import 'package:flutter/material.dart';

class UsbTicketRecovery extends StatefulWidget {
  const UsbTicketRecovery({
    super.key,
    required this.printer,
    required this.check,
    required this.uncertain,
    required this.message,
  });

  final String printer;
  final Future<bool> Function() check;
  final bool uncertain;
  final String message;

  @override
  State<UsbTicketRecovery> createState() => _UsbTicketRecoveryState();
}

class _UsbTicketRecoveryState extends State<UsbTicketRecovery> {
  Timer? _timer;
  String _status = 'Checking USB connection…';
  bool _connected = false;
  bool _confirmed = false;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _poll();
  }

  Future<void> _poll() async {
    var connected = false;
    String status;
    try {
      connected = await widget.check().timeout(const Duration(seconds: 2));
      status = connected ? 'USB printer detected' : 'USB printer disconnected';
    } catch (_) {
      status = 'Could not check USB connection';
    }
    if (!mounted || _closed) return;
    if (_status != status) {
      setState(() {
        _connected = connected;
        _status = status;
      });
    }
    _timer = Timer(const Duration(seconds: 1), _poll);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _finish(bool retry) {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    Navigator.pop(context, retry);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Order saved offline'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.printer),
        Text(_status, style: const TextStyle(fontWeight: FontWeight.bold)),
        if (!_connected)
          const Text(
            'Check power, cable and USB host adapter. Checking automatically…',
          )
        else if (widget.message.isNotEmpty)
          Text(widget.message),
        const Text(
          'Retry sends only this kitchen ticket. Sync will not print it.',
        ),
        if (widget.uncertain)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _confirmed,
            title: const Text(
              'I checked the printer and this ticket did not print',
            ),
            onChanged: (value) => setState(() => _confirmed = value == true),
          ),
      ],
    ),
    actions: [
      TextButton(onPressed: () => _finish(false), child: const Text('Close')),
      FilledButton(
        onPressed: _connected && (!widget.uncertain || _confirmed)
            ? () => _finish(true)
            : null,
        child: const Text('Retry kitchen ticket'),
      ),
    ],
  );
}
