import Foundation
import Testing

@testable import LatticeDB

/// A commit is durable once it is in the write-ahead log; a checkpoint folds
/// that log into the database file. These cover the Swift surface over
/// `lattice_checkpoint`, `lattice_set_auto_checkpoint`, and the changefeed
/// status a checkpoint moves.

/// Runs `body` with a database at a fresh temporary path, removed afterwards.
private func withDatabase<T>(
  configuration: DatabaseConfiguration = .init(), _ body: (Database) throws -> T
) throws -> T {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }
  return try body(try Database(path: path, configuration: configuration))
}

/// Commits `count` separate transactions, so the log holds several commits.
private func commitPeople(_ count: Int, to database: Database) throws {
  for index in 0..<count {
    try database.write { transaction in
      let node = try transaction.createNode(label: "Person")
      try transaction.setProperty("n", onNode: node, to: .integer(Int64(index)))
    }
  }
}

@Test func aTruncatingCheckpointEmptiesTheLog() throws {
  try withDatabase { database in
    try commitPeople(5, to: database)
    let stats = try database.checkpoint()
    #expect(stats.logEmptied)
    #expect(stats.pagesFlushed > 0)
    #expect(stats.logPosition > 0)
    #expect(stats.duration > .zero)
  }
}

@Test func aPassiveCheckpointLeavesTheLogInPlace() throws {
  try withDatabase { database in
    try commitPeople(5, to: database)
    let stats = try database.checkpoint(.passive)
    #expect(stats.pagesFlushed > 0)
    #expect(!stats.logEmptied)

    // The pages are in the file now, so a following truncate writes none —
    // but it is still the mode that empties the log.
    let truncate = try database.checkpoint(.truncate)
    #expect(truncate.pagesFlushed == 0)
    #expect(truncate.logEmptied)
  }
}

@Test func automaticCheckpointsCanBeSwitchedOffAndBackOn() throws {
  try withDatabase { database in
    // 0 leaves checkpoints to checkpoint(_:) entirely.
    try database.setAutoCheckpoint(maxWALFrames: 0)
    try commitPeople(5, to: database)
    try #expect(database.checkpoint().logEmptied)

    try database.setAutoCheckpoint(maxWALFrames: 8, minInterval: .milliseconds(250))
    try commitPeople(5, to: database)
  }
}

@Test func aReadOnlyDatabaseRefusesACheckpoint() throws {
  let path = FileManager.default.temporaryDirectory
    .appendingPathComponent("latticedb-\(UUID().uuidString).db")
    .path
  defer { try? FileManager.default.removeItem(atPath: path) }

  // Only one process may hold the file, so the writer has to go first.
  do {
    let database = try Database(path: path)
    try commitPeople(1, to: database)
    try database.checkpoint()
  }

  let readOnly = try Database(
    path: path, configuration: .init(createIfMissing: false, readOnly: true))
  var refused: LatticeError?
  do { try readOnly.checkpoint() } catch let error as LatticeError { refused = error }
  #expect(refused?.code == .readOnly)

  // Setting the interval, by contrast, is accepted and has no effect.
  try readOnly.setAutoCheckpoint(maxWALFrames: 16)
}

// MARK: - The changefeed a checkpoint trims

@Test func changefeedStatusReportsTheRecordedRetention() throws {
  try withDatabase(configuration: .init(changefeedRetention: .newest(events: 4))) { database in
    try commitPeople(3, to: database)
    let status = try database.changefeedStatus()
    #expect(status.retention == .newest(events: 4))
    #expect(status.oldestSequence == 1)
    #expect(status.lastSequence > status.oldestSequence)
  }
}

@Test func anAgeRetentionReadsBackInMilliseconds() throws {
  let configuration = DatabaseConfiguration(changefeedRetention: .within(.seconds(90)))
  try withDatabase(configuration: configuration) { database in
    try #expect(database.changefeedStatus().retention == .within(.milliseconds(90_000)))
  }
}

@Test func aCheckpointAppliesChangefeedRetention() throws {
  try withDatabase(configuration: .init(changefeedRetention: .newest(events: 1))) { database in
    try commitPeople(5, to: database)
    let before = try database.changefeedStatus()
    #expect(before.oldestSequence == 1)

    try database.checkpoint()

    // Retention drops the oldest events at checkpoints: one event is left.
    let after = try database.changefeedStatus()
    #expect(after.lastSequence == before.lastSequence)
    #expect(after.oldestSequence == after.lastSequence)
  }
}

@Test func trimmingTheChangefeedAppliesRetentionWithoutACheckpoint() throws {
  try withDatabase(configuration: .init(changefeedRetention: .newest(events: 1))) { database in
    try commitPeople(5, to: database)
    let removed = try database.trimChangefeed()
    #expect(removed > 0)

    let status = try database.changefeedStatus()
    #expect(status.oldestSequence == status.lastSequence)
  }
}

@Test func trimmingTheChangefeedInsideAWriteIsRefused() throws {
  try withDatabase(configuration: .init(changefeedRetention: .newest(events: 1))) { database in
    try commitPeople(2, to: database)
    var refused: LatticeError?
    do {
      try database.write { _ in try database.trimChangefeed() }
    } catch let error as LatticeError {
      refused = error
    }
    #expect(refused?.code == .lockTimeout)
  }
}
