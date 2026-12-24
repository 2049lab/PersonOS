import CloudKit
import CryptoKit
import Foundation
import Security

/// Access CloudKit only through a build provisioned for this exact private container.
struct AppleCloudKit {
    static let containerID = "iCloud.com.galapand.personos.context"
    static var available: Bool {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil else { return false }
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let containers = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.icloud-container-identifiers" as CFString, nil
              ) as? [String],
              let services = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.icloud-services" as CFString, nil
              ) as? [String] else { return false }
        return containers.contains(containerID) && services.contains("CloudKit")
        #elseif os(iOS) && PERSONOS_ICLOUD && !targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private let container: CKContainer
    private let zone = CKRecordZone.ID(zoneName: "PersonSpaceV1", ownerName: CKCurrentUserDefaultName)
    private var database: CKDatabase { container.privateCloudDatabase }

    init() throws {
        guard Self.available else { throw AppleSyncError.unavailable }
        container = CKContainer(identifier: Self.containerID)
    }

    func owner() async throws -> String {
        guard try await container.accountStatus() == .available else { throw AppleSyncError.account }
        let record = try await container.userRecordID()
        guard !record.recordName.isEmpty else { throw AppleSyncError.account }
        let key = "\(Self.containerID)-\(record.recordName)"
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func prepareZone() async throws {
        do { _ = try await database.recordZone(for: zone) }
        catch let error as CKError where error.code == .zoneNotFound {
            if error.userInfo[CKErrorUserDidResetEncryptedDataKey] != nil { throw AppleSyncError.staleZone }
            try Task.checkCancellation()
            _ = try await database.save(CKRecordZone(zoneID: zone))
        }
    }

    func pull(_ state: AppleReplica) async throws -> AppleReplica {
        if state.cursor == nil { try await prepareZone() }
        let token = try state.cursor.flatMap {
            try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        do { return try await changes(in: state, since: token) }
        catch let error as CKError where error.code == .changeTokenExpired && token != nil {
            return try await changes(in: state, since: nil)
        }
    }

    private func changes(in state: AppleReplica, since initial: CKServerChangeToken?) async throws -> AppleReplica {
        var token = initial
        var next = state
        var modifications = [UUID: AppleRevision]()
        var removed = Set<UUID>()
        while true {
            try Task.checkCancellation()
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, resultsLimit: 100)
            for (_, result) in page.modificationResultsByID {
                let value = try decode(result.get().record)
                modifications[value.id] = value
                removed.remove(value.id)
            }
            for deletion in page.deletions {
                if let id = UUID(uuidString: deletion.recordID.recordName) {
                    modifications[id] = nil
                    removed.insert(id)
                }
            }
            token = page.changeToken
            if !page.moreComing {
                next.merge(Array(modifications.values), removed: Array(removed), full: initial == nil)
                next.cursor = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                return next
            }
        }
    }

    private func decode(_ record: CKRecord) throws -> AppleRevision {
        guard record.recordType == "PersonTextV1",
              let data = record.encryptedValues["payload"] as? Data else { throw AppleSyncError.invalid }
        let value = try PropertyListDecoder().decode(AppleRevision.self, from: data)
        guard value.id.uuidString == record.recordID.recordName else { throw AppleSyncError.invalid }
        try value.validate()
        return value
    }

    /// Refresh CKRecord system fields, then let CloudKit compare the server change tag atomically.
    func push(_ edits: [AppleEdit], account: String) async throws -> [AppleRevision] {
        let ids = edits.map { CKRecord.ID(recordName: $0.id.uuidString, zoneID: zone) }
        let current = try await database.records(for: ids)
        var receipts: [AppleRevision] = []
        var toSave: [CKRecord] = []
        for (id, edit) in zip(ids, edits) {
            guard let found = current[id] else { throw AppleSyncError.invalid }
            let record: CKRecord
            switch found {
            case .success(let currentRecord):
                record = currentRecord
                let prior = try decode(record)
                if prior.version != edit.base {
                    receipts.append(prior)
                    continue
                }
            case .failure(let error):
                guard (error as? CKError)?.code == .unknownItem else { throw error }
                guard edit.base == nil else { throw AppleSyncError.changed }
                record = CKRecord(recordType: "PersonTextV1", recordID: id)
            }
            record.encryptedValues["payload"] = try PropertyListEncoder().encode(edit.next) as NSData
            toSave.append(record)
        }
        guard !toSave.isEmpty else { return receipts }
        guard try await owner() == account else { throw AppleSyncError.switched }
        try Task.checkCancellation()
        let result = try await database.modifyRecords(saving: toSave, deleting: [],
                                                       savePolicy: .ifServerRecordUnchanged, atomically: false)
        for item in toSave {
            guard let written = result.saveResults[item.recordID] else { throw AppleSyncError.invalid }
            do { receipts.append(try decode(written.get())) }
            catch let error as CKError where error.code == .serverRecordChanged {
                guard let conflicting = error.serverRecord else { throw AppleSyncError.changed }
                receipts.append(try decode(conflicting))
            }
        }
        return receipts
    }
}
