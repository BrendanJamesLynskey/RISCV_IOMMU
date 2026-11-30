#!/bin/bash
# From the repo root: bash tb/audit/run_audit.sh
cd "$(dirname "$0")/../.."
iverilog -g2012 -o /tmp/iommu_audit.vvp rtl/iommu_pkg.sv rtl/lru_tracker.sv rtl/iotlb.sv rtl/device_context_cache.sv rtl/io_permission_checker.sv rtl/io_ptw.sv rtl/fault_handler.sv rtl/iommu_reg_file.sv rtl/iommu_core.sv rtl/iommu_axi_wrapper.sv tb/common/axi_protocol_checker.sv tb/audit/axi_chan_mon.sv tb/audit/tb_audit_iommu_axi_wrapper.sv && vvp /tmp/iommu_audit.vvp | grep -v "^VCD"
