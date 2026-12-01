import Foundation
import Metal

private final class MetalShaderBundleToken {}

/// Loads the Xcode-precompiled `default.metallib` shader library for GlassMPV.
enum MetalShaderLibrary {
    enum LoadError: LocalizedError {
        case libraryNotFound

        var errorDescription: String? {
            "Precompiled Metal shader library (default.metallib) not found in app bundle."
        }
    }

    static func loadDefaultLibrary(device: MTLDevice) throws -> MTLLibrary {
        let tokenBundle = Bundle(for: MetalShaderBundleToken.self)
        if let bundleLib = try? device.makeDefaultLibrary(bundle: tokenBundle) {
            return bundleLib
        }
        if let mainLib = device.makeDefaultLibrary() {
            return mainLib
        }
        throw LoadError.libraryNotFound
    }

    static func isPrecompiledLibraryAvailable(device: MTLDevice) -> Bool {
        (try? loadDefaultLibrary(device: device)) != nil
    }
}
