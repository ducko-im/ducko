import Foundation

/// Bounds for avatar pictures.
public enum AvatarLimits {
    /// The cap on avatar image payloads (vCard photos, PEP avatars). These arrive from peer/server data and are
    /// therefore untrusted, so payloads over the cap are dropped at ingestion (before persisting) and rejected at decode.
    public static let maxBytes = 8 * 1024 * 1024
    /// The largest picture file the user can publish as their avatar. It is scaled down before it is published, so
    /// this only bounds the memory reading and decoding it takes.
    public static let maxPictureFileBytes = 50 * 1024 * 1024
    /// The size a published avatar's PNG is scaled down to fit. Servers commonly end the connection over a stanza larger
    /// than 256 KiB. The PNG gets half of that, because Base64 adds a third and the vCard carries the picture beside the
    /// rest of the profile.
    static let maxPublishedBytes = 128 * 1024
}
