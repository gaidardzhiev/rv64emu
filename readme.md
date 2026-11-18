rv64emu
=======

## NAME

rv64emu - RISC-V Linux that runs inside typst compile

## SYNOPSIS

```
typst compile frame.typ out.pdf [--input name=value ...]
typst eval 'query(<res>).first().value' --in rv64.typ --root . [--input name=value ...]
sh boot.sh
sh run.sh
```

## DESCRIPTION

*rv64emu* is an RV64IMAC emulator written in Typst. It boots an unmodified RV64 nommu Linux kernel with an initramfs to a shell. The machine runs while `typst compile` evaluates the document, and nothing else executes. One compile is one frame, the frame runs a fixed number of instructions and prints the console as a page of text, machine state is written into the PDF itself. The next compile reads the previous PDF, restores the state from it, and runs the next frame. PDF is the disk. The core is a M and U mode machine with the C, M, and A extensions, the machine mode CSRs, vectored traps, the CLINT, the PLIC, and a 16550 UART. It follows my Gryphus emulator instruction for instruction, including `mtime` derived from the step count, so a run is deterministic and a frame can be checked against a native build of the same machine.

The only tools are *typst* 0.15.1 or later and a POSIX shell. But a C99 compiler is needed once, to make the device tree.

## BUILDING

There is nothing to build for the emulator. *rv64.typ*, *alu64.typ*, and *rvc.typ* are read by typst as they are.

The device tree is made with:

```
cc -O2 -o tools/mkdtb tools/mkdtb.c
```

and a boot needs three files in *image/*: *kernel.bin*, *rootfs.cpio.gz*, and *typst.dtb*. The device tree must describe the size of the rootfs:

```
size=$(stat -c %s image/rootfs.cpio.gz)
tools/mkdtb image/typst.dtb 1 0x10000000 0x81000000 $size
```

The arguments are the output file, the number of harts, the RAM size, the initrd address, and the initrd size. A fifth optional argument replaces the kernel command line, which is `console=ttyS0 rdinit=/sbin/init` by default.

## OPTIONS

The machine is configured with typst inputs, `--input name=value`.

```
bin=file       Kernel image, loaded at 0x80000000.
dtb=file       Device tree, loaded at 0x80800000.  When given, a0 is 0
               and a1 points to it at reset.
initrd=file    Initramfs, loaded at 0x81000000.
k=n            Loop iterations in this frame.  Each iteration is one
               step, and a step that takes an interrupt counts too.
ram=n          RAM size in bytes.  The default is 268435456.
skip=1         Skip time while the hart waits for an interrupt, so an
               idle frame costs nothing.
keys=string    Bytes to put in the UART receive queue.
prev=file      The previous frame, for a frame after the first.
```

*rv64.typ* attaches the final state to the document as metadata labeled `<res>`. `typst eval` prints it: `pc`, `steps`, the 32 registers, the CSRs (`mstatus`, `mie`, `mip`, `mepc`, `mcause`, `mtval`, `mtvec`, `mscratch`), `mtime`, `mtimecmp`, the console output so far in `out`, and the pages that differ from their load image in `chg`.

## THE FRAME LOOP

A frame is one typst compile of *frame.typ*. It reads *prev.pdf* with `read(path, encoding: none)`, scans the tail of the file as latin-1 text, and takes the state from the document keywords of the form `S:` followed by hex. It runs `k` steps and writes the new state in its own keywords with `#set document(keywords: ...)`. The first frame has no previous file and starts from reset.

Memory is sparse. RAM is 65536 pages of 4 KB, built on first touch from the three images. A frame stores only the pages written since the frame before, plus a small index from page number to the frame that holds its latest copy. A page that no frame wrote is read from the images. A page that an earlier frame wrote is read from that frame's PDF when the instruction first touches it. A boot writes about 16 MB of distinct state across all frames, and each frame carries a small part of it.

Three drivers run the loop, all in POSIX sh:

- *frames.sh* compiles in a loop and copies each output to *prev.pdf*.
- *frames-json.sh* keeps the state in a JSON sidecar written with `typst eval`.
- *watch.sh* starts two `typst watch` processes that read each other's output. Each rewrite of one PDF triggers a compile of the other, so the pair clocks itself and no loop runs.

## BOOTING

```
sh boot.sh
```

compiles frames until the console shows the shell prompt and keeps the last one as *booted.pdf*. A boot takes about 85 million steps.

## RUNNING

```
sh run.sh
```

starts *watch.sh* from *booted.pdf* and opens the screen. Open *screen.pdf* in a viewer that reloads on change, such as zathura, mupdf, or evince.

Keys are bytes appended to *keys.txt*:

```
printf 'ls\n' >> keys.txt
```

Each frame reads *keys.txt*, and its state records how many bytes it has taken. A watcher recompiles when the file changes, so appending a line is typing it. *run.sh* also reads standard input and appends each line, which makes a terminal. An idle shell writes no pages and uses no time, so a frame after a keystroke runs a few thousand steps, enough to echo and to run the command.

## SCREEN

Each frame prints the console as a page of monospace text. The console is the UART transmit stream drawn on a grid of 80 columns and 24 rows with a cursor. Newline, carriage return, backspace, and tab move the cursor, a full line wraps, and the grid scrolls at the bottom row. The same page carries the frame number, `pc`, and the step count.

## MACHINE

```
0x00100000   halt: a store here ends the run
0x02000000   CLINT: msip, mtimecmp, mtime
0x0c000000   PLIC: 31 sources, the UART on source 10
0x10000000   UART, 16550 subset, byte registers
0x80000000   RAM, 256 MB, kernel at the start
0x80800000   device tree
0x81000000   initramfs
```

There is one hart. Interrupts are taken in the order external, software, timer. `wfi` does nothing, or skips time with *skip=1*. There is no MMU. The privilege levels are M and U.

## IMPLEMENTATION

A register is one typst integer holding the 64-bit two's complement value. Typst integers are 64 bits wide and an addition that overflows is an error, so every arithmetic step has two paths. A path for small operands adds directly. The other splits the operands into 32-bit or 16-bit limbs and rebuilds the result. Unsigned comparison flips the sign bit first. `mulhu` is schoolbook multiplication on 16-bit limbs. Division follows the RISC-V rules for a zero divisor and for the most negative value, and truncates toward zero by hand. Compressed instructions are expanded to their 32-bit form by *rvc.typ* before decode. It was compared on all 49152 16-bit patterns. Stores are collected as a word address, a mask, and a value, and applied at the end of the step. A step that traps writes nothing. A page is an array of 1024 words. Pages are read and written inline, because a typst function that takes the page table by value copies it. Blocks of hot instructions are compiled to typst source, `eval`ed, and called, with the registers as local variables. The block cache and a count of how often each block ran are part of the state, so the next frame starts with the same blocks.

## TESTING

The machine is compared with a native build of Gryphus. For each test both run the same number of steps from the same image, and everything is compared: `pc`, the step count, all registers, all CSRs, `mtime`, `mtimecmp`, the UART output, and a checksum of every RAM page that differs from its image. Any difference fails the test.

The tests are

- the real kernel, initramfs, and device tree, for as many steps as time allows;
- directed programs for traps, every CSR, all AMOs, LR and SC, CLINT, PLIC, and UART registers and their width rules, timer, software, and external interrupts, vectored `mtvec`, interrupt priority, UART receive, and U mode;
- random programs with system instructions mixed in;
- random programs of user instructions only;
- every 16-bit pattern through the C decompressor.

A change to the core is also checked by breaking it: seven deliberate faults were each caught by the tests.

## FILES

```
rv64.typ          the machine: runs k steps, attaches the state as <res>
alu64.typ         64-bit arithmetic on 64-bit integers
rvc.typ           C extension decompressor
frame.typ         one frame: state in, state out, screen page
boot.sh           builds booted.pdf
run.sh            starts the watchers and the terminal
watch.sh          two cross-linked typst watch processes
frames.sh         compile loop that copies each output to prev.pdf
frames-json.sh    compile loop with a JSON sidecar
tools/mkdtb.c     writes the device tree
image/            kernel.bin, rootfs.cpio.gz, typst.dtb
COPYING           the GNU General Public License, version 3
```

## SEE ALSO

typst(1), qemu-system-riscv64(1), dtc(1)

## BUGS

There is no MMU and no S mode, so the kernel must be built for nommu.

Floating point is not implemented, as the F and D extensions are absent from the device tree.

A run is as slow as typst evaluation allows. The first boot takes hours, which is why *booted.pdf* exists.

The state in the PDF grows with the number of pages the machine has written. A shell session that writes more memory than the boot did makes a longer chain.

A `typst compile` runs in one process, so one frame cannot use more than one core.

## LICENSE

Copyright (C) 2026 Ivan Gaydardzhiev. *rv64emu* is distributed under the GNU General Public License, version 3 only. See *COPYING*.

## STATUS

Done and checked:

- The core in *rv64.typ*, *alu64.typ*, and *rvc.typ*. It runs the real kernel, initramfs, and device tree from reset.
- It matches Gryphus step for step on the first 3,000,000 steps of the real boot with the original device tree, and on the first 1,000,000 steps with *typst.dtb*, with all 934 and 203 changed pages equal. A run of 1,000,000 steps on a second machine ends at `pc` 0x8022d280, as Gryphus does.
- The directed system tests, 60 random system programs, 51 random user programs, all 49152 compressed patterns, and the seven deliberate faults.
- *tools/mkdtb.c*, whose output for the old names equals the original device tree byte for byte.
- The PDF round trip and the self-clocking pair of watchers, as small spikes that carry a counter, not the machine.

Measured: the plain interpreter runs 14,000 to 24,000 steps per second, and 3,000,000 steps of the real boot take about three and a half minutes. The boot needs about 85 million steps, so the plain core needs hours. The real boot dirties 3996 pages, about 16 MB, by the prompt.

Not done:

- *frame.typ*, the state in the PDF keywords, and the page chain across frames.
- *keys.txt* input, the screen grid, *boot.sh*, *run.sh*, and the drivers for the real machine.
- The block compiler. All numbers for it are estimates.
- The renamed rootfs. The init script still says Gryphus. The device tree is renamed.
- The comparison harness as a sh script. It is not in this tree.
- No boot to the shell prompt has run in typst.
