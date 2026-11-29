import Foundation
import Testing

@testable import LatticeDB

@Test func defaultConfigurationCreatesWritableDatabase() {
  let configuration = DatabaseConfiguration()
  #expect(configuration.createIfMissing)
  #expect(!configuration.readOnly)
}

@Test func graphWorkflowPersistsAndQueries() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(path: path)
  let ids = try database.write { transaction in
    let ada = try transaction.createNode(label: "Person")
    try transaction.setProperty("name", onNode: ada, to: .string("Ada"))
    let cafe = try transaction.createNode(label: "Place")
    try transaction.setProperty("name", onNode: cafe, to: .string("River Cafe"))
    _ = try transaction.createEdge(from: ada, to: cafe, type: "FREQUENTS")
    return (ada, cafe)
  }

  try database.read { transaction in
    let people = try transaction.nodeIDs(label: "Person")
    let labels = try transaction.labels(of: ids.0)
    let name = try transaction.nodePropertyJSON("name", of: ids.0)
    let edges = try transaction.edgesJSON(for: ids.0, outgoing: true)
    #expect(people == [ids.0])
    #expect(labels == ["Person"])
    #expect(name == "\"Ada\"")
    #expect(edges.contains("FREQUENTS"))
  }
  let rows = try database.matchJSON("MATCH (person:Person) RETURN person.name")
  #expect(rows == "[{\"person.name\":\"Ada\"}]")

  let parameterizedRows = try database.matchJSON(
    "MATCH (person:Person) WHERE person.name = $name RETURN person.name",
    parameters: ["name": .string("Ada")]
  )
  #expect(parameterizedRows == "[{\"person.name\":\"Ada\"}]")
}

@Test func graphMetadataIndexesAndDeletionLifecycle() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(path: path)
  let ids = try database.write { transaction in
    let person = try transaction.createNode(label: "Person")
    let event = try transaction.createNode(label: "Event")
    _ = try transaction.createEdge(from: person, to: event, type: "ATTENDS")
    return (person, event)
  }

  try database.createNodeIndex(label: "Person", property: "name")
  try database.createEdgeIndex(type: "ATTENDS", property: "rsvp")

  let types = try database.nodeTypes()
  #expect(types == ["Event", "Person"])

  let summary = try database.nodeSummaryJSON(ids.0)
  #expect(summary.contains("\"Person\""))
  #expect(summary.contains("\"ATTENDS\""))

  try database.write { transaction in
    try transaction.deleteEdge(from: ids.0, to: ids.1, type: "ATTENDS")
    #expect(try transaction.edgesJSON(for: ids.0, outgoing: true) == "[]")
    try transaction.deleteNode(ids.1)
    #expect(!(try transaction.nodeExists(ids.1)))
  }

  try database.dropEdgeIndex(type: "ATTENDS", property: "rsvp")
  try database.dropNodeIndex(label: "Person", property: "name")
}

@Test func schemaValidationAndTemporalValidityAreOptIn() throws {
  let schema = GraphSchema(
    nodes: [
      NodeSchema(
        label: "Person",
        properties: [
          "name": .init(kind: .string, required: true),
          "born": .init(kind: .integer),
        ],
        allowsAdditionalProperties: false
      )
    ],
    edges: [EdgeSchema(type: "KNOWS", properties: ["since": .init(kind: .integer, required: true)])]
  )

  #expect(throws: SchemaValidationError.missingRequiredProperty(entity: "Person", property: "name"))
  {
    try schema.validateNode(label: "Person", properties: [:])
  }
  #expect(
    throws: SchemaValidationError.invalidPropertyType(
      entity: "Person", property: "born", expected: .integer, actual: .string)
  ) {
    try schema.validateNode(
      label: "Person", properties: ["name": .string("Ada"), "born": .string("1815")])
  }

  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  let database = try Database(path: path)
  let node = try database.write { transaction in
    try schema.createNode(in: transaction, label: "Person", properties: ["name": .string("Ada")])
  }
  let validity = try TemporalValidity(
    validFrom: Date(timeIntervalSince1970: 1_000),
    validTo: Date(timeIntervalSince1970: 2_000)
  )
  #expect(validity.contains(Date(timeIntervalSince1970: 1_500)))
  #expect(!validity.contains(Date(timeIntervalSince1970: 2_000)))
  try database.write { transaction in
    try transaction.setTemporalValidity(validity, onNode: node)
  }
  let validFrom = try database.read { transaction in
    try transaction.nodePropertyJSON("validFrom", of: node)
  }
  #expect(validFrom == "1000000")

  let asOf = try TemporalAsOf(date: Date(timeIntervalSince1970: 1_500))
  let predicate = try asOf.predicate(for: "person")
  let rows = try database.matchJSON(
    "MATCH (person:Person) WHERE \(predicate) RETURN person.name",
    parameters: asOf.parameters
  )
  #expect(rows == "[{\"person.name\":\"Ada\"}]")
}

@Test func deletingAConnectedNodeNeedsDetaching() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(path: path)
  let ids = try database.write { transaction -> (NodeID, NodeID) in
    let ada = try transaction.createNode(label: "Person")
    let cafe = try transaction.createNode(label: "Place")
    _ = try transaction.createEdge(from: ada, to: cafe, type: "FREQUENTS")
    return (ada, cafe)
  }

  // A plain delete would leave the edge pointing at nothing, so the engine
  // refuses it and deletes nothing.
  try database.write { transaction in
    var refused: LatticeError?
    do { try transaction.deleteNode(ids.1) } catch let error as LatticeError { refused = error }
    #expect(refused?.code == .hasRelationships)
    try #expect(transaction.nodeExists(ids.1))
  }

  try database.write { transaction in
    try transaction.detachDeleteNode(ids.1)
    try #expect(!transaction.nodeExists(ids.1))
    // The edge went with it, so nothing dangles off the node that survives.
    try #expect(transaction.neighbors(of: ids.0).isEmpty)
  }
}

@Test func vectorsReadBackAndCanBeRemoved() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(path: path, configuration: .init(vectorDimensions: 2))
  let node = try database.write { transaction -> NodeID in
    let node = try transaction.createNode(label: "Doc")
    try transaction.setVector([3, 4], forKey: "embedding", onNode: node)
    // Before the commit, the vector reads back exactly as written.
    try #expect(transaction.vector(forKey: "embedding", onNode: node) == [3, 4])
    return node
  }

  // The cosine index keeps each vector at unit length and holds no other copy,
  // so a committed vector reads back normalized, same direction.
  try database.read { transaction in
    try #expect(transaction.vector(forKey: "embedding", onNode: node) == [0.6, 0.8])
  }

  try database.write { transaction in
    try transaction.removeVector(forKey: "embedding", onNode: node)
    try #expect(transaction.vector(forKey: "embedding", onNode: node) == nil)
    // Removal takes it out of the index, not just off the node.
    try #expect(transaction.vectorSearch([3, 4], limit: 5).isEmpty)
    // Removing a vector the node does not have changes nothing.
    try transaction.removeVector(forKey: "embedding", onNode: node)
  }
}

@Test func aDatabaseWithoutVectorsReadsBackNoVector() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(path: path)
  try database.write { transaction in
    let node = try transaction.createNode(label: "Doc")
    // No vector index is not an error to read or to clear, only to write.
    try #expect(transaction.vector(forKey: "embedding", onNode: node) == nil)
    try transaction.removeVector(forKey: "embedding", onNode: node)
  }
}

@Test func nativeErrorsReadAsNamedCodesWithMessages() throws {
  let known = LatticeError.native(-17)
  #expect(known.code == .hasRelationships)
  // The engine's own text, rather than a number the caller has to look up.
  #expect(known.message?.isEmpty == false)
  #expect(known.description.contains("hasRelationships"))

  // A code this release does not name stays readable rather than crashing.
  let unknown = LatticeError.native(-99)
  #expect(unknown.code == nil)
  #expect(unknown.description.contains("native(-99)"))

  #expect(LatticeError.transactionClosed.code == nil)
  #expect(LatticeError.transactionClosed.message == nil)

  // Every code the header documents is named.
  #expect(LatticeError.Code.allCases.count == 19)
  #expect(LatticeError.Code(rawValue: -4) == .notFound)
}

@Test func theVectorMetricIsFixedWhenTheIndexIsCreated() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  // Euclidean stores each vector as given, where cosine scales it to unit
  // length. Done in a function so the handle is released before the reopen.
  func createEuclidean() throws {
    let database = try Database(
      path: path, configuration: .init(vectorDimensions: 2, vectorMetric: .euclidean))
    let node = try database.write { transaction -> NodeID in
      let node = try transaction.createNode(label: "Doc")
      try transaction.setVector([3, 4], forKey: "embedding", onNode: node)
      return node
    }
    try database.read { transaction in
      try #expect(transaction.vector(forKey: "embedding", onNode: node) == [3, 4])
    }
  }
  try createEuclidean()

  // The file records the index's configuration, so an open that contradicts it
  // is refused rather than silently reinterpreting the stored vectors.
  do {
    _ = try Database(
      path: path, configuration: .init(vectorDimensions: 2, vectorMetric: .cosine))
    Issue.record("expected the mismatched metric to be refused")
  } catch let error as LatticeError {
    #expect(error.code == .configurationMismatch)
  }
}

@Test func anIndexOptionOutOfRangeIsRefused() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  // HNSW connections run from 2 through 32.
  do {
    _ = try Database(
      path: path, configuration: .init(vectorDimensions: 2, vectorConnections: 64))
    Issue.record("expected the out-of-range connection count to be refused")
  } catch let error as LatticeError {
    #expect(error.code == .invalidArgument)
  }
}

@Test func durabilityAndChangefeedOptionsReachTheEngine() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  let database = try Database(
    path: path,
    configuration: .init(
      syncMode: .normal, fullFileSync: .off, changefeedRetention: .newest(events: 8),
      locking: false, cacheSizeMegabytes: 8, pageSize: 8192))
  let node = try database.write { transaction -> NodeID in
    let node = try transaction.createNode(label: "Note")
    try transaction.setProperty("body", onNode: node, to: .string("committed without a sync"))
    return node
  }
  try database.read { transaction in
    try #expect(transaction.nodePropertyJSON("body", of: node).contains("without a sync"))
  }
}

@Test func changefeedAgeRetentionCarriesMilliseconds() {
  #expect(DatabaseConfiguration.ChangefeedRetention.within(.seconds(90)).nativeValue == 90_000)
  #expect(DatabaseConfiguration.ChangefeedRetention.within(.milliseconds(1)).nativeValue == 1)
  // Sub-millisecond spans round down, which the engine then refuses as 0.
  #expect(DatabaseConfiguration.ChangefeedRetention.within(.microseconds(1)).nativeValue == 0)
  #expect(DatabaseConfiguration.ChangefeedRetention.newest(events: 12).nativeValue == 12)
  #expect(DatabaseConfiguration.ChangefeedRetention.all.nativeValue == 0)
}
