// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter

import 'dart:async';
import 'dart:html' as html;

class AppFullscreenController {
  bool get supported => html.document.documentElement != null;

  bool get isFullscreen => html.document.fullscreenElement != null;

  Stream<bool> get changes =>
      html.document.onFullscreenChange.map((_) => isFullscreen);

  Future<void> toggle() async {
    if (isFullscreen) {
      html.document.exitFullscreen();
      return;
    }
    await html.document.documentElement?.requestFullscreen();
  }
}
