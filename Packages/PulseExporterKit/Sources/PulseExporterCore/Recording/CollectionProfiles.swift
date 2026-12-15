import Foundation

/// What the user picks in Settings.
public enum CollectionPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case adaptive
    case lowPower = "low_power"
    case balanced
    case highAccuracy = "high_accuracy"
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .adaptive: "Adaptive"
        case .lowPower: "Low power"
        case .balanced: "Balanced"
        case .highAccuracy: "High accuracy"
        case .custom: "Custom"
        }
    }

    public var summary: String {
        switch self {
        case .adaptive:
            "Switches between the profiles below from charging, driving, activity, battery and temperature."
        case .lowPower:
            "Significant-change and visits in the background (Always permission). Coarse updates in the foreground. "
                + "Lowest battery use; positions may be hundreds of metres apart."
        case .balanced:
            "~100 m accuracy, 50 m distance filter, automatic pausing. Good everyday trade-off."
        case .highAccuracy:
            "Best accuracy, 10 m filter, continuous updates. Substantial battery use; best while charging."
        case .custom:
            "Your own accuracy and distance filter."
        }
    }
}

/// Effective profile the location provider runs with. Ordered by power cost.
public enum TrackingProfile: String, Codable, Sendable, CaseIterable, Comparable {
    case lowPower = "low_power"
    case balanced
    case drivingBalanced = "driving_balanced"
    case highAccuracy = "high_accuracy"
    case custom

    var rank: Int {
        switch self {
        case .lowPower: 0
        case .balanced, .custom: 1
        case .drivingBalanced: 2
        case .highAccuracy: 3
        }
    }

    public var isDriving: Bool { self == .drivingBalanced || self == .highAccuracy }

    public var title: String {
        switch self {
        case .lowPower: "Low power"
        case .balanced: "Balanced"
        case .drivingBalanced: "Driving"
        case .highAccuracy: "High accuracy"
        case .custom: "Custom"
        }
    }

    public static func < (lhs: TrackingProfile, rhs: TrackingProfile) -> Bool { lhs.rank < rhs.rank }
}

public enum LocationAccuracyLevel: String, Codable, Sendable, CaseIterable {
    case best, nearestTenMeters = "ten_meters", hundredMeters = "hundred_meters", kilometer, threeKilometers = "three_kilometers"
}

public enum MovementActivityHint: String, Codable, Sendable {
    case other, automotive, fitness, otherNavigation = "other_navigation"
}

/// Concrete Core Location configuration, platform-neutral so it can be unit tested.
public struct LocationSettings: Codable, Sendable, Equatable {
    public var accuracy: LocationAccuracyLevel
    /// Metres; `nil` means no filter.
    public var distanceFilterM: Double?
    public var pausesAutomatically: Bool
    public var activityHint: MovementActivityHint
    /// Keep standard updates running while in the background (requires the location background mode).
    public var standardUpdatesInBackground: Bool
    /// Keep standard updates running at all (Low power stops them in the background and relies on wakes).
    public var standardUpdatesInForeground: Bool
    public var significantChange: Bool
    public var visits: Bool

    public init(
        accuracy: LocationAccuracyLevel, distanceFilterM: Double?, pausesAutomatically: Bool,
        activityHint: MovementActivityHint, standardUpdatesInBackground: Bool, standardUpdatesInForeground: Bool = true,
        significantChange: Bool, visits: Bool
    ) {
        self.accuracy = accuracy
        self.distanceFilterM = distanceFilterM
        self.pausesAutomatically = pausesAutomatically
        self.activityHint = activityHint
        self.standardUpdatesInBackground = standardUpdatesInBackground
        self.standardUpdatesInForeground = standardUpdatesInForeground
        self.significantChange = significantChange
        self.visits = visits
    }

    /// Settings for an effective profile. `backgroundAllowed` is false when the user did not enable background
    /// collection (or lacks permission); background-only mechanisms are then turned off.
    public static func forProfile(
        _ profile: TrackingProfile, activity: MovementActivityHint = .other, backgroundAllowed: Bool,
        custom: CustomLocationSettings = CustomLocationSettings()
    ) -> LocationSettings {
        switch profile {
        case .lowPower:
            LocationSettings(
                accuracy: .hundredMeters, distanceFilterM: 200, pausesAutomatically: true, activityHint: activity,
                standardUpdatesInBackground: false, significantChange: backgroundAllowed, visits: backgroundAllowed)
        case .balanced:
            LocationSettings(
                accuracy: .hundredMeters, distanceFilterM: 50, pausesAutomatically: true, activityHint: activity,
                standardUpdatesInBackground: backgroundAllowed, significantChange: backgroundAllowed,
                visits: backgroundAllowed)
        case .drivingBalanced:
            LocationSettings(
                accuracy: .nearestTenMeters, distanceFilterM: 25, pausesAutomatically: true, activityHint: .automotive,
                standardUpdatesInBackground: backgroundAllowed, significantChange: backgroundAllowed,
                visits: backgroundAllowed)
        case .highAccuracy:
            LocationSettings(
                accuracy: .best, distanceFilterM: 10, pausesAutomatically: false,
                activityHint: activity == .other ? .otherNavigation : activity,
                standardUpdatesInBackground: backgroundAllowed, significantChange: backgroundAllowed,
                visits: backgroundAllowed)
        case .custom:
            LocationSettings(
                accuracy: custom.accuracy, distanceFilterM: custom.distanceFilterM,
                pausesAutomatically: custom.pausesAutomatically, activityHint: activity,
                standardUpdatesInBackground: backgroundAllowed, significantChange: backgroundAllowed,
                visits: backgroundAllowed)
        }
    }
}

public struct CustomLocationSettings: Codable, Sendable, Equatable {
    public var accuracy: LocationAccuracyLevel
    public var distanceFilterM: Double?
    public var pausesAutomatically: Bool

    public init(accuracy: LocationAccuracyLevel = .hundredMeters, distanceFilterM: Double? = 50, pausesAutomatically: Bool = true) {
        self.accuracy = accuracy
        self.distanceFilterM = distanceFilterM
        self.pausesAutomatically = pausesAutomatically
    }
}
