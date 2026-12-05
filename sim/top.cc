
#include "top.hh"
#include "alpha_interp.hh"
#include "es40_board.hh"
#include <deque>
#include <queue>
#include <signal.h>
#include <setjmp.h>
#include "inst_record.hh"

#define BRANCH_DEBUG 1
#define CACHE_STATS 1

#define ROB_ENTRIES 64

bool globals::syscall_emu = true;
bool globals::is_alpha = false;
uint32_t globals::tohost_addr = 0;
uint32_t globals::fromhost_addr = 0;
bool globals::log = false;
bool globals::checker_enable_irqs = false;
std::map<std::string, uint32_t> globals::symtab;

char **globals::sysArgv = nullptr;
int globals::sysArgc = 0;

static uint64_t cycle = 0;
static uint64_t fetch_slots = 0;
static bool trace_retirement = false;
static uint64_t mem_reqs = 0;
static state_t *ss = nullptr;
static alpha_state_t *ssa = nullptr;
static uint64_t insns_retired = 0, insns_allocated = 0;
static uint64_t cycles_in_faulted = 0, fetch_stalls = 0, mispred_to_restart_cycles = 0;
static uint64_t pipestart = 0, pipeend = ~(0UL), pipeip = 0, pipeipcnt = 0;
static pipeline_logger *pl = nullptr;
static uint64_t l1d_misses = 0, l1d_insns = 0;
static uint64_t last_retire_cycle = 0, last_retire_pc  = 0;

static std::map<uint64_t, uint64_t> retire_map;

static uint64_t n_fetch[5] = {0};
static uint64_t n_resteer_bubble = 0;
static uint64_t n_fq_full = 0;

static uint64_t n_uq_full[3] = {0};
static uint64_t n_alloc[3] = {0};
static uint64_t n_rdy[3] = {0};

static uint64_t n_int_exec[2] = {0};
static uint64_t n_int2_exec[2] = {0};
static uint64_t n_mem_exec[2] = {0};

static uint64_t q_full[2] = {0};
static uint64_t dq_empty =  0;
static uint64_t uq_full = 0;
static uint64_t n_active = 0;
static uint64_t rob_full = 0;

static uint64_t l1d_reqs = 0;
static uint64_t l1d_acks = 0;
static uint64_t l1d_new_reqs = 0;
static uint64_t l1d_accept = 0;

static uint64_t l1d_stores = 0;

static std::map<int,uint64_t> block_distribution;
static std::map<int,uint64_t> restart_distribution;
static std::map<int,uint64_t> restart_ds_distribution;
static std::map<int,uint64_t> fault_to_restart_distribution;
static std::map<int,uint64_t> mmu_walk_lat;

static uint64_t l1d_stall_reasons[8] = {0};
static bool enable_checker = true, use_checkpoint = false, use_es40 = false;

static long long mispred_cycle = -1L;
void record_exec_mispred(long long curr_cycle) {
  if(mispred_cycle == -1L) {
    mispred_cycle = curr_cycle;
  }
}

void record_restart(int cycles, long long curr_cycle) {
  int64_t restart_lat = curr_cycle -  mispred_cycle;  
  if(mispred_cycle == -1L) {    
    return;
  }
  restart_distribution[cycles]++;
  fault_to_restart_distribution[restart_lat]++;
  mispred_to_restart_cycles += static_cast<uint64_t>( restart_lat );
  mispred_cycle = -1UL;
}

void record_ds_restart(int cycles) {
  restart_ds_distribution[cycles]++;
}


uint64_t l1d_block_reason[7] = {0};
  
void record_l1d(int req, int ack, int new_req, int accept, int block) {
  l1d_reqs += req;
  l1d_acks += ack;
  l1d_new_reqs += new_req;
  l1d_accept += accept;
  for(int i = 0; (i < 7) & req & (!new_req); i++) {
    if((block & (1<<i)) == 0) {
      l1d_block_reason[i]++;
      break;
    }
  }
}

uint64_t mem_table[32] = {0};
uint64_t mem_pc_table[32] = {0};
uint64_t mem_addr_table[32] = {0};
bool is_load[ROB_ENTRIES] = {false};
uint64_t n_logged_loads = 0;
uint64_t total_load_lat = 0;

std::map<uint64_t, uint64_t> last_store;

void log_mem_begin(int r, int l, long long c, long long pc, long long vaddr) {
  mem_table[r] = c;
  is_load[r] = l;
  mem_pc_table[r] = pc;
  mem_addr_table[r] = vaddr;
  if(l==0) {
    last_store[vaddr & (~15UL)] = pc;
  }
}

static std::map<uint64_t, uint64_t> store_latency_map;
static std::map<int, uint64_t> mem_lat_map, fp_lat_map, non_mem_lat_map, mispred_lat_map;

void log_store_release(int r, long long c) {
  //assert(is_load[r] == false);
  if(not(is_load[r])) {
    uint64_t cc = c - mem_table[r];
    //printf("store released after %lu cycles\n", cc);
    store_latency_map[cc]++;
  }
}

void log_mem_end(int r, long long c) {
  uint64_t cc = c - mem_table[r];
  mem_lat_map[cc]++;
  if(is_load[r]) {
    ++n_logged_loads;
    total_load_lat += cc;
    // if(cc > 5) {
    //   std::cout << "load at " << std::hex << mem_pc_table[r] << std::dec
    // 		<< " pushes out " << cc << " cycles , last store from "
    // 		<< std::hex << last_store[mem_addr_table[r] & (~15UL)]
    // 		<< std::dec
    // 		<<"\n";
    // }
  }
}


long long loadgpr(int gprid) {
  return s->gpr[gprid];
}

int load_priv() {
  /*printf("initial priv = %d\n", s->priv); */
  return s->priv;
}

int is_satp_armed() {
  return not(s->unpaged_mode());
}

#define LOAD(x) long long load_##x() {/*printf("loading %s with %lx\n", #x, s->x);*/ return s->x;}

LOAD(scounteren);
LOAD(satp);
LOAD(stval);
LOAD(scause);
LOAD(sepc);
LOAD(mcause);
LOAD(mie);
LOAD(mip);
LOAD(mstatus);
LOAD(mtvec);
LOAD(stvec);
LOAD(mcounteren);
LOAD(mideleg);
LOAD(medeleg);
LOAD(mscratch);
LOAD(sscratch);
LOAD(mepc);
LOAD(mtval);
LOAD(icnt);
#undef LOAD

/* 21264 PAL substrate reset state for exec (--palcode) : the harness
 * plays the reset PAL, as alpha_iss's loader does */

/* --palcode DMA master on the L2 snoop port (pal/dma_snoop_test) : the
 * harness plays a DMA device the way henry's dma_snoop_shim drives the port
 * (INCLUSIVE_L2_PROTOCOL.md D1-D5) : per 16-byte line, PRE WBINV snoop, the
 * access straight at DRAM (s->mem), and for a write a POST WBINV snoop.  one
 * snoop at a time : snoop_req_valid held until snoop_req_ack, then wait for
 * snoop_done.  the program drives it through the test device (uc_dev_t,
 * +0x200) :
 *   +0x200 ADDR (PA of the first line)  +0x208 NLINES  +0x210 SEED
 *   +0x218 DOIT = op | flags              +0x220 STATUS (0 busy, else 1 | errors << 8)
 * ops : 1 READ  : after PRE, DRAM must hold what the checker's memory holds
 *                 (the CPU's stores, wherever they were cached) - a differing
 *                 line counts an error;
 *       2 WRITE : write dma_pattern() into DRAM between PRE and POST;
 *       3 CODE  : write `lda v0, seed+line(zero) ; ret ; nop ; nop` per line.
 * flags : 0x10 D3 : before each line's PRE, keep the L2 busy with back-to-back
 *                   snoops of an unused line (a snoop wins IDLE over the L1s,
 *                   D5) so a CPU writeback of the line is latched, unaccepted,
 *                   when the PRE probes the L1D (the in-transit case);
 *         0x20 D2 : after PRE, hold the line until the L2 refills it from DRAM
 *                   (a CPU refill inside the window, here a wrong-path load),
 *                   then write - the POST must remove that stale copy.
 * the checker has no device : its STATUS reads replay the RTL's, and the
 * read that sees a write op done applies the op's lines to its memory - the
 * program touches the buffer only after it sees done.
 *
 * --dma-seq LINE:PERIOD (hex; pal/ldld_dma_test) : the load->load ordering
 * test's DMA writer.  about every PERIOD cycles, when the engine is idle, the
 * next sequence number N goes into the first quadword of the line at LINE by
 * a DMA write (PRE, DRAM write, POST), and only once that is done into +0x228
 * SEQ, which the program reads uncached - as a device raises its done bit after
 * the data.  a cached load of LINE that is younger than an uncached SEQ load
 * and returns a smaller number performed before it (superdupersparc's
 * sparc_tests/ldld_dma.S).  RTL memory only : run with -c 0. */
static uint64_t dma_pattern(uint64_t seed, uint64_t pa8) {
  return seed ^ (pa8 * 0x9e3779b97f4a7c15UL);
}
struct dma_line_t {
  uint64_t pa;
  uint8_t d[16];
};
struct dma_status_t {
  uint64_t value;
  std::vector<dma_line_t> writes;
};
static std::deque<dma_status_t> g_dma_status;
struct dma_eng_t {
  enum class st_t { IDLE, BURST, PRE, WIN, POST };
  static const uint64_t DUMMY_PA = 0xffff0000UL;   /* never cached by the test */
  static const int BURST_SNOOPS = 64;
  static const uint64_t WIN_MAX = 4000;
  uint64_t reg[4] = {0};   /* ADDR, NLINES, SEED, DOIT */
  st_t st = st_t::IDLE;
  uint64_t line = 0, errors = 0, win_cycles = 0, win_seen = 0;
  int burst_left = 0;
  bool snp_valid = false, snp_wait = false;
  uint64_t snp_addr = 0;
  std::vector<dma_line_t> writes;
  /* stats */
  uint64_t n_cmds = 0, n_pre = 0, n_post = 0, n_dummy = 0, n_d2_hit = 0, n_d2_miss = 0, n_rd_bad = 0;
  /* --dma-seq */
  uint64_t seq_line = 0, seq_period = 0, seq_n = 0, seq_pub = 0, seq_rng = 0x2545f4914f6cdd1dUL;
  bool seq_mode = false;
  uint64_t op() const {
    return seq_mode ? 2 : (reg[3] & 0xf);
  }
  uint64_t flags() const {
    return seq_mode ? 0 : (reg[3] & 0xf0);
  }
  uint64_t line_pa() const {
    return seq_mode ? seq_line : ((reg[0] & ~15UL) + 16 * line);
  }
  bool busy() const {
    return st != st_t::IDLE;
  }
  void issue(uint64_t pa) {
    snp_valid = true;
    snp_addr = pa;
  }
  void start_line() {
    if(flags() & 0x10) {
      burst_left = BURST_SNOOPS;
      issue(DUMMY_PA);
      st = st_t::BURST;
    }
    else {
      issue(line_pa());
      st = st_t::PRE;
    }
  }
  void go() {
    n_cmds++;
    line = 0;
    errors = 0;
    writes.clear();
    if(reg[1] == 0) {
      st = st_t::IDLE;
    }
    else {
      start_line();
    }
  }
  void next_line() {
    if(seq_mode) {
      seq_pub = seq_n;   /* the done bit, after the data */
      seq_mode = false;
      st = st_t::IDLE;
      return;
    }
    line++;
    if(line == reg[1]) {
      st = st_t::IDLE;
    }
    else {
      start_line();
    }
  }
  void dram_write(uint8_t *mem) {
    dma_line_t l;
    l.pa = line_pa();
    if(seq_mode) {
      memcpy(l.d, mem + l.pa, 16);
      memcpy(l.d, &seq_n, 8);
    }
    else if(op() == 3) {
      uint32_t w[4] = {0x201f0000U | static_cast<uint32_t>((reg[2] + line) & 0x7fff),
		       0x6bfa8001U, 0x47ff041fU, 0x47ff041fU};
      memcpy(l.d, w, 16);
    }
    else {
      uint64_t q[2] = {dma_pattern(reg[2], l.pa), dma_pattern(reg[2], l.pa + 8)};
      memcpy(l.d, q, 16);
    }
    memcpy(mem + l.pa, l.d, 16);
    if(not(seq_mode)) {
      writes.push_back(l);
    }
  }
  /* once per cycle, after the posedge : the snoop handshake, then the op */
  void step(Vcore_l1d_l1i *tb, uint8_t *mem, const uint8_t *chk_mem) {
    static const bool no_post = getenv("DMA_NO_POST") != nullptr;   /* negative control */
    bool done = false;
    if(snp_valid) {
      if(tb->snoop_req_ack) {
	snp_valid = false;
	snp_wait = true;
      }
    }
    else if(snp_wait and tb->snoop_done) {
      snp_wait = false;
      done = true;
    }
    if((st == st_t::IDLE) and (seq_period != 0) and not(snp_valid) and not(snp_wait)) {
      seq_rng ^= seq_rng << 13;
      seq_rng ^= seq_rng >> 7;
      seq_rng ^= seq_rng << 17;
      if((seq_rng % seq_period) == 0) {
	seq_mode = true;
	seq_n++;
	issue(line_pa());
	st = st_t::PRE;
      }
    }
    switch(st)
      {
      case st_t::IDLE:
	break;
      case st_t::BURST:
	if(done) {
	  n_dummy++;
	  if(--burst_left > 0) {
	    issue(DUMMY_PA);
	  }
	  else {
	    issue(line_pa());
	    st = st_t::PRE;
	  }
	}
	break;
      case st_t::PRE:
	if(done) {
	  n_pre++;
	  if(op() == 1) {
	    if(memcmp(mem + line_pa(), chk_mem + line_pa(), 16) != 0) {
	      errors++;
	      n_rd_bad++;
	      fprintf(stderr, "[dma] READ pa %lx : DRAM after the WBINV snoop is not the CPU's data\n", line_pa());
	    }
	    next_line();
	  }
	  else if(flags() & 0x20) {
	    win_cycles = 0;
	    win_seen = 0;
	    st = st_t::WIN;
	  }
	  else {
	    dram_write(mem);
	    if(no_post) {
	      next_line();
	    }
	    else {
	      issue(line_pa());
	      st = st_t::POST;
	    }
	  }
	}
	break;
      case st_t::WIN:
	win_cycles++;
	if((win_seen == 0) and tb->mem_req_valid and not(tb->mem_req_uncached) and
	   (tb->mem_req_opcode != 7) and ((tb->mem_req_addr & ~15UL) == line_pa())) {
	  win_seen = win_cycles;
	}
	/* the refill reads DRAM when it is answered : let it, then write */
	if(((win_seen != 0) and (win_cycles > win_seen + 32)) or (win_cycles > WIN_MAX)) {
	  if(win_seen != 0) {
	    n_d2_hit++;
	  }
	  else {
	    n_d2_miss++;
	  }
	  dram_write(mem);
	  if(no_post) {
	    next_line();
	  }
	  else {
	    issue(line_pa());
	    st = st_t::POST;
	  }
	}
	break;
      case st_t::POST:
	if(done) {
	  n_post++;
	  next_line();
	}
	break;
      default:
	break;
      }
    tb->snoop_req_valid = snp_valid;
    tb->snoop_req_addr = snp_addr;
    tb->snoop_req_wbinv = 1;
  }
};
static dma_eng_t g_dma;

/* --palcode I/O space (PA<43>) test device (PALCODE.md 2e S5) : 256 bytes
 * of scratch at UC_DEV_BASE and a read-counter beat at +0x100 (each read
 * returns the count, then bumps it, so a duplicated or speculative read
 * shows).  the RTL (memory port, 16-byte beats) and the checker (board_t)
 * each own a copy; at the end their access logs must agree beat for beat
 * (address, load/store, stored bytes).  anything else in I/O space aborts */
struct uc_dev_t : public board_t {
  static const uint64_t BASE = 1UL << 43;
  struct op_t {
    uint64_t beat;
    bool st;
    uint8_t data[16];
    uint16_t mask;
  };
  const char *who;
  const bool rtl;
  uint8_t scratch[256] = {0};
  uint64_t count = 0;
  std::vector<op_t> log;
  uc_dev_t(const char *w, bool r) : who(w), rtl(r) {}
  uint64_t offset(uint64_t pa) const {
    uint64_t off = pa - BASE;
    if((pa < BASE) || ((off >= 0x110) && ((off < 0x200) || (off >= 0x230)))) {
      std::cerr << who << " : I/O access pa " << std::hex << pa << std::dec << " outside the test device\n";
      abort();
    }
    return off;
  }
  /* one 16-byte beat : data[] in, mask = byte enables (0 for a load) */
  /* the DMA master's registers (dma_eng_t) : 8-byte registers, whole */
  void dma_beat(uint64_t off, bool st, uint8_t *data, uint16_t mask) {
    for(int h = 0; h < 2; h++) {
      uint64_t r = (off - 0x200) / 8 + h;
      uint16_t hm = (mask >> (8 * h)) & 0xff;
      if(st and (hm == 0xff) and (r < 4)) {
	if(rtl) {
	  memcpy(&g_dma.reg[r], data + 8 * h, 8);
	  if(r == 3) {
	    g_dma.go();
	  }
	}
      }
      else if(st and (hm != 0)) {
	std::cerr << who << " : partial store to DMA register " << r << "\n";
	abort();
      }
      else if(not(st) and (r == 4)) {
	uint64_t v = 0;
	if(rtl) {
	  dma_status_t ds;
	  ds.value = g_dma.busy() ? 0 : (1 | (g_dma.errors << 8));
	  if(not(g_dma.busy())) {
	    ds.writes.swap(g_dma.writes);
	  }
	  v = ds.value;
	  g_dma_status.push_back(ds);
	}
	else {
	  /* replay the RTL's read; a finished write op lands in this memory now */
	  if(g_dma_status.empty()) {
	    std::cerr << who << " : DMA status read the RTL did not make\n";
	    abort();
	  }
	  dma_status_t &ds = g_dma_status.front();
	  v = ds.value;
	  for(const dma_line_t &l : ds.writes) {
	    memcpy(ssa->mem + l.pa, l.d, 16);
	  }
	  g_dma_status.pop_front();
	}
	memcpy(data + 8 * h, &v, 8);
      }
      else if(not(st) and (r == 5)) {
	/* --dma-seq SEQ : the checker has no copy (run with -c 0) */
	uint64_t v = rtl ? g_dma.seq_pub : 0;
	memcpy(data + 8 * h, &v, 8);
      }
      else if(not(st)) {
	memset(data + 8 * h, 0, 8);
      }
    }
  }
  void beat(uint64_t pa16, bool st, uint8_t *data, uint16_t mask) {
    uint64_t off = offset(pa16);
    op_t op;
    op.beat = pa16;
    op.st = st;
    op.mask = st ? mask : 0;
    if(off >= 0x200) {
      for(int b = 0; b < 16; b++) {
	op.data[b] = (st and ((mask >> b) & 1)) ? data[b] : 0;
      }
      dma_beat(off, st, data, mask);
      log.push_back(op);
      return;
    }
    for(int b = 0; b < 16; b++) {
      bool en = st && ((mask >> b) & 1);
      op.data[b] = en ? data[b] : 0;
      if(off == 0x100) {
	if(!st) {
	  data[b] = (b < 8) ? (count >> (8*b)) & 0xff : 0;
	}
      }
      else if(en) {
	scratch[off + b] = data[b];
      }
      else if(!st) {
	data[b] = scratch[off + b];
      }
    }
    if((off == 0x100) && !st) {
      count++;
    }
    log.push_back(op);
  }
  uint64_t io_read(uint64_t pa, int bytes) override {
    uint8_t d[16];
    beat(pa & ~15UL, false, d, 0);
    uint64_t v = 0;
    memcpy(&v, d + (pa & 15), bytes);
    return v;
  }
  void io_write(uint64_t pa, uint64_t v, int bytes) override {
    uint8_t d[16] = {0};
    memcpy(d + (pa & 15), &v, bytes);
    beat(pa & ~15UL, true, d, ((1U << bytes) - 1) << (pa & 15));
  }
};
static uc_dev_t g_rtl_dev("rtl", true), g_iss_dev("checker", false);

static bool uc_logs_equal() {
  const auto &a = g_iss_dev.log, &b = g_rtl_dev.log;
  bool ok = (a.size() == b.size());
  for(size_t i = 0; ok && (i < a.size()); i++) {
    ok = (a[i].beat == b[i].beat) && (a[i].st == b[i].st) && (a[i].mask == b[i].mask) &&
      (memcmp(a[i].data, b[i].data, 16) == 0);
    if(!ok) {
      std::cout << "I/O op " << i << " differs : checker " << std::hex << a[i].beat << (a[i].st ? " st " : " ld ")
		<< a[i].mask << " rtl " << b[i].beat << (b[i].st ? " st " : " ld ") << b[i].mask << std::dec << "\n";
    }
  }
  if(a.size() != b.size()) {
    std::cout << "I/O op count : checker " << a.size() << " rtl " << b.size() << "\n";
  }
  return ok;
}
/* --es40 : the ES40 platform behind the RTL - the core is RTL, the platform
 * is C++ (es40_board_t, the board alpha_iss boots SRM + Linux on).  there is
 * ONE board and the RTL owns it : its uncached beats become device accesses
 * (the byte enables give offset and size, for loads too, so side-effecting
 * reads see their real width).  the checker models no devices : its device
 * reads replay the values the RTL's reads got, in order (uncached loads wait
 * for the ROB head, so the RTL's reads are in program order and land before
 * the checker retires them), and its device writes are compared with the
 * RTL's in order (the RTL's land after retirement, so either side may lead).
 * the board's view of the CPU (g_plat_s) carries its time base, the
 * interrupt lines and the pc for its diagnostics. */
static alpha_state_t g_plat_s;
static es40_board_t *g_plat = nullptr;
struct io_op_t {
  uint64_t pa;
  int bytes;
  uint64_t v;
};
static std::deque<io_op_t> g_rtl_io_rd, g_rtl_io_wr, g_chk_io_wr;
static uint64_t g_io_reads = 0, g_io_writes = 0;

static void io_mismatch(const char *what, const io_op_t *chk, const io_op_t *rtl) {
  std::cout << "device " << what << " differs :";
  if(chk) {
    std::cout << std::hex << " checker pa " << chk->pa << " (" << std::dec << chk->bytes << ")" << std::hex << " v " << chk->v;
  }
  else {
    std::cout << " checker none";
  }
  if(rtl) {
    std::cout << std::hex << " rtl pa " << rtl->pa << " (" << std::dec << rtl->bytes << ")" << std::hex << " v " << rtl->v;
  }
  else {
    std::cout << " rtl none";
  }
  std::cout << std::dec << std::endl;   /* abort() drops buffered output */
  abort();
}

/* match the oldest unmatched device writes of each side */
static void io_writes_match() {
  while(not(g_rtl_io_wr.empty()) and not(g_chk_io_wr.empty())) {
    const io_op_t &a = g_chk_io_wr.front(), &b = g_rtl_io_wr.front();
    if((a.pa != b.pa) or (a.bytes != b.bytes) or (a.v != b.v)) {
      io_mismatch("write", &a, &b);
    }
    g_chk_io_wr.pop_front();
    g_rtl_io_wr.pop_front();
    ++g_io_writes;
  }
}

/* one RTL uncached beat : 16-byte aligned addr, mask = byte enables */
static void plat_beat(uint64_t addr, bool st, uint8_t *data, uint16_t mask) {
  int off = (mask == 0) ? 0 : __builtin_ctz(mask);
  int bytes = __builtin_popcount(mask);
  bool ok = (mask != 0) && ((mask >> off) == ((1U << bytes) - 1)) &&
    ((bytes == 1) || (bytes == 2) || (bytes == 4) || (bytes == 8)) && ((off % bytes) == 0);
  if(not(ok)) {
    std::cerr << "es40 : uncached beat " << std::hex << addr << " mask " << mask << std::dec
	      << " is not one aligned 1/2/4/8-byte access\n";
    abort();
  }
  io_op_t op;
  op.pa = addr + off;
  op.bytes = bytes;
  op.v = 0;
  if(st) {
    memcpy(&op.v, data + off, bytes);
    g_plat->io_write(op.pa, op.v, bytes);
    g_rtl_io_wr.push_back(op);
    io_writes_match();
  }
  else {
    op.v = g_plat->io_read(op.pa, bytes);
    memcpy(data + off, &op.v, bytes);
    g_rtl_io_rd.push_back(op);
  }
}

/* the checker's board : no devices, the RTL's results */
struct replay_board_t : public board_t {
  uint64_t io_read(uint64_t pa, int bytes) override {
    io_op_t chk;
    chk.pa = pa;
    chk.bytes = bytes;
    chk.v = 0;
    if(g_rtl_io_rd.empty()) {
      io_mismatch("read", &chk, nullptr);
    }
    io_op_t rtl = g_rtl_io_rd.front();
    if((rtl.pa != pa) or (rtl.bytes != bytes)) {
      io_mismatch("read", &chk, &rtl);
    }
    g_rtl_io_rd.pop_front();
    ++g_io_reads;
    return rtl.v;
  }
  void io_write(uint64_t pa, uint64_t v, int bytes) override {
    io_op_t op;
    op.pa = pa;
    op.bytes = bytes;
    op.v = v & ((bytes == 8) ? ~0UL : ((1UL << (8*bytes)) - 1));
    g_chk_io_wr.push_back(op);
    io_writes_match();
  }
};
static replay_board_t g_replay_board;

static bool g_pal_en = false;
static uint64_t g_pal_base = 0;
static uint64_t g_i_ctl = 0;
/* --srm : the RTL resets in PALmode at the SROM stub (pal/srom_stub) */
static bool g_reset_palmode = false;

uint64_t schedules[2] = {0};
uint64_t schedules_alloc[2] = {0};

void record_sched(int p) {
  ++schedules[p&1];
}
void record_sched_alloc(int p) {
  ++schedules_alloc[p&1];
}


void csr_putchar(char c) {
  if(c==0) std::cout << "\n";
  else std::cout << c;
}
void mark_accessed_checker(long long pa) {
  if(not(enable_checker)) {
    return;
  }
  uint64_t pte = ss->load64(pa);
  pte |= (1UL<<6);
  ss->store64(pa, pte);
}



long long dc_ld_translate(long long va, long long root) {
  return translate(va,root, false, false);
}

long long ic_translate(long long va, long long root) {
  return translate(va,root,true, false);
}

uint64_t page_table_root = ~0UL;
std::list<store_rec> store_queue;
std::list<store_rec> atomic_queue;

int checker_irq_enabled() {
  return globals::checker_enable_irqs;
}

void start_log(int l) {
  trace_retirement |= (l!=0);
}

static std::map<int, uint64_t> l1_to_l2_dist;
static std::map<int, uint64_t> l2_state;

static uint64_t l1i_reqs_at_l2 = 0;

void new_l1i_req_at_l2() {
  l1i_reqs_at_l2++;
}

void l1_to_l2_queue_occupancy(int e) {
  l1_to_l2_dist[e]++;
}
void record_l2_state(int s) {
  l2_state[s]++;
}

static std::list<long long> inflight_uuids;

void alloc_uuid(long long uuid) {
  inflight_uuids.push_back(uuid);
}

void retire_uuid(long long uuid) {
  assert(not(inflight_uuids.empty()));

  do {
    uint64_t head = inflight_uuids.front();
    inflight_uuids.pop_front();
    if(head == uuid) {
      break;
    }
  } while(true);
}

void log_mmu_walk_lat(long long walk_lat, char hit_lvl) {
  mmu_walk_lat[walk_lat]++;
  //  std::cout << "mmu walk took " << walk_lat
  //<< " cycles with hit at "
  //<< static_cast<int>(hit_lvl)
  //<< " in the page table\n";
}

static uint64_t log_l1d_accesses = 0;
static uint64_t log_l1d_push_miss = 0;
static uint64_t log_l1d_push_miss_hit_inflight = 0;
static uint64_t log_l1d_early_reqs = 0;
static uint64_t log_l1d_is_ld_hit = 0;
static uint64_t log_l1d_is_st_hit = 0;
static uint64_t log_l1d_is_hit_under_miss = 0;

static uint64_t log_l1d_misses = 0;
static uint64_t log_l1d_dirty_misses = 0;

void log_l1d_miss(int is_dirty) {
  ++log_l1d_misses;
  if(is_dirty) {
    ++log_l1d_dirty_misses;
  }
}


void log_l1d(int is_early_req,
	     int is_push_miss,
	     int is_push_miss_hit_inflight,
	     int is_st_hit,
	     int is_ld_hit,
	     int is_hit_under_miss) {
  log_l1d_accesses++;
  if(is_push_miss) {
    log_l1d_push_miss++;
  }
  if(is_push_miss_hit_inflight) {
    log_l1d_push_miss_hit_inflight++;
  }
  if(is_early_req) {
    log_l1d_early_reqs++;
  }
  if(is_st_hit) {
    log_l1d_is_st_hit++;
  }
  if(is_ld_hit) {
    log_l1d_is_ld_hit++;
  }
  if(is_hit_under_miss) {
    log_l1d_is_hit_under_miss++;
  }
  
}

void wr_log(long long pc,
	    int robptr,
	    unsigned long long addr,
	    unsigned long long data,
	    int is_atomic) {
  if(not(enable_checker))
    return;


  
  if(globals::log) {
    printf("pc %llx, addr %llx, data %llx, atomic %d, store queue entries %d\n",
	   pc, addr, data, is_atomic,
	   static_cast<int>(store_queue.size()));
  }
  
  if(is_atomic) {
    atomic_queue.emplace_back(pc, addr, data);
    return;
  }
  if(store_queue.empty()) {
    printf("RTL store with no checker store : pc %llx addr %llx data %llx rob %d\n", pc, addr, data, robptr);
    exit(-1);
  }

  auto &t = store_queue.front();
  if(globals::log) {
    std::cout << "check store : sim pc " << std::hex << t.pc << ", rtl pc " << pc
	      << t.addr << ", " << t.data << std::dec << "\n";
  }
  if(not(t.pc == pc and t.addr == addr and t.data == data)) {
    printf("you have a store error! for an atomic %d, pc match %d, addr match %d, data match %d, rob ptr %d\n",
	   is_atomic, t.pc==pc, t.addr==addr, t.data == data, robptr);
    printf("sim pc %lx, rtl pc %llx sim addr %lx, sim data %lx, rtl addr %llx, rtl data %llx, addr xor %llx\n",
	   t.pc, pc, t.addr, t.data, addr, data, t.addr ^ addr);
    exit(-1);
  }
  store_queue.pop_front();
}

int check_bad_fetch(long long pc, long long rtl_pa, int insn) {
  assert(page_table_root != (~0UL));
  uint64_t pa = translate(pc, page_table_root, false, false);
  if (pa==(~0UL)) return 0;
  rtl_pa &= ~4095UL;
  rtl_pa |= (pc & 4095);
  uint32_t u = *reinterpret_cast<uint32_t*>(s->mem + pa);
  bool match = u == *reinterpret_cast<uint32_t*>(&insn);

  std::cout << "check : pc " << std::hex
	    << pc << ", pa " << pa
	    << ", rtl pa " << rtl_pa
	    << match << ", sim "
	    << u <<", rtl "
	    << *reinterpret_cast<uint32_t*>(&insn)
	    << std::dec << "\n";
    
  return not(match);
}


long long ld_translate(long long va) {
  return translate(va, page_table_root, false, false);
}

uint64_t csr_time = 0;

void csr_puttime(long long t) {
  csr_time = t;
}

bool kernel_panicd = false;
void term_sim() {
  kernel_panicd = true;
}


std::string getAsmString(uint64_t addr, uint64_t root, bool paging_enabled) {
  int64_t pa = addr;
  if(paging_enabled) {
    pa = translate(addr, root, true, false);
    if(pa == -1) {
      return "code page not present";
    }
  }
  return getAsmString(mem_r32(s,pa), addr);
}

bool verbose = false;

long long read_dword(long long addr) {
  int64_t pa = addr;
  pa &= ((1UL<<32)-1);
  long long x = *reinterpret_cast<long long*>(s->mem + pa);
  //std::cout << std::hex << addr << " -> " << x << std::hex << "\n";
  return x;
}

long long ic_read_dword(long long addr) {
  return read_dword(addr);
}

int read_word(long long addr) {
  int64_t pa = addr;
  pa &= ((1UL<<32)-1);
  return *reinterpret_cast<int*>(s->mem + pa);
}

void write_byte(long long addr, char data, long long root) {
  int64_t pa = addr;
  //printf("%s:%lx:%lx\n", __PRETTY_FUNCTION__, addr, root);  
  if(root) {
    pa = translate(addr, root, false, true);
    //printf("translate %lx to %lx\n", addr, pa);    
    assert(pa != -1);
  }  
  uint8_t d = *reinterpret_cast<uint8_t*>(&data);
  *reinterpret_cast<uint8_t*>(s->mem + pa) = d;  
}

void write_half(long long addr, short data, long long root) {
  int64_t pa = addr;
  //printf("%s:%lx:%lx\n", __PRETTY_FUNCTION__, addr, root);  
  if(root) {
    pa = translate(addr, root, false, true);
    ///printf("translate %lx to %lx\n", addr, pa);    
    assert(pa != -1);
  }  
  uint16_t d = *reinterpret_cast<uint16_t*>(&data);
  *reinterpret_cast<uint16_t*>(s->mem + pa) = d;  

}

void write_word(long long addr, int data, long long root, int id) {
  int64_t pa = addr;
  //printf("%s:%lx:%lx\n", __PRETTY_FUNCTION__, addr, root);  
  if(root) {
    pa = translate(addr, root, false, true);
    //printf("translate %lx to %lx\n", addr, pa);    
    assert(pa != -1);
  }  
  uint32_t d = *reinterpret_cast<uint32_t*>(&data);
  *reinterpret_cast<uint32_t*>(s->mem + pa) = d;
}

void write_dword(long long addr, long long data, long long root, int id) {
  int64_t pa = addr;

  if(root) {
    pa = translate(addr, root, false, true);
    //printf("translate %lx to %lx\n", addr, pa);    
    assert(pa != -1);
  }
  uint64_t d = *reinterpret_cast<uint64_t*>(&data);
  *reinterpret_cast<uint64_t*>(s->mem + pa) = d;
}

static std::map<int, uint64_t> int_sched_rdy_map;

void report_exec(int int_valid, int int_ready,
		 int int2_valid, int int2_ready,		 
		 int mem_valid, int mem_ready,
		 int fp_valid,  int fp_ready,
		 int intq_full, int memq_full,
		 int fpq_full,
		 int blocked_by_store,
		 int ready_int,
		 int ready_int2) {
  n_int_exec[0] += int_valid;
  n_int_exec[1] += int_ready;
  n_int2_exec[0] += int2_valid;
  n_int2_exec[1] += int2_ready;  
  n_mem_exec[0] += mem_valid;
  n_mem_exec[1] += mem_ready;
    
  q_full[0] += intq_full;
  q_full[1] += memq_full;


  int total_ready = __builtin_popcount(ready_int) +
    __builtin_popcount(ready_int2);
  int_sched_rdy_map[total_ready]++;
}


void record_alloc(int rf,
		  int a1, int a2, int de,
		  int f1, int f2,
		  int r1, int r2, int active) {

  rob_full += rf;
  dq_empty += de;
  uq_full += f1;
  n_active += active;
  
  if(a2)
    ++n_alloc[2];
  else if(a1)
    ++n_alloc[1];
  else
    ++n_alloc[0];

  if(f2)
    ++n_uq_full[2];
  else if(f1)
    ++n_uq_full[1];
  else
    ++n_uq_full[0];
  
  if(r2) {
    ++n_rdy[2];
    fetch_slots += 2;
  }
  else if(r1) {
    ++n_rdy[1];
    fetch_slots += 1;
  }
  else {
    ++n_rdy[0];
  }
  
}



void check_fp32_mul(int a, int b, int y) {
  float a_ = *(float*)&a;
  float b_ = *(float*)&b;  
  float y_ = *(float*)&y;
  float yy = a_*b_;
  float e = y_ - yy;
  e *= e;
  if(std::sqrt(e) > 1e-3) {
    printf("mul : big error for a = %g (%x), b = %g (%x), correct = %g, rtl = %g\n",
	   a_, a,
	   b_, b,
	   yy, y_);
    //exit(-1);
  }
}

void check_fp32_add(int a, int b, int y) {
  float a_ = *(float*)&a;
  float b_ = *(float*)&b;  
  float y_ = *(float*)&y;
  float yy = a_+b_;
  float e = y_ - yy;
  e *= e;
  if(std::sqrt(e) > 1e-3) {
    printf("add : big error for a = %g (%x), b = %g (%x), correct = %g, rtl = %g\n",
	   a_, a,
	   b_, b,
	   yy, y_);
    //exit(-1);
  }
}


void record_fetch(int p1, int p2, int p3, int p4, 
		  long long pc1, long long pc2, long long pc3, long long pc4,
		  int bubble, int fq_full) {
  n_resteer_bubble += bubble;
  n_fq_full += fq_full;
  
  if(p1)
    ++n_fetch[1];
  else if(p2)
    ++n_fetch[2];
  else if(p3)
    ++n_fetch[3];
  else if(p4)
    ++n_fetch[4];
  else
    ++n_fetch[0];
}



int check_insn_bytes(long long pc, int data) {
  uint32_t insn = get_insn(pc, s);
  return (*reinterpret_cast<uint32_t*>(&data)) == insn;
}

static long long lrc = -1;

/* RTL architectural FP registers (retire ptrs 32-63 = f0-f31); the
 * integer side lives in s->gpr */
static uint64_t g_rtl_fpr[32] = {0};
/* RTL PALshadow registers (retire ptrs 64-71, decode_alpha int_reg) */
static uint64_t g_rtl_shadow[8] = {0};
static void rtl_write_arch(state_t *st, int ptr, uint64_t v) {
  if(ptr < 32) {
    st->gpr[ptr] = v;
  }
  else if(ptr < 64) {
    g_rtl_fpr[ptr - 32] = v;
  }
  else {
    g_rtl_shadow[ptr - 64] = v;
  }
}
/* integer registers as the ISS sees them : while its shadow set is live
 * (palmode && SDE1) gpr[4-7,20-23] are the RTL's shadow registers and
 * ssa->shadow[] holds the RTL's normal ones, else the other way round.
 * a cycle-counter read legitimately differs - adopt the RTL value */
static int shadow_slot(int r) {
  for(int k = 0; k < 8; k++) {
    if(k_ev6_shadow_gpr[k] == r) {
      return k;
    }
  }
  return -1;
}
static bool alpha_gpr_diverged(alpha_state_t *a, state_t *st, uint64_t pc, const char *port) {
  bool d = false;
  for(int i = 0; i < 32; i++) {
    int k = shadow_slot(i);
    uint64_t &r = ((k >= 0) && a->shadow_active) ? g_rtl_shadow[k] : reinterpret_cast<uint64_t&>(st->gpr[i]);
    if(a->gpr[i] != r) {
      if(a->did_rpcc) {
	a->gpr[i] = r;
	continue;
      }
      /* hw_mfpr ISUM : the EI<38:33> lines are the RTL's; the rest must match */
      if(a->did_isum && (static_cast<uint32_t>(i) == a->isum_ra) && (((a->gpr[i] ^ r) & ~(0x3fUL << 33)) == 0)) {
	a->gpr[i] = r;
	continue;
      }
      std::cout << "alpha reg r" << i << " mismatch" << port << " : rtl "
		<< std::hex << r << ", sim " << a->gpr[i]
		<< " at pc " << pc << std::dec << "\n";
      d = true;
    }
  }
  for(int k = 0; k < 8; k++) {
    int i = k_ev6_shadow_gpr[k];
    uint64_t r = a->shadow_active ? static_cast<uint64_t>(st->gpr[i]) : g_rtl_shadow[k];
    if(a->shadow[k] != r) {
      std::cout << "alpha " << (a->shadow_active ? "off-duty r" : "shadow r") << i << " mismatch" << port
		<< " : rtl " << std::hex << r << ", sim " << a->shadow[k]
		<< " at pc " << pc << std::dec << "\n";
      d = true;
    }
  }
  return d;
}
static bool alpha_fpr_diverged(alpha_state_t *a, uint64_t pc, const char *port) {
  bool d = false;
  for(int i = 0; i < 31; i++) {
    if(a->fpr[i] != g_rtl_fpr[i]) {
      std::cout << "alpha reg f" << i << " mismatch" << port << " : rtl "
		<< std::hex << g_rtl_fpr[i] << ", sim " << a->fpr[i]
		<< " at pc " << pc << std::dec << "\n";
      d = true;
    }
  }
  return d;
}

/* HW_TOPDOWN counters (core.sv, core_l1d_l1i.sv): the main loop sweeps pmu_sel
 * over 0..31 and keeps the latest value of each, as a board would read them */
static bool g_pmu_report = false;
static uint64_t g_pmu_val[32] = {0};
static void pmu_report() {
  static const char *names[22] = {
    "cycles", "retired", "allocated", "fe_lat_slots", "fe_bw_slots",
    "be_rob_full", "be_uq_full", "be_freelist", "be_oldest_first", "be_pending_fault",
    "be_other", "be_pairing", "not_active_cyc", "-", "-", "-",
    "l1i_acc", "l1i_hit", "l1d_acc", "l1d_hit", "l2_acc", "l2_hit"
  };
  for(int i = 0; i < 22; i++) {
    if(names[i][0] == '-') {
      continue;
    }
    std::cout << "[pmu] " << i << " " << names[i] << " = " << g_pmu_val[i] << "\n";
  }
}
static uint64_t record_insns_retired = 0;

static int64_t pl_regs[64] = {0};

struct pt_ {
  static const uint64_t NI = (~0UL);
  uint64_t pc;
  uint64_t fetch;
  uint64_t alloc;
  uint64_t sched;
  uint64_t complete;
  uint64_t retire;
  std::list<std::pair<uint64_t, char>> events;
  void clear() {
    fetch = alloc = sched = NI;
    complete = retire = NI;
    events.clear();
  }
};

static pt_ records[64];

static std::ostream &operator<<(std::ostream &out, const pt_ &r) {
  out << std::hex << r.pc << std::dec 
      << r.fetch << "," << r.alloc << "," << r.sched << "," << r.complete << ","
      << r.retire;
  return out;
}

void pt_alloc(long long pc, long long fetch_cycle, long long alloc_cycle, int rob_id) {
  if(pl != nullptr) {
    auto &r = records[rob_id & (ROB_ENTRIES-1)];
    r.clear();
    r.pc = pc;
    r.fetch = fetch_cycle;
    r.alloc = r.sched = r.complete = alloc_cycle;
  }
}

void pt_sched(long long cycle, int rob_id) {
  if(pl != nullptr) {
    auto &r = records[rob_id & (ROB_ENTRIES-1)];
    r.sched = cycle;
  }
}

/* pipetrace stage events (+define+PIPETRACE hooks in exec.sv / l1d.sv, letters
 * in gen_html.cc), appended to the rob slot's record, cleared at allocation */
extern "C" void pt_event(int rob_id, int letter, long long cycle) {
  if(pl != nullptr) {
    auto &r = records[rob_id & (ROB_ENTRIES-1)];
    r.events.emplace_back(static_cast<uint64_t>(cycle), static_cast<char>(letter));
  }
}

void pt_complete(long long cycle, int rob_id) {
  if(pl != nullptr) {
    auto &r = records[rob_id & (ROB_ENTRIES-1)];
    r.complete = cycle;
  }
}


void pt_retire(long long cycle,
	       int rob_id,
	       int paging_active,
	       long long page_table_root	       
	       ) {
  if(pl != nullptr) {
    auto &r = records[rob_id & (ROB_ENTRIES-1)];
    r.retire = cycle;
    if((pipeip != 0)) {
      if(r.pc ==  pipeip) {
	--pipeipcnt;
	std::cout << "hit token ip, count " << pipeipcnt << "\n";
	if(pipeipcnt == 0) {
	  pipestart = record_insns_retired;
	  pipeend = record_insns_retired + (1UL<<16);
	  std::cout << "trace " << std::hex << pipeip << " hit enough times : starts at " 
		    << std::dec << pipestart << ", will end at "
		    << pipeend << "\n";
	  pipeip = 0;
	}
      }
    }
    if((record_insns_retired >= pipestart) and (record_insns_retired < pipeend)) {
      //std::cout << "...pipelog active...\n";
      uint32_t insn = 0, opcode = 0;
      if(paging_active) {
	insn = get_insn(translate(r.pc, page_table_root, true, false), s);
      }
      else {
	insn = get_insn(r.pc, s);
      }
      opcode = insn >> 26;
      auto disasm = getAsmString(r.pc, page_table_root, paging_active);
      /* alpha memory format loads/stores (not lda/ldah) : EA = Rb + disp16.
       * pl_regs holds the retired integer GPRs, so this is the
       * architectural Rb at retirement - wrong when the op overwrote its
       * own base (ldq rX, d(rX)). */
      if(((opcode >= 0x0a) && (opcode <= 0x0f)) || ((opcode >= 0x20) && (opcode <= 0x2f))) {
	std::stringstream ss;
	int64_t disp = static_cast<int16_t>(insn & 0xffff);
	uint64_t ea = disp + static_cast<uint64_t>(pl_regs[(insn >> 16) & 31]);
	ss << std::hex << ea << std::dec;
	disasm += " EA :  " + ss.str();
      }
      pl->append(record_insns_retired,
		 disasm,
		 r.pc,
		 r.fetch,
		 r.alloc,
		 r.sched,
		 r.complete,
		 r.retire,
		 false,
		 r.events);
    }
  }
  ++record_insns_retired;  
}
		       


void record_retirement(long long pc,
		       long long fetch_cycle,
		       long long alloc_cycle,
		       long long complete_cycle,
		       long long retire_cycle,
		       int retire_reg_val,
		       int retire_reg_ptr,
		       long long retire_reg_data,
		       int faulted ,
		       int br_mispredict,
		       int paging_active,
		       long long page_table_root
		       ) {

  uint32_t insn = get_insn(pc, s);
  uint64_t delta = retire_cycle - last_retire_cycle;
  
  if(retire_reg_val) {
    pl_regs[retire_reg_ptr & 63] = retire_reg_data;
  }
  
  if(retire_cycle < lrc) {
    std::cout << "retirement cycle out-of-order\n";
    std::cout << "lrc = " << lrc << "\n";
    std::cout << "retire_cycle = " << retire_cycle << "\n";
    exit(-1);
  }
  lrc = retire_cycle;

  if(br_mispredict) {
    //long long t = retire_cycle - alloc_cycle;
    //long long tt = retire_cycle - fetch_cycle;
    //std::cout << "mispredict at " << std::hex << pc << std::dec << " took " << t
    //<< " cycles from alloc to retire and "
    //<< tt << " cycles from fetch to retire\n";
    mispred_lat_map[complete_cycle-alloc_cycle]++;
  }
  
  retire_map[delta]++;
  
  last_retire_cycle = retire_cycle;
  last_retire_pc = pc;
  

}


static int buildArgcArgv(const char *filename, const char *sysArgs, char ***argv) {
  int cnt = 0;
  std::vector<std::string> args;
  char **largs = 0;
  args.push_back(std::string(filename));

  char *ptr = nullptr, *sa = nullptr;
  if(sysArgs) {
    sa = strdup(sysArgs);
    ptr = strtok(sa, " ");
  }

  while(ptr && (cnt<MARGS)) {
    args.push_back(std::string(ptr));
    ptr = strtok(nullptr, " ");
    cnt++;
  }
  largs = new char*[args.size()];
  for(size_t i = 0; i < args.size(); i++) {
    std::string s = args[i];
    size_t l = strlen(s.c_str());
    largs[i] = new char[l+1];
    memset(largs[i],0,sizeof(char)*(l+1));
    memcpy(largs[i],s.c_str(),sizeof(char)*l);
  }
  *argv = largs;
  if(sysArgs) {
    free(sa);
  }
  return (int)args.size();
}

static uint64_t port1_active = 0, port2_active = 0;

void l1d_port_util(int port1, int port2) {
  if(port1) {
    ++port1_active;
  }
  if(port2) {
    ++port2_active;
  }
}

static uint64_t last_retired_pc = 0;
static uint64_t last_insns_retired = 0, last_cycle = 0, last_mem_reqs = 0;
static Vcore_l1d_l1i *tb = nullptr;
void catchUnixSignal(int n) {
  std::cout << std::hex << "last_retired_pc = " << last_retired_pc
	    << std::dec << ", last_insns_retired = " << last_insns_retired
	    << ", last_cycle = " << last_cycle << "\n";
  if(tb) {
    printf("core_state = %d\n", (int)tb->core_state);
    printf("l1i_state  = %d\n", (int)tb->l1i_state);
    printf("l1d_state  = %d\n", (int)tb->l1d_state);
    printf("l2_state   = %d\n", (int)tb->l2_state);
    printf("mmu_state  = %d\n", (int)tb->mmu_state);        
    
  }
  exit(-1);
}

struct mem_req_t {
  bool is_store;
  bool uncached = false;
  uint64_t addr;
  uint32_t tag;
  uint64_t reply_cycle;
  uint32_t data[4] = {0};
  uint16_t mask = 0xffff;   /* store byte enables (16 bytes) */
  mem_req_t(bool is_store, uint64_t addr,
	    uint32_t tag, uint64_t reply_cycle) :
    is_store(is_store), addr(addr), tag(tag),
    reply_cycle(reply_cycle) {}
};

std::queue<mem_req_t> mem_queue;

static const char* l2_state_names[] = {
  "INITIALIZE",
  "IDLE",
  "CHECK_VALID_AND_TAG",
  "CLEAN_RELOAD",
  "DIRTY_STORE",
  "STORE_TURNAROUND",
  "WAIT_CLEAN_RELOAD",
  "WAIT_STORE_IDLE",
  "FLUSH_STORE_WAY1",
  "FLUSH_STORE_WAY2",
  "FLUSH_WAIT",
  "FLUSH_TRIAGE",
  "UPDATE_PTE"
};


int main(int argc, char **argv) {
  static_assert(sizeof(itype) == 4, "itype must be 4 bytes");
  //std::fesetround(FE_TOWARDZERO);
  namespace po = boost::program_options; 
  // Initialize Verilators variables
  std::string sysArgs, pipelog, dma_seq_s;
  std::string rv32_binary = "dhrystone3";
  std::string palimage;
  std::string srm_rom, flash_img, toy_img, dpr_img, disk0, console_in, console_prompt;
  std::string retire_name;
  bool window, retiretrace = false, verbose = false;
  uint64_t heartbeat = 1UL<<36, start_trace_at = ~0UL;
  uint64_t max_cycle = 0, max_icnt = 0, mem_lat = 1;
  size_t mlp = 0;
  uint64_t last_store_addr = 0, last_load_addr = 0, last_addr = 0;
  int misses_inflight = 0;
  int64_t mem_reply_cycle = -1L, num_mem_ops = 0;
  std::ofstream mem_txn_log("mem.csv");
  retire_trace rt;
  std::map<int64_t, double> &tip_map = rt.tip;
  std::map<int64_t, uint64_t> insn_cnts;
  uint64_t priv[4] = {0};
  
  try {
    po::options_description desc("Options");
    desc.add_options() 
      ("help", "Print help messages")
      ("args,a", po::value<std::string>(&sysArgs), "arguments to mips binary")
      ("checker,c", po::value<bool>(&enable_checker)->default_value(true), "use checker")
      ("dma-seq", po::value<std::string>(&dma_seq_s), "hex LINE:PERIOD : the load->load ordering test's DMA writer (pal/ldld_dma_test, -c 0)")
      ("isdump,d", po::value<bool>(&use_checkpoint)->default_value(false), "is a dump")
      ("file,f", po::value<std::string>(&rv32_binary), "mips binary")
      ("palcode", po::value<std::string>(&palimage), "alpha PAL image (ELF, 32KB-aligned entry = PAL_BASE) : real CALL_PAL / OPCDEC dispatch")
      ("es40", po::value<bool>(&use_es40)->default_value(false), "with --palcode : the ES40 platform (es40_board_t) on the uncached port, not the test device")
      ("srm", po::value<std::string>(&srm_rom), "with --palcode/-f pal/srom_stub --es40 true : ES40 SRM ROM (cl67srmrom.exe) booted from reset")
      ("flash", po::value<std::string>(&flash_img), "ES40 boot flash image (2MB raw) : SRM environment (and console, if partitioned)")
      ("toy", po::value<std::string>(&toy_img), "ES40 CMOS image (256 bytes)")
      ("dpr", po::value<std::string>(&dpr_img), "ES40 DPR image (ES40-Emu dpr.rom)")
      ("dqa0", po::value<std::string>(&disk0), "disk image (read-only) for the primary IDE master")
      ("console-input", po::value<std::string>(&console_in), "typed into COM1 at the first P00>>> prompt (\\r appended)")
      ("console-prompt", po::value<std::string>(&console_prompt), "COM1 output that triggers --console-input (default P00>>>)")
      ("heartbeat,h", po::value<uint64_t>(&heartbeat)->default_value(1UL<<24), "heartbeat for stats")
      ("memlat,m", po::value<uint64_t>(&mem_lat)->default_value(4), "memory latency")
      ("pipelog,p", po::value<std::string>(&pipelog), "log for pipeline tracing")
      ("pipestart", po::value<uint64_t>(&pipestart)->default_value(0), "when to start logging")
      ("pipeend", po::value<uint64_t>(&pipeend)->default_value(~0UL), "when to stop logging")
      ("pipeip", po::value<uint64_t>(&pipeip)->default_value(0), "when to start logging")
      ("pipeipcnt", po::value<uint64_t>(&pipeipcnt)->default_value(0), "when to start logging")      
      ("pmu", po::value<bool>(&g_pmu_report)->default_value(false), "print the HW_TOPDOWN counters (read through pmu_sel/pmu_value) at exit")
      ("maxcycle", po::value<uint64_t>(&max_cycle)->default_value(1UL<<34), "maximum cycles")
      ("maxicnt", po::value<uint64_t>(&max_icnt)->default_value(1UL<<50), "maximum icnt")
      ("trace,t", po::value<bool>(&trace_retirement)->default_value(false), "trace retired instruction stream")
      ("starttrace,s", po::value<uint64_t>(&start_trace_at)->default_value(~0UL), "start tracing retired instructions")
      ("window,w", po::value<bool>(&window)->default_value(false), "report windowed ipc")
      ("retiretrace", po::value<std::string>(&retire_name), "retire trace filename")
      ("verbose,v", po::value<bool>(&verbose)->default_value(false), "verbose")
      ("irq", po::value<bool>(&globals::checker_enable_irqs)->default_value(true), "enable irqs")
      ("mlp", po::value<size_t>(&mlp)->default_value(~0UL), "dram mlp")
      ; 
    po::variables_map vm;
    po::store(po::parse_command_line(argc, argv, desc), vm);
    po::notify(vm); 
    if(not(dma_seq_s.empty())) {
      const size_t c = dma_seq_s.find(':');
      g_dma.seq_line = std::stoull(dma_seq_s.substr(0, c), nullptr, 16) & ~15UL;
      g_dma.seq_period = std::stoull(dma_seq_s.substr(c + 1), nullptr, 16);
    }
  }
  catch(po::error &e) {
    std::cerr <<"command-line error : " << e.what() << "\n";
    return -1;
  }

  if(pipeip) {
    pipestart = ~(0UL);
  }
  uint32_t max_insns_per_cycle = 4;
  uint32_t max_insns_per_cycle_hist_sz = 2*max_insns_per_cycle;
  globals::log = trace_retirement;
  globals::is_alpha = is_alpha_elf(rv32_binary.c_str());
  use_checkpoint = not(globals::is_alpha or is_rv64_elf(rv32_binary.c_str()));
  retiretrace = retire_name.size() != -0;

  std::map<uint32_t, uint64_t> mispredicts;
  std::map<uint16_t, uint64_t> inflight;
  uint64_t *insns_delivered = new uint64_t[max_insns_per_cycle_hist_sz];
  memset(insns_delivered, 0, sizeof(uint64_t)*max_insns_per_cycle_hist_sz);
  
  uint32_t max_inflight = 0;


  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->commandArgs(argc, argv);  
  s = new state_t;
  ss = new state_t;
  
  initState(s);
  initState(ss);
  ss->cosim_driven = true;   /* checker takes interrupts only when the RTL does */

  
  s->mem = mmap4G();
  ss->mem = mmap4G();

  
  globals::sysArgc = buildArgcArgv(rv32_binary.c_str(),sysArgs.c_str(),&globals::sysArgv);
  std::string log_name = rv32_binary + "-log.txt";
  std::string tip_name = rv32_binary + "-tip.txt";
  std::string branch_name = rv32_binary + "-branch_info.txt";
  
  tb = new Vcore_l1d_l1i;
  uint64_t last_match_pc = 0;
  uint64_t last_retire = 0, last_check = 0, last_restart = 0;
  uint64_t mismatches = 0, n_stores = 0, n_loads = 0;
  uint64_t dram_queue_occupancy = 0;
  uint64_t n_branches = 0, n_mispredicts = 0, n_checks = 0, n_flush_cycles = 0;
  bool got_mem_rsp = false, got_monitor = false, incorrect = false;
  bool got_putchar = false;
  bool was_in_flush_mode = false;
  bool pending_irq = false;

  globals::syscall_emu = not(use_checkpoint);
  tb->syscall_emu = globals::syscall_emu;

  
  if(globals::is_alpha) {
    uint64_t entry = 0;
    ssa = new alpha_state_t;
    memset(ssa, 0, sizeof(*ssa));
    ssa->mem = mmap4G();
    if(not(palimage.empty())) {
      uint64_t pal_entry = 0;
      if(not(load_alpha_elf(palimage.c_str(), s->mem, pal_entry) and
	     load_alpha_elf(palimage.c_str(), ssa->mem, pal_entry))) {
	std::cerr << "pal image load failed\n";
	return -1;
      }
      if(pal_entry & ~EV6_PAL_BASE_MASK) {
	std::cerr << "pal image entry " << std::hex << pal_entry << std::dec
		  << " is not 32KB aligned (PAL_BASE[43:15])\n";
	return -1;
      }
      /* PALshadow on, as the reset PAL leaves it (HRM 6.6) */
      g_pal_en = true;
      g_pal_base = pal_entry;
      g_i_ctl = EV6_I_CTL_SDE1;
      ssa->ipr[EV6_PAL_BASE] = pal_entry;
      ssa->ipr[EV6_I_CTL] = EV6_I_CTL_SDE1;
      ssa->pal_loaded = true;
      /* the checker runs the real 21264 path (TBs, superpages, traps)
       * over the 4 GB image; I/O space is the test device (uc_dev_t) */
      ssa->board_mode = true;
      ssa->ram_size = 1UL << 32;
      ssa->board = &g_iss_dev;
      if(use_es40) {
	g_plat = new es40_board_t(&g_plat_s, 28);
	ssa->board = &g_replay_board;
      }
      if(not(srm_rom.empty())) {
	/* ES40 SRM from reset : the console where the SROM leaves it (in
	 * both memories), the board's images, and the reset state the stub
	 * (-f / --palcode pal/srom_stub) does not set : PALmode and I_CTL
	 * (alpha_iss boot_srm, ES40-Emu Ev68Reset) */
	if(not(use_es40)) {
	  std::cerr << "--srm needs --es40 true\n";
	  return -1;
	}
	if(not(es40_load_srm_rom(s->mem, srm_rom.c_str()) and es40_load_srm_rom(ssa->mem, srm_rom.c_str()))) {
	  return -1;
	}
	if((not(flash_img.empty()) and not(g_plat->load_flash(flash_img.c_str()))) or
	   (not(toy_img.empty()) and not(g_plat->load_toy(toy_img.c_str()))) or
	   (not(dpr_img.empty()) and not(g_plat->load_dpr(dpr_img.c_str()))) or
	   (not(disk0.empty()) and not(g_plat->attach_disk(0, 0, disk0.c_str())))) {
	  return -1;
	}
	if(not(flash_img.empty()) and es40_load_srm_flash(s->mem, g_plat->flash.mem)) {
	  es40_load_srm_flash(ssa->mem, g_plat->flash.mem);
	  std::cerr << "console loaded from the flash SRM partition\n";
	}
	if(not(console_in.empty())) {
	  g_plat->console_input = console_in + "\r";
	}
	if(not(console_prompt.empty())) {
	  g_plat->console_prompt = console_prompt;
	}
	g_reset_palmode = true;
	g_i_ctl = 0x502086;            /* IC_EN, SDE1, SL_XMIT, ST_WAIT_64K, TB_MB_EN */
	ssa->ipr[EV6_I_CTL] = g_i_ctl;
	ssa->palmode = true;
	ssa->shadow_active = true;     /* palmode && SDE1 */
	ssa->ram_size = 1UL << 28;     /* the board's memory (es40_board_t mem_bits) */
      }
      ssa->dtb_identity = false;
      /* the l1d answers a load to R31 (prefetch) before any fault check;
       * the 21264 "may" fault it (HRM 2.6) - keep the checker with the RTL */
      ssa->prefetch_nop = true;
      for(ev6_tb_t *tb : {&ssa->itb, &ssa->dtb[0], &ssa->dtb[1]}) {
	tb->N = ev6_tb_t::N_HW;
      }
    }
    if(not(load_alpha_elf(rv32_binary.c_str(), s->mem, entry) and
	   load_alpha_elf(rv32_binary.c_str(), ssa->mem, entry))) {
      std::cerr << "alpha elf load failed\n";
      return -1;
    }
    s->pc = entry;
    ssa->pc = entry;
    ssa->cosim_driven = true;
    ssa->tohost_addr = globals::tohost_addr;
    ssa->fromhost_addr = globals::fromhost_addr;
    ssa->log_store = [](uint64_t pc, uint64_t addr, uint64_t data) {
      /* an I/O space store (PA<43>, --palcode) never writes the L1D array,
       * so the RTL does not wr_log it : the device logs check it instead */
      if(g_pal_en && ((addr >> 43) & 1)) {
	return;
      }
      store_queue.emplace_back(pc, addr, data);
    };
  }
  else if(use_checkpoint) {
    loadState(*s, rv32_binary.c_str());
    loadState(*ss, rv32_binary.c_str());
  }
  else {
    load_elf(rv32_binary.c_str(), s);
    load_elf(rv32_binary.c_str(), ss);
  }
  /* the PAL substrate's reset state : core_l1d_l1i's reset_* ports (the FPGA
   * drives them from its control registers) */
  tb->reset_pal_en = g_pal_en;
  tb->reset_palmode = g_reset_palmode;
  tb->reset_pal_base = g_pal_base;
  tb->reset_i_ctl = g_i_ctl;
  reset_core(tb, cycle, s->pc);

  
  if(not(pipelog.empty())) {
    pl = new pipeline_logger(pipelog);
  }
  if(not(globals::is_alpha)) {
    s->pc = ss->pc;
  }
  signal(SIGINT, catchUnixSignal);


  double t0 = timestamp();

  while(!Verilated::gotFinish() && (cycle < max_cycle) && (insns_retired < max_icnt)) {
    contextp->timeInc(1);  // 1 timeprecision periodd passes...    

    tb->clk = 1;
    tb->eval();

    if(kernel_panicd) {
      break;
    }
    //std::cout << "got to host " << std::hex << to_host << std::dec << ", flush = " << static_cast<int>(tb->in_flush_mode) << "\n";

    page_table_root = tb->page_table_root;

    if(not(tb->putchar_fifo_empty)) {
      std::cout << tb->putchar_fifo_out;
      got_putchar = true;
      tb->putchar_fifo_pop = 1;
    }
    
    if(tb->got_monitor) {
      uint32_t to_host = mem_r32(s, globals::tohost_addr);
      if(to_host) {
	if(to_host & 1) {
	  break;
	}
	handle_syscall(s, to_host);
	tb->monitor_ack = 1;
	got_monitor = true;      
      }
    }
    

    if(tb->retire_reg_valid) {
      rtl_write_arch(s, tb->retire_reg_ptr, tb->retire_reg_data);
      //if(tb->retire_reg_ptr == R_a0) {      
      //std::cout << std::hex << "insn with pc " << tb->retire_pc << " updates a0 \n"
      //<< std::dec;
      //}      
    }

    // if(tb->retire_valid) {
    //   std::cout << std::hex
    // 		<< tb->retire_pc
    // 		<< std::dec
    // 		<< "\n";
    // }
    
    
#ifdef BRANCH_DEBUG
    if(tb->branch_pc_valid) {
      ++n_branches;
    }
    if(tb->branch_fault) {
      uint64_t pa = tb->branch_pc;
      if(tb->paging_active) {
	pa = translate(tb->branch_pc, tb->page_table_root, true, false);
      }
      //auto disasm = getAsmString(tb->branch_pc, tb->page_table_root, tb->paging_active); 
      //printf("mispredict at %lx, translated to %lx, %s\n",
      //tb->branch_pc, pa, disasm.c_str());
      mispredicts[pa]++; 
    }
    
    if(tb->branch_fault) {
      ++n_mispredicts;
    }
#endif
    if(tb->in_flush_mode) {
      ++n_flush_cycles;
    }
    
    if(tb->alloc_two_valid) {
      insns_allocated+=2;
    }
    else if(tb->alloc_valid) {
      insns_allocated++;
    }

    if(tb->iq_one_valid) {
      fetch_stalls++;
    }
    else if(tb->iq_none_valid) {
      fetch_stalls+=2;
    }
    
    if(tb->in_branch_recovery) {
      cycles_in_faulted++;
    }
    if(tb->retire_valid) {
      priv[tb->priv & 3] += tb->retire_valid + tb->retire_two_valid;
    }
    /* a PAL exception entry (took_exc) : the faulting instruction does
     * not retire in the RTL, but the ISS counts it as executed - its
     * effect is entering PAL.  step the checker over it; the next
     * retired pc (the PAL vector) is compared as usual */
    if(enable_checker and globals::is_alpha and g_pal_en and tb->took_exc) {
      if(tb->took_exc_cause == 21) {
	/* ALPHA_ARITH : the FP instruction retired (the ISS stepped it and
	 * took the trap then), the RTL enters PAL after it - nothing to step */
      }
      else if(tb->took_exc_cause == 20) {
	/* ALPHA_INTERRUPT : the RTL saw ISUM != 0.  the board's irq_h lines
	 * are the RTL's (alpha_eir), the checker's are held at 0, so take the
	 * same interrupt here rather than wait for the ISS to see one */
	alpha_force_trap(ssa, PAL_INTERRUPT);
      }
      else if(tb->took_exc_cause == 12) {
	/* FETCH_PAGE_FAULT = ITB miss : the RTL fetches speculatively and
	 * looks the ITB up on every fetch, so it can miss where the ISS
	 * hits in its Icache.  take the same trap in the checker */
	alpha_force_trap(ssa, PAL_ITB_MISS);
      }
      else {
	execAlpha(ssa);
      }
    }
    
    if(tb->retire_valid and retiretrace) {
      uint64_t va = tb->retire_pc;
      uint64_t pa = va;
      if(tb->paging_active) {
	pa = translate(va, tb->page_table_root, true, false);
      }      
      if(pa < (1UL<<32)) {
	rt.get_records().emplace_back(pa,va,*reinterpret_cast<uint32_t*>(&s->mem[pa]));
      }
      
    }
    
    if(tb->retire_two_valid and retiretrace) {
      uint64_t va = tb->retire_two_pc;
      uint64_t pa = va;
      if(tb->paging_active) {
	pa = translate(va, tb->page_table_root, true, false);
      }      
      rt.get_records().emplace_back(pa,va,*reinterpret_cast<uint32_t*>(&s->mem[pa]));
    }

    
    if(tb->rob_empty) {
      uint64_t pa = last_retired_pc;
      if(tb->paging_active) {
	pa = translate(last_retired_pc, tb->page_table_root, true, false);
      }
      tip_map[pa]+= 1.0;
    }
    else if(!(tb->retire_valid or tb->retire_two_valid)) {
      uint64_t pa = tb->retire_pc;
      if(tb->paging_active) {
	pa = translate(tb->retire_pc, tb->page_table_root, true, false);
      }	
      tip_map[pa]+= 1.0;
    }
    else {
      assert(tb->retire_valid or tb->retire_two_valid);
      
      double total = static_cast<double>(tb->retire_valid) +
	static_cast<double>(tb->retire_two_valid);
      
      uint64_t pa = tb->retire_pc;
      if(tb->paging_active) {
	pa = translate(tb->retire_pc, tb->page_table_root, true, false);
      }
      tip_map[pa]+= 1.0 / total;
      insn_cnts[pa]++;
      if(tb->retire_two_valid) {
	pa = tb->retire_two_pc;
	if(tb->paging_active) {
	  pa = translate(tb->retire_two_pc, tb->page_table_root, true, false);
	}	
	tip_map[pa]+= 1.0 / total;
	insn_cnts[pa]++;
      }
    }
    //printf("rt.get_records().size() = %zu\n", rt.get_records().size());
    
    if(tb->took_irq) {
      pending_irq = true;
    }

    
    
    if(tb->retire_valid) {
      ++insns_retired;
      last_retire = 0;

      last_retired_pc = tb->retire_pc;

      if(insns_retired >= start_trace_at) {
	globals::log = trace_retirement = true;
      }

      if(((insns_retired % heartbeat) == 0) or trace_retirement ) {
	double w_ipc = static_cast<double>(insns_retired - last_insns_retired) / (cycle - last_cycle);
	double w_mem = (static_cast<double>(mem_reqs-last_mem_reqs)/(insns_retired-last_insns_retired))*1000.0;
	
	if(window) {
	  last_insns_retired = insns_retired;
	  last_cycle = cycle;
	  last_mem_reqs = mem_reqs;
	}
	std::cout << "port a "
		  << " cycle " << cycle
		  << " "
		  << std::hex
		  << tb->retire_pc
		  << std::dec
		  << " "
		  << getAsmString(tb->retire_pc, tb->page_table_root, tb->paging_active)	  
		  << std::fixed
		  << ", " << w_ipc << " IPC "
		  << ", insns_retired "
		  << insns_retired
		  << ", mem pki "
		  << w_mem
		  << ", mispredict pki "
		  << (static_cast<double>(n_mispredicts) / insns_retired) * 1000.0
		  << std::defaultfloat
		  << std::hex
		  << " "
		  << tb->retire_reg_data
		  << std::dec	  
		  <<" \n";
      }
      if(tb->retire_two_valid) {
	++insns_retired;
	last_retired_pc = tb->retire_pc;	
	if(((insns_retired % heartbeat) == 0) or trace_retirement ) {
	  double w_ipc = static_cast<double>(insns_retired - last_insns_retired) / (cycle - last_cycle);
	  double w_mem = (static_cast<double>(mem_reqs-last_mem_reqs)/(insns_retired-last_insns_retired))*1000.0;	  
	  if(window) {
	    last_insns_retired = insns_retired;
	    last_cycle = cycle;
	    last_mem_reqs = mem_reqs;	    
	  }
	  std::cout << "port b "
		    << " cycle " << cycle
		    << " "
		    << std::hex
		    << tb->retire_two_pc
		    << std::dec
		    << " "
		    << getAsmString(tb->retire_two_pc, tb->page_table_root, tb->paging_active)	  	    
		    << std::fixed
		    << ", " << w_ipc << " IPC "
		    << ", insns_retired "
		    << insns_retired
		    << ", mem pki "
		    << w_mem
		    << ", mispredict pki "
		    << (static_cast<double>(n_mispredicts) / insns_retired) * 1000.0
		    << std::defaultfloat
		    << std::hex
		    << " "
		    << tb->retire_reg_two_data
		    << std::dec
		    <<" \n";
	}
      }

      
      if(tb->got_bad_addr) {
	std::cout << "fatal - unaligned address\n";
	break;
      }
       
      
      if(enable_checker and globals::is_alpha) {
	bool mismatch = (tb->retire_pc != ssa->pc);
	if(mismatch) {
	  std::cout << "alpha pc mismatch : rtl " << std::hex << tb->retire_pc
		    << ", sim " << ssa->pc
		    << ", last match " << last_match_pc << std::dec
		    << " at icnt " << insns_retired << "\n";
	  /* the words around the divergence, as the checker sees them (pc taken
	   * as a PA : PALmode / identity-mapped code) */
	  for(uint64_t a = (last_match_pc & ~3UL) - 8; a <= (last_match_pc & ~3UL) + 16; a += 4) {
	    if(a < (1UL << 32)) {
	      uint32_t w = *reinterpret_cast<uint32_t*>(ssa->mem + a);
	      std::cout << std::hex << "  " << a << " : " << w << " " << getAsmString(w, a) << std::dec << "\n";
	    }
	  }
	  std::cout << "  sim palmode " << ssa->palmode << ", rtl took_exc " << static_cast<int>(tb->took_exc)
		    << " cause " << static_cast<int>(tb->took_exc_cause) << "\n";
	  incorrect = true;
	  break;
	}
	execAlpha(ssa);
	bool adiverged = false;
	{
	  if(alpha_gpr_diverged(ssa, s, tb->retire_pc, "")) {
	    adiverged = true;
	  }
	  if(alpha_fpr_diverged(ssa, tb->retire_pc, "")) {
	    adiverged = true;
	  }
	}
	if(adiverged) {
	  incorrect = true;
	  break;
	}
	++n_checks;
	last_check = 0;
	last_match_pc = tb->retire_pc;
      }
      else if( enable_checker) {
	//printf("checking rtl %lx, sim %lx\n", tb->retire_pc, ss->pc);	
	int cnt = 0;
	bool mismatch = (tb->retire_pc != ss->pc), exception = false;
	uint64_t initial_pc = ss->pc;
	
	/* Interrupt detection for the checker: the RTL asynchronously jumps to the
	 * trap vector (mtvec/stvec) while the ISS is still running normal code and did
	 * NOT take a synchronous exception -> the RTL took an interrupt the ISS missed.
	 * Inject the SAME trap into the ISS so it stays in sync. (took_irq is unreliable
	 * here, so detect by the trap-vector landing instead.) */
	if((tb->retire_pc != ss->pc) and
	   (tb->retire_pc == (ss->mtvec & ~3UL) or tb->retire_pc == (ss->stvec & ~3UL))) {
	  ss->cosim_take_irq = true;
	  execRiscv(ss);
	  pending_irq = false;
	  mismatch = (tb->retire_pc != ss->pc);
	  if(mismatch) {
	    printf("irq inject failed: RTL %lx sim %lx mtvec %lx stvec %lx epc %lx\n",
		   (unsigned long)tb->retire_pc, (unsigned long)ss->pc,
		   (unsigned long)ss->mtvec, (unsigned long)ss->stvec, (unsigned long)tb->epc);
	  }
	}
	
	while( (tb->retire_pc != ss->pc) and (cnt < 3)) {
	  std::cout << "did not match, moving checker : RTL "
		    << std::hex << tb->retire_pc
		    << ", sim " << ss->pc
		    << std::dec
		    << " "
		    << " pending irq "
		    << static_cast<int>(tb->pending_irq)
		    << " "
		    << insns_retired
		    << " insns retired\n";
	  
	  execRiscv(ss);
	  exception |= ss->took_exception;
	  cnt++;
	}

	if(mismatch and not(exception)) {
	  std::cout << "mismatch without an exception at icnt " << insns_retired << "\n";
	  std::cout << std::hex << "last match " << std::hex << last_match_pc << std::dec << "\n";
	  std::cout << std::hex << "rtl : " << tb->retire_pc << ", sim : " << initial_pc << std::dec << "\n";
	  std::cout << "irq : " << pending_irq << "\n";
	  break;
	}
	
	if(tb->retire_pc == ss->pc) {
	  execRiscv(ss);
	  
	  bool diverged = false;
	  if(ss->pc == (tb->retire_pc + 4)) {

	    
	    for(int i = 0; i < 32; i++) {
	      if((ss->gpr[i] != s->gpr[i])) {
		/* time/CSR reads legitimately differ (ISS clock != RTL clock): accept the
		 * RTL value instead of flagging a false corruption. */
		if(ss->did_rdtime || ss->did_system) {
		  ss->gpr[i] = s->gpr[i];
		  continue;
		}

		int wrong_bits = __builtin_popcountll(ss->gpr[i] ^ s->gpr[i]);
		++mismatches;
		std::cout << "register " << getGPRName(i)
			  << " does not match : rtl "
			  << std::hex
			  << s->gpr[i]
			  << " simulator "
			  << ss->gpr[i]
			  << std::dec
			  << " bits in difference "
			  << wrong_bits
			  << "\n";
		
		if(wrong_bits == 1) {
		  int b = __builtin_ffsll(ss->gpr[i] ^ s->gpr[i])-1;
		  std::cout << "bit " << b << " differs\n";
		}
		//trace_retirement |= (wrong_bits != 0);
		diverged = true;

		
		//(wrong_bits > 16);
		std::cout << "incorrect "
			  << std::hex
			  << ss->pc 
			  << std::dec
			  << " : "
			  << getAsmString(ss->pc, tb->page_table_root, tb->paging_active)	  	    		  
			  << "\n";
		
	      }
	    }

	    
	  }
	  
	  if(diverged) {
	    incorrect = true;
	    std::cout << "incorrect "
		      << std::hex
		      << tb->retire_pc
		      << std::dec
		      << " : "
		      << getAsmString(tb->retire_pc, tb->page_table_root, tb->paging_active)	  	    		  	      
		      << "\n";
	    for(int i = 0; i < 32; i+=4) {
	      std::cout << "reg "
			<< getGPRName(i)
			<< " = "
			<< std::hex
			<< s->gpr[i]
			<< " reg "
			<< getGPRName(i+1)
			<< " = "
			<< s->gpr[i+1]
			<< " reg "
			<< getGPRName(i+2)
			<< " = "
			<< s->gpr[i+2]
			<< " reg "
			<< getGPRName(i+3)
			<< " = "
			<< s->gpr[i+3]
			<< std::dec <<"\n";
	    }
	    break;
	  }


	  
	  ++n_checks;
	  last_check = 0;
	  last_match_pc =  tb->retire_pc; 
	}
	else {
	  ++last_check;
	  if(last_check > 0) {
	    std::cerr << "no match in " << last_check << " insts, last match : "
		      << std::hex
		      << last_match_pc
		      << " "
		      << getAsmString(last_match_pc, tb->page_table_root, tb->paging_active)	  	    		  	      	      
		      << ", rtl pc =" << tb->retire_pc
		      << ", sim pc =" << ss->pc
		      << std::dec
		      <<"\n";
	    for(int i = 0; i < 32; i+=4) {
	      std::cout << "reg "
			<< getGPRName(i)
			<< " = "
			<< std::hex
			<< s->gpr[i]
			<< " reg "
			<< getGPRName(i+1)
			<< " = "
			<< s->gpr[i+1]
			<< " reg "
			<< getGPRName(i+2)
			<< " = "
			<< s->gpr[i+2]
			<< " reg "
			<< getGPRName(i+3)
			<< " = "
			<< s->gpr[i+3]
			<< std::dec <<"\n";
	    }
	    break;
	  }
	}
      }
      //do       
    }
    
    if(tb->retire_reg_two_valid) {
      rtl_write_arch(s, tb->retire_reg_two_ptr, tb->retire_reg_two_data);
      //if(tb->retire_reg_two_ptr == R_a0) {
      //std::cout << std::hex << "insn two with pc " << tb->retire_two_pc << " updates a0 \n"
      //<< std::dec;
      //}
    }
    

    if(enable_checker && tb->retire_two_valid) {
      if(globals::is_alpha) {
	if(tb->retire_two_pc == ssa->pc) {
	  execAlpha(ssa);
	  bool bdiverged = false;
	  if(alpha_gpr_diverged(ssa, s, tb->retire_two_pc, " (port b)")) {
	    bdiverged = true;
	  }
	  if(alpha_fpr_diverged(ssa, tb->retire_two_pc, " (port b)")) {
	    bdiverged = true;
	  }
	  if(bdiverged) {
	    incorrect = true;
	    break;
	  }
	  ++n_checks;
	  last_check = 0;
	  last_match_pc = tb->retire_two_pc;
	}
	else {
	  std::cout << "alpha pc mismatch (port b) : rtl " << std::hex
		    << tb->retire_two_pc << ", sim " << ssa->pc << std::dec << "\n";
	  incorrect = true;
	  break;
	}
      }
      else if(tb->retire_two_pc == ss->pc) {
	execRiscv(ss);
	++n_checks;
	last_check = 0;
	last_match_pc =  tb->retire_two_pc; 
      }
    }

    if(not(tb->in_flush_mode) and was_in_flush_mode) {
      //int mem_eq = memcmp(ss->mem, s->mem, 1UL<<32);
      //printf("%lx, %lx\n", *(uint64_t*)&s->mem[0xffffe028],  *(uint64_t*)&ss->mem[0xffffe028]);
      //std::cout << "flush completes, mem eq = " << mem_eq << ", cycle " << cycle << "\n";
      //assert(mem_eq == 0);
    }
    was_in_flush_mode = tb->in_flush_mode;
    
    ++last_retire;
    if(last_retire > (1U<<21) && not(tb->in_flush_mode)) {
      std::cout << "in flush mode = " << static_cast<int>(tb->in_flush_mode) << "\n";
      std::cout << "no retire in " << last_retire << " cycles, last retired "
    		<< std::hex
    		<< last_retired_pc
    		<< std::dec
    		<< "\n";
      std::cout << "l1d  state = " << static_cast<int>(tb->l1d_state) << "\n";
      std::cout << "l1i  state = " << static_cast<int>(tb->l1i_state) << "\n";
      std::cout << "l2   state = " << static_cast<int>(tb->l2_state) << "\n";
      std::cout << "mmu  state = " << static_cast<int>(tb->mmu_state) << "\n";      
      std::cout << "core state = " << static_cast<int>(tb->core_state) << "\n";
      std::cout << "rob  ptr   = " << static_cast<int>(tb->rob_ptr) << "\n";
      break;
    }
    if(tb->got_break) {
      std::cout << "got break, epc = " << std::hex << tb->epc << std::dec << "\n";      
      break;
    }

    
    if(tb->got_ud) {
      uint32_t insn = get_insn(tb->epc, s);
      std::cerr << "GOT UD for "
		<< std::hex
		<< tb->epc
		<< " opcode " 
		<< (insn & 127)
		<< std::dec
		<< " "
		<< getAsmString(insn, tb->epc)
		<< "\n";
      break;
    }
    else if(tb->got_bad_addr) {
      uint32_t insn = get_insn(tb->epc, s);
      std::cerr << "GOT VA for "
		<< std::hex
		<< tb->epc
		<< " opcode " 
		<< (insn & 127)
		<< std::dec
		<< " "
		<< getAsmString(insn, tb->epc)
		<< "\n";
      break;
    }
    inflight[tb->inflight]++;
    max_inflight = std::max(max_inflight, static_cast<uint32_t>(tb->inflight));

    //negedge
    tb->mem_rsp_valid = 0;
    tb->mem_req_gnt = 0;

    dram_queue_occupancy += mem_queue.size();
    
    if(tb->mem_req_valid and (mem_queue.size() < mlp)) {
      ++mem_reqs;
      /* RANDOM per-request latency (xorshift, deterministic across machines) when
       * MEM_SEED is set -- perturbs load timing to hunt the shared ~5% flaky load
       * corruption via the checker oracle. Falls back to fixed mem_lat+1. */
      int lat;
      { static uint64_t mls = 0; static bool mli = false; static int lmin=1, lmax=16;
        if(!mli){ mli=true; const char*s=getenv("MEM_SEED");
                  if(getenv("MEM_LAT_MIN")) lmin=atoi(getenv("MEM_LAT_MIN"));
                  if(getenv("MEM_LAT_MAX")) lmax=atoi(getenv("MEM_LAT_MAX"));
                  mls = s ? (uint64_t)strtoull(s,0,0) : 0;
                  if(s) fprintf(stderr,"[memlat] RANDOM xorshift [%d,%d] seed=%llu\n",lmin,lmax,(unsigned long long)mls); }
        if(mls){ mls^=mls<<13; mls^=mls>>7; mls^=mls<<17; lat = lmin + (int)(mls % (uint64_t)(lmax-lmin+1)); }
        else   { lat = mem_lat + 1; } }
      /* clamp reply cycle monotonic so the FIFO delivers in request order (random
       * lat must not let a later req reply before the front -> lost response). */
      int64_t rc = (int64_t)cycle + lat;
      { static int64_t last_rc = -1; if(rc <= last_rc) rc = last_rc + 1; last_rc = rc; }
      mem_reply_cycle = rc;
      tb->mem_req_gnt = 1;
      mem_req_t req(tb->mem_req_opcode==7,
		    tb->mem_req_addr,
		    tb->mem_req_tag,
		    (uint64_t)rc);
      memcpy(req.data, tb->mem_req_store_data, sizeof(int)*4);
      req.mask = tb->mem_req_mask;
      req.uncached = tb->mem_req_uncached;
      /* cacheability is PA<43> alone : fills / writebacks never go there,
       * and an uncached op never goes anywhere else */
      if(req.uncached != ((req.addr >> 43) & 1)) {
	std::cerr << "memory port : addr " << std::hex << req.addr << std::dec
		  << " uncached " << req.uncached << " opcode " << (int)tb->mem_req_opcode
		  << " - cacheability is not PA<43>\n";
	abort();
      }

      //printf("got memory request for address %x of type %d, tag %d, will reply at cycle %lu, now %lu\n",
      //tb->mem_req_addr, tb->mem_req_opcode, tb->mem_req_tag,
      //cycle+lat,
      //cycle);
      
      mem_queue.push(req);
    }
    
    if(not(mem_queue.empty()) and mem_queue.front().reply_cycle ==cycle) {
      last_retire = 0;
      mem_req_t &req = mem_queue.front();
      num_mem_ops++;
      //printf("reply memory request for address %x tag %d\n",
      //req.addr, req.tag);

      if(req.uncached) {
	if(g_plat) {
	  g_plat_s.icnt = cycle;
	  plat_beat(req.addr, req.is_store, reinterpret_cast<uint8_t*>(req.data), req.mask);
	}
	else {
	  g_rtl_dev.beat(req.addr, req.is_store, reinterpret_cast<uint8_t*>(req.data), req.mask);
	}
	if(not(req.is_store)) {
	  memcpy(tb->mem_rsp_load_data, req.data, 16);
	}
      }
      else if(not(req.is_store)) {/*load word */
	for(int i = 0; i < 4; i++) {
	  uint64_t ea = (req.addr + 4*i) & ((1UL<<32)-1);
	  tb->mem_rsp_load_data[i] = mem_r32(s,ea);
	}
	last_load_addr = req.addr;
	assert((req.addr & 0xf) == 0);
	++n_loads;
      }
      else { /* store word */
	for(int i = 0; i < 4; i++) {
	  uint64_t ea = (req.addr + 4*i) & ((1UL<<32)-1);
	  uint32_t m = (req.mask >> (4*i)) & 15;
	  if(m == 15) {
	    mem_w32(s, ea, req.data[i]);
	  }
	  else if(m != 0) {
	    /* partial beat (an uncached store) : only the enabled bytes */
	    uint32_t old = mem_r32(s, ea);
	    uint32_t bm = 0;
	    for(int b = 0; b < 4; b++) {
	      if((m >> b) & 1) {
		bm |= 0xffU << (8*b);
	      }
	    }
	    mem_w32(s, ea, (old & ~bm) | (req.data[i] & bm));
	  }
	}
	last_store_addr = req.addr;
	++n_stores;
      }
      last_addr = req.addr;
      tb->mem_rsp_valid = 1;
      tb->mem_rsp_tag = req.tag;
      mem_queue.pop();
    }

    
    g_dma.step(tb, s->mem, ssa ? ssa->mem : s->mem);

    tb->clk = 0;
    tb->eval();

    if(got_mem_rsp) {
      tb->mem_rsp_valid = 0;
      got_mem_rsp = false;
    }
    
    if(got_monitor) {
      tb->monitor_ack = 0;
      got_monitor = false;
    }
    if(got_putchar) {
      tb->putchar_fifo_pop = 0;
      got_putchar = false;
    }
    ++cycle;
    /* the board's clocked events (the interval timer) run on RTL cycles;
     * its irq_h<5:0> feed ISUM EI<38:33> */
    if(g_plat) {
      g_plat_s.icnt = cycle;
      g_plat->board_tick();
      tb->alpha_eir = g_plat_s.eir & 0x3f;
    }
    /* HW_TOPDOWN: sweep the select; pmu_value is the select of two cycles ago */
    g_pmu_val[(cycle - 2) & 31] = tb->pmu_value;
    tb->pmu_sel = cycle & 31;
    if((cycle & (((1UL<<16) -1))) == 0) {
      //printf("%lu mem ops\n", num_mem_ops);
      mem_txn_log << cycle << "," << num_mem_ops << "\n";
      num_mem_ops = 0;
    }
  }


  tb->final();
  t0 = timestamp() - t0;
  if(g_dma.seq_period != 0) {
    std::cout << "[dma-seq] " << g_dma.seq_n << " sequence writes, last published " << g_dma.seq_pub << "\n";
  }
  if(g_dma.n_cmds != 0) {
    std::cout << "[dma] cmds " << g_dma.n_cmds << " pre " << g_dma.n_pre << " post " << g_dma.n_post
	      << " busy-snoops " << g_dma.n_dummy << " d2-refills " << g_dma.n_d2_hit << " d2-none " << g_dma.n_d2_miss
	      << " read-errors " << g_dma.n_rd_bad << "\n";
  }

  if(enable_checker) {
    int mem_eq = memcmp(globals::is_alpha ? ssa->mem : ss->mem, s->mem, 1UL<<32);
    if(mem_eq != 0 and globals::is_alpha) {
      uint64_t *a = reinterpret_cast<uint64_t*>(ssa->mem);
      uint64_t *b = reinterpret_cast<uint64_t*>(s->mem);
      int shown = 0;
      for(uint64_t i = 0; (i < (1UL<<29)) and (shown < 16); i++) {
	if(a[i] != b[i]) {
	  printf("memdiff %lx : sim %lx rtl %lx\n", i*8, a[i], b[i]);
	  shown++;
	}
      }
    }
    if(globals::is_alpha and not(g_rtl_dev.log.empty() and g_iss_dev.log.empty())) {
      if(uc_logs_equal()) {
	std::cout << "checker I/O equal rtl I/O (" << g_rtl_dev.log.size() << " ops)\n";
      }
      else {
	mem_eq = 1;
      }
    }
    if(g_plat) {
      /* every RTL device read was replayed and every write matched */
      if(g_rtl_io_rd.empty() and g_rtl_io_wr.empty() and g_chk_io_wr.empty()) {
	std::cout << "checker device ops equal rtl device ops (" << g_io_reads << " reads, " << g_io_writes << " writes)\n";
      }
      else {
	std::cout << "device ops left unmatched : rtl reads " << g_rtl_io_rd.size() << ", rtl writes "
		  << g_rtl_io_wr.size() << ", checker writes " << g_chk_io_wr.size() << "\n";
	mem_eq = 1;
      }
    }
    if(mem_eq == 0) {
      std::cout << "checker mem equal rtl mem\n";
    }
    else {
      std::cout << "checker mem does not equal rtl mem\n";
      for(uint64_t p = 0; (p < (1UL<<32)) and verbose; p+=8) {
	uint64_t t0 = *reinterpret_cast<uint64_t*>(ss->mem + p);
	uint64_t t1 = *reinterpret_cast<uint64_t*>(s->mem + p);
	if(t0 != t1) {
	  std::cout << "qword at " << std::hex << p << " does not match SIM "
		    << t0 << " vs RTL " << t1
		    << std::dec << "\n";
	}
      }
    }  
  }
  
  if(!incorrect) {
    std::ofstream out(log_name);
    out << "n_mispredicts = " << n_mispredicts
	<<  ", cycles = " << cycle
	<< ", insns = " << insns_retired
	<< ", n_checks = " << n_checks
	<< "\n";
    out << static_cast<double>(insns_retired) / cycle << " insn per cycle\n";
    uint16_t inflight_med;
    double avg_inflight = histo_mean_median(inflight, inflight_med);
    
    out << insns_retired << " insns retired\n";
    out << insns_allocated << " insns allocated\n";
    out << cycles_in_faulted*2 << " slots in faulted\n";
    out << fetch_stalls << " fetch stalls\n";
    out << mispred_to_restart_cycles << " cycles from mispred detect to restart\n";
    
    uint64_t totalSlots = 2*cycle;
    uint64_t badSpecSlots = insns_allocated - insns_retired + (2*cycles_in_faulted);
    double rr = static_cast<double>(insns_retired)/totalSlots;
    double bs = static_cast<double>(badSpecSlots) / totalSlots;
    double fe = static_cast<double>(fetch_stalls) / totalSlots;
    out << "top-down bb = " << (1.0 - (rr+bs+fe)) << "\n";     
    out << "top-down rr = " << rr << "\n";
    out << "top-down bs = " << bs << "\n";
    out << "top-down fe = " << fe << "\n";
										
		              
    //(SlotsIssued – SlotsRetired + RecoveryBubbles) / TotalSlots
    
    out << "avg insns in ROB = " << avg_inflight << "\n";
    out << "median insns in ROB = " << inflight_med << "\n";
    out << "max inflight = " << max_inflight << "\n";
  

    out << "l1d cache hits = " << tb->l1d_cache_hits << "\n";
    out << "l1d cache accesses = " << tb->l1d_cache_accesses << "\n";
    out << "l1d hit rate = "
	      << 100.0 *(static_cast<double>(tb->l1d_cache_hits) / tb->l1d_cache_accesses)
	      << "\n";
    out << "l1i cache hits = " << tb->l1i_cache_hits << "\n";
    out << "l1i cache accesses = " << tb->l1i_cache_accesses << "\n";
    out << "l1i hit rate = "
	      << 100.0 *(static_cast<double>(tb->l1i_cache_hits) / tb->l1i_cache_accesses)
	      << "\n";
    out << "l1d tlb hits = " << tb->l1d_tlb_hits << "\n";
    out << "l1d tlb accesses = " << tb->l1d_tlb_accesses << "\n";
    out << "l1d tlb hit rate = "
	<<  100.0 *(static_cast<double>(tb->l1d_tlb_hits) /
		    tb->l1d_tlb_accesses) << "\n";
    out << "l1i tlb hits = " << tb->l1i_tlb_hits << "\n";
    out << "l1i tlb accesses = " << tb->l1i_tlb_accesses << "\n";        
    out << "l1i tlb hit rate = "
	<<  100.0 *(static_cast<double>(tb->l1i_tlb_hits) /
		    tb->l1i_tlb_accesses) << "\n";
    
    out << "l2 cache hits = " << tb->l2_cache_hits << "\n";
    out << "l2 cache accesses = " << tb->l2_cache_accesses << "\n";


    out << "branch mispredict rate = "
	      << (static_cast<double>(n_mispredicts)/n_branches)*100.0
	      << "\n";

    out << "mispredicts per kiloinsn = "
	      << (static_cast<double>(n_mispredicts) / insns_retired) * 1000.0
	      << "\n";
    out << n_flush_cycles << " cycles spent flushing caches\n";
    out << n_loads << " cache line loads\n";
    out << n_stores << " cache line stores\n";
    out << l1d_misses << " l1d misses\n";
    out << l1d_insns << " insns access the l1d\n";

    uint64_t total_fetch = 0, total_fetch_cycles = 0;
    for(int i = 0; i < 5; i++) {
      //out << "n_fetch[" << i << "] = " << n_fetch[i] << "\n";
      total_fetch_cycles += n_fetch[i];
      total_fetch += n_fetch[i] * i;
    }
    out << "avg fetch = " << static_cast<double>(total_fetch) / total_fetch_cycles << "\n";
    out << "resteer bubble = " << n_resteer_bubble << "\n";
    out << "front-end queues full = " << n_fq_full << "\n";
    out << "fetch_slots = " << fetch_slots << "\n";
    out << "total_slots = " << (cycle*2) << "\n";
    out << "retire_slots = " << insns_retired << "\n";

    out << "priv[0] = " << priv[0] << "\n";
    out << "priv[1] = " << priv[1] << "\n";
    out << "priv[2] = " << priv[2] << "\n";
    out << "priv[3] = " << priv[3] << "\n";

    out << "avg load lat = "
	<< static_cast<double>(total_load_lat)/n_logged_loads
	<< " cycles\n";

        
    double total_fetch_cap = 0.0;


    uint64_t total_alloc = 0;
    for(int i = 0; i < 3; i++) {
      out << "alloc[" << i << "] = " << n_alloc[i] << "\n";
      total_alloc += i*n_alloc[i];
    }
    out << total_alloc << " total allocated uops\n";
    out << n_int_exec[0] << " cycles where int exec queue is not empty\n";
    out << n_int_exec[1] << " cycles where int exec queue dispatches\n";
    out << n_int2_exec[0] << " cycles where int2 exec queue is not empty\n";
    out << n_int2_exec[1] << " cycles where int2 exec queue dispatches\n";    
    out << n_mem_exec[0] << " cycles where mem exec queue is not empty\n";
    out << n_mem_exec[1] << " cycles where mem exec queue dispatches\n";

    std::cout << "mem queue tput = " << static_cast<double>(n_mem_exec[1]) /  n_mem_exec[0] << "\n";
    
    out << q_full[0] << " cycles with int queue full\n";
    out << q_full[1] << " cycles with mem queue full\n";
    out << dq_empty  << " cycles with an empty decode queue\n";
    out << uq_full   << " cycles with a  full uop queue\n";
    out << n_active << " cycles where the machine is in active state\n";
    out << rob_full << " cycles where the rob is full\n";
  
    double avg_restart = 0.0;
    uint64_t total_restart = 0, accum_restart = 0;
    for(auto &p : restart_distribution) {
      avg_restart += (p.first * p.second);
      total_restart += p.second;
    }
    for(auto &p : restart_distribution) {
      accum_restart += p.second;
      if(accum_restart >= (total_restart/2)) {
	out << p.first << " median flush cycles\n";
	break;
      }
    }
    if(total_restart != 0) {
      out << avg_restart << " cycles spent in pipeline flush\n";
      avg_restart /= total_restart;
      out << total_restart << " times pipeline was flushed\n";
      out << avg_restart << " cycles to flush on avg\n";
      out << restart_distribution.begin()->first << " min cycles to flush\n";
      out << restart_distribution.rbegin()->first << " max cycles to flush\n";
    }
    
    double avg_ds_restart = 0.0;
    uint64_t total_ds_restart = 0, accum_ds_restart = 0;
    for(auto &p : restart_ds_distribution) {
      avg_ds_restart += (p.first * p.second);
      total_ds_restart += p.second;
    }
    for(auto &p : restart_ds_distribution) {
      accum_ds_restart += p.second;
      if(accum_ds_restart >= (total_ds_restart/2)) {
	out << p.first << " median delay slot flush cycles\n";
	break;
      }
    }
    if(total_ds_restart != 0) {
      out << avg_ds_restart << " cycles spent waiting for delay slot in flush\n";
      avg_ds_restart /= total_ds_restart;
      out << avg_ds_restart << " cycles waiting on delay slot on avg\n";
      out << restart_ds_distribution.begin()->first << " min cycles for delay slot\n";
      out << restart_ds_distribution.rbegin()->first << " max cycles for delay slot\n";
    }
    //for(auto &p : fault_distribution) {
    //out << p.first << " faults inflight, " << p.second << " times\n";
    //}
    //for(auto &p : branch_distribution) {
    //out << p.first << " branches inflight, " << p.second << " times\n";
    //}
    //for(auto &p : fault_to_restart_distribution) {
    //out << p.first << " cycles before restart, " << p.second << " times\n";
    //}
    dump_histo(branch_name, mispredicts, s);

  
    
    
    uint64_t total_retire = 0, total_cycle = 0;
    for(auto &p : retire_map) {
      total_retire += p.second;
    }
    for(auto &p : retire_map) {
      total_cycle += (p.first * p.second);
    }

    int median_int_rdy;
    double avg_int_rdy = histo_mean_median(int_sched_rdy_map, median_int_rdy);
    out << "avg int rdy insn = " << avg_int_rdy << "\n";
    out << "median int rdy insn = " << median_int_rdy << "\n";
    
    int median_mem_lat = 0;
    double avg_mem_lat = histo_mean_median(mem_lat_map, median_mem_lat);
    out << "avg mem alloc to complete = " << avg_mem_lat << "\n";
    out << "median mem alloc to complete = " << median_mem_lat << "\n";

    avg_mem_lat = histo_mean_median(non_mem_lat_map, median_mem_lat);
    out << "avg non-mem alloc to complete = " << avg_mem_lat << "\n";
    out << "median non-mem alloc to complete = " << median_mem_lat << "\n";

    avg_mem_lat = histo_mean_median(mispred_lat_map, median_mem_lat);
    out << "avg mispred branch alloc to complete = " << avg_mem_lat << "\n";
    out << "median mispred branch alloc to complete = " << median_mem_lat << "\n";
    
    out << "l1d_reqs = " << l1d_reqs << "\n";
    out << "l1d_acks = " << l1d_acks << "\n";
    out << "l1d_new_reqs = " << l1d_new_reqs << "\n";
    out << "l1d_accept   = " << l1d_accept << "\n";
    out << "avg dram queue length " << (static_cast<double>(dram_queue_occupancy) / cycle) << "\n";
    
    for(size_t i = 0; i < (sizeof(l1d_block_reason)/sizeof(l1d_block_reason[0])); i++) {
      std::cout << l1d_stall_str[i] << " = " << l1d_block_reason[i] << "\n";
    }
    
    out << "l1d_stores = " << l1d_stores << "\n";
    out << "l1d tput = " << (static_cast<double>(l1d_acks) /l1d_reqs) << "\n";
    std::cout << "l1d tput = " << (static_cast<double>(l1d_acks) /l1d_reqs) << "\n";
    std::cout << "l1d_reqs = " << l1d_reqs << "\n";
    std::cout << "l1d_acks = " << l1d_acks << "\n";
    std::cout << "l1d_new_reqs = " << l1d_new_reqs << "\n";
    std::cout << "l1d_accept   = " << l1d_accept << "\n";
    
    
    std::cout << "total_retire = " << total_retire << "\n";
    std::cout << "total_cycle  = " << total_cycle << "\n";
    std::cout << "total ipc    = " << static_cast<double>(total_retire) / total_cycle << "\n";

    std::cout << "mmu walks    = " << count_histo(mmu_walk_lat) << "\n";
    std::cout << "avg mmu lat  = " << avg_histo(mmu_walk_lat) << "\n";

    uint64_t l1i_misses = tb->l1i_cache_accesses -
      tb->l1i_cache_hits;
    uint64_t l1d_misses = tb->l1d_cache_accesses -
      tb->l1d_cache_hits;
    uint64_t l2_misses = tb->l2_cache_accesses -
      tb->l2_cache_hits;    
    
    double l1i_mpki = static_cast<double>(l1i_misses) / (total_retire/1000);
    double l1d_mpki = static_cast<double>(l1d_misses) / (total_retire/1000);
    double l2_mpki = static_cast<double>(l2_misses) / (total_retire/1000);
    double jpki = static_cast<double>(n_mispredicts) / (total_retire/1000);
    std::cout << "l1i misses (rtl) = " << l1i_misses << "\n";
    std::cout << "l1i reqs for l2  = " << l1i_reqs_at_l2 << "\n";

    int median_fault_restart;
    double avg_fault_restart = histo_mean_median(fault_to_restart_distribution, median_fault_restart);    
    std::cout << "jpki         = " << jpki << "\n";
    std::cout << "avg detected fault to restart cycles = " << avg_fault_restart << "\n";
    std::cout << "med detected fault to restart cycles = " << median_fault_restart << "\n";
    std::cout << "l1i mpki     = " << l1i_mpki << "\n";
    std::cout << "l1d mpki     = " << l1d_mpki << "\n";
    std::cout << "l2  mpki     = " << l2_mpki << "\n";        
    std::cout << "l1d accesses = " << tb->l1d_cache_accesses << "\n";

    double port1_util = static_cast<double>(port1_active) / total_cycle;
    double port2_util = static_cast<double>(port2_active) / total_cycle;    
    
    std::cout << "l1d port1 util = " << port1_util << "\n";
    std::cout << "l1d port2 util = " << port2_util << "\n";

    std::cout << "log_l1d_misses                 = " << log_l1d_misses << "\n";
    std::cout << "log_l1d_dirty_misses           = " << log_l1d_dirty_misses <<"\n";
    std::cout << "log_l1d_accesses               = " << log_l1d_accesses << "\n";
    std::cout << "log_l1d_push_miss              = " <<log_l1d_push_miss << "\n";
    std::cout << "log_l1d_push_miss_hit_inflight = " << log_l1d_push_miss_hit_inflight << "\n";
    std::cout << "log_l1d_early_reqs             = " << log_l1d_early_reqs << "\n";
    std::cout << "log_l1d_is_ld_hit              = " << log_l1d_is_ld_hit << "\n";
    std::cout << "log_l1d_is_st_hit              = " << log_l1d_is_st_hit << "\n";
    std::cout << "log_l1d_is_hit_under_miss      = " << log_l1d_is_hit_under_miss << "\n";

    double tip_cycles = 0.0;
    for(auto &p : tip_map) {
      tip_cycles += p.second;
    }
    std::cout << "tip cycles  = " << tip_cycles << "\n";
    dump_tip(tip_name, tip_map, insn_cnts, s);    
    out.close();

    
    //for(auto &p : l1_to_l2_dist) {
    //std::cout << p.first << "," << p.second << "\n";
    //}
    
    std::cout << "l2 states:\n";
    for(auto &p : l2_state) {
      std::cout << "  " << l2_state_names[p.first] << ":" << p.second << "\n";
    }
    std::cout << "port0 sched       " << schedules[0] << "\n";
    std::cout << "port1 sched       " << schedules[1] << "\n";
    std::cout << "port0 sched alloc " << schedules_alloc[0] << "\n";
    std::cout << "port1 sched alloc " << schedules_alloc[1] << "\n";
    
    if(not(rt.empty())) {
      std::ofstream ofs(retire_name);
      boost::archive::binary_oarchive oa(ofs);
      oa << rt;
      std::cout << "rt.get_records().size() = " <<
	rt.get_records().size() << "\n";
    }
  }
  else {
    std::cout << "instructions retired = " << insns_retired << "\n";
  }
  
  if(g_pmu_report) {
    pmu_report();
  }

  std::cout << "simulation took " << t0 << " seconds, " << (insns_retired/t0)
	    << " insns per second\n";


  
  munmap(s->mem, 1UL<<32);
  munmap(ss->mem, 1UL<<32);
  delete s;
  delete ss;
  delete [] insns_delivered;
  if(pl) {
    delete pl;
  }
  //delete tb;
  delete tb;
  exit(EXIT_SUCCESS);
}
