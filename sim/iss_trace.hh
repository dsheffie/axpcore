#ifndef __ISS_TRACE_HH__
#define __ISS_TRACE_HH__

#include <cstdint>
#include <string>

struct alpha_state_t;

/* the ISS drivers' alpha-analyzer outputs (--retiretrace, --mempcs /
 * --memout), shared by alpha_iss and electric-vlasic's es40_iss.  setup
 * checks the options and reads the pc list, arm installs the execAlpha
 * hooks (if any output was asked for), finish writes the files */
bool iss_trace_setup(const std::string &retire_name, const std::string &mempcs_name,
		     const std::string &memout_name, double rt_start, double rt_count);
bool iss_trace_on();
uint64_t iss_trace_start();
void iss_trace_arm(alpha_state_t *s);
bool iss_trace_finish(const alpha_state_t *s, const std::string &retire_name, const std::string &memout_name);

#endif
