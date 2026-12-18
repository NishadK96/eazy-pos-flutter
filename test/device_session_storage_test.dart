import 'package:eazy_pos/features/auth/login_screen.dart' show canRepairSignIn;
import 'package:flutter/foundation.dart';
import 'package:eazy_pos/features/auth/device_session_storage.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('Build 91 device identity errors offer Android repair only', () {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(canRepairSignIn('DEVICE-IDENTITY-PLATFORM'), isTrue);
    expect(canRepairSignIn('DEVICE-IDENTITY-ANDROID-DECRYPT'), isTrue);
    expect(canRepairSignIn('AUTH-REQUEST-PLATFORM'), isFalse);
    expect(canRepairSignIn(null), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(canRepairSignIn('DEVICE-IDENTITY-PLATFORM'), isFalse);
  });

  test('sign-in repair rotates the identity and preserves the queue', () async {
    const queueKey = 'offline_pos_queue_v1';
    const queuedSales = '[{"client_transaction_id":"pending-sale"}]';
    SharedPreferences.setMockInitialValues({queueKey: queuedSales});
    const secureStorage = FlutterSecureStorage();
    final sessions = DeviceSessionStorage(storage: secureStorage);
    final original = await sessions.deviceHeaders();
    await sessions.saveSession('old', 'old-refresh-token');
    await secureStorage.write(key: 'unrelated_secret', value: 'keep-me');

    await sessions.replaceUnreadableIdentity();

    final replacement = await sessions.deviceHeaders();
    expect(
      replacement['X-Connector-Device-Id'],
      isNot(original['X-Connector-Device-Id']),
    );
    expect(
      replacement['X-Connector-Device-Secret'],
      isNot(original['X-Connector-Device-Secret']),
    );
    expect(await sessions.activeSessionId(), isNull);
    expect(await secureStorage.read(key: 'unrelated_secret'), 'keep-me');
    expect(
      (await SharedPreferences.getInstance()).getString(queueKey),
      queuedSales,
    );
  });

  test(
    'reset removes the complete saved device identity and every session',
    () async {
      const secureStorage = FlutterSecureStorage();
      final sessions = DeviceSessionStorage(storage: secureStorage);
      final oldHeaders = await sessions.deviceHeaders();
      await sessions.saveSession('first', 'refresh-one');
      await sessions.saveSession('second', 'refresh-two');
      await secureStorage.write(key: 'unrelated_secret', value: 'keep-me');

      await sessions.resetDevice();

      final remaining = await secureStorage.readAll();
      expect(remaining, {'unrelated_secret': 'keep-me'});
      expect(await sessions.activeSessionId(), isNull);

      final newHeaders = await sessions.deviceHeaders();
      expect(
        newHeaders['X-Connector-Device-Id'],
        isNot(oldHeaders['X-Connector-Device-Id']),
      );
      expect(
        newHeaders['X-Connector-Device-Secret'],
        isNot(oldHeaders['X-Connector-Device-Secret']),
      );
    },
  );
}
