#include <dlfcn.h>

#include <algorithm>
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
struct RtRuntimePlanarMapOperationDescription;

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
    return *reinterpret_cast<const T *>(
        static_cast<const std::byte *>(object) + offset);
}

struct Link {
    const void *value;
    const Link *next;
};

struct Row {
    const void *description{};
    std::string name;
    uint16_t type{};
    uint32_t plane{};
    uint32_t id{};
    uint32_t assignment{};
    uint32_t additive{};
    uint64_t field50{};
    uint64_t field88{};
};

static bool row_key(const Row &a, const Row &b) {
    if (a.field50 != b.field50) return a.field50 < b.field50;
    if (a.name != b.name) return a.name < b.name;
    if (a.plane != b.plane) return a.plane < b.plane;
    if (a.id != b.id) return a.id < b.id;
    return a.field88 < b.field88;
}

static unsigned classify(const std::vector<Row> &rows, size_t begin,
                         size_t end) {
    const size_t count = end - begin;
    if (rows[begin].type == 9) return 7;
    if (count < 3) {
        if (count != 2) return 3;
        if (rows[begin].plane != rows[begin + 1].plane) return 4;
        return rows[begin].id == rows[begin + 1].id ? 1 : 3;
    }
    if (rows[begin].plane != rows[begin + 1].plane ||
        rows[begin].id != rows[begin + 1].id) return 4;
    if (count != 4 || rows[begin].plane != rows[begin + 2].plane ||
        rows[begin].id == rows[begin + 2].id) return 5;
    return 1;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        std::cerr << "usage: inspect_desc_extended model.hwx\n";
        return 64;
    }

    std::ifstream input(argv[1], std::ios::binary);
    std::vector<char> bytes((std::istreambuf_iterator<char>(input)),
                            std::istreambuf_iterator<char>());
    if (bytes.empty()) return 66;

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
    using Maps = int (*)(const RtProcedureGraphNode *,
                         std::span<const RtRuntimePlanarMapOperationDescription *> &);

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
    auto maps = load_symbol<Maps>(ane,
        "_Z52ZinComputeProgramRTGetPlanarMapOperationsDescriptionPK20RtProcedureGraphNodeRNSt3__14spanIPK38RtRuntimePlanarMapOperationDescriptionLm18446744073709551615EEE");

    ZinComputeProgramRT *program = nullptr;
    const int status = make(bytes.data(), bytes.size(), bytes.size(), &program);
    std::cout << "parse_status=" << status << " bytes=" << bytes.size() << '\n';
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
            const void *const *descriptor_begin =
                field<const void *const *>(procedure, 0x100);
            const void *const *descriptor_end =
                field<const void *const *>(procedure, 0x108);
            std::cout << "family=" << family
                      << " procedure=" << procedure_index
                      << " operation_node_count=" << node_count << '\n';
            std::cout << "procedure_fields procedure=" << procedure_index;
            for (size_t offset = 0; offset <= 0x140; offset += 8) {
                std::cout << " +0x" << std::hex << offset << "=0x"
                          << field<uint64_t>(procedure, offset);
            }
            std::cout << std::dec << '\n';
            std::cout << "graph_fields procedure=" << procedure_index;
            for (size_t offset = 0; offset <= 0x140; offset += 8) {
                std::cout << " +0x" << std::hex << offset << "=0x"
                          << field<uint64_t>(graph, offset);
            }
            std::cout << std::dec << '\n';
            if (descriptor_begin && descriptor_end >= descriptor_begin &&
                descriptor_end - descriptor_begin < 4096) {
                std::cout << "descriptor_vector procedure=" << procedure_index
                          << " count=" << descriptor_end - descriptor_begin
                          << '\n';
                for (const void *const *cursor = descriptor_begin;
                     cursor != descriptor_end; ++cursor) {
                    const void *description = *cursor;
                    std::cout << "  descriptor index="
                              << cursor - descriptor_begin
                              << " type="
                              << field<uint16_t>(description, 0x32)
                              << " field60=0x" << std::hex
                              << field<uint64_t>(description, 0x60)
                              << " field70=0x"
                              << field<uint64_t>(description, 0x70)
                              << std::dec << '\n';
                }
            }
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
                    const uint32_t mode = field<uint32_t>(description, 0x8);
                    const uint32_t opcode = field<uint32_t>(description, 0x28);
                    if (mode != 0 || opcode != 4) continue;
                    const uintptr_t file_begin =
                        reinterpret_cast<uintptr_t>(bytes.data());
                    const uintptr_t description_address =
                        reinterpret_cast<uintptr_t>(description);
                    std::cout << "map procedure=" << procedure_index
                              << " node=" << node_index
                              << " member=" << member_index
                              << " file_offset=";
                    if (description_address >= file_begin &&
                        description_address < file_begin + bytes.size()) {
                        std::cout << "0x" << std::hex
                                  << description_address - file_begin;
                    } else {
                        std::cout << "external";
                    }
                    std::cout
                              << " vmaddr=0x" << std::hex
                              << field<uint64_t>(description, 0x10);
                    for (size_t offset = 0x20; offset <= 0xb8; offset += 8) {
                        std::cout << " +0x" << offset << "=0x"
                                  << field<uint64_t>(description, offset);
                    }
                    std::cout << std::dec << '\n';
                }
            }
            std::vector<const RtRuntimePlanarMapOperationDescription *>
                descriptions(4096);
            std::span<const RtRuntimePlanarMapOperationDescription *>
                description_span(descriptions);
            if (maps(nodes[procedure_index], description_span) != 0) {
                std::cout << "group_replay_status=maps_failed\n";
                continue;
            }
            std::vector<Row> rows;
            const uintptr_t file_begin =
                reinterpret_cast<uintptr_t>(bytes.data());
            const uintptr_t file_end = file_begin + bytes.size();
            for (const void *description : descriptions) {
                if (!description) continue;
                const uintptr_t name_address =
                    field<uintptr_t>(description, 0x68);
                const uint64_t name_length =
                    field<uint64_t>(description, 0x70);
                if (name_address < file_begin || name_address > file_end ||
                    name_length > file_end - name_address) {
                    std::cout << "group_replay_status=bad_name_pointer\n";
                    rows.clear();
                    break;
                }
                const void *assignment = field<const void *>(description, 0x98);
                if (!assignment) {
                    std::cout << "group_replay_status=bad_assignment_pointer\n";
                    rows.clear();
                    break;
                }
                Row row;
                row.description = description;
                row.name.assign(reinterpret_cast<const char *>(name_address),
                                name_length);
                row.type = field<uint16_t>(description, 0x32);
                row.plane = field<uint32_t>(description, 0x84);
                row.id = field<uint32_t>(description, 0x0c);
                row.field50 = field<uint64_t>(description, 0x50);
                row.field88 = field<uint64_t>(description, 0x88);
                row.additive = field<uint32_t>(description, 0x90);
                row.assignment = field<uint32_t>(assignment, 0x28);
                rows.push_back(std::move(row));
            }
            if (rows.empty()) continue;

            std::stable_sort(rows.begin(), rows.end(), row_key);
            size_t common = 0;
            size_t capacity = 0;
            for (size_t begin = 0; begin < rows.size();) {
                size_t end = begin + 1;
                while (end < rows.size() &&
                       rows[end].name == rows[begin].name) ++end;
                const unsigned map_class = classify(rows, begin, end);
                const bool is_common = rows[begin].type == 6 ||
                                       rows[begin].type == 8;
                size_t record = SIZE_MAX;
                if (is_common) {
                    if (common == capacity)
                        capacity = capacity ? capacity * 2 : 1;
                    record = common++;
                    std::cout << "common[" << record << "]=";
                } else {
                    std::cout << "special=";
                }
                std::cout << rows[begin].name
                          << " class=" << map_class
                          << " members=" << end - begin
                          << " type=" << rows[begin].type
                          << " capacity=" << capacity << '\n';
                for (size_t index = begin; index < end; ++index) {
                    const uintptr_t description_address =
                        reinterpret_cast<uintptr_t>(rows[index].description);
                    std::cout << "  file_offset=0x" << std::hex
                              << description_address - file_begin
                              << " vmaddr=0x"
                              << field<uint64_t>(rows[index].description, 0x10)
                              << " plane=" << std::dec << rows[index].plane
                              << " id=" << rows[index].id
                              << " assignment=0x" << std::hex
                              << rows[index].assignment
                              << " additive=0x" << rows[index].additive;
                    if (is_common && (map_class == 4 || map_class == 5)) {
                        const size_t destination = record * 0x80 + 0x50 +
                            size_t(rows[index].plane) * 4;
                        std::cout << " companion_record=" << std::dec
                                  << destination / 0x80
                                  << " companion_offset=0x" << std::hex
                                  << destination % 0x80
                                  << " within_capacity=" << std::boolalpha
                                  << (destination < capacity * 0x80)
                                  << std::noboolalpha;
                    }
                    std::cout << std::dec << '\n';
                }
                begin = end;
            }
            std::cout << "group_replay_status=ok common_count=" << common
                      << " final_capacity=" << capacity << '\n';
        }
    }

    destroy(program);
    dlclose(ane);
    return 0;
}
