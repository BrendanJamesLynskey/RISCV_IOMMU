#!/bin/bash
# Brendan Lynskey 2025
set -e

PROJ_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RTL_DIR="$PROJ_DIR/rtl"
TB_DIR="$PROJ_DIR/tb/sv"

PASS=0
FAIL=0

# Define compilation units (testbench : required RTL files)
declare -A TESTS
TESTS[tb_lru_tracker]="iommu_pkg.sv lru_tracker.sv"
TESTS[tb_iotlb]="iommu_pkg.sv lru_tracker.sv iotlb.sv"
TESTS[tb_device_context_cache]="iommu_pkg.sv lru_tracker.sv device_context_cache.sv"
TESTS[tb_io_ptw]="iommu_pkg.sv io_ptw.sv"
TESTS[tb_io_permission_checker]="iommu_pkg.sv io_permission_checker.sv"
TESTS[tb_fault_handler]="iommu_pkg.sv fault_handler.sv"
TESTS[tb_iommu_reg_file]="iommu_pkg.sv fault_handler.sv iommu_reg_file.sv"
TESTS[tb_iommu_core]="iommu_pkg.sv lru_tracker.sv iotlb.sv device_context_cache.sv io_ptw.sv io_permission_checker.sv fault_handler.sv iommu_core.sv"
TESTS[tb_iommu_axi_wrapper]="iommu_pkg.sv lru_tracker.sv iotlb.sv device_context_cache.sv io_ptw.sv io_permission_checker.sv fault_handler.sv iommu_reg_file.sv iommu_core.sv iommu_axi_wrapper.sv ../tb/common/axi_protocol_checker.sv"

for TB_NAME in "${!TESTS[@]}"; do
    RTL_FILES=""
    for f in ${TESTS[$TB_NAME]}; do
        RTL_FILES="$RTL_FILES $RTL_DIR/$f"
    done

    echo "========================================"
    echo "Compiling $TB_NAME..."
    iverilog -g2012 -o "${TB_NAME}.vvp" $RTL_FILES "$TB_DIR/${TB_NAME}.sv"

    echo "Running $TB_NAME..."
    if vvp "${TB_NAME}.vvp" </dev/null | tee "${TB_NAME}.log" | grep -q "ALL TESTS PASSED"; then
        echo ">>> $TB_NAME: PASSED"
        PASS=$((PASS + 1))
    else
        echo ">>> $TB_NAME: FAILED"
        FAIL=$((FAIL + 1))
    fi
done

# Audit tests (30 Nov 2026): R/B hold, bursts, 4 KB crossing, faulting burst, protocol checker
echo "========================================"
echo "Running audit tests (tb/audit)..."
AUDIT_OUT=$(bash "$PROJ_DIR/tb/audit/run_audit.sh" </dev/null 2>&1)
echo "$AUDIT_OUT" | grep -E "FAIL|RESULTS|AXI-CHK"
if echo "$AUDIT_OUT" | grep -qE "RESULTS ([0-9]+)/\1 passed"; then
    echo ">>> tb_audit_iommu_axi_wrapper: PASSED"; PASS=$((PASS + 1))
else
    echo ">>> tb_audit_iommu_axi_wrapper: FAILED"; FAIL=$((FAIL + 1))
fi

echo ""
echo "========================================"
echo "SV Test Summary: $PASS passed, $FAIL failed out of $((PASS+FAIL))"
echo "========================================"

[ $FAIL -eq 0 ] && exit 0 || exit 1
