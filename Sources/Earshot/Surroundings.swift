import AppKit
import CoreLocation
import CoreWLAN

/// The app in front and the Wi-Fi network, for the automatic rules.
@MainActor
final class Surroundings: NSObject {
    var onChange: (() -> Void)?
    private let wifi = CWWiFiClient.shared()
    private let location = CLLocationManager()

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        wifi.delegate = self
        try? wifi.startMonitoringEvent(with: .ssidDidChange)
        location.delegate = self
    }

    /// Opening the menu makes this app frontmost, which must not end a rule.
    var frontmostApp: String? {
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return app == Bundle.main.bundleIdentifier ? nil : app
    }

    var network: String? { wifi.interface()?.ssid() }

    /// macOS treats the network name as location data.
    var needsLocationPermission: Bool { location.authorizationStatus != .authorizedAlways }

    func askForLocationPermission() {
        if location.authorizationStatus == .notDetermined {
            NSApp.activate()
            location.requestWhenInUseAuthorization()
        } else if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(settings)
        }
    }
}

extension Surroundings: @preconcurrency CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { onChange?() }
}

extension Surroundings: CWEventDelegate {
    nonisolated func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in onChange?() }
    }
}
