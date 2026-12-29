#include <dlfcn.h>

#include <algorithm>
#include <charconv>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <span>
#include <string>
#include <string_view>
#include <vector>

struct ZinComputeProgramRT;
struct RtProcedureGraphNode;

template <typename T>
static T load_symbol(void *handle, const char *name) {
    auto value = reinterpret_cast<T>(dlsym(handle, name));
    if (!value) {
        std::cerr << "missing symbol: " << name << ": " << dlerror() << '\n';
        std::exit(2);
    }
    return value;
}

template <typename T>
static T field(const void *object, size_t offset) {
    T value{};
    std::memcpy(&value,
                static_cast<const std::byte *>(object) + offset,
                sizeof(value));
    return value;
}

static void put32(std::vector<char> &bytes, size_t offset, uint32_t value) {
    if (offset > bytes.size() || sizeof(value) > bytes.size() - offset) {
        std::cerr << "patch offset outside model\n";
        std::exit(64);
    }
    std::memcpy(bytes.data() + offset, &value, sizeof(value));
}

static bool parse_u64(std::string_view text, uint64_t &value) {
    int base = 10;
    if (text.starts_with("0x") || text.starts_with("0X")) {
        text.remove_prefix(2);
        base = 16;
    }
    const auto result = std::from_chars(text.data(), text.data() + text.size(),
                                        value, base);
    return result.ec == std::errc{} && result.ptr == text.data() + text.size();
}

struct Link {
    const void *value;
    const Link *next;
};

int main(int argc, char **argv) {
    if (argc < 3 || argc > 5) {
        std::cerr <<
            "usage: inspect_value model.hwx value [cpu-subtype [all]]\n";
        return 64;
    }

    uint64_t requested = 0;
    uint64_t subtype = 7;
    const bool patch_all = argc == 5 && std::string_view(argv[4]) == "all";
    if (!parse_u64(argv[2], requested) ||
        (argc == 4 && !parse_u64(argv[3], subtype)) || subtype > UINT32_MAX) {
        std::cerr << "invalid integer argument\n";
        return 64;
    }
    if (argc == 5 &&
        (!parse_u64(argv[3], subtype) || !patch_all || subtype > UINT32_MAX)) {
        std::cerr << "invalid integer argument\n";
        return 64;
    }

    std::ifstream input(argv[1], std::ios::binary);
    std::vector<char> bytes((std::istreambuf_iterator<char>(input)),
                            std::istreambuf_iterator<char>());
    if (bytes.size() != 81920) return 66;
    put32(bytes, 8, static_cast<uint32_t>(subtype));
    put32(bytes, 0x6aa8, static_cast<uint32_t>(requested));
    put32(bytes, 0x6ab0, static_cast<uint32_t>(requested >> 32));
    if (patch_all) {
        for (const size_t low : {size_t{0x4ca0}, size_t{0x5cc8}}) {
            put32(bytes, low, static_cast<uint32_t>(requested));
            put32(bytes, low + 8, static_cast<uint32_t>(requested >> 32));
        }
    }

    void *ane = dlopen(
        "/System/Library/PrivateFrameworks/ANEServices.framework/ANEServices",
        RTLD_NOW | RTLD_LOCAL);
    if (!ane) {
        std::cerr << "dlopen failed: " << dlerror() << '\n';
        return 2;
    }

    using Make = int (*)(const void *, size_t, size_t, ZinComputeProgramRT **);
    using Destroy = void (*)(ZinComputeProgramRT *);
    using FamilyCount = int (*)(const ZinComputeProgramRT *, size_t &);
    using FamilyNames = int (*)(const ZinComputeProgramRT *,
                                std::span<std::string_view> &);
    using ProcedureCount = int (*)(const ZinComputeProgramRT *,
                                   const std::string_view &, size_t &);
    using Procedures = int (*)(const ZinComputeProgramRT *,
                               const std::string_view &,
                               std::span<const RtProcedureGraphNode *> &,
                               size_t &);

    auto make = load_symbol<Make>(ane,
        "_Z37ZinComputeProgramRTMakeWithMappedSizePKvmmPP19ZinComputeProgramRT");
    auto destroy = load_symbol<Destroy>(ane,
        "_Z26ZinComputeProgramRTDestroyP19ZinComputeProgramRT");
    auto family_count = load_symbol<FamilyCount>(ane,
        "_Z44ZinComputeProgramRTGetProcedureFamiliesCountPK19ZinComputeProgramRTRm");
    auto family_names = load_symbol<FamilyNames>(ane,
        "_Z44ZinComputeProgramRTGetProcedureFamiliesNamesPK19ZinComputeProgramRTRNSt3__14spanINS2_17basic_string_viewIcNS2_11char_traitsIcEEEELm18446744073709551615EEE");
    auto procedure_count = load_symbol<ProcedureCount>(ane,
        "_Z44ZinComputeProgramRTGetRuntimeProceduresCountPK19ZinComputeProgramRTRKNSt3__117basic_string_viewIcNS2_11char_traitsIcEEEERm");
    auto procedures = load_symbol<Procedures>(ane,
        "_Z49ZinComputeProgramRTGetProceduresOfProcedureFamilyPK19ZinComputeProgramRTRKNSt3__117basic_string_viewIcNS2_11char_traitsIcEEEERNS2_4spanIPK20RtProcedureGraphNodeLm18446744073709551615EEERm");

    ZinComputeProgramRT *program = nullptr;
    const int status = make(bytes.data(), bytes.size(), bytes.size(), &program);
    std::cout << "parse_status=" << status
              << " requested=0x" << std::hex << requested
              << " subtype=" << std::dec << subtype
              << " patch_all=" << patch_all << '\n';
    if (status != 0 || !program) return 1;

    size_t family_total = 0;
    if (family_count(program, family_total) != 0 || family_total == 0) {
        destroy(program);
        return 1;
    }
    std::vector<std::string_view> names(family_total);
    std::span<std::string_view> name_span(names);
    if (family_names(program, name_span) != 0) {
        destroy(program);
        return 1;
    }

    size_t subtype5_count = 0;
    const auto *file_begin = reinterpret_cast<const std::byte *>(bytes.data());
    const auto *file_end = file_begin + bytes.size();
    const auto print_file_offset = [&](const char *label, const void *pointer) {
        const auto *address = static_cast<const std::byte *>(pointer);
        std::cout << ' ' << label << '=';
        if (address >= file_begin && address < file_end) {
            std::cout << "file+0x" << std::hex << (address - file_begin);
        } else {
            std::cout << pointer;
        }
    };
    for (const std::string_view family : names) {
        size_t count = 0;
        if (procedure_count(program, family, count) != 0) continue;
        std::vector<const RtProcedureGraphNode *> nodes(std::max<size_t>(count, 1));
        std::span<const RtProcedureGraphNode *> node_span(nodes);
        size_t returned = 0;
        if (procedures(program, family, node_span, returned) != 0) continue;
        for (size_t procedure_index = 0;
             procedure_index < std::min(returned, nodes.size());
             ++procedure_index) {
            const void *procedure = nodes[procedure_index];
            const void *graph = field<const void *>(procedure, 0x18);
            const Link *node_link = field<const Link *>(graph, 0x28);
            const uint64_t node_count = field<uint64_t>(graph, 0x38);
            for (size_t node_index = 0;
                 node_link && node_index < node_count && node_index < 4096;
                 node_link = node_link->next, ++node_index) {
                const void *node = node_link->value;
                const Link *description_link = field<const Link *>(node, 0x78);
                const uint64_t description_count = field<uint64_t>(node, 0x88);
                for (size_t member_index = 0;
                     description_link && member_index < description_count &&
                     member_index < 4096;
                     description_link = description_link->next, ++member_index) {
                    const void *description = description_link->value;
                    const uint16_t type = field<uint16_t>(description, 0x42);
                    if (type != 5) continue;
                    ++subtype5_count;
                    std::cout << "subtype5 family=" << family
                              << " procedure=" << procedure_index
                              << " node=" << node_index
                              << " member=" << member_index;
                    print_file_offset("procedure_ptr", procedure);
                    print_file_offset("graph_ptr", graph);
                    print_file_offset("node_ptr", node);
                    print_file_offset("description_ptr", description);
                    std::cout << " field50=0x" << std::hex
                              << field<uint64_t>(description, 0x50)
                              << " vmaddr=0x"
                              << field<uint64_t>(description, 0x10)
                              << " field3c=0x"
                              << field<uint64_t>(description, 0x3c)
                              << std::dec << '\n';
                }
            }
        }
    }
    std::cout << "subtype5_count=" << subtype5_count << '\n';
    destroy(program);
    dlclose(ane);
    return subtype5_count == 0 ? 1 : 0;
}
