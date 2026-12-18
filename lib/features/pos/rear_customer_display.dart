import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/money.dart';
import '../../shared/models/entities.dart';

const rearCustomerDisplayKey = 'eazy_pos_live_rear_display';
const _channel = MethodChannel('com.eazy.pos/customer_display');

bool get supportsRearCustomerDisplay =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

Future<bool> openRearCustomerDisplayPreview({required bool arabic}) async {
  if (!supportsRearCustomerDisplay) return false;
  try {
    return await _channel.invokeMethod<bool>('preview', {'arabic': arabic}) ??
        false;
  } on Exception {
    return false;
  }
}

Future<bool> isRearCustomerDisplayShowing() async {
  if (!supportsRearCustomerDisplay) return false;
  try {
    return await _channel.invokeMethod<bool>('isShowing') ?? false;
  } on Exception {
    return false;
  }
}

class RearCustomerDisplay {
  static int _nextOwner = 0;
  final int _owner = ++_nextOwner;
  bool _scheduled = false;
  bool _disposed = false;
  bool _showingCompletedOrder = false;
  Map<String, Object>? _pending;
  String? _lastPayload;

  void update(List<CartLine> lines, int total, {required bool arabic}) {
    if (_showingCompletedOrder && lines.isEmpty) return;
    _showingCompletedOrder = false;
    _publish(lines, total, arabic);
  }

  void complete(Sale sale, {required bool arabic}) {
    if (sale.items.isEmpty) return;
    _showingCompletedOrder = true;
    _publish(sale.items, sale.total, arabic);
  }

  void _publish(List<CartLine> lines, int total, bool arabic) {
    if (_disposed || !supportsRearCustomerDisplay) return;
    final quantity = NumberFormat('0.####');
    _pending = {
      'arabic': arabic,
      'total': money(total),
      'items': [
        for (final line in lines)
          {
            'name': line.product.displayName(arabic),
            'quantity': quantity.format(line.quantity),
          },
      ],
    };
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _scheduled = false;
      try {
        final prefs = await SharedPreferences.getInstance();
        final payload = _pending;
        if (_disposed || payload == null) return;
        final enabled = prefs.getBool(rearCustomerDisplayKey) ?? false;
        final encoded = enabled ? jsonEncode(payload) : '';
        if (_lastPayload == encoded) return;
        _lastPayload = encoded;
        await _channel.invokeMethod<void>(enabled ? 'update' : 'clear', {
          'owner': _owner,
          if (enabled) ...payload,
        });
      } on Exception {
        _lastPayload = null;
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void dispose() {
    _disposed = true;
    if (supportsRearCustomerDisplay) _clear();
  }

  Future<void> _clear() async {
    try {
      await _channel.invokeMethod<void>('clear', {'owner': _owner});
    } on Exception {
      // Checkout remains available if the display is unavailable.
    }
  }
}
