import AppKit
import ScreenCaptureKit
import RekordCore

struct SnapWindowCandidate: Identifiable {
    let id: CGWindowID
    let appName: String
    let title: String
    let bundleIdentifier: String?
    /// Window frame converted to AppKit local coordinates on the target screen.
    let appKitLocalRect: CGRect
}

@MainActor
enum WindowSnapper {
    /// Fetches visible on-screen windows intersecting `screen`, excluding Rekord itself.
    static func fetchCandidates(on screen: NSScreen) async -> [SnapWindowCandidate] {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let myPID = ProcessInfo.processInfo.processIdentifier
            guard let primaryHeight = NSScreen.screens.first?.frame.height else { return [] }

            let screenFrame = screen.frame
            var results: [SnapWindowCandidate] = []

            for window in content.windows {
                guard window.isOnScreen,
                      let app = window.owningApplication,
                      app.processID != myPID,
                      window.frame.width >= CaptureGeometry.minimumDimension,
                      window.frame.height >= CaptureGeometry.minimumDimension,
                      window.windowLayer == 0
                else { continue }

                // SCWindow.frame is in top-left global CG coordinates relative to the primary display.
                let scRect = window.frame
                let appKitGlobalY = primaryHeight - (scRect.origin.y + scRect.height)
                let appKitGlobalRect = CGRect(
                    x: scRect.origin.x,
                    y: appKitGlobalY,
                    width: scRect.width,
                    height: scRect.height
                )

                let intersection = appKitGlobalRect.intersection(screenFrame)
                guard !intersection.isNull,
                      intersection.width >= CaptureGeometry.minimumDimension,
                      intersection.height >= CaptureGeometry.minimumDimension
                else { continue }

                let localRect = CGRect(
                    x: intersection.origin.x - screenFrame.origin.x,
                    y: intersection.origin.y - screenFrame.origin.y,
                    width: intersection.width,
                    height: intersection.height
                )

                let title = (window.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = title.isEmpty ? app.applicationName : title
                results.append(
                    SnapWindowCandidate(
                        id: window.windowID,
                        appName: app.applicationName,
                        title: displayTitle,
                        bundleIdentifier: app.bundleIdentifier,
                        appKitLocalRect: CaptureGeometry.clampRect(
                            localRect,
                            within: CGRect(origin: .zero, size: screenFrame.size)
                        )
                    )
                )
            }

            return results
        } catch {
            return []
        }
    }
}
