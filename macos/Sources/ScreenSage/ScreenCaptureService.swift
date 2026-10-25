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
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureError.displayUnavailable
        }

        let scale = min(1, 1280 / CGFloat(display.width))
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(CGFloat(display.width) * scale))
        configuration.height = max(1, Int(CGFloat(display.height) * scale))
        configuration.showsCursor = false

        let ownProcessID = NSRunningApplication.current.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownProcessID }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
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
}
