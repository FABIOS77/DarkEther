---
name: darkether-ui-ux
description: Sistema visual DarkEther (obsidiana + violeta metálico), animaciones controladas y responsividad para multiventana Xiaomi HyperOS.
---
# DarkEther UI/UX & Xiaomi Multi-Window

## Tokens Visuales
- Consumir colores exclusivamente desde `Theme.of(context).extension<DarkEtherColors>()!`. Prohibido hardcodear `Color(0xFF...)` en pantallas.
- Superficies: `#0B0A0F` (fondo raíz), `#14121B` (barras/mini-player), `#1E1A29` (tarjetas/modales), `#2E2640` (bordes 1px).
- Acentos: `#8B3DFF` (primario), `#5B1FA6` (metálico profundo), `#C77DFF` (glow/aura), `#E0AAFF` (reflejos).

## Animaciones Controladas (60/120fps)
- Envolver auras difuminadas, ecualizadores y efectos con `Blur` en `RepaintBoundary`.
- Todo `AnimationController` continuo debe pausarse cuando `isPlaying == false` o cuando `AppLifecycleState != resumed` (`WidgetsBindingObserver`).
- Usar constructores `const` en todos los subárboles estáticos.

## Responsividad Xiaomi (Ventana Flotante y Pantalla Dividida)
- Decidir el layout con `LayoutBuilder` evaluando `maxWidth` y `maxHeight` (no depender de `MediaQuery.size` fijo).
- **Compacto / Ventana Flotante** (`maxHeight < 520` o `maxWidth < 340`): cambiar el reproductor a layout horizontal compacto con 0 `RenderFlex overflow`.
- **Landscape / Split Screen** (`maxWidth >= 600` y `maxWidth / maxHeight > 1.1`): split-view (carátula/aura izquierda, controles/cola derecha).
- Touch targets mínimos de `48x48dp` en todos los controles de reproducción.