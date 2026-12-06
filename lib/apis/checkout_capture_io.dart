import 'dart:convert';
import 'dart:io';

CheckoutCapture? startCheckoutCapture(
  Uri uri,
  Map<String, String> headers,
  Map<String, dynamic> sell,
) {
  if (!Platform.isWindows ||
      !const bool.fromEnvironment('CONNECTOR_RECEIPT_PILOT')) {
    return null;
  }
  try {
    final temp = Directory.systemTemp.path;
    final marker = File('$temp/eazy-pos-capture-next-checkout');
    if (!marker.existsSync()) return null;
    marker.deleteSync();

    final capture = CheckoutCapture(
      File('$temp/eazy-pos-checkout-request.json'),
      {
        'captured_at_utc': DateTime.now().toUtc().toIso8601String(),
        'method': 'POST',
        'url': uri.toString(),
        'headers': headers.map(
          (name, value) => MapEntry(
            name,
            _shareableHeaders.contains(name.toLowerCase())
                ? value
                : '[REDACTED]',
          ),
        ),
        'body': {
          'sells': [_redactBody(sell)],
        },
      },
    );
    capture._write();
    return capture;
  } on FileSystemException {
    return null;
  }
}

const _shareableHeaders = {
  'accept',
  'content-type',
  'x-connector-receipt-version',
  'x-connector-receipt-layout-version',
};

const _shareableFields = {
  'client_transaction_id',
  'location_id',
  'cash_register_id',
  'status',
  'is_kitchen_order',
  'tax_rate_id',
  'discount_type',
  'discount_amount',
  'products',
  'product_id',
  'variation_id',
  'quantity',
  'unit_price_inc_tax',
  'modifiers',
  'modifier_group_id',
  'payments',
  'amount',
  'method',
  'is_suspend',
  'types_of_service_id',
  'table_id',
};

Object? _redactBody(Object? value) => switch (value) {
  Map<String, dynamic>() => value.map(
    (key, child) => MapEntry(
      key,
      _shareableFields.contains(key) ? _redactBody(child) : '[REDACTED]',
    ),
  ),
  List() => value.map(_redactBody).toList(),
  _ => value,
};

class CheckoutCapture {
  CheckoutCapture(this._file, this._data);

  final File _file;
  final Map<String, dynamic> _data;

  void _write() => _file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(_data),
    flush: true,
  );

  void finish(int status, Object? transactionId) {
    try {
      _data['response_status'] = status;
      if (transactionId != null) _data['server_transaction_id'] = transactionId;
      _write();
    } on FileSystemException {
      // A diagnostics file must never interrupt checkout.
    }
  }
}
