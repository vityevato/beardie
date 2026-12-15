# Beardie — agent notes

## Language

- Swift is the default language for all new code and for any code we need to change. Write new types, helpers, UI, services, and tests in Swift whenever the platform and existing architecture allow it.
- If a task requires modifying an existing Objective-C implementation, migrate that implementation to Swift as part of the task instead of adding another Objective-C patch. Keep the Objective-C-facing API stable with `@objc`, `@objc(...)`, bridging headers, or a thin compatibility wrapper, and update call sites in the same change.
- Objective-C is still allowed where it is genuinely required:
  - integrating with an existing Objective-C-only API or an XPC boundary;
  - a dependency or API is Objective-C-only;
  - a C/Objective-C ABI or runtime constraint makes Swift impractical.
  In those cases keep the Objective-C surface as thin as possible and put new logic in Swift.
- Scope migrations to the file(s) the task actually changes. Do not mechanically rewrite unrelated Objective-C files just for style.
- A migration must preserve behavior and the existing public/Objective-C API. For large or risky files, do a behavior-preserving Swift migration first, then make the functional change as a separate step.
- Swift code exposed to Objective-C must use `@objc` / bridging headers and preserve existing behavior.

## Documentation and comments

- All documentation in the repository must be written in English: Markdown
  files, docs, READMEs, and other project documentation.
- All source-code comments must be written in English, including file headers,
  inline comments, and documentation comments.
- Do not add Russian or other non-English prose to documentation or source
  comments, even when the conversation is in another language.

## Naming

- New Swift files and types do not need the `BS` prefix. Swift types are scoped by the module/target, and the project context is already clear.
- Use a clear, descriptive name; adding `BS` to new Swift code is optional and should not be mechanical.
- Keep existing Objective-C `BS`-prefixed names for compatibility. Do not rename existing types just to remove the prefix.
- When a new Swift type is used from Objective-C or a XIB and the runtime name matters, choose the name explicitly with `@objc(...)`.

## Project notes

- Main project: `Beardie.xcodeproj`; use `-project Beardie.xcodeproj` in `xcodebuild` commands. Dependencies are managed by Swift Package Manager.
- Minimum macOS version: 27.0. Do not add compatibility fallbacks for macOS 13–26.
- Dependencies are managed by Swift Package Manager. Pin versions and commit `Package.resolved`.
- Do not update dependencies unless the task explicitly asks for it.
- Do not commit or push without explicit user approval.

## Documentation map

Start with [docs/developer-architecture.md](docs/developer-architecture.md) to find targets, directories, key classes and dependency rules. Use this table to reach the right detailed document by task meaning.

| Document | Read when | Update when |
|---|---|---|
| [docs/developer-architecture.md](docs/developer-architecture.md) | You need to find a target, source directory, key class or dependency | Targets, directories, key classes, flows or dependency rules change |
| [docs/release.md](docs/release.md) | Release build, Developer ID signing, verification, notarization, Sparkle signing or publish artifacts | Signing, bundle IDs, release script, verification, notarization or publish steps change |
| [Scripts/README.md](Scripts/README.md) | Need to run or change a script under `Scripts/` | Script arguments, modes, environment variables, outputs or workflows change |
| [docs/nowplaying-target-resolver.md](docs/nowplaying-target-resolver.md) | Player selection, command routing, browser/native/Sonos player behavior | Selection, `CommandRouter`, source composition or Sonos discovery changes |
| [docs/nowplaying-browser-bridge.md](docs/nowplaying-browser-bridge.md) | Browser bridge messages, Chrome/Safari extension lifecycle | Wire protocol, extension behavior or bridge state changes |
| [docs/nowplaying-mediaremote-adapter.md](docs/nowplaying-mediaremote-adapter.md) | MediaRemote adapter, snapshot API, health gate | Adapter, XPC Now Playing API or health behavior changes |
| [docs/nowplaying-controller-xpc.md](docs/nowplaying-controller-xpc.md) | XPC controller files, connections and lifecycle | Controller structure or lifecycle changes |
| [docs/nowplaying-election-watchdog.md](docs/nowplaying-election-watchdog.md) | Election override transactions, targeted commands and recovery | Election, health or recovery behavior changes |
| [docs/adapter-application-activation.md](docs/adapter-application-activation.md) | Raise/Hide, application activation, adding an adapter | `TabAdapter`, `runningSBApplication` or activation rules change |
| [.agents/skills/beardie-ui-testing/SKILL.md](.agents/skills/beardie-ui-testing/SKILL.md) | UI capture, Preferences screenshots, UI tests | UI harness, panes, identifiers or commands change |
| [.agents/skills/beardie-safari-extension-testing/SKILL.md](.agents/skills/beardie-safari-extension-testing/SKILL.md) | Safari Web Extension E2E | Safari permission flow or E2E steps change |
| [README.md](README.md) | User-visible features, install and build requirements | User-visible behavior, requirements, supported players or build steps change |

## Documentation maintenance

- Treat every source change as a documentation change until proven otherwise. Before editing, identify the affected documents from the map and read them.
- Update dependent documentation in the same iteration as the source change. Do not leave behavior described only in the old place.
- After the change, check `README.md` and `AGENTS.md` for contradictions: features, defaults, supported players, build/test commands, target names, paths, test counts, links and disabled/legacy behavior.
- If no documentation needs an edit, state that explicitly in the final report and explain why.
- When adding a document, add it to the map and link it from `README.md` or `AGENTS.md` as appropriate.
- Run `Scripts/check-docs.sh` (document links, required docs and target names) before finishing documentation-affecting changes; semantic consistency remains a manual review.

## UI feedback and UI tests

- UI tests live in `BeardieUITests` and run through the `BeardieUITests` scheme.
- Load `.agents/skills/beardie-ui-testing/SKILL.md` before writing or running UI tests **and whenever a task needs to know what the app displays**: which Preferences pane is open, which rows, labels or controls are visible, whether a control is clipped, or where focus is.
- For UI-state questions, use the UI capture harness and read the captured PNG plus the accessibility hierarchy. Do not use lldb, AppleScript/System Events, or log-only checks as a substitute for visual verification.
- Use logs, shell and lldb for non-visual state such as network access, XPC or MediaRemote. When a task changes or verifies UI, add a UI capture for the final visual confirmation.
- Run UI tests selectively with `-only-testing:`; they need an unlocked GUI session.
- UI tests are local only and must not be added to CI.
- For UI changes, capture `before`/`after` screenshots and compare them for layout, clipping and readability; pixel-perfect similarity is not required.
- Add stable accessibility identifiers for new UI and a capture test for every pane agents need to inspect.

## Build hygiene

- After a build or UI test, delete temporary DerivedData that is no longer
  needed. Keep `.tmp` only for artifacts that are actual evidence, such as
  screenshots, accessibility hierarchies or logs cited in the report.
- Keep one `DerivedData/Beardie-*` directory in Xcode's DerivedData location
  for the main checkout. Every worktree gets its own hash, so remove the
  worktree's DerivedData when the worktree is removed. Identify it by
  `info.plist :WorkspacePath`.
- Remove merged worktrees promptly. Prefer `git worktree remove`; use `--force`
  only when submodules block removal and the user approved it.
- Stale builds register duplicate Safari web extensions
  (`NowPlayingSafari.appex`). Before reporting or switching tasks, make sure no
  unused build copies remain.

## Safari web extension E2E

- The Safari extension cannot be tested like the Chrome one. Load
  `.agents/skills/beardie-safari-extension-testing/SKILL.md` before running a
  Safari Web Extension E2E test.
- Safari needs a session-scoped **Allow Unsigned Extensions** flag, and the
  extension must be enabled in Safari Settings. Ask the user to do both through
  a confirmation card and wait for their answer before continuing.
