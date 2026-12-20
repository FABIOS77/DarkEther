import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'package:darkether/features/backup/application/backup_providers.dart';
import 'package:darkether/features/backup/domain/backup_models.dart';
import 'package:darkether/features/backup/presentation/incoming_archive_import_sheet.dart';

/// Platform channel abstraction receiving `.darkether` files opened via Android
/// `ACTION_VIEW` or shared via `ACTION_SEND` (WhatsApp, Telegram, File Manager).
abstract interface class IncomingArchiveChannel {
  /// Returns the staged local path of an archive that launched the app, if any.
  Future<String?> getInitialIncomingFile();

  /// Stream of staged local paths received via `onNewIntent` while app is running.
  Stream<String> get incomingFilesStream;
}

/// Default Android MethodChannel / EventChannel implementation wired to `MainActivity.kt`.
class MethodChannelIncomingArchiveChannel implements IncomingArchiveChannel {
  const MethodChannelIncomingArchiveChannel();

  static const String methodChannelName = 'com.darkether.app/incoming_files';
  static const String eventChannelName =
      'com.darkether.app/incoming_files/events';

  static const MethodChannel _methodChannel = MethodChannel(methodChannelName);
  static const EventChannel _eventChannel = EventChannel(eventChannelName);

  @override
  Future<String?> getInitialIncomingFile() async {
    try {
      final path =
          await _methodChannel.invokeMethod<String>('getInitialIncomingFile');
      if (path == null || path.trim().isEmpty) return null;
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Stream<String> get incomingFilesStream {
    try {
      return _eventChannel
          .receiveBroadcastStream()
          .where((event) => event is String && event.trim().isNotEmpty)
          .cast<String>();
    } on MissingPluginException {
      return const Stream<String>.empty();
    } catch (_) {
      return const Stream<String>.empty();
    }
  }
}

/// Manual Riverpod 3 provider for incoming `.darkether` files (overridable in tests).
final incomingArchiveChannelProvider = Provider<IncomingArchiveChannel>(
  (ref) => const MethodChannelIncomingArchiveChannel(),
);

/// Host widget wrapped around [DarkEtherShell] that listens for incoming
/// `.darkether` archives at cold start and hot `onNewIntent`, inspects them,
/// presents [IncomingArchiveImportSheet], and deletes temporary cache files
/// in `finally`.
class IncomingArchiveListener extends ConsumerStatefulWidget {
  const IncomingArchiveListener({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  ConsumerState<IncomingArchiveListener> createState() =>
      _IncomingArchiveListenerState();
}

class _IncomingArchiveListenerState
    extends ConsumerState<IncomingArchiveListener> {
  StreamSubscription<String>? _subscription;
  bool _handling = false;
  final List<String> _pendingPaths = <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _attachChannel();
    });
  }

  Future<void> _attachChannel() async {
    final channel = ref.read(incomingArchiveChannelProvider);
    _subscription = channel.incomingFilesStream.listen(
      _enqueueArchivePath,
      onError: (_) {
        // Ignore platform stream errors cleanly (e.g. headless widget tests).
      },
    );

    final initialPath = await channel.getInitialIncomingFile();
    if (mounted && initialPath != null && initialPath.trim().isNotEmpty) {
      _enqueueArchivePath(initialPath);
    }
  }

  void _enqueueArchivePath(String archivePath) {
    final trimmed = archivePath.trim();
    if (trimmed.isEmpty) return;
    _pendingPaths.add(trimmed);
    if (!_handling) {
      _drainQueue();
    }
  }

  Future<void> _drainQueue() async {
    if (_handling) return;
    _handling = true;
    try {
      while (mounted && _pendingPaths.isNotEmpty) {
        final nextPath = _pendingPaths.removeAt(0);
        await _handleIncomingArchive(nextPath);
      }
    } finally {
      _handling = false;
    }
  }

  Future<void> _handleIncomingArchive(String archivePath) async {
    try {
      final service = ref.read(darkEtherBackupServiceProvider);
      final manifest = await service.inspectBackup(archivePath: archivePath);
      if (!mounted) return;

      final imported = await IncomingArchiveImportSheet.show(
        context,
        archivePath: archivePath,
        manifest: manifest,
      );

      if (imported == true && mounted) {
        final message = ref.read(backupControllerProvider).statusMessage;
        if (message != null && message.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(message)),
          );
        }
      }
    } on BackupException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error.message)),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No se pudo abrir el archivo .darkether recibido.'),
          ),
        );
      }
    } finally {
      await _cleanupIncomingCacheFile(archivePath);
    }
  }

  Future<void> _cleanupIncomingCacheFile(String archivePath) async {
    try {
      final normalized = p.normalize(archivePath).replaceAll(r'\', '/');
      if (!normalized.contains('/incoming_darkether/')) {
        return;
      }
      final file = File(archivePath);
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {
      // Best-effort cleanup of cached incoming file.
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
