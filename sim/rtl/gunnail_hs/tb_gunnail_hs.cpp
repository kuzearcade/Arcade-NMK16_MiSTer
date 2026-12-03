// Hardware-mode verification for gunnail_core (HW_ROMS=1) — see
// docs/hw-bringup.md and sim/rtl/tdragon2_hw/tb_tdragon2_hw.cpp (same
// structure: real ioctl_download of the zip content into a simulated
// SDRAM, then CPU-progress, sound-write and rendered-pixel checks, with
// pixels sampled continuously from the live raster like a capture
// device). Frames land in gunnail_hw_frame_NN.ppm with TB_DUMP_PPM=1;
// TB_DUMP_AUDIO=<path> writes 48kHz s16 mono.
#include <cstdint>
#include <cstdio>
#include <string>
#include <cstdlib>
#include <vector>
#include <set>

#include "Vgunnail_hs_top.h"
#include "verilated.h"

static constexpr int SCREEN_W = 384;
static constexpr int SCREEN_H = 224;

static uint64_t g_run_cycles = 300000000;

int main(int argc, char **argv) {
	VerilatedContext contextp;
	contextp.commandArgs(argc, argv);
	if (argc > 1) g_run_cycles = strtoull(argv[1], nullptr, 0);
	Vgunnail_hs_top top{&contextp};

	// clk_ram at TB_RAM_PER2 cycles per two clk_sys cycles (default 6 =
	// 120MHz-equivalent; 5 = 100MHz, closest to the real 96MHz).
	const int ram_per2 = std::getenv("TB_RAM_PER2") ? std::atoi(std::getenv("TB_RAM_PER2")) : 6;
	int tick_phase = 0;
	auto tick = [&]() {
		const int n = (tick_phase++ & 1) ? (ram_per2 - ram_per2 / 2) : (ram_per2 / 2);
		top.clk_sys = 0; top.eval();
		for (int k = 0; k < n; k++) {
			top.clk_ram = 1; top.eval();
			top.clk_ram = 0; top.eval();
			if (k == n / 2) { top.clk_sys = 1; top.eval(); }
		}
	};

	top.reset = 1;
	top.ioctl_download = 0;
	top.ioctl_wr = 0;
	for (int i = 0; i < 20; i++) tick();

	uint64_t waited = 0;
	while (!top.sdram_ready && waited < 500000) { tick(); waited++; }
	if (!top.sdram_ready) { printf("FAIL: sdram never became ready\n"); return 1; }
	printf("sdram ready after %llu cycles\n", (unsigned long long)waited);

	const std::string prefix = std::getenv("TB_PREFIX") ? std::getenv("TB_PREFIX") : "gunnail";
	FILE *m68k_trace = fopen((prefix + "_hw_68k.trace").c_str(), "w");

	const std::string ioctl_path = "roms/" + prefix + "_ioctl.bin";
	FILE *f = fopen(ioctl_path.c_str(), "rb");
	if (!f) { printf("FAIL: could not open %s\n", ioctl_path.c_str()); return 1; }
	fseek(f, 0, SEEK_END);
	long len = ftell(f);
	fseek(f, 0, SEEK_SET);
	std::vector<uint8_t> rom(len);
	if (fread(rom.data(), 1, len, f) != (size_t)len) { printf("FAIL: short read\n"); return 1; }
	fclose(f);
	printf("loaded %ld bytes of ROM image for download\n", len);

	top.ioctl_index = 0;
	top.hs_pause_en  = std::getenv("TB_NO_PAUSE")  ? 0 : 1;
	top.hs_access_en = std::getenv("TB_NO_ACCESS") ? 0 : 1;
	printf("tb_hs: hs_pause_en=%d hs_access_en=%d\n", (int)top.hs_pause_en, (int)top.hs_access_en);
	top.ioctl_download = 1;
	uint64_t download_ticks = 0;
	for (long i = 0; i < len; i++) {
		top.ioctl_addr = i;
		top.ioctl_dout = rom[i];
		top.ioctl_wr = 1;
		tick(); download_ticks++;
		top.ioctl_wr = 0;
		tick(); download_ticks++;
		while (top.ioctl_wait) { tick(); download_ticks++; }
	}
	top.ioctl_download = 0;
	for (int i = 0; i < 20; i++) tick();

	// hiscore config (<rom index="3">) then the saved dump (<nvram index="4">),
	// exactly the two streams MiSTer pushes on the real board.
	auto push_bytes = [&](const std::vector<uint8_t> &buf, int index) {
		top.ioctl_index = index;
		top.ioctl_download = 1;
		for (size_t i = 0; i < buf.size(); i++) {
			top.ioctl_addr = i; top.ioctl_dout = buf[i];
			top.ioctl_wr = 1; tick();
			top.ioctl_wr = 0; tick();
			while (top.ioctl_wait) tick();
		}
		top.ioctl_download = 0;
		for (int i = 0; i < 20; i++) tick();
		printf("pushed %zu bytes on ioctl index %d\n", buf.size(), index);
	};
	auto push_stream = [&](const char *path, int index) {
		FILE *hf = fopen(path, "rb");
		if (!hf) { printf("FAIL: could not open %s\n", path); exit(1); }
		std::vector<uint8_t> buf; int c;
		while ((c = fgetc(hf)) != EOF) buf.push_back((uint8_t)c);
		fclose(hf);
		push_bytes(buf, index);
	};
	// NMK-29 ordering mode: the real MiSTer loader sends <rom index="1"> (the
	// V-PROM) right after index 0, and the <switches> block on index 254 LAST,
	// with the core still in reset. TB_VPROM streams the RAW dump on index 1;
	// TB_SWITCHES ("FF,FF,34") streams the switch bytes on 254 after everything
	// else. With the top built at SWITCHES_FROM_IOCTL=1, game_sel is 0 during
	// every ROM/PROM stream -- exactly the hardware sequence.
	if (const char *vp = std::getenv("TB_VPROM")) push_stream(vp, 1);
	if (!std::getenv("TB_HS_OFF")) {
		push_stream(std::getenv("TB_HS_CFG") ? std::getenv("TB_HS_CFG") : "roms/hachamf_hscfg.bin", 3);
		if (!std::getenv("TB_HS_NODUMP")) push_stream(std::getenv("TB_HS_DUMP") ? std::getenv("TB_HS_DUMP") : "roms/hachamf_hsdump.bin", 4);   // TB_HS_DUMP: an alternative dump file (e.g. a corrupted one for the validation test)
	}
	if (const char *sw = std::getenv("TB_SWITCHES")) {
		std::vector<uint8_t> b; std::string t(sw), tok; 
		for (size_t i = 0; i <= t.size(); i++) {
			if (i == t.size() || t[i] == ',') { if (!tok.empty()) b.push_back((uint8_t)strtoul(tok.c_str(), nullptr, 16)); tok.clear(); }
			else tok += t[i];
		}
		printf("tb_hs: <switches> on index 254 LAST: %s (game_sel byte = 0x%02X)\n", sw, b.size() > 2 ? b[2] : 0xFF);
		push_bytes(b, 254);
	}
	top.ioctl_index = 0;

	printf("download used %llu clk_sys ticks total (%.2f ticks/byte avg)\n",
	       (unsigned long long)download_ticks, (double)download_ticks / len);
	for (int i = 0; i < 20; i++) tick();
	printf("ioctl download complete: %ld bytes written\n", len);

	top.reset = 0;

	uint64_t clk_sys_ticks = 0;
	bool log_host = std::getenv("TB_LOG_HOST") != nullptr;
	bool prev_cmd_we = false, prev_reply_we = false;
	int last_reply = -1;
	uint32_t host_cmds = 0, host_replies = 0;
	bool prev_prot_valid = false;
	long prot_instrs = 0;
	uint16_t prot_last_pc = 0;
	bool prev_prot_bus = false;
	long prot_bus_accesses = 0;
	bool prev_cfg_we = false;
	uint32_t cfg_writes = 0;
	bool prev_snd_valid = false;
	long snd_instrs = 0;
	// NMK-24 ordering probe (see the $0082/$00A7/$0FEF00 taps below).
	unsigned long wd_isr = 0, wd_fire = 0, spin_hits = 0;
	uint64_t wd_isr_first = 0, wd_fire_first = 0, spin_first = 0;
	// NMK-24 stuck-bus-cycle detector (see the ASn tracking below).
	uint64_t as_low_since = 0, as_low_max = 0, as_low_max_tick = 0;
	uint32_t as_low_max_addr = 0; uint8_t as_low_max_w = 0;
	// Ring of the last 64 COMPLETED bus cycles. Hoisted out of the loop (it
	// was a block-scope static) so the end-of-run dump can reach it: when the
	// CPU stalls with ASn low, the ring holds the last thing it did before
	// stalling, which is what identifies the wedge.
	uint32_t ring_addr[64], ring_data[64]; uint8_t ring_w[64], ring_fc[64];
	uint64_t ring_t[64]; int ring_n = 0;
	uint16_t snd_last_pc = 0;

	bool prev_as_n = true;
	long m68k_instrs = 0;
	uint32_t m68k_last_pc = 0;

	long ym_writes = 0, oki0_writes = 0, oki1_writes = 0;
	bool prev_ym_we = false, prev_oki0_we = false, prev_oki1_we = false;

	std::set<uint32_t> recent_pcs;
	uint64_t last_quarter_start = g_run_cycles - g_run_cycles / 4;

	uint32_t frame_count = 0;
	bool prev_frame_done = false;
	// Savestate round trip (2026-09-18): TB_SS_SAVE=N saves (slot TB_SS_SLOT)
	// at frame N, TB_SS_LOAD=M loads it at frame M, and the TB_SS_CMP frames
	// rendered after each are compared pixel for pixel: after the load the
	// machine must replay exactly what it did after the save.
	const long ss_save_frame = std::getenv("TB_SS_SAVE") ? atol(std::getenv("TB_SS_SAVE")) : -1;
	const long ss_load_frame = std::getenv("TB_SS_LOAD") ? atol(std::getenv("TB_SS_LOAD")) : -1;
	const int  ss_cmp = std::getenv("TB_SS_CMP") ? atoi(std::getenv("TB_SS_CMP")) : 30;
	top.ss_slot = std::getenv("TB_SS_SLOT") ? atoi(std::getenv("TB_SS_SLOT")) : 0;
	top.ss_save = 0; top.ss_load = 0;
	int ss_phase = 0;             // 0 idle, 1 save requested, 2 recording after save, 3 load requested, 4 recording after load
	int ss_rec = 0;
	std::vector<std::vector<uint32_t>> ss_after_save, ss_after_load;
	uint64_t ss_req_tick = 0;
	bool ss_pending_clear = false;
	int ss_result = -1;           // -1 not run, 0 pass, 1 fail
	long last_frame_nonzero_px = -1;
	bool dump_ppm = std::getenv("TB_DUMP_PPM") != nullptr;

	static uint32_t framebuf[SCREEN_H][SCREEN_W];

	FILE *audio_f = std::getenv("TB_DUMP_AUDIO") ? fopen(std::getenv("TB_DUMP_AUDIO"), "wb") : nullptr;
	uint64_t audio_phase = 0;

	// NMK-24: watch hiscore.v itself. pause_first/pause_last bracket every
	// cycle it held the CPU paused; a run that ends still paused is the
	// stuck-pause signature.
	uint64_t pause_first = 0, pause_last = 0;
	bool pause_seen = false;
	uint32_t frame_at_first_pause = 0;
	long longest_pause = 0, cur_pause = 0;

	// (2026-12-03) TB_SS_REPEAT=P: from frame TB_SS_FROM on, save every P
	// frames and log each result plus how long ss_parked / each CPU's park
	// flag stays up after ss_resume rises (the engine's S_RELWAIT).
	const long ss_rep = std::getenv("TB_SS_REPEAT") ? atol(std::getenv("TB_SS_REPEAT")) : 0;
	const long ss_from = std::getenv("TB_SS_FROM") ? atol(std::getenv("TB_SS_FROM")) : 0;
	bool rel_prev = false; uint64_t rel_t0 = 0; long rel_m68k = -1, rel_z80 = -1;
	int rep_ok = 0, rep_fail = 0;
	for (; clk_sys_ticks < g_run_cycles; clk_sys_ticks++) {
		tick();
		if (ss_rep) {
			bool r = top.ss_resume_o;
			if (r && !rel_prev) { rel_t0 = clk_sys_ticks; rel_m68k = -1; rel_z80 = -1; }
			if (r && rel_m68k < 0 && !top.m68k_parked_o) rel_m68k = (long)(clk_sys_ticks - rel_t0);
			if (r && rel_z80 < 0 && !top.z80_parked_o) rel_z80 = (long)(clk_sys_ticks - rel_t0);
			if (!r && rel_prev) printf("tb_hs: release at frame %u: resume held %llu ticks, m68k left after %ld, z80 left after %ld\n",
			                           frame_count, (unsigned long long)(clk_sys_ticks - rel_t0), rel_m68k, rel_z80);
			rel_prev = r;
			if (top.ss_done_ok || top.ss_done_fail) {
				if (top.ss_done_ok) rep_ok++; else rep_fail++;
				printf("tb_hs: REPEAT save at frame %u: %s code %d (ok %d fail %d)\n", frame_count, top.ss_done_ok ? "OK" : "FAILED", (int)top.ss_fail_code, rep_ok, rep_fail);
				fflush(stdout);
			}
			if (ss_pending_clear) { top.ss_save = 0; ss_pending_clear = false; }
		}
		if (ss_pending_clear) { top.ss_save = 0; top.ss_load = 0; ss_pending_clear = false; }
		if (top.ss_done_ok || top.ss_done_fail) {
			printf("tb_hs: savestate %s %s at tick %llu (frame %u, %llu ticks after the request)%s%d\n",
			       ss_phase == 1 ? "save" : "load", top.ss_done_ok ? "OK" : "FAILED",
			       (unsigned long long)clk_sys_ticks, frame_count, (unsigned long long)(clk_sys_ticks - ss_req_tick),
			       top.ss_done_fail ? ", code " : "", top.ss_done_fail ? (int)top.ss_fail_code : 0);
			if (top.ss_done_fail) { ss_result = 1; ss_phase = 0; }
			else { ss_phase = (ss_phase == 1) ? 2 : 4; ss_rec = 0; }
		}

		if (top.hs_pause_o) {
			if (!pause_seen) {
				pause_seen = true; pause_first = clk_sys_ticks;
				frame_at_first_pause = frame_count;
				printf("tb_hs: hiscore asserted pause_cpu at frame %u, tick %llu\n",
				       frame_count, (unsigned long long)clk_sys_ticks);
			}
			pause_last = clk_sys_ticks;
			cur_pause++;
			if (cur_pause > longest_pause) longest_pause = cur_pause;
		} else cur_pause = 0;

		if (audio_f) {
			audio_phase += 48000;
			if (audio_phase >= 40000000ULL) {
				audio_phase -= 40000000ULL;
				int16_t s = (int16_t)top.audio_l;
				fwrite(&s, 2, 1, audio_f);
			}
		}

		if (top.ce_pix_o && !top.hblank_o && !top.vblank_o) {
			int x = (int)top.hcount_o - (top.lowres_o ? 92 : 28);
			int y = (int)top.vcount_o - 16;
			if (x >= 0 && x < SCREEN_W && y >= 0 && y < SCREEN_H) framebuf[y][x] = top.rd_rgb;
		}

		bool frame_done_now = top.frame_done;
		if (!prev_frame_done && frame_done_now) {
			long nonzero_px = 0;
			FILE *ppm = nullptr;
			// TB_PPM_FROM=N: only dump frames >= N (same knob as the
			// reference tb; a long run to a late attract window would
			// otherwise write hundreds of megabytes of dead frames).
			static const unsigned ppm_from = std::getenv("TB_PPM_FROM") ? (unsigned)strtoul(std::getenv("TB_PPM_FROM"), nullptr, 0) : 0;
			if (dump_ppm && frame_count >= ppm_from) {
				char fname[64];
				std::snprintf(fname, sizeof(fname), "%s_hw_frame_%03u.ppm", prefix.c_str(), frame_count);
				ppm = std::fopen(fname, "wb");
				std::fprintf(ppm, "P6\n%d %d\n255\n", SCREEN_W, SCREEN_H);
			}
			for (int y = 0; y < SCREEN_H; y++) {
				for (int x = 0; x < SCREEN_W; x++) {
					uint32_t rgb = framebuf[y][x];
					if (rgb != 0) nonzero_px++;
					if (ppm) {
						uint8_t rgb_bytes[3] = {
							(uint8_t)((rgb >> 16) & 0xFF),
							(uint8_t)((rgb >> 8) & 0xFF),
							(uint8_t)(rgb & 0xFF)
						};
						std::fwrite(rgb_bytes, 1, 3, ppm);
					}
				}
			}
			if (ppm) std::fclose(ppm);
			// savestate round trip
			if (ss_phase == 2 || ss_phase == 4) {
				std::vector<uint32_t> fr((const uint32_t *)framebuf, (const uint32_t *)framebuf + SCREEN_W * SCREEN_H);
				(ss_phase == 2 ? ss_after_save : ss_after_load).push_back(fr);
				if (++ss_rec >= ss_cmp) {
					if (ss_phase == 4) {
						size_t bad_frames = 0;
						for (size_t i = 0; i < ss_after_load.size() && i < ss_after_save.size(); i++) {
							long diff = 0;
							for (size_t p = 0; p < ss_after_save[i].size(); p++) if (ss_after_save[i][p] != ss_after_load[i][p]) diff++;
							// Frame 0 after the release is rendered with the sprite table the
							// video's own double buffer held before the load (the sprite DMA
							// refills it during that frame; the buffer is not part of the image),
							// so it is reported but not judged.
							if (diff) {
								if (i > 0) bad_frames++;
								printf("tb_hs: savestate frame %zu after load differs: %ld pixels%s\n", i, diff, i == 0 ? " (sprite double buffer, expected)" : "");
								if (std::getenv("TB_SS_DUMP")) {
									for (int side = 0; side < 2; side++) {
										char fn[96]; std::snprintf(fn, sizeof(fn), "ss_diff_%02zu_%s.ppm", i, side ? "load" : "save");
										FILE *pf = std::fopen(fn, "wb"); std::fprintf(pf, "P6\n%d %d\n255\n", SCREEN_W, SCREEN_H);
										const std::vector<uint32_t> &v = side ? ss_after_load[i] : ss_after_save[i];
										for (size_t p = 0; p < v.size(); p++) { uint8_t b[3] = {(uint8_t)(v[p] >> 16), (uint8_t)(v[p] >> 8), (uint8_t)v[p]}; std::fwrite(b, 1, 3, pf); }
										std::fclose(pf);
									}
								}
							}
						}
						ss_result = bad_frames ? 1 : 0;
						printf("tb_hs: SAVESTATE ROUND TRIP: %zu of %zu frames differ (frame 0 excluded) -> %s\n", bad_frames, ss_after_load.size(), bad_frames ? "FAIL" : "PASS");
					}
					ss_phase = 0;
				}
			}
			if (ss_rep && (long)frame_count >= ss_from && ((long)frame_count - ss_from) % ss_rep == 0 && !top.ss_busy) { top.ss_save = 1; ss_pending_clear = true; }
			if ((long)frame_count == ss_save_frame && ss_phase == 0) { top.ss_save = 1; ss_pending_clear = true; ss_phase = 1; ss_req_tick = clk_sys_ticks; printf("tb_hs: savestate SAVE requested at frame %u\n", frame_count); }
			if ((long)frame_count == ss_load_frame && ss_phase == 0) { top.ss_load = 1; ss_pending_clear = true; ss_phase = 3; ss_req_tick = clk_sys_ticks; printf("tb_hs: savestate LOAD requested at frame %u\n", frame_count); }
			last_frame_nonzero_px = nonzero_px;
			if (frame_count < 5 || frame_count % 50 == 0)
				printf("tb_hs: frame %u: %ld/%d nonzero pixels\n", frame_count, nonzero_px, SCREEN_W * SCREEN_H);
			frame_count++;
		}
		prev_frame_done = frame_done_now;

		{
			bool cw = top.dbg_host_cmd_we, rw = top.dbg_mcu_reply_we;
			if (cw && !prev_cmd_we) { host_cmds++; if (log_host) fprintf(stderr, "F%03u 68K W cmd %02x\n", frame_count, (unsigned)top.dbg_host_cmd); }
			if (rw && !prev_reply_we && (int)top.dbg_mcu_reply != last_reply) { host_replies++; last_reply = top.dbg_mcu_reply; if (log_host) fprintf(stderr, "F%03u MCU reply %02x\n", frame_count, (unsigned)top.dbg_mcu_reply); }
			prev_cmd_we = cw; prev_reply_we = rw;
			bool pv = top.dbg_prot_valid;
			static FILE *prot_tf = std::getenv("TB_PROT_TRACE") ? fopen(std::getenv("TB_PROT_TRACE"), "w") : nullptr;
			if (pv && !prev_prot_valid) { prot_instrs++; prot_last_pc = top.dbg_prot_pc; if (prot_tf) fprintf(prot_tf, "%04X\n", (unsigned)prot_last_pc); }
			prev_prot_valid = pv;
			bool pb = top.dbg_prot_bus_rd || top.dbg_prot_bus_wr;
			static bool log_pb = std::getenv("TB_LOG_PROTBUS") != nullptr;
			if (pb && !prev_prot_bus) { prot_bus_accesses++; if (log_pb || (log_host && prot_bus_accesses <= 40)) fprintf(stderr, "F%03u c=%llu PROT %s %05x\n", frame_count, (unsigned long long)clk_sys_ticks, top.dbg_prot_bus_wr ? "W" : "R", (unsigned)top.dbg_prot_addr); }
			prev_prot_bus = pb;
			bool cf = top.dbg_nmk214_cfg_we;
			if (cf && !prev_cfg_we) { cfg_writes++; if (log_host) fprintf(stderr, "F%03u NMK214 cfg %02x\n", frame_count, (unsigned)top.dbg_nmk214_cfg_data); }
			prev_cfg_we = cf;
		}
		bool snd_valid_now = top.dbg_nmk004_valid;
		if (snd_valid_now && !prev_snd_valid) {
			snd_instrs++;
			snd_last_pc = top.dbg_nmk004_pc;
			// NMK-24 ordering probe. $0082 is the INTT1 handler (DECW ($30) /
			// JR Z,$00A7); $00A7 is LD (FFC8),#01, which asserts the 68000
			// reset, immediately followed by JP $0000. Counting both, with the
			// tick of the FIRST of each, says whether the watchdog reset leads
			// the 68000 halt or trails it.
			if (snd_last_pc == 0x0082) { wd_isr++; if (!wd_isr_first) wd_isr_first = clk_sys_ticks; }
			if (snd_last_pc == 0x00A7) { wd_fire++; if (!wd_fire_first) wd_fire_first = clk_sys_ticks;
				fprintf(stderr, "NMK-24: NMK004 watchdog FIRED at tick %llu (ISR entries so far %lu, 68000 spin first seen %llu)\n",
					(unsigned long long)clk_sys_ticks, wd_isr, (unsigned long long)spin_first); }
		}
		prev_snd_valid = snd_valid_now;

		// TB_TRAP_PC=<hex>: ring-buffer the last 64 completed bus cycles
		// (addr, data at AS release, R/W, FC) and dump them when the CPU
		// fetches from that PC (an exception handler, say), then stop.
		static uint32_t trap_pc = std::getenv("TB_TRAP_PC") ? strtoul(std::getenv("TB_TRAP_PC"), nullptr, 16) : 0xFFFFFFFF;
		static uint32_t cur_addr = 0, cur_data = 0; static uint8_t cur_w = 0, cur_fc = 0;
		if (!top.dbg_as_n) { cur_addr = (uint32_t)top.dbg_eab << 1; cur_data = top.dbg_data; cur_w = top.dbg_write; cur_fc = (top.dbg_fc2 << 2) | (top.dbg_fc1 << 1) | top.dbg_fc0; }
		if (!prev_as_n && top.dbg_as_n) {
			int i = ring_n++ & 63; ring_addr[i] = cur_addr; ring_data[i] = cur_data; ring_w[i] = cur_w; ring_fc[i] = cur_fc; ring_t[i] = clk_sys_ticks;
		}
		bool as_n_now = top.dbg_as_n;
		// NMK-24 stuck-bus-cycle detector. The frozen run shows the 68000
		// executing ~nothing while pause_cpu accounts for only ~5% of those
		// frames, which means it is stalled waiting for a DTACK that never
		// arrives -- i.e. ASn held low indefinitely. Record the longest
		// unbroken ASn-low stretch and the address it was on.
		if (!as_n_now) {
			if (as_low_since == 0) as_low_since = clk_sys_ticks;
			uint64_t held = clk_sys_ticks - as_low_since;
			if (held > as_low_max) { as_low_max = held; as_low_max_addr = (uint32_t)top.dbg_eab << 1;
				as_low_max_w = top.dbg_write; as_low_max_tick = as_low_since; }
		} else as_low_since = 0;
		if (prev_as_n && !as_n_now && top.dbg_fc1 && !top.dbg_fc0 && ((uint32_t)top.dbg_eab << 1) == trap_pc) {
			fprintf(stderr, "TRAP: fetch at %06X after %ld instructions; last bus cycles (tick addr data rw fc):\n", trap_pc, m68k_instrs);
			for (int k = 0; k < 64; k++) { int i = (ring_n + k) & 63; if (ring_n < 64 && i >= ring_n) continue;
				fprintf(stderr, "  %llu %06X %04X %c fc%d\n", (unsigned long long)ring_t[i], ring_addr[i], ring_data[i], ring_w[i] ? 'W' : 'R', ring_fc[i]); }
			break;
		}
		if (prev_as_n && !as_n_now && top.dbg_fc1 && !top.dbg_fc0) {
			m68k_instrs++;
			m68k_last_pc = (uint32_t)top.dbg_eab << 1;
			// The boot code at $007E82 writes 60FE (BRA *) to $0FEF00 and
			// $007F2A jumps there, so a fetch at $0FEF00 is the 68000 parking
			// itself. Record the first one to order it against the watchdog.
			if (m68k_last_pc == 0x0FEF00) { spin_hits++; if (!spin_first) spin_first = clk_sys_ticks; }
			if (clk_sys_ticks >= last_quarter_start) recent_pcs.insert(m68k_last_pc);
			static long trace_max = std::getenv("TB_TRACE_MAX") ? atol(std::getenv("TB_TRACE_MAX")) : 2000000;
			if (m68k_trace && m68k_instrs <= trace_max) fprintf(m68k_trace, "%06X\n", m68k_last_pc);
		}
		prev_as_n = as_n_now;

		bool ym_we_now = top.dbg_ym_we;
		if (ym_we_now && !prev_ym_we) ym_writes++;
		prev_ym_we = ym_we_now;

		bool oki0_we_now = top.dbg_oki0_we;
		if (oki0_we_now && !prev_oki0_we) oki0_writes++;
		prev_oki0_we = oki0_we_now;

		bool oki1_we_now = top.dbg_oki1_we;
		if (oki1_we_now && !prev_oki1_we) oki1_writes++;
		prev_oki1_we = oki1_we_now;
	}

	printf("tb_hs: ran %llu clk_sys cycles\n", (unsigned long long)g_run_cycles);
	printf("tb_hs: === NMK-24 hiscore state ===\n");
	printf("tb_hs:   configured=%d  pause_cpu cycles=%u (%.2f%% of run)  hiscore RAM writes=%u\n",
	       (int)top.hs_configured_o, (unsigned)top.dbg_hs_pause_cycles,
	       100.0 * top.dbg_hs_pause_cycles / (double)g_run_cycles,
	       (unsigned)top.dbg_hs_writes);
	printf("tb_hs:   first pause at frame %u tick %llu, last pause tick %llu, longest unbroken pause %ld cycles\n",
	       frame_at_first_pause, (unsigned long long)pause_first,
	       (unsigned long long)pause_last, longest_pause);
	printf("tb_hs:   STILL PAUSED AT END OF RUN: %s\n", top.hs_pause_o ? "YES" : "no");
	printf("tb_hs:   MCU writes dropped: %u\n", (unsigned)top.dbg_hs_prot_drop);
	printf("tb_hs: distinct 68000 fetch PCs in the final quarter of the run: %zu\n", recent_pcs.size());
	{
		int shown = 0;
		printf("  sample: ");
		for (auto pc : recent_pcs) { if (shown++ > 20) { printf("..."); break; } printf("$%06X ", pc); }
		printf("\n");
	}
	printf("tb_hs: NMK004 executed %ld instructions, last fetch PC=$%04X\n", snd_instrs, snd_last_pc);
	printf("tb_hs: NMK004 clock: %u pulses delivered, %u withheld for ROM fetches (%.3f%%)\n",
	       (unsigned)top.dbg_nmk004_cen_total, (unsigned)top.dbg_nmk004_stall_total,
	       top.dbg_nmk004_cen_total ? 100.0 * top.dbg_nmk004_stall_total / (top.dbg_nmk004_cen_total + top.dbg_nmk004_stall_total) : 0.0);
	printf("tb_hs: 68000 executed %ld instructions, last fetch PC=$%06X\n", m68k_instrs, m68k_last_pc);
	printf("tb_hs: protection MCU executed %ld instructions, last PC=$%04X, %ld shared-bus accesses, 68000 HALT=%d, NMK214 config writes %u\n",
	       prot_instrs, prot_last_pc, prot_bus_accesses, (int)top.dbg_halt_68k, cfg_writes);
	printf("tb_hs: host latch: %u commands, %u distinct replies\n", host_cmds, host_replies);
	if (std::getenv("TB_DUMP_RING")) {
		printf("NMK-24: last %d completed bus cycles before end of run (tick addr data rw fc):\n",
		       ring_n < 64 ? ring_n : 64);
		for (int k = 0; k < 64; k++) { int i = (ring_n + k) & 63; if (ring_n < 64 && i >= ring_n) continue;
			printf("  %llu %06X %04X %c fc%d\n", (unsigned long long)ring_t[i], ring_addr[i],
			       ring_data[i], ring_w[i] ? 'W' : 'R', ring_fc[i]); }
	}
	printf("NMK-24: longest unbroken ASn-low (stalled bus cycle) %llu cycles at %06X %c, starting tick %llu\n",
	       (unsigned long long)as_low_max, as_low_max_addr, as_low_max_w ? 'W' : 'R',
	       (unsigned long long)as_low_max_tick);
	printf("NMK-24: watchdog ISR($0082) %lu entries (first tick %llu); "
	       "watchdog FIRE($00A7) %lu (first tick %llu); "
	       "68000 spin($0FEF00) %lu fetches (first tick %llu) -> %s\n",
	       wd_isr, (unsigned long long)wd_isr_first,
	       wd_fire, (unsigned long long)wd_fire_first,
	       spin_hits, (unsigned long long)spin_first,
	       (!wd_fire && !spin_hits) ? "neither happened"
	       : (!wd_fire)             ? "68000 parked, watchdog never fired"
	       : (!spin_hits)           ? "watchdog fired, 68000 never parked"
	       : (spin_first < wd_fire_first) ? "68000 PARKED FIRST -- watchdog is downstream"
	                                      : "WATCHDOG FIRED FIRST -- reset is upstream");
	printf("tb_hs: NMK004 wrote to YM2203 %ld times, OKI0 %ld times, OKI1 %ld times\n", ym_writes, oki0_writes, oki1_writes);
	printf("tb_hs: OKI ADPCM fetch audit: oki0 %u of %u sample bytes unserved at latch, oki1 %u of %u\n",
	       (unsigned)top.dbg_oki0_adpcm_unserved, (unsigned)top.dbg_oki0_adpcm_total,
	       (unsigned)top.dbg_oki1_adpcm_unserved, (unsigned)top.dbg_oki1_adpcm_total);
	printf("tb_hs: OKI cen stall audit: %u cen pulses, withheld by cache stall oki0 %u (%.4f%%), oki1 %u (%.4f%%)\n",
	       (unsigned)top.dbg_oki_cen_total,
	       (unsigned)top.dbg_oki0_stall_cen, top.dbg_oki_cen_total ? 100.0 * top.dbg_oki0_stall_cen / top.dbg_oki_cen_total : 0.0,
	       (unsigned)top.dbg_oki1_stall_cen, top.dbg_oki_cen_total ? 100.0 * top.dbg_oki1_stall_cen / top.dbg_oki_cen_total : 0.0);
	if (audio_f) fclose(audio_f);
	printf("tb_hs: rendered %u video frame(s); last frame had %ld/%d nonzero pixels\n",
	       frame_count, last_frame_nonzero_px, SCREEN_W * SCREEN_H);
	if (m68k_trace) fclose(m68k_trace);
	if (ss_save_frame >= 0) printf("tb_hs: savestate result: %s\n", ss_result == 0 ? "PASS" : ss_result == 1 ? "FAIL" : "INCOMPLETE (run longer)");
	top.final();

	return (ss_save_frame >= 0 && ss_result != 0) ? 1 : 0;
}
