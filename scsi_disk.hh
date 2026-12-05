#ifndef __SCSI_DISK_HH__
#define __SCSI_DISK_HH__

#include <cstdint>
#include <string>
#include <vector>

/* the "disk" half of the SCSI split (electric-vlasic docs/es40/scsi-53c810.md) :
 * it sees only CDBs, data buffers and status, never the bus, the controller or
 * guest memory.  in the FPGA this is the ARM servicer working against an image
 * file; here it is the same decode against an mmap'd image.
 *
 * one command at a time : command() decodes the CDB.  a DATA IN command leaves
 * its bytes in c.data and its status in c.status; a DATA OUT command sizes
 * c.data (the bytes the target must gather) and write_done() then consumes them
 * and sets the status.  a command with no data phase has c.data empty. */
struct scsi_cmd_t {
  int lun;
  uint8_t cdb[16];
  int cdb_len;
  bool data_out;              /* data phase direction : initiator -> disk */
  std::vector<uint8_t> data;  /* DATA IN bytes, or the DATA OUT bytes gathered */
  uint8_t status;             /* SCSI status byte (0 GOOD, 2 CHECK CONDITION) */
};

struct scsi_disk_t {
  /* the image : MAP_PRIVATE | MAP_NORESERVE, so writes stay in memory and the
   * file is never modified (as the IDE disk) */
  uint8_t *img = nullptr;
  uint64_t blocks = 0;        /* 512-byte logical blocks */
  /* INQUIRY identity.  Tru64 V5 names disks by WWID, built from vendor, product
   * and the VPD page 80h serial number; the installed image recorded
   * SCSI-WWID:0410001f:"DEC     RZ58     (C) DECSRL0000", so these must match */
  char vendor[9];
  char product[17];
  char rev[5];
  std::string serial;
  /* the pending sense (fixed format, SCSI-2 8.2.14), reported and cleared by
   * the next REQUEST SENSE */
  uint8_t sense[18];

  bool attach(const char *fn);
  void command(scsi_cmd_t &c);
  void write_done(scsi_cmd_t &c);
private:
  void command_exec(scsi_cmd_t &c);
  void write_exec(scsi_cmd_t &c);
public:

  void set_sense(uint8_t key, uint8_t asc, uint8_t ascq);
  void check(scsi_cmd_t &c, uint8_t key, uint8_t asc, uint8_t ascq);
  void inquiry(scsi_cmd_t &c);
  void mode_sense(scsi_cmd_t &c, bool ten);
  bool range_ok(scsi_cmd_t &c, uint64_t lba, uint64_t n);
};

#endif
