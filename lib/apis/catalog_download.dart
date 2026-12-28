import 'page_store_stub.dart' if (dart.library.io) 'page_store_io.dart';

class CatalogDownload {
  CatalogDownload(this.active, this.progress, {String? key})
    : _disk = key == null ? null : PageStore(key);

  final bool Function() active;
  final void Function(String resource, int count, int? total) progress;
  final PageStore? _disk;
  final _pages = <String, Map<String, dynamic>>{};
  final _live = <String>{};
  final _previous = <String, String>{};

  void check() {
    if (!active()) throw StateError('Catalog session ended');
  }

  Future<Map<String, dynamic>?> read(
    String resource,
    int page,
    int size,
  ) async {
    check();
    final name = '$resource-$size-$page';
    if (_pages.containsKey(name)) return _pages[name];
    // Only reuse an unbroken prefix. Never splice older pages after a gap.
    if (!_live.contains(resource)) {
      final saved = await _disk?.read(name);
      check();
      if (saved != null &&
          saved['previous'] == _previous[resource] &&
          saved['stamp'] is String &&
          saved['payload'] is Map<String, dynamic>) {
        final payload = saved['payload'] as Map<String, dynamic>;
        if (payload['data'] is List) {
          _previous[resource] = saved['stamp'] as String;
          return _pages[name] = payload;
        }
      }
      _live.add(resource);
    }
    return null;
  }

  Future<void> accept(
    String resource,
    int page,
    int size,
    Map<String, dynamic> payload,
    int count,
    int? total,
  ) async {
    check();
    final name = '$resource-$size-$page';
    if (!_pages.containsKey(name)) {
      _pages[name] = payload;
      final stamp = '${DateTime.now().microsecondsSinceEpoch}-$name';
      await _disk?.write(name, {
        'previous': _previous[resource],
        'stamp': stamp,
        'payload': payload,
      });
      _previous[resource] = stamp;
    }
    check();
    progress(resource, count, total);
  }

  Future<void> complete() async {
    _pages.clear();
    _previous.clear();
    _live.clear();
    await _disk?.clear();
  }

  Future<void> completeResource(String resource) async {
    _pages.removeWhere((name, _) => name.startsWith('$resource-'));
    _previous.remove(resource);
    _live.add(resource);
    await _disk?.clearResource(resource);
  }
}
