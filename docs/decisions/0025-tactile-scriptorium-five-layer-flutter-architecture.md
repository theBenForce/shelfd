# Tactile Scriptorium Five-Layer Flutter Architecture

* Status: accepted
* Deciders: Maintainer, Shelf Frontend Engineering
* Date: 2027-01-01

## Context and Problem Statement

The legacy Shelf client in `apps/app/` grew to 56,216 lines across duplicated repositories, scattered `lib/ui/core/` helpers, and mixed Riverpod providers. That sprawl allowed several regressions:

* Hardcoded Stitch Obsidian (`#141315`) and Amber (`#E5A967`) palettes leaked into the Bone light-mode audiobook player and mini-player.
* The desktop sidebar displayed a hardcoded `Homelab NAS - Connected` status regardless of the actual connected host.
* The uploads screen hid completed background jobs behind `No Pending Uploads`.
* Client API parsing drifted from Go server JSON envelopes on auth, reading progress, and semantic search cosine `distance`.
* Agent docs still referenced Stitch MCP prototyping, `lib/ui/core/`, `StorageService`, and `ApiService`.

How should `apps/app/` be structured and guarded so the codebase stays small, cohesive, and aligned with the Tactile Scriptorium design system?

## Decision Drivers

* Eliminate upward imports and duplicate service wrappers between UI, state, transport, and models.
* Keep Bone, Sepia, and Dark Tactile Scriptorium palettes uniform across every route, including audiobook playback and readers.
* Preserve working hardware and platform code such as CastV2 TLS, PDFium rendering, and file pickers.
* Enforce architecture and design rules in CI tests rather than relying only on prose instructions.

## Considered Options

* **Five-layer rewrite with automated Dart and Go purity gates**
* **Incremental patching inside the legacy `lib/ui/core/` and `lib/data/services/` layout**
* **Prose-only `AGENTS.md` guidance without CI enforcement**

## Decision Outcome

Chosen option: **Five-layer rewrite with automated Dart and Go purity gates**, because it cuts `apps/app/lib` from 56,216 LOC to 35,818 LOC (-36.3%, `main.dart.js` 4.7 MB to 4.5 MB), restores truthful Go wire contracts, and fails CI whenever future edits violate layer boundaries or introduce raw color literals.

The enforced directory layout under `apps/app/lib/` is `main.dart`, `domain/`, `platform/`, `data/` (`api/`, `http/`, `storage/`), `state/`, and `ui/` (`router.dart`, `design/`, `features/`). `apps/app/test/architecture_and_design_purity_test.dart` and `TestTactileScriptorium_FrontendArchitectureAndDesignPurity` in `apps/server/internal/api/ui_e2e_test.go` fail on layout drift, upward imports, Flutter imports in `domain/`, direct `package:http/` or `data/api/` imports in `ui/`, raw color literals in `lib/ui/features/` or `lib/ui/router.dart`, and legacy Obsidian, Amber, or placeholder host strings.

### Positive Consequences

* Reviewers and agents can locate every model, API client, controller, design token, and screen by directory.
* Every surface derives colors from `context.shelfdColors` (`ShelfdColors` Bone, Sepia, and Dark).
* Hierarchical `AGENTS.md` files (`AGENTS.md`, `apps/app/AGENTS.md`) and `.agents/rules/flutter-architecture-and-design.md` match the enforced tests.
* Obsolete Stitch MCP instructions (`.agents/skills/stitch-ui-designer.md`) are removed.

### Negative Consequences

* Adding a new top-level folder under `apps/app/lib/`, `lib/data/`, or `lib/ui/` requires updating the architecture purity tests and this decision record.
* UI widgets cannot import `data/api/` directly for quick prototypes; they must go through a Riverpod controller in `lib/state/`.

## Pros and Cons of the Options

### Five-layer rewrite with automated Dart and Go purity gates

* Good, because removes 20,398 lines of duplicated client code in one verifiable stack.
* Good, because CI catches theme drift and layer violations before merge.
* Bad, because requires updating existing agent guides and legacy `ui_e2e_test.go` file-grep assertions.

### Incremental patching inside the legacy layout

* Good, because smaller individual diffs initially.
* Bad, because retains duplicate API wrappers, inconsistent palettes, and brittle file-grep checks.

### Prose-only `AGENTS.md` guidance

* Good, because zero test maintenance.
* Bad, because agents copy surrounding code and drift silently once a single raw hex color or upward import lands.
