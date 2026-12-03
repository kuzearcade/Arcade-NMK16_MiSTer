# Unit test for rtl/savestate/savestate.sv (2026-12-02). `make run` runs it on
# the current engine; `make run_old OLD=<path to a previous savestate.sv>` on
# an older one (built with -DOLD_RTL: no hold/done_slot/reset_req ports).
P := -GSS_WORDS=64 -GTIMEOUT_BITS=10
obj_dir/Vsavestate: ../../../rtl/savestate/savestate.sv tb_savestate.cpp
	verilator --cc --exe --build -Wno-fatal -Wno-lint -Wno-style $(P) --top-module savestate ../../../rtl/savestate/savestate.sv tb_savestate.cpp -o Vsavestate
run: obj_dir/Vsavestate
	./obj_dir/Vsavestate
run_old:
	verilator --cc --exe --build -Wno-fatal -Wno-lint -Wno-style $(P) --Mdir obj_old -CFLAGS -DOLD_RTL --top-module savestate $(OLD) tb_savestate.cpp -o Vsavestate
	./obj_old/Vsavestate
clean:
	rm -rf obj_dir obj_old
.PHONY: run run_old clean
