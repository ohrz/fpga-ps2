#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Copy of a unit set with event counters (KNOWLEDGE K312). Do not use the copy for time
measurements: the counters change the code.

unit-counters.py UNITS_DIR OUT_DIR

The copy counts in ps2_cnt[]:
  0 entries of the hot functions, 1 entries of the slow functions, 2 exits from a hot function to its slow function,
  3 direct guest calls in the hot functions, 4 direct guest calls in the slow functions,
  5 calls of the _pre functions (preemption exits, --preempt-exit), 6 indirect guest calls (call()).
The program ends with std::_Exit, thus a thread in table.cpp writes the counters each 5 s to stderr
("[cnt] <s> s: c0 c1 c2 c3 c4 c5 c6"). It also writes four histograms each 5 s in the working directory. They hold the
counts from the start:
  m15/exit_hist.bin   uint32 for each unit and exit key, index unit << 12 | key
  m15/entry_hist.bin  uint32 for each entry of a hot function, index unit << 12 | entry
  m15/call_hist.bin   uint32 for each target of a direct guest call, index unit << 12 | entry
  m15/addr_hist.bin   uint32 for each MiB of the guest address of a single guard that leaves (loads 0 to 4095,
                      stores 4096 to 8191)
Build the copy with the profile of the original units (gow2-board-build.sh OUT_DIR <build dir> use <profile>).
"""
import glob, os, re, shutil, sys

src, out = sys.argv[1:3]
if os.path.exists(out):
    sys.exit(f'{out} exists')
shutil.copytree(src, out)
call = re.compile(r'(unit_([0-9A-F]{4})\(c, (\d+)u, depth \+ 1u\))')
indirect = re.compile(r'(call\(c, [^;]*, depth \+ 1u\))')


def counted(n):
    return lambda m: f'(++ps2_cnt[{n}], ++ps2_call_hist[(0x{m.group(2)}u << 12) | {m.group(3)}u], {m.group(1)})'

guard = '''extern "C" unsigned long long ps2_cnt[8];
extern "C" unsigned ps2_exit_hist[];
extern "C" unsigned ps2_entry_hist[];
extern "C" unsigned ps2_call_hist[];
extern "C" unsigned ps2_addr_hist[];
#undef PS2_HOT_MISS
#undef PS2_HOT_MISS_ST
#define PS2_HOT_MISS(g, k) if ((g) >= ps2::kRamSize) [[unlikely]] { if (((g) >> 14) != (ps2::kScratchpadBase >> 14)) { ++ps2_addr_hist[(g) >> 20]; PS2_HOT_LEAVE(k) } }
#define PS2_HOT_MISS_ST(g, k) if ((g) >= ps2::kRamSize || ps2::watch_on()) [[unlikely]] { if (ps2::watch_on() || ((g) >> 14) != (ps2::kScratchpadBase >> 14)) { ++ps2_addr_hist[4096u + ((g) >> 20)]; PS2_HOT_LEAVE(k) } }
'''
for f in sorted(glob.glob(f'{out}/unit_*.cpp')):
    t = open(f).read()
    name = os.path.basename(f)[:-4]
    index = int(name[5:], 16)
    t = t.replace('#include "units.hpp"\n', '#include "units.hpp"\n' + guard, 1)
    head_at = t.index(f'\nvoid {name}(PS2_NE Cpu &__restrict c, std::uint32_t entry, std::uint32_t depth) {{\n')
    exit_at = t.index('\nslow_exit:\n', head_at)
    slow_at = t.index(f'\nstatic void {name}_slow(PS2_NE Cpu &c, std::uint32_t entry, std::uint32_t depth) {{\n', exit_at)
    head, hot, mid, slow = t[:head_at], t[head_at:exit_at], t[exit_at:slow_at], t[slow_at:]
    line = f'\nvoid {name}(PS2_NE Cpu &__restrict c, std::uint32_t entry, std::uint32_t depth) {{\n'
    hot = call.sub(counted(3), hot.replace(line, line + f'    ++ps2_cnt[0]; ++ps2_entry_hist[({index}u << 12) | (entry & 4095u)];\n', 1))
    mid = mid.replace('\nslow_exit:\n', f'\nslow_exit:\n    ++ps2_cnt[2]; ++ps2_exit_hist[({index}u << 12) | (entry & 4095u)];\n', 1)
    line = f'\nstatic void {name}_slow(PS2_NE Cpu &c, std::uint32_t entry, std::uint32_t depth) {{\n'
    slow = call.sub(counted(4), slow.replace(line, line + '    ++ps2_cnt[1];\n', 1))
    hot = indirect.sub(r'(++ps2_cnt[6], \1)', hot)
    slow = indirect.sub(r'(++ps2_cnt[6], \1)', slow)
    line = f'static void {name}_pre(PS2_NE Cpu &c, std::uint32_t entry, std::uint32_t depth) {{\n'
    head = head.replace(line, line + '    ++ps2_cnt[5];\n', 1)
    open(f, 'w').write(head + hot + mid + slow)
table = f'{out}/table.cpp'
t = open(table).read()
t = t.replace('#include "units.hpp"\n', '''#include "units.hpp"
#include <chrono>
#include <cstdio>
#include <thread>
extern "C" { unsigned long long ps2_cnt[8]; unsigned ps2_exit_hist[256u << 12]; unsigned ps2_entry_hist[256u << 12]; unsigned ps2_call_hist[256u << 12]; unsigned ps2_addr_hist[8192]; }
namespace {
void write_file(const char *path, const unsigned *data, unsigned count) {
    if (std::FILE *h = std::fopen(path, "wb")) { std::fwrite(data, 4, count, h); std::fclose(h); }
}
struct PrintCounts {
    PrintCounts() {
        std::thread([] {
            for (int s = 5;; s += 5) {
                std::this_thread::sleep_for(std::chrono::seconds(5));
                write_file("m15/exit_hist.bin", ps2_exit_hist, 256u << 12);
                write_file("m15/entry_hist.bin", ps2_entry_hist, 256u << 12);
                write_file("m15/call_hist.bin", ps2_call_hist, 256u << 12);
                write_file("m15/addr_hist.bin", ps2_addr_hist, 8192);
                std::fprintf(stderr, "[cnt] %d s: %llu %llu %llu %llu %llu %llu %llu\\n", s, ps2_cnt[0], ps2_cnt[1], ps2_cnt[2], ps2_cnt[3], ps2_cnt[4], ps2_cnt[5], ps2_cnt[6]);
            }
        }).detach();
    }
} g_print_counts;
}
''', 1)
open(table, 'w').write(t)
print(f'{len(glob.glob(out + "/unit_*.cpp"))} units with counters in {out}')
