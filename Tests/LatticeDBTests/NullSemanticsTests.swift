import Foundation
import Testing

@testable import LatticeDB

/// Native 0.18.1 changed what writing a null means: it removes the property
/// instead of storing a null, and nothing is ever stored as null. These pin
/// what that leaves observable, and what the schema layer can and cannot
/// promise because of it.

private func withPeople<T>(_ body: (Database) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  return try body(try Database(path: path))
}

/// The native code for a property the entity does not have.
private func isNotFound(_ error: any Error) -> Bool {
  (error as? LatticeError)?.code == .notFound
}

@Test func writingNullRemovesANodeProperty() throws {
  try withPeople { database in
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode(label: "Person")
      try transaction.setProperty("role", onNode: node, to: .string("admiral"))
      return node
    }
    try database.read { transaction in
      try #expect(transaction.nodePropertyJSON("role", of: node) == #""admiral""#)
    }

    try database.write { try $0.setProperty("role", onNode: node, to: .null) }

    try database.read { transaction in
      // Gone, not stored as null: the JSON read reports it absent.
      var absent = false
      do { _ = try transaction.nodePropertyJSON("role", of: node) } catch {
        absent = isNotFound(error)
      }
      #expect(absent)
      // The scalar read reports null, which is what it reports for a property
      // that was never written at all.
      try #expect(transaction.propertyValue("role", ofNode: node) == .null)
      try #expect(transaction.propertyValue("neverWritten", ofNode: node) == .null)
    }
  }
}

@Test func removingANodePropertySaysWhatTheNullWriteMeans() throws {
  try withPeople { database in
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode(label: "Person")
      try transaction.setProperty("role", onNode: node, to: .string("admiral"))
      try transaction.removeProperty("role", fromNode: node)
      // Removing one that is not there changes nothing and does not throw.
      try transaction.removeProperty("neverWritten", fromNode: node)
      return node
    }
    try database.read { transaction in
      var absent = false
      do { _ = try transaction.nodePropertyJSON("role", of: node) } catch {
        absent = isNotFound(error)
      }
      #expect(absent)
    }
  }
}

@Test func anAbsentPropertyMatchesIsNullInCypher() throws {
  try withPeople { database in
    try database.write { transaction in
      for (name, role) in [("Ada", Value.string("engineer")), ("Grace", .null)] {
        let node = try transaction.createNode(label: "Person")
        try transaction.setProperty("name", onNode: node, to: .string(name))
        try transaction.setProperty("role", onNode: node, to: role)
      }
    }
    let rows = try database.match("MATCH (p:Person) WHERE p.role IS NULL RETURN p.name AS name")
    try #expect(rows.map { try $0.value("name", as: String.self) } == ["Grace"])
  }
}

@Test func writingNullRemovesAnEdgePropertyAsRemoveDoes() throws {
  try withPeople { database in
    let (first, second) = try database.write { transaction -> (EdgeID, EdgeID) in
      let ada = try transaction.createNode(label: "Person")
      let grace = try transaction.createNode(label: "Person")
      let hedy = try transaction.createNode(label: "Person")
      let first = try transaction.createEdge(from: ada, to: grace, type: "KNOWS")
      let second = try transaction.createEdge(from: ada, to: hedy, type: "KNOWS")
      for edge in [first, second] {
        try transaction.setProperty("since", onEdge: edge, to: .integer(1952))
      }
      try transaction.setProperty("since", onEdge: first, to: .null)
      try transaction.removeProperty("since", fromEdge: second)
      return (first, second)
    }
    try database.read { transaction in
      try #expect(transaction.propertyValue("since", ofEdge: first) == .null)
      try #expect(transaction.propertyValue("since", ofEdge: second) == .null)
    }
  }
}

// MARK: - What the schema layer can promise

private let people = GraphSchema(
  nodes: [
    NodeSchema(
      label: "Person",
      properties: [
        "name": PropertyRule(kind: .string, required: true),
        "retiredOn": PropertyRule(kind: .string, required: true, allowsNull: true),
      ],
      allowsAdditionalProperties: false)
  ])

@Test func aSchemaValidatesTheDictionaryAndNotTheStoredNode() throws {
  try withPeople { database in
    let properties: [String: Value] = ["name": .string("Grace"), "retiredOn": .null]

    // The dictionary satisfies the schema: `retiredOn` is present, and the
    // rule allows a null.
    try people.validateNode(label: "Person", properties: properties)

    let node = try database.write { transaction in
      try people.createNode(in: transaction, label: "Person", properties: properties)
    }

    // The node it just created does not carry the property the schema calls
    // required, because writing null removed it. The schema cannot re-check
    // its own work.
    try database.read { transaction in
      var absent = false
      do { _ = try transaction.nodePropertyJSON("retiredOn", of: node) } catch {
        absent = isNotFound(error)
      }
      #expect(absent)
    }

    var refused: SchemaValidationError?
    do {
      try people.validateNode(label: "Person", properties: ["name": .string("Grace")])
    } catch let error as SchemaValidationError {
      refused = error
    }
    #expect(refused == .missingRequiredProperty(entity: "Person", property: "retiredOn"))
  }
}

@Test func aNullIsStillRefusedWhereTheRuleDoesNotAllowIt() throws {
  var refused: SchemaValidationError?
  do {
    try people.validateNode(label: "Person", properties: ["name": .null, "retiredOn": .null])
  } catch let error as SchemaValidationError {
    refused = error
  }
  #expect(
    refused
      == .invalidPropertyType(
        entity: "Person", property: "name", expected: .string, actual: .null))
}
