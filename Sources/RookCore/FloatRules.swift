/// Which apps never tile.
public struct FloatRules: Sendable, Equatable {
    /// Emulators, simulators and iPhone Mirroring show a device screen at a
    /// fixed shape, so they always float. Android emulator windows come from
    /// a bare `qemu-system-<arch>` executable with no bundle id.
    public static let builtInBundleIDs: Set<String> = [
        "com.apple.iphonesimulator", // Xcode's Simulator
        "com.apple.ScreenContinuity", // iPhone Mirroring
    ]
    public static let builtInExecutablePrefixes = ["qemu-system-"]

    /// From `[tiling] float` and rules: bundle ids, app names, or executable
    /// names, compared ignoring case.
    private let names: Set<String>

    public init(_ names: [String] = []) {
        self.names = Set(names.map { $0.lowercased() })
    }

    public func floats(bundleID: String?, name: String?, executable: String?) -> Bool {
        if let bundleID, Self.builtInBundleIDs.contains(bundleID) { return true }
        if let executable, Self.builtInExecutablePrefixes.contains(where: { executable.hasPrefix($0) }) { return true }
        return [bundleID, name, executable].contains { $0.map { names.contains($0.lowercased()) } ?? false }
    }
}
