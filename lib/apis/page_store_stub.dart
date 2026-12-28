class PageStore {
  PageStore(String key);
  Future<Map<String, dynamic>?> read(String name) async => null;
  Future<void> write(String name, Map<String, dynamic> data) async {}
  Future<void> clear() async {}
  Future<void> clearResource(String resource) async {}
}
