import LatticeBridge

extension Database {
  /// How much of the write-ahead log a checkpoint folds into the database file.
  ///
  /// A commit is durable once it is in the log. A checkpoint writes the pages
  /// those commits changed into the database file itself, and can then empty
  /// the log.
  public enum CheckpointMode: Sendable, Hashable {
    /// Write the changed pages, but give way if any of them is in use: then
    /// nothing is written and ``Database/CheckpointStats/pagesFlushed`` is 0.
    /// Leaves the log in place.
    case passive
    /// Write every changed page, and leave the log in place so that anything
    /// reading it keeps its position.
    case full
    /// ``full``, then empty the log. The only mode that bounds the log's size,
    /// and the one automatic checkpoints use.
    case truncate

    var native: lattice_checkpoint_mode {
      switch self {
      case .passive: LATTICE_CHECKPOINT_PASSIVE
      case .full: LATTICE_CHECKPOINT_FULL
      case .truncate: LATTICE_CHECKPOINT_TRUNCATE
      }
    }
  }

  /// What a checkpoint did.
  public struct CheckpointStats: Sendable, Equatable {
    /// Pages written into the database file.
    public let pagesFlushed: Int

    /// How long the checkpoint took.
    public let duration: Duration

    /// The log position the database file now holds.
    public let logPosition: UInt64

    /// Whether the log was emptied.
    public let logEmptied: Bool
  }

  /// Checkpoints now, folding the log into the database file.
  ///
  /// Commits checkpoint on their own once the log grows past a threshold —
  /// ``setAutoCheckpoint(maxWALFrames:minInterval:)`` sets it — and opening and
  /// closing a database fold whatever the log holds into the file. Call this to
  /// choose when the pause happens instead of leaving it to a commit, and read
  /// the returned stats to see what it cost.
  ///
  /// - Important: Do not call this from inside ``write(_:)``. An open write
  ///   transaction whose changes have already reached the log would be cut off
  ///   from them, so the engine refuses every mode with
  ///   ``LatticeError/Code/lockTimeout``.
  /// - Throws: ``LatticeError/Code/readOnly`` for a read-only database,
  ///   ``LatticeError/Code/lockTimeout`` when an open transaction already has
  ///   records in the log, and ``LatticeError/Code/io`` when writing failed —
  ///   in which case the log still holds every commit.
  @discardableResult
  public func checkpoint(_ mode: CheckpointMode = .truncate) throws -> CheckpointStats {
    var stats = lattice_checkpoint_stats()
    try check(lattice_checkpoint(handle, mode.native, &stats))
    return CheckpointStats(
      pagesFlushed: Int(stats.pages_flushed),
      duration: .nanoseconds(stats.duration_ns),
      logPosition: stats.checkpoint_lsn,
      logEmptied: stats.wal_truncated)
  }

  /// Sets when commits checkpoint from now on.
  ///
  /// The interval is a trade-off: a larger `maxWALFrames` means fewer
  /// checkpoints, each a longer pause for the commit that runs it, a longer log
  /// on disk and more to replay after a crash. A smaller one means shorter
  /// pauses, more often.
  ///
  /// This overrides the `LATTICE_AUTO_CHECKPOINT_FRAMES` environment default,
  /// and has no effect on a read-only database. Closing the database folds the
  /// log into the file either way.
  ///
  /// - Parameters:
  ///   - maxWALFrames: Checkpoint once the log holds this many frames. 0
  ///     switches automatic checkpoints off and leaves them to
  ///     ``checkpoint(_:)``, so the log grows until one runs.
  ///   - minInterval: Wait at least this long after the last automatic
  ///     checkpoint, rounded down to milliseconds. `.zero` sets no minimum.
  public func setAutoCheckpoint(maxWALFrames: UInt64, minInterval: Duration = .zero) throws {
    try check(
      lattice_set_auto_checkpoint(
        handle, maxWALFrames, UInt64(clamping: minInterval.milliseconds)))
  }

  /// What the changefeed currently holds.
  ///
  /// The changefeed records every committed change. Its retention policy is
  /// recorded in the database file and set by
  /// ``DatabaseConfiguration/changefeedRetention``; retention drops the oldest
  /// events at checkpoints, and ``trimChangefeed()`` applies it in full at once.
  public struct ChangefeedStatus: Sendable, Equatable {
    /// The policy the database file records.
    public let retention: DatabaseConfiguration.ChangefeedRetention

    /// The sequence of the oldest event held, or 0 when it holds none.
    public let oldestSequence: UInt64

    /// The last sequence the changefeed handed out.
    public let lastSequence: UInt64
  }

  /// Returns the changefeed's retention policy and the span of events it holds.
  ///
  /// This is how a recorded retention policy and the effect of a checkpoint on
  /// it can be observed.
  public func changefeedStatus() throws -> ChangefeedStatus {
    var retention: UInt8 = 0
    var value: UInt64 = 0
    var oldest: UInt64 = 0
    var last: UInt64 = 0
    try check(lattice_changefeed_status(handle, &retention, &value, &oldest, &last))
    return ChangefeedStatus(
      retention: .init(native: retention, value: value),
      oldestSequence: oldest,
      lastSequence: last)
  }

  /// Applies the changefeed's retention policy in full now and makes the result
  /// durable, rather than the bounded part of it each checkpoint applies.
  ///
  /// - Returns: The number of events dropped.
  /// - Throws: ``LatticeError/Code/lockTimeout`` while a write transaction is
  ///   open, so do not call this from inside ``write(_:)``.
  @discardableResult
  public func trimChangefeed() throws -> UInt64 {
    var removed: UInt64 = 0
    try check(lattice_changefeed_trim(handle, &removed))
    return removed
  }
}
