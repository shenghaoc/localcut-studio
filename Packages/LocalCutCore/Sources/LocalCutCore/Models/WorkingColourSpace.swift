import Foundation
import CoreMedia
import CoreGraphics
import CoreVideo

/// The project's working colour space. Tags the compositor's `CIContext`
/// `workingColorSpace` and every output `CVPixelBuffer` so downstream
/// `AVAssetExportSession` / `AVAssetWriter` carry it through.
public enum WorkingColourSpace: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case sRGB
    case displayP3
    case rec709
    case rec2020

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .rec709: "Rec. 709"
        case .rec2020: "Rec. 2020"
        }
    }

    /// `CGColorSpace` used as the `CIContext.workingColorSpace` and the
    /// render-time `colorSpace` argument.
    public var cgColorSpace: CGColorSpace {
        let name: CFString
        switch self {
        case .sRGB: name = CGColorSpace.sRGB
        case .displayP3: name = CGColorSpace.displayP3
        case .rec709: name = CGColorSpace.itur_709
        case .rec2020: name = CGColorSpace.itur_2020
        }
        return CGColorSpace(name: name) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Value for the `kCVImageBufferColorPrimariesKey` attachment.
    public var cvColorPrimaries: CFString {
        switch self {
        case .sRGB, .rec709: kCVImageBufferColorPrimaries_ITU_R_709_2
        case .displayP3: kCVImageBufferColorPrimaries_P3_D65
        case .rec2020: kCVImageBufferColorPrimaries_ITU_R_2020
        }
    }

    /// Value for the `kCVImageBufferTransferFunctionKey` attachment.
    public var cvTransferFunction: CFString {
        switch self {
        case .sRGB, .displayP3: kCVImageBufferTransferFunction_sRGB
        case .rec709, .rec2020: kCVImageBufferTransferFunction_ITU_R_709_2
        }
    }

    /// Value for the `kCVImageBufferYCbCrMatrixKey` attachment.
    public var cvYCbCrMatrix: CFString {
        switch self {
        case .sRGB, .displayP3, .rec709, .rec2020: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }
    }
}
