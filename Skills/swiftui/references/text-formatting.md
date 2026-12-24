# SwiftUI Text Formatting Reference

## Modern Text Formatting

**Never use C-style `String(format:)` with Text. Always use format parameters.**

## Number Formatting

### Basic Number Formatting

```swift
let value = 42.12345

// Modern (Correct)
Text(value, format: .number.precision(.fractionLength(2)))
// Output: "42.12"

Text(abs(value), format: .number.precision(.fractionLength(2)))
// Output: "42.12" (absolute value)

// Legacy (Avoid)
Text(String(format: "%.2f", abs(value)))
```

### Integer Formatting

```swift
let count = 1234567

// With grouping separator
Text(count, format: .number)
// Output: "1,234,567" (locale-dependent)

// Without grouping
Text(count, format: .number.grouping(.never))
// Output: "1234567"
```

### Decimal Precision

```swift
let price = 19.99

// Fixed decimal places
Text(price, format: .number.precision(.fractionLength(2)))
// Output: "19.99"

// Significant digits
Text(price, format: .number.precision(.significantDigits(3)))
// Output: "20.0"

// Integer-only
Text(price, format: .number.precision(.integerLength(1...)))
// Output: "19"
```

## Currency Formatting

```swift
let price = 19.99

// Correct - with currency code
Text(price, format: .currency(code: "USD"))
// Output: "$19.99"

// With locale
Text(price, format: .currency(code: "EUR").locale(Locale(identifier: "de_DE")))
// Output: "19,99 €"

// Avoid - manual formatting
Text(String(format: "$%.2f", price))
```

## Percentage Formatting

```swift
let percentage = 0.856

// Correct - with precision
Text(percentage, format: .percent.precision(.fractionLength(1)))
// Output: "85.6%"

// Without decimal places
Text(percentage, format: .percent.precision(.fractionLength(0)))
// Output: "86%"

// Avoid - manual calculation
Text(String(format: "%.1f%%", percentage * 100))
```

## Date and Time Formatting

### Date Formatting

```swift
let date = Date()

// Date only
Text(date, format: .dateTime.day().month().year())
// Output: "Jan 23, 2026"

// Full date
Text(date, format: .dateTime.day().month(.wide).year())
// Output: "January 23, 2026"

// Short date
Text(date, style: .date)
// Output: "1/23/26"
```

### Time Formatting

```swift
let date = Date()

// Time only
Text(date, format: .dateTime.hour().minute())
// Output: "2:30 PM"

// With seconds
Text(date, format: .dateTime.hour().minute().second())
// Output: "2:30:45 PM"

// 24-hour format
Text(date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
// Output: "14:30"
```

### Relative Date Formatting

```swift
let futureDate = Date().addingTimeInterval(3600)

// Relative formatting
Text(futureDate, style: .relative)
// Output: "in 1 hour"

Text(futureDate, style: .timer)
// Output: "59:59" (counts down)
```

## String Searching and Comparison

### Localized String Comparison

**Use `localizedStandardContains()` for user-input filtering, not `contains()`.**

```swift
let searchText = "café"
let items = ["Café Latte", "Coffee", "Tea"]

// Correct - handles diacritics and case
let filtered = items.filter { $0.localizedStandardContains(searchText) }
// Matches "Café Latte"

// Wrong - exact match only
let filtered = items.filter { $0.contains(searchText) }
// Might not match "Café Latte" depending on normalization
```

**Why**: `localizedStandardContains()` handles case-insensitive, diacritic-insensitive matching appropriate for user-facing search.

### Case-Insensitive Comparison

```swift
let text = "Hello World"
let search = "hello"

// Correct - case-insensitive
if text.localizedCaseInsensitiveContains(search) {
    // Match found
}

// Also correct - for exact comparison
if text.lowercased() == search.lowercased() {
    // Equal
}
```

### Localized Sorting

```swift
let names = ["Zoë", "Zara", "Åsa"]

// Correct - locale-aware sorting
let sorted = names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
// Output: ["Åsa", "Zara", "Zoë"]

// Wrong - byte-wise sorting
let sorted = names.sorted()
// Output may not be correct for all locales
```

## Attributed Strings

### Basic Attributed Text

```swift
// Using Text interpolation
let hello = Text("Hello ").foregroundStyle(.primary)
let world = Text("World").foregroundStyle(.blue).bold()
Text("\(hello)\(world)")

// Using AttributedString
var attributedString = AttributedString("Hello World")
attributedString.foregroundColor = .primary
if let range = attributedString.range(of: "World") {
    attributedString[range].foregroundColor = .blue
    attributedString[range].font = .body.bold()
}
Text(attributedString)
```

### Markdown in Text

```swift
// Simple markdown
Text("This is **bold** and this is *italic*")

// With links
Text("Visit [Apple](https://apple.com) for more info")

// Multiline markdown
Text("""
# Title
This is a paragraph with **bold** text.
- Item 1
- Item 2
""")
```

## Truncation

### Keeping a File Extension Visible

`.truncationMode(.middle)` keeps about as much text after the cut as before it, so it cuts into a long extension: at 80 pt a name ending in `.numbers` ends in "…mbers". To keep the extension whole, draw it as a `Text` of its own with a higher `layoutPriority`. Where not even the extension fits, it is cut off rather than overflowing.

```swift
// fileExtension includes its dot (".numbers") and is empty for a name without one. pathExtension leaves the dot out.
HStack(spacing: 0) {
    Text(stem)
        .truncationMode(.middle)
    Text(fileExtension)
        .layoutPriority(1)
}
.lineLimit(1)
.help(fileName)
.accessibilityElement(children: .ignore)
.accessibilityLabel(fileName)
.accessibilityHint(Text(verbatim: "")) // help sets the hint too, so VoiceOver would read the name twice
```

`singleLine()` covers one `Text`, not this pair, so the stack carries the tooltip itself and shows it even while the name fits. To show it only while the name is cut off, choose between two copies with `ViewThatFits`, as `Text+SingleLine.swift` does.

## Text Measurement

### Measuring Text Height

```swift
// Wrong (Legacy) - GeometryReader trick
struct MeasuredText: View {
    let text: String
    @State private var textHeight: CGFloat = 0
    
    var body: some View {
        Text(text)
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear {
                            textWidth = geometry.size.height
                        }
                }
            }
    }
}

// Modern (correct)
struct MeasuredText: View {
    let text: String
    @State private var textHeight: CGFloat = 0
    
    var body: some View {
        Text(text)
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.height
            } action: { newValue in
                textHeight = newValue
            }
    }
}
```

### Probing Text Layout Off-Screen

Settle a `Text` layout question with a throwaway `swift` script before building it into the app: render the view with `ImageRenderer` (scale 2, `.frame(width:)` plus `.fixedSize(horizontal: false, vertical: true)`) and compare `nsImage?.size.height` (points; the `cgImage` size is in pixels). In a sandboxed shell, run it from a scratch directory as `swift -module-cache-path "$PWD/mc" probe.swift`.

- **Does a trailing element fit beside the last line?** Render the text, then the same text followed by a clear reserve as wide as the element, built from visible glyphs such as the element's own text (`Text(...).foregroundStyle(.clear)` concatenated); trailing spaces hang past the line edge and always "fit". When the text alone takes two lines and its last two words fit on one line together, join those two with a no-break space in the render that has the reserve, and only there. `Text` avoids leaving the last word of a two-line paragraph alone on its line, but with the reserve after it, it does not, so without the join both can have equal heights while the element lies over the last word. Leave a longer text unjoined: seen on macOS 27.3, `Text` does leave its last word alone, and the join then reports that a fitting element does not fit. Equal heights then mean the element fits.
- **Where do the lines end?** A `TextRenderer` receives `Text.Layout`; each line's `typographicBounds` gives its extent. `draw` runs only when the text renders, never during `sizeThatFits`, so a measuring pass cannot read it. `layout-best-practices.md` covers the other route, `Text.LayoutKey`, and why `singleLine()` does not use it.
- **Why does a long word break with a hyphen?** On macOS, `Text` hyphenates a long unbroken word mid-word, and no modifier turns that off. For a long token such as a URL or an address, inserting U+200B between its `Character`s (grapheme clusters, so emoji and combining sequences stay whole) breaks it at a character boundary without a hyphen. Use it only on text that is not selectable, since the characters reach the pasteboard.

### Rendering App Views to Images

A standalone script cannot reach a package's internal views. To render the app's own views, such as to preview a change as images while the Lume VM is busy, put a temporary Swift Testing file in `Tests/DuckoUITests` that `@testable import`s `DuckoUI`, marks the test `@MainActor`, and builds the view from the existing fixtures, such as `ChatWindowFixture`. Render it with `ImageRenderer` to PNGs in a scratch folder, once per color scheme via `.environment(\.colorScheme, …)`, over an explicit `.background(Color(nsColor: .windowBackgroundColor))`, since the renderer draws no window background. Delete the file before staging.

Render SwiftUI leaf views, such as a row or a bubble, not a window. `ImageRenderer` draws AppKit-backed views (`NSViewRepresentable`, the transcript and contact tables, text fields) and layer-composited controls as placeholders.

Check what a view shows in its first frame, such as a placeholder before its image, in a screen recording of the app in the Lume VM (see `screencapture -v` in the `/lume-vm` skill's Pitfalls). `ImageRenderer` and a hosted view both run the view's `.task` up to its first suspension before they draw. When the task sets the image without suspending, a unit test never sees the placeholder and passes even if the app flashes it.

Compare two rendered pictures with a tolerance of a step or two out of 255 per channel, never byte by byte: the first drawings of a text at a size in a process differ by one step from later ones, so an exact comparison fails at random in a fresh process. `picture(of:)` in `Tests/DuckoUITests/RenderedView.swift` returns a `Picture` that compares this way. For a view that needs its tasks to finish, `showInWindow(_:size:)` there hosts it in a window that is never on screen. Call `layoutSubtreeIfNeeded()` on the content view before each `cacheDisplay(in:to:)` while polling, or an update can stay undrawn.

## Summary Checklist

- [ ] Use `.format` parameters with Text instead of `String(format:)`
- [ ] Use `.currency(code:)` for currency formatting
- [ ] Use `.percent` for percentage formatting
- [ ] Use `.dateTime` for date/time formatting
- [ ] Use `localizedStandardContains()` for user-input search
- [ ] Use `localizedStandardCompare()` for locale-aware sorting
- [ ] Use Text interpolation or AttributedString for styled text
- [ ] Use markdown syntax for simple text formatting
- [ ] All formatting respects user's locale and preferences

**Why**: Modern format parameters are type-safe, localization-aware, and integrate better with SwiftUI's text rendering.
