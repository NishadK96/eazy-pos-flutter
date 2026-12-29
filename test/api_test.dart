import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:eazy_pos/apis/api.dart';
import 'package:eazy_pos/shared/models/entities.dart';
import 'package:eazy_pos/features/purchases/domain/purchase_entities.dart';
import 'package:eazy_pos/features/zatca/domain/zatca_entities.dart';
import 'package:eazy_pos/features/vouchers/domain/voucher_entities.dart';
import 'package:eazy_pos/features/backend/domain/backend_repository.dart';

void main() {
  test('account context accepts ERP-scoped locations for admins', () async {
    final api = Api(
      client: MockClient(
        (request) async => http.Response(
          '{"data":{"is_admin":true,"permissions":[],"locations":[{"id":78,"location_id":"BRANCH"}]}}',
          200,
        ),
      ),
    );
    final access = await api.connectorAccess('token');
    expect(access.allows('quotation.update'), isTrue);
    expect(access.allows('edit_product_price_from_pos_screen'), isTrue);
    expect(access.allowsLocation('78'), isTrue);
    expect(access.allowsLocation('BRANCH'), isFalse);
  });

  test(
    'saved quotation update preserves line identity and omits advances',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.url.path, endsWith('/connector/api/sell/145'));
          expect(request.headers['authorization'], 'Bearer token');
          if (request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 145,
                    'status': 'draft',
                    'sub_status': 'quotation',
                    'sell_lines': [
                      {
                        'id': 612,
                        'product_id': 4,
                        'quantity': '1.0000',
                        'unit_price_inc_tax': '115.0000',
                        'product': {'name': 'Service'},
                      },
                      {
                        'id': 613,
                        'product_id': 5,
                        'quantity': '1.0000',
                        'unit_price_inc_tax': '20.0000',
                        'product': {'name': 'Part'},
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          expect(request.method, 'PUT');
          expect(jsonDecode(request.body), {
            'status': 'draft',
            'sub_status': 'quotation',
            'is_quotation': 1,
            'products': [
              {'sell_line_id': 612, 'quantity': 2, 'unit_price_inc_tax': 115},
              {'sell_line_id': 613, 'quantity': 1, 'unit_price_inc_tax': 20},
            ],
          });
          return http.Response(
            '{"id":145,"totals":{"final_total":"250.00"}}',
            200,
          );
        }),
      );
      final lines = await api.quotationEditLines('token', '145');
      expect(lines.first.name, 'Service');
      final first = lines.first;
      final total = await api.updateQuotation('token', '145', [
        (
          id: first.id,
          newProduct: first.newProduct,
          name: first.name,
          quantity: '2',
          unitPriceIncludingTax: first.unitPriceIncludingTax,
          modifiers: first.modifiers,
        ),
        lines.last,
      ]);
      expect(total, 25000);
    },
  );

  test('saved quotation can replace a product and send edited details', () async {
    final api = Api(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        expect(body['quotation_terms'], 'Revised terms');
        expect(body['products'], [
          {
            'product_id': 4,
            'variation_id': 24,
            'tax_rate_id': 3,
            'quantity': 2,
            'unit_price_inc_tax': 115,
          },
        ]);
        expect(body.containsKey('quotation_advance'), isFalse);
        return http.Response(
          '{"id":145,"final_total":"230.00","quotation_terms":"Revised terms"}',
          200,
        );
      }),
    );
    List<String>? unconfirmed;
    final total = await api.updateQuotation(
      'token',
      '145',
      [
        (
          id: -1,
          newProduct: const Product(
            id: '4',
            variationId: '24',
            taxId: '3',
            name: 'Service',
            sku: '',
            barcode: '',
            categoryId: '',
            purchasePrice: 0,
            sellingPrice: 11500,
            stock: 0,
            minimumStock: 0,
          ),
          name: 'Service',
          quantity: '2',
          unitPriceIncludingTax: '115',
          modifiers: <Map<String, dynamic>>[],
        ),
      ],
      details: {'quotation_terms': 'Revised terms'},
      onUnconfirmedDetails: (fields) => unconfirmed = fields,
    );
    expect(total, 23000);
    expect(unconfirmed, isEmpty);
  });

  test(
    'customer advances expose their linked quotation and remaining amount',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.url.queryParameters['contact_id'], '21');
          expect(request.url.queryParameters['location_id'], '7');
          return http.Response(
            '{"data":[{"id":17,"quotation_id":145,"amount":"150.00","remaining":"100.00"}]}',
            200,
          );
        }),
      );
      final page = await api.customerAdvances(
        'token',
        contactId: 21,
        locationId: 7,
      );
      expect(page.items.single.quotationId, '145');
      expect(page.items.single.remainingMinor, 10000);
    },
  );

  test('paid kitchen receipt survives sale response wrappers', () async {
    const receipt = {'state': 'ready', 'server_transaction_id': 58100};
    for (final body in [
      {
        'data': [
          {'id': 58100},
        ],
        'receipt': receipt,
      },
      {
        'data': [
          {
            'original': {'id': 58100},
            'receipt': receipt,
          },
        ],
      },
      {
        'data': [
          {
            'original': {'id': 58100, 'receipt': receipt},
          },
        ],
      },
      {
        'data': {
          '0': {'id': 58100},
          'receipt': receipt,
        },
      },
    ]) {
      final api = Api(
        client: MockClient((_) async => http.Response(jsonEncode(body), 201)),
      );
      final result = await api.createSalePayload(
        accessToken: 'test-token',
        sell: const {'status': 'final'},
        requestKitchenReceipt: true,
      );
      expect(result['id'], 58100);
      expect(result['receipt'], receipt);
    }
  });

  test('POS lookup requests one filtered page per search', () async {
    final requests = <Uri>[];
    final api = Api(
      client: MockClient((request) async {
        requests.add(request.url);
        return http.Response('{"data":[],"links":{"next":"?page=2"}}', 200);
      }),
    );
    await api.searchProducts('token', query: 'coffee');
    await api.searchProducts('token', query: '123', skuOnly: true);
    await api.searchCustomers('token', query: 'Ali');
    expect(requests.map((uri) => uri.queryParameters), [
      {'page': '1', 'per_page': '25', 'name': 'coffee', 'sku': 'coffee'},
      {'page': '1', 'per_page': '25', 'sku': '123'},
      {
        'type': 'customer',
        'page': '1',
        'per_page': '25',
        'name': 'Ali',
        'biz_name': 'Ali',
        'mobile_num': 'Ali',
      },
    ]);
  });

  test('small customer catalog uses one bounded request', () async {
    var requests = 0;
    final api = Api(
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        expect(query['type'], 'customer');
        expect(query['per_page'], '100');
        expect(query['page'], '1');
        requests++;
        return http.Response(
          jsonEncode({
            'data': [
              {'id': '1', 'name': 'Customer 1'},
              {'id': '2', 'name': 'Customer 2'},
            ],
          }),
          200,
        );
      }),
    );
    final customers = await api.customers('token');
    expect(requests, 1);
    expect(customers.map((item) => item.id), ['1', '2']);
  });

  test('customer sync retries only the timed out page', () async {
    final pages = <int>[];
    final api = Api(
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        expect(query['type'], 'customer');
        final page = int.parse(query['page']!);
        pages.add(page);
        if (pages.length == 2) throw TimeoutException('slow page');
        return http.Response(
          jsonEncode({
            'data': List.generate(
              page == 3 ? 1 : 100,
              (i) => {'id': '${(page - 1) * 100 + i}', 'name': 'Customer'},
            ),
            'meta': {'last_page': 3},
          }),
          200,
        );
      }),
    );
    final customers = await api.customers('token');
    expect(pages, [1, 2, 2, 3]);
    expect(customers.map((c) => c.id), List.generate(201, (i) => '$i'));
  });

  test(
    'customer sync never returns partial data after a failed page',
    () async {
      final api = Api(
        client: MockClient((request) async {
          if (request.url.queryParameters['page'] == '1') {
            return http.Response(
              '{"data":[{"id":1}],"links":{"next":"more"}}',
              200,
            );
          }
          return http.Response('{}', 401);
        }),
      );
      await expectLater(
        api.customerCatalogRows('token'),
        throwsA(isA<ApiException>()),
      );
    },
  );
  test(
    'sales history fetches only the requested finalized invoice page',
    () async {
      var requests = 0;
      final api = Api(
        client: MockClient((request) async {
          requests++;
          expect(request.url.queryParameters['status'], 'final');
          expect(request.url.queryParameters['page'], '2');
          expect(request.url.queryParameters['per_page'], '25');
          return http.Response(
            '{"data":[{"id":1,"status":"final","invoice_no":"INV-1"},'
            '{"id":2,"status":"draft","is_quotation":1}],"meta":{"last_page":5}}',
            200,
          );
        }),
      );
      final page = await api.salesPage('token', const [], const [], page: 2);
      expect(page.items.single.invoiceNo, 'INV-1');
      expect(page.lastPage, 5);
      expect(requests, 1);
    },
  );

  test(
    'quotation history uses the dedicated endpoint and normalized VAT',
    () async {
      late Uri requestedUri;
      final api = Api(
        client: MockClient((request) async {
          requestedUri = request.url;
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': 91,
                  'invoice_no': 'Q-0091',
                  'status': 'draft',
                  'sub_status': 'quotation',
                  'is_quotation': 1,
                  'contact_id': 7,
                  'final_total': 125.50,
                  'tax_amount': '0.00',
                  'totals': {'final_total': '303.76', 'vat_amount': '39.62'},
                  'quotation_validity_date': '2026-12-15',
                  'quotation_attention': 'Rummana',
                  'vehicle_number': 'ABC-123',
                  'sell_lines': <Object>[],
                  'payment_lines': <Object>[],
                },
              ],
            }),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }),
      );

      final quotations = await api.quotations('token', const [], const [
        Customer(id: '7', name: 'Rummana Trading'),
      ]);

      expect(requestedUri.path, endsWith('/connector/api/quotations'));
      expect(requestedUri.queryParameters['page'], '1');
      expect(quotations.single.isQuotation, isTrue);
      expect(quotations.single.subStatus, 'quotation');
      expect(quotations.single.quotationValidityDate, '2026-12-15');
      expect(quotations.single.quotationAttention, 'Rummana');
      expect(quotations.single.vehicleNumber, 'ABC-123');
      expect(quotations.single.total, 30376);
      expect(quotations.single.tax, 3962);
    },
  );

  test('customer list keeps Arabic names when name is empty', () async {
    final api = Api(
      client: MockClient(
        (request) async => http.Response(
          '{"data":[{"id":42,"name":"","first_name":"أحمد","last_name":"علي","mobile":"0501234567"}]}',
          200,
          headers: const {'content-type': 'application/json'},
        ),
      ),
    );

    final customers = await api.customers('token');

    expect(customers.single.name, 'أحمد علي');
    expect(customers.single.phone, '0501234567');
  });

  test('customer list never converts a null id into the text null', () async {
    final api = Api(
      client: MockClient(
        (request) async => http.Response(
          '{"data":[{"id":null,"contact_id":null,"name":"NBEW",'
          '"first_name":"NBEW","mobile":"2121211313"}]}',
          200,
          headers: const {'content-type': 'application/json'},
        ),
      ),
    );

    final customer = (await api.customers('token')).single;

    expect(customer.id, isEmpty);
    expect(customer.name, 'NBEW');
    expect(customer.preferredName, 'NBEW');
    expect(customer.hasValidBackendId, isFalse);
  });

  test('tax mutations use connector CRUD endpoints and payloads', () async {
    final requests = <http.Request>[];
    final api = Api(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response(
          '{"success":true}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    await api.createTax(accessToken: 'token', name: 'VAT', amount: 15);
    await api.updateTax(
      accessToken: 'token',
      id: '4',
      name: 'VAT 2',
      amount: 5,
    );
    await api.deleteTax(accessToken: 'token', id: '4');

    expect(requests.map((request) => request.method), [
      'POST',
      'PATCH',
      'DELETE',
    ]);
    expect(requests[0].url.path, endsWith('/connector/api/tax'));
    expect(jsonDecode(requests[0].body), {'name': 'VAT', 'amount': 15.0});
    expect(requests[1].url.path, endsWith('/connector/api/tax/4'));
    expect(jsonDecode(requests[1].body), {'name': 'VAT 2', 'amount': 5.0});
    expect(requests[2].url.path, endsWith('/connector/api/tax/4'));
    expect(
      requests.every(
        (request) => request.headers['Authorization'] == 'Bearer token',
      ),
      isTrue,
    );
  });

  test('held kitchen order deletion uses the sale endpoint', () async {
    late http.Request captured;
    final api = Api(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '{"success":true}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    await api.deleteSale(accessToken: 'token', transactionId: '42');

    expect(captured.method, 'DELETE');
    expect(captured.url.path, endsWith('/connector/api/sell/42'));
    expect(captured.headers['Authorization'], 'Bearer token');
  });

  test(
    'saved web account reset refreshes expired CSRF and retries once',
    () async {
      var attempts = 0;
      final api = Api(
        client: MockClient((request) async {
          if (request.method == 'GET') {
            expect(request.url.path, endsWith('/bootstrap'));
            return http.Response('{"csrf_token":"fresh-token"}', 200);
          }
          attempts++;
          expect(
            request.headers['X-CSRF-TOKEN'],
            attempts == 1 ? 'stale-token' : 'fresh-token',
          );
          return attempts == 1
              ? http.Response('{"message":"CSRF token mismatch."}', 419)
              : http.Response('{"message":"The device was logged out."}', 200);
        }),
      );
      await api.logoutWebDevice('stale-token');
      expect(attempts, 2);
    },
  );

  test('saved web account reset does not hide server failures', () async {
    var attempts = 0;
    final api = Api(
      client: MockClient((_) async {
        attempts++;
        return http.Response('{"message":"Reset unavailable"}', 503);
      }),
    );
    await expectLater(
      api.logoutWebDevice('token'),
      throwsA(isA<ApiException>()),
    );
    expect(attempts, 1);
  });

  test('business details maps the POS overselling setting', () async {
    final api = Api(
      client: MockClient(
        (_) async => http.Response(
          '{"data":{"name":"Shop","currency":{"code":"SAR","symbol":"SAR"},"time_zone":"Asia/Riyadh","tax_label_1":"VAT","pos_settings":{"allow_overselling":1}}}',
          200,
        ),
      ),
    );

    final business = await api.businessDetails('token');

    expect(business.allowOverselling, isTrue);
  });

  test('products map restaurant modifier groups and availability', () async {
    final api = Api(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': [
              {
                'id': 17,
                'name': 'Burger',
                'sku': 'BURGER',
                'product_variations': [
                  {
                    'variations': [
                      {
                        'id': 58,
                        'dpp_inc_tax': 10,
                        'sell_price_inc_tax': 25,
                        'variation_location_details': [
                          {'qty_available': 9},
                        ],
                      },
                    ],
                  },
                ],
                'modifier_groups': [
                  {
                    'id': 78,
                    'name': 'Toppings',
                    'is_required': true,
                    'min_selections': 1,
                    'max_selections': 2,
                    'options': [
                      {
                        'variation_id': 401,
                        'name': 'Extra cheese',
                        'is_available': true,
                        'price_adjustment': 5,
                        'price_includes_tax': true,
                      },
                    ],
                  },
                ],
              },
            ],
          }),
          200,
        ),
      ),
    );

    final product = (await api.products('token')).single;
    final group = product.modifierGroups.single;
    expect(group.name, 'Toppings');
    expect(group.isRequired, isTrue);
    expect(group.maxSelections, 2);
    expect(group.options.single.priceAdjustment, 500);
  });

  test('create sale sends selected modifiers on the parent line', () async {
    late Map<String, dynamic> payload;
    final api = Api(
      client: MockClient((request) async {
        payload = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('[{"id":10,"invoice_no":"INV-10"}]', 200);
      }),
    );
    const product = Product(
      id: '17',
      variationId: '58',
      name: 'Burger',
      sku: 'BURGER',
      barcode: '17',
      categoryId: '3',
      purchasePrice: 1000,
      sellingPrice: 2500,
      stock: 9,
      minimumStock: 1,
    );

    await api.createSale(
      accessToken: 'token',
      locationId: '1',
      customer: const Customer(id: '4', name: 'Walk-in'),
      lines: const [
        CartLine(
          product: product,
          modifiers: [
            SelectedModifier(
              modifierGroupId: '78',
              modifierGroupName: 'Toppings',
              variationId: '401',
              name: 'Extra cheese',
              unitPrice: 500,
            ),
          ],
        ),
      ],
      paymentMethod: 'cash',
      total: 3000,
      grossDiscount: 0,
      clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a003',
    );

    final sale = (payload['sells'] as List).single as Map<String, dynamic>;
    final line = (sale['products'] as List).single as Map<String, dynamic>;
    expect(line['modifiers'], [
      {
        'modifier_group_id': 78,
        'variation_id': 401,
        'quantity': 1,
        'unit_price_inc_tax': 5.0,
      },
    ]);
    expect((sale['payments'] as List).single['amount'], 30.0);
  });

  test(
    'restaurant service type creation sends the connector contract',
    () async {
      late Map<String, dynamic> payload;
      final api = Api(
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/connector/api/types-of-service');
          payload = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{"data":{"id":15,"name":"Dine In"}}', 201);
        }),
      );

      final created = await api.createRestaurantServiceType(
        accessToken: 'token',
        name: 'Dine In',
      );

      expect(created.id, '15');
      expect(created.name, 'Dine In');
      expect(payload, {
        'name': 'Dine In',
        'packing_charge': 0,
        'packing_charge_type': 'fixed',
        'enable_custom_fields': false,
      });
    },
  );

  test(
    'modifier settings and product assignments use connector contract',
    () async {
      final requests = <http.Request>[];
      final api = Api(
        client: MockClient((request) async {
          requests.add(request);
          if (request.method == 'PATCH') {
            return http.Response(
              '{"data":{"id":78,"name":"Toppings","is_active":true,'
              '"is_required":true,"min_selections":1,"max_selections":2,'
              '"options":[]}}',
              200,
            );
          }
          return http.Response('{"success":true}', 200);
        }),
      );
      const group = ModifierGroup(
        id: '78',
        name: 'Toppings',
        isRequired: true,
        minSelections: 1,
        maxSelections: 2,
        options: [ModifierOption(variationId: '401', name: 'Cheese')],
      );

      await api.updateModifierGroup(accessToken: 'token', group: group);
      await api.assignProductModifierGroups(
        accessToken: 'token',
        productId: '17',
        modifierGroupIds: const ['78'],
      );

      expect(requests[0].method, 'PATCH');
      expect(requests[0].url.path, '/connector/api/modifier-groups/78');
      expect(jsonDecode(requests[0].body), {
        'is_required': true,
        'min_selections': 1,
        'max_selections': 2,
        'is_active': true,
        'options': [
          {'variation_id': 401, 'is_active': true},
        ],
      });
      expect(requests[1].method, 'PUT');
      expect(
        requests[1].url.path,
        '/connector/api/products/17/modifier-groups',
      );
      expect(jsonDecode(requests[1].body), {
        'modifier_group_ids': [78],
      });
    },
  );

  test(
    'catalog reorder endpoints use versions and complete id lists',
    () async {
      final requests = <http.Request>[];
      final api = Api(
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '{"success":true,"data":{"version":4,"items":[]}}',
            200,
          );
        }),
      );

      expect(
        await api.reorderCategories(
          accessToken: 'token',
          parentId: null,
          orderedIds: const ['10', '8', '21'],
          expectedVersion: 3,
        ),
        4,
      );
      expect(
        await api.reorderProductModifierGroups(
          accessToken: 'token',
          productId: '17',
          orderedGroupIds: const ['78', '92'],
          expectedVersion: 3,
        ),
        4,
      );
      expect(
        await api.reorderModifierOptions(
          accessToken: 'token',
          groupId: '78',
          orderedVariationIds: const ['403', '401'],
          expectedVersion: 3,
        ),
        4,
      );

      expect(requests[0].url.path, '/connector/api/taxonomy/reorder');
      expect(jsonDecode(requests[0].body), {
        'parent_id': 0,
        'ordered_ids': [10, 8, 21],
        'expected_version': 3,
      });
      expect(
        requests[1].url.path,
        '/connector/api/products/17/modifier-groups/reorder',
      );
      expect(jsonDecode(requests[1].body), {
        'ordered_modifier_group_ids': [78, 92],
        'expected_version': 3,
      });
      expect(
        requests[2].url.path,
        '/connector/api/modifier-groups/78/options/reorder',
      );
      expect(jsonDecode(requests[2].body), {
        'ordered_variation_ids': [403, 401],
        'expected_version': 3,
      });
    },
  );

  test('modifier group creation uses connector contract', () async {
    late http.Request captured;
    final api = Api(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '{"data":{"id":78,"name":"Toppings","is_active":true,'
          '"is_required":true,"min_selections":1,"max_selections":2,'
          '"options":[{"variation_id":401,"name":"Cheese",'
          '"sub_sku":"CHEESE","price_adjustment":5.0}]}}',
          201,
        );
      }),
    );

    final result = await api.createModifierGroup(
      accessToken: 'token',
      name: 'Toppings',
      sku: 'TOPPINGS-001',
      isRequired: true,
      minSelections: 1,
      maxSelections: 2,
      options: const [
        (
          name: 'Cheese',
          subSku: 'CHEESE',
          priceAdjustment: 500,
          isActive: true,
        ),
      ],
    );

    expect(captured.method, 'POST');
    expect(captured.url.path, '/connector/api/modifier-groups');
    expect(captured.headers['Authorization'], 'Bearer token');
    expect(jsonDecode(captured.body), {
      'name': 'Toppings',
      'sku': 'TOPPINGS-001',
      'is_active': true,
      'is_required': true,
      'min_selections': 1,
      'max_selections': 2,
      'options': [
        {
          'name': 'Cheese',
          'sub_sku': 'CHEESE',
          'price_adjustment': 5.0,
          'is_active': true,
        },
      ],
    });
    expect(result.id, '78');
    expect(result.options.single.variationId, '401');
    expect(result.options.single.priceAdjustment, 500);
  });

  test('login sends credentials to the backend-managed endpoint', () async {
    final api = Api(
      loginUrl: 'https://example.test/connector/api/login',
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.headers['Accept'], 'application/json');
        expect(request.headers['Content-Type'], startsWith('application/json'));
        expect(request.body, '{"username":"cashier","password":"password"}');
        expect(request.body, isNot(contains('client_secret')));
        expect(request.url.path, '/connector/api/login');
        return http.Response('{"access_token":"token-123"}', 200);
      }),
    );

    final result = await api.login('cashier', 'password');

    expect(result.isSuccess, isTrue);
    expect(result.accessToken, 'token-123');
  });

  test('saved account login retries one transient timeout', () async {
    var attempts = 0;
    final api = Api(
      authRetryDelay: Duration.zero,
      client: MockClient((request) async {
        attempts++;
        expect(request.method, 'POST');
        expect(request.url.path, '/connector/api/auth/login');
        if (attempts == 1) throw TimeoutException('temporary timeout');
        return http.Response(
          jsonEncode({
            'data': {
              'session_id': 'session-1',
              'access_token': 'access-1',
              'refresh_token': 'refresh-1',
              'profile': {
                'id': 7,
                'username': 'cashier',
                'name': 'Cashier',
                'business_id': 1,
              },
            },
          }),
          200,
        );
      }),
    );

    final result = await api.sessionLogin('cashier', 'password', {
      'X-Connector-Device-Id': 'device-1',
    });

    expect(attempts, 2);
    expect(result.accessToken, 'access-1');
    expect(result.refreshToken, 'refresh-1');
  });

  test('saved account login recreates the transport after a timeout', () async {
    var transports = 0;
    final api = Api(
      authRetryDelay: Duration.zero,
      clientFactory: () {
        transports++;
        final transport = transports;
        return MockClient((request) async {
          if (transport == 1) throw TimeoutException('stuck connection');
          return http.Response(
            jsonEncode({
              'data': {
                'session_id': 'session-2',
                'access_token': 'access-2',
                'refresh_token': 'refresh-2',
                'profile': {
                  'id': 8,
                  'username': 'cashier',
                  'name': 'Cashier',
                  'business_id': 1,
                },
              },
            }),
            200,
          );
        });
      },
    );

    final result = await api.sessionLogin('cashier', 'password', const {});

    expect(transports, 2);
    expect(result.accessToken, 'access-2');
  });

  test('saved account login does not retry a validation response', () async {
    var attempts = 0;
    final api = Api(
      authRetryDelay: Duration.zero,
      client: MockClient((request) async {
        attempts++;
        return http.Response('{"message":"Invalid credentials"}', 401);
      }),
    );

    await expectLater(
      api.sessionLogin('cashier', 'wrong', const {}),
      throwsA(
        isA<ApiException>().having(
          (error) => error.statusCode,
          'statusCode',
          401,
        ),
      ),
    );
    expect(attempts, 1);
  });

  test('invalid_grant becomes an invalid credentials result', () async {
    final api = Api(
      loginUrl: 'https://example.test/connector/api/login',
      client: MockClient(
        (_) async => http.Response(
          '{"error":"invalid_grant","error_description":"Bad login"}',
          400,
        ),
      ),
    );

    final result = await api.login('wrong', 'wrong');

    expect(result.isSuccess, isFalse);
    expect(result.failure, LoginFailure.invalidCredentials);
  });

  test('business customer sends ZATCA identity and address fields', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/connector/api/contactapi');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['type'], 'customer');
        expect(body['first_name'], 'Ahmed Ali');
        expect(body['supplier_business_name'], 'Acme Trading');
        expect(body['tax_number'], '300000000000003');
        expect(body['commercial_registration_number'], 'CR-1024');
        expect(body['address_line_1'], 'King Fahd Road');
        expect(body['city'], 'Riyadh');
        expect(body['country'], 'Saudi Arabia');
        expect(body['land_mark'], 'Near Kingdom Centre');
        expect(body['street_name'], 'King Fahd Road');
        expect(body['building_number'], '1234');
        expect(body['additional_number'], '5678');
        expect(body['custom_field1'], 'Wholesale');
        expect(body['custom_field2'], 'North region');
        expect(body['custom_field3'], 'Priority');
        expect(body['custom_field4'], 'Arabic invoices');
        expect(body['contact_id'], 'CUST-42');
        expect(body['prefix'], 'Mr');
        expect(body['middle_name'], 'Hassan');
        expect(body['last_name'], 'Ali');
        expect(body['alternate_number'], '0110000000');
        expect(body['landline'], '0111111111');
        expect(body['dob'], '1990-01-02');
        expect(body['customer_group_id'], '7');
        expect(body['pay_term_number'], '30');
        expect(body['pay_term_type'], 'days');
        expect(body['shipping_address'], 'Warehouse 4, Riyadh');
        expect(body['position'], 'Purchasing manager');
        return http.Response(
          jsonEncode({
            'data': {
              'id': 42,
              'name': 'Ahmed Ali',
              'mobile': '0500000000',
              'supplier_business_name': 'Acme Trading',
              'tax_number': '300000000000003',
              'commercial_registration_number': 'CR-1024',
              'address_line_1': 'King Fahd Road',
              'city': 'Riyadh',
              'country': 'Saudi Arabia',
              'land_mark': 'Near Kingdom Centre',
              'street_name': 'King Fahd Road',
              'building_number': '1234',
              'additional_number': '5678',
              'custom_field1': 'Wholesale',
              'custom_field2': 'North region',
              'custom_field3': 'Priority',
              'custom_field4': 'Arabic invoices',
              'contact_id': 'CUST-42',
              'prefix': 'Mr',
              'middle_name': 'Hassan',
              'last_name': 'Ali',
              'alternate_number': '0110000000',
              'landline': '0111111111',
              'dob': '1990-01-02',
              'customer_group_id': 7,
              'pay_term_number': 30,
              'pay_term_type': 'days',
              'shipping_address': 'Warehouse 4, Riyadh',
              'position': 'Purchasing manager',
            },
          }),
          201,
        );
      }),
    );

    final customer = await api.createCustomer(
      accessToken: 'token-123',
      name: 'Ahmed Ali',
      mobile: '0500000000',
      businessName: 'Acme Trading',
      taxNumber: '300000000000003',
      commercialRegistrationNumber: 'CR-1024',
      addressLine1: 'King Fahd Road',
      city: 'Riyadh',
      country: 'Saudi Arabia',
      landmark: 'Near Kingdom Centre',
      streetName: 'King Fahd Road',
      buildingNumber: '1234',
      additionalNumber: '5678',
      customField1: 'Wholesale',
      customField2: 'North region',
      customField3: 'Priority',
      customField4: 'Arabic invoices',
      contactId: 'CUST-42',
      prefix: 'Mr',
      middleName: 'Hassan',
      lastName: 'Ali',
      alternateNumber: '0110000000',
      landline: '0111111111',
      dateOfBirth: '1990-01-02',
      customerGroupId: '7',
      payTermNumber: '30',
      payTermType: 'days',
      shippingAddress: 'Warehouse 4, Riyadh',
      position: 'Purchasing manager',
    );

    expect(customer.isBusiness, isTrue);
    expect(customer.businessName, 'Acme Trading');
    expect(
      customer.address,
      'King Fahd Road, Riyadh, Saudi Arabia, Near Kingdom Centre, '
      'King Fahd Road, 1234, 5678',
    );
    expect(customer.contactId, 'CUST-42');
    expect(customer.middleName, 'Hassan');
    expect(customer.shippingAddress, 'Warehouse 4, Riyadh');
    expect(customer.landmark, 'Near Kingdom Centre');
    expect(customer.streetName, 'King Fahd Road');
    expect(customer.buildingNumber, '1234');
    expect(customer.additionalNumber, '5678');
    expect(customer.customField1, 'Wholesale');
  });

  test(
    'customer detail maps CR number aliases used by the connector',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.path, '/connector/api/contactapi/42');
          return http.Response(
            jsonEncode({
              'data': {
                'id': 42,
                'name': 'Acme Trading',
                'first_name': 'Ahmed Ali',
                'supplier_business_name': 'Acme Trading',
                'mobile': '0500000000',
                'cr_number': 'CR-2048',
              },
            }),
            200,
          );
        }),
      );

      final customer = await api.customerDetail('token-123', '42');

      expect(customer.name, 'Ahmed Ali');
      expect(customer.commercialRegistrationNumber, 'CR-2048');
    },
  );

  test('customer detail can preserve fields omitted by a sparse response', () {
    const summary = Customer(
      id: '42',
      name: 'Rasheed',
      phone: '0531381575',
      commercialRegistrationNumber: 'CR-42',
    );
    const detail = Customer(id: '42', name: '');

    final merged = detail.mergeMissingFrom(summary);

    expect(merged.id, '42');
    expect(merged.name, 'Rasheed');
    expect(merged.phone, '0531381575');
    expect(merged.commercialRegistrationNumber, 'CR-42');
  });

  test(
    'customer update keeps submitted fields with a stale response',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.method, 'PUT');
          expect(request.url.path, '/connector/api/contactapi/42');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['first_name'], 'Updated contact');
          expect(body['commercial_registration_number'], 'CR-4096');
          return http.Response(
            jsonEncode({
              'data': {'id': 42, 'name': 'Old contact'},
            }),
            200,
          );
        }),
      );

      final customer = await api.updateCustomer(
        accessToken: 'token-123',
        customer: const Customer(id: '42', name: 'Old contact'),
        name: 'Updated contact',
        mobile: '0500000000',
        businessName: 'Acme Trading',
        commercialRegistrationNumber: 'CR-4096',
      );

      expect(customer.name, 'Updated contact');
      expect(customer.businessName, 'Acme Trading');
      expect(customer.commercialRegistrationNumber, 'CR-4096');
    },
  );

  test('sale return sends selected backend sell-line quantities', () async {
    final product = Product(
      id: '3',
      name: 'Rice',
      sku: 'RICE-1',
      barcode: '123',
      categoryId: '1',
      purchasePrice: 4000,
      sellingPrice: 5000,
      stock: 8,
      minimumStock: 2,
      variationId: '4',
      taxPercent: 0,
    );
    final sale = Sale(
      localId: 'server-41',
      serverId: '41',
      invoiceNo: 'INV-41',
      createdAt: DateTime(2026, 8, 16),
      updatedAt: DateTime(2026, 8, 16),
      customer: const Customer(id: '7', name: 'Walk-in Customer'),
      items: [
        CartLine(
          product: product,
          quantity: 3,
          sellLineId: '91',
          quantityReturned: 1,
          saleUnitPriceIncTax: 4750,
        ),
      ],
      paymentMethod: 'cash',
      total: 15000,
      tax: 0,
      discount: 0,
      syncStatus: SyncStatus.synced,
    );
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/connector/api/sell-return');
        expect(request.headers['Authorization'], 'Bearer token-123');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['transaction_id'], 41);
        expect(body.containsKey('transaction_date'), isFalse);
        final products = body['products'] as List<dynamic>;
        expect(products.single['sell_line_id'], 91);
        expect(products.single['quantity'], 2);
        expect(products.single['unit_price_inc_tax'], 47.5);
        return http.Response(
          '{"id":88,"invoice_no":"CN-0088","return_parent_id":41}',
          201,
        );
      }),
    );

    final result = await api.createSaleReturn(
      accessToken: 'token-123',
      sale: sale,
      quantities: const {'91': 2},
    );

    expect(result['invoice_no'], 'CN-0088');
  });

  test('purchase orders map Laravel document and line resources', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/connector/api/purchase-orders');
        return http.Response(
          '''
          {"data":[{
            "id":41,"ref_no":"PO-0041","contact_id":7,
            "contact":{"id":7,"name":"Fresh Foods Ltd"},
            "location_id":2,"location":{"id":2,"name":"Main Store"},
            "transaction_date":"2026-08-12T10:00:00+05:30",
            "status":"ordered","final_total":"250.00",
            "purchase_order_lines":[{
              "id":9,"product_id":3,"variation_id":4,"quantity":"5.00",
              "quantity_returned":"0.00",
              "purchase_price_inc_tax":"50.00",
              "product":{"id":3,"name":"Rice"},
              "variation":{"id":4,"sub_sku":"RICE-5KG"}
            }]
          }]}
        ''',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final result = await api.purchaseDocuments(
      'token-123',
      PurchaseDocumentType.order,
    );

    expect(result.single.reference, 'PO-0041');
    expect(result.single.supplierName, 'Fresh Foods Ltd');
    expect(result.single.total, 25000);
    expect(result.single.lines.single.quantity, 5);
    expect(result.single.lines.single.unitCost, 5000);
  });

  test('purchase creation sends the modern Connector JSON contract', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/connector/api/purchases');
        expect(request.headers['Authorization'], 'Bearer token-123');
        expect(request.body, contains('"contact_id":"7"'));
        expect(request.body, contains('"lines":'));
        expect(request.body, contains('"purchase_price":50.0'));
        return http.Response(
          '{"data":{"id":55,"ref_no":"PUR-55","status":"received","final_total":"100.00"}}',
          201,
        );
      }),
    );

    final saved = await api.savePurchaseDocument(
      accessToken: 'token-123',
      draft: PurchaseDraft(
        type: PurchaseDocumentType.invoice,
        supplierId: '7',
        locationId: '2',
        date: DateTime(2026, 8, 12),
        status: 'received',
        lines: const [
          PurchaseLineRecord(
            productId: '3',
            variationId: '4',
            name: 'Rice',
            quantity: 2,
            unitCost: 5000,
          ),
        ],
      ),
    );

    expect(saved.id, '55');
    expect(saved.total, 10000);
  });

  test('purchase invoice sends totals, expenses, shipping and payment', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        final body = request.body;
        expect(body, contains('"discount_type":"percentage"'));
        expect(body, contains('"discount_amount":5.0'));
        expect(body, contains('"shipping_charges":10.0'));
        expect(body, contains('"additional_expense_key_1":"Handling"'));
        expect(body, contains('"additional_expense_value_1":2.5'));
        expect(body, contains('"method":"cash"'));
        expect(body, contains('"account_id":"3"'));
        return http.Response(
          '{"data":{"id":56,"ref_no":"PUR-56","status":"received","final_total":"107.50"}}',
          201,
        );
      }),
    );

    await api.savePurchaseDocument(
      accessToken: 'token',
      draft: PurchaseDraft(
        type: PurchaseDocumentType.invoice,
        supplierId: '7',
        locationId: '2',
        date: DateTime(2026, 8, 12),
        status: 'received',
        discountType: 'percentage',
        discountAmount: 5,
        shippingCharges: 10,
        expenses: const [PurchaseExpense(name: 'Handling', amount: 2.5)],
        payments: [
          PurchasePaymentDraft(
            amount: 50,
            method: 'cash',
            paidOn: DateTime(2026, 8, 12),
            accountId: '3',
          ),
        ],
        lines: const [
          PurchaseLineRecord(
            productId: '3',
            variationId: '4',
            name: 'Rice',
            quantity: 2,
            unitCost: 5000,
          ),
        ],
      ),
    );
  });

  test('supplier creation uses the supplier contact contract', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/contactapi');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['type'], 'supplier');
        expect(body['supplier_business_name'], 'Acme');
        expect(body['tax_number'], '300000000000003');
        expect(body['address_line_1'], 'King Fahd Road');
        expect(body['address_line_2'], 'Office 12');
        expect(body['city'], 'Riyadh');
        expect(body['state'], 'Riyadh Province');
        expect(body['country'], 'Saudi Arabia');
        expect(body['zip_code'], '12271');
        expect(body['land_mark'], 'Near Kingdom Centre');
        expect(body['street_name'], 'King Fahd Road');
        expect(body['building_number'], '1234');
        expect(body['additional_number'], '5678');
        return http.Response(
          '''{"data":{"id":99,"supplier_business_name":"Acme","name":"Asha","mobile":"0500000000","tax_number":"300000000000003","address_line_1":"King Fahd Road","address_line_2":"Office 12","city":"Riyadh","state":"Riyadh Province","country":"Saudi Arabia","zip_code":"12271","land_mark":"Near Kingdom Centre","street_name":"King Fahd Road","building_number":"1234","additional_number":"5678"}}''',
          201,
        );
      }),
    );
    final supplier = await api.createSupplier(
      accessToken: 'token',
      businessName: 'Acme',
      contactName: 'Asha',
      mobile: '0500000000',
      taxNumber: '300000000000003',
      addressLine1: 'King Fahd Road',
      addressLine2: 'Office 12',
      city: 'Riyadh',
      state: 'Riyadh Province',
      country: 'Saudi Arabia',
      zipCode: '12271',
      landmark: 'Near Kingdom Centre',
      streetName: 'King Fahd Road',
      buildingNumber: '1234',
      additionalNumber: '5678',
    );
    expect(supplier.id, '99');
    expect(supplier.name, 'Acme');
    expect(supplier.taxNumber, '300000000000003');
    expect(supplier.city, 'Riyadh');
    expect(supplier.buildingNumber, '1234');
  });

  test('supplier translations are sent and mapped on create', () async {
    final api = Api(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['supplier_business_name_ar'], 'شركة أكمي');
        expect(body['contact_name_ar'], 'عائشة');
        return http.Response.bytes(
          utf8.encode(
            '{"data":{"id":99,"supplier_business_name":"Acme","supplier_business_name_ar":"شركة أكمي","name":"Asha","contact_name_ar":"عائشة","mobile":"0500000000"}}',
          ),
          201,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final supplier = await api.createSupplier(
      accessToken: 'token',
      businessName: 'Acme',
      businessNameAr: 'شركة أكمي',
      contactName: 'Asha',
      contactNameAr: 'عائشة',
      mobile: '0500000000',
    );
    expect(supplier.nameAr, 'شركة أكمي');
    expect(supplier.contactNameAr, 'عائشة');
  });

  test('supplier edit uses contact update and preserves Arabic names', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'PUT');
        expect(request.url.path, '/connector/api/contactapi/99');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['supplier_business_name_ar'], 'شركة أكمي');
        return http.Response.bytes(
          utf8.encode(
            '{"data":{"id":99,"supplier_business_name":"Acme","supplier_business_name_ar":"شركة أكمي","name":"Asha","contact_name_ar":"عائشة","mobile":"0500000000"}}',
          ),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    final supplier = await api.updateSupplier(
      accessToken: 'token',
      supplier: const Supplier(
        id: '99',
        name: 'Acme',
        nameAr: 'شركة أكمي',
        contactName: 'Asha',
        contactNameAr: 'عائشة',
        mobile: '0500000000',
      ),
    );
    expect(supplier.nameAr, 'شركة أكمي');
  });

  test('supplier transaction history uses the scoped endpoint', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/connector/api/suppliers/99/transactions');
        return http.Response(
          '{"data":[{"kind":"document","type":"purchase","reference":"P-1","amount":20.0},{"kind":"payment","method":"cash","amount":5.0}]}',
          200,
        );
      }),
    );
    final rows = await api.supplierTransactions('token', '99');
    expect(rows.length, 2);
    expect(rows.last['kind'], 'payment');
  });

  test(
    'product timeout reports progress without restarting the catalog',
    () async {
      final pages = <String?>[];
      final api = Api(
        client: MockClient((request) async {
          pages.add(request.url.queryParameters['page']);
          if (pages.length == 1) {
            return http.Response(
              '{"data":[{"id":1}],"meta":{"last_page":2}}',
              200,
            );
          }
          throw TimeoutException('slow connection');
        }),
      );
      await expectLater(
        api.productCatalogRows('token'),
        throwsA(
          isA<CatalogPageTimeout>()
              .having((e) => e.page, 'page', 2)
              .having((e) => e.loaded, 'loaded', 1)
              .having((e) => e.attempts, 'attempts', 2),
        ),
      );
      expect(pages, ['1', '2', '2']);
    },
  );

  test('large catalog retries only the interrupted page in order', () async {
    final pages = <int>[];
    final api = Api(
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        final page = int.parse(query['page']!);
        expect(query['per_page'], '100');
        pages.add(page);
        if (page == 49 && pages.length == 49) {
          return http.Response('{}', 503);
        }
        return http.Response(
          jsonEncode({
            'data': List.generate(
              page == 51 ? 7 : 100,
              (i) => {'id': (page - 1) * 100 + i},
            ),
            'links': {'next': page == 51 ? null : 'next'},
          }),
          200,
        );
      }),
    );
    final rows = await api.productCatalogRows('token');
    expect(pages, [...List.generate(49, (i) => i + 1), 49, 50, 51]);
    expect(rows.map((row) => row['id']), List.generate(5007, (i) => i));
  });

  test('catalog keeps the smaller page size after ERP rejection', () async {
    final requests = <String>[];
    final api = Api(
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        requests.add('${query['page']}/${query['per_page']}');
        if (requests.length == 1) return http.Response('{}', 422);
        return http.Response('{"data":[],"meta":{"last_page":2}}', 200);
      }),
    );
    await api.productCatalogRows('token');
    expect(requests, ['1/100', '1/25', '2/25']);
  });

  test('product catalog loads all numbered pages', () async {
    final requestedPages = <String?>[];
    final api = Api(
      client: MockClient((request) async {
        final query = request.url.queryParameters;
        expect(query['per_page'], '100');
        final page = query['page'];
        requestedPages.add(page);
        return http.Response(
          '{"data":[{"id":$page}],"meta":{"last_page":2}}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    final rows = await api.productCatalogRows('token');
    expect(requestedPages, ['1', '2']);
    expect(rows.map((row) => row['id']), [1, 2]);
  });

  test('products maps EazyERP price, stock, category, and image', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.headers['Authorization'], 'Bearer token-123');
        expect(request.url.queryParameters['per_page'], '100');
        expect(request.url.queryParameters['page'], '1');
        return http.Response(
          '''
          {"data":[{
            "id":1,"name":"Whole Wheat Flour","name_en":"Whole Wheat Flour","name_ar":"دقيق القمح الكامل","sku":"SKU-1001",
            "category":{"id":7,"name":"Grocery"},
            "unit":{"short_name":"pc"},
            "image_url":"http://localhost:8080/uploads/img/flour.jpg",
            "alert_quantity":"6.0000","is_inactive":0,
            "product_variations":[{"variations":[{
              "dpp_inc_tax":"36.7500","sell_price_inc_tax":"51.2500",
              "variation_location_details":[{"qty_available":"19.0000"}]
            }]}]
          }]}
        ''',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final products = await api.products('token-123');

    expect(products, hasLength(1));
    expect(products.single.name, 'Whole Wheat Flour');
    expect(products.single.displayName(false), 'Whole Wheat Flour');
    expect(products.single.displayName(true), 'دقيق القمح الكامل');
    expect(products.single.sellingPrice, 5125);
    expect(products.single.stock, 19);
    expect(products.single.categoryId, '7');
    expect(products.single.imageUrl, endsWith('/flour.jpg'));
  });

  test('authenticated requests refresh once and retry after a 401', () async {
    var requestCount = 0;
    var refreshCount = 0;
    final api = Api(
      client: MockClient((request) async {
        requestCount++;
        if (requestCount == 1) {
          expect(request.headers['Authorization'], 'Bearer expired-token');
          return http.Response('{"message":"Access token expired"}', 401);
        }
        expect(request.headers['Authorization'], 'Bearer refreshed-token');
        return http.Response('{"data":[]}', 200);
      }),
    );
    api.setAccessTokenRefresher(() async {
      refreshCount++;
      return 'refreshed-token';
    });

    final products = await api.products('expired-token');

    expect(products, isEmpty);
    expect(requestCount, 2);
    expect(refreshCount, 1);
  });

  test('categories loads product taxonomies from the backend', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.headers['Authorization'], 'Bearer token-123');
        expect(request.url.queryParameters['type'], 'product');
        return http.Response(
          '{"data":[{"id":7,"name":"Grocery","category_type":"product"}]}',
          200,
        );
      }),
    );

    final categories = await api.categories('token-123');

    expect(categories, hasLength(1));
    expect(categories.single.id, '7');
    expect(categories.single.name, 'Grocery');
  });

  test('category creation sends bilingual taxonomy data', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/connector/api/taxonomy');
        expect(request.headers['Authorization'], 'Bearer token-123');
        final body = jsonDecode(request.body);
        expect(body['name_en'], 'Bakery');
        expect(body['name_ar'], 'مخبز');
        expect(body['parent_id'], '7');
        return http.Response('{"data":{"id":8}}', 201);
      }),
    );

    await api.createCategory(
      accessToken: 'token-123',
      name: 'Bakery',
      nameAr: 'مخبز',
      parentId: '7',
    );
  });

  test(
    'SKU availability sends the edit exclusion and maps availability',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.url.path, '/connector/api/products/check-sku');
          final body = jsonDecode(request.body);
          expect(body['sku'], 'SKU-1000');
          expect(body['exclude_product_id'], '10');
          return http.Response('{"available":true}', 200);
        }),
      );

      final available = await api.checkSku(
        accessToken: 'token-123',
        sku: 'SKU-1000',
        excludeProductId: '10',
      );

      expect(available, isTrue);
    },
  );

  test('stock report follows backend pagination', () async {
    var requests = 0;
    final api = Api(
      client: MockClient((request) async {
        requests++;
        final page = request.url.queryParameters['page'];
        return http.Response(
          '{"data":[{"product_id":$page,"variation_id":$page,"product":"Item $page","sku":"SKU-$page","unit":"pc","stock":"2","alert_quantity":"1","unit_price":"5","location_name":"Main"}],"meta":{"last_page":2}}',
          200,
        );
      }),
    );

    final stock = await api.stockReport('token-123');

    expect(requests, 2);
    expect(stock.map((item) => item.name), ['Item 1', 'Item 2']);

    requests = 0;
    final page = await api.stockReportPage('token-123', 1);

    expect(requests, 1);
    expect(page.lastPage, 2);
    expect(page.items.single.name, 'Item 1');
  });

  test('create sale unwraps HTTP 200 item-level backend errors', () async {
    final api = Api(
      client: MockClient(
        (_) async => http.Response(
          '[{"headers":{},"original":{"error":{"message":"Stock allocation failed"}},"exception":null}]',
          200,
        ),
      ),
    );
    const product = Product(
      id: '1',
      variationId: '2',
      name: 'Rice',
      sku: 'SKU-1',
      barcode: 'SKU-1',
      categoryId: '3',
      purchasePrice: 4000,
      sellingPrice: 4900,
      stock: 2,
      minimumStock: 1,
    );

    expect(
      () => api.createSale(
        accessToken: 'token-123',
        locationId: '1',
        cashRegisterId: '27',
        customer: const Customer(id: '1', name: 'Walk-in'),
        lines: const [CartLine(product: product)],
        paymentMethod: 'cash',
        total: 4900,
        grossDiscount: 0,
        clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a001',
      ),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          'Stock allocation failed',
        ),
      ),
    );
  });

  test('create sale sends edited unit price and gross discount', () async {
    late Map<String, dynamic> payload;
    final api = Api(
      client: MockClient((request) async {
        payload = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('[{"id":10,"invoice_no":"INV-10"}]', 200);
      }),
    );
    const product = Product(
      id: '1',
      variationId: '2',
      name: 'Rice',
      sku: 'SKU-1',
      barcode: 'SKU-1',
      categoryId: '3',
      purchasePrice: 4000,
      sellingPrice: 4900,
      stock: 2,
      minimumStock: 1,
    );

    await api.createSale(
      accessToken: 'token-123',
      locationId: '1',
      cashRegisterId: '27',
      customer: const Customer(id: '1', name: 'Walk-in'),
      lines: const [
        CartLine(product: product, unitPriceOverride: 4550, discount: 150),
      ],
      paymentMethod: 'cash',
      total: 4200,
      grossDiscount: 200,
      clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a002',
      serviceTypeId: '15',
    );

    final sale = (payload['sells'] as List).single as Map<String, dynamic>;
    final line = (sale['products'] as List).single as Map<String, dynamic>;
    expect(sale['discount_type'], 'fixed');
    expect(
      sale['client_transaction_id'],
      '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a002',
    );
    expect(sale['discount_amount'], 2);
    expect(sale['types_of_service_id'], 15);
    expect(line['unit_price_inc_tax'], '45.50');
    expect(line.containsKey('unit_price'), isFalse);
    expect(line['quantity'], '1.0000');
    expect(line['tax_rate_id'], isNull);
    expect(line['discount_amount'], 1.5);
    expect(sale['client_calculation'], {
      'lines': [
        {
          'line_total': '44.00',
          'order_discount': '2.00',
          'payable_total': '42.00',
        },
      ],
      'subtotal': '44.00',
      'discount_total': '2.00',
      'order_tax_total': '0.00',
      'final_total': '42.00',
    });
    expect((sale['payments'] as List).single['amount'], 42);
    expect((sale['payments'] as List).single['method'], 'cash');
  });

  test(
    'create sale sends tax-inclusive unit price and tax rate to backend',
    () async {
      late Map<String, dynamic> payload;
      final api = Api(
        client: MockClient((request) async {
          payload = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('[{"id":11,"invoice_no":"INV-11"}]', 200);
        }),
      );
      const product = Product(
        id: '1',
        variationId: '2',
        name: 'Grape',
        sku: '20001',
        barcode: '20001',
        categoryId: '3',
        purchasePrice: 1000,
        sellingPrice: 1500,
        stock: 2,
        minimumStock: 1,
        taxPercent: 15,
        taxId: '3',
        sellingPriceIncludesTax: true,
      );

      await api.createSale(
        accessToken: 'token',
        locationId: '1',
        cashRegisterId: '27',
        customer: const Customer(id: '1', name: 'Walk-in'),
        lines: const [CartLine(product: product)],
        paymentMethod: 'cash',
        total: 1500,
        grossDiscount: 0,
        clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a003',
      );

      final sale = (payload['sells'] as List).single as Map<String, dynamic>;
      final line = (sale['products'] as List).single as Map<String, dynamic>;
      expect(line['unit_price_inc_tax'], '15.00');
      expect(line['tax_rate_id'], 3);
      expect(sale['client_calculation']['lines'][0]['line_total'], '15.00');
      expect(sale['client_calculation']['final_total'], '15.00');
      expect(line.containsKey('unit_price'), isFalse);
      expect((sale['payments'] as List).single['amount'], 15);
    },
  );

  test(
    'create sale accepts the idempotent backend response contract',
    () async {
      final api = Api(
        client: MockClient(
          (_) async => http.Response(
            '{"id":145,"official_invoice_no":"INV-000145",'
            '"invoice_pdf_url":"/connector/api/sell/145/pdf",'
            '"idempotent_replay":true}',
            200,
          ),
        ),
      );
      const product = Product(
        id: '1',
        variationId: '2',
        name: 'Rice',
        sku: 'SKU-1',
        barcode: 'SKU-1',
        categoryId: '3',
        purchasePrice: 4000,
        sellingPrice: 4900,
        stock: 2,
        minimumStock: 1,
      );

      final result = await api.createSale(
        accessToken: 'token-123',
        locationId: '1',
        cashRegisterId: '27',
        customer: const Customer(id: '1', name: 'Walk-in'),
        lines: const [CartLine(product: product)],
        paymentMethod: 'cash',
        total: 4900,
        grossDiscount: 0,
        clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a006',
      );

      expect(result['id'], 145);
      expect(result['official_invoice_no'], 'INV-000145');
      expect(result['idempotent_replay'], isTrue);
    },
  );

  test('create sale does not silently replay an unconfirmed request', () async {
    var attempts = 0;
    final api = Api(
      client: MockClient((request) async {
        attempts++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final sell = (body['sells'] as List).single as Map<String, dynamic>;
        expect(sell['client_transaction_id'], 'safe-retry-id');
        throw http.ClientException('stale mobile connection', request.url);
      }),
    );

    await expectLater(
      api.createSalePayload(
        accessToken: 'token-123',
        sell: const {
          'client_transaction_id': 'safe-retry-id',
          'location_id': 1,
          'contact_id': 1,
          'products': <Map<String, dynamic>>[],
        },
      ),
      throwsA(isA<ApiException>()),
    );

    expect(attempts, 1);
  });

  test(
    'card sale sends a card payment line using the connector contract',
    () async {
      Map<String, dynamic>? payload;
      final api = Api(
        client: MockClient((request) async {
          payload = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('[{"id":12,"invoice_no":"INV-12"}]', 200);
        }),
      );
      const product = Product(
        id: '1',
        variationId: '2',
        name: 'Rice',
        sku: 'SKU-1',
        barcode: 'SKU-1',
        categoryId: '3',
        purchasePrice: 4000,
        sellingPrice: 4900,
        stock: 2,
        minimumStock: 1,
      );

      await api.createSale(
        accessToken: 'token-123',
        locationId: '1',
        cashRegisterId: '27',
        customer: const Customer(id: '1', name: 'Walk-in'),
        lines: const [CartLine(product: product)],
        paymentMethod: 'card',
        total: 4900,
        grossDiscount: 0,
        clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a003',
      );

      final sale = (payload!['sells'] as List).single as Map<String, dynamic>;
      final payment = (sale['payments'] as List).single as Map<String, dynamic>;
      expect(payment, {'amount': 49, 'method': 'card'});
      expect(sale.containsKey('payment'), isFalse);
    },
  );

  test('create sale sends percentage gross discount', () async {
    Map<String, dynamic>? payload;
    final api = Api(
      client: MockClient((request) async {
        payload = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('[{"id":10,"invoice_no":"INV-10"}]', 200);
      }),
    );
    const product = Product(
      id: '1',
      variationId: '2',
      name: 'Rice',
      sku: 'SKU-1',
      barcode: 'SKU-1',
      categoryId: '3',
      purchasePrice: 4000,
      sellingPrice: 4900,
      stock: 2,
      minimumStock: 1,
    );

    await api.createSale(
      accessToken: 'token-123',
      locationId: '1',
      cashRegisterId: '27',
      customer: const Customer(id: '1', name: 'Walk-in'),
      lines: const [CartLine(product: product)],
      paymentMethod: 'cash',
      total: 4655,
      grossDiscount: 245,
      clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a004',
      grossDiscountType: 'percentage',
      grossDiscountRate: 5,
    );

    final sale = (payload!['sells'] as List).single as Map<String, dynamic>;
    expect(sale['discount_type'], 'percentage');
    expect(sale['discount_amount'], 5);
  });

  test('credit sale is paymentless and sends customer payment terms', () async {
    Map<String, dynamic>? payload;
    final api = Api(
      client: MockClient((request) async {
        payload = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('[{"id":11,"invoice_no":"INV-11"}]', 200);
      }),
    );
    const product = Product(
      id: '1',
      variationId: '2',
      name: 'Rice',
      sku: 'SKU-1',
      barcode: 'SKU-1',
      categoryId: '3',
      purchasePrice: 4000,
      sellingPrice: 4900,
      stock: 2,
      minimumStock: 1,
    );

    await api.createSale(
      accessToken: 'token-123',
      locationId: '1',
      cashRegisterId: '27',
      customer: const Customer(
        id: '15',
        name: 'Riyadh Retail',
        payTermNumber: '30',
        payTermType: 'days',
      ),
      lines: const [CartLine(product: product)],
      paymentMethod: 'credit',
      total: 4900,
      grossDiscount: 0,
      clientTransactionId: '4d2f6b17-4e4b-4f2d-9a1d-0aa1d7a5a005',
      isCreditSale: true,
    );

    final sale = (payload!['sells'] as List).single as Map<String, dynamic>;
    expect(sale.containsKey('payments'), isFalse);
    expect(sale['pay_term_number'], 30);
    expect(sale['pay_term_type'], 'days');
  });

  test('quick product retains VAT on the first cart line when ERP omits tax details', () async {
    final api = Api(client: MockClient((request) async {
      expect(request.body, matches(RegExp(r'name="tax"\r?\n\r?\n3')));
      return http.Response(
        '{"data":{"id":8,"tax":3,"product_variations":[{"variations":[{"id":11}]}]}}',
        201,
      );
    }));
    final product = await api.createProduct(
      accessToken: 'token', quick: true,
      draft: const ProductDraft(
        name: 'Tea', sku: '00123', unitId: '1', purchasePrice: 0,
        sellingPrice: 1000, sellingPriceIncTax: 1150, taxId: '3',
        taxPercent: 15, taxType: 'inclusive', openingStock: 5, locationIds: ['1'],
      ),
    );
    final line = CartLine(product: product);
    expect(product.taxId, '3');
    expect(line.tax, 150);
    expect(line.total, 1150);
  });

  test('quick product saves retain the barcode when ERP returns only variation IDs', () async {
    final api = Api(client: MockClient((request) async => http.Response(
      '{"data":{"id":8,"product_variations":[{"variations":[{"id":11}]}]}}',
      201,
    )));
    final product = await api.createProduct(
      accessToken: 'token',
      quick: true,
      draft: const ProductDraft(
        name: 'Tea', sku: '00123', unitId: '1', purchasePrice: 0,
        sellingPrice: 400, openingStock: 5, locationIds: ['1'],
      ),
    );
    expect(product.sku, '00123');
    expect(product.barcode, '00123');
    expect(product.variationId, '11');
    expect(product.sellingPrice, 400);
    expect(product.stock, 5);
  });

  test('standard and quick product creation use their API contracts', () async {
    final seen = <Uri>[];
    final api = Api(
      client: MockClient((request) async {
        seen.add(request.url);
        expect(request.method, 'POST');
        expect(request.headers['Authorization'], 'Bearer token-123');
        expect(request.body, contains('name="name"'));
        expect(request.body, contains('Test Product'));
        expect(request.body, contains('name="name_en"'));
        expect(request.body, contains('Test Product'));
        expect(request.body, contains('name="name_ar"'));
        expect(request.body, contains('منتج تجريبي'));
        expect(request.body, matches(RegExp(r'name="tax"\r?\n\r?\n3')));
        expect(
          request.body,
          matches(RegExp(r'name="tax_type"\r?\n\r?\ninclusive')),
        );
        return http.Response(
          _productResponse,
          201,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    const draft = ProductDraft(
      name: 'Test Product',
      nameEn: 'Test Product',
      nameAr: 'منتج تجريبي',
      unitId: '1',
      taxId: '3',
      taxType: 'inclusive',
      purchasePrice: 1000,
      sellingPrice: 1250,
      locationIds: ['2'],
      openingStock: 4,
    );

    await api.createProduct(accessToken: 'token-123', draft: draft);
    await api.createProduct(
      accessToken: 'token-123',
      draft: draft,
      quick: true,
    );

    expect(seen[0].path, '/connector/api/products');
    expect(seen[1].path, '/connector/api/products/save_quick_product');
  });

  test('optional product price fields are omitted when blank', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.body, isNot(contains('name="single_dpp"')));
        expect(request.body, isNot(contains('name="single_dpp_inc_tax"')));
        expect(request.body, isNot(contains('name="single_dsp"')));
        expect(request.body, contains('name="single_dsp_inc_tax"'));
        return http.Response(
          _productResponse,
          201,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

    await api.createProduct(
      accessToken: 'token-123',
      draft: const ProductDraft(
        name: 'Optional price product',
        unitId: '1',
        purchasePrice: null,
        purchasePriceIncTax: null,
        sellingPrice: null,
        sellingPriceIncTax: 1250,
      ),
    );
  });

  test(
    'blank product SKU is generated before the stateless API call',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.body, contains('name="sku"'));
          expect(request.body, contains('GM-'));
          return http.Response(_productResponse, 201);
        }),
      );

      await api.createProduct(
        accessToken: 'token-123',
        draft: const ProductDraft(
          name: 'Auto SKU Product',
          unitId: '1',
          purchasePrice: 1000,
          sellingPrice: 1250,
        ),
      );
    },
  );

  test('product edit sends a multipart PATCH override', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/products/8');
        expect(request.body, contains('name="_method"'));
        expect(request.body, contains('PATCH'));
        return http.Response(_productResponse, 200);
      }),
    );

    await api.updateProduct(
      accessToken: 'token-123',
      product: _product,
      draft: const ProductDraft(
        name: 'Test Product',
        unitId: '1',
        purchasePrice: 1000,
        sellingPrice: 1250,
      ),
    );
  });

  test('bulk update sends selected product and variation IDs', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/products/bulk-update');
        expect(request.body, contains('"id":8'));
        expect(request.body, contains('"11"'));
        expect(request.body, contains('"category_id":3'));
        return http.Response('{"data":[$_productJson]}', 200);
      }),
    );

    final products = await api.bulkUpdateProducts(
      accessToken: 'token-123',
      products: const [_product],
      categoryId: '3',
      sellingPrice: 1500,
    );
    expect(products, hasLength(1));
  });

  test('product import uploads products_file and maps imported rows', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/import-products/store');
        expect(request.body, contains('name="products_file"'));
        expect(request.body, contains('filename="products.csv"'));
        return http.Response(
          '{"data":[$_productJson],"meta":{"imported":1}}',
          201,
        );
      }),
    );

    final products = await api.importProducts(
      accessToken: 'token-123',
      bytes: 'product_name\nTest'.codeUnits,
      fileName: 'products.csv',
    );
    expect(products.single.id, '8');
  });

  test('sale return history maps parent invoice and refund metadata', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/list-sell-return');
        expect(request.url.queryParameters['per_page'], '-1');
        expect(request.headers['Authorization'], 'Bearer token-123');
        return http.Response(
          '''{"data":[{"id":71,"invoice_no":"SR-0071","return_parent_id":41,"transaction_date":"2026-08-16 14:30:00","final_total":"-75.50","payment_status":"paid","contact":{"name":"Riyadh Retail"},"payment_lines":[{"method":"cash"}],"return_parent_sell":{"id":41,"invoice_no":"INV-0041"}}]}''',
          200,
        );
      }),
    );

    final returns = await api.saleReturns('token-123');

    expect(returns, hasLength(1));
    expect(returns.single.invoiceNo, 'SR-0071');
    expect(returns.single.parentInvoiceNo, 'INV-0041');
    expect(returns.single.customerName, 'Riyadh Retail');
    expect(returns.single.total, 7550);
    expect(returns.single.paymentMethod, 'cash');
  });

  test('ZATCA status maps safe integration and location metadata', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/zatca/status');
        expect(request.headers['Authorization'], 'Bearer token-123');
        return http.Response(
          '{"data":{"installed":true,"subscription_enabled":true,"sync_frequency":"instant","locations":[{"id":2,"name":"Main Store","configured":true,"portal_mode":"simulation"}],"totals":{"pending":2,"success":18,"failed":1}}}',
          200,
        );
      }),
    );

    final status = await api.zatcaStatus('token-123');

    expect(status.installed, isTrue);
    expect(status.locations.single.portalMode, 'simulation');
    expect(status.totals.success, 18);
  });

  test('invoice layouts map the ERP assignment and preview metadata', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/invoice-layouts');
        expect(request.url.queryParameters['location_id'], '3');
        expect(request.url.queryParameters['document_type'], 'pos');
        expect(request.headers['Authorization'], 'Bearer token-123');
        return http.Response(
          '{"data":{"location_id":3,"document_type":"pos","current_layout_id":8,"layouts":[{"id":8,"name":"Arabic Tax Invoice","design":"english-arabic-copy","design_name":"Arabic-English Letterhead","is_selected":true,"offline_supported":true,"renderer_profile":"a4-bilingual-v1","offline_config_url":"https://example.test/offline","preview_url":"https://example.test/preview"}]}}',
          200,
        );
      }),
    );

    final catalog = await api.invoiceLayouts(
      accessToken: 'token-123',
      locationId: '3',
    );

    expect(catalog.currentLayoutId, '8');
    expect(catalog.selectedLayout?.name, 'Arabic Tax Invoice');
    expect(catalog.layouts.single.design, 'english-arabic-copy');
    expect(catalog.layouts.single.offlineSupported, isTrue);
    expect(catalog.layouts.single.rendererProfile, 'a4-bilingual-v1');
  });

  test(
    'offline invoice manifest and assets use authenticated endpoints',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.headers['Authorization'], 'Bearer token-123');
          if (request.url.path.endsWith('/offline-config')) {
            expect(request.url.queryParameters['location_id'], '3');
            return http.Response(
              '{"data":{"contract_version":"1.0","layout":{"id":8,"location_id":3,"document_type":"pos","revision":"sha256:test"}}}',
              200,
            );
          }
          expect(
            request.url.path,
            '/connector/api/invoice-layouts/8/assets/logo',
          );
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );

      final manifest = await api.offlineInvoiceLayoutConfig(
        accessToken: 'token-123',
        layoutId: '8',
        locationId: '3',
      );
      final asset = await api.authenticatedAsset(
        'token-123',
        'https://example.test/connector/api/invoice-layouts/8/assets/logo',
      );

      expect((manifest['layout'] as Map)['revision'], 'sha256:test');
      expect(asset, [1, 2, 3]);
    },
  );

  test(
    'assigning an invoice layout updates then reloads the ERP catalog',
    () async {
      var calls = 0;
      final api = Api(
        client: MockClient((request) async {
          calls++;
          if (request.method == 'PATCH') {
            expect(
              request.url.path,
              '/connector/api/business-location/3/invoice-layout',
            );
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['invoice_layout_id'], 12);
            expect(body['document_type'], 'pos');
            return http.Response(
              '{"success":true,"data":{"location_id":3,"document_type":"pos","invoice_layout_id":12}}',
              200,
            );
          }
          return http.Response(
            '{"data":{"location_id":3,"document_type":"pos","current_layout_id":12,"layouts":[]}}',
            200,
          );
        }),
      );

      final catalog = await api.assignInvoiceLayout(
        accessToken: 'token-123',
        locationId: '3',
        layoutId: '12',
      );

      expect(calls, 2);
      expect(catalog.currentLayoutId, '12');
    },
  );

  test('invoice access denial preserves 403 without resubmitting a sale', () async {
    final requests = <String>[];
    final api = Api(client: MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      return http.Response('{"message":"Unauthorized action."}', 403);
    }));
    await expectLater(
      api.finalizedSaleInvoicePdf('token', '611'),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
    expect(requests, ['GET /connector/api/sell/611/pdf']);
  });

  test('ERP preview and finalized sale endpoints return PDF bytes', () async {
    final paths = <String>[];
    final queries = <Map<String, String>>[];
    final api = Api(
      client: MockClient((request) async {
        paths.add(request.url.path);
        queries.add(request.url.queryParameters);
        return http.Response.bytes(
          utf8.encode('%PDF-1.4\n%%EOF'),
          200,
          headers: {
            'content-type': 'application/pdf',
            'content-disposition': 'attachment; filename="INVOICE-0145.pdf"',
          },
        );
      }),
    );

    final preview = await api.previewInvoiceLayout(
      accessToken: 'token-123',
      layoutId: '8',
      locationId: '3',
      transactionId: '145',
    );
    final finalPdf = await api.finalizedSaleInvoicePdf(
      'token-123',
      '145',
      invoiceLayoutId: '8',
    );

    expect(paths, [
      '/connector/api/invoice-layouts/8/preview',
      '/connector/api/sell/145/pdf',
    ]);
    expect(queries.last, {'invoice_layout_id': '8'});
    expect(preview.fileName, 'INVOICE-0145.pdf');
    expect(finalPdf.bytes, utf8.encode('%PDF-1.4\n%%EOF'));
  });

  test('invoice layouts expose paper routing metadata', () async {
    final api = Api(
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': {
              'location_id': 3,
              'document_type': 'pos',
              'current_layout_id': 8,
              'layouts': [
                {
                  'id': 8,
                  'name': 'Thermal receipt',
                  'design': 'ar-recipt',
                  'paper_format': 'thermal_80mm',
                  'paper_width_mm': 80,
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );

    final catalog = await api.invoiceLayouts(
      accessToken: 'token-123',
      locationId: '3',
    );
    expect(catalog.layouts.single.paperFormat, 'thermal_80mm');
    expect(catalog.layouts.single.paperWidthMm, 80);
    expect(catalog.layouts.single.paperLabel, 'Thermal 80 mm');
  });

  test('ERP preview rejects an implausibly large backend PDF', () async {
    final malformedPdf = StringBuffer('%PDF-1.4\n')
      ..writeAll(List.filled(101, '/Type /Page\n'))
      ..write('%%EOF');
    final api = Api(
      client: MockClient(
        (_) async => http.Response.bytes(
          latin1.encode(malformedPdf.toString()),
          200,
          headers: {'content-type': 'application/pdf'},
        ),
      ),
    );

    await expectLater(
      api.previewInvoiceLayout(
        accessToken: 'token-123',
        layoutId: '4',
        locationId: '3',
        transactionId: '15',
      ),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('invalid 101-page invoice preview'),
        ),
      ),
    );
  });

  test(
    'business invoice identity maps and updates the shared profile',
    () async {
      var calls = 0;
      final api = Api(
        client: MockClient((request) async {
          calls++;
          if (request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'data': {
                  'company': {'name': 'GreenMart', 'tax_number_1': 'VAT-1'},
                  'invoice_identity': {
                    'enabled': true,
                    'commercial_registration_number': 'CRN-1',
                    'default_phone': '+9665',
                    'default_address_en': 'Riyadh',
                    'default_address_ar': 'Riyadh AR',
                    'show': {
                      'business_name': true,
                      'vat_number': false,
                      'crn': true,
                      'phone': true,
                      'address': true,
                    },
                  },
                },
              }),
              200,
            );
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect((body['invoice_identity'] as Map)['enabled'], isTrue);
          expect(
            ((body['invoice_identity'] as Map)['show'] as Map)['vat_number'],
            isFalse,
          );
          return http.Response(
            jsonEncode({
              'data': {
                'company': {'name': 'GreenMart', 'tax_number_1': 'VAT-1'},
                'invoice_identity': {
                  'enabled': true,
                  'commercial_registration_number': 'CRN-1',
                  'default_phone': '+9665',
                  'default_address_en': 'Riyadh',
                  'default_address_ar': 'Riyadh AR',
                  'show': {
                    'business_name': true,
                    'vat_number': false,
                    'crn': true,
                    'phone': true,
                    'address': true,
                  },
                },
              },
            }),
            200,
          );
        }),
      );

      final settings = await api.businessSettings('token');
      await api.updateBusinessSettings(
        accessToken: 'token',
        name: settings.name,
        taxNumber: settings.taxNumber,
        invoiceIdentity: settings.invoiceIdentity,
      );

      expect(calls, 2);
      expect(settings.invoiceIdentity.commercialRegistrationNumber, 'CRN-1');
      expect(settings.invoiceIdentity.showVatNumber, isFalse);
    },
  );

  test('location invoice identity sends nullable overrides', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(
          request.url.path,
          '/connector/api/business-location/3/invoice-identity',
        );
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['phone'], isNull);
        expect(body['address_en'], 'Jeddah');
        return http.Response(
          '{"data":{"location_id":3,"overrides":{"phone":null,"address_en":"Jeddah","address_ar":null},"effective":{"phone":"+9665","address":"Jeddah","address_en":"Jeddah","address_ar":""}}}',
          200,
        );
      }),
    );

    final identity = await api.updateLocationInvoiceIdentity(
      accessToken: 'token',
      locationId: '3',
      phone: '',
      addressEn: 'Jeddah',
      addressAr: '',
    );

    expect(identity.phoneOverride, isEmpty);
    expect(identity.effectivePhone, '+9665');
    expect(identity.effectiveAddressEn, 'Jeddah');
  });

  test('business settings update sends only the overselling flag', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/business-settings');
        expect(request.method, 'PATCH');
        expect(jsonDecode(request.body), {'allow_overselling': true});
        return http.Response(
          '{"success":true,"data":{"sales":{"allow_overselling":true}}}',
          200,
        );
      }),
    );

    expect(await api.updateFlutterPosOverselling('token-123', true), isTrue);
  });

  test(
    'ZATCA onboarding sends exact device contract without client secrets',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.url.path, '/connector/api/zatca/onboarding/2');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['otp'], '123456');
          expect(body['country_code'], 'SA');
          expect(body['invoice_type'], '1100');
          expect(body, isNot(contains('client_secret')));
          return http.Response(
            '{"success":true,"data":{"location_id":2,"name":"Main Store","configured":true,"portal_mode":"simulation"}}',
            200,
          );
        }),
      );

      final location = await api.onboardZatca(
        accessToken: 'token-123',
        locationId: '2',
        draft: const ZatcaOnboardingDraft(
          portalMode: 'simulation',
          otp: '123456',
          email: 'zatca@example.test',
          commonName: 'Main Store Device',
          organizationUnitName: 'Main Store',
          organizationName: 'Eazy POS LLC',
          vatNumber: '300000000000003',
          invoiceType: '1100',
          registeredAddress: 'RRRD2929',
          businessCategory: 'Retail',
        ),
      );

      expect(location.configured, isTrue);
    },
  );

  test('ZATCA rejected invoice is returned as a retry result', () async {
    final api = Api(
      client: MockClient(
        (request) async => http.Response(
          '{"success":false,"message":"ZATCA rejected the invoice.","data":{"sale_id":55,"zatca_status":"failed"}}',
          409,
        ),
      ),
    );

    final result = await api.syncZatcaInvoice('token-123', '55');

    expect(result.success, isFalse);
    expect(result.status, 'failed');
    expect(result.message, contains('rejected'));
  });

  test('ZATCA sales return submits to the credit-note sync endpoint', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, '/connector/api/zatca/returns/71/sync');
        expect(request.headers['Authorization'], 'Bearer token-123');
        return http.Response(
          '{"success":true,"message":"Credit note submitted.","data":{"zatca_status":"success"}}',
          200,
        );
      }),
    );

    final result = await api.syncZatcaReturn('token-123', '71');

    expect(result.success, isTrue);
    expect(result.status, 'success');
    expect(result.message, contains('Credit note'));
  });

  test('ZATCA invoice queue maps filters and backend pagination', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/connector/api/zatca/invoices');
        expect(request.url.queryParameters['status'], 'pending');
        expect(request.url.queryParameters['search'], 'INV-77');
        expect(request.url.queryParameters['page'], '2');
        return http.Response(
          '''{"data":[{"id":77,"invoice_no":"INV-77","zatca_status":"pending","transaction_date":"2026-08-18 09:30:00","final_total":"150.50","location_name":"Main Store","customer":{"name":"Retail Customer","mobile":"500000000"}}],"meta":{"current_page":2,"last_page":3,"per_page":20,"total":41}}''',
          200,
        );
      }),
    );

    final result = await api.zatcaInvoices(
      'token-123',
      const ZatcaListFilter(status: 'pending', search: 'INV-77', page: 2),
    );

    expect(result.items.single.invoiceNo, 'INV-77');
    expect(result.items.single.customerName, 'Retail Customer');
    expect(result.items.single.total, 150.5);
    expect(result.currentPage, 2);
    expect(result.total, 41);
  });

  test(
    'ZATCA return bulk sync sends the documented invoice_ids payload',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/connector/api/zatca/returns/syncBulk');
          expect(jsonDecode(request.body), {
            'invoice_ids': [71, 72],
          });
          return http.Response(
            '''{"success":true,"summary":{"requested":2,"successful":1,"failed":1},"data":[{"id":71,"success":true,"zatca_status":"success","message":"Submitted"},{"id":72,"success":false,"zatca_status":"failed","message":"Rejected"}]}''',
            200,
          );
        }),
      );

      final result = await api.syncZatcaReturnsBulk('token-123', ['71', '72']);

      expect(result.requested, 2);
      expect(result.successful, 1);
      expect(result.failed, 1);
      expect(result.results.last.success, isFalse);
    },
  );

  test('ZATCA settings update and sync summary map the backend contract', () async {
    var calls = 0;
    final api = Api(
      client: MockClient((request) async {
        calls++;
        if (request.method == 'PATCH') {
          expect(request.url.path, '/connector/api/zatca/settings');
          expect(jsonDecode(request.body)['sync_frequency'], 'instant');
          return http.Response(
            '''{"data":{"sync_frequency":"instant","disable_discount":true,"disable_order_tax":false,"default_sales_discount":"0","locations":[{"location_id":2,"location_name":"Main Store","sync_from_datetime":"2026-08-18 00:00:00"}]}}''',
            200,
          );
        }
        expect(request.url.path, '/connector/api/zatca/sync-summary');
        return http.Response(
          '''{"data":{"total_invoices":10,"pending_not_synced":2,"successful":7,"failed":1,"developer_synced":3,"simulation_synced":4}}''',
          200,
        );
      }),
    );

    final settings = await api.updateZatcaSettings('token-123', {
      'sync_frequency': 'instant',
    });
    final summary = await api.zatcaSyncSummary('token-123');

    expect(settings.syncFrequency, 'instant');
    expect(settings.locations.single.name, 'Main Store');
    expect(summary.pending, 2);
    expect(summary.simulationSynced, 4);
    expect(calls, 2);
  });

  test('subscription maps package allowance and active login users', () async {
    final api = Api(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/active-subscription')) {
          return http.Response(
            '{"data":{"end_date":"2026-12-31","package_details":{"name":"Standard","user_count":5}}}',
            200,
          );
        }
        expect(request.url.path, endsWith('/connector/api/user'));
        return http.Response(
          '{"data":[{"allow_login":1,"status":"active"},{"allow_login":"1","status":"active"},{"allow_login":0,"status":"active"}]}',
          200,
        );
      }),
    );

    final result = await api.activeSubscription('token-123');

    expect(result.tier, SubscriptionTier.standard);
    expect(result.includedUsers, 3);
    expect(result.userLimit, 5);
    expect(result.additionalUsers, 2);
    expect(result.activeUsers, 2);
    expect(result.remainingUsers, 3);
  });

  test(
    'Lite remains limited to one user even with a higher API limit',
    () async {
      final api = Api(
        client: MockClient((request) async {
          if (request.url.path.endsWith('/active-subscription')) {
            return http.Response(
              '{"data":{"package_details":{"name":"Lite","user_count":9}}}',
              200,
            );
          }
          return http.Response(
            '{"data":[{"allow_login":1,"status":"active"}]}',
            200,
          );
        }),
      );

      final result = await api.activeSubscription('token-123');

      expect(result.userLimit, 1);
      expect(result.canBuyAdditionalUsers, isFalse);
      expect(result.canAddUser, isFalse);
    },
  );

  test('report sends filters and returns the paginated contract', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/connector/api/reports/sales');
        expect(request.url.queryParameters, {
          'start_date': '2026-08-01',
          'end_date': '2026-08-25',
          'location_id': '3',
          'page': '2',
          'per_page': '20',
        });
        expect(request.headers['Authorization'], 'Bearer token-123');
        return http.Response(
          '{"current_page":2,"last_page":3,"total":41,"data":[],"summary":{"row_count":41,"final_total":1200}}',
          200,
        );
      }),
    );

    final result = await api.report('token-123', 'sales', {
      'start_date': '2026-08-01',
      'end_date': '2026-08-25',
      'location_id': '3',
      'page': '2',
      'per_page': '20',
    });

    expect(result['current_page'], 2);
    expect((result['summary'] as Map)['final_total'], 1200);
  });

  test('sales history uses the period summary across invoice pages', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/reports/sales');
        expect(request.url.queryParameters, {
          'per_page': '1',
          'start_date': '2026-11-01',
          'end_date': '2026-11-30',
        });
        return http.Response(
          '{"data":[{"final_total":"42.00"}],'
          '"summary":{"row_count":27,"final_total":"1234.56"}}',
          200,
        );
      }),
    );

    final summary = await api.salesHistorySummary(
      'token',
      startDate: '2026-11-01',
      endDate: '2026-11-30',
    );

    expect(summary, (total: 123456, invoices: 27));
  });

  test('voucher list preserves decimal strings and pagination', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/connector/api/accounting/vouchers');
        expect(request.url.queryParameters['type'], 'receipt_voucher');
        expect(request.url.queryParameters['party'], 'Ahmed');
        expect(request.headers['Authorization'], 'Bearer token');
        return http.Response(
          '{"data":[{"id":42,"type":"receipt_voucher",'
          '"ref_no":"RV-000042","revision":1,"submission_key":"key",'
          '"operation_date":"2026-10-31T14:30","location_id":1,'
          '"party_mode":"contact","contact_id":25,'
          '"party_label":"Ahmed","cash_account_id":10,'
          '"counter_account_id":20,"amount":"150.0000",'
          '"advance_amount":"50.0000","payment_method":"cash"}],'
          '"meta":{"current_page":2,"last_page":4,"total":76}}',
          200,
        );
      }),
    );

    final result = await api.vouchers(
      'token',
      type: VoucherType.receipt,
      page: 2,
      party: 'Ahmed',
    );

    expect(result.page, 2);
    expect(result.lastPage, 4);
    expect(result.total, 76);
    expect(result.items.single.amount, '150.0000');
    expect(result.items.single.partyLabel, 'Ahmed');
  });

  test('voucher options map simplified parties, accounts and defaults', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.path, '/connector/api/accounting/vouchers/options');
        return http.Response(
          '{"data":{"type":"receipt_voucher","party_modes":["contact","ledger"],'
          '"payment_methods":["cash"],'
          '"accounts":[],"source_accounts":[{"id":10,"name":"Cash",'
          '"display_name":"1010 · Main Cash","gl_code":"1010",'
          '"primary_type":"asset","cash_kind":"cash"}],'
          '"party_accounts":[{"id":40,"name":"Rent",'
          '"display_name":"5100 · Rent","gl_code":"5100",'
          '"primary_type":"expense","party_selection":"ledger:40"}],'
          '"locations":[{"id":3,"name":"Main",'
          '"control_account_id":20,"default_source_account_id":10}],'
          '"defaults":{"operation_date":"2026-11-09T01:20:00+00:00",'
          '"payment_method":"cash"}}}',
          200,
        );
      }),
    );

    final options = await api.voucherOptions('token', VoucherType.receipt);

    expect(options.sourceAccounts.single.label, '1010 · Main Cash');
    expect(options.partyAccounts.single.partySelection, 'ledger:40');
    expect(options.locations.single.defaultSourceAccountId, 10);
    expect(options.defaultPaymentMethod, 'cash');
    expect(options.defaultOperationDate, isNotNull);
  });

  test('voucher create sends the complete string-money snapshot', () async {
    late http.Request captured;
    final api = Api(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '{"data":{"id":7,"type":"contra_voucher",'
          '"ref_no":"CV-000007","revision":1,"submission_key":"uuid",'
          '"operation_date":"2026-10-31T14:30","location_id":1,'
          '"party_mode":"none","cash_account_id":10,'
          '"counter_account_id":11,"amount":"500.0000"}}',
          201,
        );
      }),
    );
    const draft = VoucherDraft(
      type: VoucherType.contra,
      submissionKey: 'uuid',
      locationId: 1,
      operationDate: '2026-10-31T14:30',
      partyMode: 'none',
      cashAccountId: 10,
      counterAccountId: 11,
      amount: '500.0000',
      note: 'Cash deposited',
    );

    final result = await api.saveVoucher('token', draft);
    final body = jsonDecode(captured.body) as Map<String, dynamic>;

    expect(captured.method, 'POST');
    expect(body['amount'], '500.0000');
    expect(body['amount'], isA<String>());
    expect(body['submission_key'], 'uuid');
    expect(result.reference, 'CV-000007');
  });

  test('voucher account configuration sends an atomic batch', () async {
    late http.Request captured;
    final api = Api(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          '{"data":{"accounts":[{"id":10,"name":"Main cash",'
          '"is_active":1,"voucher_cash_kind":"cash",'
          '"voucher_payment_account_id":5}],'
          '"core_accounts":[{"id":5,"name":"Cash drawer"}]}}',
          200,
        );
      }),
    );

    final result = await api.updateVoucherConfiguration('token', const [
      {'id': 10, 'kind': 'cash', 'core_id': 5},
    ]);

    expect(captured.method, 'PATCH');
    expect(
      captured.url.path,
      '/connector/api/accounting/vouchers/configuration',
    );
    expect((jsonDecode(captured.body) as Map)['accounts'], [
      {'id': 10, 'kind': 'cash', 'core_id': 5},
    ]);
    expect(result.accounts.single.kind, 'cash');
    expect(result.coreAccounts.single.name, 'Cash drawer');
  });

  test(
    'quotation advance loads eligible branch accounts and defaults',
    () async {
      final api = Api(
        client: MockClient((request) async {
          expect(
            request.url.path,
            endsWith('/business-location/3/quotation-advance-payment-methods'),
          );
          expect(request.headers['Authorization'], 'Bearer token');
          return http.Response(
            '{"data":{"location_id":3,"enabled":true,"payment_methods":['
            '{"name":"cash","label":"Cash","default_account_id":37,'
            '"accounts":[{"id":37,"name":"Cash on hand"}]},'
            '{"name":"cheque","label":"Cheque","default_account_id":null,'
            '"accounts":[{"id":18,"name":"Card clearing"}]}]}}',
            200,
          );
        }),
      );
      final methods = await api.quotationAdvancePaymentMethods('token', '3');
      expect(methods.first.code, 'cash');
      expect(methods.first.label, 'Cash');
      expect(methods.first.defaultAccountId, 37);
      expect(methods.first.accounts, {37: 'Cash on hand'});
      expect(methods.last.code, 'cheque');
      expect(methods.last.defaultAccountId, isNull);
      expect(methods.last.accounts, {18: 'Card clearing'});
    },
  );

  for (final accountId in <int?>[null, 14]) {
    test(
      'quotation advance with account $accountId is sent without ordinary payments',
      () async {
        late Map<String, dynamic> sale;
        final api = Api(
          client: MockClient((request) async {
            sale = ((jsonDecode(request.body) as Map)['sells'] as List).single;
            return http.Response(
              '{"data":[{"transaction_id":9,"invoice_no":"Q-9",'
              '"customer_advance":{"id":4,"reference":"AR-4",'
              '"amount":"115.00","remaining":"115.00",'
              '"zatca_status":"pending"}}]}',
              201,
            );
          }),
        );

        final result = await api.createSale(
          accessToken: 'token',
          locationId: '1',
          customer: const Customer(id: '2', name: 'Customer'),
          lines: const [CartLine(product: _product, quantity: 1)],
          total: 1250,
          grossDiscount: 0,
          clientTransactionId: 'stable-quotation-id',
          isQuotation: true,
          quotationDeliveryDate: '2026-12-01',
          vehicleNumber: 'ABC 123',
          quotationAdvance: QuotationAdvanceDraft(
            amount: '115.00',
            method: 'cash',
            accountId: accountId,
            category: 'S',
          ),
        );

        expect(sale['client_transaction_id'], 'stable-quotation-id');
        expect(sale.containsKey('payments'), isFalse);
        expect(sale['quotation_advance'], {
          'amount': '115.00',
          'method': 'cash',
          if (accountId != null) 'account_id': accountId,
          'category': 'S',
        });
        expect(result['customer_advance']['reference'], 'AR-4');
      },
    );
  }

  test('customer advances list preserves balances and pagination', () async {
    final api = Api(
      client: MockClient((request) async {
        expect(request.url.queryParameters['contact_id'], '2');
        expect(request.url.queryParameters['location_id'], '1');
        return http.Response(
          '{"data":[{"id":4,"reference":"AR-4","amount":"115.00",'
          '"remaining":"57.50","zatca_status":"accepted"}],'
          '"meta":{"current_page":1,"last_page":1,"total":1}}',
          200,
        );
      }),
    );

    final page = await api.customerAdvances(
      'token',
      contactId: 2,
      locationId: 1,
    );
    expect(page.items.single.remainingMinor, 5750);
    expect(page.items.single.zatcaStatus, 'accepted');
  });

  test('sale applies advance and sends only the remaining payment', () async {
    late Map<String, dynamic> sale;
    final api = Api(
      client: MockClient((request) async {
        sale = ((jsonDecode(request.body) as Map)['sells'] as List).single;
        return http.Response(
          '{"data":[{"transaction_id":10,"invoice_no":"INV-10"}]}',
          201,
        );
      }),
    );
    await api.createSale(
      accessToken: 'token',
      locationId: '1',
      customer: const Customer(id: '2', name: 'Customer'),
      lines: const [CartLine(product: _product, quantity: 1)],
      payments: const [PaymentAllocation(method: 'cash', amount: 675)],
      total: 1250,
      grossDiscount: 0,
      clientTransactionId: 'stable-sale-id',
      customerAdvance: const CustomerAdvance(
        id: 4,
        reference: 'AR-4',
        amount: '5.75',
        remaining: '57.50',
        zatcaStatus: 'accepted',
      ),
    );
    expect(sale['customer_advance'], {'id': 4, 'amount': '5.75'});
    expect((sale['payments'] as List).single['amount'], 6.75);
  });
}

const _product = Product(
  id: '8',
  variationId: '11',
  name: 'Test Product',
  sku: 'TEST-8',
  barcode: 'TEST-8',
  categoryId: '3',
  purchasePrice: 1000,
  sellingPrice: 1250,
  stock: 4,
  minimumStock: 1,
  unitId: '1',
);

const _productJson =
    '''{"id":8,"name":"Test Product","sku":"TEST-8","unit":{"id":1,"short_name":"pc"},"category":{"id":3},"product_variations":[{"variations":[{"id":11,"dpp_inc_tax":"10","sell_price_inc_tax":"12.5","variation_location_details":[]}]}]}''';
const _productResponse = '{"data":$_productJson}';
