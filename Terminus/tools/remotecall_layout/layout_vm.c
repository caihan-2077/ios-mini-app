#include <stddef.h>

typedef unsigned int u_int;
typedef unsigned int uint_t;

#include <vm/vm_map_xnu.h>
#include <vm/vm_object_xnu.h>

#define LAYOUT(name, type, field) \
    const unsigned long layout_##name = offsetof(type, field)

LAYOUT(vm_map_hdr, struct _vm_map, hdr);
LAYOUT(vm_map_header_nentries, struct vm_map_header, nentries);
LAYOUT(vm_map_header_links_next, struct vm_map_header, links.next);
LAYOUT(vm_map_entry_links_next, struct vm_map_entry, links.next);
LAYOUT(vm_map_entry_vme_object_or_delta, struct vm_map_entry,
       vme_object_or_delta);
const unsigned long layout_vm_map_entry_vme_alias =
    offsetof(struct vm_map_entry, vme_object_value) + sizeof(vm_offset_t);
LAYOUT(vm_object_size, struct vm_object, vo_un1.vou_size);
LAYOUT(vm_object_ref_count, struct vm_object, ref_count);
LAYOUT(vm_named_entry_backing_copy, struct vm_named_entry, backing.copy);
LAYOUT(vm_named_entry_size, struct vm_named_entry, size);
