// Imports Foundation, so it must NOT import Testing — see Fixtures.swift.
import Foundation
@testable import OpenDiskLensCore

/// A disposable app plus a fake home full of leftovers and decoys.
///
/// Nothing here touches a real application or the real `~/Library`. The whole
/// point of making `LeftoverIndex`'s roots injectable is that this test can be
/// aggressive without ever being able to propose deleting something real.
struct UninstallFixture {
    let base: Fixture
    let homeRoot: String
    let systemRoot: String
    let appPath: String

    static let bundleID = "com.opendisklens.dummyvictim"
    static let appName = "DummyVictim"

    init() throws {
        base = try Fixture()
        homeRoot = base.path + "/home"
        systemRoot = base.path + "/system"
        appPath = base.path + "/Applications/\(Self.appName).app"

        try makeApp()
        try makeLeftovers()
        try makeDecoys()
    }

    func destroy() { base.destroy() }

    private func makeApp() throws {
        let contents = appPath + "/Contents"
        try FileManager.default.createDirectory(
            atPath: contents + "/MacOS", withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": Self.bundleID,
            "CFBundleName": Self.appName,
            "CFBundleShortVersionString": "1.2.3",
            "LSApplicationCategoryType": "public.app-category.utilities",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: URL(filePath: contents + "/Info.plist"))
        // A little real content so the bundle has a real size.
        try Data(count: 40_000).write(to: URL(filePath: contents + "/MacOS/DummyVictim"))
    }

    /// Things that genuinely belong to the app.
    private func makeLeftovers() throws {
        try write("\(homeRoot)/Library/Application Support/\(Self.bundleID)/db.sqlite", 8_000)
        try write("\(homeRoot)/Library/Caches/\(Self.bundleID)/blob", 16_000)
        try write("\(homeRoot)/Library/Preferences/\(Self.bundleID).plist", 1_200)
        try write("\(homeRoot)/Library/Saved Application State/\(Self.bundleID).savedState/w", 900)
        try write("\(homeRoot)/Library/Containers/\(Self.bundleID)/Data/x", 4_000)
        // Same vendor, different product: .vendor tier, still pre-selectable.
        try write("\(homeRoot)/Library/Caches/com.opendisklens.sidekick/blob", 2_000)
        // System-wide, needs admin.
        try write("\(systemRoot)/Library/LaunchDaemons/\(Self.bundleID).helper.plist", 700)
    }

    /// Things that must NOT be selected. Each one is a real-world false positive.
    private func makeDecoys() throws {
        // Different vendor whose id merely starts with the same letters.
        try write("\(homeRoot)/Library/Caches/com.opendisklenser.other/blob", 5_000)
        // Vendor boundary: com.opendisklens must not match com.opendisklensapp.
        try write("\(homeRoot)/Library/Caches/com.opendisklensapp.thing/blob", 5_000)
        // A shared vendor container that must never be claimed by one app.
        try write("\(homeRoot)/Library/Group Containers/group.com.apple.notes/x", 5_000)
        try write("\(homeRoot)/Library/Caches/com.google.Chrome/blob", 5_000)
        // Unrelated app entirely.
        try write("\(homeRoot)/Library/Caches/org.videolan.vlc/blob", 5_000)
        // Bundle-id lookalike: an extra component on the *front* is a different app.
        try write("\(homeRoot)/Library/Preferences/net.opendisklens.dummyvictim.plist", 800)
    }

    private func write(_ path: String, _ bytes: Int) throws {
        let url = URL(filePath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }

    /// The app as the inventory would describe it.
    func app(running: Bool = false, system: Bool = false) -> InstalledApp {
        let scan = ScanEngine().scan(rootPath: appPath)
        return InstalledApp(
            bundlePath: appPath,
            name: Self.appName,
            bundleIdentifier: Self.bundleID,
            version: "1.2.3",
            category: "public.app-category.utilities",
            isAppStore: false,
            isElectron: false,
            isSystem: system,
            isRunning: running,
            bundleBytes: scan.totalOnDisk,
            lastOpened: nil)
    }

    func index() -> LeftoverIndex {
        LeftoverIndex(homeRoot: homeRoot, systemRoot: systemRoot)
    }
}
