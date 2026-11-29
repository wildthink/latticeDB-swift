import Foundation
import Testing

@testable import LatticeDB

/// A node's labels come back from the native API as one comma-joined string
/// with no escaping, so a label carrying a comma cannot be read back as one
/// label. These cover refusing it at the write.

private func withGraph<T>(_ body: (Database) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  return try body(try Database(path: path))
}

@Test func aLabelContainingACommaIsRefused() throws {
  try withGraph { database in
    try database.write { transaction in
      let node = try transaction.createNode(label: "Person")

      var refusedCreate: LabelError?
      do {
        _ = try transaction.createNode(label: "Odd,Label")
      } catch let error as LabelError {
        refusedCreate = error
      }
      #expect(refusedCreate == .commaInLabel("Odd,Label"))

      var refusedAdd: LabelError?
      do {
        try transaction.addLabel("A,B", to: node)
      } catch let error as LabelError {
        refusedAdd = error
      }
      #expect(refusedAdd == .commaInLabel("A,B"))

      // Nothing was written, so the node still carries only its own label.
      try #expect(transaction.labels(of: node) == ["Person"])
    }
  }
}

@Test func labelsWithoutACommaRoundTripIncludingSpacesAndUnicode() throws {
  try withGraph { database in
    try database.write { transaction in
      let node = try transaction.createNode(label: "With Space")
      try transaction.addLabel("Ünïcode", to: node)
      try #expect(transaction.labels(of: node).sorted() == ["With Space", "Ünïcode"])

      // An empty label creates an unlabeled node, as passing none does.
      try #expect(transaction.labels(of: transaction.createNode(label: "")) == [])
      try #expect(transaction.labels(of: transaction.createNode()) == [])
    }
  }
}

@Test func aCommaIsStillAllowedWhenRemovingALabel() throws {
  try withGraph { database in
    try database.write { transaction in
      // Removing a label written by a release that refused nothing must stay
      // possible, so removeLabel does not validate. Removing one that is not
      // there changes nothing.
      let node = try transaction.createNode(label: "Person")
      try transaction.removeLabel("Odd,Label", from: node)
      try #expect(transaction.labels(of: node) == ["Person"])
    }
  }
}
