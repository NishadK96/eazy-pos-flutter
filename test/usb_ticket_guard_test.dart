import 'dart:async';
import 'package:eazy_pos/features/kitchen/presentation/usb_ticket_guard.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = ['70', '74', '77321', '3', '42'];
  var writes = 0;
  Future<void> send({
    bool? confirm,
    bool failed = false,
    bool interrupt = false,
    Completer<void>? gate,
    List<String> key = id,
  }) => UsbTicketGuard.send(
    key,
    needsCheck: failed,
    confirm: confirm == null ? null : () async => confirm,
    submit: (reserve) async {
      await reserve();
      writes++;
      if (interrupt) throw StateError('USB interrupted');
      if (gate != null) await gate.future;
    },
  );
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    writes = 0;
  });
  test('no automatic resend after uncertain delivery', () async {
    await expectLater(send(interrupt: true), throwsStateError);
    await expectLater(send(), throwsStateError);
    await expectLater(send(confirm: false), throwsStateError);
    expect(writes, 1);
    await send(confirm: true);
    expect(writes, 2);
    await expectLater(send(), throwsStateError);
  });
  test(
    'concurrent requests and stale pending status cannot duplicate a job',
    () async {
      final gate = Completer<void>();
      final first = send(gate: gate);
      await expectLater(send(confirm: true), throwsStateError);
      gate.complete();
      await first;
      await expectLater(send(), throwsStateError);
      await send(key: [...id, 'other']);
      expect(writes, 2);
    },
  );
  test('legacy failed job requires operator confirmation', () async {
    await expectLater(send(failed: true), throwsStateError);
    expect(writes, 0);
    await send(failed: true, confirm: true);
    expect(writes, 1);
  });
}
