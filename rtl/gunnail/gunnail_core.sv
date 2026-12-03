// NMK16 MiSTerFPGA project — the "Gunnail" rbf's system-level
// integration, hardware-ready: GunNail (gunnail, gunnailp) and, since
// 2026-09-11, the nine lowres NMK004 boards as runtime game modes of the
// same core (game_sel): Super Spacefortress Macross, Black Heart, US AAF
// Mustang, Bio-ship Paladin, Vandyke, Acrobat Mission, Koutetsu Yousai
// Strahl, Thunder Dragon (unprotected and NMK-110 protected) and Hacha
// Mecha Fighter. Built on raphero_core.sv's HW_ROMS machinery (every ROM
// through caches over rtl/sdram.sv, loaded by ioctl_download; registered
// on-chip RAMs; sprite-DMA CPU stall; audio mix; real inputs) and
// rtl/macross2/video_macross2.sv with the gfx_macross parameters (4-bit
// sprite colour, TX palette at 0x200, 13-bit BG code), RASTER_SCROLL=1
// and the two NMK214 descramblers. See docs/hw-bringup.md.
//
// What the boards are (nmk16.cpp, cross-checked per game):
//   - gunnail: 68000 at 10 MHz, gunnail_map: I/O at 0x080000, palette
//     0x088000, gunnail_scrollram/scrollramy at 0x08C000/0x08C200
//     (write-only, 256 words each), BG VRAM 0x090000 (8192 words), TX
//     VRAM 0x09C000 mirrored at +0x1000, main RAM 0x0F0000 (plain).
//     set_screen_hires, VIDEO_START gunnail (64x32 TX + per-line scroll),
//     NMK-215 + dual NMK214, V-PROM 633ab1c9.
//   - The nine others: set_screen_lowres (384 x 278 at 6 MHz, visible
//     92..347 — the same 64 us line as the 512 x 8 MHz raster, so this
//     core keeps its raster and draws a 256-px window at hcount 92..347),
//     32x32 TX tilemap, frame-constant scroll registers in four formats
//     (byte-sequenced scroll_w<Layer> on the low or the high byte,
//     vandyke's four words, mustang's one selector word), screen_update
//     _macross (BG, TX, sprites) or _strahl (two BG layers: bioship's
//     bottom layer is a ROM tilemap — "tilerom", 8 banks of 8192 tile
//     indices selected by bioship_bank_w — under its VRAM layer; strahl
//     has two VRAM layers), gfx_macross / gfx_bioship / gfx_strahl palette
//     bases, 8/10/12 MHz 68000s, three V-PROMs (strahl: none dumped —
//     MAME's fixed-scanline set_hacky_interrupt_timing, nmk_irq_hacky.sv),
//     m_sprdma_base 0xF000 for strahl, bioship's inverted NMI level,
//     mainram_strange_w (byte writes store the replicated byte in both
//     halves — the 68000 puts the byte on both bus halves) on the
//     macross_map boards, strahl's 0xA0000-byte OKI ROMs, hachamf's
//     NMK-113 (TMP91640, 16 KB ROM, port 7 = 0x0C) and tdragon1's NMK-110
//     protection MCUs on the same shared-bus mechanism as the NMK-215.
//     The game table below (g_* / the case blocks) lists every value.
//   - NMK004 sound MCU (TLCS-90 TMP90C840, rtl/tlcs90/nmk004_core.sv) at
//     8 MHz on every board: 8 KB internal boot ROM (nmk004.bin) + the
//     game's 64 KB external program, YM2203 at 1.5 MHz, two OKIM6295 at
//     4 MHz pin 7 low whose upper 128 KB window the NMK004 banks
//     (oki1_map/oki2_map + nmk004's fc01/fc02 bank writes). The NMK004's
//     P4 bit 0 resets the 68000; 0x080016 bit 0 drives its NMI (a
//     watchdog kick). Both MCUs run on clk_sys with clock enables here
//     (tlcs90.sv's cen): the NMK004's 8 MHz enable is withheld while its
//     program-ROM cache misses (0.1% of pulses in the raphero sim, same
//     mechanism), the protection MCU's 4 MHz enable while a shared-bus
//     access waits for its RAM port.
//   - NMK-215 protection MCU (TMP90840, nmk_prot_core.sv, 8 KB ROM
//     nmk-215.bin, byte-identical between gunnail and macross) at 4 MHz:
//     it only loads the two NMK214 descrambler configs at boot through
//     its port 3/port 7 (a MAME Lua trace over 30 s of attract mode
//     shows no 68000-bus access at all, and its port 6 writes are
//     0x03/0x0B — never the 0x08 "halt the 68000" the NMK-110/113
//     firmware uses). The shared-bus path is wired (RAM-port steal with
//     the 68000 held off by DTACK, own ROM cache) and IS used by the
//     NMK-110/113 firmware (tdragon1/hachamf). One nmk_prot_core instance
//     serves both parts: 16 KB ROM / 512 B RAM at 0xFDC0 (the TMP91640
//     sizes, a superset of the TMP90840's 8 KB / 256 B at 0xFEC0 —
//     verified against the single-game sims' protection traces), the
//     firmware written into it from the ioctl stream, held in reset on
//     the boards without one.
//
// SDRAM layout (bytes; word offset = byte offset / 2): per game, see the
// BASE_BYTE_* case block — the regions are always maincpu, NMK004
// external program (0x10000), NMK004 boot ROM (0x2000, nmk004.zip),
// [protection MCU ROM], fgtile, bgtile, [bg2tile], [tilerom], sprites,
// oki1, oki2, in that order, each exactly its ROM_START file total and
// CONTIGUOUS: the MiSTer .mra loader streams the <part>s back to back
// with no way to place one at an offset, so any gap in this table shifts
// every later ROM (the first hardware build had a 0xC000 gap after the
// protection ROM and drew scrambled BG tiles and sprites from the shifted
// data while the text layer happened to survive). gunnail's own:
//   0x000000 maincpu  0x080000 (3o.u133 even / 3e.u131 odd bytes — the
//                     .mra <interleave> puts the LOW-byte chip on even
//                     ioctl addresses, which the parity rebuild makes the
//                     word's low byte; gunnailp's single WORD_SWAP file
//                     gives the same order)
//   0x080000 nmk004 external program 0x010000 (92077_2.u101; 0x0000-
//                     0x1FFF of it is hidden by the internal ROM)
//   0x090000 nmk004 boot ROM 0x002000 (nmk004.bin, from nmk004.zip)
//   0x092000 protection MCU ROM 0x002000 (nmk-215.bin) — also copied
//                     into the MCU's on-chip array during the download
//   0x094000 fgtile   0x020000
//   0x0B4000 bgtile   0x100000
//   0x1B4000 sprites  0x200000 (ROM_LOAD16_WORD_SWAP)
//   0x3B4000 oki1     0x080000
//   0x434000 oki2     0x080000, image ends 0x4B4000
module gunnail_core #(
	parameter ROM_FILE          = "",
	parameter NMK004_BOOT_FILE  = "",
	parameter NMK004_EXT_FILE   = "",
	parameter PROT_BOOT_FILE    = "",
	parameter M68705_ROM_FILE   = "",   // tharrierb's MC68705R3 image (HW_ROMS=0)
	parameter OKI1_ROM_FILE     = "",
	parameter OKI2_ROM_FILE     = "",
	parameter VTIMING_FILE      = "",
	parameter FGTILE_FILE       = "",
	parameter BGTILE_FILE       = "",
	parameter BG2TILE_FILE      = "",  // bioship/strahl second tile ROM (sim)
	parameter TILEROM_FILE      = "",  // bioship ROM tilemap indices, 16-bit words (sim)
	parameter SPRITES_FILE      = "",
	parameter AUDIOCPU_FILE     = "",  // tharrier's Z80 program (sim)
	// HW_ROMS=0 (reference sim): $readmemh 0-latency arrays. HW_ROMS=1
	// (NMK16_Gunnail.sv and the gunnail_hw sim): every ROM through a cache over
	// rtl/sdram.sv, loaded via ioctl_download.
	parameter HW_ROMS           = 0,
	parameter DBG_MISS_PAINT    = 0,
	// ------------------------------------------------------------------
	// Same-scene MAME comparison (2026-09-14, HW_ROMS=0 sim only, inert
	// unless the files are given). The attract demo drifts from MAME
	// within a minute (NMK-7), so a late scene cannot be compared by frame
	// index. These load a MAME video-state dump straight into this core's
	// own VRAM/palette arrays and hold the 68000 in reset, so the picture
	// is rendered by the FULL core -- every per-game mux exactly as it
	// ships -- rather than by a standalone video_macross2 whose ~20
	// parameters would have to be hand-mirrored (and, being hand-mirrored,
	// could not be trusted). sim/rtl/video_state's own header has the
	// dump recipe. With the CPU held, the scroll/bank registers stay at
	// their reset value, which is what ssmissin's own state is anyway.
	parameter STATE_BGVRAM_FILE    = "",
	parameter STATE_TXVRAM_FILE    = "",
	parameter STATE_PALETTE_FILE   = "",
	parameter STATE_SPRITERAM_FILE = "",   // words, loaded at mainram word 0x4000 (the sprite DMA source)
	parameter VIDEO_ONLY           = 0,    // 1: hold the 68000 in reset (state injection only)
	// cactus: the NMK214 configs the NMK-215 sends sabotenb (see the
	// cactus block; verified against the sabotenb reference sim's trace)
	parameter [7:0] CACTUS_CFG_SPR = 8'h02,
	parameter [7:0] CACTUS_CFG_BG  = 8'h0E,
	// HW_ROMS=0 only: 1 = the DIP switches come from dsw1_i/dsw2_i (the
	// testbench drives the .mra defaults, so the MAME comparison covers
	// language/demo-sound dependent screens); 0 = 0xFFFF as before.
	parameter SIM_DSW           = 0,
	// 2026-09-13: family split across two rbfs. The Afega boards (ids
	// 23-43) and everything else use disjoint sound hardware, so each
	// top-level builds only what its own games need and the other side's
	// chips are left out of the netlist entirely:
	//   NMK16_Gunnail.sv     INCLUDE_AFEGA=0, INCLUDE_NMK=1  (ids 0-22, 44-51)
	//   NMK16_Afega.sv INCLUDE_AFEGA=1, INCLUDE_NMK=0  (ids 23-43)
	// These gate `generate if` blocks, NOT wire-level constants: Quartus
	// does not prune a module instance just because an upstream wire is
	// provably constant (proven on this design in an earlier attempt —
	// see docs/hw-bringup.md), so the instantiations must be elaborated
	// away. Sim harnesses pass 1/1 and keep testing every game.
	//   INCLUDE_AFEGA=0 drops: jt51 (YM2151)
	//   INCLUDE_NMK=0   drops: nmk004_core + nmk_prot_core (two TLCS-90
	//                          cores), jt03 (YM2203), seibu_sound, jtopl2
	parameter INCLUDE_AFEGA     = 1,
	parameter INCLUDE_NMK       = 1
) (
	input clk_sys,        // 40 MHz (68000 clk_sys/4 = 10 MHz, /5 = 8 MHz, 3/10 = 12 MHz; NMK004/pixel clk_sys/5 = 8 MHz; protection MCU clk_sys/10 = 4 MHz)
	input reset,          // async, active high
	// Pause (2026-09-15). Freezes the 68000 and the sound CPU by gating
	// their clock enables, and mutes the audio so a sustained FM note does
	// not drone. Video timing (ce_pix) keeps running, so the picture stays
	// live and sync is unbroken -- this core renders per pixel from VRAM
	// rather than from a framebuffer, so a frozen CPU simply means the same
	// frame is redrawn. Driven from the OSD, and later OR'd with the
	// hiscore module's own pause_cpu request.
	input pause,

	// Hiscore RAM access (2026-09-15). hiscore.v in the top level owns the
	// game-RAM port while it has the CPU paused, so no THIRD read port is
	// added to mainram -- that would duplicate the M10K (NMK-10, and the
	// dbg_* taps are tied off at HW_ROMS=1 for exactly this reason).
	// hs_addr is a raw 68000 byte address straight out of hiscore.dat; the
	// translation to a main-RAM index happens here because only the core
	// knows this game's mapping, including the address-line swap some of
	// them apply. Byte lane follows 68000 big-endian: even address = high.
	input  [23:0] hs_addr,
	input   [7:0] hs_din,
	output  [7:0] hs_dout,
	input         hs_write,
	input         hs_access,   // hiscore owns the RAM port this cycle

	// Diagnostic (NMK-24): protection-MCU main-RAM writes that were
	// acknowledged to the MCU while hs_access masked them out of the RAM
	// port's write enables -- i.e. silently dropped. Left unconnected in
	// the synthesised top levels, so the counter optimises away there; the
	// sims read it to measure the hazard instead of inferring it.
	output [31:0] dbg_hs_prot_drop,

	// Game select (2026-09-11) — see the game table below. Static for a
	// session (from the .mra <switches> third byte in NMK16_Gunnail.sv).
	input [5:0] game_sel,

	// Hardware-mode-only ports (HW_ROMS=1) — see tdragon2_core.sv.
	input             ioctl_download,
	input             ioctl_wr,
	input      [24:0] ioctl_addr,
	input      [7:0]  ioctl_dout,
	input     [15:0]  ioctl_index,
	output            ioctl_wait,

	// SDRAM port 0: ioctl_download writes muxed with maincpu ROM reads.
	output     [24:1] sd0_addr,
	output            sd0_wrl,
	output            sd0_wrh,
	output     [15:0] sd0_din,
	input      [15:0] sd0_dout,
	input      [31:0] sd0_dout_pair,
	output            sd0_req,
	input             sd0_ack,
	// SDRAM port 1: sprite fetch (+ BG layer B's prefetch stream).
	output     [24:1] sd1_addr,
	output            sd1_req,
	input      [15:0] sd1_dout,
	input      [31:0] sd1_dout_pair,
	input             sd1_ack,
	// SDRAM port 2: video_macross2.sv's BG-tile prefetch stream.
	output     [24:1] sd2_addr,
	output            sd2_wrl,
	output            sd2_wrh,
	output     [15:0] sd2_din,
	input      [15:0] sd2_dout,
	input      [31:0] sd2_dout_pair,
	output            sd2_req,
	input             sd2_ack,
	// SDRAM port 3: TX-tile prefetch, NMK004 program ROM, OKI0/OKI1
	// samples, protection MCU ROM, bioship tilemap DMA — arbitrated.
	output     [24:1] sd3_addr,
	output            sd3_req,
	input      [15:0] sd3_dout,
	input      [31:0] sd3_dout_pair,
	input             sd3_ack,

	// debug/trace outputs for the Verilator testbenches
	output [23:1] dbg_eab,
	output [15:0] dbg_data,
	output        dbg_write,
	output        dbg_as_n,
	output        dbg_fc0,
	output        dbg_fc1,
	output        dbg_fc2,

	output [15:0] dbg_nmk004_pc,
	output        dbg_nmk004_valid,
	output        dbg_nmk004_cen,
	output        dbg_nmk004_stall,
	output [31:0] dbg_nmk004_cen_total,   // sim only
	output [31:0] dbg_nmk004_stall_total, // sim only
	// 68000 <-> NMK004 latch traffic (for the boot-handshake trace)
	output        dbg_host_cmd_we,
	output [7:0]  dbg_host_cmd,
	output        dbg_mcu_reply_we,
	output [7:0]  dbg_mcu_reply,

	output [15:0] dbg_prot_pc,     // tharrierb: the MC68705R3's address bus instead (no TLCS-90 on that board)
	output        dbg_prot_valid,  // tharrierb: its bus-write strobe
	output        dbg_halt_68k,
	output [15:0] dbg_prot_hl,
	output  [7:0] dbg_prot_a,
	output [15:0] dbg_prot_de,
	output [15:0] dbg_prot_iy,
	output [19:0] dbg_prot_addr,
	output  [7:0] dbg_prot_int_ram_at_hl,
	output        dbg_prot_bus_rd,
	output        dbg_prot_bus_wr,
	output [9:0]  dbg_vt_vcount,
	output        dbg_nmk214_cfg_we,
	output [7:0]  dbg_nmk214_cfg_data,

	output        dbg_ym_we,
	// per-source audio taps (sim level checks against MAME's routes)
	output signed [15:0] dbg_fm_snd,
	output        [9:0]  dbg_psg_snd,
	output signed [13:0] dbg_oki0_snd,
	output signed [13:0] dbg_oki1_snd,
	output        dbg_ym_cs,
	output  [7:0] dbg_ym_chip_dout,
	output        dbg_ym_chip_irq_n,
	output  [7:0] dbg_ym_wdata,   // data the sound CPU writes to the YM2203
	output        dbg_ym_waddr,   // 0 = register select, 1 = data

	output        dbg_oki0_we,
	output        dbg_oki0_cs,
	output  [7:0] dbg_oki0_chip_dout,
	output        dbg_oki1_we,
	output        dbg_oki1_cs,
	output  [7:0] dbg_oki1_chip_dout,
	output [31:0] dbg_oki0_adpcm_total,
	output [31:0] dbg_oki0_adpcm_unserved,
	output [31:0] dbg_oki1_adpcm_total,
	output [31:0] dbg_oki1_adpcm_unserved,
	output [31:0] dbg_oki_cen_total,
	output [31:0] dbg_oki0_stall_cen,
	output [31:0] dbg_oki1_stall_cen,

	output [7:0]  dbg_nmk004_a,
	output [7:0]  dbg_nmk004_f,
	output [15:0] dbg_nmk004_hl,
	output [7:0]  dbg_nmk004_ram_hl,
	output [15:0] dbg_nmk004_de,
	output [15:0] dbg_nmk004_bc,
	output [15:0] dbg_nmk004_ix,
	output [15:0] dbg_nmk004_iy,
	output [15:0] dbg_nmk004_sp,

	// pixel readback (mirrors MAME's screen:pixel(x,y))
	input  [8:0]  rd_x,
	input  [7:0]  rd_y,
	output [23:0] rd_rgb,
	input  [9:0]  dbg_pal_addr,
	output [15:0] dbg_pal_data,
	input  [13:0] dbg_bgvram_addr,
	output [15:0] dbg_bgvram_data,
	input  [10:0] dbg_txvram_addr,
	output [15:0] dbg_txvram_data,
	output        frame_done,

	output signed [15:0] audio_l,
	output signed [15:0] audio_r,

	output        ce_pix_o,
	output [9:0]  vtotal_o,     // raster lines per frame (278; 274 on the 57 Hz Afega sets)
	output [9:0]  hcount_o,
	output [9:0]  vcount_o,
	output        hblank_o,
	output        vblank_o,
	output        lowres_o,   // 1 = 256-px window at hcount 92..347 (every game but gunnail)

	// Real inputs (HW_ROMS=1 only; the sim path reads 0xFFFF = idle).
	input  [15:0] in0_i,
	input  [15:0] in1_i,
	input  [15:0] dsw1_i,
	input  [15:0] dsw2_i,
	// OSD "Flip screen" under direct video (2026-09-19): XORed into the
	// board's own flip (the flipscreen register / Afega DIP axes) in the
	// screen-flip block below, so the whole composed output is mirrored the
	// way the Flip Screen DIP already is -- for every set, including those
	// whose board never writes the register (tharrier).
	input         osd_flip,

	input extra_por_hold,

	// Savestates (2026-09-18) — rtl/savestate/savestate.sv drives this. The
	// whole machine state is 65536 16-bit words (SS_WORDS in the top):
	//   0x00000-0x07FFF main RAM        0x08000-0x09FFF BG VRAM
	//   0x0A000-0x0BFFF BG VRAM 2       0x0C000-0x0C7FF TX VRAM
	//   0x0C800-0x0CBFF palette         0x0CC00-0x0CDFF gunnail scroll RAM
	//   0x0D000-0x0D7FF manybloc scroll RAM
	//   0x0E000-0x0EFFF Z80 RAM (little-endian pairs)
	//   0x0F000-0x0F7FF NMK004 (nmk004_core.sv map)
	//   0x0F800-0x0FBFF protection MCU (nmk_prot_core.sv map)
	//   0x0FC00-0x0FDFF FM register shadows ({chip[1:0], reg[7:1]}: 0 YM2203,
	//                   1 YM3812, 2 YM2151; word = {odd reg, even reg})
	//   0x0FE00-0x0FE7F registers (see ss_misc_rd below)
	// The bus is only meaningful while ss_frozen (every CPU parked: the
	// 68000 and Z80 in their monitors, the TLCS-90s at an instruction
	// boundary, no bioship tilemap DMA in flight); ss_active hands the
	// RAM ports to the engine. ss_replay (after a load) replays the FM
	// shadows into the chips. The OKIs are not restored (a sample that was
	// playing at the save is silent after a load).
	input         ss_freeze,
	input         ss_resume,
	input         ss_active,
	output        ss_frozen,
	output        ss_parked,
	input  [19:0] ss_addr,
	output reg [15:0] ss_rdata,
	input         ss_wr,
	input  [15:0] ss_wdata,
	input         ss_replay,
	output        ss_replay_done
);

	// savestate region decode (see the port comment)
	wire ss_sel_mainram = (ss_addr[19:15] == 5'd0);
	wire ss_sel_bgvram  = (ss_addr[19:13] == 7'd4);
	wire ss_sel_bgvram2 = (ss_addr[19:13] == 7'd5);
	wire ss_sel_txvram  = (ss_addr[19:11] == 9'h018);
	wire ss_sel_palette = (ss_addr[19:10] == 10'h032);
	wire ss_sel_scroll  = (ss_addr[19:9]  == 11'h066);
	wire ss_sel_mbs     = (ss_addr[19:11] == 9'h01A);
	wire ss_sel_z80ram  = (ss_addr[19:12] == 8'h0E);
	wire ss_sel_nmk004  = (ss_addr[19:11] == 9'h01E);
	wire ss_sel_prot    = (ss_addr[19:10] == 10'h03E);
	wire ss_sel_fm      = (ss_addr[19:9]  == 11'h07E);
	wire ss_sel_misc    = (ss_addr[19:7]  == 13'h01FC);
	wire ss_w = ss_active & ss_wr;
	wire ss_misc_w = ss_w & ss_sel_misc;
	wire [6:0] ss_mi = ss_addr[6:0];
	wire mcu_freeze = ss_freeze & ~ss_resume;   // the TLCS-90s run again the moment the release starts
	wire m68k_parked, z80_parked, nmk004_ss_frozen, prot_ss_frozen;
	wire [15:0] ss_nmk004_rdata, ss_prot_rdata, ss_n112_rdata, ss_seibu_rdata, ss_m68k_rdata, ss_z80_rdata;
	// FM register-shadow replay (after a load): the sequencer below drives
	// the three chips' write paths through these instead of the CPUs.
	wire       rep_on = ss_replay;
	reg        rep_ym_we = 1'b0, rep_opl_we = 1'b0, rep_y51_we = 1'b0, rep_a0 = 1'b0;
	reg  [7:0] rep_data = 8'h00;

	// ------------------------------------------------------------------
	// Game table (2026-09-11). Every per-game difference is a function of
	// game_sel; the values are transcribed from nmk16.cpp's machine
	// configs, memory maps, GFXDECODE tables and ROM_START blocks (see the
	// header). The ids are the .mra <switches> third byte.
	// ------------------------------------------------------------------
	localparam [3:0] G_GUNNAIL  = 4'd0,
	                 G_MACROSS  = 4'd1,
	                 G_BLKHEART = 4'd2,
	                 G_MUSTANG  = 4'd3,
	                 G_BIOSHIP  = 4'd4,
	                 G_VANDYKE  = 4'd5,
	                 G_ACROBATM = 4'd6,
	                 G_STRAHL   = 4'd7,
	                 G_TDRAGON  = 4'd8,
	                 G_HACHAMF  = 4'd9,
	                 G_TDRAGON1 = 4'd10,
	                 G_HACHAMFP = 4'd11,   // hachamf location-test prototype: no protection MCU (plain hachamf()), ROM_LOAD16_BYTE sprites
	                 G_MUSTANGS = 4'd12;   // mustang (Seoul Trading): its own V-PROM (90058-10, de156d99)
	// 2026-09-12: the unprotected hachamf bootleg, the Bombjack Twin family
	// (no sound CPU: 68000-driven OKIs with NMK112 banking, one 8x8 tile
	// layer with two ROMs, single-buffered sprites) and Family G
	// (Task Force Harrier's Z80 + YM2203 sound board and MCU protection
	// simulation, the sound-less Vandyke bootleg). Five-bit ids.
	localparam [4:0] G_HACHAMFB = 5'd13,   // hachamf() without the MCU, hachamf ROM layout
	                 G_BJTWIN   = 5'd14,   // bjtwin, bjtwina: NMK-215, 0x40000 maincpu, 1 MB bgtile, 1 MB WORD_SWAP sprites
	                 G_BJTWINP  = 5'd15,   // bjtwinp: no MCU (plain GFX), 0x180000 bgtile, byte-pair sprites
	                 G_BJTWINPA = 5'd16,   // bjtwinpa: NMK-215, 0x180000 bgtile, byte-pair sprites
	                 G_SABOTENB = 5'd17,   // sabotenb, sabotenba, nouryoku: NMK-215, 0x80000 maincpu, 2 MB bgtile, 2 MB WORD_SWAP sprites
	                 G_CACTUS   = 5'd18,   // cactus: sabotenb's ROM data on a board without the MCU (init_nmk decode = the NMK214s with the NMK-215's config), pair sprites, fixed-scanline IRQs
	                 G_NOURYOKUP = 5'd19,  // nouryokup: no MCU, plain GFX, 2 MB bgtile (4 files), pair sprites
	                 G_THARRIER = 5'd20,   // tharrier, tharrieru
	                 G_VANDYKEB = 5'd21,   // vandykeb: no sound, PIC scroll registers, fixed-scanline IRQs
	                 G_MUSTANGB3 = 5'd22;  // mustangb3 (Lettering bootleg): mustang's video/map on an 8 MHz 68000, tharrier's Z80+YM2203 sound board (unbanked 0x20000 OKI ROMs), fixed-scanline IRQs, a PC-keyed read at 0x080006
	// 2026-09-13: the Afega boards (Family H, afega_state in nmk16.cpp):
	// 12 MHz 68000 on afega_map (16-bit DSW at +4, four scroll words at
	// 0x084000/0x08C000, 768-entry palette, main RAM mirrored at 0x0C0000
	// and 0x0F0000), fixed-scanline IRQs, a Z80 + YM2151 + OKI (1 MHz,
	// pin 7 high) sound board — firehawk/spec2k: two OKIs and no YM — an
	// address-line-scrambled program ROM decoded per fetch (decryptcode),
	// and from grdnstrm on an 8bpp BG (two 4bpp halves, see video_
	// macross2's bg_8bpp). One id per distinct configuration (decrypt
	// table, video update variant, ROM sizes); sets that differ only in
	// ROM contents share one.
	localparam [5:0] G_STAGGER1 = 6'd23,   // stagger1, redhawke, redhawkk, redhawkc: no decrypt, screen_update_afega
	                 G_REDHAWK  = 6'd24,   // init_redhawk
	                 G_REDHAWKI = 6'd25,   // init_redhawki, screen_update_redhawki (scroll1 as the BG scroll, no TX)
	                 G_REDHAWKS = 6'd26,   // no decrypt, redhawki video
	                 G_REDHAWKSA = 6'd27,  // init_redhawksa, redhawki video
	                 G_REDHAWKG = 6'd28,   // init_redhawkg, redhawki video
	                 G_REDHAWKB = 6'd29,   // bootleg: active-high inputs, packed_lsb tiles/sprites (plain sprite files), screen_update_redhawkb
	                 G_GRDNSTRM = 6'd30,   // horizontal, no decrypt, screen_update_firehawk, 8bpp
	                 G_GRDNSTRMK = 6'd31,  // grdnstrmk, grdnstrmv: init_grdnstrm, screen_update_afega
	                 G_GRDNSTRMJ = 6'd32,  // init_grdnstrmg
	                 G_GRDNSTRMG = 6'd33,  // init_grdnstrmg, 2 MB BG, sprite byte pairs
	                 G_GRDNSTRMAU = 6'd34, // horizontal, init_grdnstrmau, 2 MB BG, sprite pairs, firehawk video
	                 G_REDFOXWP2 = 6'd35,  // init_grdnstrm (NMK-30: was wrongly "no decrypt" -- the 68000 crashed at boot). Same config as id 31; the .mra now uses 31, this id is kept so an old .mra still works
	                 G_REDFOXWP2A = 6'd36, // init_redfoxwp2a
	                 G_POPSPOPS = 6'd37,   // init_grdnstrm, screen_update_bubl2000, no sprite ROM
	                 G_MANGCHI  = 6'd38,   // init_bubl2000, 1 MB BG, 0x80000 sprite pairs, no 8x8 ROM
	                 G_BUBL2000 = 6'd39,   // bubl2000, bubl2000a, hotbubl: init_bubl2000, 3 MB BG
	                 G_FIREHAWK = 6'd40,   // firehawk_map (I/O at 0x280000, 1 MB program), two OKIs, no decrypt, horizontal
	                 G_SPEC2K   = 6'd41,   // init_spec2k, afega_map, firehawk sound (oki2 0x80000 banked)
	                 G_SPEC2KH  = 6'd42,   // spec2kh: horizontal, 0x20000 oki1
	                 G_HOTBUBLA = 6'd43,   // hotbubla: bubl2000 with 0x80000 program files
	                 G_AFEGA_LAST = 6'd43;
	// 2026-09-14: Family E — the "Raiden sound" bootlegs (the parent's
	// video and memory map with the Seibu Sound System board: Z80 on
	// seibu_sound_map, YM3812, one OKI at 1.32/1 MHz, the 68000 writing a
	// word at +0x1E of the I/O block, fixed-scanline IRQs), plus the two
	// bootlegs with a macross2-style banked Z80 (gunnailb: YM2203 + a
	// 68000-driven OKI; tomagic: YM3812 + a 68000-driven OKI).
	localparam [5:0] G_MUSTANGB  = 6'd44,  // mustangb, mustangb2: mustang's map/video, 8 MHz, Z80/YM3812 at 14.318/4, OKI 1.32 MHz
	                 G_ACROBATMBL = 6'd45, // acrobatm's map/video, 8 MHz, Z80/YM 4 MHz, OKI 1 MHz, the PIC patch (init_acrobatmbl) applied per fetch
	                 G_HACHAMFB2 = 6'd46,  // hachamf's map, hachamfp's video (sprite pairs), acrobatmbl's clocks
	                 G_TDRAGONB  = 6'd47,  // tdragon's map (RAM at 0x0B0000), 10 MHz, 0x044022 reads 3, program words and gfx bytes bitswapped (decode_tdragonb) per fetch
	                 G_TDRAGONB3 = 6'd48,  // tdragonb unencrypted: 0x060000-0x060021 read 0xEE, WORD_SWAP sprites
	                 G_STRAHLJBL = 6'd49,  // strahl's map/video, 12 MHz, Z80/YM 3 MHz, OKI 1 MHz
	                 G_GUNNAILB  = 6'd50,  // gunnail's map/video (init_nmk = the NMK214s with the fixed config), Z80 6 MHz + YM2203 on I/O 2/3, OKI (3 MHz) at 0x194001 on the 68000 bus
	                 G_TOMAGIC   = 6'd51,  // Tom Tom Magic: gunnail's hires video (per-line scroll), 12 MHz, Z80 3 MHz + YM3812 on I/O 2/3, OKI at 0x094001/3, bit-reversed sprite bytes
	                 G_FAME_LAST = 6'd51;
	// 2026-09-13: S.S. Mission (Comad Family F). Its own small Z80+OKI
	// sound board (`ssmissin_sound_map`: ROM 0-7FFF, RAM 8000-87FF, OKI
	// bank select by a MEMORY write at 0x9000, the OKI itself at 0x9800,
	// the soundlatch read at 0xA000, no FM chip at all — the latch's
	// data-pending flag drives the Z80's IRQ0 directly, IM1, no vector).
	// NMK-20: this set's highway/field scenes render with dense 1-pixel
	// vertical striping. Long recorded as hardware-only corruption; that
	// was disproven 2026-09-14 (the board is byte-identical to the
	// SDRAM-free reference sim there). See docs/known-issues.md.
	localparam [5:0] G_SSMISSIN = 6'd52,   // ssmissin, airattck, airattcka: ssmissin_map, 8 MHz
	// 2026-09-14: the Afega-PUBLISHED hacks of Mustang (twinactn, dolmen,
	// dolmenk, puzlwrld). nmk16_state, not afega_state: twinactn_map is
	// mustang_map with the NMK004 hookups replaced by ssmissin's Comad
	// Z80+OKI board, so this is g_mustang's video on g_comad's sound --
	// nothing Afega-hardware about it, and it belongs on NMK16_Gunnail.rbf.
	// 12 MHz 68000, set_hacky_interrupt_timing (no V-PROM), no FM chip.
	// init_twinactn does NO rom decode (only OKI banking), and the map has
	// no .mirror(), so neither ssmissin defect applies here.
	// ids 54/55 stay reserved for manybloc/tharrierb.
	                 G_TWINACTN = 6'd53,   // dolmen, puzlwrld
	                 G_TWINACTN_A = 6'd56, // twinactn and dolmenk: their own ROMs boot-test IN1 bits
	                                       // 0x0080/0x8000, which their INPUT_PORTS declare
	                                       // IP_ACTIVE_HIGH (so: read as 0) where dolmen/puzlwrld
	                                       // declare them IP_ACTIVE_LOW (read as 1). One shared id
	                                       // for both -- that is the ONLY core-visible difference.
	                 G_THARRIERB = 6'd55,  // Task Force Harrier (Lettering bootleg): tharrier's board with a real,
	                                       // fully dumped MC68705R3 in place of the original's simulated MCU --
	                                       // see rtl/m68705/ and docs/tier7-tharrierb.md.
	                 G_MANYBLOC = 6'd54,   // Many Block: tharrier's Z80+YM2203+2OKI board, its own 68000 map,
	                                       // a 4 KB "scroll" RAM whose words 0x41/0x61 are the BG scroll,
	                                       // and its own 256x240 screen (see the geometry block below).
	                 G_LAST = 6'd56;
	wire g_gunnail  = (game_sel == G_GUNNAIL) || (game_sel > G_LAST); // unknown ids fall back to gunnail
	wire g_macross  = (game_sel == G_MACROSS);
	wire g_blkheart = (game_sel == G_BLKHEART);
	wire g_mustangb3 = (game_sel == G_MUSTANGB3);
	wire g_mustangb = (game_sel == G_MUSTANGB);
	wire g_acrobatmbl = (game_sel == G_ACROBATMBL);
	wire g_hachamfb2 = (game_sel == G_HACHAMFB2);
	wire g_tdragonb = (game_sel == G_TDRAGONB) || (game_sel == G_TDRAGONB3);
	wire g_tdragonb3 = (game_sel == G_TDRAGONB3);
	wire g_tdb_dec  = (game_sel == G_TDRAGONB);   // decode_tdragonb (the program words and the BG/sprite bytes); tdragonb3 is unencrypted
	// decode_ssmissin() is decode_tdragonb's GFX half and nothing else --
	// nmk16.cpp calls it "Like Thunder Dragon Bootleg without the Program Rom
	// Swapping", and its table is byte-identical to decode_data_tdragonbgfx:
	// {7,6,5,3,4,2,1,0}, i.e. bits 3 and 4 swapped in every bgtile and sprites
	// byte. The .mra streams the raw files, so the swap happens per fetch here.
	// Program ROM is NOT swapped, so this must not reuse g_tdb_dec.
	wire g_gfx_swap34 = g_tdb_dec | g_ssmissin;
	wire g_strahljbl = (game_sel == G_STRAHLJBL);
	wire g_gunnailb = (game_sel == G_GUNNAILB);
	wire g_tomagic  = (game_sel == G_TOMAGIC);
	wire g_ssmissin = (game_sel == G_SSMISSIN);
	wire g_twinactn_a = (game_sel == G_TWINACTN_A);         // twinactn/dolmenk: the IN1 boot-test override
	wire g_twinactn = (game_sel == G_TWINACTN) | g_twinactn_a;
	wire g_manybloc = (game_sel == G_MANYBLOC);
	wire g_tharrierb = (game_sel == G_THARRIERB);
	wire g_comad    = g_ssmissin | g_twinactn;                 // the Comad-shape Z80+OKI board (ssmissin_sound_map): ROM 0-7FFF, RAM 8000-87FF, OKI bank at 0x9000 (memory write), OKI r/w 0x9800, soundlatch read 0xA000, no FM — latch pending drives the Z80's IRQ0 directly
	wire g_seibu    = g_mustangb | g_acrobatmbl | g_hachamfb2 | g_tdragonb | g_strahljbl; // the Seibu Sound System board (seibu_sound_map)
	wire g_m2snd    = g_gunnailb | g_tomagic;                                            // macross2-style banked Z80 (gunnailb_sound_map / tomagic_sound_map)
	wire g_opl      = g_seibu | g_tomagic;                                               // YM3812 (jtopl2)
	wire g_mustang  = (game_sel == G_MUSTANG) || (game_sel == G_MUSTANGS) || g_mustangb3 || g_mustangb || g_twinactn; // mustang's map, scroll register and video for all (twinactn_map is mustang_map minus the NMK004 hookups)
	wire g_bioship  = (game_sel == G_BIOSHIP);
	wire g_vandyke  = (game_sel == G_VANDYKE);
	wire g_acrobatm = (game_sel == G_ACROBATM) || g_acrobatmbl;
	wire g_strahl   = (game_sel == G_STRAHL) || g_strahljbl;
	wire g_tdragon  = (game_sel == G_TDRAGON) || g_tdragonb;
	wire g_hachamf  = (game_sel == G_HACHAMF) || (game_sel == G_HACHAMFP) || g_hachamfb2;
	wire g_hachamfp = (game_sel == G_HACHAMFP);
	wire g_tdragon1 = (game_sel == G_TDRAGON1);
	wire g_mustangs = (game_sel == G_MUSTANGS);
	wire g_hachamfb = (game_sel == G_HACHAMFB);
	wire g_bjtwin_prot = (game_sel == G_BJTWIN) || (game_sel == G_BJTWINPA) || (game_sel == G_SABOTENB);
	wire g_cactus   = (game_sel == G_CACTUS);
	wire g_bjtwin   = g_bjtwin_prot || g_cactus || (game_sel == G_BJTWINP) || (game_sel == G_NOURYOKUP); // the whole family
	wire g_tharrier = (game_sel == G_THARRIER);
	wire g_vandykeb = (game_sel == G_VANDYKEB);
	wire g_afega    = (game_sel >= G_STAGGER1) && (game_sel <= G_AFEGA_LAST);
	wire g_firehawk = (game_sel == G_FIREHAWK);
	wire g_fh_snd   = g_firehawk || (game_sel == G_SPEC2K) || (game_sel == G_SPEC2KH);   // firehawk_sound_map: two OKIs, no YM2151
	wire g_afega_8bpp = g_afega && (game_sel >= G_GRDNSTRM);                              // gfx_grdnstrm / VIDEO_START grdnstrm
	wire g_redhawkb = (game_sel == G_REDHAWKB);
	wire g_afega_spr_pair = ((game_sel >= G_STAGGER1) && (game_sel <= G_REDHAWKG)) || (game_sel == G_GRDNSTRMG) || (game_sel == G_GRDNSTRMAU)
	                     || (game_sel == G_MANGCHI) || (game_sel == G_BUBL2000) || (game_sel == G_HOTBUBLA); // ROM_LOAD16_BYTE sprite pairs; the rest are plain files
	wire g_afega_tx_off  = ((game_sel >= G_STAGGER1) && (game_sel <= G_REDHAWKB)) || (game_sel == G_MANGCHI) || g_firehawk; // no 8x8 ROM (region ERASEFF), or redhawki's update draws no TX
	wire g_afega_spr_off = (game_sel == G_POPSPOPS);                                       // no sprite ROM
	// screen_update variant: 0 afega/bubl2000, 1 redhawki, 2 redhawkb, 3 firehawk (grdnstrm/grdnstrmau/firehawk)
	wire [1:0] afega_vid = ((game_sel >= G_REDHAWKI) && (game_sel <= G_REDHAWKG)) ? 2'd1 : g_redhawkb ? 2'd2 :
	                       ((game_sel == G_GRDNSTRM) || (game_sel == G_GRDNSTRMAU) || g_fh_snd) ? 2'd3 : 2'd0; // firehawk, spec2k, spec2kh: the firehawk machine config
	// decryptcode table (address bits 17..13 of the program ROM), see afega_decrypt
	wire [3:0] afega_dec = (game_sel == G_REDHAWK)  ? 4'd1 : (game_sel == G_REDHAWKI) ? 4'd2 : (game_sel == G_REDHAWKSA) ? 4'd3 :
	                       (game_sel == G_REDHAWKG) ? 4'd4 : ((game_sel == G_GRDNSTRMK) || (game_sel == G_POPSPOPS) || (game_sel == G_REDFOXWP2)) ? 4'd5 :
	                       ((game_sel == G_GRDNSTRMJ) || (game_sel == G_GRDNSTRMG)) ? 4'd6 : (game_sel == G_GRDNSTRMAU) ? 4'd7 :
	                       (game_sel == G_REDFOXWP2A) ? 4'd8 : ((game_sel == G_MANGCHI) || (game_sel == G_BUBL2000) || (game_sel == G_HOTBUBLA)) ? 4'd9 :
	                       ((game_sel == G_SPEC2K) || (game_sel == G_SPEC2KH)) ? 4'd10 : 4'd0;
	wire g_z80snd   = g_tharrier | g_mustangb3 | g_afega | g_seibu | g_m2snd | g_comad | g_manybloc | g_tharrierb; // the Z80 sound boards (tharrier_sound_map / afega_sound_map / firehawk_sound_map / seibu_sound_map / gunnailb+tomagic / ssmissin_sound_map)
	wire has_nmk004 = ~(g_bjtwin | g_z80snd | g_vandykeb);             // else the NMK004 is held in reset

	wire lowres          = ~(g_gunnail | g_bjtwin | g_m2snd);            // set_screen_lowres (gunnail, gunnailb, tomagic and bjtwin are hires)
	wire cpu_8mhz        = g_blkheart | g_mustang | (g_tdragon & ~g_tdragonb) | g_tdragon1 | g_acrobatmbl | g_hachamfb2 | g_ssmissin; // mustangb3: XTAL(8 MHz) verified on PCB; acrobatmbl/hachamfb2 8_MHz_XTAL; tdragonb 10 MHz; ssmissin 8 MHz
	wire cpu_12mhz       = g_strahl | g_afega | g_tomagic | g_twinactn;               // strahl "12 MHz ?"; afega XTAL(12 MHz) verified; tomagic "12? MHz"
	wire has_prot        = g_gunnail | g_macross | (g_hachamf & ~g_hachamfp & ~g_hachamfb2) | g_tdragon1 | g_bjtwin_prot; // NMK-215 / NMK-113 / NMK-110 (hachamfp/hachamfb/hachamfb2: none)
	wire has_214         = g_gunnail | g_macross | g_bjtwin_prot | g_cactus | g_gunnailb; // base_nmk214_215: bgtile + sprites scrambled (cactus/gunnailb: same data, config injected below)
	wire prot_rom_16k    = g_hachamf | g_tdragon1;                       // TMP91640 (NMK-110/113): 16 KB firmware
	wire nmi_invert      = g_bioship;                                    // nmk004_bioship_x0016_w
	wire mainram_strange = g_macross | g_blkheart | g_mustang | g_bioship | g_vandyke | g_tharrier | g_tharrierb | g_vandykeb | g_afega; // macross_map/mustang_map/bioship_map/vandyke_map/tharrier_map/tharrierb_map/afega_map mainram_strange_w
	wire bg2             = g_bioship | g_strahl | g_afega_8bpp;          // screen_update_strahl: two BG layers; afega 8bpp: layer B = the high nibble
	wire irq_hacky       = g_strahl | g_cactus | g_vandykeb | g_mustangb3 | g_afega | g_seibu | g_m2snd | g_twinactn | g_manybloc; // manybloc: periodic IRQ1 + its own scanline IRQ4/IRQ2, see nmk_irq_hacky // twinactn: set_hacky_interrupt_timing // set_hacky_interrupt_timing (no V-PROM)
	wire spr_plain       = g_bioship | g_strahl | g_acrobatm | (g_afega & ~g_afega_spr_pair); // sprite ROMs are plain ROM_LOAD byte files (the rest: WORD_SWAP / odd-first byte pairs), see video_macross2 spr_swap
	wire [3:0] vprom_sel = (g_blkheart | g_bioship | g_vandyke) ? 4'd1 : // 98ed1c97
	                       (g_tdragon | g_tdragon1)             ? 4'd2 : // e6ead349
	                       g_mustangs                           ? 4'd3 : // de156d99
	                       (g_tharrier | g_tharrierb)           ? 4'd4 : // fcd5efea (tharrierb ships the same 21.bpr)
	                       g_ssmissin                           ? 4'd8 : // ssm-pr1.114, expanded per decode_ssmissin (half-populated dump)
	                                                              4'd0;  // 633ab1c9 (gunnail, macross, mustang, acrobatm, hachamf, bjtwin family)
	// Memory maps (nmk16.cpp): the decode function below keys on these.
	localparam [4:0] M_GUNNAIL = 5'd0, M_MACROSS = 5'd1, M_MUSTANG = 5'd2, M_BIOSHIP = 5'd3,
	                 M_VANDYKE = 5'd4, M_ACROBATM = 5'd5, M_STRAHL = 5'd6, M_TDRAGON = 5'd7,
	                 M_BJTWIN = 5'd8, M_THARRIER = 5'd9, M_VANDYKEB = 5'd10, M_AFEGA = 5'd11, M_FIREHAWK = 5'd12,
	                 M_GUNNAILB = 5'd13, M_TOMAGIC = 5'd14, // gunnail_map plus the 68000-bus OKI (0x194001 / 0x094001-3)
	                 M_SSMISSIN = 5'd15, M_MANYBLOC = 5'd16, M_THARRIERB = 5'd17;
	wire [4:0] map_id = g_gunnail  ? M_GUNNAIL :
	                    g_gunnailb ? M_GUNNAILB :
	                    g_tomagic  ? M_TOMAGIC :
	                    g_firehawk ? M_FIREHAWK :
	                    g_afega    ? M_AFEGA :
	                    g_bjtwin   ? M_BJTWIN :
	                    g_tharrier ? M_THARRIER :
	                    g_vandykeb ? M_VANDYKEB :
	                    g_ssmissin ? M_SSMISSIN :
	                    g_manybloc ? M_MANYBLOC :
	                    g_tharrierb ? M_THARRIERB :
	                    g_mustang  ? M_MUSTANG :
	                    g_bioship  ? M_BIOSHIP :
	                    g_vandyke  ? M_VANDYKE :
	                    g_acrobatm ? M_ACROBATM :
	                    g_strahl   ? M_STRAHL :
	                    (g_tdragon | g_tdragon1) ? M_TDRAGON : M_MACROSS; // macross, blkheart, hachamf
	wire [23:0] rom_max = g_firehawk ? 24'h0FFFFF : (g_gunnail | g_macross | g_blkheart | g_bjtwin | g_afega | g_m2snd) ? 24'h07FFFF : 24'h03FFFF;

	// Video configuration (GFXDECODE bases; ROM tile counts - 1 as code
	// masks; sprite ROM bytes / 128; m_sprdma_base / 2).
	reg [10:0] cfg_bga_pal, cfg_bgb_pal, cfg_spr_pal, cfg_tx_pal;
	reg [13:0] cfg_bga_mask, cfg_bgb_mask;
	reg [17:0] cfg_spr_units;
	always @(*) begin
		cfg_bga_pal = 11'h000; cfg_bgb_pal = 11'h000; cfg_spr_pal = 11'h100; cfg_tx_pal = 11'h200; // gfx_macross
		cfg_bga_mask = 14'h1FFF; cfg_bgb_mask = 14'h0FFF; cfg_spr_units = 18'd16384;
		case (game_sel)
			G_MACROSS:  begin cfg_bga_mask = 14'h3FFF; end                                  // bgtile 0x200000
			G_BLKHEART, G_SSMISSIN: begin cfg_spr_units = 18'd8192; end                   // ssmissin: sprites 0x100000, bgtile 0x100000 (default mask)
			G_MUSTANG, G_MUSTANGB3, G_MUSTANGB, G_TWINACTN, G_TWINACTN_A: begin cfg_bga_mask = 14'h0FFF; cfg_spr_units = 18'd8192; end // twinactn family: bgtile 0x80000, sprites 0x100000 (puzlwrld's smaller ROMs are padded to the family slots by the .mra) // bgtile 0x80000
			G_TOMAGIC:  begin cfg_bga_mask = 14'h0FFF; end                                  // bgtile 0x80000, sprites 0x200000
			G_ACROBATMBL, G_STRAHLJBL, G_TDRAGONB, G_TDRAGONB3, G_HACHAMFB2: begin // the parents' gfx_macross/gfx_strahl configurations
			            if (game_sel == G_ACROBATMBL) cfg_spr_units = 18'd12288;
			            else if (game_sel == G_STRAHLJBL) begin
			                cfg_bga_pal = 11'h300; cfg_bgb_pal = 11'h200; cfg_spr_pal = 11'h100; cfg_tx_pal = 11'h000;
			                cfg_bga_mask = 14'h07FF; cfg_bgb_mask = 14'h0FFF; cfg_spr_units = 18'd12288; end
			            else cfg_spr_units = 18'd8192; end
			G_BIOSHIP:  begin // gfx_bioship: TX 0x300, bgtile (VRAM layer, gfx1) 0x100, sprites 0x200, bg2tile (ROM tilemap, gfx3) 0x000
			            cfg_bga_pal = 11'h000; cfg_bgb_pal = 11'h100; cfg_spr_pal = 11'h200; cfg_tx_pal = 11'h300;
			            cfg_bga_mask = 14'h0FFF; cfg_bgb_mask = 14'h0FFF; cfg_spr_units = 18'd4096; end
			G_VANDYKE:  begin cfg_bga_mask = 14'h0FFF; end                                  // bgtile 0x80000, sprites 0x200000
			G_ACROBATM: begin cfg_spr_units = 18'd12288; end                                // sprites 0x180000
			G_STRAHL:   begin // gfx_strahl: TX 0x000, bgtile (bgvram0, gfx1) 0x300, sprites 0x100, bg2tile (bgvram1, gfx3) 0x200
			            cfg_bga_pal = 11'h300; cfg_bgb_pal = 11'h200; cfg_spr_pal = 11'h100; cfg_tx_pal = 11'h000;
			            cfg_bga_mask = 14'h07FF; cfg_bgb_mask = 14'h0FFF; cfg_spr_units = 18'd12288; end // bgtile 0x40000, bg2tile 0x80000
			G_TDRAGON, G_TDRAGON1, G_HACHAMF, G_HACHAMFP, G_HACHAMFB: begin cfg_spr_units = 18'd8192; end
			G_MUSTANGS: begin cfg_bga_mask = 14'h0FFF; cfg_spr_units = 18'd8192; end
			// gfx_bjtwin: fgtile and bgtile (both 8x8) at 0x000, sprites at 0x100; the 16x16 layer is unused
			G_BJTWIN, G_BJTWINP, G_BJTWINPA: begin cfg_tx_pal = 11'h000; cfg_spr_units = 18'd8192; end   // sprites 0x100000
			G_SABOTENB, G_CACTUS, G_NOURYOKUP: begin cfg_tx_pal = 11'h000; cfg_spr_units = 18'd16384; end // sprites 0x200000
			// gfx_tharrier: fgtile 0x000, bgtile 0x000, sprites 0x100; bgtile 0x80000, sprites 0x100000
			G_THARRIER, G_THARRIERB: begin cfg_tx_pal = 11'h000; cfg_bga_mask = 14'h0FFF; cfg_spr_units = 18'd8192; end
			G_MANYBLOC: begin cfg_tx_pal = 11'h000; cfg_bga_mask = 14'h0FFF; cfg_spr_units = 18'd4096; end // gfx_tharrier layout; bgtile 0x80000, sprites 0x80000
			G_VANDYKEB: begin cfg_bga_mask = 14'h0FFF; cfg_spr_units = 18'd12288; end                     // bgtile 0x80000, sprites 0x180000 of the 0x200000 region
			// gfx_macross / gfx_grdnstrm / gfx_redhawkb: BG at 0 (8bpp: one 256-colour bank), sprites 0x100, TX 0x200 — the defaults
			G_STAGGER1, G_REDHAWK, G_REDHAWKI, G_REDHAWKS, G_REDHAWKSA, G_REDHAWKG, G_REDHAWKB:
			            begin cfg_bga_mask = 14'h0FFF; cfg_spr_units = 18'd8192; end                      // bgtile 0x80000 4bpp, sprites 0x100000
			G_GRDNSTRM, G_GRDNSTRMK, G_GRDNSTRMJ, G_REDFOXWP2, G_REDFOXWP2A, G_FIREHAWK, G_SPEC2K, G_SPEC2KH:
			            begin cfg_bga_mask = 14'h3FFF; cfg_bgb_mask = 14'h3FFF; cfg_spr_units = 18'd16384; end // 0x400000 8bpp (16384 tiles per half), sprites 0x200000
			G_GRDNSTRMG, G_GRDNSTRMAU:
			            begin cfg_bga_mask = 14'h1FFF; cfg_bgb_mask = 14'h1FFF; cfg_spr_units = 18'd16384; end // 0x200000 8bpp, sprites 0x200000
			G_POPSPOPS: begin cfg_bga_mask = 14'h3FFF; cfg_bgb_mask = 14'h3FFF; cfg_spr_units = 18'd1; end     // no sprites
			G_MANGCHI:  begin cfg_bga_mask = 14'h0FFF; cfg_bgb_mask = 14'h0FFF; cfg_spr_units = 18'd4096; end  // 0x100000 8bpp, sprites 0x80000
			G_BUBL2000, G_HOTBUBLA:
			            begin cfg_bga_mask = 14'h3FFF; cfg_bgb_mask = 14'h3FFF; cfg_spr_units = 18'd4096; end  // 0x300000 8bpp (12288 tiles per half), sprites 0x80000
			default: ;
		endcase
	end
	wire [14:0] cfg_sprdma_word = g_strahl ? 15'h7800 : 15'h4000;

	// ------------------------------------------------------------------
	// Power-on-only reset for the SDRAM req/arb instances (see
	// tdragon2_core.sv's por_rst).
	// ------------------------------------------------------------------
	reg [3:0] por_cnt = 4'd0;
	reg       por_rst = 1'b1;
	always @(posedge clk_sys) begin
		if (extra_por_hold) begin
			por_cnt <= 4'd0;
			por_rst <= 1'b1;
		end else if (por_rst) begin
			if (por_cnt == 4'd15) por_rst <= 1'b0;
			else por_cnt <= por_cnt + 4'd1;
		end
	end

	// ------------------------------------------------------------------
	// Clock enables
	// ------------------------------------------------------------------
	// 68000: 10 MHz = clk_sys/4 (phases 2 apart); 8 MHz = clk_sys/5
	// (phases at counts 4 and 2); 12 MHz = a 3/10 accumulator as
	// tdragon2_core.sv's powerins mode (enPhi1 at ticks 4, 7, 10 mod 10,
	// enPhi2 on the tick after the one following each — never adjacent
	// to the next enPhi1; the RAM ready flags below are combinational
	// compares, which that spacing requires).
	reg [1:0] cpu_div = 2'd0;
	always @(posedge clk_sys) cpu_div <= cpu_div + 2'd1;
	reg [2:0] cpu_div5 = 3'd0;
	always @(posedge clk_sys) cpu_div5 <= (cpu_div5 == 3'd4) ? 3'd0 : cpu_div5 + 3'd1;
	reg [3:0] cpu_acc = 4'd0;
	reg       cpu_acc_phi1 = 1'b0, cpu_acc_phi2 = 1'b0, cpu_acc_half = 1'b0;
	always @(posedge clk_sys) begin
		cpu_acc_phi1 <= 1'b0;
		cpu_acc_phi2 <= 1'b0;
		if (cpu_acc + 4'd3 >= 4'd10) begin
			cpu_acc      <= cpu_acc + 4'd3 - 4'd10;
			cpu_acc_phi1 <= 1'b1;
			cpu_acc_half <= 1'b1;
		end else begin
			cpu_acc <= cpu_acc + 4'd3;
			if (cpu_acc_half) begin
				cpu_acc_phi2 <= 1'b1;
				cpu_acc_half <= 1'b0;
			end
		end
	end
	wire enPhi1 = cpu_12mhz ? cpu_acc_phi1 : cpu_8mhz ? (cpu_div5 == 3'd4) : (cpu_div == 2'd3);
	wire enPhi2 = cpu_12mhz ? cpu_acc_phi2 : cpu_8mhz ? (cpu_div5 == 3'd2) : (cpu_div == 2'd1);

	reg [2:0] pix_div = 3'd0;
	wire ce_pix = (pix_div == 3'd4);
	always @(posedge clk_sys) pix_div <= reset ? 3'd0 : (ce_pix ? 3'd0 : pix_div + 3'd1);

	// NMK004: 8 MHz enable, withheld while its ROM cache misses (never
	// in reset — the core samples reset on cen edges).
	reg [2:0] snd_div = 3'd0;
	always @(posedge clk_sys) snd_div <= (snd_div == 3'd4) ? 3'd0 : snd_div + 3'd1;
	wire nmk004_rom_stall;
	wire snd_stall = nmk004_rom_stall & ~reset;
	wire snd_cen   = (snd_div == 3'd4) & ~snd_stall;

	// Protection MCU: 4 MHz enable, withheld while a shared-bus access
	// (or its own ROM fetch on the hardware path) is not yet served.
	reg [3:0] prot_div = 4'd0;
	always @(posedge clk_sys) prot_div <= (prot_div == 4'd9) ? 4'd0 : prot_div + 4'd1;
	wire prot_stall;
	wire prot_cen = (prot_div == 4'd9) & ~(prot_stall & ~reset);

	reg [6:0] ym_cen_cnt = 7'd0;
	reg       ym_cen = 1'b0;
	always @(posedge clk_sys) begin
		if (ym_cen_cnt >= 7'd77) begin
			ym_cen_cnt <= ym_cen_cnt + 7'd3 - 7'd80;
			ym_cen <= 1'b1;
		end else begin
			ym_cen_cnt <= ym_cen_cnt + 7'd3;
			ym_cen <= 1'b0;
		end
	end

	// OKIM6295 x2 at XTAL(16 MHz)/4 = 4 MHz, pin 7 low: clk_sys/10 — a
	// per-mille accumulator (100/1000 = exactly every 10th clock) so the
	// Family E boards' slower chips fit: 1.32 MHz (mustangb/tdragonb,
	// 33/1000), 1 MHz (acrobatmbl/hachamfb2/strahljbl), 3 MHz (gunnailb/
	// tomagic), all pin 7 low.
	// MODIFIED (2026-12-02): the sum is 11 bits. With a 10-bit sum, acc+inc
	// above 1023 wrapped to a small value, so that step produced no tick and
	// restarted the count: 33/1000 gave 0.652 MHz instead of 1.32 MHz and
	// 75/1000 1.420 MHz instead of 3 MHz (100 and 25 never cross 1023, so
	// the 4 MHz and 1 MHz boards were exact).
	reg  [9:0]  oki_cen_acc = 10'd0;
	reg         oki_cen = 1'b0;
	wire [6:0]  oki_cen_inc = (g_mustangb | g_tdragonb) ? 7'd33 : (g_acrobatmbl | g_hachamfb2 | g_strahljbl) ? 7'd25 : g_m2snd ? 7'd75 : 7'd100;
	wire [10:0] oki_cen_sum = {1'b0, oki_cen_acc} + {4'd0, oki_cen_inc};
	always @(posedge clk_sys) begin
		if (oki_cen_sum >= 11'd1000) begin oki_cen_acc <= 10'(oki_cen_sum - 11'd1000); oki_cen <= 1'b1; end
		else begin oki_cen_acc <= oki_cen_sum[9:0]; oki_cen <= 1'b0; end
	end
	// Afega: XTAL(4 MHz)/4 = 1 MHz with pin 7 HIGH (/132) — every fourth 4 MHz pulse.
	reg [1:0] oki_div4 = 2'd0;
	always @(posedge clk_sys) if (oki_cen) oki_div4 <= oki_div4 + 2'd1;
	wire      oki_cen_chip = (g_afega | g_comad) ? (oki_cen & (oki_div4 == 2'd0)) : oki_cen; // ssmissin: 1 MHz, pin 7 high, same divide-by-4 shape as afega's own OKI

	// ------------------------------------------------------------------
	// fx68k — HALTn from the protection MCU, extReset also from the
	// NMK004's P4 bit 0 (nmk004_device reset_cb, the watchdog).
	// ------------------------------------------------------------------
	wire        eRWn, ASn, LDSn, UDSn, VMAn;
	wire        FC0, FC1, FC2, BGn, oRESETn, oHALTEDn;
	wire [15:0] iEdb, oEdb;
	wire [23:1] eab;

	wire [2:0] ipl_level;
	wire       IPL0n = ~ipl_level[0];
	wire       IPL1n = ~ipl_level[1];
	wire       IPL2n = ~ipl_level[2];

	wire iack_cycle = FC0 & FC1 & FC2 & ~ASn;
	wire VPAn = ~iack_cycle;
	// savestate park controller (rtl/savestate/ss_m68k_park.sv): level-7
	// interrupt + monitor overlay at 0x1E8000, unmapped on every board here
	// (the Afega 1 MB mask makes it 0xE8000, firehawk's 4 MB one 0x1E8000).
	wire [2:0]  m68k_ipl_park;
	wire        m68k_sel_mon;
	wire [15:0] m68k_mon_data;
	ss_m68k_park #(.MON_BASE(15'h0F40)) m68k_park (
		.clk(clk_sys), .reset(reset), .phi(enPhi2),
		.park_req(ss_freeze), .parked(m68k_parked), .resume(ss_resume),
		.eab(eab), .ASn(ASn), .eRWn(eRWn), .FC0(FC0), .FC1(FC1), .FC2(FC2), .oEdb(oEdb),
		.ipl_park(m68k_ipl_park), .sel_mon(m68k_sel_mon), .mon_data(m68k_mon_data),
		.ss_sel(ss_addr[1:0]), .ss_wr(ss_misc_w & (ss_mi[6:2] == 5'b01000)), .ss_wdata(ss_wdata), .ss_rdata(ss_m68k_rdata)
	);
	wire rom_wait     = sel_rom     & cpu_read & ~rom_ready;
	wire mainram_wait = sel_mainram & cpu_read & ~mainram_ready;
	wire sprite_dma_busy;
	wire mainram_dma_wait = sel_mainram & ~ASn & sprite_dma_busy;
	wire palette_wait = sel_palette & cpu_read & ~palette_ready;
	wire bgvram_wait  = sel_bgvram  & cpu_read & ~bgvram_ready;
	wire bgvram2_wait = sel_bgvram2 & cpu_read & ~bgvram2_ready;
	wire txvram_wait  = sel_txvram  & cpu_read & ~txvram_ready;
	wire mbs_wait     = sel_manybloc_scr & cpu_read & ~manybloc_scr_ready;   // manybloc's registered-read scroll RAM
	wire DTACKn = ASn | iack_cycle | rom_wait | mainram_wait | mainram_dma_wait | palette_wait | bgvram_wait | bgvram2_wait | txvram_wait | mbs_wait;

	wire [7:0] nmk004_p4;
	wire m68k_extReset = reset | (nmk004_p4[0] & has_nmk004) | prot_loading | (VIDEO_ONLY != 0); // prot_loading: see the protection firmware loader; VIDEO_ONLY: state-injection render, nothing may overwrite the injected RAM

	wire halt_68k;
	assign dbg_halt_68k = halt_68k;

	// NMK-24: fx68k needs STRICT enPhi1/enPhi2 alternation -- the two are the
	// halves of one CPU clock, and its sequencer has no defined behaviour for
	// two consecutive phases of the same polarity. Masking the enables with a
	// raw `pause` deletes whatever pulses fall inside the pause window, and
	// that count is frequently ODD: here the pulses are 2 clk_sys apart and
	// hiscore's pauses run ~14 cycles, i.e. 7 pulses. The pulse before the gap
	// and the pulse after it are then the SAME phase, and fx68k wedges.
	//
	// Measured (sim/rtl/gunnail_hs, hachamf, hiscore ON): the 68000 stalled
	// inside an interrupt-acknowledge cycle -- ASn held low for 57,744,519
	// cycles at $FFFFF4 (CPU space, IRQ level 2), i.e. to the end of the run --
	// against an 8,201-cycle worst case with hiscore off. The picture froze
	// bit-identically for 36 consecutive frames.
	//
	// Fix: let the gate change only at a pair boundary. enPhi1 leads and
	// enPhi2 trails (see the cpu_12mhz comment above), so sampling `pause` on
	// the raw enPhi2 removes whole phi1+phi2 pairs and never a half cycle.
	// enPhi2 here is the UNGATED pulse, so sampling continues while paused and
	// the CPU can always be released. Costs at most one CPU clock of latency.
	reg pause_68k = 1'b0;
	always @(posedge clk_sys) if (enPhi2) pause_68k <= pause;

	fx68k fx68k_inst (
		.clk(clk_sys),
		.HALTn(~halt_68k),
		.extReset(m68k_extReset),
		.pwrUp(reset),
		.enPhi1(enPhi1 & ~pause_68k),
		.enPhi2(enPhi2 & ~pause_68k),

		.eRWn(eRWn), .ASn(ASn), .LDSn(LDSn), .UDSn(UDSn),
		.E(), .VMAn(VMAn),

		.FC0(FC0), .FC1(FC1), .FC2(FC2),
		.BGn(BGn),
		.oRESETn(oRESETn), .oHALTEDn(oHALTEDn),
		.DTACKn(DTACKn), .VPAn(VPAn),
		.BERRn(1'b1),
		.BRn(1'b1), .BGACKn(1'b1),
		.IPL0n(IPL0n), .IPL1n(IPL1n), .IPL2n(IPL2n),
		.iEdb(iEdb), .oEdb(oEdb),
		.eab(eab)
	);

	wire [23:0] byte_addr = {eab, 1'b0};
	wire        cpu_write = ~eRWn & ~ASn;
	wire        cpu_read  = eRWn & ~ASn;

	// ------------------------------------------------------------------
	// Address decode — one function for the 68000 and the protection
	// MCU's shared bus (the MCU sees the 68000's map), keyed on map_id.
	// Bit positions of the returned select vector:
	// ------------------------------------------------------------------
	localparam S_ROM = 0, S_IN0 = 1, S_IN1 = 2, S_DSW1 = 3, S_DSW2 = 4, S_NMK004_R = 5,
	           S_FLIP = 6, S_NMI = 7, S_TILEBANK = 8, S_NMK004_W = 9, S_PALETTE = 10,
	           S_SCROLLA = 11, S_SCROLLB = 12, S_SCROLLRAM = 13, S_SCROLLRAMY = 14,
	           S_BGVRAM = 15, S_BGVRAM2 = 16, S_TXVRAM = 17, S_MAINRAM = 18, S_BG0BANK = 19,
	           S_OKI0 = 20, S_OKI1 = 21, S_NMK112 = 22, S_IN2 = 23,
	           S_AUNK = 24, S_ASCROLL = 25,   // afega: afega_unknown_r (0x080012), the four scroll words (0x084000-7 / 0x08C000-7)
	           S_MANYBLOC_SCR = 26,           // manybloc's 4 KB scroll RAM (0x09C000-0x09CFFF)
	           S_MCU_CTRL = 27, S_MCU_DATAW = 28,  // tharrierb: mcu_control_w (0x080010) / mcu_data_w (0x080012)
	           S_N = 29;
	function automatic [S_N-1:0] decode(input [23:0] a_in, input [4:0] m, input [23:0] romtop);
		reg io;          // the 32-byte I/O block
		reg [3:0] r;     // word offset within it
		reg [23:0] a;    // the address after the map's global mask
		begin
			// afega_map has map.global_mask(0xfffff), firehawk_map 0x3fffff: the
			// 68000's upper address lines are not decoded, so the whole map
			// repeats every 1 MB / 4 MB — stagger1's initial SP is 0x3C8000,
			// i.e. the 0x0C0000 RAM mirror. Every other board decodes 24 bits.
			a = (m == M_AFEGA) ? {4'd0, a_in[19:0]} : (m == M_FIREHAWK) ? {2'd0, a_in[21:0]} : a_in;
			decode = {S_N{1'b0}};
			decode[S_ROM] = (a <= romtop);
			case (m)
				M_ACROBATM, M_SSMISSIN: io = (a[23:5] == 19'h06000);                // 0x0C0000
				M_TDRAGON:  io = (a[23:5] == 19'h06000) || (a[23:5] == 19'h07000);  // 0x0C0000 mirror 0x020000
				M_FIREHAWK: io = (a[23:5] == 19'h14000);                            // 0x280000 (firehawk_map: afega_map + 0x200000)
				M_THARRIERB: io = (a[23:12] == 12'h080) && (a[7:5] == 3'd0);        // 0x080000, the four MCU registers .mirror(0xf00)
				default:    io = (a[23:5] == 19'h04000);                            // 0x080000
			endcase
			r = a[4:1];
			decode[S_IN0]      = io && (r == 4'h0);
			decode[S_IN1]      = io && (r == ((m == M_SSMISSIN) ? 4'h2 : 4'h1));                        // ssmissin: IN1 at 0x0C0004 (r=2)
			decode[S_DSW1]     = io && (r == ((m == M_MUSTANG || m == M_THARRIER || m == M_AFEGA || m == M_FIREHAWK || m == M_MANYBLOC) ? 4'h2 : (m == M_SSMISSIN) ? 4'h3 : 4'h4));   // mustang/tharrier/afega: one 16-bit DSW port at +4, no DSW2; ssmissin: 0x0C0006 (r=3)
			decode[S_DSW2]     = io && (r == 4'h5) && (m != M_MUSTANG) && (m != M_THARRIER) && (m != M_AFEGA) && (m != M_FIREHAWK) && (m != M_SSMISSIN) && (m != M_MANYBLOC);
			decode[S_NMK004_R] = io && (r == ((m == M_MANYBLOC) ? 4'hF : 4'h7));                        // tharrier: soundlatch2 read; vandykeb: reads 0; manybloc: soundlatch2 shares 0x08001F with the write
			decode[S_AUNK]     = io && (r == 4'h9) && ((m == M_AFEGA) || (m == M_FIREHAWK));            // afega_unknown_r: 0x0100 ("fixes the text in Service Mode")
			decode[S_FLIP]     = io && (r == 4'hA) && (m != M_THARRIER) && (m != M_AFEGA) && (m != M_FIREHAWK);
			decode[S_NMI]      = io && (r == 4'hB) && (m != M_AFEGA) && (m != M_FIREHAWK);
			decode[S_TILEBANK] = io && (r == 4'hC) && (m != M_BIOSHIP) && (m != M_STRAHL) && (m != M_THARRIER) && (m != M_BJTWIN) && (m != M_AFEGA) && (m != M_FIREHAWK) && (m != M_MANYBLOC);
			decode[S_NMK004_W] = io && (r == 4'hF);                                                     // tharrier: soundlatch write
			case (m)
				M_ACROBATM: begin
					decode[S_PALETTE] = (a >= 24'h0C4000) && (a <= 24'h0C45FF);
					decode[S_SCROLLA] = (a >= 24'h0C8000) && (a <= 24'h0C8007);
					decode[S_BGVRAM]  = (a >= 24'h0CC000) && (a <= 24'h0CFFFF);
					decode[S_TXVRAM]  = (a >= 24'h0D4000) && (a <= 24'h0D47FF);
					decode[S_MAINRAM] = (a >= 24'h080000) && (a <= 24'h08FFFF);
				end
				M_SSMISSIN: begin // ssmissin_map (Comad Family F): mainram 0x0B0000, io 0x0C0000
					decode[S_SCROLLA] = (a >= 24'h0C4000) && (a <= 24'h0C4007);      // scroll_w<0>
					decode[S_PALETTE] = (a >= 24'h0C8000) && (a <= 24'h0C87FF);
					decode[S_BGVRAM]  = (a >= 24'h0CC000) && (a <= 24'h0CFFFF);
					decode[S_TXVRAM]  = (a[23:13] == 11'h068);                       // 0x0D0000-0x0D07FF, mirror(0x1800) — bits 12:11 don't-care
					decode[S_MAINRAM] = (a[23:16] == 8'h0B);                         // 0x0B0000-0x0BFFFF
				end
				M_TDRAGON: begin
					decode[S_PALETTE] = (a >= 24'h0C8000) && (a <= 24'h0C87FF);
					decode[S_SCROLLA] = (a >= 24'h0C4000) && (a <= 24'h0C4007);
					decode[S_BGVRAM]  = (a >= 24'h0CC000) && (a <= 24'h0CFFFF);
					decode[S_TXVRAM]  = (a >= 24'h0D0000) && (a <= 24'h0D07FF);
					decode[S_MAINRAM] = (a[23:18] == 6'b000010);                    // 0x080000-0x08FFFF mirror 0x030000
				end
				M_STRAHL: begin
					decode[S_PALETTE] = (a >= 24'h08C000) && (a <= 24'h08C7FF);
					decode[S_SCROLLA] = (a >= 24'h084000) && (a <= 24'h084007);      // scroll_w<0>
					decode[S_SCROLLB] = (a >= 24'h088000) && (a <= 24'h088007);      // scroll_w<1>
					decode[S_BGVRAM]  = (a >= 24'h090000) && (a <= 24'h093FFF);      // bgvideoram0
					decode[S_BGVRAM2] = (a >= 24'h094000) && (a <= 24'h097FFF);      // bgvideoram1
					decode[S_TXVRAM]  = (a >= 24'h09C000) && (a <= 24'h09C7FF);
					decode[S_MAINRAM] = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
				end
				M_BJTWIN: begin // bjtwin_map: the OKIs and the NMK112 on the 68000 bus, the 8x8 layer's VRAM at 0x09C000 (mirror 0x1000)
					decode[S_OKI0]    = (a[23:1] == 23'h042000);                     // 0x084001
					decode[S_OKI1]    = (a[23:1] == 23'h042008);                     // 0x084011
					decode[S_NMK112]  = (a >= 24'h084020) && (a <= 24'h08402F);
					decode[S_PALETTE] = (a >= 24'h088000) && (a <= 24'h0887FF);
					decode[S_TILEBANK] = (a[23:1] == 23'h04A000);                    // 0x094001 tilebank_w
					decode[S_SCROLLA] = (a[23:1] == 23'h04A001);                     // 0x094003 bjtwin_scroll_w
					decode[S_TXVRAM]  = (a >= 24'h09C000) && (a <= 24'h09DFFF);
					decode[S_MAINRAM] = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
				end
				M_THARRIERB: begin // tharrierb_map: tharrier's board, its own I/O block and a real MC68705R3
					// r=0 mcu_status_r, r=1 mcu_data_r (both read-only, handled in the read
					// mux); r=7 soundlatch2 read at 0x08000F; r=8 mcu_control_w, r=9
					// mcu_data_w; r=0xF soundlatch write at 0x08001F. flipscreen (r=0xA) and
					// the sound-CPU reset (r=0xE) are unmaprw() on this board.
					decode[S_IN0]      = io && (r == 4'h0);
					decode[S_IN1]      = io && (r == 4'h1);
					decode[S_DSW1]     = 1'b0;
					decode[S_DSW2]     = 1'b0;
					decode[S_FLIP]     = 1'b0;
					decode[S_NMI]      = 1'b0;
					decode[S_TILEBANK] = 1'b0;
					decode[S_MCU_CTRL]  = io && (r == 4'h8);
					decode[S_MCU_DATAW] = io && (r == 4'h9);
					decode[S_PALETTE]  = (a >= 24'h088000) && (a <= 24'h0883FF);
					decode[S_BGVRAM]   = (a >= 24'h090000) && (a <= 24'h093FFF);
					decode[S_BGVRAM2]  = ((a >= 24'h09C000) && (a <= 24'h09CFFF)) ||
					                     ((a >= 24'h09D800) && (a <= 24'h09DFFF));  // both plain RAM, "verified in test mode"
					decode[S_TXVRAM]   = (a >= 24'h09D000) && (a <= 24'h09D7FF);
					decode[S_MAINRAM]  = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
				end
				M_MANYBLOC: begin // manybloc_map: tharrier's board shape with a 4 KB scroll RAM where tharrier keeps its spare 2 KB of RAM
					decode[S_PALETTE]      = (a >= 24'h088000) && (a <= 24'h0883FF);   // 512 entries
					decode[S_BGVRAM]       = (a >= 24'h090000) && (a <= 24'h093FFF);
					decode[S_MANYBLOC_SCR] = (a >= 24'h09C000) && (a <= 24'h09CFFF);   // manybloc_scroll_w
					decode[S_TXVRAM]       = (a >= 24'h09D000) && (a <= 24'h09D7FF);
					decode[S_MAINRAM]      = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
				end
				M_THARRIER: begin // tharrier_map
					decode[S_IN2]     = (a[23:1] == 23'h040101);                     // 0x080202
					decode[S_PALETTE] = (a >= 24'h088000) && (a <= 24'h0883FF);
					decode[S_BGVRAM]  = (a >= 24'h090000) && (a <= 24'h093FFF);
					decode[S_BGVRAM2] = (a >= 24'h09C000) && (a <= 24'h09C7FF);      // "unused txvideoram area", plain RAM
					decode[S_TXVRAM]  = (a >= 24'h09D000) && (a <= 24'h09D7FF);
					decode[S_MAINRAM] = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
				end
				M_VANDYKEB: begin // vandykeb_map: vandyke's with the PIC's scroll words at 0x080010/12/1A/1C
					decode[S_SCROLLA] = io && ((r == 4'h8) || (r == 4'h9) || (r == 4'hD) || (r == 4'hE));
					decode[S_PALETTE] = (a >= 24'h088000) && (a <= 24'h0887FF);
					decode[S_BGVRAM]  = (a >= 24'h090000) && (a <= 24'h093FFF);
					decode[S_BGVRAM2] = (a >= 24'h094000) && (a <= 24'h097FFF);
					decode[S_TXVRAM]  = (a >= 24'h09D000) && (a <= 24'h09D7FF);
					decode[S_MAINRAM] = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
				end
				M_AFEGA, M_FIREHAWK: begin // afega_map / firehawk_map (the same map at +0x200000, main RAM at 0x3C0000/0x3F0000)
					decode[S_ASCROLL] = (a[23:20] == ((m == M_FIREHAWK) ? 4'h2 : 4'h0)) && ((a[19:3] == 17'h10800) || (a[19:3] == 17'h11800)); // 0x084000-7 (mirror) / 0x08C000-7
					decode[S_PALETTE] = (a[23:20] == ((m == M_FIREHAWK) ? 4'h2 : 4'h0)) && (a[19:11] == 9'h110);                              // 0x088000-0x0887FF (768 entries used)
					decode[S_BGVRAM]  = (a[23:20] == ((m == M_FIREHAWK) ? 4'h2 : 4'h0)) && (a[19:14] == 6'h24);                               // 0x090000-0x093FFF
					decode[S_TXVRAM]  = (a[23:20] == ((m == M_FIREHAWK) ? 4'h2 : 4'h0)) && (a[19:11] == 9'h138);                              // 0x09C000-0x09C7FF
					decode[S_MAINRAM] = (a[23:20] == ((m == M_FIREHAWK) ? 4'h3 : 4'h0)) && ((a[19:16] == 4'hC) || (a[19:16] == 4'hF));         // 0x0C0000 / 0x0F0000 (same 64 KB)
				end
				M_GUNNAIL, M_GUNNAILB, M_TOMAGIC: begin
					decode[S_PALETTE]    = (a >= 24'h088000) && (a <= 24'h0887FF);
					decode[S_SCROLLRAM]  = (a >= 24'h08C000) && (a <= 24'h08C1FF);
					decode[S_SCROLLRAMY] = (a >= 24'h08C200) && (a <= 24'h08C3FF);
					decode[S_BGVRAM]     = (a >= 24'h090000) && (a <= 24'h093FFF);
					decode[S_TXVRAM]     = (a >= 24'h09C000) && (a <= 24'h09DFFF);   // mirror bit 12 ignored
					decode[S_MAINRAM]    = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
					// the bootlegs' OKI on the 68000 bus: gunnailb_map 0x194001 (write only), tomagic_map 0x094001 (w) / 0x094003 (r)
					decode[S_OKI0]       = (m == M_GUNNAILB) ? (a[23:1] == 23'h0CA000) : (m == M_TOMAGIC) ? (a[23:2] == 22'h025000) : 1'b0;
				end
				default: begin // M_MACROSS, M_MUSTANG, M_BIOSHIP, M_VANDYKE
					decode[S_PALETTE] = (a >= 24'h088000) && (a <= 24'h0887FF);
					decode[S_SCROLLA] = (m == M_MUSTANG) ? (a[23:14] == 10'h023) :                  // mustang_scroll_w: the board decodes all of 0x08C000-0x08FFFF (no A1-A13)
					                    (m == M_BIOSHIP) ? ((a >= 24'h08C010) && (a <= 24'h08C017)) : // scroll_w<0> (the ROM tilemap)
					                                       ((a >= 24'h08C000) && (a <= 24'h08C007));  // scroll_w<0> / vandyke_scroll_w
					decode[S_SCROLLB] = (m == M_BIOSHIP) && (a >= 24'h08C000) && (a <= 24'h08C007);  // scroll_w<1> (the VRAM layer)
					decode[S_BGVRAM]  = (a >= 24'h090000) && (a <= 24'h093FFF);
					decode[S_BGVRAM2] = (m == M_VANDYKE) && (a >= 24'h094000) && (a <= 24'h097FFF);  // "what is this?" RAM
					decode[S_TXVRAM]  = (m == M_VANDYKE) ? ((a >= 24'h09D000) && (a <= 24'h09D7FF)) :
					                    (m == M_MUSTANG) ? (a[23:14] == 10'h027)                      // mustang: 2x 6116 = 4 KB (A10 = CPU A11), mirrored to 0x09FFFF
					                                     : ((a >= 24'h09C000) && (a <= 24'h09C7FF));
					decode[S_MAINRAM] = (a >= 24'h0F0000) && (a <= 24'h0FFFFF);
					decode[S_BG0BANK] = (m == M_BIOSHIP) && (a[23:1] == 23'h042000);                  // bioship_bank_w, 0x084001
				end
			endcase
		end
	endfunction

	wire [S_N-1:0] sel = decode(byte_addr, map_id, rom_max);
	wire sel_rom        = sel[S_ROM];
	wire sel_in0        = sel[S_IN0];
	wire sel_in1        = sel[S_IN1];
	wire sel_dsw1       = sel[S_DSW1];
	wire sel_dsw2       = sel[S_DSW2];
	wire sel_nmk004_r   = sel[S_NMK004_R];
	wire sel_flip       = sel[S_FLIP];
	wire sel_nmi        = sel[S_NMI];
	wire sel_tilebank   = sel[S_TILEBANK];
	wire sel_nmk004_w   = sel[S_NMK004_W];
	wire sel_palette    = sel[S_PALETTE];
	wire sel_scrolla    = sel[S_SCROLLA];
	wire sel_aunk       = sel[S_AUNK];
	wire sel_ascroll    = sel[S_ASCROLL];
	wire sel_scrollb    = sel[S_SCROLLB];
	wire sel_scrollram  = sel[S_SCROLLRAM];
	wire sel_scrollramy = sel[S_SCROLLRAMY];
	wire sel_bgvram     = sel[S_BGVRAM];
	wire sel_bgvram2    = sel[S_BGVRAM2];
	wire sel_txvram     = sel[S_TXVRAM];
	wire sel_mainram    = sel[S_MAINRAM];
	wire sel_bg0bank    = sel[S_BG0BANK];
	wire sel_oki0       = sel[S_OKI0];
	wire sel_oki1       = sel[S_OKI1];
	wire sel_nmk112     = sel[S_NMK112];
	wire sel_in2        = sel[S_IN2];
	wire sel_manybloc_scr = sel[S_MANYBLOC_SCR];
	wire sel_mcu_ctrl     = sel[S_MCU_CTRL];
	wire sel_mcu_dataw    = sel[S_MCU_DATAW];

	// ------------------------------------------------------------------
	// Protection MCU shared-bus decode (20-bit byte address, same map)
	// ------------------------------------------------------------------
	wire [19:0] prot_addr;
	assign dbg_prot_addr = prot_addr;
	wire        prot_rd, prot_wr;
	wire [7:0]  prot_wdata;
	wire [7:0]  prot_rdata;
	assign dbg_prot_bus_rd = prot_rd;
	assign dbg_prot_bus_wr = prot_wr;

	wire [S_N-1:0] psel = decode({4'd0, prot_addr}, map_id, rom_max);
	wire prot_sel_rom        = psel[S_ROM];
	wire prot_sel_in0        = psel[S_IN0];
	wire prot_sel_in1        = psel[S_IN1];
	wire prot_sel_dsw1       = psel[S_DSW1];
	wire prot_sel_dsw2       = psel[S_DSW2];
	wire prot_sel_nmk004_r   = psel[S_NMK004_R];
	wire prot_sel_flip       = psel[S_FLIP];
	wire prot_sel_nmi        = psel[S_NMI];
	wire prot_sel_tilebank   = psel[S_TILEBANK];
	wire prot_sel_nmk004_w   = psel[S_NMK004_W];
	wire prot_sel_palette    = psel[S_PALETTE];
	wire prot_sel_scrolla    = psel[S_SCROLLA];
	wire prot_sel_scrollram  = psel[S_SCROLLRAM];
	wire prot_sel_scrollramy = psel[S_SCROLLRAMY];
	wire prot_sel_bgvram     = psel[S_BGVRAM];
	wire prot_sel_txvram     = psel[S_TXVRAM];
	wire prot_sel_mainram    = psel[S_MAINRAM];

	// ------------------------------------------------------------------
	// SDRAM image offsets — see header. Per game, contiguous, in .mra
	// part order; every size is the ROM_START file total.
	// ------------------------------------------------------------------
	reg [23:0] BASE_BYTE_NMK004_EXT, BASE_BYTE_PROT, BASE_BYTE_FGTILE, BASE_BYTE_BGTILE,
	           BASE_BYTE_BG2TILE, BASE_BYTE_TILEROM, BASE_BYTE_SPRITES, BASE_BYTE_OKI1, BASE_BYTE_OKI2;
	reg [13:0] PROT_ROM_BYTES_M1; // protection ROM size - 1 (0x1FFF / 0x3FFF)
	always @(*) begin
		PROT_ROM_BYTES_M1 = g_tharrierb ? 14'h0FFF : prot_rom_16k ? 14'h3FFF : 14'h1FFF; // tharrierb: the MC68705R3's 4 KB image
		BASE_BYTE_BG2TILE = 24'h000000; BASE_BYTE_TILEROM = 24'h000000; BASE_BYTE_PROT = 24'h000000;
		case (game_sel)
			G_MACROSS: begin // maincpu 0x80000, ext, boot, nmk-215 0x2000, fg 0x20000, bg 0x200000, spr 0x200000, oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_PROT = 24'h092000; BASE_BYTE_FGTILE = 24'h094000;
				BASE_BYTE_BGTILE = 24'h0B4000; BASE_BYTE_SPRITES = 24'h2B4000; BASE_BYTE_OKI1 = 24'h4B4000; BASE_BYTE_OKI2 = 24'h534000;
			end
			G_BLKHEART, G_TDRAGON, G_HACHAMFP, G_HACHAMFB: begin // maincpu 0x40000, ext, boot, fg 0x20000, bg 0x100000, spr 0x100000, oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h052000;
				BASE_BYTE_BGTILE = 24'h072000; BASE_BYTE_SPRITES = 24'h172000; BASE_BYTE_OKI1 = 24'h272000; BASE_BYTE_OKI2 = 24'h2F2000;
			end
			G_MUSTANG, G_MUSTANGS: begin // maincpu 0x40000, ext, boot, fg 0x20000, bg 0x80000, spr 0x100000 (pair), oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h052000;
				BASE_BYTE_BGTILE = 24'h072000; BASE_BYTE_SPRITES = 24'h0F2000; BASE_BYTE_OKI1 = 24'h1F2000; BASE_BYTE_OKI2 = 24'h272000;
			end
			G_BIOSHIP: begin // maincpu 0x40000, ext, boot, fg 0x10000, bg 0x80000, bg2 0x80000, tilerom 0x20000 (pair), spr 0x80000, oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h052000; BASE_BYTE_BGTILE = 24'h062000;
				BASE_BYTE_BG2TILE = 24'h0E2000; BASE_BYTE_TILEROM = 24'h162000; BASE_BYTE_SPRITES = 24'h182000;
				BASE_BYTE_OKI1 = 24'h202000; BASE_BYTE_OKI2 = 24'h282000;
			end
			G_VANDYKE: begin // maincpu 0x40000, ext, boot, fg 0x10000, bg 0x80000, spr 0x200000 (2 pairs), oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h052000;
				BASE_BYTE_BGTILE = 24'h062000; BASE_BYTE_SPRITES = 24'h0E2000; BASE_BYTE_OKI1 = 24'h2E2000; BASE_BYTE_OKI2 = 24'h362000;
			end
			G_ACROBATM: begin // maincpu 0x40000, ext, boot, fg 0x10000, bg 0x100000, spr 0x180000, oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h052000;
				BASE_BYTE_BGTILE = 24'h062000; BASE_BYTE_SPRITES = 24'h162000; BASE_BYTE_OKI1 = 24'h2E2000; BASE_BYTE_OKI2 = 24'h362000;
			end
			G_STRAHL: begin // maincpu 0x40000, ext, boot, fg 0x10000, bg 0x40000, bg2 0x80000, spr 0x180000, oki 0xA0000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h052000; BASE_BYTE_BGTILE = 24'h062000;
				BASE_BYTE_BG2TILE = 24'h0A2000; BASE_BYTE_SPRITES = 24'h122000; BASE_BYTE_OKI1 = 24'h2A2000; BASE_BYTE_OKI2 = 24'h342000;
			end
			G_HACHAMF, G_TDRAGON1: begin // maincpu 0x40000, ext, boot, nmk-113/110 0x4000, fg 0x20000, bg 0x100000, spr 0x100000, oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_PROT = 24'h052000; BASE_BYTE_FGTILE = 24'h056000;
				BASE_BYTE_BGTILE = 24'h076000; BASE_BYTE_SPRITES = 24'h176000; BASE_BYTE_OKI1 = 24'h276000; BASE_BYTE_OKI2 = 24'h2F6000;
			end
			// Bombjack Twin family: no NMK004 parts; fgtile directly before bgtile (the 8x8 layer's second ROM, see tx_bank_off)
			G_BJTWIN: begin // maincpu 0x40000, nmk-215 0x2000, fg 0x10000, bg 0x100000, spr 0x100000, oki 0x100000 x2
				BASE_BYTE_NMK004_EXT = 24'h000000; BASE_BYTE_PROT = 24'h040000; BASE_BYTE_FGTILE = 24'h042000;
				BASE_BYTE_BGTILE = 24'h052000; BASE_BYTE_SPRITES = 24'h152000; BASE_BYTE_OKI1 = 24'h252000; BASE_BYTE_OKI2 = 24'h352000;
			end
			G_BJTWINP: begin // maincpu 0x40000, fg 0x10000, bg 0x180000, spr 0x100000, oki 0x100000 x2
				BASE_BYTE_NMK004_EXT = 24'h000000; BASE_BYTE_FGTILE = 24'h040000;
				BASE_BYTE_BGTILE = 24'h050000; BASE_BYTE_SPRITES = 24'h1D0000; BASE_BYTE_OKI1 = 24'h2D0000; BASE_BYTE_OKI2 = 24'h3D0000;
			end
			G_BJTWINPA: begin // maincpu 0x40000, nmk-215, fg 0x10000, bg 0x180000, spr 0x100000, oki 0x100000 x2
				BASE_BYTE_NMK004_EXT = 24'h000000; BASE_BYTE_PROT = 24'h040000; BASE_BYTE_FGTILE = 24'h042000;
				BASE_BYTE_BGTILE = 24'h052000; BASE_BYTE_SPRITES = 24'h1D2000; BASE_BYTE_OKI1 = 24'h2D2000; BASE_BYTE_OKI2 = 24'h3D2000;
			end
			G_SABOTENB: begin // maincpu 0x80000, nmk-215, fg 0x10000, bg 0x200000, spr 0x200000, oki 0x100000 x2
				BASE_BYTE_NMK004_EXT = 24'h000000; BASE_BYTE_PROT = 24'h080000; BASE_BYTE_FGTILE = 24'h082000;
				BASE_BYTE_BGTILE = 24'h092000; BASE_BYTE_SPRITES = 24'h292000; BASE_BYTE_OKI1 = 24'h492000; BASE_BYTE_OKI2 = 24'h592000;
			end
			G_CACTUS, G_NOURYOKUP: begin // maincpu 0x80000, fg 0x10000, bg 0x200000, spr 0x200000, oki 0x100000 x2
				BASE_BYTE_NMK004_EXT = 24'h000000; BASE_BYTE_FGTILE = 24'h080000;
				BASE_BYTE_BGTILE = 24'h090000; BASE_BYTE_SPRITES = 24'h290000; BASE_BYTE_OKI1 = 24'h490000; BASE_BYTE_OKI2 = 24'h590000;
			end
			G_THARRIER: begin // maincpu 0x40000, audiocpu 0x10000 (in the NMK004 ext slot), fg 0x10000, bg 0x80000, spr 0x100000 (pair), oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000;
				BASE_BYTE_BGTILE = 24'h060000; BASE_BYTE_SPRITES = 24'h0E0000; BASE_BYTE_OKI1 = 24'h1E0000; BASE_BYTE_OKI2 = 24'h260000;
			end
			G_THARRIERB: begin // maincpu 0x40000, audiocpu 0x10000 (the NMK004 ext slot), mcu 0x1000 (the PROT slot),
			                   // fg 0x10000 (a 0x8000 ROM padded by the .mra), bg 0x80000, spr 0x100000, oki 0x80000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_PROT = 24'h050000; BASE_BYTE_FGTILE = 24'h051000;
				BASE_BYTE_BGTILE = 24'h061000; BASE_BYTE_SPRITES = 24'h0E1000; BASE_BYTE_OKI1 = 24'h1E1000; BASE_BYTE_OKI2 = 24'h261000;
			end
			G_MANYBLOC: begin // maincpu 0x40000, audiocpu 0x10000 (the NMK004 ext slot), fg 0x10000, bg 0x80000, spr 0x80000 (two pairs), oki1 0x80000, oki2 0x80000 (ROMREGION_ERASE00 -- zero-filled by the .mra)
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000;
				BASE_BYTE_BGTILE = 24'h060000; BASE_BYTE_SPRITES = 24'h0E0000; BASE_BYTE_OKI1 = 24'h160000; BASE_BYTE_OKI2 = 24'h1E0000;
			end
			G_VANDYKEB: begin // maincpu 0x40000, fg 0x10000, bg 0x80000, spr 0x180000 (4 pairs), oki1 0x80000 (4 files)
				BASE_BYTE_NMK004_EXT = 24'h000000; BASE_BYTE_FGTILE = 24'h040000;
				BASE_BYTE_BGTILE = 24'h050000; BASE_BYTE_SPRITES = 24'h0D0000; BASE_BYTE_OKI1 = 24'h250000; BASE_BYTE_OKI2 = 24'h250000;
			end
			G_MUSTANGB3: begin // maincpu 0x40000, Z80 0x10000 (the NMK004 ext slot), mustang's fg 0x20000 / bg 0x80000 / spr 0x100000 (pair), oki 0x20000 x2
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000;
				BASE_BYTE_BGTILE = 24'h070000; BASE_BYTE_SPRITES = 24'h0F0000; BASE_BYTE_OKI1 = 24'h1F0000; BASE_BYTE_OKI2 = 24'h210000;
			end
			// Afega (2026-09-13): maincpu, Z80 (the NMK004 slot), [fgtile], bgtile, [sprites], oki1, [oki2]; fgtile-less
			// boards point the (never drawn, tx_off) 8x8 layer at the BG region; popspops' sprites (spr_off) at oki1.
			6'd23, 6'd24, 6'd25, 6'd26, 6'd27, 6'd28, 6'd29: begin // stagger1 family: maincpu 0x40000, z80 0x10000, bg 0x80000, spr 0x100000, oki1 0x40000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h050000; BASE_BYTE_SPRITES = 24'h0D0000; BASE_BYTE_OKI1 = 24'h1D0000; BASE_BYTE_OKI2 = 24'h210000;
			end
			6'd30, 6'd31, 6'd32, 6'd35, 6'd36: begin // grdnstrm family: maincpu 0x80000, z80 0x10000, fg 0x10000, bg 0x400000, spr 0x200000, oki1 0x40000
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h0A0000; BASE_BYTE_SPRITES = 24'h4A0000; BASE_BYTE_OKI1 = 24'h6A0000; BASE_BYTE_OKI2 = 24'h6E0000;
			end
			6'd33, 6'd34: begin // grdnstrmg/au: bg 0x200000, spr 0x200000
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h0A0000; BASE_BYTE_SPRITES = 24'h2A0000; BASE_BYTE_OKI1 = 24'h4A0000; BASE_BYTE_OKI2 = 24'h4E0000;
			end
			6'd37: begin // popspops: bg 0x400000, no sprites
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h0A0000; BASE_BYTE_SPRITES = 24'h4A0000; BASE_BYTE_OKI1 = 24'h4A0000; BASE_BYTE_OKI2 = 24'h4E0000;
			end
			6'd38: begin // mangchi: maincpu 0x80000, z80 0x10000, bg 0x100000, spr 0x80000, oki1 0x40000
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h090000; BASE_BYTE_SPRITES = 24'h190000; BASE_BYTE_OKI1 = 24'h210000; BASE_BYTE_OKI2 = 24'h250000;
			end
			6'd39: begin // bubl2000/a, hotbubl: maincpu 0x40000, z80 0x10000, fg 0x10000, bg 0x300000, spr 0x80000, oki1 0x40000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h060000; BASE_BYTE_SPRITES = 24'h360000; BASE_BYTE_OKI1 = 24'h3E0000; BASE_BYTE_OKI2 = 24'h420000;
			end
			6'd40: begin // firehawk: maincpu 0x100000, z80 0x20000, bg 0x400000, spr 0x200000, oki1 0x40000, oki2 0x40000
				BASE_BYTE_NMK004_EXT = 24'h100000; BASE_BYTE_FGTILE = 24'h120000; BASE_BYTE_BGTILE = 24'h120000; BASE_BYTE_SPRITES = 24'h520000; BASE_BYTE_OKI1 = 24'h720000; BASE_BYTE_OKI2 = 24'h760000;
			end
			6'd41: begin // spec2k: maincpu 0x80000, z80 0x10000, fg 0x20000, bg 0x400000, spr 0x200000, oki1 0x40000, oki2 0x80000
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h0B0000; BASE_BYTE_SPRITES = 24'h4B0000; BASE_BYTE_OKI1 = 24'h6B0000; BASE_BYTE_OKI2 = 24'h6F0000;
			end
			6'd42: begin // spec2kh: as spec2k with a 0x20000 oki1
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h0B0000; BASE_BYTE_SPRITES = 24'h4B0000; BASE_BYTE_OKI1 = 24'h6B0000; BASE_BYTE_OKI2 = 24'h6D0000;
			end
			6'd43: begin // hotbubla: bubl2000 with 0x80000 program files
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h090000; BASE_BYTE_BGTILE = 24'h0A0000; BASE_BYTE_SPRITES = 24'h3A0000; BASE_BYTE_OKI1 = 24'h420000; BASE_BYTE_OKI2 = 24'h460000;
			end
			// Family E (2026-09-14): maincpu, Z80 (the NMK004 slot; the Seibu file is 0x10000, gunnailb/tomagic 0x20000), fg, bg, [bg2], spr, oki1 (one chip)
			G_MUSTANGB: begin // maincpu 0x40000, z80 0x10000, fg 0x20000, bg 0x80000, spr 0x100000 (pairs), oki 0x10000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h070000; BASE_BYTE_SPRITES = 24'h0F0000; BASE_BYTE_OKI1 = 24'h1F0000; BASE_BYTE_OKI2 = 24'h200000;
			end
			G_ACROBATMBL: begin // maincpu 0x40000, z80 0x10000, fg 0x10000, bg 0x100000, spr 0x180000 (plain), oki 0x10000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h060000; BASE_BYTE_SPRITES = 24'h160000; BASE_BYTE_OKI1 = 24'h2E0000; BASE_BYTE_OKI2 = 24'h2F0000;
			end
			G_HACHAMFB2, G_TDRAGONB, G_TDRAGONB3: begin // maincpu 0x40000, z80 0x10000, fg 0x20000, bg 0x100000, spr 0x100000, oki 0x10000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h070000; BASE_BYTE_SPRITES = 24'h170000; BASE_BYTE_OKI1 = 24'h270000; BASE_BYTE_OKI2 = 24'h280000;
			end
			G_STRAHLJBL: begin // maincpu 0x40000, z80 0x10000, fg 0x10000, bg 0x40000, bg2 0x80000, spr 0x180000 (plain), oki 0x10000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h060000; BASE_BYTE_BG2TILE = 24'h0A0000;
				BASE_BYTE_SPRITES = 24'h120000; BASE_BYTE_OKI1 = 24'h2A0000; BASE_BYTE_OKI2 = 24'h2B0000;
			end
			G_GUNNAILB: begin // maincpu 0x80000, z80 0x20000, fg 0x20000, bg 0x100000 (the 27c160's first half), spr 0x200000 (WORD_SWAP), oki 0x40000
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h0A0000; BASE_BYTE_BGTILE = 24'h0C0000; BASE_BYTE_SPRITES = 24'h1C0000; BASE_BYTE_OKI1 = 24'h3C0000; BASE_BYTE_OKI2 = 24'h400000;
			end
			G_TOMAGIC: begin // maincpu 0x80000, z80 0x20000, fg 0x20000, bg 0x80000, spr 0x200000 (two pairs), oki 0x40000
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_FGTILE = 24'h0A0000; BASE_BYTE_BGTILE = 24'h0C0000; BASE_BYTE_SPRITES = 24'h140000; BASE_BYTE_OKI1 = 24'h340000; BASE_BYTE_OKI2 = 24'h380000;
			end
			G_SSMISSIN: begin // maincpu 0x40000, z80 0x8000, fg 0x20000, bg 0x100000, spr 0x100000, oki 0xA0000 (fixed+4 banks, canonical order)
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h048000; BASE_BYTE_BGTILE = 24'h068000; BASE_BYTE_SPRITES = 24'h168000; BASE_BYTE_OKI1 = 24'h268000; BASE_BYTE_OKI2 = 24'h308000;
			end
			G_TWINACTN, G_TWINACTN_A: begin // maincpu 0x40000, z80 0x10000 (dolmenk's own is the largest; the rest are padded), fg 0x20000, bg 0x80000, spr 0x100000, oki 0xA0000
				BASE_BYTE_NMK004_EXT = 24'h040000; BASE_BYTE_FGTILE = 24'h050000; BASE_BYTE_BGTILE = 24'h070000; BASE_BYTE_SPRITES = 24'h0F0000; BASE_BYTE_OKI1 = 24'h1F0000; BASE_BYTE_OKI2 = 24'h290000;
			end
			default: begin // gunnail
				BASE_BYTE_NMK004_EXT = 24'h080000; BASE_BYTE_PROT = 24'h092000; BASE_BYTE_FGTILE = 24'h094000;
				BASE_BYTE_BGTILE = 24'h0B4000; BASE_BYTE_SPRITES = 24'h1B4000; BASE_BYTE_OKI1 = 24'h3B4000; BASE_BYTE_OKI2 = 24'h434000;
			end
		endcase
	end
	wire [22:0] BASE_WORD_NMK004  = BASE_BYTE_NMK004_EXT[23:1]; // boot at +0x10000 bytes, see nmk004_cache_addr
	wire [22:0] BASE_WORD_FGTILE  = BASE_BYTE_FGTILE[23:1];
	wire [22:0] BASE_WORD_BGTILE  = BASE_BYTE_BGTILE[23:1];
	wire [22:0] BASE_WORD_BG2TILE = BASE_BYTE_BG2TILE[23:1];
	wire [22:0] BASE_WORD_TILEROM = BASE_BYTE_TILEROM[23:1];
	wire [22:0] BASE_WORD_SPRITES = BASE_BYTE_SPRITES[23:1];
	wire [22:0] BASE_WORD_OKI1    = BASE_BYTE_OKI1[23:1];
	wire [22:0] BASE_WORD_OKI2    = BASE_BYTE_OKI2[23:1];
	// Layer A draws bioship's ROM tilemap from bg2tile (gfx3), its VRAM
	// layer (B) from bgtile (gfx1); strahl's bgvram0 (A) is gfx1 and
	// bgvram1 (B) gfx3 — see video_macross2.sv's BG2_LAYER.
	wire [22:0] BASE_WORD_BGTILE_A = g_bioship ? BASE_WORD_BG2TILE : BASE_WORD_BGTILE;
	wire [22:0] BASE_WORD_BGTILE_B = g_strahl  ? BASE_WORD_BG2TILE :
	                                 g_afega_8bpp ? BASE_WORD_BGTILE + ((BASE_BYTE_SPRITES - BASE_BYTE_BGTILE) >> 2) : BASE_WORD_BGTILE; // afega 8bpp: the region's second half
	wire [23:0] cfg_tx_bank_off = BASE_BYTE_BGTILE - BASE_BYTE_FGTILE; // bjtwin: the 8x8 layer's bank-1 ROM, relative to fgtile

	// ------------------------------------------------------------------
	// ROM (maincpu), up to 0x80000 bytes. HW_ROMS=1: rom_cache_n over
	// SDRAM port 0, shared with the ioctl_download writes; the cache only
	// sees ROM addresses (see raphero_core.sv's rom_addr_held).
	// ------------------------------------------------------------------
	wire [15:0] rom_dout;
	wire        rom_ready;
	wire        ioctl_rom_wr = ioctl_download && (ioctl_index == 16'd0);
	// Afega's decryptcode(): the program ROM is stored with address bits
	// 17..13 permuted — MAME un-permutes the image once at init, this core
	// permutes the 68000's address on every fetch instead (the .mra streams
	// the raw files). Table t: the SOURCE bit for each of dest bits 17..13,
	// i.e. RAM[i] = file[src] with src[17:13] = {i[a17], i[a16], i[a15],
	// i[a14], i[a13]} (bitswap<24>'s argument order, nmk16.cpp).
	function automatic [23:0] afega_decrypt(input [23:0] a, input [3:0] t);
		begin
			afega_decrypt = a;
			case (t)
				4'd1:  afega_decrypt[17:13] = {a[16], a[15], a[14], a[17], a[13]}; // redhawk
				4'd2:  afega_decrypt[17:13] = {a[15], a[16], a[17], a[14], a[13]}; // redhawki
				4'd3:  afega_decrypt[17:13] = {a[16], a[17], a[15], a[14], a[13]}; // redhawksa
				4'd4:  afega_decrypt[17:13] = {a[15], a[14], a[16], a[17], a[13]}; // redhawkg
				4'd5:  afega_decrypt[17:13] = {a[16], a[17], a[14], a[15], a[13]}; // grdnstrm (grdnstrmk/v, popspops)
				4'd6:  afega_decrypt[17:13] = {a[13], a[16], a[15], a[14], a[17]}; // grdnstrmg (grdnstrmj)
				4'd7:  afega_decrypt[17:13] = {a[13], a[16], a[14], a[15], a[17]}; // grdnstrmau
				4'd8:  afega_decrypt[17:13] = {a[16], a[17], a[13], a[14], a[15]}; // redfoxwp2a
				4'd9:  afega_decrypt[17:13] = {a[13], a[14], a[15], a[16], a[17]}; // bubl2000 (mangchi, hotbubl/a)
				4'd10: afega_decrypt[17:13] = {a[17], a[13], a[14], a[15], a[16]}; // spec2k
				default: ;
			endcase
		end
	endfunction
	wire [23:0] rom_byte_addr = g_afega ? afega_decrypt(byte_addr, afega_dec) : byte_addr;
	// tdragonb (decode_tdragonb, nmk16.cpp): every program word is
	// bitswapped — decode_word's table {e,c,a,8,7,5,3,1,f,d,b,9,6,4,2,0}
	// gives dest bit (15-i) = src bit table[i]. The .mra streams the raw
	// files; the swap is applied to the word the 68000 reads (rom_dout_dec).
	function automatic [15:0] tdragonb_word(input [15:0] s);
		tdragonb_word = {s[14], s[12], s[10], s[8], s[7], s[5], s[3], s[1], s[15], s[13], s[11], s[9], s[6], s[4], s[2], s[0]};
	endfunction
	wire [15:0] rom_dout_dec = g_tdb_dec ? tdragonb_word(rom_dout) : rom_dout;
	generate
	if (!HW_ROMS) begin : g_rom_sim
		reg [15:0] rom [0:524287]; // 1 MB: firehawk's program; every other board fills the low half or less
		initial if (ROM_FILE != "") $readmemh(ROM_FILE, rom);
		assign rom_dout  = rom[rom_byte_addr[19:1]];
		assign rom_ready = 1'b1;
		assign prot_rom_word = rom[prot_addr[18:1]];
		assign sd0_addr = 24'd0; assign sd0_wrl = 1'b0; assign sd0_wrh = 1'b0;
		assign sd0_din  = 16'd0; assign sd0_req = 1'b0;
		assign ioctl_wait = 1'b0;
	end else begin : g_rom_hw
		wire        cache_busy, cache_valid;
		wire [15:0] cache_dout;
		wire [31:0] cache_dout_pair;
		wire [24:1] cache_sd_addr;
		wire        cache_sd_req;

		sdram_req sd0_inst (
			.clk(clk_sys), .reset(por_rst),
			.addr(ioctl_download ? ioctl_addr[24:1] : cache_sd_addr),
			.we(ioctl_rom_wr), .wrl(ioctl_rom_wr & ~ioctl_addr[0]), .wrh(ioctl_rom_wr & ioctl_addr[0]),
			.din({ioctl_dout, ioctl_dout}),
			.req(ioctl_download ? (ioctl_rom_wr & ioctl_wr) : cache_sd_req),
			.busy(cache_busy), .valid(cache_valid), .dout(cache_dout), .dout_pair(cache_dout_pair),
			.sdram_addr(sd0_addr), .sdram_wrl(sd0_wrl), .sdram_wrh(sd0_wrh), .sdram_din(sd0_din),
			.sdram_dout(sd0_dout), .sdram_dout_pair(sd0_dout_pair), .sdram_req(sd0_req), .sdram_ack(sd0_ack),
			.dbg_we_r_o(), .dbg_addr_r_o()
		);
		assign ioctl_wait = ioctl_download & cache_busy;
		assign prot_rom_word = {prot_rom_din, prot_rom_din}; // byte cache: the wanted byte at both positions

		reg [19:1] rom_addr_held;
		always @(posedge clk_sys) if (sel_rom) rom_addr_held <= rom_byte_addr[19:1];
		wire [19:1] rom_cache_addr = sel_rom ? rom_byte_addr[19:1] : rom_addr_held;
		// 16 pairs + next-pair prefetch instead of rom_cache1's single
		// pair: see rtl/rom_cache_n.sv (68000 slowdown vs MAME). LAST_PAIR
		// covers firehawk's 1 MB; the smaller programs prefetch past their
		// end into the next region, harmlessly.
		rom_cache_n #(.LINES(16), .PREFETCH(1), .LAST_PAIR(22'h03FFFF)) rom_cache_inst (
			.clk(clk_sys), .reset(reset | ioctl_download),
			.addr(rom_cache_addr), .data(rom_dout), .ready(rom_ready),
			.sd_addr(cache_sd_addr), .sd_req(cache_sd_req),
			.sd_busy(cache_busy), .sd_valid(cache_valid), .sd_dout(cache_dout), .sd_dout_pair(cache_dout_pair)
		);
`ifdef VERILATOR
		reg [15:0] golden_rom [0:524287];
		initial if (ROM_FILE != "") $readmemh(ROM_FILE, golden_rom);
		reg [31:0] rom_words_checked = 32'd0, rom_words_wrong = 32'd0;
		reg        dtackn_d = 1'b1;
		always @(posedge clk_sys) begin
			dtackn_d <= DTACKn;
			if (ROM_FILE != "" && dtackn_d && !DTACKn && sel_rom && cpu_read) begin
				rom_words_checked <= rom_words_checked + 32'd1;
				if (rom_dout != golden_rom[rom_byte_addr[19:1]]) begin
					rom_words_wrong <= rom_words_wrong + 32'd1;
					if (rom_words_wrong < 32'd10)
						$display("[%0t] ROM wrong word: addr=%06x got=%04x golden=%04x", $time, byte_addr, rom_dout, golden_rom[rom_byte_addr[19:1]]);
				end
			end
		end
		final $display("ROM golden-word audit: %0d words checked, %0d wrong", rom_words_checked, rom_words_wrong);
`endif
	end
	endgenerate

	// ------------------------------------------------------------------
	// Protection-MCU shared-bus arbitration onto the RAM ports (HW_ROMS=1).
	// Each on-chip RAM has one CPU-side port (read + write, registered
	// read for block-RAM inference) and one video-side port. The
	// protection MCU steals the CPU-side port for a cycle whenever the
	// 68000 is not mid-cycle on that RAM; the 68000's own combinational
	// ready flag (registered address == its address AND the last read was
	// its own) then holds DTACK for the one clock it lost. The MCU's cen
	// is withheld until its read has been served (prot_rd_ready) or its
	// write performed once (prot_wr_done).
	// ------------------------------------------------------------------
	wire prot_acc = prot_rd | prot_wr;
	reg  prot_wr_done;
	wire prot_reg_w = prot_wr & (HW_ROMS ? ~prot_wr_done : prot_cen); // an MCU register/scroll write this clock (once per bus cycle)
	wire mainram_prot_grant, palette_prot_grant, bgvram_prot_grant, txvram_prot_grant; // 1 = the MCU owns that RAM's CPU-side port this clock
	wire [15:0] prot_rom_word;

	// ------------------------------------------------------------------
	// Main work RAM (32768 x 16, plain — no address swap on these boards)
	// ------------------------------------------------------------------
	// Two 8-bit lane arrays with the shared 68000/MCU port coded as a
	// true-dual-port read/write port (its read register takes the byte
	// being written, otherwise the array): Quartus 17 then infers ONE
	// M10K set in BIDIR_DUAL_PORT mode (port A here, port B the video
	// read) instead of a simple-dual-port set plus a second full copy
	// for the video read, which the old-data read-during-write of a
	// 16-bit array with lane writes forced on every dual-read RAM (NMK-10;
	// raphero_core.sv has the isolated synthesis test's story).
	// mainram_strange (macross_map & co.): a 68000 byte write stores the
	// byte in BOTH lanes (mainram_strange_w — the 68000 replicates the
	// byte on both halves of its data bus, and this board's RAM takes
	// both), so UDS/LDS are ignored there.
	reg [7:0] mainram_hi [0:32767];
	reg [7:0] mainram_lo [0:32767];
	// tharrier's MCU-read simulation returns mainram word 0x9064 (see the
	// MCU block): during that I/O read the RAM port is free, so point it there.
	wire [14:0] mainram_addr_cpu = (g_tharrier & sel_in1) ? 15'h4832 : byte_addr[15:1];
	// Hiscore view of the same mapping (see the hs_* ports).
	wire [15:0] hs_byte = hs_addr[15:0];
	wire [14:0] mainram_addr_hs = hs_byte[15:1];
	wire [14:0] mainram_addr_use = hs_access ? mainram_addr_hs : mainram_addr_cpu;
	wire        ss_mr_w = ss_w & ss_sel_mainram;
	wire        mr_uds = ~UDSn | mainram_strange;
	wire        mr_lds = ~LDSn | mainram_strange;
	reg  [15:0] mainram_dout;
	wire [15:0] hs_dout_word;
	// NMK-24: the CPU must NOT read the shared port register live. The 68000
	// samples DTACK and latches data on separate enPhi2 edges, and `pause` can
	// freeze it between the two -- exactly when hiscore repoints the port at
	// its own address. The CPU would then latch the hiscore location's word
	// and execute garbage. Same class as the rom_cache1 DTACK-to-latch race
	// (docs/known-issues.md, the raphero 14 MHz bug): once the port has served
	// the CPU's address, hold BOTH the data and the ready until its bus cycle
	// ends, so nothing that happens to the port afterwards can corrupt it.
	wire        mainram_ready_raw;
	reg  [15:0] mainram_dout_lat;
	reg         mainram_ready_lat;
	always @(posedge clk_sys) begin
		if (ASn) mainram_ready_lat <= 1'b0;            // bus cycle ended
		else if (mainram_ready_raw && !mainram_ready_lat) begin
			mainram_dout_lat  <= mainram_dout;
			mainram_ready_lat <= 1'b1;
		end
	end
	// HW_ROMS=0 has no arbitration -- ready is constant 1 and mainram_dout is
	// combinational from the CPU address, so the latch must not engage there
	// or every reference sim would read a stale word.
	wire        mainram_lat_en  = (HW_ROMS != 0) && mainram_ready_lat;
	wire [15:0] mainram_dout_cpu = mainram_lat_en ? mainram_dout_lat : mainram_dout;
	wire        mainram_ready    = mainram_ready_raw | mainram_lat_en;
	wire        prot_mainram_ready;
	wire [15:0] prot_mainram_dout;
	generate
	if (!HW_ROMS) begin : g_mainram_sim
		wire [14:0] mr_a_sim = ss_active ? ss_addr[14:0] : mainram_addr_cpu;
		always @(posedge clk_sys) begin
			if (ss_active) begin
				if (ss_mr_w) begin mainram_hi[mr_a_sim] <= ss_wdata[15:8]; mainram_lo[mr_a_sim] <= ss_wdata[7:0]; end
			end else if (prot_wr & prot_sel_mainram & prot_cen) begin
				if (~prot_addr[0]) mainram_hi[prot_addr[15:1]] <= prot_wdata;
				else                mainram_lo[prot_addr[15:1]] <= prot_wdata;
			end else if (sel_mainram & cpu_write & ~sprite_dma_busy) begin
				if (mr_uds) mainram_hi[mainram_addr_cpu] <= oEdb[15:8];
				if (mr_lds) mainram_lo[mainram_addr_cpu] <= oEdb[7:0];
			end
		end
		always @(*) mainram_dout = {mainram_hi[mr_a_sim], mainram_lo[mr_a_sim]};
		assign mainram_ready_raw  = 1'b1;
		assign prot_mainram_dout  = {mainram_hi[prot_addr[15:1]], mainram_lo[prot_addr[15:1]]};
		assign prot_mainram_ready = 1'b1;
		assign mainram_prot_grant = 1'b1;
		assign dbg_hs_prot_drop   = 32'd0;   // no arbitration in the sim-RAM build
		assign hs_dout_word       = mainram_dout;
	end else begin : g_mainram_hw
		// NMK-24 arbitration. hiscore is now the LOWEST-priority master, not
		// an overriding one. It used to force port_addr to its own address
		// whenever hs_access was high, so any other master reading main RAM
		// that cycle got the hiscore location's data instead of its own.
		// Measured in sim/rtl/gunnail_hs by isolating the two things hiscore
		// does to a running machine (hachamf, distinct 68000 PCs in the final
		// quarter / rendered pixels): pausing the CPU is harmless (380 PCs,
		// 57344 px, vs a 367/57344 control), taking the port is fatal
		// (2 PCs, 1000 px, protection-MCU bus accesses 22885 -> 622). The CPU
		// is normally paused during hiscore access, which masked most of its
		// own exposure, which is why this presented as an MCU problem.
		//
		// So: CPU wins, then the MCU, and hiscore is served only on cycles
		// nobody else wants the port. hiscore.v has no wait-state input, so it
		// cannot simply be stalled -- instead its write is latched and retired
		// on the first free cycle, and its read data is captured with the
		// address it belongs to. Its CHECK_HOLD/WRITE_HOLD/ACCESS_PAUSEPAD
		// slack absorbs the latency, and a missed compare is safe: the module
		// just cancels and retries after CHECK_WAIT.
		// ~pause is REQUIRED, not an optimisation. A paused 68000 freezes
		// mid-bus-cycle with ASn still low, so without it cpu_wants stays high
		// for the WHOLE pause -- and the pause exists precisely so hiscore can
		// use the port. hs_serve below would then never assert, hiscore would
		// never get its read, its compare would never match, and it would
		// retry forever: an endless CHECK_WAIT loop stop-starting the CPU
		// ~100,000 times a second. Seen directly on hardware with the NMK-24
		// debug overlay (hiscore.v's FSM cycling SM_TIMER <-> SM_INIT_RESTORE
		// for 48 s with pause_cpu low and the game frozen).
		wire        cpu_wants  = sel_mainram & ~ASn & ~sprite_dma_busy & ~pause;
		wire        prot_wants = prot_acc & prot_sel_mainram & ~sprite_dma_busy;
		// Same reasoning for the MCU: a frozen CPU must not hold it off either.
		wire        grant      = prot_wants & ~cpu_wants & ~ss_active;
		// Pending hiscore write, latched from its ram_write pulse.
		reg         hs_pend;
		reg  [14:0] hs_pend_addr;
		reg         hs_pend_lane;   // 1 = low byte (odd address)
		reg   [7:0] hs_pend_data;
		wire        hs_serve   = hs_access & ~cpu_wants & ~prot_wants & ~ss_active;
		wire        hs_w       = hs_serve & hs_pend;
		wire [14:0] port_addr  = ss_active ? ss_addr[14:0] :
		                         grant ? prot_addr[15:1] :
		                         hs_serve ? (hs_pend ? hs_pend_addr : mainram_addr_hs) :
		                         mainram_addr_cpu;
		reg  [14:0] port_addr_r;
		reg         port_src_r;    // this cycle's read belonged to the MCU
		reg         port_hs_r;     // ...or to hiscore
		wire        prot_w = grant & prot_wr & ~prot_wr_done;
		// hs_serve is false whenever the CPU or MCU want the port, so these
		// three write sources are mutually exclusive by construction.
		wire        we_hi = ss_mr_w | (~ss_active & ((hs_w & ~hs_pend_lane)
		                  | (prot_w & ~prot_addr[0])
		                  | (~grant & ~hs_serve & sel_mainram & cpu_write & mr_uds & ~sprite_dma_busy)));
		wire        we_lo = ss_mr_w | (~ss_active & ((hs_w &  hs_pend_lane)
		                  | (prot_w &  prot_addr[0])
		                  | (~grant & ~hs_serve & sel_mainram & cpu_write & mr_lds & ~sprite_dma_busy)));
		wire [7:0]  wd_hi = ss_active ? ss_wdata[15:8] : hs_w ? hs_pend_data : prot_w ? prot_wdata : oEdb[15:8];
		wire [7:0]  wd_lo = ss_active ? ss_wdata[7:0]  : hs_w ? hs_pend_data : prot_w ? prot_wdata : oEdb[7:0];
		always @(posedge clk_sys) begin
			if (we_hi) begin mainram_hi[port_addr] <= wd_hi; mainram_dout[15:8] <= wd_hi; end
			else       mainram_dout[15:8] <= mainram_hi[port_addr];
			if (we_lo) begin mainram_lo[port_addr] <= wd_lo; mainram_dout[7:0]  <= wd_lo; end
			else       mainram_dout[7:0]  <= mainram_lo[port_addr];
			port_addr_r  <= port_addr;
			port_src_r   <= grant;
			port_hs_r    <= hs_serve & ~hs_pend;   // a read cycle for hiscore

			if (reset) hs_pend <= 1'b0;
			else if (hs_access & hs_write) begin   // accept (or refresh) the write
				hs_pend      <= 1'b1;
				hs_pend_addr <= mainram_addr_hs;
				hs_pend_lane <= hs_addr[0];
				hs_pend_data <= hs_din;
			end else if (hs_w) hs_pend <= 1'b0;    // retired this cycle
		end
		// Hiscore's own read data, captured only on cycles the port actually
		// served it -- so it can never be handed another master's word, which
		// is what the old code did (hs_dout came straight off the shared port
		// register). Initialised because hiscore.v samples it before the first
		// service cycle. If service is late the module simply sees the
		// previous word, its compare fails, and it retries after CHECK_WAIT:
		// a missed compare is safe, and it holds its address across
		// CHECK_HOLD so a one-cycle wait for the MCU is absorbed.
		reg [15:0] hs_word = 16'd0;
		always @(posedge clk_sys) begin
			if (port_hs_r) hs_word <= mainram_dout;
		end
		assign mainram_ready_raw  = ~port_src_r & ~port_hs_r & (port_addr_r == mainram_addr_cpu);
		assign prot_mainram_dout  = mainram_dout;
		assign prot_mainram_ready = port_src_r & (port_addr_r == prot_addr[15:1]);
		assign mainram_prot_grant = grant;

		// NMK-24 probe: this cycle the MCU's write is acknowledged (grant
		// feeds prot_wr_granted_now, which sets prot_wr_done and releases
		// prot_stall) yet we_hi/we_lo dropped it because hs_access owns the
		// port. Every count is one main-RAM byte the MCU believes it wrote.
		reg [31:0] hs_prot_drop = 32'd0;
		always @(posedge clk_sys) begin
			if (reset) hs_prot_drop <= 32'd0;
			else if (hs_serve & grant & prot_wr & ~prot_wr_done)
				hs_prot_drop <= hs_prot_drop + 32'd1;
		end
		assign dbg_hs_prot_drop = hs_prot_drop;
		// The port's word on the cycle after it served hiscore, hs_word after.
		// hiscore.v samples a read one cycle after the address goes out
		// (SM_COMPAREREAD/DONE: the dump), as tdragon2/raphero's port gives
		// it; hs_word alone came a cycle later, so every saved even byte but
		// an entry's first was the one two addresses before (issue #8).
		assign hs_dout_word     = port_hs_r ? mainram_dout : hs_word;
	end
	endgenerate
	// 68000 big-endian: even address = high byte. In the HW build this is the
	// address-tagged capture (NMK-24), never the live shared port register.
	assign hs_dout = hs_addr[0] ? hs_dout_word[7:0] : hs_dout_word[15:8];

	// ------------------------------------------------------------------
	// Palette RAM (1024 x 16)
	// ------------------------------------------------------------------
	reg [15:0] palette [0:1023];
	wire [9:0] palette_addr = byte_addr[10:1];
	wire       ss_pal_w = ss_w & ss_sel_palette;
	reg  [15:0] palette_dout;
	wire        palette_ready;
	wire        prot_palette_ready;
	wire [15:0] prot_palette_dout;
	generate
	if (!HW_ROMS) begin : g_palette_sim
		wire [9:0] pal_a_sim = ss_active ? ss_addr[9:0] : palette_addr;
		always @(posedge clk_sys) begin
			if (ss_active) begin
				if (ss_pal_w) palette[pal_a_sim] <= ss_wdata;
			end else if (prot_wr & prot_sel_palette & prot_cen) begin
				if (~prot_addr[0]) palette[prot_addr[10:1]][15:8] <= prot_wdata;
				else                palette[prot_addr[10:1]][7:0]  <= prot_wdata;
			end else if (sel_palette & cpu_write) begin
				if (~UDSn) palette[palette_addr][15:8] <= oEdb[15:8];
				if (~LDSn) palette[palette_addr][7:0]  <= oEdb[7:0];
			end
		end
		always @(*) palette_dout = palette[pal_a_sim];
		assign palette_ready      = 1'b1;
		assign prot_palette_dout  = palette[prot_addr[10:1]];
		assign prot_palette_ready = 1'b1;
		assign palette_prot_grant = 1'b1;
	end else begin : g_palette_hw
		wire       grant = prot_acc & prot_sel_palette & ~(sel_palette & ~ASn) & ~ss_active;
		wire [9:0] port_addr = ss_active ? ss_addr[9:0] : grant ? prot_addr[10:1] : palette_addr;
		reg  [9:0] port_addr_r;
		reg        port_src_r;
		wire       prot_w = grant & prot_wr & ~prot_wr_done;
		always @(posedge clk_sys) begin
			if (ss_pal_w | (~ss_active & ((prot_w & ~prot_addr[0]) | (~grant & sel_palette & cpu_write & ~UDSn)))) palette[port_addr][15:8] <= ss_active ? ss_wdata[15:8] : prot_w ? prot_wdata : oEdb[15:8];
			if (ss_pal_w | (~ss_active & ((prot_w &  prot_addr[0]) | (~grant & sel_palette & cpu_write & ~LDSn)))) palette[port_addr][7:0]  <= ss_active ? ss_wdata[7:0]  : prot_w ? prot_wdata : oEdb[7:0];
			palette_dout <= palette[port_addr];
			port_addr_r  <= port_addr;
			port_src_r   <= grant;
		end
		assign palette_ready      = ~port_src_r & (port_addr_r == palette_addr);
		assign prot_palette_dout  = palette_dout;
		assign prot_palette_ready = port_src_r & (port_addr_r == prot_addr[10:1]);
		assign palette_prot_grant = grant;
	end
	endgenerate

	// ------------------------------------------------------------------
	// BG tilemap VRAM (8192 x 16) — bgvideoram0 (bioship: bgvideoram1,
	// its VRAM layer; the video-side mux below routes it to layer B there)
	// ------------------------------------------------------------------
	// Lane arrays + true-dual-port shared port, as mainram above (NMK-10).
	reg [7:0] bgvram_hi [0:8191];
	reg [7:0] bgvram_lo [0:8191];

	// MAME video-state injection (see the STATE_* parameters). Word files;
	// split into this core's own byte lanes. Inert when the file is "".
`ifdef SIMULATION
	reg [15:0] st_bg [0:8191];
	reg [15:0] st_tx [0:2047];
	reg [15:0] st_sp [0:2047];
	integer st_i;
	initial begin
		if (STATE_BGVRAM_FILE != "") begin
			$readmemh(STATE_BGVRAM_FILE, st_bg);
			for (st_i = 0; st_i < 8192; st_i = st_i + 1) begin
				bgvram_hi[st_i] = st_bg[st_i][15:8];
				bgvram_lo[st_i] = st_bg[st_i][7:0];
			end
		end
		if (STATE_TXVRAM_FILE != "") begin
			$readmemh(STATE_TXVRAM_FILE, st_tx);
			for (st_i = 0; st_i < 2048; st_i = st_i + 1) begin
				txvram_hi[st_i] = st_tx[st_i][15:8];
				txvram_lo[st_i] = st_tx[st_i][7:0];
			end
		end
		if (STATE_PALETTE_FILE != "") $readmemh(STATE_PALETTE_FILE, palette);
		if (STATE_SPRITERAM_FILE != "") begin
			$readmemh(STATE_SPRITERAM_FILE, st_sp);
			for (st_i = 0; st_i < 2048; st_i = st_i + 1) begin
				mainram_hi[15'h4000 + st_i] = st_sp[st_i][15:8];
				mainram_lo[15'h4000 + st_i] = st_sp[st_i][7:0];
			end
		end
	end
`endif
	wire [12:0] bgvram_addr = byte_addr[13:1];
	wire        ss_bg_w = ss_w & ss_sel_bgvram;
	reg  [15:0] bgvram_dout;
	wire        bgvram_ready;
	wire        prot_bgvram_ready;
	wire [15:0] prot_bgvram_dout;
	generate
	if (!HW_ROMS) begin : g_bgvram_sim
		wire [12:0] bg_a_sim = ss_active ? ss_addr[12:0] : bgvram_addr;
		always @(posedge clk_sys) begin
			if (ss_active) begin
				if (ss_bg_w) begin bgvram_hi[bg_a_sim] <= ss_wdata[15:8]; bgvram_lo[bg_a_sim] <= ss_wdata[7:0]; end
			end else if (prot_wr & prot_sel_bgvram & prot_cen) begin
				if (~prot_addr[0]) bgvram_hi[prot_addr[13:1]] <= prot_wdata;
				else                bgvram_lo[prot_addr[13:1]] <= prot_wdata;
			end else if (sel_bgvram & cpu_write) begin
				if (~UDSn) bgvram_hi[bgvram_addr] <= oEdb[15:8];
				if (~LDSn) bgvram_lo[bgvram_addr] <= oEdb[7:0];
			end
		end
		always @(*) bgvram_dout = {bgvram_hi[bg_a_sim], bgvram_lo[bg_a_sim]};
		assign bgvram_ready      = 1'b1;
		assign prot_bgvram_dout  = {bgvram_hi[prot_addr[13:1]], bgvram_lo[prot_addr[13:1]]};
		assign prot_bgvram_ready = 1'b1;
		assign bgvram_prot_grant = 1'b1;
	end else begin : g_bgvram_hw
		wire        grant = prot_acc & prot_sel_bgvram & ~(sel_bgvram & ~ASn) & ~ss_active;
		wire [12:0] port_addr = ss_active ? ss_addr[12:0] : grant ? prot_addr[13:1] : bgvram_addr;
		reg  [12:0] port_addr_r;
		reg         port_src_r;
		wire        prot_w = grant & prot_wr & ~prot_wr_done;
		wire        we_hi = ss_bg_w | (~ss_active & ((prot_w & ~prot_addr[0]) | (~grant & sel_bgvram & cpu_write & ~UDSn)));
		wire        we_lo = ss_bg_w | (~ss_active & ((prot_w &  prot_addr[0]) | (~grant & sel_bgvram & cpu_write & ~LDSn)));
		wire [7:0]  wd_hi = ss_active ? ss_wdata[15:8] : prot_w ? prot_wdata : oEdb[15:8];
		wire [7:0]  wd_lo = ss_active ? ss_wdata[7:0]  : prot_w ? prot_wdata : oEdb[7:0];
		always @(posedge clk_sys) begin
			if (we_hi) begin bgvram_hi[port_addr] <= wd_hi; bgvram_dout[15:8] <= wd_hi; end
			else       bgvram_dout[15:8] <= bgvram_hi[port_addr];
			if (we_lo) begin bgvram_lo[port_addr] <= wd_lo; bgvram_dout[7:0]  <= wd_lo; end
			else       bgvram_dout[7:0]  <= bgvram_lo[port_addr];
			port_addr_r <= port_addr;
			port_src_r  <= grant;
		end
		assign bgvram_ready      = ~port_src_r & (port_addr_r == bgvram_addr);
		assign prot_bgvram_dout  = bgvram_dout;
		assign prot_bgvram_ready = port_src_r & (port_addr_r == prot_addr[13:1]);
		assign bgvram_prot_grant = grant;
	end
	endgenerate

	// ------------------------------------------------------------------
	// Second BG VRAM (8192 x 16, 2026-09-11): strahl's bgvideoram1
	// (0x094000, layer B), vandyke's unknown RAM at 0x094000 (plain
	// read/write, never drawn), and bioship's ROM tilemap page — filled
	// by the DMA engine below from the "tilerom" region (8 x 8192 words,
	// bioship_bank_w selects the page) and drawn as layer A. No
	// protection-MCU port (none of these boards has an MCU).
	// ------------------------------------------------------------------
	reg [7:0] bgvram2_hi [0:8191];
	reg [7:0] bgvram2_lo [0:8191];
	wire [12:0] bgvram2_addr_cpu = byte_addr[13:1];
	wire        ss_bg2_w = ss_w & ss_sel_bgvram2;
	reg  [15:0] bgvram2_dout;
	wire        bgvram2_ready;
	wire        dma_active;   // the tilemap DMA owns the CPU-side port
	wire        dma_we;
	wire [12:0] dma_addr;
	wire [15:0] dma_wdata;
	generate
	if (!HW_ROMS) begin : g_bgvram2_sim
		wire [12:0] bg2_a_sim = ss_active ? ss_addr[12:0] : bgvram2_addr_cpu;
		always @(posedge clk_sys) begin
			if (ss_active) begin
				if (ss_bg2_w) begin bgvram2_hi[bg2_a_sim] <= ss_wdata[15:8]; bgvram2_lo[bg2_a_sim] <= ss_wdata[7:0]; end
			end else if (dma_we) begin
				bgvram2_hi[dma_addr] <= dma_wdata[15:8];
				bgvram2_lo[dma_addr] <= dma_wdata[7:0];
			end else if (sel_bgvram2 & cpu_write) begin
				if (~UDSn) bgvram2_hi[bgvram2_addr_cpu] <= oEdb[15:8];
				if (~LDSn) bgvram2_lo[bgvram2_addr_cpu] <= oEdb[7:0];
			end
		end
		always @(*) bgvram2_dout = {bgvram2_hi[bg2_a_sim], bgvram2_lo[bg2_a_sim]};
		assign bgvram2_ready = 1'b1;
	end else begin : g_bgvram2_hw
		wire [12:0] port_addr = ss_active ? ss_addr[12:0] : dma_active ? dma_addr : bgvram2_addr_cpu;
		reg  [12:0] port_addr_r;
		reg         port_src_r;
		wire        we_hi = ss_bg2_w | (~ss_active & (dma_we | (~dma_active & sel_bgvram2 & cpu_write & ~UDSn)));
		wire        we_lo = ss_bg2_w | (~ss_active & (dma_we | (~dma_active & sel_bgvram2 & cpu_write & ~LDSn)));
		wire [7:0]  wd_hi = ss_active ? ss_wdata[15:8] : dma_active ? dma_wdata[15:8] : oEdb[15:8];
		wire [7:0]  wd_lo = ss_active ? ss_wdata[7:0]  : dma_active ? dma_wdata[7:0]  : oEdb[7:0];
		always @(posedge clk_sys) begin
			if (we_hi) begin bgvram2_hi[port_addr] <= wd_hi; bgvram2_dout[15:8] <= wd_hi; end
			else       bgvram2_dout[15:8] <= bgvram2_hi[port_addr];
			if (we_lo) begin bgvram2_lo[port_addr] <= wd_lo; bgvram2_dout[7:0]  <= wd_lo; end
			else       bgvram2_dout[7:0]  <= bgvram2_lo[port_addr];
			port_addr_r <= port_addr;
			port_src_r  <= dma_active;
		end
		assign bgvram2_ready = ~port_src_r & (port_addr_r == bgvram2_addr_cpu);
	end
	endgenerate

	// ------------------------------------------------------------------
	// TX tilemap VRAM (2048 x 16; the lowres boards use the first 1024)
	// ------------------------------------------------------------------
	// Lane arrays + true-dual-port shared port, as mainram above (NMK-10).
	reg [7:0] txvram_hi [0:2047];
	reg [7:0] txvram_lo [0:2047];
	// ssmissin_map's TX is 0x0D0000-0x0D07FF .mirror(0x1800): only 1024
	// words, with address bits 12 and 11 DON'T-CARE. Bit 12 falls out of
	// this 11-bit index already, but bit 11 must be masked or a mirrored
	// write lands at word 1024+ instead of aliasing into 0-1023. ssmissin
	// itself never uses the mirror, but airattck/airattcka (the same map and
	// game id) write through it EXCLUSIVELY -- 4096 of 4096 writes measured
	// in MAME -- so without this their TX layer is entirely lost.
	// Every other board here maps 0x800 of TX with no mirror (bit 11 never
	// set), and tomagic maps a real 0x1000 with bit 12 as its mirror, so the
	// unmasked index stays correct for them.
	wire [10:0] txvram_addr = g_ssmissin ? {1'b0, byte_addr[10:1]} : byte_addr[11:1];
	wire        ss_tx_w = ss_w & ss_sel_txvram;
	reg  [15:0] txvram_dout;
	wire        txvram_ready;
	wire        prot_txvram_ready;
	wire [15:0] prot_txvram_dout;
	generate
	if (!HW_ROMS) begin : g_txvram_sim
		wire [10:0] tx_a_sim = ss_active ? ss_addr[10:0] : txvram_addr;
		always @(posedge clk_sys) begin
			if (ss_active) begin
				if (ss_tx_w) begin txvram_hi[tx_a_sim] <= ss_wdata[15:8]; txvram_lo[tx_a_sim] <= ss_wdata[7:0]; end
			end else if (prot_wr & prot_sel_txvram & prot_cen) begin
				if (~prot_addr[0]) txvram_hi[prot_addr[11:1]] <= prot_wdata;
				else                txvram_lo[prot_addr[11:1]] <= prot_wdata;
			end else if (sel_txvram & cpu_write) begin
				if (~UDSn) txvram_hi[txvram_addr] <= oEdb[15:8];
				if (~LDSn) txvram_lo[txvram_addr] <= oEdb[7:0];
			end
		end
		always @(*) txvram_dout = {txvram_hi[tx_a_sim], txvram_lo[tx_a_sim]};
		assign txvram_ready      = 1'b1;
		assign prot_txvram_dout  = {txvram_hi[prot_addr[11:1]], txvram_lo[prot_addr[11:1]]};
		assign prot_txvram_ready = 1'b1;
		assign txvram_prot_grant = 1'b1;
	end else begin : g_txvram_hw
		wire        grant = prot_acc & prot_sel_txvram & ~(sel_txvram & ~ASn) & ~ss_active;
		wire [10:0] port_addr = ss_active ? ss_addr[10:0] : grant ? prot_addr[11:1] : txvram_addr;
		reg  [10:0] port_addr_r;
		reg         port_src_r;
		wire        prot_w = grant & prot_wr & ~prot_wr_done;
		wire        we_hi = ss_tx_w | (~ss_active & ((prot_w & ~prot_addr[0]) | (~grant & sel_txvram & cpu_write & ~UDSn)));
		wire        we_lo = ss_tx_w | (~ss_active & ((prot_w &  prot_addr[0]) | (~grant & sel_txvram & cpu_write & ~LDSn)));
		wire [7:0]  wd_hi = ss_active ? ss_wdata[15:8] : prot_w ? prot_wdata : oEdb[15:8];
		wire [7:0]  wd_lo = ss_active ? ss_wdata[7:0]  : prot_w ? prot_wdata : oEdb[7:0];
		always @(posedge clk_sys) begin
			if (we_hi) begin txvram_hi[port_addr] <= wd_hi; txvram_dout[15:8] <= wd_hi; end
			else       txvram_dout[15:8] <= txvram_hi[port_addr];
			if (we_lo) begin txvram_lo[port_addr] <= wd_lo; txvram_dout[7:0]  <= wd_lo; end
			else       txvram_dout[7:0]  <= txvram_lo[port_addr];
			port_addr_r <= port_addr;
			port_src_r  <= grant;
		end
		assign txvram_ready      = ~port_src_r & (port_addr_r == txvram_addr);
		assign prot_txvram_dout  = txvram_dout;
		assign prot_txvram_ready = port_src_r & (port_addr_r == prot_addr[11:1]);
		assign txvram_prot_grant = grant;
	end
	endgenerate

	// ------------------------------------------------------------------
	// gunnail_scrollram / gunnail_scrollramy (256 x 16 each, write-only
	// for the 68000 — reads fall through to the unmapped 0xFFFF). One
	// 512 x 16 array: [0:255] X table, [256:511] Y table. Word 0 of each
	// is mirrored in a register for the video's scrollram_0/scrollramy_0
	// taps; the rows are read through the video port (registered, two
	// rows on alternate cycles). gunnail only.
	// ------------------------------------------------------------------
	reg [15:0] scrollmem [0:511];
	wire       sel_scrollmem      = sel_scrollram | sel_scrollramy;
	wire       prot_sel_scrollmem = prot_sel_scrollram | prot_sel_scrollramy;
	wire [8:0] scroll_addr_cpu  = {sel_scrollramy, byte_addr[8:1]};
	wire [8:0] scroll_addr_prot = {prot_sel_scrollramy, prot_addr[8:1]};
	reg [15:0] scrollram0_reg, scrollramy0_reg;
	wire [7:0]  vid_scroll_row_addr;
	wire [15:0] vid_scrollram_row, vid_scrollramy_row;
	// Write port: the protection MCU's byte write wins the cycle (it is
	// also the rarer one); the 68000 write is byte-enabled.
	wire        ss_scr_w      = ss_w & ss_sel_scroll;
	wire        scroll_prot_w = prot_wr & prot_sel_scrollmem & (HW_ROMS ? ~prot_wr_done : prot_cen) & ~ss_active;
	wire [8:0]  scroll_waddr  = ss_active ? ss_addr[8:0] : scroll_prot_w ? scroll_addr_prot : scroll_addr_cpu;
	wire        scroll_cpu_w  = sel_scrollmem & cpu_write & ~scroll_prot_w & ~ss_active;
	wire        scroll_w_hi   = ss_scr_w | (scroll_prot_w & ~prot_addr[0]) | (scroll_cpu_w & ~UDSn);
	wire        scroll_w_lo   = ss_scr_w | (scroll_prot_w &  prot_addr[0]) | (scroll_cpu_w & ~LDSn);
	wire [7:0]  scroll_w_hi_d = ss_active ? ss_wdata[15:8] : scroll_prot_w ? prot_wdata : oEdb[15:8];
	wire [7:0]  scroll_w_lo_d = ss_active ? ss_wdata[7:0]  : scroll_prot_w ? prot_wdata : oEdb[7:0];
	reg  [15:0] ss_scroll_q;   // the engine's own registered read port
	always @(posedge clk_sys) ss_scroll_q <= scrollmem[ss_addr[8:0]];
	always @(posedge clk_sys) begin
		if (reset) begin
			scrollram0_reg  <= 16'h0000;
			scrollramy0_reg <= 16'h0000;
		end else begin
			if (scroll_waddr == 9'd0) begin
				if (scroll_w_hi) scrollram0_reg[15:8] <= scroll_w_hi_d;
				if (scroll_w_lo) scrollram0_reg[7:0]  <= scroll_w_lo_d;
			end
			if (scroll_waddr == 9'd256) begin
				if (scroll_w_hi) scrollramy0_reg[15:8] <= scroll_w_hi_d;
				if (scroll_w_lo) scrollramy0_reg[7:0]  <= scroll_w_lo_d;
			end
		end
	end
	generate
	if (!HW_ROMS) begin : g_scrollmem_sim
		always @(posedge clk_sys) begin
			if (scroll_w_hi) scrollmem[scroll_waddr][15:8] <= scroll_w_hi_d;
			if (scroll_w_lo) scrollmem[scroll_waddr][7:0]  <= scroll_w_lo_d;
		end
		assign vid_scrollram_row  = scrollmem[{1'b0, vid_scroll_row_addr}];
		assign vid_scrollramy_row = scrollmem[{1'b1, vid_scroll_row_addr}];
	end else begin : g_scrollmem_hw
		reg        vid_scroll_phase = 1'b0, vid_scroll_phase_d;
		reg [15:0] vid_scroll_q, vid_scrollram_row_r, vid_scrollramy_row_r;
		always @(posedge clk_sys) begin
			if (scroll_w_hi) scrollmem[scroll_waddr][15:8] <= scroll_w_hi_d;
			if (scroll_w_lo) scrollmem[scroll_waddr][7:0]  <= scroll_w_lo_d;
			vid_scroll_phase   <= ~vid_scroll_phase;
			vid_scroll_phase_d <= vid_scroll_phase;
			vid_scroll_q       <= scrollmem[{vid_scroll_phase, vid_scroll_row_addr}];
			if (vid_scroll_phase_d) vid_scrollramy_row_r <= vid_scroll_q;
			else                    vid_scrollram_row_r  <= vid_scroll_q;
		end
		assign vid_scrollram_row  = vid_scrollram_row_r;
		assign vid_scrollramy_row = vid_scrollramy_row_r;
	end
	endgenerate

	// ------------------------------------------------------------------
	// manybloc's scroll RAM (manybloc_map 0x09C000-0x09CFFF, 2048 x 16).
	// MAME keeps the whole 4 KB as plain .ram() and re-derives the BG
	// scroll from two fixed words of it on EVERY write to the region
	// (manybloc_scroll_w): 0x82/2 = word 0x41 is scrollx, 0xc2/2 = word
	// 0x61 is scrolly. Nothing else in the region is read by the video.
	//
	// NMK-10: this array MUST be read synchronously. An earlier draft read
	// it combinationally in three places (the CPU read port plus one tap
	// per scroll word) and Quartus, unable to infer M10K from an async
	// read, laid all 2048 x 16 bits down as flops -- 65K -> 163K logic
	// cells, which is why manybloc sat unported. So: byte-lane arrays with
	// a single REGISTERED read port and a manybloc_scr_ready comparator in
	// the DTACK chain (the same shape as g_txvram_hw above), with the two
	// scroll words mirrored into ordinary registers on write so the video
	// side never touches the array at all.
	// ------------------------------------------------------------------
	wire [10:0] mbs_addr = byte_addr[11:1];
	wire [15:0] manybloc_scr_dout;
	wire        manybloc_scr_ready;
	reg  [15:0] manybloc_scrollx = 16'h0000, manybloc_scrolly = 16'h0000;
	generate
	if (INCLUDE_NMK) begin : g_manybloc_scr
		reg [7:0] mbs_hi [0:2047];
		reg [7:0] mbs_lo [0:2047];
		reg [15:0] mbs_q;
		reg [10:0] mbs_addr_r;
		wire       ss_mbs_w = ss_w & ss_sel_mbs;
		wire [10:0] mbs_a  = ss_active ? ss_addr[10:0] : mbs_addr;
		wire       mbs_w   = sel_manybloc_scr & cpu_write & ~ss_active;
		wire       we_hi   = ss_mbs_w | (mbs_w & ~UDSn);
		wire       we_lo   = ss_mbs_w | (mbs_w & ~LDSn);
		wire [7:0] wd_hi   = ss_active ? ss_wdata[15:8] : oEdb[15:8];
		wire [7:0] wd_lo   = ss_active ? ss_wdata[7:0]  : oEdb[7:0];
		always @(posedge clk_sys) begin
			if (we_hi) begin mbs_hi[mbs_a] <= wd_hi; mbs_q[15:8] <= wd_hi; end
			else       mbs_q[15:8] <= mbs_hi[mbs_a];
			if (we_lo) begin mbs_lo[mbs_a] <= wd_lo;  mbs_q[7:0]  <= wd_lo;  end
			else       mbs_q[7:0]  <= mbs_lo[mbs_a];
			mbs_addr_r <= mbs_addr;
			// manybloc_scroll_w's two taps, latched instead of read back
			// (a savestate restore of those words refreshes them the same way)
			if (reset) begin
				manybloc_scrollx <= 16'h0000;
				manybloc_scrolly <= 16'h0000;
			end else begin
				if (mbs_a == 11'h041) begin
					if (we_hi) manybloc_scrollx[15:8] <= wd_hi;
					if (we_lo) manybloc_scrollx[7:0]  <= wd_lo;
				end
				if (mbs_a == 11'h061) begin
					if (we_hi) manybloc_scrolly[15:8] <= wd_hi;
					if (we_lo) manybloc_scrolly[7:0]  <= wd_lo;
				end
			end
		end
		assign manybloc_scr_dout  = mbs_q;
		assign manybloc_scr_ready = (mbs_addr_r == mbs_addr);
	end else begin : g_manybloc_scr_off
		assign manybloc_scr_dout  = 16'h0000;
		assign manybloc_scr_ready = 1'b1;
	end
	endgenerate

	// ------------------------------------------------------------------
	// Frame-constant scroll registers (every game but gunnail), in the
	// board's own format (nmk16_v.cpp):
	//   scroll_w<Layer> (macross_map/acrobatm/tdragon/hachamf/strahl on
	//     the LOW byte of words 0x...0/2/4/6; bioship on the HIGH byte —
	//     umask16(0xff00)): bytes [Xhi, Xlo, Yhi, Ylo]
	//   vandyke_scroll_w: four words, x = v0*256 + (v1>>8), y = v2*256 + (v3>>8)
	//   mustang_scroll_w: one word anywhere in 0x08C000-0x08FFFF; the
	//     board (Hammy's UPL 90058 schematic) latches only D8-D9 as the
	//     index: 0 = x bits 11:8 (a 74LS174 keeps D0-D3: x is 12 bits,
	//     the 4096-pixel BG), 1 = x bits 7:0, 3 = y scroll (8 bits, into
	//     the vertical adders), 2 = bit 0 is y bit 8 only through JP-A12,
	//     whose standard setting is GND -- ignored here. MAME decodes
	//     data[15:8] == 0/1 and has no y.
	//   mustangb3 (Lettering bootleg): one write per frame of
	//     0x9000 | x (move.w $f90f2,d0 / ori.w #$9000,d0 at 0x62A-0x642,
	//     the variable the original splits into the index-0/1 pair):
	//     data[15:12] == 9 loads x[11:0] in one go. Inferred from the
	//     code -- no schematic of this board; MAME drops these writes.
	// The protection MCU's byte writes reach scroll_w<0> too (odd
	// addresses on the low-byte boards).
	// ------------------------------------------------------------------
	reg [7:0]  scr_a [0:3];
	reg [7:0]  scr_b [0:3];
	reg [15:0] vsc   [0:3];
	reg [15:0] must_x;
	reg [7:0]  must_y;
	wire [1:0] scr_idx = byte_addr[2:1];
	// vandykeb_scroll_w: word offsets 0,1,5,6 of 0x080010 -> m_vscroll[3],[2],[1],[0]
	wire [1:0] vsc_idx = g_vandykeb ? (byte_addr[4:1] == 4'h8 ? 2'd3 : byte_addr[4:1] == 4'h9 ? 2'd2 : byte_addr[4:1] == 4'hD ? 2'd1 : 2'd0) : scr_idx;
	wire       scr_hi_byte = g_bioship; // the register byte travels on the high half
	integer si;
	always @(posedge clk_sys) begin
		if (reset) begin
			for (si = 0; si < 4; si = si + 1) begin scr_a[si] <= 8'h00; scr_b[si] <= 8'h00; vsc[si] <= 16'h0000; end
			must_x <= 16'h0000;
			must_y <= 8'h00;
		end else if (ss_misc_w) begin
			case (ss_mi)
				7'd2: {scr_a[0], scr_a[1]} <= ss_wdata;
				7'd3: {scr_a[2], scr_a[3]} <= ss_wdata;
				7'd4: {scr_b[0], scr_b[1]} <= ss_wdata;
				7'd5: {scr_b[2], scr_b[3]} <= ss_wdata;
				7'd6: vsc[0] <= ss_wdata;
				7'd7: vsc[1] <= ss_wdata;
				7'd8: vsc[2] <= ss_wdata;
				7'd9: vsc[3] <= ss_wdata;
				7'd10: must_x <= ss_wdata;
				7'd38: must_y <= ss_wdata[7:0];
				default: ;
			endcase
		end else begin
			if (prot_reg_w & prot_sel_scrolla & prot_addr[0] & ~g_vandyke & ~g_mustang & ~g_bioship)
				scr_a[prot_addr[2:1]] <= prot_wdata;
			else if (sel_scrolla & cpu_write) begin
				if (g_vandyke | g_vandykeb) begin
					if (~UDSn) vsc[vsc_idx][15:8] <= oEdb[15:8];
					if (~LDSn) vsc[vsc_idx][7:0]  <= oEdb[7:0];
				end else if (g_mustangb3 & (oEdb[15:12] == 4'h9)) begin
					must_x <= {4'h0, oEdb[11:0]};
				end else if (g_mustang) begin
					case (oEdb[9:8])
						2'd0: must_x[15:8] <= {4'h0, oEdb[3:0]};
						2'd1: must_x[7:0]  <= oEdb[7:0];
						2'd3: must_y       <= oEdb[7:0];
						default: ;   // 2: y bit 8 via JP-A12 (GND standard)
					endcase
				end else if (scr_hi_byte) begin
					if (~UDSn) scr_a[scr_idx] <= oEdb[15:8];
				end else begin
					if (~LDSn) scr_a[scr_idx] <= oEdb[7:0];
				end
			end
			if (sel_scrollb & cpu_write) begin
				if (scr_hi_byte) begin
					if (~UDSn) scr_b[scr_idx] <= oEdb[15:8];
				end else begin
					if (~LDSn) scr_b[scr_idx] <= oEdb[7:0];
				end
			end
		end
	end
	// tharrier: screen_update_tharrier takes the BG X scroll from main RAM
	// word 0x9F00 ("the protection device probably copies this to the
	// regs") — snooped from the 68000's writes here.
	reg [15:0] th_scroll;
	always @(posedge clk_sys) begin
		if (reset) th_scroll <= 16'h0000;
		else if (ss_misc_w & (ss_mi == 7'd11)) th_scroll <= ss_wdata;
		else if (sel_mainram & cpu_write & ~sprite_dma_busy & (byte_addr[15:1] == 15'h4F80)) begin
			if (mr_uds) th_scroll[15:8] <= oEdb[15:8];
			if (mr_lds) th_scroll[7:0]  <= oEdb[7:0];
		end
	end
	// Afega: four 16-bit scroll words (afega_scroll[0][0..1], [1][0..1] at
	// 0x08C000-7, mirrored at 0x084000). The screen_update variants read them
	// differently (nmk16_v.cpp video_update / redhawki_video_update /
	// screen_update_firehawk): see afega_vid.
	reg [15:0] ascroll [0:3];
	integer ai;
	always @(posedge clk_sys) begin
		if (reset) begin
			for (ai = 0; ai < 4; ai = ai + 1) ascroll[ai] <= 16'h0000;
		end else if (ss_misc_w & (ss_mi[6:2] == 5'b00011)) begin
			ascroll[ss_mi[1:0]] <= ss_wdata;   // words 12-15
		end else if (sel_ascroll & cpu_write) begin
			if (~UDSn) ascroll[byte_addr[2:1]][15:8] <= oEdb[15:8];
			if (~LDSn) ascroll[byte_addr[2:1]][7:0]  <= oEdb[7:0];
		end
	end
	wire [15:0] afega_bgx = (afega_vid == 2'd1) ? {8'd0, ascroll[2][7:0]} :          // redhawki: scroll[1][0] & 0xff
	                        (afega_vid == 2'd2) ? ascroll[1] :                        // redhawkb: +0
	                                              ascroll[1] - 16'h0100;              // afega/bubl2000/firehawk: -0x100
	wire [15:0] afega_bgy = (afega_vid == 2'd1) ? {8'd0, ascroll[3][7:0]} :          // redhawki: scroll[1][1] & 0xff
	                        (afega_vid == 2'd2) ? ascroll[0] + 16'h0100 :             // redhawkb
	                        (afega_vid == 2'd3) ? ascroll[3] + 16'h0100 :             // firehawk: scroll[1][1] + 0x100
	                                              ascroll[0];                         // afega/bubl2000
	wire [8:0] afega_txx = (afega_vid == 2'd0) ? ascroll[3][8:0] : 9'd0;              // tx scrollx = scroll[1][1] (video_update only)
	wire [7:0] afega_txy = (afega_vid == 2'd0) ? ascroll[2][7:0] : 8'd0;              // tx scrolly = scroll[1][0]
	wire [15:0] bga_xscroll = g_afega ? afega_bgx : (g_vandyke | g_vandykeb) ? {vsc[0][7:0], vsc[1][15:8]} : g_mustang ? must_x : (g_tharrier | g_tharrierb) ? th_scroll : g_manybloc ? manybloc_scrollx : {scr_a[0], scr_a[1]};
	wire [15:0] bga_yscroll = g_afega ? afega_bgy : (g_vandyke | g_vandykeb) ? {vsc[2][7:0], vsc[3][15:8]} : g_mustang ? {8'h00, must_y} : (g_tharrier | g_tharrierb) ? 16'h0000 : g_manybloc ? manybloc_scrolly : {scr_a[2], scr_a[3]};
	wire [15:0] bgb_xscroll = g_afega_8bpp ? afega_bgx : {scr_b[0], scr_b[1]}; // 8bpp: layer B is layer A's second nibble, same scroll
	wire [15:0] bgb_yscroll = g_afega_8bpp ? afega_bgy : {scr_b[2], scr_b[3]};

	// ------------------------------------------------------------------
	// Dual-port video read taps
	// ------------------------------------------------------------------
	wire [14:0] vid_bgvram_addr;     // layer A (bit 14:13 = tilerambank, always 0 here)
	wire [15:0] vid_bgvram_dout;
	wire [12:0] vid_bgvram_b_addr;   // layer B
	wire [15:0] vid_bgvram_b_dout;
	wire [10:0] vid_txvram_addr;
	wire [15:0] vid_txvram_dout;
	wire [10:0] vid_palette_addr;     // 11 bits: video_macross2.sv's port; bit 10 is only set in its powerins mode
	wire [15:0] vid_palette_dout;
	wire [10:0] vid_spr_palette_addr;
	wire [15:0] vid_spr_palette_dout;
	generate
	if (!HW_ROMS) begin : g_vidpal_sim
		assign vid_palette_dout     = palette[vid_palette_addr[9:0]];
		assign vid_spr_palette_dout = palette[vid_spr_palette_addr[9:0]];
	end else begin : g_vidpal_hw
		// Registered reads — video_macross2.sv's HW_ROMS=1 palette-tap
		// contract (one clock behind the address), so the palette infers
		// as block RAM on every port (NMK-10; the CPU/MCU port above
		// already was).
		reg [15:0] vid_palette_dout_r, vid_spr_palette_dout_r;
		always @(posedge clk_sys) begin
			vid_palette_dout_r     <= palette[vid_palette_addr[9:0]];
			vid_spr_palette_dout_r <= palette[vid_spr_palette_addr[9:0]];
		end
		assign vid_palette_dout     = vid_palette_dout_r;
		assign vid_spr_palette_dout = vid_spr_palette_dout_r;
	end
	endgenerate
	// Layer A draws bgvram (the 68000's BG VRAM) except on bioship, where
	// it draws the DMA-filled ROM tilemap page in bgvram2 and layer B
	// draws bgvram; strahl's layer B draws bgvram2 (its bgvideoram1).
	wire [12:0] vid_arr1_addr = g_bioship ? vid_bgvram_b_addr : vid_bgvram_addr[12:0];
	wire [12:0] vid_arr2_addr = g_bioship ? vid_bgvram_addr[12:0] : vid_bgvram_b_addr;
	wire [15:0] vid_arr1_dout, vid_arr2_dout;
	assign vid_bgvram_dout   = g_bioship ? vid_arr2_dout : vid_arr1_dout;
	assign vid_bgvram_b_dout = (g_bioship | g_afega_8bpp) ? vid_arr1_dout : vid_arr2_dout; // afega 8bpp: layer B reads layer A's VRAM (same address every cycle: same scroll)
	wire [14:0] vid_mainram_addr;
	wire [15:0] vid_mainram_dout;
	wire        vid_mainram_ready;
	generate
	if (!HW_ROMS) begin : g_vidram_read_sim
		assign vid_arr1_dout    = {bgvram_hi[vid_arr1_addr],   bgvram_lo[vid_arr1_addr]};
		assign vid_arr2_dout    = {bgvram2_hi[vid_arr2_addr],  bgvram2_lo[vid_arr2_addr]};
		assign vid_txvram_dout  = {txvram_hi[vid_txvram_addr],  txvram_lo[vid_txvram_addr]};
		assign vid_mainram_dout = {mainram_hi[vid_mainram_addr], mainram_lo[vid_mainram_addr]};
		assign vid_mainram_ready = 1'b1;
	end else begin : g_vidram_read_hw
		reg [15:0] vid_arr1_dout_r, vid_arr2_dout_r, vid_txvram_dout_r, vid_mainram_dout_r;
		reg [14:0] vid_mainram_addr_r;
		always @(posedge clk_sys) begin
			vid_arr1_dout_r    <= {bgvram_hi[vid_arr1_addr],   bgvram_lo[vid_arr1_addr]};
			vid_arr2_dout_r    <= {bgvram2_hi[vid_arr2_addr],  bgvram2_lo[vid_arr2_addr]};
			vid_txvram_dout_r  <= {txvram_hi[vid_txvram_addr],  txvram_lo[vid_txvram_addr]};
			vid_mainram_dout_r <= {mainram_hi[vid_mainram_addr], mainram_lo[vid_mainram_addr]};
			vid_mainram_addr_r <= vid_mainram_addr;
		end
		assign vid_arr1_dout     = vid_arr1_dout_r;
		assign vid_arr2_dout     = vid_arr2_dout_r;
		assign vid_txvram_dout   = vid_txvram_dout_r;
		assign vid_mainram_dout  = vid_mainram_dout_r;
		assign vid_mainram_ready = (vid_mainram_addr_r == vid_mainram_addr);
	end
	endgenerate

	generate
	if (!HW_ROMS) begin : g_dbgram_sim
		assign dbg_pal_data = palette[dbg_pal_addr];
		assign dbg_bgvram_data = {bgvram_hi[dbg_bgvram_addr[12:0]], bgvram_lo[dbg_bgvram_addr[12:0]]};
		assign dbg_txvram_data = {txvram_hi[dbg_txvram_addr], txvram_lo[dbg_txvram_addr]};
	end else begin : g_dbgram_hw
		assign dbg_pal_data = 16'd0;
		assign dbg_bgvram_data = 16'd0;
		assign dbg_txvram_data = 16'd0;
	end
	endgenerate

	// ------------------------------------------------------------------
	// I/O registers — protection MCU write wins a same-cycle conflict.
	// ------------------------------------------------------------------
	reg [7:0]  flip_screen_reg;
	reg [7:0]  bgbank_reg;
	reg [7:0]  bg0bank_reg;   // bioship_bank_w: the ROM tilemap's page
	reg [7:0]  tx_scroll_reg; // bjtwin_scroll_w
	reg        nmi_level;
	always @(posedge clk_sys) begin
		if (reset) begin
			flip_screen_reg <= 8'h00;
			bgbank_reg      <= 8'h00;
			bg0bank_reg     <= 8'h00;
			tx_scroll_reg   <= 8'h00;
			nmi_level       <= 1'b0;
		end else if (ss_misc_w) begin
			case (ss_mi)
				7'd0:  {flip_screen_reg, bgbank_reg} <= ss_wdata;
				7'd1:  {bg0bank_reg, tx_scroll_reg} <= ss_wdata;
				7'd21: nmi_level <= ss_wdata[1];
				default: ;
			endcase
		end else begin
			if (prot_reg_w & prot_sel_flip)           flip_screen_reg <= prot_wdata;
			else if (sel_flip & cpu_write & ~LDSn)     flip_screen_reg <= oEdb[7:0];

			if (prot_reg_w & prot_sel_tilebank)       bgbank_reg <= prot_wdata;
			else if (sel_tilebank & cpu_write & ~LDSn) bgbank_reg <= g_mustang ? {7'd0, oEdb[0]} : oEdb[7:0]; // mustang: 0x080018 D0 -> BG ROM A19 (one 74LS74); a 4 Mbit ROM ignores it, cfg_bga_mask wraps it the same way

			if (sel_bg0bank & cpu_write & ~LDSn)       bg0bank_reg <= oEdb[7:0];
			if (g_bjtwin & sel_scrolla & cpu_write & ~LDSn) tx_scroll_reg <= oEdb[7:0]; // bjtwin_scroll_w: scrolly = -data

			// nmk004_x0016_w: NMI level = bit 0; bioship's own inverts it
			// ("otherwise bioship doesn't hit the NMI enough").
			if (prot_reg_w & prot_sel_nmi)            nmi_level <= prot_wdata[0] ^ nmi_invert;
			else if (sel_nmi & cpu_write)              nmi_level <= oEdb[0] ^ nmi_invert;
		end
	end

	// ------------------------------------------------------------------
	// bioship ROM-tilemap DMA (2026-09-11): MAME's bioship_get_bg_tile_info
	// reads the tile index from the "tilerom" region at (bank << 13) |
	// tile_index on every tile fetch. The hardware path cannot afford a
	// second real-time index stream from SDRAM, so the selected 8192-word
	// page is copied into bgvram2 instead — at reset and whenever
	// bioship_bank_w changes the page (about 100k clk_sys = 2.5 ms per
	// copy through the port-3 arbiter; the game changes the page between
	// stages). HW_ROMS=0 copies from the TILEROM_FILE array the same way,
	// one word per clock.
	// ------------------------------------------------------------------
	reg        dma_run = 1'b0;
	reg [12:0] dma_idx;
	reg [2:0]  dma_bank;
	reg [3:0]  dma_bank_loaded;  // 4'hF = nothing loaded yet
	reg        dma_req;
	reg        dma_gap;          // one idle clock between transactions (the arbiter samples req low)
	wire [15:0] dma_word;
	wire        dma_word_valid;
	assign dma_active = dma_run;
	assign dma_addr   = dma_idx;
	assign dma_wdata  = dma_word;
	assign dma_we     = dma_run & dma_req & dma_word_valid;
	always @(posedge clk_sys) begin
		if (reset) begin
			dma_run <= 1'b0; dma_req <= 1'b0; dma_gap <= 1'b0; dma_idx <= 13'd0; dma_bank <= 3'd0;
			dma_bank_loaded <= 4'hF;
		end else if (!dma_run) begin
			if (g_bioship && (dma_bank_loaded != {1'b0, bg0bank_reg[2:0]}) && ~ss_freeze && ~ss_active) begin
				dma_run  <= 1'b1;
				dma_idx  <= 13'd0;
				dma_bank <= bg0bank_reg[2:0];
				dma_req  <= 1'b1;
				dma_gap  <= 1'b0;
			end
		end else if (dma_gap) begin
			dma_gap <= 1'b0;
			dma_req <= 1'b1;
		end else if (dma_req & dma_word_valid) begin
			dma_req <= 1'b0;
			if (dma_idx == 13'd8191) begin
				dma_run <= 1'b0;
				dma_bank_loaded <= {1'b0, dma_bank};
			end else begin
				dma_idx <= dma_idx + 13'd1;
				dma_gap <= 1'b1;
			end
		end
	end

	// ------------------------------------------------------------------
	// NMK004 host latches (nmk004_device::read/write)
	// ------------------------------------------------------------------
	wire [7:0] nmk004_mcu_to_host;
	wire       nmk004_mcu_to_host_we;
	reg  [7:0] nmk004_host_to_mcu = 8'hFF;
	wire       host_cmd_we = (prot_reg_w & prot_sel_nmk004_w) | (cpu_write & sel_nmk004_w & ~LDSn);
	wire [7:0] host_cmd    = (prot_reg_w & prot_sel_nmk004_w) ? prot_wdata : oEdb[7:0];
	always @(posedge clk_sys) begin
		if (ss_misc_w & (ss_mi == 7'd20)) nmk004_host_to_mcu <= ss_wdata[15:8];
		else if (host_cmd_we) nmk004_host_to_mcu <= host_cmd;
	end
	assign dbg_host_cmd_we = host_cmd_we;
	assign dbg_host_cmd    = host_cmd;

	reg [7:0] nmk004_to_host_latch = 8'hFF;
	always @(posedge clk_sys) begin
		if (ss_misc_w & (ss_mi == 7'd20)) nmk004_to_host_latch <= ss_wdata[7:0];
		else if (g_z80snd) begin
			if (~z80_reset_n) nmk004_to_host_latch <= 8'h00;
			else if ((z80_mem_we & sel_z80_latch) | (z80_io_we & sel_io_latch)) nmk004_to_host_latch <= z80_do; // tharrier: soundlatch2 (Z80 -> 68000); gunnailb: I/O port 6
		end else if (nmk004_mcu_to_host_we & snd_cen) nmk004_to_host_latch <= nmk004_mcu_to_host;
	end
	assign dbg_mcu_reply_we = nmk004_mcu_to_host_we & snd_cen;
	assign dbg_mcu_reply    = nmk004_mcu_to_host;

	// ------------------------------------------------------------------
	// NMK004 sound MCU — nmk004_core.sv on clk_sys + snd_cen. Program
	// ROM: $readmemh at HW_ROMS=0; at HW_ROMS=1 one oki_rom_cache over
	// SDRAM port 3 serving both the boot ROM and the external program
	// (see the layout in the header), with the cen withheld on a miss.
	// ------------------------------------------------------------------
	wire       ym_cs, ym_we, ym_addr_sel;
	wire [7:0] ym_dout;
	wire       oki0_cs, oki0_we, oki1_cs, oki1_we;
	wire [7:0] oki0_dout, oki1_dout;
	wire       oki0_bank_we, oki1_bank_we;
	wire [7:0] oki0_bank, oki1_bank;

	wire [15:0] nmk004_rom_addr;
	wire        nmk004_rom_rd;
	wire [7:0]  nmk004_rom_din;
	wire        nmk004_rom_ready;
	// boot ROM 0x0000-0x1FFF lives at BASE_BYTE_NMK004_BOOT = ext base +
	// 0x10000, so relative to BASE_WORD_NMK004: boot at byte 0x10000+a,
	// program at byte a.
	wire [21:0] nmk004_cache_addr = (nmk004_rom_addr < 16'h2000) ? {5'd0, 1'b1, nmk004_rom_addr} : {6'd0, nmk004_rom_addr};

	wire [7:0] ym_chip_dout;
	wire       ym_chip_irq_n;
	wire [7:0] oki1_chip_dout, oki2_chip_dout;

	// NMK004 sound MCU (TLCS-90 + peripherals): never present on Afega
	// boards (see INCLUDE_NMK). All strobes stub inactive.
	generate
	if (INCLUDE_NMK) begin : g_nmk004
		nmk004_core #(
			.BOOT_ROM_FILE(NMK004_BOOT_FILE),
			.EXT_ROM_FILE(NMK004_EXT_FILE),
			.USE_CEN(1),
			.ROM_EXTERNAL(HW_ROMS)
		) nmk004 (
			.clk(clk_sys), .cen(snd_cen & ~pause), .reset(reset | ~has_nmk004),
			.rom_addr(nmk004_rom_addr), .rom_rd(nmk004_rom_rd), .rom_din(nmk004_rom_din), .rom_ready(nmk004_rom_ready), .rom_stall(nmk004_rom_stall),
			.nmi(nmi_level),
			.ym_cs(ym_cs), .ym_we(ym_we), .ym_addr_sel(ym_addr_sel),
			.ym_dout(ym_dout), .ym_din(ym_chip_dout), .ym_irq_n(ym_chip_irq_n),
			.oki0_cs(oki0_cs), .oki0_we(oki0_we), .oki0_dout(oki0_dout), .oki0_din(oki1_chip_dout),
			.oki1_cs(oki1_cs), .oki1_we(oki1_we), .oki1_dout(oki1_dout), .oki1_din(oki2_chip_dout),
			.oki0_bank_we(oki0_bank_we), .oki0_bank(oki0_bank),
			.oki1_bank_we(oki1_bank_we), .oki1_bank(oki1_bank),
			.host_to_mcu(nmk004_host_to_mcu),
			.mcu_to_host(nmk004_mcu_to_host), .mcu_to_host_we(nmk004_mcu_to_host_we),
			.dbg_pc(dbg_nmk004_pc), .dbg_valid(dbg_nmk004_valid),
			.dbg_a(dbg_nmk004_a), .dbg_f(dbg_nmk004_f), .dbg_hl(dbg_nmk004_hl),
			.dbg_ram_hl(dbg_nmk004_ram_hl),
			.dbg_de(dbg_nmk004_de), .dbg_bc(dbg_nmk004_bc), .dbg_ix(dbg_nmk004_ix),
			.dbg_iy(dbg_nmk004_iy), .dbg_sp(dbg_nmk004_sp),
			.p4(nmk004_p4), .bx(), .by(),
			.ss_freeze(mcu_freeze & has_nmk004), .ss_frozen(nmk004_ss_frozen),
			.ss_addr({1'b0, ss_addr[10:0]}), .ss_wr(ss_w & ss_sel_nmk004), .ss_wdata(ss_wdata), .ss_rdata(ss_nmk004_rdata)
		);
	end else begin : g_nmk004_off
		assign nmk004_ss_frozen      = 1'b1;
		assign ss_nmk004_rdata       = 16'h0000;
		assign nmk004_rom_addr       = 16'd0;
		assign nmk004_rom_rd         = 1'b0;
		assign ym_cs                 = 1'b0;
		assign ym_we                 = 1'b0;
		assign ym_addr_sel           = 1'b0;
		assign ym_dout               = 8'h00;
		assign oki0_cs               = 1'b0;
		assign oki0_we               = 1'b0;
		assign oki0_dout             = 8'h00;
		assign oki1_cs               = 1'b0;
		assign oki1_we               = 1'b0;
		assign oki1_dout             = 8'h00;
		assign oki0_bank_we          = 1'b0;
		assign oki0_bank             = 8'h00;
		assign oki1_bank_we          = 1'b0;
		assign oki1_bank             = 8'h00;
		assign nmk004_mcu_to_host    = 8'h00;
		assign nmk004_mcu_to_host_we = 1'b0;
		assign nmk004_p4             = 8'h00;
		assign dbg_nmk004_pc         = 16'd0;
		assign dbg_nmk004_valid      = 1'b0;
		assign dbg_nmk004_a          = 8'h00;
		assign dbg_nmk004_f          = 8'h00;
		assign dbg_nmk004_hl         = 16'd0;
		assign dbg_nmk004_ram_hl     = 8'h00;
		assign dbg_nmk004_de         = 16'd0;
		assign dbg_nmk004_bc         = 16'd0;
		assign dbg_nmk004_ix         = 16'd0;
		assign dbg_nmk004_iy         = 16'd0;
		assign dbg_nmk004_sp         = 16'd0;
	end
	endgenerate
	assign dbg_nmk004_cen   = snd_cen;
	assign dbg_nmk004_stall = snd_stall;

	// SDRAM port 3, eight channels: TX prefetch, NMK004 ROM, OKI0, OKI1,
	// protection ROM reads, bioship tilemap DMA, protection firmware load,
	// tharrier's Z80 program ROM.
	wire        p1_busy [0:7];
	wire        p1_valid[0:7];
	wire [24:1] p1_addr [0:7];
	wire        p1_req  [0:7];
	wire [15:0] p1_dout [0:7];
	wire [31:0] p1_dout_pair [0:7];
	wire [7:0]  prot_rom_din;
	wire        prot_rom_ready;
	generate
	if (!HW_ROMS) begin : g_p1_sim
		assign nmk004_rom_din   = 8'h00;
		assign nmk004_rom_ready = 1'b1;
		assign prot_rom_din     = 8'h00;
		assign prot_rom_ready   = 1'b1;
		assign sd3_addr = 24'd0; assign sd3_req = 1'b0;
		assign p1_busy  = '{1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0};
		assign p1_valid = '{1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0};
		assign p1_dout  = '{16'd0, 16'd0, 16'd0, 16'd0, 16'd0, 16'd0, 16'd0, 16'd0};
		assign p1_dout_pair = '{32'd0, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0, 32'd0};
		// channel 0 (TX prefetch) is driven by the video module's txc_* outputs
		assign p1_addr[1] = 24'd0; assign p1_addr[2] = 24'd0; assign p1_addr[3] = 24'd0; assign p1_addr[4] = 24'd0; assign p1_addr[5] = 24'd0; assign p1_addr[6] = 24'd0;
		assign p1_req[1] = 1'b0; assign p1_req[2] = 1'b0; assign p1_req[3] = 1'b0; assign p1_req[4] = 1'b0; assign p1_req[5] = 1'b0; assign p1_req[6] = 1'b0;
		assign pl_word = 16'd0; assign pl_word_valid = 1'b0;
		// tilemap DMA source: the sim array, served the same clock
		reg [15:0] tilerom [0:65535];
		initial if (TILEROM_FILE != "") $readmemh(TILEROM_FILE, tilerom);
		assign dma_word       = tilerom[{dma_bank, dma_idx}];
		assign dma_word_valid = 1'b1;
	end else begin : g_p1_hw
		// Physical port 3: channel 0 is the video module's TX prefetch
		// stream (top priority, it is real-time), the sound consumers
		// follow, the tilemap DMA last. The sprite fetch has physical
		// port 1 (video sd_b_*) — see video_macross2.sv TX_EXTERNAL.
		sdram_arb #(.N(8), .FIXED_PRIO(1)) p1_arb_inst (
			.clk(clk_sys), .reset(por_rst),
			.i_addr(p1_addr), .i_we('{1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0}), .i_wrl('{1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0}), .i_wrh('{1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0, 1'b0}), .i_din('{16'd0, 16'd0, 16'd0, 16'd0, 16'd0, 16'd0, 16'd0, 16'd0}),
			.i_req(p1_req), .i_busy(p1_busy), .i_valid(p1_valid), .i_dout(p1_dout), .i_dout_pair(p1_dout_pair),
			.sdram_addr(sd3_addr), .sdram_wrl(), .sdram_wrh(), .sdram_din(),
			.sdram_dout(sd3_dout), .sdram_dout_pair(sd3_dout_pair), .sdram_req(sd3_req), .sdram_ack(sd3_ack)
		);
		oki_rom_cache nmk004_cache_inst (
			.base_word(BASE_WORD_NMK004),
			.clk(clk_sys), .reset(reset),
			.byte_addr(nmk004_cache_addr), .data(nmk004_rom_din), .ready(nmk004_rom_ready), .stall(),
			.sd_addr(p1_addr[1]), .sd_req(p1_req[1]), .sd_busy(p1_busy[1]), .sd_valid(p1_valid[1]), .sd_dout(p1_dout[1]), .sd_dout_pair(p1_dout_pair[1])
		);
		// Protection MCU reads of the 68000 ROM (none in the NMK-215
		// firmware, real for the NMK-110/113): its own 1-line byte cache.
		// Address bit 0 inverted: the SDRAM word is {odd stream byte, even
		// stream byte} and the .mra puts the 68000's LOW-byte chip on even
		// stream addresses, so the 68000's byte at an even address is the
		// word's HIGH byte — the same ^1 the sprite cache applies. Without
		// it the NMK-110/113 read every ROM byte pair swapped and tdragon1/
		// hachamf sat black on the board while the reference sim (a plain
		// word array) played (2026-09-11).
		rom_cache1_byte prot_rom_cache_inst (
			.base_word(23'd0),
			.clk(clk_sys), .reset(reset),
			.byte_addr({5'd0, prot_addr[18:0] ^ 19'd1}), .data(prot_rom_din), .word(), .ready(prot_rom_ready),
			.sd_addr(p1_addr[4]), .sd_req(p1_req[4]), .sd_busy(p1_busy[4]), .sd_valid(p1_valid[4]), .sd_dout(p1_dout[4]), .sd_dout_pair(p1_dout_pair[4])
		);
		// Tilemap DMA: one word per transaction (see the engine above).
		assign p1_addr[5]     = {1'b0, BASE_WORD_TILEROM} + {8'd0, dma_bank, dma_idx};
		assign p1_req[5]      = dma_req;
		// Protection firmware load: one word per transaction (see the loader below).
		assign p1_addr[6]     = {1'b0, BASE_BYTE_PROT[23:1]} + {11'd0, pl_idx};
		assign p1_req[6]      = pl_req;
		assign pl_word        = p1_dout[6];
		assign pl_word_valid  = p1_valid[6];
		assign dma_word       = p1_dout[5];
		assign dma_word_valid = p1_valid[5];
	end
	endgenerate

	// ------------------------------------------------------------------
	// YM2203 — jt03, 40-cycle write stretch from the NMK004's write strobe.
	// ------------------------------------------------------------------
	reg [7:0] ym_din_latch;
	reg       ym_addr_latch;
	reg [5:0] ym_wr_hold = 6'd0;
	reg       ym_we_prev = 1'b0;
	// Write source: the NMK004, or tharrier's Z80 (I/O ports 0/1; gunnailb: ports 2/3).
	wire       ym_we_src   = rep_on ? rep_ym_we : g_z80snd ? (z80_io_we & sel_io_ym) : ym_we;
	wire [7:0] ym_dout_src = rep_on ? rep_data  : g_z80snd ? z80_do : ym_dout;
	wire       ym_addr_src = rep_on ? rep_a0    : g_z80snd ? z80_a[0] : ym_addr_sel;
	always @(posedge clk_sys) begin
		ym_we_prev <= ym_we_src;
		if (ym_we_src && !ym_we_prev) begin
			ym_din_latch  <= ym_dout_src;
			ym_addr_latch <= ym_addr_src;
			ym_wr_hold    <= 6'd40;
		end else if (ym_wr_hold != 6'd0) begin
			ym_wr_hold <= ym_wr_hold - 6'd1;
		end
	end
	wire ym_wr_n = ~(ym_wr_hold != 6'd0);
	// Live port decode for reads (status polls), the latch only while a
	// write stretch is in flight — see tdragon2_core.sv.
	wire ym_addr_eff = (ym_wr_hold != 6'd0) ? ym_addr_latch : ym_addr_src;

	wire signed [15:0] ym_fm;
	wire        [9:0]  ym_psg;
	// YM2203: every family except Afega (see INCLUDE_NMK). irq_n idles
	// HIGH (active low) so the shared z80_int_n mux stays inactive.
	// jt03 uses jt49's YM2203 volume table (COMP 5); FM and SSG
	// are mixed below at MAME's routes (tdragon2_core.sv has the story).
	generate
	if (INCLUDE_NMK) begin : g_ym2203
		jt03 ym_chip (
			.rst(reset), .clk(clk_sys), .cen(ym_cen),
			.din(ym_din_latch), .addr(ym_addr_eff), .cs_n(1'b0), .wr_n(ym_wr_n),
			.dout(ym_chip_dout), .irq_n(ym_chip_irq_n),
			.IOA_in(8'hFF), .IOB_in(8'hFF), .IOA_out(), .IOB_out(), .IOA_oe(), .IOB_oe(),
			.psg_A(), .psg_B(), .psg_C(), .fm_snd(ym_fm), .psg_snd(ym_psg), .snd(), .snd_sample(),
			.debug_view()
		);
	end else begin : g_ym2203_off
		assign ym_chip_dout  = 8'hFF;
		assign ym_chip_irq_n = 1'b1;
		assign ym_fm         = 16'sd0;
		assign ym_psg        = 10'd0;
	end
	endgenerate
	assign dbg_fm_snd  = ym_fm;
	assign dbg_psg_snd = ym_psg;

	// ------------------------------------------------------------------
	// OKIM6295 x2 — jt6295, NMK004-driven banking: 0x00000-0x1FFFF fixed,
	// 0x20000-0x3FFFF = bank (n+1) x 0x20000 of the ROM (oki1_map/oki2_map
	// + nmk004_device's okibank entries). 20-bit physical address: strahl's
	// regions are 0xA0000 bytes (bank 3 = 0x80000-0x9FFFF).
	// ------------------------------------------------------------------
	reg [1:0] oki1_bank_r = 2'd0, oki2_bank_r = 2'd0;
	always @(posedge clk_sys) begin
		if (ss_misc_w & (ss_mi == 7'd21)) begin
			oki1_bank_r <= ss_wdata[9:8]; oki2_bank_r <= ss_wdata[7:6];
		end else if (g_tharrier | g_tharrierb | g_manybloc) begin
			// tharrier_okibank_w (Z80 0xF600/0xF700): entries 0-3 of the
			// 0x20000 pages from +0x20000; a write of 3 is ignored
			if (z80_mem_we & sel_z80_okibank0 & (z80_do[1:0] != 2'd3)) oki1_bank_r <= z80_do[1:0];
			if (z80_mem_we & sel_z80_okibank1 & (z80_do[1:0] != 2'd3)) oki2_bank_r <= z80_do[1:0];
		end else if (g_comad) begin
			// ssmissin_okibank_w (Z80 memory write 0x9000): data&3, entries
			// 0-3 of the 0x20000 pages from the region's own second half
			// (see the .mra's own canonical [fixed][bank0..3] layout)
			if (z80_mem_we & sel_z80_okibank_mem) oki1_bank_r <= z80_do[1:0];
		end else begin
			if (oki0_bank_we & snd_cen) oki1_bank_r <= oki0_bank[1:0];
			if (oki1_bank_we & snd_cen) oki2_bank_r <= oki1_bank[1:0];
		end
	end

	function automatic [19:0] oki_phys_addr(input [17:0] rom_addr, input [1:0] bank);
		reg [2:0] bank_p1;
		begin
			bank_p1 = {1'b0, bank} + 3'd1;
			oki_phys_addr = rom_addr[17] ? ({bank_p1, 17'd0} + {3'd0, rom_addr[16:0]}) : {3'd0, rom_addr[16:0]};
		end
	endfunction

	wire [17:0] oki1_rom_addr, oki2_rom_addr;
	// Bombjack Twin family: the NMK112 remaps both chips' addresses (four
	// 0x10000 pages each, sample-table page fix-up) — 1 MB ROMs.
	wire [21:0] oki1_n112, oki2_n112;
	wire        nmk112_hold;
	nmk112 #(.ROM0_BYTES(1048576), .ROM1_BYTES(1048576)) nmk112_inst (
		.clk_sys(clk_sys), .reset(reset),
		.reg_sel(byte_addr[3:1]), .reg_data(oEdb[7:0]), .reg_we(g_bjtwin & sel_nmk112 & cpu_write & ~LDSn & ~ss_active), .hold(nmk112_hold),
		.ss_wr(ss_misc_w & (ss_mi[6:2] == 5'b00110)), .ss_sel(ss_mi[1:0]), .ss_wdata(ss_wdata), .ss_rdata(ss_n112_rdata),   // words 24-27
		.rom0_addr_in(oki1_rom_addr), .rom0_addr_out(oki1_n112),
		.rom1_addr_in(oki2_rom_addr), .rom1_addr_out(oki2_n112)
	);
	wire [19:0] oki1_phys = g_bjtwin ? oki1_n112[19:0] : oki_phys_addr(oki1_rom_addr, oki1_bank_r);
	wire [19:0] oki2_phys = g_bjtwin ? oki2_n112[19:0] : g_afega ? {1'b0, fh_oki2_bank, oki2_rom_addr} : oki_phys_addr(oki2_rom_addr, oki2_bank_r); // afega: oki1 unbanked (bank 0 is the identity), oki2 = spec2k's two 0x40000 banks

	wire [7:0] oki1_rom_data, oki2_rom_data;
	wire       oki1_rom_ok, oki2_rom_ok;
	wire       oki1_stall, oki2_stall;
	generate
	if (!HW_ROMS) begin : g_oki_sim
		reg [7:0] oki1_rom [0:1048575];
		reg [7:0] oki2_rom [0:1048575];
		initial if (OKI1_ROM_FILE != "") $readmemh(OKI1_ROM_FILE, oki1_rom);
		initial if (OKI2_ROM_FILE != "") $readmemh(OKI2_ROM_FILE, oki2_rom);
		reg [7:0] oki1_rom_data_r, oki2_rom_data_r;
		always @(posedge clk_sys) oki1_rom_data_r <= oki1_rom[oki1_phys];
		always @(posedge clk_sys) oki2_rom_data_r <= oki2_rom[oki2_phys];
		assign oki1_rom_data = oki1_rom_data_r;
		assign oki2_rom_data = oki2_rom_data_r;
		assign oki1_rom_ok = 1'b1;
		assign oki2_rom_ok = 1'b1;
		assign oki1_stall = 1'b0;
		assign oki2_stall = 1'b0;
		assign dbg_oki0_adpcm_total = 32'd0; assign dbg_oki0_adpcm_unserved = 32'd0;
		assign dbg_oki1_adpcm_total = 32'd0; assign dbg_oki1_adpcm_unserved = 32'd0;
		assign dbg_oki_cen_total = 32'd0; assign dbg_oki0_stall_cen = 32'd0; assign dbg_oki1_stall_cen = 32'd0;
	end else begin : g_oki_hw
		oki_rom_cache oki1_cache_inst (
			.base_word(BASE_WORD_OKI1),
			.clk(clk_sys), .reset(reset),
			.byte_addr({2'd0, oki1_phys}), .data(oki1_rom_data), .ready(oki1_rom_ok), .stall(oki1_stall),
			.sd_addr(p1_addr[2]), .sd_req(p1_req[2]), .sd_busy(p1_busy[2]), .sd_valid(p1_valid[2]), .sd_dout(p1_dout[2]), .sd_dout_pair(p1_dout_pair[2])
		);
		oki_rom_cache oki2_cache_inst (
			.base_word(BASE_WORD_OKI2),
			.clk(clk_sys), .reset(reset),
			.byte_addr({2'd0, oki2_phys}), .data(oki2_rom_data), .ready(oki2_rom_ok), .stall(oki2_stall),
			.sd_addr(p1_addr[3]), .sd_req(p1_req[3]), .sd_busy(p1_busy[3]), .sd_valid(p1_valid[3]), .sd_dout(p1_dout[3]), .sd_dout_pair(p1_dout_pair[3])
		);
`ifdef VERILATOR
		reg [31:0] oki0_adpcm_total_r = 32'd0, oki0_adpcm_unserved_r = 32'd0;
		reg [31:0] oki1_adpcm_total_r = 32'd0, oki1_adpcm_unserved_r = 32'd0;
		reg [31:0] oki_cen_total_r = 32'd0, oki0_stall_cen_r = 32'd0, oki1_stall_cen_r = 32'd0;
		reg [7:0] golden0 [0:1048575];
		reg [7:0] golden1 [0:1048575];
		initial if (OKI1_ROM_FILE != "") $readmemh(OKI1_ROM_FILE, golden0);
		initial if (OKI2_ROM_FILE != "") $readmemh(OKI2_ROM_FILE, golden1);
		reg [31:0] oki0_bytes_wrong = 32'd0, oki1_bytes_wrong = 32'd0, oki0_bytes_checked = 32'd0, oki1_bytes_checked = 32'd0;
		always @(posedge clk_sys) begin
			if (oki_cen) begin
				oki_cen_total_r <= oki_cen_total_r + 32'd1;
				if (oki1_stall) oki0_stall_cen_r <= oki0_stall_cen_r + 32'd1;
				if (oki2_stall) oki1_stall_cen_r <= oki1_stall_cen_r + 32'd1;
			end
			if (oki1_chip.u_rom.st == 8'h02 && oki1_chip.u_rom.cen32) begin
				oki0_adpcm_total_r <= oki0_adpcm_total_r + 32'd1;
				if (!oki1_rom_ok) oki0_adpcm_unserved_r <= oki0_adpcm_unserved_r + 32'd1;
				if (OKI1_ROM_FILE != "") begin
					oki0_bytes_checked <= oki0_bytes_checked + 32'd1;
					if (oki1_rom_data != golden0[oki1_phys]) begin
						oki0_bytes_wrong <= oki0_bytes_wrong + 32'd1;
						if (oki0_bytes_wrong < 32'd8) $display("[%0t] OKI0 wrong byte: phys=%05x raw=%05x got=%02x golden=%02x ok=%0d", $time, oki1_phys, oki1_rom_addr, oki1_rom_data, golden0[oki1_phys], oki1_rom_ok);
					end
				end
			end
			if (oki2_chip.u_rom.st == 8'h02 && oki2_chip.u_rom.cen32) begin
				oki1_adpcm_total_r <= oki1_adpcm_total_r + 32'd1;
				if (!oki2_rom_ok) oki1_adpcm_unserved_r <= oki1_adpcm_unserved_r + 32'd1;
				if (OKI2_ROM_FILE != "") begin
					oki1_bytes_checked <= oki1_bytes_checked + 32'd1;
					if (oki2_rom_data != golden1[oki2_phys]) oki1_bytes_wrong <= oki1_bytes_wrong + 32'd1;
				end
			end
		end
		final $display("OKI golden-byte audit: oki0 %0d latches / %0d wrong, oki1 %0d latches / %0d wrong",
			oki0_bytes_checked, oki0_bytes_wrong, oki1_bytes_checked, oki1_bytes_wrong);
		assign dbg_oki0_adpcm_total = oki0_adpcm_total_r; assign dbg_oki0_adpcm_unserved = oki0_adpcm_unserved_r;
		assign dbg_oki1_adpcm_total = oki1_adpcm_total_r; assign dbg_oki1_adpcm_unserved = oki1_adpcm_unserved_r;
		assign dbg_oki_cen_total = oki_cen_total_r; assign dbg_oki0_stall_cen = oki0_stall_cen_r; assign dbg_oki1_stall_cen = oki1_stall_cen_r;
`else
		assign dbg_oki0_adpcm_total = 32'd0; assign dbg_oki0_adpcm_unserved = 32'd0;
		assign dbg_oki1_adpcm_total = 32'd0; assign dbg_oki1_adpcm_unserved = 32'd0;
		assign dbg_oki_cen_total = 32'd0; assign dbg_oki0_stall_cen = 32'd0; assign dbg_oki1_stall_cen = 32'd0;
`endif
	end
	endgenerate
	assign nmk112_hold = oki_cen & (~oki1_stall | ~oki2_stall);

`ifdef VERILATOR
	reg [31:0] snd_cen_total_r = 32'd0, snd_stall_total_r = 32'd0;
	always @(posedge clk_sys) if (snd_div == 3'd4) begin
		if (snd_stall) snd_stall_total_r <= snd_stall_total_r + 32'd1;
		else           snd_cen_total_r   <= snd_cen_total_r + 32'd1;
	end
	assign dbg_nmk004_cen_total   = snd_cen_total_r;
	assign dbg_nmk004_stall_total = snd_stall_total_r;
`else
	assign dbg_nmk004_cen_total   = 32'd0;
	assign dbg_nmk004_stall_total = 32'd0;
`endif

	reg [7:0] oki0_din_latch, oki1_din_latch;
	reg [5:0] oki0_wr_hold = 6'd0, oki1_wr_hold = 6'd0;
	reg       oki0_we_prev = 1'b0, oki1_we_prev = 1'b0;
	wire       oki_68k     = g_bjtwin | g_m2snd; // the OKI(s) on the 68000 bus (bjtwin_map, gunnailb_map, tomagic_map)
	wire       oki0_we_src = oki_68k ? (sel_oki0 & cpu_write & ~LDSn) : g_z80snd ? (z80_mem_we & sel_z80_oki0) : oki0_we;
	wire       oki1_we_src = oki_68k ? (g_bjtwin & sel_oki1 & cpu_write & ~LDSn) : g_z80snd ? (z80_mem_we & sel_z80_oki1) : oki1_we;
	wire [7:0] oki_d_src   = oki_68k ? oEdb[7:0] : z80_do;
	wire [7:0] oki0_dout_src = (oki_68k | g_z80snd) ? oki_d_src : oki0_dout;
	wire [7:0] oki1_dout_src = (oki_68k | g_z80snd) ? oki_d_src : oki1_dout;
	always @(posedge clk_sys) begin
		oki0_we_prev <= oki0_we_src;
		if (oki0_we_src && !oki0_we_prev) begin
			oki0_din_latch <= oki0_dout_src;
			oki0_wr_hold   <= 6'd40;
		end else if (oki0_wr_hold != 6'd0) begin
			oki0_wr_hold <= oki0_wr_hold - 6'd1;
		end
	end
	always @(posedge clk_sys) begin
		oki1_we_prev <= oki1_we_src;
		if (oki1_we_src && !oki1_we_prev) begin
			oki1_din_latch <= oki1_dout_src;
			oki1_wr_hold   <= 6'd40;
		end else if (oki1_wr_hold != 6'd0) begin
			oki1_wr_hold <= oki1_wr_hold - 6'd1;
		end
	end
	wire oki0_wr_n = ~(oki0_wr_hold != 6'd0);
	wire oki1_wr_n = ~(oki1_wr_hold != 6'd0);

	wire signed [13:0] oki1_snd, oki2_snd;
	jt6295 oki1_chip (
		.rst(reset), .clk(clk_sys), .cen(oki_cen_chip & ~oki1_stall & ~pause), .ss(g_afega | g_comad),
		.wrn(oki0_wr_n), .din(oki0_din_latch), .dout(oki1_chip_dout),
		.rom_addr(oki1_rom_addr), .rom_data(oki1_rom_data), .rom_ok(oki1_rom_ok),
		.sound(oki1_snd), .sample()
	);
	jt6295 oki2_chip (
		.rst(reset), .clk(clk_sys), .cen(oki_cen_chip & ~oki2_stall & ~pause), .ss(g_afega | g_comad),
		.wrn(oki1_wr_n), .din(oki1_din_latch), .dout(oki2_chip_dout),
		.rom_addr(oki2_rom_addr), .rom_data(oki2_rom_data), .rom_ok(oki2_rom_ok),
		.sound(oki2_snd), .sample()
	);

	// Audio mix — same routes on every board (FM 1.20, PSG 0.50 x3,
	// each OKI 0.10): jt03's mixed snd + each OKI x 3/2, saturated.
	wire signed [17:0] oki0_ext = {{4{oki1_snd[13]}}, oki1_snd};
	wire signed [17:0] oki1_ext = {{4{oki2_snd[13]}}, oki2_snd};
	wire signed [17:0] oki0_g   = oki0_ext + (oki0_ext >>> 1); // x 3/2 (was 3/8 -- measured 8-13dB quiet vs MAME's real OKI:FM balance)
	wire signed [17:0] oki1_g   = oki1_ext + (oki1_ext >>> 1);
	// Afega routes: YM2151 0.15, its OKI 0.70 (stagger1); firehawk's two OKIs
	// 1.0 each, no FM.
	// (2026-12-03, NMK-45's open item) Both YM2151 outputs go to MAME's mono
	// speaker, so the FM term is 0.15 x (L+R) in jt51's 16-bit units, which
	// match ymfm's (NMK-45). The OKI term was 2.75 x `sound`, taking the
	// 14-bit four-voice sum as full scale; MAME's full scale is ONE voice
	// (okim6295.cpp: the 12-bit signal / 2048), and jt6295 keeps each voice at
	// 12 bits, so route r is r x 16. Old: FM -1.6 dB, OKI -12.2 dB. Fitting the
	// October board recordings to MAME's isolated sources gave FM -2.4..-2.8,
	// OKI -12.1..-12.4 dB (a ~1 dB capture loss in common), the same in
	// every band from 80 Hz to 12 kHz -- NMK-44's x3/8 mistake again.
	// Now: FM (L+R) x 0.1484 (1/8 + 1/64 + 1/128, -0.09 dB), OKI x 11.25
	// for 0.70 (+0.04 dB) and x 16 for firehawk/spec2k's 1.0. MAME clips these
	// mixes <0.1% of the time (attract), so the saturation below does too.
	wire signed [16:0] ym51_sum  = {ym51_l[15], ym51_l} + {ym51_r[15], ym51_r};
	wire signed [19:0] ym51_sx   = {{3{ym51_sum[16]}}, ym51_sum};
	wire signed [19:0] ym51_g    = (ym51_sx >>> 3) + (ym51_sx >>> 6) + (ym51_sx >>> 7);   // (l+r) x 0.1484
	wire signed [19:0] oki0_x    = {{6{oki1_snd[13]}}, oki1_snd};
	wire signed [19:0] oki1_x    = {{6{oki2_snd[13]}}, oki2_snd};
	wire signed [19:0] oki0_ga   = g_fh_snd ? (oki0_x <<< 4) : ((oki0_x <<< 3) + (oki0_x <<< 1) + oki0_x + (oki0_x >>> 2)); // x16 / x11.25
	wire signed [19:0] oki1_ga   = oki1_x <<< 4;   // only firehawk/spec2k have a second OKI here
	wire signed [19:0] afega_sum = ym51_g + oki0_ga + oki1_ga;
	// (2026-12-03) gunnailb and the Comad boards had the same x 2.75 OKI
	// gain. gunnailb's OKI (route 0.80) sits beside gunnail's YM2203 path,
	// whose OKI 0.10 = x 3/2 was board-measured against MAME (NMK-44's fix):
	// 15 per route unit, so 0.80 -> x 12 (was -12.8 dB against the FM). The
	// Comad boards (ssmissin, airattck, twinactn, dolmen, puzlwrld) have one
	// OKI at 1.0 and nothing else: x 16, MAME's own level, where x 2.75 left
	// them 15.3 dB quiet. MAME's attract never clips on these (ssmissin peak
	// 21696, twinactn 10223).
	wire signed [19:0] oki0_g12  = (oki0_x <<< 3) + (oki0_x <<< 2);   // x12
	wire signed [19:0] oki0_g16  = oki0_x <<< 4;                      // x16
	// Family E: YM3812 1.0 + OKI 0.40 (Seibu boards: opl + OKI x 3/2);
	// gunnailb: YM2203 (gunnail's routes) + OKI 0.80 (x 2.75); tomagic:
	// YM3812 0.50 + OKI 0.50 (opl/2 + OKI x 2).
	wire signed [17:0] opl_ext   = {{2{opl_snd[15]}}, opl_snd};
	wire signed [17:0] oki0_gs   = oki0_ext + (oki0_ext <<< 1); // x3: the Seibu boards' OKI (route 0.40) measured ~6 dB low at x3/2 on the board (mustangb/acrobatmbl vs MAME)
	// Every term is a signed wire of its own: an unsigned operand (a
	// concatenation) anywhere in the ternary chain makes Verilog evaluate
	// the whole expression unsigned, and an arithmetic shift inside it
	// becomes a logical one (tomagic's OPL/2 pinned the mix at +19000).
	wire signed [17:0] opl_half  = opl_ext >>> 1;
	wire signed [17:0] oki0_g2   = oki0_ext <<< 1;
	// YM2203 FM + SSG: MAME routes FM 1.20 and each SSG channel 0.50 at a
	// 16382 full scale = 255 x 26.8 FM units -> x27.
	wire signed [17:0] ym_psg_ext = {8'd0, ym_psg};
	wire signed [17:0] ym03_ext  = {{2{ym_fm[15]}}, ym_fm} + (ym_psg_ext <<< 5) - (ym_psg_ext <<< 2) - ym_psg_ext;
	wire signed [17:0] other_sum = g_seibu ? (opl_ext + oki0_gs) :
	                               g_tomagic ? (opl_half + oki0_g2) :
	                               (ym03_ext + oki0_g + oki1_g);
	wire signed [19:0] other_sx  = {{2{other_sum[17]}}, other_sum};
	wire signed [19:0] ym03_sx   = {{2{ym03_ext[17]}}, ym03_ext};
	wire signed [19:0] audio_sum = g_afega    ? afega_sum :
	                               g_gunnailb ? (ym03_sx + oki0_g12) :
	                               g_comad    ? oki0_g16 :   // no FM chip on this board at all: the single OKI alone, at its own 1.0 MAME route
	                               other_sx;
	wire signed [15:0] audio_mix =
		(audio_sum > 20'sd32767)  ? 16'sd32767  :
		(audio_sum < -20'sd32768) ? -16'sd32768 :
		audio_sum[15:0];
	// Muted while paused -- see the pause port's own comment.
	// (2026-12-02) The OKIs' clock enables are gated by pause as well, so a
	// sample that was playing resumes where it stopped instead of running
	// on, muted, to its end while the game is paused.
	assign audio_l = pause ? 16'sd0 : audio_mix;
	assign audio_r = pause ? 16'sd0 : audio_mix;
	assign dbg_oki0_snd = oki1_snd;
	assign dbg_oki1_snd = oki2_snd;

	// ------------------------------------------------------------------
	// Protection MCU (NMK-215/TMP90840, NMK-110/113/TMP91640) —
	// nmk_prot_core.sv on clk_sys + prot_cen. Boot ROM: $readmemh at
	// HW_ROMS=0; at HW_ROMS=1 written into its on-chip array from the
	// ioctl stream (the 8 or 16 KB at BASE_BYTE_PROT) while the core is
	// in reset. Held in reset on the boards without one.
	// ------------------------------------------------------------------
	wire nmk214_cfg_we;
	wire [7:0] nmk214_cfg_data;
	assign dbg_nmk214_cfg_we   = nmk214_cfg_we;
	assign dbg_nmk214_cfg_data = nmk214_cfg_data;

	// Protection firmware load (2026-09-11). The firmware used to be copied
	// into the MCU's on-chip array straight from the ioctl stream, keyed on
	// game_sel's BASE_BYTE_PROT — but on the board game_sel is not known
	// yet while the ROM streams in (the .mra <switches> block, ioctl index
	// 254, arrives separately), so tdragon1/hachamf got their firmware
	// copied from gunnail's offset (a slice of their BG tiles) and sat
	// black and silent while the hardware sim, whose game id is a build
	// parameter, played. The firmware is now read back from SDRAM after
	// reset — 8/16 KB over the port-3 arbiter, ~2.5 ms at most — with the
	// 68000 and the MCU held in reset until it is in; the NMK004 boots
	// meanwhile and just waits for its first command, as it does in MAME
	// when the 68000 is slower to start.
	reg        pl_run = 1'b0, pl_done = 1'b0, pl_req = 1'b0, pl_gap = 1'b0;
	reg [12:0] pl_idx;
	reg        pl_lo_written;
	wire [15:0] pl_word;
	wire        pl_word_valid;
	wire        prot_loading = HW_ROMS && (has_prot | g_tharrierb) && !pl_done; // tharrierb loads the MC68705R3 image through the same machine
	wire        pl_last = (pl_idx == PROT_ROM_BYTES_M1[13:1]);
	always @(posedge clk_sys) begin
		if (reset) begin
			pl_run <= 1'b0; pl_done <= 1'b0; pl_req <= 1'b0; pl_gap <= 1'b0; pl_idx <= 13'd0; pl_lo_written <= 1'b0;
		end else if (!pl_done && !pl_run) begin
			pl_run <= 1'b1; pl_idx <= 13'd0; pl_req <= 1'b1; pl_gap <= 1'b0; pl_lo_written <= 1'b0;
		end else if (pl_run) begin
			if (pl_gap) begin
				pl_gap <= 1'b0; pl_req <= 1'b1;
			end else if (pl_req & pl_word_valid) begin
				// two byte writes per word: the low stream byte (even
				// offset) now, the high one (odd) on the next clock — the
				// arbiter's registered i_dout holds the word meanwhile
				pl_req <= 1'b0; pl_lo_written <= 1'b1;
			end else if (pl_lo_written) begin
				pl_lo_written <= 1'b0;
				if (pl_last) begin pl_run <= 1'b0; pl_done <= 1'b1; end
				else begin pl_idx <= pl_idx + 13'd1; pl_gap <= 1'b1; end
			end
		end
	end
	wire        prot_rom_we    = HW_ROMS && pl_run && ((pl_req & pl_word_valid) | pl_lo_written);
	wire [13:0] prot_rom_waddr = {pl_idx, pl_lo_written};
	wire [7:0]  prot_rom_wdata = pl_lo_written ? pl_word[15:8] : pl_word[7:0];

	wire [9:0] vt_hcount, vt_vcount;
	wire prot_halt_raw;
	wire [15:0] prot_dbg_pc;
	wire        prot_dbg_valid;
	// NMK-215/113/110 protection MCU (TLCS-90): never present on Afega
	// boards (see INCLUDE_NMK). halt_68k MUST stub low — a stuck-high
	// stub would freeze the 68000 of every game on this rbf.
	generate
	if (INCLUDE_NMK) begin : g_prot_mcu
		nmk_prot_core #(
			.BOOT_ROM_FILE(PROT_BOOT_FILE),
			.ROM_SIZE(16384), .RAM_BASE(16'hfdc0), .RAM_SIZE(512),
			.USE_CEN(1)
		) prot_mcu (
			.clk(clk_sys), .cen(prot_cen), .reset(reset | ~has_prot | prot_loading),
			.p7_ext_en_i(g_hachamf), .p7_ext_val_i(8'h0C), // NMK-113 selects its Hacha Mecha Fighter codepath by this port-7 constant
			.rom_we(prot_rom_we), .rom_waddr(prot_rom_waddr), .rom_wdata(prot_rom_wdata),
			.bus_addr(prot_addr), .bus_rd(prot_rd), .bus_wr(prot_wr),
			.bus_wdata(prot_wdata), .bus_rdata(prot_rdata),
			.vpos_div4(vt_vcount[9:2]),
			.halt_68k(prot_halt_raw),
			.nmk214_cfg_we(nmk214_cfg_we), .nmk214_cfg_data(nmk214_cfg_data),
			.dbg_pc(prot_dbg_pc), .dbg_valid(prot_dbg_valid),
			.dbg_hl(dbg_prot_hl), .dbg_a(dbg_prot_a), .dbg_de(dbg_prot_de), .dbg_iy(dbg_prot_iy),
			.dbg_int_ram_at_hl(dbg_prot_int_ram_at_hl),
			.ss_freeze(mcu_freeze & has_prot), .ss_frozen(prot_ss_frozen),
			.ss_addr(ss_addr[9:0]), .ss_wr(ss_w & ss_sel_prot), .ss_wdata(ss_wdata), .ss_rdata(ss_prot_rdata)
		);
	end else begin : g_prot_mcu_off
		assign prot_ss_frozen  = 1'b1;
		assign ss_prot_rdata   = 16'h0000;
		assign prot_addr       = 20'd0;
		assign prot_rd         = 1'b0;
		assign prot_wr         = 1'b0;
		assign prot_wdata      = 8'h00;
		assign prot_halt_raw   = 1'b0;
		assign nmk214_cfg_we   = 1'b0;
		assign nmk214_cfg_data = 8'h00;
		assign prot_dbg_pc            = 16'd0;
		assign prot_dbg_valid         = 1'b0;
		assign dbg_prot_hl            = 16'd0;
		assign dbg_prot_a             = 8'h00;
		assign dbg_prot_de            = 16'd0;
		assign dbg_prot_iy            = 16'd0;
		assign dbg_prot_int_ram_at_hl = 8'h00;
	end
	endgenerate
	assign halt_68k = prot_halt_raw & has_prot;

	// Shared-bus read mux (byte) and the ready/stall logic.
	reg [15:0] prot_rdata16;
	always @(*) begin
		if (prot_sel_rom)          prot_rdata16 = prot_rom_word;
		else if (prot_sel_mainram) prot_rdata16 = prot_mainram_dout;
		else if (prot_sel_palette) prot_rdata16 = prot_palette_dout;
		else if (prot_sel_bgvram)  prot_rdata16 = prot_bgvram_dout;
		else if (prot_sel_txvram)  prot_rdata16 = prot_txvram_dout;
		else if (prot_sel_nmk004_r) prot_rdata16 = {8'h00, nmk004_to_host_latch};
		else if (prot_sel_in0)     prot_rdata16 = HW_ROMS ? in0_i  : 16'hFFFF;
		else if (prot_sel_in1)     prot_rdata16 = HW_ROMS ? in1_i  : 16'hFFFF;
		else if (prot_sel_dsw1)    prot_rdata16 = (HW_ROMS || (SIM_DSW != 0)) ? dsw1_i : 16'hFFFF;
		else if (prot_sel_dsw2)    prot_rdata16 = (HW_ROMS || (SIM_DSW != 0)) ? dsw2_i : 16'hFFFF;
		else                       prot_rdata16 = 16'hFFFF;
	end
	assign prot_rdata = prot_addr[0] ? prot_rdata16[7:0] : prot_rdata16[15:8];

	wire prot_rd_ready =
		prot_sel_rom     ? prot_rom_ready :
		prot_sel_mainram ? prot_mainram_ready :
		prot_sel_palette ? prot_palette_ready :
		prot_sel_bgvram  ? prot_bgvram_ready :
		prot_sel_txvram  ? prot_txvram_ready : 1'b1;
	// A write is "done" once the granted RAM-port write (or a register
	// write, always granted) has happened in this CPU cycle.
	wire prot_wr_granted_now =
		prot_sel_mainram ? mainram_prot_grant :
		prot_sel_palette ? palette_prot_grant :
		prot_sel_bgvram  ? bgvram_prot_grant :
		prot_sel_txvram  ? txvram_prot_grant : 1'b1;
	always @(posedge clk_sys) begin
		if (reset | prot_cen) prot_wr_done <= 1'b0;
		else if (prot_wr & prot_wr_granted_now) prot_wr_done <= 1'b1;
	end
	assign prot_stall = HW_ROMS ? ((prot_rd & ~prot_rd_ready) | (prot_wr & ~prot_wr_done & ~prot_wr_granted_now)) : 1'b0;

	// ------------------------------------------------------------------
	// Task Force Harrier (2026-09-12): inputs and the MCU simulation.
	// tharrier_map reads IN0 active HIGH, IN1 through the (undumped) MCU
	// — word reads return ~IN1 (start/coin bits, active high on the
	// bus), byte reads of the upper byte return a 15-entry sequence
	// (tharrier_mcu_r), except at two program counters (the move.b
	// $080002,d1 at 0x8A4 and 0x8C8 — MAME keys on the PC after the
	// instruction, 0x8AA/0x8CE) where they return main RAM word 0x9064
	// ORed with 0x20/0x60 and leave the sequence alone — and IN2 at
	// 0x080202 (active high joysticks/buttons). The core's inputs use
	// the family's standard active-low layout; the three ports are
	// rebuilt from them here.
	// ------------------------------------------------------------------
	wire [15:0] in0_eff = HW_ROMS ? in0_i : 16'hFFFF;
	wire [15:0] in1_eff = HW_ROMS ? in1_i : 16'hFFFF;
	wire [15:0] th_in0 = {1'b1, 10'd0, ~in0_eff[4:0]};                            // bit 15 "MCU status" (IPT_CUSTOM, active low: idle 1 — the boot loop at 0x88E waits for it), coin1, coin2, service, start1, start2
	// NMK-23b: this concatenation was 17 bits wide assigned to a 16-bit wire
	// (verilator WIDTHTRUNC), so the MSB was dropped and every field above it
	// sat one bit too high -- IPT_START2 "in game" landed on bit 9 instead of
	// MAME's 0x0100 (bit 8), so player 2 could not join mid-game. Widths now
	// sum to exactly 16 and the layout matches tharrier's IN1 as MAME returns
	// it (~IN1): bit0 START1, bit1 START2, bit5 COIN2, bit7 COIN1, bit8 START2.
	wire [15:0] th_in1 = {7'd0, ~in0_eff[4], ~in0_eff[0], 1'b0, ~in0_eff[1], 3'd0, ~in0_eff[4], ~in0_eff[3]};
	wire [15:0] th_in2 = {1'b0, ~in1_eff[11], ~in1_eff[10], ~in1_eff[9], ~in1_eff[8], ~in1_eff[13], ~in1_eff[12], 1'b0,
	                      ~in1_eff[6], ~in1_eff[3], ~in1_eff[2], ~in1_eff[1], ~in1_eff[0], ~in1_eff[5], ~in1_eff[4], 1'b0};
	// manybloc: every input bit IP_ACTIVE_HIGH. IN0 (0x080000) carries no
	// input at all -- 0x7fff is IPT_UNUSED (active high, so 0) and bit 15
	// an active-low IPT_UNKNOWN ("VBLANK ? Check code at 0x005640") that
	// MAME leaves idle-high, so the port is the constant 0x8000. IN1
	// (0x080002) is tharrier's own IN2 bit order with the four spare
	// corners filled in: start1/coin1/start2/coin2 at bits 0/7/8/15.
	wire [15:0] mb_in0 = 16'h8000;
	wire [15:0] mb_in1 = {~in0_eff[1], ~in1_eff[11], ~in1_eff[10], ~in1_eff[9], ~in1_eff[8], ~in1_eff[13], ~in1_eff[12], ~in0_eff[4],
	                      ~in0_eff[0], ~in1_eff[3],  ~in1_eff[2],  ~in1_eff[1], ~in1_eff[0], ~in1_eff[5],  ~in1_eff[4], ~in0_eff[3]};

	// ------------------------------------------------------------------
	// tharrierb's MC68705R3 (2026-09-14). Unlike tharrier's own
	// undumped/simulated MCU above, this bootleg's chip is fully dumped,
	// so the game runs against the real thing: rtl/m68705/m68705_core.sv
	// (jotego's jt6805 plus this project's peripheral wrapper), verified
	// instruction-for-instruction against MAME's m6805 -- see
	// sim/rtl/m68705 and docs/tier7-tharrierb.md.
	//
	// The 68000 side is tharrierb_state's own four registers:
	//   0x080000 r  mcu_status_r  -- bit 15 set, nothing else
	//   0x080002 r  mcu_data_r    -- Port A in the msb, Port B in the lsb
	//   0x080010 w  mcu_control_w -- bit 0 low asserts the MCU's IRQ pin
	//   0x080012 w  mcu_data_w    -- the byte Port B reads back
	// and the MCU's Port D is a 5-way input mux selected by Port C[2:0]:
	// 0 DSW1, 1 DSW2, 2 BUTTONS, 3 P1, 4 P2, anything else 0. Every bit of
	// all five is IP_ACTIVE_HIGH, so they are built from this family's own
	// active-low inputs by inversion.
	//
	// Clock: XTAL(4'915'200)/2 = 2.4576 MHz, which is jt6805's `cen` (it
	// wants the crystal, 4x the E-pin rate). 6144/100000 x 40 MHz.
	// ------------------------------------------------------------------
	wire [7:0] mcu_porta_out, mcu_portb_out, mcu_portc_out;
	wire [11:0] mcu_dbg_pc;
	wire        mcu_dbg_valid;
	wire [7:0]  mcu_dbg_data;
	// The TLCS-90 protection trace ports carry the MC68705R3's bus instead on
	// tharrierb, which has no TLCS-90 at all -- so sim/rtl/gunnail_mg's own
	// <game>_prot.trace is the MCU's write trace there.
	assign dbg_prot_pc    = g_tharrierb ? {4'd0, mcu_dbg_pc} : prot_dbg_pc;
	assign dbg_prot_valid = g_tharrierb ? mcu_dbg_valid : prot_dbg_valid;
	reg  [7:0] mcu_in_latch = 8'h00;
	reg        mcu_irq_n    = 1'b1;
	always @(posedge clk_sys) begin
		if (reset) begin
			mcu_in_latch <= 8'h00;
			mcu_irq_n    <= 1'b1;
		end else if (ss_misc_w & (ss_mi == 7'd31)) begin
			mcu_in_latch <= ss_wdata[15:8]; mcu_irq_n <= ss_wdata[0];
		end else begin
			if (sel_mcu_dataw & cpu_write & ~LDSn) mcu_in_latch <= oEdb[7:0];
			if (sel_mcu_ctrl  & cpu_write & ~LDSn) mcu_irq_n    <= oEdb[0];
		end
	end
	// tharrierb's own INPUT_PORTS, all IP_ACTIVE_HIGH:
	//   P1/P2  bit1 B1, bit2 B2, bit3 right, bit4 left, bit5 down, bit6 up
	//   BUTTONS bit1 start2, bit2 start1, bit4 coin1, bit5 coin2
	wire [7:0] thb_p1      = {1'b0, ~in1_eff[3], ~in1_eff[2], ~in1_eff[1], ~in1_eff[0], ~in1_eff[5], ~in1_eff[4], 1'b0};
	wire [7:0] thb_p2      = {1'b0, ~in1_eff[11], ~in1_eff[10], ~in1_eff[9], ~in1_eff[8], ~in1_eff[13], ~in1_eff[12], 1'b0};
	wire [7:0] thb_buttons = {2'b00, ~in0_eff[1], ~in0_eff[0], 1'b0, ~in0_eff[3], ~in0_eff[4], 1'b0};
	wire [7:0] thb_dsw1    = (HW_ROMS || (SIM_DSW != 0)) ? dsw1_i[7:0] : 8'h00;
	wire [7:0] thb_dsw2    = (HW_ROMS || (SIM_DSW != 0)) ? dsw2_i[7:0] : 8'h00;
	reg  [7:0] mcu_portd_in;
	always @(*) case (mcu_portc_out[2:0])
		3'd0:    mcu_portd_in = thb_dsw1;
		3'd1:    mcu_portd_in = thb_dsw2;
		3'd2:    mcu_portd_in = thb_buttons;
		3'd3:    mcu_portd_in = thb_p1;
		3'd4:    mcu_portd_in = thb_p2;
		default: mcu_portd_in = 8'h00;
	endcase
	reg [16:0] mcu_cen_acc = 17'd0;
	reg        mcu_cen = 1'b0;
	always @(posedge clk_sys) begin
		if (mcu_cen_acc + 17'd6144 >= 17'd100000) begin mcu_cen_acc <= mcu_cen_acc + 17'd6144 - 17'd100000; mcu_cen <= 1'b1; end
		else begin mcu_cen_acc <= mcu_cen_acc + 17'd6144; mcu_cen <= 1'b0; end
	end
	generate
	if (INCLUDE_NMK) begin : g_m68705
		m68705_core #(.ROM_FILE(M68705_ROM_FILE), .HW_ROMS(HW_ROMS)) u_mcu (
			.clk(clk_sys), .cen(mcu_cen & g_tharrierb), .reset(reset | ~g_tharrierb | prot_loading),
			.rom_we(prot_rom_we & g_tharrierb), .rom_waddr(prot_rom_waddr[11:0]), .rom_wdata(prot_rom_wdata),
			.irq_n(mcu_irq_n),
			.porta_out(mcu_porta_out), .portb_out(mcu_portb_out), .portb_in(mcu_in_latch),
			.portc_out(mcu_portc_out), .portd_in(mcu_portd_in),
			.dbg_pc(mcu_dbg_pc), .dbg_valid(mcu_dbg_valid), .dbg_data(mcu_dbg_data), .dbg_porta()
		);
	end else begin : g_m68705_off
		assign mcu_dbg_pc    = 12'd0;
		assign mcu_dbg_valid = 1'b0;
		assign mcu_dbg_data  = 8'h00;
		assign mcu_porta_out = 8'h00;
		assign mcu_portb_out = 8'h00;
		assign mcu_portc_out = 8'h00;
	end
	endgenerate

	reg  [23:0] last_fetch_pc;
	always @(posedge clk_sys) if (cpu_read & FC1 & ~FC0) last_fetch_pc <= byte_addr;   // the most recent instruction-fetch address
	// mustangb3_map's 0x080006 ("gross hack. Protection?"): MAME keys on
	// m_maincpu->pc() == 0x416 / 0x64E — the address AFTER the reading
	// instruction (move.w $80006,D0 at 0x410 / 0x648, six bytes each; the
	// boot loops there until the word equals ROM $640 = 0x9000, then ROM
	// $3E7C = 0x548D); a third loop at 0x666 wants 0, which is the default.
	// The windows include the following opcode word (0x416 / 0x64E): the
	// 68000 prefetches it before the data read, so last_fetch_pc is that
	// address at read time (the tharrier windows have the same shape; a
	// window ending at 0x416 left the boot spinning at 0x410-0x41C).
	wire sel_mb3_prot = g_mustangb3 & (byte_addr[23:1] == 23'h040003);
	wire [15:0] mb3_prot_val = ((last_fetch_pc >= 24'h000410) && (last_fetch_pc < 24'h000418)) ? 16'h9000 :
	                           ((last_fetch_pc >= 24'h000648) && (last_fetch_pc < 24'h000650)) ? 16'h548D : 16'h0000;
	// Family E (2026-09-14) protection reads and the acrobatmbl ROM patch:
	//   tdragonb_prot_r: 0x044022 reads 0x0003 ("no sprites without this");
	//   tdragonb3: that read is unmapped (MAME's unmap value 0) and
	//   0x060000-0x060021 read 0x00EE ("no sprites in attract mode without
	//   this", routine at PC 0x260); init_acrobatmbl patches the two jumps
	//   into the PIC's RAM at 0x6C6/0x6D2 (rom[0x6c8/2] = 0, [0x6ca/2] =
	//   0x2d84, [0x6d4/2] = 0, [0x6d6/2] = 0x3510) — applied to the word
	//   the 68000 reads, the .mra streams the raw file.
	wire sel_tdb_prot  = g_tdragonb & (byte_addr[23:1] == 23'h022011);
	wire sel_tdb3_ee   = g_tdragonb3 & (byte_addr[23:6] == 18'h01800) & (byte_addr[5:1] <= 5'd16); // words 0x060000-0x060020
	wire sel_ambl_patch = g_acrobatmbl & ((byte_addr[23:1] == 23'h000364) || (byte_addr[23:1] == 23'h000365) || (byte_addr[23:1] == 23'h00036A) || (byte_addr[23:1] == 23'h00036B));
	wire [15:0] ambl_patch_val = (byte_addr[23:1] == 23'h000365) ? 16'h2D84 : (byte_addr[23:1] == 23'h00036B) ? 16'h3510 : 16'h0000;
	wire th_pc_8aa = (last_fetch_pc >= 24'h0008A4) && (last_fetch_pc < 24'h0008AC);
	wire th_pc_8ce = (last_fetch_pc >= 24'h0008C8) && (last_fetch_pc < 24'h0008D0);
	reg  [3:0]  th_prot_count;
	function automatic [7:0] th_to_main(input [3:0] i);
		case (i)
			4'd0: th_to_main = 8'h82; 4'd1: th_to_main = 8'hc7; 4'd2: th_to_main = 8'h00; 4'd3: th_to_main = 8'h2c;
			4'd4: th_to_main = 8'h6c; 4'd5: th_to_main = 8'h00; 4'd6: th_to_main = 8'h9f; 4'd7: th_to_main = 8'hc7;
			4'd8: th_to_main = 8'h00; 4'd9: th_to_main = 8'h29; 4'd10: th_to_main = 8'h69; 4'd11: th_to_main = 8'h00;
			4'd12: th_to_main = 8'h8b; 4'd13: th_to_main = 8'hc7; default: th_to_main = 8'h00;
		endcase
	endfunction
	wire [7:0] th_mcu_val = th_pc_8aa ? (mainram_dout[7:0] | 8'h20) :
	                        th_pc_8ce ? (mainram_dout[7:0] | 8'h60) : th_to_main(th_prot_count);
	wire th_mcu_rd = g_tharrier & sel_in1 & cpu_read & ~UDSn & LDSn;
	reg  th_mcu_rd_d;
	always @(posedge clk_sys) begin
		th_mcu_rd_d <= th_mcu_rd;
		if (reset) th_prot_count <= 4'd0;
		else if (ss_misc_w & (ss_mi == 7'd22)) th_prot_count <= ss_wdata[3:0];
		else if (th_mcu_rd_d & ~th_mcu_rd & ~th_pc_8aa & ~th_pc_8ce) th_prot_count <= (th_prot_count == 4'd14) ? 4'd0 : th_prot_count + 4'd1;
	end

	// ------------------------------------------------------------------
	// Task Force Harrier's Z80 sound board: T80 at 4.9152 MHz, program
	// ROM 0x0000-0xBFFF (the NMK004-program slot of the SDRAM image,
	// through its own byte cache), RAM 0xC000-0xC7FF, 0xF000 soundlatch
	// (read) / soundlatch2 (write), OKIs at 0xF400/0xF500, their bank
	// registers at 0xF600/0xF700, the YM2203 on I/O ports 0/1 (its IRQ
	// is the Z80's INT). Held in reset on every other board.
	// ------------------------------------------------------------------
	// Family E (2026-09-14): the Seibu Sound System board (seibu_sound_map:
	// ROM 0000-1FFF, RAM 2000-27FF, the seibu_sound register block at
	// 4000-401F (rtl/seibu/seibu_sound.sv: latches, IM0 vector
	// arbitration RST10 = YM3812 / RST18 = the 68000's word write at +0x1E,
	// ROM bank), OKI at 6000, the 32 KB bank window 8000-FFFF = file
	// 0x8000-0xFFFF (bank 0) or 0x0000-0x7FFF (bank 1: MAME's ROM_COPY));
	// and the macross2-style board of gunnailb/tomagic (ROM 0000-7FFF,
	// 0x4000 bank window 8000-BFFF from the 0x20000 file, RAM C000-DFFF,
	// I/O: 00 bank, 02/03 the FM chip (gunnailb YM2203 = jt03, tomagic
	// YM3812 = jtopl2), 06 soundlatch read / soundlatch2 write; the latch's
	// data-pending flag is the NMI, the FM chip's IRQ the INT).
	reg [16:0] z80_acc = 17'd0;
	reg        z80_cen = 1'b0;
	wire [16:0] z80_inc = (g_afega | g_comad) ? 17'd10000 : (g_mustangb3 | g_mustangb | g_tdragonb) ? 17'd8949 :
	                      (g_acrobatmbl | g_hachamfb2) ? 17'd10000 : (g_strahljbl | g_tomagic | g_manybloc) ? 17'd7500 : g_gunnailb ? 17'd15000 : 17'd12288;
	                      // afega XTAL(4 MHz); mustangb3/mustangb/tdragonb: 14.31818/4 = 3.5795 MHz; acrobatmbl/hachamfb2 4 MHz; strahljbl/tomagic/manybloc 3 MHz; gunnailb 6 MHz; tharrier 4.9152 MHz (/40 MHz, per 100000)
	always @(posedge clk_sys) begin
		if (z80_acc + z80_inc >= 17'd100000) begin z80_acc <= z80_acc + z80_inc - 17'd100000; z80_cen <= 1'b1; end
		else begin z80_acc <= z80_acc + z80_inc; z80_cen <= 1'b0; end
	end
	wire [15:0] z80_a;
	wire [7:0]  z80_do;
	reg  [7:0]  z80_di;
	wire        z80_mreq_n, z80_iorq_n, z80_rd_n, z80_wr_n, z80_m1_n;
	wire        z80_reset_n = ~reset & g_z80snd;
	wire        z80_mem_we = ~z80_mreq_n & ~z80_wr_n;
	wire        z80_mem_re = ~z80_mreq_n & ~z80_rd_n;
	wire        z80_io_we  = ~z80_iorq_n & ~z80_wr_n;
	wire        z80_io_re  = ~z80_iorq_n & ~z80_rd_n;
	// Five memory maps: tharrier_sound_map (mustangb3 too), afega_sound_map
	// (ROM 0-EFFF, RAM F000-F7FF, latch F800, YM2151 F808/9, OKI F80A),
	// firehawk_sound_map (RAM F000-FFFF with the latch at FFF0, the oki2
	// bank byte at FFF2, OKIs at FFF8 (chip 2) / FFFA (chip 1)); the
	// firehawk registers sit inside its RAM range and win on reads;
	// seibu_sound_map and the gunnailb/tomagic banked map (see above).
	// Comad Family F (ssmissin_sound_map): ROM 0000-7FFF, RAM 8000-87FF,
	// OKI bank select at a MEMORY write to 9000 (ssmissin_okibank_w,
	// data&3 — no I/O ports at all on this board), the OKI itself at
	// 9800, the soundlatch read at A000. No FM chip: the latch's own
	// data-pending flag drives the Z80's IRQ0 directly (IM1, no vector).
	wire        sel_z80_rom      = g_comad ? (z80_a < 16'h8000) : g_seibu ? ((z80_a < 16'h2000) || z80_a[15]) : g_afega ? (z80_a < 16'hF000) : (z80_a < 16'hC000);
	wire        sel_z80_ram      = g_comad ? ((z80_a >= 16'h8000) && (z80_a < 16'h8800)) : g_seibu ? ((z80_a >= 16'h2000) && (z80_a < 16'h2800)) :
	                               g_m2snd ? ((z80_a >= 16'hC000) && (z80_a < 16'hE000)) :
	                               g_afega ? (g_fh_snd ? (z80_a >= 16'hF000) : ((z80_a >= 16'hF000) && (z80_a < 16'hF800)))
	                                       : ((z80_a >= 16'hC000) && (z80_a < 16'hC800));
	wire        sel_z80_latch    = g_comad ? (z80_a == 16'hA000) : g_afega ? (z80_a == (g_fh_snd ? 16'hFFF0 : 16'hF800)) : ~g_seibu & ~g_m2snd & (z80_a == 16'hF000);
	wire        sel_z80_oki0     = g_comad ? (z80_a == 16'h9800) : g_seibu ? (z80_a == 16'h6000) : g_m2snd ? 1'b0 : g_afega ? (z80_a == (g_fh_snd ? 16'hFFFA : 16'hF80A)) : (z80_a == 16'hF400);
	wire        sel_z80_oki1     = g_afega ? (g_fh_snd && (z80_a == 16'hFFF8)) : ~g_seibu & ~g_m2snd & (z80_a == 16'hF500);
	wire        sel_z80_okibank0 = ~g_afega & ~g_seibu & ~g_m2snd & ~g_comad & (z80_a == 16'hF600);
	wire        sel_z80_okibank1 = ~g_afega & ~g_seibu & ~g_m2snd & ~g_comad & (z80_a == 16'hF700);
	wire        sel_z80_okibank_mem = g_comad & (z80_a == 16'h9000);              // ssmissin_okibank_w: a memory write (not an I/O port), data&3
	wire        sel_z80_ym51     = g_afega & ~g_fh_snd & (z80_a[15:1] == 15'h7C04);   // F808 (address) / F809 (data)
	wire        sel_z80_fhbank   = g_fh_snd & (z80_a == 16'hFFF2);                     // spec2k_oki1_banking_w
	wire        sel_z80_seibu    = g_seibu & (z80_a[15:5] == 11'h200);                 // 4000-401F
	wire        sel_io_ym        = g_m2snd ? (g_gunnailb & (z80_a[7:1] == 7'd1)) : ~g_seibu & (z80_a[7:1] == 7'd0); // the jt03: tharrier ports 0/1, gunnailb 2/3
	wire        sel_io_opl       = g_tomagic & (z80_a[7:1] == 7'd1);                   // tomagic: YM3812 on ports 2/3
	wire        sel_io_bank      = g_m2snd & (z80_a[7:0] == 8'h00);                    // macross2_audiobank_w
	wire        sel_io_latch     = g_m2snd & (z80_a[7:0] == 8'h06);                    // soundlatch (r) / soundlatch2 (w)
	// Program ROM byte address within the audiocpu region
	wire        seibu_bank_sel;
	reg  [2:0]  m2_bank = 3'd0;
	wire [16:0] z80_rom_phys = g_seibu ? {z80_a[15] & ~seibu_bank_sel, z80_a[14:0]} :
	                           (g_m2snd & z80_a[15]) ? {m2_bank, z80_a[13:0]} : {1'b0, z80_a};
	wire [7:0]  z80_rom_dout;
	wire        z80_rom_ready;
	wire        z80_wait_n = ~(sel_z80_rom & z80_mem_re & ~z80_rom_ready);
	// INT: the YM2203's IRQ (tharrier/mustangb3/gunnailb); afega: the sound
	// latch's data-pending flag OR the YM2151's IRQ (INPUT_MERGER_ANY_HIGH);
	// firehawk: the latch alone; Seibu: the board's RST10/RST18 arbitration;
	// tomagic: the YM3812's IRQ. data_pending: set by the 68000's write,
	// cleared by the Z80's read of the latch (gunnailb/tomagic: it is the NMI).
	reg  z80_latch_pending = 1'b0;
	wire ym51_irq_n, opl_irq_n, seibu_int_n;
	wire z80_int_n = g_comad ? ~z80_latch_pending : g_afega ? ~(z80_latch_pending | (~g_fh_snd & ~ym51_irq_n)) : g_seibu ? seibu_int_n : g_tomagic ? opl_irq_n : ym_chip_irq_n;
	wire z80_nmi_park, z80_sel_mon;
	wire [7:0] z80_mon_data;
	// NMK-43 (SandScrp's SS-21): on gunnailb/tomagic every command is an NMI,
	// and the park takes the first NMI entry while ss_freeze is up, so a
	// command's NMI landing there entered the monitor instead of the driver,
	// the latch was never read and the line stayed low: no edge again, no
	// command, no later park. While a savestate runs the latch is kept off the
	// line and the park NMI waits until the line has been high for 2048 clocks
	// (a pending command NMI enters the monitor by then and the park NMI is
	// never raised); a command still pending at the end gives a fresh edge.
	reg  [11:0] z80_park_arm = 12'd0;
	always @(posedge clk_sys)
		if (!ss_freeze) z80_park_arm <= 12'd0;
		else if (~&z80_park_arm) z80_park_arm <= z80_park_arm + 12'd1;
	wire z80_nmi_n = ~g_m2snd ? ~z80_nmi_park :
	                 ss_freeze ? ~(z80_nmi_park & (&z80_park_arm)) : ~z80_latch_pending;
	ss_z80_park z80_park (
		.clk(clk_sys), .cen(z80_cen), .reset_n(z80_reset_n),
		.park_req(ss_freeze), .parked(z80_parked), .resume(ss_resume),
		.a(z80_a), .m1_n(z80_m1_n), .mreq_n(z80_mreq_n), .iorq_n(z80_iorq_n), .rd_n(z80_rd_n), .wr_n(z80_wr_n), .wait_n(z80_wait_n),
		.dout(z80_do), .din_bus(z80_di),
		.nmi_park(z80_nmi_park), .sel_mon(z80_sel_mon), .mon_data(z80_mon_data),
		.ss_sel(ss_addr[0]), .ss_wr(ss_misc_w & (ss_mi[6:1] == 6'b010010)), .ss_wdata(ss_wdata), .ss_rdata(ss_z80_rdata)
	);
	T80s z80_cpu (
		.RESET_n(z80_reset_n), .CLK(clk_sys), .CEN(z80_cen & ~pause), .WAIT_n(z80_wait_n),
		.INT_n(z80_int_n), .NMI_n(z80_nmi_n), .BUSRQ_n(1'b1), .OUT0(1'b0),
		.DI(z80_di), .M1_n(z80_m1_n), .MREQ_n(z80_mreq_n), .IORQ_n(z80_iorq_n), .RD_n(z80_rd_n), .WR_n(z80_wr_n),
		.RFSH_n(), .HALT_n(), .BUSAK_n(), .A(z80_a), .DO(z80_do)
	);
	// 8 KB as two byte lanes so the savestate engine can move a word per
	// access (the Z80 side is unchanged: one registered read port).
	reg [7:0] z80_ram_e [0:4095]; // 2 KB (tharrier: C000-C7FF, afega: F000-F7FF, seibu: 2000-27FF), firehawk's 4 KB F000-FFFF or gunnailb/tomagic's 8 KB C000-DFFF
	reg [7:0] z80_ram_o [0:4095];
	reg [7:0] z80_ram_qe, z80_ram_qo;
	reg       z80_lane_r;
	wire [11:0] zr_a = ss_active ? ss_addr[11:0] : z80_a[12:1];
	always @(posedge clk_sys) begin
		if (ss_active) begin
			if (ss_wr & ss_sel_z80ram) begin z80_ram_e[zr_a] <= ss_wdata[7:0]; z80_ram_o[zr_a] <= ss_wdata[15:8]; end
		end else if (z80_mem_we & sel_z80_ram) begin
			if (z80_a[0]) z80_ram_o[zr_a] <= z80_do; else z80_ram_e[zr_a] <= z80_do;
		end
		z80_ram_qe <= z80_ram_e[zr_a];
		z80_ram_qo <= z80_ram_o[zr_a];
		z80_lane_r <= z80_a[0];
	end
	wire [7:0] z80_ram_q = z80_lane_r ? z80_ram_qo : z80_ram_qe;
	reg [7:0] soundlatch_data; // 68000 -> Z80 (tharrier: 0x08001F)
	wire      soundlatch_we = g_z80snd & ~g_seibu & sel_nmk004_w & cpu_write & ~LDSn;
	always @(posedge clk_sys) begin
		if (reset) soundlatch_data <= 8'h00;
		else if (ss_misc_w & (ss_mi == 7'd22)) soundlatch_data <= ss_wdata[15:8];
		else if (soundlatch_we) soundlatch_data <= oEdb[7:0];
		if (~z80_reset_n)                        z80_latch_pending <= 1'b0;
		else if (ss_misc_w & (ss_mi == 7'd21))   z80_latch_pending <= ss_wdata[0];
		else if (soundlatch_we)                  z80_latch_pending <= 1'b1;
		else if (z80_mem_re & sel_z80_latch & ~ss_active)     z80_latch_pending <= 1'b0;
		else if (z80_io_re & sel_io_latch & ~ss_active)       z80_latch_pending <= 1'b0;
		if (~z80_reset_n) m2_bank <= 3'd0;
		else if (ss_misc_w & (ss_mi == 7'd21)) m2_bank <= ss_wdata[4:2];
		else if (z80_io_we & sel_io_bank) m2_bank <= z80_do[2:0];
	end
	// Seibu Sound System glue (main_mustb_w: the 68000's word write at
	// +0x1E/0x1F of the I/O block, each byte lane as its strobe says).
	wire [7:0]  seibu_z80_din;
	wire        seibu_iack_active;
	wire [7:0]  seibu_iack_vector;
	wire        seibu_ym_we;
	wire        seibu_ym_a0;
	wire [7:0]  seibu_ym_wdata;
	wire [7:0]  opl_dout;
	// The data lanes are captured through the 68000's write cycle (each
	// lane as its strobe says, the other keeps its previous value: MAME's
	// mem_mask) and handed over as a one-clock strobe on the cycle's
	// trailing edge — a level would re-assert RST18 after an acknowledge
	// landing inside the write.
	wire        mustb_we_level = g_seibu & sel_nmk004_w & cpu_write;
	reg         mustb_we_d = 1'b0;
	reg  [15:0] mustb_data_r = 16'h0000;
	always @(posedge clk_sys) begin
		mustb_we_d <= mustb_we_level;
		if (ss_misc_w & (ss_mi == 7'd23)) mustb_data_r <= ss_wdata;
		else if (mustb_we_level) begin
			if (~LDSn) mustb_data_r[7:0]  <= oEdb[7:0];
			if (~UDSn) mustb_data_r[15:8] <= oEdb[15:8];
		end
	end
	// Seibu Sound System: Family E bootlegs only (see INCLUDE_NMK).
	// z80_int_n idles HIGH; iack_active low so the shared vector mux on
	// the Z80 data bus stays out of the way.
	generate
	if (INCLUDE_NMK) begin : g_seibu_snd
		seibu_sound seibu (
			.clk_sys(clk_sys), .reset(reset | ~g_seibu),
			.z80_addr(z80_a), .z80_dout(z80_do), .z80_sel(sel_z80_seibu), .z80_we(z80_mem_we), .z80_re(z80_mem_re),
			.z80_din(seibu_z80_din), .z80_m1_n(z80_m1_n), .z80_iorq_n(z80_iorq_n),
			.z80_iack_vector(seibu_iack_vector), .z80_iack_active(seibu_iack_active), .z80_int_n(seibu_int_n),
			.m68k_mustb_we(mustb_we_d & ~mustb_we_level), .m68k_mustb_data(mustb_data_r), .m68k_mustb_lds(1'b1), .m68k_mustb_uds(1'b1),
			.ym_cs(), .ym_we(seibu_ym_we), .ym_addr_sel(seibu_ym_a0), .ym_wdata(seibu_ym_wdata), .ym_rdata(opl_dout), .ym_irq_n(opl_irq_n),
			.bank_sel(seibu_bank_sel),
			.ss_wr(ss_misc_w & ((ss_mi == 7'd28) | (ss_mi == 7'd29) | (ss_mi == 7'd30))), .ss_sel(ss_mi[1:0]), .ss_wdata(ss_wdata), .ss_rdata(ss_seibu_rdata)   // words 28-30 (sel 0-2)
		);
	end else begin : g_seibu_snd_off
		assign ss_seibu_rdata     = 16'h0000;
		assign seibu_z80_din      = 8'hFF;
		assign seibu_iack_vector  = 8'h00;
		assign seibu_iack_active  = 1'b0;
		assign seibu_int_n        = 1'b1;
		assign seibu_ym_we        = 1'b0;
		assign seibu_ym_a0        = 1'b0;
		assign seibu_ym_wdata     = 8'h00;
		assign seibu_bank_sel     = 1'b0;
	end
	endgenerate
`ifdef VERILATOR
	// Family E bring-up counters (sim only)
	reg [31:0] fe_m1 = 0, fe_mustb = 0, fe_seibu_wr = 0, fe_opl_wr = 0, fe_oki_wr = 0, fe_iack = 0, fe_int_low = 0;
	reg [15:0] fe_pc_max = 0;
	always @(posedge clk_sys) begin
		if (z80_cen & ~z80_m1_n & ~z80_mreq_n & g_seibu) begin fe_m1 <= fe_m1 + 1; if (z80_a > fe_pc_max) fe_pc_max <= z80_a; end
		if (mustb_we_d & ~mustb_we_level) fe_mustb <= fe_mustb + 1;
		if (z80_cen & z80_mem_we & sel_z80_seibu) fe_seibu_wr <= fe_seibu_wr + 1;
		if (z80_cen & seibu_ym_we) fe_opl_wr <= fe_opl_wr + 1;
		if (z80_cen & z80_mem_we & sel_z80_oki0 & g_seibu) fe_oki_wr <= fe_oki_wr + 1;
		if (z80_cen & seibu_iack_active) fe_iack <= fe_iack + 1;
		if (z80_cen & ~seibu_int_n) fe_int_low <= fe_int_low + 1;
	end
	reg [15:0] fe_opl_peak = 0, fe_oki_peak = 0, fe_opl_mean_hi = 0;
	wire [15:0] fe_opl_abs = opl_snd[15] ? -opl_snd : opl_snd;
	wire [13:0] fe_oki_abs = oki1_snd[13] ? -oki1_snd : oki1_snd;
	always @(posedge clk_sys) begin
		if (fe_opl_abs > fe_opl_peak) fe_opl_peak <= fe_opl_abs;
		if ({2'd0, fe_oki_abs} > fe_oki_peak) fe_oki_peak <= {2'd0, fe_oki_abs};
		if (fe_tick == 26'h3FFFFFF) begin fe_opl_peak <= 0; fe_oki_peak <= 0; end
	end
	reg [15:0] fe_opl_pk2 = 0; reg [15:0] fe_opl_wr2 = 0, fe_oki_wr2 = 0, fe_iack2 = 0, fe_cmd2 = 0, fe_ym_wr2 = 0, fe_nmi2 = 0, fe_oki_pk2 = 0;
	reg signed [39:0] fe_opl_sum = 0, fe_oki_sum = 0;
	reg fe_lp_d = 0, fe_okiwe_d = 0, fe_ymwe_d = 0;
	reg [15:0] fe_pc_lo = 16'hFFFF, fe_pc_hi = 0, fe_ymrd2 = 0;
	always @(posedge clk_sys) begin
		fe_lp_d <= z80_latch_pending; fe_okiwe_d <= oki0_we_src; fe_ymwe_d <= ym_we_src;
		if (fe_opl_abs > fe_opl_pk2) fe_opl_pk2 <= fe_opl_abs;
		if ({2'd0, fe_oki_abs} > fe_oki_pk2) fe_oki_pk2 <= {2'd0, fe_oki_abs};
		fe_opl_sum <= fe_opl_sum + {{24{opl_snd[15]}}, opl_snd};
		fe_oki_sum <= fe_oki_sum + {{26{oki1_snd[13]}}, oki1_snd};
		if (z80_cen & opl_we) fe_opl_wr2 <= fe_opl_wr2 + 1;
		if (oki0_we_src & ~fe_okiwe_d) fe_oki_wr2 <= fe_oki_wr2 + 1;
		if (ym_we_src & ~fe_ymwe_d) fe_ym_wr2 <= fe_ym_wr2 + 1;
		if (z80_latch_pending & ~fe_lp_d) fe_nmi2 <= fe_nmi2 + 1;
		if (z80_cen & seibu_iack_active) fe_iack2 <= fe_iack2 + 1;
		if ((mustb_we_d & ~mustb_we_level) | (soundlatch_we & ~fe_lp_d)) fe_cmd2 <= fe_cmd2 + 1;
		if (z80_cen & ~z80_m1_n & ~z80_mreq_n) begin if (z80_a < fe_pc_lo) fe_pc_lo <= z80_a; if (z80_a > fe_pc_hi) fe_pc_hi <= z80_a; end
		if (z80_cen & z80_io_re & sel_io_ym) fe_ymrd2 <= fe_ymrd2 + 1;
		if (fe_tick[20:0] == 21'h1FFFFF && (g_seibu | g_m2snd)) begin
			$display("FAMILY_E tl %0d: opl peak %0d mean %0d, opl wr %0d, ym wr %0d rd %0d, oki wr %0d peak %0d mean %0d, iack %0d, nmi %0d, cmd %0d, bank %0d/%0d, int_n %0d, pc %04x-%04x, ym st %02x", fe_tick[25:21], fe_opl_pk2, fe_opl_sum >>> 21, fe_opl_wr2, fe_ym_wr2, fe_ymrd2, fe_oki_wr2, fe_oki_pk2, fe_oki_sum >>> 21, fe_iack2, fe_nmi2, fe_cmd2, seibu_bank_sel, m2_bank, z80_int_n, fe_pc_lo, fe_pc_hi, ym_chip_dout);
			fe_opl_pk2 <= 0; fe_opl_wr2 <= 0; fe_oki_wr2 <= 0; fe_iack2 <= 0; fe_cmd2 <= 0; fe_ym_wr2 <= 0; fe_nmi2 <= 0; fe_oki_pk2 <= 0; fe_opl_sum <= 0; fe_oki_sum <= 0; fe_pc_lo <= 16'hFFFF; fe_pc_hi <= 0; fe_ymrd2 <= 0;
		end
	end
	reg [25:0] fe_tick = 0;
	always @(posedge clk_sys) begin fe_tick <= fe_tick + 1; if (g_seibu && fe_tick == 26'h3FFFFFF) $display("FAMILY_E: z80 m1 %0d (pc max %04x), 68k sound cmds %0d, seibu reg writes %0d, opl writes %0d, oki writes %0d, iacks %0d, int-low cens %0d, opl peak %0d, oki peak %0d",
		fe_m1, fe_pc_max, fe_mustb, fe_seibu_wr, fe_opl_wr, fe_oki_wr, fe_iack, fe_int_low, fe_opl_peak, fe_oki_peak); end
	final if (g_seibu) $display("FAMILY_E: z80 m1 %0d (pc max %04x), 68k sound cmds %0d, seibu reg writes %0d, opl writes %0d, oki writes %0d, iacks %0d, int-low cens %0d",
		fe_m1, fe_pc_max, fe_mustb, fe_seibu_wr, fe_opl_wr, fe_oki_wr, fe_iack, fe_int_low);
`endif
	// YM3812 (jtopl2) — the same clock as its Z80 (14.318/4, 4, 3 MHz),
	// written straight from the Z80's own strobe (the standalone Tier 5
	// cores did the same: at a shared cen the strobe is at least one cen
	// wide and a repeated identical register write is harmless).
	wire opl_we   = rep_on ? rep_opl_we : g_seibu ? seibu_ym_we : (z80_io_we & sel_io_opl);
	wire opl_a0   = rep_on ? rep_a0     : g_seibu ? seibu_ym_a0 : z80_a[0];
	wire [7:0] opl_din = rep_on ? rep_data : z80_do;
	wire signed [15:0] opl_snd;
	// YM3812: Family E / tomagic only (see INCLUDE_NMK).
	generate
	if (INCLUDE_NMK) begin : g_opl2
		jtopl2 opl_chip (
			.rst(reset | ~g_opl), .clk(clk_sys), .cen(z80_cen),
			.din(opl_din), .addr(opl_a0), .cs_n(~opl_we), .wr_n(~opl_we),
			.dout(opl_dout), .irq_n(opl_irq_n), .snd(opl_snd), .sample()
		);
	end else begin : g_opl2_off
		assign opl_dout  = 8'hFF;
		assign opl_irq_n = 1'b1;
		assign opl_snd   = 16'sd0;
	end
	endgenerate
	// spec2k_oki1_banking_w: 0xFE = bank 0, 0xFF = bank 1 of the 0x80000 oki2 ROM
	reg fh_oki2_bank = 1'b0;
	always @(posedge clk_sys) begin
		if (~z80_reset_n) fh_oki2_bank <= 1'b0;
		else if (ss_misc_w & (ss_mi == 7'd21)) fh_oki2_bank <= ss_wdata[5];
		else if (z80_mem_we & sel_z80_fhbank) begin
			if (z80_do == 8'hFE) fh_oki2_bank <= 1'b0;
			else if (z80_do == 8'hFF) fh_oki2_bank <= 1'b1;
		end
	end
	// YM2151 (jt51) at XTAL(4 MHz): cen every 10 clk_sys, cen_p1 every 20;
	// one-clock write strobe from the Z80's memory write (the chip samples
	// wr_n every clock, and a stretched strobe would repeat the write).
	reg [4:0] ym51_div = 5'd0;
	always @(posedge clk_sys) ym51_div <= (ym51_div == 5'd19) ? 5'd0 : ym51_div + 5'd1;
	wire ym51_cen    = (ym51_div[3:0] == 4'd9) || (ym51_div == 5'd19); // 9 and 19
	wire ym51_cen_p1 = (ym51_div == 5'd19);
	wire ym51_we_raw = rep_on ? rep_y51_we : (z80_mem_we & sel_z80_ym51);
	reg  ym51_we_d = 1'b0;
	reg  ym51_wr_pulse = 1'b0;
	reg  [7:0] ym51_din_r;
	reg        ym51_a0_r;
	always @(posedge clk_sys) begin
		ym51_we_d <= ym51_we_raw;
		ym51_wr_pulse <= ym51_we_raw & ~ym51_we_d;
		if (ym51_we_raw & ~ym51_we_d) begin ym51_din_r <= rep_on ? rep_data : z80_do; ym51_a0_r <= rep_on ? rep_a0 : z80_a[0]; end
	end
	wire [7:0] ym51_dout;
	wire signed [15:0] ym51_l, ym51_r;
	// YM2151: Afega boards only (see INCLUDE_AFEGA). irq_n idles HIGH —
	// z80_int_n above is active low and ORs ~ym51_irq_n in, so a stuck-low
	// stub would wedge the Z80 of every game on the other rbf.
	generate
	if (INCLUDE_AFEGA) begin : g_ym51
		jt51 ym51_chip (
			.rst(reset | ~g_afega), .clk(clk_sys), .cen(ym51_cen), .cen_p1(ym51_cen_p1),
			.cs_n(1'b0), .wr_n(~ym51_wr_pulse), .a0(ym51_a0_r), .din(ym51_din_r), .dout(ym51_dout),
			.ct1(), .ct2(), .irq_n(ym51_irq_n), .sample(),
			.left(ym51_l), .right(ym51_r), .xleft(), .xright()
		);
	end else begin : g_ym51_off
		assign ym51_dout  = 8'hFF;
		assign ym51_irq_n = 1'b1;
		assign ym51_l     = 16'sd0;
		assign ym51_r     = 16'sd0;
	end
	endgenerate
	always @(*) begin
		if (z80_sel_mon)        z80_di = z80_mon_data;   // savestate monitor overlay
		else if (~z80_iorq_n) begin
			if (g_seibu)         z80_di = seibu_iack_active ? seibu_iack_vector : 8'hFF; // IM0: the RST vector on the bus during the acknowledge
			else if (g_m2snd)    z80_di = sel_io_latch ? soundlatch_data : sel_io_opl ? opl_dout : sel_io_ym ? ym_chip_dout : 8'h00; // unmapped ports read 0 (MAME's unmap value): gunnailb's Air Buster driver spins at 0x528 until port 4 (its absent OKI, noprw) reads no busy channel
			else                 z80_di = ym_chip_dout;
		end
		else if (sel_z80_seibu) z80_di = seibu_z80_din;
		else if (sel_z80_rom)   z80_di = z80_rom_dout;
		else if (sel_z80_latch) z80_di = soundlatch_data;
		else if (sel_z80_oki0)  z80_di = oki1_chip_dout;
		else if (sel_z80_oki1)  z80_di = oki2_chip_dout;
		else if (sel_z80_ym51)  z80_di = ym51_dout;
		else if (sel_z80_ram)   z80_di = z80_ram_q;
		else                    z80_di = 8'hFF;
	end
	generate
	if (!HW_ROMS) begin : g_z80_rom_sim
		reg [7:0] z80_rom [0:131071]; // firehawk's audiocpu region is 0x20000 (only the first 0xF000 bytes are mapped)
		initial if (AUDIOCPU_FILE != "") $readmemh(AUDIOCPU_FILE, z80_rom);
		assign z80_rom_dout  = z80_rom[z80_rom_phys];
		assign z80_rom_ready = 1'b1;
		assign p1_addr[7] = 24'd0; assign p1_req[7] = 1'b0;
	end else begin : g_z80_rom_hw
		oki_rom_cache z80_cache_inst (
			.base_word(BASE_WORD_NMK004),
			.clk(clk_sys), .reset(reset),
			.byte_addr({5'd0, z80_rom_phys}), .data(z80_rom_dout), .ready(z80_rom_ready), .stall(),
			.sd_addr(p1_addr[7]), .sd_req(p1_req[7]), .sd_busy(p1_busy[7]), .sd_valid(p1_valid[7]), .sd_dout(p1_dout[7]), .sd_dout_pair(p1_dout_pair[7])
		);
	end
	endgenerate

	// ------------------------------------------------------------------
	// cactus (2026-09-12): sabotenb's scrambled ROM data on a board with
	// no NMK-215 — MAME's init_nmk table decode is the NMK214 scheme with
	// the configs the NMK-215 sends sabotenb; they are written here after
	// reset instead (the same two-byte sequence the MCU produces).
	// ------------------------------------------------------------------
	reg [2:0] cac_cnt;
	reg       cac_we;
	reg [7:0] cac_data;
	always @(posedge clk_sys) begin
		cac_we <= 1'b0;
		if (reset) cac_cnt <= 3'd0;
		else if (cac_cnt != 3'd7) begin
			cac_cnt <= cac_cnt + 3'd1;
			if (cac_cnt == 3'd2) begin cac_we <= 1'b1; cac_data <= CACTUS_CFG_SPR; end
			if (cac_cnt == 3'd5) begin cac_we <= 1'b1; cac_data <= CACTUS_CFG_BG; end
		end
	end
	// gunnailb (2026-09-14): gunnail's scrambled GFX data with no NMK-215
	// (init_gunnailb = decode_gfx, the same tables as cactus): same injection.
	wire       vid_cfg_we   = (g_cactus | g_gunnailb) ? cac_we   : (nmk214_cfg_we & has_214);
	wire [7:0] vid_cfg_data = (g_cactus | g_gunnailb) ? cac_data : nmk214_cfg_data;

	// ------------------------------------------------------------------
	// Savestates: FM register shadows and their replay (2026-09-18).
	// Every register write to the YM2203 (chip 0), YM3812 (1) and YM2151
	// (2) is mirrored into one 512 x 16 shadow ({chip, reg[7:1]}, the odd
	// register in the high byte); the image carries it and a load replays
	// it into the chips, which are otherwise untouched (their envelopes /
	// timers / prescaler carry on from the moment of the load). Key-on
	// registers are not replayed as captured: YM2203 0x28 and YM2151 0x08
	// get a key-off per channel at the end, YM3812 0xB0-0xB8 bit 5 and
	// 0xBD[4:0] are cleared, YM2203 0x2C-0x2F (address-triggered prescaler
	// selects) are skipped. So the tune resumes at the game's next key-on.
	// ------------------------------------------------------------------
	reg  [7:0] fm_sh_e [0:511];
	reg  [7:0] fm_sh_o [0:511];
	reg  [7:0] ym_sh_addr = 8'h00, opl_sh_addr = 8'h00, y51_sh_addr = 8'h00;
	reg        opl_we_d = 1'b0;
	reg [15:0] fm_sh_q;
	reg  [8:0] rep_addr = 9'd0;
	wire [8:0] fm_raddr = ss_active ? ss_addr[8:0] : rep_addr;
	wire       ym_wr_edge  = ym_we_src & ~ym_we_prev;
	wire       opl_wr_edge = opl_we & ~opl_we_d;
	wire       y51_wr_edge = ym51_we_raw & ~ym51_we_d;
	always @(posedge clk_sys) begin
		opl_we_d <= opl_we;
		if (ss_w & ss_sel_fm) begin
			fm_sh_e[ss_addr[8:0]] <= ss_wdata[7:0];
			fm_sh_o[ss_addr[8:0]] <= ss_wdata[15:8];
		end else if (~rep_on) begin
			if (ym_wr_edge) begin
				if (~ym_addr_src) ym_sh_addr <= ym_dout_src;
				else if (ym_sh_addr[0]) fm_sh_o[{2'd0, ym_sh_addr[7:1]}] <= ym_dout_src;
				else                    fm_sh_e[{2'd0, ym_sh_addr[7:1]}] <= ym_dout_src;
			end else if (opl_wr_edge) begin
				if (~opl_a0) opl_sh_addr <= opl_din;
				else if (opl_sh_addr[0]) fm_sh_o[{2'd1, opl_sh_addr[7:1]}] <= opl_din;
				else                     fm_sh_e[{2'd1, opl_sh_addr[7:1]}] <= opl_din;
			end else if (y51_wr_edge) begin
				if (~z80_a[0]) y51_sh_addr <= z80_do;
				else if (y51_sh_addr[0]) fm_sh_o[{2'd2, y51_sh_addr[7:1]}] <= z80_do;
				else                     fm_sh_e[{2'd2, y51_sh_addr[7:1]}] <= z80_do;
			end
		end
		fm_sh_q <= {fm_sh_o[fm_raddr], fm_sh_e[fm_raddr]};
	end

	// replay sequencer: chips 0..2 register by register (address write,
	// 256-clock gap, data write, gap), then the key-off sweep (rep_addr
	// "chip 3": entries 0-2 = YM2203 0x28 <- 0/1/2, 3-10 = YM2151 0x08 <- ch)
	localparam [3:0] R_IDLE = 4'd0, R_FETCH = 4'd1, R_FETCH2 = 4'd2, R_ADDR = 4'd3, R_W1 = 4'd4,
	                 R_DATA = 4'd5, R_W2 = 4'd6, R_NEXT = 4'd7, R_DONE = 4'd8;
	reg  [3:0]  rep_st = R_IDLE;
	reg         rep_odd = 1'b0;
	reg [15:0]  rep_word;
	reg  [8:0]  rep_wait;
	reg  [4:0]  rep_hold = 5'd0;
	reg         rep_done_r = 1'b0;
	wire [1:0]  rep_chip_raw = rep_addr[8:7];
	wire [6:0]  rep_idx = rep_addr[6:0];
	wire        rep_sweep = (rep_chip_raw == 2'd3);
	wire [1:0]  rep_chip = rep_sweep ? ((rep_idx < 7'd3) ? 2'd0 : 2'd2) : rep_chip_raw;
	wire [7:0]  rep_reg  = rep_sweep ? ((rep_idx < 7'd3) ? 8'h28 : 8'h08) : {rep_idx, rep_odd};
	wire [7:0]  rep_val  = rep_sweep ? ((rep_idx < 7'd3) ? {5'd0, rep_idx[2:0]} : {5'd0, rep_idx[2:0] - 3'd3}) :
	                       rep_odd ? rep_word[15:8] : rep_word[7:0];
	wire        rep_skip = rep_sweep ? (rep_odd | (rep_idx > 7'd10)) :
	                       ((rep_chip_raw == 2'd0) & ((rep_reg == 8'h28) | (rep_reg[7:2] == 6'b001011))) |
	                       ((rep_chip_raw == 2'd2) & (rep_reg == 8'h08));
	wire [7:0]  rep_val_m = ((rep_chip_raw == 2'd1) & (rep_reg[7:4] == 4'hB) & (rep_reg[3:0] <= 4'd8)) ? (rep_val & 8'hDF) :
	                        ((rep_chip_raw == 2'd1) & (rep_reg == 8'hBD)) ? (rep_val & 8'hE0) : rep_val;
	wire        rep_last = rep_sweep & (rep_idx == 7'd11);
	assign ss_replay_done = rep_done_r;
	always @(posedge clk_sys) begin
		rep_ym_we <= 1'b0; rep_y51_we <= 1'b0;
		if (rep_hold != 5'd0) rep_hold <= rep_hold - 5'd1; else rep_opl_we <= 1'b0;
		case (rep_st)
			R_IDLE: begin
				rep_done_r <= 1'b0;
				if (ss_replay) begin rep_addr <= 9'd0; rep_odd <= 1'b0; rep_st <= R_FETCH; end
			end
			R_FETCH:  rep_st <= R_FETCH2;
			R_FETCH2: begin rep_word <= fm_sh_q; rep_st <= R_ADDR; end
			R_ADDR: begin
				if (rep_skip | rep_last) rep_st <= R_NEXT;
				else begin
					rep_data <= rep_reg; rep_a0 <= 1'b0;
					case (rep_chip)
						2'd0: rep_ym_we <= 1'b1;
						2'd1: begin rep_opl_we <= 1'b1; rep_hold <= 5'd24; end
						default: rep_y51_we <= 1'b1;
					endcase
					rep_wait <= 9'd0; rep_st <= R_W1;
				end
			end
			R_W1: begin rep_wait <= rep_wait + 1'b1; if (rep_wait == 9'd255) rep_st <= R_DATA; end
			R_DATA: begin
				rep_data <= rep_val_m; rep_a0 <= 1'b1;
				case (rep_chip)
					2'd0: rep_ym_we <= 1'b1;
					2'd1: begin rep_opl_we <= 1'b1; rep_hold <= 5'd24; end
					default: rep_y51_we <= 1'b1;
				endcase
				rep_wait <= 9'd0; rep_st <= R_W2;
			end
			R_W2: begin rep_wait <= rep_wait + 1'b1; if (rep_wait == 9'd255) rep_st <= R_NEXT; end
			R_NEXT: begin
				if (rep_last) rep_st <= R_DONE;
				else if (~rep_odd) begin rep_odd <= 1'b1; rep_st <= R_ADDR; end
				else begin rep_odd <= 1'b0; rep_addr <= rep_addr + 1'b1; rep_st <= R_FETCH; end
			end
			R_DONE: begin rep_done_r <= 1'b1; if (~ss_replay) rep_st <= R_IDLE; end
			default: rep_st <= R_IDLE;
		endcase
		if (reset) begin rep_st <= R_IDLE; rep_done_r <= 1'b0; rep_hold <= 5'd0; rep_opl_we <= 1'b0; end
	end

	// savestate register words (0x0FE00 + n) — the write side lives with each register
	reg [15:0] ss_misc_rd;
	always @(*) begin
		case (ss_mi)
			7'd0:  ss_misc_rd = {flip_screen_reg, bgbank_reg};
			7'd1:  ss_misc_rd = {bg0bank_reg, tx_scroll_reg};
			7'd2:  ss_misc_rd = {scr_a[0], scr_a[1]};
			7'd3:  ss_misc_rd = {scr_a[2], scr_a[3]};
			7'd4:  ss_misc_rd = {scr_b[0], scr_b[1]};
			7'd5:  ss_misc_rd = {scr_b[2], scr_b[3]};
			7'd6:  ss_misc_rd = vsc[0];
			7'd7:  ss_misc_rd = vsc[1];
			7'd8:  ss_misc_rd = vsc[2];
			7'd9:  ss_misc_rd = vsc[3];
			7'd10: ss_misc_rd = must_x;
			7'd11: ss_misc_rd = th_scroll;
			7'd12: ss_misc_rd = ascroll[0];
			7'd13: ss_misc_rd = ascroll[1];
			7'd14: ss_misc_rd = ascroll[2];
			7'd15: ss_misc_rd = ascroll[3];
			7'd16: ss_misc_rd = manybloc_scrollx;   // read-only: restored through the scroll-RAM words
			7'd17: ss_misc_rd = manybloc_scrolly;
			7'd18: ss_misc_rd = scrollram0_reg;     // read-only: restored through scroll RAM word 0
			7'd19: ss_misc_rd = scrollramy0_reg;
			7'd20: ss_misc_rd = {nmk004_host_to_mcu, nmk004_to_host_latch};
			7'd21: ss_misc_rd = {6'd0, oki1_bank_r, oki2_bank_r, fh_oki2_bank, m2_bank, nmi_level, z80_latch_pending};
			7'd22: ss_misc_rd = {soundlatch_data, 4'd0, th_prot_count};
			7'd23: ss_misc_rd = mustb_data_r;
			7'd24, 7'd25, 7'd26, 7'd27: ss_misc_rd = ss_n112_rdata;
			7'd28, 7'd29, 7'd30: ss_misc_rd = ss_seibu_rdata;
			7'd31: ss_misc_rd = {mcu_in_latch, 7'd0, mcu_irq_n};
			7'd32, 7'd33, 7'd34, 7'd35: ss_misc_rd = ss_m68k_rdata;
			7'd36, 7'd37: ss_misc_rd = ss_z80_rdata;
			7'd38: ss_misc_rd = {8'h00, must_y};
			default: ss_misc_rd = 16'h0000;
		endcase
	end
	always @(*) begin
		if (ss_sel_mainram)      ss_rdata = mainram_dout;
		else if (ss_sel_bgvram)  ss_rdata = bgvram_dout;
		else if (ss_sel_bgvram2) ss_rdata = bgvram2_dout;
		else if (ss_sel_txvram)  ss_rdata = txvram_dout;
		else if (ss_sel_palette) ss_rdata = palette_dout;
		else if (ss_sel_scroll)  ss_rdata = ss_scroll_q;
		else if (ss_sel_mbs)     ss_rdata = manybloc_scr_dout;
		else if (ss_sel_z80ram)  ss_rdata = {z80_ram_qo, z80_ram_qe};
		else if (ss_sel_nmk004)  ss_rdata = ss_nmk004_rdata;
		else if (ss_sel_prot)    ss_rdata = ss_prot_rdata;
		else if (ss_sel_fm)      ss_rdata = fm_sh_q;
		else if (ss_sel_misc)    ss_rdata = ss_misc_rd;
		else                     ss_rdata = 16'h0000;
	end
	assign ss_frozen = m68k_parked & z80_parked & (nmk004_ss_frozen | ~has_nmk004) & (prot_ss_frozen | ~has_prot) & ~dma_run;
	assign ss_parked = m68k_parked | (z80_parked & z80_reset_n);

	// ------------------------------------------------------------------
	// 68000 read-data mux
	// ------------------------------------------------------------------
	reg [15:0] rdata;
	always @(*) begin
		if (m68k_sel_mon)     rdata = m68k_mon_data;   // savestate monitor overlay / vector 31
		else if (sel_ambl_patch)   rdata = ambl_patch_val;
		else if (sel_rom)     rdata = rom_dout_dec;
		else if (sel_tdb_prot) rdata = g_tdragonb3 ? 16'h0000 : 16'h0003;
		else if (sel_tdb3_ee) rdata = 16'h00EE;
		else if (sel_mainram) rdata = mainram_dout_cpu;   // NMK-24: latched, not live
		else if (sel_palette) rdata = palette_dout;
		else if (sel_bgvram)  rdata = bgvram_dout;
		else if (sel_bgvram2) rdata = bgvram2_dout;
		else if (sel_txvram)  rdata = txvram_dout;
		else if (sel_manybloc_scr) rdata = manybloc_scr_dout;   // manybloc_map: plain .ram(), readable
		else if (sel_nmk004_r) rdata = (g_vandykeb | g_comad) ? 16'h0000 : {8'h00, nmk004_to_host_latch}; // vandykeb_r: 0; tharrier: soundlatch2; comad boards have no NMK004 there -- twinactn_map noprw()s 0x08000E-F and ssmissin_map leaves it out entirely, both reading 0 in MAME
		else if (sel_oki0)    rdata = {8'h00, oki1_chip_dout};
		else if (sel_oki1)    rdata = {8'h00, oki2_chip_dout};
		else if (sel_mb3_prot) rdata = mb3_prot_val;
		else if (sel_aunk)    rdata = 16'h0100; // afega_unknown_r
		// tharrierb mcu_status_r: bit 15 set, every other bit unused
		else if (sel_in0)     rdata = g_tharrierb ? 16'h8000 : g_manybloc ? mb_in0 : g_tharrier ? th_in0 : g_redhawkb ? ~in0_eff : (in0_eff & ~{9'd0, g_vandykeb, 6'd0}); // redhawkb: every input active high; vandykeb: IN0 bit 6 is IP_ACTIVE_HIGH "tested on boot" — reading it 1 drops the game into its service-mode test loop (WRAM check / tile / grid screens)
		// tharrierb mcu_data_r: the MC68705R3's Port A latch in the msb, Port B in the lsb
		else if (sel_in1)     rdata = g_tharrierb ? {mcu_porta_out, mcu_portb_out} : g_manybloc ? mb_in1 : g_tharrier ? (LDSn ? {th_mcu_val, 8'h00} : th_in1) : g_redhawkb ? ~in1_eff :
		                             // twinactn/dolmenk boot-test IN1 bits 0x0080/0x8000, which their own
		                             // INPUT_PORTS declare IP_ACTIVE_HIGH (unpressed = 0) where
		                             // dolmen/puzlwrld declare them IP_ACTIVE_LOW (unpressed = 1).
		                             g_twinactn_a ? ((HW_ROMS ? in1_i : 16'hFFFF) & ~16'h8080) :
		                             (HW_ROMS ? in1_i : 16'hFFFF); // tharrier: upper-byte-only reads = the MCU
		else if (sel_in2)     rdata = th_in2;
		else if (sel_dsw1)    rdata = (HW_ROMS || (SIM_DSW != 0)) ? dsw1_i : 16'hFFFF;
		else if (sel_dsw2)    rdata = (HW_ROMS || (SIM_DSW != 0)) ? dsw2_i : 16'hFFFF;
		// Unmapped. MAME's unmap value for a 68000 program space is 0, but
		// this core has always returned 0xFFFF and no shipped game noticed --
		// they do not read unmapped addresses. airattcka does: it reads
		// 0x0C000C (unmapped in ssmissin_map, MAME returns 0x0000) during
		// boot, and on 0xFFFF it computes a bad jump target and spins in
		// unmapped space at PC 0x5F0C56 forever -- a black screen from frame
		// ~50 on. Matched to MAME for this map only, to keep the blast radius
		// off every other game on the rbf.
		else                  rdata = (g_comad | g_manybloc | g_tharrierb) ? 16'h0000 : 16'hFFFF; // unmapped (incl. the write-only scroll registers); manybloc's inputs are all ACTIVE HIGH, so 0xFFFF would read as "everything pressed"
	end
	assign iEdb = rdata;

	// ------------------------------------------------------------------
	// Raster timing + interrupt generation: the V-PROM state machine
	// (three PROM tables, vprom_sel) or MAME's fixed-scanline substitute
	// for strahl (irq_hacky). Both run; the selected one's outputs count.
	// ------------------------------------------------------------------
	wire vt_line_start, vt_hblank, vt_vblank;
	// (2026-12-03) The vertical Guardian Storm / Hong Hu Zhanji II boards
	// (MAME's grdnstrmk config: grdnstrmv/k/j/g, redfoxwp2/2a) run at 57 Hz,
	// "side by side with PCB" (set_refresh_hz(57) on the 56 Hz lowres
	// raster). Here the 64 us line stays and the frame is 274 lines
	// (57.03 Hz): the four lines come off the end of vblank, after every
	// interrupt and DMA line. Not yet measured on a board.
	wire g_57hz = (game_sel == G_GRDNSTRMK) || (game_sel == G_GRDNSTRMJ) || (game_sel == G_GRDNSTRMG) ||
	              (game_sel == G_REDFOXWP2) || (game_sel == G_REDFOXWP2A);
	wire [9:0] vtotal = g_57hz ? 10'd274 : 10'd278;
	assign vtotal_o = vtotal;
	video_timing_v vtiming (
		.clk_sys(clk_sys), .ce_pix(ce_pix), .reset(reset), .tall240(g_manybloc), .vtotal(vtotal),
		.hcount(vt_hcount), .vcount(vt_vcount),
		.line_start(vt_line_start), .hblank(vt_hblank), .vblank(vt_vblank)
	);
	assign dbg_vt_vcount = vt_vcount;
	assign ce_pix_o = ce_pix;
	assign hcount_o = vt_hcount;
	assign vcount_o = vt_vcount;
	assign hblank_o = vt_hblank;
	assign vblank_o = vt_vblank;
	assign lowres_o = lowres;

	wire sprite_dma_trigger;
	wire [2:0] ipl_prom, ipl_hacky;
	wire       sprdma_prom, sprdma_hacky;
	// V-PROM over ioctl (2026-09-15): the .mra streams this game's own
	// 256-byte scanline-interrupt PROM as its <rom index="1"> region, so
	// the bitstream no longer carries arcade PROM content and the Quartus
	// build no longer needs a locally generated roms/*_vtiming.hex. Index 1
	// is its own ioctl stream with its own address space, so no SDRAM
	// region base moves. table_sel is 0 on this path: a .mra can only name
	// ROMs from its own zip, so it always fills table 0.
	//
	// ssmissin/airattck/airattcka are the one special case. Their PROM
	// (ssm-pr1.114 / 82s147.uh6, both CRC ed0bd072) is a 512-byte dump of a
	// 256-byte device in which every other 32-byte block was never
	// programmed: blocks with address bit 5 set are all 0x00, and the real
	// table is the concatenation of the blocks with bit 5 clear. Verified
	// byte-exact against the table this core used to bake in --
	// table[i] == dump[{i[7:5], 1'b0, i[4:0]}] for all 256 entries, with all
	// 256 skipped bytes zero -- so the load drops the hole blocks and
	// compacts the address rather than the .mra trying to express it (an
	// .mra cannot). Every other set streams its PROM unchanged.
	// NMK-29: the V-PROM is loaded RAW, always. The half-populated ssmissin/
	// airattck dump used to be compacted here, keyed on g_ssmissin -- but
	// MiSTer sends index 254 (the .mra <switches>, where game_sel comes from)
	// AFTER the ROM parts, so g_ssmissin was 0 during the index-1 stream and
	// the raw dump went in untransformed. The compaction now lives in
	// nmk_irq's read path (halfpop), where game_sel is valid.
	wire        vprom_we   = (HW_ROMS != 0) && ioctl_download && ioctl_wr && (ioctl_index == 16'd1);
	wire [11:0] vprom_addr = ioctl_addr[11:0];
	wire        vprom_halfpop_rd = (HW_ROMS != 0) && g_ssmissin;   // sims use the baked, already-expanded table 8
	nmk_irq #(
		.VTIMING_FILE(VTIMING_FILE)
	) irq_gen (
		.clk_sys(clk_sys),
		.table_sel((HW_ROMS != 0) ? 4'd0 : vprom_sel),
		.halfpop(vprom_halfpop_rd),
		.prom_we(vprom_we), .prom_addr(vprom_addr), .prom_data(ioctl_dout),
		.reset(reset),
		.line_start(vt_line_start),
		.vcount(vt_vcount),
		.iack_cycle(iack_cycle),
		.iack_level(eab[3:1]),
		.ipl_level(ipl_prom),
		.sprite_dma_trigger(sprdma_prom)
	);
	nmk_irq_hacky irq_gen_hacky (
		.clk_sys(clk_sys),
		.reset(reset),
		.manybloc(g_manybloc),
		.line_start(vt_line_start),
		.vcount(vt_vcount),
		.iack_cycle(iack_cycle),
		.iack_level(eab[3:1]),
		.ipl_level(ipl_hacky),
		.sprite_dma_trigger(sprdma_hacky)
	);
	assign ipl_level          = (irq_hacky ? ipl_hacky : ipl_prom) | m68k_ipl_park;
	assign sprite_dma_trigger = irq_hacky ? sprdma_hacky : sprdma_prom;

	// ------------------------------------------------------------------
	// Video — video_macross2.sv, gfx_macross parameters + per-line scroll
	// + NMK214 descramble, with the runtime layer configuration above.
	// ------------------------------------------------------------------

	// ------------------------------------------------------------------
	// Screen flip (2026-09-15). The games read their Flip Screen DIP and
	// write bit 0 of the flipscreen register (nmk16_v.cpp flipscreen_w ->
	// flip_screen_set + m_spritegen->set_flip_screen); the register was
	// being latched here and then ignored, so the DIP did nothing on any
	// core. MAME flips the tilemaps and mirrors the sprite coordinates
	// internally, but for a full-screen window the net result is exactly a
	// 180-degree rotation of the visible area -- measured, not assumed:
	// tdragon2 frame 600 with the DIP on is bit-identical to rot180 of the
	// same frame with it off (0 of 86,016 pixels differ; a vertical-only
	// mirror differs by 57,822 and a horizontal-only by 21,854). So the
	// readback coordinates are mirrored here, which reproduces MAME by
	// construction and leaves the tilemap/sprite/prefetch pipeline alone.
	//
	// Blanking-safe: rd_x/rd_y arrive with the active-window origin already
	// subtracted, so off-screen positions are >= the visible size (the
	// truncated subtraction underflows) and video_macross2's rd_in_range
	// reads them as "not visible". The mirror below underflows in the same
	// modular way -- for every mode here, W-1-rd_x on an out-of-range rd_x
	// wraps back into [W, 2^n-1] -- so out-of-range stays out of range.
	// ------------------------------------------------------------------
	// Afega boards are the exception: afega_map has no flipscreen_w at all,
	// so flip_screen_reg is never written. afega_state::video_update instead
	// reads the DIP bus LIVE every frame, as two independent axes:
	//     flip_screen_x_set(BIT(~m_dsw_io[0]->read(), 8));   // horizontal
	//     flip_screen_y_set(BIT(~m_dsw_io[0]->read(), 9));   // vertical
	// (active low, and always bit 8 = X / bit 9 = Y regardless of which one
	// that port set happens to LABEL "Flip Screen" -- grdnstrm names bit 9
	// Flip and bit 8 Mirror, grdnstrk names them the other way round.)
	// Verified against MAME on grdnstrmk frame 600 with the DIPs forced from
	// a cfg file: bit 9 low gives a Y mirror, bit 8 low an X mirror.
	//
	// Only the sets whose machine config keeps screen_update_afega flip at
	// all -- stagger1/redhawk (cfg stagger1) and grdnstrmk/j/g + redfoxwp2/a
	// (cfg grdnstrmk). grdnstrm/grdnstrmau use screen_update_firehawk,
	// redhawki/s/sa/g use screen_update_redhawki, redhawkb uses
	// screen_update_redhawkb and popspops/mangchi/bubl2000/hotbubl* use
	// screen_update_bubl2000 -- none of which reads the DIP, so those sets
	// correctly ignore it here too.
	//
	// MAME flips only the tilemaps on these boards and leaves the sprites
	// unmirrored ("flip-screen doesn't work on sprites for all sets" on the
	// grdnstrm GAME line, ~5-9k sprite pixels out of place in a frame diff).
	// That is a MAME limitation rather than board behaviour, so the whole
	// composed output is mirrored here exactly as for the other families --
	// a deliberate, documented divergence from MAME on Afega sprite pixels.
	wire       g_afega_dswflip = (game_sel == G_STAGGER1)  | (game_sel == G_REDHAWK)   |
	                             (game_sel == G_GRDNSTRMK) | (game_sel == G_GRDNSTRMJ) |
	                             (game_sel == G_GRDNSTRMG) | (game_sel == G_REDFOXWP2) |
	                             (game_sel == G_REDFOXWP2A);
	wire       dswflip_ok  = g_afega_dswflip & (HW_ROMS || (SIM_DSW != 0));
	wire       flip_cpu    = (g_vandyke | g_vandykeb) ? ~flip_screen_reg[0] : flip_screen_reg[0];
	// osd_flip (the OSD's Flip screen, direct video only -- NMK16_*.sv gate
	// it) composes with the board's flip as a further 180-degree turn on both
	// axes, so a flipped-monitor cabinet still gets the DIP's effect on top.
	wire       flip_x      = (dswflip_ok ? ~dsw1_i[8] : flip_cpu) ^ osd_flip;
	wire       flip_y      = (dswflip_ok ? ~dsw1_i[9] : flip_cpu) ^ osd_flip;
	wire [8:0] flip_w_m1   = lowres ? 9'd255 : 9'd383;      // screen_w_vis - 1
	wire [7:0] flip_h_m1   = g_manybloc ? 8'd239 : 8'd223;  // screen_h_vis - 1
	wire [8:0] rd_x_flip = flip_x ? (flip_w_m1 - rd_x) : rd_x;
	wire [7:0] rd_y_flip = flip_y ? (flip_h_m1 - rd_y) : rd_y;

	video_macross2 #(
		.SCREEN_H(INCLUDE_NMK ? 240 : 224),   // manybloc (id 54, NMK16_Gunnail.rbf only) needs the 240-line plane
		.TX_EXTERNAL(1),
		.FGTILE_FILE(FGTILE_FILE),
		.BGTILE_FILE(BGTILE_FILE),
		.BG2TILE_FILE(BG2TILE_FILE),
		.SPRITES_FILE(SPRITES_FILE),
		.HW_ROMS(HW_ROMS),
		.DBG_MISS_PAINT(DBG_MISS_PAINT),
		.RASTER_SCROLL(1),
		.SPRITES_BYTES(2097152),
		.BGTILE_BYTES(2097152),
		.BG2TILE_BYTES(2097152), // HW_ROMS=0 only: bioship/strahl's gfx3, or an afega 8bpp region's second half
		.SPR_COLOUR_BITS(4),
		.TX_PAL_BASE_P(10'h200),
		.BG_CODE_BITS(13),
		.NMK214(1),
		.BG2_LAYER(1)
	) video (
		.clk_sys(clk_sys), .reset(reset),
		.lowres(lowres), .raster_scroll(g_gunnail | g_m2snd), .cfg_rt(1'b1), // gunnailb/tomagic: gunnail's per-line scroll RAM (VIDEO_START gunnail)
		.bga_pal_base_i(cfg_bga_pal), .bgb_pal_base_i(cfg_bgb_pal), .spr_pal_base_i(cfg_spr_pal), .tx_pal_base_i(cfg_tx_pal),
		.bga_code_mask_i(cfg_bga_mask), .bgb_code_mask_i(cfg_bgb_mask), .spr_units_i(cfg_spr_units),
		.sprdma_word_base(cfg_sprdma_word), .nmk214_en(has_214), .spr_swap(~spr_plain),
		.bg2_en(bg2), .bga_rom2(g_bioship), .bgb_rom2(g_strahl | g_afega_8bpp), .base_word_bgtile_b(BASE_WORD_BGTILE_B),
		.bgvram_b_addr(vid_bgvram_b_addr), .bgvram_b_data(vid_bgvram_b_dout),
		.bgb_xscroll(bgb_xscroll), .bgb_yscroll(bgb_yscroll),
		.sprite_dma_trigger(sprite_dma_trigger), .sprite_dma_busy(sprite_dma_busy),
		.bgvram_addr(vid_bgvram_addr), .bgvram_data(vid_bgvram_dout),
		.txvram_addr(vid_txvram_addr), .txvram_data(vid_txvram_dout),
		.palette_addr(vid_palette_addr), .palette_data(vid_palette_dout),
		.spr_palette_addr(vid_spr_palette_addr), .spr_palette_data(vid_spr_palette_dout),
		.mainram_addr(vid_mainram_addr), .mainram_data(vid_mainram_dout), .mainram_ready(vid_mainram_ready),
		.bg_xscroll(bga_xscroll), .bg_yscroll(bga_yscroll),
		.scrollram_0(scrollram0_reg), .scrollramy_0(scrollramy0_reg),
		.scroll_row_addr(vid_scroll_row_addr),
		.scrollram_row(vid_scrollram_row), .scrollramy_row(vid_scrollramy_row),
		.nmk214_cfg_we(vid_cfg_we), .nmk214_cfg_data(vid_cfg_data),
		.tx_bg_mode(g_bjtwin), .tx_yscroll(g_afega ? afega_txy : 8'd0 - tx_scroll_reg), .tx_bank_off(cfg_tx_bank_off),
		.spr_flip_en(g_tharrier | g_tharrierb | g_afega | g_manybloc), .spr_lag1(g_bjtwin | g_manybloc), .vis_start(vt_line_start & (vt_vcount == (g_manybloc ? 10'd8 : 10'd16))), .tall240(g_manybloc),
		.bg_bank(bgbank_reg),
		.game_powerins(1'b0), .tile_lsb(g_redhawkb), .bg_8bpp(g_afega_8bpp), .bg_code_mod12k((game_sel == G_BUBL2000) || (game_sel == G_HOTBUBLA)), .tx_xscroll(g_afega ? afega_txx : 9'd0), .tx_off(g_afega & g_afega_tx_off), .spr_off(g_afega_spr_off),
		.gfx_swap34(g_gfx_swap34), .spr_bitrev(g_tomagic),
		.base_word_fgtile(BASE_WORD_FGTILE), .base_word_bgtile(BASE_WORD_BGTILE_A), .base_word_sprites(BASE_WORD_SPRITES),
		.tilerambank(2'd0),
		.rd_x(rd_x_flip), .rd_y(rd_y_flip), .flip_screen(flip_x), .rd_rgb(rd_rgb),
		.sd_addr(sd2_addr), .sd_wrl(sd2_wrl), .sd_wrh(sd2_wrh), .sd_din(sd2_din),
		.sd_dout(sd2_dout), .sd_dout_pair(sd2_dout_pair), .sd_req(sd2_req), .sd_ack(sd2_ack),
		.sd_b_addr(sd1_addr), .sd_b_req(sd1_req), .sd_b_dout(sd1_dout), .sd_b_dout_pair(sd1_dout_pair), .sd_b_ack(sd1_ack),
		.txc_addr(p1_addr[0]), .txc_req(p1_req[0]), .txc_busy(p1_busy[0]), .txc_valid(p1_valid[0]), .txc_dout(p1_dout[0]), .txc_dout_pair(p1_dout_pair[0])
	);

	reg frame_done_r;
	always @(posedge clk_sys) frame_done_r <= vt_line_start && (vt_vcount == 10'd0);
	assign frame_done = frame_done_r;

	// ------------------------------------------------------------------
	// Debug/trace outputs
	// ------------------------------------------------------------------
	assign dbg_eab   = eab;
	assign dbg_data  = cpu_write ? oEdb : iEdb;
	assign dbg_write = cpu_write;
	assign dbg_as_n  = ASn;
	assign dbg_fc0   = FC0;
	assign dbg_fc1   = FC1;
	assign dbg_fc2   = FC2;
	assign dbg_ym_we = ym_we;
	assign dbg_ym_cs = ym_cs;
	assign dbg_ym_chip_dout = ym_chip_dout;
	assign dbg_ym_chip_irq_n = ym_chip_irq_n;
	assign dbg_ym_wdata = ym_dout;
	assign dbg_ym_waddr = ym_addr_sel;
	assign dbg_oki0_we = oki0_we;
	assign dbg_oki0_cs = oki0_cs;
	assign dbg_oki0_chip_dout = oki1_chip_dout;
	assign dbg_oki1_we = oki1_we;
	assign dbg_oki1_cs = oki1_cs;
	assign dbg_oki1_chip_dout = oki2_chip_dout;

endmodule
