import Foundation
import SwiftUI

// Lenient decoding: one malformed field or list item must not blank a whole screen (2026-12-05: a past food day showed
// "Nothing logged" because one log's health_score.parts came back as the string "[]"; Codable throws on a present but
// wrongly typed field, so the whole FoodDay failed).
//
//  - @LossyArray var xs: [T]            a list: items that fail are skipped; missing / null / not a list = []
//  - @LossyOptionalArray var xs: [T]?   the same, but missing / null / not a list = nil
//  - @LossyOptional var x: T?           a nested object: missing / null / malformed = nil
//  - @LossyDictionary var d: [String: T] an object of values: entries that fail are skipped; missing / null = [:]
//  - container.lossyArray / lossyDictionary for hand-written init(from:)
//
// Each wrapper encodes as its plain value (a nil LossyOptional / LossyOptionalArray leaves the key out), so the files
// the app writes back (food_day.json ...) look as before. Wrapped optionals need an explicit `= nil` to keep the
// memberwise init's default.

/// Decodes any one JSON value and throws it away: lets an unkeyed container step past an element that failed.
struct LenientSkip: Decodable {
    init(from decoder: Decoder) throws {}
}

/// A coding key for any string (dictionaries decoded entry by entry).
struct LenientKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; intValue = nil }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

enum Lenient {
    /// A dropped item or field (logged to analysis.app_error, #1062; debug builds print it; the rest of the response still shows).
    static func dropped(_ error: Error) {
        AppErrors.shared.record("dropped", message: describe(error))
        #if DEBUG
        print("Lenient: dropped", describe(error))
        #endif
    }

    /// Decodes the elements of an unkeyed container one by one, skipping the ones that fail.
    static func elements<T: Decodable>(_ type: T.Type, from decoder: Decoder) throws -> [T] {
        var c = try decoder.unkeyedContainer()
        var out: [T] = []
        while !c.isAtEnd {
            let before = c.currentIndex
            do {
                out.append(try c.decode(T.self))
            } catch {
                dropped(error)
                _ = try? c.decode(LenientSkip.self)
                if c.currentIndex == before { break }   // couldn't step past it: keep what decoded
            }
        }
        return out
    }

    /// A top-level list (an RPC returning a JSON array), skipping items that fail. Throws only when it isn't a list.
    static func array<T: Decodable>(_ type: T.Type, from data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> [T] {
        try decoder.decode(LossyArray<T>.self, from: data).wrappedValue
    }

    /// A decoding error in words, with where it happened: "logs[2].health_score.parts: expected an array, found a string".
    static func describe(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        func path(_ p: [CodingKey]) -> String {
            var s = ""
            for k in p {
                if let i = k.intValue { s += "[\(i)]" } else { s += (s.isEmpty ? "" : ".") + k.stringValue }
            }
            return s.isEmpty ? "the response" : s
        }
        switch e {
        case let .typeMismatch(type, ctx):
            return "\(path(ctx.codingPath)): expected \(type) (\(ctx.debugDescription))"
        case let .valueNotFound(type, ctx):
            return "\(path(ctx.codingPath)): missing \(type)"
        case let .keyNotFound(key, ctx):
            return "\(path(ctx.codingPath + [key])): missing"
        case let .dataCorrupted(ctx):
            return "\(path(ctx.codingPath)): \(ctx.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }
}

// MARK: - [T]: bad items skipped

@propertyWrapper
struct LossyArray<Element: Decodable>: Decodable {
    var wrappedValue: [Element]

    init(wrappedValue: [Element]) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        wrappedValue = try Lenient.elements(Element.self, from: decoder)
    }
}

extension LossyArray: Encodable where Element: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

extension LossyArray: Equatable where Element: Equatable {
    static func == (a: LossyArray, b: LossyArray) -> Bool { a.wrappedValue == b.wrappedValue }
}

extension LossyArray: Hashable where Element: Hashable {
    func hash(into h: inout Hasher) { h.combine(wrappedValue) }
}

// MARK: - [T]?: bad items skipped, not a list = nil

@propertyWrapper
struct LossyOptionalArray<Element: Decodable>: Decodable {
    var wrappedValue: [Element]?

    init(wrappedValue: [Element]?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        do {
            wrappedValue = try Lenient.elements(Element.self, from: decoder)
        } catch {
            if let c = try? decoder.singleValueContainer(), c.decodeNil() { wrappedValue = nil; return }
            Lenient.dropped(error)
            wrappedValue = nil
        }
    }
}

extension LossyOptionalArray: Encodable where Element: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let v = wrappedValue { try c.encode(v) } else { try c.encodeNil() }
    }
}

extension LossyOptionalArray: Equatable where Element: Equatable {
    static func == (a: LossyOptionalArray, b: LossyOptionalArray) -> Bool { a.wrappedValue == b.wrappedValue }
}

extension LossyOptionalArray: Hashable where Element: Hashable {
    func hash(into h: inout Hasher) { h.combine(wrappedValue) }
}

// MARK: - T?: malformed = nil

@propertyWrapper
struct LossyOptional<Value: Decodable>: Decodable {
    var wrappedValue: Value?

    init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { wrappedValue = nil; return }
        do {
            wrappedValue = try c.decode(Value.self)
        } catch {
            Lenient.dropped(error)
            wrappedValue = nil
        }
    }
}

extension LossyOptional: Encodable where Value: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if let v = wrappedValue { try c.encode(v) } else { try c.encodeNil() }
    }
}

extension LossyOptional: Equatable where Value: Equatable {
    static func == (a: LossyOptional, b: LossyOptional) -> Bool { a.wrappedValue == b.wrappedValue }
}

extension LossyOptional: Hashable where Value: Hashable {
    func hash(into h: inout Hasher) { h.combine(wrappedValue) }
}

// MARK: - [String: T]: bad entries skipped

@propertyWrapper
struct LossyDictionary<Value: Decodable>: Decodable {
    var wrappedValue: [String: Value]

    init(wrappedValue: [String: Value]) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: LenientKey.self)
        var out: [String: Value] = [:]
        for k in c.allKeys {
            do {
                out[k.stringValue] = try c.decode(Value.self, forKey: k)
            } catch {
                Lenient.dropped(error)
            }
        }
        wrappedValue = out
    }
}

extension LossyDictionary: Encodable where Value: Encodable {
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(wrappedValue)
    }
}

extension LossyDictionary: Equatable where Value: Equatable {
    static func == (a: LossyDictionary, b: LossyDictionary) -> Bool { a.wrappedValue == b.wrappedValue }
}

extension LossyDictionary: Hashable where Value: Hashable {
    func hash(into h: inout Hasher) { h.combine(wrappedValue) }
}

// MARK: - keyed containers: a missing key is an empty / nil wrapper, never a throw

extension KeyedDecodingContainer {
    func decode<T>(_ type: LossyArray<T>.Type, forKey key: Key) throws -> LossyArray<T> {
        do {
            return try decodeIfPresent(type, forKey: key) ?? LossyArray(wrappedValue: [])
        } catch {
            Lenient.dropped(error)
            return LossyArray(wrappedValue: [])
        }
    }

    func decode<T>(_ type: LossyOptionalArray<T>.Type, forKey key: Key) throws -> LossyOptionalArray<T> {
        do {
            return try decodeIfPresent(type, forKey: key) ?? LossyOptionalArray(wrappedValue: nil)
        } catch {
            Lenient.dropped(error)
            return LossyOptionalArray(wrappedValue: nil)
        }
    }

    func decode<T>(_ type: LossyDictionary<T>.Type, forKey key: Key) throws -> LossyDictionary<T> {
        do {
            return try decodeIfPresent(type, forKey: key) ?? LossyDictionary(wrappedValue: [:])
        } catch {
            Lenient.dropped(error)
            return LossyDictionary(wrappedValue: [:])
        }
    }

    func decode<T>(_ type: LossyOptional<T>.Type, forKey key: Key) throws -> LossyOptional<T> {
        do {
            return try decodeIfPresent(type, forKey: key) ?? LossyOptional(wrappedValue: nil)
        } catch {
            Lenient.dropped(error)
            return LossyOptional(wrappedValue: nil)
        }
    }

    /// A list under `key`, skipping items that fail; missing / null / not a list = [].
    func lossyArray<T: Decodable>(_ type: T.Type, forKey key: Key) -> [T] {
        let w: LossyArray<T>? = try? decode(LossyArray<T>.self, forKey: key)
        return w?.wrappedValue ?? []
    }

    /// An object of values under `key`, skipping entries that fail; missing / null / not an object = [:].
    func lossyDictionary<T: Decodable>(_ type: T.Type, forKey key: Key) -> [String: T] {
        let w: LossyDictionary<T>? = try? decode(LossyDictionary<T>.self, forKey: key)
        return w?.wrappedValue ?? [:]
    }

    /// An optional nested value: missing / null / malformed = nil.
    func lossyOptional<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        do {
            return try decodeIfPresent(T.self, forKey: key)
        } catch {
            Lenient.dropped(error)
            return nil
        }
    }
}

extension KeyedEncodingContainer {
    mutating func encode<T: Encodable>(_ value: LossyOptional<T>, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue, forKey: key)
    }

    mutating func encode<T: Encodable>(_ value: LossyOptionalArray<T>, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue, forKey: key)
    }
}

// MARK: - a load that failed, said so (not an empty "Nothing logged")

/// "Couldn't load this day" with why and a Retry: shown when the data didn't load, so it isn't mistaken for no data.
struct LoadFailedView: View {
    var title = "Couldn't load this day"
    let error: String
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(error)
        } actions: {
            Button("Retry") { Task { await retry() } }
        }
    }
}
