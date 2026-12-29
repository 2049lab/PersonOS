import HealthKit
import CoreLocation

extension PhoneHealthType {
    func reading(_ sample: HKSample, store: HKHealthStore, expanded: Bool) async throws -> HealthReading {
        let source = sample.sourceRevision.source
        var row = HealthReading(id: sample.uuid.uuidString, start: sample.startDate.timeIntervalSince1970,
                                end: sample.endDate.timeIntervalSince1970, source: source.name, value: title)
        var fields = ["来源应用": source.bundleIdentifier]
        fields["设备"] = sample.device?.model ?? sample.sourceRevision.productType
        for (key, item) in sample.metadata ?? [:] {
            if let s = item as? String { fields[key] = s }
            else if let n = item as? NSNumber { fields[key] = n.stringValue }
            else if let d = item as? Date { fields[key] = d.ISO8601Format() }
            else if let q = item as? HKQuantity { fields[key] = q.description }
        }
        if let q = sample as? HKQuantitySample, let unit {
            let u = HKUnit(from: unit)
            guard q.quantity.is(compatibleWith: u) else { throw LinkFailure("请检查健康数据单位。") }
            row.number = q.quantity.doubleValue(for: u)
            row.unit = unit
            if q.count > 1 {
                fields["读数"] = String(q.count)
                if expanded {
                    let descriptor = HKQuantitySeriesSampleQueryDescriptor(
                        predicate: .quantitySample(type: q.quantityType, predicate: HKQuery.predicateForObject(with: q.uuid)))
                    row.columns = ["开始", "结束", unit]
                    row.points = []
                    for try await point in descriptor.results(for: store) {
                        try Task.checkCancellation()
                        row.points?.append([point.dateInterval.start.timeIntervalSince1970,
                                            point.dateInterval.end.timeIntervalSince1970, point.quantity.doubleValue(for: u)])
                    }
                }
            }
        } else if let c = sample as? HKCategorySample {
            fields["分类值"] = String(c.value)
            row.value = category(c)
        } else if let w = sample as? HKWorkout {
            row.value = "\(workoutName(w.workoutActivityType)) · \(Int(w.duration / 60)) 分钟"
            fields["活动类型"] = String(w.workoutActivityType.rawValue)
            fields["时长（秒）"] = String(w.duration)
            for (kind, stats) in w.allStatistics {
                let q = kind.aggregationStyle == .cumulative ? stats.sumQuantity() : stats.averageQuantity()
                fields[kind.identifier] = q?.description
            }
            for (i, activity) in w.workoutActivities.enumerated() {
                fields["分段 \(i + 1)"] = "\(activity.workoutConfiguration.activityType.rawValue) · \(activity.startDate.ISO8601Format()) · \(activity.duration)s"
            }
            for (i, event) in (w.workoutEvents ?? []).enumerated() {
                fields["事件 \(i + 1)"] = "\(event.type.rawValue) · \(event.dateInterval.start.ISO8601Format()) · \(event.dateInterval.duration)s"
            }
        } else if let c = sample as? HKCorrelation {
            let components = c.objects.compactMap { $0 as? HKQuantitySample }.sorted { $0.startDate < $1.startDate }
            for object in components {
                fields[object.uuid.uuidString] = "\(object.quantityType.identifier) · \(object.quantity)"
            }
            row.value = components.map { $0.quantity.description }.joined(separator: " · ")
        } else if let m = sample as? HKStateOfMind {
            row.number = m.valence
            row.unit = "愉悦度"
            fields["类型"] = String(m.kind.rawValue)
            fields["标签"] = m.labels.map { String($0.rawValue) }.joined(separator: ", ")
            fields["关联"] = m.associations.map { String($0.rawValue) }.joined(separator: ", ")
        } else if let a = sample as? HKScoredAssessment {
            row.value = "\(a.score) 分"
            if let g = a as? HKGAD7Assessment { fields["选项"] = g.answers.map { String($0.rawValue) }.joined(separator: ", ") }
            if let p = a as? HKPHQ9Assessment { fields["选项"] = p.answers.map { String($0.rawValue) }.joined(separator: ", ") }
        } else if let a = sample as? HKAudiogramSample {
            for point in a.sensitivityPoints {
                if #available(iOS 18.1, *) {
                    fields[point.frequency.description] = point.tests.map {
                        "\($0.side.rawValue) · \($0.sensitivity) · \($0.type.rawValue) · \($0.masked)"
                    }.joined(separator: " / ")
                } else {
                    fields[point.frequency.description] = [point.leftEarSensitivity, point.rightEarSensitivity]
                        .map { $0?.description ?? "—" }.joined(separator: " / ")
                }
            }
        } else {
            try await series(sample, store, expanded, &row, &fields)
        }
        row.details = fields
        return row
    }

    private func category(_ item: HKCategorySample) -> String {
        if id == HKCategoryTypeIdentifier.sleepAnalysis.rawValue {
            let stage = [0: "卧床", 1: "睡眠", 2: "清醒", 3: "核心睡眠", 4: "深度睡眠", 5: "快速眼动"][item.value]
            return "\(stage ?? "阶段 \(item.value)") · \(Int(item.endDate.timeIntervalSince(item.startDate) / 60)) 分钟"
        }
        return "\(title) · \(item.value)"
    }

    private func workoutName(_ activity: HKWorkoutActivityType) -> String {
        switch activity {
        case .running: "跑步"
        case .walking: "步行"
        case .cycling: "骑行"
        case .swimming: "游泳"
        case .hiking: "徒步"
        case .yoga: "瑜伽"
        case .traditionalStrengthTraining: "力量训练"
        default: "体能训练 \(activity.rawValue)"
        }
    }

    private func series(_ sample: HKSample, _ store: HKHealthStore, _ expanded: Bool,
                        _ row: inout HealthReading, _ fields: inout [String: String]) async throws {
        if let e = sample as? HKElectrocardiogram {
            fields["平均心率"] = e.averageHeartRate?.description
            fields["采样频率"] = e.samplingFrequency?.description
            fields["分类"] = String(e.classification.rawValue)
            fields["症状"] = String(e.symptomsStatus.rawValue)
            row.value = "\(e.numberOfVoltageMeasurements) 个测量点"
            guard expanded else { return }
            row.columns = ["秒", "µV"]
            row.points = []
            for try await measurement in HKElectrocardiogramQueryDescriptor(e).results(for: store) {
                try Task.checkCancellation()
                if let voltage = measurement.quantity(for: .appleWatchSimilarToLeadI) {
                    row.points?.append([measurement.timeSinceSampleStart, voltage.doubleValue(for: .voltUnit(with: .micro))])
                }
            }
        } else if let h = sample as? HKHeartbeatSeriesSample {
            row.value = "\(h.count) 次心跳"
            guard expanded else { return }
            row.columns = ["秒", "此前有间断"]
            row.points = []
            for try await beat in HKHeartbeatSeriesQueryDescriptor(h).results(for: store) {
                try Task.checkCancellation()
                row.points?.append([beat.timeIntervalSinceStart, beat.precededByGap ? 1 : 0])
            }
        } else if let r = sample as? HKWorkoutRoute {
            row.value = "\(r.count) 个定位点"
            guard expanded else { return }
            row.columns = ["时间", "纬度", "经度", "海拔", "水平精度", "垂直精度", "速度", "方向"]
            row.points = []
            for try await location in HKWorkoutRouteQueryDescriptor(r).results(for: store) {
                try Task.checkCancellation()
                row.points?.append([location.timestamp.timeIntervalSince1970, location.coordinate.latitude,
                                    location.coordinate.longitude, location.altitude, location.horizontalAccuracy,
                                    location.verticalAccuracy, location.speed, location.course])
            }
        } else { throw LinkFailure("当前系统暂不支持这种健康记录。") }
    }
}
