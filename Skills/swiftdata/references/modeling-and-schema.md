# Modeling and Schema

## Core Rules

- Annotate persistable classes with `@Model`.
- Treat model code as the schema source of truth.
- Expect noncomputed stored properties to persist by default when types are supported.
- Use primitive types and `Codable` value types for persisted attributes.
- Remember computed properties are effectively transient.

## Attribute Design

Use `@Attribute(...)` to override default behavior when needed:

- `.unique`: enforce uniqueness for a single attribute.
- `.preserveValueOnDeletion`: keep selected values in history tombstones after delete.
- `.spotlight`, `.allowsCloudEncryption`, `.externalStorage`: use only when product requirements justify them.
- `originalName`: map renamed properties for migration continuity.
- `hashModifier`: advanced schema hashing override for migration scenarios.

Prefer explicit annotations only where behavior differs from defaults.

For a new attribute that holds a `UInt32` value, prefer `Int64` and convert it where the record is read and written. A `UInt32` attribute works (macOS 27.3), but large values are stored as negative numbers, which misleads when you inspect the store with `sqlite3`. Leave an existing `UInt32` attribute as it is, since changing its type is a migration.

## Unique and Index Macros (iOS 18+)

For iOS 18+ targets, prefer freestanding macros at model scope:

- `#Unique<Model>([\.id], [\.name, \.date])` for single or compound uniqueness constraints.
- `#Index<Model>([\.date], [\.status, \.date])` for query-oriented binary indexes.
- `#Index<Model>(...)` with typed index variants for advanced indexing modes.

Notes:

- `#Unique` supports to-one relationship attributes, not arrays of related models.
- A collision on `#Unique` or `@Attribute(.unique)` is an upsert: the later insert replaces the stored row's values, including a declared `id` attribute, and clears those it leaves nil. When the first row must survive, such as when two processes can insert the same object, serialize the fetch, insert and save across them instead.
- A store that already holds duplicates fails to open once a uniqueness constraint covers them. Remove the duplicates in the `willMigrate` closure of a custom migration stage.
- Keep index definitions aligned with real query predicates and sort keys.

## Relationships as Schema

- Use `@Relationship(...)` when data is dynamic and belongs to another model.
- Use enums (`Codable`) when related data is static and app-defined.
- Set `inverse` explicitly when clarity matters.
- Treat delete rules as domain rules, not implementation details.
- When a child must have a parent, throw if the parent isn't found instead of saving the child with a nil relationship, which SwiftData accepts.
- Rows with a nil parent can also come from two processes saving to one store at the same time, or from a parent deleted under `.nullify`. A fetch that matches the parent by an attribute, such as its ID, skips them, so `sqlite3` can count more rows than the app lists. Find them with a predicate that compares the relationship to nil, or in `sqlite3` by an empty foreign-key column (`Z<NAME>`), before you treat the extra rows as duplicates.

## Transient Data

Use `@Transient` for runtime-only state that must not be stored.

- For nonoptional transient properties, provide a default value.
- Keep network/loading/UI flags transient.

## Schema Availability and Planning

- Base SwiftData model macros are available from iOS 17.
- `#Unique` and `#Index` are available from iOS 18.
- Inheritance support appears in newer updates and examples (check deployment targets before adopting in shared code paths).

## Example Pattern

```swift
@Model
final class Trip {
    #Unique<Trip>([\.externalID])
    #Index<Trip>([\.startDate], [\.destination, \.startDate])

    @Attribute(.unique) var externalID: String
    var destination: String
    var startDate: Date

    @Relationship(deleteRule: .cascade, inverse: \Activity.trip)
    var activities: [Activity] = []

    @Transient var isExpanded = false
}
```

## Primary Documentation

- https://developer.apple.com/documentation/swiftdata/model()
- https://developer.apple.com/documentation/swiftdata/attribute(_:originalname:hashmodifier:)
- https://developer.apple.com/documentation/swiftdata/unique(_:)
- https://developer.apple.com/documentation/swiftdata/index(_:)-74ia2
- https://developer.apple.com/documentation/swiftdata/index(_:)-7d4z0
- https://developer.apple.com/documentation/swiftdata/transient()
