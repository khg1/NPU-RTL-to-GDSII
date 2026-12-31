# NPU-ASIC

A fixed-point neural processing unit in SystemVerilog, built around a 2×2
weight-stationary systolic array with vector post-processing and LUT-based
activation functions. The physical-design top, `npu_tile`, adds an AXI4 DMA
controller and a sky130 OpenRAM buffer, with the AXI and core clocks
asynchronous to each other.

This repository holds the NPU/TPU compute datapath. The ANN (IRIS classifier +
AXI SoC) design lives in its own separate repository.

---

## Architecture

### `npu_tile` (physical-design top)

```
          aclk domain              │              clk domain
                                   │
AXI4 ──► dma_axi_slave ──► async_fifo (cmd) ──► dma_engine ──► SRAM port 0 (write)
master      ▲  CSRs                │                │   ▲
            │  STATUS / RESULT     │                │   └──── SRAM port 1 (read)
            └── done toggle sync ◄─┼────────────────┴──► npu_core data_in / valid
```

| Block | Function |
| --- | --- |
| `dma_axi_slave` | AXI4 slave (INCR bursts, 32-bit beats, no IDs — same signal set as the CPU_RISC `axi_if`). Every write beat, SRAM data or CSR, is pushed into the command FIFO, so writes reach the core domain in issue order. Reads are served from aclk-side CSR mirrors and result shadows. |
| `async_fifo` | aclk → clk command FIFO with gray-coded pointers and 2-flop synchronizers (imported from the AsyncFIFO repo). |
| `dma_engine` | Drains the FIFO into SRAM port 0 and the CSRs; on `CTRL.start`, reads the job's beats from SRAM port 1 and streams them into `npu_core`. Flips `done_toggle` on `out_valid`. |
| `sram_1rw1r_32_256_8_sky130` | 256 × 32-bit OpenRAM hard macro; both ports clocked by `clk`. |
| `reset_sync` | One per clock domain: async assert, sync deassert of `rst_n`. |
| `clock_gate` | sky130 ICG (`sdlclkp`) on `npu_core`'s clock, enabled by the DMA's `job_active`; `npu_core` is clocked only while a job is in flight. |

CSR map (byte addresses): `0x000–0x3FF` SRAM window (write-only),
`0x1000` CTRL (`[0]` start), `0x1004` CFG (`[1:0]` vec_op, `[3:2]` act_fn),
`0x1008` SCALE, `0x100C` BASE (SRAM word address of the job),
`0x1010` STATUS (`[0]` busy, `[1]` done), `0x1020 + 4·i` RESULT lane *i*.
To run a job: write its beats into SRAM (one beat per word), write CFG / SCALE /
BASE, write CTRL = 1, poll STATUS.done, read RESULT.

### `npu_core`

`npu_core` chains three compute stages into a single inference transaction:

```
                  weights ─┐
  data_in ──► [ CAPTURE ]  ├─► [ systolic_array ] ──► [ vector_unit ] ──► [ activation_unit ] ──► data_out
   (valid)      buffers    │      2×2 MAC grid          bias / scale         ReLU / GELU        (out_valid)
                  acts ────┘     weight-stationary       + saturation         / Sigmoid
                  bias
```

| Stage | Function |
| --- | --- |
| `systolic_array` | `result[c] = Σ_r act[r] · W[r][c]` — GRID_DIM×GRID_DIM (default 2×2) grid of MAC processing elements, weight-stationary, activations skewed in by per-row shift registers |
| `vector_unit` | Per-lane `ADD` (bias), `MUL` (gain), or `SCALE`, with saturation into Q8.8 range. Operand → result is a 2-cycle multicycle path (`en` → `result_valid` = 3 cycles) |
| `activation_unit` | ReLU exactly; GELU / Sigmoid via 256-entry Q8.8 lookup table with linear interpolation |

The core FSM sequences: `IDLE → CAPTURE → LOADW → MAC → VECTOR → ACTIVATION → IDLE`.

---

## Number format — Q8.8

All datapath values are **Q8.8 fixed point**: 16 bits total, 8 integer bits
(including sign, two's complement) and 8 fractional bits. A raw value `v`
represents `v / 256`.

| | Value |
| --- | --- |
| Range | −128.0 … +127.99609375 |
| Resolution | 1/256 ≈ 0.0039 |
| `0x7FFF` | +127.996 (Q_MAX) |
| `0x8000` | −128.0 (Q_MIN) |
| `0x0100` | +1.0 |

Multiplying two Q8.8 values yields Q16.16, so products are shifted right by 8
(`>>> 8`) to return to Q8.8. Accumulators are 32 bits wide (`ACC_WIDTH`) to hold
un-saturated MAC results; the vector unit saturates them back into Q8.8 range
before activation.

---

## Repository layout

```
rtl/                        synthesizable design
  npu_tile.sv                 physical-design top: DMA + SRAM macro + npu_core
  dma_pkg.sv                  CSR address map, FIFO command format
  dma_controller.sv           AXI slave + command FIFO + DMA engine
  dma_axi_slave.sv            AXI4 slave, CSR read-back, clk->aclk result capture
  dma_engine.sv               FIFO drain, SRAM write/read, beat streaming
  clock_gate.sv               ICG wrapper (sky130 cell for synthesis, latch model for sim)
  cdc/                        async_fifo (+ dual_RAM, read/write_handler), reset_sync
  npu_core.sv                 compute top: beat capture, FSM, pipeline
  systolic_array.sv           GRID_DIM×GRID_DIM MAC grid + weight loading
  processing_element.sv       single MAC cell
  shift_register.sv           parameterized delay line (activation skew)
  vector_unit.sv              ADD / MUL / SCALE with saturation
  activation_unit.sv          ReLU / GELU / Sigmoid (LUT + interpolation)

tb/                         self-checking testbenches (plain SystemVerilog)
  tb_systolic.sv              systolic array vs. reference dot-product model
  tb_vector_unit.sv           all ops, saturation corners, random regression
  tb_npu_core.sv              full end-to-end transaction vs. software model
  tb_npu_tile.sv              AXI master -> DMA -> SRAM -> npu_core, across both clocks
  npu_ref_pkg.sv              shared software reference model

sva/activation_sva.sv       latency / ready assertions for activation_unit
sva/vector_unit_sva.sv      MCP operand-stability + latency checks (bound into vector_unit)

LUT/                        activation lookup tables
  gelu.py sigmoid.py exp.py   generators (write ./lut/*.hex)
  lut/*.hex                   256-entry Q8.8 tables

Simulation/Makefile         Verilator compile/run flow
Simulation/models/          race-free sim copy of the sky130 OpenRAM SRAM model
```

---

## Transaction protocol

With default parameters (`DATA_WIDTH=16`, `GRID_DIM=2`, `WT_WIDTH=ACT_WIDTH=8`,
`ACC_WIDTH=32`), one inference is **5 beats** on `data_in`, each qualified by
`valid`, streamed after `ready` goes high:

| Beats | Content | Packing |
| --- | --- | --- |
| 0 – 1 | Weights, row-major | 2 weights per beat, lowest byte = lowest column |
| 2 | Activations | 2 per beat, lowest byte = lowest lane |
| 3 – 4 | Bias | one sign-extended Q8.8 word per beat, lane 0 first |

(8×8 with `DATA_WIDTH=32` is 16 weight + 2 activation + 8 bias = 26 beats;
the module testbenches still run that configuration.)

`vec_op_sel`, `act_fn_sel`, and `vect_scale` must be held stable for the whole
transaction. Results appear on `data_out` qualified by a **one-cycle
`out_valid` pulse**, and hold until the next transaction.

### Operation encodings

| `vec_op_sel` | Vector op | | `act_fn_sel` | Activation |
| --- | --- | --- | --- | --- |
| `2'b00` | `ADD` — bias + accumulator | | `2'b00` | ReLU |
| `2'b01` | `MUL` — bias × accumulator (Q8.8) | | `2'b01` | GELU |
| `2'b10` | `SCALE` — bias × `vect_scale` | | `2'b10` | Sigmoid |

---

## Running simulations

All flows run from `Simulation/`. This directory matters: the RTL and
testbenches load `../LUT/lut/*.hex` relative to the simulation run directory.

```bash
cd Simulation

make tb_systolic     # systolic array testbench
make tb_vector       # vector unit testbench
make tb_npu          # end-to-end npu_core testbench
make tb_tile         # npu_tile: AXI jobs through the DMA, SRAM and CDC
make tb_all          # all four

# original 8x8 configuration
make tb_npu TB_PARAMS="-GGRID_DIM=8 -GDATA_WIDTH=32"

make all             # same as tb_all
make lint            # static lint of the npu_tile PD top
make clean           # remove build artifacts
```

Each module testbench prints, per test, the input stimulus, the expected value
from an independent reference model, the actual DUT output, and PASS/FAIL per
lane, followed by a summary:

```
[TEST 4] positive saturation (mac = 129032 -> 32767)  (vec_op=ADD, act_fn=RELU)
  activations :    127    127 ...
  lane      expected       actual   status
  0            32767        32767   PASS
  ...
  => TEST PASSED
```

---

## Regenerating the activation LUTs

```bash
cd LUT
python gelu.py        # -> lut/gelu_q88.hex
python sigmoid.py     # -> lut/sigmoid_q88.hex
python exp.py         # -> lut/exp_q88.hex
```

Each table has 256 entries of Q8.8, addressed by the **raw two's-complement
upper byte** of the input: index `0x00`–`0x7F` covers x = 0…+127 and `0x80`–`0xFF`
covers x = −128…−1. The activation unit interpolates between adjacent entries
using the lower byte as the fractional weight. The `0xFF → 0x00` wrap is the
correct neighbour step (x = −1 → x = 0); only index `0x7F` (x = +127) is clamped.

---

## Verification status

| Block | Status |
| --- | --- |
| `activation_unit` | Covered end-to-end by `tb_npu_core`; SVA for latency/ready checks in `sva/` (no standalone testbench on this branch) |
| `systolic_array` | Self-checking testbench: orientation, signed values, ±127/−128 extremes, random regression |
| `vector_unit` | Self-checking testbench: all ops, both saturation directions, random regression |
| `npu_core` | Self-checking end-to-end testbench: all activations, ADD / MUL / SCALE, saturation corners, back-to-back and valid-gap transactions |
| `npu_tile` | Self-checking AXI-level testbench: CSR reset / read-back, SLVERR, jobs at any BASE, job queued while busy (FIFO back-pressure), clock gated when idle |

---

## Known limitations

- **Softmax is not implemented.** The code paths and `exp_q88.hex` exist but are
  commented out in `activation_unit.sv`; softmax needs a division by a runtime
  sum, which requires a reciprocal LUT or multi-cycle divider.
- **LUTs load via `$readmemh` in an `initial` block**, which is simulation/FPGA
  only. An ASIC target needs these synthesized as constant ROMs.
- **LUT paths are relative to the simulation run directory** (`../LUT/lut/…`),
  so simulations must be launched from `Simulation/`.
