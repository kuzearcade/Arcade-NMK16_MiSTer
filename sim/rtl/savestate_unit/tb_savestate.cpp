// Unit test for rtl/savestate/savestate.sv (2026-12-02), the cases from the
// external review: a reset part-way through a save, a slow DDR reply, a late
// reply after a timeout, a restore that times out after writing, the resume
// pulse, the slot a result is reported for, and `hold`.
// Build with -DOLD_RTL against the previous engine (no hold/done_slot/
// reset_req ports) to see which cases it fails.
#include <cstdio>
#include <cstdint>
#include <map>
#include <vector>
#include <deque>
#include <cstdlib>
#include "Vsavestate.h"
#include "verilated.h"

static Vsavestate *t;
static long cyc = 0;
static std::map<uint32_t, uint64_t> ddr;           // 64-bit words by DDR address
static std::vector<uint16_t> img(64);               // the core's state image (SS_WORDS = 64)
static long rd_lat = 5;                             // DDR read latency, clocks
struct Rd { long due; uint64_t d; };
static std::deque<Rd> rdq;
static long vb_period = 300;   // three frames (a load's release wait) inside the 2^10-clock test timeout
static int frozen_after = -1, parked = 0, replay_cnt = -1;
static int resume_rises = 0, resume_early = 0;
static int prev_resume = 0, prev_vb = 0;
static int fails = 0;
static int hold_in = 0;
static long reset_pulses = 0;
static int stuck_in = 0;   // the CPU ignores ss_resume (test 8)

static void tick() {
	// drive inputs for this cycle
	int vb = (cyc % vb_period) < 30;
	t->vblank = vb;
#ifndef OLD_RTL
	t->hold = hold_in;
#endif
	// core model: park a few clocks after ss_freeze, leave the monitor a few clocks after ss_resume
	if (t->ss_freeze && !t->ss_resume) { if (frozen_after < 0) frozen_after = 8; else if (frozen_after > 0) frozen_after--; if (frozen_after == 0) parked = 1; }
	if (!t->ss_freeze) { frozen_after = -1; }
	t->ss_frozen = parked;
	if (t->ss_resume && parked && !stuck_in) parked = 0;    // leaves at once on the resume level
	if (!t->ss_freeze && stuck_in) parked = 0;              // the overlay is gone: back in the game
	t->ss_parked = parked;
	if (t->ss_replay) { if (replay_cnt < 0) replay_cnt = 20; else if (replay_cnt > 0) replay_cnt--; } else replay_cnt = -1;
	t->ss_replay_done = (replay_cnt == 0);
	t->ss_rdata = img[t->ss_addr & 63];
	// DDR model
	t->ddr_dout_ready = 0;
	if (!rdq.empty() && rdq.front().due <= cyc) { t->ddr_dout = rdq.front().d; t->ddr_dout_ready = 1; rdq.pop_front(); }
	t->clk = 0; t->clk_ddr = 0; t->eval();
	t->clk = 1; t->clk_ddr = 1; t->eval();
	// sample outputs after the edge
	if (t->ddr_we) ddr[t->ddr_addr] = t->ddr_din;
	if (t->ddr_rd) rdq.push_back({cyc + rd_lat, ddr.count(t->ddr_addr) ? ddr[t->ddr_addr] : 0});
	if (t->ss_wr) img[t->ss_addr & 63] = t->ss_wdata;
	if (t->ss_resume && !prev_resume) { resume_rises++; if (!vb) { resume_early++; if (getenv("TB_DBG")) printf("    resume rise at cyc %ld (frame pos %ld)\n", cyc, cyc % vb_period); } }
	prev_resume = t->ss_resume; prev_vb = vb;
#ifndef OLD_RTL
	if (t->reset_req) reset_pulses++;
#endif
	cyc++;
}
static void run(long n) { while (n--) tick(); }
struct Res { int ok, fail, code, slot; };
static Res op(int load, int slot, long limit = 200000) {
	t->slot = slot; t->save_req = !load; t->load_req = load; tick(); t->save_req = 0; t->load_req = 0;
	for (long i = 0; i < limit; i++) {
		tick();
		if (t->done_ok || t->done_fail) {
#ifndef OLD_RTL
			int s = t->done_slot;
#else
			int s = slot;
#endif
			return { (int)t->done_ok, (int)t->done_fail, (int)t->fail_code, s };
		}
	}
	return { 0, 0, -1, -1 };
}
static void check(bool c, const char *what) { printf("  %-62s %s\n", what, c ? "ok" : "FAIL"); if (!c) fails++; }
static uint64_t hdr(int slot) { uint32_t a = 0x07C00000 + 0x8000 * slot; return ddr.count(a) ? ddr[a] : 0; }
static void fill(uint16_t base) { for (int i = 0; i < 64; i++) img[i] = base + i; }
static bool img_is(uint16_t base) { for (int i = 0; i < 64; i++) if (img[i] != (uint16_t)(base + i)) return false; return true; }

int main(int argc, char **argv) {
	Verilated::commandArgs(argc, argv);
	t = new Vsavestate;
	t->reset = 1; t->allow = 1; run(10); t->reset = 0; run(10);

	printf("1. save and load slot 0\n");
	fill(0x1000); Res r = op(0, 0);
	check(r.ok && (hdr(0) >> 32) == 32 && (uint32_t)hdr(0) == 1, "save: done_ok, header {size 32, counter 1}");
	fill(0x2000); r = op(1, 0);
	check(r.ok && img_is(0x1000), "load: done_ok, image restored");

	printf("2. reset part-way through overwriting slot 0\n");
	fill(0x3000); t->slot = 0; t->save_req = 1; tick(); t->save_req = 0;
	for (int i = 0; i < 200000 && !t->ss_active; i++) tick();
	for (int i = 0; i < 40; i++) tick();     // a few image words written
	t->reset = 1; run(5); t->reset = 0; run(50);
	fill(0x4000); r = op(1, 0);
	check(!(r.ok && !img_is(0x4000)), "load after the cut save does not restore a mixed image");
	check(r.fail && r.code == 2, "load reports the slot empty");

	printf("3. slot changed while a save runs\n");
	fill(0x5000); t->slot = 1; t->save_req = 1; tick(); t->save_req = 0; t->slot = 2;
	r = {0,0,0,0};
	for (long i = 0; i < 200000; i++) { tick(); if (t->done_ok || t->done_fail) {
#ifndef OLD_RTL
		r = {(int)t->done_ok, (int)t->done_fail, (int)t->fail_code, (int)t->done_slot};
#else
		r = {(int)t->done_ok, (int)t->done_fail, (int)t->fail_code, 2};   // the old UI reported the current selection
#endif
		break; } }
	check(r.ok && r.slot == 1 && (hdr(1) >> 32) == 32 && (hdr(2) >> 32) == 0, "result names slot 1, the slot written");

	printf("4. resume only at the frame boundary\n");
	check(resume_early == 0, "no ss_resume rise outside VBlank so far");
	printf("     (%d resume rises, %d early)\n", resume_rises, resume_early);

	printf("5. header read times out, then an empty slot is loaded\n");
	rd_lat = 3000;                              // longer than the 2^10-clock timeout
	r = op(1, 1);
	check(r.fail && r.code == 3, "load of slot 1 with a slow DDR: DDR timeout");
	rd_lat = 5;
	fill(0x6000);
	r = op(1, 3);                               // slot 3 was never written
	check(!(r.ok), "load of empty slot 3 is not accepted from the late slot-1 reply");
	run(4000);
	r = op(1, 3);
	check(r.fail && r.code == 2 && img_is(0x6000), "once the reply is in: slot 3 reported empty, image untouched");

	printf("6. restore times out after writing part of the image\n");
	r = op(0, 1); check(r.ok, "fresh save to slot 1");
	fill(0x7000);
	long before = reset_pulses;
	t->slot = 1; t->load_req = 1; tick(); t->load_req = 0;
	int reads = 0;
	for (long i = 0; i < 200000; i++) {
		if (t->ddr_rd) { reads++; if (reads == 6) rd_lat = 3000; }
		tick();
		if (t->done_ok || t->done_fail) { r = {(int)t->done_ok, (int)t->done_fail, (int)t->fail_code, 0}; break; }
	}
	rd_lat = 5; run(4000);
	check(r.fail, "partial restore reports failure");
#ifndef OLD_RTL
	check(reset_pulses == before + 1, "and asks for a core reset");
#else
	check(false, "and asks for a core reset (no such output)");
#endif

	printf("7. hold defers the park\n");
	hold_in = 1;
	t->slot = 0; t->save_req = 1; tick(); t->save_req = 0;
	long froze_at = -1; for (long i = 0; i < 500; i++) { tick(); if (t->ss_freeze && froze_at < 0) froze_at = i; }
	check(froze_at < 0, "no park while hold is set");
	hold_in = 0;
	for (long i = 0; i < 200000; i++) { tick(); if (t->done_ok || t->done_fail) { r = {(int)t->done_ok, (int)t->done_fail, 0, 0}; break; } }
	check(r.ok, "save completes once hold drops");

	printf("8. a CPU slow to leave its monitor after the release\n");
	before = reset_pulses;
	stuck_in = 1;
	r = op(0, 2, 20000000);
	stuck_in = 0; run(2000);
	check(r.ok && (hdr(2) >> 32) == 32, "save still reported done, header written");
	check(reset_pulses == before, "no core reset for a slow monitor exit");
	check(!t->ss_freeze && !t->busy, "freeze dropped, engine idle");

	printf("4b. resume rises: %d, outside VBlank: %d\n", resume_rises, resume_early);
	check(resume_early == 0, "no ss_resume rise outside VBlank in the whole run");
	printf("%s (%d failed)\n", fails ? "FAIL" : "PASS", fails);
	delete t;
	return fails ? 1 : 0;
}
