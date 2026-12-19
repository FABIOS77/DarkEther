import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/importer/application/importer_providers.dart';
import 'package:darkether/features/importer/domain/import_models.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';
import 'package:darkether/shared/widgets/dark_ether_responsive.dart';

/// Importer & Extractor screen consuming Wave 1A's [importerQueueProvider] and
/// [ytDlpUpdateProvider] without altering their domain/data layers.
class ImporterScreen extends ConsumerStatefulWidget {
  const ImporterScreen({super.key});

  @override
  ConsumerState<ImporterScreen> createState() => _ImporterScreenState();
}

class _ImporterScreenState extends ConsumerState<ImporterScreen> {
  final _urlController = TextEditingController();
  final _categoryController = TextEditingController();
  final _genreController = TextEditingController();

  String? _selectedPlaylistId;
  String _selectedFormat = 'm4a';
  String? _urlValidationError;

  @override
  void dispose() {
    _urlController.dispose();
    _categoryController.dispose();
    _genreController.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    _urlController.text = text;
    setState(() {
      _urlValidationError = null;
    });
  }

  Future<void> _extractUrl() async {
    final rawUrl = _urlController.text.trim();
    if (!SupportedMediaFormats.isValidRemoteUrl(rawUrl)) {
      setState(() {
        _urlValidationError =
            'Ingresa un enlace válido de YouTube o TikTok (http/https).';
      });
      return;
    }

    setState(() => _urlValidationError = null);

    final track = await ref.read(importerQueueProvider.notifier).enqueueUrl(
          url: rawUrl,
          format: _selectedFormat,
          playlistId: _selectedPlaylistId,
          category: _categoryController.text.trim(),
          genre: _genreController.text.trim(),
        );

    if (track != null) {
      _urlController.clear();
      _refreshLibraryAndPlaylists(_selectedPlaylistId);
    }
  }

  Future<void> _pickLocalFiles() async {
    final imported =
        await ref.read(importerQueueProvider.notifier).pickAndEnqueueFiles(
              format: _selectedFormat,
              playlistId: _selectedPlaylistId,
              category: _categoryController.text.trim(),
              genre: _genreController.text.trim(),
            );
    if (imported.isNotEmpty) {
      _refreshLibraryAndPlaylists(_selectedPlaylistId);
    }
  }

  void _refreshLibraryAndPlaylists(String? playlistId) {
    ref.invalidate(libraryTracksProvider);
    ref.invalidate(playlistAvailableTracksProvider);
    ref.invalidate(playlistTrackCountsProvider);
    if (playlistId != null && playlistId.isNotEmpty) {
      ref.invalidate(playlistTracksProvider(playlistId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    final queueState = ref.watch(importerQueueProvider);
    final updateState = ref.watch(ytDlpUpdateProvider);
    final playlists =
        ref.watch(playlistsProvider).asData?.value ?? const <Playlist>[];

    // Keep dropdown selection valid if a playlist was deleted.
    final effectivePlaylistId = playlists.any((p) => p.id == _selectedPlaylistId)
        ? _selectedPlaylistId
        : null;

    final detectedPlatform =
        SupportedMediaFormats.detectSupportedRemotePlatform(_urlController.text);

    return LayoutBuilder(
      builder: (context, constraints) {
        final mode = DarkEtherResponsive.modeFor(constraints);
        final compact = mode == DarkEtherLayoutMode.floatingCompact;
        final isLandscape = mode == DarkEtherLayoutMode.splitLandscape;
        final pad = compact ? 10.0 : 16.0;

        final header = Row(
          children: <Widget>[
            DarkEtherBrandMark(
              size: compact ? 28 : 34,
              borderRadius: 9,
              showGlow: !compact,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    'Importar y Extraer',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: compact
                        ? textTheme.titleLarge
                        : textTheme.headlineMedium,
                  ),
                  if (!compact)
                    Text(
                      'YouTube, TikTok sin marca de agua y archivos locales',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall,
                    ),
                ],
              ),
            ),
          ],
        );

        final formSection = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _UrlExtractionCard(
              urlController: _urlController,
              categoryController: _categoryController,
              genreController: _genreController,
              detectedPlatform: detectedPlatform,
              validationError: _urlValidationError,
              selectedPlaylistId: effectivePlaylistId,
              playlists: playlists,
              selectedFormat: _selectedFormat,
              compact: compact,
              onUrlChanged: (_) => setState(() {
                if (_urlValidationError != null) _urlValidationError = null;
              }),
              onPaste: _pasteFromClipboard,
              onPlaylistChanged: (value) =>
                  setState(() => _selectedPlaylistId = value),
              onFormatChanged: (value) =>
                  setState(() => _selectedFormat = value),
              onSubmit: _extractUrl,
            ),
            SizedBox(height: compact ? 8 : 12),
            _LocalFilesImportCard(
              compact: compact,
              onPickFiles: _pickLocalFiles,
            ),
            SizedBox(height: compact ? 8 : 12),
            _YtDlpEngineCard(
              updateState: updateState,
              compact: compact,
              onUpdate: () =>
                  ref.read(ytDlpUpdateProvider.notifier).checkAndUpdate(),
            ),
          ],
        );

        final queueSection = _ExtractionQueueCard(
          queueState: queueState,
          compact: compact,
          onCancelTask: (taskId) =>
              ref.read(importerQueueProvider.notifier).cancelTask(taskId),
          onClearFinished: () =>
              ref.read(importerQueueProvider.notifier).clearFinished(),
        );

        if (isLandscape) {
          return Padding(
            padding: EdgeInsets.fromLTRB(pad, 10, pad, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                header,
                const SizedBox(height: 10),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        flex: 6,
                        child: SingleChildScrollView(child: formSection),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 5,
                        child: SingleChildScrollView(child: queueSection),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return ListView(
          padding: EdgeInsets.fromLTRB(pad, compact ? 10 : 14, pad, 24),
          children: <Widget>[
            header,
            SizedBox(height: compact ? 8 : 14),
            formSection,
            SizedBox(height: compact ? 8 : 12),
            queueSection,
            if (queueState.tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Los archivos importados se guardan en rutas relativas portables dentro de darkether_media/.',
                  style: textTheme.labelSmall?.copyWith(
                    color: colors.textSecondary,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _UrlExtractionCard extends StatelessWidget {
  const _UrlExtractionCard({
    required this.urlController,
    required this.categoryController,
    required this.genreController,
    required this.detectedPlatform,
    required this.validationError,
    required this.selectedPlaylistId,
    required this.playlists,
    required this.selectedFormat,
    required this.compact,
    required this.onUrlChanged,
    required this.onPaste,
    required this.onPlaylistChanged,
    required this.onFormatChanged,
    required this.onSubmit,
  });

  final TextEditingController urlController;
  final TextEditingController categoryController;
  final TextEditingController genreController;
  final TrackSourceType? detectedPlatform;
  final String? validationError;
  final String? selectedPlaylistId;
  final List<Playlist> playlists;
  final String selectedFormat;
  final bool compact;
  final ValueChanged<String> onUrlChanged;
  final VoidCallback onPaste;
  final ValueChanged<String?> onPlaylistChanged;
  final ValueChanged<String> onFormatChanged;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.link_rounded, size: 18, color: colors.neonViolet),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Extraer desde YouTube o TikTok',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall,
                  ),
                ),
                if (detectedPlatform != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colors.primaryViolet.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: colors.neonViolet.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Text(
                      detectedPlatform == TrackSourceType.youtube
                          ? 'YouTube'
                          : 'TikTok',
                      style: textTheme.labelSmall?.copyWith(
                        color: colors.etherGlow,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: urlController,
              keyboardType: TextInputType.url,
              onChanged: onUrlChanged,
              onSubmitted: (_) => onSubmit(),
              decoration: InputDecoration(
                isDense: compact,
                hintText: 'https://youtube.com/... o https://tiktok.com/...',
                errorText: validationError,
                suffixIcon: IconButton(
                  tooltip: 'Pegar enlace',
                  onPressed: onPaste,
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                ),
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String?>(
              initialValue: selectedPlaylistId,
              isExpanded: true,
              decoration: InputDecoration(
                isDense: compact,
                labelText: 'Playlist destino (opcional)',
              ),
              items: <DropdownMenuItem<String?>>[
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Solo biblioteca general'),
                ),
                for (final playlist in playlists)
                  DropdownMenuItem<String?>(
                    value: playlist.id,
                    child: Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: onPlaylistChanged,
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: categoryController,
                    decoration: InputDecoration(
                      isDense: compact,
                      labelText: 'Categoría',
                      hintText: 'Gym, Focus...',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: genreController,
                    decoration: InputDecoration(
                      isDense: compact,
                      labelText: 'Estilo / Género',
                      hintText: 'Phonk, Lo-Fi...',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text('Formato:', style: textTheme.labelMedium),
                for (final format in const <String>['m4a', 'mp3', 'opus'])
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(format.toUpperCase()),
                    selected: selectedFormat == format,
                    onSelected: (_) => onFormatChanged(format),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onSubmit,
              icon: const Icon(Icons.download_rounded, size: 18),
              label: const Text('Extraer audio'),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocalFilesImportCard extends StatelessWidget {
  const _LocalFilesImportCard({
    required this.compact,
    required this.onPickFiles,
  });

  final bool compact;
  final VoidCallback onPickFiles;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.audio_file_rounded,
                  size: 18,
                  color: colors.etherGlow,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Archivos locales y videos de galería',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Importa MP3, M4A, WAV, FLAC o extrae el audio de videos MP4 locales usando la playlist y etiquetas elegidas arriba.',
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: onPickFiles,
              icon: const Icon(Icons.folder_open_rounded, size: 18),
              label: const Text('Seleccionar MP3 / MP4 locales'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExtractionQueueCard extends StatelessWidget {
  const _ExtractionQueueCard({
    required this.queueState,
    required this.compact,
    required this.onCancelTask,
    required this.onClearFinished,
  });

  final ImporterQueueState queueState;
  final bool compact;
  final ValueChanged<String> onCancelTask;
  final VoidCallback onClearFinished;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final hasFinished = queueState.tasks.any((t) => t.status.isTerminal);

    return Card(
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.sync_rounded,
                  size: 18,
                  color: colors.neonViolet,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Cola de extracción (${queueState.tasks.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall,
                  ),
                ),
                if (hasFinished)
                  TextButton(
                    onPressed: onClearFinished,
                    child: const Text('Limpiar'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (queueState.tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  'No hay extracciones activas. Pega una URL o selecciona un archivo local.',
                  style: textTheme.bodySmall,
                ),
              )
            else
              for (final task in queueState.tasks)
                _ImportTaskRow(
                  task: task,
                  onCancel: task.status.isTerminal
                      ? null
                      : () => onCancelTask(task.taskId),
                ),
          ],
        ),
      ),
    );
  }
}

class _ImportTaskRow extends StatelessWidget {
  const _ImportTaskRow({
    required this.task,
    this.onCancel,
  });

  final ImportTaskItem task;
  final VoidCallback? onCancel;

  String _stageLabel(ImportTaskStatus status) {
    return switch (status) {
      ImportTaskStatus.queued => 'En cola',
      ImportTaskStatus.fetching => 'Obteniendo metadatos (fetching)',
      ImportTaskStatus.downloading => 'Descargando audio (downloading)',
      ImportTaskStatus.converting => 'Convirtiendo con FFmpeg (converting)',
      ImportTaskStatus.saving => 'Guardando en biblioteca',
      ImportTaskStatus.completed => 'Importación completada',
      ImportTaskStatus.cancelled => 'Cancelado',
      ImportTaskStatus.failed => 'Error en extracción',
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final errorColor = Theme.of(context).colorScheme.error;
    final percent = (task.progress * 100).round();

    final accent = switch (task.status) {
      ImportTaskStatus.completed => colors.etherGlow,
      ImportTaskStatus.failed => errorColor,
      ImportTaskStatus.cancelled => colors.textSecondary,
      _ => colors.neonViolet,
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.surfaceDark,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: task.status == ImportTaskStatus.failed
              ? errorColor.withValues(alpha: 0.6)
              : colors.surfaceBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  task.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall,
                ),
              ),
              if (onCancel != null)
                IconButton(
                  tooltip: 'Cancelar extracción',
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    Icons.cancel_outlined,
                    size: 19,
                    color: colors.textSecondary,
                  ),
                  onPressed: onCancel,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  task.errorMessage ?? task.message ?? _stageLabel(task.status),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.bodySmall?.copyWith(color: accent),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                task.etaSeconds != null && !task.status.isTerminal
                    ? '$percent% · ${task.etaSeconds}s'
                    : '$percent%',
                style: textTheme.labelSmall?.copyWith(color: accent),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: task.status == ImportTaskStatus.fetching &&
                      task.progress == 0.0
                  ? null
                  : task.progress,
              minHeight: 5,
              backgroundColor: colors.surfaceElevated,
              valueColor: AlwaysStoppedAnimation<Color>(accent),
            ),
          ),
        ],
      ),
    );
  }
}

class _YtDlpEngineCard extends StatelessWidget {
  const _YtDlpEngineCard({
    required this.updateState,
    required this.compact,
    required this.onUpdate,
  });

  final YtDlpUpdateState updateState;
  final bool compact;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: EdgeInsets.all(compact ? 10 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.system_update_alt_rounded,
                  size: 18,
                  color: colors.neonViolet,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Motor extractor yt-dlp',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              updateState.message ??
                  'Actualiza el binario yt-dlp en el dispositivo sin reinstalar la app.',
              style: textTheme.bodySmall?.copyWith(
                color: updateState.status == YtDlpUpdateStatus.updated
                    ? colors.etherGlow
                    : colors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.tonalIcon(
              onPressed: updateState.isUpdating ? null : onUpdate,
              icon: updateState.isUpdating
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colors.etherGlow,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: Text(
                updateState.isUpdating
                    ? 'Actualizando yt-dlp...'
                    : 'Actualizar motor yt-dlp',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
