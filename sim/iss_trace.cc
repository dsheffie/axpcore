/* iss_trace : see iss_trace.hh */
#include "iss_trace.hh"
#include "alpha_interp.hh"
#include "inst_record.hh"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <unordered_map>
#include <boost/archive/binary_oarchive.hpp>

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
static retire_trace g_rt_trace;
static retire_trace *g_rt = nullptr;
static std::unordered_map<uint64_t, mem_stat_t> g_mem_stats_map;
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

bool iss_trace_setup(const std::string &retire_name, const std::string &mempcs_name,
		     const std::string &memout_name, double rt_start, double rt_count) {
  if(mempcs_name.empty() != memout_name.empty()) {
    fprintf(stderr, "iss_trace: --mempcs and --memout go together\n");
    return false;
  }
  if(!mempcs_name.empty()) {
    FILE *fp = fopen(mempcs_name.c_str(), "r");
    if(fp == nullptr) {
      fprintf(stderr, "iss_trace: can't open %s\n", mempcs_name.c_str());
      return false;
    }
    char line[256];
    while(fgets(line, sizeof(line), fp)) {
      if((line[0] == '#') || (line[0] == '\n')) {
	continue;
      }
      g_mem_stats_map[strtoull(line, nullptr, 16)];
    }
    fclose(fp);
    g_mem_stats = &g_mem_stats_map;
    fprintf(stderr, "iss_trace: mempcs : watching %zu pcs\n", g_mem_stats_map.size());
  }
  g_rt_start = static_cast<uint64_t>(rt_start);
  g_rt_count = (rt_count > 0) ? static_cast<uint64_t>(rt_count) : ~0UL;
  if(!retire_name.empty()) {
    g_rt = &g_rt_trace;
  }
  return true;
}

bool iss_trace_on() {
  return (g_rt != nullptr) || (g_mem_stats != nullptr);
}

uint64_t iss_trace_start() {
  return g_rt_start;
}

void iss_trace_arm(alpha_state_t *s) {
  if(iss_trace_on()) {
    s->exec_hook = trace_exec_hook;
    s->retire_hook = trace_retire_hook;
  }
}

bool iss_trace_finish(const alpha_state_t *s, const std::string &retire_name, const std::string &memout_name) {
  if(g_mem_stats) {
    FILE *fp = fopen(memout_name.c_str(), "w");
    if(fp == nullptr) {
      fprintf(stderr, "iss_trace: can't open %s\n", memout_name.c_str());
      return false;
    }
    fprintf(fp, "# vpc count bytes lo hi stride breaks\n");
    for(auto &p : g_mem_stats_map) {
      const mem_stat_t &m = p.second;
      fprintf(fp, "%lx %lu %u %lx %lx %ld %lu\n", p.first, m.count, m.bytes,
	      m.count ? m.lo : 0UL, m.hi, m.stride, m.breaks);
    }
    fclose(fp);
  }
  if(g_rt) {
    std::ofstream ofs(retire_name, std::ios::binary);
    boost::archive::binary_oarchive oa(ofs);
    oa << g_rt_trace;
    fprintf(stderr, "iss_trace: wrote %zu retire_trace records (icnt %lu..%lu) to %s\n",
	    g_rt_trace.records.size(), g_rt_start, s->icnt, retire_name.c_str());
  }
  return true;
}
