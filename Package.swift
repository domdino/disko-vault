// swift-tools-version: 6.0
// Disko Vault: encrypted folders, app locks, and a watch on who opens your files.
// Built with SwiftPM, then wrapped into a signed .app by build-vault.sh.

import PackageDescription

let package = Package(
    name: "DiskoVault",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that can be tested without a window.
        .target(name: "VaultCore", path: "Sources/VaultCore"),
        .executableTarget(name: "DiskoVault", dependencies: ["VaultCore"], path: "Sources/DiskoVault"),
        .testTarget(name: "VaultCoreTests", dependencies: ["VaultCore"], path: "Tests/VaultCoreTests"),
        .testTarget(name: "DiskoVaultTests", dependencies: ["DiskoVault", "VaultCore"], path: "Tests/DiskoVaultTests")
    ],
    swiftLanguageModes: [.v6]
)
