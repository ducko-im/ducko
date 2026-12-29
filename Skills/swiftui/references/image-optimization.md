# SwiftUI Image Optimization Reference

## AsyncImage Best Practices

### Basic AsyncImage with Phase Handling

```swift
// Good - handles loading and error states
AsyncImage(url: imageURL) { phase in
    switch phase {
    case .empty:
        ProgressView()
    case .success(let image):
        image
            .resizable()
            .aspectRatio(contentMode: .fit)
    case .failure:
        Image(systemName: "photo")
            .foregroundStyle(.secondary)
    @unknown default:
        EmptyView()
    }
}
.frame(width: 200, height: 200)
```

### AsyncImage with Custom Placeholder

```swift
struct ImageView: View {
    let url: URL?
    
    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                ZStack {
                    Color.gray.opacity(0.2)
                    ProgressView()
                }
            case .success(let image):
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            case .failure:
                ZStack {
                    Color.gray.opacity(0.2)
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            @unknown default:
                EmptyView()
            }
        }
        .clipShape(.rect(cornerRadius: 12))
    }
}
```

### AsyncImage with Transition

```swift
AsyncImage(url: imageURL) { phase in
    switch phase {
    case .empty:
        ProgressView()
    case .success(let image):
        image
            .resizable()
            .aspectRatio(contentMode: .fit)
            .transition(.opacity)
    case .failure:
        Image(systemName: "photo")
    @unknown default:
        EmptyView()
    }
}
.animation(.easeInOut, value: imageURL)
```

## Image Decoding and Downsampling (Optional Optimization)

**When you encounter `UIImage(data:)` usage, consider suggesting image downsampling as a potential performance improvement**, especially for large images in lists or grids.

### Current Pattern That Could Be Optimized

```swift
// Current pattern - decodes full image on main thread
// Unsafe - force unwrap can crash if imageData is invalid
Image(uiImage: UIImage(data: imageData)!)
    .resizable()
    .aspectRatio(contentMode: .fit)
    .frame(width: 200, height: 200)
```

### Suggested Optimization Pattern

```swift
// Suggested optimization - decode and downsample off main thread
struct OptimizedImageView: View {
    let imageData: Data
    let targetSize: CGSize
    @State private var processedImage: UIImage?
    
    var body: some View {
        // A container, not a Group: a Group would attach .task to each branch and decode again on the flip.
        ZStack {
            if let processedImage {
                Image(uiImage: processedImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView()
            }
        }
        .task {
            processedImage = await decodeAndDownsample(imageData, targetSize: targetSize)
        }
    }
    
    private func decodeAndDownsample(_ data: Data, targetSize: CGSize) async -> UIImage? {
        await Task.detached {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: max(targetSize.width, targetSize.height),
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            
            return UIImage(cgImage: cgImage)
        }.value
    }
}

// Usage
OptimizedImageView(
    imageData: imageData,
    targetSize: CGSize(width: 200, height: 200)
)
```

### Reusable Image Downsampling Helper

```swift
actor ImageProcessor {
    func downsample(data: Data, to targetSize: CGSize) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        
        let maxDimension = max(targetSize.width, targetSize.height) * UIScreen.main.scale
        
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false
        ]
        
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        
        return UIImage(cgImage: cgImage)
    }
}

// Usage in view
struct ImageView: View {
    let imageData: Data
    let targetSize: CGSize
    @State private var image: UIImage?
    
    private let processor = ImageProcessor()
    
    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView()
            }
        }
        .task {
            image = await processor.downsample(data: imageData, to: targetSize)
        }
    }
}
```

### When to Suggest This Optimization

Mention this optimization when you see `UIImage(data:)` usage, particularly in:
- Scrollable content (List, ScrollView with LazyVStack/LazyHStack)
- Grid layouts with many images
- Image galleries or carousels
- Any scenario where large images are displayed at smaller sizes

**Don't automatically apply it**—present it as an optional improvement for performance-sensitive scenarios.

### Truncated Images Still Decode

ImageIO's status doesn't tell you that an image is cut off. For a PNG cut to 30–90 % of its bytes, `CGImageSourceGetStatus` and `CGImageSourceGetStatusAtIndex` return `.statusComplete`, and `CGImageSourceCreateImageAtIndex` returns an image (macOS 27, 2026-12-09). A cut JPEG behaves the same, while a cut GIF or TIFF gives nil (macOS 27.3, 2026-12-27). Reject what gives no image, but don't take an image as proof of a complete file. Compare the byte count with the expected length where that matters.

### Sizing Thumbnails and Reading Sizes

- `kCGImageSourceThumbnailMaxPixelSize` limits the longer side. That suits a picture shown whole. For one that fills and crops its frame, pass `longer side × max(frame width / width, frame height / height)` in pixels, rounded up, with the picture's upright width and height. Cap it, for example at 2048, since a very long picture would otherwise be decoded almost whole. A capped one looks softer. With 480 as the limit, a 1170×2532 screenshot comes out 221 pixels wide.
- For the size in points, read ImageIO's properties without decoding the picture: pixels × 72 / dpi for each side (`kCGImagePropertyDPIWidth` and `kCGImagePropertyDPIHeight`, 72 when missing), with the sides swapped for the orientations 5 to 8. This matched `NSImage(contentsOf:)?.size` for PNG, JPEG, HEIC, TIFF, GIF, BMP, and ICNS files, except for a turned JPEG whose sides differ in dpi (macOS 27.3, 2026-12-28).
- Never hand a picture from someone else to `NSImage(contentsOf:)` or `NSImage(data:)`, not even for its size. They also read SVG, which ImageIO has no type for. An SVG of a few hundred bytes can keep the main thread busy for minutes, with no way to stop it. The danger is the time alone: a drawn SVG loaded neither the web nor the file addresses it named. Asking ImageIO first is no protection, since one file can hold both a PICT and an SVG. ImageIO goes by the PICT, while AppKit goes by the SVG when the name ends in `.svg`. AppKit also takes an SVG named `.wmf`, `.emf`, or `.xbm`. In Ducko, read pictures with `PictureThumbnail` or `PictureDecoder`. A lint rule refuses those `NSImage` calls, and an SVG shows as a file.
- ImageIO itself can also be kept busy by a small file, with no way to stop it (macOS 27.3, 2026-12-28). It parses all metadata even when only the size or a thumbnail is asked for, in a time that grows at least with the square of its length: a PNG of 191 KB with compressed XMP took 3 seconds, and one of 988 KB over 200. For a TIFF it looks through all pages before the first, again with the square of their number: 80,000 tiny pages (9 MB) took 2 to 4 seconds. `PictureThumbnail` therefore does three things:
  - It passes `"kCGImageSourceSkipMetadata" as CFString: true`, a key ImageIO exports without documenting it and WebKit uses. It works in the options of `CGImageSourceCopyPropertiesAtIndex`, `CGImageSourceCreateThumbnailAtIndex`, and `CGImageSourceCreateImageAtIndex`, and does nothing for `CGImageSourceCreateWithData`. The orientation still comes through, while a HEIC loses its dpi, as does a JPEG that has it in its EXIF alone.
  - It cuts a TIFF to its first page by zeroing the offset of the next one, and an animated WebP to its first frame by ending the file after the first `ANMF` chunk. Without that, a thumbnail of a WebP of 80,000 tiny frames (4 MB) took 4 seconds, also with the square of their number.
  - For a file's size it reads the first 256 KB, which is enough for nearly every PNG, JPEG, HEIC, AVIF, JPEG 2000, and BMP. ImageIO finds no size in that part of a WebP, a PSD, a TIFF that ImageIO or ImageMagick wrote, a GIF whose first frame is larger, and a JPEG from FFmpeg. Of a TIFF, a WebP, and a JPEG, `PictureThumbnail` then reads up to 16 MB more. For a PNG or a GIF it takes the size from its fixed place in the header, since 16 MB of EXIF or of tiny frames took ImageIO 1 to 2 seconds. Any other file, such as a PSD, gets no size.
- What stays slow with all that: a GIF of a million frames takes about 2 seconds, and a PNG with 7 MB of EXIF 1 to 3. Only a process of its own could be stopped. Other tools lack these protections, so in a test don't open a crafted picture in Quick Look, and don't run `osascript -e 'clipboard info'` while one is on the clipboard. Quick Look's service stayed busy for almost two minutes, and `osascript` for more than five (macOS 27.0.1, 2026-12-28).
- Give every decode of someone else's picture a pixel limit from its header as well. A TIFF of 150 KB can declare 150,000 by 150,000 pixels, whose thumbnail took 4 to 10 seconds.

## Link Preview Pictures

`LPMetadataProvider`, measured on macOS 27.3 on 2026-12-22:

- **Memory:** by default it decodes the page's picture at full size in your process before the completion handler runs, whether or not you read `imageProvider`. A 1.5 MB PNG of 12000×12000 took 606 MB. A limit on the delivered data comes too late. With `shouldFetchSubresources = false` a fetch takes about 20 MB, but gives no picture and not its address either.
- **Timeout:** `timeout` holds only when the fetch starts on the main actor. With a picture that never arrived, a fetch started there took 30 seconds, and one started elsewhere 61.
- **Partial result:** at the timeout the handler gets an `LPErrorDomain` error with code 4 together with the metadata, title included. Use the metadata when it is there instead of throwing on any error. That needs the completion-handler form, since `try await startFetchingMetadata(for:)` throws and drops the metadata.
- **Delivered picture:** large 8-bit pictures arrive scaled to 1024 pixels, as PNG or JPEG. Small ones and float TIFFs arrive unchanged.

## SF Symbols

### Using SF Symbols

```swift
// Basic symbol
Image(systemName: "star.fill")
    .foregroundStyle(.yellow)

// With rendering mode
Image(systemName: "heart.fill")
    .symbolRenderingMode(.multicolor)

// With variable color
Image(systemName: "speaker.wave.3.fill")
    .symbolRenderingMode(.hierarchical)
    .foregroundStyle(.blue)

// Animated symbols (iOS 17+)
Image(systemName: "antenna.radiowaves.left.and.right")
    .symbolEffect(.variableColor)
```

### Switching State Symbols Without Moving the Layout

`circle.dashed`, `circle`, `checkmark.circle` and `checkmark.circle.fill` have the same width at one font size, on their own and inline in a `Text`. Before switching between other symbols in place, render each with `ImageRenderer` at that font and compare `nsImage?.size.width`.

### SF Symbol Variants

```swift
// Circle variant
Image(systemName: "star.circle.fill")

// Square variant
Image(systemName: "star.square.fill")

// With badge
Image(systemName: "folder.badge.plus")
```

## Image Rendering

### ImageRenderer for Snapshots

```swift
// Render SwiftUI view to UIImage
let renderer = ImageRenderer(content: myView)
renderer.scale = UIScreen.main.scale

if let uiImage = renderer.uiImage {
    // Use the image (save, share, etc.)
}

// Render to CGImage
if let cgImage = renderer.cgImage {
    // Use CGImage
}
```

### Rendering with Custom Size

```swift
let renderer = ImageRenderer(content: myView)
renderer.proposedSize = ProposedViewSize(width: 400, height: 300)

if let uiImage = renderer.uiImage {
    // Image rendered at 400x300 points
}
```

## Summary Checklist

- [ ] Use `AsyncImage` with proper phase handling
- [ ] Handle empty, success, and failure states
- [ ] Consider downsampling for `UIImage(data:)` in performance-sensitive scenarios
- [ ] Decode and downsample images off the main thread
- [ ] Use appropriate target sizes for downsampling
- [ ] Consider image caching for frequently accessed images
- [ ] Use SF Symbols with appropriate rendering modes
- [ ] Use `ImageRenderer` for rendering SwiftUI views to images

**Performance Note**: Image downsampling is an optional optimization. Only suggest it when you encounter `UIImage(data:)` usage in performance-sensitive contexts like scrollable lists or grids.
