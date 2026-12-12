import Foundation

/// Opening attachments without holding plaintext longer than needed: delayed
/// removal of the decrypted temp copies handed to external apps. (Thumbnails
/// go through `W2BrowseThumbnailCache`: off the main actor, purged on lock.)
enum AttachmentPreview {

    // MARK: Temp copies

    /// Removes a decrypted temp file and the private folder it lives in after
    /// `delay` seconds (the external app has read it by then). The launch/quit
    /// sweep in `JournalCrypto` remains the backstop.
    static func scheduleTempCleanup(of file: URL, after delay: TimeInterval = 120) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            let fm = FileManager.default
            try? fm.removeItem(at: file)
            try? fm.removeItem(at: file.deletingLastPathComponent())
        }
    }
}
