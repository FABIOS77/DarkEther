# 00-MASTER-PLAN — DarkEther (Local Music & Audio Manager)

## 1. Visión del Producto
DarkEther es una aplicación móvil Android (optimizada para Xiaomi / HyperOS) hecha en Flutter + Kotlin nativo + Shorebird para gestionar música y audios 100% offline estilo Spotify:
- Importación local (`.mp3`, `.m4a`, `.wav`, `.flac`, `.mp4`) y extracción de audio de videos de galería.
- Extracción local sin marca de agua desde URLs de YouTube y TikTok en el dispositivo (Kotlin + `youtubedl-android` + FFmpeg).
- Playlists personalizadas, categorías, estilos/géneros, cola inteligente, repetición infinita y reproducción automática.
- Reproducción en segundo plano con pantalla apagada, soporte Bluetooth (A2DP/AVRCP) y compatibilidad con Xiaomi HyperIsland.
- UI/UX moderna en negro obsidiana y violeta metálico con animaciones reactivas controladas y diseño responsivo para multiventana/ventana flotante de Xiaomi.
- Exportación/importación total 1:1 (`.darkether`) para migrar todo a otro dispositivo.

## 2. Stack Congelado (POR VERIFICAR versiones exactas en pubspec.yaml)
- **Flutter:** Stable 3.x + Dart 3.x
- **OTA:** Shorebird (solo parches Dart; congelar Kotlin/Gradle al cierre del Día 1)
- **Estado:** `flutter_riverpod` 3.x (manual, SIN `build_runner` ni `freezed`)
- **Persistencia:** `drift` o `sqflite` (usar `sqflite` + SQL explícito para cero dependencia de `build_runner` en sprint de 2 días) + `shared_preferences`
- **Audio Engine:** `just_audio` + `audio_service` + `audio_session` + `palette_generator`
- **Nativo Android (Kotlin):** `io.github.junkfood02.youtubedl-android:library:0.18.1` + `:ffmpeg:0.18.1` (`minSdk 24`, `extractNativeLibs="true"`)
- **Archivos / Backup:** `file_picker`, `path_provider`, `archive`, `crypto`, `share_plus`

## 3. Contratos Compartidos (Inmutables tras Wave 0)

### 3.1 Canal Nativo Flutter <-> Kotlin (`com.darkether.app/extractor`)
- **MethodChannel:** `com.darkether.app/extractor/methods`
  - `initEngine() -> bool`
  - `updateYtDlp() -> String` (`"UPDATED" | "ALREADY_UP_TO_DATE" | "ERROR"`)
  - `extractFromUrl({required String url, required String outputDir, String format = "m4a"}) -> Map<String, dynamic>`
  - `extractFromLocalVideo({required String inputPath, required String outputDir, String format = "m4a"}) -> Map<String, dynamic>`
  - `cancelTask({required String taskId}) -> bool`
- **EventChannel:** `com.darkether.app/extractor/progress`
  - Emite `Map`: `{ "taskId": String, "progress": double (0.0..1.0), "stage": "fetching|downloading|converting|done|error", "etaSeconds": int?, "message": String? }`
- **DTO de Respuesta Exitosa (`ExtractedTrackDto`):**
  - `filePath` (String), `title` (String), `artist` (String), `durationMs` (int), `artworkPath` (String?), `sourcePlatform` (`"youtube"|"tiktok"|"local_video"|"local_audio"`), `sourceUrl` (String?)

### 3.2 Modelo de Datos Local (Rutas Relativas Obligatorias)
Para garantizar migración 1:1 entre dispositivos, **NUNCA guardar rutas absolutas de Android en SQLite**.
- Base dir en runtime: `ApplicationSupportDirectory/darkether_media/`
  - `audio/<track_id>.<ext>`
  - `artwork/<id>.jpg`
- Tablas en `darkether.db`:
  - `tracks(id, title, artist, album, genre, category, duration_ms, relative_audio_path, relative_artwork_path, source_type, is_favorite, play_count, created_at)`
  - `playlists(id, name, description, category, style_tag, relative_cover_path, sort_order, created_at, updated_at)`
  - `playlist_tracks(playlist_id, track_id, position, added_at)`

### 3.3 Contrato de Audio Engine (`DarkEtherAudioController`)
- Streams expuestos: `playbackStateStream`, `currentTrackStream`, `queueStream`, `positionStream`, `repeatModeStream` (`off | one | all`), `shuffleEnabledStream`, `autoPlayEnabledStream`, `dominantColorStream`.
- Acciones: `playTrack(track, {queue})`, `togglePlayPause()`, `skipNext()`, `skipPrevious()`, `seek(duration)`, `setRepeatMode(mode)`, `toggleShuffle()`, `toggleAutoPlay()`, `reorderQueue(oldIdx, newIdx)`.

### 3.4 Contrato de Backup (`.darkether`)
Archivo ZIP con estructura fija:
- `manifest.json` (`schemaVersion: 1`, `appVersion`, `exportedAt`, `sha256Db`, `trackCount`, `playlistCount`)
- `db/darkether.db` (copia atómica vía `VACUUM INTO`)
- `prefs/settings.json` (tema, último estado, modos de reproducción, categorías personalizadas)
- `media/audio/*` y `media/artwork/*`

## 4. Plan de Ejecución por Olas (2 Días)
- **Día 1 Mañana — Wave 0 (`AGENT-1`):** Scaffolding, `AGENTS.md`, tokens de color DarkEther, esquema SQLite, contratos abstractos, base de `AndroidManifest.xml` y `shorebird.yaml`.
- **Día 1 Tarde — Wave 1A en paralelo (`AGENT-2` + `AGENT-3`):**
  - `AGENT-2`: Extractor Kotlin (`youtubedl-android` + FFmpeg) + feature `importer`.
  - `AGENT-3`: `just_audio` + `audio_service` + `audio_session` + HyperIsland + Bluetooth.
  - **Hito Día 1:** Merge de Wave 1A y compilación de la Release Base en dispositivo Xiaomi (`shorebird release android --artifact apk` o `flutter build apk --release` para prueba local).
- **Día 2 Mañana — Wave 1B en paralelo (`AGENT-4` + `AGENT-5`):**
  - `AGENT-4`: UI/UX DarkEther, Playlists/Categorías, Animaciones controladas y Multiventana Xiaomi.
  - `AGENT-5`: Exportador/Importador `.darkether` 1:1.
- **Día 2 Tarde — Wave 2 (`MERGE-GATE`):** Integración final en `di.dart` y `router.dart`, pruebas físicas en Xiaomi (pantalla apagada, HyperIsland, Bluetooth, multiventana, backup/restore) y prueba de `shorebird patch`.