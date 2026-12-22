#ifndef WINARM_JIT_PROBE_H
#define WINARM_JIT_PROBE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct WinARMJITProbeResult {
    bool cs_debugged;
    bool p_traced;
    bool map_jit_ok;
    bool is_ios26_plus;
    uint32_t cs_flags;
    uint64_t physical_memory_bytes;
    uint64_t available_memory_bytes;
} WinARMJITProbeResult;

WinARMJITProbeResult winarm_probe_jit_and_memory(void);

#ifdef __cplusplus
}
#endif

#endif
