// StikDebug / iOS 26 TXM JIT Script for WinARM (matches QEMU 10.0.12-utm tcg/region.c brk #0x69)
const log = (msg) => console.log(`[WinARM-JIT] ${msg}`);

function main() {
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
                stop.advancePC(4);
                stop.detach();
                break;
            } else if (cmd === 1) {
                if (typeof prepareMemoryRegion === "function") {
                    prepareMemoryRegion(stop.regs.x0, stop.regs.x1);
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
