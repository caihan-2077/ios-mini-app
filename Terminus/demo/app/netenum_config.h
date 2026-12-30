// NetEnum: read-only kernel connection enumerator built on Terminus KRW.
//
// All addresses below are unslid __DATA virtual addresses derived statically
// from the exact kernelcache for iPhone16,2 / iOS 27.0.1 (24A446):
//
//   tcbinfo     = 0xfffffff00b3604c0  (tcp_init,  reference at fileoff 0x3ba7b38)
//   udbinfo     = 0xfffffff00b3605a0  (udp_init,  reference at fileoff 0x3bc8124)
//   inpcb_head  = 0xfffffff00b2de720  (in_pcbinfo_attach, fileoff 0x3b65064)
//
// Runtime addresses are unslid + krw_info().kernelSlide.  Every derived field
// offset is verified at runtime against live kernel objects before any scan;
// if verification fails the app fails closed instead of guessing.

#ifndef NETENUM_CONFIG_H
#define NETENUM_CONFIG_H

#include <stdint.h>

// Exact-build anchors.  krw_init already validates the exact kernelcache UUID,
// so a mismatched build cannot reach these addresses.
#define NE_TCBINFO_UNSLID   0xfffffff00b3604c0ULL
#define NE_UDBINFO_UNSLID   0xfffffff00b3605a0ULL

// struct inpcbinfo (XNU bsd/netinet/in_pcb.h)
//   ipi_entry       0x00  TAILQ_ENTRY(inpcbinfo)
//   ipi_gc          0x10
//   ipi_timer       0x18
//   ipi_gc_req      0x20  12 bytes
//   ipi_timer_req   0x2c  12 bytes
//   ipi_lock        0x38  lck_rw_t (8 bytes)
//   ipi_listhead    0x40  struct inpcbhead *
//   ipi_count       0x48  uint32_t
//   ipi_twcount     0x4c  uint32_t
//   ipi_gencnt      0x50  uint64_t
#define NE_INPCBINFO_SIZE       0xe0
#define NE_IPI_LISTHEAD_MIN     0x30
#define NE_IPI_LISTHEAD_MAX     0x70
#define NE_IPI_COUNT_OFFSET     0x48

// struct inpcb (XNU bsd/netinet/in_pcb.h), relative to inp_pcbinfo (0x34):
//   inp_hash        0x00 (LIST_ENTRY, 16)
//   reserved1/2     0x10 (8)
//   inp_fport       0x18 (2)
//   inp_lport       0x1a (2)
//   inp_list        0x1c (TAILQ_ENTRY, 16) -> tqe_next @0x1c, tqe_prev @0x24
//   inp_ppcb        0x2c
//   inp_pcbinfo     0x34
//   inp_socket      0x3c
//   inp_flags       0x6c
//   inp_vflag       0x74
//   inp_dependfaddr 0x78 (union, 16 bytes)
//   inp_dependladdr 0x88 (union, 16 bytes)
#define NE_INPCB_SCAN_BYTES     0xa0
#define NE_INP_PCBINFO_DEFAULT  0x34
#define NE_INP_LIST_REL         (-0x18)   // inp_list - inp_pcbinfo
#define NE_INP_FPORT_REL        (-0x1c)
#define NE_INP_LPORT_REL        (-0x1a)
#define NE_INP_PPCB_REL         (-0x08)
#define NE_INP_SOCKET_REL       (+0x08)
#define NE_INP_VFLAG_REL        (+0x40)
#define NE_INP_FADDR_REL        (+0x44)
#define NE_INP_LADDR_REL        (+0x54)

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

// arm64e: PAC / TBI occupy the top byte; low 48 bits are the canonical address.
#define NE_PTR_MASK             0x0000ffffffffffffULL

#endif /* NETENUM_CONFIG_H */
