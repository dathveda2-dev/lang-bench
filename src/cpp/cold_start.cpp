#include <cstdint>
#include <cstdio>
#include <cstdlib>

int main(int argc, char **argv) {
    uint32_t seed = (argc > 1) ? static_cast<uint32_t>(std::strtoul(argv[1], nullptr, 10)) : 42u;
    uint32_t h = 0x811c9dc5u;
    for (uint32_t i = 0; i < 10000u; ++i) {
        uint8_t b = static_cast<uint8_t>(((seed * 31u + i * 17u) ^ (i >> 3)) & 0xFFu);
        h ^= b;
        h *= 0x01000193u;
    }
    std::printf("CHECKSUM=%08x\n", h);
    return 0;
}
