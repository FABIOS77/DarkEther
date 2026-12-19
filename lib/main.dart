import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/app/router.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/player/application/player_providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final mediaPathResolver = await MediaPathResolver.create();
  final database = DarkEtherDatabase();
  await database.open();
  final audioHandler = await initDarkEtherAudioHandler(
    pathResolver: mediaPathResolver,
    database: database,
  );

  runApp(
    ProviderScope(
      overrides: buildDarkEtherOverrides(
        mediaPathResolver: mediaPathResolver,
        database: database,
        audioHandler: audioHandler,
      ),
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

/// Compatibility alias for template/integration tests referencing `MyApp`.
typedef MyApp = DarkEtherApp;
