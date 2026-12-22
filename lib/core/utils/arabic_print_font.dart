import '../theme/font_preferences.dart';
import 'dart:convert';

import 'package:flutter/services.dart';

/// Embeds the app font for HTML-to-PDF engines with no local font access.
Future<String> embedArabicPrintFont(String html) async {
  final choice = FontPreferences.current.value;
  final faces = {
    if (choice.english != null) 'PosLatin': choice.english!,
    'PosArabic': choice.arabic ?? 'NotoKufiArabic',
  };
  final css = StringBuffer();
  for (final face in faces.entries) {
    for (final bold in [false, true]) {
      final data = await rootBundle.load(
        FontPreferences.asset(face.value, bold),
      );
      final encoded = base64Encode(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      css.write(
        "@font-face{font-family:'${face.key}';font-weight:${bold ? 700 : 400};src:url(data:font/ttf;base64,$encoded) format('truetype');}",
      );
    }
  }
  return html
      .replaceAll('"Noto Kufi Arabic"', faces.keys.join(', '))
      .replaceFirst('</head>', '<style>$css</style></head>');
}
