import Observation

/// Whether an import from Adium is running in any window. Welcome and the Import from Adium window share one, so only
/// one import runs at a time.
@MainActor @Observable
public final class ImportActivity {
    var isRunning = false

    public init() {}
}
