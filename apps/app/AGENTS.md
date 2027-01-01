# Shelf Flutter Client Agent Guide

These rules apply to every file under `apps/app/`. Structural tests in `apps/app/test/architecture_and_design_purity_test.dart` and `apps/server/internal/api/ui_e2e_test.go` (`TestTactileScriptorium_FrontendArchitectureAndDesignPurity`) enforce them in CI.

## Five-layer one-way architecture

Keep `apps/app/lib/` strictly limited to `main.dart` and five layer directories.

- `lib/domain/` holds immutable pure-Dart models and parsers. Do not import `package:flutter/`, `platform`, `data`, `state`, or `ui`.
- `lib/platform/` holds hardware, audio, CastV2 TLS, PDF, HTML frame, file picker, wake lock, and URL normalization adapters. Do not import `data`, `state`, or `ui`.
- `lib/data/` contains only `api/`, `http/`, and `storage/`. Do not import `state` or `ui`.
- `lib/state/` holds session-scoped Riverpod controllers. Do not import `ui`.
- `lib/ui/` contains only `router.dart`, `design/`, and `features/`. Do not import `package:http/` or `data/api/` directly. Authenticated image/PDF header helpers in `lib/data/http/media_auth.dart` are the only allowed `data/` import in `ui/`.

## Tactile Scriptorium design system

Read `design-system/shelfd/MASTER.md` before building or editing any screen. Do not use Stitch MCP or reintroduce Obsidian and Amber palettes.

- Read colors strictly from `context.shelfdColors` (`ShelfdColors` Bone, Sepia, and Dark in `lib/ui/design/tokens.dart`). Never add `Color(0x...)`, `Color.fromARGB`, `Color.fromRGBO`, or Material swatches other than `Colors.transparent` and `Colors.white` in `lib/ui/features/` or `lib/ui/router.dart`.
- Read spacing, radii, touch targets, and content widths from `AppTokens` in `lib/ui/design/tokens.dart`.
- Read fonts (`Newsreader`, `Work Sans`, `JetBrains Mono`) from `AppTypography` in `lib/ui/design/typography.dart`.
- Reuse shared components from `lib/ui/design/primitives.dart` (`ShelfdPageHeader`, `ShelfdTopBar`, `ShelfdSectionCard`, `ShelfdInlineBanner`, `ShelfdEmptyState`, `TactileBookCover`).
- Mount catalog, detail, search, uploads, utilities, plugins, and settings routes inside `ShelfdAppShell` (`lib/ui/design/shell.dart`). Keep reader routes (`/books/:id/read`, `/books/:id/read/:chapter`) fullscreen outside `ShelfdAppShell`.
- Never fabricate status labels such as `Homelab NAS - Connected`. Always display the real connected server host and real backend job state.

## Go backend wire contracts

- `AuthApi` (`lib/data/api/auth_api.dart`): login prefers `api_token` and `api_token_id`, `getMe` unwraps `json['user']`, and pairing reads `id` as `tokenId`.
- `ReaderApi` (`lib/data/api/reader_api.dart`): reading progress unwraps `progress_by_format`.
- `SemanticSearchHit.fromJson` (`lib/domain/discovery.dart`): when `score` is absent, compute `(1.0 - distance).clamp(0.0, 1.0)`.
- `UploadsScreen` (`lib/ui/features/uploads/uploads_screen.dart`): query `GET /api/v1/books/upload/jobs?limit=20` so completed jobs remain visible in `Recent Jobs`.

## Required checks before committing

Run these commands from `apps/app/` and fix every violation.

```bash
flutter analyze --no-fatal-infos --no-fatal-warnings
flutter test test/architecture_and_design_purity_test.dart
flutter test
```

For end-to-end browser verification against an isolated Go server, follow `.agents/skills/verify-shelfd/SKILL.md`.
