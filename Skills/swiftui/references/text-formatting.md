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

### Duration Formatting

```swift
Text(Duration.seconds(7250), format: .units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
// Output: "2 hr" in en_US, "2 hrs" in en_GB
```

The plural of an abbreviated unit depends on the locale, even among English ones, so a test that runs in the current locale compares only the start, such as with `hasPrefix("2 hr")`. The `.wide` width gives "2 hours" in all of them.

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

### Finding Every Match in Long or Untrusted Text

Measured on macOS 27.0.1 with Foundation probes on 2026-10-08. Measure again before you rely on a number.

- To step through the matches, call `range(of:options:range:locale:)` with `[.caseInsensitive, .diacriticInsensitive]` and `.current`. It gives the same results as `localizedStandardContains()`. `localizedStandardRange(of:)` takes no range to continue from, so a loop over it copies the rest of the text at every match (0.90 s against 0.015 s for 12,000 matches in 134,000 characters).
- Limit the size of a single character: before searching, replace each `Character` over 64 code points with a single stand-in such as U+FFFC. The search with a locale is quadratic over one `Character` made of thousands of code points: 0.8 s at 20,000 combining accents. With that limit it stayed at about 0.01 s per 200 KB.
- Dropping the locale is no way around that. It is quadratic on other input (marks of different combining classes in turn, `NSString`-backed strings), and it doesn't find a keyword that ends inside a character, such as "राम" in "रामायण".
- Treat a keyword that contains NUL or consists only of combining marks as not found, without searching. NUL, or marks from mixed scripts, can make the search return a range past the end, which traps on conversion to `Range<String.Index>`. `localizedStandardContains()` traps on the same input. Other marks alone can return an empty range, which keeps a loop from advancing.
- The locale search folds digits ("2" finds "m²") only in texts of up to 64 UTF-16 units.
- A match can begin or end inside a `Character`. To widen it, walk one index forward over character boundaries, carrying it on from match to match instead of starting over for each. `rangeOfComposedCharacterSequences(for:)` rereads a run of flags from its start at every match, and it doesn't treat CR LF as one sequence.

### Comparing Long or Untrusted Text

- Check a text from outside against a length limit in `utf8.count` before the first comparison. Hashing it (a dictionary key, a set member), composing it (NFC), and comparing one of its `Character`s (`hasSuffix`, `contains`, `firstIndex(of:)`, `split`) take time that grows with the square of a run of combining marks: 1 s to hash 40,000 marks, 8 s for `hasSuffix(".")` on 100,000 (Swift 6.4, 2027-01-01). A lookup in a list of allowed names is such a comparison too.
- Look for an ASCII separator in `unicodeScalars`, which takes linear time. It also finds a separator that a combining mark follows, which a search by `Character` misses.
- To refuse a text before composing it, allow four times the final limit. Composing shortens UTF-8 at most 3.5 times (U+1FBE U+0308 U+0301 to U+0390).
- In a test, repeat the pair U+0301 U+0323, whose marks composing has to reorder, and place the run at the end of each part as well as inside it. A domain of marks followed by `.com` hid the slow `hasSuffix(".")`.

### Reading a Link's Text

- Parse a typed link from its text, or encode its raw characters before `URL(string:)`. With raw non-ASCII characters and `%` escapes in one string, `URL(string:)` encodes the escapes again: `café%0Aa` became `caf%C3%A9%250Aa` (macOS 27, 2026-12-31). The URLs that `NSDataDetector` and the HTML import make keep the escapes as they were.
- `NSDataDetector` marked no link longer than about 30,000 characters (macOS 27, 2027-01-01). A link another app hands over has no such limit: 600 KB arrived whole.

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

### Attribute Ranges

`AttributedString` applies attributes per code point, so a range that covers part of a character colors part of it. Reading the run back through `.characters` shows the whole character and hides that, so compare through `.unicodeScalars` in tests. Indices taken before a `mergeAttributes` are not valid afterwards. Convert each `Range<String.Index>` with `Range(_:in:)` against the current value.

### Importing HTML

`AttributedString` has no HTML initializer. On the main thread, import with `NSAttributedString(data:options:documentAttributes:)` and the options `.documentType: NSAttributedString.DocumentType.html` and `.characterEncoding: String.Encoding.utf8.rawValue`, then convert. Without the encoding, UTF-8 text beyond ASCII comes out garbled. Apple documents that a call from a background thread times out. Import each string once and keep the result, never in `body`: the first import in a process took 0.6 s, and later ones about 17 ms each for a single line (2026-12-27). Observed on macOS 27.3:

- A bare newline in prose becomes a space, and `<br>` becomes a newline, also inside `<pre>`.
- `<code>` and `<pre><code>` both come out as a Courier run with the `.monoSpace` symbolic trait, and nothing else marks code. Text whose `font-family` is monospaced has that trait too, so trust it only where the markup contains `<code`.
- A `<pre>` run includes the line breaks around it, and inline code directly beside it joins the same run. Detect a code block by whole lines, not by runs.
- Emoji and CJK characters inside code stay in the Courier run, since font fallback happens when the text is drawn.

The import runs in a helper process, so in a sandboxed shell it fails with Cocoa error 4099 ("Sandbox restriction"). Run such probes and tests outside that sandbox.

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

### Finding a Run's Place in a Text

To lay something over part of a `Text`, such as its links, mark that part with a `TextAttribute` and read the marked runs from the `Text.LayoutKey` preference (`run[Mark.self] != nil`, then `typographicBounds`). An `AttributedString` cannot carry the attribute, so build the text from one `Text` for each piece and call `customAttribute(_:)` on the marked ones.

- Join the pieces two at a time, halving the list: `Text("\(left)\(right)")`. A single string with hundreds of pieces draws nothing. The only sign is "Failed to format string" in the log. Joined in halves, thousands draw exactly as the one `Text` does.
- Do not match `Text.Layout.CharacterIndex` to offsets in the source string. The documentation rules it out, and the indices restart in each paragraph. They get out of step after a paragraph that starts with U+2028.
- SwiftUI hands out the preference again on each step of a scroll, about 5 ms for a text of 1,000 lines. Read it only for a view that needs it.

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
