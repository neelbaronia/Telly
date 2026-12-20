import Foundation

/// Most recently selected TV first. Move a row only after explicit selection
/// or after successful pairing. Keep a single credential set per address.
struct TVLibrary {
    typealias Row = [String: Any]
    private(set) var rows: [Row] = []

    init() {}

    init(record: Row) throws {
        // Original releases stored one bare Keychain row.
        rows = record["devices"] as? [Row] ?? [record]
        guard rows.allSatisfy({ Self.host($0) != nil }) else { throw Failure.invalid }
    }

    var record: Row { ["devices": rows] }
    var active: Row? { rows.first }
    var hasGoogleTV: Bool {
        rows.contains { ($0["session"] as? [String: String])?["fingerprint"] != nil }
    }
    var otherDevices: [[String: String]] {
        rows.dropFirst().compactMap { row in
            guard let host = Self.host(row), let model = row["model"] as? String else { return nil }
            return ["model": model, "host": host]
        }
    }
    var currentForUI: Row? {
        guard var row = active else { return nil }
        row.removeValue(forKey: "credentials")
        return row
    }

    mutating func save(_ value: Row) throws {
        guard let host = Self.host(value) else { throw Failure.invalid }
        rows.removeAll { Self.host($0) == host }
        rows.insert(value, at: 0)
    }

    mutating func select(host: String) throws {
        guard let index = rows.firstIndex(where: { Self.host($0) == host }) else { throw Failure.invalid }
        let row = rows.remove(at: index)
        rows.insert(row, at: 0)
    }

    mutating func forgetCurrent() {
        if !rows.isEmpty { rows.removeFirst() }
    }

    private static func host(_ row: Row) -> String? {
        guard let session = row["session"] as? [String: String], let host = session["host"],
              TVAddress.isPrivateIPv4(host) else { return nil }
        return host
    }

    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? { "No matching TV in Keychain." }
    }
}
