# AGENT-1 — Core, Contratos, Base de Datos, Theme y Shorebird (Wave 0)

## Objetivo
Crear la base arquitectónica, contratos de interfaz, tokens visuales DarkEther, base de datos SQLite local (rutas relativas) y configuración inicial de `AGENTS.md`, `pubspec.yaml` y permisos Android para que Wave 1 trabaje en paralelo sin conflictos.

## In Scope
- Crear `AGENTS.md` en la raíz con convenciones: Clean Architecture feature-first, Riverpod 3 manual sin `build_runner`, prohibición de rutas absolutas en DB, uso de `const` y `RepaintBoundary` en animaciones.
- Configurar `pubspec.yaml` con dependencias fijadas (`flutter_riverpod`, `sqflite`, `path`, `path_provider`, `just_audio`, `audio_service`, `audio_session`, `file_picker`, `archive`, `crypto`, `share_plus`, `shared_preferences`, `uuid`, `palette_generator`).
- Crear `lib/core/theme/dark_ether_theme.dart` con la paleta exacta del logo (`#0B0A0F`, `#14121B`, `#1E1A29`, `#2E2640`, `#8B3DFF`, `#5B1FA6`, `#C77DFF`, `#E0AAFF`, `#F4F1FA`, `#A59BB8`) y tipografía moderna (Material 3 dark).
- Crear contratos puros en `lib/core/contracts/`:
  - `extractor_gateway.dart` (interfaz + DTO `ExtractedTrackDto` + `ExtractionProgress`)
  - `audio_engine_controller.dart` (interfaz + enums `DarkEtherRepeatMode`)
  - `backup_service.dart` (interfaz + `BackupManifest`)
- Implementar `lib/core/storage/media_path_resolver.dart` y `lib/core/database/dark_ether_database.dart` (`tracks`, `playlists`, `playlist_tracks` con índices y helper de backup `exportSnapshotTo(path)` usando `VACUUM INTO`).
- Configurar permisos base en `android/app/src/main/AndroidManifest.xml`: `INTERNET`, `WAKE_LOCK`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, `POST_NOTIFICATIONS`, `READ_MEDIA_AUDIO`, `READ_MEDIA_VIDEO`, `READ_EXTERNAL_STORAGE` (maxSdkVersion 32), `android:extractNativeLibs="true"`, y servicio de `audio_service`.
- Crear esqueleto de `lib/app/di.dart`, `lib/app/router.dart`, `lib/main.dart` y preparar `shorebird.yaml` (si `shorebird` CLI está disponible, ejecutar `shorebird init` o documentar comando exacto como `POR VERIFICAR`).

## Out of Scope
- NO escribir lógica Kotlin de `youtubedl-android` (AGENT-2).
- NO implementar `BaseAudioHandler` ni lógica de `just_audio` (AGENT-3).
- NO construir pantallas finales de Playlists/Reproductor (AGENT-4).
- NO implementar compresión/descompresión ZIP de backup (AGENT-5).

## Files Allowed
- `AGENTS.md`
- `pubspec.yaml`
- `shorebird.yaml`
- `lib/main.dart`
- `lib/app/**`
- `lib/core/**`
- `android/app/src/main/AndroidManifest.xml`
- `test/core/**`

## Verification
1. `flutter pub get` exitoso sin conflictos de versiones.
2. `flutter analyze` con 0 errores y 0 warnings.
3. `flutter test test/core/` validando creación de tablas SQLite, migración de rutas relativas y `VACUUM INTO`.

## Done Criteria
- Todos los contratos de `lib/core/contracts/` compilan y tienen documentación concisa.
- `DarkEtherTheme.dark()` expone todos los tokens en un `ThemeExtension<DarkEtherColors>`.
- `AGENTS.md` está en la raíz del proyecto.
- Reporte final emitido con: archivos creados, salida de `flutter analyze` / `flutter test` y dependencias marcadas `POR VERIFICAR`.