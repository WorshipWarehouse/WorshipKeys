import Foundation

/// Structural preflight before Codable admission. Codable's keyed containers cannot
/// expose duplicate keys, and enum-keyed containers cannot expose unknown keys.
/// Syntax/types are still validated by JSONDecoder (or JSONSerialization for opaque
/// extension fragments). No file I/O, mutation of input, or execution occurs here.
struct JSONAdmission {
    private let bytes: [UInt8]
    private var position = 0

    static func validate(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { throw ModelError.invalid }
        do {
            var scanner = JSONAdmission(bytes: Array(data))
            try scanner.value(depth: 0)
            scanner.whitespace()
            guard scanner.position == scanner.bytes.count else { throw ModelError.invalid }
        } catch {
            throw ModelError.invalid
        }
    }

    private mutating func whitespace() {
        while position < bytes.count && [9, 10, 13, 32].contains(bytes[position]) { position += 1 }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        whitespace()
        guard position < bytes.count, bytes[position] == byte else { return false }
        position += 1
        return true
    }

    private mutating func string() throws -> String {
        whitespace()
        let start = position
        guard position < bytes.count, bytes[position] == 34 else { throw ModelError.invalid }
        position += 1
        while position < bytes.count {
            if bytes[position] == 34 {
                position += 1
                return try JSONDecoder().decode(String.self, from: Data(bytes[start..<position]))
            }
            if bytes[position] == 92 { position += 1 }
            position += 1
        }
        throw ModelError.invalid
    }

    private mutating func value(depth: Int) throws {
        guard depth <= 64 else { throw ModelError.invalid }
        whitespace()
        guard position < bytes.count else { throw ModelError.invalid }
        switch bytes[position] {
        case 123: // object
            position += 1
            if consume(125) { return }
            var keys: Set<String> = []
            while true {
                let key = try string()
                guard keys.insert(key).inserted, consume(58) else { throw ModelError.invalid }
                try value(depth: depth + 1)
                if consume(125) { return }
                guard consume(44) else { throw ModelError.invalid }
            }
        case 91: // array
            position += 1
            if consume(93) { return }
            while true {
                try value(depth: depth + 1)
                if consume(93) { return }
                guard consume(44) else { throw ModelError.invalid }
            }
        case 34:
            _ = try string()
        default:
            let start = position
            while position < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[position]) {
                position += 1
            }
            guard position > start else { throw ModelError.invalid }
        }
    }
}
