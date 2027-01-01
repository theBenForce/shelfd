# Shelf Flutter Client

Shelf is the cross-platform Flutter client for Shelfd (web, Android, iOS, and desktop).

## Architecture

Source code under `lib/` follows a strict five-layer one-way dependency graph.

- `lib/domain/` holds pure-Dart immutable models and parsers.
- `lib/platform/` holds CastV2 TLS, audio, PDF, HTML frame, file picker, wake lock, and URL normalization adapters.
- `lib/data/` holds `http/`, `storage/`, and `api/` clients aligned with the Go backend.
- `lib/state/` holds twelve session-scoped Riverpod controllers.
- `lib/ui/` holds `design/`, `features/`, and `router.dart`.

Read `AGENTS.md` and `design-system/shelfd/MASTER.md` before changing any screen or provider.

## Checks

Run these commands from `apps/app/`.

```bash
flutter analyze --no-fatal-infos --no-fatal-warnings
flutter test test/architecture_and_design_purity_test.dart
flutter test
```
