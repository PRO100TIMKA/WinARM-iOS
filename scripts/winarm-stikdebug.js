// StikDebug / iOS 26 TXM JIT Script for WinARM (matches QEMU 10.0.12-utm tcg/region.c brk #0x69)
// Usage:
//   1. Pair your iPhone with StikDebug (one-time via idevice_pair / iLoader) and enable LocalDevVPN.
//   2. Add/select this script for WinARM in StikDebug.
//   3. Launch WinARM via StikDebug -> Enable JIT.

const log = (msg) => console.log(`[WinARM-JIT] ${msg}`);

function main() {
    if (typeof attach === "function") {
        log("Waiting for WinARM JIT region breakpoint (brk #0x69)...");
    }

    // Standard iOS 26 TXM breakpoint hook compatible with QEMU's break_prepare_jit_region():
    //   mov x0, addr
    //   mov x1, len
    //   brk #0x69
    const BRK_PREPARE_REGION = 0x69;
    const BRK_TXM_UNIVERSAL = 0xf00d;

    while (true) {
        const stop = waitForBreakpoint ? waitForBreakpoint() : null;
        if (!stop) break;

        const imm = stop.imm ?? stop.code ?? -1;
        if (imm === BRK_PREPARE_REGION) {
            const addr = stop.regs.x0;
            const len = stop.regs.x1;
            log(`Preparing TXM RX region addr=0x${addr.toString(16)} len=${len}`);
            if (typeof prepareMemoryRegion === "function") {
                prepareMemoryRegion(addr, len);
            }
            stop.advancePC(4);
            stop.resume();
        } else if (imm === BRK_TXM_UNIVERSAL) {
            const cmd = Number(stop.regs.x16);
            if (cmd === 0) {
                log("TXM detach requested");
                stop.advancePC(4);
                stop.detach();
                break;
            } else if (cmd === 1) {
                const addr = stop.regs.x0;
                const len = stop.regs.x1;
                log(`TXM prepare universal region addr=0x${addr.toString(16)} len=${len}`);
                if (typeof prepareMemoryRegion === "function") {
                    prepareMemoryRegion(addr, len);
                }
                stop.advancePC(4);
                stop.resume();
            } else {
                stop.resume();
            }
        } else {
            stop.resume();
        }
    }
}

main();
