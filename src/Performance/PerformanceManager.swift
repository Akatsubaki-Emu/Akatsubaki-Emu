import Foundation
import UIKit
import Metal

final class PerformanceManager {
    static let shared = PerformanceManager()
    private init() {}

    private var selectedFrameRate: String {
        DisplayFrameRate.label(for: RuntimeSettings.shared.frameRate.value)
    }

    var summary: String {
        let device = MTLCreateSystemDefaultDevice() == nil ? "No Metal device" : "Metal"
        return "\(device) • \(DisplayCapabilities.maximumFramesPerSecond)Hz display • \(selectedFrameRate)"
    }

    var detailedSummary: String {
        let pacer = FramePacer.shared
        return """
        Display maximum: \(DisplayCapabilities.maximumFramesPerSecond) Hz
        Requested frame pacing: \(selectedFrameRate)
        Display-link callbacks: \(String(format: "%.1f", pacer.currentFPS)) FPS
        Guest frame submissions: \(String(format: "%.1f", pacer.guestFrameFPS)) FPS
        Metal presented frames: \(String(format: "%.1f", pacer.presentedFPS)) FPS
        Metal drawable queue depth: 2
        Presentation minimum duration: \(pacer.minimumPresentationDuration == 0 ? "OS adaptive" : String(format: "%.2f ms", pacer.minimumPresentationDuration * 1000))
        GPU: \(MTLCreateSystemDefaultDevice() == nil ? "Unavailable" : "Metal")
        Translation cache: path-storage prototype; not connected to a translator
        Shader cache: directory scaffold; no shader compiler integration
        """
    }
}
