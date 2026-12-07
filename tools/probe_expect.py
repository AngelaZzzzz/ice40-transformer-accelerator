"""Expected output of the MCU's MODE_PROBE (mcu/src/probe.c) and a
comparison with a captured log.

For k = 1 to N - 1 the firmware runs instructions 0 to k - 1 of the model
program, then a probe: the program's output MATVEC with its source set to
the destination of instruction k - 1 and its column count to the number of
values that instruction wrote (at most 64; register 0 and 64 after a
KVSTORE). This script runs the same programs in the instruction-level
simulator, BOS at position 0, and prints the expected PROBE lines, or,
given the Debug Terminal log, the first instruction whose probe differs.

Usage (from the repository root):
    python tools/probe_expect.py              # print the expected lines
    python tools/probe_expect.py probe.log    # compare with a log
"""

import re
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "model"))

from assembler import assemble  # noqa: E402
from isa import OPS, decode, encode  # noqa: E402
from isa_sim import Machine  # noqa: E402
from quantize import load_params, quantize  # noqa: E402

BOS = 26
N_SCORES = 27
MAX_COLS = 64

# ------------------------------------------------------------------------------
# Expected lines
# ------------------------------------------------------------------------------


def written(ins: dict) -> int:
    """Number of vector-register values an instruction writes.

    Args:
        ins: Decoded instruction.

    Returns:
        Value count.
    """
    if ins["op"] == "MATVEC":
        return ins["rows"]
    if ins["op"] == "SOFTMAX":
        return 16
    return ins["cols"]


def probe_word(last: dict, prev: dict) -> tuple[int, int, int]:
    """The probe instruction placed after prev.

    Args:
        last: The program's last instruction before HALT.
        prev: The instruction the probe follows.

    Returns:
        Instruction word, source and column count.
    """
    kv = prev["op"] == "KVSTORE"
    src = 0 if kv else prev["dst"]
    cols = MAX_COLS if kv else min(written(prev), MAX_COLS)
    word = encode(last["op"], src, last["dst"], last["base"], last["rows"],
                  cols, last["shift"], last["flags"])
    return word, src, cols


def expected() -> list[dict]:
    """Simulate every probe step.

    Returns:
        One record per k: k, op, src, cols and the 27 scores.
    """
    qm = quantize(load_params())
    prog = assemble(qm)
    instrs = [decode(w) for w in prog]
    n = next(i for i, ins in enumerate(instrs) if ins["op"] == "HALT")
    rows = []
    for k in range(1, n):
        word, src, cols = probe_word(instrs[n - 1], instrs[k - 1])
        machine = Machine(qm, prog[:k] + [word, 0])
        scores = machine.run(BOS, 0)[:N_SCORES]
        rows.append({"k": k, "op": OPS[instrs[k - 1]["op"]],
                     "name": instrs[k - 1]["op"], "src": src, "cols": cols,
                     "s": [int(v) for v in scores]})
    return rows


# ------------------------------------------------------------------------------
# Comparison
# ------------------------------------------------------------------------------


def parse_log(text: str) -> dict[int, list[int]]:
    """PROBE lines of a captured log.

    Args:
        text: Debug Terminal output.

    Returns:
        Scores by k.
    """
    got = {}
    for m in re.finditer(r"PROBE k=(\d+) .*? s=([-\d,]+)", text):
        values = [int(v) for v in m.group(2).split(",") if v]
        if len(values) == N_SCORES:
            got[int(m.group(1))] = values
    return got


def main() -> None:
    """Print the expected lines or compare them with a log."""
    rows = expected()
    if len(sys.argv) < 2:
        for r in rows:
            print(f"PROBE k={r['k']} op={r['op']} src={r['src']} "
                  f"cols={r['cols']} done=1 s="
                  + ",".join(str(v) for v in r["s"]))
        return

    got = parse_log(Path(sys.argv[1]).read_text())
    if not got:
        sys.exit("no PROBE lines with 27 scores found in the log")
    first_bad = None
    for r in rows:
        k = r["k"]
        if k not in got:
            status = "missing"
        else:
            bad = sum(a != b for a, b in zip(got[k], r["s"]))
            status = "ok" if bad == 0 else f"{bad} differ"
            if bad and first_bad is None:
                first_bad = r
        print(f"k={k:2d} after instr {k - 1:2d} {r['name']:8s} "
              f"src={r['src']:3d} cols={r['cols']:2d}  {status}")
    missing = [r["k"] for r in rows if r["k"] not in got]
    if first_bad is None:
        print("all probes in the log match"
              + (f"; {len(missing)} missing" if missing else ""))
    else:
        k = first_bad["k"]
        print(f"\nfirst difference after instruction {k - 1} "
              f"({first_bad['name']})")
        print("expected", first_bad["s"])
        print("got     ", got[k])


if __name__ == "__main__":
    main()
