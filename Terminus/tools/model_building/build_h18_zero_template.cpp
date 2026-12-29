#include <cstdint>
#include <cstring>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

namespace {

uint32_t get32(const std::vector<uint8_t> &bytes, size_t offset) {
    if (offset + 4 > bytes.size()) throw std::runtime_error("read past end");
    uint32_t value = 0;
    std::memcpy(&value, bytes.data() + offset, sizeof(value));
    return value;
}

uint64_t get64(const std::vector<uint8_t> &bytes, size_t offset) {
    if (offset + 8 > bytes.size()) throw std::runtime_error("read past end");
    uint64_t value = 0;
    std::memcpy(&value, bytes.data() + offset, sizeof(value));
    return value;
}

void put32(std::vector<uint8_t> &bytes, size_t offset, uint32_t value) {
    if (offset + 4 > bytes.size()) throw std::runtime_error("write past end");
    std::memcpy(bytes.data() + offset, &value, sizeof(value));
}

void require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

struct MapPatch {
    uint32_t relative;
    uint32_t source_group;
    uint32_t type;
    uint32_t input_plane;
    uint32_t output_plane;
};

constexpr uint32_t kRuntimeVM = 0x30000000;
constexpr uint32_t kRuntimeFile = 0x4000;
constexpr uint32_t kRelocationFile = 0x2268;
constexpr uint32_t kInitialRelocationCount = 0x110;

void retargetSymbol(std::vector<uint8_t> &bytes, uint32_t relative,
                    uint32_t field, uint32_t group) {
    const uint32_t location = relative + field;
    size_t matches = 0;
    for (uint32_t index = 0; index < kInitialRelocationCount; ++index) {
        const size_t entry = kRelocationFile + size_t(index) * 8;
        if (get32(bytes, entry) != location) continue;
        require((get32(bytes, entry + 4) & 0xff000000U) == 0x0d000000U,
                "map symbol relocation kind differs");
        put32(bytes, entry + 4, 0x0d000000U | group);
        ++matches;
    }
    require(matches == 1, "map symbol relocation is not unique");
    put32(bytes, kRuntimeFile + relative + field, group);
}

}  // namespace

int main(int argc, char **argv) {
    if (argc != 3) {
        std::cerr << "usage: build_h18_zero_template INPUT.hwx OUTPUT.hwx\n";
        return 64;
    }
    try {
        std::ifstream input(argv[1], std::ios::binary);
        std::vector<uint8_t> bytes((std::istreambuf_iterator<char>(input)),
                                   std::istreambuf_iterator<char>());
        require(bytes.size() == 0x14000, "unexpected H18 seed size");
        require(get32(bytes, 0) == 0xbeefface &&
                    get32(bytes, 4) == 0x80 && get32(bytes, 8) == 11,
                "unexpected H18 header");
        require(get64(bytes, 0x80) == 0x30000000 &&
                    get64(bytes, 0x88) == 0x4000 &&
                    get64(bytes, 0x90) == 0x4000 &&
                    get64(bytes, 0x98) == 0x4000,
                "unexpected H18 runtime segment");
        require(get64(bytes, 0xd0) == 0x30000000 &&
                    get64(bytes, 0xd8) == 0x22a8 &&
                    get32(bytes, 0xe0) == 0x4000 &&
                    get32(bytes, 0xe8) == 0x2268 &&
                    get32(bytes, 0xec) == 0x110,
                "unexpected H18 runtime section");

        constexpr uint32_t m00_group = 0x24;
        constexpr MapPatch patches[] = {
            // Native nonbonded procedure.
            {0x0338, 0x22, 0x00080002, 105, 105},
            {0x046c, 0x24, 0x00080001, 106, 106},
            // Native bonded procedure.
            {0x145c, 0x22, 0x00080002, 105, 105},
            {0x1590, 0x24, 0x00080001, 106, 106},
        };

        for (const MapPatch &patch : patches) {
            const size_t map = kRuntimeFile + patch.relative;
            require(get32(bytes, map + 0x24) == 4,
                    "map opcode differs");
            const uint32_t type = get32(bytes, map + 0x34);
            const uint32_t group = get32(bytes, map + 0xd8);
            const bool native = type == 0x00060001 &&
                get32(bytes, map + 0x64) == 0 &&
                get32(bytes, map + 0x9c) == 0x40 &&
                get32(bytes, map + 0xb8) == 0x40 &&
                group == patch.source_group;
            const bool carrier = type == patch.type &&
                (get32(bytes, map + 0x64) == patch.input_plane ||
                 get32(bytes, map + 0x64) == patch.output_plane) &&
                get32(bytes, map + 0xb8) == 0 && group == m00_group;
            require(native || carrier, "map scalar state differs");

            for (const uint32_t field : {0x58U, 0xd8U}) {
                retargetSymbol(bytes, patch.relative, field, m00_group);
            }

            put32(bytes, map + 0x34, patch.type);
            put32(bytes, map + 0x64, patch.output_plane);
            put32(bytes, map + 0x9c, 0);
            put32(bytes, map + 0xb8, 0);
        }

        // Keep the native type-1 descriptors intact, but temporarily redirect
        // the descriptor-vector lookup after classification.  Coalescing the
        // native type-7 terminal with t0 gives us a second class-4 pair while
        // preserving all eight a* common groups and m00's proven geometry:
        //
        //   common[8] m00, planes 105/106 -> saved x29 (zero destination)
        //   common[9] t0,  planes 103/104 -> saved x19 (fake procedure)
        //
        // Both companion writes land sixteen bytes lower and add zero, so the
        // caller's other saved registers remain unchanged.
        constexpr uint32_t t0_group = 0x20;
        constexpr MapPatch redirects[] = {
            // Native nonbonded procedure: low t0, high terminal.
            {0x0204, 0x20, 0x00060001, 0, 103},
            {0x00d0, 0x1e, 0x00070002, 0, 104},
            // Native bonded procedure: low t0, high terminal.
            {0x1328, 0x20, 0x00060001, 0, 103},
            {0x11f4, 0x1e, 0x00070002, 0, 104},
        };
        for (const MapPatch &patch : redirects) {
            const size_t map = kRuntimeFile + patch.relative;
            require(get32(bytes, map + 0x24) == 4,
                    "redirect map opcode differs");
            const uint32_t type = get32(bytes, map + 0x34);
            const uint32_t group = get32(bytes, map + 0xd8);
            const uint32_t plane = get32(bytes, map + 0x64);
            const bool native = type == patch.type && plane == 0 &&
                get32(bytes, map + 0x9c) == 0x40 &&
                get32(bytes, map + 0xb8) == 0x40 &&
                group == patch.source_group;
            const bool carrier = type == patch.type &&
                (plane == patch.output_plane ||
                 plane + 32 == patch.output_plane) &&
                get32(bytes, map + 0xb8) == 0 && group == t0_group;
            require(native || carrier, "redirect map scalar state differs");
            for (const uint32_t field : {0x58U, 0xd8U}) {
                retargetSymbol(bytes, patch.relative, field, t0_group);
            }
            put32(bytes, map + 0x64, patch.output_plane);
            put32(bytes, map + 0x9c, 0);
            put32(bytes, map + 0xb8, 0);
        }

        // Preserve both native 27-node graphs. Their terminal kicks already
        // depend on the low and high loads; no synthetic edge is needed.
        for (const auto &[procedure, high_load, low_load, high_map, kick] :
             {std::tuple<uint32_t, uint32_t, uint32_t, uint32_t, uint32_t>
                  {0x0060, 0x0548, 0x0414, 0x046c, 0x1000},
              {0x1184, 0x166c, 0x1538, 0x1590, 0x2124}}) {
            require(get32(bytes, kRuntimeFile + procedure) == 0x449 &&
                        get32(bytes, kRuntimeFile + procedure + 8) == 0x1b,
                    "procedure graph differs");
            require(get32(bytes, kRuntimeFile + high_load + 4) == 0x16 &&
                        get32(bytes, kRuntimeFile + high_load + 0x20) ==
                            0x00010403 &&
                        get32(bytes, kRuntimeFile + high_load + 0x24) == 2 &&
                        get32(bytes, kRuntimeFile + high_load + 0x28) ==
                            kRuntimeVM + high_map,
                    "native high load differs");
            require(get32(bytes, kRuntimeFile + kick + 4) == 0x61 &&
                        get32(bytes, kRuntimeFile + kick + 0xa0) ==
                            0x00010403 &&
                        get32(bytes, kRuntimeFile + kick + 0xa8) ==
                            kRuntimeVM + high_load &&
                        get32(bytes, kRuntimeFile + kick + 0xb0) ==
                            0x00010403 &&
                        get32(bytes, kRuntimeFile + kick + 0xb8) ==
                            kRuntimeVM + low_load,
                    "native terminal dependencies differ");
        }

        // Each H18 procedure carries a subtype-2 text-section descriptor.
        // Type 1 is required for the vulnerable classifier path.  The saved
        // x19 redirect above makes the later walk consume a scratch-resident
        // type-10 descriptor instead, so its helper cannot overwrite the zero.
        for (uint32_t descriptor : {0x0f40U, 0x2064U}) {
            const size_t map = kRuntimeFile + descriptor;
            require(get32(bytes, map + 0x24) == 4 &&
                        get32(bytes, map + 0x2c) == 2,
                    "text descriptor shape differs");
            const uint32_t type = get32(bytes, map + 0x34);
            require(type == 0x00010004 || type == 0x000a0004,
                    "text descriptor type differs");
            put32(bytes, map + 0x34, 0x00010004);
        }

        // Preserve the native type-7 terminal. It is accepted by the H18
        // image parser and drives the class-4 maps through the vulnerable
        // helper before the later [x29-0x80] zero store.
        for (uint32_t terminal : {0x00d0U, 0x11f4U}) {
            const size_t map = kRuntimeFile + terminal;
            require(get32(bytes, map + 0x24) == 4,
                    "terminal opcode differs");
            const uint32_t type = get32(bytes, map + 0x34);
            require(type == 0x00070002,
                    "terminal type differs");
        }

        std::ofstream output(argv[2], std::ios::binary | std::ios::trunc);
        output.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
        require(output.good(), "output write failed");
        std::cout << "wrote " << bytes.size()
                  << " bytes; native H18 graphs, target planes 105/106, "
                     "redirect planes 103/104, native descriptor type 1\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
    return 0;
}
