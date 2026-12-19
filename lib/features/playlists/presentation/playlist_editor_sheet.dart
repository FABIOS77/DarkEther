import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:darkether/app/di.dart';
import 'package:darkether/core/models/playlist.dart';
import 'package:darkether/core/theme/dark_ether_theme.dart';
import 'package:darkether/features/playlists/application/playlist_providers.dart';
import 'package:darkether/shared/widgets/dark_ether_branding.dart';

/// Modal bottom sheet to create or edit a [Playlist], including choosing a
/// local gallery cover image persisted via relative paths in [MediaPathResolver].
///
/// In **Create** mode, form fields and selected cover path are automatically
/// persisted via [playlistDraftProvider] (`SharedPreferences`) and restored on
/// reopen until saved or explicitly cleared.
class PlaylistEditorSheet extends ConsumerStatefulWidget {
  const PlaylistEditorSheet({
    super.key,
    this.initialPlaylist,
  });

  final Playlist? initialPlaylist;

  static Future<Playlist?> show(
    BuildContext context, {
    Playlist? initialPlaylist,
  }) {
    return showModalBottomSheet<Playlist>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => PlaylistEditorSheet(
        initialPlaylist: initialPlaylist,
      ),
    );
  }

  @override
  ConsumerState<PlaylistEditorSheet> createState() =>
      _PlaylistEditorSheetState();
}

class _PlaylistEditorSheetState extends ConsumerState<PlaylistEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _categoryController;
  late final TextEditingController _styleController;

  String? _selectedLocalCoverPath;
  bool _clearExistingCover = false;
  bool _isSaving = false;
  bool _userEditedInSession = false;

  bool get _isEditing => widget.initialPlaylist != null;

  bool get _hasCreateDraftContent =>
      !_isEditing &&
      (_nameController.text.trim().isNotEmpty ||
          _descriptionController.text.trim().isNotEmpty ||
          _categoryController.text.trim().isNotEmpty ||
          _styleController.text.trim().isNotEmpty ||
          (_selectedLocalCoverPath != null &&
              _selectedLocalCoverPath!.trim().isNotEmpty));

  @override
  void initState() {
    super.initState();
    final initial = widget.initialPlaylist;
    if (initial != null) {
      _nameController = TextEditingController(text: initial.name);
      _descriptionController = TextEditingController(text: initial.description);
      _categoryController = TextEditingController(text: initial.category);
      _styleController = TextEditingController(text: initial.styleTag);
    } else {
      final draft = ref.read(playlistDraftProvider);
      _nameController = TextEditingController(text: draft.name);
      _descriptionController = TextEditingController(text: draft.description);
      _categoryController = TextEditingController(text: draft.category);
      _styleController = TextEditingController(text: draft.styleTag);
      _selectedLocalCoverPath = draft.localCoverPath;

      _restorePersistedDraftIfNeeded();
    }
  }

  Future<void> _restorePersistedDraftIfNeeded() async {
    final restored = await ref.read(playlistDraftProvider.notifier).ensureLoaded();
    if (!mounted || _isEditing || _userEditedInSession || restored.isEmpty) {
      return;
    }

    _nameController.text = restored.name;
    _descriptionController.text = restored.description;
    _categoryController.text = restored.category;
    _styleController.text = restored.styleTag;
    setState(() {
      _selectedLocalCoverPath = restored.localCoverPath;
      _clearExistingCover = false;
    });
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _categoryController.dispose();
    _styleController.dispose();
    super.dispose();
  }

  void _syncDraft() {
    if (_isEditing) return;
    _userEditedInSession = true;
    ref.read(playlistDraftProvider.notifier).update(
          name: _nameController.text,
          description: _descriptionController.text,
          category: _categoryController.text,
          styleTag: _styleController.text,
          localCoverPath: _selectedLocalCoverPath,
          clearLocalCoverPath: _selectedLocalCoverPath == null,
        );
    setState(() {});
  }

  Future<void> _clearDraft() async {
    if (_isEditing || _isSaving) return;
    _userEditedInSession = true;
    _nameController.clear();
    _descriptionController.clear();
    _categoryController.clear();
    _styleController.clear();
    setState(() {
      _selectedLocalCoverPath = null;
      _clearExistingCover = false;
    });
    await ref.read(playlistDraftProvider.notifier).clear();
  }

  Future<void> _pickCoverImage() async {
    final picker = ref.read(playlistCoverPickerProvider);
    final pickedPath = await picker.pickCoverImagePath();
    if (!mounted || pickedPath == null || pickedPath.trim().isEmpty) return;
    setState(() {
      _selectedLocalCoverPath = pickedPath;
      _clearExistingCover = false;
    });
    _syncDraft();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false) || _isSaving) return;
    setState(() => _isSaving = true);

    try {
      final notifier = ref.read(playlistsProvider.notifier);
      final Playlist result;
      if (_isEditing) {
        final updatedBase = widget.initialPlaylist!.copyWith(
          name: _nameController.text.trim(),
          description: _descriptionController.text.trim(),
          category: _categoryController.text.trim(),
          styleTag: _styleController.text.trim(),
        );
        result = await notifier.updatePlaylist(
          updatedBase,
          sourceCoverFilePath: _selectedLocalCoverPath,
          clearCover: _clearExistingCover,
        );
      } else {
        result = await notifier.createPlaylist(
          name: _nameController.text.trim(),
          description: _descriptionController.text.trim(),
          category: _categoryController.text.trim(),
          styleTag: _styleController.text.trim(),
          sourceCoverFilePath: _selectedLocalCoverPath,
        );
        await ref.read(playlistDraftProvider.notifier).clear();
      }

      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo guardar la playlist: $error')),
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

    final existingCover =
        _clearExistingCover ? null : widget.initialPlaylist?.relativeCoverPath;
    final hasAnyCover =
        _selectedLocalCoverPath != null || existingCover != null;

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
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _isEditing ? 'Editar playlist' : 'Nueva playlist',
                      style: textTheme.headlineSmall,
                    ),
                  ),
                  if (_hasCreateDraftContent)
                    TextButton.icon(
                      key: const Key('clear_playlist_draft_button'),
                      onPressed: _isSaving ? null : _clearDraft,
                      icon: Icon(
                        Icons.cleaning_services_outlined,
                        size: 16,
                        color: colors.textSecondary,
                      ),
                      label: Text(
                        'Limpiar',
                        style: TextStyle(color: colors.textSecondary),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: <Widget>[
                  DarkEtherArtwork(
                    size: 72,
                    relativePath: existingCover,
                    pathResolver: pathResolver,
                    localOverrideFilePath: _selectedLocalCoverPath,
                    borderRadius: 14,
                    accentColor: colors.primaryViolet,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        FilledButton.tonalIcon(
                          onPressed: _isSaving ? null : _pickCoverImage,
                          icon: const Icon(Icons.photo_library_rounded, size: 18),
                          label: const Text('Elegir portada'),
                        ),
                        if (hasAnyCover) ...<Widget>[
                          const SizedBox(height: 4),
                          TextButton(
                            onPressed: _isSaving
                                ? null
                                : () {
                                    setState(() {
                                      _selectedLocalCoverPath = null;
                                      _clearExistingCover = true;
                                    });
                                    _syncDraft();
                                  },
                            child: Text(
                              'Usar logo DarkEther',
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
                controller: _nameController,
                textInputAction: TextInputAction.next,
                onChanged: (_) => _syncDraft(),
                decoration: const InputDecoration(
                  labelText: 'Nombre de la playlist',
                  hintText: 'Ej. Night Drive Synth',
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Ingresa un nombre para la playlist';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _descriptionController,
                maxLines: 2,
                textInputAction: TextInputAction.next,
                onChanged: (_) => _syncDraft(),
                decoration: const InputDecoration(
                  labelText: 'Descripción (opcional)',
                  hintText: 'Notas, mood o contexto de escucha',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: TextFormField(
                      controller: _categoryController,
                      textInputAction: TextInputAction.next,
                      onChanged: (_) => _syncDraft(),
                      decoration: const InputDecoration(
                        labelText: 'Categoría',
                        hintText: 'Gym, Estudio...',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextFormField(
                      controller: _styleController,
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => _syncDraft(),
                      decoration: const InputDecoration(
                        labelText: 'Estilo / Género',
                        hintText: 'Phonk, Lo-Fi...',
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
                    label: Text(_isEditing ? 'Guardar cambios' : 'Crear'),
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
