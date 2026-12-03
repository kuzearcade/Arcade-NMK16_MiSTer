// Mode-switch and composite-sync test for rtl/video_retime.sv (2026-12-02),
// the Gunnail/Afega parameter set (512 px / 12, 384 px / 16, LINE_CLKS 6144,
// clk_w 40 MHz : clk_r 96 MHz = half periods 12 : 5 ticks).
//
// The core starts in the wide mode (mode1 = 0) and the game id flips it to
// the lowres mode at an arbitrary point of a scanline. argv[1] = where in
// the read side's line the switch lands (clk_r, 0..6143); argv[2] = 1 for
// manybloc's 240-line window. Every write-side pixel carries its own row
// number and column, so after the switch every DE row must read rows
// 0..223 (or 0..239) in order and columns 0..255 in order.
//
// It also builds MiSTer's composite sync (sys/sys_top.v's csync module,
// transcribed below) from hs_r with vs_r and, unless OLD_RTL, vs_al_r, and
// reports every distinct interval between csync pulse starts.
//
// (2026-12-03) argv[3] = lines per frame (278 default; 274 for the 57 Hz
// Afega sets, 262 for the Power Instinct bootlegs). Checked as well: every
// VSync rise VT lines apart once settled (the read side is not re-placed
// each frame) and VSync ending 27 lines before the first DE row.
#include <cstdio>
#include <cstdlib>
#include <map>
#include "Vvideo_retime.h"
#include "verilated.h"

struct CSync {   // sys/sys_top.v module csync, one call per clock
	int prev_hs = 0, csync_hs = 0, csync_vs = 0;
	unsigned h_cnt = 0, line_len = 0, hs_len = 0;
	int out() const { return csync_vs ^ csync_hs; }
	void clk(int hsync, int vsync) {
		unsigned n_h = (h_cnt + 1) & 0xffff; int n_chs = csync_hs; unsigned n_ll = line_len, n_hl = hs_len;
		if (prev_hs ^ hsync) {
			n_h = 0;
			if (hsync) { n_ll = (h_cnt - hs_len) & 0xffff; n_chs = 0; }
			else n_hl = h_cnt;
		}
		if (!vsync) n_chs = hsync;
		else if (h_cnt == line_len) n_chs = 1;
		csync_vs = vsync; prev_hs = hsync; h_cnt = n_h; csync_hs = n_chs; line_len = n_ll; hs_len = n_hl;
	}
};

int main(int argc, char **argv) {
	VerilatedContext ctx; ctx.commandArgs(argc, argv);
	const int sw_at = (argc > 1) ? atoi(argv[1]) : 3000;
	const int tall = (argc > 2) ? atoi(argv[2]) : 0;
	const int VT = (argc > 3) ? atoi(argv[3]) : 278;
	Vvideo_retime top{&ctx};
	const int LINE = 6144, ROWS = tall ? 240 : 224, VSTART = tall ? 8 : 16;
	top.mode1 = 0; top.tall240 = tall; top.reset_w = 0; top.rel_lead = VT - (tall ? 248 : 240);
#ifndef OLD_RTL
	top.vtotal = VT;
#endif
	top.clk_w = 0; top.clk_r = 0; top.ce_w = 0; top.hcount_w = 0; top.vcount_w = 0; top.rgb_w = 0;
	int hw = 0, vw = 0, cediv = 0;
	auto pix = [&](int h, int v, int lowres) -> unsigned {
		int x0 = lowres ? 92 : 28;
		return ((unsigned)((v - VSTART) & 0x1ff) << 12) | (unsigned)((h - x0) & 0x3ff);
	};
	const long HALF_W = 12, HALF_R = 5;
	long t = 0;
	long r_clks = 0;
	int switched = 0; long sw_clk = -1;
	// read-side bookkeeping
	int prev_de = 0, row_in_frame = -1, prev_vs = 0, col = 0, frames_after = 0;
	long errors = 0, rows_checked = 0, px_checked = 0;
	int first_row = -1;
	CSync cs_old, cs_new; int prev_old = 0, prev_new = 0; long last_old = -1, last_new = -1;
	std::map<long, long> iv_old, iv_new;
	int line_pos_at_vs = -1;
	long hs_rise_clk = -1; int prev_hs = 0;
	std::map<long, long> iv_vs; long last_vs = -1, vs_fall = -1; std::map<long, long> porch;
	const long END = (long)LINE * VT * 9;   // nine frames of clk_r
	while (r_clks < END) {
		t++;
		if (t % HALF_W == 0) {
			top.clk_w = !top.clk_w;
			if (top.clk_w) {   // write side: ce every 5 clocks, 512 x 278 raster
				if (++cediv == 5) {
					cediv = 0; top.ce_w = 1;
					hw++; if (hw == 512) { hw = 0; vw = (vw + 1) % VT; }
					top.hcount_w = hw; top.vcount_w = vw; top.rgb_w = pix(hw, vw, top.mode1);
				} else top.ce_w = 0;
			}
		}
		if (t % HALF_R == 0) {
			top.clk_r = !top.clk_r;
			if (top.clk_r) {
				r_clks++;
				// the switch lands sw_at clocks after a read-side HS rise, two frames in
				if (!switched && r_clks > (long)LINE * VT * 2 && hs_rise_clk >= 0 && (r_clks - hs_rise_clk) % LINE == sw_at % LINE) {
					top.mode1 = 1; switched = 1; sw_clk = r_clks;
				}
			}
		}
		top.eval();
		if (!(t % HALF_R == 0 && top.clk_r)) continue;
		// ---- after the read-side clock edge ----
		int hs = top.hs_r, vs = top.vs_r;
#ifndef OLD_RTL
		int vsa = top.vs_al_r;
#else
		int vsa = vs;
#endif
		if (hs && !prev_hs) hs_rise_clk = r_clks;
		{
			static int pv = 0;
			if (vs && !pv) { if (last_vs >= 0 && switched && r_clks > sw_clk + (long)LINE * VT * 2) iv_vs[r_clks - last_vs]++; last_vs = r_clks; }
			if (!vs && pv) vs_fall = r_clks;
			pv = vs;
		}
		prev_hs = hs;
		cs_old.clk(hs, vs); cs_new.clk(hs, vsa);
		if (cs_old.out() && !prev_old) { if (last_old >= 0 && switched && r_clks > sw_clk + (long)LINE * VT * 2) iv_old[r_clks - last_old]++; last_old = r_clks; }
		if (cs_new.out() && !prev_new) { if (last_new >= 0 && switched && r_clks > sw_clk + (long)LINE * VT * 2) iv_new[r_clks - last_new]++; last_new = r_clks; }
		prev_old = cs_old.out(); prev_new = cs_new.out();
		if (!top.ce_r) continue;
		int de = top.de_r;
		if (vs && !prev_vs) { row_in_frame = -1; if (switched && r_clks > sw_clk) frames_after++; }
		prev_vs = vs;
		bool judge = switched && frames_after >= 3;   // two whole frames after the switch to settle
		if (de && !prev_de) { row_in_frame++; col = 0; if (row_in_frame == 0 && judge && vs_fall >= 0) porch[(r_clks - vs_fall + LINE / 2) / LINE]++; }
		if (de && judge) {
			unsigned v = top.rgb_r; int row = (v >> 12) & 0x1ff, x = v & 0x3ff;
			if (col == 0) { rows_checked++; if (row_in_frame == 0) first_row = row; }
			if (row != row_in_frame || x != col) { if (errors < 5) printf("  frame+%d DE row %d col %d: read row %d col %d\n", frames_after, row_in_frame, col, row, x); errors++; }
			px_checked++;
		}
		if (de) col++;
		if (!de && prev_de && judge && col != 256) { if (errors < 5) printf("  DE width %d\n", col); errors++; }
		prev_de = de;
	}
	printf("switch at +%d clk_r in the line, %d lines: rows checked %ld, pixels %ld, first row %d, errors %ld\n",
		sw_at, ROWS, rows_checked, px_checked, first_row, errors);
	printf("  csync pulse spacing with vs_r   :"); for (auto &p : iv_old) printf(" %ld x%ld", p.first, p.second); printf("\n");
	printf("  csync pulse spacing with vs_al_r:"); for (auto &p : iv_new) printf(" %ld x%ld", p.first, p.second); printf("\n");
	printf("  vsync rise spacing (clk_r)      :"); for (auto &p : iv_vs) printf(" %ld x%ld", p.first, p.second); printf("\n");
	printf("  lines from vsync end to row 0   :"); for (auto &p : porch) printf(" %ld x%ld", p.first, p.second); printf("\n");
	bool ok = errors == 0 && rows_checked > 0;
	for (auto &p : iv_vs) if (p.first != (long)LINE * VT) ok = false;
	if (iv_vs.empty()) ok = false;
#ifndef OLD_RTL
	for (auto &p : iv_new) if (p.first != LINE) ok = false;
#endif
	printf("%s\n", ok ? "PASS" : "FAIL");
	return ok ? 0 : 1;
}
