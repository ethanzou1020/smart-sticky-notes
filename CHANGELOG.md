# Changelog

## 0.2.5 — 2026-12-30

- Fixed inline `@AI` rejecting valid function formulas with spaceless arguments, such as `sum(12000,345,678,901,23,456)`, because the numeric checker mistook argument commas for thousands-grouping separators.
- Grouping separators are now recognized only when the whole comma-separated digit run has grouped-number shape; ordinary function arguments keep their commas. The AI prompt also asks for `sum(a, b, c)` style spacing.
- Inline calculations now preserve leading function calls, grouping parentheses, decimals and unary signs before the first digit, so a validated AI formula like `sum(...) =` can render its local result instead of losing its prefix.
- Added regressions for the reported note shape, all-three-digit leading arguments, invented arguments, unary negatives, leading parentheses and direct inline `sum(...)`. Automated checks: 34 suites / 327 checks; runtime self-test: 25.

## 0.2.4 — 2026-12-30

- Line-end calculation results are now live reference sources with stable calculation-anchor UUIDs. Drag a result chip to the same or another note; downstream references and calculations stay reactive, including chained calculations.
- Result references are persisted, safe against self-insertion into their own source line, propagate source edits, survive delete/undo, and report broken or cyclic dependencies instead of stale values.
- Schema 2 existing calculation lines receive stable anchors on migration; state schema moves to 4 with backward-compatible decoding.
- Notes are no longer always-on-top by default. Each note has an independent persisted pin button (normal vs. floating window level); minimum size stays 320×180.
- Added regression coverage for result-as-reference propagation/cycles/persistence/undo, same-note chained calculations, pin persistence, schema migration, and drag payload round-trips. Automated checks now 34 suites / 321 checks; runtime self-test 25 checks. Refreshed UI snapshots with a reference-demo note.

## 0.2.3 — 2026-12-30

- `@AI` / `#AI` is now dual-mode: calculation requests return a validated formula evaluated locally; open-ended evaluation/advice requests return a short AI-written answer below the prompt (`AI：...`).
- Real external AI smoke-tested for both modes (one prompt produced a cautious valuation answer; another produced `6000+4000+3000 =` and local result `13000`).
- Added inline AI response validation and mock Chat Completions coverage for both modes.
- Refreshed release package (Apple Silicon + Intel universal binary), install guide, FAQ.

## 0.2.2 — 2026-12-29

- Notes now compute arithmetic directly at line end (`=`) without opening any panel.
- Immediate calculation supports ordinary numbers, full-width operators, thousands separators, unit conversions, and live inline references as operands.
- Results are derived, read-only overlays; broken references do not show stale results.
- Added `@AI` / `#AI` command for calculation requests: model returns formula only; local validation and local evaluation; command replaced by formula.
- Renamed the old formula drawer to “高级” and added syntax hints to the footer.

## 0.2.1 — 2026-12-29

- Fixed Keychain update failure `-25299` by updating items in place and storing new keys in a separate `ai.apiKey.v2` account.
- Legacy guarded Keychain items are left untouched and can be ignored safely.
- Added guidance for legacy misconfiguration (`chat.deepseek.com` web URL / display model name) and preserves existing keys.

## 0.2.0 — 2026-12-29

- Major UX correction: free-form paper note replaces formula-first calculator UI.
- Implemented AppKit `NSTextView` editor with inline number detection, draggable numeric tokens, live inline references, anchor reconciliation, and local persistence.
- Added guided AI settings with DeepSeek/OpenAI presets.
- Moved legacy formula rows, Excel aggregation, and old AI sparkles into a collapsed “高级” drawer.
- Added schema 1 → 2 migration, expanded automated checks for free-form text, anchors and live references, and updated UI snapshots and self-test.

## 0.1.0 — 2026-12-29

- First internal prototype: native macOS menu-bar floating notes, formula engine via JavaScriptCore/mathjs, line-level `$n` references, clipboard TSV, CoreXLSX file binding, live Excel AppleScript reader, OpenAI-compatible AI formula translation, Keychain settings.
- Initial automated checker had 23 suites / 176 checks and passed real UI acceptance for formula/Excel basics; architecture and acceptance docs written.
