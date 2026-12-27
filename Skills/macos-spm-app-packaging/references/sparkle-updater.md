# Sparkle update settings and menu state

Checked in the source of Sparkle 2.11.1:

- `canCheckForUpdates` stays true while the standard window of a manual check is open, so choosing "Check for Updates…" doesn't show whether the menu item gets disabled. It is false for longer than a moment during automatic checks and downloads, during `checkForUpdateInformation()`, and as long as the updater hasn't started, which includes a failed start.
- KVO for `automaticallyChecksForUpdates` and `automaticallyDownloadsUpdates` can arrive off the main thread, because Sparkle passes a change of the default on without switching threads. Hop with `Task { @MainActor in … }` and read the property there, since `MainActor.assumeIsolated` traps off the main thread. Register the observers before the first read, so that no change is missed in between.
- While automatic checks are off and `SUAllowsAutomaticUpdates` isn't set, `automaticallyDownloadsUpdates` reads false and setting it does nothing. The stored value takes effect again once checks are on.
- Setting `automaticallyChecksForUpdates` stores `SUEnableAutomaticChecks`, even when the property already reads that value. Any stored value counts as the user's answer and suppresses the permission prompt of the second launch, so set it only when the user changes the setting.
- Sparkle keeps these settings in the defaults domain of the bundle ID, or in the one `SUDefaultsDomain` names in `Info.plist`. A debug build that shares that domain with the installed app changes that app's settings too. To test them, give a copy a bundle ID of its own, remove or change `SUDefaultsDomain` if it is set, sign the copy again, and delete its defaults domain afterwards.
