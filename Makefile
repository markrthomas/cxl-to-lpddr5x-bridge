# Root Makefile — cxl_lpddr5x_bridge
# Standard DV gate targets consistent with other RTL repos in this workspace
# (see ../DV_STANDARDS.md). Delegates to verification/directed/ (Icarus sim),
# verification/formal/ (SymbiYosys), and verification/cocotb/ (OSS UVM-equivalent).

SBY       ?= sby
VERILATOR ?= verilator

VERILATOR_ROOT := $(shell v=$$(command -v verilator 2>/dev/null); [ -n "$$v" ] && realpath "$$(dirname "$$v")/../share/verilator")
VERILATOR_INC  := $(VERILATOR_ROOT)/include
VERILATOR_CPP  := $(VERILATOR_INC)/verilated.cpp $(VERILATOR_INC)/verilated_cov.cpp \
                  $(VERILATOR_INC)/verilated_threads.cpp

# Core RTL source list — single source of truth (see rtl.f). Verilator runs from
# the repo root, so the root-relative paths in rtl.f are used verbatim.
BRIDGE_SRCS := $(shell grep -vE '^[[:space:]]*(#|$$)' rtl.f)
COV_DIR := sim/obj_dir_cov
# Minimum line-coverage floor enforced by `make coverage` (DV_STANDARDS.md).
COV_MIN ?= 80

.PHONY: help lint verible-lint verible-format sim check test regress stress vcd wave gtkwave directed-gtkwave vlt-vcd vlt-gtkwave vlt-rand vlt-rand-gtkwave coverage sva formal synth cdc dft lp ppa pkg gls perf perf-sweep perf-selftest doc ci cocotb uvm clean rr-build rr rr-triage rr-replay

# Verible style-lint / format target the synthesizable RTL (the rtl.f source list,
# = BRIDGE_SRCS); the directed TB / checker are verification-only and not linted.
VERIBLE_SRCS  := $(BRIDGE_SRCS)
VERIBLE_LINT  ?= verible-verilog-lint
VERIBLE_FMT   ?= verible-verilog-format

help:
	@echo "cxl_lpddr5x_bridge — common targets"
	@echo ""
	@echo "  make lint      — Verilator --lint-only on all RTL modules"
	@echo "  make verible-lint   — Verible SystemVerilog style-lint (advisory; .rules.verible_lint)"
	@echo "  make verible-format — Verible auto-format the RTL in place (opt-in, local; reflows hand-alignment)"
	@echo "  make sim       — Icarus directed simulation (default + smoke)"
	@echo "  make check     — lint + sim (light local gate; DV_STANDARDS.md)"
	@echo "  make test      — alias for cocotb (DV_STANDARDS.md cross-repo name)"
	@echo "  make stress    — Icarus simulation with heavy backpressure stress"
	@echo "  make vcd       — Icarus sim dumping a VCD (verification/directed/build/waves.vcd)"
	@echo "  make wave      — default waveform view: make vlt-rand with a fresh random seed"
	@echo "                   (RAND_SEED=<n> to replay), then open it in GTKWave with a saved"
	@echo "                   signal layout (sim/cxl_lpddr5x_bridge_rand.gtkw), zoomed to fit"
	@echo "  make gtkwave   — alias for wave"
	@echo "  make directed-gtkwave — make vcd, then open the directed-TB VCD in GTKWave"
	@echo "                   with a saved signal layout"
	@echo "  make vlt-vcd   — Verilator --trace build of sim/sim_main.cpp -> sim/obj_dir_vcd/waves.vcd"
	@echo "  make vlt-gtkwave — make vlt-vcd, then open the Verilator VCD in GTKWave"
	@echo "  make vlt-rand  — randomized waveform-debug run (Verilator --trace --assert);"
	@echo "                   reproducible: make vlt-rand RAND_SEED=42 RAND_CYCLES=4000"
	@echo "  make vlt-rand-gtkwave — make vlt-rand, then open its VCD in GTKWave with a saved signal layout"
	@echo "  make regress   — lint + sim (fast CI gate)"
	@echo "  make coverage  — Verilator C++ coverage -> sim/coverage.info (fails below COV_MIN=$(COV_MIN)% lines)"
	@echo "  make sva       — Verilator --assert: interface SVA on all 4 valid/ready ports"
	@echo "  make formal    — SymbiYosys BMC + cover + unbounded prove (credit_counter, reset_drain, async_fifo, and bridge top; depth 24)"
	@echo "  make synth     — Yosys synth + area/timing gate (latches, cell-count & logic-depth ceilings)"
	@echo "  make cdc       — Yosys structural CDC audit (every crossing goes through a synchronizer)"
	@echo "  make perf      — LPDDR5X bank/timing model perf run (latency + throughput);"
	@echo "                   knobs: PERF_LOAD=90 PERF_PATTERN=rand|stream|hotbank PERF_SEED=1 PERF_CYCLES=20000"
	@echo "                   PERF_SCHED=fcfs|frfcfs PERF_WBUF=1 PERF_WINDOW=16 (scheduler policy)"
	@echo "  make perf-sweep — characterize latency/throughput vs credit + FIFO-depth settings"
	@echo "  make cocotb    — cocotb OSS UVM-equivalent tests (Icarus VPI)"
	@echo "  make uvm       — UVM testbench (Cadence Xcelium; no-op if xrun absent, not in CI)"
	@echo "  make rr-build  — build the random-regression sim once (cocotb+Icarus, verification/random/)"
	@echo "  make rr        — random regression: make rr N=50 JOBS=4 [SEED=1] [CONFIG=<knob set>] -> verification/random/runs/<ts>/results.jsonl"
	@echo "  make rr-triage — cluster failures by signature: make rr-triage [RUN=<dir>] (default: latest run)"
	@echo "  make rr-replay — rerun verification/random/corpus.json (entries marked fixed must PASS)"
	@echo "  make doc      — build the design-spec PDF (pandoc + LaTeX; skips if absent)"
	@echo "  make ci        — regress + coverage + sva + formal + cocotb (comprehensive)"
	@echo "  make clean     — remove simulation build artifacts"
	@echo ""
	@echo "  Subdirectory targets:"
	@echo "    make -C verification/directed [sim|stress|vcd|gtkwave|lint|clean]"
	@echo "    make -C verification/cocotb"
	@echo "    make -C verification/uvm      [smoke|random|err_inj|run|waves|clean]  (Xcelium)"
	@echo "    make -C verification/formal   [all|credit_counter|reset_drain|async_fifo|cxl_lpddr5x_bridge|clean]"
	@echo "  swarm      Swarm A (verification) via Claude Code; swarm-rr = Swarm B (random regression); swarm-dry = show the command"
	@echo "  batch      the Railway batch (docker/entrypoint.sh ci); board = swarm status; heavy T=<t> = one heavy target at a time"
	@echo "  swarm-profile / swarm-kit-check   print .claude/swarm.env / check kit drift (shared kit: markrthomas/dv-swarm-kit)"

# Verilator RTL lint (delegates to directed/, which runs verilator from repo root).
lint:
	$(MAKE) -C verification/directed lint

# Verible SystemVerilog style-lint (advisory house-style check; see .rules.verible_lint).
# Skips cleanly when verible is not installed so it never blocks a local build.
verible-lint:
	@set -e; \
	command -v $(VERIBLE_LINT) >/dev/null 2>&1 || { echo "[VERIBLE] $(VERIBLE_LINT) not on PATH; skipping (install from chipsalliance/verible)"; exit 0; }; \
	$(VERIBLE_LINT) --rules_config .rules.verible_lint $(VERIBLE_SRCS); \
	echo "[VERIBLE] style-lint clean ($(words $(VERIBLE_SRCS)) files)"

# Verible auto-format, rewriting the RTL in place. OPT-IN / LOCAL ONLY: the RTL is
# deliberately hand-aligned (column-aligned ports, assignments, case arms), which
# verible-verilog-format would reflow, so this is NOT run in CI and not a gate —
# it is here for one-off mechanical cleanups. Review the diff before committing.
verible-format:
	@set -e; \
	command -v $(VERIBLE_FMT) >/dev/null 2>&1 || { echo "[VERIBLE] $(VERIBLE_FMT) not on PATH; skipping"; exit 0; }; \
	$(VERIBLE_FMT) --inplace $(VERIBLE_SRCS); \
	echo "[VERIBLE] formatted $(words $(VERIBLE_SRCS)) files in place (review the diff)"

# Icarus directed simulation.
sim:
	$(MAKE) -C verification/directed sim

# Icarus simulation with heavy backpressure stress.
stress:
	$(MAKE) -C verification/directed stress

# Dump a VCD waveform of the directed sim (verification/directed/build/waves.vcd).
vcd:
	$(MAKE) -C verification/directed vcd

# Default single-test waveform entry point: one randomized soak (make vlt-rand)
# with a fresh seed every run — sim_rand prints it, replay with RAND_SEED=<n> —
# opened in GTKWave with the saved signal layout (sim/cxl_lpddr5x_bridge_rand.gtkw)
# zoomed to fit the run (sim/zoom_full.tcl). "No test specified" defaults to
# random per DV_STANDARDS.md; use `directed-gtkwave` for the fixed-vector
# directed TB instead. No gtkwave on PATH is a clean skip after the dump.
WAVE_SEED := $(or $(RAND_SEED),$(shell echo $$(( $$(od -An -N4 -tu4 /dev/urandom) % 2147483646 + 1 ))))
wave:
	@$(MAKE) --no-print-directory vlt-rand RAND_SEED=$(WAVE_SEED)
	@if command -v gtkwave >/dev/null 2>&1; then \
		echo "[WAVE] opening $(RAND_VCD) (seed $(WAVE_SEED)) with sim/cxl_lpddr5x_bridge_rand.gtkw"; \
		exec gtkwave -S sim/zoom_full.tcl $(RAND_VCD) sim/cxl_lpddr5x_bridge_rand.gtkw; \
	else \
		echo "[WAVE] gtkwave not on PATH — VCD is at $(RAND_VCD) (seed $(WAVE_SEED))"; \
	fi

gtkwave: wave

# Directed-TB waveform view (verification/directed/cxl_lpddr5x_bridge.gtkw).
directed-gtkwave:
	$(MAKE) -C verification/directed gtkwave

# check: light local gate (DV_STANDARDS.md) — lint + directed sim, fast enough
# to run on every save.
check: lint sim
	@echo "[CHECK] lint + directed sim PASSED"

# fast CI gate.
regress: lint sim
	@echo "[REGRESS] lint + directed sim PASSED"

# cocotb OSS UVM-equivalent tests (Icarus VPI).
cocotb:
	$(MAKE) -C verification/cocotb

# test: cross-repo alias for the cocotb functional DV tier (DV_STANDARDS.md).
test: cocotb

# Full UVM testbench (Cadence Xcelium). Commercial-simulator bench, deliberately
# kept out of the OSS CI gate; runs the randomized soak by default (no test
# specified) and degrades to a graceful no-op when xrun is not installed.
uvm:
	$(MAKE) -C verification/uvm

# coverage: Verilator --coverage build + run; emits sim/coverage.info (lcov format).
# Driven by the sim/sim_main.cpp C++ harness (100% line coverage). If that file
# is absent this degrades to a graceful stub (exit 0) per DV_STANDARDS.md.
coverage:
	@set -e; \
	command -v $(VERILATOR) >/dev/null 2>&1 || { echo "[COVERAGE] verilator not on PATH; skipping"; exit 0; }; \
	if [ ! -f sim/sim_main.cpp ]; then \
		echo "[COVERAGE] sim/sim_main.cpp not present — Verilator C++ coverage harness TODO (see doc/PLAN.md); skipping"; \
		exit 0; \
	fi; \
	rm -rf $(COV_DIR); \
	$(VERILATOR) --coverage -cc $(BRIDGE_SRCS) --top-module cxl_lpddr5x_bridge \
		--Mdir $(COV_DIR) -Isrc -Wno-DECLFILENAME -Wno-WIDTH -Wno-fatal; \
	$(MAKE) -C $(COV_DIR) -f Vcxl_lpddr5x_bridge.mk; \
	g++ -DVM_COVERAGE=1 -o $(COV_DIR)/sim_cov \
		sim/sim_main.cpp $(COV_DIR)/Vcxl_lpddr5x_bridge__ALL.a \
		-I$(COV_DIR) -I$(VERILATOR_INC) -I$(VERILATOR_INC)/vltstd \
		$(VERILATOR_CPP) -pthread -lm; \
	( cd $(COV_DIR) && ./sim_cov ); \
	if command -v verilator_coverage >/dev/null 2>&1; then \
		verilator_coverage --write-info sim/coverage.info $(COV_DIR)/coverage.dat; \
		echo "[COVERAGE] sim/coverage.info written"; \
		pct=$$(awk -F: '/^DA:/{split($$2,a,","); f++; if(a[2]+0>0) h++} END{printf "%.1f", (f? 100*h/f : 0)}' sim/coverage.info); \
		echo "[COVERAGE] line coverage: $$pct% (floor $(COV_MIN)%)"; \
		awk -v p="$$pct" -v m="$(COV_MIN)" 'BEGIN{exit !(p+0 >= m+0)}' || { \
			echo "[COVERAGE] FAIL: line coverage $$pct% below the $(COV_MIN)% floor"; exit 1; }; \
		echo "[COVERAGE] PASS: meets the $(COV_MIN)% floor"; \
	else \
		echo "[COVERAGE] coverage.dat in $(COV_DIR) (install verilator for lcov export)"; \
	fi

# sva: bind verification/cxl_lpddr5x_bridge_sva.sv and run the sim/sim_main.cpp
# stimulus under Verilator --assert, so the concurrent interface SVA (valid/data
# stability on all four valid/ready ports) is checked at runtime. A failed
# property aborts the run (non-zero exit). Degrades to a stub if verilator absent.
SVA_DIR := sim/obj_dir_sva
sva:
	@set -e; \
	command -v $(VERILATOR) >/dev/null 2>&1 || { echo "[SVA] verilator not on PATH; skipping"; exit 0; }; \
	rm -rf $(SVA_DIR); \
	$(VERILATOR) --assert --coverage -cc $(BRIDGE_SRCS) verification/cxl_lpddr5x_bridge_sva.sv \
		--top-module cxl_lpddr5x_bridge --Mdir $(SVA_DIR) -Isrc \
		-Wno-DECLFILENAME -Wno-WIDTH -Wno-fatal; \
	$(MAKE) -C $(SVA_DIR) -f Vcxl_lpddr5x_bridge.mk; \
	g++ -DVM_COVERAGE=1 -o $(SVA_DIR)/sim_sva \
		sim/sim_main.cpp $(SVA_DIR)/Vcxl_lpddr5x_bridge__ALL.a \
		-I$(SVA_DIR) -I$(VERILATOR_INC) -I$(VERILATOR_INC)/vltstd \
		$(VERILATOR_CPP) -pthread -lm; \
	( cd $(SVA_DIR) && ./sim_sva ); \
	echo "[SVA] interface assertions passed (Verilator --assert, 4 valid/ready ports)"

# vlt-vcd: Verilator --trace build of the sim/sim_main.cpp stimulus. The harness
# walks every opcode + both FIFOs full/empty + the CRC-INVALID and drain paths,
# dumping the full hierarchy to sim/obj_dir_vcd/waves.vcd for GTKWave. -DVM_TRACE
# arms the trace blocks in sim_main.cpp; verilated_vcd_c.cpp provides the writer.
# Degrades to a stub (exit 0) if verilator or sim_main.cpp is absent.
VCD_DIR := sim/obj_dir_vcd
VLT_VCD := $(VCD_DIR)/waves.vcd
vlt-vcd:
	@set -e; \
	command -v $(VERILATOR) >/dev/null 2>&1 || { echo "[VLT-VCD] verilator not on PATH; skipping"; exit 0; }; \
	if [ ! -f sim/sim_main.cpp ]; then \
		echo "[VLT-VCD] sim/sim_main.cpp not present; skipping"; \
		exit 0; \
	fi; \
	rm -rf $(VCD_DIR); \
	$(VERILATOR) --trace --coverage -cc $(BRIDGE_SRCS) --top-module cxl_lpddr5x_bridge \
		--Mdir $(VCD_DIR) -Isrc -Wno-DECLFILENAME -Wno-WIDTH -Wno-fatal; \
	$(MAKE) -C $(VCD_DIR) -f Vcxl_lpddr5x_bridge.mk; \
	g++ -DVM_TRACE=1 -DVM_COVERAGE=1 -o $(VCD_DIR)/sim_vcd \
		sim/sim_main.cpp $(VCD_DIR)/Vcxl_lpddr5x_bridge__ALL.a \
		-I$(VCD_DIR) -I$(VERILATOR_INC) -I$(VERILATOR_INC)/vltstd \
		$(VERILATOR_CPP) $(VERILATOR_INC)/verilated_vcd_c.cpp -pthread -lm; \
	( cd $(VCD_DIR) && ./sim_vcd ); \
	echo "[VLT-VCD] $(VLT_VCD) written"

# Build the Verilator VCD then open it in GTKWave (requires gtkwave on PATH).
vlt-gtkwave: vlt-vcd
	gtkwave $(VLT_VCD)

# vlt-rand: randomized, reproducible waveform-debug run driven by sim/sim_rand.cpp.
# Built with --trace (VCD out) AND --assert + the interface SVA bind, so a protocol
# violation in the randomized traffic aborts the run with the VCD intact. Override
# the seed / length with `make vlt-rand RAND_SEED=42 RAND_CYCLES=4000`.
RAND_DIR    := sim/obj_dir_rand
RAND_VCD    := $(RAND_DIR)/waves.vcd
RAND_SEED   ?=
RAND_CYCLES ?=
vlt-rand:
	@set -e; \
	command -v $(VERILATOR) >/dev/null 2>&1 || { echo "[VLT-RAND] verilator not on PATH; skipping"; exit 0; }; \
	if [ ! -f sim/sim_rand.cpp ]; then \
		echo "[VLT-RAND] sim/sim_rand.cpp not present; skipping"; \
		exit 0; \
	fi; \
	rm -rf $(RAND_DIR); \
	$(VERILATOR) --trace --assert -cc $(BRIDGE_SRCS) verification/cxl_lpddr5x_bridge_sva.sv \
		--top-module cxl_lpddr5x_bridge --Mdir $(RAND_DIR) -Isrc \
		-Wno-DECLFILENAME -Wno-WIDTH -Wno-fatal; \
	$(MAKE) -C $(RAND_DIR) -f Vcxl_lpddr5x_bridge.mk; \
	g++ -o $(RAND_DIR)/sim_rand \
		sim/sim_rand.cpp $(RAND_DIR)/Vcxl_lpddr5x_bridge__ALL.a \
		-I$(RAND_DIR) -I$(VERILATOR_INC) -I$(VERILATOR_INC)/vltstd \
		$(VERILATOR_CPP) $(VERILATOR_INC)/verilated_vcd_c.cpp -pthread -lm; \
	( cd $(RAND_DIR) && ./sim_rand $(if $(RAND_SEED),+seed=$(RAND_SEED)) $(if $(RAND_CYCLES),+cycles=$(RAND_CYCLES)) ); \
	echo "[VLT-RAND] $(RAND_VCD) written"

# Run the randomized harness then open its VCD in GTKWave with the saved
# signal layout (requires gtkwave). This is also the default `make gtkwave`.
vlt-rand-gtkwave: vlt-rand
	gtkwave $(RAND_VCD) sim/cxl_lpddr5x_bridge_rand.gtkw

# perf: latency / throughput characterization. Drives protocol-legal CXL traffic
# and services lp_out through the LPDDR5X bank/timing scheduler model
# (sim/lpddr5x_timing_model.h), which returns lp_in responses after a bank-state
# derived latency, closing a realistic end-to-end loop. Built without --trace for
# speed. PERF_PARAMS passes DUT parameter overrides (-GFIFO_DEPTH=… etc.) so the
# sweep can re-elaborate; the +knobs pick load / pattern / seed / run length.
# Degrades to a stub (exit 0) if verilator or sim_perf.cpp is absent.
PERF_DIR     := sim/obj_dir_perf
PERF_PARAMS  ?=
PERF_SEED    ?=
PERF_CYCLES  ?=
PERF_LOAD    ?=
PERF_BP      ?=
PERF_PATTERN ?=
PERF_SCHED   ?=
PERF_WBUF    ?=
PERF_WINDOW  ?=
perf:
	@set -e; \
	command -v $(VERILATOR) >/dev/null 2>&1 || { echo "[PERF] verilator not on PATH; skipping"; exit 0; }; \
	if [ ! -f sim/sim_perf.cpp ]; then \
		echo "[PERF] sim/sim_perf.cpp not present; skipping"; \
		exit 0; \
	fi; \
	rm -rf $(PERF_DIR); \
	$(VERILATOR) -cc $(BRIDGE_SRCS) --top-module cxl_lpddr5x_bridge \
		--Mdir $(PERF_DIR) -Isrc $(PERF_PARAMS) \
		-Wno-DECLFILENAME -Wno-WIDTH -Wno-fatal; \
	$(MAKE) -C $(PERF_DIR) -f Vcxl_lpddr5x_bridge.mk; \
	g++ -O2 -o $(PERF_DIR)/sim_perf \
		sim/sim_perf.cpp $(PERF_DIR)/Vcxl_lpddr5x_bridge__ALL.a \
		-I$(PERF_DIR) -I$(VERILATOR_INC) -I$(VERILATOR_INC)/vltstd \
		$(VERILATOR_CPP) -pthread -lm; \
	( cd $(PERF_DIR) && ./sim_perf \
		$(if $(PERF_SEED),+seed=$(PERF_SEED)) \
		$(if $(PERF_CYCLES),+cycles=$(PERF_CYCLES)) \
		$(if $(PERF_LOAD),+load=$(PERF_LOAD)) \
		$(if $(PERF_BP),+bp=$(PERF_BP)) \
		$(if $(PERF_PATTERN),+pattern=$(PERF_PATTERN)) \
		$(if $(PERF_SCHED),+sched=$(PERF_SCHED)) \
		$(if $(PERF_WBUF),+wbuf=$(PERF_WBUF)) \
		$(if $(PERF_WINDOW),+window=$(PERF_WINDOW)) )

# perf-sweep: characterize latency/throughput across credit + FIFO-depth settings
# (re-elaborates the DUT per point via PERF_PARAMS). See sim/perf_sweep.sh.
perf-sweep:
	@sim/perf_sweep.sh

# perf-selftest: deterministic unit test of the LPDDR5X timing model's arithmetic
# (plain g++, no Verilator). Fails (non-zero) on any timing mismatch.
perf-selftest:
	@set -e; \
	if [ ! -f sim/tb_timing_model.cpp ]; then echo "[PERF-SELFTEST] absent; skipping"; exit 0; fi; \
	g++ -O2 -Wall -Isim -o sim/tb_timing_model sim/tb_timing_model.cpp; \
	./sim/tb_timing_model

# SymbiYosys formal verification (requires OSS CAD Suite or standalone sby).
formal:
	@if command -v $(SBY) >/dev/null 2>&1; then \
		$(MAKE) -C verification/formal; \
	else \
		echo "[FORMAL] $(SBY) not found; install SymbiYosys (OSS CAD Suite) to run formal"; \
	fi

# synth: Yosys synthesis + area/timing regression gate (beyond the earlier smoke).
# Maps the RTL to a generic gate library (flattened), then gates on three signals:
#   1. no inferred latches ($_DLATCH_ cells) — a structural correctness check;
#   2. cell count <= SYNTH_MAX_CELLS — an area regression ceiling;
#   3. longest topological path (ltp logic depth) <= SYNTH_MAX_DEPTH — a
#      liberty-free timing proxy (critical combinational depth), so a change that
#      lengthens the critical path fails without needing a real STA tool / .lib.
# Emits a flat gate-level netlist artifact (sim/synth_netlist.v). The ceilings are
# set generously above the current design (5223 cells / depth 25) to tolerate
# yosys-version drift and normal iteration while catching real ballooning; CI pins
# the OSS CAD Suite, so they are deterministic there. Bump them deliberately when a
# feature legitimately grows the design. Requires yosys on PATH.
SYNTH_MAX_CELLS ?= 7000
SYNTH_MAX_DEPTH ?= 40
synth:
	@set -e; \
	command -v yosys >/dev/null 2>&1 || { echo "[SYNTH] yosys not on PATH; skipping"; exit 0; }; \
	echo "[SYNTH] synthesizing (generic gate map, flattened)..."; \
	mkdir -p sim; \
	yosys -p "read_verilog -sv -Isrc $(BRIDGE_SRCS); \
		synth -top cxl_lpddr5x_bridge -flatten; \
		stat; ltp -noff; write_verilog sim/synth_netlist.v" > sim/synth.log 2>&1; \
	if grep -qE '\$$_DLATCH' sim/synth.log; then \
		echo "[SYNTH] FAIL: inferred latch ($$_DLATCH_) cells detected!"; exit 1; \
	fi; \
	cells=$$(grep -oE '[0-9]+ cells$$' sim/synth.log | tail -1 | grep -oE '[0-9]+'); \
	depth=$$(grep -oE 'length=[0-9]+' sim/synth.log | tail -1 | grep -oE '[0-9]+'); \
	echo "[SYNTH] cells=$${cells:-?}  logic-depth(ltp)=$${depth:-?}  ceilings: cells<=$(SYNTH_MAX_CELLS) depth<=$(SYNTH_MAX_DEPTH)"; \
	echo "[SYNTH] gate-level netlist: sim/synth_netlist.v  (full stat/ltp: sim/synth.log)"; \
	fail=0; \
	if [ -n "$$cells" ] && [ "$$cells" -gt "$(SYNTH_MAX_CELLS)" ]; then \
		echo "[SYNTH] FAIL: cell count $$cells exceeds ceiling $(SYNTH_MAX_CELLS)"; fail=1; \
	fi; \
	if [ -n "$$depth" ] && [ "$$depth" -gt "$(SYNTH_MAX_DEPTH)" ]; then \
		echo "[SYNTH] FAIL: logic depth $$depth exceeds ceiling $(SYNTH_MAX_DEPTH)"; fail=1; \
	fi; \
	[ "$$fail" -eq 0 ] || exit 1; \
	echo "[SYNTH] PASS: no latches; area & timing-proxy within ceilings"

# cdc: structural clock-domain-crossing audit (Yosys). Blackboxes the sanctioned
# synchronizers (async_fifo / cdc_sync / reset_sync / credit_pulse_sync), then
# asserts the remaining clk / mem_clk flop logic is combinationally separable — so
# any crossing that bypasses a synchronizer fails the build (non-zero exit). Skips
# cleanly if yosys is absent.
cdc:
	@set -e; \
	command -v yosys >/dev/null 2>&1 || { echo "[CDC] yosys not on PATH; skipping"; exit 0; }; \
	echo "[CDC] auditing clock-domain crossings..."; \
	mkdir -p sim; \
	yosys verification/cdc/cdc_audit.ys > sim/cdc.log 2>&1 || { \
		echo "[CDC] FAIL: unsynchronized clock-domain crossing (see sim/cdc.log)"; \
		grep -i 'Assertion failed' sim/cdc.log || true; exit 1; }; \
	echo "[CDC] PASS: every clock-domain crossing goes through a sanctioned synchronizer"

# dft: T4 DFT scan-readiness audit (Yosys, OSS — no PDK). On the synthesized netlist,
#      asserts latch-free + no combinational loops (HARD gates) and inventories flops /
#      reset controllability / async set-reset / RAM for scan planning. Scan insertion +
#      ATPG + MBIST = needs-license (see syn/dft/DFT_PLAN.md).
dft:
	@command -v yosys >/dev/null 2>&1 || { echo "[DFT] yosys not on PATH; skipping"; exit 0; }
	@bash $(CURDIR)/syn/dft/scan_readiness.sh

# lp: T3 low-power UPF consistency lint (tclsh, OSS — no PDK). Cross-checks the IEEE-1801
#     UPF (domains / supplies / isolation / retention / power-state table) for internal
#     consistency. Power-aware sim + RTL<->UPF LEC = needs-license (see syn/lp/LP_PLAN.md).
lp:
	@command -v tclsh >/dev/null 2>&1 || { echo "[LP] tclsh not on PATH; skipping"; exit 0; }
	@tclsh $(CURDIR)/syn/lp/upf_lint.tcl $(CURDIR)/syn/lp/cxl_lpddr5x.upf

# ppa: T6 PPA proxy baseline (Yosys, OSS — no PDK). Tracks generic cells + flops (area) and
#      logic depth / ltp (timing). Real area/power/timing = needs-pdk (syn/ppa/PPA_PLAN.md).
ppa:
	@bash $(CURDIR)/syn/ppa/ppa.sh

# pkg: T7 packaging gate (OSS). Validates the IP-XACT (IEEE 1685-2014) component:
#      well-formed + structural + a hard IP-XACT<->RTL model-port match (fails on drift).
pkg:
	@command -v xmllint >/dev/null 2>&1 || { echo "[PKG] xmllint not on PATH; skipping"; exit 0; }
	@bash $(CURDIR)/pkg/check_ipxact.sh

# gls: T6 zero-delay gate-level sim (Yosys + Icarus, OSS). NOTE: for this block the OSS
#      generic-synth GLS does NOT close — the unreset dual-clock async-FIFO RAM (lowered to
#      registers) reads X in the smoke test (X-pessimism, not a design bug: RTL sim + formal
#      pass). See syn/gls/T6_PLAN.md. The gate is authored here but is NOT part of `ci` /
#      the green path; the clean run (SDF GLS + compiled RAM model) is needs-pdk.
gls:
	@bash $(CURDIR)/syn/gls/gls.sh

# doc: build the design-spec PDF (delegates to doc/; pandoc + a LaTeX engine).
# Skips cleanly if pandoc / no LaTeX engine is present, so it never blocks a build.
doc:
	$(MAKE) -C doc

# Comprehensive local run.
ci: regress coverage sva formal cocotb synth cdc dft lp ppa pkg rr-replay
	@echo "[CI] regress + coverage + sva + formal + cocotb + synth + cdc + dft + lp + ppa + pkg + rr-replay PASSED"
	@echo "[CI] note: T6 gls is authored but not in the green path (needs-pdk; see syn/gls/T6_PLAN.md)"

# Random regression (verification/random/README.md): cocotb scoreboard + Icarus, seeded stimulus.
N      ?= 10
JOBS   ?= 2
SEED   ?= 1
CONFIG ?=
RUN    ?=
rr-build:
	$(MAKE) -C verification/random $(CURDIR)/verification/random/build/sim.vvp

rr: rr-build
	python3 verification/random/rr.py run --n $(N) --jobs $(JOBS) --seed $(SEED) $(if $(CONFIG),--config $(CONFIG))

rr-triage:
	python3 verification/random/rr.py triage $(if $(RUN),--run $(RUN))

rr-replay: rr-build
	python3 verification/random/rr.py replay

clean:
	$(MAKE) -C verification/directed clean
	rm -rf verification/random/build verification/random/runs verification/random/results.xml
	-$(MAKE) -C verification/formal clean
	-$(MAKE) -C verification/uvm clean
	rm -rf $(COV_DIR) $(SVA_DIR) $(VCD_DIR) $(RAND_DIR) $(PERF_DIR) sim/coverage.info sim/synth.log sim/synth_netlist.v sim/cdc.log sim/tb_timing_model

# shared swarm/infra targets (markrthomas/dv-swarm-kit)
# --- T7 full XSD validation + release bundle; T2/T6 sky130 silicon run (kit templates/signoff/) ---
include pkg/pkg-xsd.mk
RELEASE_OUT ?= dist
REL_NAME := cxl-lpddr5x-bridge
PNR_TOPS ?= cxl_lpddr5x_bridge
.PHONY: release release-verify release-check pnr gls-sky130

release:
	@test -n "$(VERSION)" || { echo "usage: make release VERSION=x.y.z"; exit 2; }
	python3 $(CURDIR)/scripts/make_release.py --version $(VERSION) --out $(RELEASE_OUT) $(if $(ALLOW_DIRTY),--allow-dirty)

release-verify:
	@test -n "$(VERSION)" || { echo "usage: make release-verify VERSION=x.y.z"; exit 2; }
	python3 $(CURDIR)/scripts/make_release.py --verify $(RELEASE_OUT)/$(REL_NAME)-$(VERSION).tar.gz

# Dry run (CI): two builds must be byte-identical and verify. Not a release (T0 open).
release-check:
	python3 $(CURDIR)/scripts/make_release.py --version 0.0.0-ci --out /tmp/rel-a $(if $(ALLOW_DIRTY),--allow-dirty)
	python3 $(CURDIR)/scripts/make_release.py --version 0.0.0-ci --out /tmp/rel-b $(if $(ALLOW_DIRTY),--allow-dirty)
	cmp /tmp/rel-a/$(REL_NAME)-0.0.0-ci.tar.gz /tmp/rel-b/$(REL_NAME)-0.0.0-ci.tar.gz && echo "[REL] reproducible: two builds are byte-identical"
	python3 $(CURDIR)/scripts/make_release.py --verify /tmp/rel-a/$(REL_NAME)-0.0.0-ci.tar.gz

# Heavy (LibreLane in Docker, ~GBs): run in CI (.github/workflows/silicon.yml), not locally.
pnr:
	@for t in $(or $(TOP),$(PNR_TOPS)); do bash $(CURDIR)/syn/pnr/run_pnr.sh $$t || exit 1; done

gls-sky130:
	@for t in $(or $(TOP),$(PNR_TOPS)); do bash $(CURDIR)/syn/pnr/gls_sky130.sh $$t || exit 1; done

include swarm.mk

# shared DV metrics targets: metrics dashboard rr-metrics railway-import (markrthomas/dv-swarm-kit)
include metrics/metrics.mk
