#ifndef __FAST_ISS_HH__
#define __FAST_ISS_HH__

#include <cstdint>

struct alpha_state_t;
struct es40_board_t;

/* alpha_iss --fast : the board-mode run loop with Bedichek's techniques
 * ("Some Efficient Architecture Simulation Techniques", 1990) - decoded
 * instructions, a software TLB and an event horizon for the board hooks.
 * same results as runAlpha (alpha_interp.cc stays the reference); see
 * fast_iss.cc.  every > 0 prints alpha_state_hash every that many insns. */
void fast_run(alpha_state_t *s, es40_board_t *b, uint64_t every);

/* --state-hash-every : one line "statehash icnt pc hash" to stderr, the
 * same format from both run loops so the streams diff */
uint64_t alpha_state_hash(const alpha_state_t *s);
void alpha_state_hash_print(const alpha_state_t *s);
/* RAM image hash, once at exit */
uint64_t alpha_ram_hash(const alpha_state_t *s);

#endif
