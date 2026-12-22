#import "JITProbe.h"
#import <Foundation/Foundation.h>
#include <os/proc.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <unistd.h>

#define WINARM_CS_OPS_STATUS 0
#define WINARM_CS_DEBUGGED 0x10000000U

extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);

static bool check_p_traced(void) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    struct kinfo_proc info;
    memset(&info, 0, sizeof(info));
    size_t size = sizeof(info);
    if (sysctl(mib, 4, &info, &size, NULL, 0) != 0) {
        return false;
    }
    return (info.kp_proc.p_flag & P_TRACED) != 0;
}

static bool probe_map_rw_rx(void) {
    const size_t page = (size_t)getpagesize();
    void *ptr = mmap(NULL, page, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (ptr == MAP_FAILED) {
        return false;
    }
    /* Never emit brk #0x69 during passive probing — only test standard mprotect. */
    int rc = mprotect(ptr, page, PROT_READ | PROT_EXEC);
    bool ok = (rc == 0);
    munmap(ptr, page);
    return ok;
}

WinARMJITProbeResult winarm_probe_jit_and_memory(void) {
    WinARMJITProbeResult res;
    memset(&res, 0, sizeof(res));

    uint32_t flags = 0;
    if (csops(getpid(), WINARM_CS_OPS_STATUS, &flags, sizeof(flags)) == 0) {
        res.cs_flags = flags;
        res.cs_debugged = (flags & WINARM_CS_DEBUGGED) != 0;
    }
    res.p_traced = check_p_traced();
    res.physical_memory_bytes = [NSProcessInfo processInfo].physicalMemory;
    if (@available(iOS 13.0, *)) {
        res.available_memory_bytes = (uint64_t)os_proc_available_memory();
    } else {
        res.available_memory_bytes = res.physical_memory_bytes / 2;
    }

    if (@available(iOS 26.0, *)) {
        res.is_ios26_plus = true;
    } else {
        res.is_ios26_plus = false;
    }

    /* Only test mprotect if CS_DEBUGGED or P_TRACED to avoid unnecessary code-signing kills. */
    if (!res.is_ios26_plus && (res.cs_debugged || res.p_traced)) {
        res.map_jit_ok = probe_map_rw_rx();
    } else {
        res.map_jit_ok = res.cs_debugged;
    }
    return res;
}
