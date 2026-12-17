Review my current branch's changes against `main` for a native macOS 27 app
written in Swift. Do not edit files — report findings only.

## Ground rules
- Scope: only lines changed or added in this diff, plus the code they
  directly touch. Don't relitigate untouched code.
- Verify before you claim. Run `xcodebuild build` and the test target first
  and include the result. Every behavioral claim needs a `file:line` citation
  from the source — no inferences from a symbol's name.
- Skip anything CI already enforces (swift-format, SwiftLint, compiler
  warnings) and anything under `*.generated.swift`, `Pods/`, `DerivedData/`.

## What I want flagged
1. **Concurrency (Swift 6 strict checking)** — actor-isolation violations,
   non-`Sendable` types crossing `Task`/actor boundaries, `@MainActor` missing
   on UI-touching code, `Task { }` without cancellation or `[weak self]`,
   blocking I/O on the main actor, `DispatchQueue` calls mixed into async code.
2. **Memory and lifetime** — retain cycles in closures, delegates, timers,
   `NotificationCenter` observers, Combine subscriptions; `unowned` where
   `weak` is required; AppKit objects (`NSWindow`, `NSViewController`, timers)
   that outlive their owner.
3. **UI state (SwiftUI + AppKit)** — wrong property wrapper for the ownership
   (`@State` vs `@Binding` vs `@Observable`), unstable view identity in
   `ForEach`, expensive work inside `body`, missing `NSViewRepresentable`
   teardown in `dismantleNSView`, main-thread violations from AppKit callbacks.
4. **Error handling** — `try?`/`try!` swallowing failures, `fatalError` or
   force-unwrap reachable from user input, `catch` blocks that log and
   continue with invalid state, errors that should be surfaced in the UI.
5. **macOS platform correctness** — sandbox entitlements and security-scoped
   bookmarks still valid after the change, Keychain instead of
   `UserDefaults` for secrets, hardened-runtime assumptions, correct
   `Scene`/`Commands`/`Settings` wiring, file coordination for user documents,
   accessibility labels, right-to-left and localization strings.
6. **These are new in macOS 27 — treat as first-class.**
   - Any feature that could use the system's on-device model via the
     Foundation Models framework instead of a custom stack.
   - For your own models, Core AI's Swift API (memory, zero-copy paths,
     ahead-of-time compilation) instead of ad-hoc inference code.
   - New SwiftUI toolbar and document APIs where the diff hand-rolls them.
7. **Tests** — new logic without a Swift Testing (`@Test`/`#expect`) test,
   tests that assert nothing meaningful, tests that would flake under
   parallel execution.

## Severity
- 🔴 **Must fix** — wrong behavior, data loss, crash, privacy/security leak,
  concurrency race that will actually fire.
- 🟡 **Should fix** — real bug risk, resource leak, API misuse, missing test
  for non-trivial logic.
- 🔵 **Nit** — naming, structure, style. Cap at 5 per review.

## Output
One-line verdict first (ship / fix-then-ship / rework), then findings grouped
by severity. Each finding: `file:line` — what's wrong — why it matters — concrete
fix. End with a short list of things you checked and found clean, so I know
what wasn't covered.
