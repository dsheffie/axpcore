/* standalone driver for the alpha ISS : loads a static alpha ELF and
 * runs it to completion.  diff-test against qemu-alpha with the same
 * binary. */
#include "alpha_interp.hh"
#include "es40_board.hh"
#include "fast_iss.hh"
#include "inst_record.hh"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <elf.h>
#include <string>
#include <iostream>
#include <unordered_map>
#include <boost/program_options.hpp>

#ifndef EM_ALPHA_UNOFFICIAL
#define EM_ALPHA_UNOFFICIAL 0x9026
#endif

/* alpha static images link at 0x120000000 - keep the default layout
 * (qemu parity) and back it with an 8GB sparse anonymous mapping */
static const uint64_t MEM_SZ = 8UL << 30;
static const uint64_t STACK_TOP = 0x140000000UL;

/* OSF kseg : kernel virtual - PAGE_OFFSET = physical */
static const uint64_t PAGE_OFFSET = 0xfffffc0000000000UL;
static const uint64_t HWRPB_PA   = 0x10000000UL;   /* INIT_HWRPB */
static const uint64_t INITRD_PA  = 0x08000000UL;   /* 128MB : below hwrpb */

/* system-mode boot : load a kernel ELF into its kseg-mapped physical
 * pages, build a minimal HWRPB the kernel can parse, and start at the
 * entry point.  PAL is serviced in C (see handle_pal_call).  drives
 * the die-on-unimplemented scoping loop. */
static bool boot_kernel(alpha_state_t *s, const char *kfn, const char *ifn) {
  int fd = open(kfn, O_RDONLY);
  if(fd < 0) {
    fprintf(stderr, "alpha_iss: cannot open kernel %s\n", kfn);
    return false;
  }
  struct stat st;
  fstat(fd, &st);
  char *buf = static_cast<char*>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
  close(fd);
  const Elf64_Ehdr *eh = reinterpret_cast<const Elf64_Ehdr*>(buf);
  const Elf64_Phdr *ph = reinterpret_cast<const Elf64_Phdr*>(buf + eh->e_phoff);
  for(int i = 0; i < eh->e_phnum; i++) {
    if(ph[i].p_type != PT_LOAD) {
      continue;
    }
    uint64_t pa = ph[i].p_vaddr - PAGE_OFFSET;   /* kseg -> physical */
    memcpy(s->mem + pa, buf + ph[i].p_offset, ph[i].p_filesz);
  }
  s->pc = eh->e_entry;   /* kseg virtual entry */
  munmap(buf, st.st_size);

  uint64_t initrd_start = 0, initrd_size = 0;
  if(ifn) {
    int ifd = open(ifn, O_RDONLY);
    if(ifd < 0) {
      fprintf(stderr, "alpha_iss: cannot open initrd %s\n", ifn);
      return false;
    }
    struct stat is;
    fstat(ifd, &is);
    char *ib = static_cast<char*>(mmap(nullptr, is.st_size, PROT_READ, MAP_PRIVATE, ifd, 0));
    close(ifd);
    memcpy(s->mem + INITRD_PA, ib, is.st_size);
    munmap(ib, is.st_size);
    initrd_start = PAGE_OFFSET + INITRD_PA;   /* kseg va */
    initrd_size = is.st_size;
  }

  /* build the HWRPB at physical HWRPB_PA.  layout : HWRPB(320) then a
   * per-cpu slot then the memory descriptor table. */
  uint64_t H = HWRPB_PA;
  auto q = [&](uint64_t off, uint64_t v) { s->phys_store64(H + off, v); };
  memset(s->mem + H, 0, 0x400);
  q(0, HWRPB_PA);                        /* phys_addr */
  memcpy(s->mem + H + 8, "HWRPB\0\0", 8);/* id */
  q(16, 5);                             /* revision */
  q(24, 320);                           /* size */
  q(32, 0);                            /* cpuid */
  q(40, 8192);                         /* pagesize */
  q(48, 40);                           /* pa_bits */
  q(56, 255);                          /* max_asn */
  q(80, 13);                           /* sys_type = ST_DEC_2100_A50 (Avanti) */
  q(88, 0);                            /* sys_variation */
  q(96, 0);                            /* sys_revision */
  q(104, 1024UL * 4096);               /* intr_freq (HZ<<12) */
  q(112, 500000000UL);                 /* cycle_freq (500MHz) */
  q(120, 0xfffffffe00000000UL);        /* vptb */
  q(144, 1);                           /* nr_processors */
  q(152, 128);                         /* processor_size */
  q(160, 320);                         /* processor_offset */
  uint64_t mddt_off = 320 + 128;       /* after the per-cpu slot */
  q(200, mddt_off);                    /* mddt_offset */

  /* per-cpu slot at H+320 : mark the CPU present + EV6 type */
  s->phys_store64(H + 320 + 0, 1);     /* per_cpu.type ? placeholder */

  /* memory descriptor table : cluster 0 low reserved, cluster 1 free */
  uint64_t M = H + mddt_off;
  auto mq = [&](uint64_t off, uint64_t v) { s->phys_store64(M + off, v); };
  mq(0, 0);                            /* chksum */
  mq(8, 0);                            /* optional_pa */
  mq(16, 2);                           /* numclusters */
  uint64_t c0 = M + 24, c1 = c0 + 56;
  /* cluster 0 : pfn 0..15 reserved (console/PAL) */
  s->phys_store64(c0 + 0, 0);          /* start_pfn */
  s->phys_store64(c0 + 8, 512);        /* numpages : cover hwrpb region */
  s->phys_store64(c0 + 48, 1);         /* usage = reserved */
  /* cluster 1 : the rest free (up to 128MB) */
  s->phys_store64(c1 + 0, 512);        /* start_pfn */
  s->phys_store64(c1 + 8, 16384 - 512);/* numpages */
  s->phys_store64(c1 + 48, 0);         /* usage = free */

  /* HWRPB checksum : sum of the 36 quadwords preceding chksum(288) */
  uint64_t sum = 0;
  for(int i = 0; i < 36; i++) {
    sum += s->phys_load64(H + 8 * i);
  }
  q(288, sum);

  /* pass initrd via the standard alpha convention : the kernel reads
   * it from the command line / a bootp block.  for now stash in known
   * globals the kernel picks up (INITRD start/size fields are set by
   * the console into the HWRPB's optional area / bootp).  TODO refine
   * once we see how this kernel wants it. */
  (void)initrd_start;
  (void)initrd_size;

  s->system_mode = true;
  s->palmode = false;
  s->pic_ps = 0;   /* PAL-in-C : kernel mode, IPL 0 */
  return true;
}

/* find __log_buf's physical address by scanning the kernel ELF symtab
 * (so the printk dump is automatic) */
static uint64_t find_logbuf_pa(const char *kfn) {
  int fd = open(kfn, O_RDONLY);
  if(fd < 0) {
    return 0;
  }
  struct stat st;
  fstat(fd, &st);
  char *buf = static_cast<char*>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
  close(fd);
  const Elf64_Ehdr *eh = reinterpret_cast<const Elf64_Ehdr*>(buf);
  const Elf64_Shdr *sh = reinterpret_cast<const Elf64_Shdr*>(buf + eh->e_shoff);
  uint64_t va = 0;
  for(int i = 0; i < eh->e_shnum && !va; i++) {
    if(sh[i].sh_type != SHT_SYMTAB) {
      continue;
    }
    const char *strtab = buf + sh[sh[i].sh_link].sh_offset;
    const Elf64_Sym *sym = reinterpret_cast<const Elf64_Sym*>(buf + sh[i].sh_offset);
    for(uint32_t j = 0; j < sh[i].sh_size / sizeof(Elf64_Sym); j++) {
      if(strcmp(strtab + sym[j].st_name, "__log_buf") == 0) {
	va = sym[j].st_value;
	break;
      }
    }
  }
  munmap(buf, st.st_size);
  return va ? va - PAGE_OFFSET : 0;
}

static bool load_alpha_elf(const char *fn, alpha_state_t *s) {
  int fd = open(fn, O_RDONLY);
  if(fd < 0) {
    fprintf(stderr, "alpha_iss: cannot open %s\n", fn);
    return false;
  }
  struct stat st;
  fstat(fd, &st);
  uint8_t *buf = static_cast<uint8_t*>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
  close(fd);
  const Elf64_Ehdr *eh = reinterpret_cast<const Elf64_Ehdr*>(buf);
  if(memcmp(eh->e_ident, ELFMAG, SELFMAG) != 0 ||
     eh->e_ident[EI_CLASS] != ELFCLASS64 ||
     eh->e_ident[EI_DATA] != ELFDATA2LSB) {
    fprintf(stderr, "alpha_iss: %s is not a little-endian ELF64\n", fn);
    return false;
  }
  if(eh->e_machine != EM_ALPHA_UNOFFICIAL && eh->e_machine != EM_FAKE_ALPHA) {
    fprintf(stderr, "alpha_iss: %s is not an alpha binary (e_machine %x)\n",
	    fn, eh->e_machine);
    return false;
  }
  const Elf64_Phdr *ph = reinterpret_cast<const Elf64_Phdr*>(buf + eh->e_phoff);
  uint64_t max_end = 0;
  for(int i = 0; i < eh->e_phnum; i++) {
    if(ph[i].p_type != PT_LOAD) {
      continue;
    }
    if(ph[i].p_vaddr + ph[i].p_memsz > MEM_SZ) {
      fprintf(stderr, "alpha_iss: segment at %lx beyond memory image\n",
	      static_cast<uint64_t>(ph[i].p_vaddr));
      return false;
    }
    memcpy(s->mem + ph[i].p_vaddr, buf + ph[i].p_offset, ph[i].p_filesz);
    /* memsz > filesz tail is bss - mem starts zeroed */
    if(ph[i].p_vaddr + ph[i].p_memsz > max_end) {
      max_end = ph[i].p_vaddr + ph[i].p_memsz;
    }
  }
  s->pc = eh->e_entry;
  s->brk_addr = (max_end + 8191UL) & ~8191UL;

  /* htif symbols for call_pal 0xb0 binaries */
  const Elf64_Shdr *sh = reinterpret_cast<const Elf64_Shdr*>(buf + eh->e_shoff);
  int32_t strtabidx = 0, symtabidx = 0;
  for(int32_t i = 0; i < eh->e_shnum; i++) {
    if(sh[i].sh_type == SHT_SYMTAB) {
      symtabidx = i;
      strtabidx = sh[i].sh_link;
    }
  }
  if(strtabidx && symtabidx) {
    const char *strtab = reinterpret_cast<const char*>(buf + sh[strtabidx].sh_offset);
    const Elf64_Sym *sym = reinterpret_cast<const Elf64_Sym*>(buf + sh[symtabidx].sh_offset);
    for(uint32_t i = 0; i < (sh[symtabidx].sh_size / sizeof(Elf64_Sym)); i++) {
      if(strcmp(strtab + sym[i].st_name, "tohost") == 0) {
	s->tohost_addr = sym[i].st_value;
      }
      if(strcmp(strtab + sym[i].st_name, "fromhost") == 0) {
	s->fromhost_addr = sym[i].st_value;
      }
    }
  }
  munmap(buf, st.st_size);
  return true;
}

/* load a PAL ELF : copy its PT_LOAD segments into the flat image and
 * set PAL_BASE to the lowest loaded vaddr (offset 0 of the PAL image
 * is the entry-point table).  the PAL image is linked at a fixed
 * physical base below the user text. */
static bool load_pal_image(const char *fn, alpha_state_t *s) {
  int fd = open(fn, O_RDONLY);
  if(fd < 0) {
    fprintf(stderr, "alpha_iss: cannot open pal image %s\n", fn);
    return false;
  }
  struct stat st;
  fstat(fd, &st);
  char *buf = static_cast<char*>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
  close(fd);
  const Elf64_Ehdr *eh = reinterpret_cast<const Elf64_Ehdr*>(buf);
  const Elf64_Phdr *ph = reinterpret_cast<const Elf64_Phdr*>(buf + eh->e_phoff);
  for(int i = 0; i < eh->e_phnum; i++) {
    if(ph[i].p_type != PT_LOAD) {
      continue;
    }
    memcpy(s->mem + ph[i].p_vaddr, buf + ph[i].p_offset, ph[i].p_filesz);
  }
  /* PAL_BASE = the PAL image entry point (the PT_LOAD vaddr can be 0
   * since it covers the ELF headers).  21264 PAL_BASE holds [43:15]
   * only, so the image must be 32 KB aligned. */
  if(eh->e_entry & ~EV6_PAL_BASE_MASK) {
    fprintf(stderr, "alpha_iss: pal image entry %lx is not 32KB aligned (PAL_BASE[43:15])\n",
	    static_cast<uint64_t>(eh->e_entry));
    munmap(buf, st.st_size);
    return false;
  }
  s->ipr[EV6_PAL_BASE] = eh->e_entry;
  /* the loader stands in for the firmware's reset PAL, which runs
   * with PALshadow on (HRM 6.6 : CALL_PAL needs it for the R23 link) */
  s->ipr[EV6_I_CTL] = EV6_I_CTL_SDE1;
  munmap(buf, st.st_size);
  s->pal_loaded = true;
  return true;
}

/* ---------------------------------------------------------------
 * ES40 SRM boot (PALCODE.md phase 1).  ES40-Emu is the golden
 * reference : the reset state below is the one its LoadROM leaves
 * (Ev68Reset.cpp + System_es40.cpp), standing in for the SROM.
 * ------------------------------------------------------------- */

static const uint64_t SRM_LOAD_PA = ES40_SRM_LOAD_PA;

static bool boot_srm(alpha_state_t *s, const char *fn, uint32_t mem_bits) {
  if(!es40_load_srm_rom(s->mem, fn)) {
    return false;
  }
  s->board_mode = true;
  s->pal_loaded = true;
  s->ram_size = 1UL << mem_bits;
  /* reset state (ES40-Emu Ev68Reset::initialize) */
  s->palmode = true;
  s->pc = SRM_LOAD_PA;
  s->ipr[EV6_PAL_BASE] = SRM_LOAD_PA;
  s->ipr[EV6_I_CTL] = 0x502086;    /* IC_EN, SDE1, SL_XMIT, ST_WAIT_64K, TB_MB_EN */
  s->ipr[EV6_M_CTL] = 1UL << 4;    /* SMC = 1 */
  s->ipr[EV6_PCTX] = 1UL << 2;     /* FPE */
  s->shadow_active = true;         /* palmode && SDE1; both r22s = cpu 0 */
  /* the state is zeroed with memset, so size the TBs here (21264 : 128) */
  for(ev6_tb_t *t : {&s->itb, &s->dtb[0], &s->dtb[1]}) {
    t->N = ev6_tb_t::N_HW;
  }
  /* the SROM's data mapping : VA 0 -> PA 0, GH 3 (4 MB), all modes RW */
  s->dtb[0].fill(0, 0xff61, 0, false);
  s->dtb[1].fill(0, 0xff61, 0, false);
  return true;
}


/* lockstep against ES40-Emu (es40-trace) : one record per fetched
 * instruction, pc | palmode, the instruction, and a hash of the 31
 * visible integer registers before it executes.  aux = the previous
 * instruction's Ra as left by it (the rpcc value, since ES40-Emu's
 * cycle counter is wall-clock). */
struct golden_rec_t {
  uint64_t pc;
  uint32_t ins;
  uint32_t pad;
  uint64_t hash;
  uint64_t aux;
};
static_assert(sizeof(golden_rec_t) == 32, "golden_rec_t is the es40-trace record");

static FILE *g_golden = nullptr;
static es40_board_t *g_board = nullptr;

/* standalone : the board's own clocked events between instructions */
/* debug (2026-12-03) : the last PC_RING pcs before s->pc reaches
 * --pc-ring-stop, dumped once to stderr; the run continues */
static const int PC_RING = 4096;
static uint64_t g_pc_ring[PC_RING];
static uint64_t g_pc_ring_n = 0;
static uint64_t g_pc_ring_stop = 0;
static void board_pre_hook(alpha_state_t *s) {
  g_board->board_tick();
  if(g_pc_ring_stop) {
    /* debug : AXP_PC_STOP_MIN_ICNT=<n> ignores hits before that icnt */
    static const uint64_t g_stop_min = getenv("AXP_PC_STOP_MIN_ICNT") ? strtoull(getenv("AXP_PC_STOP_MIN_ICNT"), nullptr, 0) : 0;
    if((s->pc == g_pc_ring_stop) && (s->icnt >= g_stop_min)) {
      fprintf(stderr, "alpha_iss: pc %lx reached at icnt %lu, last %d pcs (oldest first, P = palmode):\n",
	      s->pc, s->icnt, PC_RING);
      for(int i = 0; i < PC_RING; i++) {
	uint64_t v = g_pc_ring[(g_pc_ring_n + i) % PC_RING];
	fprintf(stderr, "pcring %016lx%s\n", v & ~1UL, (v & 1) ? " P" : "");
      }
      /* debug : AXP_RAM_DUMP=<file> also writes guest RAM there, and exits */
      static const char *const g_ram_dump = getenv("AXP_RAM_DUMP");
      if(g_ram_dump != nullptr) {
	FILE *f = fopen(g_ram_dump, "wb");
	if(f != nullptr) {
	  fwrite(s->mem, 1, s->ram_size, f);
	  fclose(f);
	  fprintf(stderr, "alpha_iss: guest RAM written to %s\n", g_ram_dump);
	}
	exit(0);
      }
      g_pc_ring_stop = 0;
    }
    g_pc_ring[g_pc_ring_n++ % PC_RING] = s->pc | (s->palmode ? 1 : 0);
  }
}
static golden_rec_t g_cur;
static golden_rec_t g_q[64];   /* look-ahead : events + the next instruction record */
static int g_qn = 0;
static bool g_eof = false;
static uint64_t g_matched = 0;
static uint64_t g_events = 0;
static uint64_t g_hist[16];
static uint32_t g_hist_ins[16];
/* TB-miss excursion state (see golden_fetch_hook) */
static bool g_iss_excursion = false;
static uint64_t g_excursion_pc = 0;
static uint64_t g_excursion_len = 0;
static bool g_excursion_replay = false;   /* resume re-executes an already-matched insn */
static uint64_t g_excursions_iss = 0, g_excursions_golden = 0;
static const uint64_t EXCURSION_LIMIT = 20000;

static const uint64_t GOLDEN_EVENT = ~0UL;
enum { GOLDEN_EV_TICK = 1, GOLDEN_EV_EIR = 2 };

static uint64_t gpr_hash(const alpha_state_t *s) {
  uint64_t h = 0;
  for(int i = 0; i < 31; i++) {
    h = h * 0x100000001b3UL + static_cast<uint64_t>(s->gpr[i]);
  }
  return h;
}

/* make sure g_q holds at least n records (fewer at end of trace) */
static void golden_fill(int n) {
  while((g_qn < n) && !g_eof) {
    if(fread(&g_q[g_qn], sizeof(golden_rec_t), 1, g_golden) == 1) {
      g_qn++;
    }
    else {
      g_eof = true;
    }
  }
}

static golden_rec_t golden_pop() {
  golden_rec_t r = g_q[0];
  for(int i = 1; i < g_qn; i++) {
    g_q[i - 1] = g_q[i];
  }
  g_qn--;
  return r;
}

[[noreturn]] static void golden_fail(alpha_state_t *s, uint32_t ins, const char *why) {
  fprintf(stderr, "\nalpha_iss[golden]: MISMATCH (%s) after %lu matched records (%lu events, TB-miss excursions iss %lu golden %lu), icnt %lu\n",
	  why, g_matched, g_events, g_excursions_iss, g_excursions_golden, s->icnt);
  fprintf(stderr, "  iss    pc %lx ins %08x hash %016lx\n",
	  s->pc | (s->palmode ? 1 : 0), ins, gpr_hash(s));
  fprintf(stderr, "  golden pc %lx ins %08x hash %016lx aux %lx\n",
	  g_cur.pc, g_cur.ins, g_cur.hash, g_cur.aux);
  {
    /* the same hash with the other bank (shadow <-> normal) visible */
    alpha_state_t *t = new alpha_state_t(*s);
    for(int i = 0; i < 8; i++) {
      t->gpr[k_ev6_shadow_gpr[i]] = s->shadow[i];
    }
    fprintf(stderr, "  iss hash with the other r4-7/r20-23 bank : %016lx\n", gpr_hash(t));
    delete t;
  }
  fprintf(stderr, "  recent (pc ins) :");
  for(int i = 15; i >= 0; i--) {
    fprintf(stderr, "%s%lx %08x", ((i & 3) == 3) ? "\n   " : "  ",
	    g_hist[(g_matched - 1 - i) & 15], g_hist_ins[(g_matched - 1 - i) & 15]);
  }
  fprintf(stderr, "\n  iss gprs :\n");
  for(int i = 0; i < 32; i++) {
    fprintf(stderr, "   r%-2d %016lx%s", i, s->gpr[i], ((i & 3) == 3) ? "\n" : "");
  }
  exit(4);
}

/* boundary : apply the events ES40-Emu saw before this instruction
 * (they precede its record), so the interrupt check agrees */
static void golden_pre_hook(alpha_state_t *s) {
  for(;;) {
    golden_fill(1);
    if((g_qn == 0) || (g_q[0].pc != GOLDEN_EVENT)) {
      return;
    }
    golden_rec_t e = golden_pop();
    g_events++;
    switch(e.ins)
      {
      case GOLDEN_EV_TICK:
	g_board->interval_timer_tick();
	break;
      case GOLDEN_EV_EIR:
	s->eir = e.aux & 0x3f;
	break;
      default:
	fprintf(stderr, "alpha_iss[golden]: unknown event %u\n", e.ins);
	exit(4);
      }
  }
}

/* TB-miss excursions.  the 21264's TBs are 128 entries round-robin, ES40-Emu's
 * 1024 with replace-on-match, so either side can take a miss the other does
 * not.  the PAL fill flow leaves no visible state (shadow registers, PAL
 * scratch, TB), so comparison skips it : until the ISS's hw_ret reaches the
 * faulting pc again, or the golden's records do. */

void tb_dump(uint64_t va);

static bool is_tb_miss_vector(const alpha_state_t *s, uint64_t pc_pal) {
  uint64_t base = (s->ipr[EV6_PAL_BASE] & EV6_PAL_BASE_MASK) | 1;
  return (pc_pal == (base | PAL_DTBM_SINGLE)) || (pc_pal == (base | PAL_ITB_MISS)) ||
    (pc_pal == (base | PAL_DTBM_DOUBLE_3)) || (pc_pal == (base | PAL_DTBM_DOUBLE_4));
}

static void golden_fetch_hook(alpha_state_t *s, uint32_t ins) {
  uint64_t mypc = s->pc | (s->palmode ? 1 : 0);
  if(g_iss_excursion) {
    if(mypc != g_excursion_pc) {
      if(++g_excursion_len > EXCURSION_LIMIT) {
	golden_fail(s, ins, "ISS TB-miss excursion never returned");
      }
      return;
    }
    g_iss_excursion = false;
    if(g_excursion_replay) {
      /* a D-stream miss : the faulting instruction was matched when it was
       * first fetched, and the golden executed it once.  its golden result
       * is still the next instruction record's aux */
      golden_fill(64);
      for(int i = 0; i < g_qn; i++) {
	if(g_q[i].pc != GOLDEN_EVENT) {
	  s->trace_result = g_q[i].aux;
	  break;
	}
      }
      return;
    }
  }
  golden_fill(1);
  if((g_qn > 0) && (g_q[0].pc != GOLDEN_EVENT) && (g_q[0].pc != mypc)) {
    if(is_tb_miss_vector(s, mypc) && !is_tb_miss_vector(s, g_q[0].pc)) {
      /* ours : wait for the return to EXC_ADDR */
      g_iss_excursion = true;
      g_excursion_pc = s->ipr[EV6_EXC_ADDR];
      /* ITB_MISS faults before the fetch hook; the D-stream vectors after it */
      g_excursion_replay = mypc != ((s->ipr[EV6_PAL_BASE] & EV6_PAL_BASE_MASK) | PAL_ITB_MISS | 1);
      g_excursion_len = 0;
      g_excursions_iss++;
      fprintf(stderr, "alpha_iss[golden]: ISS TB-miss excursion %lu : vector %lx, EXC_ADDR %lx, VA %lx, MM_STAT %lx, golden next pc %lx, icnt %lu\n",
	      g_excursions_iss, mypc, s->ipr[EV6_EXC_ADDR], s->ipr[EV6_VA], s->ipr[EV6_MM_STAT], g_q[0].pc, s->icnt);
      tb_dump(s->ipr[EV6_VA]);
      for(int i = 0; i < s->dtb[0].N; i++) {
	const ev6_tbe_t &x = s->dtb[0].e[i];
	if(x.tag == ev6_tb_t::vpn(s->ipr[EV6_VA])) {
	  fprintf(stderr, "  dtb[%d] valid %d asm %d asn %u gh %u re %x we %x fo %x (cur asn %lu)\n", i, x.valid, x.asm_, x.asn,
		  x.gh, x.re, x.we, x.fo, (s->ipr[EV6_DTB_ASN0] >> 56) & 0xff);
	}
      }
      return;
    }
    if(is_tb_miss_vector(s, g_q[0].pc)) {
      /* the golden's : drop its records until it is back at our pc */
      uint64_t n = 0;
      for(;;) {
	golden_fill(1);
	if(g_qn == 0) {
	  break;
	}
	if(g_q[0].pc == GOLDEN_EVENT) {
	  golden_pre_hook(s);
	  continue;
	}
	if(g_q[0].pc == mypc) {
	  break;
	}
	golden_pop();
	if(++n > EXCURSION_LIMIT) {
	  golden_fail(s, ins, "golden TB-miss excursion never returned");
	}
      }
      g_excursions_golden++;
    }
  }
  golden_fill(1);
  if(g_qn == 0) {
    fprintf(stderr, "alpha_iss[golden]: trace ended after %lu matched records\n", g_matched);
    exit(5);
  }
  if(g_q[0].pc == GOLDEN_EVENT) {
    golden_fail(s, ins, "golden event inside an instruction");
  }
  g_cur = golden_pop();
  /* rpcc gets the golden value : the next instruction record's aux is
   * this instruction's Ra as it left it */
  s->trace_result = 0;
  golden_fill(64);
  for(int i = 0; i < g_qn; i++) {
    if(g_q[i].pc != GOLDEN_EVENT) {
      s->trace_result = g_q[i].aux;
      break;
    }
  }
  uint64_t pc = s->pc | (s->palmode ? 1 : 0);
  if(g_cur.pc != pc) {
    golden_fail(s, ins, "pc");
  }
  if(g_cur.ins != ins) {
    golden_fail(s, ins, "instruction");
  }
  if(g_cur.hash != gpr_hash(s)) {
    golden_fail(s, ins, "registers");
  }
  g_hist[g_matched & 15] = pc;
  g_hist_ins[g_matched & 15] = ins;
  g_matched++;
}

/* ---------------------------------------------------------------
 * alpha-analyzer inputs (the interp_mips formats, see
 * ~/code/interp_mips main.cc --retiretrace / --mempcs / --memout) :
 *   --retiretrace : boost binary retire_trace, one inst_record {pc =
 *     physical, vpc = virtual, inst} per RETIRED instruction (a trapping
 *     one is not : it re-executes after PAL), PAL code included; tip[pa]
 *     counts executions (the ISS has no timing : one "cycle" per insn).
 *   --mempcs/--memout : per load/store/hint vpc of interest, the address
 *     range touched, the first inter-instance stride and how many deltas
 *     broke it.  ea from the registers BEFORE the op runs.
 * both start at icnt --rt-start; --rt-count caps the records (the run
 * stops there).  with --fast the run gets to --rt-start on the fast loop
 * and switches to the reference loop (which has the hooks) for the window.
 * ------------------------------------------------------------- */
struct mem_stat_t {
  uint64_t count = 0, lo = ~0UL, hi = 0, last = 0, breaks = 0;
  int64_t stride = 0;
  uint32_t bytes = 0;
};
static retire_trace *g_rt = nullptr;
static std::unordered_map<uint64_t, mem_stat_t> *g_mem_stats = nullptr;
static uint64_t g_rt_start = 0, g_rt_count = ~0UL;
/* the executing instruction, stashed by the exec hook until it retires */
static struct {
  bool live;
  uint64_t pa, vpc, ea;
  uint32_t ins;
  mem_stat_t *ms;
} g_pend;

/* alpha-analyzer alpha.hh isMemOp / memBytes / memDisp / memAlignMask, kept
 * in step by hand (separate repos) : loads, stores, hw_ld/hw_st and the
 * misc-format hints FETCH/FETCH_M/ECB/WH64/WH64EN */
static bool trace_mem_op(uint32_t ins, uint64_t rbv, uint64_t *ea, uint32_t *bytes) {
  uint32_t op = ins >> 26;
  int64_t disp = static_cast<int16_t>(ins & 0xffff);
  uint64_t mask = ~0UL;
  switch(op)
    {
    case 0x0a: case 0x0e: *bytes = 1; break;
    case 0x0c: case 0x0d: *bytes = 2; break;
    case 0x20: case 0x22: case 0x24: case 0x26:
    case 0x28: case 0x2a: case 0x2c: case 0x2e: *bytes = 4; break;
    case 0x0b: case 0x0f: *bytes = 8; mask = ~7UL; break;
    case 0x21: case 0x23: case 0x25: case 0x27:
    case 0x29: case 0x2b: case 0x2d: case 0x2f: *bytes = 8; break;
    case 0x1b: case 0x1f:
      *bytes = ((ins >> 12) & 1) ? 8 : 4;
      mask = ~static_cast<uint64_t>(*bytes - 1);
      disp = static_cast<int32_t>(ins << 20) >> 20;
      break;
    case 0x18:
      switch(ins & 0xffff)
	{
	case 0x8000: case 0xa000: case 0xe800: *bytes = 0; break;
	case 0xf800: case 0xfc00: *bytes = 64; mask = ~63UL; break;
	default: return false;
	}
      disp = 0;
      break;
    default:
      return false;
    }
  *ea = (rbv + disp) & mask;
  return true;
}

static void trace_exec_hook(alpha_state_t *s, uint64_t pc, uint32_t ins) {
  g_pend.live = s->icnt >= g_rt_start;
  if(!g_pend.live) {
    return;
  }
  g_pend.vpc = pc;
  g_pend.ins = ins;
  g_pend.pa = alpha_trace_ipa(s, pc);
  g_pend.ms = nullptr;
  if(g_mem_stats) {
    auto it = g_mem_stats->find(pc);
    uint32_t bytes = 0;
    if((it != g_mem_stats->end()) && trace_mem_op(ins, s->gpr[(ins >> 16) & 31], &g_pend.ea, &bytes)) {
      g_pend.ms = &it->second;
      g_pend.ms->bytes = bytes;
    }
  }
}

static void trace_retire_hook(alpha_state_t *s) {
  if(!g_pend.live) {
    return;
  }
  g_pend.live = false;
  if(mem_stat_t *m = g_pend.ms) {
    uint64_t ea = g_pend.ea;
    if(m->count == 1) {
      m->stride = static_cast<int64_t>(ea - m->last);
    }
    else if((m->count > 1) && (static_cast<int64_t>(ea - m->last) != m->stride)) {
      m->breaks++;
    }
    m->lo = std::min(m->lo, ea);
    m->hi = std::max(m->hi, ea + (m->bytes ? m->bytes - 1 : 0));
    m->last = ea;
    m->count++;
  }
  if(g_rt) {
    g_rt->records.emplace_back(g_pend.pa, g_pend.vpc, g_pend.ins);
    g_rt->tip[static_cast<int64_t>(g_pend.pa)] += 1.0;
    if(g_rt->records.size() >= g_rt_count) {
      s->maxicnt = s->icnt;   /* execAlpha's icnt++ ends runAlpha's loop */
    }
  }
}

int main(int argc, char *argv[]) {
  namespace po = boost::program_options;
  std::string binary, palimage, kernel, initrd, srm, golden;
  uint32_t mem_bits = 28;
  bool es40_tb = false;
  int tb_entries = 0;
  bool es40_prefetch = false;
  bool es40_fpcr = false;
  bool es40_shadow = false;
  bool es40_bmide = false;
  std::string flash_img, toy_img, dpr_img, disk0, dka0, console_in, console_prompt, vga_rom, vga_snap;
  int com2_port = 0;
  int vnc_port = 0;
  std::string vnc_password;
  bool fb_on = false;
  std::string fb_snap;
  std::vector<std::string> console_then;
  uint64_t maxicnt = ~0UL;
  bool dump_icnt = false;
  bool fast = false;
  uint64_t state_hash_every = 0;
  std::string retire_name, mempcs_name, memout_name;
  double rt_start_d = 0, rt_count_d = 0;
  try {
    po::options_description desc("options");
    desc.add_options()
      ("help", "print help")
      ("file,f", po::value<std::string>(&binary), "alpha binary")
      ("kernel,k", po::value<std::string>(&kernel), "kernel vmlinux (ELF) : system-mode boot")
      ("initrd,r", po::value<std::string>(&initrd), "initramfs image for system-mode boot")
      ("palcode,p", po::value<std::string>(&palimage), "PAL image (ELF) : enables real PAL dispatch")
      ("srm", po::value<std::string>(&srm), "ES40 SRM ROM (cl67srmrom.exe) : board-mode boot")
      ("membits", po::value<uint32_t>(&mem_bits)->default_value(28), "board RAM = 2^membits bytes")
      ("golden", po::value<std::string>(&golden), "ES40-Emu golden trace (file or fifo) to lockstep against")
      ("console-input", po::value<std::string>(&console_in), "typed into COM1 at the first P00>>> prompt (\\r appended)")
      ("console-prompt", po::value<std::string>(&console_prompt), "COM1 output that triggers --console-input (default P00>>>)")
      ("pc-ring-stop", po::value<std::string>(), "debug : dump the last 4096 pcs once the pc reaches this (hex) address")
      ("console-then", po::value<std::vector<std::string>>(&console_then), "PROMPT|INPUT : once the previous input is typed, type INPUT (\\r appended) when COM1 next prints PROMPT; repeatable, in order")
      ("dqa0", po::value<std::string>(&disk0), "disk image for the primary IDE master (writes stay in memory; the file is never modified)")
      ("vga", po::value<std::string>(&vga_rom), "S3 Trio64 at pci0.2 with this BIOS ROM (86c764x1.bin)")
      ("vga-snap", po::value<std::string>(&vga_snap), "write the VGA screen to <base>.txt / <base>.ppm as it changes")
      ("dka0", po::value<std::string>(&dka0), "disk image for SCSI ID 0 on the 53C810 at pci0.3 (writes stay in memory; the file is never modified)")
      ("com2-tcp", po::value<int>(&com2_port), "COM2 on this TCP port (a kernel debugger : NT /DEBUGPORT=COM2)")
      ("vnc", po::value<int>(&vnc_port), "the axfb screen + keyboard + mouse over VNC on this TCP port (5900 = :0)")
      ("vnc-password", po::value<std::string>(&vnc_password), "VNC Authentication with this password (8 characters at most; macOS Screen Sharing needs one)")
      ("fb", po::bool_switch(&fb_on), "axfb (our dumb PCI framebuffer) at pci0.4")
      ("fb-snap", po::value<std::string>(&fb_snap), "write the axfb picture to <base>.ppm as it changes")
      ("flash", po::value<std::string>(&flash_img), "ES40 boot flash image (2MB raw) : SRM environment")
      ("toy", po::value<std::string>(&toy_img), "ES40 CMOS image (256 bytes)")
      ("dpr", po::value<std::string>(&dpr_img), "ES40 DPR image (ES40-Emu dpr.rom)")
      ("es40-prefetch", po::bool_switch(&es40_prefetch), "loads to R31/F31 as ES40-Emu models them (no translation, no fault) instead of the 21264's faulting prefetch (HRM 2.6) : keeps lockstep")
      ("es40-bmide", po::bool_switch(&es40_bmide), "BM IDE status as ES40-Emu has it (DMA capable = attached disks; interrupt bit only from DMA) instead of the datasheet's software-set bits and IDE interrupt edge : keeps lockstep")
      ("es40-shadow", po::bool_switch(&es40_shadow), "M1543C 6Fh reads the 8254/8259 shadows as 0, as ES40-Emu does, instead of the written ICW/OCW/count values (datasheet 6Eh/6Fh) : keeps lockstep")
      ("es40-fpcr", po::bool_switch(&es40_fpcr), "FP exceptions set the FPCR status bits in hardware, as ES40-Emu does, instead of leaving them to the ARITH PALcode (HRM 6.7.1) : keeps lockstep")
      ("es40-tb", po::bool_switch(&es40_tb), "TBs as ES40-Emu models them (1024 entries, replace on match, one DTB) instead of the 21264's round-robin : keeps TB misses in lockstep")
      ("tb-entries", po::value<int>(&tb_entries)->default_value(0), "ITB and DTB entries (default ev6_tb_t::N_HW, machine.vh EV6_TB_ENTRIES) : software never sees the size, so this only moves TB-miss counts")
      ("maxicnt,m", po::value<uint64_t>(&maxicnt)->default_value(~0UL), "maximum icnt")
      ("icnt,i", po::value<bool>(&dump_icnt)->default_value(false), "report icnt at exit")
      ("fast", po::bool_switch(&fast), "board mode : the fast run loop (fast_iss.cc : decoded instructions, soft TLB, board event horizon); same results as the reference loop")
      ("retiretrace", po::value<std::string>(&retire_name), "write a boost retire_trace (alpha-analyzer -i input) of the retired instructions, PAL included")
      ("rt-start", po::value<double>(&rt_start_d)->default_value(0), "--retiretrace / --memout start at this icnt (1e9 notation ok; with --fast the run gets there on the fast loop)")
      ("rt-count", po::value<double>(&rt_count_d)->default_value(1e6), "--retiretrace : stop the run after this many records (0 = no cap)")
      ("mempcs", po::value<std::string>(&mempcs_name), "load/store vpcs of interest (hex, one per line; alpha-analyzer --mempcs output)")
      ("memout", po::value<std::string>(&memout_name), "with --mempcs : per-pc address range + stride summary from --rt-start on, written at exit")
      ("state-hash-every", po::value<uint64_t>(&state_hash_every)->default_value(0), "debug : print icnt, pc and a hash of the architectural state every N insns (and a RAM hash at exit), to diff --fast against the reference");
    po::variables_map vm;
    po::store(po::parse_command_line(argc, argv, desc), vm);
    po::notify(vm);
    if(vm.count("pc-ring-stop")) {
      g_pc_ring_stop = std::stoull(vm["pc-ring-stop"].as<std::string>(), nullptr, 16);
    }
    if(vm.count("help") || (binary.empty() && kernel.empty() && srm.empty())) {
      std::cout << desc << "\n";
      return 1;
    }
  }
  catch(po::error &e) {
    std::cerr << "command-line error : " << e.what() << "\n";
    return -1;
  }

  alpha_state_t *s = new alpha_state_t;
  memset(s, 0, sizeof(*s));
  s->mem = static_cast<uint8_t*>(mmap(nullptr, MEM_SZ, PROT_READ | PROT_WRITE,
				      MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0));
  if(s->mem == MAP_FAILED) {
    fprintf(stderr, "alpha_iss: mmap failed\n");
    return -1;
  }
  s->maxicnt = maxicnt;

  if(!srm.empty()) {
    g_board = new es40_board_t(s, mem_bits);
    s->board = g_board;
    if(!boot_srm(s, srm.c_str(), mem_bits)) {
      return -1;
    }
    g_board->vnc.password = vnc_password;
    if((!flash_img.empty() && !g_board->load_flash(flash_img.c_str())) ||
       (!toy_img.empty() && !g_board->load_toy(toy_img.c_str())) ||
       (!dpr_img.empty() && !g_board->load_dpr(dpr_img.c_str())) ||
       (!disk0.empty() && !g_board->attach_disk(0, 0, disk0.c_str())) ||
       (!dka0.empty() && !g_board->attach_scsi(0, dka0.c_str())) ||
       (!vga_rom.empty() && !g_board->attach_vga(vga_rom.c_str())) ||
       ((com2_port != 0) && !g_board->com2_tcp(com2_port)) ||
       ((vnc_port != 0) && !g_board->vnc.listen_on(vnc_port))) {
      return -1;
    }
    if(fb_on) {
      g_board->attach_fb();
      g_board->fb_snap = fb_snap;
    }
    if(!flash_img.empty() && es40_load_srm_flash(s->mem, g_board->flash.mem)) {
      fprintf(stderr, "alpha_iss: console loaded from the flash SRM partition\n");
    }
    s->pre_hook = board_pre_hook;   /* golden mode replaces it */
    g_board->vga_snap = vga_snap;
    if(!console_in.empty()) {
      g_board->console_input = console_in + "\r";
    }
    if(!console_prompt.empty()) {
      g_board->console_prompt = console_prompt;
    }
    for(const std::string &t : console_then) {
      size_t bar = t.find('|');
      if(bar == std::string::npos) {
	fprintf(stderr, "alpha_iss: --console-then wants PROMPT|INPUT, got %s\n", t.c_str());
	return -1;
      }
      g_board->console_then.emplace_back(t.substr(0, bar), t.substr(bar + 1));
    }
    if(es40_tb) {
      for(ev6_tb_t *t : {&s->itb, &s->dtb[0], &s->dtb[1]}) {
	t->N = ev6_tb_t::N_MAX;
	t->replace_match = true;
      }
      s->dtb_unified = true;
    }
    if(tb_entries > 0) {
      if(tb_entries > ev6_tb_t::N_MAX) {
	fprintf(stderr, "alpha_iss: --tb-entries %d over %d\n", tb_entries, ev6_tb_t::N_MAX);
	return -1;
      }
      for(ev6_tb_t *t : {&s->itb, &s->dtb[0], &s->dtb[1]}) {
	t->N = tb_entries;
      }
    }
    s->prefetch_nop = es40_prefetch;
    s->fpcr_hw_sticky = es40_fpcr;
    g_board->ali_shadow_zero = es40_shadow;
    g_board->bm_es40 = es40_bmide;
    if(!golden.empty()) {
      g_golden = fopen(golden.c_str(), "rb");
      if(g_golden == nullptr) {
	fprintf(stderr, "alpha_iss: cannot open golden trace %s\n", golden.c_str());
	return -1;
      }
      g_board->irq_slaved = true;
      s->pre_hook = golden_pre_hook;
      s->fetch_hook = golden_fetch_hook;
      s->from_trace = true;
    }
  }
  else if(!kernel.empty()) {
    /* system-mode kernel boot */
    if(!boot_kernel(s, kernel.c_str(), initrd.empty() ? nullptr : initrd.c_str())) {
      return -1;
    }
  }
  else {
    if(!load_alpha_elf(binary.c_str(), s)) {
      return -1;
    }
    if(!palimage.empty() && !load_pal_image(palimage.c_str(), s)) {
      return -1;
    }
    s->mmap_addr = 0x200000000UL;

    /* linux process ABI : sp points at argc / argv / envp / auxv.
     * static glibc _start consumes this. */
    uint64_t sp = STACK_TOP - 4096;
    uint64_t prog_str = sp + 512;
    uint64_t rand_bytes = sp + 544;
    strcpy(reinterpret_cast<char*>(s->mem + prog_str), "alpha_bin");
    for(int i = 0; i < 16; i++) {
      s->mem[rand_bytes + i] = 0x5a ^ i;
    }
    uint64_t v[] = {
      1, prog_str, 0, /* argc, argv[0], null */
      0, /* empty envp */
      6, 8192, /* AT_PAGESZ */
      17, 100, /* AT_CLKTCK */
      11, 1000, 12, 1000, 13, 1000, 14, 1000, /* uid/euid/gid/egid */
      23, 0, /* AT_SECURE */
      16, 0, /* AT_HWCAP */
      25, rand_bytes, /* AT_RANDOM */
      0, 0 /* AT_NULL */
    };
    memcpy(s->mem + sp, v, sizeof(v));
    s->gpr[30] = sp;
  }

  retire_trace rt;
  std::unordered_map<uint64_t, mem_stat_t> mem_stats;
  if(mempcs_name.empty() != memout_name.empty()) {
    fprintf(stderr, "alpha_iss: --mempcs and --memout go together\n");
    return -1;
  }
  if(!mempcs_name.empty()) {
    FILE *fp = fopen(mempcs_name.c_str(), "r");
    if(fp == nullptr) {
      fprintf(stderr, "alpha_iss: can't open %s\n", mempcs_name.c_str());
      return -1;
    }
    char line[256];
    while(fgets(line, sizeof(line), fp)) {
      if((line[0] == '#') || (line[0] == '\n')) {
	continue;
      }
      mem_stats[strtoull(line, nullptr, 16)];
    }
    fclose(fp);
    g_mem_stats = &mem_stats;
    fprintf(stderr, "alpha_iss: mempcs : watching %zu pcs\n", mem_stats.size());
  }
  g_rt_start = static_cast<uint64_t>(rt_start_d);
  g_rt_count = (rt_count_d > 0) ? static_cast<uint64_t>(rt_count_d) : ~0UL;
  bool tracing = !retire_name.empty() || g_mem_stats;
  if(!retire_name.empty()) {
    g_rt = &rt;
  }
  auto arm_trace = [&]() {
    if(tracing) {
      s->exec_hook = trace_exec_hook;
      s->retire_hook = trace_retire_hook;
    }
  };

  if(fast) {
    /* the reference-only debug paths : lockstep, pc ring, the --es40-tb
     * TB lookup order, the per-insn trace */
    if((g_board == nullptr) || !golden.empty() || g_pc_ring_stop || es40_tb || (getenv("AXP_TRACE") != nullptr)) {
      fprintf(stderr, "alpha_iss: --fast needs --srm and excludes --golden, --pc-ring-stop, --es40-tb, AXP_TRACE\n");
      return -1;
    }
    if(tracing) {
      /* fast to the window (its event horizon stops exactly at maxicnt),
       * then the reference loop : the hooks live in execAlpha only */
      uint64_t end = s->maxicnt;
      s->maxicnt = std::min(end, g_rt_start);
      fast_run(s, g_board, state_hash_every);
      s->maxicnt = end;
      fprintf(stderr, "alpha_iss: trace window starts at icnt %lu, pc %lx\n", s->icnt, s->pc);
      arm_trace();
      runAlpha(s);
    }
    else {
      fast_run(s, g_board, state_hash_every);
    }
  }
  else if(state_hash_every) {
    arm_trace();
    uint64_t next_hash = ((s->icnt / state_hash_every) + 1) * state_hash_every;
    while((s->brk == 0) && (s->icnt < s->maxicnt)) {
      execAlpha(s);
      if(s->icnt >= next_hash) {
	alpha_state_hash_print(s);
	next_hash += state_hash_every;
      }
    }
  }
  else {
    arm_trace();
    runAlpha(s);
  }
  if(state_hash_every && s->board_mode) {
    fprintf(stderr, "statehash final icnt %lu pc %lx hash %016lx ram %016lx\n",
	    s->icnt, s->pc, alpha_state_hash(s), alpha_ram_hash(s));
  }

  /* system-mode debug : dump the kernel printk ring buffer so we can
   * read the boot messages even before a console device works.  the
   * 5.10 ringbuffer interleaves record headers with text; just scrub
   * out the printable runs.  __log_buf physical addr passed via env. */
  if(!kernel.empty()) {
    uint64_t lb = find_logbuf_pa(kernel.c_str());
    if(lb) {
      fprintf(stderr, "\n===== kernel printk buffer =====\n");
      int run = 0;
      for(uint64_t i = 0; i < (1u << 17); i++) {
	uint8_t c = s->mem[lb + i];
	if(c >= 0x20 && c < 0x7f) {
	  fputc(c, stderr);
	  run++;
	}
	else if(c == '\n') {
	  fputc('\n', stderr);
	  run = 0;
	}
	else {
	  if(run > 4) {
	    fputc('\n', stderr);
	  }
	  run = 0;
	}
      }
      fprintf(stderr, "\n===== end printk =====\n");
    }
  }

  if(s->brk == 0) {
    fprintf(stderr, "alpha_iss: hit maxicnt at pc %lx\n", s->pc);
  }
  /* debug : the board's I/O ring (ES40_IO_RING=<file>) */
  if((g_board != nullptr) && (getenv("ES40_IO_RING") != nullptr)) {
    g_board->io_ring_dump(getenv("ES40_IO_RING"));
  }
  if(g_mem_stats) {
    FILE *fp = fopen(memout_name.c_str(), "w");
    if(fp == nullptr) {
      fprintf(stderr, "alpha_iss: can't open %s\n", memout_name.c_str());
      return -1;
    }
    fprintf(fp, "# vpc count bytes lo hi stride breaks\n");
    for(auto &p : mem_stats) {
      const mem_stat_t &m = p.second;
      fprintf(fp, "%lx %lu %u %lx %lx %ld %lu\n", p.first, m.count, m.bytes,
	      m.count ? m.lo : 0UL, m.hi, m.stride, m.breaks);
    }
    fclose(fp);
  }
  if(g_rt) {
    std::ofstream ofs(retire_name, std::ios::binary);
    boost::archive::binary_oarchive oa(ofs);
    oa << rt;
    fprintf(stderr, "alpha_iss: wrote %zu retire_trace records (icnt %lu..%lu) to %s\n",
	    rt.records.size(), g_rt_start, s->icnt, retire_name.c_str());
  }
  if(dump_icnt) {
    fprintf(stderr, "alpha_iss: %lu insns retired, exit code %d\n",
	    s->icnt, s->exit_code);
    fprintf(stderr, "alpha_iss: %lu ITB misses, %lu DTB misses\n", g_n_itb_miss, g_n_dtb_miss);
  }
  return s->exit_code;
}
