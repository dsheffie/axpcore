#!/usr/bin/env python3
"""Directed bypass test for alpha : every producer feeding every consumer
operand, at every small distance.  After rv64core's bypass/gen_bypass.py.
Writes one assembly file to stdout.

Each case gets a fresh value V, different on every iteration so a stale
physical register is visible, produces it with one instruction ($5 or $f5) and
consumes it 0 to GAPS[-1] instructions later.  The co-sim checker compares
every retired register, so there are no pass/fail branches here.

  align  an extra nop in front, to move the pair between fetch slots
  late   the producer waits for three multiplies, so the consumer is already
         asleep in its scheduler when the producer completes
Every case runs ITERS times : the first pass only warms the icache.

Only the generated pair (and, in the late cases, the link in front of it) uses
a bypass or a wakeup.  Sources are not computed but loaded from tables made
here, and an mb, which empties the machine, separates each setup step from what
depends on it.  All the late cases come last.  So the first mismatch is in the
case that found it : look its pc up with nm (labels are c_producer__consumer__
gap_align_late).

usage : gen_bypass.py int|fp [k/n]     (k/n : the k-th of n parts)
  gen_bypass.py int > b.S
  alpha-linux-gnu-gcc-10 -mcpu=ev67 -nostdlib -nostartfiles -static \\
    -Wl,-Ttext-segment=0x20000000 -Wl,--section-start=.btab=0x30000000 b.S -o b
  ./axpcore -f b
"""
import random
import struct
import sys

ITERS = 3
N = 256                 # values per table
BASE = 0x30000000       # .btab
M64 = (1 << 64) - 1
random.seed(1)

# ---- tables : 8 bytes an entry, at fixed addresses so addresses are data
tables = []


def table(words):
    tables.append([w if isinstance(w, str) else w & M64 for w in words])
    return BASE + 8 * N * (len(tables) - 1)


def dbits(d):
    return struct.unpack('<Q', struct.pack('<d', d))[0]


def sbits(d):
    w = struct.unpack('<I', struct.pack('<f', d))[0]
    return w | (0xffffffff00000000 if w >> 31 else 0)


SCRATCH = table([0x1234] * N)
SLOTS = table([random.getrandbits(62) for i in range(N)])
# stub i returns to the address in $25
STUBS = table([0x6bf90000 | (0x47ff041f << 32)] * N)
TOHOST = table([0] * N)

# ---- the value sets
INT_SETS = {
    'data': [8 * random.randrange(-(1 << 28) + 1, 1 << 28) | 8 for i in range(N)],
    'slot': [SLOTS + 8 * i for i in range(N)],
    'stub': [STUBS + 8 * i for i in range(N)],
    'fp':   [sbits(random.choice((-1, 1)) * (1024.0 + 4 * i)) for i in range(N)],
}
FP_SETS = {
    'fp':   [random.choice((-1, 1)) * (1024.0 + 4 * i) for i in range(N)],
    'pos':  [1024.0 + 4 * i for i in range(N)],
}
ident = {}


def cells(name, words):
    """addresses of memory cells holding the words"""
    if name not in ident:
        ident[name] = table(words)
    return [ident[name] + 8 * i for i in range(N)]


# ---- integer producers : (source in $0 for V, the instruction, setup)
INT_PRODUCERS = {
    'addq':     (lambda v: v,               'addq $0,0,$5'),
    'addl':     (lambda v: v,               'addl $0,0,$5'),
    'bis':      (lambda v: v,               'bis $31,$0,$5'),
    'sll':      (lambda v: v >> 3,          'sll $0,3,$5'),
    's8addq':   (lambda v: v >> 3,          's8addq $0,$31,$5'),
    'zapnot':   (lambda v: v,               'zapnot $0,255,$5'),
    'extql':    (lambda v: v,               'extql $0,$31,$5'),
    'cmov_new': (lambda v: v,               'cmovne $3,$0,$5'),
    'cmov_old': (lambda v: v,               'cmoveq $0,$8,$5', 'bis $0,$0,$5'),
    'cmov_lit': (lambda v: v,               'cmoveq $0,7,$5', 'bis $0,$0,$5'),
    'mull':     (lambda v: v >> 3,          'mull $0,$11,$5'),
    'mulq':     (lambda v: v >> 3,          'mulq $0,$11,$5'),
    'umulh':    (lambda v: (v & M64) + 1,   'umulh $0,$12,$5'),
    'ldq':      ('cell',                    'ldq $5,0($0)'),
    'ldl':      ('cell',                    'ldl $5,0($0)'),
    'ldq_l':    ('cell',                    'ldq_l $5,0($0)'),
    'stq_c':    (lambda v: SCRATCH,         'stq_c $5,0($0)', 'ldq_l $4,0($10)'),
    'ftoit':    ('fp_t',                    'ftoit $f10,$5'),
    'ftois':    ('fp_s',                    'ftois $f10,$5'),
}
# ---- integer consumers of $5 : (value set, instructions, setup)
INT_CONSUMERS = {
    'alu_a':     ('data', 'addq $5,$8,$6'),
    'alu_b':     ('data', 'subq $8,$5,$6'),
    'alu_ab':    ('data', 'addq $5,$5,$6'),
    'br':        ('data', 'blt $5,2f', 'addq $6,1,$6', '2:'),
    'cmov_cond': ('data', 'cmovlt $5,$8,$6'),
    'cmov_new':  ('data', 'cmovne $3,$5,$6'),
    'cmov_old':  ('data', 'cmoveq $3,$8,$5'),
    'cmov_lito': ('data', 'cmoveq $3,7,$5'),
    'jmp':       ('stub', 'jmp $31,($5)'),
    'ldq_base':  ('slot', 'ldq $6,0($5)'),
    'ldl_base':  ('slot', 'ldl $6,0($5)'),
    'ldt_base':  ('slot', 'ldt $f6,0($5)'),
    'll_base':   ('slot', 'ldq_l $6,0($5)'),
    'st_base':   ('slot', 'stq $8,0($5)', 'ldq $6,0($5)'),
    'st_data':   ('data', 'stq $5,0($10)', 'ldq $6,0($10)'),
    'st_both':   ('slot', 'stq $5,0($5)', 'ldq $6,0($5)'),
    'stc_data':  ('data', 'stq_c $5,0($10)', 'ldq $6,0($10)'),
    'mul_a':     ('data', 'mulq $5,$8,$6'),
    'mul_b':     ('data', 'mulq $8,$5,$6'),
    'itoft':     ('data', 'itoft $5,$f6'),
    'itofs':     ('fp',   'itofs $5,$f6'),
}
# stq_c makes 0 or 1, not an address; stc_data needs the lock to itself
NO_INT = {(p, c) for p in ('stq_c',) for c in INT_CONSUMERS
          if INT_CONSUMERS[c][0] in ('slot', 'stub')}
NO_INT |= {(p, 'stc_data') for p in ('ldq', 'ldl', 'ldq_l', 'stq_c')}

# ---- fp producers : (kind of source, source for V, the instruction, setup)
#  t = $f10 holds the source bits, i = $0 does, m = $0 is the address of them
FP_PRODUCERS = {
    'addt':      ('t', lambda v: dbits(v - 2.0),       'addt $f10,$f9,$f5'),
    'mult':      ('t', lambda v: dbits(v / 2),         'mult $f10,$f9,$f5'),
    'divt':      ('t', lambda v: dbits(v * 2),         'divt $f10,$f9,$f5'),
    'sqrtt':     ('t', lambda v: dbits(v * v),         'sqrtt $f10,$f5'),
    'cvtqt':     ('t', lambda v: int(v),               'cvtqt $f10,$f5'),
    'cvttq':     ('t', lambda v: dbits(float(dbits(v) - ((dbits(v) >> 63) << 64))),
                  'cvttq $f10,$f5'),
    'cvtql':     ('t', lambda v: ((dbits(v) >> 32) & 0xc0000000) | ((dbits(v) >> 29) & 0x3fffffff),
                  'cvtql $f10,$f5'),
    'cmptlt':    ('t', lambda v: dbits(v),             'cmptlt $f31,$f10,$f5'),
    'cpys':      ('t', lambda v: dbits(v),             'cpys $f10,$f10,$f5'),
    'cpysn':     ('t', lambda v: dbits(-v),            'cpysn $f10,$f10,$f5'),
    'fcmov_new': ('t', lambda v: dbits(v),             'fcmovne $f3,$f10,$f5'),
    'fcmov_old': ('t', lambda v: dbits(v),             'fcmoveq $f10,$f8,$f5', 'cpys $f10,$f10,$f5'),
    'ldt':       ('m', lambda v: dbits(v),             'ldt $f5,0($0)'),
    'lds':       ('m', lambda v: sbits(v),             'lds $f5,0($0)'),
    'itoft':     ('i', lambda v: dbits(v),             'itoft $0,$f5'),
    'itofs':     ('i', lambda v: sbits(v),             'itofs $0,$f5'),
}
FP_CONSUMERS = {
    'add_a':      ('fp',  'addt $f5,$f8,$f6'),
    'add_b':      ('fp',  'subt $f8,$f5,$f6'),
    'add_ab':     ('fp',  'addt $f5,$f5,$f6'),
    'mul_a':      ('fp',  'mult $f5,$f8,$f6'),
    'mul_b':      ('fp',  'mult $f8,$f5,$f6'),
    'div_a':      ('fp',  'divt $f5,$f8,$f6'),
    'div_b':      ('fp',  'divt $f8,$f5,$f6'),
    'sqrt':       ('pos', 'sqrtt $f5,$f6'),
    'cvt':        ('fp',  'cvttq $f5,$f6'),
    'cmp_a':      ('fp',  'cmptlt $f5,$f8,$f6'),
    'cmp_b':      ('fp',  'cmptlt $f8,$f5,$f6'),
    'cpys_a':     ('fp',  'cpyse $f5,$f8,$f6'),
    'cpys_b':     ('fp',  'cpys $f8,$f5,$f6'),
    'fcmov_cond': ('fp',  'fcmovlt $f5,$f8,$f6'),
    'fcmov_new':  ('fp',  'fcmovne $f3,$f5,$f6'),
    'fcmov_old':  ('fp',  'fcmoveq $f3,$f8,$f5'),
    'fbr':        ('fp',  'fblt $f5,2f', 'addq $6,1,$6', '2:'),
    'stt_data':   ('fp',  'stt $f5,0($10)', 'ldq $6,0($10)'),
    'sts_data':   ('fp',  'sts $f5,0($10)', 'ldl $6,0($10)'),
    'ftoit':      ('fp',  'ftoit $f5,$6'),
    'ftois':      ('fp',  'ftois $f5,$6'),
}
made = {}


def source(dom, p, vset):
    """table of the producer's sources for every V of the set, and how the
    setup loads it : 'i' into $0, 't' into $f10"""
    key = (dom, p, vset)
    if key not in made:
        if dom == 'fp':
            kind, inv = FP_PRODUCERS[p][0:2]
            vs = FP_SETS[vset]
            if p == 'sqrtt':
                vs = [abs(v) for v in vs]
            words = [inv(v) for v in vs]
            if kind == 'm':
                words = cells((p, vset), words)
            made[key] = (table(words), 't' if kind == 't' else 'i')
        else:
            inv = INT_PRODUCERS[p][0]
            vs = INT_SETS[vset]
            if inv == 'cell':
                made[key] = (table(cells(vset, vs)), 'i')
            elif inv == 'fp_t':
                made[key] = (table(vs), 't')
            elif inv == 'fp_s':
                # $f10 = the register form of the S value whose bits are V
                w = [v & 0xffffffff for v in vs]
                e = [(x >> 23) & 255 for x in w]
                e = [((a & 128) << 3) | (0x380 if not a & 128 and a else 0) | (a & 127)
                     if a != 255 else 0x7ff for a in e]
                made[key] = (table([((x >> 31) << 63) | (a << 52) | ((x & 0x7fffff) << 29)
                                    for x, a in zip(w, e)]), 't')
            else:
                made[key] = (table([inv(v) for v in vs]), 'i')
    return made[key]


n_case = 0


def case(dom, p, c, gap, align, late):
    global n_case
    prods, cons = (FP_PRODUCERS, FP_CONSUMERS) if dom == 'fp' else (INT_PRODUCERS, INT_CONSUMERS)
    prod = prods[p][2:] if dom == 'fp' else prods[p][1:]
    vset, body = cons[c][0], list(cons[c][1:])
    addr, kind = source(dom, p, vset)
    addr += 8 * ((n_case * 37) % (N - ITERS))
    n_case += 1
    hi = (addr + 0x8000) >> 16
    o = ['c_%s__%s__g%d_a%d_l%d:' % (p, c, gap, align, late),
         'ldah $1,%d($31)' % hi,
         'lda $2,%d($31)' % ITERS]
    if c == 'jmp':
        # the stub jumps to $25, the bottom of the loop
        o += ['br $25,1f', 'br $31,3f']
    o += ['1:', 'mb',
          '%s,%d($1)' % ('ldt $f10' if kind == 't' and not late else 'ldq $0',
                         ((addr + 0x8000) & 0xffff) - 0x8000)]
    setup = list(prod[1:])
    if c == 'stc_data':
        setup += ['ldq_l $4,0($10)']
    if setup:
        if kind == 't' and late:
            # the setup wants the source in $f10 too
            o += ['ldt $f10,%d($1)' % (((addr + 0x8000) & 0xffff) - 0x8000)]
        o += ['mb'] + setup
    o += ['subq $2,1,$2', 'lda $1,8($1)', 'mb']
    if late:
        o += ['mulq $0,$3,$0'] * 3
        if kind == 't':
            o += ['itoft $0,$f10']
    o += ['nop'] * align
    o += [prod[0]]
    o += ['xor $%d,$8,$%d' % (16 + i % 3, 16 + i % 3) for i in range(gap)]
    o += body
    if c == 'jmp':
        o += ['addq $6,1,$6']
    o += ['3:', 'bne $2,1b']
    return o


def main():
    dom = sys.argv[1]
    k, n = [int(x) for x in sys.argv[2].split('/')] if len(sys.argv) > 2 else (0, 1)
    prods, cons, skip = ((FP_PRODUCERS, FP_CONSUMERS, set()) if dom == 'fp' else
                         (INT_PRODUCERS, INT_CONSUMERS, NO_INT))
    gaps = (0, 1, 2, 3, 4, 6, 8, 10, 12, 14) if dom == 'fp' else range(9)
    out = ['.set noat', '.set noreorder', '.set nomacro', '.arch ev67', '.text', '.globl _start',
           '_start:', 'lda $3,1($31)', 'lda $8,0x123($31)', 'lda $11,8($31)', 'lda $12,-1($31)',
           'ldah $10,%d($31)' % (BASE >> 16), 'lda $6,0($31)', 'ldah $7,%d($31)' % (BASE >> 16),
           'lda $16,0($31)', 'lda $17,0($31)', 'lda $18,0($31)', 'mb']
    # fp constants : $f3 = 1.0, $f8 = 1.5, $f9 = 2.0
    consts = table([dbits(1.0), dbits(1.5), dbits(2.0)] + [0] * (N - 3))
    out += ['ldt $f3,%d($7)' % (consts - BASE), 'ldt $f8,%d($7)' % (consts - BASE + 8),
            'ldt $f9,%d($7)' % (consts - BASE + 16), 'cpys $f31,$f31,$f6', 'mb']
    for late in (0, 1):
        for i, p in enumerate(prods):
            if i % n != k:
                continue
            for c in cons:
                if (p, c) in skip:
                    continue
                for gap in gaps:
                    for align in (0, 1):
                        out += case(dom, p, c, gap, align, late)
    # exit : tohost = 1
    out += ['done:', 'mb', 'stq $3,%d($7)' % (TOHOST - BASE), 'mb', 'call_pal 0xb0', '9: br $31,9b',
            '.globl tohost', 'tohost = %#x' % TOHOST, '.globl fromhost', 'fromhost = tohost + 64',
            '.section .btab,"aw",@progbits', '.align 13']
    for t in tables:
        out += ['.quad ' + ','.join('%#x' % w for w in t)]
    out += ['# %d cases' % n_case]
    print('\n'.join(out))


main()
