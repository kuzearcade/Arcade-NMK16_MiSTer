// Shared raster timing for the bjtwin family: 512x278 total, 384x224
// visible, hblank 28-412, vblank 16-240 (see docs/tier1-bjtwin.md).
// Both nmk_irq_hacky (interrupt/sprite-DMA scanline triggers) and the
// video pipeline consume this single counter pair rather than each
// keeping their own, so there's one source of truth for raster position.
//
// Reset-time raster phase: `vcount` resets to `VACTIVE_END` (240, the
// first scanline of vblank), not 0 — confirmed directly against real
// MAME's own screen device (Family D bring-up investigation, tdragon1):
// `screen.vpos()` at machine time 0 sits at the very start of vblank,
// not the top of the frame. Measured two independent ways that agree:
// (1) a MAME Lua memory-read tap on the protection MCU's own P5
// register (`screen.vpos()>>2`, the *exact* value real game code
// observes) showed vpos in [44,47] at real time 5.260ms after machine
// start, while `time_until_vblank_start()` returns *exactly*
// `frame_period()` at time 0 (consistent with vpos already sitting
// precisely at the vblank-start boundary, one full frame from the
// next one); (2) tracking P5 over time gave a clean ~64us/scanline
// rate (matching `scan_period()` exactly, VTOTAL=278), confirming
// the *rate* was never wrong — only the reset-time starting value —
// solving `vpos(t=0) + 5260/64 ≡ [44,47] (mod 278)` for vpos(t=0)
// gives [240,243], landing on VACTIVE_END. This was NOT assumed or
// guessed: every prior port's own polling loops tolerated the old
// vcount=0 reset silently (it only ever showed up as an already-
// documented, bounded residual cycle-cost mismatch in verification),
// and this project spent real, substantial effort chasing several
// wrong theories (a CPU-core EXX bug, a periph timer-rate mismatch, a
// MAME debugger-trace timing artifact, MAME itself never rendering
// under headless test flags) before a user-supplied correction (their
// own interactive MAME run *did* reach a title screen) redirected the
// investigation back to this, the original, correct hypothesis.
// (2026-12-03) The frame's line count is an input on video_timing_v:
// 278 on every NMK board, 274 for the vertical Guardian Storm / Hong Hu
// Zhanji II sets (MAME's grdnstrmk config, 57 Hz) and 262 for the Power
// Instinct bootlegs (MAME's 456 x 262 raster, ~60 Hz). The line stays
// 64 us; the lines a shorter frame drops come off the end of vblank, so
// every interrupt and DMA line (all < 262) is where it was.
// video_timing keeps its old ports at 278 for the cores that never change.
module video_timing (
	input        clk_sys,
	input        ce_pix,
	input        reset,
	input        tall240,
	output [9:0] hcount,
	output [9:0] vcount,
	output       line_start,
	output       hblank,
	output       vblank
);
	video_timing_v vt (
		.clk_sys(clk_sys), .ce_pix(ce_pix), .reset(reset), .tall240(tall240), .vtotal(10'd278),
		.hcount(hcount), .vcount(vcount), .line_start(line_start), .hblank(hblank), .vblank(vblank)
	);
endmodule

module video_timing_v (
	input        clk_sys,
	input        ce_pix,     // 8MHz pixel-clock enable
	input        reset,
	// manybloc (2026-09-14) is the one board here whose screen is not
	// set_screen_lowres: set_size(256,256) + set_visarea(0,255,8,247), so
	// 240 visible lines from raster line 8 instead of 224 from line 16.
	// VTOTAL and the line period are unchanged (512 px at 8 MHz = 64 us),
	// which puts the frame rate at 8e6/512/278 = 56.2 Hz -- manybloc's own
	// set_refresh_hz(56). MAME's manybloc_scanline fires off screen vpos,
	// and vpos 0/248 line up with vcount 0/248 exactly under this window.
	input        tall240,
	input  [9:0] vtotal,     // lines per frame (static per game)

	output reg [9:0] hcount,  // 0..511
	output reg [9:0] vcount,  // 0..vtotal-1
	output           line_start, // pulse at hcount==0
	output           hblank,
	output           vblank
);

	localparam HTOTAL = 512;
	localparam HACTIVE_START = 28;
	localparam HACTIVE_END   = 412; // exclusive
	localparam VACTIVE_START = 16;
	localparam VACTIVE_END   = 240; // exclusive
	wire [9:0] vactive_start = tall240 ? 10'd8   : VACTIVE_START[9:0];
	wire [9:0] vactive_end   = tall240 ? 10'd248 : VACTIVE_END[9:0];   // exclusive

	always @(posedge clk_sys) begin
		if (reset) begin
			hcount <= 10'd0;
			vcount <= vactive_end;      // see header — matches MAME's own reset-time raster phase
		end else if (ce_pix) begin
			if (hcount == HTOTAL - 1) begin
				hcount <= 10'd0;
				vcount <= (vcount >= vtotal - 10'd1) ? 10'd0 : vcount + 10'd1;
			end else begin
				hcount <= hcount + 10'd1;
			end
		end
	end

	assign line_start = ce_pix & (hcount == 10'd0);
	assign hblank = (hcount < HACTIVE_START) || (hcount >= HACTIVE_END);
	assign vblank = (vcount < vactive_start) || (vcount >= vactive_end);

endmodule
