#include "common.hpp"
#include <algorithm>
#include <memory_resource>

namespace {
struct Node {
    Node *left;
    Node *right;
};

Node *make_tree(std::pmr::monotonic_buffer_resource &arena, int depth) noexcept {
    void *mem = arena.allocate(sizeof(Node), alignof(Node));
    auto *n = static_cast<Node *>(mem);
    if (depth > 0) {
        n->left = make_tree(arena, depth - 1);
        n->right = make_tree(arena, depth - 1);
    } else {
        n->left = nullptr;
        n->right = nullptr;
    }
    return n;
}

int64_t check_tree(const Node *n) noexcept {
    if (!n->left) return 1;
    return 1 + check_tree(n->left) + check_tree(n->right);
}

int64_t run_binary_trees(int max_depth) noexcept {
    constexpr int min_depth = 4;
    max_depth = std::max(max_depth, min_depth + 2);
    const int stretch_depth = max_depth + 1;

    size_t stretch_bytes = ((1ULL << (stretch_depth + 1)) - 1ULL) * sizeof(Node);
    auto *stretch_buf = std::aligned_alloc(64, (stretch_bytes + 63) & ~63ULL);
    int64_t total = 0;
    {
        std::pmr::monotonic_buffer_resource stretch_arena(stretch_buf, stretch_bytes, std::pmr::null_memory_resource());
        total = check_tree(make_tree(stretch_arena, stretch_depth));
    }
    std::free(stretch_buf);

    size_t max_bytes = ((1ULL << (max_depth + 1)) - 1ULL) * sizeof(Node);
    auto *long_buf = std::aligned_alloc(64, (max_bytes + 63) & ~63ULL);
    auto *scratch_buf = std::aligned_alloc(64, (max_bytes + 63) & ~63ULL);
    {
        std::pmr::monotonic_buffer_resource long_arena(long_buf, max_bytes, std::pmr::null_memory_resource());
        Node *long_lived = make_tree(long_arena, max_depth);

        for (int depth = min_depth; depth <= max_depth; depth += 2) {
            int iterations = 1 << (max_depth - depth + min_depth);
            int64_t sum = 0;
            for (int i = 0; i < iterations; ++i) {
                std::pmr::monotonic_buffer_resource scratch(scratch_buf, max_bytes, std::pmr::null_memory_resource());
                sum += check_tree(make_tree(scratch, depth));
            }
            total += sum;
        }
        total += check_tree(long_lived);
    }
    std::free(scratch_buf);
    std::free(long_buf);
    return total;
}
} // namespace

int main(int argc, char **argv) {
    int warmup = 2, iters = 5, depth = 21;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--warmup") == 0 && i + 1 < argc) warmup = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--iters") == 0 && i + 1 < argc) iters = std::atoi(argv[++i]);
        else if (std::strcmp(argv[i], "--depth") == 0 && i + 1 < argc) depth = std::atoi(argv[++i]);
    }
    std::vector<uint64_t> w_ns(warmup), i_ns(iters);
    int64_t total = 0;
    for (int w = 0; w < warmup; ++w) {
        uint64_t t0 = bench_now_ns();
        total = run_binary_trees(depth);
        w_ns[w] = bench_now_ns() - t0;
    }
    for (int it = 0; it < iters; ++it) {
        uint64_t t0 = bench_now_ns();
        total = run_binary_trees(depth);
        i_ns[it] = bench_now_ns() - t0;
    }
    char chk[64];
    std::snprintf(chk, sizeof(chk), "%lld", static_cast<long long>(total));
    bench_print_timings(chk, w_ns, i_ns);
    return 0;
}
