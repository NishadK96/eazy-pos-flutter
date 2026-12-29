import 'dart:async';
import 'catalog_download.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import '../api_end_points.dart';
import '../config.dart';
import '../shared/models/entities.dart';
import '../features/cash_register/domain/cash_register_entities.dart';
import '../features/purchases/domain/purchase_entities.dart';
import '../features/zatca/domain/zatca_entities.dart';
import '../features/invoice_layouts/domain/invoice_layout_entities.dart';
import '../features/kitchen/domain/kitchen_entities.dart';
import '../features/app_update/domain/app_update_info.dart';
import '../features/vouchers/domain/voucher_entities.dart';
import '../features/backend/domain/backend_repository.dart'
    show
        CustomerAdvance,
        CustomerAdvancePage,
        QuotationAdvanceDraft,
        QuotationAdvanceMethod;
import 'http_client_factory.dart';
import 'checkout_capture_stub.dart'
    if (dart.library.io) 'checkout_capture_io.dart';

enum LoginFailure { invalidCredentials, network, server }

class _RefreshingClient extends http.BaseClient {
  _RefreshingClient(this._inner, {http.Client Function()? clientFactory})
    : _clientFactory = clientFactory;

  http.Client _inner;
  final http.Client Function()? _clientFactory;
  Future<String> Function()? accessTokenRefresher;

  void resetTransport() {
    final factory = _clientFactory;
    if (factory == null) return;
    final previous = _inner;
    _inner = factory();
    previous.close();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final retry = _copyRequest(request);
    final response = await _inner.send(request);
    final refresh = accessTokenRefresher;
    final authorization = request.headers['Authorization'];
    if (response.statusCode != 401 ||
        refresh == null ||
        authorization == null ||
        !authorization.startsWith('Bearer ') ||
        retry == null) {
      return response;
    }

    // Refresh failures deliberately leave the original 401 response intact so
    // existing authentication handling can sign the user out normally.
    final String accessToken;
    try {
      accessToken = await refresh();
    } catch (_) {
      return response;
    }
    await response.stream.drain<void>();
    retry.headers['Authorization'] = 'Bearer $accessToken';
    return _inner.send(retry);
  }

  http.Request? _copyRequest(http.BaseRequest request) {
    if (request is! http.Request) return null;
    return http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
  }

  @override
  void close() => _inner.close();
}

class LoginResult {
  const LoginResult.success(this.accessToken)
    : failure = null,
      message = null,
      diagnosticCode = null;

  const LoginResult.failure(this.failure, {this.message, this.diagnosticCode})
    : accessToken = null;

  final String? accessToken;
  final LoginFailure? failure;
  final String? message;
  final String? diagnosticCode;
  bool get isSuccess => accessToken != null;
}

class SavedAccountProfile {
  const SavedAccountProfile({
    required this.id,
    required this.username,
    required this.name,
    required this.businessId,
  });
  final String id;
  final String username;
  final String name;
  final String businessId;
  factory SavedAccountProfile.fromJson(Map<String, dynamic> json) =>
      SavedAccountProfile(
        id: json['id']?.toString() ?? '',
        username: json['username']?.toString() ?? '',
        name: json['name']?.toString() ?? json['username']?.toString() ?? '',
        businessId: json['business_id']?.toString() ?? '',
      );
}

class SavedAccountSession {
  const SavedAccountSession({
    required this.sessionId,
    required this.profile,
    required this.active,
    required this.expired,
  });
  final String sessionId;
  final SavedAccountProfile profile;
  final bool active;
  final bool expired;
  SavedAccountSession copyWith({bool? active}) => SavedAccountSession(
    sessionId: sessionId,
    profile: profile,
    active: active ?? this.active,
    expired: expired,
  );
  factory SavedAccountSession.fromJson(Map<String, dynamic> json) =>
      SavedAccountSession(
        sessionId: json['session_id']?.toString() ?? '',
        profile: SavedAccountProfile.fromJson(
          Map<String, dynamic>.from(json['profile'] as Map? ?? const {}),
        ),
        active: json['active'] == true,
        expired:
            json['expired'] == true ||
            json['signed_out'] == true ||
            (json['status'] != null && json['status'] != 'active'),
      );
}

class SessionLoginResult {
  const SessionLoginResult({
    required this.sessionId,
    required this.profile,
    required this.accessToken,
    this.refreshToken,
  });
  final String sessionId;
  final SavedAccountProfile profile;
  final String accessToken;
  final String? refreshToken;
}

class WebAuthBootstrap {
  const WebAuthBootstrap({required this.csrfToken});
  final String csrfToken;
}

class Api {
  Api({
    http.Client? client,
    http.Client Function()? clientFactory,
    String? loginUrl,
    Duration authRequestTimeout = const Duration(seconds: 20),
    Duration authRetryTimeout = const Duration(seconds: 30),
    Duration authRetryDelay = const Duration(milliseconds: 600),
  }) : assert(client == null || clientFactory == null),
       _client = _RefreshingClient(
         client ?? clientFactory?.call() ?? createHttpClient(),
         clientFactory: clientFactory,
       ),
       _loginUrl = loginUrl ?? ApiEndPoints.loginUrl,
       _authRequestTimeout = authRequestTimeout,
       _authRetryTimeout = authRetryTimeout,
       _authRetryDelay = authRetryDelay;
  final _RefreshingClient _client;
  final String _loginUrl;
  final Duration _authRequestTimeout;
  final Duration _authRetryTimeout;
  final Duration _authRetryDelay;

  void setAccessTokenRefresher(Future<String> Function() refresh) {
    _client.accessTokenRefresher = refresh;
  }

  Future<AppUpdateInfo> windowsAppUpdate({
    required String accessToken,
    required String currentVersion,
    String channel = 'stable',
  }) async {
    final uri = Uri.parse(ApiEndPoints.windowsAppUpdateUrl).replace(
      queryParameters: {'current_version': currentVersion, 'channel': channel},
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'Windows app update');
    final data = payload['data'];
    if (data is! Map) {
      throw const ApiException('The update server returned invalid data.');
    }
    return AppUpdateInfo.fromJson(Map<String, dynamic>.from(data));
  }

  /// Checks the signed Windows release feed before a user has authenticated.
  ///
  /// The endpoint must expose release metadata only. The installer is still
  /// protected by its published size and SHA-256 verification in the updater.
  Future<AppUpdateInfo> publicWindowsAppUpdate({
    required String currentVersion,
    String channel = 'stable',
  }) async {
    final uri = Uri.parse(ApiEndPoints.windowsAppUpdateUrl).replace(
      queryParameters: {'current_version': currentVersion, 'channel': channel},
    );
    final response = await _client
        .get(uri, headers: const {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'Windows app update');
    final data = payload['data'];
    if (data is! Map) {
      throw const ApiException('The update server returned invalid data.');
    }
    return AppUpdateInfo.fromJson(Map<String, dynamic>.from(data));
  }

  Future<LoginResult> login(String username, String password) async {
    try {
      final response = await _client
          .post(
            Uri.parse(_loginUrl),
            headers: const {
              'Accept': 'application/json',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'username': username, 'password': password}),
          )
          .timeout(const Duration(seconds: 20));

      final json = _decode(response.body);
      final token = json['access_token']?.toString();
      if (response.statusCode == 200 && token != null && token.isNotEmpty) {
        return LoginResult.success(token);
      }
      if (response.statusCode == 401 ||
          (response.statusCode == 400 && json['error'] == 'invalid_grant')) {
        return LoginResult.failure(
          LoginFailure.invalidCredentials,
          message: _message(json),
        );
      }
      return LoginResult.failure(LoginFailure.server, message: _message(json));
    } catch (_) {
      return const LoginResult.failure(LoginFailure.network);
    }
  }

  Future<SessionLoginResult> sessionLogin(
    String username,
    String password,
    Map<String, String> deviceHeaders,
  ) async {
    const attempts = 2;
    Object? lastFailure;
    StackTrace? lastStackTrace;
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        final response = await _client
            .post(
              Uri.parse(ApiEndPoints.authLoginUrl),
              headers: {
                ...deviceHeaders,
                'Accept': 'application/json',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({'username': username, 'password': password}),
            )
            .timeout(attempt == 0 ? _authRequestTimeout : _authRetryTimeout);
        return _sessionResult(_requireObject(response, 'saved account login'));
      } catch (error, stackTrace) {
        final transient = _isTransientAuthFailure(error);
        if (transient) _client.resetTransport();
        if (!transient || attempt + 1 >= attempts) {
          rethrow;
        }
        lastFailure = error;
        lastStackTrace = stackTrace;
        await Future<void>.delayed(_authRetryDelay);
      }
    }
    Error.throwWithStackTrace(lastFailure!, lastStackTrace!);
  }

  bool _isTransientAuthFailure(Object error) {
    if (error is TimeoutException || error is http.ClientException) return true;
    return switch (error.runtimeType.toString()) {
      'SocketException' ||
      '_ClientSocketException' ||
      'HandshakeException' => true,
      _ => false,
    };
  }

  Future<List<SavedAccountSession>> savedSessions(
    Map<String, String> deviceHeaders,
  ) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.authSessionsUrl),
          headers: {...deviceHeaders, 'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'saved accounts');
    final data = payload['data'] as List? ?? const [];
    return data
        .whereType<Map>()
        .map(
          (item) =>
              SavedAccountSession.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList();
  }

  Future<SessionLoginResult> activateSession(
    String sessionId,
    String refreshToken,
    Map<String, String> deviceHeaders,
  ) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.authSessionActivateUrl(sessionId)),
          headers: {
            ...deviceHeaders,
            'Accept': 'application/json',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'refresh_token': refreshToken}),
        )
        .timeout(const Duration(seconds: 20));
    return _sessionResult(_requireObject(response, 'account switch'));
  }

  Future<void> removeSession(
    String sessionId,
    Map<String, String> deviceHeaders,
  ) async {
    final response = await _client
        .delete(
          Uri.parse(ApiEndPoints.authSessionUrl(sessionId)),
          headers: {...deviceHeaders, 'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'remove saved account');
  }

  Future<void> logoutDevice(Map<String, String> deviceHeaders) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.authLogoutDeviceUrl),
          headers: {...deviceHeaders, 'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'reset saved accounts');
  }

  Future<WebAuthBootstrap> webAuthBootstrap() async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.webAuthBootstrapUrl),
          headers: const {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'web authentication bootstrap');
    final csrfToken = payload['csrf_token']?.toString() ?? '';
    if (csrfToken.isEmpty) {
      throw const ApiException('Invalid web authentication bootstrap.');
    }
    return WebAuthBootstrap(csrfToken: csrfToken);
  }

  Future<SessionLoginResult> webSessionLogin(
    String username,
    String password,
    String csrfToken,
  ) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.webAuthLoginUrl),
          headers: _webAuthHeaders(csrfToken, json: true),
          body: jsonEncode({'username': username, 'password': password}),
        )
        .timeout(const Duration(seconds: 20));
    return _webSessionResult(_requireObject(response, 'web account login'));
  }

  Future<List<SavedAccountSession>> webSavedSessions() async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.webAuthSessionsUrl),
          headers: const {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'saved web accounts');
    final data = payload['data'] as List? ?? const [];
    return data
        .whereType<Map>()
        .map(
          (item) =>
              SavedAccountSession.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList(growable: false);
  }

  Future<SessionLoginResult> activateWebSession(
    String sessionId,
    String csrfToken,
  ) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.webAuthSessionActivateUrl(sessionId)),
          headers: _webAuthHeaders(csrfToken),
        )
        .timeout(const Duration(seconds: 20));
    return _webSessionResult(_requireObject(response, 'web account switch'));
  }

  Future<void> removeWebSession(String sessionId, String csrfToken) async {
    final response = await _client
        .delete(
          Uri.parse(ApiEndPoints.webAuthSessionUrl(sessionId)),
          headers: _webAuthHeaders(csrfToken),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'remove saved web account');
  }

  Future<void> logoutWebSession(String accessToken, String csrfToken) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.webAuthLogoutUrl),
          headers: {
            ..._webAuthHeaders(csrfToken),
            'Authorization': 'Bearer $accessToken',
          },
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'web logout');
  }

  Future<void> logoutWebDevice(String csrfToken) async {
    try {
      await _logoutWebDevice(csrfToken);
    } on ApiException catch (error) {
      if (error.statusCode != 419 &&
          !error.message.toLowerCase().contains('csrf token mismatch')) {
        rethrow;
      }
      // A failed login may leave the form open past the Laravel session's
      // lifetime. Refresh the cookie/token pair before retrying this action.
      final bootstrap = await webAuthBootstrap();
      await _logoutWebDevice(bootstrap.csrfToken);
    }
  }

  Future<void> _logoutWebDevice(String csrfToken) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.webAuthLogoutDeviceUrl),
          headers: _webAuthHeaders(csrfToken),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'reset saved web accounts');
  }

  Map<String, String> _webAuthHeaders(String csrfToken, {bool json = false}) =>
      {
        'Accept': 'application/json',
        'X-CSRF-TOKEN': csrfToken,
        if (json) 'Content-Type': 'application/json',
      };

  SessionLoginResult _sessionResult(Map<String, dynamic> json) {
    final data = json['data'] is Map
        ? Map<String, dynamic>.from(json['data'] as Map)
        : json;
    final token = data['access_token']?.toString() ?? '';
    final refresh = data['refresh_token']?.toString() ?? '';
    final id = data['session_id']?.toString() ?? '';
    if (token.isEmpty || refresh.isEmpty || id.isEmpty) {
      throw const ApiException('Invalid account session response.');
    }
    return SessionLoginResult(
      sessionId: id,
      profile: SavedAccountProfile.fromJson(
        Map<String, dynamic>.from(data['profile'] as Map? ?? const {}),
      ),
      accessToken: token,
      refreshToken: refresh,
    );
  }

  SessionLoginResult _webSessionResult(Map<String, dynamic> json) {
    final data = json['data'] is Map
        ? Map<String, dynamic>.from(json['data'] as Map)
        : json;
    final token = data['access_token']?.toString() ?? '';
    final id = data['session_id']?.toString() ?? '';
    if (token.isEmpty || id.isEmpty) {
      throw const ApiException('Invalid web account session response.');
    }
    return SessionLoginResult(
      sessionId: id,
      profile: SavedAccountProfile.fromJson(
        Map<String, dynamic>.from(data['profile'] as Map? ?? const {}),
      ),
      accessToken: token,
    );
  }

  Future<CashRegister?> currentCashRegister(String accessToken) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.cashRegisterCurrentUrl),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 404) return null;
    final payload = _requireObject(response, 'current cash register');
    final data = _map(payload['data']);
    return data.isEmpty ? null : CashRegister.fromJson(data);
  }

  Future<CashRegister> openCashRegister(
    String accessToken,
    String locationId,
    double initialCash,
  ) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.cashRegisterOpenUrl),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'location_id': int.tryParse(locationId) ?? locationId,
            'initial_cash': initialCash,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'cash register');
    return CashRegister.fromJson(_map(payload['data']));
  }

  Future<void> cashRegisterCashIn(
    String accessToken,
    String registerId,
    double amount,
  ) => _cashRegisterMovement(accessToken, registerId, amount, cashIn: true);

  Future<void> cashRegisterCashOut(
    String accessToken,
    String registerId,
    double amount,
  ) => _cashRegisterMovement(accessToken, registerId, amount, cashIn: false);

  Future<void> _cashRegisterMovement(
    String accessToken,
    String registerId,
    double amount, {
    required bool cashIn,
  }) async {
    final response = await _client
        .post(
          Uri.parse(
            cashIn
                ? ApiEndPoints.cashRegisterCashInUrl(registerId)
                : ApiEndPoints.cashRegisterCashOutUrl(registerId),
          ),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({'amount': amount}),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, cashIn ? 'cash in' : 'cash out');
  }

  Future<({List<CashRegister> registers, int lastPage})> cashRegisterHistory(
    String token,
    int page,
  ) async {
    final uri = Uri.parse(ApiEndPoints.cashRegisterUrl).replace(
      queryParameters: {'status': 'close', 'page': '$page', 'per_page': '20'},
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(token))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'cash register history');
    final data = payload['data'];
    if (data is! List)
      throw const ApiException('Invalid cash register history.');
    return (
      registers: data
          .whereType<Map<String, dynamic>>()
          .map(CashRegister.fromJson)
          .toList(),
      lastPage:
          int.tryParse(_map(payload['meta'])['last_page']?.toString() ?? '') ??
          1,
    );
  }

  Future<CashRegisterSummary> cashRegisterSummary(
    String accessToken,
    String registerId,
  ) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.cashRegisterSummaryUrl(registerId)),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'cash register summary');
    return CashRegisterSummary.fromJson(_map(payload['data']));
  }

  Future<CashRegisterSummary> closeCashRegister(
    String accessToken,
    String registerId,
    Map<String, dynamic> closePayload,
  ) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.cashRegisterCloseUrl(registerId)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode(closePayload),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'cash register reconciliation');
    return CashRegisterSummary.fromJson(_map(payload['summary']));
  }

  Future<List<Map<String, dynamic>>> productCatalogRows(
    String accessToken, {
    CatalogDownload? download,
  }) => _getAllPages(
    Uri.parse(ApiEndPoints.productsUrl),
    accessToken,
    'products',
    startupCatalog: true,
    download: download,
  );

  List<Product> decodeCatalogProducts(List<Map<String, dynamic>> rows) =>
      rows.map(_productFromJson).toList(growable: false);

  Future<List<Product>> products(String accessToken) async =>
      decodeCatalogProducts(await productCatalogRows(accessToken));

  Future<List<Product>> searchProducts(
    String token, {
    String query = '',
    int page = 1,
    bool skuOnly = false,
  }) async => decodeCatalogProducts(
    await _getDataList(
      Uri.parse(ApiEndPoints.productsUrl).replace(
        queryParameters: {
          'page': '$page',
          'per_page': '25',
          if (query.isNotEmpty && !skuOnly) 'name': query,
          if (query.isNotEmpty) 'sku': query,
        },
      ),
      token,
      'products',
    ),
  );

  Future<Map<String, dynamic>> offlineBootstrap({
    required String accessToken,
    required String locationId,
    required String cashRegisterId,
    String? contextId,
    int productCursor = 0,
    int customerCursor = 0,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.offlineBootstrapUrl),
          headers: {
            ..._authorizedHeaders(accessToken, json: true),
            if (contextId != null) 'X-Offline-Context': contextId,
          },
          body: jsonEncode({
            if (contextId == null) ...{
              'location_id': int.parse(locationId),
              'cash_register_id': int.parse(cashRegisterId),
            } else ...{
              'context_id': contextId,
              'product_cursor': productCursor,
              'customer_cursor': customerCursor,
            },
          }),
        )
        .timeout(const Duration(seconds: 30));
    return _map(_requireObject(response, 'offline POS bootstrap')['data']);
  }

  Future<Map<String, dynamic>> syncOfflineSales({
    required String accessToken,
    required String contextId,
    required List<Map<String, dynamic>> batch,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.offlineSalesSyncUrl),
          headers: {
            ..._authorizedHeaders(accessToken, json: true),
            'X-Offline-Context': contextId,
          },
          body: jsonEncode({'context_id': contextId, 'batch': batch}),
        )
        .timeout(const Duration(seconds: 30));
    return _requireObject(response, 'offline POS synchronization');
  }

  Future<Map<String, dynamic>> offlineChanges({
    required String accessToken,
    required String contextId,
    required int cursor,
    int limit = 500,
  }) async {
    final uri = Uri.parse(ApiEndPoints.offlineChangesUrl).replace(
      queryParameters: {
        'context_id': contextId,
        'cursor': '$cursor',
        'limit': '$limit',
      },
    );
    final response = await _client
        .get(
          uri,
          headers: {
            ..._authorizedHeaders(accessToken),
            'X-Offline-Context': contextId,
          },
        )
        .timeout(const Duration(seconds: 30));
    return _map(_requireObject(response, 'offline POS changes')['data']);
  }

  Future<List<LookupOption>> units(String accessToken) =>
      _lookupOptions(ApiEndPoints.unitsUrl, accessToken, 'units');

  Future<LookupOption> createUnit({
    required String accessToken,
    required String name,
    required String shortName,
    required bool allowDecimal,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.unitsUrl),
          headers: {
            ..._authorizedHeaders(accessToken),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'actual_name': name,
            'short_name': shortName,
            'allow_decimal': allowDecimal,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _decode(response.body);
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(_message(payload) ?? 'Unable to create unit.');
    }
    final data = payload['data'];
    if (data is! Map<String, dynamic>) {
      throw const ApiException('Invalid unit response.');
    }
    return LookupOption(
      id: data['id'].toString(),
      name: data['actual_name']?.toString() ?? name,
    );
  }

  Future<List<LookupOption>> taxes(String accessToken) =>
      _lookupOptions(ApiEndPoints.taxesUrl, accessToken, 'taxes');

  Future<void> createTax({
    required String accessToken,
    required String name,
    required double amount,
  }) => _catalogMutation(
    method: 'POST',
    url: ApiEndPoints.taxesUrl,
    accessToken: accessToken,
    body: {'name': name, 'amount': amount},
  );

  Future<void> updateTax({
    required String accessToken,
    required String id,
    required String name,
    required double amount,
  }) => _catalogMutation(
    method: 'PATCH',
    url: ApiEndPoints.taxUrl(id),
    accessToken: accessToken,
    body: {'name': name, 'amount': amount},
  );

  Future<void> deleteTax({required String accessToken, required String id}) =>
      _catalogMutation(
        method: 'DELETE',
        url: ApiEndPoints.taxUrl(id),
        accessToken: accessToken,
      );

  Future<List<LookupOption>> brands(String accessToken) =>
      _lookupOptions(ApiEndPoints.brandsUrl, accessToken, 'brands');

  Future<List<LookupOption>> _lookupOptions(
    String url,
    String accessToken,
    String resource,
  ) async {
    final data = await _getDataList(Uri.parse(url), accessToken, resource);
    return data
        .map(
          (item) => LookupOption(
            id: item['id'].toString(),
            name:
                item['actual_name']?.toString() ??
                item['name']?.toString() ??
                item['short_name']?.toString() ??
                '',
            value: _number(item['amount']),
          ),
        )
        .toList(growable: false);
  }

  Future<Product> createProduct({
    required String accessToken,
    required ProductDraft draft,
    bool quick = false,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse(
        quick ? ApiEndPoints.quickProductUrl : ApiEndPoints.productWritesUrl,
      ),
    );
    request.headers.addAll(_authorizedHeaders(accessToken));
    request.fields.addAll(_productFields(draft, includeType: !quick));
    if (quick && draft.openingStock > 0 && draft.locationIds.isNotEmpty) {
      final location = draft.locationIds.first;
      request.fields['opening_stock[$location][quantity]'] =
          '${draft.openingStock}';
      request.fields['opening_stock[$location][purchase_price]'] =
          '${(draft.purchasePrice ?? draft.purchasePriceIncTax ?? 0) / 100}';
    }
    _attachImage(request, draft);
    final response = await _sendMultipart(request);
    final product = _productFromWriteResponse(response, 'create product');
    if (!quick || draft.sku.trim().isEmpty) return product;

    // Quick-create responses may omit the submitted SKU or the location
    // stock rows. Keep explicit ERP values, including an explicit zero.
    final data = _map(response['data']);
    final groups = data['product_variations'];
    final group = groups is List ? _map(groups.firstOrNull) : const <String, dynamic>{};
    final variations = group['variations'];
    final variation = variations is List
        ? _map(variations.firstOrNull)
        : const <String, dynamic>{};
    final tax = _map(data['product_tax']);
    final useDraftTax = draft.taxId.isNotEmpty &&
        (product.taxId.isEmpty || product.taxId == draft.taxId);
    return product.copyWith(
      taxId: useDraftTax ? draft.taxId : null,
      taxPercent: useDraftTax && tax['amount'] == null ? draft.taxPercent : null,
      sku: product.sku.trim().isEmpty ? draft.sku.trim() : null,
      name: product.name.trim().isEmpty ? draft.name : null,
      sellingPrice: variation['sell_price_inc_tax'] == null
          ? draft.sellingPriceIncTax ?? draft.sellingPrice
          : null,
      stock: variation['variation_location_details'] == null && draft.openingStock > 0
          ? draft.openingStock.toDouble()
          : null,
    );
  }

  Future<Product> updateProduct({
    required String accessToken,
    required Product product,
    required ProductDraft draft,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('${ApiEndPoints.productWritesUrl}/${product.id}'),
    );
    request.headers.addAll(_authorizedHeaders(accessToken));
    request.fields['_method'] = 'PATCH';
    request.fields.addAll(_productFields(draft));
    _attachImage(request, draft);
    return _productFromWriteResponse(
      await _sendMultipart(request),
      'update product',
    );
  }

  Future<List<Product>> bulkUpdateProducts({
    required String accessToken,
    required List<Product> products,
    String? categoryId,
    String? locationId,
    int? sellingPrice,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.bulkProductsUrl),
          headers: {
            ..._authorizedHeaders(accessToken),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'products': [
              for (final product in products)
                {
                  'id': int.parse(product.id),
                  if (categoryId != null) 'category_id': int.parse(categoryId),
                  if (locationId != null)
                    'product_locations': [int.parse(locationId)],
                  if (sellingPrice != null)
                    'variations': {
                      product.variationId: {
                        'default_sell_price': sellingPrice / 100,
                        'sell_price_inc_tax': sellingPrice / 100,
                      },
                    },
                },
            ],
          }),
        )
        .timeout(const Duration(seconds: 30));
    final payload = _requireObject(response, 'bulk product update');
    final data = payload['data'];
    if (data is! List)
      throw const ApiException('Invalid bulk product response.');
    return data
        .whereType<Map<String, dynamic>>()
        .map(_productFromJson)
        .toList();
  }

  Future<List<Product>> importProducts({
    required String accessToken,
    required List<int> bytes,
    required String fileName,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse(ApiEndPoints.importProductsUrl),
    );
    request.headers.addAll(_authorizedHeaders(accessToken));
    request.files.add(
      http.MultipartFile.fromBytes('products_file', bytes, filename: fileName),
    );
    final payload = await _sendMultipart(request);
    final data = payload['data'];
    if (data is! List)
      throw const ApiException('Invalid product import response.');
    return data
        .whereType<Map<String, dynamic>>()
        .map(_productFromJson)
        .toList();
  }

  Map<String, String> _productFields(
    ProductDraft draft, {
    bool includeType = false,
  }) => {
    'name': draft.name.trim(),
    'name_en': draft.nameEn.trim().isEmpty
        ? draft.name.trim()
        : draft.nameEn.trim(),
    'name_ar': draft.nameAr.trim(),
    if (includeType) 'type': 'single',
    'unit_id': draft.unitId,
    // EazyERP's server-side SKU generator currently reads web-session state,
    // which is unavailable on stateless Connector API requests. Preserve the
    // documented blank-SKU UX by generating a collision-resistant SKU here.
    'sku': draft.sku.trim().isEmpty
        ? 'GM-${DateTime.now().microsecondsSinceEpoch}'
        : draft.sku.trim(),
    'enable_stock': draft.manageStock ? '1' : '0',
    'enable_sr_no': draft.enableSerialNumber ? '1' : '0',
    'not_for_selling': draft.notForSelling ? '1' : '0',
    'barcode_type': draft.barcodeType,
    'tax_type': draft.taxType,
    'alert_quantity': '${draft.minimumStock}',
    if (draft.purchasePrice != null)
      'single_dpp': '${draft.purchasePrice! / 100}',
    if (draft.purchasePriceIncTax != null)
      'single_dpp_inc_tax': '${draft.purchasePriceIncTax! / 100}',
    'profit_percent': '${draft.profitPercent}',
    if (draft.sellingPrice != null)
      'single_dsp': '${draft.sellingPrice! / 100}',
    if (draft.sellingPriceIncTax != null)
      'single_dsp_inc_tax': '${draft.sellingPriceIncTax! / 100}',
    if (draft.categoryId.isNotEmpty) 'category_id': draft.categoryId,
    if (draft.subCategoryId.isNotEmpty) 'sub_category_id': draft.subCategoryId,
    if (draft.brandId.isNotEmpty) 'brand_id': draft.brandId,
    if (draft.taxId.isNotEmpty) 'tax': draft.taxId,
    if (draft.description.isNotEmpty) 'product_description': draft.description,
    if (draft.weight.isNotEmpty) 'weight': draft.weight,
    if (draft.preparationMinutes != null)
      'preparation_time_in_minutes': '${draft.preparationMinutes}',
    for (var i = 0; i < draft.locationIds.length; i++)
      'product_locations[$i]': draft.locationIds[i],
  };

  void _attachImage(http.MultipartRequest request, ProductDraft draft) {
    if (draft.imageBytes != null && draft.imageName != null) {
      request.files.add(
        http.MultipartFile.fromBytes(
          'image',
          draft.imageBytes!,
          filename: draft.imageName,
        ),
      );
    }
    if (draft.brochureBytes != null && draft.brochureName != null) {
      request.files.add(
        http.MultipartFile.fromBytes(
          'product_brochure',
          draft.brochureBytes!,
          filename: draft.brochureName,
        ),
      );
    }
  }

  Future<Map<String, dynamic>> _sendMultipart(
    http.MultipartRequest request,
  ) async {
    final streamed = await _client
        .send(request)
        .timeout(const Duration(seconds: 60));
    final response = await http.Response.fromStream(streamed);
    try {
      return _requireObject(response, 'product');
    } on ApiException catch (error) {
      throw _productValidationError(error);
    }
  }

  ApiException _productValidationError(ApiException error) {
    final messages = <String>[];
    void collect(dynamic value) {
      if (value is Map) {
        value.values.forEach(collect);
      } else if (value is List) {
        value.forEach(collect);
      } else if (value is String && value.trim().isNotEmpty) {
        messages.add(value.trim());
      }
    }

    collect(error.validationErrors);
    if (messages.isEmpty) return error;
    return ApiException(
      messages.toSet().join('\n'),
      statusCode: error.statusCode,
      validationErrors: error.validationErrors,
    );
  }

  Product _productFromWriteResponse(
    Map<String, dynamic> payload,
    String resource,
  ) {
    final data = payload['data'];
    if (data is! Map) throw ApiException('Invalid $resource response.');
    return _productFromJson(Map<String, dynamic>.from(data));
  }

  Future<List<Category>> categories(String accessToken) async {
    final uri = Uri.parse(
      ApiEndPoints.categoriesUrl,
    ).replace(queryParameters: const {'type': 'product'});
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw ApiException(
        'Unable to load categories (${response.statusCode}).',
        statusCode: response.statusCode,
      );
    }
    final data = _requireObject(response, 'categories')['data'];
    if (data is! List) throw const ApiException('Invalid category response.');
    Category mapCategory(Map<String, dynamic> item) => Category(
      id: item['id'].toString(),
      name: item['name_en']?.toString().trim().isNotEmpty == true
          ? item['name_en'].toString()
          : item['name']?.toString() ?? '',
      nameEn: item['name_en']?.toString() ?? '',
      nameAr: item['name_ar']?.toString() ?? '',
      icon: '',
      sortOrder: _number(item['sort_order']).round(),
      orderVersion: _number(
        item['order_version'] ?? item['ordering_version'] ?? 1,
      ).round(),
      subCategories: (item['sub_categories'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(mapCategory)
          .toList(growable: false),
    );
    return data
        .whereType<Map<String, dynamic>>()
        .map(mapCategory)
        .toList(growable: false);
  }

  Future<int> reorderCategories({
    required String accessToken,
    required String? parentId,
    required List<String> orderedIds,
    required int expectedVersion,
  }) async {
    final response = await _client
        .put(
          Uri.parse(ApiEndPoints.categoryReorderUrl),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'parent_id': parentId == null ? 0 : int.parse(parentId),
            'ordered_ids': orderedIds.map(int.parse).toList(),
            'expected_version': expectedVersion,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'category order update');
    return _number(_map(root['data'])['version'] ?? expectedVersion).round();
  }

  Future<void> createCategory({
    required String accessToken,
    required String name,
    String nameAr = '',
    String? parentId,
  }) => _catalogMutation(
    method: 'POST',
    url: ApiEndPoints.categoriesUrl,
    accessToken: accessToken,
    body: {
      'name': name,
      'name_en': name,
      if (nameAr.isNotEmpty) 'name_ar': nameAr,
      'parent_id': parentId ?? 0,
    },
  );

  Future<void> updateCategory({
    required String accessToken,
    required String id,
    required String name,
    String nameAr = '',
  }) => _catalogMutation(
    method: 'PUT',
    url: ApiEndPoints.categoryUrl(id),
    accessToken: accessToken,
    body: {
      'name': name,
      'name_en': name,
      if (nameAr.isNotEmpty) 'name_ar': nameAr,
    },
  );

  Future<void> deleteCategory({
    required String accessToken,
    required String id,
    String? replacementId,
  }) => _catalogMutation(
    method: 'DELETE',
    url: ApiEndPoints.categoryUrl(id),
    accessToken: accessToken,
    body: {if (replacementId != null) 'replacement_id': replacementId},
  );

  Future<bool> checkSku({
    required String accessToken,
    required String sku,
    String? excludeProductId,
  }) async {
    final response = await _client.post(
      Uri.parse(ApiEndPoints.productSkuCheckUrl),
      headers: _jsonHeaders(accessToken),
      body: jsonEncode({
        'sku': sku,
        if (excludeProductId != null) 'exclude_product_id': excludeProductId,
      }),
    );
    try {
      final payload = _requireObject(response, 'SKU availability');
      return payload['available'] == true;
    } on ApiException catch (error) {
      throw _productValidationError(error);
    }
  }

  Future<void> deleteProduct(String accessToken, String id) => _catalogMutation(
    method: 'DELETE',
    url: ApiEndPoints.productUrl(id),
    accessToken: accessToken,
  );

  Future<Product> updateProductStatus({
    required String accessToken,
    required Product product,
    required bool active,
  }) async {
    final response = await _client.patch(
      Uri.parse(ApiEndPoints.productStatusUrl(product.id)),
      headers: _jsonHeaders(accessToken),
      body: jsonEncode({'status': active ? 'active' : 'inactive'}),
    );
    _requireObject(response, 'product status');
    return product.copyWith(active: active);
  }

  Future<Product> removeProductImage({
    required String accessToken,
    required Product product,
  }) async {
    await _catalogMutation(
      method: 'DELETE',
      url: ApiEndPoints.productImageUrl(product.id),
      accessToken: accessToken,
    );
    return product.copyWith(imageUrl: '');
  }

  Future<void> _catalogMutation({
    required String method,
    required String url,
    required String accessToken,
    Map<String, Object?> body = const {},
  }) async {
    final request = http.Request(method, Uri.parse(url));
    request.headers.addAll(_jsonHeaders(accessToken));
    if (body.isNotEmpty) request.body = jsonEncode(body);
    final streamed = await _client
        .send(request)
        .timeout(const Duration(seconds: 20));
    final response = await http.Response.fromStream(streamed);
    _requireObject(response, 'catalog operation');
  }

  Future<List<Map<String, dynamic>>> customerCatalogRows(
    String accessToken, {
    CatalogDownload? download,
  }) {
    final uri = Uri.parse(
      ApiEndPoints.customersUrl,
    ).replace(queryParameters: const {'type': 'customer'});
    return _getAllPages(
      uri,
      accessToken,
      'customers',
      startupCatalog: true,
      download: download,
    );
  }

  List<Customer> decodeCatalogCustomers(List<Map<String, dynamic>> rows) =>
      rows.map(_customerFromJson).toList(growable: false);

  Future<List<Customer>> customers(String accessToken) async =>
      decodeCatalogCustomers(await customerCatalogRows(accessToken));

  Future<List<Customer>> searchCustomers(
    String token, {
    String query = '',
    int page = 1,
  }) async => decodeCatalogCustomers(
    await _getDataList(
      Uri.parse(ApiEndPoints.customersUrl).replace(
        queryParameters: {
          'type': 'customer',
          'page': '$page',
          'per_page': '25',
          if (query.isNotEmpty) ...{
            'name': query,
            'biz_name': query,
            'mobile_num': query,
          },
        },
      ),
      token,
      'customers',
    ),
  );

  Future<Customer> customerDetail(String accessToken, String id) async {
    final response = await _client
        .get(
          Uri.parse('${ApiEndPoints.customersUrl}/$id'),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'customer');
    final raw = payload['data'];
    final item = raw is List && raw.isNotEmpty ? raw.first : raw;
    return _customerFromJson(_map(item));
  }

  Future<List<Supplier>> suppliers(String accessToken) async {
    final uri = Uri.parse(
      ApiEndPoints.customersUrl,
    ).replace(queryParameters: const {'type': 'supplier', 'per_page': '-1'});
    final data = await _getDataList(uri, accessToken, 'suppliers');
    return data.map((item) => _supplierFromJson(item)).toList(growable: false);
  }

  Future<Supplier> supplierDetail(String accessToken, String id) async {
    final response = await _client
        .get(
          Uri.parse('${ApiEndPoints.customersUrl}/$id'),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'supplier');
    final raw = payload['data'];
    final item = raw is List && raw.isNotEmpty ? raw.first : raw;
    return _supplierFromJson(_map(item));
  }

  Future<Supplier> updateSupplier({
    required String accessToken,
    required Supplier supplier,
  }) async {
    final response = await _client
        .put(
          Uri.parse('${ApiEndPoints.customersUrl}/${supplier.id}'),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({
            'type': 'supplier',
            'supplier_business_name': supplier.name.trim(),
            'supplier_business_name_ar': supplier.nameAr.trim(),
            'first_name': supplier.contactName.trim(),
            'contact_name_ar': supplier.contactNameAr.trim(),
            'mobile': supplier.mobile.trim(),
            'email': supplier.email.trim(),
            'tax_number': supplier.taxNumber.trim(),
            'address_line_1': supplier.addressLine1.trim(),
            'address_line_2': supplier.addressLine2.trim(),
            'city': supplier.city.trim(),
            'state': supplier.state.trim(),
            'country': supplier.country.trim(),
            'zip_code': supplier.zipCode.trim(),
          }),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'supplier');
    return _supplierFromJson(_map(payload['data']));
  }

  Future<List<Map<String, dynamic>>> supplierPayments(
    String accessToken,
    String supplierId,
  ) async {
    final uri = Uri.parse('${Config.baseUrl}/connector/api/reports/payments')
        .replace(
          queryParameters: {
            'type': 'purchases',
            'contact_id': supplierId,
            'per_page': '-1',
          },
        );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'supplier payments');
    final raw = payload['data'];
    final rows = raw is List
        ? raw
        : raw is Map
        ? raw['data']
        : null;
    return rows is List
        ? rows
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList()
        : const [];
  }

  Future<List<Map<String, dynamic>>> supplierTransactions(
    String accessToken,
    String supplierId,
  ) async {
    final response = await _client
        .get(
          Uri.parse(
            '${Config.baseUrl}/connector/api/suppliers/$supplierId/transactions',
          ),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'supplier transactions');
    final raw = payload['data'];
    return raw is List
        ? raw
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList()
        : const [];
  }

  Future<Supplier> createSupplier({
    required String accessToken,
    required String businessName,
    required String contactName,
    String businessNameAr = '',
    String contactNameAr = '',
    required String mobile,
    String email = '',
    String taxNumber = '',
    String addressLine1 = '',
    String addressLine2 = '',
    String city = '',
    String state = '',
    String country = '',
    String zipCode = '',
    String landmark = '',
    String streetName = '',
    String buildingNumber = '',
    String additionalNumber = '',
    int? payTermNumber,
    String payTermType = 'days',
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.customersUrl),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({
            'type': 'supplier',
            'supplier_business_name': businessName.trim(),
            if (businessNameAr.trim().isNotEmpty)
              'supplier_business_name_ar': businessNameAr.trim(),
            'first_name': contactName.trim(),
            if (contactNameAr.trim().isNotEmpty)
              'contact_name_ar': contactNameAr.trim(),
            'mobile': mobile.trim(),
            if (email.trim().isNotEmpty) 'email': email.trim(),
            if (taxNumber.trim().isNotEmpty) 'tax_number': taxNumber.trim(),
            if (addressLine1.trim().isNotEmpty)
              'address_line_1': addressLine1.trim(),
            if (addressLine2.trim().isNotEmpty)
              'address_line_2': addressLine2.trim(),
            if (city.trim().isNotEmpty) 'city': city.trim(),
            if (state.trim().isNotEmpty) 'state': state.trim(),
            if (country.trim().isNotEmpty) 'country': country.trim(),
            if (zipCode.trim().isNotEmpty) 'zip_code': zipCode.trim(),
            if (landmark.trim().isNotEmpty) 'land_mark': landmark.trim(),
            if (streetName.trim().isNotEmpty) 'street_name': streetName.trim(),
            if (buildingNumber.trim().isNotEmpty)
              'building_number': buildingNumber.trim(),
            if (additionalNumber.trim().isNotEmpty)
              'additional_number': additionalNumber.trim(),
            if (payTermNumber != null) 'pay_term_number': payTermNumber,
            if (payTermNumber != null) 'pay_term_type': payTermType,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'supplier');
    final item = _map(payload['data']);
    return _supplierFromJson(item, fallbackName: businessName.trim());
  }

  Supplier _supplierFromJson(
    Map<String, dynamic> item, {
    String fallbackName = 'Supplier',
  }) => Supplier(
    id: item['id']?.toString() ?? '',
    name: item['supplier_business_name']?.toString().trim().isNotEmpty == true
        ? item['supplier_business_name'].toString()
        : item['name']?.toString() ?? fallbackName,
    nameAr: item['supplier_business_name_ar']?.toString() ?? '',
    contactName:
        item['name']?.toString() ?? item['first_name']?.toString() ?? '',
    contactNameAr: item['contact_name_ar']?.toString() ?? '',
    mobile: item['mobile']?.toString() ?? '',
    email: item['email']?.toString() ?? '',
    taxNumber: item['tax_number']?.toString() ?? '',
    addressLine1: item['address_line_1']?.toString() ?? '',
    addressLine2: item['address_line_2']?.toString() ?? '',
    city: item['city']?.toString() ?? '',
    state: item['state']?.toString() ?? '',
    country: item['country']?.toString() ?? '',
    zipCode: item['zip_code']?.toString() ?? '',
    landmark: (item['land_mark'] ?? item['landmark'])?.toString() ?? '',
    streetName: item['street_name']?.toString() ?? '',
    buildingNumber: item['building_number']?.toString() ?? '',
    additionalNumber: item['additional_number']?.toString() ?? '',
  );

  Future<List<LookupOption>> paymentAccounts(String accessToken) async {
    final data = await _getDataList(
      Uri.parse(ApiEndPoints.paymentAccountsUrl),
      accessToken,
      'payment accounts',
    );
    return data
        .map(
          (item) => LookupOption(
            id: item['id'].toString(),
            name: item['name']?.toString() ?? 'Account',
          ),
        )
        .toList(growable: false);
  }

  Future<List<PurchaseDocument>> purchaseDocuments(
    String accessToken,
    PurchaseDocumentType type,
  ) async {
    final uri = Uri.parse(
      _purchaseUrl(type),
    ).replace(queryParameters: const {'per_page': '-1'});
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, _purchaseLabel(type));
    final raw = json['data'];
    final list = raw is List
        ? raw
        : raw is Map && raw['data'] is List
        ? raw['data'] as List
        : const [];
    return list
        .whereType<Map>()
        .map((item) => _purchaseFromJson(Map<String, dynamic>.from(item), type))
        .toList(growable: false);
  }

  Future<PurchaseDocument> purchaseDocument(
    String accessToken,
    PurchaseDocumentType type,
    String id,
  ) async {
    final response = await _client
        .get(
          Uri.parse('${_purchaseUrl(type)}/$id'),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, _purchaseLabel(type));
    final data = _map(json['data']);
    return _purchaseFromJson(data.isEmpty ? json : data, type);
  }

  Future<PurchaseDocument> savePurchaseDocument({
    required String accessToken,
    required PurchaseDraft draft,
    String? id,
  }) async {
    final uri = Uri.parse(
      id == null ? _purchaseUrl(draft.type) : '${_purchaseUrl(draft.type)}/$id',
    );
    final body = jsonEncode(draft.toJson());
    final response =
        await (id == null
                ? _client.post(
                    uri,
                    headers: _jsonHeaders(accessToken),
                    body: body,
                  )
                : _client.patch(
                    uri,
                    headers: _jsonHeaders(accessToken),
                    body: body,
                  ))
            .timeout(const Duration(seconds: 30));
    final json = _requireObject(response, _purchaseLabel(draft.type));
    final data = _map(json['data']);
    if (data.isNotEmpty) return _purchaseFromJson(data, draft.type);
    final savedId = json['id']?.toString() ?? id;
    if (savedId != null && savedId.isNotEmpty) {
      return purchaseDocument(accessToken, draft.type, savedId);
    }
    return PurchaseDocument(
      id: id ?? '',
      type: draft.type,
      reference: draft.reference,
      supplierId: draft.supplierId,
      supplierName: '',
      locationId: draft.locationId,
      locationName: '',
      date: draft.date,
      status: draft.status,
      shippingStatus: draft.shippingStatus,
      notes: draft.notes,
      purchaseOrderId: draft.purchaseOrderId,
      lines: draft.lines,
      total: draft.lines.fold(0, (sum, line) => sum + line.lineTotal.round()),
    );
  }

  Future<void> deletePurchaseDocument(
    String accessToken,
    PurchaseDocumentType type,
    String id,
  ) async {
    final response = await _client
        .delete(
          Uri.parse('${_purchaseUrl(type)}/$id'),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, _purchaseLabel(type));
  }

  Future<PurchaseDocument> updatePurchaseOrderStatus(
    String accessToken,
    String id,
    String status,
  ) async {
    final response = await _client
        .patch(
          Uri.parse('${ApiEndPoints.purchaseOrdersUrl}/$id/status'),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({'status': status}),
        )
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, 'purchase order status');
    final data = _map(json['data']);
    return data.isEmpty
        ? purchaseDocument(accessToken, PurchaseDocumentType.order, id)
        : _purchaseFromJson(data, PurchaseDocumentType.order);
  }

  String _purchaseUrl(PurchaseDocumentType type) => switch (type) {
    PurchaseDocumentType.order => ApiEndPoints.purchaseOrdersUrl,
    PurchaseDocumentType.invoice => ApiEndPoints.purchasesUrl,
    PurchaseDocumentType.purchaseReturn => ApiEndPoints.purchaseReturnsUrl,
  };

  String _purchaseLabel(PurchaseDocumentType type) => switch (type) {
    PurchaseDocumentType.order => 'purchase orders',
    PurchaseDocumentType.invoice => 'purchase invoices',
    PurchaseDocumentType.purchaseReturn => 'purchase returns',
  };

  Map<String, String> _jsonHeaders(String token) => {
    ..._authorizedHeaders(token),
    'Content-Type': 'application/json',
  };

  PurchaseDocument _purchaseFromJson(
    Map<String, dynamic> json,
    PurchaseDocumentType type,
  ) {
    final contact = _map(json['contact'] ?? json['supplier']);
    final location = _map(json['location'] ?? json['business_location']);
    final rawLines =
        json['purchase_lines'] ??
        json['purchase_order_lines'] ??
        json['return_lines'] ??
        json['products'] ??
        json['lines'] ??
        const [];
    final lines = rawLines is List
        ? rawLines
              .whereType<Map>()
              .map((raw) {
                final line = Map<String, dynamic>.from(raw);
                final product = _map(line['product']);
                final variation = _map(line['variation']);
                final quantity = _number(
                  type == PurchaseDocumentType.purchaseReturn
                      ? line['quantity_returned'] ??
                            line['quantity'] ??
                            line['qty']
                      : line['quantity'] ?? line['qty'],
                );
                final cost = _number(
                  line['purchase_price_inc_tax'] ??
                      line['purchase_price'] ??
                      line['unit_cost'] ??
                      line['unit_price'],
                );
                return PurchaseLineRecord(
                  id: line['id']?.toString(),
                  productId: (line['product_id'] ?? product['id'] ?? '')
                      .toString(),
                  variationId: (line['variation_id'] ?? variation['id'] ?? '')
                      .toString(),
                  name:
                      product['name']?.toString() ??
                      line['product_name']?.toString() ??
                      variation['name']?.toString() ??
                      'Product',
                  sku:
                      variation['sub_sku']?.toString() ??
                      line['sub_sku']?.toString() ??
                      '',
                  quantity: quantity,
                  unitCost: cost * 100,
                  discountPercent: _number(line['discount_percent']),
                  taxId: line['tax_id']?.toString(),
                );
              })
              .toList(growable: false)
        : const <PurchaseLineRecord>[];
    final parsedDate = DateTime.tryParse(
      (json['transaction_date'] ?? json['created_at'] ?? '').toString(),
    );
    final expenses = <PurchaseExpense>[
      for (var i = 1; i <= 4; i++)
        if ((json['additional_expense_key_$i'] ?? '').toString().isNotEmpty ||
            _number(json['additional_expense_value_$i']) > 0)
          PurchaseExpense(
            name: (json['additional_expense_key_$i'] ?? '').toString(),
            amount: _number(json['additional_expense_value_$i']),
          ),
    ];
    final rawPayments = json['payments'];
    final payments = rawPayments is List
        ? rawPayments
              .whereType<Map>()
              .map((raw) {
                final payment = Map<String, dynamic>.from(raw);
                return PurchasePaymentDraft(
                  amount: _number(payment['amount']),
                  method: payment['method']?.toString() ?? 'cash',
                  paidOn:
                      DateTime.tryParse(payment['paid_on']?.toString() ?? '') ??
                      DateTime.now(),
                  accountId: payment['account_id']?.toString(),
                  note: payment['note']?.toString() ?? '',
                );
              })
              .toList(growable: false)
        : const <PurchasePaymentDraft>[];
    return PurchaseDocument(
      id: json['id']?.toString() ?? '',
      type: type,
      reference: (json['ref_no'] ?? json['invoice_no'] ?? '#${json['id']}')
          .toString(),
      supplierId:
          (json['contact_id'] ?? json['supplier_id'] ?? contact['id'] ?? '')
              .toString(),
      supplierName:
          contact['supplier_business_name']?.toString() ??
          contact['name']?.toString() ??
          json['supplier_name']?.toString() ??
          'Supplier',
      locationId: (json['location_id'] ?? location['id'] ?? '').toString(),
      locationName:
          location['name']?.toString() ??
          json['location_name']?.toString() ??
          '',
      date: parsedDate ?? DateTime.now(),
      status: json['status']?.toString() ?? 'draft',
      shippingStatus: json['shipping_status']?.toString() ?? '',
      notes: (json['additional_notes'] ?? json['notes'] ?? '').toString(),
      purchaseOrderId: json['purchase_order_id']?.toString(),
      lines: lines,
      exchangeRate: _number(json['exchange_rate']) > 0
          ? _number(json['exchange_rate'])
          : 1,
      discountType: json['discount_type']?.toString() ?? 'fixed',
      discountAmount: _number(json['discount_amount']),
      taxId: json['tax_id']?.toString(),
      shippingDetails: json['shipping_details']?.toString() ?? '',
      shippingCharges: _number(json['shipping_charges']),
      deliveryDate: DateTime.tryParse(json['delivery_date']?.toString() ?? ''),
      payTermNumber: int.tryParse(json['pay_term_number']?.toString() ?? ''),
      payTermType: json['pay_term_type']?.toString() ?? 'days',
      expenses: expenses,
      payments: payments,
      total: _money(json['final_total'] ?? json['total']),
    );
  }

  Future<List<BusinessLocation>> locations(String accessToken) async {
    final data = await _getDataList(
      Uri.parse(ApiEndPoints.locationsUrl),
      accessToken,
      'locations',
    );
    return data
        .map(
          (item) => BusinessLocation(
            id: item['id'].toString(),
            name: item['name']?.toString() ?? '',
          ),
        )
        .toList(growable: false);
  }

  Future<List<PaymentOption>> paymentOptions(String accessToken) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.paymentMethodsUrl),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, 'payment methods');
    return json.entries
        .map(
          (entry) => PaymentOption(
            code: entry.key,
            label: entry.value?.toString() ?? entry.key,
          ),
        )
        .toList(growable: false);
  }

  Future<BusinessProfile> businessDetails(String accessToken) async {
    final json = await _getDataObject(
      Uri.parse(ApiEndPoints.businessDetailsUrl),
      accessToken,
      'business details',
    );
    final currency = _map(json['currency']);
    final rawPosSettings = json['pos_settings'];
    final posSettings = rawPosSettings is String
        ? _map(jsonDecode(rawPosSettings))
        : _map(rawPosSettings);
    final overselling = posSettings['allow_overselling'];
    return BusinessProfile(
      name: json['name']?.toString() ?? '',
      nameEn: json['name_en']?.toString() ?? '',
      nameAr: json['name_ar']?.toString() ?? '',
      currencyCode: currency['code']?.toString() ?? '',
      currencySymbol: currency['symbol']?.toString() ?? '',
      timeZone: json['time_zone']?.toString() ?? '',
      taxLabel: json['tax_label_1']?.toString() ?? '',
      taxNumber: json['tax_number_1']?.toString() ?? '',
      allowOverselling:
          overselling == true ||
          overselling == 1 ||
          overselling?.toString().toLowerCase() == 'true' ||
          overselling?.toString() == '1',
    );
  }

  Future<bool> flutterPosOverselling(String accessToken) async {
    final json = await _getDataObject(
      Uri.parse(ApiEndPoints.businessSettingsUrl),
      accessToken,
      'business settings',
    );
    final sales = _map(json['sales']);
    final value = sales['allow_overselling'];
    return value == true || value == 1 || value?.toString() == '1';
  }

  Future<BusinessSettings> businessSettings(String accessToken) async {
    final json = await _getDataObject(
      Uri.parse(ApiEndPoints.businessSettingsUrl),
      accessToken,
      'business settings',
    );
    return _businessSettingsFromJson(json);
  }

  Future<BusinessSettings> updateBusinessSettings({
    required String accessToken,
    required String name,
    String? taxNumber,
    InvoiceIdentitySettings? invoiceIdentity,
  }) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.businessSettingsUrl),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({
            'name': name,
            'tax_number_1': taxNumber?.trim().isEmpty == true
                ? null
                : taxNumber?.trim(),
            if (invoiceIdentity != null)
              'invoice_identity': {
                'enabled': invoiceIdentity.enabled,
                'commercial_registration_number': _nullableText(
                  invoiceIdentity.commercialRegistrationNumber,
                ),
                'default_phone': _nullableText(invoiceIdentity.defaultPhone),
                'default_address_en': _nullableText(
                  invoiceIdentity.defaultAddressEn,
                ),
                'default_address_ar': _nullableText(
                  invoiceIdentity.defaultAddressAr,
                ),
                'show': {
                  'business_name': invoiceIdentity.showBusinessName,
                  'vat_number': invoiceIdentity.showVatNumber,
                  'crn': invoiceIdentity.showCrn,
                  'phone': invoiceIdentity.showPhone,
                  'address': invoiceIdentity.showAddress,
                },
              },
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'business settings update');
    return _businessSettingsFromJson(_map(root['data']));
  }

  Future<LocationInvoiceIdentity> locationInvoiceIdentity({
    required String accessToken,
    required String locationId,
  }) async => _locationInvoiceIdentityFromJson(
    await _getDataObject(
      Uri.parse(ApiEndPoints.locationInvoiceIdentityUrl(locationId)),
      accessToken,
      'location invoice identity',
    ),
  );

  Future<LocationInvoiceIdentity> updateLocationInvoiceIdentity({
    required String accessToken,
    required String locationId,
    required String? phone,
    required String? addressEn,
    required String? addressAr,
  }) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.locationInvoiceIdentityUrl(locationId)),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({
            'phone': _nullableText(phone),
            'address_en': _nullableText(addressEn),
            'address_ar': _nullableText(addressAr),
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'location invoice identity update');
    return _locationInvoiceIdentityFromJson(_map(root['data']));
  }

  Future<bool> updateFlutterPosOverselling(
    String accessToken,
    bool enabled,
  ) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.businessSettingsUrl),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({'allow_overselling': enabled}),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'business settings update');
    final sales = _map(_map(root['data'])['sales']);
    final value = sales['allow_overselling'];
    return value == true || value == 1 || value?.toString() == '1';
  }

  Future<List<ErpInvoiceDesign>> invoiceTemplateDesigns(String token) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.invoiceTemplateDesignsUrl),
          headers: _authorizedHeaders(token),
        )
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, 'invoice template designs');
    final data = json['data'] ?? json;
    final raw = data is List
        ? data
        : (data is Map ? (data['templates'] ?? data['designs']) : null);
    if (raw is! List)
      throw const ApiException('Invalid invoice template designs response.');
    return raw
        .whereType<Map>()
        .map(
          (item) => ErpInvoiceDesign.fromJson(Map<String, dynamic>.from(item)),
        )
        .where((item) => item.key.isNotEmpty)
        .toList(growable: false);
  }

  Future<ErpInvoicePdf> previewInvoiceDesign(
    String token,
    String design,
  ) => _invoicePdf(
    token,
    '${ApiEndPoints.invoiceTemplateDesignsUrl}/${Uri.encodeComponent(design)}/preview',
    'design-$design-preview.pdf',
  );

  Future<ErpInvoiceLayoutCatalog> invoiceLayouts({
    required String accessToken,
    required String locationId,
    String documentType = 'pos',
  }) async {
    final uri = Uri.parse(ApiEndPoints.invoiceLayoutsUrl).replace(
      queryParameters: {
        'location_id': locationId,
        'document_type': documentType,
      },
    );
    final data = await _getDataObject(uri, accessToken, 'invoice layouts');
    final rawLayouts = data['layouts'];
    return ErpInvoiceLayoutCatalog(
      locationId: data['location_id']?.toString() ?? locationId,
      documentType: data['document_type']?.toString() ?? documentType,
      currentLayoutId: data['current_layout_id']?.toString(),
      layouts: rawLayouts is List
          ? rawLayouts
                .whereType<Map>()
                .map((raw) {
                  final item = Map<String, dynamic>.from(raw);
                  return ErpInvoiceLayout(
                    id: item['id']?.toString() ?? '',
                    name: item['name']?.toString() ?? 'Invoice layout',
                    design: item['design']?.toString() ?? '',
                    designName: item['design_name']?.toString() ?? '',
                    isSelected:
                        item['is_selected'] == true || item['is_selected'] == 1,
                    previewUrl: item['preview_url']?.toString() ?? '',
                    offlineSupported:
                        item['offline_supported'] == true ||
                        item['offline_supported'] == 1,
                    offlineConfigUrl:
                        item['offline_config_url']?.toString() ?? '',
                    rendererProfile: item['renderer_profile']?.toString() ?? '',
                    paperFormat: item['paper_format']?.toString() ?? 'a4',
                    paperWidthMm:
                        int.tryParse(
                          item['paper_width_mm']?.toString() ?? '',
                        ) ??
                        210,
                  );
                })
                .where((layout) => layout.id.isNotEmpty)
                .toList(growable: false)
          : const [],
    );
  }

  Future<Map<String, dynamic>> offlineInvoiceLayoutConfig({
    required String accessToken,
    required String layoutId,
    required String locationId,
    String documentType = 'pos',
  }) => _getDataObject(
    Uri.parse(ApiEndPoints.invoiceLayoutOfflineConfigUrl(layoutId)).replace(
      queryParameters: {
        'location_id': locationId,
        'document_type': documentType,
      },
    ),
    accessToken,
    'offline invoice layout',
  );

  Future<Uint8List> offlineInvoiceLayoutAsset(
    String token, String layoutId, String url,
  ) async {
    final endpoint = Uri.parse(ApiEndPoints.invoiceLayoutsUrl);
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasAuthority || uri.origin != endpoint.origin ||
        uri.userInfo.isNotEmpty ||
        uri.pathSegments.length != endpoint.pathSegments.length + 3 ||
        !uri.path.startsWith('${endpoint.path}/${Uri.encodeComponent(layoutId)}/assets/') ||
        uri.pathSegments.last.isEmpty ||
        uri.pathSegments.last.contains('/')) {
      throw const FormatException('Invalid offline invoice asset URL.');
    }
    final request = http.Request('GET', uri)..followRedirects = false;
    request.headers.addAll(_authorizedHeaders(token));
    final response = await _client.send(request).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      await response.stream.drain<void>().timeout(const Duration(seconds: 10));
      throw const ApiException('Unable to download offline invoice asset.');
    }
    return response.stream.toBytes().timeout(const Duration(seconds: 10));
  }

  Future<Uint8List> authenticatedAsset(String accessToken, String url) async {
    final response = await _client
        .get(Uri.parse(url), headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 30));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _apiMessage(
          _decodeAny(response.body),
          'Unable to download layout asset.',
        ),
        statusCode: response.statusCode,
      );
    }
    return response.bodyBytes;
  }

  Future<ErpInvoiceLayoutCatalog> assignInvoiceLayout({
    required String accessToken,
    required String locationId,
    String? layoutId,
    String? design,
    String documentType = 'pos',
  }) async {
    if ((layoutId == null) == (design == null)) {
      throw ArgumentError('Provide either a layout ID or a design key.');
    }
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.locationInvoiceLayoutUrl(locationId)),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({
            'document_type': documentType,
            if (layoutId != null)
              'invoice_layout_id': int.tryParse(layoutId) ?? layoutId,
            if (design != null) 'design': design,
          }),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'invoice layout assignment');
    return invoiceLayouts(
      accessToken: accessToken,
      locationId: locationId,
      documentType: documentType,
    );
  }

  Future<ErpInvoicePdf> previewInvoiceLayout({
    required String accessToken,
    required String layoutId,
    required String locationId,
    String documentType = 'pos',
    String? transactionId,
  }) {
    final query = <String, String>{
      'location_id': locationId,
      'document_type': documentType,
      if (transactionId != null && transactionId.isNotEmpty)
        'transaction_id': transactionId,
    };
    return _invoicePdf(
      accessToken,
      Uri.parse(
        ApiEndPoints.invoiceLayoutPreviewUrl(layoutId),
      ).replace(queryParameters: query).toString(),
      'invoice-layout-$layoutId-preview.pdf',
    );
  }

  Future<ErpInvoicePdf> finalizedSaleInvoicePdf(
    String accessToken,
    String transactionId, {
    String? invoiceLayoutId,
  }) {
    final uri = Uri.parse(ApiEndPoints.saleInvoicePdfUrl(transactionId));
    return _invoicePdf(
      accessToken,
      (invoiceLayoutId == null || invoiceLayoutId.isEmpty
              ? uri
              : uri.replace(
                  queryParameters: {'invoice_layout_id': invoiceLayoutId},
                ))
          .toString(),
      'invoice-$transactionId.pdf',
    );
  }

  Future<RestaurantSettings> restaurantSettings({
    required String accessToken,
    required String locationId,
  }) async => RestaurantSettings.fromJson(
    await _getDataObject(
      Uri.parse(ApiEndPoints.restaurantSettingsUrl(locationId)),
      accessToken,
      'restaurant settings',
    ),
  );

  Future<Set<String>> connectorPermissions(String accessToken) async =>
      (await connectorAccess(accessToken)).permissions;

  Future<List<RestaurantTable>> restaurantTables(
    String token,
    String locationId,
  ) async {
    final items = await _getDataList(
      Uri.parse(
        ApiEndPoints.restaurantTablesUrl,
      ).replace(queryParameters: {'location_id': locationId}),
      token,
      'restaurant tables',
    );
    return items
        .map(
          (item) => RestaurantTable(
            id: item['id'].toString(),
            name: item['name']?.toString() ?? '',
            description: item['description']?.toString() ?? '',
          ),
        )
        .toList(growable: false);
  }

  Future<List<LookupOption>> restaurantServiceStaff(String accessToken) async {
    final items = await _getDataList(
      Uri.parse(
        ApiEndPoints.usersUrl,
      ).replace(queryParameters: const {'service_staff': '1'}),
      accessToken,
      'restaurant service staff',
    );
    return items
        .map((item) {
          final name = [item['surname'], item['first_name'], item['last_name']]
              .where((value) => value?.toString().trim().isNotEmpty == true)
              .join(' ');
          return LookupOption(
            id: item['id']?.toString() ?? '',
            name: name.isEmpty ? item['username']?.toString() ?? 'Staff' : name,
          );
        })
        .where((item) => item.id.isNotEmpty)
        .toList(growable: false);
  }

  Future<List<LookupOption>> restaurantServiceTypes(String accessToken) async {
    final items = await _getDataList(
      Uri.parse(ApiEndPoints.serviceTypesUrl),
      accessToken,
      'restaurant service types',
    );
    return items
        .map(
          (item) => LookupOption(
            id: item['id']?.toString() ?? '',
            name: item['name']?.toString() ?? '',
          ),
        )
        .where((item) => item.id.isNotEmpty)
        .toList(growable: false);
  }

  Future<LookupOption> createRestaurantServiceType({
    required String accessToken,
    required String name,
    num packingCharge = 0,
    String packingChargeType = 'fixed',
    bool enableCustomFields = false,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.serviceTypesUrl),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'name': name.trim(),
            'packing_charge': packingCharge,
            'packing_charge_type': packingChargeType,
            'enable_custom_fields': enableCustomFields,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'restaurant service type creation');
    final data = _map(root['data'] ?? root);
    final id = data['id']?.toString() ?? '';
    if (id.isEmpty) {
      throw const ApiException('Invalid restaurant service type response.');
    }
    return LookupOption(id: id, name: data['name']?.toString() ?? name.trim());
  }

  Future<List<ModifierGroup>> modifierGroups(
    String accessToken, {
    bool activeOnly = false,
  }) async => _modifierGroupsFromJson(
    await _getDataList(
      Uri.parse(
        ApiEndPoints.modifierGroupsUrl,
      ).replace(queryParameters: {'active_only': activeOnly ? '1' : '0'}),
      accessToken,
      'modifier groups',
    ),
  );

  Future<ModifierGroup> createModifierGroup({
    required String accessToken,
    required String name,
    String sku = '',
    bool isActive = true,
    bool isRequired = false,
    int minSelections = 0,
    int? maxSelections,
    required List<
      ({String name, String subSku, int priceAdjustment, bool isActive})
    >
    options,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.modifierGroupsUrl),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'name': name.trim(),
            if (sku.trim().isNotEmpty) 'sku': sku.trim(),
            'is_active': isActive,
            'is_required': isRequired,
            'min_selections': minSelections,
            'max_selections': maxSelections,
            'options': [
              for (final option in options)
                {
                  'name': option.name.trim(),
                  if (option.subSku.trim().isNotEmpty)
                    'sub_sku': option.subSku.trim(),
                  'price_adjustment': option.priceAdjustment / 100,
                  'is_active': option.isActive,
                },
            ],
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'modifier group creation');
    final groups = _modifierGroupsFromJson([root['data'] ?? root]);
    if (groups.isEmpty) {
      throw const ApiException('Invalid modifier group response.');
    }
    return groups.single;
  }

  Future<ModifierGroup> updateModifierGroup({
    required String accessToken,
    required ModifierGroup group,
  }) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.modifierGroupUrl(group.id)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'is_required': group.isRequired,
            'min_selections': group.minSelections,
            'max_selections': group.maxSelections,
            'is_active': group.isActive,
            'options': [
              for (final option in group.options)
                {
                  'variation_id': int.parse(option.variationId),
                  'is_active': option.isActive,
                },
            ],
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'modifier group update');
    final groups = _modifierGroupsFromJson([root['data'] ?? root]);
    if (groups.isEmpty) {
      throw const ApiException('Invalid modifier group response.');
    }
    return groups.single;
  }

  Future<void> assignProductModifierGroups({
    required String accessToken,
    required String productId,
    required List<String> modifierGroupIds,
  }) async {
    final response = await _client
        .put(
          Uri.parse(ApiEndPoints.productModifierGroupsUrl(productId)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'modifier_group_ids': modifierGroupIds.map(int.parse).toList(),
          }),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'product modifier assignment');
  }

  Future<int> reorderProductModifierGroups({
    required String accessToken,
    required String productId,
    required List<String> orderedGroupIds,
    required int expectedVersion,
  }) async {
    final response = await _client
        .put(
          Uri.parse(ApiEndPoints.productModifierGroupsReorderUrl(productId)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'ordered_modifier_group_ids': orderedGroupIds
                .map(int.parse)
                .toList(),
            'expected_version': expectedVersion,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'product modifier order update');
    return _number(_map(root['data'])['version'] ?? expectedVersion).round();
  }

  Future<int> reorderModifierOptions({
    required String accessToken,
    required String groupId,
    required List<String> orderedVariationIds,
    required int expectedVersion,
  }) async {
    final response = await _client
        .put(
          Uri.parse(ApiEndPoints.modifierOptionsReorderUrl(groupId)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'ordered_variation_ids': orderedVariationIds
                .map(int.parse)
                .toList(),
            'expected_version': expectedVersion,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'modifier option order update');
    return _number(_map(root['data'])['version'] ?? expectedVersion).round();
  }

  Future<ConnectorAccess> connectorAccess(String accessToken) async {
    final data = await _getDataObject(
      Uri.parse(ApiEndPoints.authContextUrl),
      accessToken,
      'account permissions',
    );
    final user = data['user'] is Map
        ? Map<String, dynamic>.from(data['user'] as Map)
        : const <String, dynamic>{};
    final rawRoles = user['roles'] ?? data['roles'];
    final locations = data['locations'];
    final rawAllowedLocations =
        data['allowed_location_ids'] ??
        user['allowed_location_ids'] ??
        (locations is List
            ? locations
                  .map((location) => _map(location)['id'])
                  .whereType<Object>()
                  .toList()
            : null);
    final allowedLocationIds = rawAllowedLocations is List
        ? rawAllowedLocations
              .map((id) => id.toString().trim())
              .where((id) => id.isNotEmpty)
              .toSet()
        : <String>{};
    final defaultLocationId =
        (data['default_location_id'] ?? user['default_location_id'])
            ?.toString()
            .trim();
    return ConnectorAccess(
      isAdmin:
          data['is_admin'] == true ||
          data['is_admin'] == 1 ||
          data['is_admin'] == '1',
      permissions: (data['permissions'] as List? ?? const [])
          .whereType<String>()
          .toSet(),
      hasRoleData: rawRoles is List,
      roles: (rawRoles is List ? rawRoles : const [])
          .map(
            (role) =>
                role is Map ? role['name']?.toString() ?? '' : role.toString(),
          )
          .where((name) => name.trim().isNotEmpty)
          .toList(growable: false),
      hasLocationData: rawAllowedLocations is List,
      allowedLocationIds: allowedLocationIds,
      defaultLocationId:
          defaultLocationId != null &&
              allowedLocationIds.contains(defaultLocationId)
          ? defaultLocationId
          : null,
    );
  }

  Future<RestaurantSettings> updateRestaurantSettings({
    required String accessToken,
    required String locationId,
    required Map<String, dynamic> changes,
  }) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.restaurantSettingsUrl(locationId)),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode(changes),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'restaurant settings update');
    return RestaurantSettings.fromJson(_map(root['data']));
  }

  Future<String> kitchenTemplatePreview({
    required String accessToken,
    required String locationId,
    required String template,
  }) async {
    final data = await _getDataObject(
      Uri.parse(ApiEndPoints.kitchenTemplatePreviewUrl(locationId, template)),
      accessToken,
      'kitchen template preview',
    );
    return data['html_content']?.toString() ?? '';
  }

  Future<KitchenPrinterOptions> kitchenPrinterOptions({
    required String accessToken,
    required String locationId,
  }) async => KitchenPrinterOptions.fromJson(
    await _getDataObject(
      Uri.parse(ApiEndPoints.kitchenPrinterOptionsUrl(locationId)),
      accessToken,
      'kitchen printer options',
    ),
  );

  Future<List<KitchenPrinterRoute>> kitchenPrinterRoutes({
    required String accessToken,
    required String locationId,
  }) async {
    final data = await _getDataObject(
      Uri.parse(ApiEndPoints.kitchenPrinterRoutesUrl(locationId)),
      accessToken,
      'kitchen printer routes',
    );
    return (data['routes'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (item) =>
              KitchenPrinterRoute.fromJson(Map<String, dynamic>.from(item)),
        )
        .toList(growable: false);
  }

  Future<KitchenPrinterRoute> saveKitchenPrinterRoute({
    required String accessToken,
    required String locationId,
    String? routeId,
    required Map<String, dynamic> values,
  }) async {
    final uri = Uri.parse(
      routeId == null
          ? ApiEndPoints.kitchenPrinterRoutesUrl(locationId)
          : ApiEndPoints.kitchenPrinterRouteUrl(locationId, routeId),
    );
    final response = routeId == null
        ? await _client.post(
            uri,
            headers: _jsonHeaders(accessToken),
            body: jsonEncode(values),
          )
        : await _client.patch(
            uri,
            headers: _jsonHeaders(accessToken),
            body: jsonEncode(values),
          );
    final root = _requireObject(response, 'kitchen printer route');
    return KitchenPrinterRoute.fromJson(_map(root['data']));
  }

  Future<void> deleteKitchenPrinterRoute({
    required String accessToken,
    required String locationId,
    required String routeId,
  }) async {
    final response = await _client
        .delete(
          Uri.parse(ApiEndPoints.kitchenPrinterRouteUrl(locationId, routeId)),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'kitchen printer route deletion');
  }

  Future<KitchenJobsResult> kitchenPrintJobs({
    required String accessToken,
    required String locationId,
    String? status,
  }) async {
    final uri = Uri.parse(
      ApiEndPoints.kitchenPrintJobsUrl(locationId),
    ).replace(queryParameters: status == null ? null : {'status': status});
    return KitchenJobsResult.fromJson(
      await _getDataObject(uri, accessToken, 'kitchen print jobs'),
    );
  }

  Future<KitchenJobsResult> generateKitchenPrintJobs({
    required String accessToken,
    required String transactionId,
    String? locationId,
  }) async {
    final uri =
        Uri.parse(
          ApiEndPoints.transactionKitchenPrintJobsUrl(transactionId),
        ).replace(
          queryParameters: locationId == null
              ? null
              : {'location_id': locationId},
        );
    Future<http.Response> generate() => _client
        .post(uri, headers: _jsonHeaders(accessToken), body: '{}')
        .timeout(const Duration(seconds: 30));
    late final http.Response response;
    try {
      response = await generate();
    } on http.ClientException catch (error) {
      // Only a failed initial lookup is safe to repeat. A timeout may
      // mean that ERP already processed this POST.
      if (error.uri != uri ||
          !error.message.toLowerCase().contains('failed host lookup')) {
        rethrow;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      response = await generate();
    }
    final root = _requireObject(response, 'kitchen print-job generation');
    return KitchenJobsResult.fromJson(_map(root['data']));
  }

  Future<KitchenPrintJob> updateKitchenPrintJobStatus({
    required String accessToken,
    required String jobId,
    required String status,
    required String clientPrintId,
    String? error,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.kitchenPrintJobStatusUrl(jobId)),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({
            'status': status,
            'client_print_id': clientPrintId,
            if (error != null && error.isNotEmpty) 'error': error,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'kitchen print-job status');
    final data = _map(root['data']);
    // Status acknowledgements are intentionally compact. Preserve the job id
    // and state; callers refresh the location list for the complete payload.
    return KitchenPrintJob.fromJson(data);
  }

  Future<ErpInvoicePdf> _invoicePdf(
    String accessToken,
    String url,
    String fallbackName, {
    bool requirePdfContentType = false,
  }) async {
    final response = await _client
        .get(Uri.parse(url), headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 60));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _apiMessage(
          _decodeAny(response.body),
          'Unable to load the ERP invoice PDF.',
        ),
        statusCode: response.statusCode,
      );
    }
    final bytes = response.bodyBytes;
    if ((requirePdfContentType &&
            response.headers['content-type']
                    ?.split(';')
                    .first
                    .trim()
                    .toLowerCase() !=
                'application/pdf') ||
        bytes.length < 5 ||
        bytes[0] != 0x25 ||
        bytes[1] != 0x50 ||
        bytes[2] != 0x44 ||
        bytes[3] != 0x46) {
      throw const ApiException(
        'The backend preview endpoint did not return a valid PDF document.',
        statusCode: 502,
      );
    }
    final pdfSource = latin1.decode(bytes, allowInvalid: true);
    final pageCount = RegExp(
      r'/Type\s*/Page(?!s)\b',
    ).allMatches(pdfSource).length;
    if (pageCount > 100) {
      throw ApiException(
        'The backend generated an invalid $pageCount-page invoice preview. '
        'Please ask the backend team to fix the invoice layout renderer.',
        statusCode: 502,
      );
    }
    final disposition = response.headers['content-disposition'] ?? '';
    final match = RegExp('filename="?([^";]+)').firstMatch(disposition);
    return ErpInvoicePdf(
      bytes: bytes,
      fileName: match?.group(1) ?? fallbackName,
    );
  }

  Future<List<QuotationAdvanceMethod>> quotationAdvancePaymentMethods(
    String token,
    String locationId,
  ) async {
    final uri = Uri.parse(
      ApiEndPoints.quotationAdvancePaymentMethodsUrl(locationId),
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(token))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(
      response,
      'quotation advance payment methods',
    );
    final data = payload['data'] ?? payload;
    final methods = data is List
        ? data
        : _map(data)['methods'] ?? _map(data)['payment_methods'];
    if (methods is! List && methods is! Map) {
      throw const ApiException(
        'Invalid quotation advance payment methods response.',
      );
    }
    final entries = methods is Map
        ? methods.entries.map(
            (entry) => {..._map(entry.value), 'code': entry.key},
          )
        : (methods as List).map(_map);
    final methodEntries = entries.toList(growable: false);
    Object? methodCode(Map<String, dynamic> entry) =>
        entry['code'] ??
        entry['method'] ??
        entry['payment_method'] ??
        entry['name'];
    if (methodEntries.any((entry) {
      final code = methodCode(entry);
      return code is! String || code.trim().isEmpty;
    })) {
      throw const ApiException(
        'The ERP returned an advance payment method without a valid method code.',
      );
    }
    return [
      for (final entry in methodEntries)
        if (methodCode(entry) case final String code)
          (
            code: code,
            label: (entry['label'] ?? entry['name'] ?? code).toString(),
            accounts: {
              for (final account
                  in ((entry['accounts'] ??
                              entry['eligible_accounts'] ??
                              entry['receiving_accounts'])
                          as List? ??
                      const []))
                if (int.tryParse(
                      '${_map(account)['id'] ?? _map(account)['account_id']}',
                    )
                    case final id? when id > 0)
                  id:
                      (_map(account)['name'] ??
                              _map(account)['label'] ??
                              'Account #$id')
                          .toString(),
            },
            defaultAccountId: switch (int.tryParse(
              '${entry['default_account_id']}',
            )) {
              final id? when id > 0 => id,
              _ => null,
            },
          ),
    ];
  }

  Future<ErpInvoicePdf> quotationPdf(String token, String id) {
    if (!RegExp(r'^[1-9][0-9]*$').hasMatch(id)) {
      throw const ApiException('The quotation has no valid server ID.');
    }
    return _invoicePdf(
      token,
      '${ApiEndPoints.quotationsUrl}/$id/pdf',
      'quotation-$id.pdf',
      requirePdfContentType: true,
    );
  }

  Future<UserProfile> loggedInUser(String accessToken) async {
    final json = await _getDataObject(
      Uri.parse(ApiEndPoints.loggedInUserUrl),
      accessToken,
      'user profile',
    );
    final names = [
      json['first_name'],
      json['last_name'],
    ].where((value) => value?.toString().trim().isNotEmpty == true).join(' ');
    return UserProfile(
      name: names.isEmpty ? json['username']?.toString() ?? '' : names,
      username: json['username']?.toString() ?? '',
      isAdmin: json['is_admin'] == true || json['is_admin'] == 1,
    );
  }

  Future<SubscriptionSummary> activeSubscription(String accessToken) async {
    final subscription = await _getDataObject(
      Uri.parse(ApiEndPoints.activeSubscriptionUrl),
      accessToken,
      'active subscription',
    );
    final details = _map(subscription['package_details']);
    final name = details['name']?.toString().trim() ?? 'Current plan';
    final normalized = name.toLowerCase();
    final tier = normalized.contains('lite')
        ? SubscriptionTier.lite
        : normalized.contains('basic')
        ? SubscriptionTier.basic
        : normalized.contains('standard')
        ? SubscriptionTier.standard
        : normalized.contains('advance')
        ? SubscriptionTier.advance
        : SubscriptionTier.unknown;
    final includedUsers = switch (tier) {
      SubscriptionTier.lite || SubscriptionTier.basic => 1,
      SubscriptionTier.standard => 3,
      SubscriptionTier.advance => 5,
      SubscriptionTier.unknown => _number(details['user_count']).floor(),
    };
    final configuredLimit = _number(details['user_count']).floor();
    final userLimit = tier == SubscriptionTier.lite
        ? 1
        : configuredLimit > 0
        ? configuredLimit
        : includedUsers;
    final users = await _getDataList(
      Uri.parse(ApiEndPoints.usersUrl),
      accessToken,
      'users',
    );
    final activeUsers = users.where((user) {
      final login = user['allow_login'];
      final status = user['status']?.toString().toLowerCase();
      return (login == true || login == 1 || login?.toString() == '1') &&
          status != 'inactive' &&
          status != 'terminated';
    }).length;
    return SubscriptionSummary(
      name: name,
      tier: tier,
      includedUsers: includedUsers,
      userLimit: userLimit,
      activeUsers: activeUsers,
      endDate: DateTime.tryParse(subscription['end_date']?.toString() ?? ''),
    );
  }

  Future<ProfitLoss> profitLoss(String accessToken) async {
    final json = await _getDataObject(
      Uri.parse(ApiEndPoints.profitLossUrl),
      accessToken,
      'profit and loss report',
    );
    return ProfitLoss(
      totalSales: _money(json['total_sell']),
      totalPurchases: _money(json['total_purchase']),
      totalExpenses: _money(json['total_expense']),
      grossProfit: _money(json['gross_profit']),
      netProfit: _money(json['net_profit']),
    );
  }

  Future<VoucherPage> vouchers(
    String accessToken, {
    VoucherType? type,
    int page = 1,
    String party = '',
    int? locationId,
  }) async {
    final uri = Uri.parse(ApiEndPoints.vouchersUrl).replace(
      queryParameters: {
        'page': '$page',
        'per_page': '25',
        if (type != null) 'type': type.code,
        if (party.trim().isNotEmpty) 'party': party.trim(),
        if (locationId != null) 'location_id': '$locationId',
      },
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'vouchers');
    final meta = _map(payload['meta']);
    final items = (payload['data'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(_voucherFromJson)
        .toList(growable: false);
    return VoucherPage(
      items: items,
      page: _number(meta['current_page']).toInt() < 1
          ? 1
          : _number(meta['current_page']).toInt(),
      lastPage: _number(meta['last_page']).toInt() < 1
          ? 1
          : _number(meta['last_page']).toInt(),
      total: _number(meta['total']).toInt(),
    );
  }

  Future<Voucher> voucher(String accessToken, int id) async {
    final payload = await _getDataObject(
      Uri.parse(ApiEndPoints.voucherUrl(id)),
      accessToken,
      'voucher',
    );
    return _voucherFromJson(payload);
  }

  Future<VoucherOptions> voucherOptions(
    String accessToken,
    VoucherType type, {
    int? voucherId,
  }) async {
    final uri = Uri.parse(ApiEndPoints.voucherOptionsUrl).replace(
      queryParameters: {
        'type': type.code,
        if (voucherId != null) 'voucher_id': '$voucherId',
      },
    );
    final data = await _getDataObject(uri, accessToken, 'voucher options');
    return VoucherOptions(
      type: VoucherType.fromCode(data['type']?.toString() ?? type.code),
      partyModes: (data['party_modes'] as List? ?? const [])
          .map((item) => '$item')
          .toList(growable: false),
      paymentMethods: (data['payment_methods'] as List? ?? const [])
          .map((item) => '$item')
          .toList(growable: false),
      accounts: (data['accounts'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (item) => VoucherAccount(
              id: _number(item['id']).toInt(),
              name: item['name']?.toString() ?? '',
              primaryType: item['primary_type']?.toString() ?? '',
              cashKind: item['cash_kind']?.toString(),
              glCode: item['gl_code']?.toString(),
              displayName: item['display_name']?.toString(),
              partySelection: item['party_selection']?.toString(),
            ),
          )
          .toList(growable: false),
      sourceAccounts: (data['source_accounts'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(_voucherAccountFromJson)
          .toList(growable: false),
      partyAccounts: (data['party_accounts'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(_voucherAccountFromJson)
          .toList(growable: false),
      locations: (data['locations'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (item) => VoucherLocation(
              id: _number(item['id']).toInt(),
              name: item['name']?.toString() ?? '',
              controlAccountId: item['control_account_id'] == null
                  ? null
                  : _number(item['control_account_id']).toInt(),
              defaultSourceAccountId: item['default_source_account_id'] == null
                  ? null
                  : _number(item['default_source_account_id']).toInt(),
            ),
          )
          .toList(growable: false),
      defaultOperationDate: DateTime.tryParse(
        _map(data['defaults'])['operation_date']?.toString() ?? '',
      ),
      defaultPaymentMethod: _map(
        data['defaults'],
      )['payment_method']?.toString(),
    );
  }

  Future<List<VoucherParty>> voucherParties(
    String accessToken,
    VoucherType type, {
    String query = '',
    int? voucherId,
  }) async {
    final uri = Uri.parse(ApiEndPoints.voucherContactsUrl).replace(
      queryParameters: {
        'type': type.code,
        'per_page': '100',
        if (query.trim().isNotEmpty) 'q': query.trim(),
        if (voucherId != null) 'voucher_id': '$voucherId',
      },
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'voucher contacts');
    return (payload['data'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(
          (item) => VoucherParty(
            id: _number(item['id']).toInt(),
            label: item['label']?.toString() ?? '',
            type: item['type']?.toString() ?? '',
            partySelection: item['party_selection']?.toString(),
          ),
        )
        .toList(growable: false);
  }

  Future<VoucherDues> voucherDues(
    String accessToken, {
    required VoucherType type,
    required int locationId,
    required int contactId,
    String? amount,
    int? voucherId,
  }) async {
    final uri = Uri.parse(ApiEndPoints.voucherDuesUrl).replace(
      queryParameters: {
        'type': type.code,
        'location_id': '$locationId',
        'contact_id': '$contactId',
        if (amount?.trim().isNotEmpty == true) 'amount': amount!.trim(),
        if (voucherId != null) 'voucher_id': '$voucherId',
      },
    );
    final data = await _getDataObject(uri, accessToken, 'voucher dues');
    return VoucherDues(
      due: data['due']?.toString() ?? '0.0000',
      advance: data['advance']?.toString(),
    );
  }

  Future<Voucher> saveVoucher(
    String accessToken,
    VoucherDraft draft, {
    int? id,
  }) async {
    final uri = Uri.parse(
      id == null ? ApiEndPoints.vouchersUrl : ApiEndPoints.voucherUrl(id),
    );
    final response = id == null
        ? await _client
              .post(
                uri,
                headers: _authorizedHeaders(accessToken, json: true),
                body: jsonEncode(draft.toJson()),
              )
              .timeout(const Duration(seconds: 20))
        : await _client
              .patch(
                uri,
                headers: _authorizedHeaders(accessToken, json: true),
                body: jsonEncode(draft.toJson()),
              )
              .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'voucher');
    return _voucherFromJson(_map(payload['data']));
  }

  Future<void> deleteVoucher(String accessToken, int id, int revision) async {
    final response = await _client
        .delete(
          Uri.parse(ApiEndPoints.voucherUrl(id)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({'revision': revision}),
        )
        .timeout(const Duration(seconds: 20));
    _requireObject(response, 'voucher deletion');
  }

  Future<VoucherConfiguration> voucherConfiguration(String accessToken) async {
    final data = await _getDataObject(
      Uri.parse(ApiEndPoints.voucherConfigurationUrl),
      accessToken,
      'voucher configuration',
    );
    return _voucherConfigurationFromJson(data);
  }

  Future<VoucherConfiguration> updateVoucherConfiguration(
    String accessToken,
    List<Map<String, Object?>> accounts,
  ) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.voucherConfigurationUrl),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({'accounts': accounts}),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'voucher configuration');
    return _voucherConfigurationFromJson(_map(payload['data']));
  }

  Future<List<StockItem>> stockReport(String accessToken) async {
    final data = await _getAllPages(
      Uri.parse(ApiEndPoints.stockReportUrl),
      accessToken,
      'stock report',
    );
    return data.map(_stockItemFromJson).toList(growable: false);
  }

  Future<({List<StockItem> items, int lastPage})> stockReportPage(
    String accessToken,
    int page,
  ) async {
    final response = await _client
        .get(
          Uri.parse(
            ApiEndPoints.stockReportUrl,
          ).replace(queryParameters: {'page': '$page'}),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, 'stock report');
    final data = json['data'];
    if (data is! List)
      throw const ApiException('Invalid stock report response.');
    final lastPage =
        int.tryParse(_map(json['meta'])['last_page']?.toString() ?? '') ?? 1;
    return (
      items: data
          .whereType<Map<String, dynamic>>()
          .map(_stockItemFromJson)
          .toList(growable: false),
      lastPage: lastPage < 1 ? 1 : lastPage,
    );
  }

  StockItem _stockItemFromJson(Map<String, dynamic> item) => StockItem(
    productId: item['product_id'].toString(),
    variationId: item['variation_id'].toString(),
    name: item['product']?.toString() ?? '',
    sku: item['sku']?.toString() ?? '',
    unit: item['unit']?.toString() ?? '',
    stock: _number(item['stock']).floor(),
    minimumStock: _number(item['alert_quantity']).floor(),
    unitPrice: _money(item['unit_price']),
    locationName: item['location_name']?.toString() ?? '',
  );

  Future<Map<String, dynamic>> report(
    String accessToken,
    String report,
    Map<String, String> parameters,
  ) async {
    final uri = Uri.parse(
      ApiEndPoints.reportUrl(report),
    ).replace(queryParameters: parameters);
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 30));
    return _requireObject(response, '$report report');
  }

  Future<({int total, int invoices})> salesHistorySummary(
    String accessToken, {
    String? startDate,
    String? endDate,
  }) async {
    final payload = await report(accessToken, 'sales', {
      'per_page': '1',
      if (startDate != null) 'start_date': startDate,
      if (endDate != null) 'end_date': endDate,
    });
    final summary = _map(payload['summary']);
    final invoices = int.tryParse('${summary['row_count']}');
    final amount = double.tryParse('${summary['final_total']}');
    if (invoices == null || amount == null || !amount.isFinite) {
      throw const ApiException('Invalid sales summary response.');
    }
    return (total: _money(summary['final_total']), invoices: invoices);
  }

  Future<List<Sale>> sales(
    String accessToken,
    List<Product> products,
    List<Customer> customers, {
    String? status,
    String? subStatus,
  }) async => (await salesPage(
    accessToken,
    products,
    customers,
    status: status ?? 'final',
    subStatus: subStatus,
  )).items;

  Future<({List<Sale> items, int lastPage, int total})> salesPage(
    String accessToken,
    List<Product> products,
    List<Customer> customers, {
    String status = 'final',
    String? subStatus,
    int page = 1,
    int perPage = 25,
    String? startDate,
    String? endDate,
  }) async {
    final uri = Uri.parse(ApiEndPoints.salesUrl).replace(
      queryParameters: {
        'per_page': '$perPage',
        'page': '$page',
        'status': status,
        'order_by_date': 'desc',
        if (startDate != null) 'start_date': startDate,
        if (endDate != null) 'end_date': endDate,
        if (subStatus != null && subStatus.isNotEmpty) 'sub_status': subStatus,
      },
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'sales');
    final data = payload['data'];
    if (data is! List) throw const ApiException('Invalid sales response.');
    final meta = _map(payload['meta']);
    final productById = {for (final item in products) item.id: item};
    final customerById = {for (final item in customers) item.id: item};
    final items = data
        .whereType<Map<String, dynamic>>()
        .map((item) => _saleFromJson(item, productById, customerById))
        .where(
          (sale) =>
              status != 'final' ||
              (sale.status == 'final' && !sale.isQuotation),
        )
        .toList(growable: false);
    return (
      items: items,
      lastPage:
          int.tryParse('${meta['last_page']}') ??
          (_map(payload['links'])['next'] == null ? page : page + 1),
      total: int.tryParse('${meta['total']}') ?? items.length,
    );
  }

  Future<List<Sale>> quotations(
    String token,
    List<Product> products,
    List<Customer> customers,
  ) async {
    final data = await _getAllPages(
      Uri.parse(ApiEndPoints.quotationsUrl),
      token,
      'quotations',
    );
    final productById = {for (final product in products) product.id: product};
    final customerById = {
      for (final customer in customers) customer.id: customer,
    };
    return data
        .map((item) => _saleFromJson(item, productById, customerById))
        .toList();
  }

  Future<List<QuotationEditLine>> quotationEditLines(
    String accessToken,
    String id,
  ) async {
    final data = await _getDataList(
      Uri.parse(ApiEndPoints.saleUrl(id)),
      accessToken,
      'quotation details',
    );
    final quotation = data
        .where((row) => row['id'].toString() == id)
        .firstOrNull;
    if (quotation == null ||
        quotation['status'] != 'draft' ||
        !(_bool(quotation['is_quotation']) ||
            quotation['sub_status'] == 'quotation')) {
      throw const ApiException('This quotation is no longer editable.');
    }
    final items = quotation['sell_lines'];
    if (items is! List || items.isEmpty) {
      throw const ApiException('No editable quotation lines were returned.');
    }
    final rawLines = items.map(_map).toList();
    final lines = <QuotationEditLine>[];
    for (final line in rawLines) {
      if (line['parent_sell_line_id'] != null ||
          line['children_type'] == 'modifier') {
        continue;
      }
      final lineId = int.tryParse('${line['id']}');
      final quantity = line['quantity']?.toString() ?? '';
      final price = line['unit_price_inc_tax']?.toString() ?? '';
      final count = double.tryParse(quantity);
      final amount = double.tryParse(price);
      if (lineId == null ||
          lineId <= 0 ||
          count == null ||
          !count.isFinite ||
          count <= 0 ||
          amount == null ||
          !amount.isFinite ||
          amount < 0) {
        throw const ApiException(
          'The ERP returned an incomplete quotation line.',
        );
      }
      final product = _map(line['product']);
      final variation = _map(line['variations'])['name']?.toString() ?? '';
      final name =
          product['name']?.toString() ?? 'Product #${line['product_id']}';
      lines.add((
        id: lineId,
        newProduct: null,
        name: variation.isEmpty || variation == 'DUMMY'
            ? name
            : '$name · $variation',
        quantity: quantity,
        unitPriceIncludingTax: price,
        modifiers: [
          for (final modifier
              in line['modifiers'] is List
                  ? (line['modifiers'] as List).map(_map)
                  : rawLines.where(
                      (child) =>
                          child['parent_sell_line_id']?.toString() ==
                              '$lineId' &&
                          child['children_type'] == 'modifier',
                    ))
            {
              'sell_line_id': modifier['sell_line_id'] ?? modifier['id'],
              'modifier_group_id':
                  modifier['modifier_group_id'] ?? modifier['product_id'],
              'variation_id': modifier['variation_id'],
              'quantity': modifier['quantity'],
              'unit_price_inc_tax': modifier['unit_price_inc_tax'],
            },
        ],
      ));
    }
    if (lines.isEmpty ||
        lines.map((line) => line.id).toSet().length != lines.length) {
      throw const ApiException('The ERP returned invalid quotation lines.');
    }
    return lines;
  }

  Future<int> updateQuotation(
    String accessToken,
    String id,
    List<QuotationEditLine> lines, {
    Map<String, String> details = const {},
    void Function(List<String>)? onUnconfirmedDetails,
  }) async {
    final response = await _client
        .put(
          Uri.parse(ApiEndPoints.saleUrl(id)),
          headers: _authorizedHeaders(accessToken, json: true),
          body: jsonEncode({
            'status': 'draft',
            'sub_status': 'quotation',
            'is_quotation': 1,
            ...details,
            'products': [
              for (final line in lines)
                {
                  if (line.newProduct case final product?) ...{
                    'product_id': int.parse(product.id),
                    'variation_id': int.parse(product.variationId),
                    'tax_rate_id': int.tryParse(product.taxId),
                  } else
                    'sell_line_id': line.id,
                  'quantity': double.parse(line.quantity),
                  'unit_price_inc_tax': double.parse(
                    line.unitPriceIncludingTax,
                  ),
                  if (line.modifiers.isNotEmpty) 'modifiers': line.modifiers,
                },
            ],
          }),
        )
        .timeout(const Duration(seconds: 30));
    final result = _requireObject(response, 'quotation update');
    final total = double.tryParse(
      '${_map(result['totals'])['final_total'] ?? result['final_total']}',
    );
    if (result['id']?.toString() != id ||
        total == null ||
        !total.isFinite ||
        total < 0) {
      throw const ApiException(
        'Unable to verify the updated quotation. Refresh the quotation list.',
      );
    }
    onUnconfirmedDetails?.call([
      for (final entry in details.entries)
        if ((result[entry.key]?.toString() ?? '') != entry.value) entry.key,
    ]);
    return (total * 100).round();
  }

  Future<List<Sale>> kitchenOrders({
    required String accessToken,
    required List<Product> products,
    required List<Customer> customers,
    required String locationId,
  }) async {
    final uri = Uri.parse(ApiEndPoints.salesUrl).replace(
      queryParameters: {
        'location_id': locationId,
        'per_page': '100',
        'order_by_date': 'desc',
      },
    );
    final data = await _getDataList(uri, accessToken, 'kitchen orders');
    final productById = {for (final item in products) item.id: item};
    final customerById = {for (final item in customers) item.id: item};
    return data
        .where((item) => _bool(item['is_kitchen_order']))
        .map((item) => _saleFromJson(item, productById, customerById))
        .toList(growable: false);
  }

  Future<void> deleteSale({
    required String accessToken,
    required String transactionId,
  }) => _catalogMutation(
    method: 'DELETE',
    url: ApiEndPoints.saleUrl(transactionId),
    accessToken: accessToken,
  );

  Future<List<SaleReturnRecord>> saleReturns(String accessToken) async {
    final uri = Uri.parse(
      ApiEndPoints.saleReturnsListUrl,
    ).replace(queryParameters: const {'per_page': '-1'});
    final data = await _getDataList(uri, accessToken, 'sale returns');
    return data
        .map((item) {
          final parent = _map(item['return_parent_sell']);
          final contact = _map(item['contact']);
          final parentContact = _map(parent['contact']);
          final payments = item['payment_lines'] as List? ?? const [];
          final payment = payments
              .whereType<Map<String, dynamic>>()
              .firstOrNull;
          return SaleReturnRecord(
            id: item['id']?.toString() ?? '',
            invoiceNo: item['invoice_no']?.toString() ?? '',
            parentSaleId:
                item['return_parent_id']?.toString() ??
                parent['id']?.toString() ??
                '',
            parentInvoiceNo: parent['invoice_no']?.toString() ?? '',
            createdAt:
                DateTime.tryParse(item['transaction_date']?.toString() ?? '') ??
                DateTime.now(),
            customerName:
                contact['name']?.toString() ??
                parentContact['name']?.toString() ??
                'Walk-In Customer',
            total: _money(item['final_total']).abs(),
            paymentStatus: item['payment_status']?.toString() ?? 'due',
            paymentMethod: payment?['method']?.toString() ?? 'due',
          );
        })
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> createSale({
    required String accessToken,
    required String locationId,
    String? cashRegisterId,
    required Customer customer,
    required List<CartLine> lines,
    String? paymentMethod,
    List<PaymentAllocation> payments = const [],
    required int total,
    required int grossDiscount,
    required String clientTransactionId,
    bool isCreditSale = false,
    bool isKitchenOrder = false,
    String? saleNote,
    String? orderTaxId,
    String grossDiscountType = 'fixed',
    double grossDiscountRate = 0,
    String status = 'final',
    String? tableId,
    String? serviceStaffId,
    String? serviceTypeId,
    bool isSuspended = false,
    bool isQuotation = false,
    String? quotationValidityDate,
    String? quotationTerms,
    String? quotationAttention,
    String? quotationDeliveryDate,
    String? quotationInvoiceDate,
    String? vehicleNumber,
    String? quotationAdvancePayment,
    QuotationAdvanceDraft? quotationAdvance,
    CustomerAdvance? customerAdvance,
    bool requestKitchenReceipt = false,
  }) async {
    final body = {
      'sells': [
        {
          'client_transaction_id': clientTransactionId,
          'location_id': int.parse(locationId),
          if (cashRegisterId != null && cashRegisterId.isNotEmpty)
            'cash_register_id': int.parse(cashRegisterId),
          'contact_id': int.parse(customer.id),
          'status': isQuotation ? 'draft' : status,
          if (isQuotation) 'sub_status': 'quotation',
          if (isQuotation) 'is_quotation': 1,
          if (quotationValidityDate?.trim().isNotEmpty == true)
            'quotation_validity_date': quotationValidityDate!.trim(),
          if (quotationTerms?.trim().isNotEmpty == true)
            'quotation_terms': quotationTerms!.trim(),
          if (quotationAttention?.trim().isNotEmpty == true)
            'quotation_attention': quotationAttention!.trim(),
          if (quotationDeliveryDate?.trim().isNotEmpty == true)
            'quotation_delivery_date': quotationDeliveryDate!.trim(),
          if (quotationInvoiceDate?.trim().isNotEmpty == true)
            'quotation_invoice_date': quotationInvoiceDate!.trim(),
          if (vehicleNumber?.trim().isNotEmpty == true)
            'vehicle_number': vehicleNumber!.trim(),
          if (quotationAdvancePayment?.trim().isNotEmpty == true)
            'quotation_advance_payment': quotationAdvancePayment!.trim(),
          if (quotationAdvance != null)
            'quotation_advance': quotationAdvance.toJson(),
          if (customerAdvance != null)
            'customer_advance': {
              'id': customerAdvance.id,
              'amount': customerAdvance.amount,
            },
          'tax_rate_id': orderTaxId == null || orderTaxId.isEmpty
              ? null
              : int.parse(orderTaxId),
          'is_kitchen_order': isKitchenOrder ? 1 : 0,
          if (isSuspended) 'is_suspend': 1,
          if (tableId?.isNotEmpty == true) 'table_id': int.parse(tableId!),
          if (serviceStaffId?.isNotEmpty == true)
            'service_staff_id': int.parse(serviceStaffId!),
          if (serviceTypeId?.isNotEmpty == true)
            'types_of_service_id': int.parse(serviceTypeId!),
          if (saleNote?.trim().isNotEmpty == true)
            'sale_note': saleNote!.trim(),
          'discount_type': grossDiscountType,
          'discount_amount': grossDiscountType == 'percentage'
              ? grossDiscountRate
              : grossDiscount / 100,
          if (isCreditSale && customer.payTermNumber.trim().isNotEmpty)
            'pay_term_number':
                int.tryParse(customer.payTermNumber) ?? customer.payTermNumber,
          if (isCreditSale && customer.payTermNumber.trim().isNotEmpty)
            'pay_term_type': customer.payTermType,
          'products': [
            for (final line in lines)
              {
                'product_id': int.parse(line.product.id),
                'variation_id': int.parse(line.product.variationId),
                'quantity': line.quantity.toStringAsFixed(4),
                // Connector sales are finalized from the tax-inclusive unit
                // price. Sending the exclusive value here makes the backend
                // calculate a different invoice total for inclusive products.
                'unit_price_inc_tax': (line.unitPriceIncludingTax / 100)
                    .toStringAsFixed(2),
                'tax_rate_id': line.product.taxId.isEmpty
                    ? null
                    : int.tryParse(line.product.taxId),
                'discount_type': 'fixed',
                'discount_amount': line.discount / 100,
                if (line.itemNote.trim().isNotEmpty)
                  'note': line.itemNote.trim(),
                if (line.modifiers.isNotEmpty)
                  'modifiers': [
                    for (final modifier in line.modifiers)
                      {
                        'modifier_group_id': int.parse(
                          modifier.modifierGroupId,
                        ),
                        'variation_id': int.parse(modifier.variationId),
                        'quantity': modifier.quantity,
                        'unit_price_inc_tax': modifier.unitPrice / 100,
                      },
                  ],
              },
          ],
          // Let the ERP calculate VAT from the discounted taxable base. The
          // client-calculation override treats submitted tax-inclusive line
          // totals as authoritative and can therefore apply VAT before an
          // order-level discount. Backend calculation is required for the
          // KSA/ZATCA discount-then-VAT rule.
          // Kitchen orders sent without a payment method stay due and do not
          // require a register. Bill & Pay supplies a method and register, so
          // its payment must be recorded just like a normal POS sale.
          if (!isQuotation &&
              !isCreditSale &&
              (!isKitchenOrder || paymentMethod != null) &&
              (customerAdvance == null || payments.isNotEmpty))
            'payments': payments.isNotEmpty
                ? [
                    for (final payment in payments)
                      {
                        'amount': payment.amount / 100,
                        'method': payment.method,
                        if (payment.reference.trim().isNotEmpty)
                          'note': payment.reference.trim(),
                      },
                  ]
                : [
                    {'amount': total / 100, 'method': paymentMethod ?? 'cash'},
                  ],
        },
      ],
    };
    return createSalePayload(
      accessToken: accessToken,
      sell: Map<String, dynamic>.from(body['sells']!.first),
      requestKitchenReceipt:
          requestKitchenReceipt &&
          isKitchenOrder &&
          status == 'final' &&
          !isSuspended &&
          !isQuotation &&
          !isCreditSale &&
          paymentMethod?.trim().isNotEmpty == true,
    );
  }

  Future<CustomerAdvancePage> customerAdvances(
    String accessToken, {
    required int contactId,
    required int locationId,
    int page = 1,
    int perPage = 100,
  }) async {
    final uri = Uri.parse(ApiEndPoints.customerAdvancesUrl).replace(
      queryParameters: {
        'contact_id': '$contactId',
        'location_id': '$locationId',
        'page': '$page',
        'per_page': '${perPage.clamp(1, 100)}',
      },
    );
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'customer advances');
    final meta = _map(payload['meta']);
    return CustomerAdvancePage(
      items: (payload['data'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (item) => _customerAdvanceFromJson(Map<String, dynamic>.from(item)),
          )
          .toList(growable: false),
      page: _number(meta['current_page']).toInt().clamp(1, 1 << 31),
      lastPage: _number(meta['last_page']).toInt().clamp(1, 1 << 31),
      total: _number(meta['total']).toInt(),
    );
  }

  Future<CustomerAdvance> syncCustomerAdvance(
    String accessToken,
    int id,
  ) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.customerAdvanceSyncUrl(id)),
          headers: _authorizedHeaders(accessToken, json: true),
        )
        .timeout(const Duration(seconds: 30));
    final payload = _requireObject(response, 'customer advance sync');
    return _customerAdvanceFromJson(_map(payload['data']));
  }

  CustomerAdvance _customerAdvanceFromJson(Map<String, dynamic> json) =>
      CustomerAdvance(
        id: _number(json['id']).toInt(),
        reference: json['reference']?.toString() ?? '',
        amount: json['amount']?.toString() ?? '0.00',
        remaining: json['remaining']?.toString() ?? '0.00',
        quotationId: json['quotation_id']?.toString(),
        zatcaStatus: json['zatca_status']?.toString() ?? '',
      );

  /// Replays a persisted kitchen sale using its original idempotency ID.
  Future<Map<String, dynamic>> createSalePayload({
    required String accessToken,
    required Map<String, dynamic> sell,
    bool requestKitchenReceipt = false,
  }) async {
    final uri = Uri.parse(ApiEndPoints.salesUrl);
    final headers = {
      ..._authorizedHeaders(accessToken),
      'Content-Type': 'application/json',
      if (requestKitchenReceipt) ..._receiptCheckoutHeaders,
    };
    final capture = startCheckoutCapture(uri, headers, sell);
    late final http.Response response;
    try {
      response = await _client
          .post(uri, headers: headers, body: jsonEncode({'sells': [sell]}))
          .timeout(const Duration(seconds: 30));
    } on TimeoutException catch (error, stackTrace) {
      _client.resetTransport();
      Error.throwWithStackTrace(
        const SaleConfirmationMissing(
          'The sale server did not respond within 30 seconds. Check Sales before retrying; the same transaction ID will be reused to prevent a duplicate sale.',
        ),
        stackTrace,
      );
    } catch (error, stackTrace) {
      if (!_isTransientAuthFailure(error)) rethrow;
      _client.resetTransport();
      Error.throwWithStackTrace(
        const SaleConfirmationMissing(
          'The sale server could not be reached. No confirmation was received; check Sales and retry.',
        ),
        stackTrace,
      );
    }
    capture?.finish(response.statusCode, null);
    final decoded = _decodeAny(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _apiMessage(decoded, 'Unable to create sale.'),
        statusCode: response.statusCode,
      );
    }
    Map<String, dynamic>? wrappedReceipt;
    void captureReceipt(Object? envelope) {
      if (!requestKitchenReceipt || envelope is! Map) return;
      final receipt = _map(envelope['receipt']);
      if (receipt.isNotEmpty) wrappedReceipt = receipt;
    }

    dynamic rawResult = decoded;
    captureReceipt(rawResult);
    if (rawResult is Map &&
        (rawResult['data'] is Map || rawResult['data'] is List)) {
      rawResult = rawResult['data'];
    }
    if (rawResult is List && rawResult.isNotEmpty) rawResult = rawResult.first;
    captureReceipt(rawResult);
    if (rawResult is Map && rawResult['0'] is Map) {
      rawResult = rawResult['0'];
    }
    if (rawResult is! Map) {
      throw const ApiException('Invalid create-sale response.');
    }
    var result = Map<String, dynamic>.from(rawResult);
    captureReceipt(result);
    if (result['original'] is Map) result = _map(result['original']);
    if (result['error'] != null || result['success'] == false) {
      throw ApiException(_apiMessage(result, 'Unable to create sale.'));
    }
    captureReceipt(result);
    capture?.finish(response.statusCode, result['transaction_id'] ?? result['id']);
    if (wrappedReceipt != null) result['receipt'] = wrappedReceipt;
    return result;
  }

  Future<Map<String, dynamic>> updateKitchenOrder({
    required String accessToken,
    required String transactionId,
    required String locationId,
    required Customer customer,
    required List<CartLine> lines,
    required String status,
    String? tableId,
    String? serviceStaffId,
    String? serviceTypeId,
    String? saleNote,
    int grossDiscount = 0,
    String? paymentMethod,
    bool suspended = false,
    String? finalizationKey,
  }) async {
    final body = {
      'location_id': int.parse(locationId),
      'contact_id': int.parse(customer.id),
      'status': status,
      'is_kitchen_order': 1,
      'is_suspend': suspended ? 1 : 0,
      if (tableId?.isNotEmpty == true) 'table_id': int.parse(tableId!),
      if (serviceStaffId?.isNotEmpty == true)
        'service_staff_id': int.parse(serviceStaffId!),
      if (serviceTypeId?.isNotEmpty == true)
        'types_of_service_id': int.parse(serviceTypeId!),
      if (saleNote?.trim().isNotEmpty == true) 'sale_note': saleNote!.trim(),
      'discount_type': 'fixed',
      'discount_amount': grossDiscount / 100,
      'products': [for (final line in lines) _kitchenLinePayload(line)],
      if (paymentMethod != null)
        'payments': [
          {
            'amount':
                (lines.fold<int>(0, (sum, line) => sum + line.total) -
                    grossDiscount) /
                100,
            'method': paymentMethod,
          },
        ],
    };
    final response = await _client
        .put(
          Uri.parse(ApiEndPoints.saleUrl(transactionId)),
          headers: {
            ..._authorizedHeaders(accessToken, json: true),
            if (finalizationKey != null && status == 'final' &&
                paymentMethod != null && !suspended) ...{
              ..._receiptCheckoutHeaders,
              'X-Connector-Finalization-Key': finalizationKey,
            },
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = _requireObject(response, 'kitchen order update');
    return _map(decoded['data'] ?? decoded);
  }

  Map<String, dynamic> _kitchenLinePayload(CartLine line) => {
    if (line.sellLineId?.isNotEmpty == true)
      'sell_line_id': int.parse(line.sellLineId!),
    'product_id': int.parse(line.product.id),
    'variation_id': int.parse(line.product.variationId),
    'quantity': line.quantity,
    'unit_price': line.unitPriceExcludingTax / 100,
    'discount_type': 'fixed',
    'discount_amount': line.discount / 100,
    if (line.itemNote.trim().isNotEmpty) 'note': line.itemNote.trim(),
    if (line.modifiers.isNotEmpty)
      'modifiers': [
        for (final modifier in line.modifiers)
          {
            'modifier_group_id': int.parse(modifier.modifierGroupId),
            'variation_id': int.parse(modifier.variationId),
            'quantity': modifier.quantity,
            'unit_price_inc_tax': modifier.unitPrice / 100,
          },
      ],
  };

  Future<Map<String, dynamic>> createSaleReturn({
    required String accessToken,
    required Sale sale,
    required Map<String, int> quantities,
  }) async {
    if (sale.serverId == null || sale.serverId!.isEmpty) {
      throw const ApiException('This sale has not been synchronized yet.');
    }
    final products = <Map<String, dynamic>>[];
    for (final line in sale.items) {
      final quantity = quantities[line.sellLineId];
      if (line.sellLineId == null || quantity == null || quantity <= 0) {
        continue;
      }
      if (quantity > line.returnableQuantity) {
        throw ApiException(
          'Return quantity exceeds the available quantity for ${line.product.name}.',
        );
      }
      products.add({
        'sell_line_id': int.parse(line.sellLineId!),
        'quantity': quantity,
        'unit_price_inc_tax': line.returnUnitPrice / 100,
      });
    }
    if (products.isEmpty) {
      throw const ApiException('Select at least one item to return.');
    }
    final body = {
      'transaction_id': int.parse(sale.serverId!),
      'discount_type': 'fixed',
      'discount_amount': 0,
      'products': products,
    };
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.saleReturnsUrl),
          headers: {
            ..._authorizedHeaders(accessToken),
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = _decodeAny(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _apiMessage(decoded, 'Unable to create the sale return.'),
        statusCode: response.statusCode,
        validationErrors: decoded is Map ? _map(decoded['errors']) : const {},
      );
    }
    if (decoded is! Map) {
      throw const ApiException('Invalid sale-return response.');
    }
    final result = Map<String, dynamic>.from(decoded);
    if (result['error'] != null || result['success'] == false) {
      throw ApiException(
        _apiMessage(result, 'Unable to create the sale return.'),
      );
    }
    return result;
  }

  static const _receiptLayoutHeaders = {
    'X-Connector-Receipt-Layout-Version': '1',
  };

  static const _receiptCheckoutHeaders = {
    'X-Connector-Receipt-Version': '1',
    ..._receiptLayoutHeaders,
  };

  Future<Uint8List> issuedReceiptAsset(
    String accessToken, String transactionId, String url,
  ) async {
    final receipt = Uri.parse('${ApiEndPoints.saleUrl(transactionId)}/receipt');
    final uri = Uri.parse(url);
    final segments = uri.pathSegments;
    if (!uri.hasAuthority || uri.origin != receipt.origin ||
        uri.userInfo.isNotEmpty ||
        segments.length != receipt.pathSegments.length + 2 ||
        !uri.path.startsWith('${receipt.path}/assets/') ||
        segments.last.isEmpty || segments.last.contains('/')) {
      throw const FormatException('Invalid issued receipt asset URL.');
    }
    final request = http.Request('GET', uri)..followRedirects = false;
    request.headers.addAll(_authorizedHeaders(accessToken));
    final response = await _client.send(request).timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) {
      await response.stream.drain<void>().timeout(const Duration(seconds: 5));
      throw const ApiException('Unable to download issued receipt asset.');
    }
    const maxBytes = 10 * 1024 * 1024;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(const Duration(seconds: 5))) {
      if (bytes.length + chunk.length > maxBytes) {
        throw const FormatException('Issued receipt asset is too large.');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  Future<ErpInvoicePdf> issuedReceiptPdf(String token, String id) => _invoicePdf(
    token,
    '${ApiEndPoints.saleUrl(id)}/receipt/pdf',
    'invoice-$id.pdf',
  );

  Future<Map<String, dynamic>> issuedSaleReceipt(
    String accessToken, {
    required String transactionId,
  }) async {
    final response = await _client
        .get(
          Uri.parse(
            '${ApiEndPoints.salesUrl}/${Uri.encodeComponent(transactionId)}/receipt',
          ),
          headers: {..._authorizedHeaders(accessToken), ..._receiptCheckoutHeaders},
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'Issued sale receipt');
    final receipt = _map(_map(root['data'])['receipt']);
    if (receipt.isEmpty) {
      throw const ApiException('Invalid issued sale receipt response.');
    }
    return receipt;
  }

  Future<ZatcaIntegrationStatus> zatcaStatus(String accessToken) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.zatcaStatusUrl),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'ZATCA status');
    final data = _map(root['data']);
    final totals = _map(data['totals']);
    final rawLocations = data['locations'];
    return ZatcaIntegrationStatus(
      installed: data['installed'] == true || data['installed'] == 1,
      subscriptionEnabled:
          data['subscription_enabled'] == true ||
          data['subscription_enabled'] == 1,
      syncFrequency: data['sync_frequency']?.toString() ?? 'disable',
      version: data['version']?.toString(),
      locations: rawLocations is List
          ? rawLocations
                .whereType<Map>()
                .map((raw) {
                  final item = Map<String, dynamic>.from(raw);
                  return ZatcaLocationStatus(
                    id: item['id'].toString(),
                    name: item['name']?.toString() ?? 'Location',
                    configured:
                        item['configured'] == true || item['configured'] == 1,
                    portalMode: item['portal_mode']?.toString(),
                    syncFrom: item['sync_from_datetime']?.toString(),
                  );
                })
                .toList(growable: false)
          : const [],
      totals: ZatcaTotals(
        pending: _number(totals['pending']).round(),
        success: _number(totals['success']).round(),
        failed: _number(totals['failed']).round(),
      ),
    );
  }

  Future<ZatcaLocationStatus> onboardZatca({
    required String accessToken,
    required String locationId,
    required ZatcaOnboardingDraft draft,
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.zatcaOnboardingUrl(locationId)),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode(draft.toJson()),
        )
        .timeout(const Duration(seconds: 60));
    final root = _requireObject(response, 'ZATCA device onboarding');
    final data = _map(root['data']);
    return ZatcaLocationStatus(
      id: data['location_id']?.toString() ?? locationId,
      name: data['name']?.toString() ?? 'Location',
      configured: data['configured'] == true || data['configured'] == 1,
      portalMode: data['portal_mode']?.toString(),
      syncFrom: data['sync_from_datetime']?.toString(),
    );
  }

  Future<ZatcaInvoiceStatus> zatcaInvoiceStatus(
    String accessToken,
    String saleId,
  ) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.zatcaInvoiceUrl(saleId)),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'ZATCA invoice status');
    final data = _map(root['data']);
    return ZatcaInvoiceStatus(
      saleId: data['sale_id']?.toString() ?? saleId,
      invoiceNo: data['invoice_no']?.toString() ?? '',
      status: data['zatca_status']?.toString() ?? 'pending',
      document: _zatcaDocument(data['document']),
    );
  }

  Future<ZatcaOperationResult> syncZatcaInvoice(
    String accessToken,
    String saleId,
  ) => _syncZatca(accessToken, ApiEndPoints.zatcaInvoiceSyncUrl(saleId));

  Future<ZatcaOperationResult> syncZatcaReturn(
    String accessToken,
    String returnId,
  ) => _syncZatca(accessToken, ApiEndPoints.zatcaReturnSyncUrl(returnId));

  Future<ZatcaOperationResult> _syncZatca(
    String accessToken,
    String url,
  ) async {
    final response = await _client
        .post(Uri.parse(url), headers: _jsonHeaders(accessToken))
        .timeout(const Duration(seconds: 60));
    final decoded = _decodeAny(response.body);
    if (decoded is! Map)
      throw const ApiException('Invalid ZATCA sync response.');
    final root = Map<String, dynamic>.from(decoded);
    if ((response.statusCode < 200 || response.statusCode >= 300) &&
        response.statusCode != 409) {
      throw ApiException(
        _apiMessage(root, 'Unable to sync with ZATCA.'),
        statusCode: response.statusCode,
      );
    }
    final data = _map(root['data']);
    return ZatcaOperationResult(
      success: root['success'] == true || root['success'] == 1,
      message: root['message']?.toString() ?? 'ZATCA sync completed.',
      status: data['zatca_status']?.toString() ?? 'pending',
    );
  }

  Future<ZatcaQrPayload> zatcaQr(String accessToken, String saleId) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.zatcaInvoiceQrUrl(saleId)),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final root = _requireObject(response, 'ZATCA QR');
    final data = _map(root['data']);
    return ZatcaQrPayload(
      saleId: data['sale_id']?.toString() ?? saleId,
      value: data['qr_value']?.toString() ?? '',
      format: data['format']?.toString() ?? 'base64_tlv',
    );
  }

  Future<ZatcaDownload> downloadZatcaXml(String accessToken, String saleId) =>
      _zatcaDownload(
        accessToken,
        ApiEndPoints.zatcaInvoiceXmlUrl(saleId),
        'zatca-$saleId.xml',
      );

  Future<ZatcaDownload> downloadZatcaPdf(String accessToken, String saleId) =>
      _zatcaDownload(
        accessToken,
        ApiEndPoints.zatcaInvoicePdfUrl(saleId),
        'zatca-$saleId.pdf',
      );

  Future<ZatcaPage> zatcaInvoices(String accessToken, ZatcaListFilter filter) =>
      _zatcaTransactions(accessToken, ApiEndPoints.zatcaInvoicesUrl, filter);

  Future<ZatcaPage> zatcaReturns(String accessToken, ZatcaListFilter filter) =>
      _zatcaTransactions(accessToken, ApiEndPoints.zatcaReturnsUrl, filter);

  Future<ZatcaPage> _zatcaTransactions(
    String accessToken,
    String url,
    ZatcaListFilter filter,
  ) async {
    final response = await _client
        .get(
          Uri.parse(url).replace(queryParameters: filter.toQuery()),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 30));
    final root = _requireObject(response, 'ZATCA transactions');
    final meta = _map(root['meta']);
    final raw = root['data'];
    final items = raw is List
        ? raw
              .whereType<Map>()
              .map((entry) {
                final item = Map<String, dynamic>.from(entry);
                final customer = _map(item['customer']);
                return ZatcaTransaction(
                  id: item['id']?.toString() ?? '',
                  invoiceNo: item['invoice_no']?.toString() ?? '',
                  status: item['zatca_status']?.toString() ?? 'pending',
                  transactionDate: item['transaction_date']?.toString() ?? '',
                  total: _number(item['final_total']),
                  locationId: item['location_id']?.toString(),
                  locationName: item['location_name']?.toString(),
                  customerName: customer['name']?.toString(),
                  customerMobile: customer['mobile']?.toString(),
                  parentSaleId: item['parent_sale_id']?.toString(),
                  parentInvoiceNo: item['parent_invoice_no']?.toString(),
                  document: _zatcaDocument(item['document']),
                );
              })
              .toList(growable: false)
        : const <ZatcaTransaction>[];
    return ZatcaPage(
      items: items,
      currentPage: _number(meta['current_page']).round().clamp(1, 999999),
      lastPage: _number(meta['last_page']).round().clamp(1, 999999),
      perPage: _number(meta['per_page']).round(),
      total: _number(meta['total']).round(),
    );
  }

  Future<ZatcaInvoiceStatus> zatcaReturnStatus(
    String accessToken,
    String returnId,
  ) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.zatcaReturnUrl(returnId)),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final data = _map(_requireObject(response, 'ZATCA return status')['data']);
    return ZatcaInvoiceStatus(
      saleId: data['return_id']?.toString() ?? returnId,
      invoiceNo: data['invoice_no']?.toString() ?? '',
      status: data['zatca_status']?.toString() ?? 'pending',
      document: _zatcaDocument(data['document']),
    );
  }

  Future<ZatcaBulkResult> syncZatcaInvoicesBulk(
    String accessToken,
    List<String> ids,
  ) => _syncZatcaBulk(accessToken, ApiEndPoints.zatcaInvoicesBulkSyncUrl, ids);

  Future<ZatcaBulkResult> syncZatcaReturnsBulk(
    String accessToken,
    List<String> ids,
  ) => _syncZatcaBulk(accessToken, ApiEndPoints.zatcaReturnsBulkSyncUrl, ids);

  Future<ZatcaBulkResult> _syncZatcaBulk(
    String accessToken,
    String url,
    List<String> ids,
  ) async {
    final response = await _client
        .post(
          Uri.parse(url),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode({'invoice_ids': ids.map(int.parse).toList()}),
        )
        .timeout(const Duration(seconds: 120));
    final root = _requireObject(response, 'ZATCA bulk sync');
    final summary = _map(root['summary']);
    final raw = root['data'];
    return ZatcaBulkResult(
      requested: _number(summary['requested']).round(),
      successful: _number(summary['successful']).round(),
      failed: _number(summary['failed']).round(),
      results: raw is List
          ? raw
                .whereType<Map>()
                .map((entry) {
                  final item = Map<String, dynamic>.from(entry);
                  return ZatcaOperationResult(
                    success: item['success'] == true || item['success'] == 1,
                    message: item['message']?.toString() ?? 'Sync completed.',
                    status: item['zatca_status']?.toString() ?? 'pending',
                  );
                })
                .toList(growable: false)
          : const [],
    );
  }

  Future<ZatcaQrPayload> zatcaReturnQr(String accessToken, String returnId) =>
      _zatcaQrAt(
        accessToken,
        ApiEndPoints.zatcaReturnQrUrl(returnId),
        returnId,
      );

  Future<ZatcaQrPayload> _zatcaQrAt(
    String accessToken,
    String url,
    String id,
  ) async {
    final response = await _client
        .get(Uri.parse(url), headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final data = _map(_requireObject(response, 'ZATCA QR')['data']);
    return ZatcaQrPayload(
      saleId:
          data['return_id']?.toString() ?? data['sale_id']?.toString() ?? id,
      value: data['qr_value']?.toString() ?? '',
      format: data['format']?.toString() ?? 'base64_tlv',
    );
  }

  Future<ZatcaDownload> downloadZatcaReturnXml(
    String accessToken,
    String returnId,
  ) => _zatcaDownload(
    accessToken,
    ApiEndPoints.zatcaReturnXmlUrl(returnId),
    'zatca-return-$returnId.xml',
  );

  Future<ZatcaDownload> downloadZatcaReturnPdf(
    String accessToken,
    String returnId,
  ) => _zatcaDownload(
    accessToken,
    ApiEndPoints.zatcaReturnPdfUrl(returnId),
    'zatca-return-$returnId.pdf',
  );

  Future<ZatcaSettings> zatcaSettings(String accessToken) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.zatcaSettingsUrl),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    return _zatcaSettings(
      _map(_requireObject(response, 'ZATCA settings')['data']),
    );
  }

  Future<ZatcaSettings> updateZatcaSettings(
    String accessToken,
    Map<String, dynamic> changes,
  ) async {
    final response = await _client
        .patch(
          Uri.parse(ApiEndPoints.zatcaSettingsUrl),
          headers: _jsonHeaders(accessToken),
          body: jsonEncode(changes),
        )
        .timeout(const Duration(seconds: 30));
    return _zatcaSettings(
      _map(_requireObject(response, 'ZATCA settings update')['data']),
    );
  }

  ZatcaSettings _zatcaSettings(Map<String, dynamic> data) {
    final raw = data['locations'];
    return ZatcaSettings(
      syncFrequency: data['sync_frequency']?.toString() ?? 'disable',
      disableDiscount:
          data['disable_discount'] == true || data['disable_discount'] == 1,
      disableOrderTax:
          data['disable_order_tax'] == true || data['disable_order_tax'] == 1,
      defaultSalesDiscount: _number(data['default_sales_discount']),
      locations: raw is List
          ? raw
                .whereType<Map>()
                .map((entry) {
                  final item = Map<String, dynamic>.from(entry);
                  return ZatcaSettingLocation(
                    id: item['location_id']?.toString() ?? '',
                    name: item['location_name']?.toString() ?? 'Location',
                    syncFrom: item['sync_from_datetime']?.toString(),
                  );
                })
                .toList(growable: false)
          : const [],
    );
  }

  Future<ZatcaSyncSummary> zatcaSyncSummary(String accessToken) async {
    final response = await _client
        .get(
          Uri.parse(ApiEndPoints.zatcaSyncSummaryUrl),
          headers: _authorizedHeaders(accessToken),
        )
        .timeout(const Duration(seconds: 20));
    final data = _map(_requireObject(response, 'ZATCA sync summary')['data']);
    return ZatcaSyncSummary(
      totalInvoices: _number(data['total_invoices']).round(),
      pending: _number(data['pending_not_synced']).round(),
      successful: _number(data['successful']).round(),
      failed: _number(data['failed']).round(),
      developerSynced: _number(data['developer_synced']).round(),
      simulationSynced: _number(data['simulation_synced']).round(),
    );
  }

  Future<ZatcaDownload> _zatcaDownload(
    String accessToken,
    String url,
    String fallbackName,
  ) async {
    final response = await _client
        .get(Uri.parse(url), headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 60));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _apiMessage(
          _decodeAny(response.body),
          'Unable to download ZATCA document.',
        ),
        statusCode: response.statusCode,
      );
    }
    final disposition = response.headers['content-disposition'] ?? '';
    final match = RegExp('filename="?([^";]+)').firstMatch(disposition);
    return ZatcaDownload(
      bytes: response.bodyBytes,
      fileName: match?.group(1) ?? fallbackName,
    );
  }

  ZatcaDocumentInfo? _zatcaDocument(dynamic raw) {
    final item = _map(raw);
    if (item.isEmpty) return null;
    return ZatcaDocumentInfo(
      id: item['id']?.toString() ?? '',
      status: item['status']?.toString() ?? 'pending',
      sentToZatca: item['sent_to_zatca'] == true || item['sent_to_zatca'] == 1,
      icv: item['icv']?.toString(),
      uuid: item['uuid']?.toString(),
      portalMode: item['portal_mode']?.toString(),
      signingTime: item['signing_time']?.toString(),
    );
  }

  Future<Customer> createCustomer({
    required String accessToken,
    required String name,
    required String mobile,
    String email = '',
    String taxNumber = '',
    String businessName = '',
    String commercialRegistrationNumber = '',
    String addressLine1 = '',
    String addressLine2 = '',
    String city = '',
    String state = '',
    String country = '',
    String zipCode = '',
    String landmark = '',
    String streetName = '',
    String buildingNumber = '',
    String additionalNumber = '',
    String customField1 = '',
    String customField2 = '',
    String customField3 = '',
    String customField4 = '',
    String contactId = '',
    String prefix = '',
    String middleName = '',
    String lastName = '',
    String alternateNumber = '',
    String landline = '',
    String dateOfBirth = '',
    String customerGroupId = '',
    String payTermNumber = '',
    String payTermType = 'days',
    String shippingAddress = '',
    String position = '',
  }) async {
    final response = await _client
        .post(
          Uri.parse(ApiEndPoints.customersUrl),
          headers: {
            ..._authorizedHeaders(accessToken),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'type': 'customer',
            'first_name': name,
            'mobile': mobile,
            if (contactId.isNotEmpty) 'contact_id': contactId,
            if (prefix.isNotEmpty) 'prefix': prefix,
            if (middleName.isNotEmpty) 'middle_name': middleName,
            if (lastName.isNotEmpty) 'last_name': lastName,
            if (alternateNumber.isNotEmpty) 'alternate_number': alternateNumber,
            if (landline.isNotEmpty) 'landline': landline,
            if (dateOfBirth.isNotEmpty) 'dob': dateOfBirth,
            if (customerGroupId.isNotEmpty)
              'customer_group_id': customerGroupId,
            if (payTermNumber.isNotEmpty) 'pay_term_number': payTermNumber,
            if (payTermNumber.isNotEmpty) 'pay_term_type': payTermType,
            if (shippingAddress.isNotEmpty) 'shipping_address': shippingAddress,
            if (position.isNotEmpty) 'position': position,
            if (email.isNotEmpty) 'email': email,
            if (taxNumber.isNotEmpty) 'tax_number': taxNumber,
            if (businessName.isNotEmpty) 'supplier_business_name': businessName,
            if (commercialRegistrationNumber.isNotEmpty)
              'commercial_registration_number': commercialRegistrationNumber,
            if (addressLine1.isNotEmpty) 'address_line_1': addressLine1,
            if (addressLine2.isNotEmpty) 'address_line_2': addressLine2,
            if (city.isNotEmpty) 'city': city,
            if (state.isNotEmpty) 'state': state,
            if (country.isNotEmpty) 'country': country,
            if (zipCode.isNotEmpty) 'zip_code': zipCode,
            if (landmark.isNotEmpty) 'land_mark': landmark,
            if (streetName.isNotEmpty) 'street_name': streetName,
            if (buildingNumber.isNotEmpty) 'building_number': buildingNumber,
            if (additionalNumber.isNotEmpty)
              'additional_number': additionalNumber,
            if (customField1.isNotEmpty) 'custom_field1': customField1,
            if (customField2.isNotEmpty) 'custom_field2': customField2,
            if (customField3.isNotEmpty) 'custom_field3': customField3,
            if (customField4.isNotEmpty) 'custom_field4': customField4,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'customer');
    return _customerFromJson(_map(payload['data']));
  }

  Future<Customer> updateCustomer({
    required String accessToken,
    required Customer customer,
    required String name,
    required String mobile,
    String email = '',
    String taxNumber = '',
    String businessName = '',
    String commercialRegistrationNumber = '',
    String addressLine1 = '',
    String addressLine2 = '',
    String city = '',
    String state = '',
    String country = '',
    String zipCode = '',
    String landmark = '',
    String streetName = '',
    String buildingNumber = '',
    String additionalNumber = '',
    String customField1 = '',
    String customField2 = '',
    String customField3 = '',
    String customField4 = '',
    String contactId = '',
    String prefix = '',
    String middleName = '',
    String lastName = '',
    String alternateNumber = '',
    String landline = '',
    String dateOfBirth = '',
    String customerGroupId = '',
    String payTermNumber = '',
    String payTermType = 'days',
    String shippingAddress = '',
    String position = '',
  }) async {
    final response = await _client
        .put(
          Uri.parse('${ApiEndPoints.customersUrl}/${customer.id}'),
          headers: {
            ..._authorizedHeaders(accessToken),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'type': 'customer',
            'first_name': name,
            'mobile': mobile,
            'contact_id': contactId,
            'prefix': prefix,
            'middle_name': middleName,
            'last_name': lastName,
            'alternate_number': alternateNumber,
            'landline': landline,
            'dob': dateOfBirth,
            'customer_group_id': customerGroupId,
            'pay_term_number': payTermNumber,
            'pay_term_type': payTermType,
            'shipping_address': shippingAddress,
            'position': position,
            'email': email,
            'tax_number': taxNumber,
            'supplier_business_name': businessName,
            'commercial_registration_number': commercialRegistrationNumber,
            'address_line_1': addressLine1,
            'address_line_2': addressLine2,
            'city': city,
            'state': state,
            'country': country,
            'zip_code': zipCode,
            'land_mark': landmark,
            'street_name': streetName,
            'building_number': buildingNumber,
            'additional_number': additionalNumber,
            'custom_field1': customField1,
            'custom_field2': customField2,
            'custom_field3': customField3,
            'custom_field4': customField4,
          }),
        )
        .timeout(const Duration(seconds: 20));
    final payload = _requireObject(response, 'customer');
    final returned = _customerFromJson(_map(payload['data']));
    // Some Connector deployments return a lightweight or stale contact object
    // after an update. The request was accepted, so keep the submitted values
    // in local state rather than replacing them with missing response fields.
    return Customer(
      id: returned.id.isNotEmpty ? returned.id : customer.id,
      name: name,
      phone: mobile,
      email: email,
      taxNumber: taxNumber,
      businessName: businessName,
      commercialRegistrationNumber: commercialRegistrationNumber,
      addressLine1: addressLine1,
      addressLine2: addressLine2,
      city: city,
      state: state,
      country: country,
      zipCode: zipCode,
      landmark: landmark,
      streetName: streetName,
      buildingNumber: buildingNumber,
      additionalNumber: additionalNumber,
      customField1: customField1,
      customField2: customField2,
      customField3: customField3,
      customField4: customField4,
      contactId: contactId,
      prefix: prefix,
      middleName: middleName,
      lastName: lastName,
      alternateNumber: alternateNumber,
      landline: landline,
      dateOfBirth: dateOfBirth,
      customerGroupId: customerGroupId,
      payTermNumber: payTermNumber,
      payTermType: payTermType,
      shippingAddress: shippingAddress,
      position: position,
    );
  }

  Map<String, String> _authorizedHeaders(
    String accessToken, {
    bool json = false,
  }) => {
    'Accept': 'application/json',
    'Authorization': 'Bearer $accessToken',
    if (json) 'Content-Type': 'application/json',
  };

  Product _productFromJson(Map<String, dynamic> json) {
    final variationGroups = json['product_variations'];
    final variationGroup = variationGroups is List && variationGroups.isNotEmpty
        ? variationGroups.first as Map<String, dynamic>
        : const <String, dynamic>{};
    final variations = variationGroup['variations'];
    final variation = variations is List && variations.isNotEmpty
        ? variations.first as Map<String, dynamic>
        : const <String, dynamic>{};
    final locationDetails = variation['variation_location_details'];
    final stock = locationDetails is List
        ? locationDetails.whereType<Map<String, dynamic>>().fold<double>(
            0,
            (sum, item) => sum + _number(item['qty_available']),
          )
        : 0.0;
    final category = json['category'];
    final categoryId =
        _map(category)['id']?.toString() ??
        json['category_id']?.toString() ??
        '';
    final sku = json['sku']?.toString() ?? '';
    final productTax = _map(json['product_tax']);
    return Product(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      nameEn: json['name_en']?.toString() ?? '',
      nameAr: json['name_ar']?.toString() ?? '',
      sku: sku,
      barcode: sku,
      categoryId: categoryId,
      purchasePrice: (_number(variation['dpp_inc_tax']) * 100).round(),
      sellingPrice: (_number(variation['sell_price_inc_tax']) * 100).round(),
      stock: stock,
      minimumStock: _number(json['alert_quantity']).floor(),
      variationId: variation['id']?.toString() ?? '',
      taxPercent: _number(productTax['amount']),
      sellingPriceIncludesTax: true,
      unit: (json['unit'] is Map<String, dynamic>)
          ? (json['unit']['short_name']?.toString() ?? 'pc')
          : 'pc',
      unitId:
          _map(json['unit'])['id']?.toString() ??
          json['unit_id']?.toString() ??
          '',
      taxId: productTax['id']?.toString() ?? json['tax']?.toString() ?? '',
      active: json['is_inactive'] != 1,
      imageUrl: json['image_url']?.toString() ?? '',
      modifierGroupsOrderVersion: _number(
        json['modifier_groups_order_version'] ??
            json['modifier_group_order_version'] ??
            1,
      ).round(),
      editDetails: ProductEditDetails(
        purchasePrice: variation['default_purchase_price'] == null
            ? null
            : _money(variation['default_purchase_price']),
        purchasePriceIncTax: variation['dpp_inc_tax'] == null
            ? null
            : _money(variation['dpp_inc_tax']),
        sellingPrice: variation['default_sell_price'] == null
            ? null
            : _money(variation['default_sell_price']),
        sellingPriceIncTax: variation['sell_price_inc_tax'] == null
            ? null
            : _money(variation['sell_price_inc_tax']),
        profitPercent: variation['profit_percent'] == null
            ? null
            : _number(variation['profit_percent']),
        brandId:
            _map(json['brand'])['id']?.toString() ??
            json['brand_id']?.toString() ??
            '',
        subCategoryId:
            _map(json['sub_category'])['id']?.toString() ??
            json['sub_category_id']?.toString() ??
            '',
        barcodeType: json['barcode_type']?.toString() ?? 'C128',
        taxType: json['tax_type']?.toString() ?? 'exclusive',
        manageStock: _bool(json['enable_stock'], fallback: true),
        enableSerialNumber: _bool(json['enable_sr_no']),
        notForSelling: _bool(json['not_for_selling']),
        locationIds: (json['product_locations'] as List? ?? const [])
            .map((item) => item is Map ? item['id'] : item)
            .where((id) => id != null)
            .map((id) => id.toString())
            .toList(growable: false),
        description: json['product_description']?.toString() ?? '',
        weight: json['weight']?.toString() ?? '',
        preparationMinutes: int.tryParse(
          json['preparation_time_in_minutes']?.toString() ?? '',
        ),
      ),
      modifierGroups: _modifierGroupsFromJson(json['modifier_groups']),
    );
  }

  List<ModifierGroup> _modifierGroupsFromJson(dynamic value) =>
      (value as List? ?? const [])
          .whereType<Map>()
          .map((raw) {
            final group = Map<String, dynamic>.from(raw);
            final maximum = group['max_selections'];
            return ModifierGroup(
              id: group['id']?.toString() ?? '',
              name: group['name']?.toString() ?? '',
              isActive: _bool(group['is_active'], fallback: true),
              isRequired: _bool(group['is_required']),
              minSelections: _number(group['min_selections']).round(),
              maxSelections: maximum == null ? null : _number(maximum).round(),
              sortOrder: _number(group['sort_order']).round(),
              orderVersion: _number(
                group['order_version'] ?? group['ordering_version'] ?? 1,
              ).round(),
              optionsOrderVersion: _number(
                group['options_order_version'] ??
                    group['option_order_version'] ??
                    1,
              ).round(),
              options: (group['options'] as List? ?? const [])
                  .whereType<Map>()
                  .map((rawOption) {
                    final option = Map<String, dynamic>.from(rawOption);
                    return ModifierOption(
                      variationId: option['variation_id']?.toString() ?? '',
                      name: option['name']?.toString() ?? '',
                      subSku: option['sub_sku']?.toString() ?? '',
                      isActive: _bool(option['is_active'], fallback: true),
                      isAvailable: _bool(
                        option['is_available'],
                        fallback: true,
                      ),
                      priceAdjustment: _money(option['price_adjustment']),
                      priceIncludesTax: _bool(
                        option['price_includes_tax'],
                        fallback: true,
                      ),
                      sortOrder: _number(option['sort_order']).round(),
                    );
                  })
                  .toList(growable: false),
            );
          })
          .where((group) => group.id.isNotEmpty)
          .toList(growable: false);

  List<SelectedModifier> _selectedModifiersFromJson(dynamic value) =>
      (value as List? ?? const [])
          .whereType<Map>()
          .map((raw) {
            final item = Map<String, dynamic>.from(raw);
            return SelectedModifier(
              modifierGroupId:
                  (item['modifier_group_id'] ?? item['modifier_set_id'])
                      ?.toString() ??
                  '',
              modifierGroupName: item['modifier_group_name']?.toString() ?? '',
              variationId: item['variation_id']?.toString() ?? '',
              name: (item['name'] ?? item['variation'])?.toString() ?? '',
              quantity: _number(item['quantity']).round().clamp(1, 999999),
              unitPrice: _money(
                item['unit_price_inc_tax'] ?? item['price_adjustment'],
              ),
              sellLineId: item['sell_line_id']?.toString(),
            );
          })
          .where((item) => item.variationId.isNotEmpty)
          .toList(growable: false);

  bool _bool(dynamic value, {bool fallback = false}) {
    if (value == null) return fallback;
    if (value is bool) return value;
    if (value is num) return value != 0;
    return const {'true', '1', 'yes'}.contains(value.toString().toLowerCase());
  }

  double _number(dynamic value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;

  int _money(dynamic value) => (_number(value) * 100).round();

  Voucher _voucherFromJson(Map<String, dynamic> json) {
    final operationDate = DateTime.tryParse(
      json['operation_date']?.toString() ?? '',
    );
    return Voucher(
      id: _number(json['id']).toInt(),
      type: VoucherType.fromCode(json['type']?.toString() ?? ''),
      reference: (json['ref_no'] ?? json['reference'])?.toString() ?? '',
      revision: _number(json['revision']).toInt(),
      submissionKey: json['submission_key']?.toString() ?? '',
      operationDate: operationDate ?? DateTime.now(),
      locationId: _number(json['location_id']).toInt(),
      partyMode: json['party_mode']?.toString() ?? 'none',
      contactId: json['contact_id'] == null
          ? null
          : _number(json['contact_id']).toInt(),
      payeeName: json['payee_name']?.toString(),
      partyLabel: json['party_label']?.toString(),
      cashAccountId: _number(json['cash_account_id']).toInt(),
      counterAccountId: _number(json['counter_account_id']).toInt(),
      amount: json['amount']?.toString() ?? '0.0000',
      advanceAmount: json['advance_amount']?.toString() ?? '0.0000',
      paymentMethod: json['payment_method']?.toString(),
      paymentReference: json['payment_reference']?.toString(),
      partySelection: json['party_selection']?.toString(),
      description: json['description']?.toString(),
      note: json['note']?.toString(),
      lines: (json['lines'] as List? ?? const [])
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw))
          .map(
            (line) => VoucherLine(
              accountId: _number(line['account_id']).toInt(),
              type: line['type']?.toString() ?? '',
              amount: line['amount']?.toString() ?? '0.0000',
            ),
          )
          .toList(growable: false),
      allocations: (json['allocations'] as List? ?? const [])
          .whereType<Map>()
          .map((raw) => Map<String, dynamic>.from(raw))
          .map(
            (allocation) => VoucherAllocation(
              transactionId: _number(allocation['transaction_id']).toInt(),
              amount: allocation['amount']?.toString() ?? '0.0000',
              invoiceNo: allocation['invoice_no']?.toString(),
              reference: allocation['ref_no']?.toString(),
            ),
          )
          .toList(growable: false),
    );
  }

  VoucherAccount _voucherAccountFromJson(Map<String, dynamic> item) =>
      VoucherAccount(
        id: _number(item['id']).toInt(),
        name: item['name']?.toString() ?? '',
        primaryType: item['primary_type']?.toString() ?? '',
        cashKind: item['cash_kind']?.toString(),
        glCode: item['gl_code']?.toString(),
        displayName: item['display_name']?.toString(),
        partySelection: item['party_selection']?.toString(),
      );

  VoucherConfiguration _voucherConfigurationFromJson(
    Map<String, dynamic> data,
  ) => VoucherConfiguration(
    accounts: (data['accounts'] as List? ?? const [])
        .whereType<Map>()
        .map((raw) => Map<String, dynamic>.from(raw))
        .map(
          (item) => VoucherConfigurationAccount(
            id: _number(item['id']).toInt(),
            name: item['name']?.toString() ?? '',
            active: _bool(item['active'] ?? item['is_active'], fallback: true),
            kind: item['voucher_cash_kind']?.toString(),
            coreAccountId: item['voucher_payment_account_id'] == null
                ? null
                : _number(item['voucher_payment_account_id']).toInt(),
          ),
        )
        .toList(growable: false),
    coreAccounts: (data['core_accounts'] as List? ?? const [])
        .whereType<Map>()
        .map((raw) => Map<String, dynamic>.from(raw))
        .map(
          (item) => VoucherCoreAccount(
            id: _number(item['id']).toInt(),
            name: item['name']?.toString() ?? '',
          ),
        )
        .toList(growable: false),
  );

  Customer _customerFromJson(Map<String, dynamic> json) => Customer(
    id: (json['id'] ?? json['contact_id'])?.toString().trim() ?? '',
    name:
        [
              json['full_name'],
              [
                    json['prefix'],
                    json['first_name'],
                    json['middle_name'],
                    json['last_name'],
                  ]
                  .where((part) => part?.toString().trim().isNotEmpty == true)
                  .join(' '),
              json['name'],
              json['supplier_business_name'],
            ]
            .map((value) => value?.toString().trim() ?? '')
            .firstWhere((value) => value.isNotEmpty, orElse: () => ''),
    phone: json['mobile']?.toString() ?? '',
    email: json['email']?.toString() ?? '',
    address: [
      json['address_line_1'],
      json['address_line_2'],
      json['city'],
      json['state'],
      json['country'],
      json['land_mark'] ?? json['landmark'],
      json['street_name'],
      json['building_number'],
      json['additional_number'],
    ].where((value) => value?.toString().trim().isNotEmpty == true).join(', '),
    taxNumber: json['tax_number']?.toString(),
    businessName: json['supplier_business_name']?.toString() ?? '',
    commercialRegistrationNumber:
        (json['commercial_registration_number'] ??
                json['commercial_registration_no'] ??
                json['cr_number'] ??
                json['crn'] ??
                json['registration_number'])
            ?.toString() ??
        '',
    addressLine1: json['address_line_1']?.toString() ?? '',
    addressLine2: json['address_line_2']?.toString() ?? '',
    city: json['city']?.toString() ?? '',
    state: json['state']?.toString() ?? '',
    country: json['country']?.toString() ?? '',
    zipCode: json['zip_code']?.toString() ?? '',
    landmark: (json['land_mark'] ?? json['landmark'])?.toString() ?? '',
    streetName: json['street_name']?.toString() ?? '',
    buildingNumber: json['building_number']?.toString() ?? '',
    additionalNumber: json['additional_number']?.toString() ?? '',
    customField1: json['custom_field1']?.toString() ?? '',
    customField2: json['custom_field2']?.toString() ?? '',
    customField3: json['custom_field3']?.toString() ?? '',
    customField4: json['custom_field4']?.toString() ?? '',
    contactId: json['contact_id']?.toString() ?? '',
    prefix: json['prefix']?.toString() ?? '',
    middleName: json['middle_name']?.toString() ?? '',
    lastName: json['last_name']?.toString() ?? '',
    alternateNumber: json['alternate_number']?.toString() ?? '',
    landline: json['landline']?.toString() ?? '',
    dateOfBirth: json['dob']?.toString() ?? '',
    customerGroupId: json['customer_group_id']?.toString() ?? '',
    payTermNumber: json['pay_term_number']?.toString() ?? '',
    payTermType: json['pay_term_type']?.toString() ?? 'days',
    shippingAddress: json['shipping_address']?.toString() ?? '',
    position: json['position']?.toString() ?? '',
  );

  Sale _saleFromJson(
    Map<String, dynamic> json,
    Map<String, Product> products,
    Map<String, Customer> customers,
  ) {
    final lines = (json['sell_lines'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .where(
          (line) =>
              line['parent_sell_line_id'] == null &&
              line['children_type']?.toString() != 'modifier',
        )
        .map((line) {
          final product = products[line['product_id'].toString()];
          if (product == null) return null;
          return CartLine(
            product: product,
            quantity: _number(line['quantity']),
            discount: _money(line['line_discount_amount']),
            sellLineId: line['id']?.toString(),
            quantityReturned: _number(line['quantity_returned']),
            saleUnitPriceIncTax: line['unit_price_inc_tax'] == null
                ? null
                : _money(line['unit_price_inc_tax']),
            modifiers: _selectedModifiersFromJson(line['modifiers']),
            itemNote:
                line['note']?.toString() ??
                line['sell_line_note']?.toString() ??
                '',
          );
        })
        .whereType<CartLine>()
        .toList(growable: false);
    final payments = json['payment_lines'] as List? ?? const [];
    final payment = payments.whereType<Map<String, dynamic>>().firstOrNull;
    final created = DateTime.tryParse(
      json['transaction_date']?.toString() ?? '',
    );
    final totals = _map(json['totals']);
    return Sale(
      localId: 'server-${json['id']}',
      serverId: json['id']?.toString(),
      invoiceNo: json['invoice_no']?.toString() ?? '',
      createdAt: created ?? DateTime.now(),
      updatedAt:
          DateTime.tryParse(json['updated_at']?.toString() ?? '') ??
          created ??
          DateTime.now(),
      customer:
          customers[json['contact_id'].toString()] ??
          Customer(
            id: json['contact_id'].toString(),
            name: _map(json['contact'])['name']?.toString() ?? 'Customer',
          ),
      items: lines,
      paymentMethod: payment?['method']?.toString() ?? 'due',
      total: _money(totals['final_total'] ?? json['final_total']),
      tax: _money(totals['vat_amount'] ?? json['tax_amount']),
      discount: _money(totals['discount_amount'] ?? json['discount_amount']),
      syncStatus: SyncStatus.synced,
      status: json['status']?.toString() ?? 'final',
      paymentStatus: json['payment_status']?.toString() ?? '',
      locationId: json['location_id']?.toString() ?? '',
      tableId: json['res_table_id']?.toString() ?? '',
      waiterId: json['res_waiter_id']?.toString() ?? '',
      serviceTypeId: json['types_of_service_id']?.toString() ?? '',
      saleNote:
          json['additional_notes']?.toString() ??
          json['sale_note']?.toString() ??
          '',
      isKitchenOrder: _bool(json['is_kitchen_order']),
      hasCustomerAdvance:
          json['customer_advance'] != null ||
          json['customer_advance_id'] != null ||
          _bool(json['has_customer_advance']),
      subStatus: json['sub_status']?.toString() ?? '',
      isQuotation:
          _bool(json['is_quotation']) ||
          json['sub_status']?.toString().toLowerCase() == 'quotation',
      quotationValidityDate: json['quotation_validity_date']?.toString() ?? '',
      quotationDeliveryDate: json['quotation_delivery_date']?.toString() ?? '',
      quotationInvoiceDate: json['quotation_invoice_date']?.toString() ?? '',
      quotationAttention: json['quotation_attention']?.toString() ?? '',
      quotationTerms: json['quotation_terms']?.toString() ?? '',
      vehicleNumber:
          json['vehicle_number']?.toString() ??
          json['quotation_vehicle_number']?.toString() ??
          '',
    );
  }

  Future<List<Map<String, dynamic>>> _getDataList(
    Uri uri,
    String accessToken,
    String resource,
  ) async {
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, resource);
    final data = json['data'];
    if (data is! List) throw ApiException('Invalid $resource response.');
    return data.whereType<Map<String, dynamic>>().toList(growable: false);
  }

  Future<List<Map<String, dynamic>>> _getAllPages(
    Uri uri,
    String accessToken,
    String resource, {
    bool startupCatalog = false,
    CatalogDownload? download,
  }) async {
    final items = <Map<String, dynamic>>[];
    var page = 1;
    var lastPage = 1;
    var pageSize = 100;
    var attempt = 0;
    Future<Map<String, dynamic>> fetchPage() async {
      download?.check();
      attempt++;
      final limit = startupCatalog
          ? Duration(seconds: attempt == 1 ? 30 : 60)
          : const Duration(seconds: 20);
      final response = await _client
          .get(
            uri.replace(
              queryParameters: {
                ...uri.queryParameters,
                if (startupCatalog) 'per_page': '$pageSize',
                'page': '$page',
              },
            ),
            headers: _authorizedHeaders(accessToken),
          )
          .timeout(limit);
      return _requireObject(response, resource);
    }

    Future<Map<String, dynamic>> loadPage() async {
      if (!startupCatalog) return fetchPage();
      final saved = await download?.read(resource, page, pageSize);
      if (saved != null) return saved;
      attempt = 0;
      try {
        return await retryStartupLookup(fetchPage);
      } on TimeoutException {
        throw CatalogPageTimeout(page, pageSize, items.length, attempt);
      }
    }

    do {
      Map<String, dynamic> json;
      try {
        json = await loadPage();
      } on ApiException catch (error) {
        // Only change page size before accepting rows, to keep offsets stable.
        if (!startupCatalog ||
            page != 1 ||
            !const {400, 413, 422}.contains(error.statusCode)) {
          rethrow;
        }
        pageSize = 25;
        json = await loadPage();
      }
      final data = json['data'];
      if (data is! List) throw ApiException('Invalid $resource response.');
      items.addAll(data.whereType<Map<String, dynamic>>());
      final links = _map(json['links']);
      final meta = _map(json['meta']);
      final total = int.tryParse('${meta['total'] ?? json['total']}');
      final numberedLast = int.tryParse(
        '${meta['last_page'] ?? json['last_page']}',
      );
      // Older customer endpoints may omit pagination information entirely.
      // A full first page alone is not safe to cache as the whole directory.
      if (resource == 'customers' &&
          page == 1 &&
          data.length >= pageSize &&
          !links.containsKey('next') &&
          numberedLast == null &&
          !json.containsKey('next_page_url')) {
        return retryStartupLookup(
          () => _getDataList(
            uri.replace(
              queryParameters: {...uri.queryParameters, 'per_page': '-1'},
            ),
            accessToken,
            resource,
          ),
        );
      }
      lastPage = links.containsKey('next')
          ? (links['next'] == null ? page : page + 1)
          : numberedLast ?? (json['next_page_url'] == null ? page : page + 1);
      if (download != null) {
        if (data.length != data.whereType<Map<String, dynamic>>().length ||
            (page >= lastPage && total != null && total != items.length) ||
            (data.isEmpty && page < lastPage)) {
          await download.complete();
          throw ApiException('Incomplete $resource page.');
        }
        await download.accept(
          resource,
          page,
          pageSize,
          json,
          items.length,
          total,
        );
      }
      page++;
    } while (page <= lastPage);
    return items;
  }

  Future<Map<String, dynamic>> _getDataObject(
    Uri uri,
    String accessToken,
    String resource,
  ) async {
    final response = await _client
        .get(uri, headers: _authorizedHeaders(accessToken))
        .timeout(const Duration(seconds: 20));
    final json = _requireObject(response, resource);
    return _map(json['data']);
  }

  BusinessSettings _businessSettingsFromJson(Map<String, dynamic> json) {
    final company = _map(json['company']);
    final identity = _map(json['invoice_identity']);
    final show = _map(identity['show']);
    return BusinessSettings(
      name: company['name']?.toString() ?? '',
      taxNumber: company['tax_number_1']?.toString() ?? '',
      invoiceIdentity: InvoiceIdentitySettings(
        enabled: _asBool(identity['enabled']),
        commercialRegistrationNumber:
            identity['commercial_registration_number']?.toString() ?? '',
        defaultPhone: identity['default_phone']?.toString() ?? '',
        defaultAddressEn: identity['default_address_en']?.toString() ?? '',
        defaultAddressAr: identity['default_address_ar']?.toString() ?? '',
        showBusinessName: _asBool(show['business_name'], fallback: true),
        showVatNumber: _asBool(show['vat_number'], fallback: true),
        showCrn: _asBool(show['crn'], fallback: true),
        showPhone: _asBool(show['phone'], fallback: true),
        showAddress: _asBool(show['address'], fallback: true),
      ),
    );
  }

  LocationInvoiceIdentity _locationInvoiceIdentityFromJson(
    Map<String, dynamic> json,
  ) {
    final overrides = _map(json['overrides']);
    final effective = _map(json['effective']);
    return LocationInvoiceIdentity(
      locationId: json['location_id']?.toString() ?? '',
      phoneOverride: overrides['phone']?.toString() ?? '',
      addressEnOverride: overrides['address_en']?.toString() ?? '',
      addressArOverride: overrides['address_ar']?.toString() ?? '',
      effectivePhone: effective['phone']?.toString() ?? '',
      effectiveAddress: effective['address']?.toString() ?? '',
      effectiveAddressEn: effective['address_en']?.toString() ?? '',
      effectiveAddressAr: effective['address_ar']?.toString() ?? '',
    );
  }

  bool _asBool(dynamic value, {bool fallback = false}) => value == null
      ? fallback
      : value == true || value == 1 || value.toString() == '1';

  String? _nullableText(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? null : text;
  }

  Map<String, dynamic> _requireObject(http.Response response, String resource) {
    final decoded = _decodeAny(response.body);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(
        _apiMessage(decoded, 'Unable to load $resource.'),
        statusCode: response.statusCode,
        validationErrors: decoded is Map ? _map(decoded['errors']) : const {},
      );
    }
    if (decoded is! Map) throw ApiException('Invalid $resource response.');
    return Map<String, dynamic>.from(decoded);
  }

  dynamic _decodeAny(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _map(dynamic value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};

  String _apiMessage(dynamic value, String fallback) {
    if (value is Map) {
      final message = value['message'] ?? value['error_description'];
      if (message != null) return message.toString();
      if (value['error'] != null) return _apiMessage(value['error'], fallback);
    }
    return fallback;
  }

  Map<String, dynamic> _decode(String body) {
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : const {};
    } catch (_) {
      return const {};
    }
  }

  String? _message(Map<String, dynamic> json) =>
      (json['message'] ?? json['error_description'] ?? json['error'])
          ?.toString();
}

class SaleConfirmationMissing extends ApiException {
  const SaleConfirmationMissing(super.message);
}

class ApiException implements Exception {
  const ApiException(
    this.message, {
    this.statusCode,
    this.validationErrors = const {},
  });
  final String message;
  final int? statusCode;
  final Map<String, dynamic> validationErrors;
  @override
  String toString() => message;
}

class CatalogPageTimeout extends TimeoutException {
  CatalogPageTimeout(this.page, this.pageSize, this.loaded, this.attempts)
    : super('Catalog page timed out');

  final int page, pageSize, loaded, attempts;
}

Future<T> retryStartupLookup<T>(Future<T> Function() load) async {
  try {
    return await load();
  } catch (error) {
    final retryable =
        error is http.ClientException ||
        error is TimeoutException ||
        error is ApiException &&
            const {502, 503, 504}.contains(error.statusCode);
    if (!retryable) rethrow;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return load();
  }
}
