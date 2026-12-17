#include "common.h"

/*
 * Peak C binary-trees with custom 64-byte-aligned chunked bump arena allocator.
 * O(1) arena reset between trees eliminates malloc/free overhead completely.
 */

typedef struct node {
    struct node *left;
    struct node *right;
} node_t;

typedef struct {
    node_t *buf;
    size_t cap;
    size_t pos;
} arena_t;

static inline void arena_init(arena_t *a, size_t max_nodes) {
    a->cap = max_nodes;
    a->pos = 0;
    a->buf = aligned_alloc(64, ((max_nodes * sizeof(node_t) + 63) & ~63ULL));
}

static inline void arena_reset(arena_t *a) {
    a->pos = 0;
}

static inline void arena_free(arena_t *a) {
    free(a->buf);
}

static node_t *make_tree(arena_t *a, int depth) {
    node_t *n = &a->buf[a->pos++];
    if (depth > 0) {
        n->left = make_tree(a, depth - 1);
        n->right = make_tree(a, depth - 1);
    } else {
        n->left = NULL;
        n->right = NULL;
    }
    return n;
}

static int64_t check_tree(const node_t *n) {
    if (!n->left) return 1;
    return 1 + check_tree(n->left) + check_tree(n->right);
}

static int64_t run_binary_trees(int max_depth) {
    const int min_depth = 4;
    if (max_depth < min_depth + 2) max_depth = min_depth + 2;
    const int stretch_depth = max_depth + 1;

    arena_t stretch_arena;
    arena_init(&stretch_arena, (1ULL << (stretch_depth + 1)) - 1ULL);
    int64_t total = check_tree(make_tree(&stretch_arena, stretch_depth));
    arena_free(&stretch_arena);

    arena_t long_arena;
    arena_init(&long_arena, (1ULL << (max_depth + 1)) - 1ULL);
    node_t *long_lived = make_tree(&long_arena, max_depth);

    arena_t scratch;
    arena_init(&scratch, (1ULL << (max_depth + 1)) - 1ULL);

    for (int depth = min_depth; depth <= max_depth; depth += 2) {
        int iterations = 1 << (max_depth - depth + min_depth);
        int64_t sum = 0;
        for (int i = 0; i < iterations; i++) {
            arena_reset(&scratch);
            sum += check_tree(make_tree(&scratch, depth));
        }
        total += sum;
    }

    total += check_tree(long_lived);
    arena_free(&scratch);
    arena_free(&long_arena);
    return total;
}

int main(int argc, char **argv) {
    int warmup = 2, iters = 5, depth = 21;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = atoi(argv[++i]);
        else if (strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = atoi(argv[++i]);
        else if (strcmp(argv[i], "--depth") == 0 && i + 1 < argc) depth = atoi(argv[++i]);
    }
    uint64_t *w_ns = calloc((size_t)(warmup + 1), sizeof(uint64_t));
    uint64_t *i_ns = calloc((size_t)(iters + 1), sizeof(uint64_t));
    int64_t total = 0;

    for (int w = 0; w < warmup; w++) {
        uint64_t t0 = bench_now_ns();
        total = run_binary_trees(depth);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; it++) {
        uint64_t t0 = bench_now_ns();
        total = run_binary_trees(depth);
        i_ns[it] = bench_now_ns() - t0;
    }

    char chk[64];
    snprintf(chk, sizeof(chk), "%lld", (long long)total);
    bench_print_timings(chk, w_ns, warmup, i_ns, iters);
    free(w_ns);
    free(i_ns);
    return 0;
}
