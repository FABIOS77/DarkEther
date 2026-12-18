# MERGE-GATE — Integración Final y Validación DarkEther

## 1. Orden Obligatorio de Merge
1. `AGENT-1` (Wave 0) -> tag `wave-0-base`
2. `AGENT-2` (Kotlin Extractor) + `AGENT-3` (Audio Engine) -> resolver cualquier línea compartida en `AndroidManifest.xml` o `MainActivity.kt` -> **Compilar Release Base (Hito Día 1)**
3. `AGENT-4` (UI/UX + Animaciones) + `AGENT-5` (Backup 1:1)
4. Cableado final en `lib/app/di.dart` y `lib/app/router.dart`

## 2. Gates Automáticos (Bloqueantes)
- [ ] `flutter pub get`
- [ ] `flutter analyze` -> 0 errores, 0 warnings críticos
- [ ] `flutter test` -> 100% suites pasando (`core`, `importer`, `player`, `ui` responsiva, `backup` round-trip)
- [ ] `flutter build apk --release --split-per-abi` (verificar tamaño del APK `arm64-v8a`)
- [ ] `shorebird doctor` -> sin errores de configuración

## 3. Checklist de Pruebas Físicas en Xiaomi (HyperOS)
- [ ] **Extracción YouTube & TikTok:** pegar 1 link de YouTube y 1 de TikTok -> audio limpio sin marca de agua guardado en playlist elegida, con título y carátula.
- [ ] **Extracción de Galería:** importar 1 `.mp3` directo y extraer audio de 1 `.mp4` local -> reproducción inmediata offline.
- [ ] **Segundo Plano + Pantalla Apagada:** bloquear teléfono durante 10+ minutos reproduciendo playlist -> no se corta el audio ni al pasar de canción.
- [ ] **Xiaomi HyperIsland:** enviar DarkEther a segundo plano -> aparece en la isla dinámica con carátula, progreso/controles y acento violeta/artwork; play/pause/next funcionan desde la isla.
- [ ] **Bluetooth:** conectar audífonos o parlante -> metadatos visibles, botones físicos (play/pause/next/prev) responden, al desconectar audífonos el audio se pausa automáticamente.
- [ ] **Multiventana / Ventana Flotante Xiaomi:** abrir DarkEther en ventana flotante y pantalla dividida -> 0 overflows, controles accesibles, swipe entre canciones operativo.
- [ ] **Modos de Reproducción:** probar Repeat One (bucle infinito de pista), Repeat All (bucle infinito de playlist) y Auto-Play al terminar pista.
- [ ] **Backup & Restore 1:1:** exportar `.darkether`, borrar datos de la app (o instalar en segundo equipo), importar `.darkether` -> todas las playlists, audios, categorías, portadas y ajustes reaparecen idénticos.
- [ ] **Shorebird OTA:** hacer un cambio menor en Dart (ej. texto o ajuste visual), ejecutar `shorebird patch android` y verificar actualización en caliente sin reinstalar APK.

## 4. Revisión de Riesgos Residuales
- **Ahorro de batería HyperOS:** si HyperOS mata el servicio tras varios minutos con pantalla apagada, validar que la opción del sistema esté en *"Sin restricciones"* desde Ajustes > Aplicaciones > DarkEther > Batería.
- **Cambios en YouTube/TikTok:** verificar que el botón *"Actualizar motor yt-dlp"* dentro de Ajustes funcione sin necesitar actualización del APK.
- **Tamaño de Backup:** para bibliotecas > 1 GB, avisar espacio libre requerido antes de iniciar exportación.