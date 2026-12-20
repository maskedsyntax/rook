import AppKit

/// Facts about an app read from its bundle, cached per bundle.
@MainActor
public enum AppTraits {
    private static var chromiumCache: [URL: Bool] = [:]

    /// Chromium-based apps (Chrome, Brave, Helium, Electron and CEF apps)
    /// re-render the whole page on every resize and can't keep up with a
    /// resize animation. Every Chromium engine framework ships
    /// `chrome_100_percent.pak`, whatever the framework is called.
    public static func isChromium(pid: pid_t) -> Bool {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        if let cached = chromiumCache[url] { return cached }
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        let result = names.contains { name in
            name.hasSuffix(".framework") && FileManager.default.fileExists(
                atPath: frameworks.appendingPathComponent("\(name)/Resources/chrome_100_percent.pak").path)
        }
        chromiumCache[url] = result
        return result
    }
}
