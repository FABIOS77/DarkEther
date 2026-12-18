# AGENT-4 — UI/UX DarkEther, Playlists, Animaciones Controladas y Multiventana Xiaomi (Wave 1B)

## Objetivo
Construir la interfaz completa de DarkEther con estética oscura obsidiana + violeta metálico, navegación estilo Spotify local, animaciones fluidas de bajo consumo y diseño 100% responsivo para modo normal, pantalla dividida y ventana flotante de Xiaomi HyperOS.

## In Scope
- **Pantallas principales (Navigation Shell adaptativa):**
  1. `Home / Biblioteca`: secciones por categorías, estilos/géneros (chips filtrables), reproducidas recientemente, favoritos y buscador local instantáneo.
  2. `Playlists`: CRUD completo (crear, renombrar, cambiar portada desde galería, asignar categoría/estilo, reordenar pistas con drag & drop).
  3. `Importar / Extraer`: vista para pegar links de YouTube o TikTok (con barra de progreso en tiempo real por etapas y selector de playlist destino), botón para importar MP3/MP4 local y extraer audio de videos de galería, + botón "Actualizar motor yt-dlp".
  4. `Ajustes y Respaldo`: entrada a Backup/Restore `.darkether`, guía de optimización de batería HyperOS y visualización de versión/parche Shorebird.
- **Reproductor Full-Screen + Mini-Player persistente:**
  - Mini-player glassmórfico flotante sobre la barra de navegación con swipe horizontal para pasar de canción y transición suave (Hero/Modal sheet) al reproductor completo.
  - Reproductor full-screen: swipe horizontal en carátula (`PageView`) para cambiar canciones, barra de progreso interactiva, botones táctiles ≥ 48dp para Shuffle, Anterior, Play/Pause, Siguiente, Repeat (`off/one/all`) y toggle Auto-Play.
- **Animaciones Controladas (60/120fps, cero drenaje en background):**
  - `EtherAuraBackground`: fondo difuminado animado (3 orbes con `Blur` / `RadialGradient` interpolado entre `#8B3DFF`, `#5B1FA6`, `#C77DFF` y el `dominantColor` de la carátula) envuelto en `RepaintBoundary`.
  - Pausar `AnimationController` automáticamente cuando `isPlaying == false` o cuando `AppLifecycleState != resumed` (usar `WidgetsBindingObserver`).
  - Indicador de ondas/ecualizador sutil en la pista activa dentro de las listas.
- **Responsividad Extrema (Multiventana y Ventana Flotante Xiaomi):**
  - Evaluar **ancho y alto** mediante `LayoutBuilder` (no depender de `MediaQuery.size` fijo):
    - *Modo Ventana Flotante / Compacto* (`height < 520` o `width < 340`): el reproductor cambia a layout horizontal compacto (carátula pequeña a la izquierda, controles completos y seekbar a la derecha, cero `RenderFlex overflow`).
    - *Modo Dividido / Landscape* (`width >= 600` y `aspectRatio > 1.1`): split-view con carátula/aura a la izquierda y cola/controles a la derecha.
    - *Modo Estándar Portrait*: layout inmersivo vertical estilo Spotify.

## Out of Scope
- NO modificar `lib/core/**`, `android/**` ni `lib/features/backup/**`.
- NO duplicar lógica de negocio o consultas SQL en widgets (consumir únicamente contratos/providers de Wave 0 y Wave 1).

## Files Allowed
- `lib/shared/widgets/**`
- `lib/features/library/**`
- `lib/features/playlists/**`
- `lib/features/player/presentation/**`
- `lib/features/importer/presentation/**`
- `test/ui/**`

## Verification
1. `flutter analyze` limpio en todas las carpetas asignadas.
2. Widget tests en `test/ui/` probando el reproductor y la pantalla de playlists en 3 tamaños de superficie explícitos:
   - Teléfono Xiaomi estándar (`393 x 873`)
   - Ventana flotante Xiaomi (`280 x 440`)
   - Pantalla dividida horizontal (`640 x 360`)
   Verificando **0 excepciones de overflow**.

## Done Criteria
- Toda animación respeta `AppLifecycleState` y el estado de reproducción.
- Todos los colores salen de `Theme.of(context).extension<DarkEtherColors>()!` (cero hex hardcodeados en pantallas).
- Reporte final con pantallas creadas, evidencia de tests responsivos y lista de providers que `MERGE-GATE` debe cablear en `di.dart`.