#!/usr/bin/env bash
# run_sim.sh - compile/run the APB interconnect TB
#   usage: ./run_sim.sh <sim> <mode> [extra +plusargs]
#     sim  : questa | vcs | xrun | verilator
#     mode : one | sweep | neg
#   env  : RTL=../rtl/apb_interconnect_1toN.sv  (add apb_icn_cfg_pkg.sv first if used)
set -u
SIM=${1:-questa}; MODE=${2:-one}; shift 2 || true
PLUSARGS="$*"
RTL=${RTL:-../rtl/apb_icn_cfg_pkg.sv ../rtl/apb_warm_rst_ctrl.sv ../rtl/apb_addr_decoder.sv ../rtl/apb_req_fanout.sv ../rtl/apb_default_slave.sv ../rtl/apb_rsp_mux.sv ../rtl/apb_timeout_cnt.sv ../rtl/apb_csr_if.sv ../rtl/apb_interconnect_1toN.sv}
TBF="apb_icn_tb_pkg.sv apb_master_model.sv apb_slave_model.sv apb_icn_checker.sv tb_apb_interconnect_1toN.sv"
TOP=tb_apb_interconnect_1toN

# one config = "N AW DW ERR GATE TOCYC CSR MAPMODE REG_SLICE"
CONFIGS=(
  "4 32 32 1 0 0 1 1 0"    # spec example map (5.4), CSR on, REG_SLICE=0
  "4 32 32 1 0 0 1 1 1"    # spec example map (5.4), CSR on, REG_SLICE=1
  "4 32 32 0 1 0 1 0 0"    # ERR_ON_UNMAPPED=0, GATE_UNSELECTED=1, REG_SLICE=0
  "4 32 32 0 1 0 1 0 1"    # ERR_ON_UNMAPPED=0, GATE_UNSELECTED=1, REG_SLICE=1
  "1 12 32 1 0 0 1 0 0"    # N_SLAVES=1
  "2 12 16 1 0 0 1 0 1"
  "16 16 32 1 1 0 1 0 0"
  "32 16 32 1 0 0 1 0 1"
  "32 16 8  1 0 0 1 0 0"   # DATA_WIDTH=8
  "4 16 32 1 0 5 0 0 0"    # CSR_EN=0, static TIMEOUT_CYCLES=5, REG_SLICE=0
  "4 16 32 1 0 5 0 0 1"    # CSR_EN=0, static TIMEOUT_CYCLES=5, REG_SLICE=1
  "4 16 32 1 0 0 0 0 0"    # CSR_EN=0, timeout disabled
)

run_one() {   # N AW DW ERR GATE TOCYC CSR MAP REG
  local P="-GN_SLAVES=$1 -GADDR_WIDTH=$2 -GDATA_WIDTH=$3 -GERR_ON_UNMAPPED=$4 -GGATE_UNSELECTED=$5 -GTIMEOUT_CYCLES=$6 -GCSR_EN=$7 -GMAP_MODE=$8 -GREG_SLICE=$9"
  echo "=== config N=$1 AW=$2 DW=$3 ERR=$4 GATE=$5 TOCYC=$6 CSR=$7 MAP=$8 REG=$9 ==="
  case $SIM in
    questa)
      vlog -sv -work work $RTL $TBF || return 1
      vsim -c -work work $TOP $P +SEED=${SEED:-1} $PLUSARGS -do "run -all; quit -f" | tee run.log ;;
    vcs)
      vcs -full64 -sverilog -timescale=1ns/1ps $RTL $TBF -top $TOP \
          -pvalue+$TOP.N_SLAVES=$1 -pvalue+$TOP.ADDR_WIDTH=$2 -pvalue+$TOP.DATA_WIDTH=$3 \
          -pvalue+$TOP.ERR_ON_UNMAPPED=$4 -pvalue+$TOP.GATE_UNSELECTED=$5 \
          -pvalue+$TOP.TIMEOUT_CYCLES=$6 -pvalue+$TOP.CSR_EN=$7 -pvalue+$TOP.MAP_MODE=$8 \
          -pvalue+$TOP.REG_SLICE=$9 || return 1
      ./simv +SEED=${SEED:-1} $PLUSARGS | tee run.log ;;
    xrun)
      xrun -sv -timescale 1ns/1ps $RTL $TBF -top $TOP \
           -defparam $TOP.N_SLAVES=$1 -defparam $TOP.ADDR_WIDTH=$2 -defparam $TOP.DATA_WIDTH=$3 \
           -defparam $TOP.ERR_ON_UNMAPPED=$4 -defparam $TOP.GATE_UNSELECTED=$5 \
           -defparam $TOP.TIMEOUT_CYCLES=$6 -defparam $TOP.CSR_EN=$7 -defparam $TOP.MAP_MODE=$8 \
           -defparam $TOP.REG_SLICE=$9 \
           +SEED=${SEED:-1} $PLUSARGS | tee run.log ;;
    verilator)
      verilator --binary --timing -Wno-fatal --top-module $TOP $RTL $TBF $P -o simv_vl || return 1
      ./obj_dir/simv_vl +SEED=${SEED:-1} $PLUSARGS | tee run.log ;;
    *) echo "unknown simulator $SIM"; return 1 ;;
  esac
  grep -q "TB RESULT: PASS" run.log
}

run_neg() {
  local cases="NONE N33 DW64 AW1 AW33 SIZE_NP2 SIZE_SMALL ALIGN OOR OVERLAP" c rc
  for c in $cases; do
    case $SIM in
      questa)    vlog -sv -work work +define+NEG_$c $RTL tb_apb_icn_neg_cfg.sv >neg_$c.log 2>&1 &&
                 vopt -work work tb_apb_icn_neg_cfg -o neg_opt >>neg_$c.log 2>&1; rc=$? ;;
      verilator) verilator --lint-only -Wno-fatal -DNEG_$c --top-module tb_apb_icn_neg_cfg $RTL tb_apb_icn_neg_cfg.sv >neg_$c.log 2>&1; rc=$? ;;
      vcs)       vcs -full64 -sverilog +define+NEG_$c $RTL tb_apb_icn_neg_cfg.sv -top tb_apb_icn_neg_cfg >neg_$c.log 2>&1; rc=$? ;;
      xrun)      xrun -elaborate -sv +define+NEG_$c $RTL tb_apb_icn_neg_cfg.sv -top tb_apb_icn_neg_cfg >neg_$c.log 2>&1; rc=$? ;;
    esac
    if [ "$c" = NONE ]; then
      [ $rc -eq 0 ] && echo "NEG_NONE (positive control): elaborates  OK" || echo "NEG_NONE: FAILED to elaborate -> harness problem, see neg_NONE.log"
    else
      [ $rc -ne 0 ] && echo "NEG_$c: rejected at elaboration  OK  (check neg_$c.log names the slave index, REQ-CFG-001)" \
                    || echo "NEG_$c: ACCEPTED -> FAIL (REQ-CFG-001/002)"
    fi
  done
}

case $MODE in
  one)   run_one ${CONFIGS[0]} ;;
  sweep) fail=0; for c in "${CONFIGS[@]}"; do run_one $c || { echo "FAILED: $c"; fail=1; }; done
         [ $fail -eq 0 ] && echo "SWEEP: ALL PASS" || echo "SWEEP: FAILURES" ;;
  neg)   run_neg ;;
  *)     echo "mode = one|sweep|neg" ;;
esac
