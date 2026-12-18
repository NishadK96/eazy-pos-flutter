import 'dart:async';
import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/features/offline_pos/domain/sync_error_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Future<void> generate(MockClient client) async {
    await Api(client: client).generateKitchenPrintJobs(
      accessToken: 'test',
      transactionId: '75254',
      locationId: '48',
    );
  }

  for (final recover in [true, false]) {
    test('one retry after DNS lookup failure, recovery=$recover', () async {
      final urls = <Uri>[];
      final result = generate(
        MockClient((r) async {
          urls.add(r.url);
          if (urls.length == 1 || !recover)
            throw http.ClientException(
              "ClientException with SocketException: Failed host lookup: 'eazyerp.co'",
              r.url,
            );
          return http.Response('{"data":{"jobs":[]}}', 200);
        }),
      );
      if (recover) {
        await result;
      } else {
        await expectLater(result, throwsA(isA<http.ClientException>()));
      }
      expect(urls, hasLength(2));
      expect(urls.last, urls.first);
      expect(urls.first.queryParameters['location_id'], '48');
    });
  }
  for (final error in [
    TimeoutException('Future not completed'),
    http.ClientException('Connection reset'),
  ]) {
    test('no automatic replay on $error', () async {
      var count = 0;
      await expectLater(
        generate(
          MockClient((r) async {
            count++;
            throw error;
          }),
        ),
        throwsA(same(error)),
      );
      expect(count, 1);
    });
  }
  test(
    'existing queued network errors are readable and route errors survive',
    () {
      expect(
        syncErrorMessage(
          "ClientException with SocketException: Failed host lookup: 'eazyerp.co', uri=https://example.test/75254",
        ),
        contains('DNS'),
      );
      expect(
        syncErrorMessage(
          'TimeoutException after 0:00:30.000000: Future not completed',
        ),
        contains('did not respond'),
      );
      expect(syncErrorMessage('No printer route'), 'No printer route');
    },
  );
}
