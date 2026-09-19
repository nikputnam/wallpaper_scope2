import Foundation
import Metal

/// Compiles the .metal sources at runtime. SwiftPM does not build Metal shaders, and
/// runtime compilation is also what makes live shader reloading possible.
public struct ShaderLibrary {
    public enum Error: Swift.Error, CustomStringConvertible {
        case missingSource(URL)
        case missingFunction(String)

        public var description: String {
            switch self {
            case .missingSource(let url): return "shader source not found: \(url.path)"
            case .missingFunction(let name): return "shader function not found: \(name)"
            }
        }
    }

    static let commonFile = "Common.metal"

    public let device: MTLDevice
    public let directory: URL

    /// In debug builds the shaders are read straight from the source tree when it is
    /// still present, so edits are picked up by a reload without rebuilding.
    public static var defaultDirectory: URL {
        #if DEBUG
        let sourceTree = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Shaders", isDirectory: true)
        if FileManager.default.fileExists(atPath: sourceTree.appendingPathComponent(commonFile).path) {
            return sourceTree
        }
        #endif
        return bundledDirectory
    }

    /// The copy of the shader sources shipped in the package's resource bundle.
    public static var bundledDirectory: URL {
        Bundle.module.resourceURL!.appendingPathComponent("Shaders", isDirectory: true)
    }

    public init(device: MTLDevice, directory: URL = ShaderLibrary.defaultDirectory) {
        self.device = device
        self.directory = directory
    }

    /// Full source for one shader file: Common.metal followed by the file itself.
    public func source(for file: String) throws -> String {
        let common = try read(Self.commonFile)
        let body = try read(file)
        // #line keeps compiler diagnostics pointing at the real file and line.
        return common + "\n#line 1 \"\(file)\"\n" + body
    }

    public func makeLibrary(file: String) throws -> MTLLibrary {
        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        return try device.makeLibrary(source: try source(for: file), options: options)
    }

    private func read(_ file: String) throws -> String {
        let url = directory.appendingPathComponent(file)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw Error.missingSource(url)
        }
        return text
    }
}

extension MTLLibrary {
    func function(named name: String) throws -> MTLFunction {
        guard let function = makeFunction(name: name) else {
            throw ShaderLibrary.Error.missingFunction(name)
        }
        return function
    }
}
