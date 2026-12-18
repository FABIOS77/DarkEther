import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/core/contracts/audio_engine_controller.dart';
import 'package:darkether/core/contracts/backup_service.dart';
import 'package:darkether/core/contracts/extractor_gateway.dart';
import 'package:darkether/core/database/dark_ether_database.dart';
import 'package:darkether/core/storage/media_path_resolver.dart';

/// Manual Riverpod 3 dependency graph for DarkEther.
///
/// Wave 0 defines the core foundation bindings and contract provider slots.
/// Wave 1/Wave 2 bind concrete implementations via `ProviderScope.overrides`.

/// Provides the runtime [MediaPathResolver] anchored at `ApplicationSupportDirectory`.
final mediaPathResolverProvider = Provider<MediaPathResolver>((ref) {
  throw UnimplementedError(
    'mediaPathResolverProvider must be overridden during app bootstrap.',
  );
});

/// Provides the shared [DarkEtherDatabase] instance.
final darkEtherDatabaseProvider = Provider<DarkEtherDatabase>((ref) {
  final db = DarkEtherDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Contract slot bound in Wave 1A/Wave 2 by AGENT-2 (Kotlin yt-dlp + FFmpeg extractor).
final extractorGatewayProvider = Provider<ExtractorGateway>((ref) {
  throw UnimplementedError(
    'extractorGatewayProvider is bound in Wave 1A/Wave 2 (AGENT-2).',
  );
});

/// Contract slot bound in Wave 1A/Wave 2 by AGENT-3 (just_audio + audio_service engine).
final audioEngineControllerProvider = Provider<DarkEtherAudioController>((ref) {
  throw UnimplementedError(
    'audioEngineControllerProvider is bound in Wave 1A/Wave 2 (AGENT-3).',
  );
});

/// Contract slot bound in Wave 1B/Wave 2 by AGENT-5 (.darkether backup/restore).
final backupServiceProvider = Provider<BackupService>((ref) {
  throw UnimplementedError(
    'backupServiceProvider is bound in Wave 1B/Wave 2 (AGENT-5).',
  );
});
