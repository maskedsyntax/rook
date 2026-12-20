import Testing
@testable import RookCore

@Suite struct FloatRulesTests {
    @Test func emulatorsAndSimulatorsAlwaysFloat() {
        let rules = FloatRules()
        #expect(rules.floats(bundleID: "com.apple.iphonesimulator", name: "Simulator", executable: "Simulator"))
        #expect(rules.floats(bundleID: "com.apple.ScreenContinuity", name: "iPhone Mirroring", executable: "iPhone Mirroring"))
        #expect(rules.floats(bundleID: nil, name: "qemu-system-aarch64", executable: "qemu-system-aarch64"))
        #expect(rules.floats(bundleID: nil, name: nil, executable: "qemu-system-x86_64"))
        #expect(!rules.floats(bundleID: "com.google.Chrome", name: "Google Chrome", executable: "Google Chrome"))
    }

    @Test func listedAppsMatchByIdNameOrExecutableIgnoringCase() {
        let rules = FloatRules(["com.apple.calculator", "VMware Fusion", "myapp-bin"])
        #expect(rules.floats(bundleID: "com.apple.Calculator", name: "Calculator", executable: "Calculator"))
        #expect(rules.floats(bundleID: "com.vmware.fusion", name: "VMware Fusion", executable: "VMware Fusion"))
        #expect(rules.floats(bundleID: nil, name: nil, executable: "myapp-bin"))
        #expect(!rules.floats(bundleID: nil, name: nil, executable: nil))
    }
}
