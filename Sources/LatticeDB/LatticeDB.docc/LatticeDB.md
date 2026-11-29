# ``LatticeDB``

An embedded property-graph database for Swift, with Cypher queries and ACID transactions.

## Overview

LatticeDB stores a *property graph*: nodes joined by typed, directed edges, both
carrying scalar properties. The whole graph lives in a single file on disk, in
the same process as your app — there is no server to run and no connection to
manage.

The Swift layer is a thin, safe wrapper over the pinned native engine. Open a
``Database``, scope your work in a ``Database/read(_:)`` or
``Database/write(_:)`` closure, and query with ``Database/matchJSON(_:parameters:)``.

```swift
let database = try Database(path: "social.db")

try database.write { transaction in
  let ada = try transaction.createNode(label: "Person")
  try transaction.setProperty("name", onNode: ada, to: .string("Ada Chen"))
}

let rows = try database.matchJSON("MATCH (p:Person) RETURN p.name")
```

Model your labels and properties once, and the same work reads as declarations
and typed queries:

```swift
try database.apply {
  Node(.person) { Person.name .= "Ada Chen" }
}

let adults = try database.match(Person.self)
  .where(Person.age >= 21)
  .select(Person.name)
  .fetchRows()
```

New to graph databases? Start with <doc:GraphBasics>, then follow
<doc:/tutorials/BuildAGraph>.

### Storing records rather than a graph

The `LatticeMemory` module is built on this one. It keeps records that cite
their own evidence, are visible only within a declared scope, and are superseded
rather than overwritten, so what was believed at any past moment stays readable.
If that describes your problem better than raw nodes and edges do, read its
documentation instead and treat this module as the layer underneath.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:GraphBasics>
- <doc:/tutorials/BuildAGraph>
- ``Database``
- ``DatabaseConfiguration``

### Reading and Writing

- <doc:Transactions>
- ``Transaction``
- ``NodeID``
- ``EdgeID``
- ``Value``

### Modeling Types and Keys

- ``NodeType``
- ``EdgeType``
- ``PropertyKey``
- ``PropertyKeys``
- ``GraphNode``
- ``GraphEdge``
- ``ValueRepresentable``

### Declaring Graphs

- <doc:DeclarativeGraphs>
- <doc:BuildingGraphPlans>
- ``GraphPlan``
- ``GraphBuilder``
- ``PropertyBuilder``
- ``GraphComponent``
- ``GraphElement``
- ``NodeSpec``
- ``EdgeSpec``
- ``PropertyAssignment``
- ``NodeReference``
- ``NodeRef``
- ``NodeTarget``
- ``GraphApplyResult``
- ``Database/apply(schema:mergeStrategy:_:)``

### Updating

- ``Database/update(schema:mergeStrategy:_:)``
- ``NodeHandle``
- ``GraphMutation``
- ``MergeStrategy``
- ``NodeIdentity``
- ``EdgeIdentity``

### Querying

- <doc:QueryingAndUpdating>
- <doc:CypherAndJSON>
- ``Query``
- ``Predicate``
- ``TraversalDirection``
- ``SortDirection``
- ``Cypher``
- ``Row``
- ``NodeSnapshot``
- ``EdgeSnapshot``
- ``JSONValue``
- ``Database/matchJSON(_:parameters:)``
- ``Database/matchJSON(_:)``
- ``Database/execute(_:)``
- ``Database/execute(_:as:)``
- ``Database/nodeTypes()``
- ``Database/nodeSummaryJSON(_:)``

### Schema Validation

- <doc:ModelingWithSchema>
- ``GraphSchema``
- ``NodeSchema``
- ``EdgeSchema``
- ``PropertyRule``
- ``ValueKind``
- ``SchemaBuilder``
- ``SchemaRule``

### Temporal Data

- <doc:TemporalGraphs>
- ``TemporalValidity``
- ``TemporalAsOf``

### Indexes

- <doc:IndexingAndPerformance>
- ``Database/createNodeIndex(label:property:)``
- ``Database/dropNodeIndex(label:property:)``
- ``Database/createEdgeIndex(type:property:)``
- ``Database/dropEdgeIndex(type:property:)``

### Full-Text Search

- <doc:SearchingAndRanking>
- ``Database/createFullTextIndex(label:property:)``
- ``Database/dropFullTextIndex(label:property:)``
- ``Database/fullTextIndexExists(label:property:)``
- ``Database/createFullTextIndex(edgeType:property:)``
- ``Database/dropFullTextIndex(edgeType:property:)``
- ``Database/fullTextIndexExists(edgeType:property:)``
- ``Database/fullTextSearch(_:label:property:limit:fuzzy:)``
- ``Transaction/fullTextSearch(_:label:property:limit:fuzzy:)``
- ``TextMatch``
- ``FuzzyMatching``

### Vectors and Embeddings

- ``Transaction/setVector(_:forKey:onNode:)``
- ``Database/vectorSearch(_:limit:efSearch:)``
- ``Cypher/vectors``
- ``Transaction/vectorSearch(_:limit:efSearch:)``
- ``VectorMatch``
- ``Embedding``
- ``EmbeddingClient``
- ``EmbeddingConfiguration``
- ``EmbeddingAPIFormat``

### Durable Streams

- <doc:DurableStreams>
- ``Transaction/publish(_:to:kind:)``
- ``Database/readStream(_:after:limit:timeout:)``
- ``Database/lastSequence(ofStream:)``
- ``Database/streamOffset(_:consumer:)``
- ``Transaction/setStreamOffset(_:stream:consumer:)``
- ``Transaction/trimStream(_:through:)``
- ``StreamRecord``

### Durability and Checkpoints

- ``Database/checkpoint(_:)``
- ``Database/setAutoCheckpoint(maxWALFrames:minInterval:)``
- ``Database/CheckpointMode``
- ``Database/CheckpointStats``
- ``Database/changefeedStatus()``
- ``Database/trimChangefeed()``
- ``Database/ChangefeedStatus``
- ``DatabaseConfiguration/ChangefeedRetention``

### Command Line

- <doc:CommandLineTool>

### Errors

- ``LatticeError``
- ``SchemaValidationError``
- ``GraphPlanError``
- ``QueryError``
- ``CypherError``
- ``TemporalValidityError``
- ``TemporalQueryError``
- ``VectorError``
- ``LabelError``
- ``StreamError``

### Native Runtime

- ``LatticeDB/LatticeDB``
