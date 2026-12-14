import HealthKit

struct Health {
    let store = HKHealthStore()
    let heart = HKQuantityType(.heartRate)
    let energy = HKQuantityType(.activeEnergyBurned)
    let workout = HKObjectType.workoutType()
    let bpm = HKUnit.count().unitDivided(by:.minute())
    func authorize(record: Bool = false) async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw NSError(domain:"Rally",code:1,userInfo:[NSLocalizedDescriptionKey:"此设备无法使用健康数据"])
        }
        try await store.requestAuthorization(toShare:record ? [workout,energy] : [], read:[heart,energy,workout])
    }
}

extension Health {
    // Only read samples linked to the workout that we just finished.
    func enrich(_ live: Report, from saved: HKWorkout) async -> Report {
        var result = live
        result.healthID = saved.uuid
        let filter = HKQuery.predicateForObjects(from:saved)
        func samples(_ type: HKQuantityType) async throws -> [HKQuantitySample] {
            let query = HKSampleQueryDescriptor(predicates:[.quantitySample(type:type,predicate:filter)],
                                                 sortDescriptors:[SortDescriptor(\HKQuantitySample.startDate)])
            return try await query.result(for:store)
        }
        if let values = try? await samples(heart) {
            let rates = values.filter { live.start <= $0.startDate && $0.startDate < live.end }
                .map { Beat(time:$0.startDate,bpm:$0.quantity.doubleValue(for:bpm)) }
            if rates.count >= live.beats.count { result.beats = rates }
        }
        if let values = try? await samples(energy), !values.isEmpty {
            let burns = values.map { Burn(start:$0.startDate,end:$0.endDate,kcal:$0.quantity.doubleValue(for:.kilocalorie())) }
            let sum = burns.reduce(0.0) { $0 + $1.portion(live.start,live.end) }
            let expected = saved.statistics(for:energy)?.sumQuantity()?.doubleValue(for:.kilocalorie()) ?? live.total.kcal ?? sum
            if abs(sum-expected) < 0.5 || live.burns.isEmpty { result.burns = burns }
        }
        return result
    }
}
