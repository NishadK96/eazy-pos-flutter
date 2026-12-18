import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

class AppFullscreenController {
  factory AppFullscreenController() => _instance;

  static final _instance = AppFullscreenController._();

  AppFullscreenController._() {
    if (Platform.isWindows) {
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'fullscreenChanged') return;
        _fullscreen = call.arguments == true;
        _changes.add(_fullscreen);
      });
      unawaited(_syncWindowsState());
    }
  }

  static const _channel = MethodChannel('com.eazy.pos/fullscreen');
  final _changes = StreamController<bool>.broadcast();
  bool _fullscreen = false;

  bool get supported => Platform.isAndroid || Platform.isWindows;
  bool get isFullscreen => _fullscreen;
  Stream<bool> get changes => _changes.stream;

  Future<void> _syncWindowsState() async {
    try {
      _fullscreen = await _channel.invokeMethod<bool>('isFullscreen') ?? false;
      _changes.add(_fullscreen);
    } on MissingPluginException {
      // The current executable may predate the native fullscreen channel.
    }
  }

  Future<void> toggle() async {
    if (Platform.isWindows) {
      _fullscreen =
          await _channel.invokeMethod<bool>('toggleFullscreen') ?? !_fullscreen;
    } else if (Platform.isAndroid) {
      _fullscreen = !_fullscreen;
      if (_fullscreen) {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      } else {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
    }
    _changes.add(_fullscreen);
  }
}
