# Flutter Architecture & Tactile Scriptorium Design Rules

Every change under `apps/app/` must preserve the five-layer dependency graph and the Tactile Scriptorium design system.

## Invariants

1. **Directory layout lock.** Keep `apps/app/lib/` limited to `main.dart`, `domain/`, `platform/`, `data/`, `state/`, and `ui/`. Keep `lib/data/` limited to `api/`, `http/`, and `storage/`. Keep `lib/ui/` limited to `router.dart`, `design/`, and `features/`.
2. **One-way import graph.** `domain/` imports no Flutter packages and no other app layers. `platform/` never imports `data/`, `state/`, or `ui/`. `data/` never imports `state/` or `ui/`. `state/` never imports `ui/`. `ui/` never imports `package:http/` or `lib/data/api/`.
3. **Token-only UI colors.** Read palette colors from `context.shelfdColors` (`ShelfdColors` Bone, Sepia, and Dark in `apps/app/lib/ui/design/tokens.dart`). Do not write `Color(0x...)`, `Color.fromARGB`, `Color.fromRGBO`, legacy Obsidian/Amber token names, or Material color swatches (except `Colors.transparent` and `Colors.white`) inside `lib/ui/features/` or `lib/ui/router.dart`.
4. **Shared shell and primitives.** Reuse `ShelfdAppShell` (`lib/ui/design/shell.dart`), `AppTokens`, `AppTypography`, and `lib/ui/design/primitives.dart`. Keep reader routes fullscreen outside `ShelfdAppShell`.
5. **Truthful runtime state.** Display the actual connected host, backend upload jobs from `/api/v1/books/upload/jobs`, and clamped similarity from Go cosine `distance`. Never hardcode placeholder connection labels.
6. **No Stitch workflow.** Follow `design-system/shelfd/MASTER.md` and `apps/app/AGENTS.md` directly. Do not generate parallel Obsidian/Amber themes or legacy `lib/ui/core/` files.

## Automated enforcement

- Dart suite: `flutter test test/architecture_and_design_purity_test.dart`
- Go CI suite: `go test ./internal/api -run TestTactileScriptorium_FrontendArchitectureAndDesignPurity -count=1`
