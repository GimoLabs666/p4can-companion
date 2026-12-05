import Foundation
#if canImport(DeveloperToolsSupport)
import DeveloperToolsSupport
#endif

#if SWIFT_PACKAGE
private let resourceBundle = Foundation.Bundle.module
#else
private class ResourceBundleClass {}
private let resourceBundle = Foundation.Bundle(for: ResourceBundleClass.self)
#endif

// MARK: - Color Symbols -

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
extension DeveloperToolsSupport.ColorResource {

}

// MARK: - Image Symbols -

@available(iOS 17.0, macOS 14.0, tvOS 17.0, watchOS 10.0, *)
extension DeveloperToolsSupport.ImageResource {

    /// The "VehicleModel3" asset catalog image resource.
    static let vehicleModel3 = DeveloperToolsSupport.ImageResource(name: "VehicleModel3", bundle: resourceBundle)

    /// The "VehicleModel3Highland" asset catalog image resource.
    static let vehicleModel3Highland = DeveloperToolsSupport.ImageResource(name: "VehicleModel3Highland", bundle: resourceBundle)

    /// The "VehicleModelS" asset catalog image resource.
    static let vehicleModelS = DeveloperToolsSupport.ImageResource(name: "VehicleModelS", bundle: resourceBundle)

    /// The "VehicleModelX" asset catalog image resource.
    static let vehicleModelX = DeveloperToolsSupport.ImageResource(name: "VehicleModelX", bundle: resourceBundle)

    /// The "VehicleModelY" asset catalog image resource.
    static let vehicleModelY = DeveloperToolsSupport.ImageResource(name: "VehicleModelY", bundle: resourceBundle)

    /// The "VehicleModelYJuniper" asset catalog image resource.
    static let vehicleModelYJuniper = DeveloperToolsSupport.ImageResource(name: "VehicleModelYJuniper", bundle: resourceBundle)

    /// The "VehicleModelYL" asset catalog image resource.
    static let vehicleModelYL = DeveloperToolsSupport.ImageResource(name: "VehicleModelYL", bundle: resourceBundle)

}

