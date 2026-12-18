# AGENT-2 — Extractor Nativo Kotlin (YouTube, TikTok y Video Local) (Wave 1A)

## Objetivo
Implementar el puente nativo Kotlin <-> Flutter que permita importar archivos de audio (`.mp3`, `.m4a`, `.wav`, `.flac`), extraer audio de videos `.mp4` de la galería y descargar/extraer audio limpio sin marca de agua desde URLs de YouTube y TikTok directamente en el dispositivo.

## In Scope
- Configurar `android/app/build.gradle.kts` (o `build.gradle`, `POR VERIFICAR` extensión real del repo):
  - `minSdk = 24`
  - Dependencias: `io.github.junkfood02.youtubedl-android:library:0.18.1` y `io.github.junkfood02.youtubedl-android:ffmpeg:0.18.1`
  - Configurar `splits` por ABI (`arm64-v8a`, `armeabi-v7a`) para mantener ligero el APK en dispositivos Xiaomi.
- Implementar en Kotlin (`android/app/src/main/kotlin/.../extractor/`):
  - `DarkEtherExtractorEngine.kt`: inicialización asíncrona de `YoutubeDL` y `FFmpeg` con coroutines (`Dispatchers.IO`), método `updateYoutubeDL()` para mantener YouTube/TikTok funcionales sin recompilar APK.
  - Extracción desde URL (YouTube/TikTok): usar opciones de `yt-dlp` (`-x`, `--audio-format m4a`, `--audio-quality 0`, `--write-thumbnail`, `--convert-thumbnails jpg`, `--no-playlist` por defecto, evitando marca de agua de TikTok al tomar stream de audio directo).
  - Extracción desde video local (`.mp4`/galería): extraer pista de audio vía FFmpeg embebido (`-i input -vn -c:a aac -b:a 192k` o copy si ya es AAC/Opus) sin pérdida perceptible y rápido.
  - Emisión de progreso real por `EventChannel` (`com.darkether.app/extractor/progress`) y soporte de cancelación por `taskId`.
- Conectar `MethodChannel` y `EventChannel` en `MainActivity.kt` sin romper `AudioServiceFragmentActivity` / `AudioServiceActivity` (NOTA: usar herencia compatible con `audio_service` coordinada en `MainActivity.kt`).
- Implementar en Dart (`lib/features/importer/`):
  - `KotlinExtractorGateway` que implementa `ExtractorGateway` (de Wave 0).
  - `LocalAudioImporter`: importar `.mp3`/`.mp4` desde `file_picker`, copiar o extraer a `darkether_media/audio/`, leer metadatos y registrar en SQLite asociando opcionalmente a una playlist destino.
  - Providers Riverpod 3 manuales para cola de descargas/extracciones y actualización de `yt-dlp`.

## Out of Scope
- NO modificar `lib/core/**` ni `pubspec.yaml`.
- NO construir UI completa de biblioteca o reproductor (solo exportar providers/controllers listos para que AGENT-4 los consuma).
- NO tocar lógica de reproducción de audio (`lib/features/player/**`).

## Files Allowed
- `android/app/build.gradle.kts` (o `android/app/build.gradle`)
- `android/settings.gradle.kts` (solo si requiere repositorio MavenCentral/JitPack)
- `android/app/src/main/kotlin/**/MainActivity.kt`
- `android/app/src/main/kotlin/**/extractor/**`
- `lib/features/importer/**`
- `test/features/importer/**`

## Verification
1. Compilación Android sin errores: `flutter build apk --debug --target-platform android-arm64`.
2. `flutter analyze lib/features/importer/`.
3. Tests unitarios en `test/features/importer/` mockeando el `MethodChannel` para URL válida, URL inválida, cancelación y video local `.mp4`.

## Done Criteria
- `MainActivity.kt` extiende `AudioServiceActivity` (para no romper AGENT-3) y registra los canales de extracción en `configureFlutterEngine`.
- Los archivos generados se guardan estrictamente con rutas relativas compatibles con `MediaPathResolver`.
- Reporte final con archivos tocados, resultado de build Android y notas de permisos/errores conocidos de `yt-dlp`.