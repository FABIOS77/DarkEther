# AGENT-5 — Exportación e Importación Portable 1:1 (.darkether) (Wave 1B)

## Objetivo
Permitir respaldar toda la app DarkEther (base de datos, playlists, categorías, estilos, canciones locales, portadas personalizadas y preferencias) en un único archivo `.darkether` y restaurarlo en otro dispositivo quedando exactamente igual.

## In Scope
- Implementar `DarkEtherBackupService` cumpliendo el contrato `BackupService` (Wave 0):
  - **Exportación (`exportFullBackup`):**
    1. Ejecutar snapshot consistente de SQLite vía `exportSnapshotTo()` (`VACUUM INTO`).
    2. Serializar `SharedPreferences` relevantes (ordenamiento, modos de reproducción, categorías personalizadas, preferencias de animaciones) en `prefs/settings.json`.
    3. Calcular SHA-256 de la DB y generar `manifest.json` (`schemaVersion: 1`, conteo de pistas/playlists, tamaño total).
    4. Empaquetar en streaming (en `Isolate.run` para no congelar la UI) `manifest.json`, `db/darkether.db`, `prefs/settings.json`, `media/audio/*` y `media/artwork/*` en un archivo `DarkEther_Backup_YYYYMMDD.darkether` usando nivel de compresión bajo/store para archivos de audio ya comprimidos (`.mp3`/`.m4a`) para que sea ultra rápido.
    5. Ofrecer guardado en almacenamiento externo (SAF / Descargas) o compartir vía `share_plus`.
  - **Importación (`importFullBackup`):**
    1. Seleccionar archivo `.darkether` vía `file_picker`.
    2. Validar estructura, `schemaVersion` y checksum SHA-256 en carpeta temporal `staging/` antes de tocar los datos actuales (restauración atómica con rollback si falla).
    3. Detener/pausar audio si está sonando (callback inyectado), reemplazar `darkether.db` y `darkether_media/`, restaurar `SharedPreferences` e invalidar providers Riverpod para recargar la app 1:1 en caliente.
- UI de estado/progreso en `lib/features/backup/presentation/backup_section.dart` (exportar, importar con confirmación de reemplazo, indicador de progreso y espacio ocupado).

## Out of Scope
- NO modificar `lib/core/**`, `android/**` ni `lib/features/player/**`.
- NO usar rutas absolutas ni asumir el mismo paquete/usuario de almacenamiento entre dispositivos.

## Files Allowed
- `lib/features/backup/**`
- `test/features/backup/**`

## Verification
1. `flutter analyze lib/features/backup/`.
2. Test de round-trip en `test/features/backup/`: crear DB temporal + 2 archivos de audio dummy + 1 portada + prefs -> exportar `.darkether` -> limpiar directorio destino -> importar `.darkether` -> verificar que pistas, playlists, preferencias y bytes de audio son 100% idénticos.

## Done Criteria
- Empaquetado/desempaquetado corre fuera del hilo principal de UI.
- Restauración es atómica (un archivo corrupto nunca destruye la biblioteca existente).
- Reporte final con archivos tocados, resultado del test round-trip y tiempo estimado para bibliotecas grandes.