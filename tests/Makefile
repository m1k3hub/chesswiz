# Makefile for Scidb Test Suite
# ======================================================================

SHELL := /bin/bash
TCLSH := tclsh
# The suite's geometry surface is 1920x1080: that is the size its dialog,
# inset and menu scenarios are written for, the size the mission's own app
# test command uses, and the size every file of the VAL-CROSS-003 baseline
# and final evidence runs used (with openbox). Xvfb's default (1280x1024) is
# a different surface -- dialog strips, the scroll rung and the below-floor
# video fixture are sized from it -- so a run there exercises scenarios the
# suite does not describe rather than the surface it does.
XVFB_RUN := xvfb-run -a -s '-screen 0 1920x1080x24' </dev/null
# Some app tests exercise real window-manager behavior (menu fullscreen,
# focus, frame extents). The suite's isolation harness has always started
# openbox on the Xvfb display; do the same here so `make app-tcl` tests the
# surface the tests describe instead of a bare X server without a WM.
APP_WM := $(shell command -v openbox 2>/dev/null)
ifeq ($(APP_WM),)
APP_TCL_RUN = $(SRC_DIR)/tkchesswiz $(TEST_DIR)run_app_tests.tcl -verbose $(APP_TCL_ARGS)
else
APP_TCL_RUN = bash -c '$(APP_WM) >/dev/null 2>&1 & sleep 1; exec $(SRC_DIR)/tkchesswiz $(TEST_DIR)run_app_tests.tcl -verbose $(APP_TCL_ARGS)'
endif
# The classifier-mechanics tests use a stand-in classifier with no
# calibration; the calibration gate itself is tested with this unset
# (systemone-qualified in tests/test_app_systemone.tcl).
export SCIDB_AI_UNCALIBRATED := 1
CXX := g++
CXXFLAGS := -std=c++17 -Wall -Wextra -O2

# Directories
TEST_DIR := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))
ROOT_DIR := $(abspath $(TEST_DIR)/..)
SRC_DIR := $(ROOT_DIR)/src
TCL_DIR := $(ROOT_DIR)/tcl

# Native Mac tests must use the same static Tcl/Tk sysroot as the app.
# The system Tcl is older and the Linux include/library paths do not exist.
TEST_TCL_INCLUDE := -I/usr/include/tcl8.6
TEST_TCL_LIBS := -ltcl8.6
TEST_TK_LIBS := -ltk8.6
ifeq ($(shell uname -s),Darwin)
include $(ROOT_DIR)/Makefile.in
CXXFLAGS += -std=c++17 -Wextra $(OPTIMIZE)
TEST_TCL_INCLUDE := $(TCL_INCLUDE)
TEST_TCL_LIBS := $(TCL_LIBRARY) $(ZLIB_LIB)
TEST_TK_LIBS := $(TK_LIBRARY)
endif

# Test files
TCL_TESTS := $(wildcard $(TEST_DIR)test_*.tcl)
CPP_TESTS := $(TEST_DIR)test_cpp_backend.cpp

# Output
TEST_REPORT := $(TEST_DIR)test_report.txt
COVERAGE_DIR := $(TEST_DIR)coverage

# ==============================================================================
# Targets
# ==============================================================================

# Targets share build outputs (test_cpp_backend, src/ test binaries) and
# fixed log paths, and the Tcl suite itself shells out to `make cpp`
# (test_audit_regressions.tcl).  Under `make -j` those would race: one
# job relinking or deleting what another is executing.  Run serially.
.NOTPARALLEL:

.PHONY: all test tcl app-tcl smoke cpp cpp-src 2cbh-elo ai-tests chess-facts ai-facts ai-claims ai-engine ai-eco ai-generate ai-ui ai-tools ai-precedent ai-narrate ai-annotations ai-rhetoric corpus-tests clean distclean help report

all: tcl app-tcl cpp ai-tests corpus-tests

# Conventional alias expected by many scripts and contributors.
test: all

# App-backed AI grounding suites. They need the tkscidb shell (app-only
# ::scidb::ai::* commands) and use their own pass/fail harness, so the
# plain-tclsh runner cannot run or count them. Run them here, sequentially,
# so `make test` / `make ci` actually gate on them.
AI_TESTS := chess-facts ai-facts ai-claims ai-engine ai-eco ai-generate ai-ui ai-tools ai-precedent ai-narrate ai-annotations ai-rhetoric ai-batch ai-calibrate ai-journal

ai-tests:
	@echo "Running AI grounding suites..."
	@for t in $(AI_TESTS); do \
		$(MAKE) --no-print-directory $$t || exit 1; \
	done

# Corpus tooling (Python; no app needed): precedent index and annotation extractor.
corpus-tests:
	@echo "Running corpus tests..."
	@python3 $(TEST_DIR)test_corpus_precedent.py
	@python3 $(TEST_DIR)test_annotation_extract.py
	@python3 $(TEST_DIR)test_annotation_index.py

# ==============================================================================
# Tcl Tests
# ==============================================================================

tcl: $(TEST_DIR)run_all.tcl
	@echo "Running Tcl test suite..."
	@set -o pipefail; $(TCLSH) $(TEST_DIR)run_all.tcl -verbose 2>&1 | tee $(TEST_REPORT)

tcl-quiet: $(TEST_DIR)run_all.tcl
	@$(TCLSH) $(TEST_DIR)run_all.tcl 2>&1

tcl-match:
	@$(TCLSH) $(TEST_DIR)run_all.tcl -match "$(PATTERN)"

app-tcl: $(TEST_DIR)run_app_tests.tcl $(TEST_DIR)run_app_driver.tcl
	@echo "Running app-backed Tcl test suite..."
	@$(MAKE) -C $(ROOT_DIR)/tcl SUFFIX= chesswiz
	@rm -f $(TEST_DIR)app_test_report.txt
	@# A fresh home each run: the suite must not depend on the developer's
	@# saved layout and settings (~/.chesswiz), as on a CI machine.
	@rm -rf $(TEST_DIR)tmp-app/app-home && mkdir -p $(TEST_DIR)tmp-app/app-home
	@HOME=$(abspath $(TEST_DIR)tmp-app/app-home) $(XVFB_RUN) $(APP_TCL_RUN) > $(TEST_DIR)app_test.log 2>&1; \
		rc=$$?; cat $(TEST_DIR)app_test.log; \
		if [ $$rc -ne 0 ]; then echo "APP-TCL: runner failed with exit code $$rc"; exit $$rc; fi; \
		grep -q "STATUS: PASSED" $(TEST_DIR)app_test_report.txt || { echo "APP-TCL: run did not report STATUS: PASSED"; exit 1; }

# ==============================================================================
# C++ Tests
# ==============================================================================

smoke:
	@echo "Running headless startup smoke test..."
	@timeout 30 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)startup_smoke.tcl > /tmp/scidb-smoke.log 2>&1; \
		rc=$$?; cat /tmp/scidb-smoke.log; \
		if [ $$rc -eq 124 ]; then \
			echo "STARTUP-SMOKE: FAILED (hung, killed by timeout)"; exit 1; \
		fi; \
		if grep -q "STARTUP-SMOKE: OK" /tmp/scidb-smoke.log && ! grep -q "FAIL" /tmp/scidb-smoke.log \
			&& [ $$rc -eq 0 ]; then \
			exit 0; \
		fi; \
		echo "STARTUP-SMOKE: FAILED (exit $$rc)"; exit 1

SRC_CPP_TESTS := test_html_core test_scm_media test_scriptstream test_media_extract test_corr_moveinfo

# Chess anatomy fact extractor -- grounded JSON facts for the language layer.
# The probe is standalone, so it is built here rather than in src/.
chess-facts:
	@echo "Building probe_chess_facts..."
	@$(MAKE) -C $(SRC_DIR) probe_chess_facts >/tmp/scidb-chess-facts-build.log 2>&1 || \
		{ echo "FAIL: probe_chess_facts build"; tail -30 /tmp/scidb-chess-facts-build.log; exit 1; }
	@python3 $(TEST_DIR)test_chess_facts.py

# The same facts through the Tcl binding, exercised in the real app shell
# (needs Xvfb because tcl::init pulls in the Treectrl option machinery).
ai-facts:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-facts-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-facts-build.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_facts.tcl 2>&1 \
		| tee /tmp/scidb-ai-facts.log | grep -E "PASS|FAIL|AI-FACTS-FAILURES"
	@grep -q "AI-FACTS-FAILURES: 0" /tmp/scidb-ai-facts.log

# The claim checker: generated prose vs. grounded facts.
ai-claims:
	@echo "Building tkchesswiz and chesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-claims-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-claims-build.log; exit 1; }
	@$(MAKE) -C $(ROOT_DIR)/tcl >/tmp/scidb-ai-claims-tcl.log 2>&1 || \
		{ echo "FAIL: chesswiz build"; tail -30 /tmp/scidb-ai-claims-tcl.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_claims.tcl 2>&1 \
		| tee /tmp/scidb-ai-claims.log | grep -E "PASS|FAIL|AI-CLAIMS-FAILURES"
	@grep -q "AI-CLAIMS-FAILURES: 0" /tmp/scidb-ai-claims.log

# Engine facts: evaluation and move classification via a UCI engine.
ai-engine:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-engine-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-engine-build.log; exit 1; }
	@timeout 240 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_engine.tcl 2>&1 \
		| tee /tmp/scidb-ai-engine.log | grep -E "PASS|FAIL|SKIP|AI-ENGINE-FAILURES"
	@grep -q "AI-ENGINE-FAILURES: 0" /tmp/scidb-ai-engine.log

# Opening theory: ECO identification for a move line.
ai-eco:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-eco-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-eco-build.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_eco.tcl 2>&1 \
		| tee /tmp/scidb-ai-eco.log | grep -E "PASS|FAIL|AI-ECO-FAILURES"
	@grep -q "AI-ECO-FAILURES: 0" /tmp/scidb-ai-eco.log

# Grounded generation: prompt -> provider -> claim check -> retry (stub provider).
ai-generate:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-generate-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-generate-build.log; exit 1; }
	@timeout 200 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_generate.tcl 2>&1 \
		| tee /tmp/scidb-ai-generate.log | grep -E "PASS|FAIL|AI-GENERATE-FAILURES"
	@grep -q "AI-GENERATE-FAILURES: 0" /tmp/scidb-ai-generate.log

# UI wiring: HTML rendering and the asynchronous generate path.
ai-ui:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-ui-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-ui-build.log; exit 1; }
	@timeout 200 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_ui.tcl 2>&1 \
		| tee /tmp/scidb-ai-ui.log | grep -E "PASS|FAIL|AI-UI-FAILURES"
	@grep -q "AI-UI-FAILURES: 0" /tmp/scidb-ai-ui.log

# Engine-as-tool grounding (model calls Stockfish during generation).
ai-tools:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-tools-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-tools-build.log; exit 1; }
	@timeout 250 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_tools.tcl 2>&1 \
		| tee /tmp/scidb-ai-tools.log | grep -E "PASS|FAIL|SKIP|AI-TOOLS-FAILURES"
	@grep -q "AI-TOOLS-FAILURES: 0" /tmp/scidb-ai-tools.log

# Master-precedent evidence wired into the narration prompt.
ai-precedent:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-precedent-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-precedent-build.log; exit 1; }
	@timeout 250 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_precedent.tcl 2>&1 \
		| tee /tmp/scidb-ai-precedent.log | grep -E "PASS|FAIL|SKIP|AI-PRECEDENT-FAILURES"
	@grep -q "AI-PRECEDENT-FAILURES: 0" /tmp/scidb-ai-precedent.log

# Engine-native anatomy from the custom Stockfish fork (narrate).
ai-narrate:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-narrate-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-narrate-build.log; exit 1; }
	@timeout 250 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_narrate.tcl 2>&1 \
		| tee /tmp/scidb-ai-narrate.log | grep -E "PASS|FAIL|SKIP|AI-NARRATE-FAILURES"
	@grep -q "AI-NARRATE-FAILURES: 0" /tmp/scidb-ai-narrate.log

# The advisory rhetoric/coverage second opinion on generated prose.
ai-rhetoric:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-rhetoric-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-rhetoric-build.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_rhetoric.tcl 2>&1 \
		| tee /tmp/scidb-ai-rhetoric.log | grep -E "PASS|FAIL|SKIP|AI-RHETORIC-FAILURES"
	@grep -q "AI-RHETORIC-FAILURES: 0" /tmp/scidb-ai-rhetoric.log

# The decision / override journal that feeds threshold autotune.
ai-journal:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-journal-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-journal-build.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_journal.tcl 2>&1 \
		| tee /tmp/scidb-ai-journal.log | grep -E "PASS|FAIL|AI-JOURNAL-FAILURES"
	@grep -q "AI-JOURNAL-FAILURES: 0" /tmp/scidb-ai-journal.log

# The calibration math and the per-backend threshold file.
ai-calibrate:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-calibrate-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-calibrate-build.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_calibrate.tcl 2>&1 \
		| tee /tmp/scidb-ai-calibrate.log | grep -E "PASS|FAIL|AI-CALIBRATE-FAILURES"
	@grep -q "AI-CALIBRATE-FAILURES: 0" /tmp/scidb-ai-calibrate.log

# The batch helper: concurrency, dedupe, resume, progress, graceful fallback.
ai-batch:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-batch-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-batch-build.log; exit 1; }
	@timeout 120 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_batch.tcl 2>&1 \
		| tee /tmp/scidb-ai-batch.log | grep -E "PASS|FAIL|AI-BATCH-FAILURES"
	@grep -q "AI-BATCH-FAILURES: 0" /tmp/scidb-ai-batch.log

# Annotation exemplars joined to positions by key.
ai-annotations:
	@echo "Building tkchesswiz..."
	@$(MAKE) -C $(SRC_DIR) tkchesswiz >/tmp/scidb-ai-annotations-build.log 2>&1 || \
		{ echo "FAIL: tkchesswiz build"; tail -30 /tmp/scidb-ai-annotations-build.log; exit 1; }
	@timeout 250 $(XVFB_RUN) $(SRC_DIR)/tkchesswiz $(TEST_DIR)test_ai_annotations.tcl 2>&1 \
		| tee /tmp/scidb-ai-annotations.log | grep -E "PASS|FAIL|SKIP|AI-ANNOTATIONS-FAILURES"
	@grep -q "AI-ANNOTATIONS-FAILURES: 0" /tmp/scidb-ai-annotations.log

cpp: $(TEST_DIR)test_cpp_backend $(TEST_DIR)test_corr_duration $(TEST_DIR)test_mstl_core $(TEST_DIR)test_lzo_stream $(TEST_DIR)test_zstream_tell $(TEST_DIR)test_parser_bounds $(TEST_DIR)test_board_rules tk-rangelist cpp-src 2cbh-elo
	@chmod +x "$(TEST_DIR)test_cpp_backend"
	@echo "Running C++ backend tests..."
	@"$(TEST_DIR)test_cpp_backend"
	@echo "Running correspondence-duration tests..."
	@chmod +x "$(TEST_DIR)test_corr_duration"
	@"$(TEST_DIR)test_corr_duration"
	@echo "Running mstl container tests (AddressSanitizer)..."
	@"$(TEST_DIR)test_mstl_core"
	@"$(TEST_DIR)test_lzo_stream"
	@"$(TEST_DIR)test_zstream_tell"
	@echo "Running binary parser bounds tests..."
	@"$(TEST_DIR)test_parser_bounds"
	@echo "Running board rules tests (perft and random games)..."
	@"$(TEST_DIR)test_board_rules"

# 2CBH (ChessBase 17+) index-record Elo decode, checked against ground truth
# taken from the fixture's own source PGN.  Header-only: it exercises
# db::cb2::readIndexElo (src/db/2cbh/cb2_elo.h), the one helper shared by
# cb2::Codec and the 2cbh2pgn converter, so it needs no library link.
# The expected values are checked in, so the 763 MB PGN is never parsed at
# test time; regenerate them with tests/tmp-app/2cbh-elo/gen_elo_sample.py.
# The fixture itself is read-only and machine-local, so the test reports SKIP
# and exits 0 when CBH_FIXTURE_DIR does not hold it (CI without the fixture).
CBH_FIXTURE_DIR ?= /media/michael-g-thomas/sas_mirror/chess/pgn

$(TEST_DIR)2cbh_elo_validation: $(TEST_DIR)2cbh_elo_validation.cpp $(SRC_DIR)/db/2cbh/cb2_elo.h $(SRC_DIR)/db/2cbh/cb2_index.h
	@echo "Compiling 2CBH Elo validation..."
	@$(CXX) $(CXXFLAGS) \
		-I$(SRC_DIR) -I$(SRC_DIR)/db -I$(SRC_DIR)/sys -I$(SRC_DIR)/util -I$(SRC_DIR)/mstl \
		-o $@ $<

2cbh-elo: $(TEST_DIR)2cbh_elo_validation
	@echo "Running 2CBH Elo validation..."
	@chmod +x "$(TEST_DIR)2cbh_elo_validation"
	@"$(TEST_DIR)2cbh_elo_validation" "$(TEST_DIR)fixtures/2cbh_elo_sample.tsv" "$(CBH_FIXTURE_DIR)"

# Self-contained C++ unit tests that live in src/ and build through the main
# Makefile (html sanitizer, .scm/.cbm manifest parsers, script-stream decoder,
# media extraction, correspondence MoveInfo).  Each must exit non-zero on
# failure; noisy success output is captured and only the status is reported.
# The text widget's range lists against a model (src/tk/text/tkRangeList.c).
TK_RANGELIST_INC := -I$(SRC_DIR)/tk/text -I$(SRC_DIR)/tk/tk8.6 -I$(SRC_DIR)/tk \
	-I/usr/include/tcl8.6 -I/usr/include/tcl8.6/tk-private/generic -I/usr/include/tcl8.6/tk-private/unix \
	-I/usr/include/tcl8.6/tcl-private/generic -I/usr/include/tcl8.6/tcl-private/unix
ifeq ($(shell uname -s),Darwin)
TK_RANGELIST_INC := -DMAC_OSX_TK -I$(SRC_DIR)/tk/text -I$(SRC_DIR)/tk/tk8.6 -I$(SRC_DIR)/tk \
	$(TCL_INCLUDE) $(TK_INCLUDE)
endif
tk-rangelist:
	@echo "Running text widget range list tests..."
	@binary=$$(mktemp "$${TMPDIR:-/tmp}/scidb-test-tk-rangelist.XXXXXX") || exit 1; \
	trap 'rm -f "$$binary"' EXIT; \
	$(CC) -std=gnu99 $(TK_RANGELIST_INC) -o "$$binary" $(TEST_DIR)test_tk_rangelist.c \
		$(SRC_DIR)/tk/text/tkRangeList.c $(TEST_TCL_LIBS) $(TEST_TK_LIBS) && "$$binary"

cpp-src:
	@echo "Building src/ self-contained C++ tests..."
	@$(MAKE) -C $(SRC_DIR) $(SRC_CPP_TESTS) test_sci_result >/tmp/scidb-cpp-src-build.log 2>&1 || \
		{ echo "FAIL: src/ C++ test build"; tail -30 /tmp/scidb-cpp-src-build.log; exit 1; }
	@echo "Running src/ self-contained C++ tests..."
	@for t in $(SRC_CPP_TESTS); do \
		log=/tmp/scidb-test-$$t.log; \
		if "$(SRC_DIR)/$$t" >$$log 2>&1; then \
			echo "PASS: $$t"; \
		else \
			echo "FAIL: $$t"; tail -20 $$log; exit 1; \
		fi; \
	done
	@d=$$(mktemp -d "$${TMPDIR:-/tmp}/scidb-sci-result.XXXXXX") || exit 1; \
	if "$(SRC_DIR)/test_sci_result" $$d >/tmp/scidb-test-sci-result.log 2>&1; then \
		rm -rf "$$d"; echo "PASS: test_sci_result"; \
	else \
		rm -rf "$$d"; echo "FAIL: test_sci_result"; tail -20 /tmp/scidb-test-sci-result.log; exit 1; \
	fi

# mstl containers under AddressSanitizer: m_string.cpp is compiled in so the
# string code is instrumented too (it wins over the archive's copy).
$(TEST_DIR)test_mstl_core: $(TEST_DIR)test_mstl_core.cpp $(SRC_DIR)/mstl/m_string.cpp $(SRC_DIR)/mstl/m_vector.ipp \
		$(SRC_DIR)/sys/libsys.a
	@echo "Compiling mstl container tests..."
	@$(CXX) -std=c++17 -g -O1 -fsanitize=address -fno-omit-frame-pointer -DBROKEN_LINKER_HACK=1 -Wno-terminate \
		-Wno-format-security -Wno-cpp \
		-I$(SRC_DIR) -I$(SRC_DIR)/mstl -I$(SRC_DIR)/sys -I$(SRC_DIR)/util $(TEST_TCL_INCLUDE) \
		-o $@ $< $(SRC_DIR)/mstl/m_string.cpp \
		$(SRC_DIR)/mstl/libmstl.a $(SRC_DIR)/sys/libsys.a $(SRC_DIR)/mstl/libmstl.a -lpthread $(TEST_TCL_LIBS)

# ZStream zip reading with tellg per line (macOS funopen read-ahead).
$(TEST_DIR)test_zstream_tell: $(TEST_DIR)test_zstream_tell.cpp $(SRC_DIR)/util/libutil.a
	@echo "Compiling zip stream tests..."
	@$(CXX) -std=c++17 -O1 -g -DBROKEN_LINKER_HACK=1 -Wno-cpp \
		-I$(SRC_DIR) -I$(SRC_DIR)/mstl -I$(SRC_DIR)/util $(TEST_TCL_INCLUDE) -o $@ $< \
		$(SRC_DIR)/util/libutil.a $(SRC_DIR)/util/minizip/libminizip.a \
		$(SRC_DIR)/sys/libsys.a $(SRC_DIR)/mstl/libmstl.a -lpthread $(TEST_TCL_LIBS) $(or $(ZZIPLIB_LIB),-lzzip) -lz

# LzoByteStream is not in libutil (nothing uses it yet), so its sources
# and minilzo are compiled in; u_byte_stream.cpp wins over the archive's.
$(TEST_DIR)test_lzo_stream: $(TEST_DIR)test_lzo_stream.cpp $(SRC_DIR)/util/u_lzo_byte_stream.cpp \
		$(SRC_DIR)/util/u_lzo.cpp $(SRC_DIR)/util/u_byte_stream.cpp $(SRC_DIR)/util/libutil.a
	@echo "Compiling LZO stream tests..."
	@$(CC) -O1 -g -c -o $@-minilzo.o $(SRC_DIR)/util/lzo/minilzo.c
	@$(CXX) -std=c++17 -g -O1 -fsanitize=address -fno-omit-frame-pointer -DBROKEN_LINKER_HACK=1 \
		-Wno-cpp -I$(SRC_DIR) -I$(SRC_DIR)/mstl -I$(SRC_DIR)/util $(TEST_TCL_INCLUDE) \
		-o $@ $< $(SRC_DIR)/util/u_lzo_byte_stream.cpp $(SRC_DIR)/util/u_lzo.cpp \
		$(SRC_DIR)/util/u_byte_stream.cpp $@-minilzo.o \
		$(SRC_DIR)/util/libutil.a $(SRC_DIR)/sys/libsys.a $(SRC_DIR)/mstl/libmstl.a \
		-lpthread $(TEST_TCL_LIBS) -lz
	@rm -f $@-minilzo.o

$(TEST_DIR)test_parser_bounds: $(TEST_DIR)test_parser_bounds.cpp $(SRC_DIR)/db/libdb.a
	@echo "Compiling binary parser bounds tests..."
	@$(CXX) $(CXXFLAGS) -Wno-terminate \
		-I$(SRC_DIR) -I$(SRC_DIR)/db -I$(SRC_DIR)/sys -I$(SRC_DIR)/util -I$(SRC_DIR)/mstl $(TEST_TCL_INCLUDE) \
		-o $@ $< \
		$(SRC_DIR)/db/libdb.a $(SRC_DIR)/util/libutil.a $(SRC_DIR)/sys/libsys.a $(SRC_DIR)/mstl/libmstl.a \
		$(SRC_DIR)/util/libTeXt/libTeXt.a $(SRC_DIR)/util/libharu/libharu.a \
		$(SRC_DIR)/util/libhyphenate/libhyphenate.a $(SRC_DIR)/util/universalchardet/libchardet.a \
		$(SRC_DIR)/util/minizip/libminizip.a \
		$(TEST_TCL_LIBS) -lpthread -lz $(or $(ZZIPLIB_LIB),-lzzip) $(or $(EXPAT_LIB),-lexpat)

$(TEST_DIR)test_board_rules: $(TEST_DIR)test_board_rules.cpp $(SRC_DIR)/db/libdb.a
	@echo "Compiling board rules tests..."
	@$(CXX) $(CXXFLAGS) -Wno-terminate \
		-I$(SRC_DIR) -I$(SRC_DIR)/db -I$(SRC_DIR)/sys -I$(SRC_DIR)/util -I$(SRC_DIR)/mstl $(TEST_TCL_INCLUDE) \
		-o $@ $< \
		$(SRC_DIR)/db/libdb.a $(SRC_DIR)/util/libutil.a $(SRC_DIR)/sys/libsys.a $(SRC_DIR)/mstl/libmstl.a \
		$(TEST_TCL_LIBS) -lpthread -lz

$(TEST_DIR)test_corr_duration: $(TEST_DIR)test_corr_duration.cpp $(SRC_DIR)/db/libdb.a
	@echo "Compiling correspondence-duration tests..."
	@$(CXX) $(CXXFLAGS) \
		-I$(SRC_DIR) -I$(SRC_DIR)/db -I$(SRC_DIR)/sys -I$(SRC_DIR)/util -I$(SRC_DIR)/mstl \
		-o $@ $< \
		$(SRC_DIR)/db/libdb.a $(SRC_DIR)/util/libutil.a $(SRC_DIR)/sys/libsys.a $(SRC_DIR)/mstl/libmstl.a -lz


$(TEST_DIR)test_cpp_backend: $(CPP_TESTS)
	@echo "Compiling C++ tests..."
	@$(CXX) $(CXXFLAGS) \
		-I$(SRC_DIR) \
		-I$(SRC_DIR)/db \
		-I$(SRC_DIR)/sys \
		-I$(SRC_DIR)/util \
		-I$(SRC_DIR)/mstl \
		$(TEST_TCL_INCLUDE) \
		-o $@ $< \
		$(SRC_DIR)/db/libdb.a \
		$(SRC_DIR)/util/libutil.a \
		$(SRC_DIR)/sys/libsys.a \
		$(SRC_DIR)/mstl/libmstl.a \
		$(SRC_DIR)/util/libTeXt/libTeXt.a \
		$(SRC_DIR)/util/libharu/libharu.a \
		$(SRC_DIR)/util/libhyphenate/libhyphenate.a \
		$(SRC_DIR)/util/universalchardet/libchardet.a \
		$(SRC_DIR)/util/minizip/libminizip.a \
		$(TEST_TCL_LIBS) -lexpat -lz -lpthread

# ==============================================================================
# Individual Test Targets
# ==============================================================================

test-core:
	@echo "=== Core Tests ==="
	@$(TCLSH) $(TEST_DIR)/test_core.tcl

test-database:
	@echo "=== Database Tests ==="
	@$(TCLSH) $(TEST_DIR)/test_database.tcl

test-widgets:
	@echo "=== Widget Tests ==="
	@$(TCLSH) $(TEST_DIR)/test_widgets.tcl

test-export:
	@echo "=== Export Tests ==="
	@$(TCLSH) $(TEST_DIR)/test_export.tcl

test-board:
	@echo "=== Board Tests ==="
	@$(TCLSH) $(TEST_DIR)/test_board.tcl

# ==============================================================================
# Coverage (requires tcov/tclcov)
# ==============================================================================

coverage: 
	@echo "Note: Coverage requires tclcov or similar tool"
	@echo "Install with: tlmgr install tclcov"
	@# tclcov -output $(COVERAGE_DIR) $(TEST_DIR)/run_all.tcl

# ==============================================================================
# CI/CD Integration
# ==============================================================================

ci: clean tcl app-tcl cpp report ai-tests corpus-tests
	@echo "CI build complete"

report: $(TEST_REPORT)
	@echo "Test report generated: $(TEST_REPORT)"

$(TEST_REPORT): 
	@$(TCLSH) $(TEST_DIR)run_all.tcl > $@ 2>&1 || true

# ==============================================================================
# Cleanup
# ==============================================================================

clean:
	@echo "Cleaning test artifacts..."
	@rm -rf $(TEST_DIR)tmp/* $(TEST_DIR)tmp-pdf/*
	@find $(TEST_DIR)tmp-app -maxdepth 1 -name 'no-open-*' -exec rm -rf {} + 2>/dev/null || true
	@rm -f $(TEST_DIR)test_cpp_backend $(TEST_DIR)test_corr_duration \
		$(TEST_DIR)test_mstl_core $(TEST_DIR)test_lzo_stream \
		$(TEST_DIR)test_zstream_tell $(TEST_DIR)test_parser_bounds \
		$(TEST_DIR)test_board_rules \
		$(TEST_DIR)2cbh_elo_validation
	@rm -f $(TEST_REPORT) $(TEST_DIR)app_test_report.txt
	@rm -rf $(COVERAGE_DIR)
	@find $(TEST_DIR) -maxdepth 2 -name "*.tcl~" -delete
	@find $(TEST_DIR) -maxdepth 2 -name "*.log" -delete

distclean: clean
	@rm -rf $(TEST_DIR)__pycache__
	@rm -rf $(TEST_DIR).pytest_cache

# ==============================================================================
# Help
# ==============================================================================

help:
	@echo "Scidb Test Suite"
	@echo "================"
	@echo ""
	@echo "Targets:"
	@echo "  all          - Run all tests (Tcl + C++)"
	@echo "  tcl          - Run Tcl tests only"
	@echo "  cpp          - Run C++ tests only"
	@echo "  2cbh-elo     - Run the 2CBH Elo decode validation (SKIPs without the fixture)"
	@echo "  test-core    - Run core utility tests"
	@echo "  test-database- Run database operation tests"
	@echo "  test-widgets - Run widget tests (requires X11)"
	@echo "  test-export  - Run import/export tests"
	@echo "  test-board   - Run board/position tests"
	@echo "  ci           - Run all tests for CI/CD"
	@echo "  report       - Generate test report"
	@echo "  coverage     - Generate coverage report"
	@echo "  clean        - Remove test artifacts"
	@echo "  help         - Show this help"
	@echo ""
	@echo "Options:"
	@echo "  PATTERN=xxx  - Filter tests by pattern (e.g., make tcl-match PATTERN=db*)"
	@echo ""
	@echo "Examples:"
	@echo "  make tcl                    # Run all Tcl tests"
	@echo "  make tcl-match PATTERN=move # Run only move-related tests"
	@echo "  make test-database          # Run database tests only"
	@echo "  make ci                     # Full CI build"

# Linux credential file backend and mocked OS-store migration.
.PHONY: ai-credentials
ai-credentials:
	@$(TCLSH) $(TEST_DIR)test_ai_credentials.tcl

.PHONY: tactics
tactics:
	$(TCLSH) $(TEST_DIR)test_tactics_trainer.tcl

.PHONY: 2cbh
2cbh:
	$(MAKE) -C $(SRC_DIR)/db test_2cbh
	$(SRC_DIR)/db/test_2cbh
