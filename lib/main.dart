import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app.dart';

import 'core/theme/font_preferences.dart';
import 'core/storage/windows_cache.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await migrateWindowsCaches();
  await FontPreferences.load();
  runApp(const ProviderScope(child: EazyPosApp()));
}
