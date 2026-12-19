import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/track.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/library/application/library_providers.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';

/// Reusable modal bottom sheet to edit any [Track]'s metadata (title, artist,
/// category, genre/style) and manually assign or remove its cover artwork.
///
/// Copies selected gallery images off the UI thread (`Isolate.run`) into
/// `darkether_media/artwork/` with 100% relative POSIX paths, cleans up replaced
/// covers if unreferenced, and synchronizes live playback (`MediaItem`,
/// HyperIsland, and dominant artwork color).
class TrackEditorSheet extends ConsumerStatefulWidget {
  const TrackEditorSheet({
    super.key,
    required this.track,
  });

  final Track track;

  static Future<Track?> show(
    BuildContext context, {
    required Track track,
  }) {
    return showModalBottomSheet<Track>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => TrackEditorSheet(track: track),
    );
  }

  @override
  ConsumerState<TrackEditorSheet> createState() => _TrackEditorSheetState();
}

class _TrackEditorSheetState extends ConsumerState<TrackEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _titleController;
  late final TextEditingController _artistController;
  late final TextEditingController _categoryController;
  late final TextEditingController _genreController;

  String? _selectedLocalArtworkPath;
  bool _clearExistingArtwork = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.track.title);
    _artistController = TextEditingController(text: widget.track.artist);
    _categoryController = TextEditingController(text: widget.track.category);
    _genreController = TextEditingController(text: widget.track.genre);
  }

  @override
  void dispose() {
    _titleController.dispose();
    _artistController.dispose();
    _categoryController.dispose();
    _genreController.dispose();
    super.dispose();
  }

  Future<void> _pickArtworkImage() async {
    final picker = ref.read(trackArtworkPickerProvider);
    final pickedPath = await picker.pickArtworkImagePath();
    if (!mounted || pickedPath == null || pickedPath.trim().isEmpty) return;
    setState(() {
      _selectedLocalArtworkPath = pickedPath;
      _clearExistingArtwork = false;
    });
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;
    setState(() => _isSaving = true);

    try {
      final updatedBase = widget.track.copyWith(
        title: _titleController.text.trim(),
        artist: _artistController.text.trim(),
        category: _categoryController.text.trim(),
        genre: _genreController.text.trim(),
      );

      final saved = await ref.read(libraryTracksProvider.notifier).updateTrack(
            updatedBase,
            sourceArtworkFilePath: _selectedLocalArtworkPath,
            clearArtwork: _clearExistingArtwork,
          );

      if (!mounted) return;
      Navigator.of(context).pop(saved);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo actualizar la pista: $error')),
      );
      setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.darkEtherColors;
    final textTheme = Theme.of(context).textTheme;
    final pathResolver = ref.watch(mediaPathResolverProvider);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    final existingArtwork =
        _clearExistingArtwork ? null : widget.track.relativeArtworkPath;
    final hasAnyArtwork =
        _selectedLocalArtworkPath != null || existingArtwork != null;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.surfaceBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Editar pista y carátula',
                style: textTheme.headlineSmall,
              ),
              const SizedBox(height: 16),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  DarkEtherArtwork(
                    key: const Key('track_editor_artwork_preview'),
                    size: 76,
                    relativePath: existingArtwork,
                    pathResolver: pathResolver,
                    localOverrideFilePath: _selectedLocalArtworkPath,
                    borderRadius: 14,
                    accentColor: colors.neonViolet,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        FilledButton.tonalIcon(
                          key: const Key('track_editor_pick_artwork_button'),
                          onPressed: _isSaving ? null : _pickArtworkImage,
                          icon: const Icon(Icons.photo_library_rounded, size: 18),
                          label: const Text('Elegir imagen de galería'),
                        ),
                        if (hasAnyArtwork) ...<Widget>[
                          const SizedBox(height: 4),
                          TextButton.icon(
                            key: const Key('track_editor_clear_artwork_button'),
                            onPressed: _isSaving
                                ? null
                                : () {
                                    setState(() {
                                      _selectedLocalArtworkPath = null;
                                      _clearExistingArtwork = true;
                                    });
                                  },
                            icon: Icon(
                              Icons.hide_image_outlined,
                              size: 16,
                              color: colors.textSecondary,
                            ),
                            label: Text(
                              'Quitar carátula',
                              style: TextStyle(color: colors.textSecondary),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('track_editor_title_field'),
                controller: _titleController,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Título',
                  hintText: 'Nombre de la canción',
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'El título no puede estar vacío';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const Key('track_editor_artist_field'),
                controller: _artistController,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Artista',
                  hintText: 'Artista o creador',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextFormField(
                      key: const Key('track_editor_category_field'),
                      controller: _categoryController,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: 'Categoría',
                        hintText: 'Ej. Gym, Focus, Noche',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextFormField(
                      key: const Key('track_editor_genre_field'),
                      controller: _genreController,
                      textInputAction: TextInputAction.done,
                      decoration: const InputDecoration(
                        labelText: 'Estilo / Género',
                        hintText: 'Ej. Phonk, Synthwave',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 8,
                children: <Widget>[
                  TextButton(
                    onPressed:
                        _isSaving ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancelar'),
                  ),
                  FilledButton.icon(
                    key: const Key('track_editor_save_button'),
                    onPressed: _isSaving ? null : _save,
                    icon: _isSaving
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.textPrimary,
                            ),
                          )
                        : const Icon(Icons.check_rounded, size: 18),
                    label: const Text('Guardar'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
