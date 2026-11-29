import Foundation
import LatticeDB
import Testing

@testable import LatticeMemory

/// Evidence metadata lives in one `metadata` property holding a map. Before
/// that it was a separator-joined list of names plus one `meta_<name>`
/// property per entry, because the native API cannot enumerate properties by
/// prefix. A database written that way still has to read, so these pin both
/// layouts — with the on-disk names spelled out, since that is what an old
/// file actually holds.

private let schema: MemorySchema = [:]

private func withStore<T>(_ body: (MemoryStore) throws -> T) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("memory-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  return try body(try MemoryStore(path: path, schema: schema))
}

/// The node holding `id`, which both layouts are keyed by.
private func locate(_ id: RecordID, in store: MemoryStore) throws -> NodeID {
  try store.database.read { transaction in
    try #require(
      try transaction.nodeIDs(
        label: "Evidence", property: "id", equals: .string(id.rawValue), limit: 1
      ).first)
  }
}

@Test func metadataIsWrittenAsOneMapProperty() throws {
  try withStore { store in
    let evidence = try store.record(
      EvidenceDraft(
        text: "Switched to pnpm.",
        metadata: ["author": .string("sam"), "files": .integer(3)])
    ).evidence
    let node = try locate(evidence.id, in: store)

    try store.database.read { transaction in
      try #expect(
        transaction.structuredProperty("metadata", ofNode: node)
          == .object(["author": .string("sam"), "files": .integer(3)]))
      // The sentinel the old layout needed is not written any more.
      try #expect(transaction.propertyValue("metadataKeys", ofNode: node) == .null)
      try #expect(transaction.propertyValue("meta_author", ofNode: node) == .null)
    }
  }
}

@Test func metadataInTheOlderLayoutStillReads() throws {
  try withStore { store in
    let evidence = try store.record(
      EvidenceDraft(text: "Switched to pnpm.", metadata: ["author": .string("sam")])
    ).evidence
    let node = try locate(evidence.id, in: store)

    // Put the node back into the layout an earlier release wrote.
    try store.database.write { transaction in
      try transaction.removeProperty("metadata", fromNode: node)
      try transaction.setProperty(
        "metadataKeys", onNode: node, to: .string(["author", "files"].joined(separator: "\u{1F}")))
      try transaction.setProperty("meta_author", onNode: node, to: .string("robin"))
      try transaction.setProperty("meta_files", onNode: node, to: .integer(9))
    }

    let stored = try #require(try store.evidence(evidence.id))
    #expect(stored.metadata == ["author": .string("robin"), "files": .integer(9)])
    #expect(stored.text == "Switched to pnpm.")
  }
}

@Test func redactingClearsBothLayouts() throws {
  try withStore { store in
    let evidence = try store.record(
      EvidenceDraft(text: "my home address", metadata: ["author": .string("sam")])
    ).evidence
    let node = try locate(evidence.id, in: store)

    // An old-layout node, redacted: the sentinel and the prefixed property
    // have to go too, not only the map a new node would carry.
    try store.database.write { transaction in
      try transaction.removeProperty("metadata", fromNode: node)
      try transaction.setProperty("metadataKeys", onNode: node, to: .string("author"))
      try transaction.setProperty("meta_author", onNode: node, to: .string("sam"))
    }

    try store.forget(.identifiers([evidence.id]))

    let stored = try #require(try store.evidence(evidence.id))
    #expect(stored.isForgotten)
    #expect(stored.metadata.isEmpty)
    try store.database.read { transaction in
      try #expect(transaction.propertyValue("metadataKeys", ofNode: node) == .null)
      try #expect(transaction.propertyValue("meta_author", ofNode: node) == .null)
      try #expect(transaction.structuredProperty("metadata", ofNode: node) == .null)
    }
  }
}
