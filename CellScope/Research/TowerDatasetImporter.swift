import Foundation

struct TowerRecord: Codable, Hashable, Sendable {
    var name: String?
    var position: GeoPoint
    var radio: String?
    var mcc: Int?
    var mnc: Int?
    var areaCode: Int?
    var cellID: Int?
    var pci: Int?
    /// Coverage radius estimate in metres, as published in the dataset.
    var range: Double?
    var samples: Int?
    /// Average signal in dBm, as published in the dataset.
    var averageSignal: Double?
}

struct TowerImportResult: Sendable {
    var towers: [TowerRecord] = []
    var rowsRead = 0
    var rowsInvalid = 0
    var rowsOutsideArea = 0
    var rowsOtherNetwork = 0
    /// True when the limit was hit and later rows were not read.
    var truncated = false
}

/// Streams CSV tower datasets such as OpenCelliD country files, which can hold millions of rows.
enum TowerDatasetImporter {
    struct Area: Sendable {
        var center: GeoPoint
        var radius: Double
    }

    enum Failure: Error, Equatable, LocalizedError {
        case unreadable, compressed, missingColumns, noRows

        var errorDescription: String? {
            switch self {
            case .unreadable: "The file could not be read."
            case .compressed: "This file is compressed. Extract the .csv first, then import it."
            case .missingColumns: "No latitude and longitude columns found. Expected a header row, or OpenCelliD's 14-column layout."
            case .noRows: "The file contains no data rows."
            }
        }
    }

    /// Column order of OpenCelliD downloads, which have no header row.
    static let openCelliD = ["radio", "mcc", "net", "area", "cell", "unit", "lon", "lat", "range", "samples", "changeable", "created", "updated", "averagesignal"]

    private static let aliases: [String: [String]] = [
        "lat": ["lat", "latitude"],
        "lon": ["lon", "lng", "long", "longitude"],
        "name": ["name", "site", "sitename", "label"],
        "radio": ["radio", "technology", "tech", "rat"],
        "mcc": ["mcc"],
        "net": ["net", "mnc"],
        "area": ["area", "tac", "lac"],
        "cell": ["cell", "cellid", "cid", "eci", "nci"],
        "pci": ["pci", "unit"],
        "range": ["range", "radius"],
        "samples": ["samples"],
        "signal": ["averagesignal", "signal", "rsrp"],
    ]

    static func load(url: URL, area: Area?, network: NetworkCode? = nil, limit: Int = 5000) throws -> TowerImportResult {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Failure.unreadable }
        defer { try? handle.close() }
        var parser = Parser(area: area, network: network, limit: limit)
        var carry = Data(), first = true
        while !parser.isFull, let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            if first, chunk.starts(with: [0x1F, 0x8B]) || chunk.starts(with: [0x50, 0x4B]) { throw Failure.compressed }
            first = false
            carry.append(chunk)
            guard let lastNewline = carry.lastIndex(of: 0x0A) else { continue }
            for line in carry[..<lastNewline].split(separator: 0x0A) { try parser.consume(String(decoding: line, as: UTF8.self)) }
            carry = Data(carry[carry.index(after: lastNewline)...])
            try Task.checkCancellation()
        }
        if !carry.isEmpty { try parser.consume(String(decoding: carry, as: UTF8.self)) }
        return try parser.finish()
    }

    static func parse(_ text: String, area: Area? = nil, network: NetworkCode? = nil, limit: Int = 5000) throws -> TowerImportResult {
        var parser = Parser(area: area, network: network, limit: limit)
        for line in text.split(whereSeparator: \.isNewline) { try parser.consume(String(line)) }
        return try parser.finish()
    }

    private struct Parser {
        let area: Area?
        let network: NetworkCode?
        let limit: Int
        var result = TowerImportResult()
        var columns: [String: Int]?
        var isFull: Bool { result.truncated }

        init(area: Area?, network: NetworkCode?, limit: Int) {
            self.area = area
            self.network = network
            self.limit = limit
        }

        mutating func consume(_ raw: String) throws {
            guard !isFull else { return }
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r\u{FEFF} "))
            guard !line.isEmpty else { return }
            let fields = TowerDatasetImporter.splitCSV(line)
            guard let columns else {
                self.columns = try resolveHeader(fields)
                if Double(fields[0]) == nil, self.columns?["headerless"] == nil { return }
                return try consume(line)
            }

            result.rowsRead += 1
            func text(_ key: String) -> String? {
                guard let i = columns[key], i < fields.count, !fields[i].isEmpty else { return nil }
                return fields[i]
            }
            // Datasets use -1 (and OpenCelliD 0 for some fields) to mean "unknown".
            func int(_ key: String, unknown: Int = -1) -> Int? { text(key).flatMap { Int($0) }.flatMap { $0 <= unknown ? nil : $0 } }

            guard let lat = text("lat").flatMap(Double.init), let lon = text("lon").flatMap(Double.init) else { result.rowsInvalid += 1; return }
            let point = GeoPoint(latitude: lat, longitude: lon)
            guard point.isValid, !(lat == 0 && lon == 0) else { result.rowsInvalid += 1; return }
            if let area, area.center.distance(to: point) > area.radius { result.rowsOutsideArea += 1; return }
            // Rows that do not name a network are kept: they may still be the user's.
            if let network, let mcc = int("mcc"), let mnc = int("net"), NetworkCode(mcc: mcc, mnc: mnc) != network { result.rowsOtherNetwork += 1; return }
            guard result.towers.count < limit else { result.truncated = true; return }

            result.towers.append(TowerRecord(
                name: text("name"), position: point, radio: text("radio"),
                mcc: int("mcc"), mnc: int("net"), areaCode: int("area"), cellID: int("cell"), pci: int("pci"),
                range: text("range").flatMap(Double.init).flatMap { $0 > 0 ? $0 : nil },
                samples: int("samples"),
                averageSignal: text("signal").flatMap(Double.init).flatMap { $0 < 0 ? $0 : nil }
            ))
        }

        func finish() throws -> TowerImportResult {
            guard columns != nil, result.rowsRead > 0 else { throw Failure.noRows }
            return result
        }

        private func resolveHeader(_ fields: [String]) throws -> [String: Int] {
            let names = fields.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
            var map = index(names)
            if map["lat"] != nil, map["lon"] != nil { return map }
            // No header: accept only an exact OpenCelliD shape, otherwise the columns would be a guess.
            guard fields.count == 14, Double(fields[6]) != nil, Double(fields[7]) != nil, Int(fields[1]) != nil else { throw Failure.missingColumns }
            map = index(TowerDatasetImporter.openCelliD)
            map["headerless"] = 1
            return map
        }

        private func index(_ names: [String]) -> [String: Int] {
            var map: [String: Int] = [:]
            for (key, options) in TowerDatasetImporter.aliases {
                if let i = options.lazy.compactMap({ names.firstIndex(of: $0) }).first { map[key] = i }
            }
            return map
        }
    }

    /// Splits one CSV line, honouring quotes. Quoted line breaks are not supported.
    static func splitCSV(_ line: String) -> [String] {
        guard line.contains("\"") else {
            return line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        var fields: [String] = [], current = "", quoted = false
        var it = line.makeIterator(), pending: Character?
        while let c = pending ?? it.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let n = it.next() { if n == "\"" { current.append("\"") } else { quoted = false; pending = n } } else { quoted = false }
                } else { current.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { fields.append(current.trimmingCharacters(in: .whitespaces)); current = "" }
            else { current.append(c) }
        }
        fields.append(current.trimmingCharacters(in: .whitespaces))
        return fields
    }
}
