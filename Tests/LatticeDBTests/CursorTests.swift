import Foundation
import Testing

@testable import LatticeDB

/// Rows now come from the native result cursor rather than from JSON text the
/// bridge wrote and Swift re-parsed. These cover what that changed.

private func withGraph<T>(_ body: (Database) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(path: path, configuration: .init(vectorDimensions: 2))
  try database.write { transaction in
    let ada = try transaction.createNode(label: "Person")
    try transaction.setProperty("name", onNode: ada, to: .string("Ada"))
    try transaction.setProperty("age", onNode: ada, to: .integer(36))
    try transaction.setProperty("rating", onNode: ada, to: .double(2.0))
    try transaction.setVector([3, 4], forKey: "embedding", onNode: ada)
  }
  return try body(database)
}

@Test func rowsKeepTheColumnOrderTheQueryAsked() throws {
  try withGraph { database in
    let rows = try database.match("MATCH (p:Person) RETURN p.name AS name, p.age AS age")
    let row = try #require(rows.first)
    // The cursor reports the engine's own order; parsing a JSON object could
    // only ever report the names sorted.
    #expect(row.columnNames == ["name", "age"])
    #expect(try database.matchJSON("MATCH (p:Person) RETURN p.name AS name, p.age AS age")
      == "[{\"name\":\"Ada\",\"age\":36}]")
  }
}

@Test func aRowBuiltFromJSONReportsItsColumnsSorted() throws {
  let rows = try parseRows("""
    [{"b":2,"a":1}]
    """)
  let row = try #require(rows.first)
  #expect(row.columnNames == ["a", "b"])
}

@Test func aStoredDoubleStaysADouble() throws {
  try withGraph { database in
    let row = try #require(try database.match("MATCH (p:Person) RETURN p.rating AS rating").first)
    // Rendering to JSON text used to print 2.0 as "2", which came back as an
    // integer. The cursor reports the kind the engine holds.
    #expect(row.json("rating") == .double(2))
    #expect(try row.value("rating", as: Double.self) == 2)
    // A whole number still reads as an Int, whichever kind carries it.
    #expect(try row.value("rating", as: Int.self) == 2)
  }
}

@Test func listAndMapColumnsArriveAsNestedValues() throws {
  try withGraph { database in
    let row = try #require(
      try database.match("MATCH (p:Person) RETURN [1, 2, 3] AS list, {a: 1} AS map").first)
    #expect(row.json("list") == .array([.integer(1), .integer(2), .integer(3)]))
    #expect(row.json("map") == .object(["a": .integer(1)]))
  }
}

@Test func aVectorColumnArrivesAsItsStoredNumbers() throws {
  try withGraph { database in
    let row = try #require(
      try database.match("MATCH (p:Person) RETURN p.embedding AS vector").first)
    // The cosine index holds the vector at unit length.
    #expect(row.json("vector") == .array([.double(0.6), .double(0.8)]))
  }
}

private struct Researcher: Decodable, Equatable {
  struct Detail: Decodable, Equatable {
    let rating: Double
  }
  let name: String
  let age: Int
  let nickname: String?
  let detail: Detail?
}

@Test func rowsDecodeWithoutARoundTripThroughData() throws {
  try withGraph { database in
    let people = try database.match(
      "MATCH (p:Person) RETURN p.name AS name, p.age AS age", as: Researcher.self)
    #expect(people == [Researcher(name: "Ada", age: 36, nickname: nil, detail: nil)])
  }
}

@Test func decodingNestedValuesAndArraysReadsTheTreeInPlace() throws {
  let row = Row(columns: [
    "name": .string("Ada"), "age": .integer(36),
    "detail": .object(["rating": .double(4.5)]),
  ])
  #expect(
    try row.decode(Researcher.self)
      == Researcher(name: "Ada", age: 36, nickname: nil, detail: Researcher.Detail(rating: 4.5)))

  struct Scores: Decodable, Equatable { let values: [Int] }
  let scores = Row(columns: ["values": .array([.integer(1), .integer(2)])])
  #expect(try scores.decode(Scores.self) == Scores(values: [1, 2]))
}

@Test func decodingTheWrongShapeSaysWhichColumnAndWhatItHeld() throws {
  let row = Row(columns: ["name": .integer(7), "age": .integer(36)])
  do {
    _ = try row.decode(Researcher.self)
    Issue.record("expected the decode to fail")
  } catch let error as DecodingError {
    guard case .typeMismatch(_, let context) = error else {
      Issue.record("expected a type mismatch, got \(error)")
      return
    }
    #expect(context.codingPath.map(\.stringValue) == ["name"])
    #expect(context.debugDescription.contains("an integer"))
  }
}

@Test func decodingAMissingColumnNamesTheKey() throws {
  let row = Row(columns: ["name": .string("Ada")])
  do {
    _ = try row.decode(Researcher.self)
    Issue.record("expected the decode to fail")
  } catch let error as DecodingError {
    guard case .keyNotFound(let key, _) = error else {
      Issue.record("expected a missing key, got \(error)")
      return
    }
    #expect(key.stringValue == "age")
  }
}

@Test func controlCharactersSurviveTheJSONRendering() throws {
  try withGraph { database in
    let json = try database.matchJSON(
      "MATCH (p:Person) RETURN $text AS text", parameters: ["text": .string("a\"b\\c\nd\u{01}e")])
    #expect(json == "[{\"text\":\"a\\\"b\\\\c\\nd\\u0001e\"}]")
    // And the value itself is untouched: the escaping is only the rendering.
    let row = try #require(
      try database.match(
        "MATCH (p:Person) RETURN $text AS text", parameters: ["text": .string("a\"b\\c\nd\u{01}e")]
      ).first)
    #expect(row["text"] == .string("a\"b\\c\nd\u{01}e"))
  }
}

@Test func aWritingQueryIsStillRefusedBeforeItRuns() throws {
  try withGraph { database in
    do {
      _ = try database.match("CREATE (p:Person) RETURN p")
      Issue.record("expected the writing query to be refused")
    } catch let error as QueryError {
      guard case .engine(let diagnostics) = error else {
        Issue.record("expected engine diagnostics, got \(error)")
        return
      }
      #expect(diagnostics.code == .readOnly)
      #expect(diagnostics.message?.contains("read-only path") == true)
    }
  }
}

@Test func rowsFromACursorAndFromJSONCompareEqual() throws {
  try withGraph { database in
    let fromCursor = try database.match("MATCH (p:Person) RETURN p.name AS name")
    let fromJSON = try parseRows("[{\"name\":\"Ada\"}]")
    // Equality is about the columns; only one of the two knows an order.
    #expect(fromCursor == fromJSON)
  }
}
