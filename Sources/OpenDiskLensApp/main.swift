import AppKit
import OpenDiskLensUI

// Top-level code in main.swift is @MainActor-isolated under Swift 6, which is
// exactly what App.main() needs. There is no @main anywhere in this package, so
// we never depend on SwiftPM injecting -parse-as-library.
NSApplication.shared.setActivationPolicy(.regular)
OpenDiskLensRootApp.main()
