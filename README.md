# RISC-V IOMMU — I/O Memory Management Unit

A synthesisable IOMMU (I/O Memory Management Unit) in SystemVerilog, targeting
the RISC-V ecosystem. Implements Sv32 address translation for DMA device
isolation, following the architectural principles of the RISC-V IOMMU
specification.

**Author**: Brendan Lynskey 2025
**Simulator**: Icarus Verilog (`iverilog -g2012`)
**Verification**: SystemVerilog task-based testbenches + CocoTB

## What is an IOMMU?

An IOMMU sits on the system bus between DMA-capable I/O devices and main memory.
It intercepts device-initiated memory transactions, translates the device's
virtual (or guest-physical) address to a host physical address using per-device
page tables, and forwards the translated transaction to memory — or blocks it if
translation fails.

### IOMMU vs CPU MMU

| Aspect | CPU MMU | IOMMU |
|--------|---------|-------|
| Sits between | CPU pipeline ↔ Memory | I/O device ↔ Memory |
| Triggered by | CPU load/store/fetch | Device DMA read/write |
| Indexed by | ASID (Address Space ID) | Device ID |
| Fault delivery | Synchronous exception | Fault queue + interrupt |
| Invalidation | `SFENCE.VMA` instruction | Software command (register write) |
| Interface | Pipeline signals | AXI4 bus |

### Why Device Isolation Matters

Without an IOMMU, any DMA device can read or write any physical memory address.
A compromised network card could read encryption keys from kernel memory. A
malicious USB device could overwrite the page tables of any process. The IOMMU
enforces per-device memory isolation — each device can only access the physical
pages explicitly mapped in its page table.

In virtualisation, the IOMMU enables safe device pass-through: a guest VM gets
direct access to a physical device (for near-native I/O performance) while the
hypervisor's IOMMU page tables ensure the VM cannot escape its memory sandbox.

## Architecture

- **Sv32 two-level page table walker** (same format as CPU MMU)
- **IOTLB**: Fully-associative translation cache (default 16 entries, LRU)
- **Device context cache**: Per-device configuration cache (default 8 entries)
- **AXI4 slave** (device side): Accepts DMA transactions
- **AXI4 master** (memory side): Forwards translated transactions + PTW reads
- **Register-based fault queue**: Logs translation failures, raises interrupt
- **Memory-mapped register interface**: CPU configuration and control

## Module Hierarchy

```
rtl/
├── iommu_pkg.sv               # Parameters, types, structs, fault cause codes
├── lru_tracker.sv             # LRU tracking — pseudo-LRU or true LRU (reuse from MMU)
├── iotlb.sv                   # IO Translation Lookaside Buffer
├── device_context_cache.sv    # Small fully-associative cache for device contexts
├── io_ptw.sv                  # IO Page Table Walker (Sv32 two-level)
├── io_permission_checker.sv   # Permission checking for device accesses
├── fault_handler.sv           # Fault recording into register-based queue
├── iommu_reg_file.sv          # Memory-mapped configuration registers
├── iommu_core.sv              # Datapath: ties IOTLB + PTW + DC cache + perm checker + fault handler
└── iommu_axi_wrapper.sv       # AXI4 slave + AXI4 master + register interface + top-level
```

`iommu_axi_wrapper.sv` is the true top-level instantiated by the SoC. It wraps
`iommu_core.sv` and handles AXI protocol. The core instantiates the IOTLB, PTW,
device context cache, permission checker, and fault handler.

## Quick Start

```bash
# Compile-only check (no simulation)
bash scripts/compile.sh

# Run all SystemVerilog tests
bash scripts/run_all_sv.sh

# Run all CocoTB tests
bash scripts/run_all_cocotb.sh

# Run everything
bash scripts/run_all.sh
```

## Test Summary

| Module | SV Tests | CocoTB Tests |
|--------|----------|--------------|
| `lru_tracker` | 6 | 4 |
| `iotlb` | 10 | 6 |
| `device_context_cache` | 7 | 4 |
| `io_ptw` | 10 | 6 |
| `io_permission_checker` | 8 | 4 |
| `fault_handler` | 7 | 4 |
| `iommu_reg_file` | 9 | 5 |
| `iommu_core` | 10 | 6 |
| `iommu_axi_wrapper` | 9 | 6 |
| audit tests (`tb/audit`) | 9 | - |
| **Total** | **85** | **45** |

## AXI protocol audit fixes (30 Nov 2026)

An audit of the AXI wrapper found three bugs. All are fixed in `rtl/iommu_axi_wrapper.sv`; the tests are in [`tb/audit/tb_audit_iommu_axi_wrapper.sv`](tb/audit/tb_audit_iommu_axi_wrapper.sv) (run by `scripts/run_all_sv.sh`).

| Bug | Fix | Test |
|-----|-----|------|
| R and B VALID dropped before READY and the beat was lost: the memory side was always READY and the response was passed on for one cycle. | R and B are pure pass-through: `m_axi_rready = s_axi_rready`, `m_axi_bready = s_axi_bready`, VALID and payload held by the memory side until the device accepts. | `iommu_r_valid_held_until_rready`, `iommu_b_valid_held_until_bready` |
| Bursts were silently truncated to one beat (length forced to 0, RLAST forced). | Bursts are supported. The wrapper translates once per burst, forwards AxLEN/AxSIZE/AxBURST, passes data beat by beat and generates RLAST/WLAST from a beat counter. A faulting read returns SLVERR on every beat; a faulting write drains its data and returns one SLVERR. An INCR burst crossing a 4 KB page is rejected the same way (AXI forbids it). | `iommu_burst_read_arlen3_returns_4_beats`, `iommu_burst_write_awlen3_accepts_4_beats`, `iommu_translated_burst_read_data`, `iommu_translated_burst_write_data`, `iommu_burst_crossing_4k_slverr`, `iommu_faulting_burst_write_drained_and_slverr` |
| The DMA (16-beat bursts) and this wrapper did not work together: the DMA's own 33-check testbench with the wrapper in the path failed 17. | Fixed by the burst support above. | `RISCV_DMA/tb/audit/tb_audit_dma_iommu.sv`: now 33 of 33 pass |

Behaviour change: the wrapper now takes the first W beat only after it has translated the address (it used to latch one beat straight after AW). A master must hold WVALID until WREADY, as AXI requires; the repo's own SV testbench master did not and was fixed.

The reusable AXI protocol checker [`tb/common/axi_protocol_checker.sv`](tb/common/axi_protocol_checker.sv) (VALID stable until READY, payload stable, no READY-to-VALID path, WLAST/RLAST on the right beat) watches the device and memory ports in the wrapper testbench and the audit test; a violation prints `[AXI-CHK]` and fails the test. CI: [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

Test counts: SV before 9 of 9 files passing and audit 1 of 4; after 10 of 10 (9 files plus the audit file, 9 of 9 audit checks); CocoTB 9 of 9 files pass before and after.

## File Structure

```
RISCV_IOMMU/
├── README.md
├── LICENSE
├── rtl/
│   ├── iommu_pkg.sv
│   ├── lru_tracker.sv
│   ├── iotlb.sv
│   ├── device_context_cache.sv
│   ├── io_ptw.sv
│   ├── io_permission_checker.sv
│   ├── fault_handler.sv
│   ├── iommu_reg_file.sv
│   ├── iommu_core.sv
│   └── iommu_axi_wrapper.sv
├── tb/
│   ├── sv/
│   │   ├── tb_lru_tracker.sv
│   │   ├── tb_iotlb.sv
│   │   ├── tb_device_context_cache.sv
│   │   ├── tb_io_ptw.sv
│   │   ├── tb_io_permission_checker.sv
│   │   ├── tb_fault_handler.sv
│   │   ├── tb_iommu_reg_file.sv
│   │   ├── tb_iommu_core.sv
│   │   └── tb_iommu_axi_wrapper.sv
│   └── cocotb/
│       ├── test_lru_tracker/
│       │   ├── test_lru_tracker.py
│       │   └── Makefile
│       ├── test_iotlb/
│       │   ├── test_iotlb.py
│       │   └── Makefile
│       ├── test_device_context_cache/
│       │   ├── test_device_context_cache.py
│       │   └── Makefile
│       ├── test_io_ptw/
│       │   ├── test_io_ptw.py
│       │   └── Makefile
│       ├── test_io_permission_checker/
│       │   ├── test_io_permission_checker.py
│       │   └── Makefile
│       ├── test_fault_handler/
│       │   ├── test_fault_handler.py
│       │   └── Makefile
│       ├── test_iommu_reg_file/
│       │   ├── test_iommu_reg_file.py
│       │   └── Makefile
│       ├── test_iommu_core/
│       │   ├── test_iommu_core.py
│       │   └── Makefile
│       └── test_iommu_axi_wrapper/
│           ├── test_iommu_axi_wrapper.py
│           └── Makefile
├── scripts/
│   ├── run_all_sv.sh           # Compile and run all SV testbenches
│   ├── run_all_cocotb.sh       # Run all CocoTB tests
│   ├── run_all.sh              # Run both SV and CocoTB
│   └── compile.sh              # Compile-only (check for syntax errors)
└── docs/
    └── RISCV_IOMMU_Technical_Report.md
```

## Related Projects

- [RISCV_MMU](https://github.com/BrendanJamesLynskey/RISCV_MMU) — CPU-side Sv32 MMU with TLB and hardware page table walker

## Limitations

- Single-stage translation only (no two-stage / nested virtualisation)
- AXI bursts are supported (one translation per burst); an INCR burst that crosses a 4 KB page is answered with SLVERR. The PTW and device-context fetches stay single-beat
- PTW does not set A/D bits (pre-set in page table entries)
- No command queue (invalidation via register writes only)
- No MSI remapping or ATS/PRI support

## How this was built

This IOMMU was written quickly with AI assistance (Claude Code) in March 2026, from a written specification, as one
of a set of SoC components. Its testbenches pass as described above, but unlike the
[5-stage core](https://github.com/BrendanJamesLynskey/RISCV_RV32IMC_5stage), which I have since reviewed line by line
and re-verified, it has not had that review: treat it as a working sketch rather than verified IP.

## License

MIT

---

## Synthesis Results

Target: Xilinx Artix-7 (xc7a35tcpg236-1) | Tool: Vivado 2025.2

| Module | LUTs | FFs | BRAM | DSP | Fmax (MHz) |
|--------|------|-----|------|-----|------------|
| iommu_axi_wrapper | 1,005 | 1,089 | 0 | 0 | 104.0 |

*Auto-generated by Vivado batch synthesis. Clock target: 100 MHz.*
