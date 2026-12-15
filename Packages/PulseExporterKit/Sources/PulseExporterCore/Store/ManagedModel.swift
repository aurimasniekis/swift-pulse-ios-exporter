import CoreData
import Foundation

/// Programmatic Core Data model. Defining it in code (instead of an `.xcdatamodeld`) keeps the package buildable
/// with plain `swift build`/`swift test` and makes every model version an explicit, reviewable value.
///
/// Migration policy: each released model version stays in `ModelVersions.all`, newest last. Opening a store created
/// by an older version runs `NSStagedMigrationManager` with one stage per consecutive pair. Never edit a released
/// version in place — add a new one.
public enum ModelVersions {
    public static let all: [ModelVersion] = [.v1]
    public static var current: ModelVersion { all[all.count - 1] }
}

public struct ModelVersion: Sendable {
    public let name: String
    public let build: @Sendable () -> NSManagedObjectModel

    public init(name: String, build: @escaping @Sendable () -> NSManagedObjectModel) {
        self.name = name
        self.build = build
    }

    public static let v1 = ModelVersion(name: "v1") { ModelBuilder.v1() }
}

/// Entity and attribute names, shared by the stores.
enum E {
    static let queuedEvent = "QueuedEvent"
    static let meta = "Meta"
    static let deliveryLog = "DeliveryLogEntry"
    static let geocodeCache = "GeocodeCacheEntry"
    static let zone = "Zone"
}

public enum ModelBuilder {
    public static func v1() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        model.versionIdentifiers = ["v1"]
        model.entities = [queuedEvent(), meta(), deliveryLog(), geocodeCache(), zone()]
        return model
    }

    static func queuedEvent() -> NSEntityDescription {
        let e = entity(E.queuedEvent)
        let id = attr("id", .UUIDAttributeType)
        let sequence = attr("sequence", .integer64AttributeType)
        let occurred = attr("occurredAtMicros", .integer64AttributeType)
        let status = attr("status", .integer16AttributeType, defaultValue: 0)
        let destination = attr("destination", .stringAttributeType, optional: true)
        e.properties = [
            id, sequence, occurred,
            attr("recordedAtMicros", .integer64AttributeType),
            attr("type", .stringAttributeType),
            attr("body", .binaryDataAttributeType),
            attr("bytes", .integer64AttributeType, defaultValue: 0),
            status,
            attr("attempts", .integer32AttributeType, defaultValue: 0),
            attr("lastError", .stringAttributeType, optional: true),
            attr("lastAttemptAtMicros", .integer64AttributeType, optional: true),
            attr("failedAtMicros", .integer64AttributeType, optional: true),
            destination,
        ]
        e.uniquenessConstraints = [["id"]]
        e.indexes = [
            NSFetchIndexDescription(
                name: "byQueueOrder",
                elements: [
                    NSFetchIndexElementDescription(property: status, collationType: .binary),
                    NSFetchIndexElementDescription(property: destination, collationType: .binary),
                    NSFetchIndexElementDescription(property: occurred, collationType: .binary),
                    NSFetchIndexElementDescription(property: sequence, collationType: .binary),
                ])
        ]
        return e
    }

    static func meta() -> NSEntityDescription {
        let e = entity(E.meta)
        e.properties = [
            attr("key", .stringAttributeType),
            attr("intValue", .integer64AttributeType, defaultValue: 0),
            attr("stringValue", .stringAttributeType, optional: true),
        ]
        e.uniquenessConstraints = [["key"]]
        return e
    }

    static func deliveryLog() -> NSEntityDescription {
        let e = entity(E.deliveryLog)
        let at = attr("atMicros", .integer64AttributeType)
        e.properties = [
            attr("id", .UUIDAttributeType),
            at,
            attr("eventId", .UUIDAttributeType, optional: true),
            attr("eventType", .stringAttributeType, optional: true),
            attr("outcome", .stringAttributeType),
            attr("httpStatus", .integer32AttributeType, defaultValue: 0),
            attr("message", .stringAttributeType, optional: true),
            attr("latencyMs", .integer64AttributeType, defaultValue: 0),
            attr("duplicate", .booleanAttributeType, defaultValue: false),
            attr("serverSequence", .integer64AttributeType, optional: true),
        ]
        e.indexes = [NSFetchIndexDescription(name: "byTime", elements: [NSFetchIndexElementDescription(property: at, collationType: .binary)])]
        return e
    }

    static func geocodeCache() -> NSEntityDescription {
        let e = entity(E.geocodeCache)
        e.properties = [
            attr("key", .stringAttributeType),
            attr("latitude", .doubleAttributeType),
            attr("longitude", .doubleAttributeType),
            attr("locale", .stringAttributeType, optional: true),
            attr("provider", .stringAttributeType),
            attr("place", .binaryDataAttributeType, optional: true),
            attr("resultCount", .integer32AttributeType, defaultValue: 0),
            attr("fetchedAtMicros", .integer64AttributeType),
            attr("lastUsedAtMicros", .integer64AttributeType),
        ]
        e.uniquenessConstraints = [["key"]]
        return e
    }

    static func zone() -> NSEntityDescription {
        let e = entity(E.zone)
        e.properties = [
            attr("id", .UUIDAttributeType),
            attr("name", .stringAttributeType),
            attr("latitude", .doubleAttributeType),
            attr("longitude", .doubleAttributeType),
            attr("radiusM", .doubleAttributeType),
            attr("enabled", .booleanAttributeType, defaultValue: true),
            attr("notifyOnEntry", .booleanAttributeType, defaultValue: true),
            attr("notifyOnExit", .booleanAttributeType, defaultValue: true),
            attr("createdAtMicros", .integer64AttributeType),
            attr("lastState", .integer16AttributeType, defaultValue: 0),
            attr("lastStateAtMicros", .integer64AttributeType, optional: true),
        ]
        e.uniquenessConstraints = [["id"]]
        return e
    }

    static func entity(_ name: String) -> NSEntityDescription {
        let e = NSEntityDescription()
        e.name = name
        e.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        return e
    }

    static func attr(
        _ name: String, _ type: NSAttributeType, optional: Bool = false, defaultValue: Any? = nil
    ) -> NSAttributeDescription {
        let a = NSAttributeDescription()
        a.name = name
        a.attributeType = type
        a.isOptional = optional
        if let defaultValue { a.defaultValue = defaultValue }
        return a
    }
}
