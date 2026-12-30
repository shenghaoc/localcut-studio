import Foundation
import AVFoundation
import CoreGraphics
import ScreenCaptureKit

public enum CaptureSourceCatalog {
    @MainActor
    public static func screenOptions() async throws -> [CaptureSourceOption] {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw CaptureEngineError.screenRecordingDenied
        }

        let content = try await SCShareableContent.current
        var options: [CaptureSourceOption] = []

        for display in content.displays {
            let size = pixelSize(
                of: SCContentFilter(display: display, excludingWindows: []),
                fallback: display.frame.size)
            options.append(CaptureSourceOption(
                id: "display-\(display.displayID)",
                title: "Display \(display.displayID)",
                subtitle: "\(size.width) x \(size.height)",
                target: .display(displayID: display.displayID, width: size.width, height: size.height),
                width: size.width,
                height: size.height))
        }

        for window in content.windows where window.isOnScreen {
            let owner = window.owningApplication?.applicationName ?? "Window"
            let title = window.title ?? ""
            let size = pixelSize(
                of: SCContentFilter(desktopIndependentWindow: window),
                fallback: window.frame.size)
            options.append(CaptureSourceOption(
                id: "window-\(window.windowID)",
                title: title.isEmpty ? owner : title,
                subtitle: owner,
                target: .window(
                    windowID: window.windowID,
                    title: title,
                    owner: owner,
                    width: size.width,
                    height: size.height,
                    frame: window.frame),
                width: size.width,
                height: size.height))
        }

        let firstDisplay = content.displays.first
        // Group on-screen windows by owning process ID upfront so the per-app
        // display lookup is O(N + M) instead of a nested O(N × M) scan.
        let windowsByAppID = Dictionary(
            grouping: content.windows.filter { $0.isOnScreen },
            by: { $0.owningApplication?.processID }
        )
        for application in content.applications {
            let appWindows = windowsByAppID[application.processID] ?? []
            let display = content.displays.first(where: { display in
                appWindows.contains(where: { display.frame.intersects($0.frame) })
            }) ?? firstDisplay
            guard let display else { continue }
            let size = pixelSize(
                of: SCContentFilter(display: display, including: [application], exceptingWindows: []),
                fallback: display.frame.size)
            options.append(CaptureSourceOption(
                id: "app-\(application.processID)",
                title: application.applicationName,
                subtitle: application.bundleIdentifier,
                target: .application(
                    processID: application.processID,
                    bundleIdentifier: application.bundleIdentifier,
                    name: application.applicationName,
                    displayID: display.displayID,
                    width: size.width,
                    height: size.height),
                width: size.width,
                height: size.height))
        }

        return options
    }

    private static func pixelSize(of filter: SCContentFilter, fallback: CGSize) -> CapturePixelSize {
        let points = filter.contentRect.isEmpty ? fallback : filter.contentRect.size
        return CapturePixelSize(points: points, pointPixelScale: CGFloat(filter.pointPixelScale))
    }

    @MainActor
    public static func webcamOptions() -> [CaptureDeviceOption] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video,
            position: .unspecified)
        return discovery.devices.map { CaptureDeviceOption(id: $0.uniqueID, title: $0.localizedName) }
    }

    @MainActor
    public static func microphoneOptions() -> [CaptureDeviceOption] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified)
        return discovery.devices.map { CaptureDeviceOption(id: $0.uniqueID, title: $0.localizedName) }
    }
}
