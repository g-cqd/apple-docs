import AemiJSONCore
import OrderedCollections

extension JSONValue {
    subscript(_ key: String) -> JSONValue? {
        guard case .object(let dict) = self else { return nil }
        return dict[key]
    }

    var stringValue: String? {
        guard case .string(let s) = self else { return nil }
        return s
    }

    var intValue: Int64? {
        guard case .int(let n) = self else { return nil }
        return n
    }
}
