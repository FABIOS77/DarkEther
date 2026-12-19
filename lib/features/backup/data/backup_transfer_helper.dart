import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'package:darkether/features/backup/domain/backup_models.dart';

/// Platform bridge for sharing `.darkether` archives, saving them to a
/// user-selected directory, and picking archives to restore.
///
/// Abstracted as an interface so unit and widget tests can inject deterministic
/// fakes without invoking native platform channels.
abstract interface class BackupTransferHelper {
  /// Opens the system share sheet for [archivePath] (e.g. Quick Share, Drive, Telegram).
  Future<ShareResultStatus> shareBackup({
    required String archivePath,
    String? subject,
    String? text,
  });

  /// Lets the user choose a destination folder and stream-copies [sourceArchivePath]
  /// into it using [suggestedFileName].
  ///
  /// Returns the saved file path, or `null` if the user cancelled selection.
  Future<String?> saveBackupToFolder({
    required String sourceArchivePath,
    required String suggestedFileName,
  });

  /// Opens the system file picker to select a `.darkether` backup archive.
  ///
  /// Returns the selected local file path, or `null` if the user cancelled.
  Future<String?> pickBackupFile();
}

/// Default production implementation backed by `share_plus` and `file_picker`.
class PlatformBackupTransferHelper implements BackupTransferHelper {
  const PlatformBackupTransferHelper();

  @override
  Future<ShareResultStatus> shareBackup({
    required String archivePath,
    String? subject,
    String? text,
  }) async {
    final file = File(archivePath);
    if (!file.existsSync()) {
      throw BackupException(
        BackupErrorCode.archiveNotFound,
        'Backup file does not exist at $archivePath',
      );
    }

    final result = await SharePlus.instance.share(
      ShareParams(
        files: <XFile>[
          XFile(
            file.path,
            mimeType: 'application/octet-stream',
            name: p.basename(file.path),
          ),
        ],
        subject: subject ?? 'Respaldo DarkEther',
        text: text ?? 'Respaldo portable 1:1 de DarkEther (.darkether)',
      ),
    );
    return result.status;
  }

  @override
  Future<String?> saveBackupToFolder({
    required String sourceArchivePath,
    required String suggestedFileName,
  }) async {
    final sourceFile = File(sourceArchivePath);
    if (!sourceFile.existsSync()) {
      throw BackupException(
        BackupErrorCode.archiveNotFound,
        'Backup file does not exist at $sourceArchivePath',
      );
    }

    final selectedDirectory = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'Selecciona carpeta para guardar el respaldo DarkEther',
    );
    if (selectedDirectory == null ||
        selectedDirectory.trim().isEmpty ||
        selectedDirectory == '/') {
      return null;
    }

    final sanitizedName = _ensureDarkEtherExtension(
      p.basename(suggestedFileName.trim()),
    );
    final destinationPath = p.join(selectedDirectory, sanitizedName);
    await _streamCopyFile(sourceFile, File(destinationPath));
    return destinationPath;
  }

  @override
  Future<String?> pickBackupFile() async {
    // Use FileType.any because Android SAF often greys out custom extensions
    // like `.darkether` that have no OS-registered MIME type.
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'Selecciona un archivo .darkether',
      type: FileType.any,
      allowMultiple: false,
      withData: false,
      withReadStream: false,
    );
    if (picked == null || picked.files.isEmpty) {
      return null;
    }

    final path = picked.files.single.path;
    if (path == null || path.trim().isEmpty) {
      throw const BackupException(
        BackupErrorCode.archiveNotFound,
        'No se pudo obtener la ruta local del archivo seleccionado.',
      );
    }

    if (!path.toLowerCase().endsWith('.darkether')) {
      throw const BackupException(
        BackupErrorCode.invalidArchive,
        'El archivo seleccionado no tiene extensión .darkether.',
      );
    }

    return path;
  }

  static String _ensureDarkEtherExtension(String fileName) {
    final fallback = fileName.isEmpty ? 'DarkEther_Backup.darkether' : fileName;
    if (fallback.toLowerCase().endsWith('.darkether')) {
      return fallback;
    }
    return '$fallback.darkether';
  }

  static Future<void> _streamCopyFile(File source, File destination) async {
    final parent = destination.parent;
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }

    final sink = destination.openWrite();
    try {
      await sink.addStream(source.openRead());
      await sink.flush();
    } finally {
      await sink.close();
    }
  }
}
