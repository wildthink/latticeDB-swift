import Foundation
import Testing

@testable import LatticeDB

/// `match` refuses any query that can write, whatever transaction it is given.
/// `execute` is the method that runs one, and needs a writable transaction.

private func withGraph<T>(_ body: (Database) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  return try body(try Database(path: path))
}

/// The diagnostics of a query the package or the engine refused.
private func refusal(_ body: () throws -> Void) -> QueryDiagnostics? {
  do {
    try body()
    return nil
  } catch let error as QueryError {
    guard case .engine(let diagnostics) = error else { return nil }
    return diagnostics
  } catch {
    return nil
  }
}

@Test func executeRunsAWritingQueryInABorrowedWriteTransaction() throws {
  try withGraph { database in
    let id = try database.write { transaction -> Int64 in
      let rows = try transaction.execute(
        "CREATE (p:Person {name: \("Ada")}) RETURN id(p) AS id")
      #expect(rows.count == 1)
      return try rows[0].value("id", as: Int64.self)
    }
    #expect(id > 0)

    let rows = try database.match("MATCH (p:Person) RETURN p.name AS name")
    try #expect(rows.map { try $0.value("name", as: String.self) } == ["Ada"])
  }
}

@Test func writesFromAnExecutedQueryBelongToTheTransaction() throws {
  try withGraph { database in
    // The query's writes are visible to the rest of the transaction before it
    // commits, as any other write in it would be.
    try database.write { transaction in
      try transaction.execute("CREATE (p:Person {name: \("Grace")})")
      let rows = try transaction.match("MATCH (p:Person) RETURN p.name AS name")
      try #expect(rows.map { try $0.value("name", as: String.self) } == ["Grace"])
    }

    // And they roll back with it.
    struct Abort: Error {}
    try? database.write { transaction in
      try transaction.execute("CREATE (p:Person {name: \("Hedy")})")
      throw Abort()
    }
    let names = try database.match("MATCH (p:Person) RETURN p.name AS name")
      .map { try $0.value("name", as: String.self) }
    #expect(names == ["Grace"])
  }
}

@Test func executeOnADatabaseOpensItsOwnWriteTransaction() throws {
  try withGraph { database in
    try database.execute("CREATE (p:Person {name: \("Ada")})")
    let rows = try database.match("MATCH (p:Person) RETURN p.name AS name")
    try #expect(rows.map { try $0.value("name", as: String.self) } == ["Ada"])
  }
}

@Test func executeDecodesTheRowsAQueryReturned() throws {
  struct Created: Decodable, Equatable {
    let name: String
  }
  try withGraph { database in
    let created = try database.execute(
      "CREATE (p:Person {name: \("Ada")}) RETURN p.name AS name", as: Created.self)
    #expect(created == [Created(name: "Ada")])
  }
}

@Test func executeInAReadTransactionSaysTheTransactionIsReadOnly() throws {
  try withGraph { database in
    let diagnostics = refusal {
      try database.read { try $0.execute("CREATE (p:Person)") }
    }
    #expect(diagnostics?.code == .readOnly)
    #expect(diagnostics?.message == "this query writes, and this transaction is read-only")
  }
}

@Test func matchStillRefusesAWritingQueryInAWriteTransaction() throws {
  try withGraph { database in
    let diagnostics = refusal {
      try database.write { try $0.match("CREATE (p:Person)") }
    }
    #expect(diagnostics?.code == .readOnly)
    #expect(diagnostics?.message == "this query writes, and match does not run it; use execute")

    // Nothing was created: the query was refused before it ran.
    try #expect(database.match("MATCH (p:Person) RETURN id(p) AS id").isEmpty)
  }
}

@Test func matchOnTheDatabaseKeepsItsOwnRefusalMessage() throws {
  try withGraph { database in
    let diagnostics = refusal { _ = try database.match("CREATE (p:Person)") }
    #expect(diagnostics?.message == "this query writes, and runs through a read-only path")
  }
}

@Test func aFailingExecutedQueryStillCarriesTheEnginesDiagnostics() throws {
  try withGraph { database in
    let diagnostics = refusal {
      try database.write { try $0.execute("CREATE (p:Person) RETRUN p") }
    }
    #expect(diagnostics?.stage == .parse)
    #expect(diagnostics?.location?.line == 1)
  }
}

@Test func aReadOnlyQueryRunsThroughExecuteToo() throws {
  try withGraph { database in
    try database.execute("CREATE (p:Person {name: \("Ada")})")
    let rows = try database.write { try $0.execute("MATCH (p:Person) RETURN p.name AS name") }
    try #expect(rows.map { try $0.value("name", as: String.self) } == ["Ada"])
  }
}

@Test func aTransactionKnowsWhetherItCanWrite() throws {
  try withGraph { database in
    try database.read { #expect(!$0.isWritable) }
    try database.write { #expect($0.isWritable) }
  }
}
