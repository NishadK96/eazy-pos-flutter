import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/core/network/api_provider.dart';
import 'package:eazy_pos/features/auth/auth_controller.dart';
import 'package:eazy_pos/features/cash_register/domain/cash_register_entities.dart';
import 'package:eazy_pos/features/cash_register/presentation/cash_register_controller.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Auth extends AuthController {
  int revision = 1;
  @override
  int get sessionRevision => revision;
  @override
  Future<String?> build() async => 'first';
  void rotate(String token) => state = AsyncData(token);
}

class _Api extends Api {
  final accessTokens = <String>[];
  final registerTokens = <String>[];
  @override
  Future<ConnectorAccess> connectorAccess(String token) async {
    accessTokens.add(token);
    return const ConnectorAccess(isAdmin: true, permissions: {});
  }

  @override
  Future<CashRegister?> currentCashRegister(String token) async {
    registerTokens.add(token);
    return null;
  }
}

void main() {
  test(
    'renewing the same session does not restart POS access and register loads',
    () async {
      final auth = _Auth();
      final api = _Api();
      final container = ProviderContainer(
        overrides: [
          authControllerProvider.overrideWith(() => auth),
          apiProvider.overrideWithValue(api),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authControllerProvider.future);
      final register = cashRegisterControllerProvider;
      await container.read(register.future);
      for (var i = 0; i < 5; i++) {
        auth.rotate('rotation-$i');
        await container.pump();
        await container.read(register.future);
      }
      expect(api.accessTokens, ['first']);
      expect(api.registerTokens, ['first']);
      auth.revision++;
      auth.rotate('next-account');
      await container.pump();
      await container.read(register.future);
      expect(api.accessTokens, ['first', 'next-account']);
      expect(api.registerTokens, ['first', 'next-account']);
    },
  );
}
