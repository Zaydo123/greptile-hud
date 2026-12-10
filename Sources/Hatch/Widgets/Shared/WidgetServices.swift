import AppKit

/// Background pieces of the Widgets module that must outlive any single widget view.
@MainActor
enum WServices {
    static func startBackground() {
        // Clipboard history follows its (off-by-default) setting.
        WClipboard.shared.activate()
        // Resume a running pomodoro/timer after relaunch or re-enabling so transitions still notify.
        WPomodoroModel.shared.resume()
        WTimerModel.shared.resume()
    }

    static func stopAll() {
        WClipboard.shared.deactivate()
        WAmbient.shared.stop()
        WVoiceMemos.shared.stopAll()
        WCaffeinate.shared.stop()
        WPomodoroModel.shared.stop()
        WTimerModel.shared.stop()
        WEventKit.shared.shutdown()
        let samplers: [WSampler] = [
            WCPUSampler.shared, WMemorySampler.shared, WNetworkSampler.shared, WStorageSampler.shared,
            WBatterySampler.shared, WTopAppsSampler.shared, WThermal.shared, WAudioDevice.output, WAudioDevice.input,
            WNowPlaying.shared, WRecentFiles.shared, WScreenshots.shared, WWeather.shared,
        ]
        samplers.forEach { $0.shutdown() }
    }
}
