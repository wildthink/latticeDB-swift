import Foundation
import Testing

@testable import LatticeDB

/// A property can hold the whole value tree the engine stores, not only a
/// scalar: a dictionary or an array lives in one property rather than being
/// spread over several named ones.

private func withGraph<T>(_ body: (Database) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  return try body(try Database(path: path))
}

@Test func aMapPropertyRoundTrips() throws {
  try withGraph { database in
    let metadata: JSONValue = .object([
      "author": .string("sam"),
      "files": .integer(3),
      "ratio": .double(0.5),
      "draft": .bool(true),
      "reviewer": .null,
    ])
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode(label: "Commit")
      try transaction.setStructuredProperty("metadata", onNode: node, to: metadata)
      return node
    }
    try database.read { transaction in
      // A null *inside* a map is stored as given, unlike a null written as the
      // whole property.
      try #expect(transaction.structuredProperty("metadata", ofNode: node) == metadata)
    }
  }
}

@Test func aNestedTreeRoundTrips() throws {
  try withGraph { database in
    let tree: JSONValue = .object([
      "tags": .array([.string("a"), .string("b")]),
      "counts": .object(["a": .integer(1), "nested": .object(["deep": .array([.integer(2)])])]),
      "empty": .object([:]),
      "none": .array([]),
    ])
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode()
      try transaction.setStructuredProperty("tree", onNode: node, to: tree)
      return node
    }
    try database.read { transaction in
      try #expect(transaction.structuredProperty("tree", ofNode: node) == tree)
    }
  }
}

@Test func aStructuredPropertyReadsScalarsAndAbsenceToo() throws {
  try withGraph { database in
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode()
      try transaction.setProperty("name", onNode: node, to: .string("Ada"))
      return node
    }
    try database.read { transaction in
      try #expect(transaction.structuredProperty("name", ofNode: node) == .string("Ada"))
      try #expect(transaction.structuredProperty("missing", ofNode: node) == .null)
    }
  }
}

@Test func writingNullRemovesAStructuredProperty() throws {
  try withGraph { database in
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode()
      try transaction.setStructuredProperty("tags", onNode: node, to: .array([.integer(1)]))
      try transaction.setStructuredProperty("tags", onNode: node, to: .null)
      return node
    }
    try database.read { transaction in
      try #expect(transaction.structuredProperty("tags", ofNode: node) == .null)
      var absent = false
      do { _ = try transaction.nodePropertyJSON("tags", of: node) } catch {
        absent = (error as? LatticeError)?.code == .notFound
      }
      #expect(absent)
    }
  }
}

@Test func anEdgeHoldsAStructuredPropertyToo() throws {
  try withGraph { database in
    let edge = try database.write { transaction -> EdgeID in
      let source = try transaction.createNode()
      let target = try transaction.createNode()
      let edge = try transaction.createEdge(from: source, to: target, type: "KNOWS")
      try transaction.setStructuredProperty(
        "how", onEdge: edge, to: .object(["since": .integer(1952)]))
      return edge
    }
    try database.read { transaction in
      try #expect(
        transaction.structuredProperty("how", ofEdge: edge)
          == .object(["since": .integer(1952)]))
    }
  }
}

@Test func aMapPropertyIsVisibleToAQuery() throws {
  try withGraph { database in
    try database.write { transaction in
      let node = try transaction.createNode(label: "Commit")
      try transaction.setStructuredProperty(
        "metadata", onNode: node, to: .object(["author": .string("sam")]))
    }
    let rows = try database.match("MATCH (c:Commit) RETURN c.metadata AS metadata")
    #expect(rows.first?.json("metadata") == .object(["author": .string("sam")]))
  }
}

@Test func aStoredScalarConvertsToAJSONValue() throws {
  #expect(JSONValue(Value.null) == .null)
  #expect(JSONValue(Value.bool(true)) == .bool(true))
  #expect(JSONValue(Value.integer(7)) == .integer(7))
  #expect(JSONValue(Value.double(0.5)) == .double(0.5))
  #expect(JSONValue(Value.string("x")) == .string("x"))
}
