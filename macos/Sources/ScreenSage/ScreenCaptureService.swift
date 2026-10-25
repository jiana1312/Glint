import AppKit
import ScreenCaptureKit

@MainActor
struct ScreenCaptureService {
    enum CaptureError: LocalizedError {
        case displayUnavailable
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .displayUnavailable:
                "ScreenSage could not access this display. Allow Screen Recording in System Settings."
            case .encodingFailed:
                "ScreenSage could not prepare the screen image."
            }
        }
    }

    func capture(displayID: CGDirectDisplayID) async throws -> Data {
        let (display, filter) = try await displayContent(for: displayID)

        let scale = min(1, 1280 / CGFloat(display.width))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(CGFloat(display.width) * scale))
        configuration.height = max(1, Int(CGFloat(display.height) * scale))
        configuration.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        guard let data = NSBitmapImageRep(cgImage: image).representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.72]
        ) else {
            throw CaptureError.encodingFailed
        }
        return data
    }

    /// Captures the display at native pixel resolution and returns just the
    /// `region` (normalized, `(0, 0)` top-left) as a JPEG. The circled area
    /// therefore carries real extra detail instead of the same pixels as the
    /// rest of the shared frame.
    func captureRegion(_ region: CGRect, displayID: CGDirectDisplayID) async throws -> Data {
        let (display, filter) = try await displayContent(for: displayID)

        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        let cropRect = imageCropRect(
            for: region,
            imageWidth: image.width,
            imageHeight: image.height
        )
        guard let cropped = image.cropping(to: cropRect),
              let data = NSBitmapImageRep(cgImage: cropped).representation(
                  using: .jpeg,
                  properties: [.compressionFactor: 0.9]
              ) else {
            throw CaptureError.encodingFailed
        }
        return data
    }

    private func displayContent(
        for displayID: CGDirectDisplayID
    ) async throws -> (display: SCDisplay, filter: SCContentFilter) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayUnavailable
        }
        let ownProcessID = NSRunningApplication.current.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownProcessID }
        return (display, SCContentFilter(display: display, excludingWindows: ownWindows))
    }
}
