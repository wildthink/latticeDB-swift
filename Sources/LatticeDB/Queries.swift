import Foundation
import LatticeBridge

extension Database {
  /// Executes a read-only native Cypher query and returns its rows as JSON.
  ///
  /// Bind untrusted values with `parameters`; parameter names omit the `$`
  /// prefix used in Cypher. Queries that can write are refused; run those with
  /// ``execute(_:)``.
  public func matchJSON(_ cypher: String, parameters: [String: Value] = [:]) throws -> String {
    try match(cypher, parameters: parameters).jsonText
  }

  /// Runs a ``Cypher`` query and returns its rows as JSON.
  ///
  /// This is ``matchJSON(_:parameters:)`` for a query that binds its own
  /// parameters, and the only JSON spelling that can carry a vector parameter.
  public func matchJSON(_ cypher: Cypher) throws -> String {
    try match(cypher).jsonText
  }

  /// Executes a read-only native Cypher query and returns its rows.
  ///
  /// This is the path every other query method takes; ``matchJSON(_:parameters:)``
  /// serializes what this returns.
  func match(
    _ cypher: String, parameters: [String: Value] = [:], vectors: [String: [Float]] = [:]
  ) throws -> [Row] {
    guard let handle else { throw LatticeError.transactionClosed }
    return try executeMatch(
      database: handle, transaction: nil, cypher: cypher, parameters: parameters,
      vectors: vectors)
  }

  /// Runs a query that may write in its own write transaction, and returns the
  /// rows it returned.
  ///
  /// The transaction commits when the query succeeds and rolls back when it
  /// fails, so this is ``write(_:)`` around ``Transaction/execute(_:)`` for the
  /// case where the query is the whole unit of work:
  ///
  /// ```swift
  /// try database.execute("CREATE (p:Person {name: \("Ada")})")
  /// ```
  ///
  /// ``match(_:)->[Row]`` stays read-only: it refuses a query that can write.
  @discardableResult
  public func execute(_ cypher: Cypher) throws -> [Row] {
    try write { try $0.execute(cypher) }
  }

  /// Runs a query that may write in its own write transaction, and decodes each
  /// row it returned.
  public func execute<T: Decodable>(_ cypher: Cypher, as type: T.Type) throws -> [T] {
    try write { try $0.execute(cypher, as: type) }
  }

  /// Returns the distinct labels currently assigned to at least one node.
  public func nodeTypes() throws -> [String] {
    try read { transaction in
      var types = Set<String>()
      for node in try transaction.allNodeIDs() { types.formUnion(try transaction.labels(of: node)) }
      return types.sorted()
    }
  }

  /// Creates an equality index for `property` on nodes with `label`.
  public func createNodeIndex(label: String, property: String) throws {
    try index(label, property, lattice_node_property_index_create)
  }

  /// Drops an equality index for `property` on nodes with `label`.
  public func dropNodeIndex(label: String, property: String) throws {
    try index(label, property, lattice_node_property_index_drop)
  }

  /// Creates an equality index for `property` on edges with `type`.
  public func createEdgeIndex(type: String, property: String) throws {
    try index(type, property, lattice_edge_property_index_create)
  }

  /// Drops an equality index for `property` on edges with `type`.
  public func dropEdgeIndex(type: String, property: String) throws {
    try index(type, property, lattice_edge_property_index_drop)
  }

  /// Returns a JSON object containing a node's labels and incoming/outgoing edges.
  public func nodeSummaryJSON(_ node: NodeID) throws -> String {
    try read { transaction in
      guard try transaction.nodeExists(node) else { throw LatticeError.native(-4) }
      let labels = try JSONEncoder().encode(try transaction.labels(of: node))
      let labelJSON = String(decoding: labels, as: UTF8.self)
      let outgoing = try transaction.edgesJSON(for: node, outgoing: true)
      let incoming = try transaction.edgesJSON(for: node, outgoing: false)
      return
        "{\"id\":\(node),\"labels\":\(labelJSON),\"outgoing\":\(outgoing),\"incoming\":\(incoming)}"
    }
  }

  private func index(
    _ kind: String, _ property: String,
    _ operation: (OpaquePointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> lattice_error
  ) throws {
    guard let handle else { throw LatticeError.transactionClosed }
    let code = kind.withCString { kind in
      property.withCString { property in operation(handle, kind, property) }
    }
    try check(code)
  }
}

extension Transaction {
  /// Returns every node identifier visible in this transaction.
  public func allNodeIDs() throws -> [NodeID] {
    try withHandle { handle in
      var ids: UnsafeMutablePointer<UInt64>?
      var count = 0
      try check(lattice_get_all_nodes_txn(handle, &ids, &count))
      defer { if let ids { lattice_free_node_ids(ids, count) } }
      return ids.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
    }
  }

  /// Returns a node property's scalar value encoded as JSON.
  ///
  /// - Throws: ``LatticeError/Code/notFound`` when the node has no such
  ///   property. This is the one read path that reports an absent property as
  ///   absent: ``propertyValue(_:ofNode:)`` reports it as ``Value/null``,
  ///   which is also what a property written as null becomes — nothing is
  ///   stored as null.
  public func nodePropertyJSON(_ key: String, of node: NodeID) throws -> String {
    try withHandle { handle in
      var output: UnsafeMutablePointer<CChar>?
      let code = key.withCString { lattice_bridge_node_property_json(handle, node, $0, &output) }
      try check(code)
      guard let output else { return "null" }
      defer { lattice_bridge_free_json(output) }
      return String(cString: output)
    }
  }

  /// Returns incoming or outgoing edges for `node` encoded as JSON.
  ///
  /// - Parameters:
  ///   - node: The node whose edges are returned.
  ///   - outgoing: `true` for outgoing edges and `false` for incoming edges.
  ///   - type: An optional edge type filter.
  public func edgesJSON(for node: NodeID, outgoing: Bool, type: String? = nil) throws -> String {
    try withHandle { handle in
      var output: UnsafeMutablePointer<CChar>?
      let code =
        type.map {
          $0.withCString { lattice_bridge_edges_json(handle, node, outgoing, $0, &output) }
        } ?? lattice_bridge_edges_json(handle, node, outgoing, nil, &output)
      try check(code)
      guard let output else { return "[]" }
      defer { lattice_bridge_free_json(output) }
      return String(cString: output)
    }
  }
}
