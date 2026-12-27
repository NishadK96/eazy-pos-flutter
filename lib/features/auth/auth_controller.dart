import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import '../../apis/api.dart';
import '../../core/network/api_provider.dart';
import 'device_session_storage.dart';
import 'offline_credential_storage.dart';
import 'remembered_login_storage.dart';
import '../offline_pos/data/offline_pos_storage.dart';

final authControllerProvider = AsyncNotifierProvider<AuthController, String?>(
  AuthController.new,
);

// A successful token renewal can happen inside a status request. Watching the
// raw token there would restart the same request while it is still running.
final posSessionIdentityProvider = Provider((ref) {
  final auth = ref.watch(authControllerProvider);
  final controller = ref.read(authControllerProvider.notifier);
  final token = auth.asData?.value;
  return (
    revision: controller.sessionRevision,
    business: controller.activeProfile?.businessId,
    user: controller.activeProfile?.id,
    ready: auth.hasValue,
    signedIn: token != null && token.isNotEmpty,
    offline: token == 'offline-local-session',
  );
});

class AuthController extends AsyncNotifier<String?> {
  final DeviceSessionStorage _sessions = DeviceSessionStorage();
  final OfflineCredentialStorage _offlineCredentials =
      OfflineCredentialStorage();
  final RememberedLoginStorage _rememberedLogin = RememberedLoginStorage();
  String? _webCsrfToken;
  Future<void>? _webBootstrapInFlight;
  Future<String>? _refreshInFlight;
  String? _activeSessionId;
  int _sessionRevision = 0;

  SavedAccountProfile? _profile;
  SavedAccountProfile? get activeProfile => _profile;

  int get sessionRevision => _sessionRevision;

  Future<String?> catalogSessionId() async =>
      kIsWeb ? _activeSessionId : await _sessions.activeSessionId();

  @override
  Future<String?> build() async {
    ref.read(apiProvider).setAccessTokenRefresher(refreshAccessToken);
    if (kIsWeb) {
      try {
        await _bootstrapWeb();
        final accounts = await ref.read(apiProvider).webSavedSessions();
        final resumable = accounts.where((account) => !account.expired);
        if (resumable.isEmpty) return null;
        final session = await ref
            .read(apiProvider)
            .activateWebSession(resumable.first.sessionId, _webCsrfToken!);
        _activeSessionId = session.sessionId;
        _profile = session.profile;
        return session.accessToken;
      } catch (_) {
        return null;
      }
    }
    final id = await _sessions.activeSessionId();
    if (id == null) return null;
    final refresh = await _sessions.refreshToken(id);
    if (refresh == null) return null;
    try {
      final result = await ref
          .read(apiProvider)
          .activateSession(id, refresh, await _sessions.deviceHeaders());
      await _sessions.saveSession(result.sessionId, result.refreshToken!);
      _profile = result.profile;
      return result.accessToken;
    } catch (_) {
      return null;
    }
  }

  Future<LoginResult> login(
    String username,
    String password, {
    required bool remember,
  }) async {
    state = const AsyncLoading();
    var stage = kIsWeb ? 'WEB-AUTH' : 'DEVICE-IDENTITY';
    try {
      final SessionLoginResult session;
      if (kIsWeb) {
        session = await _webLogin(username, password);
        _activeSessionId = session.sessionId;
      } else {
        final headers = await _sessions.deviceHeaders();
        stage = 'AUTH-REQUEST';
        session = await ref
            .read(apiProvider)
            .sessionLogin(username, password, headers);
        stage = 'SESSION-SAVE';
        await _sessions.saveSession(session.sessionId, session.refreshToken!);
      }
      stage = 'REMEMBERED-LOGIN';
      if (remember) {
        await _offlineCredentials.save(username, password);
        await _rememberedLogin.save(username, password);
      } else {
        await _offlineCredentials.clear();
        await _rememberedLogin.clear();
      }
      _sessionRevision++;
      final prepared = await OfflinePosStorage().preparedContext();
      if (prepared != null &&
          (prepared.businessId != session.profile.businessId ||
              prepared.userId != session.profile.id)) {
        await OfflinePosStorage().disableOfflineResume();
      }
      _profile = session.profile;
      state = AsyncData(session.accessToken);
      return LoginResult.success(session.accessToken);
    } on ApiException catch (error) {
      if (error.statusCode == null || error.statusCode! >= 500) {
        final offline = await _tryOfflineLogin(username, password);
        if (offline != null) return offline;
      }
      state = const AsyncData(null);
      return LoginResult.failure(
        error.statusCode == 400 || error.statusCode == 401
            ? LoginFailure.invalidCredentials
            : LoginFailure.server,
        message: error.message,
        diagnosticCode: error.statusCode == null
            ? '$stage-API'
            : '$stage-HTTP-${error.statusCode}',
      );
    } catch (failure) {
      final offline = await _tryOfflineLogin(username, password);
      if (offline != null) return offline;
      state = const AsyncData(null);
      return LoginResult.failure(
        LoginFailure.network,
        diagnosticCode: '$stage-${_safeFailureKind(failure, stage: stage)}',
      );
    }
  }

  Future<LoginResult?> _tryOfflineLogin(
    String username,
    String password,
  ) async {
    try {
      return await _offlineLogin(username, password);
    } catch (_) {
      // A local fallback error must not conceal the original login stage.
      return null;
    }
  }

  // Only fixed categories are shown to support. Exception messages can contain
  // URLs, credentials, device secrets, or other customer information.
  String _safeFailureKind(Object failure, {String? stage}) {
    if (failure is TimeoutException) return 'TIMEOUT';
    if (failure is PlatformException) {
      if (stage == 'DEVICE-IDENTITY' &&
          defaultTargetPlatform == TargetPlatform.android &&
          failure.code == 'Exception encountered') {
        final operation = failure.message;
        final details = failure.details;
        if (operation == 'read' &&
            details is String &&
            (details.contains('AEADBadTagException') ||
                details.contains('BadPaddingException')) &&
            details.contains('decodeRawValue')) {
          return 'ANDROID-DECRYPT';
        }
        if (operation == 'read') return 'ANDROID-READ';
        if (operation == 'write') return 'ANDROID-WRITE';
      }
      return 'PLATFORM';
    }
    if (failure.runtimeType.toString() == '_ClientSocketException') {
      return 'SOCKET';
    }
    if (failure is http.ClientException) return 'HTTP-CLIENT';
    return switch (failure.runtimeType.toString()) {
      'HandshakeException' => _safeTlsFailureKind(failure),
      'SocketException' => 'SOCKET',
      'FormatException' => 'RESPONSE-FORMAT',
      _ => 'UNEXPECTED',
    };
  }

  String _safeTlsFailureKind(Object failure) {
    final detail = failure.toString().toUpperCase();
    // Return only fixed labels. Never expose the original exception text.
    if (detail.contains('HOSTNAME_MISMATCH') ||
        detail.contains('HOSTNAME MISMATCH')) {
      return 'TLS-HOSTNAME';
    }
    if (detail.contains('CERTIFICATE HAS EXPIRED') ||
        detail.contains('CERTIFICATE_EXPIRED') ||
        detail.contains('CERTIFICATE IS NOT YET VALID')) {
      return 'TLS-CERT-DATE';
    }
    if (detail.contains('UNABLE TO GET LOCAL ISSUER') ||
        detail.contains('UNABLE TO VERIFY THE FIRST CERTIFICATE') ||
        detail.contains('SELF-SIGNED CERTIFICATE')) {
      return 'TLS-CERT-TRUST';
    }
    if (detail.contains('CERTIFICATE_VERIFY_FAILED')) return 'TLS-CERT-VERIFY';
    if (detail.contains('PROTOCOL_VERSION') ||
        detail.contains('WRONG_VERSION_NUMBER') ||
        detail.contains('UNSUPPORTED_PROTOCOL')) {
      return 'TLS-PROTOCOL';
    }
    if (detail.contains('HANDSHAKE_FAILURE')) return 'TLS-PEER-ALERT';
    if (detail.contains('UNEXPECTED_EOF') ||
        detail.contains('CONNECTION RESET') ||
        detail.contains('CONNECTION TERMINATED')) {
      return 'TLS-CONNECTION-CLOSED';
    }
    return 'TLS-OTHER';
  }

  Future<void> resolveActiveProfile() async {
    if (activeProfile != null ||
        state.asData?.value == null ||
        state.asData?.value == 'offline-local-session')
      return;
    final revision = sessionRevision;
    final accounts = await savedAccounts();
    if (ref.mounted &&
        revision == sessionRevision &&
        state.asData?.value != null) {
      _profile = accounts
          .where((a) => a.active && !a.expired)
          .firstOrNull
          ?.profile;
    }
  }

  Future<List<SavedAccountSession>> savedAccounts() async {
    final String? activeId;
    final List<SavedAccountSession> accounts;
    if (kIsWeb) {
      await _bootstrapWeb();
      activeId = _activeSessionId;
      accounts = await ref.read(apiProvider).webSavedSessions();
    } else {
      activeId = await _sessions.activeSessionId();
      accounts = await ref
          .read(apiProvider)
          .savedSessions(await _sessions.deviceHeaders());
    }
    return accounts
        .map(
          (account) => account.copyWith(active: account.sessionId == activeId),
        )
        .toList(growable: false);
  }

  Future<void> switchAccount(String sessionId) async {
    final SessionLoginResult result;
    if (kIsWeb) {
      await _bootstrapWeb();
      result = await ref
          .read(apiProvider)
          .activateWebSession(sessionId, _webCsrfToken!);
      _activeSessionId = result.sessionId;
    } else {
      final refresh = await _sessions.refreshToken(sessionId);
      if (refresh == null) {
        throw const ApiException('Please sign in to this account again.');
      }
      result = await ref
          .read(apiProvider)
          .activateSession(sessionId, refresh, await _sessions.deviceHeaders());
      await _sessions.saveSession(result.sessionId, result.refreshToken!);
    }
    await OfflinePosStorage().disableOfflineResume();
    _sessionRevision++;
    _profile = result.profile;
    state = AsyncData(result.accessToken);
  }

  Future<String> refreshAccessToken() {
    final pending = _refreshInFlight;
    if (pending != null) return pending;

    final operation = _refreshAccessToken();
    _refreshInFlight = operation;
    return operation.whenComplete(() {
      if (identical(_refreshInFlight, operation)) {
        _refreshInFlight = null;
      }
    });
  }

  Future<String> _refreshAccessToken() async {
    final SessionLoginResult result;
    if (kIsWeb) {
      await _bootstrapWeb();
      var sessionId = _activeSessionId;
      if (sessionId == null) {
        final accounts = await ref.read(apiProvider).webSavedSessions();
        final resumable = accounts.where((account) => !account.expired);
        if (resumable.isEmpty) {
          throw const ApiException('Your saved session has expired.');
        }
        sessionId = resumable.first.sessionId;
      }
      result = await ref
          .read(apiProvider)
          .activateWebSession(sessionId, _webCsrfToken!);
      _activeSessionId = result.sessionId;
    } else {
      final sessionId = await _sessions.activeSessionId();
      final refresh = sessionId == null
          ? null
          : await _sessions.refreshToken(sessionId);
      if (sessionId == null || refresh == null) {
        throw const ApiException('Your saved session has expired.');
      }
      result = await ref
          .read(apiProvider)
          .activateSession(sessionId, refresh, await _sessions.deviceHeaders());
      await _sessions.saveSession(result.sessionId, result.refreshToken!);
    }
    _profile = result.profile;
    state = AsyncData(result.accessToken);
    return result.accessToken;
  }

  Future<void> removeAccount(String sessionId) async {
    if (kIsWeb) {
      await _bootstrapWeb();
      await ref.read(apiProvider).removeWebSession(sessionId, _webCsrfToken!);
      if (_activeSessionId == sessionId) _activeSessionId = null;
    } else {
      await ref
          .read(apiProvider)
          .removeSession(sessionId, await _sessions.deviceHeaders());
      await _sessions.removeSession(sessionId);
    }
  }

  Future<bool?> repairAndroidSignInIdentity({
    required Future<bool> Function() confirmRebuild,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('Sign-in repair is available on Android only.');
    }
    try {
      await _sessions.replaceUnreadableIdentity();
      return false;
    } on PlatformException {
      if (!await confirmRebuild()) return null;
      await const MethodChannel(
        'eazy_pos/sign_in_recovery',
      ).invokeMethod<void>('rebuildSecureStorage');
      return true;
    }
  }

  Future<void> resetSavedDevice() async {
    _profile = null;
    await OfflinePosStorage().disableOfflineResume();
    await _offlineCredentials.clear();
    await _rememberedLogin.clear();
    if (kIsWeb) {
      await _bootstrapWeb();
      await ref.read(apiProvider).logoutWebDevice(_webCsrfToken!);
      _activeSessionId = null;
      _webCsrfToken = null;
    } else {
      // Reset the native identity locally before contacting the server. The
      // user must be able to move this installation to another business even
      // when the old device session is unreachable or already invalid.
      final headers = await _sessions.deviceHeaders();
      await _sessions.resetDevice();
      unawaited(_revokeNativeDevice(headers));
    }
    state = const AsyncData(null);
  }

  Future<void> _revokeNativeDevice(Map<String, String> headers) async {
    try {
      await ref.read(apiProvider).logoutDevice(headers);
    } catch (_) {
      // The local identity has already been removed. Server cleanup is best
      // effort so an unavailable old session cannot trap the user at login.
    }
  }

  Future<void> logout() async {
    _profile = null;
    await OfflinePosStorage().disableOfflineResume();
    await _offlineCredentials.clear();
    if (kIsWeb) {
      final token = state.asData?.value;
      if (token != null) {
        try {
          await _bootstrapWeb();
          await ref.read(apiProvider).logoutWebSession(token, _webCsrfToken!);
        } catch (_) {
          // Signing out locally must still work when the server is unreachable.
        }
      }
      _activeSessionId = null;
    } else {
      await _sessions.clearActiveSession();
    }
    state = const AsyncData(null);
  }

  Future<LoginResult?> _offlineLogin(String username, String password) async {
    if (!await OfflinePosStorage().canResumeOffline()) return null;
    final result = await _offlineCredentials.verify(username, password);
    switch (result) {
      case OfflineCredentialResult.success:
        const token = 'offline-local-session';
        state = const AsyncData(token);
        return LoginResult.success(token);
      case OfflineCredentialResult.mismatch:
        state = const AsyncData(null);
        return const LoginResult.failure(LoginFailure.invalidCredentials);
      case OfflineCredentialResult.expired:
        state = const AsyncData(null);
        return const LoginResult.failure(
          LoginFailure.server,
          message:
              'Offline access has expired. Connect to the server to sign in again.',
        );
      case OfflineCredentialResult.unavailable:
        return null;
    }
  }

  Future<SessionLoginResult> _webLogin(String username, String password) async {
    await _bootstrapWeb();
    try {
      return await ref
          .read(apiProvider)
          .webSessionLogin(username, password, _webCsrfToken!);
    } on ApiException catch (error) {
      final csrfMismatch =
          error.statusCode == 419 ||
          error.message.toLowerCase().contains('csrf token mismatch');
      if (!csrfMismatch) rethrow;

      await _bootstrapWeb(force: true);
      return ref
          .read(apiProvider)
          .webSessionLogin(username, password, _webCsrfToken!);
    }
  }

  Future<void> _bootstrapWeb({bool force = false}) async {
    if (force) _webCsrfToken = null;
    if (_webCsrfToken != null) return;

    final pending = _webBootstrapInFlight;
    if (pending != null) return pending;

    final operation = _loadWebBootstrap();
    _webBootstrapInFlight = operation;
    try {
      await operation;
    } finally {
      if (identical(_webBootstrapInFlight, operation)) {
        _webBootstrapInFlight = null;
      }
    }
  }

  Future<void> _loadWebBootstrap() async {
    final bootstrap = await ref.read(apiProvider).webAuthBootstrap();
    _webCsrfToken = bootstrap.csrfToken;
  }
}
