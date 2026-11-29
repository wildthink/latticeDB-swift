#include <lattice.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct {
  const char *name;
  int32_t type;
  int64_t integer;
  double real;
  bool boolean;
  const char *string;
} lattice_bridge_parameter;
/* Opening a database goes straight to lattice_open_v5 from Swift: the open
   options are a plain versioned struct, so a forwarder here would only have to
   grow an argument on every future options version. */
int32_t lattice_bridge_close(lattice_database *);
int32_t lattice_bridge_begin(lattice_database *, bool, lattice_txn **);
int32_t lattice_bridge_commit(lattice_txn *);
int32_t lattice_bridge_rollback(lattice_txn *);
int32_t lattice_bridge_node_create(lattice_txn *, const char *, uint64_t *);
int32_t lattice_bridge_edge_create(lattice_txn *, uint64_t, uint64_t,
                                   const char *, uint64_t *);
int32_t lattice_bridge_node_delete(lattice_txn *, uint64_t);
/* Delete a node together with every relationship it has, as Cypher's
   DETACH DELETE does. lattice_bridge_node_delete refuses a node that still
   has relationships. */
int32_t lattice_bridge_node_detach_delete(lattice_txn *, uint64_t);
int32_t lattice_bridge_node_exists(lattice_txn *, uint64_t, bool *);
int32_t lattice_bridge_node_add_label(lattice_txn *, uint64_t, const char *);
int32_t lattice_bridge_node_remove_label(lattice_txn *, uint64_t, const char *);
int32_t lattice_bridge_edge_delete(lattice_txn *, uint64_t, uint64_t,
                                   const char *);
int32_t lattice_bridge_node_set_scalar(lattice_txn *, uint64_t, const char *,
                                       int32_t, int64_t, double, bool,
                                       const char *);
int32_t lattice_bridge_edge_set_scalar(lattice_txn *, uint64_t, const char *,
                                       int32_t, int64_t, double, bool,
                                       const char *);
int32_t lattice_bridge_nodes_with_label(lattice_txn *, const char *,
                                        uint64_t **, size_t *);
int32_t lattice_bridge_all_node_ids(lattice_txn *, uint64_t **, size_t *);
void lattice_bridge_free_node_ids(uint64_t *, size_t);
int32_t lattice_bridge_node_labels(lattice_txn *, uint64_t, char **);
void lattice_bridge_free_string(char *);
/* What the engine reported about a query that could not run. `message` and
   `code` are owned by the caller and freed with lattice_bridge_free_buffer();
   either may be NULL, and both are when the failure carried no diagnostics.
   `stage` is a lattice_query_error_stage. */
typedef struct {
  int32_t stage;
  uint32_t line;
  uint32_t column;
  uint32_t length;
  bool has_location;
  char *message;
  char *code;
} lattice_bridge_query_error;

/* The query entry points fill `error` (which may be NULL) when they return a
   failure. Diagnostics come from the execute step, so a query that parses but
   does not run carries the most detail. */
int32_t lattice_bridge_match_json(lattice_database *, const char *, char **,
                                  lattice_bridge_query_error *);
int32_t lattice_bridge_match_json_parameters(lattice_database *, const char *,
                                             const lattice_bridge_parameter *,
                                             size_t, char **,
                                             lattice_bridge_query_error *);
int32_t lattice_bridge_match_json_txn(lattice_database *, lattice_txn *,
                                      const char *,
                                      const lattice_bridge_parameter *, size_t,
                                      char **, lattice_bridge_query_error *);
void lattice_bridge_free_json(char *);
void lattice_bridge_free_buffer(char *);
int32_t lattice_bridge_node_property(lattice_txn *, uint64_t, const char *,
                                     int32_t *, int64_t *, double *, bool *,
                                     char **);
int32_t lattice_bridge_edge_property(lattice_txn *, uint64_t, const char *,
                                     int32_t *, int64_t *, double *, bool *,
                                     char **);
int32_t lattice_bridge_edge_remove_property(lattice_txn *, uint64_t,
                                            const char *);
int32_t lattice_bridge_nodes_find_by_property(lattice_txn *, const char *,
                                              const char *, int32_t, int64_t,
                                              double, bool, const char *,
                                              size_t, uint64_t **, size_t *);
int32_t lattice_bridge_node_property_json(lattice_txn *, uint64_t, const char *,
                                          char **);
int32_t lattice_bridge_edges_json(lattice_txn *, uint64_t, bool, const char *,
                                  char **);
int32_t lattice_bridge_node_index(lattice_database *, const char *,
                                  const char *, bool);
int32_t lattice_bridge_edge_index(lattice_database *, const char *,
                                  const char *, bool);

/* Full-text search. `node` selects the node-label index when true and the
   edge-type index when false. */
int32_t lattice_bridge_fts_index(lattice_database *, const char *, const char *,
                                 bool, bool);
int32_t lattice_bridge_fts_index_exists(lattice_database *, const char *,
                                        const char *, bool, bool *);
/* Searches through `txn` when it is non-NULL and through `database` otherwise.
   Results are returned as parallel arrays owned by the caller, which must free
   them with lattice_bridge_free_matches(). */
int32_t lattice_bridge_fts_search(lattice_database *, lattice_txn *,
                                  const char *, const char *, const char *,
                                  uint32_t, bool, uint32_t, uint32_t,
                                  uint64_t **, float **, size_t *);
int32_t lattice_bridge_node_set_vector(lattice_txn *, uint64_t, const char *,
                                       const float *, uint32_t);
/* Read a node's vector as this transaction sees it. A node with no vector, or
   a database with no vector index, yields *vector = NULL and *dimensions = 0
   rather than an error. The vector is owned by the caller and freed with
   lattice_bridge_free_node_vector(). */
int32_t lattice_bridge_node_get_vector(lattice_txn *, uint64_t, const char *,
                                       float **, uint32_t *);
int32_t lattice_bridge_node_remove_vector(lattice_txn *, uint64_t,
                                          const char *);
/* Frees a vector from lattice_bridge_node_get_vector. Distinct from
   lattice_bridge_free_vector(), which frees an embedding. */
void lattice_bridge_free_node_vector(float *, uint32_t);
int32_t lattice_bridge_vector_search(lattice_database *, lattice_txn *,
                                     const float *, uint32_t, uint32_t,
                                     uint16_t, uint64_t **, float **, size_t *);
void lattice_bridge_free_matches(uint64_t *, float *, size_t);

/* Embeddings. Vectors are freed with lattice_bridge_free_vector(). */
int32_t lattice_bridge_hash_embed(const char *, uint16_t, float **, uint32_t *);
void lattice_bridge_free_vector(float *, uint32_t);
int32_t lattice_bridge_embedding_client_create(const char *, const char *,
                                               int32_t, const char *, uint32_t,
                                               lattice_embedding_client **);
int32_t lattice_bridge_embedding_client_embed(lattice_embedding_client *,
                                              const char *, float **,
                                              uint32_t *);
void lattice_bridge_embedding_client_free(lattice_embedding_client *);

/* Durable streams. */
int32_t lattice_bridge_stream_publish(lattice_txn *, const char *, const char *,
                                      int32_t, int64_t, double, bool,
                                      const char *, uint64_t *);
int32_t lattice_bridge_stream_read(lattice_database *, const char *, uint64_t,
                                   size_t, uint32_t, lattice_stream_batch **,
                                   size_t *);
/* The returned kind and string payload are owned by the caller and freed with
   lattice_bridge_free_buffer(). */
int32_t lattice_bridge_stream_batch_get(lattice_stream_batch *, size_t,
                                        uint64_t *, char **, int32_t *,
                                        int64_t *, double *, bool *, char **);
void lattice_bridge_stream_batch_free(lattice_stream_batch *);
int32_t lattice_bridge_stream_offset(lattice_database *, const char *,
                                     const char *, bool *, uint64_t *);
int32_t lattice_bridge_stream_last_sequence(lattice_database *, const char *,
                                            uint64_t *);
int32_t lattice_bridge_stream_set_offset(lattice_txn *, const char *,
                                         const char *, uint64_t);
int32_t lattice_bridge_stream_trim(lattice_txn *, const char *, uint64_t);
