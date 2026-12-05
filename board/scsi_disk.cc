/* SCSI-2 direct-access disk behind the 53C810's virtual target : see
 * scsi_disk.hh.  command set and sense codes from the SCSI-2 standard
 * (X3.131-1994), only what the ES40 operating systems issue. */
#include "scsi_disk.hh"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

enum {
  SK_NO_SENSE = 0x0, SK_ILLEGAL_REQUEST = 0x5, SK_MISCOMPARE = 0xe,
};
enum {
  ASC_INVALID_OPCODE = 0x20, ASC_LBA_OUT_OF_RANGE = 0x21, ASC_INVALID_FIELD_IN_CDB = 0x24,
  ASC_LUN_NOT_SUPPORTED = 0x25, ASC_MISCOMPARE_VERIFY = 0x1d,
};
static const uint8_t ST_GOOD = 0x00;
static const uint8_t ST_CHECK = 0x02;
/* logical geometry reported by MODE SENSE pages 3/4 : nothing reads it back as
 * the real layout (the image already carries its disklabel) */
static const uint32_t GEOM_HEADS = 16;
static const uint32_t GEOM_SPT = 64;

static uint32_t be16(const uint8_t *p) {
  return (static_cast<uint32_t>(p[0]) << 8) | p[1];
}
static uint32_t be32(const uint8_t *p) {
  return (static_cast<uint32_t>(p[0]) << 24) | (static_cast<uint32_t>(p[1]) << 16) |
    (static_cast<uint32_t>(p[2]) << 8) | p[3];
}
static void put_be16(uint8_t *p, uint32_t v) {
  p[0] = v >> 8;
  p[1] = v;
}
static void put_be32(uint8_t *p, uint32_t v) {
  p[0] = v >> 24;
  p[1] = v >> 16;
  p[2] = v >> 8;
  p[3] = v;
}

bool scsi_disk_t::attach(const char *fn) {
  int fd = open(fn, O_RDONLY);
  if(fd < 0) {
    fprintf(stderr, "scsi_disk: cannot open disk image %s\n", fn);
    return false;
  }
  struct stat st;
  fstat(fd, &st);
  void *p = mmap(nullptr, st.st_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_NORESERVE, fd, 0);
  close(fd);
  if(p == MAP_FAILED) {
    fprintf(stderr, "scsi_disk: cannot map disk image %s\n", fn);
    return false;
  }
  img = static_cast<uint8_t *>(p);
  blocks = st.st_size / 512;
  /* the identity the Tru64 installation on ES40-Emu's 53C810 recorded
   * (SRM : "dka0.0.0.3.0 DKA0 RZ58 2000") */
  snprintf(vendor, sizeof(vendor), "%-8s", "DEC");
  snprintf(product, sizeof(product), "%-16s", "RZ58     (C) DEC");
  snprintf(rev, sizeof(rev), "%-4s", "2000");
  serial = "SRL0000";
  set_sense(SK_NO_SENSE, 0, 0);
  return true;
}

void scsi_disk_t::set_sense(uint8_t key, uint8_t asc, uint8_t ascq) {
  memset(sense, 0, sizeof(sense));
  sense[0] = 0x70;     /* current error, fixed format */
  sense[2] = key;
  sense[7] = 10;       /* additional sense length */
  sense[12] = asc;
  sense[13] = ascq;
}

void scsi_disk_t::check(scsi_cmd_t &c, uint8_t key, uint8_t asc, uint8_t ascq) {
  set_sense(key, asc, ascq);
  c.data.clear();
  c.data_out = false;
  c.status = ST_CHECK;
}

bool scsi_disk_t::range_ok(scsi_cmd_t &c, uint64_t lba, uint64_t n) {
  if((lba > blocks) || (n > blocks - lba)) {
    check(c, SK_ILLEGAL_REQUEST, ASC_LBA_OUT_OF_RANGE, 0);
    return false;
  }
  return true;
}

/* standard data (SCSI-2 8.2.5.1) : bytes 0-7 as ES40-Emu presents its RZ58
 * (version 2, response format 2, byte 6 = 04h, byte 7 = 60h); a LUN with no
 * device answers peripheral qualifier 3 / type 1Fh with the same body.  EVPD :
 * page 00h lists 00h and 80h, page 80h is the unit serial number. */
void scsi_disk_t::inquiry(scsi_cmd_t &c) {
  uint32_t alloc = c.cdb[4];
  std::vector<uint8_t> &d = c.data;
  if(c.cdb[1] & 0x02) {   /* CmdDt (SCSI-3) */
    check(c, SK_ILLEGAL_REQUEST, ASC_INVALID_FIELD_IN_CDB, 0);
    return;
  }
  uint8_t pdt = (c.lun != 0) ? 0x7f : 0x00;
  if(c.cdb[1] & 0x01) {
    switch(c.cdb[2])
      {
      case 0x00:
	d = {pdt, 0x00, 0x00, 0x02, 0x00, 0x80};
	break;
      case 0x80:
	d = {pdt, 0x80, 0x00, static_cast<uint8_t>(serial.size())};
	d.insert(d.end(), serial.begin(), serial.end());
	break;
      default:
	check(c, SK_ILLEGAL_REQUEST, ASC_INVALID_FIELD_IN_CDB, 0);
	return;
      }
  }
  else {
    d.assign(36, 0);
    d[0] = pdt;
    d[2] = 0x02;
    d[3] = 0x02;
    d[4] = 31;
    d[6] = 0x04;
    d[7] = 0x60;
    memcpy(&d[8], vendor, 8);
    memcpy(&d[16], product, 16);
    memcpy(&d[32], rev, 4);
  }
  if(d.size() > alloc) {
    d.resize(alloc);
  }
  c.status = ST_GOOD;
}

/* MODE SENSE(6)/(10) (SCSI-2 8.2.10, pages 8.3.3) : one block descriptor
 * unless DBD, pages 01h error recovery, 03h format, 04h rigid geometry, 08h
 * caching (write cache off), 0Ah control, 3Fh = all.  PC = 1 (changeable)
 * reports no changeable fields; default and saved read as current. */
void scsi_disk_t::mode_sense(scsi_cmd_t &c, bool ten) {
  bool dbd = (c.cdb[1] & 0x08) != 0;
  uint8_t pc = c.cdb[2] >> 6;
  uint8_t page = c.cdb[2] & 0x3f;
  uint32_t alloc = ten ? be16(&c.cdb[7]) : c.cdb[4];
  uint32_t hdr = ten ? 8 : 4;
  std::vector<uint8_t> &d = c.data;
  d.assign(hdr, 0);
  if(!dbd) {
    uint8_t bd[8] = {0};
    uint32_t nb = (blocks > 0xffffff) ? 0xffffff : static_cast<uint32_t>(blocks);
    bd[1] = nb >> 16;
    bd[2] = nb >> 8;
    bd[3] = nb;
    bd[6] = 512 >> 8;
    d.insert(d.end(), bd, bd + 8);
  }
  uint32_t cyl = static_cast<uint32_t>(blocks / (GEOM_HEADS * GEOM_SPT));
  bool any = false;
  for(uint8_t pg : {0x01, 0x03, 0x04, 0x08, 0x0a}) {
    if((page != 0x3f) && (page != pg)) {
      continue;
    }
    std::vector<uint8_t> p;
    switch(pg)
      {
      case 0x01:
	p.assign(12, 0);
	break;
      case 0x03:
	p.assign(24, 0);
	if(pc != 1) {
	  put_be16(&p[10], GEOM_SPT);
	  put_be16(&p[12], 512);
	  put_be16(&p[14], 1);
	  p[20] = 0x40;   /* HSEC */
	}
	break;
      case 0x04:
	p.assign(24, 0);
	if(pc != 1) {
	  p[2] = cyl >> 16;
	  p[3] = cyl >> 8;
	  p[4] = cyl;
	  p[5] = GEOM_HEADS;
	  put_be16(&p[20], 5400);
	}
	break;
      case 0x08:
	p.assign(12, 0);
	break;
      default:
	p.assign(8, 0);
	break;
      }
    p[0] = pg;
    p[1] = static_cast<uint8_t>(p.size() - 2);
    d.insert(d.end(), p.begin(), p.end());
    any = true;
  }
  if(!any) {
    check(c, SK_ILLEGAL_REQUEST, ASC_INVALID_FIELD_IN_CDB, 0);
    return;
  }
  if(ten) {
    put_be16(&d[0], static_cast<uint32_t>(d.size() - 2));
    d[7] = dbd ? 0 : 8;
  }
  else {
    d[0] = static_cast<uint8_t>(d.size() - 1);
    d[3] = dbd ? 0 : 8;
  }
  if(d.size() > alloc) {
    d.resize(alloc);
  }
  c.status = ST_GOOD;
}

void scsi_disk_t::command_exec(scsi_cmd_t &c) {
  const uint8_t *cdb = c.cdb;
  c.data.clear();
  c.data_out = false;
  c.status = ST_GOOD;
  uint8_t op = cdb[0];
  /* a LUN with no device : INQUIRY answers (qualifier 3), REQUEST SENSE
   * reports LOGICAL UNIT NOT SUPPORTED with GOOD status, anything else is
   * CHECK CONDITION with that sense (SCSI-2 7.5.3) */
  if(c.lun != 0) {
    if(op == 0x12) {
      inquiry(c);
      return;
    }
    set_sense(SK_ILLEGAL_REQUEST, ASC_LUN_NOT_SUPPORTED, 0);
    if(op == 0x03) {
      c.data.assign(sense, sense + sizeof(sense));
      if(c.data.size() > cdb[4]) {
	c.data.resize(cdb[4]);
      }
      return;
    }
    c.status = ST_CHECK;
    return;
  }
  switch(op)
    {
    case 0x00: /* TEST UNIT READY */
    case 0x1b: /* START STOP UNIT */
    case 0x1e: /* PREVENT ALLOW MEDIUM REMOVAL */
    case 0x35: /* SYNCHRONIZE CACHE : no cache */
      return;
    case 0x03: /* REQUEST SENSE : allocation length 0 transfers nothing (SCSI-2 8.2.14) */
      c.data.assign(sense, sense + sizeof(sense));
      if(c.data.size() > cdb[4]) {
	c.data.resize(cdb[4]);
      }
      set_sense(SK_NO_SENSE, 0, 0);
      return;
    case 0x12: /* INQUIRY */
      inquiry(c);
      return;
    case 0x25: { /* READ CAPACITY : last block, block length */
      c.data.assign(8, 0);
      uint64_t last = blocks ? (blocks - 1) : 0;
      put_be32(&c.data[0], (last > 0xffffffffUL) ? 0xffffffffU : static_cast<uint32_t>(last));
      put_be32(&c.data[4], 512);
      return;
    }
    case 0x08:   /* READ(6) : 21-bit LBA, length 0 = 256 blocks */
    case 0x28: { /* READ(10) : length 0 = no transfer */
      uint64_t lba = (op == 0x08) ? (((cdb[1] & 0x1f) << 16) | (cdb[2] << 8) | cdb[3]) : be32(&cdb[2]);
      uint64_t n = (op == 0x08) ? (cdb[4] ? cdb[4] : 256) : be16(&cdb[7]);
      if(!range_ok(c, lba, n)) {
	return;
      }
      c.data.assign(img + lba * 512, img + (lba + n) * 512);
      return;
    }
    case 0x0a:   /* WRITE(6) */
    case 0x2a: { /* WRITE(10) */
      uint64_t lba = (op == 0x0a) ? (((cdb[1] & 0x1f) << 16) | (cdb[2] << 8) | cdb[3]) : be32(&cdb[2]);
      uint64_t n = (op == 0x0a) ? (cdb[4] ? cdb[4] : 256) : be16(&cdb[7]);
      if(!range_ok(c, lba, n)) {
	return;
      }
      c.data_out = true;
      c.data.assign(n * 512, 0);
      return;
    }
    case 0x2f: { /* VERIFY(10) : BytChk compares the DATA OUT bytes, else a no-op */
      uint64_t lba = be32(&cdb[2]);
      uint64_t n = be16(&cdb[7]);
      if(!range_ok(c, lba, n)) {
	return;
      }
      if(cdb[1] & 0x02) {
	c.data_out = true;
	c.data.assign(n * 512, 0);
      }
      return;
    }
    case 0x1a: /* MODE SENSE(6) */
      mode_sense(c, false);
      return;
    case 0x5a: /* MODE SENSE(10) */
      mode_sense(c, true);
      return;
    case 0x15:   /* MODE SELECT(6) : parameters accepted and ignored */
    case 0x55: { /* MODE SELECT(10) */
      uint32_t n = (op == 0x15) ? cdb[4] : be16(&cdb[7]);
      if(n) {
	c.data_out = true;
	c.data.assign(n, 0);
      }
      return;
    }
    default:
      fprintf(stderr, "scsi_disk: unsupported opcode %02x -> ILLEGAL REQUEST\n", op);
      check(c, SK_ILLEGAL_REQUEST, ASC_INVALID_OPCODE, 0);
      return;
    }
}

/* the DATA OUT bytes have all been gathered into c.data */
void scsi_disk_t::write_exec(scsi_cmd_t &c) {
  const uint8_t *cdb = c.cdb;
  c.status = ST_GOOD;
  switch(cdb[0])
    {
    case 0x0a: {
      uint64_t lba = ((cdb[1] & 0x1f) << 16) | (cdb[2] << 8) | cdb[3];
      memcpy(img + lba * 512, c.data.data(), c.data.size());
      break;
    }
    case 0x2a:
      memcpy(img + static_cast<uint64_t>(be32(&cdb[2])) * 512, c.data.data(), c.data.size());
      break;
    case 0x2f:
      if(memcmp(img + static_cast<uint64_t>(be32(&cdb[2])) * 512, c.data.data(), c.data.size()) != 0) {
	check(c, SK_MISCOMPARE, ASC_MISCOMPARE_VERIFY, 0);
      }
      break;
    default:
      break;
    }
  c.data.clear();
}

/* debug : SCSI_CDB_TRACE=<file> logs every command, one line each :
 *   I|O lun cdb-hex status bytes fnv64-of-data
 * DATA IN commands are logged when command() has built the data, DATA OUT
 * ones when write_done() has the gathered bytes (a replay checks both) */
static FILE *cdb_trace() {
  static FILE *const f = getenv("SCSI_CDB_TRACE") ? fopen(getenv("SCSI_CDB_TRACE"), "w") : nullptr;
  return f;
}

static void cdb_log(char dir, const scsi_cmd_t &c, const std::vector<uint8_t> &data) {
  FILE *f = cdb_trace();
  if(f == nullptr) {
    return;
  }
  uint64_t h = 0xcbf29ce484222325ULL;
  for(uint8_t b : data) {
    h = (h ^ b) * 0x100000001b3ULL;
  }
  fprintf(f, "%c %d ", dir, c.lun);
  for(int i = 0; i < c.cdb_len; i++) {
    fprintf(f, "%02x", c.cdb[i]);
  }
  fprintf(f, " %02x %zu %016llx\n", c.status, data.size(), static_cast<unsigned long long>(h));
  fflush(f);
}

void scsi_disk_t::command(scsi_cmd_t &c) {
  command_exec(c);
  if(!c.data_out) {
    cdb_log('I', c, c.data);
  }
}

void scsi_disk_t::write_done(scsi_cmd_t &c) {
  std::vector<uint8_t> d = c.data;
  write_exec(c);
  cdb_log('O', c, d);
}
