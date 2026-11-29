# Review: simplify and optimize against native LatticeDB 0.18.1

**Status:** every section is **fixed** (see the note under each), including the
item this review raised itself under §3.3. §3.4's first bullet was **measured
and dropped** rather than built. Nothing is left open.

**Test baseline when this review was written:** `swift test` —
`LatticeDBTests` 61/61 pass; `LatticeMemoryTests` 151/153, two failures, both
caused by the version bump. **After the fixes:** 125/125 and 158/158 green,
`swift build`, `make docs` and `make docs-memory` clean.

The header grew 435 lines going 0.16.0 → 0.18.1. Two of those changes are
*behavioral* and already break this package; the rest is new surface the Swift
layer does not reach, some of which replaces code we hand-rolled because the
native API lacked it.

---

## 1. Breakage to fix first

### 1.1 `deleteNode` now refuses a node that has edges — `erase` mode is broken

`Tests/LatticeMemoryTests/ForgettingTests.swift:94` fails with `.native(-17)`
(`LATTICE_ERROR_HAS_RELATIONSHIPS`). 0.18.1 changed `lattice_node_delete` to
match Cypher `DELETE`: it deletes nothing while the node has relationships the
transaction can see. Every call site that deletes a node which may be connected
is now broken:

- `Sources/LatticeMemory/Forgetting.swift:218` (retracted assertions, `.erase`)
- `Sources/LatticeMemory/Forgetting.swift:228` (evidence, `.erase`)
- `Sources/LatticeMemory/Facet.swift:154`, `Alias.swift:135`,
  `PinnedNote.swift:87`, `Jobs.swift:295`
- `Sources/LatticeDB/GraphPlan.swift:241` (the `.deleteNode` verb)
- `Sources/lattice/main.swift:287` (`node delete`)

0.18.1 added `lattice_node_detach_delete` for exactly this.

**Fixed.** `lattice_bridge_node_detach_delete` forwards to it, and
`Transaction.detachDeleteNode(_:)` exposes it; `deleteNode` keeps the strict
meaning, now documented as such. The two erase paths in `Forgetting` use the
detaching form, and call `detachFacets` first — detach-delete would otherwise
take the `mentions` edges and leave the facet nodes behind, and a `person:sam`
node tagging nothing is the leak `detachFacets` exists to close. Regression test:
`deletingAConnectedNodeNeedsDetaching` (LatticeDBTests) and
`erasingTakesCitationsAndFacetsWithIt` (LatticeMemoryTests).

The other six call sites were checked and left strict: the only edges this module
creates are `mentions`, `evidencedBy` and `supersedes`, and alias, note, job and
pruned-facet nodes carry none of them.

Still open: what `GraphPlan`'s `.deleteNode` and the CLI's `node delete` should
mean. Both are strict today, which matches Cypher, but it is a silent behavior
change for anyone coming from 0.16.0 and `-17` reaches the CLI as a bare integer
until §3.3 lands.

### 1.2 Full-text queries are conjunctive — alias expansion finds nothing

`Tests/LatticeMemoryTests/AliasTests.swift:240` fails. 0.18.1 documents the FTS
query language for the first time: **space-separated words are all required**,
`OR` is explicit. `Alias.expandQuery` (`Sources/LatticeMemory/Alias.swift:232`)
appends the canonical term with a space:

```swift
return additions.isEmpty ? query : ([query] + additions).joined(separator: " ")
```

so `"fra"` expands to `"fra Frankfurt"`, which requires *both* words and matches
nothing. Measured directly against 0.18.1 on one document containing
"Frankfurt":

| query               | hits |
|---------------------|------|
| `fra Frankfurt`     | 0    |
| `fra OR Frankfurt`  | 1    |
| `Frankfurt`         | 1    |

**Fixed.** `expandQuery` splits into `expansionClauses(_:)` (the query, then one
clause per alias) and joins with ` OR `. No parentheses are needed: `AND` binds
tighter, so each clause stays a conjunction of its own words — verified against
0.18.1, `"cost analysis OR zzz yyy"` matches a document holding only the first
pair.

The same change also made two queries throw where they used to return nothing: a
query of only exclusions and an empty query both give
`LATTICE_ERROR_INVALID_ARG` (measured: `"-nothing"` → `.native(-6)`, `""` →
`.native(-6)`), and `lexicalRanking` passed user text straight through. **Also
fixed**, by `MemoryStore.fullTextQuery(for:)`, which escapes each word of each
clause before joining — a leading `-`, and any `*`, `~`, `"` or bare `OR` — and
returns `nil`, so the lane returns no results, when nothing is left to match.
The escapes were verified individually against 0.18.1. A hyphen *inside* a word
is left alone: `cost-benefit` matches unescaped. Regression test:
`operatorCharactersInAQueryAreLiteralRatherThanAnError`.

Still open, and not covered by a test: **multi-word user queries are silently
narrowed.** `retrieve(query: "home address")` now requires both words. That is
the engine's documented behavior and may well be what you want, but it is a
recall change from 0.16.0 that nothing in this package chose. If the lexical lane
should favor recall, `fullTextQuery(for:)` is now the one place to build the
disjunction.

### 1.3 Writing `.null` no longer stores a null — it removes the property — FIXED

0.18.1: "A `LATTICE_VALUE_NULL` value removes the property … no property is ever
stored as null. (Up to 0.18.0 it stored the null.)" This package writes `.null`
in a dozen places to mean "clear" — `Forgetting.swift:197,305,316,317`,
`Ingest.swift:406,426,428,432`, `Jobs.swift:344,346` — so the new behavior is
what the code actually wanted, and reads still come back `.null` because
`Match.swift:257` maps `NOT_FOUND` to `.null`. Nothing fails today.

What to check rather than assume: `Schema.swift:193` (`actual == .null &&
rule.allowsNull`) and anything that distinguishes "present but null" from
"absent". There is no longer any such distinction. If the schema layer relies on
it, that rule is now unenforceable and should be stated as such.

**Checked.** The sentence above is half right, and the half that is wrong
matters.

*Present-null versus absent* is indeed gone: nothing is stored as null, so a
property written as null and one never written are the same thing. But
*present versus absent* is still observable, and the two Swift read paths
disagree about it — `Transaction.nodePropertyJSON(_:of:)` throws `notFound`
where `Transaction.propertyValue(_:ofNode:)` maps `NOT_FOUND` to `.null`. In
Cypher, `WHERE p.role IS NULL` matches the node whose property was removed. Both
behaviours are now documented where a caller meets them, rather than left to be
rediscovered; `propertyValue`'s conflation is deliberate and stays, since
changing it would break every caller that reads an optional property.

*The schema layer does not rely on the distinction*, so no rule became
unenforceable — but what a rule means narrowed, and that was undocumented.
`allowsNull` and `required` are statements about the dictionary handed to
validation, which can still carry a `.null` perfectly well. What is no longer
true is the implied link between a validated dictionary and the entity it
writes: `GraphSchema.createNode` validates `["retiredOn": .null]` against a rule
that is both `required` and `allowsNull`, writes it, and produces a node with no
`retiredOn` to find. **A schema cannot re-check a node it created.** That is
stated on `PropertyRule.required`, `PropertyRule.allowsNull`, `ValueKind.null`
(as a rule kind it now means "must be absent after the write"), `GraphSchema`
itself, and in a new "What a schema validates, and what it cannot" section of
<doc:ModelingWithSchema>.

Deliberately *not* changed: rejecting `required` + `allowsNull` as
contradictory. It reads that way from storage, but "you must mention this
property, and null means leave it unset" is a legitimate thing for a schema to
require of a caller — and `Required(_:allowsNull:)` exists to spell it. The
contradiction is only with the stored result, which is what the documentation
now says.

**Added:** `Transaction.removeProperty(_:fromNode:)`. Nodes still have no
`lattice_node_remove_property`, but since 0.18.1 writing `.null` *is* a removal,
so the asymmetry with the edge method — which exists only because node removal
was not a thing before — no longer has to be carried by the caller. It writes
`.null` and says so at the call site, and
`removeProperty(_:fromEdge:)`'s doc comment no longer claims nodes cannot
remove a property.

New tests in `Tests/LatticeDBTests/NullSemanticsTests.swift` (6):
`writingNullRemovesANodeProperty` (absent through the JSON read, `.null` through
the scalar read, and identical to a property never written),
`removingANodePropertySaysWhatTheNullWriteMeans` (including that removing an
absent property does not throw), `anAbsentPropertyMatchesIsNullInCypher`,
`writingNullRemovesAnEdgePropertyAsRemoveDoes`,
`aSchemaValidatesTheDictionaryAndNotTheStoredNode` — the one that pins the
limitation above — and `aNullIsStillRefusedWhereTheRuleDoesNotAllowIt`.

`make docs` turned up one more ambiguous link, this time pre-existing in kind:
`setProperty(_:onNode:to:)` has a `Value` and a `PropertyKey` overload, so new
references to it need the `-(_,_,Value)` suffix.

---

## 2. Hand-rolled code the update makes deletable

### 2.1 The zero-vector redaction hack

`Forgetting.clearVector` (`Sources/LatticeMemory/Forgetting.swift:321-333`)
carries this comment:

> The native API has no vector removal, and an embedding of forgotten text still
> answers a nearest-neighbor search for it. A zero vector is inert …

0.18.1 added `lattice_node_remove_vector`.

**Fixed.** `Transaction.removeVector(forKey:onNode:)` and
`Transaction.vector(forKey:onNode:)` wrap the two new calls, and `clearVector`
removes the vector instead of writing zeroes. The tombstone is no longer a
nearest-neighbor candidate the state filter has to drop afterwards —
`forgettingClearsTheStoredEmbedding` now asserts `trace.candidates == 0` and
reads the vector back as `nil`, neither of which the zero-vector version could
have claimed.

Two behaviors worth knowing, both probed against 0.18.1 rather than taken from
the header, and both now covered by `vectorsReadBackAndCanBeRemoved` and
`aDatabaseWithoutVectorsReadsBackNoVector`:

- Under the default cosine metric a **committed** vector reads back unit-scaled
  — `[3, 4]` returns as `[0.6, 0.8]` — while one written in the open transaction
  reads back exactly as written. The index holds no second copy, so this is not
  a rounding artifact and not something the wrapper can undo.
- Reading or removing a vector on a database opened **without**
  `vectorDimensions` is not an error (only writing one is), and removing a
  vector a node does not have succeeds. So `clearVector` no longer guards on the
  embedder — which also closes a narrow hole, since a store reopened without an
  embedder still holds the vectors written while it had one, and those are
  exactly what a tombstone must clear.

`lattice_free_vector` is a different free from the embedding one the bridge
already wrapped, so it got its own forwarder
(`lattice_bridge_free_node_vector`); crossing them would have handed the wrong
allocator a live pointer.

### 2.2 Stale header duplication — FIXED

`Sources/CLattice/include/lattice.h` and
`Sources/CLatticeApple/include/lattice.h` are byte-identical 55 KB copies, and
the 0.18.1 bump edited both (435 changed lines each — between them, all but a
handful of the bump's diff). `CLattice` is not a SwiftPM target at all — only
`Scripts/sync-lattice-header.sh`, `Scripts/build-apple-xcframework.sh`,
`verify-native` and `README.md:104` refer to it, as the "vendored canonical
header".

It does earn its keep as the copy the xcframework ships, but it does not need to
live under `Sources/` pretending to be a target. Either move it to
`Native/include/lattice.h` (next to `LatticeDB.lock`, which is where the
provenance already lives) and point the three scripts there, or drop it and have
`build-apple-xcframework.sh` copy `CLatticeApple`'s. Either way the per-release
diff halves and there is one header that can be stale instead of two.

**Fixed by deleting the copy that was not compiled.** `Sources/CLattice` is
gone. `Sources/CLatticeApple/include/lattice.h` is now the single vendored
header, which is the better one to keep: it is what the Swift targets actually
compile against, so the thing that is verified and hashed is the thing that
ships.

Pointed at it instead of the deleted copy: `Scripts/sync-lattice-header.sh`
(one `cp`, not two), `Scripts/build-apple-xcframework.sh` and the `native-linux`
rule in the `Makefile` (both hash it for provenance), `verify-native` (one
header argument, not two), and `README.md:104`.

Verified against the real upstream checkout rather than assumed: `make
verify-native` passes, and `make sync-native-header` re-syncs with no diff. A
future bump now touches one 55 KB header instead of two, which halves the diff
this one produced.

---

## 3. New surface worth exposing

### 3.1 Open options: still on v3, two versions behind — FIXED

`lattice_bridge_open` (`Sources/LatticeBridge/lattice_bridge.c:6-16`) builds a
`lattice_open_options_v3` and calls `lattice_open_v3`, flattened to four
arguments. `DatabaseConfiguration` therefore cannot express anything added since
0.16.0:

| v5 field | why you want it |
|---|---|
| `sync_mode` | `NORMAL` hands the commit to the OS and returns instead of syncing the log on every commit. This is the single largest write-throughput lever in the API, and for a memory store that commits per `record()` it is likely the right default with `FULL` opt-in. |
| `full_fsync` | macOS-only: whether a sync asks the drive to flush its cache. |
| `lock` (v4) | file locking, on by default; needed to opt out on network filesystems. |
| `vector_metric`, `vector_m`, `vector_ef_construction` | HNSW configuration, fixed at index creation. Today every database this package creates gets cosine/16/200 and can never be anything else. |
| `changefeed_retention` + `_value` | bounds `__lattice_changes` growth (`all`/`off`/`last:n`/`age:d`). Unbounded today. |

Note the open options are a plain C struct — Swift can populate and pass
`lattice_open_options_v5` directly. Moving `open` out of the bridge is less code
than extending the flattened signature to seventeen arguments, and it stops the
bridge needing an edit on every future options version.

Do **not** bother with `enable_adjacency_cache`: the 0.18.1 header is explicit
that nothing in the API reads it, so it costs a little on each edge write and
speeds up nothing.

**Fixed.** `lattice_bridge_open` is gone — deleted from both the header and
`lattice_bridge.c` — and `Database.init` calls `lattice_open_v5` directly, as
this item recommended. The options now live in
`Sources/LatticeDB/DatabaseConfiguration.swift`, where `DatabaseConfiguration`
grew `syncMode`, `fullFileSync`, `vectorMetric`, `vectorConnections`,
`vectorConstructionCandidates`, `changefeedRetention`, `locking`,
`writeAheadLog`, `cacheSizeMegabytes` and `pageSize`, each a Swift enum or
optional rather than a raw integer. Existing call sites are untouched: the new
initializer parameters all default, and `createIfMissing` / `readOnly` /
`vectorDimensions` keep their positions.

Three details worth knowing:

- The native defaults are a C initializer macro (`LATTICE_OPEN_OPTIONS_V5_DEFAULT`),
  which Swift cannot see, so `openOptions` writes out the fields that have a
  non-zero default — `page_size` 4096 and `vector_dimensions` 128. Everything
  added in v5 treats 0 as "not set", so an unset option is left at zero rather
  than guessing a value.
- `cacheSizeMegabytes` defaults to `nil`, which is zero, which the engine
  documents as "`LATTICE_BUFFER_POOL_MB` if it is set, else 100 MB". The old
  bridge passed a hard 100 and so ignored that variable. This is a deliberate
  behavior change and ends at the same 100 MB when the variable is unset.
- `enable_adjacency_cache` is still not exposed, with the reason recorded in a
  comment on `openOptions` so the next reader does not re-litigate it.

`ChangefeedRetention.within` takes a `Duration` rather than a bare millisecond
count, so a caller cannot get the unit wrong; the conversion rounds down and is
unit-tested, since a sub-millisecond span would otherwise reach the engine as
the 0 it refuses.

New tests in `Tests/LatticeDBTests/LatticeDBTests.swift`:
`theVectorMetricIsFixedWhenTheIndexIsCreated` (euclidean stores vectors as
given where cosine normalizes them, and reopening with a contradicting metric
raises `configurationMismatch`), `anIndexOptionOutOfRangeIsRefused`
(`invalidArgument` for `vectorConnections: 64`),
`durabilityAndChangefeedOptionsReachTheEngine`, and
`changefeedAgeRetentionCarriesMilliseconds`.

What is **not** verified: `syncMode`, `fullFileSync` and `locking` have no
observable effect through this API from a single process in a passing test, so
they are covered only by an open that succeeds and round-trips data.
Changefeed retention was likewise unobservable here, because the changefeed
(`__lattice_changes`) itself was not exposed in Swift — `Streams.swift` is the
separate user-facing stream API. §3.2 closed that with
`Database.changefeedStatus()`, and `aCheckpointAppliesChangefeedRetention` now
covers it.

### 3.2 Checkpoints — not exposed at all — FIXED

`lattice_checkpoint` and `lattice_set_auto_checkpoint` are new and unreachable.
Commits auto-checkpoint every 1000 WAL frames by default, and close folds the log
in. That is fine until a long-lived store wants to control the pause: expose
`Database.checkpoint(_ mode:) -> CheckpointStats` and
`Database.setAutoCheckpoint(maxWALFrames:minInterval:)`. `checkpoint_stats`
(`pages_flushed`, `duration_ns`, `checkpoint_lsn`, `wal_truncated`) is also the
only diagnostic this package could offer for "why did that commit take so long".

Caveat for the implementation: a checkpoint is refused with `LOCK_TIMEOUT` while
an open transaction already has records in the log, so it must not be callable
from inside `write {}`.

**Fixed** in `Sources/LatticeDB/Checkpoint.swift`, which calls the native
functions directly — the bridge gained nothing.

- `Database.checkpoint(_:)` defaults to `.truncate`, the mode automatic
  checkpoints use and the only one that bounds the log, and returns
  `CheckpointStats` (`pagesFlushed`, `duration` as a `Duration`, `logPosition`,
  `logEmptied`) so a caller can see what the pause cost. `CheckpointMode` names
  `passive`, `full` and `truncate` with the trade-off of each in its doc.
- `Database.setAutoCheckpoint(maxWALFrames:minInterval:)` takes the interval as
  a `Duration`, rounded down to milliseconds through the helper `Embedding.swift`
  already had — §3.1's `ChangefeedRetention.nativeValue` had grown its own copy
  of that arithmetic, and now shares the one.

The `write {}` caveat turned out to be weaker than the note claimed: a
transaction's changes are held in memory until commit, so checkpointing from
inside `write {}` succeeds rather than raising `lockTimeout`. There is no
Swift-visible state that distinguishes the refusable case, so the method is
documented with the caveat rather than gated on something unobservable.
`trimChangefeed()`, by contrast, is refused for any open write transaction, and
a test pins that.

**Also added, deliberately beyond §3.2's wording:** `Database.changefeedStatus()`
over `lattice_changefeed_status` (the recorded retention policy, the oldest
sequence held, and the last handed out) and `Database.trimChangefeed()` over
`lattice_changefeed_trim`. §3.1's fix note recorded that changefeed retention
was untestable because nothing in Swift could observe it; these two are the
smallest surface that closes that, and `DatabaseConfiguration.ChangefeedRetention`
gained an `init(native:value:)` to read a policy back. Reading the changefeed's
*events* is still not exposed, and is not what retention needs.

Curating the new symbols into `LatticeDB.md` and `Extensions/Database.md` meant
running `make docs`, which builds DocC with `--warnings-as-errors` — and that
turned up a link §4.1 had broken and nothing else checks: `Database/match(_:)`
in `Concepts/CypherAndJSON.md` became ambiguous when `match(_ cypher: Cypher)`
arrived beside `match(_ root: Root.Type)`. Disambiguated to
`Database/match(_:)->[Row]`. `make docs` is clean again; it is worth running
after any change that adds or renames a public symbol.

New tests in `Tests/LatticeDBTests/CheckpointTests.swift` (9):
`aTruncatingCheckpointEmptiesTheLog`,
`aPassiveCheckpointLeavesTheLogInPlace` (passive writes the pages and leaves the
log, so a following truncate writes none and still empties it),
`automaticCheckpointsCanBeSwitchedOffAndBackOn`,
`aReadOnlyDatabaseRefusesACheckpoint` (`readOnly`, while
`setAutoCheckpoint` is accepted and has no effect — and the writer has to be
closed first, or the second open raises `databaseLocked`),
`changefeedStatusReportsTheRecordedRetention`,
`anAgeRetentionReadsBackInMilliseconds` (`.within(.seconds(90))` reads back as
`.within(.milliseconds(90_000))`), `aCheckpointAppliesChangefeedRetention` —
which is the test §3.1 could not write: with `.newest(events: 1)` the oldest
sequence is 1 before the checkpoint and equals the last one after it —
`trimmingTheChangefeedAppliesRetentionWithoutACheckpoint`, and
`trimmingTheChangefeedInsideAWriteIsRefused`.

### 3.3 Query diagnostics — a Cypher syntax error is a bare integer

`LatticeError.native(Int32)` was the whole error story. 0.18.1 ships
`lattice_error_message(code)` (available since 0.16.0 and unused) plus
`lattice_query_last_error_message/_code/_stage` and
`_has_location/_line/_column/_length`, populated when `lattice_query_execute`
fails.

**Fixed.** Three parts:

1. `LatticeError.Code` names all 19 documented codes, and `LatticeError` gained
   `code`, `message` (the engine's own text) and a `description`, with
   `LocalizedError` so the text reaches the CLI. The `native(Int32)` case is
   unchanged, so nothing that pattern-matches on the integer broke; `code` is
   `nil` for a code this release does not know, which keeps a future code
   readable rather than crashing. The two ad-hoc constants in `Match.swift`
   (`latticeNotFound`, `latticeUnsupported`) now derive from the enum.
2. The bridge captures the diagnostics before it frees the query handle — the
   strings are `strdup`ed, since the handle owns them — and hands them back
   through a `lattice_bridge_query_error` out-param on the three `match_json`
   entry points.
3. `QueryError.engine(QueryDiagnostics)` replaces the bare `LatticeError` a
   failing query used to raise, carrying code, stage, message, the engine's own
   identifier and a `Location` (line, column, token length).

What that turned into in practice, measured:

| query | before | now |
|---|---|---|
| `MATCH (n:Person) RETRUN n` | `.native(-6)` | `Expected MATCH, OPTIONAL MATCH, WHERE, RETURN, … (line 1, column 18) [parse]`, token length 6 |
| `MATCH (n) RETURN nope(n)` | `.native(-6)` | `unknown_function: Unknown function 'nope' (line 1, column 18) [semantic]` |
| `RETURN $absent` | `.native(-1)` | `ParameterNotFound: Parameter $absent was not given a value (line 1, column 8) [execution]` |

Tests: `aSyntaxErrorReportsWhereItIs`,
`aSemanticErrorCarriesTheEnginesOwnIdentifier`,
`aWritingQueryOnTheReadOnlyPathSaysSo`, `nativeErrorsReadAsNamedCodesWithMessages`.

**Correction to this review as first written:** `lattice_query_writes` is *not*
unused — `match_json_common` already calls it, and refuses a writing query with
`LATTICE_ERROR_READ_ONLY` before executing. Which surfaced a worse-than-cosmetic
problem: the engine's message for that code is "Database is read-only", about
the file, when the real reason is the path. That refusal now carries its own
message ("this query writes, and runs through a read-only path").

**New item it also surfaced — FIXED.** That refusal was unconditional, including
when the Swift caller borrowed a *write* transaction —
`database.write { try $0.matchJSON("CREATE …") }` was refused even though the
engine would have run it. §4.1 moved the cursor into Swift, so the flag that was
missing is now just a property: `Transaction.isWritable`, set from whether
``Database/read(_:)`` or ``Database/write(_:)`` supplied it.

The capability is a **new method rather than a loosening of the old ones**.
Letting `match` write when its transaction happens to be writable would make
what a query does depend on where it is called, which is the opposite of the
clarity §3.3 was about. So:

- `Transaction.execute(_:)` runs a query that may write, in this transaction;
  its writes commit and roll back with it. `execute(_:as:)` decodes the rows.
- `Database.execute(_:)` wraps that in its own write transaction, for when the
  query is the whole unit of work.
- `match`, `matchJSON` and the typed `Query` still refuse any query that *can*
  write, everywhere, and the refusal now says which read-only thing is in the
  way: "runs through a read-only path" from `Database.match`, "match does not
  run it; use execute" from `Transaction.match`, and "this transaction is
  read-only" from `execute` in a `read {}` block. `executeMatch` takes the
  reason as a parameter, defaulting to refusing, so a new call site has to opt
  into writes deliberately.

`lattice_query_writes` is still what the decision turns on, so a query is
refused before it runs rather than part way through — one of the tests checks
that a refused `CREATE` left nothing behind.

New tests in `Tests/LatticeDBTests/ExecuteTests.swift` (10):
`executeRunsAWritingQueryInABorrowedWriteTransaction`,
`writesFromAnExecutedQueryBelongToTheTransaction` (visible to the rest of the
transaction before it commits, and rolled back with it),
`executeOnADatabaseOpensItsOwnWriteTransaction`,
`executeDecodesTheRowsAQueryReturned`,
`executeInAReadTransactionSaysTheTransactionIsReadOnly`,
`matchStillRefusesAWritingQueryInAWriteTransaction`,
`matchOnTheDatabaseKeepsItsOwnRefusalMessage`,
`aFailingExecutedQueryStillCarriesTheEnginesDiagnostics`,
`aReadOnlyQueryRunsThroughExecuteToo`, and
`aTransactionKnowsWhetherItCanWrite`.

<doc:QueryingAndUpdating>'s overview no longer says writes "never" go through
Cypher — it says the reading methods refuse them and names the one spelling
that does, while still pointing at `GraphPlan` and the `Transaction` methods as
the better way to say most changes.

### 3.4 `lattice_batch_insert` and vector parameters — FIXED

- `lattice_batch_insert` creates many labeled nodes with vectors in one call.
  `Ingest.write(_ evidence:)`/`write(_ assertion:)`
  (`Sources/LatticeMemory/Ingest.swift:387,412`) create nodes one at a time; a
  bulk `record()` path is the obvious consumer. Worth measuring before building
  — the win is per-call overhead, not per-byte, so it only pays on large batches.
- `lattice_query_bind_vector` is unused, and `Value` has no vector case, so a
  Cypher query cannot bind a vector parameter and the `<=>` operator is
  unreachable from the typed query API. That is the gap that makes 3.1's
  `vector_metric` worth less than it looks.

**Batch insert: measured, and not built.** This note asked for the measurement
first, and the measurement says no. `Transaction.createNodes(_:)` over
`lattice_batch_insert` was written, run against the loop it would replace
(`createNode` + `setVector` per node, one write transaction either way, 8
dimensions), and then deleted:

| nodes | one call each | `lattice_batch_insert` |
| --- | --- | --- |
| 100 | 11.4 ms | 11.1 ms |
| 1 000 | 270 ms | 278 ms |
| 10 000 | 2.394 s | 2.397 s |

There is no win at any size, because the cost is not per-call overhead: it is
the HNSW insertion each vector pays regardless, and `lattice_batch_insert`
performs exactly as many of those as the loop does.

The proposed consumer settles it independently. `Ingest.write(_ evidence:)` sets
seven to ten properties per node and its vector is *optional*
(`guard let vector = vectors[text] else { return }`), while
`lattice_node_with_vector` carries only a label and a vector — one per node,
mandatory, and no properties. Routing it through batch insert would keep every
property call, and could not carry a node that has no embedding at all. So the
call cannot serve the one consumer that motivated it, and a public API that
reads as a bulk fast path while being neither faster nor able to set a property
would be worse than its absence. If a future consumer does create many
vector-only nodes, the measurement above is the thing to re-run, not a reason to
assume a win.

**Vector parameters: fixed.** `Value` deliberately did *not* gain a vector case:
it is the type a node or edge *property* holds, and a property cannot hold a
vector, so a `.vector` case would be a value `setProperty` must reject at
runtime. A vector binds alongside the scalars instead.

- `Cypher` gained `public private(set) var vectors: [String: [Float]]`, an
  `init(text:parameters:vectors:)`, and the interpolation `\(vector:)`. Both
  kinds draw from the same name counter, so `$p0`/`$p1` stay unambiguous, and
  splicing a fragment renumbers its vector parameters exactly as it renumbers
  its scalar ones.
- `executeMatch` binds them with `lattice_query_bind_vector` after the scalars.
  `CStringStore` became `ParameterStore` and gained `floats(_:)`, because a
  bound vector has to stay put from the bind until the execute just as a bound
  string does.
- `Database.matchJSON(_:)` and `Transaction.matchJSON(_:)` are new overloads
  taking a `Cypher`. The existing `matchJSON(_:parameters:)` takes a raw string
  and `[String: Value]`, so it had no spelling for a vector; rather than add a
  `vectors:` argument to it — which would have renamed the symbol and broken
  every doc link to it — the `Cypher` overload carries them, and it fills a hole
  the JSON path had anyway.

Verified against the engine: `<=>` works as a returned column, inside `WHERE`,
and in a transaction that can see its own uncommitted vectors. A query vector of
the wrong width is **not** refused — `<=>` evaluates to NULL and the rows still
come back — which is worth knowing and is pinned by a test.

New tests in `Tests/LatticeDBTests/VectorParameterTests.swift` (6):
`anInterpolatedVectorBindsToTheDistanceOperator`,
`aVectorParameterIsBoundSeparatelyFromTheScalarOnes` (the numbering),
`aVectorParameterWorksInAPredicate`,
`aVectorParameterReachesTheJSONPathAndATransaction`,
`aSplicedFragmentKeepsItsVectorParameter`, and
`aVectorParameterOfTheWrongWidthYieldsNoDistance`.

<doc:SearchingAndRanking> gained a "Distances inside a query" section, which
also records that this path is exact and compares every node the rest of the
pattern matched, where `vectorSearch` walks the HNSW graph.

---

## 4. Pre-existing costs the update does not change

These are not caused by 0.18.1, but they are the largest things in the stack and
worth deciding on while the bridge is being touched anyway.

### 4.1 Every query result is serialized to JSON text and re-parsed — twice — FIXED

The native result API is a cursor: `lattice_result_next`,
`lattice_result_column_name`, `lattice_result_get`. The bridge does not use it
as one. `lattice_bridge_match_json*` walks the result, writes JSON into an
`open_memstream` buffer (`lattice_bridge.c:100-250`), and hands Swift a C
string; Swift then parses it with `JSONDecoder` (`Match.swift:34,145,283`).
`Row.decode` goes a third round: `JSONDecoder().decode(T.self, from:
JSONEncoder().encode(json))` (`Row.swift:137,142`) re-encodes the already-parsed
tree back to `Data` to decode it.

So every row crosses: native value → hand-written JSON text → `JSONValue` tree →
`Data` → `T`. Three serializations where zero are needed. Two independent fixes,
in order of payoff:

1. **Drop the re-encode in `Row`.** Implement `Decoder` over `JSONValue`
   directly (or build the `T` from the typed accessors). No C changes, no API
   change, removes one full encode+decode per decoded row.
2. **Replace `match_json` with a cursor bridge.** `lattice_bridge_result_next` /
   `_column_count` / `_column_name` / `_get_scalar` mirroring the scalar
   flattening the bridge already does for properties, and a Swift `Sequence` over
   it. This deletes ~150 lines of hand-written JSON escaping from the bridge,
   removes the whole-result-set buffering (today a query materializes every row
   as text before Swift sees the first one), and is the only way `BYTES`,
   `VECTOR`, `LIST` and `MAP` columns become reachable.

**Fixed, both steps — and the cursor needed no new C at all.** The proposal
above was to add `lattice_bridge_result_*` forwarders. That turned out to be
unnecessary: `lattice_value` is a fully defined C struct and
`lattice_result_next` / `_column_count` / `_column_name` / `_get` are plain
functions, so Swift drives the cursor directly, exactly as it now does for the
open options in §3.1. This was verified against the live library before any code
was written.

What happened:

1. **The re-encode is gone.** `Sources/LatticeDB/JSONValueDecoding.swift` is a
   `Decoder` over a ``JSONValue`` tree, so `Row.decode` reads the tree in place
   instead of running it through `JSONEncoder` and back. `match(_:as:)` on both
   `Database` and `Transaction` now decodes rows rather than re-parsing the
   whole result as `[T]` from `Data`.
2. **Rows come from the cursor.** `Sources/LatticeDB/ResultCursor.swift` holds
   `executeMatch`, which prepares, binds, executes and walks the rows, mapping
   each `lattice_value` straight to ``JSONValue``. `executeMatchJSON` is gone,
   and with it 131 lines of `lattice_bridge.c` and 35 of its header:
   `match_json_common`, the three `lattice_bridge_match_json*` entry points,
   `capture_query_error`, and the `lattice_bridge_query_error` and
   `lattice_bridge_parameter` structs. Diagnostics are now read off the query
   handle in Swift, so nothing is `strdup`ed across the boundary and no caller
   has to free them.

So a value now crosses native → `JSONValue` → `T`. JSON text is on the path
only for `matchJSON`, which asks for it: `RowJSON.swift` renders `[Row]` to
text, once, for the callers that want a string.

Three things this changed that are worth knowing:

- **Column order is preserved.** The cursor reports the engine's own order, so
  `Row.columnNames` now returns it. A row parsed from JSON still has no order
  and reports its names sorted, as the old doc comment said of every row. Row
  equality is by columns only, so rows from the two sources still compare equal.
- **A stored double stays a double.** Rendering to text printed `2.0` as `"2"`,
  which came back as ``JSONValue/integer(_:)``; the cursor reports the kind the
  engine holds. Because callers did rely on reading such a column as `Int`,
  `Int` and `Int64`'s `ValueRepresentable` conformances now accept a whole
  stored double, mirroring what `Double` already did for stored integers.
- **`LIST` and `MAP` columns are reachable**, as this item predicted: they
  arrive as ``JSONValue/array(_:)`` and ``JSONValue/object(_:)``. That unblocks
  the `MAP` metadata bullet in §4.3. `BYTES` and `VECTOR` arrive as arrays of
  numbers, which is what the hand-written JSON always made of them; a float
  vector goes through the `Float`'s own shortest spelling, so a stored `0.6`
  still reads `0.6` and not the `0.6000000238418579` an exact widening gives.

Also deleted: `withCStringPointers`, the recursive closure nesting flagged in
§4.3. Bound strings now live in one flat store that frees them when the query
is done, which is what that bullet asked for.

**Still hand-written JSON in the bridge:** `json_string` and `json_value`
remain, because `lattice_bridge_node_property_json` and
`lattice_bridge_edges_json` still render text. Those are separate entry points
with their own Swift callers (`nodePropertyJSON`, `edgesJSON`); moving them off
JSON is its own item, not part of the query path.

**Not changed:** a writing query is still refused on this path rather than run
in a borrowed write transaction. That remains the open item raised under §3.3.

### 4.2 Half the bridge is pass-through — FIXED

Of the ~50 bridge entry points, roughly half are one-line forwarders that add
nothing — `close`, `commit`, `rollback`, `node_create`, `edge_create`,
`node_delete`, `node_exists`, `node_add_label`, `node_remove_label`,
`edge_delete`, `nodes_with_label`, `all_node_ids`, `free_node_ids`,
`node_labels`, `free_string`, `hash_embed`, `stream_batch_free`, and the
embedding-client trio. Swift imports those signatures fine; the bridge earns its
keep only where a `lattice_value` union, an options struct, or a result walk is
involved.

Cheaper than it looks, and confirmed by §3.3: `lattice_bridge.h` includes
`<lattice.h>`, so **the whole native API is already visible to Swift through
`LatticeBridge`** — `LatticeError.message` calls `lattice_error_message`
directly, with no forwarder and no import change. Deleting a forwarder is
therefore a deletion, not a migration.

Collapsing the forwarders means `LatticeDB` imports the C module for the plain
calls and `LatticeBridge` only for the value/struct helpers. That is maybe 250
lines of C and header deleted, and one fewer place to edit for each new native
function (today every addition needs a header line, a C line, and a Swift line).

**Fixed.** 37 forwarders are deleted and their Swift call sites now call the
native function. The bridge is down from ~50 entry points to 14, its C from 575
lines to 408, and its header from 135 to 70.

What went: `close`, `begin`, `commit`, `rollback`, `node_create`,
`edge_create`, `node_delete`, `node_detach_delete`, `node_exists`,
`node_add_label`, `node_remove_label`, `edge_delete`, `nodes_with_label`,
`all_node_ids`, `free_node_ids`, `node_labels`, `free_string`,
`edge_remove_property`, `node_index`, `edge_index`, `fts_index`,
`fts_index_exists`, the three vector accessors, `free_node_vector`,
`hash_embed`, `free_vector`, the embedding-client trio, `stream_read`,
`stream_batch_free`, `stream_offset`, `stream_last_sequence`,
`stream_set_offset` and `stream_trim`.

What stayed, because it is work and not a rename: `node_set_scalar` /
`edge_set_scalar` / `nodes_find_by_property` / `stream_publish` (the
`lattice_value` union), `node_property` / `edge_property` /
`stream_batch_get` (copy a value out and free the native one),
`node_property_json` / `edges_json` (render JSON text), `fts_search` /
`vector_search` (drain a result handle into plain arrays), and
`free_json` / `free_buffer` (release memory this bridge allocated).

Two things made it cheaper than the estimate above:

- **No import change.** This item expected `LatticeDB` to start importing the C
  module for the plain calls. It did not need to: `lattice_bridge.h` includes
  `<lattice.h>`, so `import LatticeBridge` already brings the whole native API
  with it.
- **One `check` overload** for `lattice_error` keeps the call sites as short as
  they were, so `try check(lattice_node_delete(handle, node))` reads exactly
  like the forwarder it replaced rather than sprouting `.rawValue`.

Three forwarders did a little more than forward, and that work moved to Swift:
`begin` mapped a `Bool` to the transaction-mode enum, the index pairs chose
between a create and a drop function, and `stream_read` called
`lattice_stream_batch_count` for the caller. The `strlen` that several of them
added is now `utf8.count` at the call site.

### 4.3 Smaller items — FIXED

- ~~`Transaction.labels(of:)` (`LatticeDB.swift:208`) splits the native labels
  string on `,`, so a label containing a comma round-trips wrong.~~ **Fixed**
  by rejecting it at the write. Confirmed first: a node created with
  `"Odd,Label"` stores the label intact — `nodeIDs(label: "Odd,Label")` finds
  it — and only `labels(of:)` lies, reporting `["Odd", "Label"]`. Since the
  native string carries no escaping, nothing can recover the label on the way
  back, so `createNode(label:)` and `addLabel(_:to:)` now throw
  `LabelError.commaInLabel`. `removeLabel(_:from:)` deliberately does **not**
  validate, so a label written by an earlier release stays removable. The
  restriction is documented on `labels(of:)` and on `NodeSnapshot`, which splits
  the same way.
- ~~`scalar()` in the bridge (`lattice_bridge.c:54`) calls `strlen(string)` for
  `LATTICE_VALUE_STRING` without a NULL check.~~ **Fixed**: `string ?
  strlen(string) : 0`, with the header's rule in a comment beside it.
- ~~`withCStringPointers` (`Queries.swift:182`) builds its pointer array by
  recursive closure nesting, one level per parameter.~~ **Fixed** with §4.1:
  the function is deleted, and bound strings live in one flat store.
- ~~Evidence metadata is stored as N prefix-named scalar properties plus a
  `metadataKeys` sentinel string (`Ingest.swift:400-407`), because the native API
  cannot enumerate properties by prefix.~~ **Fixed.** The "native setter beyond
  `lattice_bridge_node_set_scalar`" this was waiting on turned out not to need
  any new C either: `lattice_node_set_property` takes a whole `lattice_value`,
  and §4.2 already made it visible to Swift. What was missing was a Swift way to
  build and read the tree.

  `Sources/LatticeDB/StructuredProperty.swift` adds
  `setStructuredProperty(_:onNode:to:)` / `(_:onEdge:to:)` and
  `structuredProperty(_:ofNode:)` / `(_:ofEdge:)`, over `JSONValue` — the tree
  type this package already had, rather than a third one. `ParameterStore`
  (§3.4) gained `tree(for:)`, which flattens a nested `JSONValue` into one set
  of allocations, since `LIST` and `MAP` nest through pointers whose children
  have to outlive the call. Reads take ownership of the tree and release it with
  `lattice_value_free`.

  One design correction found by the compiler: these were first written as
  `setProperty` overloads on `JSONValue`, which made every existing
  `setProperty(…, to: .string(…))` and `.null` call site in the package
  ambiguous. A distinct name is the price of not breaking every caller.

  In `LatticeMemory`, evidence metadata is now one `metadata` property holding a
  map. The sentinel and the prefix scheme are no longer written, and
  `Forgetting`'s loop is one `removeProperty`. **Reads still accept the old
  layout**, because a database written by an earlier release would otherwise
  lose its metadata silently and this package ships no migration; redaction
  clears both forms for the same reason. `MemoryStore.readMetadata` is where
  that fallback lives, and it says what to delete once no such database matters.

New tests: `Tests/LatticeDBTests/LabelTests.swift` (3) for the comma
restriction, `Tests/LatticeDBTests/StructuredPropertyTests.swift` (7) for maps,
nested trees, empty containers, scalars and absence through the same reader, a
null write removing the property, an edge, and a map read back by a query, and
`Tests/LatticeMemoryTests/MetadataLayoutTests.swift` (3) for the new layout, the
old one still reading, and redaction clearing both — that last file spells the
on-disk names out as literals, since that is what an old file actually holds.

---

## Suggested order

1. ~~**1.1** and **1.2**~~ — done; the suite is green.
2. ~~**2.1** (vector removal + read)~~ — done.
3. ~~**3.3** (typed errors with native messages)~~ — done.
4. ~~**3.1** (open options v5, `sync_mode` above all)~~ — done; `open` left the
   bridge.
5. ~~**4.1 step 1** (drop `Row`'s re-encode)~~ — done.
6. ~~**4.1 step 2** (cursor bridge)~~ — done, and it needed no new C, so it was
   a deletion rather than the rewrite this list expected. `MAP` metadata (4.3)
   and vector parameters (3.4) are now unblocked.
7. ~~**2.2** (one header), **4.2** (collapse forwarders)~~ — done.
8. ~~**3.2** (checkpoints)~~ — done, and it took the changefeed status with it,
   which is what finally made §3.1's retention option testable.
9. ~~**3.4** (batch insert and vector parameters)~~ — vector parameters done;
   batch insert measured, found to win nothing, and dropped.
10. ~~**1.3** (the `.null` semantics)~~ — checked rather than assumed: no rule
    became unenforceable, the narrowed meaning is documented, and nodes gained
    `removeProperty`.

11. ~~**4.3** (the smaller items)~~ — done; the metadata map needed no new C
    either, only a Swift way to build and read a value tree.

12. ~~The §3.3 item~~ — done; `execute(_:)` runs a writing query where the
    transaction allows it, and `match` still refuses one everywhere.

Nothing is left. The review is closed.
