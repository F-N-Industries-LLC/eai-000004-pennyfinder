import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import VisionKit
internal import Vision

/// Whether the camera can be used for scanning right now.
enum ScanCamera {
    enum Access: Equatable {
        /// No scanning camera at all (the Simulator, or very old hardware).
        case unsupported
        /// The person has not been asked yet.
        case undetermined
        /// Refused, or restricted by a device policy.
        case denied
        case ready
    }

    static var access: Access {
        guard DataScannerViewController.isSupported else { return .unsupported }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return DataScannerViewController.isAvailable ? .ready : .denied
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    /// Shows the system's camera prompt (once) and returns where things stand afterwards.
    static func requestAccess() async -> Access {
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return access
    }

    // MARK: Torch

    private static var torchDevice: AVCaptureDevice? {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return nil }
        return device
    }

    static var hasTorch: Bool { torchDevice != nil }

    /// Switches the light. Returns whether it is on afterwards.
    @discardableResult
    static func setTorch(_ on: Bool) -> Bool {
        guard let device = torchDevice, device.isTorchAvailable else { return false }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.torchMode = on ? .on : .off
            return on
        } catch {
            return false
        }
    }
}

/// A photo ready for the tag reader: the pixels as stored, and which way up they are.
struct ScanPhoto {
    var image: CGImage
    var orientation: CGImagePropertyOrientation

    /// Decodes image data (JPEG, HEIC, PNG) keeping the orientation stored in it.
    static func decode(_ data: Data) -> ScanPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return decode(source)
    }

    static func load(_ url: URL) -> ScanPhoto? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return decode(source)
    }

    private static func decode(_ source: CGImageSource) -> ScanPhoto? {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        return ScanPhoto(image: image, orientation: orientation)
    }

    /// A camera still. `UIImage` keeps its own orientation; the reader wants the EXIF one.
    init?(_ photo: UIImage) {
        if let image = photo.cgImage {
            self.init(image: image, orientation: Self.exifOrientation(photo.imageOrientation))
            return
        }
        // Not backed by a bitmap: draw it upright once.
        let format = UIGraphicsImageRendererFormat()
        format.scale = photo.scale
        let drawn = UIGraphicsImageRenderer(size: photo.size, format: format).image { _ in
            photo.draw(in: CGRect(origin: .zero, size: photo.size))
        }
        guard let image = drawn.cgImage else { return nil }
        self.init(image: image, orientation: .up)
    }

    init(image: CGImage, orientation: CGImagePropertyOrientation) {
        self.image = image
        self.orientation = orientation
    }

    private static func exifOrientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: .up
        case .upMirrored: .upMirrored
        case .down: .down
        case .downMirrored: .downMirrored
        case .left: .left
        case .leftMirrored: .leftMirrored
        case .right: .right
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}

/// Lets the Scan screen take a still from the live tag camera.
@Observable
final class TagCameraController {
    enum CaptureError: LocalizedError {
        case notRunning
        case noImage

        var errorDescription: String? {
            switch self {
            case .notRunning: "The camera isn't running yet. Wait a moment and try again."
            case .noImage: "The camera returned no picture. Try again."
            }
        }
    }

    /// How many shelf-tag barcodes are in view, so the guidance can say a tag has been found.
    fileprivate(set) var tagsInView = 0
    @ObservationIgnored fileprivate weak var scanner: DataScannerViewController?

    /// Takes a full-resolution still of what the camera sees.
    func capturePhoto() async throws -> ScanPhoto {
        guard let scanner, scanner.isScanning else { throw CaptureError.notRunning }
        let photo = try await scanner.capturePhoto()
        guard let result = ScanPhoto(photo) else { throw CaptureError.noImage }
        return result
    }
}

/// Live camera for shelf tags. It highlights the tag's own barcode while framing, and the
/// controller takes the still that is actually read.
struct TagCameraView: UIViewControllerRepresentable {
    var isPaused: Bool
    var controller: TagCameraController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            // The tag's own barcode is Code 128. Finding it is only a framing aid: the still
            // photo is what gets read, text and all.
            recognizedDataTypes: [.barcode(symbologies: [.code128])],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        controller.scanner = scanner
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if controller.scanner !== scanner { controller.scanner = scanner }
        if isPaused {
            if scanner.isScanning { scanner.stopScanning() }
        } else if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
        coordinator.controller.tagsInView = 0
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let controller: TagCameraController

        init(controller: TagCameraController) {
            self.controller = controller
        }

        private func count(_ items: [RecognizedItem]) {
            let tags = items.count { item in
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { return false }
                return BarcodeNormalizer.shelfTagSKU(payload) != nil
            }
            if controller.tagsInView != tags { controller.tagsInView = tags }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            count(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didRemove removedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            count(allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            controller.tagsInView = 0
        }
    }
}
