import Foundation
import NetworkExtension
import PulseExporterCore

/// Current Wi-Fi network (SSID/BSSID) via `NEHotspotNetwork.fetchCurrent`. This is *not* scanning: iOS only reveals
/// the network the device is joined to, and only with the "Access Wi-Fi Information" entitlement plus location
/// permission. The entitlement is optional (paid developer team), so the feature is gated by `PEWiFiInfoEntitled`
/// (set from `PULSE_WIFI_INFO` in the xcconfig).
@MainActor
enum WiFiInfoProvider {
    /// `PEWiFiInfoEntitled` is the `PULSE_WIFI_INFO` build setting ("YES"/"NO"); a plain Bool is accepted too.
    static var isEntitled: Bool {
        switch Bundle.main.object(forInfoDictionaryKey: "PEWiFiInfoEntitled") {
        case let flag as Bool: flag
        case let text as String: ["yes", "true", "1"].contains(text.lowercased())
        default: false
        }
    }

    static func current() async -> WiFiPayload {
        guard isEntitled else {
            return WiFiPayload(ssid: nil, bssid: nil, unavailable: ["ssid": "entitlement_missing"])
        }
        guard let network = await NEHotspotNetwork.fetchCurrent() else {
            return WiFiPayload(ssid: nil, bssid: nil, unavailable: ["ssid": "not_connected_or_not_permitted"])
        }
        return WiFiPayload(ssid: network.ssid, bssid: network.bssid)
    }
}
