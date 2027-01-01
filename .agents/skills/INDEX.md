# Skills & Rules Index (shelfd)

One line per doc — jump straight to the file that matches your task; don't read this index's files fully.
**Maintenance:** when a repo change alters behavior described in any entry below, update that file in the same commit; new durable knowledge → new atomic file (one topic, ~1–2 screens max) + a row here (see `.agents/agents.md` → "Documentation & Skills Maintenance").

## Core engineering skills (read before touching these areas)

| File | When you need it |
|---|---|
| `plugin-host-maintainer.md` | Go plugin host (`internal/plugins`), plugin REST API, plugin SDK, catalog browser: out-of-process NDJSON RPC, invocation JWTs, encrypted user configs + `__SHELFD_REDACTED__` sentinels, idle reaping, zip install lifecycle |
| `minidata-deployment.md` | Anything on the deployed stack: ssh minidata, containers, Postgres queries, API auth (token/JWT), deploys, debugging live behavior |
| `live-verification-workflow.md` | Local dev verification: air watch mode, Flutter web dev server, Chrome DevTools MCP flows, CORS/SSE gotchas, screenshot artifacts |
| `flutter-web-prod-testing.md` | Driving **built** Flutter Web via MCP: CanvasKit rendering (empty DOM/snapshot), JSON-encoded localStorage auth seeding, screenshot-based checks |
| `verify-shelfd/SKILL.md` | End-to-end verification playbook + live control harness (UI flows, readers, playback, uploads, library scans, MCP tools) |
| `epub-metadata-extractor.md` | EPUB metadata parsing/extraction rules |
| `abs-compat-guardrail.md` | Audiobookshelf coexistence guardrails (`/library` layout, sidecar immutability) |
| `security-sentinel.md` | Path traversal/zip-slip, token storage, SSRF, input sanitization checks |
| `mcp-protocol-designer.md` | MCP server changes: transport, JSON-RPC handling |
| `semantic-pipeline-evaluator.md` | Embedding/chunking/vector search pipeline decisions |
| `madr-architect.md` | Writing MADR decision records (`docs/decisions/`) |
| `turbo-monorepo-manager.md` | Turborepo/pnpm workspace command conventions |

## Design / marketing skills (frontend & brand work only)

| File | When you need it |
|---|---|
| `design/SKILL.md` | Umbrella design skill: logo/CIP/mockups/slides/banners/icons/social photos |
| `design-system/SKILL.md` | Token architecture (primitive→semantic→component), CSS variables, component specs |
| `ui-styling/SKILL.md` | shadcn/ui + Tailwind interface building, theming, dark mode |
| `ui-ux-pro-max/SKILL.md` | Searchable UI/UX reference data: styles, palettes, font pairings, UX guidelines |
| `brand/SKILL.md` | Brand voice, visual identity, messaging, asset management |
| `banner-design/SKILL.md` | Social/ads/print banner design |
| `slides/SKILL.md` | HTML presentation (Chart.js) creation |
| `flutter-pre-pr-checklist.md` | Pre-PR checklist for Flutter changes (Ahem font, MaterialType, layout invariants) |

## Rules (standards, not how-tos — `.agents/rules/`)

| File | Covers |
|---|---|
| `audiobookshelf-compatibility.md` | `/library` coexistence invariants |
| `database-storage-sqlite.md` | Storage engine standards (SQLite + Postgres parity) |
| `flutter-architecture-and-design.md` | Five-layer Flutter DAG, `ShelfdColors` tokens, `ShelfdAppShell`, and purity gates |
| `flutter-widget-safety.md` | Widget/test safety rules |
| `live-testing-verification.md` | Live testing standards |
| `mcp-lod-standards.md` | MCP level-of-detail / token economy limits |
| `monorepo-turbo-standards.md` | Monorepo layout and script conventions |
