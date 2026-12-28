#ifndef __ELF64_HH__
#define __ELF64_HH__

#include <cstdint>

/* the little of ELF-64 the loaders read, written from the ELF-64 Object File
 * Format specification (field names are the spec's) */
enum {EI_CLASS = 4, EI_DATA = 5, EI_NIDENT = 16};
enum {ELFCLASS64 = 2, ELFDATA2LSB = 1};
enum {PT_LOAD = 1};
enum {SHT_PROGBITS = 1, SHT_SYMTAB = 2, SHT_NOBITS = 8};
/* binutils emits 0x9026 for alpha; 41 is the "official" value */
enum {EM_ALPHA_OFFICIAL = 41, EM_ALPHA_BINUTILS = 0x9026};

struct Elf64_Ehdr {
  uint8_t e_ident[EI_NIDENT];
  uint16_t e_type;
  uint16_t e_machine;
  uint32_t e_version;
  uint64_t e_entry;
  uint64_t e_phoff;
  uint64_t e_shoff;
  uint32_t e_flags;
  uint16_t e_ehsize;
  uint16_t e_phentsize;
  uint16_t e_phnum;
  uint16_t e_shentsize;
  uint16_t e_shnum;
  uint16_t e_shstrndx;
};

struct Elf64_Phdr {
  uint32_t p_type;
  uint32_t p_flags;
  uint64_t p_offset;
  uint64_t p_vaddr;
  uint64_t p_paddr;
  uint64_t p_filesz;
  uint64_t p_memsz;
  uint64_t p_align;
};

struct Elf64_Shdr {
  uint32_t sh_name;
  uint32_t sh_type;
  uint64_t sh_flags;
  uint64_t sh_addr;
  uint64_t sh_offset;
  uint64_t sh_size;
  uint32_t sh_link;
  uint32_t sh_info;
  uint64_t sh_addralign;
  uint64_t sh_entsize;
};

struct Elf64_Sym {
  uint32_t st_name;
  uint8_t st_info;
  uint8_t st_other;
  uint16_t st_shndx;
  uint64_t st_value;
  uint64_t st_size;
};

static_assert(sizeof(Elf64_Ehdr) == 64, "Elf64_Ehdr is 64 bytes in the file");
static_assert(sizeof(Elf64_Phdr) == 56, "Elf64_Phdr is 56 bytes in the file");
static_assert(sizeof(Elf64_Shdr) == 64, "Elf64_Shdr is 64 bytes in the file");
static_assert(sizeof(Elf64_Sym) == 24, "Elf64_Sym is 24 bytes in the file");

#endif
