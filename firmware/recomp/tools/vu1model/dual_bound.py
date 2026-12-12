#!/usr/bin/env python3
# Company: OHRZ
# Author: mr_pleasant@gmx.de
"""P60-4: upper bounds for two consecutive VU1 pairs in one clock."""

import argparse
from collections import Counter

from vu1pairs import ACC, Pair, fixed, lower_index, read_trace, words


def memory_op(hi, lo):
    major, index = lower_index(lo)
    return not (hi >> 31) and (major in (0, 1, 4, 5) or index in (0x34, 0x35, 0x36, 0x37, 0x3e, 0x3f))


def registers(pair):
    """Whole VF registers and ACC. Ignore integer registers and flags."""
    ok, fs, ft, dest, acc, _ = pair.up
    reads, write, _ = pair.low
    sources = set(reads)
    targets = {write}
    if ok:
        sources.update((fs, ft))
        targets.add(dest)
        if acc:
            sources.add(ACC)
    return sources - {None, 0}, targets - {None, 0}


def bounds(codes, runs, relaxed=False, ports=0, vf=False):
    # Ignore latency. Each bound favours dual issue under the selected port rules.
    total = disjoint = 0
    counts = Counter()
    eligible = {}
    for program, pcs in runs:
        total += len(pcs)
        if program not in eligible:
            code = [words(codes[program], pc) for pc in range(2048)]
            pairs = [Pair(*op) for op in code]
            ok = [not (p.branch or p.flagread or p.kick) if relaxed else not fixed(p, None) for p in pairs]
            memory = [memory_op(*op) for op in code]
            edges = [ok[i] and ok[i+1] and memory[i] + memory[i+1] <= ports for i in range(2047)]
            if vf:
                regs = [registers(p) for p in pairs]
                for i, (_, writes) in enumerate(regs[:-1]):
                    reads_next, writes_next = regs[i+1]
                    if writes & (reads_next | writes_next):
                        edges[i] = False
            eligible[program] = edges
        valid = eligible[program]
        free = 0
        for i, (a, b) in enumerate(zip(pcs, pcs[1:])):
            if b != a + 1 or not valid[a]:
                continue
            counts[program, a] += 1
            # The first available edge gives a maximum disjoint set on a path.
            if i >= free:
                free = i + 2
                disjoint += 1
    return total, disjoint, counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace")
    parser.add_argument("frames", type=int)
    parser.add_argument("--relaxed", action="store_true", help="Permit immediate data, control bits and special units")
    parser.add_argument("--ports", type=int, default=0, choices=[0, 1, 2],
                        help="Memory operations per clock in the relaxed model")
    parser.add_argument("--vf", action="store_true", help="Exclude whole-register VF and ACC RAW and WAW conflicts")
    args = parser.parse_args()
    if args.frames < 1:
        parser.error("Use a positive frame count")
    total, disjoint, counts = bounds(*read_trace(args.trace), relaxed=args.relaxed or args.ports > 0,
                                     ports=args.ports, vf=args.vf)
    if not total:
        parser.error("Empty trace")
    print(f"Pairs: {total}, required savings: {max(0, total - 160_000_000 * args.frames // 60)}")
    print(f"All sites: at most {disjoint} savings ({100 * disjoint / total:.2f}%)")
    print(f"Ideal minimum after dual issue: {(total - disjoint) / (160000 * args.frames):.3f} ms/frame")
    for (program, pc), count in counts.most_common(5):
        print(f"Program {program:016x} PC {pc * 8:04x}: {count} ({100 * count / total:.3f}%)")


if __name__ == "__main__":
    main()
