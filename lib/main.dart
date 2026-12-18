import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/app/router.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final mediaPathResolver = await MediaPathResolver.create();
  final database = DarkEtherDatabase();
  await database.open();

  runApp(
    ProviderScope(
      overrides: [
        mediaPathResolverProvider.overrideWithValue(mediaPathResolver),
        darkEtherDatabaseProvider.overrideWithValue(database),
      ],
      child: const DarkEtherApp(),
    ),
  );
}

/// Root widget for DarkEther configured with [DarkEtherTheme.dark] and [DarkEtherRouter].
class DarkEtherApp extends StatelessWidget {
  const DarkEtherApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DarkEther',
      debugShowCheckedModeBanner: false,
      theme: DarkEtherTheme.dark(),
      darkTheme: DarkEtherTheme.dark(),
      themeMode: ThemeMode.dark,
      initialRoute: DarkEtherRoutes.home,
      onGenerateRoute: DarkEtherRouter.onGenerateRoute,
    );
  }
}

/// Compatibility alias preserving the default Flutter template test symbol
/// without modifying files outside Wave 0 scope.
typedef MyApp = DarkEtherApp;
