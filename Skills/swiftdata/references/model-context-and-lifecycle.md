# ModelContext and Lifecycle

## Container Setup First

- Attach `.modelContainer(for: ...)` at app, scene, or top-level view.
- Or create `ModelContainer(...)` manually and inject it.
- If no container is attached, environment context is in-memory and schema-less:
  - inserts throw,
  - fetches return empty.

## Context Roles

- `container.mainContext` (or `@Environment(\.modelContext)`) is main-actor-bound and intended for UI-driven work.
- Custom `ModelContext(container)` is useful for controlled background or utility work.

## Autosave and Explicit Save

- `mainContext` is configured with autosave enabled by SwiftData.
- Manually created contexts are not implicitly configured the same way; set `autosaveEnabled` if needed.
- Use explicit `try context.save()` when operation boundaries must be deterministic.
- Use `transaction { ... }` for grouped mutations followed by save.
- When `save()` fails and the context lives on, call `context.rollback()` before rethrowing if a caller may retry. The unsaved inserts and changes otherwise stay in the context, and a later save can still write them. Later fetches return them too, because `FetchDescriptor.includePendingChanges` defaults to true, so a retry takes them for stored rows. `rollback()` discards every pending change in the context and empties the undo stack, so give such writes a context of their own rather than calling it on a `mainContext` that holds unrelated edits.
- Test a failed save against a real store: write the rows through a normal container, then open a second one on the same file with `ModelConfiguration(url: storeURL, allowsSave: false)`. Its saves throw and leave their changes pending, so the test can check that the rollback restored the rows. Test the callers' error handling with a test double of the app's persistence layer that throws.
- No safe way was found to force a `save()` that throws in a running app (tried 2026-12-15). An SQLite trigger that aborts the update makes Core Data trap instead of throwing, and locking the files with `chflags uchg` has no effect while the app holds them open.

## Insert, Update, Delete

- Insert only graph roots; SwiftData traverses related models automatically.
- Updates are tracked automatically for known models; no explicit update API.
- `delete(_:)` removes specific instances.
- `delete(model:where:includeSubclasses:)` can remove many models at once.
  - Warning: no predicate means deleting all models of that type.

## Undo and Notifications

- Enable undo with `.modelContainer(..., isUndoEnabled: true)`.
- Automatic undo/redo support applies to changes saved through `mainContext`.
- Observe `ModelContext.willSave` and `ModelContext.didSave` for lifecycle hooks.
- Always scope notification subscriptions to a specific context object.

## Selection and Identity

- Use `persistentModelID` for stable selection identity in UI.
- Clear selection before deleting the selected object to avoid stale references.

## Safe Operational Pattern

```swift
@Environment(\.modelContext) private var context

func removeExpiredTrips() {
    do {
        try context.delete(model: Trip.self, where: #Predicate { $0.endDate < .now })
        try context.save()
    } catch {
        // Report and recover.
    }
}
```

## Primary Documentation

- https://developer.apple.com/documentation/swiftdata/modelcontainer
- https://developer.apple.com/documentation/swiftdata/modelcontext
- https://developer.apple.com/documentation/swiftdata/modelcontext/autosaveenabled
- https://developer.apple.com/documentation/swiftdata/modelcontext/delete(model:where:includesubclasses:)
- https://developer.apple.com/documentation/swiftdata/deleting-persistent-data-from-your-app
- https://developer.apple.com/documentation/swiftdata/reverting-data-changes-using-the-undo-manager
