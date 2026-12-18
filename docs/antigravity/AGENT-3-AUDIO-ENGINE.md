# AGENT-3 — Motor de Audio, Segundo Plano, Xiaomi HyperIsland y Bluetooth (Wave 1A)

## Objetivo
Implementar el motor de reproducción offline de DarkEther con soporte robusto para segundo plano, pantalla apagada, Xiaomi HyperIsland, receptores Bluetooth (audífonos, parlantes, auto) y modos de cola (automático, repetición infinita de pista o playlist, shuffle).

## In Scope
- Implementar `DarkEtherAudioHandler extends BaseAudioHandler with QueueHandler, SeekHandler` usando `just_audio` + `audio_service`.
- Integrar `audio_session` (`AudioSessionConfiguration.music()`):
  - Manejo de interrupciones (llamadas, notas de voz, navegación GPS: pausa/ducking automático).
  - Suscripción a `becomingNoisyEventStream` para pausar instantáneamente al desconectar audífonos Bluetooth o cableados.
- Compatibilidad Xiaomi HyperIsland y Lockscreen:
  - Publicar `MediaItem` completo en cada cambio de pista (título, artista, álbum, `duration`, `artUri` apuntando a archivo local `file://` o `ContentProvider` válido).
  - Configurar `AudioServiceConfig`: `androidNotificationChannelId`, `androidNotificationChannelName: 'DarkEther Playback'`, `androidNotificationOngoing: true`, `androidStopForegroundOnPause: false` (configurable) y color de notificación `0xFF5B1FA6` (`amethystCore`).
  - Exponer acciones estándar `MediaControl`: `skipToPrevious`, `play/pause`, `skipToNext`, y acción de ciclo de repetición.
  - Agregar ícono monocromático de notificación en `android/app/src/main/res/drawable/ic_stat_darkether.xml`.
- Modos de reproducción:
  - `off`, `one` (bucle infinito de una canción), `all` (bucle infinito de playlist).
  - `autoPlay`: cuando termina una pista suelta o playlist en modo `off`, encolar automáticamente pistas del mismo género/categoría de la biblioteca local.
  - `shuffle`: mezcla no destructiva preservando orden original.
- Extracción reactiva de color dominante de la carátula actual (con fallback a `etherViolet` `#8B3DFF` y caché en memoria por `trackId` para cero lag).
- Helper `XiaomiBatteryOptimizationHelper` (intent/guía para detectar restricción de batería en HyperOS sin violar políticas).

## Out of Scope
- NO modificar `pubspec.yaml` ni `AndroidManifest.xml` (si falta un permiso, reportarlo en `MERGE-GATE`).
- NO construir widgets de UI del reproductor (AGENT-4).
- NO tocar `MainActivity.kt` ni `build.gradle` (AGENT-2).

## Files Allowed
- `lib/features/player/domain/**`
- `lib/features/player/data/**`
- `lib/features/player/application/**`
- `android/app/src/main/res/drawable/ic_stat_darkether.xml`
- `test/features/player/**`

## Verification
1. `flutter analyze lib/features/player/`.
2. `flutter test test/features/player/` cubriendo: transición de estados, bucle infinito (`one` y `all`), `autoPlay` por categoría/género, desconexión Bluetooth simulada y fallback de color cuando no hay carátula.

## Done Criteria
- `DarkEtherAudioController` implementado completamente y conectado a providers Riverpod 3 manuales.
- Cero fugas de `StreamSubscription` (todo cancelado en `dispose` / `onTaskRemoved`).
- Reporte final con archivos creados, tests ejecutados y cualquier ajuste pendiente en `AndroidManifest.xml` para `MERGE-GATE`.