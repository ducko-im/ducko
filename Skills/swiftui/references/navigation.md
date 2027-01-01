# Navigation and presentation

- Use `NavigationStack` or `NavigationSplitView` as appropriate; flag all use of the deprecated `NavigationView`.
- Strongly prefer to use `navigationDestination(for:)` to specify destinations; flag all use of the old `NavigationLink(destination:)` pattern where it should be replaced.
- Never mix `navigationDestination(for:)` and `NavigationLink(destination:)` in the same navigation hierarchy; it causes significant problems.
- Register `navigationDestination(for:)` once per data type within each navigation stack; flag competing registrations in the same stack. Independent stacks, including those in separate tabs, can each register the same type.


## Alerts, confirmation dialogs, and sheets

- Always attach `confirmationDialog()` to the user interface that triggers the dialog. This allows Liquid Glass animations to move from the correct source.
- If an alert has only a single “OK” button that does nothing but dismiss the alert, it can be omitted entirely: `.alert("Dismiss Me", isPresented: $isShowingAlert) { }`.
- On macOS, give a lone OK button that you do write no role. With `role: .cancel`, Escape and a click closed the alert, but Return did nothing. Without a role, Return and Space closed it, but Escape did not (macOS 27.0.1, 2026-12-28).
- An open alert keeps its text when the state behind it changes, so a message that arrives meanwhile is never shown. Queue it, and present it in a new main-actor task after the dismissal, as `TranscriptAttachments.dismissSaveError()` does. The second alert then appeared within a quarter of a second (macOS 27.0.1, 2026-12-28).
- When a main-actor task has to show an `NSAlert`, call `runModal()` from `RunLoop.main.perform { MainActor.assumeIsolated { … } }`, as `XMPPLinkAlert.show()` does. Called in the task itself, it kept every other main-actor task from running until the alert closed (probe, macOS 27, 2026-12-31).
- If a sheet is designed to present an optional piece of data, prefer `sheet(item:)` over `sheet(isPresented:)` so the optional is safely unwrapped.
- When using `sheet(item:)` with a view that accepts the item as its only initializer parameter, prefer `sheet(item: $someItem, content: SomeView.init)` over `sheet(item: $someItem) { someItem in SomeView(item: someItem) }`.
