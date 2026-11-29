import Foundation
import Testing

@testable import LatticeDB

/// A vector binds as a native vector parameter rather than as a list of
/// numbers, which is what Cypher's `<=>` distance operator needs. These cover
/// the `\(vector:)` interpolation and the paths it travels.

private func withDocuments<T>(_ body: (Database) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(
    path: path, configuration: .init(vectorDimensions: 2, vectorMetric: .euclidean))
  try database.write { transaction in
    for (name, vector) in [("east", [Float(1), 0]), ("north", [Float(0), 1])] {
      let node = try transaction.createNode(label: "Doc")
      try transaction.setProperty("name", onNode: node, to: .string(name))
      try transaction.setVector(vector, forKey: "embedding", onNode: node)
    }
  }
  return try body(database)
}

@Test func anInterpolatedVectorBindsToTheDistanceOperator() throws {
  try withDocuments { database in
    let query: [Float] = [1, 0]
    let rows = try database.match(
      """
      MATCH (d:Doc)
      RETURN d.name AS name, d.embedding <=> \(vector: query) AS distance
      ORDER BY distance
      """)
    #expect(try rows.map { try $0.value("name", as: String.self) } == ["east", "north"])
    #expect(try rows[0].value("distance", as: Double.self) == 0)
    #expect(try rows[1].value("distance", as: Double.self) > 0)
  }
}

@Test func aVectorParameterIsBoundSeparatelyFromTheScalarOnes() throws {
  try withDocuments { database in
    let query: [Float] = [0, 1]
    let cypher: Cypher = """
      MATCH (d:Doc) WHERE d.name = \("north")
      RETURN d.embedding <=> \(vector: query) AS distance
      """
    // Both kinds number from the same counter, so the text stays unambiguous.
    #expect(cypher.text.contains("$p0"))
    #expect(cypher.text.contains("$p1"))
    #expect(cypher.parameters == ["p0": .string("north")])
    #expect(cypher.vectors == ["p1": query])

    let rows = try database.match(cypher)
    #expect(rows.count == 1)
    #expect(try rows[0].value("distance", as: Double.self) == 0)
  }
}

@Test func aVectorParameterWorksInAPredicate() throws {
  try withDocuments { database in
    let query: [Float] = [1, 0]
    let rows = try database.match(
      "MATCH (d:Doc) WHERE d.embedding <=> \(vector: query) < 0.5 RETURN d.name AS name")
    #expect(try rows.map { try $0.value("name", as: String.self) } == ["east"])
  }
}

@Test func aVectorParameterReachesTheJSONPathAndATransaction() throws {
  try withDocuments { database in
    let query: [Float] = [1, 0]
    let cypher: Cypher = """
      MATCH (d:Doc) WHERE d.name = \("east")
      RETURN d.embedding <=> \(vector: query) AS distance
      """
    #expect(try database.matchJSON(cypher) == #"[{"distance":0.0}]"#)

    // A transaction sees a vector it has not committed yet.
    try database.write { transaction in
      let node = try transaction.createNode(label: "Doc")
      try transaction.setProperty("name", onNode: node, to: .string("east again"))
      try transaction.setVector([1, 0], forKey: "embedding", onNode: node)

      let rows = try transaction.match(
        "MATCH (d:Doc) WHERE d.embedding <=> \(vector: query) < 0.5 RETURN d.name AS name")
      #expect(try rows.map { try $0.value("name", as: String.self) }.sorted() == [
        "east", "east again",
      ])
    }
  }
}

@Test func aSplicedFragmentKeepsItsVectorParameter() throws {
  try withDocuments { database in
    let query: [Float] = [0, 1]
    let distance: Cypher = "d.embedding <=> \(vector: query)"
    let cypher: Cypher = """
      MATCH (d:Doc) WHERE d.name <> \("east")
      RETURN d.name AS name, \(distance) AS distance
      """
    // The fragment's generated name was renumbered past the enclosing query's.
    #expect(cypher.parameters.count == 1)
    #expect(cypher.vectors.count == 1)
    #expect(cypher.parameters.keys.first != cypher.vectors.keys.first)

    let rows = try database.match(cypher)
    #expect(try rows.map { try $0.value("name", as: String.self) } == ["north"])
    #expect(try rows[0].value("distance", as: Double.self) == 0)
  }
}

@Test func aVectorParameterOfTheWrongWidthYieldsNoDistance() throws {
  try withDocuments { database in
    // Two dimensions are stored, so a three-dimensional query vector has no
    // distance to any of them. The engine does not refuse it: `<=>` evaluates
    // to NULL, which reaches Swift as `JSONValue.null`, and the rows still
    // come back.
    let query: [Float] = [1, 0, 0]
    let rows = try database.match(
      "MATCH (d:Doc) RETURN d.name AS name, d.embedding <=> \(vector: query) AS distance")
    #expect(rows.count == 2)
    #expect(rows.allSatisfy { $0.json("distance") == .null })
    #expect(rows.allSatisfy { $0["distance"] == .null })
  }
}
