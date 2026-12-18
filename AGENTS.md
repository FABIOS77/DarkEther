# AGENTS.md — DarkEther Engineering Conventions

## 1. Architecture
- **Clean Architecture (Feature-First):**
  - `lib/core/` — Shared theme, pure contracts (`contracts/`), domain models (`models/`), relative path storage (`storage/`), and SQLite database (`database/`).
  - `lib/app/` — Dependency injection (`di.dart`) and navigation (`router.dart`).
  - `lib/features/<feature>/` — Independent vertical slices (`domain/`, `data/`, `presentation/`) owned by Wave 1 agents.
- **Immutable Contracts:** All Wave 1 & Wave 2 integrations MUST conform to `lib/core/contracts/` (`ExtractorGateway`, `DarkEtherAudioController`, `BackupService`) and `docs/antigravity/00-MASTER-PLAN.md`.

## 2. State Management (Riverpod 3 Manual)
- Use `flutter_riverpod` 3.x with manual provider definitions (`Provider`, `NotifierProvider`, `AsyncNotifierProvider`, `StreamProvider`).
- **Strictly Forbidden:** `build_runner`, `freezed`, `riverpod_generator`, `json_serializable`. Zero codegen in this repository.

## 3. Persistence & 1:1 Portability (Relative Paths Only)
- Use `sqflite` with explicit SQL (`lib/core/database/dark_ether_database.dart`) and `shared_preferences`.
- **NON-NEGOTIABLE:** NEVER store absolute Android filesystem paths (e.g., `/data/user/0/...`, `/storage/emulated/0/...`) in SQLite (`tracks`, `playlists`, or any future table).
- Always store POSIX relative paths (`audio/<track_id>.<ext>`, `artwork/<id>.jpg`) and resolve them at runtime via `MediaPathResolver` anchored at `ApplicationSupportDirectory/darkether_media/`.
- Backup snapshots MUST use `DarkEtherDatabase.exportSnapshotTo(path)` (`VACUUM INTO`) for atomic consistency.

## 4. UI, Theme & Performance (Xiaomi / HyperOS)
- Use `DarkEtherTheme.dark()` (Material 3 dark) and read all visual tokens from `Theme.of(context).extension<DarkEtherColors>()!` (or `context.darkEtherColors`). Never hardcode ad-hoc hex colors in feature screens.
- Use `const` widgets and constructors wherever possible.
- Wrap all reactive animations, visualizers, glow layers, and album-art transitions in `RepaintBoundary` to prevent unnecessary frame repaints.
- Design layouts responsively for Xiaomi / HyperOS multi-window, split-screen, and floating window aspect ratios (avoid fixed screen-height assumptions).

## 5. Native Android & Shorebird OTA
- Native extraction channel names are frozen:
  - MethodChannel: `com.darkether.app/extractor/methods`
  - EventChannel: `com.darkether.app/extractor/progress`
- Shorebird patches apply to Dart code only. Freeze all Kotlin, Gradle, and `AndroidManifest.xml` changes before cutting the Day 1 Shorebird base release.

## 6. Verification Gate
Before opening or merging any wave:
1. `flutter pub get` succeeds with zero dependency conflicts.
2. `flutter analyze` passes with 0 errors and 0 warnings.
3. `flutter test` passes for the affected scope (and `flutter test test/core/` always remains green).
