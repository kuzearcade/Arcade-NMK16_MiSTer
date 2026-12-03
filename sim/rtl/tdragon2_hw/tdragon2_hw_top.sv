// Hardware-mode verification harness for tdragon2_core (HW_ROMS=1) —
// a real rtl/sdram.sv + sim/models/sdram_model.sv wired to all four of
// tdragon2_core's own sd0-sd3 ports (sd2 forwarded internally to
// video_macross2.sv's own arbiter, see tdragon2_core.sv itself), driven
// by a real ioctl_download byte stream instead of $readmemh. See
// docs/hw-bringup.md. Reuses the same debug/trace ports as
// sim/rtl/tdragon2/tb_tdragon2.cpp's own oracle-verified sim testbench
// (unaffected by HW_ROMS — same tdragon2_core.sv module, same ports).
//
// rd_x/rd_y are now driven INTERNALLY from the core's own live
// hcount_o/vcount_o raster counters, computed the exact same way
// NMK16_Macross2.sv's own real hardware top does (rd_x_screen/rd_y_screen) —
// NOT left as raw testbench-controlled inputs. This matters: a
// testbench that instead sweeps rd_x/rd_y through a post-frame scan
// (this file's own original shape, and the plain HW_ROMS=0 sim
// testbenches' own long-established technique) works fine against
// video_macross2.sv's HW_ROMS=0 composite path (purely combinational,
// zero-latency) but is NOT a faithful model of video_macross2.sv's own
// HW_ROMS=1 real-time BG/TX tile-byte SDRAM fetch, which is paced
// against the REAL, continuously-advancing raster position (rd_x only
// advances once every 5 clk_sys cycles in real hardware, via ce_pix)
// — a post-frame sweep that changes rd_x every 1-2 clk_sys cycles
// exercises a strictly harsher, faster address-change rate than real
// hardware ever does, which would overstate any tile-fetch-staleness
// symptom. Sampling the ACTUAL rd_rgb this module produces, continuously,
// gated by hblank_o/vblank_o/ce_pix_o exactly as real hardware's own
// video sync logic would, is the only way to see what real hardware
// truly outputs.
module tdragon2_hw_top #(
	parameter [7:0] DSW1 = 8'hFF,   // .mra <switches> byte 0 (HW_ROMS=1 path reads dsw*_i directly)
	parameter [7:0] DSW2 = 8'hFF,
	parameter       GAME_M2 = 1'b0,  // 1: macross2 (make GAME=macross2)
	parameter       VTIMING = "roms/tdragon2_vtiming.hex",
	parameter       OKI1_HEX = "../tdragon2/roms/tdragon2_oki1.hex",
	parameter       OKI2_HEX = "../tdragon2/roms/tdragon2_oki2.hex"
) (
	input  clk_sys,
	input  reset,
	// OSD Flip screen as NMK16_Macross2.sv drives it under direct video
	// (tb: TB_OSD_FLIP=1); the frames must be rot180 of an unflipped run.
	input         osd_flip,

	input         ioctl_download,
	input         ioctl_wr,
	input  [24:0] ioctl_addr,
	input  [7:0]  ioctl_dout,
	output        ioctl_wait,

	output sdram_ready,

	output [23:1] dbg_eab,
	output [15:0] dbg_data,
	output        dbg_write,
	output        dbg_as_n,
	output        dbg_fc0,
	output        dbg_fc1,
	output        dbg_fc2,

	output [15:0] dbg_z80_pc,
	output        dbg_z80_m1_n,
	output        dbg_z80_mreq_n,
	output        dbg_z80_iorq_n,
	output        dbg_z80_int_n,
	output        dbg_z80_reset_n,
	output        dbg_z80_cen,

	output        dbg_ym_we,
	output        dbg_ym_cs,
	output [7:0]  dbg_ym_chip_dout,
	output        dbg_ym_irq_n,

	output        dbg_oki0_we,
	output        dbg_oki1_we,
	output [7:0]  dbg_oki0_chip_dout,
	output [7:0]  dbg_oki1_chip_dout,
	output [31:0] dbg_oki0_adpcm_total,
	output [31:0] dbg_oki0_adpcm_unserved,
	output [31:0] dbg_oki1_adpcm_total,
	output [31:0] dbg_oki1_adpcm_unserved,
	output [31:0] dbg_oki_cen_total,
	output [31:0] dbg_oki0_stall_cen,
	output [31:0] dbg_oki1_stall_cen,
	output signed [15:0] audio_l,

	output [23:0] rd_rgb,
	output        ce_pix_o,
	output        hblank_o,
	output        vblank_o,
	output [9:0]  hcount_o,
	// sim-only flip diagnostics (hierarchical refs; this file is a testbench harness)
	output [8:0]  dbg_rdxf,
	output [8:0]  dbg_txlx,
	output [12:0] dbg_bgx,
	output        dbg_flip,
	output [7:0]  dbg_txbyte,
	output [15:0] dbg_txvram,
	output [3:0]  dbg_txnib,
	output [9:0]  vcount_o,

	output        frame_done,

	// Savestates (2026-09-18): rtl/savestate/savestate.sv against a DDR
	// model here (4 slots), driven by the tb's TB_SS_* knobs.
	input         ss_save,
	input         ss_load,
	input   [1:0] ss_slot,
	output        ss_busy,
	output        ss_done_ok,
	output        ss_done_fail,
	output  [1:0] ss_fail_code,

	output [15:0] rom_csum_o,
	output [15:0] rom_csum_count_o,
	output        rom_csum_done_o,

	output [15:0] rom_fetch_csum_o,
	output [15:0] rom_fetch_csum_count_o,
	output        rom_fetch_csum_done_o,

	output [15:0] ioctl_csum_o,
	output [19:0] ioctl_csum_count_o,
	output        ioctl_csum_done_o,

	input  [15:0] in0_i,   // player/coin inputs (active low), driven by the testbench's autoplay
	input  [15:0] in1_i,
	input         clk_ram, // SDRAM controller clock — see sdram_inst below
	input  [6:0]  dbg_bucket_sel_i,
	output [15:0] dbg_bucket_state_o,
	output        dbg_bucket_touched_o,
	output [15:0] dbg_fine_state_o,
	output        dbg_fine_touched_o,
	output [15:0] dbg_word_state_o,
	output        dbg_word_touched_o,

	// 68000 throughput audit (see docs/hw-bringup.md, slowdown section):
	// counts of bus cycles / ROM bus cycles / ROM cache misses, and clk_sys
	// cycles the CPU spent with DTACKn held off by each wait source.
	output reg [31:0] dbg_bus_cycles,
	output reg [31:0] dbg_rom_cycles,
	output reg [31:0] dbg_rom_misses,
	output reg [31:0] dbg_rom_wait_clks,
	output reg [31:0] dbg_ram_wait_clks,
	output reg [31:0] dbg_dma_wait_clks,
	output reg [31:0] dbg_miss_lat_clks,
	output reg [31:0] dbg_miss_lat_max,

	// Sprite compositing pass audit: clk_sys cycles the pass FSM was busy
	// (S_CLEAR..S_DONE), cycles it sat waiting for a sprite ROM byte,
	// 16x16 tile units started, and DMA triggers that found the previous
	// pass still running (a delayed plane swap = the sprites updated a
	// frame late).
	output reg [31:0] dbg_spr_pass_clks,
	output reg [31:0] dbg_spr_stall_clks,
	output reg [31:0] dbg_spr_units,
	output reg [31:0] dbg_spr_late_swaps,
	output reg [31:0] dbg_z80_cens, dbg_z80_waits, dbg_ta_ovf, dbg_ta_done, dbg_irq_clks, dbg_irq_max, dbg_irq_over,
	output reg [31:0] dbg_spr_pass_max
);

	// Same computation as NMK16_Macross2.sv's own rd_x_screen/rd_y_screen —
	// see that file's own header for the underflow-during-blanking
	// derivation.
	wire [8:0] rd_x_screen = hcount_o[8:0] - 9'd28;
	wire [7:0] rd_y_screen = vcount_o[7:0] - 8'd16;

	wire [15:0] SDRAM_DQ;
	wire [12:0] SDRAM_A;
	wire [1:0]  SDRAM_BA;
	wire        SDRAM_DQML, SDRAM_DQMH, SDRAM_nCS, SDRAM_nCAS, SDRAM_nRAS, SDRAM_nWE, SDRAM_CLK, SDRAM_CKE;

	wire [24:1] p0_addr, p1_addr, p2_addr, p3_addr;
	wire        p0_wrl, p0_wrh, p2_wrl, p2_wrh;
	wire [15:0] p0_din, p2_din;
	wire [15:0] p0_dout, p1_dout, p2_dout, p3_dout;
	wire [31:0] p0_dout_pair, p1_dout_pair, p2_dout_pair, p3_dout_pair;
	wire        p0_req, p1_req, p2_req, p3_req;
	wire        p0_ack, p1_ack, p2_ack, p3_ack;

	// REFRESH_CYCLES=240 (6us @ 40MHz clk_sys) — matches NMK16_Macross2.sv's
	// own real hardware override; see rtl/sdram.sv's own parameter
	// comment. sim/models/sdram_model.sv doesn't model charge decay so
	// this doesn't change simulated behavior, but keeps this testbench
	// consistent with real hardware's own instantiation.
	// The controller runs on clk_ram (real hardware: 96MHz; this testbench
	// drives it at 3 edges per clk_sys cycle, a 120MHz-equivalent —
	// slightly more bandwidth than the real 96MHz, see tb_tdragon2_hw.cpp)
	// with the req/ack clock crossing inside rtl/sdram.sv + rtl/sdram_req.sv.
	sdram #(.REFRESH_CYCLES(10'd740)) sdram_inst (
		.SDRAM_DQ(SDRAM_DQ), .SDRAM_A(SDRAM_A), .SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH),
		.SDRAM_BA(SDRAM_BA), .SDRAM_nCS(SDRAM_nCS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_nRAS(SDRAM_nRAS),
		.SDRAM_nCAS(SDRAM_nCAS), .SDRAM_CLK(SDRAM_CLK), .SDRAM_CKE(SDRAM_CKE), .ready(sdram_ready),
		.init(reset), .clk(clk_ram), .prio_mode(2'd0),
		.addr0(p0_addr), .wrl0(p0_wrl), .wrh0(p0_wrh), .din0(p0_din), .dout0(p0_dout), .dout0_pair(p0_dout_pair), .req0(p0_req), .ack0(p0_ack),
		.addr1(p1_addr), .wrl1(1'b0), .wrh1(1'b0), .din1('0), .dout1(p1_dout), .dout1_pair(p1_dout_pair), .req1(p1_req), .ack1(p1_ack),
		.addr2(p2_addr), .wrl2(p2_wrl), .wrh2(p2_wrh), .din2(p2_din), .dout2(p2_dout), .dout2_pair(p2_dout_pair), .req2(p2_req), .ack2(p2_ack),
		.addr3(p3_addr), .wrl3(1'b0), .wrh3(1'b0), .din3('0), .dout3(p3_dout), .dout3_pair(p3_dout_pair), .req3(p3_req), .ack3(p3_ack)
	);

	sdram_model model_inst (
		.SDRAM_CLK(SDRAM_CLK), .SDRAM_A(SDRAM_A), .SDRAM_BA(SDRAM_BA), .SDRAM_DQ(SDRAM_DQ),
		.SDRAM_DQML(SDRAM_DQML), .SDRAM_DQMH(SDRAM_DQMH), .SDRAM_nCS(SDRAM_nCS),
		.SDRAM_nCAS(SDRAM_nCAS), .SDRAM_nRAS(SDRAM_nRAS), .SDRAM_nWE(SDRAM_nWE), .SDRAM_CKE(SDRAM_CKE)
	);

	// VTIMING_FILE: nmk_irq.sv's own V-PROM has no HW_ROMS gating at
	// all — always loaded via $readmemh regardless — so this must be
	// wired here too, matching NMK16_Macross2.sv's own real hardware top,
	// or this testbench would silently run with an uninitialized (all
	// zero) interrupt-timing table despite otherwise exercising the
	// real HW_ROMS=1 path.
	// OKI*_ROM_FILE here feed only the Verilator golden-byte audit of the
	// HW-path OKI cache (g_oki_hw), not the chips.

	wire        ss_freeze, ss_frozen, ss_parked, ss_resume, ss_active, ss_wr, ss_replay, ss_replay_done;
	wire [19:0] ss_addr;
	wire [15:0] ss_rdata, ss_wdata;
	wire        ddr_we, ddr_rd;
	wire [28:0] ddr_addr;
	wire [63:0] ddr_din;
	reg  [63:0] ddr_dout = 64'd0;
	reg         ddr_ready = 1'b0;
	reg  [63:0] ddr_mem [0:131071];   // 4 x 0x8000 64-bit words from 0x3E000000
	integer di;
	initial for (di = 0; di < 131072; di = di + 1) ddr_mem[di] = 64'd0;
	wire [16:0] ddr_idx = ddr_addr[16:0];
	always @(posedge clk_sys) begin
		ddr_ready <= 1'b0;
		if (ddr_we) ddr_mem[ddr_idx] <= ddr_din;
		if (ddr_rd) begin ddr_dout <= ddr_mem[ddr_idx]; ddr_ready <= 1'b1; end
	end
	savestate #(.SS_WORDS(74752)) ss (
		.clk(clk_sys), .reset(reset),
		.save_req(ss_save), .load_req(ss_load), .slot(ss_slot), .vblank(vblank_o), .allow(1'b1),
		.ss_freeze(ss_freeze), .ss_frozen(ss_frozen), .ss_parked(ss_parked), .ss_resume(ss_resume), .ss_active(ss_active),
		.ss_addr(ss_addr), .ss_rdata(ss_rdata), .ss_wr(ss_wr), .ss_wdata(ss_wdata),
		.ss_replay(ss_replay), .ss_replay_done(ss_replay_done),
		.busy(ss_busy), .done_ok(ss_done_ok), .done_fail(ss_done_fail), .fail_code(ss_fail_code), .was_load(),
		.hold(1'b0), .done_slot(), .reset_req(),
		.clk_ddr(clk_sys), .ddr_busy(1'b0), .rot_we(1'b0),
		.ddr_we(ddr_we), .ddr_rd(ddr_rd), .ddr_addr(ddr_addr), .ddr_din(ddr_din), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_ready)
	);
	tdragon2_core #(.HW_ROMS(1), .VTIMING_FILE(VTIMING),
	                .OKI1_ROM_FILE(OKI1_HEX), .OKI2_ROM_FILE(OKI2_HEX)) core_inst (
		.clk_sys(clk_sys), .reset(reset), .game_macross2(GAME_M2), .game_powerins(1'b0),
		.ioctl_download(ioctl_download), .ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_wait(ioctl_wait),
		.ioctl_index(16'd0), // this testbench streams only the <rom index="0"> data — see tdragon2_core.sv's ioctl_index port comment
		.sd0_addr(p0_addr), .sd0_wrl(p0_wrl), .sd0_wrh(p0_wrh), .sd0_din(p0_din), .sd0_dout(p0_dout), .sd0_dout_pair(p0_dout_pair), .sd0_req(p0_req), .sd0_ack(p0_ack),
		.sd1_addr(p1_addr), .sd1_req(p1_req), .sd1_dout(p1_dout), .sd1_dout_pair(p1_dout_pair), .sd1_ack(p1_ack),
		.sd2_addr(p2_addr), .sd2_wrl(p2_wrl), .sd2_wrh(p2_wrh), .sd2_din(p2_din), .sd2_dout(p2_dout), .sd2_dout_pair(p2_dout_pair), .sd2_req(p2_req), .sd2_ack(p2_ack),
		.sd3_addr(p3_addr), .sd3_req(p3_req), .sd3_dout(p3_dout), .sd3_dout_pair(p3_dout_pair), .sd3_ack(p3_ack),

		.dbg_eab(dbg_eab), .dbg_data(dbg_data), .dbg_write(dbg_write), .dbg_as_n(dbg_as_n),
		.dbg_fc0(dbg_fc0), .dbg_fc1(dbg_fc1), .dbg_fc2(dbg_fc2),
		.dbg_z80_pc(dbg_z80_pc), .dbg_z80_m1_n(dbg_z80_m1_n), .dbg_z80_mreq_n(dbg_z80_mreq_n),
		.dbg_z80_iorq_n(dbg_z80_iorq_n), .dbg_z80_int_n(dbg_z80_int_n), .dbg_z80_reset_n(dbg_z80_reset_n), .dbg_z80_cen(dbg_z80_cen),
		.dbg_ym_we(dbg_ym_we), .dbg_ym_cs(dbg_ym_cs), .dbg_ym_chip_dout(dbg_ym_chip_dout), .dbg_ym_irq_n(dbg_ym_irq_n),
		.dbg_oki0_we(dbg_oki0_we), .dbg_oki1_we(dbg_oki1_we), .dbg_oki0_chip_dout(dbg_oki0_chip_dout), .dbg_oki1_chip_dout(dbg_oki1_chip_dout),
		.dbg_oki0_adpcm_total(dbg_oki0_adpcm_total), .dbg_oki0_adpcm_unserved(dbg_oki0_adpcm_unserved),
		.dbg_oki1_adpcm_total(dbg_oki1_adpcm_total), .dbg_oki1_adpcm_unserved(dbg_oki1_adpcm_unserved),
		.dbg_oki_cen_total(dbg_oki_cen_total), .dbg_oki0_stall_cen(dbg_oki0_stall_cen), .dbg_oki1_stall_cen(dbg_oki1_stall_cen),
		.rd_x(rd_x_screen), .rd_y(rd_y_screen), .rd_rgb(rd_rgb),
		.dbg_pal_addr(10'd0), .dbg_pal_data(), .dbg_bgvram_addr(15'd0), .dbg_bgvram_data(),
		.dbg_txvram_addr(11'd0), .dbg_txvram_data(),
		.frame_done(frame_done),

		.audio_l(audio_l), .audio_r(),
		.ce_pix_o(ce_pix_o), .hcount_o(hcount_o), .vcount_o(vcount_o), .hblank_o(hblank_o), .vblank_o(vblank_o),
		.in0_i(in0_i), .in1_i(in1_i), .dsw1_i({8'hFF, DSW1[7:0]}), .dsw2_i({8'hFF, DSW2[7:0]}),
		.osd_flip(osd_flip),
		.ss_freeze(ss_freeze), .ss_resume(ss_resume), .ss_active(ss_active), .ss_frozen(ss_frozen), .ss_parked(ss_parked),
		.ss_addr(ss_addr), .ss_rdata(ss_rdata), .ss_wr(ss_wr), .ss_wdata(ss_wdata),
		.ss_replay(ss_replay), .ss_replay_done(ss_replay_done),

		.rom_csum_o(rom_csum_o), .rom_csum_count_o(rom_csum_count_o), .rom_csum_done_o(rom_csum_done_o),
		.rom_fetch_csum_o(rom_fetch_csum_o), .rom_fetch_csum_count_o(rom_fetch_csum_count_o), .rom_fetch_csum_done_o(rom_fetch_csum_done_o),
		.ioctl_csum_o(ioctl_csum_o), .ioctl_csum_count_o(ioctl_csum_count_o), .ioctl_csum_done_o(ioctl_csum_done_o),
		.ioctl_bucket_fail_o(),
		.dbg_bucket_sel_i(dbg_bucket_sel_i), .dbg_bucket_state_o(dbg_bucket_state_o), .dbg_bucket_touched_o(dbg_bucket_touched_o),
		.rom_fetch_bucket_touched_o(), .rom_fetch_bucket_sim_touched_o(), .rom_fetch_bucket_fail_o(),
		.dbg_fine_state_o(dbg_fine_state_o), .dbg_fine_touched_o(dbg_fine_touched_o),
		.rom_fetch_fine_touched_o(), .rom_fetch_fine_sim_touched_o(), .rom_fetch_fine_fail_o(),
		.dbg_word_state_o(dbg_word_state_o), .dbg_word_touched_o(dbg_word_touched_o),
		.rom_fetch_word_touched_o(), .rom_fetch_word_sim_touched_o(), .rom_fetch_word_fail_o()
	);

	// Z80 sound-tick audit (same terms as the MAME Lua probe): Z80 cen
	// pulses, the ones swallowed by a ROM-cache WAIT, YM2203 Timer A
	// overflows, ticks the IRQ handler finished (reg $27 data write) and
	// the clocks spent between the $0038 fetch and that write.
	initial begin dbg_z80_cens = 0; dbg_z80_waits = 0; dbg_ta_ovf = 0; dbg_ta_done = 0; dbg_irq_clks = 0; dbg_irq_max = 0; dbg_irq_over = 0; end
	reg [31:0] irq_len = 0;
	reg        in_irq = 1'b0, ym_sel27 = 1'b0, m1_d = 1'b1, wr_d = 1'b1;
	wire       ta_ovf_w = core_inst.ym_chip.u_jt12.u_timers.timer_A.cen & core_inst.ym_chip.u_jt12.u_timers.timer_A.zero &
	                      core_inst.ym_chip.u_jt12.u_timers.timer_A.load & core_inst.ym_chip.u_jt12.u_timers.timer_A.overflow;
	wire [31:0] ta_period_clks = (32'd1024 - {22'd0, core_inst.ym_chip.u_jt12.u_timers.timer_A.start_value}) * 32'd640; // 24 master clks of 1.5 MHz = 640 clk_sys at 40 MHz (/2 prescale)
	always @(posedge clk_sys) begin
		m1_d <= core_inst.z80_m1_n | core_inst.z80_mreq_n;
		wr_d <= ~core_inst.z80_io_we;
		if (core_inst.z80_cen) begin
			dbg_z80_cens <= dbg_z80_cens + 1;
			if (!core_inst.z80_wait_n) dbg_z80_waits <= dbg_z80_waits + 1;
		end
		if (ta_ovf_w) dbg_ta_ovf <= dbg_ta_ovf + 1;
		if (m1_d && !(core_inst.z80_m1_n | core_inst.z80_mreq_n) && core_inst.z80_a == 16'h0038) begin in_irq <= 1'b1; irq_len <= 0; end
		else if (in_irq) irq_len <= irq_len + 1;
		if (wr_d && core_inst.z80_io_we && core_inst.z80_a[7:0] == 8'h00) ym_sel27 <= (core_inst.z80_do == 8'h27);
		if (wr_d && core_inst.z80_io_we && core_inst.z80_a[7:0] == 8'h01 && ym_sel27 && in_irq) begin
			in_irq <= 1'b0;
			dbg_ta_done <= dbg_ta_done + 1;
			dbg_irq_clks <= dbg_irq_clks + irq_len;
			if (irq_len > dbg_irq_max) dbg_irq_max <= irq_len;
			if (irq_len > ta_period_clks) dbg_irq_over <= dbg_irq_over + 1;
		end
	end

	reg prev_asn_a = 1'b1, prev_pending = 1'b0;
	reg [31:0] lat = 0;
	reg [31:0] pass_len = 0;
	reg [4:0]  spr_state_d = 5'd0;
	always @(posedge clk_sys) begin
		spr_state_d <= core_inst.video.state;
		if (reset) begin
			dbg_spr_pass_clks <= 0; dbg_spr_stall_clks <= 0; dbg_spr_units <= 0; dbg_spr_late_swaps <= 0; dbg_spr_pass_max <= 0; pass_len <= 0;
		end else begin
			if (core_inst.video.state >= 5'd5 && core_inst.video.state <= 5'd12) begin
				dbg_spr_pass_clks <= dbg_spr_pass_clks + 1; pass_len <= pass_len + 1;
			end
			if (core_inst.video.state == 5'd12) begin
				if (pass_len > dbg_spr_pass_max) dbg_spr_pass_max <= pass_len;
				pass_len <= 0;
			end
			if (core_inst.video.state == 5'd8 && !core_inst.video.sprites_ready) dbg_spr_stall_clks <= dbg_spr_stall_clks + 1;
			if (core_inst.video.state == 5'd7 && spr_state_d != 5'd7) dbg_spr_units <= dbg_spr_units + 1;
			if (core_inst.video.sprite_dma_trigger && core_inst.video.state != 5'd2 && core_inst.video.state != 5'd12) dbg_spr_late_swaps <= dbg_spr_late_swaps + 1;
		end
	end
	always @(posedge clk_sys) begin
		prev_asn_a <= core_inst.ASn;
		prev_pending <= core_inst.g_rom_hw.rom_cache_inst.pending;
		if (reset) begin
			dbg_bus_cycles <= 0; dbg_rom_cycles <= 0; dbg_rom_misses <= 0; dbg_rom_wait_clks <= 0;
			dbg_ram_wait_clks <= 0; dbg_dma_wait_clks <= 0; dbg_miss_lat_clks <= 0; dbg_miss_lat_max <= 0; lat <= 0;
		end else begin
			if (prev_asn_a && !core_inst.ASn) begin
				dbg_bus_cycles <= dbg_bus_cycles + 1;
				if (core_inst.sel_rom) dbg_rom_cycles <= dbg_rom_cycles + 1;
			end
			if (core_inst.rom_wait) dbg_rom_wait_clks <= dbg_rom_wait_clks + 1;
			if (core_inst.mainram_wait | core_inst.bgvram_wait | core_inst.txvram_wait) dbg_ram_wait_clks <= dbg_ram_wait_clks + 1;
			if (core_inst.mainram_dma_wait) dbg_dma_wait_clks <= dbg_dma_wait_clks + 1;
			if (!prev_pending && core_inst.g_rom_hw.rom_cache_inst.pending) begin
				dbg_rom_misses <= dbg_rom_misses + 1; lat <= 1;
			end else if (core_inst.g_rom_hw.rom_cache_inst.pending) lat <= lat + 1;
			if (prev_pending && !core_inst.g_rom_hw.rom_cache_inst.pending) begin
				dbg_miss_lat_clks <= dbg_miss_lat_clks + lat;
				if (lat > dbg_miss_lat_max) dbg_miss_lat_max <= lat;
			end
		end
	end

	assign dbg_rdxf = core_inst.rd_x_flip;
	assign dbg_txlx = core_inst.video.tx_line_x;
	assign dbg_bgx  = core_inst.video.bg_line_x;
	assign dbg_flip = core_inst.flip_screen;
	assign dbg_txbyte = core_inst.video.fgtile_rom_byte;
	assign dbg_txvram = core_inst.video.tx_vram_use;
	assign dbg_txnib  = core_inst.video.tx_pix_nib;

endmodule
