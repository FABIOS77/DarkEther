---
name: flutter-qa-shorebird
description: Checklist de revisión técnica, Kotlin nativo y reglas de release/patch con Shorebird para DarkEther.
---
# DarkEther QA & Shorebird Engineering

## Reglas de Shorebird (Crítico)
- Shorebird SOLO parchea código **Dart** vía OTA (`shorebird patch android`).
- Cualquier cambio en Kotlin (`.kt`), `build.gradle.kts`, `AndroidManifest.xml`, drawables o librerías nativas requiere una nueva release completa (`shorebird release android`).
- Mantener la capa nativa congelada tras cerrar Wave 1A.

## Checklist antes de cerrar cualquier tarea
1. `flutter analyze` debe terminar con 0 errores y 0 warnings.
2. Ningún `setState` después de `async` sin verificar `if (!mounted) return;`.
3. Ningún `print()` en producción (usar `debugPrint` o logger controlado).
4. En Kotlin: ejecutar `YoutubeDL` y `FFmpeg` siempre en `Dispatchers.IO`, devolver resultados al `MethodChannel` en `Dispatchers.Main` y soportar cancelación por `taskId`.
5. En Android release: usar `splits { abi }` (`arm64-v8a`, `armeabi-v7a`) para controlar el tamaño del APK.