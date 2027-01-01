import Foundation
import os

public struct SwiftPackageProduct: Sendable, Hashable, Codable {
    public let name: String
    public let targets: [String]
    /// Keyed by product kind, as `swift package describe` emits it: `{"library": ["automatic"]}`, `{"macro": null}`.
    public let type: [String: [String]?]?

    public init(name: String, targets: [String], type: [String: [String]?]? = nil) {
        self.name = name
        self.targets = targets
        self.type = type
    }

    /// `swift package describe` lists macros and plugins as products, but Xcode generates no scheme for them.
    var hasXcodeScheme: Bool {
        type?["macro"] == nil && type?["plugin"] == nil
    }
}

public struct SwiftPackageTarget: Sendable, Hashable, Codable {
    public let name: String
    public let type: String
    public let path: String
    public let sources: [String]

    public init(name: String, type: String, path: String, sources: [String]) {
        self.name = name
        self.type = type
        self.path = path
        self.sources = sources
    }
}

public struct SwiftPackageDescription: Sendable, Hashable, Codable {
    public let name: String
    public let path: String
    public let products: [SwiftPackageProduct]
    public let targets: [SwiftPackageTarget]

    public init(
        name: String,
        path: String,
        products: [SwiftPackageProduct] = [],
        targets: [SwiftPackageTarget] = []
    ) {
        self.name = name
        self.path = path
        self.products = products
        self.targets = targets
    }

    /// Matches Xcode's auto-generated testable scheme naming for Swift packages:
    /// a single-product package uses `<PackageName>`, while 0-product and multi-product
    /// packages expose `<PackageName>-Package` as their aggregate testable scheme.
    /// Macro and plugin products do not count.
    public var defaultTestableSchemeName: String {
        products.count(where: \.hasXcodeScheme) == 1 ? name : "\(name)-Package"
    }

    public var testTargets: [SwiftPackageTarget] {
        targets.filter { $0.type == "test" }
    }
}

public protocol SwiftPackageDescribing: Sendable {
    func describe(packageDirectory: String) throws -> SwiftPackageDescription
}

public struct SystemSwiftPackageDescriber: SwiftPackageDescribing {
    private let swiftPath: String

    public init(swiftPath: String = "/usr/bin/swift") {
        self.swiftPath = swiftPath
    }

    public func describe(packageDirectory: String) throws -> SwiftPackageDescription {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: swiftPath)
        process.arguments = [
            "package",
            "--package-path", packageDirectory,
            "describe",
            "--type", "json",
        ]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw DiscoveryError.packageInspectionFailed(
                path: packageDirectory,
                reason: "Failed to launch '\(swiftPath)': \(error.localizedDescription)"
            )
        }

        let stdoutBuffer = OSAllocatedUnfairLock(initialState: Data())
        let stderrBuffer = OSAllocatedUnfairLock(initialState: Data())
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            stdoutBuffer.withLock { $0 = data }
            ioGroup.leave()
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBuffer.withLock { $0 = data }
            ioGroup.leave()
        }

        process.waitUntilExit()
        ioGroup.wait()

        try? stdoutPipe.fileHandleForReading.close()
        try? stderrPipe.fileHandleForReading.close()

        let stdoutData = stdoutBuffer.withLock { $0 }
        let stderrData = stderrBuffer.withLock { $0 }

        guard process.terminationStatus == 0 else {
            // swiftlint:disable:next optional_data_string_conversion
            let stderrText = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            // swiftlint:disable:next optional_data_string_conversion
            let stdoutText = String(decoding: stdoutData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = stderrText.isEmpty ? stdoutText : stderrText
            throw DiscoveryError.packageInspectionFailed(
                path: packageDirectory,
                reason: detail.isEmpty
                    ? "swift package describe exited with code \(process.terminationStatus)."
                    : detail
            )
        }

        return try Self.decodeDescription(from: stdoutData, packageDirectory: packageDirectory)
    }

    public static func decodeDescription(
        from data: Data,
        packageDirectory: String
    ) throws -> SwiftPackageDescription {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(SwiftPackageDescription.self, from: data)
        } catch let initialError {
            // Tolerate any non-JSON diagnostic lines emitted before the JSON object.
            // swiftlint:disable:next optional_data_string_conversion
            let raw = String(decoding: data, as: UTF8.self)
            if let firstBrace = raw.firstIndex(of: "{"),
               let lastBrace = raw.lastIndex(of: "}"),
               firstBrace <= lastBrace {
                let sliced = Data(raw[firstBrace ... lastBrace].utf8)
                if let recovered = try? decoder.decode(SwiftPackageDescription.self, from: sliced) {
                    return recovered
                }
            }
            throw DiscoveryError.packageInspectionFailed(
                path: packageDirectory,
                reason: "Failed to decode 'swift package describe --type json' output: \(initialError.localizedDescription)"
            )
        }
    }
}

public struct SwiftPackageInspector: Sendable {
    private let describer: any SwiftPackageDescribing

    public init(describer: any SwiftPackageDescribing = SystemSwiftPackageDescriber()) {
        self.describer = describer
    }

    /// Normalizes a user-supplied package path (`path/to/Pkg` or `path/to/Pkg/Package.swift`)
    /// into its package directory path while preserving relative paths when given.
    public static func normalizePackageDirectory(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed == "Package.swift" {
            return "."
        }
        if trimmed.hasSuffix("/Package.swift") {
            let parent = String(trimmed.dropLast("/Package.swift".count))
            return parent.isEmpty ? "/" : parent
        }
        return trimmed
    }

    public static func resolveStandardizedPackageDirectory(_ path: String) -> String {
        let normalized = normalizePackageDirectory(path)
        return URL(fileURLWithPath: normalized).standardizedFileURL.path
    }

    public static func manifestPath(in packagePath: String) -> String {
        let dir = resolveStandardizedPackageDirectory(packagePath)
        return URL(fileURLWithPath: dir).appendingPathComponent("Package.swift").path
    }

    /// Auto-detects a standalone Swift package in `workingDirectory` when `Package.swift`
    /// is present and no top-level `.xcodeproj` or `.xcworkspace` exists alongside it.
    public static func autoDetectPackageDirectory(in workingDirectory: String) -> String? {
        let dirURL = URL(fileURLWithPath: workingDirectory, isDirectory: true).standardizedFileURL
        let manifestURL = dirURL.appendingPathComponent("Package.swift")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: manifestURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            return nil
        }

        if let entries = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let hasXcodeContainer = entries.contains {
                let ext = $0.pathExtension.lowercased()
                return ext == "xcodeproj" || ext == "xcworkspace"
            }
            if hasXcodeContainer {
                return nil
            }
        }

        return dirURL.path
    }

    public func inspect(packagePath: String) throws -> SwiftPackageDescription {
        let standardizedDir = Self.resolveStandardizedPackageDirectory(packagePath)
        let manifest = Self.manifestPath(in: standardizedDir)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: manifest, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else {
            let reportedPath = URL(fileURLWithPath: packagePath).standardizedFileURL.path
            throw DiscoveryError.containerNotFound(reportedPath)
        }

        return try describer.describe(packageDirectory: standardizedDir)
    }
}
