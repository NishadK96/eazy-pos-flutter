import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'dart:async';
import 'package:flutter/services.dart';

class PrintDiagnostics {
  static const channel = MethodChannel('com.eazy.pos/print_diagnostics');

  // Correlate KOT and receipt within this session without exposing sale IDs.
  static final _random = Random.secure();
  static final _key = Hmac(sha256, List.generate(32, (_) => _random.nextInt(256)));
  static String tag(String id) =>
      'ticket=${_key.convert(utf8.encode(id)).toString().substring(0, 12)}';
  static const stages = [
    'payment selected',
    'checkout path=offline',
    'sequence start',
    'sequence complete',
    'queue write start',
    'queue durable',
    'sale saved offline',
    'offline checkout ready',
    'Send KOT tapped',
    'online order saved',
    'online printing returned',
    'KOT start',
    'KOT rendered',
    'KOT accepted',
    'KOT failed',
    'KOT unconfirmed',
    'SUNMI KOT scheduled',
    'background SUNMI KOT start',
    'provisional print started',
    'Anas logo cache hit',
    'Anas logo cache miss',
    'Anas logo clustered 203dpi',
    'QR start',
    'QR included',
    'QR unavailable',
    'receipt assets ready',
    'receipt text reused',
    'receipt layout ready',
    'receipt PDF save started',
    'receipt rendered',
    'sunmi PDF raster started',
    'sunmi service submission started',
    'sunmi service submission returned',
    'printer accepted receipt',
    'printing failed',
    'sale confirmed',
    'printer preparation started',
    'invoice PDF ready',
    'online KOT start',
    'KOT document ready',
    'USB submission',
    'USB accepted',
    'USB failed',
    'SUNMI submission',
    'SUNMI accepted',
    'SUNMI failed',
    'Bluetooth submission',
    'Bluetooth accepted',
    'Bluetooth failed',
  ];
  static String sanitize(String raw) {
    final parts = <String>[];
    if (raw.contains('offline KOT failed:')) return 'Offline KOT failed';
    final counters = RegExp(
      r'^(ticket=[a-f0-9]{12}|destinations=[0-9]{1,3} aliases_skipped=[0-9]{1,3}|receipt copy=[1-9]/[1-9]|receipt (start|accepted|failed|alias skipped))$',
    );
    final nativeSunmi = RegExp(
      r'^SUNMI native \d{1,9}ms (waiting for printer lock; bytes=\d{1,9}|'
      r'printer lock acquired|read printer state called|printer state=-?\d{1,9}|'
      r'(enter buffer|send RAW|cut) (called|returned)|commit buffer called|'
      r'commit buffer returned; awaiting print result|print confirmed|'
      r'command callback accepted=(true|false)|(exception|print result) callback code=-?\d{1,9}|'
      r'job failed: [A-Za-z0-9_]{1,60})$',
    );
    if (raw.contains('offline_qr_prepare ')) {
      return raw.contains('result=cached')
          ? 'QR seller cached'
          : raw.contains('phase2_location')
          ? 'QR Phase 2 location'
          : raw.contains('zatca_status_')
          ? 'QR status lookup failed'
          : 'QR preparation incomplete';
    }
    for (final part in raw.split(' | ')) {
      if (counters.hasMatch(part)) parts.add(part);
      final match = RegExp(r'^(\d{1,9})ms (.+)').firstMatch(part);
      if (match == null) continue;
      final stage = match[2]!;
      final ms = match[1];
      if (nativeSunmi.hasMatch(stage)) {
        parts.add(part);
        continue;
      }
      for (final label in stages) {
        if (stage == label ||
            stage.startsWith('$label ') ||
            stage.startsWith('$label;')) {
          parts.add('${ms}ms $label');
          break;
        }
      }
      if (stage.startsWith('sunmi raster page ')) {
        parts.add(
          '${ms}ms SUNMI page ${stage.contains("encoded") ? "encoded" : "ready"}',
        );
      }
      if (stage.startsWith('phase1_qr_reason=')) {
        const reasons = [
          'phase2_location',
          'seller_identity_not_prepared',
          'seller_vat_mismatch',
          'sale_not_final',
          'business_customer',
          'location_missing',
          'invalid_seller_identity_or_sale_totals',
        ];
        for (final r in reasons) {
          if (stage == 'phase1_qr_reason=$r') parts.add('QR: $r');
        }
      }
    }
    final total = RegExp(
      r'offline KOT accepted total=(\d{1,9})ms',
    ).firstMatch(raw);
    if (total != null) parts.add('${total[1]}ms KOT accepted');
    return parts.join(' | ');
  }

  static void record(String raw) {
    final entry = sanitize(raw);
    if (entry.isEmpty) return;
    unawaited(
      channel
          .invokeMethod<void>(
            'append',
            '${DateTime.now().toIso8601String()}  $entry',
          )
          .catchError((Object _) {}),
    );
  }
}
