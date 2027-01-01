import Foundation

/// Build 235: een kleine cache met een vast maximum (LRU: bij een volle cache gaat de minst recent gebruikte eruit).
/// Pure logica, alleen Foundation (de zelftest compileert dit bestand los). Vervangt onbegrensde `static var`-woordenboeken
/// (trailer-id's, profielafbeeldingen in het menu, merkkleuren) die tijdens een lange sessie alleen groeiden.
/// Bedoeld voor kleine capaciteiten (tot enkele honderden): het bijwerken van de volgorde is lineair.
struct LRU235<Key: Hashable, Value> {
    let capacity: Int
    private var store: [Key: Value] = [:]
    /// Oudste eerst, nieuwste laatst
    private var order: [Key] = []

    init(capacity: Int) { self.capacity = Swift.max(1, capacity) }

    var count: Int { store.count }
    /// Sleutels, minst recent gebruikte eerst
    var keys: [Key] { order }

    /// Waarde opzoeken en als recent gebruikt markeren.
    mutating func get(_ key: Key) -> Value? {
        guard let v = store[key] else { return nil }
        touch(key)
        return v
    }

    /// Waarde opzoeken zonder de volgorde te wijzigen.
    func peek(_ key: Key) -> Value? { store[key] }

    func contains(_ key: Key) -> Bool { store[key] != nil }

    mutating func set(_ key: Key, _ value: Value) {
        if store[key] != nil {
            store[key] = value
            touch(key)
            return
        }
        store[key] = value
        order.append(key)
        while order.count > capacity {
            let oldest = order.removeFirst()
            store[oldest] = nil
        }
    }

    mutating func remove(_ key: Key) {
        guard store.removeValue(forKey: key) != nil else { return }
        if let i = order.firstIndex(of: key) { order.remove(at: i) }
    }

    mutating func removeAll() {
        store.removeAll()
        order.removeAll()
    }

    private mutating func touch(_ key: Key) {
        if let i = order.firstIndex(of: key) {
            if i == order.count - 1 { return }
            order.remove(at: i)
        }
        order.append(key)
    }
}

enum Cache235 {
    /// Is een bewaarde waarde van `at` nog bruikbaar na `ttl` seconden?
    static func isFresh(at: Date, now: Date, ttl: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < ttl
    }
}
