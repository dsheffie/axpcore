#include "helper.hh"
#include "interpret.hh"
#include "disassemble.hh"

#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <array>
#include <map>
#include <sstream>
#include <string>

/* alpha disassembler (objdump-style software register names), written
 * from the Alpha AXP Architecture Reference Manual opcode tables and the
 * 21264 HRM for the PAL-reserved hw_* encodings.  feeds the pipetrace
 * (gen_html) and the checker's mismatch reports. */

static const std::array<std::string,32> regNames = {
  "v0", "t0", "t1", "t2", "t3", "t4", "t5", "t6",
  "t7", "s0", "s1", "s2", "s3", "s4", "s5", "fp",
  "a0", "a1", "a2", "a3", "a4", "a5", "t8", "t9",
  "t10", "t11", "ra", "t12", "at", "gp", "sp", "zero"
};

static const std::array<std::string,16> condNames = {
  "f", "un", "eq", "ueq", "olt", "ult", "ole", "ule",
  "sf", "ngle", "seq", "ngl", "lt", "nge", "le", "ngt"
};

const std::string &getCondName(uint32_t c) {
  return condNames[c&15];
}

const std::string &getGPRName(uint32_t r) {
  return regNames[r&31];
}

void disassemble(std::ostream &out, uint32_t inst, uint64_t addr) {
  out << getAsmString(inst,addr);
}

static std::string fpr(uint32_t r) {
  return "$f" + std::to_string(r & 31);
}

static const std::map<uint32_t, std::string> mem_ops = {
  {0x08,"lda"}, {0x09,"ldah"}, {0x0a,"ldbu"}, {0x0b,"ldq_u"},
  {0x0c,"ldwu"}, {0x0d,"stw"}, {0x0e,"stb"}, {0x0f,"stq_u"},
  {0x20,"ldf"}, {0x21,"ldg"}, {0x22,"lds"}, {0x23,"ldt"},
  {0x24,"stf"}, {0x25,"stg"}, {0x26,"sts"}, {0x27,"stt"},
  {0x28,"ldl"}, {0x29,"ldq"}, {0x2a,"ldl_l"}, {0x2b,"ldq_l"},
  {0x2c,"stl"}, {0x2d,"stq"}, {0x2e,"stl_c"}, {0x2f,"stq_c"},
};

static const std::map<uint32_t, std::string> br_ops = {
  {0x30,"br"}, {0x31,"fbeq"}, {0x32,"fblt"}, {0x33,"fble"},
  {0x34,"bsr"}, {0x35,"fbne"}, {0x36,"fbge"}, {0x37,"fbgt"},
  {0x38,"blbc"}, {0x39,"beq"}, {0x3a,"blt"}, {0x3b,"ble"},
  {0x3c,"blbs"}, {0x3d,"bne"}, {0x3e,"bge"}, {0x3f,"bgt"},
};

/* integer operate, keyed by (opcode << 8) | func[11:5] */
static const std::map<uint32_t, std::string> int_ops = {
  {0x1000,"addl"}, {0x1002,"s4addl"}, {0x1009,"subl"}, {0x100b,"s4subl"},
  {0x100f,"cmpbge"}, {0x1012,"s8addl"}, {0x101b,"s8subl"}, {0x101d,"cmpult"},
  {0x1020,"addq"}, {0x1022,"s4addq"}, {0x1029,"subq"}, {0x102b,"s4subq"},
  {0x102d,"cmpeq"}, {0x1032,"s8addq"}, {0x103b,"s8subq"}, {0x103d,"cmpule"},
  {0x1040,"addl/v"}, {0x1049,"subl/v"}, {0x104d,"cmplt"}, {0x1060,"addq/v"},
  {0x1069,"subq/v"}, {0x106d,"cmple"},
  {0x1100,"and"}, {0x1108,"bic"}, {0x1114,"cmovlbs"}, {0x1116,"cmovlbc"},
  {0x1120,"bis"}, {0x1124,"cmoveq"}, {0x1126,"cmovne"}, {0x1128,"ornot"},
  {0x1140,"xor"}, {0x1144,"cmovlt"}, {0x1146,"cmovge"}, {0x1148,"eqv"},
  {0x1161,"amask"}, {0x1164,"cmovle"}, {0x1166,"cmovgt"}, {0x116c,"implver"},
  {0x1202,"mskbl"}, {0x1206,"extbl"}, {0x120b,"insbl"}, {0x1212,"mskwl"},
  {0x1216,"extwl"}, {0x121b,"inswl"}, {0x1222,"mskll"}, {0x1226,"extll"},
  {0x122b,"insll"}, {0x1230,"zap"}, {0x1231,"zapnot"}, {0x1232,"mskql"},
  {0x1234,"srl"}, {0x1236,"extql"}, {0x1239,"sll"}, {0x123b,"insql"},
  {0x123c,"sra"}, {0x1252,"mskwh"}, {0x1257,"inswh"}, {0x125a,"extwh"},
  {0x1262,"msklh"}, {0x1267,"inslh"}, {0x126a,"extlh"}, {0x1272,"mskqh"},
  {0x1277,"insqh"}, {0x127a,"extqh"},
  {0x1300,"mull"}, {0x1320,"mulq"}, {0x1330,"umulh"}, {0x1340,"mull/v"},
  {0x1360,"mulq/v"},
  {0x1c00,"sextb"}, {0x1c01,"sextw"}, {0x1c30,"ctpop"}, {0x1c31,"perr"},
  {0x1c32,"ctlz"}, {0x1c33,"cttz"}, {0x1c34,"unpkbw"}, {0x1c35,"unpkbl"},
  {0x1c36,"pkwb"}, {0x1c37,"pklb"}, {0x1c38,"minsb8"}, {0x1c39,"minsw4"},
  {0x1c3a,"minub8"}, {0x1c3b,"minuw4"}, {0x1c3c,"maxub8"}, {0x1c3d,"maxuw4"},
  {0x1c3e,"maxsb8"}, {0x1c3f,"maxsw4"},
};

/* opcode 0x1c fp <-> int moves : Fa / Ra source, Rc / Fc dest */
static const std::map<uint32_t, std::string> ftoi_ops = {
  {0x70,"ftoit"}, {0x78,"ftois"},
};

/* ieee fp operate (opcode 0x16), keyed by func[10:5] ; func[15:11] is
 * the rounding/trap qualifier, printed raw when nonzero */
static const std::map<uint32_t, std::string> ieee_ops = {
  {0x00,"adds"}, {0x01,"subs"}, {0x02,"muls"}, {0x03,"divs"},
  {0x20,"addt"}, {0x21,"subt"}, {0x22,"mult"}, {0x23,"divt"},
  {0x24,"cmptun"}, {0x25,"cmpteq"}, {0x26,"cmptlt"}, {0x27,"cmptle"},
  {0x2c,"cvtts"}, {0x2f,"cvttq"}, {0x3c,"cvtqs"}, {0x3e,"cvtqt"},
};

/* fp operate (opcode 0x17), keyed by the full 11-bit func */
static const std::map<uint32_t, std::string> fpaux_ops = {
  {0x010,"cvtlq"}, {0x020,"cpys"}, {0x021,"cpysn"}, {0x022,"cpyse"},
  {0x024,"mt_fpcr"}, {0x025,"mf_fpcr"}, {0x02a,"fcmoveq"}, {0x02b,"fcmovne"},
  {0x02c,"fcmovlt"}, {0x02d,"fcmovge"}, {0x02e,"fcmovle"}, {0x02f,"fcmovgt"},
  {0x030,"cvtql"}, {0x130,"cvtql/v"}, {0x530,"cvtql/sv"},
};

static const std::map<uint32_t, std::string> misc_ops = {
  {0x0000,"trapb"}, {0x0400,"excb"}, {0x4000,"mb"}, {0x4400,"wmb"},
  {0x8000,"fetch"}, {0xa000,"fetch_m"}, {0xc000,"rpcc"}, {0xe000,"rc"},
  {0xe800,"ecb"}, {0xf000,"rs"}, {0xf800,"wh64"}, {0xfc00,"wh64en"},
};

static std::string hex(uint64_t v) {
  std::stringstream ss;
  ss << "0x" << std::hex << v;
  return ss.str();
}

/* ieee qualifier : func[10:8] trap mode, func[7:6] rounding (10 = normal) */
static std::string ieee_qual(uint32_t func) {
  static const std::array<std::string,8> trap = {"", "u", "", "", "", "su", "", "sui"};
  static const std::array<std::string,4> rnd = {"c", "m", "", "d"};
  uint32_t t = (func >> 8) & 7;
  std::string q = trap[t] + rnd[(func >> 6) & 3];
  if((t != 0) && trap[t].empty()) {
    q = hex(func >> 6);
  }
  return q.empty() ? "" : ("/" + q);
}

std::string getAsmString(uint32_t inst, uint64_t addr) {
  uint32_t op = inst >> 26;
  uint32_t ra = (inst >> 21) & 31;
  uint32_t rb = (inst >> 16) & 31;
  uint32_t rc = inst & 31;
  int32_t disp16 = static_cast<int16_t>(inst & 0xffff);
  std::stringstream ss;

  if(op == 0x00) {
    ss << "call_pal " << hex(inst & 0x3ffffff);
    return ss.str();
  }
  auto m = mem_ops.find(op);
  if(m != mem_ops.end()) {
    bool fp = (op >= 0x20) && (op <= 0x27);
    ss << m->second << " " << (fp ? fpr(ra) : regNames[ra])
       << ", " << disp16 << "(" << regNames[rb] << ")";
    return ss.str();
  }
  auto b = br_ops.find(op);
  if(b != br_ops.end()) {
    int32_t disp21 = static_cast<int32_t>(inst << 11) >> 11;
    uint64_t tgt = addr + 4 + (static_cast<int64_t>(disp21) << 2);
    bool fp = (op & 0x38) == 0x30 && op != 0x30 && op != 0x34;
    ss << b->second << " " << (fp ? fpr(ra) : regNames[ra]) << ", " << hex(tgt);
    return ss.str();
  }
  switch(op)
    {
    case 0x10:
    case 0x11:
    case 0x12:
    case 0x13:
    case 0x1c: {
      uint32_t func = (inst >> 5) & 0x7f;
      if(op == 0x1c) {
	auto f = ftoi_ops.find(func);
	if(f != ftoi_ops.end()) {
	  ss << f->second << " " << fpr(ra) << ", " << regNames[rc];
	  return ss.str();
	}
      }
      auto i = int_ops.find((op << 8) | func);
      std::string name = (i != int_ops.end()) ? i->second : ("op" + hex(op) + "." + hex(func));
      std::string src2 = ((inst >> 12) & 1) ? std::to_string((inst >> 13) & 0xff) : regNames[rb];
      ss << name << " " << regNames[ra] << ", " << src2 << ", " << regNames[rc];
      return ss.str();
    }
    case 0x14:
    case 0x15:
    case 0x16:
    case 0x17: {
      uint32_t func = (inst >> 5) & 0x7ff;
      std::string name;
      if(op == 0x16) {
	auto i = ieee_ops.find(func & 0x3f);
	name = (i != ieee_ops.end()) ? i->second : ("ieee." + hex(func & 0x3f));
	std::string q = ieee_qual(func);
	if((name == "cvttq") && (q.size() > 1) && ((q[1] == 'u') || (q.substr(1, 2) == "su"))) {
	  /* integer-result convert : trap bit 0 is /v, not /u */
	  q.replace(q.find('u'), 1, "v");
	}
	name += q;
      }
      else if(op == 0x17) {
	auto i = fpaux_ops.find(func);
	name = (i != fpaux_ops.end()) ? i->second : ("fpaux." + hex(func));
      }
      else if(op == 0x14) {
	/* itofs/itoff/itoft take an integer Ra ; the sqrts take Fb */
	if((func & 0x0f) == 0x04) {
	  name = (func == 0x004) ? "itofs" : (func == 0x014) ? "itoff" : (func == 0x024) ? "itoft" : ("itof." + hex(func));
	  ss << name << " " << regNames[ra] << ", " << fpr(rc);
	  return ss.str();
	}
	name = ((func & 0x3f) == 0x0b) ? "sqrts" : ((func & 0x3f) == 0x2b) ? "sqrtt" : ("op14." + hex(func));
	if((func & 0x3f) == 0x0b || (func & 0x3f) == 0x2b) {
	  name += ieee_qual(func);
	}
      }
      else {
	name = "vax." + hex(func);
      }
      ss << name << " " << fpr(ra) << ", " << fpr(rb) << ", " << fpr(rc);
      return ss.str();
    }
    case 0x18: {
      auto i = misc_ops.find(inst & 0xffff);
      std::string name = (i != misc_ops.end()) ? i->second : ("misc." + hex(inst & 0xffff));
      if(name == "rpcc" || name == "rc" || name == "rs") {
	ss << name << " " << regNames[ra];
      }
      else if(name == "fetch" || name == "fetch_m" || name == "ecb" || name == "wh64" || name == "wh64en") {
	ss << name << " (" << regNames[rb] << ")";
      }
      else {
	ss << name;
      }
      return ss.str();
    }
    case 0x1a: {
      static const std::array<std::string,4> jnames = {"jmp", "jsr", "ret", "jsr_coroutine"};
      ss << jnames[(inst >> 14) & 3] << " " << regNames[ra] << ", (" << regNames[rb] << ")";
      return ss.str();
    }
    case 0x19:
      ss << "hw_mfpr " << regNames[ra] << ", " << hex((inst >> 8) & 0xff);
      return ss.str();
    case 0x1d:
      ss << "hw_mtpr " << regNames[rb] << ", " << hex((inst >> 8) & 0xff);
      return ss.str();
    case 0x1e:
      ss << "hw_ret (" << regNames[rb] << ")";
      return ss.str();
    case 0x1b:
    case 0x1f: {
      int32_t disp12 = static_cast<int32_t>(inst << 20) >> 20;
      ss << (op == 0x1b ? "hw_ld" : "hw_st") << "/" << hex((inst >> 12) & 0xf)
	 << " " << regNames[ra] << ", " << disp12 << "(" << regNames[rb] << ")";
      return ss.str();
    }
    default:
      break;
    }
  ss << ".long " << hex(inst);
  return ss.str();
}
