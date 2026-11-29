import LatticeBridge

/// Runs a read-only native query and returns its rows.
///
/// The native result API is a cursor, and this drives it directly: prepare,
/// bind, execute, then walk the rows. Nothing is serialized on the way, so a
/// value reaches ``JSONValue`` from the engine's own `lattice_value` rather
/// than through JSON text.
///
/// When `transaction` is `nil` a read-only transaction is opened for the
/// query's lifetime; otherwise the query executes inside the supplied
/// transaction and observes its uncommitted writes.
///
/// `refusingWrites` is the reason a query that writes cannot run here, and
/// refusing is the default: the caller passes `nil` only when it holds a
/// writable transaction. `lattice_query_writes` is what the decision turns on,
/// so a query is refused before it runs rather than part way through.
func executeMatch(
  database: OpaquePointer?, transaction borrowed: OpaquePointer?, cypher: String,
  parameters: [String: Value], vectors: [String: [Float]] = [:],
  refusingWrites: String? = "this query writes, and runs through a read-only path"
) throws -> [Row] {
  var store = ParameterStore()
  defer { store.deallocate() }

  var query: OpaquePointer?
  try check(cypher.withCString { lattice_query_prepare(database, $0, &query).rawValue })
  defer { lattice_query_free(query) }

  if let refusingWrites, lattice_query_writes(query) {
    // Refused here rather than by the engine, so that the message can say
    // which read-only thing is in the way: the engine's own message for
    // READ_ONLY is about the database file, which is rarely the problem.
    throw queryError(LatticeError.Code.readOnly.rawValue, query: nil, message: refusingWrites)
  }

  for (name, value) in parameters.sorted(by: { $0.key < $1.key }) {
    var native = store.value(for: value)
    let code = store.cString(name).withMemoryRebound(to: CChar.self, capacity: 1) {
      lattice_query_bind(query, $0, &native).rawValue
    }
    if code != 0 { throw queryError(code, query: query) }
  }

  for (name, vector) in vectors.sorted(by: { $0.key < $1.key }) {
    let buffer = store.floats(vector)
    let code = store.cString(name).withMemoryRebound(to: CChar.self, capacity: 1) {
      lattice_query_bind_vector(query, $0, buffer, UInt32(vector.count)).rawValue
    }
    if code != 0 { throw queryError(code, query: query) }
  }

  var transaction: OpaquePointer?
  if borrowed == nil {
    try check(lattice_begin(database, LATTICE_TXN_READ_ONLY, &transaction).rawValue)
  }
  defer { if let transaction { lattice_rollback(transaction) } }

  var result: OpaquePointer?
  let code = lattice_query_execute(query, borrowed ?? transaction, &result).rawValue
  if code != 0 {
    if let result { lattice_result_free(result) }
    throw queryError(code, query: query)
  }
  defer { if let result { lattice_result_free(result) } }

  var rows: [Row] = []
  var names: [String] = []
  while lattice_result_next(result) {
    if names.isEmpty {
      names = (0..<lattice_result_column_count(result)).map {
        lattice_result_column_name(result, $0).map(String.init(cString:)) ?? "\($0)"
      }
    }
    var columns: [String: JSONValue] = Dictionary(minimumCapacity: names.count)
    for (index, name) in names.enumerated() {
      var value = lattice_value()
      let read = lattice_result_get(result, UInt32(index), &value).rawValue
      columns[name] = read == 0 ? JSONValue(value) : .null
    }
    rows.append(Row(columns: columns, order: names))
  }
  return rows
}

/// Builds the error for a query the engine refused.
///
/// The engine clears its diagnostics before each execute and populates them
/// when one fails, so a failure before that — binding a parameter the query
/// does not declare, say — carries a code and nothing else. The strings belong
/// to the query handle, and `String(cString:)` copies them before it is freed.
private func queryError(
  _ code: Int32, query: OpaquePointer?, message: String? = nil
) -> QueryError {
  var location: QueryDiagnostics.Location?
  if let query, lattice_query_last_error_has_location(query) {
    location = QueryDiagnostics.Location(
      line: Int(lattice_query_last_error_line(query)),
      column: Int(lattice_query_last_error_column(query)),
      length: Int(lattice_query_last_error_length(query)))
  }
  return .engine(
    QueryDiagnostics(
      code: LatticeError.Code(rawValue: code),
      rawCode: code,
      stage: query.flatMap {
        QueryDiagnostics.Stage(rawValue: Int32(lattice_query_last_error_stage($0).rawValue))
      } ?? .none,
      message: message
        ?? query.flatMap { lattice_query_last_error_message($0) }.map { String(cString: $0) },
      identifier: query.flatMap { lattice_query_last_error_code($0) }.map { String(cString: $0) },
      location: location))
}

/// Native buffers that outlive the call that needs them.
///
/// A bound parameter's bytes have to stay put from the bind until the query is
/// executed, which rules out `withCString`'s scope. Holding the allocations in
/// one place keeps that flat, where nesting a `withCString` per parameter
/// needed recursion.
struct ParameterStore {
  private var allocations: [UnsafeMutableRawPointer] = []

  /// A null-terminated copy of `string`, owned by this store.
  mutating func cString(_ string: String) -> UnsafeMutableRawPointer {
    let bytes = Array(string.utf8CString)
    let buffer = UnsafeMutableBufferPointer<CChar>.allocate(capacity: bytes.count)
    _ = buffer.update(fromContentsOf: bytes)
    let raw = UnsafeMutableRawPointer(buffer.baseAddress!)
    allocations.append(raw)
    return raw
  }

  /// A copy of `vector`, owned by this store.
  mutating func floats(_ vector: [Float]) -> UnsafePointer<Float> {
    let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(1, vector.count))
    _ = buffer.update(fromContentsOf: vector)
    let base = buffer.baseAddress!
    allocations.append(UnsafeMutableRawPointer(base))
    return UnsafePointer(base)
  }

  /// `value` as a native value, with any string it carries owned by this store.
  mutating func value(for value: Value) -> lattice_value {
    var native = lattice_value()
    switch value {
    case .null:
      native.type = LATTICE_VALUE_NULL
    case .bool(let value):
      native.type = LATTICE_VALUE_BOOL
      native.data.bool_val = value
    case .integer(let value):
      native.type = LATTICE_VALUE_INT
      native.data.int_val = value
    case .double(let value):
      native.type = LATTICE_VALUE_FLOAT
      native.data.float_val = value
    case .string(let value):
      native.type = LATTICE_VALUE_STRING
      native.data.string_val.ptr = UnsafePointer(
        cString(value).assumingMemoryBound(to: CChar.self))
      native.data.string_val.len = value.utf8.count
    }
    return native
  }

  /// `value` as a native value tree, with every buffer it needs owned by this
  /// store.
  ///
  /// `LIST` and `MAP` nest through pointers, so the children have to outlive
  /// the call just as a string does. An empty container passes a null pointer,
  /// which the header allows when the length is zero.
  mutating func tree(for value: JSONValue) -> lattice_value {
    var native = lattice_value()
    switch value {
    case .null, .bool, .integer, .double, .string:
      // A scalar is the same shape either way.
      return self.value(for: value.scalar ?? .null)
    case .array(let elements):
      let items = elements.isEmpty ? nil : buffer(of: lattice_value.self, count: elements.count)
      for (index, element) in elements.enumerated() { items?[index] = tree(for: element) }
      let list = buffer(of: lattice_list.self, count: 1)
      list[0] = lattice_list(items: items, len: elements.count)
      native.type = LATTICE_VALUE_LIST
      native.data.list_val = list
    case .object(let members):
      let sorted = members.sorted { $0.key < $1.key }
      let entries =
        sorted.isEmpty ? nil : buffer(of: lattice_map_entry.self, count: sorted.count)
      for (index, member) in sorted.enumerated() {
        entries?[index] = lattice_map_entry(
          key: UnsafePointer(cString(member.key).assumingMemoryBound(to: CChar.self)),
          key_len: member.key.utf8.count,
          value: tree(for: member.value))
      }
      let map = buffer(of: lattice_map.self, count: 1)
      map[0] = lattice_map(entries: entries, len: sorted.count)
      native.type = LATTICE_VALUE_MAP
      native.data.map_val = map
    }
    return native
  }

  /// An uninitialized buffer of `count` elements, owned by this store.
  private mutating func buffer<T>(
    of type: T.Type, count: Int
  ) -> UnsafeMutablePointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: max(1, count))
    let base = buffer.baseAddress!
    allocations.append(UnsafeMutableRawPointer(base))
    return base
  }

  func deallocate() { allocations.forEach { $0.deallocate() } }
}

extension JSONValue {
  /// A native value as the tree a query result, or a structured property, is
  /// read through.
  ///
  /// `BYTES` becomes an array of byte values and `VECTOR` an array of numbers,
  /// which is what this package has always presented them as. A non-finite
  /// number has no JSON spelling and becomes ``null``.
  init(_ value: lattice_value) {
    switch value.type {
    case LATTICE_VALUE_BOOL:
      self = .bool(value.data.bool_val)
    case LATTICE_VALUE_INT:
      self = .integer(value.data.int_val)
    case LATTICE_VALUE_FLOAT:
      let number = value.data.float_val
      self = number.isFinite ? .double(number) : .null
    case LATTICE_VALUE_STRING:
      let string = value.data.string_val
      self = .string(
        string.ptr.map {
          String(decoding: UnsafeRawBufferPointer(start: $0, count: string.len), as: UTF8.self)
        } ?? "")
    case LATTICE_VALUE_BYTES:
      let bytes = value.data.bytes_val
      self = .array(
        bytes.ptr.map {
          UnsafeBufferPointer(start: $0, count: bytes.len).map { .integer(Int64($0)) }
        } ?? [])
    case LATTICE_VALUE_VECTOR:
      let vector = value.data.vector_val
      self = .array(
        vector.ptr.map {
          UnsafeBufferPointer(start: $0, count: Int(vector.dimensions)).map { item in
            // Widening a Float to Double exactly turns a stored 0.6 into
            // 0.6000000238418579. Going through the Float's own shortest
            // round-trippable spelling keeps it 0.6, which is the number the
            // caller stored and what this package has always reported.
            item.isFinite ? .double(Double(item.description) ?? Double(item)) : .null
          }
        } ?? [])
    case LATTICE_VALUE_LIST:
      let list = value.data.list_val?.pointee
      self = .array(
        (list?.items).map {
          UnsafeBufferPointer(start: $0, count: list?.len ?? 0).map(JSONValue.init)
        } ?? [])
    case LATTICE_VALUE_MAP:
      let map = value.data.map_val?.pointee
      var members: [String: JSONValue] = [:]
      if let entries = map?.entries {
        for entry in UnsafeBufferPointer(start: entries, count: map?.len ?? 0) {
          let key =
            entry.key.map {
              String(
                decoding: UnsafeRawBufferPointer(start: $0, count: entry.key_len), as: UTF8.self)
            } ?? ""
          members[key] = JSONValue(entry.value)
        }
      }
      self = .object(members)
    default:
      self = .null
    }
  }
}
