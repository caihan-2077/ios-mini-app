// NetEnum: read-only kernel connection enumerator built on Terminus KRW.
//
// All addresses below are unslid __DATA virtual addresses derived statically
// from the exact kernelcache for iPhone16,2 / iOS 27.0.1 (24A446):
//
//   tcbinfo     = 0xfffffff00b3644c0  (tcp_init,  fileoff 0x3ba7b38)
//   udbinfo     = 0xfffffff00b3645a0  (udp_init,  fileoff 0x3bc8124)
//   tcb_listhead = 0xfffffff00b34e710 (ipi_listhead of tcbinfo, observed on device:
//                                      0xfffffff03eafe710 with slide 0x337b0000)
//
// Field offsets below were verified by disassembling this exact kernelcache
// (in_pcbinfo_attach @0xfffffff00ab6902c, tcp_init @0xfffffff00abab900,
// in_pcblookup_port @0xfffffff00ab6cfb4, inp_get_soprocinfo @0xfffffff00ab6f2b8):
//
//   struct inpcbinfo: ipi_listhead @0x48, ipi_count @0x50, sizeof = 0xe0
//   struct inpcb:     inp_list @0x20, inp_ppcb @0x30, inp_pcbinfo @0x38,
//                     inp_socket @0x40, inp_fport @0x8c, inp_lport @0x8e,
//                     inp_vflag @0xad, inp_dependfaddr @0xc4,
//                     inp_dependladdr @0xd4, inp_last_proc_name @0x3d0
//
// Runtime addresses are unslid + krw_info().kernelSlide.  Every derived field
// offset is verified at runtime against live kernel objects before any scan;
// if verification fails the app fails closed instead of guessing.

#ifndef NETENUM_CONFIG_H
#define NETENUM_CONFIG_H

#include <stdint.h>

// Exact-build anchors.  krw_init already validates the exact kernelcache UUID,
// so a mismatched build cannot reach these addresses.
#define NE_TCBINFO_UNSLID   0xfffffff00b3644c0ULL
#define NE_UDBINFO_UNSLID   0xfffffff00b3645a0ULL

// struct inpcbinfo (XNU 514.2.2), verified against tcp_init / in_pcbinfo_attach:
//   ipi_entry       0x00  TAILQ_ENTRY(inpcbinfo)
//   ipi_gc          0x10
//   ipi_timer       0x18
//   ipi_gc_req      0x20  12 bytes
//   ipi_timer_req   0x2c  12 bytes
//   ipi_lock        0x38  lck_rw_t (16 bytes)
//   ipi_listhead    0x48  struct inpcbhead *
//   ipi_count       0x50  uint32_t
//   ipi_twcount     0x54  uint32_t
//   ipi_gencnt      0x58  uint64_t
//   ipi_zone        0x68
//   ipi_hashbase    0x70 / ipi_hashbase_count 0x78 / ipi_hashmask 0x80
#define NE_INPCBINFO_SIZE       0xe0
#define NE_IPI_LISTHEAD_MIN     0x48
#define NE_IPI_LISTHEAD_MAX     0x48
#define NE_IPI_COUNT_OFFSET     0x50

// struct inpcb (XNU_KERNEL_PRIVATE, XNU 514.2.2), relative to inp_pcbinfo (0x38):
//   decl_lck_mtx_data 0x00 (16)
//   inp_hash          0x10 (LIST_ENTRY, 16)
//   inp_list          0x20 (LIST_ENTRY, 16) -> le_next @0x20, le_prev @0x28
//   inp_ppcb          0x30
//   inp_pcbinfo       0x38
//   inp_socket        0x40
//   inp_portlist      0x48 (LIST_ENTRY, 16)
//   infc_link         0x58 (RB_ENTRY, 32)
//   inp_phd           0x78
//   inp_gencnt        0x80 (plus scalar counters/state)
//   inp_fport         0x8c (2), inp_lport 0x8e (2)
//   inp_flags         0x90, inp_flags2 0x94, inp_log_flags 0x98
//   inp_flow          0x9c, inp_lifscope 0xa0, inp_fifscope 0xa4
//   inp_sndingprog_waiters 0xa8, inp_sndinprog_cnt 0xac
//   inp_vflag         0xad
//   inp_dependfaddr   0xc4 (IPv4 in_addr_4in6 @0xd0)
//   inp_dependladdr   0xd4 (IPv4 in_addr_4in6 @0xe0)
//   inp_last_proc_name 0x3d0 (17 bytes)
#define NE_INPCB_SCAN_BYTES     0xf0
#define NE_INP_PCBINFO_DEFAULT  0x38
#define NE_INP_LIST_REL         (-0x18)   // inp_list - inp_pcbinfo
#define NE_INP_FPORT_REL        (+0x54)
#define NE_INP_LPORT_REL        (+0x56)
#define NE_INP_PPCB_REL         (-0x08)
#define NE_INP_SOCKET_REL       (+0x08)
#define NE_INP_VFLAG_REL        (+0x75)
#define NE_INP_FADDR_REL        (+0x8c)
#define NE_INP_LADDR_REL        (+0x9c)
#define NE_INP_LAST_PROC_NAME_OFFSET 0x3d0
#define NE_INP_LAST_PROC_NAME_LEN    17

#define NE_INP_IPV4             0x01
#define NE_INP_IPV6             0x02

// struct tcpcb (XNU bsd/netinet/tcp_var.h)
//   t_segq          0x00 (TAILQ_HEAD, 16)
//   t_dupacks       0x10 (uint32_t)
//   t_state         0x14 (int)
#define NE_TCPCB_STATE_OFFSET   0x14

// struct proc (XNU bsd/sys/proc_internal.h)
//   p_list          0x00 (LIST_ENTRY)
//   p_proc_ro       0x18 (validated by Terminus demo_target)
//   p_pid           0x58
//   p_fd            0xd0 (embedded struct filedesc, 0x78 after p_pid)
#define NE_PFD_FROM_PID_DEFAULT 0x78

// struct filedesc (XNU bsd/sys/filedesc.h)
//   fd_nfiles       0x0c
//   fd_ofiles       0x38
#define NE_FD_NFILES_CANDIDATES {0x0c, 0x18, 0x20}
#define NE_FD_OFILES_CANDIDATES {0x38, 0x20, 0x28}

// struct fileproc  -> fp_glob  @0x10
// struct fileglob  -> fg_data  @0x38
#define NE_FP_GLOB_OFFSET       0x10
#define NE_FG_DATA_OFFSET       0x38

// Bounds to keep the read-only scan bounded and fail closed.
#define NE_MAX_PCB_PER_PROTO    2048
#define NE_MAX_PROCS            1024
#define NE_MAX_FDS_PER_PROC     256
#define NE_MAX_CONNECTIONS      4096

// iPhone16,2 / 24A446 uses 39-bit kernel logical addresses sign-extended to
// 64 bits (0xffffff8000000000..0xffffffffffffffff).  PAC/MTE bits live in
// bits 59:56 and must be stripped by sign-extending bit 38, NOT by masking to
// 48 bits: a 48-bit mask turns 0xfffffff03eafe710 into 0x0000fff03eafe710,
// which is not canonical kernel memory and fails krw_kreadbuf with -3.
// This matches SocketCanonicalPointer(raw, 39) in sources/krw/krw_socket.m.
#define NE_KERNEL_VA_BITS       39
#define NE_PTR_MASK             ((UINT64_C(1) << NE_KERNEL_VA_BITS) - 1)

#endif /* NETENUM_CONFIG_H */
