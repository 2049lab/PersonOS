import CryptoKit
import HealthKit

struct HealthPage {
    var delta: HealthDelta
    var cursor: Data?
    var more = false
}

extension PhoneHealthType {
    func recent(_ store: HKHealthStore) async throws -> [HealthReading] {
        guard let type = object as? HKSampleType else {
            return try await snapshot(store).sorted { $0.start > $1.start }
        }
        let query = HKSampleQueryDescriptor(predicates: [.sample(type: type)],
                                            sortDescriptors: [SortDescriptor(\HKSample.startDate, order: .reverse)], limit: 30)
        var rows = [HealthReading]()
        for sample in try await query.result(for: store) {
            try Task.checkCancellation()
            rows.append(try await reading(sample, store: store, expanded: false))
        }
        return rows
    }

    func page(_ store: HKHealthStore, after cursor: Data?) async throws -> HealthPage {
        guard let type = object as? HKSampleType else {
            let values = try await snapshot(store)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let digest = Data(SHA256.hash(data: try encoder.encode(values.sorted { $0.id < $1.id })))
            let changed = cursor != digest && !values.isEmpty
            return HealthPage(delta: .init(type: id, title: title, added: changed ? values : [], replace: changed),
                              cursor: changed ? digest : cursor)
        }
        let anchor = try cursor.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) }
        let limit = (type is HKSeriesType || type is HKElectrocardiogramType) ? 1 : 128
        let query = HKAnchoredObjectQueryDescriptor(predicates: [.sample(type: type)], anchor: anchor, limit: limit)
        let changes = try await query.result(for: store)
        var rows = [HealthReading]()
        for sample in changes.addedSamples {
            try Task.checkCancellation()
            rows.append(try await reading(sample, store: store, expanded: true))
        }
        let deleted = changes.deletedObjects.map { $0.uuid.uuidString }
        let next = try NSKeyedArchiver.archivedData(withRootObject: changes.newAnchor, requiringSecureCoding: true)
        return HealthPage(delta: .init(type: id, title: title, added: rows, deleted: deleted), cursor: next,
                          more: !rows.isEmpty || !deleted.isEmpty)
    }

    private func snapshot(_ store: HKHealthStore) async throws -> [HealthReading] {
        if object is HKCharacteristicType {
            do {
                let value: String
                switch id {
                case HKCharacteristicTypeIdentifier.dateOfBirth.rawValue:
                    let d = try store.dateOfBirthComponents()
                    value = [d.year, d.month, d.day].map { $0.map(String.init) ?? "—" }.joined(separator: "-")
                case HKCharacteristicTypeIdentifier.biologicalSex.rawValue:
                    value = [0: "未设定", 1: "女", 2: "男", 3: "其他"][try store.biologicalSex().biologicalSex.rawValue] ?? "未知"
                case HKCharacteristicTypeIdentifier.bloodType.rawValue:
                    value = [0: "未设定", 1: "A+", 2: "A−", 3: "B+", 4: "B−", 5: "AB+", 6: "AB−",
                             7: "O+", 8: "O−"][try store.bloodType().bloodType.rawValue] ?? "未知"
                case HKCharacteristicTypeIdentifier.fitzpatrickSkinType.rawValue:
                    value = String(try store.fitzpatrickSkinType().skinType.rawValue)
                case HKCharacteristicTypeIdentifier.wheelchairUse.rawValue:
                    value = [0: "未设定", 1: "否", 2: "是"][try store.wheelchairUse().wheelchairUse.rawValue] ?? "未知"
                case HKCharacteristicTypeIdentifier.activityMoveMode.rawValue:
                    value = String(try store.activityMoveMode().activityMoveMode.rawValue)
                default: throw LinkFailure()
                }
                return [.init(id: id, start: 0, end: 0, source: "Apple 健康", value: value)]
            } catch let e as HKError where e.code == .errorNoData || e.code == .errorAuthorizationDenied { return [] }
        }
        if object is HKActivitySummaryType {
            let calendar = Calendar.current
            let rings = try await HKActivitySummaryQueryDescriptor(predicate: nil).result(for: store)
            return rings.compactMap { ring in
                let parts = ring.dateComponents(for: calendar)
                guard let date = calendar.date(from: parts) else { return nil }
                let stamp = date.timeIntervalSince1970
                let day = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
                return HealthReading(id: day, start: stamp, end: stamp, source: "健身",
                    value: "\(ring.activeEnergyBurned) · \(ring.appleExerciseTime) · \(ring.appleStandHours)",
                    details: ["活动能量": ring.activeEnergyBurned.description, "能量目标": ring.activeEnergyBurnedGoal.description,
                              "活动时间": ring.appleMoveTime.description, "时间目标": ring.appleMoveTimeGoal.description,
                              "锻炼": ring.appleExerciseTime.description, "站立": ring.appleStandHours.description,
                              "锻炼目标": ring.exerciseTimeGoal?.description ?? "—", "站立目标": ring.standHoursGoal?.description ?? "—",
                              "暂停": ring.isPaused ? "是" : "否"])
            }
        }
        throw LinkFailure("此设备无法读取该健康项目。")
    }
}
