/// Decoding a `Decodable` type straight out of a ``JSONValue`` tree.
///
/// A query result arrives as ``JSONValue``, so decoding it through
/// `JSONDecoder` would mean encoding the tree back to `Data` first. This reads
/// the tree in place instead.
enum JSONValueDecoding {
  static func decode<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
    try T(from: ValueDecoder(value: value, codingPath: []))
  }
}

/// The error a value of the wrong shape raises, phrased as `JSONDecoder` does.
private func mismatch(
  _ expected: Any.Type, _ value: JSONValue, _ codingPath: [any CodingKey]
) -> DecodingError {
  DecodingError.typeMismatch(
    expected,
    DecodingError.Context(
      codingPath: codingPath,
      debugDescription: "expected \(expected) but found \(value.shapeName)"))
}

extension JSONValue {
  /// This value's shape, for a decoding error's description.
  fileprivate var shapeName: String {
    switch self {
    case .null: "null"
    case .bool: "a boolean"
    case .integer: "an integer"
    case .double: "a number"
    case .string: "a string"
    case .array: "an array"
    case .object: "an object"
    }
  }

  /// This value as a `BinaryInteger`, or `nil` when it is not one exactly.
  ///
  /// The native engine prints a whole double without a fractional part, so a
  /// stored `2.0` arrives as ``integer(_:)``; a double that is whole decodes as
  /// an integer for the same reason, and one that is not does not.
  fileprivate func integer<T: BinaryInteger>(as type: T.Type) -> T? {
    switch self {
    case .integer(let value): T(exactly: value)
    case .double(let value): value.rounded() == value ? T(exactly: value) : nil
    default: nil
    }
  }

  /// This value as a floating-point number, or `nil` when it is not a number.
  fileprivate func floatingPoint<T: BinaryFloatingPoint>(as type: T.Type) -> T? {
    switch self {
    case .integer(let value): T(value)
    case .double(let value): T(value)
    default: nil
    }
  }
}

/// A `Decoder` positioned at one ``JSONValue``.
private struct ValueDecoder: Decoder {
  let value: JSONValue
  let codingPath: [any CodingKey]
  var userInfo: [CodingUserInfoKey: Any] { [:] }

  func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
    guard case .object(let members) = value else {
      throw mismatch([String: JSONValue].self, value, codingPath)
    }
    return KeyedDecodingContainer(
      KeyedContainer<Key>(members: members, codingPath: codingPath))
  }

  func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
    guard case .array(let elements) = value else {
      throw mismatch([JSONValue].self, value, codingPath)
    }
    return UnkeyedContainer(elements: elements, codingPath: codingPath)
  }

  func singleValueContainer() throws -> any SingleValueDecodingContainer {
    SingleValueContainer(value: value, codingPath: codingPath)
  }
}

private struct SingleValueContainer: SingleValueDecodingContainer {
  let value: JSONValue
  let codingPath: [any CodingKey]

  func decodeNil() -> Bool {
    if case .null = value { return true }
    return false
  }

  func decode(_ type: Bool.Type) throws -> Bool {
    guard case .bool(let value) = value else {
      throw mismatch(Bool.self, self.value, codingPath)
    }
    return value
  }

  func decode(_ type: String.Type) throws -> String {
    guard case .string(let value) = value else {
      throw mismatch(String.self, self.value, codingPath)
    }
    return value
  }

  func decode<T: BinaryInteger & Decodable>(_ type: T.Type) throws -> T {
    guard let value = value.integer(as: T.self) else {
      throw mismatch(T.self, self.value, codingPath)
    }
    return value
  }

  func decode<T: BinaryFloatingPoint & Decodable>(_ type: T.Type) throws -> T {
    guard let value = value.floatingPoint(as: T.self) else {
      throw mismatch(T.self, self.value, codingPath)
    }
    return value
  }

  func decode<T: Decodable>(_ type: T.Type) throws -> T {
    try T(from: ValueDecoder(value: value, codingPath: codingPath))
  }
}

private struct KeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
  let members: [String: JSONValue]
  let codingPath: [any CodingKey]

  var allKeys: [Key] { members.keys.compactMap(Key.init(stringValue:)) }

  func contains(_ key: Key) -> Bool { members[key.stringValue] != nil }

  func decodeNil(forKey key: Key) throws -> Bool {
    if case .null = try value(for: key) { return true }
    return false
  }

  func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
    try T(from: ValueDecoder(value: try value(for: key), codingPath: codingPath + [key]))
  }

  func nestedContainer<Nested: CodingKey>(
    keyedBy type: Nested.Type, forKey key: Key
  ) throws -> KeyedDecodingContainer<Nested> {
    try decoder(for: key).container(keyedBy: type)
  }

  func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
    try decoder(for: key).unkeyedContainer()
  }

  func superDecoder() throws -> any Decoder {
    ValueDecoder(value: .object(members), codingPath: codingPath)
  }

  func superDecoder(forKey key: Key) throws -> any Decoder { try decoder(for: key) }

  private func value(for key: Key) throws -> JSONValue {
    guard let value = members[key.stringValue] else {
      throw DecodingError.keyNotFound(
        key,
        DecodingError.Context(
          codingPath: codingPath, debugDescription: "no value for '\(key.stringValue)'"))
    }
    return value
  }

  private func decoder(for key: Key) throws -> ValueDecoder {
    ValueDecoder(value: try value(for: key), codingPath: codingPath + [key])
  }
}

private struct UnkeyedContainer: UnkeyedDecodingContainer {
  let elements: [JSONValue]
  let codingPath: [any CodingKey]
  var currentIndex = 0

  var count: Int? { elements.count }
  var isAtEnd: Bool { currentIndex >= elements.count }

  mutating func decodeNil() throws -> Bool {
    // A nil element is consumed, as JSONDecoder's unkeyed container does.
    if case .null = try peek() {
      currentIndex += 1
      return true
    }
    return false
  }

  mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
    let value = try peek()
    let path = codingPath + [IndexKey(index: currentIndex)]
    currentIndex += 1
    return try T(from: ValueDecoder(value: value, codingPath: path))
  }

  mutating func nestedContainer<Nested: CodingKey>(
    keyedBy type: Nested.Type
  ) throws -> KeyedDecodingContainer<Nested> {
    try next().container(keyedBy: type)
  }

  mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
    try next().unkeyedContainer()
  }

  mutating func superDecoder() throws -> any Decoder { try next() }

  private func peek() throws -> JSONValue {
    guard !isAtEnd else {
      throw DecodingError.valueNotFound(
        JSONValue.self,
        DecodingError.Context(
          codingPath: codingPath, debugDescription: "the array has no element \(currentIndex)"))
    }
    return elements[currentIndex]
  }

  private mutating func next() throws -> ValueDecoder {
    let value = try peek()
    let path = codingPath + [IndexKey(index: currentIndex)]
    currentIndex += 1
    return ValueDecoder(value: value, codingPath: path)
  }
}

/// The coding key an array index becomes in a decoding error's path.
private struct IndexKey: CodingKey {
  let index: Int
  var stringValue: String { "\(index)" }
  var intValue: Int? { index }
  init(index: Int) { self.index = index }
  init?(stringValue: String) {
    guard let index = Int(stringValue) else { return nil }
    self.index = index
  }
  init?(intValue: Int) { self.index = intValue }
}
