# Testing Flutter Web Production Builds via Chrome DevTools MCP

Use when driving a **built** Flutter Web app through MCP (deployed `https://shelfd.thebenforce.com`, or any release build served by the Go backend). For local hot-reload dev-server testing use `live-verification-workflow.md` instead. Release builds render with the CanvasKit engine, which changes how you observe and drive them.

## Verified behavior (2026-11, deployed v1.39.0)

- App UI renders into `<canvas>` (CanvasKit), not DOM. `document.body.innerText` is empty even on fully loaded views.
- `take_snapshot` shows only engine shims — the "Enable accessibility" button plus empty live regions. App widgets are absent from the a11y tree, so uid-based `click` on app controls fails ("element did not become interactive").
- Observe via **screenshots**: `take_screenshot` (save to a workspace path, then read the image back for verification).
- Interact by dispatching synthetic pointer/mouse events at pixel coordinates taken from the screenshot, via `evaluate_script` on the canvas. (Not re-verified per session; if dispatch is swallowed, check whether an a11y/semantics toggle exists for that build before assuming a UI bug.)
- Routing still works through URL (`/books`, `/plugins/catalog?plugin=<name>`, `/uploads`, …) — navigate by URL rather than clicking sidebar entries when possible.
- Console diagnostics: `list_console_messages`. A font warning ("Could not find a set of Noto fonts…") and one "Deprecated feature used" issue are expected noise in current release builds; actual regressions surface as uncaught exceptions or failed fetches.

## Seeding auth for automation

Web `shared_preferences` stores string values **JSON-encoded** — the localStorage value includes surrounding quotes. A raw (unquoted) token leaves the app stuck on `/connect` with an empty page; this was confirmed both ways.

```js
// all four keys JSON.stringify'd
localStorage.setItem('flutter.shelfd_server_url', JSON.stringify('https://shelfd.thebenforce.com'));
localStorage.setItem('flutter.shelfd_saved_username', JSON.stringify('admin'));
localStorage.setItem('flutter.shelfd_auth_token', JSON.stringify('<JWT or API token>'));
// then reload the page
```

Key names (from `apps/app/lib/data/storage/app_storage.dart`, `AppStorage`): `shelfd_server_url`, `shelfd_saved_username`, `shelfd_auth_token`, `shelfd_auth_token_id` — each stored under the `flutter.` prefix on web.

Session restore (`AuthSessionNotifier.restoreSession` in `apps/app/lib/state/session_controller.dart`) requires both a saved server URL and token, then calls `getMe()`; any non-401 network failure still counts as authenticated, so a wrong/broken server URL can look "logged in" while every data call fails — check stored `flutter.shelfd_server_url` first when auth mysteriously degrades.

## Quick ground-truth cross-check

When a UI state looks wrong, compare against the API before suspecting rendering:
`curl -sS -H "Authorization: Bearer <token>" https://shelfd.thebenforce.com/api/v1/jobs` (or the matching resource endpoint). If the API has it and the UI doesn't, the bug is client-side (state provider/SSE/rendering), not server-side.
