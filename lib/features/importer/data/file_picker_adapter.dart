import 'package:file_picker/file_picker.dart';

import 'package:darkether/features/importer/domain/import_models.dart';

/// Abstraction over platform file selection so [LocalAudioImporter] remains
/// fully unit-testable without invoking native file-picker UI.
abstract interface class LocalFilePicker {
  /// Opens the system file picker restricted to supported DarkEther media files
  /// (`.mp3`, `.m4a`, `.wav`, `.flac`, `.mp4`) and returns selected absolute paths.
  Future<List<String>> pickSupportedMediaFiles({bool allowMultiple = true});
}

/// Default `file_picker` adapter for selecting local audio and gallery `.mp4` files.
class FilePickerAdapter implements LocalFilePicker {
  const FilePickerAdapter();

  @override
  Future<List<String>> pickSupportedMediaFiles({
    bool allowMultiple = true,
  }) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: SupportedMediaFormats.allExtensions.toList(
        growable: false,
      ),
      allowMultiple: allowMultiple,
    );

    if (result == null || result.files.isEmpty) {
      return const <String>[];
    }

    return result.files
        .map((file) => file.path)
        .whereType<String>()
        .where((filePath) => filePath.trim().isNotEmpty)
        .toList(growable: false);
  }
}
