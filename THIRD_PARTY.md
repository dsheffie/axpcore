# Third-party code

axpcore is BSD-3-Clause (`LICENSE`).  These files are other people's work and keep their own terms.

| files | from | license |
|---|---|---|
| `softfloat/` | Berkeley SoftFloat 3e, John R. Hauser, The Regents of the University of California | BSD-3-Clause (`softfloat/COPYING.txt`) |
| `sim/temu_code.{cc,hh}` | TinyEMU, Fabrice Bellard | MIT (in the files) |
| `csmith/setup_paging.h` | xv6, Frans Kaashoek, Robert Morris, Russ Cox, MIT | MIT (in the file) |
| `sim/loadelf.cc`, the tohost / fromhost symbol lookup | riscv-isa-sim `fesvr/elfloader.cc`, The Regents of the University of California | BSD-3-Clause (below) |

`sim/traceTemplate.html` is our own; its layout follows the Pentium 4 pipetrace viewer shown in Doug
Carmean's 2005 Cornell talk.

## riscv-isa-sim

```
Copyright (c) 2010-2017, The Regents of the University of California
(Regents).  All Rights Reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:
1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in the
   documentation and/or other materials provided with the distribution.
3. Neither the name of the Regents nor the
   names of its contributors may be used to endorse or promote products
   derived from this software without specific prior written permission.

IN NO EVENT SHALL REGENTS BE LIABLE TO ANY PARTY FOR DIRECT, INDIRECT,
SPECIAL, INCIDENTAL, OR CONSEQUENTIAL DAMAGES, INCLUDING LOST PROFITS, ARISING
OUT OF THE USE OF THIS SOFTWARE AND ITS DOCUMENTATION, EVEN IF REGENTS HAS
BEEN ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

REGENTS SPECIFICALLY DISCLAIMS ANY WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE. THE SOFTWARE AND ACCOMPANYING DOCUMENTATION, IF ANY, PROVIDED
HEREUNDER IS PROVIDED "AS IS". REGENTS HAS NO OBLIGATION TO PROVIDE
MAINTENANCE, SUPPORT, UPDATES, ENHANCEMENTS, OR MODIFICATIONS.
```
