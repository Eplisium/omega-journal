import Foundation

/// App lifecycle rules the AppDelegate follows.
public enum AppLifecyclePolicy {
    /// Closing the last journal window keeps the app running while the
    /// Quick Capture menu bar item is shown — otherwise the item would vanish
    /// with the window.
    public static func terminatesAfterLastWindowClosed(quickCaptureInMenuBar: Bool) -> Bool {
        !quickCaptureInMenuBar
    }

    /// Quit-time work (flush, purge, close) may touch the database only once
    /// a launch gate has adopted the key — otherwise the quit itself would
    /// open and migrate the journal (and could raise a Keychain prompt) for a
    /// launch that never unlocked it.
    public static func touchesDatabaseAtQuit(launchGatePassed: Bool) -> Bool { launchGatePassed }
}
