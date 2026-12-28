import 'dart:async';
import 'dart:convert';
import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:eazy_pos/apis/catalog_download.dart';
import 'package:eazy_pos/features/store/app_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('completed product pages are fetched fresh on retry', () async {
    final download = CatalogDownload(() => true, (_, _, _) {});
    final oldPage = <String, dynamic>{'data': [1]};
    await download.accept('products', 1, 100, oldPage, 1, 1);
    await download.accept('customers', 1, 100, oldPage, 1, 1);

    await download.completeResource('products');

    expect(await download.read('products', 1, 100), isNull);
    expect(await download.read('customers', 1, 100), oldPage);
  });
  test('a selected ERP customer enables checkout without bulk sync', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(appStoreProvider.notifier);
    store.replaceOnlineCustomers(const []);
    expect(container.read(appStoreProvider).hasCheckoutCustomer, isFalse);
    store.selectCustomer(const Customer(id: '', name: 'Missing ID'));
    expect(container.read(appStoreProvider).hasCheckoutCustomer, isFalse);
    store.selectCustomer(const Customer(id: '42', name: 'Selected customer'));
    expect(container.read(appStoreProvider).hasCheckoutCustomer, isTrue);
  });

  test('customer access denial leaves synced products available', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(appStoreProvider.notifier);
    final api = Api(
      client: MockClient((request) async {
        if (request.url.queryParameters['type'] == 'customer') {
          return http.Response('{}', 403);
        }
        return http.Response('{"data":[{"id":42,"name":"Tea"}]}', 200);
      }),
    );
    store.replaceOnlineProducts(await api.products('token'));
    await expectLater(
      api.customers('token'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
    store.replaceOnlineCustomers(const []);
    expect(container.read(appStoreProvider).products.single.name, 'Tea');
    expect(container.read(appStoreProvider).customers, isEmpty);
  });

  test('online search and SKU scanning work during a stalled sync', () async {
    final waiting = Completer<http.Response>();
    final started = Completer<void>();
    final api = Api(
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        if (query['per_page'] == '100') {
          started.complete();
          return waiting.future;
        }
        return http.Response(
          '{"data":[{"id":42,"name":"Tea","sku":"1234"}]}',
          200,
        );
      }),
    );
    final pending = api.productCatalogRows(
      'token',
      download: CatalogDownload(() => true, (_, _, _) {}),
    );
    await started.future;
    expect(
      (await api.searchProducts('token', query: 'Tea')).single.name,
      'Tea',
    );
    expect(
      (await api.searchProducts(
        'token',
        query: '1234',
        skuOnly: true,
      )).single.sku,
      '1234',
    );
    waiting.complete(http.Response('{"data":[]}', 200));
    expect(await pending, isEmpty);
  });

  test(
    '14k catalog survives restart and resumes within the same session',
    () async {
      final key = 'test-${DateTime.now().microsecondsSinceEpoch}';
      final pages = <int>[];
      final progress = <int>[];
      var interrupted = true;
      final api = Api(
        client: MockClient((request) async {
          final page = int.parse(request.url.queryParameters['page']!);
          pages.add(page);
          if (page == 138 && interrupted) throw TimeoutException('interrupted');
          return http.Response(
            jsonEncode({
              'data': List.generate(
                100,
                (i) => {'id': (page - 1) * 100 + i + 1, 'name': 'item $i'},
              ),
              'meta': {'last_page': 140, 'total': 14000},
            }),
            200,
          );
        }),
      );
      CatalogDownload start(String scope) =>
          CatalogDownload(() => true, (kind, count, total) {
            expect(total, 14000);
            progress.add(count);
          }, key: scope);
      final first = start(key);
      addTearDown(first.complete);
      await expectLater(
        api.productCatalogRows('token', download: first),
        throwsA(isA<CatalogPageTimeout>()),
      );
      expect(progress.last, 13700);
      expect(await start('$key-other').read('products', 1, 100), isNull);
      interrupted = false;
      pages.clear();
      final second = start(key);
      final rows = await api.productCatalogRows('token', download: second);
      expect(pages, [138, 139, 140]);
      expect(progress.last, 14000);
      expect(rows.map((r) => r['id']), List.generate(14000, (i) => i + 1));
      expect(api.decodeCatalogProducts(rows).length, 14000);
      await second.complete();
      expect(await start(key).read('products', 1, 100), isNull);
    },
  );

  test('session change cancels subsequent pages', () async {
    var active = true;
    var calls = 0;
    final api = Api(
      client: MockClient((request) async {
        calls++;
        return http.Response('{"data":[{"id":1}],"meta":{"last_page":3}}', 200);
      }),
    );
    final download = CatalogDownload(() => active, (_, _, _) => active = false);
    await expectLater(
      api.productCatalogRows('x', download: download),
      throwsStateError,
    );
    expect(calls, 1);
  });
}
