import AppKit

/// Whether a display is showing another app's full-screen space.
///
/// There's no public way to ask, and the usual tell (no menu bar) isn't one on
/// a Mac with a notch: its menu bar strip stays reserved in full screen. The
/// window server knows, so it's asked, and if a future macOS stops answering
/// this simply says no.
enum FullScreenSpace {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CopySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let mainConnection: MainConnection? = symbol("CGSMainConnectionID")
    private static let copySpaces: CopySpaces? = symbol("CGSCopyManagedDisplaySpaces")

    private static func symbol<T>(_ name: String) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }   // RTLD_DEFAULT
        return unsafeBitCast(pointer, to: T.self)
    }

    static func isShowing(on screen: NSScreen?) -> Bool {
        guard let mainConnection, let copySpaces, let screen,
              let displays = copySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]] else { return false }
        let uuid = CGDisplayCreateUUIDFromDisplayID(screen.displayID)?.takeRetainedValue()
        let name = uuid.flatMap { CFUUIDCreateString(nil, $0) as String? }
        // One entry per display, or a single "Main" when displays share spaces.
        let entry = displays.first { ($0["Display Identifier"] as? String) == name }
            ?? displays.first { ($0["Display Identifier"] as? String) == "Main" }
        // Spaces: 0 is a desktop, 4 a full-screen app.
        return ((entry?["Current Space"] as? [String: Any])?["type"] as? Int) == 4
    }
}
