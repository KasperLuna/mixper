import SwiftUI

enum BrandAssets {
    static var bundle: Bundle {
        #if SWIFT_PACKAGE
        return .module
        #else
        return .main
        #endif
    }

    static func image(_ name: String) -> Image {
        Image(name, bundle: bundle)
    }
}
