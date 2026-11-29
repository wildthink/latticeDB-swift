import LatticeBridge

extension Transaction {
  /// Sets a structured property on a node.
  ///
  /// ``Value`` covers the scalars a property usually holds; this takes the
  /// whole tree the engine can store, so a dictionary or an array lives in one
  /// property instead of being spread over several named ones.
  ///
  /// ``JSONValue/null`` removes the property, as
  /// ``setProperty(_:onNode:to:)-(_,_,Value)`` does. A null *inside* a list or
  /// a map is stored as given.
  ///
  /// Read it back with ``structuredProperty(_:ofNode:)``. The name is distinct
  /// from ``setProperty(_:onNode:to:)-(_,_,Value)`` rather than an overload of
  /// it, so that an existing `.string(…)` or `.null` at a call site stays
  /// unambiguous.
  public func setStructuredProperty(
    _ key: String, onNode node: NodeID, to value: JSONValue
  ) throws {
    try setTree(key, id: node, value: value, setter: lattice_node_set_property)
  }

  /// Sets a structured property on an edge.
  public func setStructuredProperty(
    _ key: String, onEdge edge: EdgeID, to value: JSONValue
  ) throws {
    try setTree(key, id: edge, value: value, setter: lattice_edge_set_property)
  }

  /// Returns a node property as the whole value the engine holds.
  ///
  /// Unlike ``propertyValue(_:ofNode:)``, which reports the scalars and nothing
  /// else, this reads a list or a map back as
  /// ``JSONValue/array(_:)``/``JSONValue/object(_:)``. A property the node does
  /// not have reads as ``JSONValue/null``, which is also what a property
  /// written as null becomes.
  public func structuredProperty(_ key: String, ofNode node: NodeID) throws -> JSONValue {
    try readTree(key, id: node, reader: lattice_node_get_property)
  }

  /// Returns an edge property as the whole value the engine holds.
  public func structuredProperty(_ key: String, ofEdge edge: EdgeID) throws -> JSONValue {
    try readTree(key, id: edge, reader: lattice_edge_get_property)
  }

  private func setTree(
    _ key: String, id: UInt64, value: JSONValue,
    setter: (OpaquePointer?, UInt64, UnsafePointer<CChar>?, UnsafePointer<lattice_value>?)
      -> lattice_error
  ) throws {
    var store = ParameterStore()
    defer { store.deallocate() }
    var native = store.tree(for: value)
    try withHandle { handle in
      try key.withCString { key in
        try check(setter(handle, id, key, &native))
      }
    }
  }

  private func readTree(
    _ key: String, id: UInt64,
    reader: (OpaquePointer?, UInt64, UnsafePointer<CChar>?, UnsafeMutablePointer<lattice_value>?)
      -> lattice_error
  ) throws -> JSONValue {
    try withHandle { handle in
      var native = lattice_value()
      let code = key.withCString { reader(handle, id, $0, &native).rawValue }
      if code == latticeNotFound { return .null }
      try check(code)
      // Ownership of the tree transfers here, and LIST/MAP storage is released
      // recursively.
      defer { lattice_value_free(&native) }
      return JSONValue(native)
    }
  }
}

extension JSONValue {
  /// A stored scalar as a JSON value.
  public init(_ value: Value) {
    switch value {
    case .null: self = .null
    case .bool(let value): self = .bool(value)
    case .integer(let value): self = .integer(value)
    case .double(let value): self = .double(value)
    case .string(let value): self = .string(value)
    }
  }
}
