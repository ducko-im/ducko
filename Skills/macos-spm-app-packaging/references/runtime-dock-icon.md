# Runtime Dock icons

Swap the Dock icon while the app runs, such as one face per status, and keep it in the user's icon style (Default, Dark, Clear or Tinted). Behavior below was observed on macOS 27.0 and 27.3.

AppKit has no public API for alternate app icons. `NSImage(named:)` on an alternate `.icon` in the asset catalog loads, but always in the Default style.

## Use one helper app per icon

1. Compile each `.icon` alone with `actool`, passing its name as `--app-icon`. This needs an Xcode install, as `build_icon.sh` does. An app that commits the compiled catalogs needs it only when an icon changes.
2. Build a nested app per icon in `Contents/Helpers/<Name>.app`, with the compiled `Assets.car` in its `Contents/Resources`. In its Info.plist, set `CFBundleIconName` to the icon's name, `CFBundleExecutable`, a `CFBundleIdentifier` of its own, and `LSUIElement` to true. Declare no document types, which keeps it out of Open With.
3. Give it a stub executable built for the app's deployment target.
4. At runtime, pass the helper's path to `NSWorkspace.shared.icon(forFile:)`. The image is 32 points and HDR, so the Dock would show it blurred and AppKit would tone map it darker: draw it at 128 points with a 2x `.ctm` hint and give the result `CGImageCreateCopyWithContentHeadroom(0, …)`. Assign `nil` to `NSApp.applicationIconImage` first, then the image: in the Clear and Tinted styles the Dock restyles an image that replaces another one and washes it out. That reset can show the regular icon for a frame, so skip an image equal to the one shown. Assign `nil` alone to restore the regular icon.

Check that the helper exists first: `icon(forFile:)` returns a generic icon for a missing path.

| Helper | Icon it gets |
|---|---|
| `.app` with a runnable executable | The `.icon`, in the user's style |
| `.app` without an executable, or with one built for a newer macOS | The `.icon` under a prohibited sign |
| `.bundle` | The generic bundle icon |

Test helpers inside an app bundle. Loose copies in a user's home folder rendered as a generic document.

## Check the result

Compare each swapped icon with its neighbors in the Dock for sharpness and color, not only for the right picture: a blurred or darker icon still shows the right icon. Change the icon several times in a row in each icon style, since the Clear and Tinted wash-out appears only from the second change.

## Animate the icon

A short run of frames plays smoothly at about 25 frames a second, seen frame by frame in recordings of a VM's Dock. Draw each frame at 128 points and 2x like any other icon, and wait between them. The badge stays in place. No way to set the frames works in the Clear and Tinted styles:

| Way | Default | Clear and Tinted |
|---|---|---|
| Assign each frame to `applicationIconImage` | Right colors | Every frame washed out |
| Assign `nil` before each frame | The regular icon can show for a frame | Right colors, but the regular icon flashes in between |
| `dockTile.contentView` with `display()` | Right colors | Every frame washed out |

The first way also kept the right colors in the Dark style. So animate only in Default and Dark, that way, and swap the icon once in the others. Skip the animation under Reduce Motion too.

## Refresh after a style change

No notification for an icon-style change was found. Fetch and assign the image again when the app becomes active and when `NSApp.effectiveAppearance` changes. The style is the global default `AppleIconAppearanceTheme`, which is absent for Default. Values seen: `RegularDark`, `ClearLight`, `ClearDark`, `TintedLight`, `TintedDark`.

## What the swap leaves alone

- `dockTile.badgeLabel` stays set across icon changes.
- The About panel and `NSAlert` keep the regular icon, which is `NSImage(named: NSImage.applicationIconName)`. Use that image for the regular icon elsewhere in the app too, since `applicationIconImage` returns the swapped one.
- Spotlight indexes the outer app and not the helpers.

## Sign and verify each helper

Sign every helper with the template's `"${CODESIGN_ARGS[@]}"`, after `sign_frameworks` and before the outer app. Verify each one:

- `codesign --verify --strict` passes.
- `codesign -dv` shows a bound Info.plist and sealed resources and, for a release, your Team ID. An ad-hoc signature passes every other check here and fails only at notarization.

Run `codesign --verify --deep --strict` on the outer app as well. Under `Contents/Helpers` it rejects a helper that carries only its linker signature, which signing the outer app accepts. In a custom folder under `Contents/Library` the helper is sealed as plain resources, and the check passes over it.
