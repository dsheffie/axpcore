#ifndef __SIM_STATE_HH__
#define __SIM_STATE_HH__

#include <cstdint>

/* the harness's view of the RTL : the retired integer registers and DRAM */
struct state_t {
  uint64_t pc;
  int64_t gpr[32];
  uint8_t *mem;
  uint8_t brk;
};

struct store_rec {
  uint64_t pc;
  uint64_t addr;
  uint64_t data;
  store_rec(uint64_t pc, uint64_t addr, uint64_t data) :
    pc(pc), addr(addr), data(data) {}
};

void handle_syscall(state_t *s, uint64_t tohost);

/* host call numbers, as libgloss-htif's syscall.h */
#define SYS_getcwd 17
#define SYS_fcntl 25
#define SYS_mkdirat 34
#define SYS_unlinkat 35
#define SYS_linkat 37
#define SYS_renameat 38
#define SYS_ftruncate 46
#define SYS_faccessat 48
#define SYS_chdir 49
#define SYS_open   55
#define SYS_openat 56
#define SYS_close 57
#define SYS_lseek 62
#define SYS_read 63
#define SYS_write 64
#define SYS_pread 67
#define SYS_pwrite 68
#define SYS_stat 78
#define SYS_fstatat 79
#define SYS_fstat 80
#define SYS_exit 93
#define SYS_gettimeofday 94
#define SYS_times 95
#define SYS_lstat 1039
#define SYS_getmainvars 2011

#endif
