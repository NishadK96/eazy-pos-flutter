import 'dart:async';

class AppFullscreenController {
  bool get supported => false;
  bool get isFullscreen => false;

  Stream<bool> get changes => const Stream<bool>.empty();

  Future<void> toggle() async {}
}
