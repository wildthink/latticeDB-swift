#include <lattice.h>
#include <stdbool.h>
#include <stdint.h>

/* What is left of the bridge.
 *
 * lattice_bridge.h includes <lattice.h>, so the whole native API is visible to
 * Swift through this module and a plain forwarder would earn nothing: Swift
 * calls lattice_open_v5, lattice_node_create, the result cursor and the rest
 * directly. What remains here is only the work Swift cannot do as cheaply
 * across the C boundary: flattening the lattice_value union, copying a value
 * out of a handle that then has to be freed, rendering a result to JSON text,
 * and draining a search result into plain arrays. */

/* Set a scalar property. `type` is a lattice_value_type, and the matching
   argument carries the value. */
int32_t lattice_bridge_node_set_scalar(lattice_txn *, uint64_t, const char *,
                                       int32_t, int64_t, double, bool,
                                       const char *);
int32_t lattice_bridge_edge_set_scalar(lattice_txn *, uint64_t, const char *,
                                       int32_t, int64_t, double, bool,
                                       const char *);

/* Free a buffer this bridge allocated. */
void lattice_bridge_free_json(char *);
void lattice_bridge_free_buffer(char *);

/* Read a scalar property, copying the value out and releasing the native one.
   A returned string is owned by the caller and freed with
   lattice_bridge_free_buffer(). */
int32_t lattice_bridge_node_property(lattice_txn *, uint64_t, const char *,
                                     int32_t *, int64_t *, double *, bool *,
                                     char **);
int32_t lattice_bridge_edge_property(lattice_txn *, uint64_t, const char *,
                                     int32_t *, int64_t *, double *, bool *,
                                     char **);

/* Find nodes by an indexed property equal to the given scalar. */
int32_t lattice_bridge_nodes_find_by_property(lattice_txn *, const char *,
                                              const char *, int32_t, int64_t,
                                              double, bool, const char *,
                                              size_t, uint64_t **, size_t *);

/* Render to JSON text, freed with lattice_bridge_free_json(). */
int32_t lattice_bridge_node_property_json(lattice_txn *, uint64_t, const char *,
                                          char **);
int32_t lattice_bridge_edges_json(lattice_txn *, uint64_t, bool, const char *,
                                  char **);

/* Searches through `txn` when it is non-NULL and through `database` otherwise.
   Results are returned as parallel arrays owned by the caller, which must free
   them with lattice_bridge_free_matches(). */
int32_t lattice_bridge_fts_search(lattice_database *, lattice_txn *,
                                  const char *, const char *, const char *,
                                  uint32_t, bool, uint32_t, uint32_t,
                                  uint64_t **, float **, size_t *);
int32_t lattice_bridge_vector_search(lattice_database *, lattice_txn *,
                                     const float *, uint32_t, uint32_t,
                                     uint16_t, uint64_t **, float **, size_t *);
void lattice_bridge_free_matches(uint64_t *, float *, size_t);

/* Durable streams. */
int32_t lattice_bridge_stream_publish(lattice_txn *, const char *, const char *,
                                      int32_t, int64_t, double, bool,
                                      const char *, uint64_t *);
/* The returned kind and string payload are owned by the caller and freed with
   lattice_bridge_free_buffer(). */
int32_t lattice_bridge_stream_batch_get(lattice_stream_batch *, size_t,
                                        uint64_t *, char **, int32_t *,
                                        int64_t *, double *, bool *, char **);
