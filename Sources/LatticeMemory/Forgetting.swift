import Foundation
import LatticeDB

// MARK: - Request

/// How thoroughly to forget.
public enum ForgetMode: String, Sendable {
  /// Keep the record's identifier, kind, and timestamps; discard its text,
  /// metadata, and vector.
  ///
  /// A reference to a tombstone resolves to "this was forgotten" rather than to
  /// nothing, so an audit can show that a deletion happened and when. This is
  /// the default, and the right choice unless something obliges you to leave no
  /// trace.
  case tombstone

  /// Delete the record outright, leaving nothing behind — not even the fact that
  /// it existed.
  ///
  /// Use this when a tombstone is itself too much, such as an erasure request
  /// you must be able to certify. Afterwards ``MemoryStore/evidence(_:)`` returns
  /// `nil` for the identifier, exactly as it would for one never stored.
  case erase
}

/// Which records to forget, and how.
///
/// A request must name something. One with no identifiers and no filters is
/// refused with ``ForgetError/unconstrained``, because "forget everything" is
/// too easy to write by accident and too hard to undo.
public struct ForgetRequest: Sendable {
  /// Evidence to forget by identifier.
  public var identifiers: [RecordID]

  /// Forget evidence whose text matches this full-text query.
  public var query: String?

  /// Forget evidence in exactly this scope.
  ///
  /// This matches the stored scope exactly rather than by visibility. Forgetting
  /// is destructive, so a broad scope must not reach records that merely happen
  /// to be visible from it.
  public var scope: Scope?

  /// Forget only these evidence kinds.
  public var evidenceKinds: Set<String>?

  /// Forget only evidence that occurred in this window.
  public var occurredIn: Range<Date>?

  /// How thoroughly to forget.
  public var mode: ForgetMode

  /// The most records one request may forget.
  ///
  /// A cap turns an over-broad filter into a truncated report rather than a
  /// cleared store. ``ForgetReport/wasTruncated`` says when it was reached.
  public var limit: Int

  public init(
    identifiers: [RecordID] = [], query: String? = nil, scope: Scope? = nil,
    evidenceKinds: Set<String>? = nil, occurredIn: Range<Date>? = nil,
    mode: ForgetMode = .tombstone, limit: Int = 1_000
  ) {
    self.identifiers = identifiers
    self.query = query
    self.scope = scope
    self.evidenceKinds = evidenceKinds
    self.occurredIn = occurredIn
    self.mode = mode
    self.limit = limit
  }

  /// Forgets specific records.
  public static func identifiers(
    _ identifiers: [RecordID], mode: ForgetMode = .tombstone
  ) -> ForgetRequest {
    ForgetRequest(identifiers: identifiers, mode: mode)
  }

  /// Forgets everything matching a set of filters.
  public static func matching(
    query: String? = nil, scope: Scope? = nil, kinds: Set<String>? = nil,
    occurredIn: Range<Date>? = nil, mode: ForgetMode = .tombstone, limit: Int = 1_000
  ) -> ForgetRequest {
    ForgetRequest(
      query: query, scope: scope, evidenceKinds: kinds, occurredIn: occurredIn, mode: mode,
      limit: limit)
  }

  var isConstrained: Bool {
    !identifiers.isEmpty || query != nil || scope != nil || evidenceKinds != nil
      || occurredIn != nil
  }
}

/// A failure raised before anything is forgotten.
public enum ForgetError: Error, Sendable, Equatable {
  /// The request named neither identifiers nor any filter, so it would have
  /// matched the whole store.
  case unconstrained
}

// MARK: - Report

/// An assertion that lost some of its support but not all of it.
public struct WeakenedAssertion: Sendable, Equatable {
  /// The assertion.
  public let id: RecordID

  /// The citations it lost.
  public let removedEvidence: [RecordID]

  /// The citations it keeps, which are why it survives.
  public let remainingEvidence: [RecordID]

  /// Whether its quote was dropped because the text it quoted is gone.
  public let lostQuote: Bool
}

/// What forgetting did, or would do.
///
/// The same type is returned by ``MemoryStore/forget(_:)`` and
/// ``MemoryStore/forgetPreview(_:)``; ``wasApplied`` distinguishes them. Run the
/// preview first when the request uses filters — the closure can reach further
/// than it looks.
public struct ForgetReport: Sendable, Equatable {
  /// The evidence forgotten, or that would be.
  public let evidence: [RecordID]

  /// Assertions that lost every citation and were therefore retracted and
  /// redacted.
  public let retractedAssertions: [RecordID]

  /// Assertions that lost some citations and survived on the rest.
  public let weakenedAssertions: [WeakenedAssertion]

  /// The mode the request asked for.
  public let mode: ForgetMode

  /// Whether this was written, or only computed.
  public let wasApplied: Bool

  /// Whether ``ForgetRequest/limit`` cut the selection short.
  public let wasTruncated: Bool

  /// Whether anything was selected at all.
  public var isEmpty: Bool { evidence.isEmpty }
}

// MARK: - Pipeline

extension MemoryStore {
  /// Reports what ``forget(_:)`` would do, without changing anything.
  ///
  /// Worth running whenever the request selects by filter rather than by
  /// identifier: forgetting propagates, so a request that names three records
  /// may retract a dozen assertions.
  public func forgetPreview(_ request: ForgetRequest) throws -> ForgetReport {
    guard request.isConstrained else { throw ForgetError.unconstrained }
    return try database.read { transaction in
      try plan(request, applied: false, in: transaction)
    }
  }

  /// Forgets the selected evidence and everything derived from it.
  ///
  /// Propagation is the point. Discarding a record while the conclusions drawn
  /// from it stay readable does not forget anything, so:
  ///
  /// - An assertion whose citations are **all** forgotten is retracted, and — in
  ///   ``ForgetMode/tombstone`` — has its value, text, and quote redacted too.
  ///   A quote is a verbatim copy of the forgotten text; leaving it would be the
  ///   whole leak.
  /// - An assertion with **surviving** citations stands, minus the forgotten
  ///   ones. It loses its quote only when the text it quoted is among them.
  ///
  /// Supersession is not undone. That a value was replaced remains true whatever
  /// happens to the evidence for the replacement, so a superseded assertion is
  /// never resurrected by forgetting the one that displaced it.
  ///
  /// Everything happens in one transaction.
  ///
  /// - Throws: ``ForgetError/unconstrained`` when the request names nothing.
  @discardableResult
  public func forget(_ request: ForgetRequest) throws -> ForgetReport {
    guard request.isConstrained else { throw ForgetError.unconstrained }
    let now = clock()
    return try database.write { transaction in
      let report = try plan(request, applied: true, in: transaction)

      for weakened in report.weakenedAssertions {
        guard let node = try locate(weakened.id, label: Labels.assertion, in: transaction) else {
          continue
        }
        if weakened.lostQuote {
          try transaction.setProperty(Keys.quote, onNode: node, to: .null)
        }
        // In tombstone mode the evidence node survives, so the citation edge has
        // to be cut explicitly. Erasing the node takes its edges with it.
        if request.mode == .tombstone {
          for evidence in weakened.removedEvidence {
            if let target = try locate(evidence, label: Labels.evidence, in: transaction) {
              try transaction.deleteEdge(from: node, to: target, type: Edges.evidencedBy)
            }
          }
        }
      }

      for id in report.retractedAssertions {
        guard let node = try locate(id, label: Labels.assertion, in: transaction) else { continue }
        try transaction.setProperty(
          Keys.state, onNode: node, to: .string(AssertionState.retracted.rawValue))
        try transaction.setProperty(Keys.validTo, onNode: node, to: now.latticeValue)
        if request.mode == .tombstone {
          try redactAssertion(node, in: transaction)
        } else {
          // An assertion cites its evidence and may supersede another, so a
          // plain delete would be refused for the edges it still has. Facets
          // come off first: detaching them prunes any facet left tagging
          // nothing, which deleting the node alone would orphan rather than
          // remove.
          try detachFacets(from: node, in: transaction)
          try transaction.detachDeleteNode(node)
        }
      }

      for id in report.evidence {
        try publishEvent(EventKind.evidenceForgotten, id, in: transaction)
        guard let node = try locate(id, label: Labels.evidence, in: transaction) else { continue }
        if request.mode == .tombstone {
          try redactEvidence(node, at: now, in: transaction)
        } else {
          // Citations from assertions, and the facets this record was tagged
          // with, are edges a plain delete would refuse. See the assertion
          // branch above for why the facets come off separately.
          try detachFacets(from: node, in: transaction)
          try transaction.detachDeleteNode(node)
        }
      }

      return report
    }
  }

  // MARK: - Closure

  private func plan(
    _ request: ForgetRequest, applied: Bool, in transaction: Transaction
  ) throws -> ForgetReport {
    let (targets, wasTruncated) = try select(request, in: transaction)
    let selected = Set(targets)

    var retracted: [RecordID] = []
    var weakened: [WeakenedAssertion] = []
    var seen: Set<RecordID> = []

    for id in targets {
      guard let node = try locate(id, label: Labels.evidence, in: transaction) else { continue }
      let dependents = try transaction.neighbors(
        of: node, outgoing: false, type: EdgeType(Edges.evidencedBy))
      for dependent in dependents {
        let assertion = try readAssertion(dependent, in: transaction)
        guard seen.insert(assertion.id).inserted else { continue }
        let removed = assertion.evidence.filter { selected.contains($0) }
        let remaining = assertion.evidence.filter { !selected.contains($0) }
        if remaining.isEmpty {
          retracted.append(assertion.id)
        } else {
          weakened.append(
            WeakenedAssertion(
              id: assertion.id, removedEvidence: removed, remainingEvidence: remaining,
              lostQuote: try quoteIsLost(assertion, remaining: remaining, in: transaction)))
        }
      }
    }

    return ForgetReport(
      evidence: targets, retractedAssertions: retracted, weakenedAssertions: weakened,
      mode: request.mode, wasApplied: applied, wasTruncated: wasTruncated)
  }

  /// Whether an assertion's quote can still be found in evidence that survives.
  ///
  /// A quote is verbatim text lifted from evidence. Once the record it came from
  /// is gone, keeping the quote would keep the very words the request asked to
  /// forget — unless some other surviving citation happens to contain them.
  private func quoteIsLost(
    _ assertion: Assertion, remaining: [RecordID], in transaction: Transaction
  ) throws -> Bool {
    guard let quote = assertion.quote else { return false }
    for id in remaining {
      guard let node = try locate(id, label: Labels.evidence, in: transaction) else { continue }
      if try readEvidence(node, in: transaction).text.contains(quote) { return false }
    }
    return true
  }

  private func select(
    _ request: ForgetRequest, in transaction: Transaction
  ) throws -> (targets: [RecordID], wasTruncated: Bool) {
    let selection = try selectEvidence(
      identifiers: request.identifiers, query: request.query, scope: request.scope,
      kinds: request.evidenceKinds, occurredIn: request.occurredIn, limit: request.limit,
      in: transaction)
    return (selection.evidence.map(\.id), selection.wasTruncated)
  }

  // MARK: - Redaction

  private func redactEvidence(_ node: NodeID, at now: Date, in transaction: Transaction) throws {
    let evidence = try readEvidence(node, in: transaction)
    try transaction.setProperty(Keys.text, onNode: node, to: .string(""))
    try transaction.removeProperty(Keys.metadata, fromNode: node)
    // A node written before metadata became one map keeps its sentinel and its
    // prefixed properties, so redaction has to clear those too. For a node
    // written since, every one of these is a no-op removal.
    for key in evidence.metadata.keys {
      try transaction.removeProperty(Keys.metadataPrefix + key, fromNode: node)
    }
    try transaction.removeProperty(Keys.metadataKeys, fromNode: node)
    try transaction.setProperty(Keys.forgotten, onNode: node, to: .bool(true))
    try transaction.setProperty(Keys.forgottenAt, onNode: node, to: now.latticeValue)
    try detachFacets(from: node, in: transaction)
    try clearVector(node, in: transaction)
  }

  private func redactAssertion(_ node: NodeID, in transaction: Transaction) throws {
    try transaction.setProperty(Keys.text, onNode: node, to: .string(""))
    try transaction.setProperty(Keys.quote, onNode: node, to: .null)
    try transaction.setProperty(Keys.value, onNode: node, to: .null)
    try detachFacets(from: node, in: transaction)
    try clearVector(node, in: transaction)
  }

  /// Removes a record's embedding.
  ///
  /// An embedding of forgotten text would still answer a nearest-neighbor
  /// search for it, so the vector goes rather than being filtered out
  /// afterwards: a removed vector is not a candidate at all.
  ///
  /// This runs whether or not the store has an embedder. A store reopened
  /// without one still holds whatever vectors were written while it had one,
  /// and those are exactly what a tombstone has to clear.
  private func clearVector(_ node: NodeID, in transaction: Transaction) throws {
    try transaction.removeVector(forKey: Keys.embedding, onNode: node)
  }
}
