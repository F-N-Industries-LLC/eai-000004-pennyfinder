import SwiftUI
import VisionKit
internal import Vision

/// Live camera barcode scanner. Reports each new barcode once.
struct BarcodeScannerView: UIViewControllerRepresentable {
    /// Whether this device can scan at all (false in the Simulator).
    static var isSupported: Bool { DataScannerViewController.isSupported }
    /// Whether scanning can start now (false when camera access is denied or restricted).
    static var isAvailable: Bool { DataScannerViewController.isAvailable }

    var isPaused: Bool
    var onScan: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [
                .barcode(symbologies: [.upce, .ean8, .ean13, .code128, .code39, .itf14, .i2of5])
            ],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onScan = onScan
        if isPaused {
            if scanner.isScanning { scanner.stopScanning() }
        } else if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onScan: (String) -> Void
        private var lastCode: String?
        private var lastTime = Date.distantPast

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { continue }
                // The same barcode stays in view for a while; report it again only after a pause.
                if payload == lastCode, Date.now.timeIntervalSince(lastTime) < 4 { continue }
                lastCode = payload
                lastTime = .now
                onScan(payload)
                break
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { return }
            lastCode = payload
            lastTime = .now
            onScan(payload)
        }
    }
}
