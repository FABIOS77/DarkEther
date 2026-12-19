---
name: flutter-darkether-arch
description: Arquitectura feature-first, Riverpod 3 manual y persistencia SQLite portable para DarkEther.
---
# DarkEther Flutter Architecture & Clean Code

## Reglas Obligatorias
1. **Feature-First estricto:** `lib/features/<feature>/{domain,data,application,presentation}/`. Prohibido importar desde `presentation` de otro feature.
2. **Riverpod 3 Manual (cero codegen):** usar `Provider`, `NotifierProvider`, `AsyncNotifierProvider` y `StreamProvider`. PROHIBIDO introducir `build_runner`, `riverpod_generator`, `freezed` o `json_serializable`.
3. **Rutas 100% Relativas:** nunca persistir rutas absolutas de Android (`/data/user/0/...`) en SQLite ni en preferencias. Resolver siempre en runtime con `MediaPathResolver`.
4. **Higiene de Recursos:** todo `StreamSubscription`, `AnimationController`, `TextEditingController` y `FocusNode` debe liberarse en `dispose()` o `ref.onDispose()`.
5. **Concurrencia:** operaciones pesadas (ZIP, hashing, lectura masiva de archivos) deben ejecutarse fuera del hilo de UI (`Isolate.run`).