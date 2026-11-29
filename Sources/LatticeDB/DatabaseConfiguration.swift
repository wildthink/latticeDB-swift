import LatticeBridge

/// Options that control how a database is opened.
///
/// Everything here is passed straight to the native open call. Most fields are
/// optional and mean "leave it to the engine" when unset, which is also what
/// the engine's own environment variables act on; a value set here wins over
/// them.
public struct DatabaseConfiguration: Sendable {
  /// When a commit waits for the disk.
  public enum SyncMode: Sendable, Hashable {
    /// `LATTICE_SYNC_MODE` from the environment if it is set, else ``full``.
    case unset
    /// Sync the log on every commit: a commit that has returned survives a
    /// power cut.
    case full
    /// Hand the commit to the operating system and return.
    ///
    /// The commit survives the process being killed. A power cut or OS crash
    /// can lose the most recent commits, from the end only, and the database
    /// stays consistent. This is the largest write-throughput lever the engine
    /// offers.
    case normal

    var native: UInt8 {
      switch self {
      case .unset: UInt8(LATTICE_SYNC_MODE_DEFAULT.rawValue)
      case .full: UInt8(LATTICE_SYNC_MODE_FULL.rawValue)
      case .normal: UInt8(LATTICE_SYNC_MODE_NORMAL.rawValue)
      }
    }
  }

  /// Whether syncs ask the drive to flush its cache. macOS only.
  public enum FullFileSync: Sendable, Hashable {
    /// `LATTICE_FULL_FSYNC` from the environment if it is set, else ``off``.
    case unset
    case off
    case on

    var native: UInt8 {
      switch self {
      case .unset: UInt8(LATTICE_FULL_FSYNC_DEFAULT.rawValue)
      case .off: UInt8(LATTICE_FULL_FSYNC_OFF.rawValue)
      case .on: UInt8(LATTICE_FULL_FSYNC_ON.rawValue)
      }
    }
  }

  /// How the vector index measures distance.
  ///
  /// Search results are ordered by this distance, smallest first, and it is
  /// what the Cypher `<=>` operator returns. The database file records the
  /// metric its index was built with, so this is fixed once the index exists.
  public enum VectorMetric: Sendable, Hashable {
    /// The metric the file records, or ``cosine`` for a new index.
    case unset
    /// `1 - cos(a, b)`, in `0...2`. Vectors are stored scaled to unit length,
    /// so they read back normalized.
    case cosine
    /// Euclidean (L2) distance. Vectors are stored as given.
    case euclidean
    /// Negative dot product, so the largest dot product comes first. Vectors
    /// are stored as given.
    case dotProduct

    var native: UInt8 {
      switch self {
      case .unset: UInt8(LATTICE_VECTOR_METRIC_DEFAULT.rawValue)
      case .cosine: UInt8(LATTICE_VECTOR_METRIC_COSINE.rawValue)
      case .euclidean: UInt8(LATTICE_VECTOR_METRIC_EUCLIDEAN.rawValue)
      case .dotProduct: UInt8(LATTICE_VECTOR_METRIC_DOT_PRODUCT.rawValue)
      }
    }
  }

  /// How much of the changefeed to keep.
  ///
  /// The database file records its policy. Anything but ``unset`` replaces the
  /// recorded policy when the database is opened for writing; a read-only open
  /// never changes it. Retention drops the oldest events at checkpoints.
  public enum ChangefeedRetention: Sendable, Hashable {
    /// The policy the file records, or ``all`` when it records none. A new
    /// database takes `LATTICE_CHANGEFEED_RETENTION` from the environment.
    case unset
    /// Keep every event. The changefeed then grows without bound.
    case all
    /// Keep the newest `events` events, which must be at least 1.
    case newest(events: UInt64)
    /// Keep events committed within `duration`, which must round to at least
    /// one millisecond.
    case within(_ duration: Duration)
    /// Write no events and drop the ones there are.
    ///
    /// Reading the changefeed then fails with ``LatticeError/Code/unsupported``.
    case off

    var native: UInt8 {
      switch self {
      case .unset: UInt8(LATTICE_CHANGEFEED_RETENTION_DEFAULT.rawValue)
      case .all: UInt8(LATTICE_CHANGEFEED_RETENTION_ALL.rawValue)
      case .newest: UInt8(LATTICE_CHANGEFEED_RETENTION_LAST.rawValue)
      case .within: UInt8(LATTICE_CHANGEFEED_RETENTION_AGE.rawValue)
      case .off: UInt8(LATTICE_CHANGEFEED_RETENTION_OFF.rawValue)
      }
    }

    /// The events count or millisecond span the policy carries, else 0.
    var nativeValue: UInt64 {
      switch self {
      case .newest(let events): events
      case .within(let duration): UInt64(clamping: duration.milliseconds)
      case .unset, .all, .off: 0
      }
    }

    /// Reads back a policy the engine reported, as ``Database/changefeedStatus()``
    /// does. A code this release does not know reads as ``unset``.
    init(native: UInt8, value: UInt64) {
      switch UInt32(native) {
      case LATTICE_CHANGEFEED_RETENTION_ALL.rawValue: self = .all
      case LATTICE_CHANGEFEED_RETENTION_LAST.rawValue: self = .newest(events: value)
      case LATTICE_CHANGEFEED_RETENTION_AGE.rawValue: self = .within(.milliseconds(value))
      case LATTICE_CHANGEFEED_RETENTION_OFF.rawValue: self = .off
      default: self = .unset
      }
    }
  }

  /// Whether to create the database file when it does not exist.
  public var createIfMissing = true

  /// Whether to prevent all writes through the opened database handle.
  public var readOnly = false

  /// The width of vectors stored on nodes, or `nil` to disable vector storage.
  ///
  /// Vector storage is off by default because it costs index space whether or
  /// not any vector is written. A database records the dimension it was
  /// created with, so this must match on every later open.
  public var vectorDimensions: UInt16?

  /// How the vector index measures distance, fixed when the index is created.
  public var vectorMetric: VectorMetric = .unset

  /// HNSW connections per node, from 2 through 32, or `nil` for the file's own
  /// value — 16 for a new index.
  ///
  /// Layer 0 keeps twice as many. Fixed once the index exists.
  public var vectorConnections: UInt16?

  /// HNSW candidate list size while building the index, from 1 through 4096,
  /// or `nil` for the file's own value — 200 for a new index.
  ///
  /// Fixed once the index exists.
  public var vectorConstructionCandidates: UInt16?

  /// When a commit waits for the disk.
  public var syncMode: SyncMode = .unset

  /// Whether a sync asks the drive to flush its cache, on macOS.
  public var fullFileSync: FullFileSync = .unset

  /// How much of the changefeed to keep.
  public var changefeedRetention: ChangefeedRetention = .unset

  /// Whether to lock the file so two processes cannot tread on each other.
  ///
  /// A read-write handle takes the file exclusively and a read-only handle
  /// shares it, so a conflicting open fails with
  /// ``LatticeError/Code/databaseLocked`` rather than waiting. Turn this off
  /// only where locking does not work, such as some network filesystems; it
  /// does not make concurrent access safe.
  public var locking = true

  /// Whether transactions are WAL-backed.
  public var writeAheadLog = true

  /// The buffer pool size in megabytes, or `nil` to leave it to
  /// `LATTICE_BUFFER_POOL_MB` and, failing that, the engine's 100 MB.
  public var cacheSizeMegabytes: UInt32?

  /// The page size in bytes, or `nil` for the engine's 4096.
  ///
  /// A database records the page size it was created with.
  public var pageSize: UInt32?

  /// Creates database open options.
  ///
  /// - Parameters:
  ///   - createIfMissing: Whether a missing database path is created.
  ///   - readOnly: Whether the resulting handle prohibits writes.
  ///   - vectorDimensions: The vector width to enable, from 1 through 4096.
  ///   - vectorMetric: How the vector index measures distance.
  ///   - vectorConnections: HNSW connections per node, from 2 through 32.
  ///   - vectorConstructionCandidates: HNSW build candidates, 1 through 4096.
  ///   - syncMode: When a commit waits for the disk.
  ///   - fullFileSync: Whether a sync flushes the drive cache, on macOS.
  ///   - changefeedRetention: How much of the changefeed to keep.
  ///   - locking: Whether to lock the database file.
  ///   - writeAheadLog: Whether transactions are WAL-backed.
  ///   - cacheSizeMegabytes: The buffer pool size, in megabytes.
  ///   - pageSize: The page size, in bytes.
  public init(
    createIfMissing: Bool = true,
    readOnly: Bool = false,
    vectorDimensions: UInt16? = nil,
    vectorMetric: VectorMetric = .unset,
    vectorConnections: UInt16? = nil,
    vectorConstructionCandidates: UInt16? = nil,
    syncMode: SyncMode = .unset,
    fullFileSync: FullFileSync = .unset,
    changefeedRetention: ChangefeedRetention = .unset,
    locking: Bool = true,
    writeAheadLog: Bool = true,
    cacheSizeMegabytes: UInt32? = nil,
    pageSize: UInt32? = nil
  ) {
    self.createIfMissing = createIfMissing
    self.readOnly = readOnly
    self.vectorDimensions = vectorDimensions
    self.vectorMetric = vectorMetric
    self.vectorConnections = vectorConnections
    self.vectorConstructionCandidates = vectorConstructionCandidates
    self.syncMode = syncMode
    self.fullFileSync = fullFileSync
    self.changefeedRetention = changefeedRetention
    self.locking = locking
    self.writeAheadLog = writeAheadLog
    self.cacheSizeMegabytes = cacheSizeMegabytes
    self.pageSize = pageSize
  }
}

extension DatabaseConfiguration {
  /// These options as the native open options struct.
  ///
  /// The native header's defaults are a C initializer macro Swift cannot see,
  /// so the fields that have a non-zero default are written out here. Zero is
  /// "not set" for every option added in v5, and `cache_size_mb` has its own
  /// documented meaning for zero, so those are left at zero when unset rather
  /// than guessing a value.
  ///
  /// `enable_adjacency_cache` is deliberately not exposed: the native header
  /// states that nothing in the API reads it, so it costs a little on each
  /// edge write and speeds nothing up.
  var openOptions: lattice_open_options_v5 {
    var options = lattice_open_options_v5()
    options.struct_size = MemoryLayout<lattice_open_options_v5>.size
    options.create = createIfMissing
    options.read_only = readOnly
    options.cache_size_mb = cacheSizeMegabytes ?? 0
    options.page_size = pageSize ?? 4096
    options.enable_vector = vectorDimensions != nil
    options.vector_dimensions = vectorDimensions ?? 128
    options.enable_wal = writeAheadLog
    options.enable_adjacency_cache = false
    options.lock = locking
    options.sync_mode = syncMode.native
    options.full_fsync = fullFileSync.native
    options.vector_metric = vectorMetric.native
    options.vector_m = vectorConnections ?? 0
    options.vector_ef_construction = vectorConstructionCandidates ?? 0
    options.changefeed_retention = changefeedRetention.native
    options.changefeed_retention_value = changefeedRetention.nativeValue
    return options
  }
}
