# Shelfd Agent Guide

Shelfd is a self-hosted ebook and audiobook daemon in Go (`apps/server`) with a Flutter client (`apps/app`) and an out-of-process plugin SDK (`packages/plugin-sdk`).

## Start here

Read only the reference that matches your task.

- Frontend (`apps/app`): read `apps/app/AGENTS.md`, `.agents/rules/flutter-architecture-and-design.md`, and `design-system/shelfd/MASTER.md`.
- Team roles and workflow: read `.agents/agents.md`.
- Skill and rule index: read `.agents/skills/INDEX.md` before browsing `.agents/skills/` or `.agents/rules/`.
- Architecture decisions: read `docs/decisions/index.md`.
- End-to-end live verification: read `.agents/skills/verify-shelfd/SKILL.md`.

## Repository invariants

- Never modify Audiobookshelf sidecar files (`.metadata.json`, `desc.txt`, or audio tracks) under `/library`. Save uploaded books only to `/library/<Author>/<Title>/<Title>.epub` (or `.pdf` / audio tracks).
- Keep SQLite (`sqlite-vec`, FTS5) and PostgreSQL (`pgvector`) behavior aligned behind `StorageEngine`.
- Keep the Flutter client inside the five-layer Tactile Scriptorium architecture (`domain`, `platform`, `data`, `state`, `ui`). Do not introduce legacy Stitch Obsidian/Amber colors, raw color literals in feature views, or hardcoded host labels.
- Verify frontend changes with `flutter test test/architecture_and_design_purity_test.dart` and verify monorepo checks with `pnpm lint`, `pnpm test`, and `pnpm build`.
