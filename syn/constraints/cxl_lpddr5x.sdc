# cxl_lpddr5x.sdc — timing constraints for cxl_lpddr5x_bridge.
# T0/T2 collateral (tapeout-readiness program). Run on OpenSTA (pathfind) or
# PrimeTime (sign-off) against a target liberty — neither exists in this workspace.
#
# TWO asynchronous clock domains: CXL side (clk) and LPDDR5X command channel
# (mem_clk). All crossings go through async_fifo / cdc_sync / reset_sync (asserted
# by `make cdc`), so the two clocks are a false-path (asynchronous) group.

set CXL_PERIOD 1.0 ;# 1 GHz placeholder
set MEM_PERIOD 0.625 ;# 1.6 GHz placeholder (WCK-derived command clock)
create_clock -name clk     -period $CXL_PERIOD [get_ports clk]
create_clock -name mem_clk -period $MEM_PERIOD [get_ports mem_clk]

# Asynchronous domains — cut inter-clock timing (CDC synchronizers handle it;
# `make cdc` proves no crossing bypasses one).
set_clock_groups -asynchronous -group {clk} -group {mem_clk}

# Asynchronous active-low reset: not a setup/hold path.
set_false_path -from [get_ports rst_n]

# I/O budgets, per true launch/capture domain (from the RTL: cxl_* and the status/counter ports on clk, lp_* on mem_clk). With asynchronous clock groups, a
# port budgeted on the other domain's clock is effectively unconstrained, so this split matters.
# all_except: PrimeTime has remove_from_collection, OpenSTA (LibreLane/OpenROAD) has
# delete_from_list.
proc all_except {coll excl} {
  if {[llength [info commands remove_from_collection]]} { return [remove_from_collection $coll $excl] }
  return [delete_from_list $coll $excl]
}
set mem_clk_in  [get_ports {lp_out_ready lp_in_valid lp_in_data}]
set mem_clk_out [get_ports {lp_out_valid lp_out_data lp_in_ready}]
# Quasi-static inputs brought in through a 2-flop synchronizer (cdc_sync): no I/O budget.
set async_in [get_ports {err_inj_en link_up}]
set_false_path -from $async_in
set clk_in  [all_except [all_except [all_except [all_inputs] [get_ports {clk mem_clk rst_n}]] $mem_clk_in] $async_in]
set clk_out [all_except [all_outputs] $mem_clk_out]
set_input_delay  -clock clk [expr {0.40*$CXL_PERIOD}] $clk_in
set_output_delay -clock clk [expr {0.40*$CXL_PERIOD}] $clk_out
set_input_delay  -clock mem_clk [expr {0.40*$MEM_PERIOD}] $mem_clk_in
set_output_delay -clock mem_clk [expr {0.40*$MEM_PERIOD}] $mem_clk_out
