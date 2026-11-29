import Foundation

/// A failure raised while reading a query result.
public enum QueryError: Error, Sendable, Equatable {
  /// The result could not be parsed as the expected JSON shape.
  case malformedResult(String)

  /// The named column is not present in the row.
  case missingColumn(String)

  /// A column's value could not be converted to the requested Swift type.
  case valueTypeMismatch(column: String, expected: String)

  /// A column did not hold a node.
  case notANode(column: String)

  /// A query built without a database was asked to run.
  case detachedQuery

  /// The engine refused the query, or could not finish it.
  ///
  /// This replaces the bare ``LatticeError/native(_:)`` a failing query used to
  /// raise: the engine's own message, and where in the query it points, are in
  /// the ``QueryDiagnostics``.
  case engine(QueryDiagnostics)
}

/// What the engine reported about a query it could not run.
public struct QueryDiagnostics: Sendable, Equatable {
  /// Where in running the query it went wrong.
  public enum Stage: Int32, Sendable, Hashable {
    case none = 0
    case parse = 1
    case semantic = 2
    case plan = 3
    case execution = 4
  }

  /// The span of query text the engine blamed, counting from 1.
  public struct Location: Sendable, Equatable, Hashable {
    public let line: Int
    public let column: Int
    /// The length of the blamed token, in characters.
    public let length: Int
  }

  /// The native error code, named where this release knows it.
  public let code: LatticeError.Code?

  /// The raw native error code, including one this release does not name.
  public let rawCode: Int32

  /// Which stage of running the query failed.
  public let stage: Stage

  /// The engine's description of the failure, when it gave one.
  public let message: String?

  /// The engine's own identifier for the failure, such as `"SyntaxError"`.
  public let identifier: String?

  /// The query text the engine blamed, when it located the failure.
  public let location: Location?
}

extension QueryError: CustomStringConvertible, LocalizedError {
  public var description: String {
    switch self {
    case .malformedResult(let detail): "the result could not be parsed: \(detail)"
    case .missingColumn(let column): "the row has no column '\(column)'"
    case .valueTypeMismatch(let column, let expected):
      "column '\(column)' does not hold a \(expected)"
    case .notANode(let column): "column '\(column)' does not hold a node"
    case .detachedQuery: "the query has no database to run against"
    case .engine(let diagnostics): diagnostics.description
    }
  }

  public var errorDescription: String? { description }
}

extension QueryDiagnostics: CustomStringConvertible {
  public var description: String {
    var text = message ?? LatticeError.native(rawCode).description
    if let identifier { text = "\(identifier): \(text)" }
    if let location { text += " (line \(location.line), column \(location.column))" }
    if stage != .none { text += " [\(stage)]" }
    return text
  }
}

/// A JSON value returned by a query.
///
/// Query results are JSON today; this type is the boundary where that fact is
/// contained. Scalars project into ``Value`` through ``scalar``.
public enum JSONValue: Sendable, Equatable, Codable {
  case null
  case bool(Bool)
  case integer(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  /// The stored scalar this value represents, or `nil` for arrays and objects.
  ///
  /// A query result comes from the native cursor, which reports the kind the
  /// engine holds, so a stored `2.0` arrives as ``double(_:)`` and not as the
  /// ``integer(_:)`` it used to when results were rendered to JSON text first.
  /// A value parsed from JSON still cannot tell the two apart. `Double` and
  /// `Int` both accept a whole number either way.
  public var scalar: Value? {
    switch self {
    case .null: .null
    case .bool(let value): .bool(value)
    case .integer(let value): .integer(value)
    case .double(let value): .double(value)
    case .string(let value): .string(value)
    case .array, .object: nil
    }
  }

  /// The members of an object value.
  public var object: [String: JSONValue]? {
    guard case .object(let members) = self else { return nil }
    return members
  }

  /// The elements of an array value.
  public var array: [JSONValue]? {
    guard case .array(let elements) = self else { return nil }
    return elements
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int64.self) {
      self = .integer(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else if let value = try? container.decode([String: JSONValue].self) {
      self = .object(value)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Unsupported JSON value")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .integer(let value): try container.encode(value)
    case .double(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

/// One row of a query result, keyed by returned column name.
public struct Row: Sendable, Equatable {
  /// The row's columns.
  public let columns: [String: JSONValue]

  /// The engine's column order, or `nil` for a row built from JSON.
  let order: [String]?

  /// Creates a row from decoded columns.
  ///
  /// A row made this way has no column order: a JSON object carries none.
  public init(columns: [String: JSONValue]) {
    self.columns = columns
    self.order = nil
  }

  /// Creates a row from columns the engine returned in `order`.
  init(columns: [String: JSONValue], order: [String]) {
    self.columns = columns
    self.order = order
  }

  /// The column names, in the order the query returned them.
  ///
  /// A row parsed from JSON has no order to report — a JSON object carries
  /// none — and its names come back sorted.
  public var columnNames: [String] { order ?? columns.keys.sorted() }

  /// Two rows are equal when they hold the same columns, whatever order each
  /// one knows them in.
  public static func == (lhs: Row, rhs: Row) -> Bool { lhs.columns == rhs.columns }

  /// Returns a column's scalar, or `nil` when it is absent or not a scalar.
  public subscript(column: String) -> Value? { columns[column]?.scalar }

  /// Returns a column's raw JSON value.
  public func json(_ column: String) -> JSONValue? { columns[column] }

  /// Returns a column converted to a Swift type.
  ///
  /// - Throws: ``QueryError/missingColumn(_:)`` when the column is absent, and
  ///   ``QueryError/valueTypeMismatch(column:expected:)`` when its scalar does
  ///   not convert.
  public func value<V: ValueRepresentable>(_ column: String, as type: V.Type = V.self) throws -> V {
    guard let json = columns[column] else { throw QueryError.missingColumn(column) }
    guard let scalar = json.scalar, let value = V(latticeValue: scalar) else {
      throw QueryError.valueTypeMismatch(column: column, expected: "\(V.self)")
    }
    return value
  }

  /// Returns a typed property from a column, using its declared key.
  public func value<Owner, V: ValueRepresentable>(_ key: PropertyKey<Owner, V>) throws -> V {
    try value(key.name, as: V.self)
  }

  /// Decodes a column into a `Decodable` type.
  ///
  /// The column is read in place: nothing is serialized on the way.
  public func decode<T: Decodable>(_ type: T.Type, column: String) throws -> T {
    guard let json = columns[column] else { throw QueryError.missingColumn(column) }
    return try JSONValueDecoding.decode(T.self, from: json)
  }

  /// Decodes the whole row into a `Decodable` type.
  public func decode<T: Decodable>(_ type: T.Type) throws -> T {
    try JSONValueDecoding.decode(T.self, from: .object(columns))
  }

  /// Returns a column holding a node.
  ///
  /// - Throws: ``QueryError/notANode(column:)`` when the column is not shaped
  ///   like a node.
  public func node(_ column: String) throws -> NodeSnapshot {
    guard let json = columns[column] else { throw QueryError.missingColumn(column) }
    guard let snapshot = NodeSnapshot(json: json) else {
      throw QueryError.notANode(column: column)
    }
    return snapshot
  }
}

/// A node as returned by a query.
///
/// The native result encoding for a returned node is a JSON object; this type
/// reads the shapes that encoding can take without assuming a single one, and
/// treats every member that is not `id` or `labels` as a property. A `labels`
/// member given as one string is split on commas, as
/// ``Transaction/labels(of:)`` splits it — which is faithful because
/// ``Transaction/addLabel(_:to:)-(String,_)`` refuses a label containing one.
public struct NodeSnapshot: Sendable, Equatable {
  /// The node identifier, when the result carried one.
  public let id: NodeID?

  /// The node's labels.
  public let labels: [NodeType]

  /// The node's scalar properties.
  public let properties: [String: Value]

  /// Creates a snapshot.
  public init(id: NodeID?, labels: [NodeType] = [], properties: [String: Value] = [:]) {
    self.id = id
    self.labels = labels
    self.properties = properties
  }

  /// Creates a snapshot from a returned JSON value, or `nil` when the value is
  /// neither a node object nor a bare node identifier.
  public init?(json: JSONValue) {
    if case .integer(let value) = json, value >= 0 {
      self.init(id: NodeID(value))
      return
    }
    guard let members = json.object else { return nil }

    var id: NodeID?
    if case .integer(let value)? = members["id"], value >= 0 { id = NodeID(value) }

    var labels: [NodeType] = []
    switch members["labels"] {
    case .array(let elements)?:
      labels = elements.compactMap {
        guard case .string(let label) = $0 else { return nil }
        return NodeType(label)
      }
    case .string(let joined)?:
      labels = joined.split(separator: ",").map { NodeType(String($0)) }
    default:
      break
    }

    var properties: [String: Value] = [:]
    let nested = members["properties"]?.object
    if let nested {
      for (name, value) in nested {
        if let scalar = value.scalar { properties[name] = scalar }
      }
    } else {
      for (name, value) in members where !reservedNodeKeys.contains(name) {
        if let scalar = value.scalar { properties[name] = scalar }
      }
    }

    guard id != nil || nested != nil || !labels.isEmpty else { return nil }
    self.init(id: id, labels: labels, properties: properties)
  }

  /// Returns a typed property of this node.
  public func value<Owner, V: ValueRepresentable>(_ key: PropertyKey<Owner, V>) -> V? {
    properties[key.name].flatMap(V.init(latticeValue:))
  }
}

private let reservedNodeKeys: Set<String> = ["id", "labels"]

/// Parses the JSON array returned by the native bridge into rows.
func parseRows(_ json: String) throws -> [Row] {
  let data = Data(json.utf8)
  do {
    let decoded = try JSONDecoder().decode([JSONValue].self, from: data)
    return try decoded.map { element in
      guard let members = element.object else {
        throw QueryError.malformedResult("expected an object per row")
      }
      return Row(columns: members)
    }
  } catch let error as QueryError {
    throw error
  } catch {
    throw QueryError.malformedResult("\(error)")
  }
}
