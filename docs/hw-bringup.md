# Hardware bring-up architecture

Pilot family: **tdragon2** (Tier 3, Family C — shares an identical
`MACHINE_CONFIG` with `macross2`, so this same `.rbf` serves both; the
`.mra` is the only per-game file). Chosen as the pilot per explicit
direction (originally proposed `cactus`/Tier 1, redirected to
`tdragon2`).

## Why this isn't just a wrapper around the existing cores

Every one of the 18 sim-verified cores loads all ROMs via `$readmemh`
into zero-latency arrays, and every CPU wrapper ties its wait-state
input to an always-ready constant (`fx68k`'s `DTACKn = ASn | iack_cycle`,
`T80s`'s `WAIT_n(1'b1)`, `jt6295`'s `rom_ok(1'b1)`). None of that is
real for hardware: the DE10-Nano's Cyclone V (`5CSEBA6`) has on the
order of ~690KB of on-chip embedded memory (M10K blocks) total, and a
single game's ROM set is typically several MB — everything has to live
in the board's own SDRAM chip, accessed through `rtl/sdram.sv`'s
4-port, ~8-`clk`-cycle-latency, toggle-style req/ack interface, not a
0-latency array.

## Decision: (almost) everything through SDRAM, real wait-states everywhere

Considered putting small/latency-critical ROMs (CPU program ROMs,
`fgtile`) in on-chip BRAM and only the bulk graphics/sample ROMs in
SDRAM. Rejected: `audiocpu`+`fgtile` alone would already use ~256KB,
and this project's own existing work RAM (mainram/bgvram/txvram/
palette/z80ram/snap_buf + the double-buffered full-frame sprite
composite plane, `sprite_plane[0:1][0:SCREEN_W*SCREEN_H-1]` — ~215KB by
itself) already uses on the order of 365KB. That leaves an
uncomfortably thin margin, and — more importantly — it doesn't
generalize: bigger ROMs in later families (`raphero`'s sprite ROM alone
is 6MB) would blow the on-chip budget even with this split.

Instead: **every ROM region goes through SDRAM**, with real per-consumer
wait-state handling, and BRAM is reserved for what's genuinely small and
either random-access work RAM or a tiny fixed table:

- `mainram`/`bgvram`/`txvram`/`palette`/`z80_ram`/`snap_buf`/
  `sprite_plane` double buffer — unchanged, stay on-chip (this is
  writable working state, not ROM, and was never a candidate to move).
- `nmk_irq`'s V/H-timing PROMs (256 bytes each) — tiny, loaded via
  `ioctl_download` into a small on-chip table instead of `$readmemh`,
  same as today just download-driven.
- Every actual ROM region (`maincpu`, `audiocpu`, `fgtile`, `bgtile`,
  `sprites`, `oki1`, `oki2`) — SDRAM, real req/ack.

This is a genuine, precedented trade-off already established elsewhere
in this project: adding real wait-state latency to CPU-visible memory
access changes exact cycle timing relative to the already
oracle-verified 0-wait simulation baseline, in the same class as the
already-accepted TLCS-90 protection-MCU timing drift and the jt03
busy-poll timing sensitivity documented throughout Tier 2-5. The CPU
*decode*/*flag* correctness already verified against the MAME oracle is
untouched by this — only wall-clock cycle relationships change, and
this project has repeatedly shown these games tolerate that (they
already ran/rendered correctly under multiple different documented
cycle-timing imperfections before this).

`fx68k` (`DTACKn`), `T80s` (`WAIT_n`), and jotego's `jt6295`
(`rom_addr`/`rom_data`/`rom_ok`) already have real wait-state support
built into their interfaces — this was jotego's/the fx68k author's own
design intent, unused until now because every existing top-level tied
these to constants. No CPU/sound-chip core changes are needed, only
driving these pins for real.

## Additive-parameter pattern (protects the 17 other already-committed sims)

`video_macross2.sv` is shared, unmodified, between `macross2` and
`tdragon2`'s own already-committed, oracle-verified simulations. To
avoid any risk of regressing those: every core/video module gets a new
`HW_ROMS` parameter, default `0`. At `HW_ROMS=0` (the default, used by
every existing sim testbench, unchanged), the module behaves exactly as
it does today — same `$readmemh` arrays, same 0-latency reads, same
ports. At `HW_ROMS=1` (used only by the new hardware top-level), the
`$readmemh` arrays are replaced by real req/ack ports to external SDRAM.
This means the 17 non-pilot cores need zero changes and carry zero
regression risk from this work; only `tdragon2_core.sv` and
`video_macross2.sv` (and, by extension, `macross2` whenever it becomes
the second hardware target) gain the new parameter/ports, with the
default path byte-for-byte unchanged.

## SDRAM port assignment (`rtl/sdram.sv`'s 4 req/ack ports)

`sdram.sv` is word-addressed (`addr[24:1]`, 24-bit word address → 32MB
byte space) with a toggle-style req/ack handshake (caller flips `req`,
waits for `ack` to mirror it), and **every read returns the aligned
word pair containing the requested address**: `doutN` is the requested
word, `doutN_pair` is `{word(addr|1), word(addr&~1)}`. Internally that
is two READ commands in one activation (the second with auto-precharge)
for one extra cycle on the data bus — the column/row split is
column = `a[9:1]`, row = `a[22:10]` so a pair shares a row. Writes stay
single-word. The wrappers (`sdram_req.sv`, `sdram_arb.sv`) pass the pair
through; `rom_cache1.sv` is a 2-word line, `tile_prefetch_byte.sv` caches
4-byte / 8-pixel groups. Four physical ports, more than four logical
consumers, so consumers that don't need simultaneous access share a
port through a tiny round-robin arbiter:

- **Port 0** — `ioctl_download` writes (only active before/between
  play, core held in reset) **and** 68000 program-ROM reads (mutually
  exclusive in time with download, so no arbiter needed, just a mux on
  `ioctl_download`).
- **Port 1** — sprite tile reads, alone (`video_macross2.sv`'s port B
  with `TX_EXTERNAL=1`; see "Slowdown" below for why the sprite fetch
  needs a port to itself).
- **Port 2** — BG tile reads, alone (`video_macross2.sv`'s port A).
- **Port 3** — TX tile reads (the video module's `txc_*` channel, top
  priority) + the sound consumers (Z80 or TLCS-90 program ROM, OKI0,
  OKI1; NMK004 and protection MCU on gunnail), fixed-priority arbiter.

This is the third layout. The second (2026-09-08) had port 1 = sound
consumers and port 3 = TX + sprites; the sprite fetch then lost about a
quarter of its frame budget waiting behind TX transactions.

This is the second layout. The first put BG + TX + sprites on port 2
behind one 3-way arbiter and the OKIs on port 3, and `rtl/sdram.sv`'s
mode 0 served port 3 only when the others were idle. That failed on real
hardware for a throughput reason the simulation could not show (see
"SDRAM clock" below for the numbers): the two real-time tile layers each
need a word per 4 pixels, and every single-word transaction costs a
full handshake round trip — consumer to `sdram_req`, toggle, two clock
crossings, arbitration behind up to three other ports, the transaction,
the copy, the ack back — of which the SDRAM itself is only ~4 of ~12
`clk_sys` cycles. Serialised on one port the two layers could not both
be fed; on two ports their round trips overlap. Mode 0 is now a plain
4-port round-robin so port 3 gets a fair share.

## BG/TX tile fetch: prefetching word cache, not a line buffer

`video_macross2.sv` computes the wanted ROM byte combinationally from
the pixel being drawn (its address math is per-pixel: `bg_byte_addr`
from `{bg_code, bg_py, bg_px}`, the TX equivalent from
`{code, tx_py, tx_px}`). The first hardware version put a 1-word
on-demand cache (`rom_cache1_byte`) behind that, non-blocking: a miss
served the previous word rather than stalling the raster. That is only
as good as the fetch round trip is short — the request can only start
when the first pixel that needs the word is already on screen — and
even at 96MHz it left a garbage column at x=0..6 (cold cache at line
start) and dashes wherever the sprite pass was busy.

The real-time layers now go through `rtl/tile_prefetch_byte.sv`, which
separates the request stream from the use stream. A **lookahead**
pixel, 16 ahead of the one being drawn (`x_look`; the 9-bit wrap
mirrors `rd_x = hcount - 28`, so the line's first words are fetched
during the preceding horizontal blank, after `vcount` has stepped),
owns the VRAM read port and issues fetches four words ahead; the **use**
pixel looks its word up in a small fully-associative cache by
tile-space tag (`{line_y, line_x>>2}` — a position, not a ROM address,
because the use pixel has no VRAM read of its own; the entry carries the
VRAM word so the palette bits come from the right tile too). Steady
state holds word(x)..word(x+16), ~80 `clk_sys` of slack per fetch
instead of zero. `HW_ROMS=0` is untouched and stays bit-identical to the
oracle-verified sims (checked by hash after every change here).

Sprites keep the 1-word cache with a real blocking wait: their fetch is
an FSM-paced compositing pass, not tied to `ce_pix`.

## SDRAM clock: 96MHz `clk_ram`, toggle-handshake CDC into `clk_sys`

The first version of this design ran `rtl/sdram.sv` (and the real
`SDRAM_CLK` pin) directly at the 40MHz `clk_sys`, on the reasoning that
SDR SDRAM timing is specified in clock cycles (so `CAS_LATENCY=3` and
`RASCAS_DELAY=2` stay legal at 40MHz) and that a single clock domain
means zero clock-domain-crossing logic. That reasoning was correct as
far as it went, and it was what got the games booting on real hardware.
It was wrong about bandwidth. Both games showed **horizontal smearing
of every tilemap row on real hardware**, reproduced exactly in the
`HW_ROMS=1` Verilator frames (`sim/rtl/tdragon2_hw/`), and the arithmetic
is unforgiving:

- BG and TX tiles are 4bpp, so each layer needs a fresh 16-bit word
  every 4 pixels. At the 6.4MHz-equivalent pixel rate (`ce_pix` every
  ~5 `clk_sys` cycles) that is one word per ~20 `clk_sys` cycles **per
  layer**, plus sprites on the same port.
- `rtl/sdram.sv` performs single-word transactions of ~9 cycles each
  (ACTIVATE, `RASCAS_DELAY`, READ, `CAS_LATENCY`, auto-precharge), one
  at a time across all four ports, plus refresh.
- That is ~192 tilemap transactions per ~2560-cycle scanline, ~67% of
  the whole bus by itself, before the 68000/Z80/OKI ports get a turn.
  The per-tile caches in `video_macross2.sv` are deliberately
  non-blocking (a miss serves the previous byte rather than stalling
  the raster), so every miss is a horizontal streak.

The fix is the standard MiSTer arrangement, and the one
Arcade-TMNT_MiSTer runs this identical controller with: a second
output of `rtl/pll.v` at **96MHz** (`clk_ram`, 50MHz × 48/25, same VCO
as the 40MHz `clk_sys`) clocks `rtl/sdram.sv`, so a transaction takes
~94ns instead of ~225ns and the tilemap layers use roughly a quarter of
the bus. Every consumer stays on `clk_sys`; nothing in the already
oracle-verified clock-enable arithmetic changes. The crossing lives in
exactly two places:

- `rtl/sdram.sv` brings each port's toggle-style `reqN` in through a
  2-flop synchronizer before arbitration, and read data goes into a
  **per-port** `doutN_r` register (the original single shared `dout`
  was only safe when the consumer sampled it the cycle after `ack`).
- `rtl/sdram_req.sv` — which every consumer already goes through,
  including `sdram_arb.sv`'s internal instance — brings `ack` back
  through a 2-flop synchronizer. The payload direction needs nothing:
  `addr/we/din` are held stable from the `req` toggle until `ack`, and
  the controller only samples them after its own synchronizer has seen
  the toggle. Both synchronizers are unconditional; in a single-clock
  configuration they just add two cycles of latency (the standalone
  `sdram_test`/`rom_cache1_test`/`sdram_arb_test` sims still pass).

Two lessons from getting this onto hardware, both worth more than the
design itself:

1. **`SDRAM_DQ` must be captured by exactly one register.** The first
   96MHz build latched `SDRAM_DQ` straight into the four per-port
   registers. Timing closed, synthesis and the fitter were silent, and
   both games booted — with fine vertical noise in every tile and
   broken sample playback. The QSF's `FAST_INPUT_REGISTER ON -to
   SDRAM_DQ[*]` can only pack one register into the pad's I/O cell; the
   other three sampled the pins through unconstrained routing, which at
   a 10.4ns period is a coin toss. The controller now captures into the
   single `dout` (I/O-cell packable) and copies it into the completing
   port's register one cycle later, toggling that port's `ack` in the
   same cycle; the arbiter masks a port out while that copy is in
   flight (`done_port`), because otherwise it looks pending for one
   extra cycle and gets re-granted as a duplicate transaction whose
   completion toggles `ack` a second time (the standalone sims caught
   that one immediately: reads of 0x0000).
2. **Each PLL output needs its own exclusive clock group in the SDC.**
   Both clocks come from one VCO, so a single group containing both
   would make TimeQuest time every `clk_sys`↔`clk_ram` path
   synchronously against the worst-case edge relationship of a
   25ns/10.4ns pair (~2ns, every 125ns) and fail on the payload paths
   the handshake makes irrelevant. `NMK16_Macross2.sdc`/`SdramTest.sdc` build
   the groups with a `foreach_in_collection` over
   `emu|pll|altpll_component|*PLL_OUTPUT_COUNTER|divclk`, so it stays
   correct whatever Quartus names the counters (`generic_pll1`/
   `generic_pll2` today).

`REFRESH_CYCLES` moved from 240 (7.8µs at 40MHz) to 740 (7.7µs at
96MHz). `SdramTest` rebuilt at 96MHz shows the full-512KB Phase 1 clean
apart from its documented shared-address-0 artifact, and the NMK16_Macross2
build closes timing on both domains with margin (96MHz domain: ~1.2-1.6ns
setup / 0.45ns hold slack, Fmax ~108MHz; 40MHz domain: ~3.2-5.4ns setup).
The Verilator harnesses (`sim/rtl/*_hw/`) drive `clk_ram` at three
edges per `clk_sys` cycle by default — a 120MHz-equivalent, more
generous than real hardware since 96/40 is not an integer ratio;
`TB_RAM_PER2=5` gives a 100MHz-equivalent — and the smearing is gone
from their frames.

Three more things the hardware taught after the clock change, none of
which the 3:1 simulation reproduced:

1. **Throughput, not latency, is the limit for single-word fetches.**
   With the prefetch cache on a single shared video port the BG layer
   still missed on two thirds of the screen — measured directly with
   `DBG_MISS_PAINT` (a `video_macross2.sv`/`tdragon2_core.sv` parameter
   that paints BG-cache misses magenta and TX misses cyan; the miss
   counts in a capture are then a pixel count — but subtract the game's
   own pure-magenta/cyan pixels, see item 3). Each fetch's round trip
   is ~12 `clk_sys` uncontended and more behind other ports, against the
   20 `clk_sys` the two layers have per word between them. Hence the
   port split above.
2. **`sdram_arb.sv` re-granted a just-served channel as a duplicate
   transaction.** Every hold-req-until-valid caller drops `req` one
   cycle after `valid`, and the arbiter re-scanned in that same cycle;
   the duplicate's completion was then delivered as the caller's NEXT
   request's data. It had been silently doubling every arbitrated video
   fetch, and became a hard failure — a silent, spinning Z80 executing
   corrupted program bytes — the moment the Z80 ROM fetch moved from a
   direct `sdram_req` (rising-edge triggered, immune) onto port 1's
   arbiter. The arbiter now holds a served channel off until its `req`
   has been seen low. The `*_hw` testbenches' Z80 write counters
   (YM2203/OKI writes) caught it in simulation once the port move was
   simulated: 41 YM2203 writes instead of ~21,000.
3. **Two words per transaction.** With the split ports, the 16-pixel
   lookahead and the arbiter fix, the painted-miss captures still
   showed a few hundred to ~2000 "miss" pixels in two scenes. Those
   turned out to be a measurement error: the paint detector (pure
   magenta / pure cyan in a capture) was counting genuine game colours
   — the pink separator lines of the Macross II HUD bar and the teal
   border of tdragon2's score panel — which is why the counts were
   byte-identical across three otherwise different builds. Real misses
   were already indistinguishable from zero. The pair read was built
   before that was understood and is kept as a margin improvement (the
   68000 executes ~8-10% more instructions per sim run, i.e. fewer wait
   states; every consumer's transaction count halves), verified the same
   way as everything else here. Every read now returns the aligned
   word pair (see the port-assignment section): a second
   READ to the odd column in the same activation, auto-precharge on the
   second, the free-running single `SDRAM_DQ` capture register copied
   twice (even word at READY+1, odd at READY+2, ack after the second),
   `doutN_pair` on every port, 8-pixel tags and 32-bit entries in
   `tile_prefetch_byte`, a 2-word line in `rom_cache1` (so the 68000,
   Z80, OKI and sprite fetches halve too). One extra bus cycle per
   transaction buys half the transactions everywhere, because the
   handshake round trip, not the SDRAM, is the cost. The per-word
   ROM-fetch checksum reference tables under `rtl/tdragon2/*fetch_*.hex`
   (a disconnected diagnostic) were generated for single-word fetches
   and no longer match the fetch sequence; `rom_csum` (DTACK-gated) is
   unaffected.

## ROM-loading / `.mra` scheme

One HPS_IO `ioctl_index` (`0`), one `.mra` `<rom index="0" zip="..."
md5="none">` block whose `<part>` entries are listed in the *same order*
as `ROM_START`'s own regions — this concatenates into one download
stream at fixed byte offsets, which the core's own SDRAM-write demux
splits by address range into the right destination (mirrors
`docs/mra-workflow.md`'s already-decided approach and this project's
existing `tools/mkrom.py`/`mkgfxrom.py` sim-ROM-concatenation logic,
just re-expressed as MRA XML instead of a raw hex dump). Byte-swap
handling (`ROM_LOAD16_WORD_SWAP` etc.) that the sim tools apply at
build time has no equivalent in the on-the-fly ioctl stream — the core
itself must un-swap at read time instead (or the address decode must
account for it), since the `.mra` can't re-order bytes within a `<part>`.

tdragon2's own `ROM_START` (`nmk16.cpp`) byte layout, base offsets
chosen to leave headroom for bigger games later:

| Region | Bytes | Offset |
|---|---|---|
| maincpu | 0x080000 | 0x000000 |
| audiocpu | 0x020000 | 0x080000 |
| fgtile | 0x020000 | 0x0A0000 |
| bgtile | 0x200000 | 0x0C0000 |
| sprites | 0x400000 | 0x2C0000 |
| oki1 | 0x200000 | 0x6C0000 |
| oki2 | 0x200000 | 0x8C0000 |

Total 0xAC0000 (~10.75MB) of the 32MB SDRAM address space this scheme
addresses.

## Foundational primitives built and standalone-verified

Three new reusable modules, each verified in isolation against a real
`rtl/sdram.sv` + a new behavioral chip model (`sim/models/sdram_model.sv`,
a minimal JEDEC-command-level SDR SDRAM simulation, not timing-accurate
but functionally faithful — real ACTIVE/READ/WRITE/auto-precharge
semantics) before ever being wired into a core:

- **`rtl/sdram_req.sv`** — single-port req/ack wrapper hiding
  `sdram.sv`'s own toggle-style handshake behind a plain
  addr/we/din/req→busy/valid/dout interface. Verified
  (`sim/rtl/sdram_test/`): 80,000 read/write checks across all 4 real
  `sdram.sv` ports contending simultaneously, zero mismatches.
- **`rtl/sdram_arb.sv`** — N-way round-robin arbiter multiplexing
  several logical consumers onto one physical `sdram_req.sv`/port (e.g.
  BG+TX+sprite tile fetch sharing one port). Verified
  (`sim/rtl/sdram_arb_test/`): 45,000+ checks across 3 arbitrated
  channels, zero mismatches, no starvation.
- **`rtl/rom_cache1.sv`** — the primitive every ROM consumer in this
  project's hardware work is actually built on: a 1-entry cache over
  one `sdram_req`/`sdram_arb` channel, presenting "data for whatever
  address you want right now, or not ready yet," refetching
  automatically on any address change and correctly tracking a request
  still in flight even if the consumer's own address moves on again
  before it completes. Verified (`sim/rtl/rom_cache1_test/`): 5,000
  stable-address reads (the CPU-bus-cycle shape) + 500 moving-target
  convergence checks, zero mismatches.

**A real bug was found and fixed in `sdram_req.sv` during `rom_cache1`
verification**: its original accept condition (`req && !pending`)
checked `req` by *level*. `rom_cache1` (correctly, per its own
documented contract) holds `sd_req` high continuously from issue until
`sd_valid` arrives. Since `sdram_req.sv`'s own internal `pending`
clears exactly one cycle *before* the caller has a chance to react and
drop its own request line, there is exactly one cycle where
`sdram_req.sv` sees `req==1` (the stale tail of the just-completed
request) and its own `pending==0` simultaneously — misreading this as
a brand-new request and silently re-issuing a duplicate fetch of the
*old* address, then handing that stale data to whatever *new* request
the caller made next. Root-caused via a real per-cycle signal trace
(temporary debug ports, since removed) after the bug reliably
reproduced on the second read of a two-read test. Fixed with proper
rising-edge detection (`req && !req_prev && !pending`) — confirmed
backward-compatible with `sdram_arb.sv`'s own internal one-cycle-pulse
usage (a pulse's rising edge is unaffected by edge- vs level-triggering)
via a full regression re-run of both earlier standalone tests after the
fix: `sdram_req` 80,000/80,000 unchanged, `sdram_arb` 45,109/45,109
unchanged.

## Real-hardware bring-up: the black-screen root cause

Both tdragon2 and macross2 first booted to a solid black screen with
silent audio on a real DE10-Nano (deployed over SSH/rsync to
`/media/fat/_Arcade/`, observed via a direct-video capture box), despite
the `HW_ROMS=1` Verilator testbenches passing. The investigation is
worth recording because the eventual root cause was small, and several
plausible-looking leads along the way were not it.

**Root cause: `ioctl_download` SDRAM writes were not gated on
`ioctl_index`.** `NMK16_Macross2.sv` never connected `hps_io`'s `ioctl_index`
output, and `tdragon2_core.sv`'s `sd0_inst` wrote SDRAM on *any* ioctl
session. The MiSTer `.mra` loader sends **two** sessions per game load:
the single `<rom index="0">` block (every ROM region, at the byte
offsets in the table above), and then the `<switches>` DIP block as a
separate session on **index 254** — up to 8 raw bytes, and
`sys/hps_io.sv`'s `FIO_FILE_TX` resets `ioctl_addr` to 0 at the start
of every session. So the DIP bytes (`F7,FF,00` for tdragon2) were
written to SDRAM word 0 onward — the 68000's own reset vector — *after*
the ROM had been correctly loaded there. The CPU then booted from a
garbage SP/PC every time. The official MiSTer MRA docs specify exactly
this (index 254, raw bytes, "instead of the status bits"), and every
working arcade core checked (Arcade-TMNT, Arcade-Darius, jotego's
jtframe `IDX_ROM`/`IDX_DIPSW=254`) qualifies ROM writes on
`ioctl_index == 0`.

**Fix:** `tdragon2_core.sv` takes `ioctl_index`, and `sd0_inst`'s
`we`/`wrl`/`wrh`/`req` are gated by
`ioctl_rom_wr = ioctl_download && ioctl_index == 16'd0`. `NMK16_Macross2.sv`
also now captures the index-254 block into `dip_sw[0:7]` and drives
`dsw1_i`/`dsw2_i` and the hidden game-select bit (`dip_sw[2][0]`) from
it — the previous `status[15:0]`/`status[16]` wiring never received DIP
data at all, for the same reason. Sim testbenches tie `ioctl_index` to
`16'd0` (they only ever streamed the ROM, which is precisely why they
never reproduced this).

**Verification on hardware** (all read back from on-screen diagnostic
barcodes decoded from direct-video captures): `ioctl_session_count=2`,
`ioctl_last_index=254`, the index-254 session's word at address 0 =
`0xFFF7` (= the `.mra`'s own `F7,FF`); after the gate, all four reset-
vector words correct and the CPU-bus ROM checksum `rom_csum = 0x44D8`,
matching the Verilator reference exactly — it had been `0xC465` on every
earlier run.

**What it was not** (each ruled out by a targeted real-hardware test,
kept here so nobody re-chases them): raw `rtl/sdram.sv` read/write
correctness (a standalone `SdramTest.sv` core passed a full 512KB
write/read-back sweep — though that *did* surface and fix a real,
separate bug: the file's default `REFRESH_CYCLES=850` was tuned for
~96MHz and violated the 64ms refresh spec at this project's 40MHz
`clk_sys`, now overridden to 240); the `ioctl_download` write path
(byte-exact across all 128 4KB buckets — but note the check froze after
the first 524288 bytes, so it was blind to the *later* small session);
`rom_cache1`/`sdram_req` request handshake (the corrupted reads were
genuine reads of the correct address); tRCD/tRP command spacing and the
`SDRAM_CLK` PLL phase (now parameterizable as `RASCAS_DELAY`,
`PRECHARGE_DELAY`, `SEPARATE_SDRAM_CLK`/`CLK1_PHASE_SHIFT`, all
defaulting to the original behavior — none changed the symptom); and
concurrent multi-port SDRAM contention — a `SdramTest.sv` "background
load" appeared to reproduce corruption, but only because every phase in
that test shared SDRAM address 0 onward and the background load
overwrote words 0–4095 with a different pattern. Lesson: give each
concurrent SDRAM test its own disjoint address region before drawing
conclusions.

The diagnostic instrumentation (`rom_csum`, per-bucket/per-word
checksums with `$readmemh`-loaded sim references under
`rtl/tdragon2/*_ref.hex`, the `dbg_*` ports on `rtl/sdram_req.sv`) is
left in `tdragon2_core.sv`; `NMK16_Macross2.sv` no longer draws the overlays
(reconnect the `final_rgb` ternary chain, preserved in git history, to
bring them back). The self-contained methodology — a passive checksum
tap at a fixed *transaction count*, compared between a fixed-input
Verilator run and real hardware, read out as a 16px/bit barcode — was
reliable end to end and is the recommended first tool for any future
real-hardware divergence.

## Real-hardware picture vs MAME: why it looked offset and cropped

Compared real-hardware captures of both games against snapshots from the
local MAME build (`mame -norotate -str N`, i.e. the raw 384x224
framebuffer at N seconds). MAME's display parameters for these boards —
384x224 visible, htotal 512 with the active area at 28..411, vtotal 278
with the active area at 16..239, 8MHz pixel clock — are exactly the
core's `video_timing.sv` constants and `rd_x = hcount - 28`, and the
captured picture is centred in the output, so neither the raster timing
nor the placeholder HSync/VSync placement moves the image. Four
separate things did, the first two of which are core bugs:

0. **The whole picture sat 28 pixels right and 16 lines down of MAME's.**
   Measured by cross-correlating a settled reference-sim title frame
   against the MAME snapshot: a shift of (-28, -16) matches on 83,015 of
   86,016 pixels for tdragon2 and 79,850 for Macross II — i.e. the entire
   scene, tilemaps and sprites alike, was displaced by exactly the
   blanking widths, pushing the rightmost 28 columns and bottom 16 rows
   off-screen and wrapping other-side content into the left/top margin
   (the "junk strip" on the left of every capture). Cause: MAME
   positions tilemaps and sprites in BITMAP coordinates, whose visible
   area starts at (28,16); `scrolldx(92)` and the sprite `videoshift(92)`
   are bitmap offsets, so tilemap x = screen_x + 28 - 92 + scrollx (which
   is what MAME's own "leftmost 64 pixels have to be retrieved from the
   other side" comment describes), tilemap y = screen_y + 16 + scrolly,
   and a sprite at X lands at screen X + 64. The core applied 92 to the
   screen-relative `rd_x` and nothing to `rd_y`. Fixed in
   `video_macross2.sv` by converting `rd_x`/`rd_y` (and the lookahead x)
   to bitmap coordinates (`BITMAP_X0`/`BITMAP_Y0`) before that math, and
   giving sprite pixel positions a proper mod-512 wrap so a sprite
   straddling the top or left edge shows its visible part. With both
   fixes the HW_ROMS=0 reference sim's settled title frame is
   pixel-identical to MAME's snapshot (86,016 of 86,016). This had
   survived the oracle work because frame-level pixel rendering was the
   one thing never compared against MAME (see the Tier 1 notes); the
   sibling sim-only 384-wide modules (`video_gunnail.sv`,
   `video_gunnailb.sv`, `video_powerins.sv`, `video_raphero.sv`) almost
   certainly carry the same offset and have not been touched for it.
1. **The TX (text) layer's right third was a copy of its left third.**
   The TX tilemap is 64 tiles = 512 logical pixels wide with
   `scrolldx(92)`, so screen x maps to logical `(x+420) mod 512` across
   all 384 columns. `video_macross2.sv` (inherited from
   `video_gunnail.sv`) computed that from `rd_x[7:0]`, so columns
   256..383 repeated logical 420..511 — the content of screen x 0..127.
   Symptoms, all confirmed side by side with MAME (on top of the global
   offset above): tdragon2's title
   showed the NMK logo and copyright twice and lost the "THUNDER DRAGON
   2" lettering on the right; tdragon2's right-edge HUD column
   ("PLAYER-1", "HIGH", "PLAYER-2", at x≈365..380 in the unrotated
   framebuffer) was missing; Macross II showed its logo twice, "INSERT
   COIN" as "INSERT C" and "SPECIAL THANKS" as "SPECIAL THAN". The same
   duplication was present in the HW_ROMS=0 reference sim frames, i.e.
   the earlier oracle comparison never covered the text layer's right
   third. Fixed by using the full 9-bit `rd_x` (and `x_look`) in the TX
   column math, here and in the four sibling 384-wide modules
   (`video_gunnail.sv`, `video_gunnailb.sv`, `video_powerins.sv`,
   `video_raphero.sv`); the 256-wide modules have the same expression
   but never see `rd_x >= 256`, so they are unaffected.
2. **tdragon2 is a vertical game and the core does not rotate it.** MAME
   rotates its framebuffer 270° (the `rotate="270"` in `-listxml`); the
   core outputs the raw landscape framebuffer, so on hardware the game
   appears sideways with its HUD text running vertically. The .mra's
   `<rotation>` tag does not rotate video by itself on MiSTer — the core
   has to do it, and the framework ships the standard way in
   `sys/arcade_video.v` (`screen_rotate`: a DDR3-backed rotating
   framebuffer driven from `VGA_*`, exposing `FB_*`/`DDRAM_*` which
   `NMK16_Macross2.sv` tied off at the time). That was wired in next — see
   "Orientation option" below, since extended to both quarter-turn
   directions plus a Flip screen option on all three cores.
3. **The black borders are the MiSTer's own scaler setting.** The box's
   `MiSTer.ini` has `vscale_mode=1` (integer vertical scale only): 224
   lines fit 1080 at 4x = 896 lines (83% of the height), and the 4:3
   aspect then gives 1195 of 1920 columns (62%) — exactly the 480x448
   region measured in the 576x720 captures. That is a user preference,
   not core behaviour; `vscale_mode=0` fills the height.

## Sprites missing or garbled in the attract demos

Symptom (both games, hardware): during the attract demos only the
static HUD/life icons appeared; the player, enemies, bullets and
Macross II's mech — everything that changes from frame to frame — were
missing or garbled, while the title screens were pixel-identical to
MAME. Two things were wrong, found in this order:

1. **The sprite-table snapshot was a state of the draw FSM**, reachable
   only once a draw pass had finished. In the zero-latency sim a pass
   always finishes well inside a frame, so the copy happened at the DMA
   trigger as in MAME; on real hardware a sprite-heavy pass (every pixel
   waits on an SDRAM fetch) can outlast the frame, and the copy then
   landed at an arbitrary point in the 68000's own frame, mid-update of
   the table. That is a real hardware-only hazard and is fixed — the
   snapshot is now its own engine, copying at the trigger into whichever
   buffer the draw pass is not reading (`snap_active`/`snap_ready`/
   `snap_consume` in `video_macross2.sv`), and the plot/advance states
   are folded into one cycle — but it was NOT the cause of the missing
   sprites: the fixed build looked the same.
2. **The sprite header fetch read every word one offset late.**
   `S_SPR_HEAD_RD` fetches a slot's six words through `snap_rd_data`, a
   REGISTERED read of the snapshot buffer (commit 23a0cac made it one to
   kill a 1024:1 mux), but latched each word in the very cycle after
   presenting its address — one cycle before the registered word could
   arrive. So the visible flag came from the previous slot's colour
   word, the size from the flag word, the code from the size word, the X
   from the code word, and so on: sprites drawn (if at all) with wrong
   size, tile, position and colour. It survived every comparison because
   the frames compared to MAME (both title screens) contain no sprites
   — the "life icons" that did render are text-layer tiles. Fixed with a
   settle cycle per word (`head_rd_settle`); twelve cycles per slot
   header instead of six, irrelevant against a 256-pixel tile. With it,
   both demos render their sprites on hardware (tdragon2's player,
   enemies and bullets; Macross II's fighter, mechs and power-ups), and
   the sprite-free title frame is still pixel-identical to MAME.

Lesson for future sprite work here: a title screen is not a sprite
test. Compare a demo frame (MAME `-str 20` for tdragon2, `-str 45` for
Macross II) against a reference-sim run long enough to reach it
(`./obj_dir/Vtdragon2_core 1000000000` — both testbenches take the cycle
budget as argv[1]).

## Audio "muddled" on hardware

Compared 40 s hardware recordings of each game (capture box, `arecord`)
with MAME renders of the same games (`-wavwrite`, 50 s), by band energy
relative to the 1-2 kHz band: hardware sat 4-6 dB below MAME at 2-4 kHz
and 2-4 dB above it below 250 Hz on both games — the signature of
sample playback pitched far too low. Two causes in
`tdragon2_core.sv`, both against MAME's `macross2` machine config:

1. **OKI clock.** MAME clocks both OKIM6295s at 16MHz/4 = 4MHz with pin 7
   low (24.24 kHz sample rate); `oki_cen` was 40MHz/40 = 1MHz, and
   jt6295's `cen` is the chip clock, so every sample played four times
   too slow and two octaves too low. Now 40MHz/10.
2. **Mix balance.** MAME routes the FM at 1.20 and each OKI at 0.10;
   with the OKI stream being a 16-bit full-scale signal (jt6295's 14-bit
   `sound` x4) that is an OKI-to-FM ratio of 1/3 of the 14-bit value.
   The mix had each OKI at x4 — full 16-bit scale next to the FM, ~12x
   louder than MAME. Now 3/8.

The YM2203 (12MHz/8 = 1.5MHz) and Z80 (4MHz) enables were already right.
`rtl/macross/macross_core.sv` (sim-only) clocks its OKI at 1MHz the same
way and has not been checked against its own MAME config.

## OKI still ~8-13 dB too quiet in the mix (2026-09-09)

The "3/8" mix balance above (item 2 in the previous section) was itself
wrong, by a wide margin — reported as "all released games sound vastly
different from MAME, Rapid Hero worst." The earlier fix used a
bit-width argument (MAME's OKI:FM route ratio 0.10:1.20, scaled for a
16-bit-vs-14-bit representation) rather than a direct measurement, and
the argument had a scale error.

**How it was actually measured this time**: per-source audio taps
(`dbg_fm_snd`, `dbg_psg_snd`, `dbg_oki0_snd`, `dbg_oki1_snd`, all
tapped pre-mix) added to the `tdragon2`/`raphero`/`gunnail` reference
testbenches (`TB_DUMP_SRC=<prefix>`), and MAME rendered with each
source isolated by zeroing the others' gain in a `<mixer>` config file
(`device_volume`/`device_channel_volume` in `<mameconfig>`, `ymsnd`
channels 0-2 = SSG, 3 = FM). Comparing isolated FM against isolated FM,
and the actual combined mix during OKI-only passages (silent FM/SSG)
against MAME's own combined mix for the same passages, avoids the
raw/scaled-tap confusion that produced the original wrong ratio:

| Game | FM alone vs MAME | OKI's contribution to the real mix vs MAME |
|---|---|---|
| Rapid Hero | within 1.7 dB | 12.5 dB too quiet |
| Thunder Dragon 2 | within 1.7 dB | 11.6 dB too quiet |
| GunNail | close | 7.6 dB too quiet |

FM was always correct; only OKI was wrong, badly enough that with FM
silent (the common case at Rapid Hero's boot, since it has no music cue
yet) the whole mix was 12.5 dB down — that game had nothing else to
mask the gap, which is why it showed the problem most.

**Fix**: `oki0_g = oki0_ext + (oki0_ext >>> 1)` (x 3/2), replacing
`((oki0_ext <<< 1) + oki0_ext) >>> 3` (x 3/8) in `tdragon2_core.sv`,
`raphero_core.sv` and `gunnail_core.sv` — same single 18-bit adder, no
extra resource cost. Re-verified against MAME's real (non-isolated)
mix, full-length renders:

| Game | mean level diff (MAME-core) | mean band corr | where |
|---|---|---|---|
| Thunder Dragon 2 | -1.4 dB | 0.974 | sim, 10 s |
| Thunder Dragon 2 | -0.6 dB | 0.987 | real hardware, 90 s |
| Rapid Hero | -1.3 dB | 0.988 | sim, 100 s |
| GunNail | +1.4 dB | 0.864 | sim, 90 s |
| GunNail | +2.4 dB | 0.849 | real hardware, 90 s |

GunNail's lower correlation is the sequencer divergence below, not a
level problem — its level is corrected exactly as well as the other
two. `releases/NMK16_Macross2.rbf`, `NMK16_Raphero.rbf` and `NMK16_Gunnail.rbf` rebuilt.
NMK16_Raphero needed two Quartus seed retries (`SEED 7` succeeded) after the
first attempt failed to route — a pre-existing near-100%-utilization
congestion issue (NMK16_Raphero was already at 82% ALM / 94% M10K with 0.27 ns
of setup slack before this change), not caused by the new expression,
which costs the same one adder as the old one.

## GunNail: the NMK004 sound sequencer diverges from MAME at 14.7-14.85s
into a track (root mechanism identified, underlying cause open)

Found while investigating the mix-balance issue above: GunNail's music
sounds static/looped fairly early into a track on both the RTL sim and
hardware, distinct from the level bug. Traced with two Lua taps
(`:nmk004:mcu`'s program-space write tap on `0xf800-0xf801`, the
YM2203 register/data ports) and the RTL's own equivalent debug ports
(`dbg_ym_we`, already wired to `dbg_ym_wdata`/`dbg_ym_waddr` added this
session) plus the existing `dbg_host_cmd_we`/`dbg_mcu_reply_we` 68000-
to-sound-CPU latch taps, and later a full PC/cycle-level instruction
trace comparison (below).

### First pass: the host-command path and gross CPU activity are fine

- The 68000-to-NMK004 command handshake (`0x08001E` write / `0x08000E`
  read, a periodic `CC`/`F7` ping plus the occasional real command)
  matches MAME's **exactly**, frame for frame, including the point
  where it goes quiet (frame ~819-822, ~14.6 s, in the first 25 s of
  the attract demo) — this is not a divergence, it's normal: the 68000
  sends a command once (`10`, "play track") and the sound CPU's own
  firmware plays the whole track without further host pokes, in both
  MAME and the RTL.
- The RTL's NMK004 (TLCS-90) is not stalled: a PC-cycle trace
  (`nmk004_cyc.trace`, cycle = `clk_sys_ticks/5`) shows 500-800
  *distinct* program addresses executed per second, steadily, both
  before and after the point where new YM2203 instrument-register
  writes (`0x30-0x8F`) stop — the CPU keeps running comparable code,
  it just stops calling whatever routine loads a new instrument.

### Second pass: PC/cycle-level trace comparison pins the divergence to a 150ms window

Reused the "cycle-timestamped NMK004 trace tooling" built earlier for
the protection-MCU/mustang investigation
(`sim/oracle/capture_cyc_trace.py`, `sim/compare/cyc_diff.py`; format:
`"<cumulative cycles> <PC>"`, gunnail's own reference testbench already
writes the RTL side to `nmk004_cyc.trace`). Captured a fresh 20 s MAME
oracle trace of `:nmk004:mcu` (`--seconds-to-run 20`, ~13.2M
instructions) and a matching 20 s RTL trace (13.1M instructions; must
be run from `sim/rtl/gunnail/` itself — the `$readmemh` paths baked
into the Verilated binary via `-G...FILE=` are resolved relative to
the process's CWD at run time, not compile time, so running the same
binary from a different directory silently loads all-zero ROMs).

`cyc_diff.py`'s strict ordered-PC-subsequence walk breaks almost
immediately (at oracle instruction 293,571, ~0.445 s in) on a genuine
but **benign** async timing artifact, not the real bug: the boot
handshake's own status-poll loop (`$0EC7: ld a,($FB00)` /
`$0ECB: or a,a` / `$0ECD: jr nz,$0EC7`, waiting for the 68000 to clear
its own command latch) takes one more pass in MAME than in the RTL at
that specific moment — an expected consequence of the two CPUs'
residual, already-documented sub-1%-per-instruction cycle-cost
differences (see "TLCS-90 cycle-timing fix" above) compounding into a
few-microsecond relative skew by then. Confirmed harmless: both sides
take the identical branch immediately afterward
(`$0196: jr c,$01A8`, carry clear on both, same fall-through).

Since the strict matcher can't recover from a loop-count skew, checked
alignment directly instead: took a run of 40-60 consecutive oracle PCs
as a landmark (discarding windows with under ~10 distinct addresses,
which are just the same generic 2-instruction idle-poll recurring
everywhere and match everywhere/nowhere meaninglessly) and searched for
that exact contiguous sequence anywhere in the full RTL trace:

| MAME time | landmark found in RTL trace at | verdict |
|---|---|---|
| 14.60 s | 14.614 s (+14 ms) | still in lockstep |
| 14.65 s | 14.650 s (+0 ms) | still in lockstep |
| 14.70 s | 14.619 s (-81 ms) | still in lockstep |
| 14.75 s | not this exact sequence (coincidental early match only) | diverging |
| 14.85 s | not found anywhere in the 20 s RTL trace | diverged |
| 15.4-18.0 s | not found anywhere in the 20 s RTL trace | diverged |

So the two CPUs run the **identical instruction sequence**, in
lockstep to within ~100 ms, all the way to ~14.7 s — then MAME
executes something the RTL's own 20-second run never executes at all,
starting somewhere in 14.7-14.85 s. That 150 ms window is real time
right after the `10` host command (~14.6 s) — consistent with "the
68000 kicks off a track and the sound CPU's self-driven player
diverges shortly after starting it."

### What MAME executes in that window: a table-driven register loader

The MAME PCs right at 14.7-14.85 s repeatedly enter this loop (address
correspondence confirmed against an earlier 1-second full-disassembly
capture, same addresses, same code — this loop is a shared subroutine
called from many places, not something unique to this one moment):

```
00160: ld  a,(hl)        ; register number
00162: inc hl
00163: ld  ($F800),a     ; YM2203 register-select port
00167: call $03BD        ; fixed-length push/pop-bc pad, no host wait
0016A: ld  a,(hl)        ; register value
0016C: inc hl
0016D: call $03B9        ; -> ld ($F801),a  (YM2203 data port), same pad
00170: cp  (hl),$FF      ; end-of-table marker?
00173: jr  nz,$0160      ; loop until $FF
```

A straight-line `(register, value)` byte-pair table walk, terminated
by `$FF`, with `HL` as the read pointer — this **is** the instrument
register loader (`$3B9`/`$3BD` write exactly the YM2203 data/register
ports the earlier `dbg_ym_we` trace was watching). Critically, the
loop itself has no host- or timer-wait inside it: given the same
starting `HL`, it is entirely deterministic. So the actual divergence
is not in this loop — it's in whatever computes the `HL` pointer (i.e.
which note/instrument to load next) before each call, which was
already configuring the TLCS-90's internal hardware timer
(`TRUN`/`TMOD`/`TCLK`/`TFFCR`/`TREG0-3`) during the very earliest boot
instructions traced. `rtl/tlcs90/nmk004_periph.sv` does implement that
timer (real prescale/compare-match counters, with its own comments
noting prior careful matching against MAME's `t90_timer_callback`/
`t90_timer4_callback`) — but the leading theory, not yet confirmed, is
that the same class of sub-1% residual per-instruction cycle-cost
imperfection documented for the CPU core compounds, via this timer,
into a one-tick-different note-advance point by ~14.7 s of elapsed
real time: individually tiny errors, invisible for 14+ seconds while
nothing depends on absolute timing, then large enough in aggregate to
shift which table offset a periodic timer-driven event loads from.

**Not yet done**: confirming the timer-drift theory directly (compare
the TLCS-90's own timer-compare event count/timing between the two
traces in the few seconds before 14.7 s, the way `cyc_diff.py` compares
instruction costs) or finding an alternative cause if it doesn't hold
up, and then the actual fix in either `tlcs90.sv`'s per-opcode cycle
table or `nmk004_periph.sv`'s timer logic.

### Third pass: the timer-drift theory is disproven; the real signature narrows the field

Did the confirmation above. Counted every PC hit on the TLCS-90's
interrupt vector addresses (`0x10 + irq*8` per `tlcs90.cpp`'s own
`take_interrupt`, cross-checked against its own `tlcs90_e_irq` enum —
`NMI=0x18`, `INTT0=0x30`, `INTT1=0x38`, `INTT2=0x40`, `INTT3=0x48`,
`INTT4=0x50`, `INTT5=0x60`) in both the MAME oracle and RTL cycle
traces, per second, across the full 20 s:

- The watchdog NMI (from the 68000's own `nmk004_x0016_w` keepalive,
  `0x080016/17`) fires **1094 times in both traces**, at 56-57/s
  throughout, matching frame rate exactly.
- GunNail's music firmware uses **Timer 1** (not T0/T4/T5 as first
  guessed): **3587 (MAME) vs 3584 (RTL)** fires over 20 s, ~198-199/s in
  both from ~3 s onward — a 3-event difference over 20 seconds is noise,
  not drift, and both stay in lockstep straight through the divergence
  point with no widening gap afterward.

**This directly disproves the timer-drift theory** — the peripheral
that was the leading suspect is not where the problem is; both its rate
and its phase already track MAME almost exactly, including for the 5+
seconds *after* 14.7 s where the instruction-level PC trace has already
diverged. So whatever branches differently at 14.7-14.85 s isn't
reading a timer value that disagrees between the two sides.

Re-examined the actual scale of the divergence to make sure "timer
drift" was even the right shape of theory to begin with: a fresh 90 s
YM-register-write count, per second, RTL vs. a fresh MAME capture of
the identical scenario (first independently re-run twice to rule out
attract-mode non-determinism — MAME reproduced **byte-for-byte
identical**, 0-line diff, so that's not a factor):

| | total instrument-reg writes over 90s | seconds with any activity |
|---|---|---|
| MAME | 20,160 | 76 of 90 |
| RTL | 2,832 | 10 of 90, in short isolated bursts |

Not a small phase shift or an occasional missed tick — MAME keeps the
music engine continuously active for the rest of the captured run
while the RTL's mostly falls silent apart from a few bursts. That rules
out "benign, self-correcting async jitter" as an explanation too (which
would show up as a *differently-ordered but similarly active* output,
not a near-total drop in activity) and confirms the user-audible
"static/stalled music" symptom is a real, substantial divergence, not
a rounding artifact.

Also checked, and already fine: the actual host command bytes
exchanged at the critical moment (`0x08001E`/`0x08000E`, the "play
track" `$10` command around frame ~819-822) are bit-for-bit identical
between MAME and the RTL — this was established in the first pass
above and re-confirmed here. And MAME's own `nmk004_device::write()`
(the handler for this specific register, unlike the deliberately
unsynchronized `nmk004_x0016_w` NMI line) does call
`machine().scheduler().synchronize()`, so this specific write is not
the same already-documented "scheduler-arbitrary" class of gap that
was found and closed as unfixable for mustang's NMI line.

**Where this leaves it**: CPU opcode timing (verified independently to
2/7779 residual for mustang), timer/NMI firing rate and phase, and the
host command content are all now checked clean. The divergence is a
real, localized, substantial event right at 14.7-14.85 s that these
checks don't explain — most likely a genuine state difference (a
register or RAM byte) that traces back to the identical-outcome but
different-iteration-count boot poll loop found in the first pass, or a
race at this specific moment not yet identified. Pinning it down needs
register/RAM-state-level tracing (not just PC) around 14.6-14.9 s on
both sides — a new capability, not yet built. No fix was attempted this
pass: the leading theory it would have targeted (the timer peripheral)
is now known not to be the cause, and guessing at a different fix
without first finding the actual mechanism isn't warranted.

### Fourth pass: register-state tracing built, root cause found and fixed

Built the register-state tracing the third pass called for.
`sim/oracle/capture_reg_trace.py` (new, mirrors
`capture_cyc_trace.py`'s mechanism) and a `TB_NMK004_REGS=<path>`
option added to `tb_gunnail.cpp` capture A/F/BC/DE/HL/IX/IY/SP
alongside PC at every instruction boundary, in the same "<cycles>
<PC> ..." shape so the two sides diff directly. `tlcs90.sv` gained
`dbg_bc`/`dbg_ix`/`dbg_sp` outputs (only `dbg_a`/`dbg_f`/`dbg_hl`/
`dbg_de`/`dbg_iy` existed before) to have the full register file
available.

Two real gotchas hit building the MAME side, both worth remembering:
- `tlcs90_device::device_start()` registers the accumulator as
  `state_add(T90_A, "~A", ...)` — tilde-prefixed — and never registers
  a standalone flags state at all, only the combined 16-bit `AF`. The
  debugger's plain expression evaluator (what `tracelog`'s own
  arguments are) has no way to reference a tilde-prefixed symbol
  (`~a` parses as *bitwise NOT of the expression `a`*, not "the state
  named ~A"), and a bare `a`/`f` silently resolved to *something* that
  happened to read as a constant 0x0A/0x0F for an entire 16-second,
  10-million-instruction capture — which looked exactly like a
  glaring, systematic MAME-vs-RTL register divergence before it turned
  out to be a symbol-name bug in the capture script, not a real value.
  Caught by checking how many *distinct* values each field actually
  took across the whole capture (`af`/`bc`/`hl` — real, unprefixed
  symbols — showed hundreds to thousands; the broken `a`/`f` showed
  exactly one). Fixed by capturing the working `af` symbol and
  splitting it into A (high byte) / F (low byte) in the script's own
  `reformat()`.
- A same-nominal-time window cut across both traces only works at a
  point already confirmed to have near-zero relative offset (checked
  via the third pass's own landmark search) — cutting both at, say,
  t=13.5 s and walking the ordered PC match from index 0 of each
  failed after 5 instructions, not because the CPUs had actually
  diverged that early, but because 13+ seconds of even a tiny relative
  rate difference is enough absolute offset (tens of thousands of
  instructions, at ~660K instr/s) to make "the same nominal second on
  each side's own clock" not correspond to the same point in execution
  at all. Anchoring the window at 14.60 s — a point the third pass had
  already confirmed aligns to within tens of milliseconds — worked.

**Result — the first divergence, isolated to a single instruction.**
The ordered register+PC walk from a 14.60 s anchor matches every
single register on both sides for the first ~200 instructions, then
stops cold: at PC `$0DA1` (`jr ,$0D9C`, so the flags shown are the
result of the *preceding* instruction, `$0DA0: dec a`), F differs by
exactly one bit — MAME `0x4A`, RTL `0x42`, XCF (bit 3) set in MAME,
clear in RTL — while A itself matches on both sides. A single-opcode
flag bug, not a value bug: `dec a`'s numeric result was right, the
flag it left behind was wrong.

**Root cause 1 — XCF never set on 8-bit INC/DEC.** MAME's reference
(`tlcs90.cpp`, `case DEC:`/`case INC:`) computes `F = (F & (IF|CF)) |
SZHV_dec[a8]`, then, as a genuinely separate step, `if (a8 == 0) F |=
XCF` — XCF is unconditionally *recomputed* every INC/DEC (cleared
unless the result is exactly zero), never left holding a stale value.
`tlcs90.sv`'s own `szhv_inc8()`/`szhv_dec8()` — shared by all four of
OP_INC, OP_DEC, OP_INCX, OP_DECX — never included that bit at all, so
XCF was silently cleared to 0 unconditionally on every 8-bit INC/DEC,
regardless of the result. Consequence: XCF is INCX/DECX's own
execute-gate (`if (F & XCF) { ...actually increment... }` in the
reference — the mechanism TLCS-90 uses to chain a 16-bit increment or
decrement across two 8-bit register operations, "INC lo; INCX hi",
where INCX only fires when the low byte's own INC just wrapped to
zero) — a permanently-clear XCF means any such chained pointer or
counter can *never* advance its high byte. Fix: add the same
"`XCF = (result == 0)`" term directly into `szhv_inc8()`/`szhv_dec8()`,
so all four callers get it at once.

**Root cause 2 — `SET`/`RES` on a register operand silently discarded**
(found immediately after re-measuring with fix 1 alone — the match
extended from 193 to 4,086 instructions before hitting a *second*,
different bug). `tlcs90.sv`'s `OP_SET`/`OP_RES` execute block
unconditionally wrote its result to a *memory* address (`addr <=
eff2; dout <= ...; mem_wr <= 1`), with no check for `mode2 == M_R8` —
unlike OP_INC/OP_DEC right next to it, which correctly branch on
`mode1 == M_R8` to write back to a register via `a_or_r8_write()`
instead. `mode2 == M_R8` here is this opcode group's compact "`bit
n,A` / `res n,A` / `set n,A`" form (the register operand is
*implicit* — decode never assigns `d2_r2e` for it, unlike every
genuine register-selected LD/ADD/etc. form, so it silently defaults
to 0/`R8_B`, confirming this path was never meant to look up a
register selector at all — the target really is always A). Net
effect: `res 7,a` (and every other register-form `bit`/`res`/`set`)
was a complete no-op on the register — the bit-modified value was
computed and then discarded into whatever `eff2` happened to resolve
to for a register operand, never reaching A at all. Fix: branch on
`mode2 == M_R8` and call `a_or_r8_write(R8_A[2:0], result)` in that
case, mirroring OP_INC/OP_DEC's own pattern exactly.

**Verification.**
- Register+PC match now extends to 4,086 instructions with fix 1 only
  (from 193), then to 4,086+ with both — the walk stops around
  14.6085 s on a value that looks like the same already-documented,
  already-accepted "scheduler-arbitrary NMI phase" class of artifact
  (a port-toggle byte one NMI-firing out of phase — not a functional
  bug, matches the mustang investigation's own closed finding), not a
  new CPU bug.
- The real-world test: instrument-register write activity over the
  full 90 s, RTL vs. a fresh MAME capture of the identical scenario —
  before the fix, 2,832 total writes, active only 10 of 90 seconds;
  **after both fixes, 20,136 writes active 77 of 90 seconds, against
  MAME's own 20,160 active 76 of 90** — the per-second activity
  pattern now tracks MAME's almost line for line for the entire
  capture. This is the actual, audible symptom the user originally
  reported, now fixed.
- Both fixes live in the CPU core (`tlcs90.sv`) shared by every
  TLCS-90 user in this project, not anything gunnail-specific.
  Regression swept: `raphero` (bare sound-CPU role) reference sim
  runs unchanged (frame count, OKI/YM write counts identical before
  and after); `mustang`/`bioship`/`vandyke`/`blkheart`/`acrobatm`/
  `strahl`/`tdragon`/`tdragon1`/`hachamf`/`hachamfb`/`macross`/`bjtwin`
  (NMK004 sound-MCU and NMK-215/protection-MCU roles) all rebuild and
  run cleanly, no crashes or hangs. `gunnail_hw`/`raphero_hw` (the
  real hardware-path sims, SDRAM caches and all) re-verified: ROM and
  OKI golden-byte audits still 0 wrong.
- **Were failing at the time (fixed later the same day — see the last
  bullet)**: the project's own standalone TLCS-90 opcode self-tests
  (`sim/rtl/tlcs90/tb_*test.cpp` — banktest, blocktest, rldtest,
  muldivtest, ldarcallrtest, switest, extest) were found already
  failing on the *unmodified* tree (confirmed via `git stash`, e.g.
  `extest` fails identically with or without this session's changes) —
  a pre-existing test-harness issue, unrelated to and not caused by
  this fix, out of scope here. Given several of the failing checks
  (switest's `F restored by RETI (CF=1,XCF=1)`, banktest's own IX-
  relative store) plausibly exercise the exact flag/opcode paths this
  session just changed, these tests are worth fixing and re-running
  as a real regression gate before trusting this area of the CPU core
  again — not done in this pass.
- **Rebuilt for hardware**: `releases/NMK16_Raphero.rbf` and
  `releases/NMK16_Gunnail.rbf` (the only two bitstreams whose CPU core
  changed — `NMK16_Macross2.rbf` doesn't use `tlcs90.sv` at all, its sound
  path is Z80/jt03). `docs/hw-bringup.md`'s "Sound effects corrupted"
  section below and the OKI mixer-gain fix are unrelated, unaffected
  by this change.
- **Audio band correlation re-measured on the board** (2026-09-10,
  later the same day, shipped `NMK16_Gunnail.rbf`, attract from boot, MAME
  `-wavwrite` 100 s vs a 110 s `arecord` capture, `tools/audio_compare.py
  --offset-search 20`): 0.919 mean band corr / 0.951 envelope over the
  full 100 s at −1.1 dB, and **0.968 / 0.997 over the first 60 s** at
  −1.3 dB — up from 0.849 / +2.4 dB before the two CPU fixes, and now
  in Thunder Dragon 2's own hardware range (0.987). The 100 s figure is
  lowered by the attract demo's known post-~1-minute divergence from
  MAME (RNG/timing, see the GunNail section), not by the sound path.
- **The TLCS-90 standalone self-tests were fixed the same day** (see
  `docs/known-issues.md` NMK-4): they had been silently failing since
  `tlcs90.sv` gained its `cen` input, because the raw-module
  testbenches never drove it. With `top.cen = 1` all eight pass —
  including `switest`'s "F restored by RETI (CF=1,XCF=1)", which
  exercises the XCF path this fix changed. None of them covered the two
  bugs themselves, so a dedicated gate was added next (NMK-5).
- **`tb_flagtest` added, and it found a third bug** (2026-09-10,
  `sim/rtl/tlcs90/gen_flagtest_rom.py` + `tb_flagtest.cpp`, `make
  run-flagtest`, folded into `make run-selftests`): nine checks — XCF
  set on a zero INC/DEC result and cleared on a non-zero one with CF
  preserved, INCX/DECX firing exactly once across a memory pair (a
  never-firing and an always-firing INCX each fail a distinct check),
  and SET/RES `b,g` writing back to the register. The last one is
  deliberately run on B and C as well as A, with bit choices that would
  visibly corrupt A if the writeback went there regardless of `g` —
  and it did: the SET/RES fix above wrote back to `R8_A`
  unconditionally, which is right for prefix `0xFE` (`g=A`, the only
  form GunNail's firmware uses) and wrong for `0xF8..0xFD`. The
  reference decode is `R8( 2, b0 - 0xf8 )` — the prefix byte's own
  register — and the RTL's `S_PFX_SEL` already fills `r2 <= gg` and
  `val2 <= r8_read(r2)` for this group, so `r2[2:0]` was both where the
  value came from and where it had to go back. Negative controls: the
  RTL from before the GunNail fixes fails 6/9 checks (both XCF flag
  checks, both INCX/DECX "hi ran once" checks, both SET/RES checks);
  the write-to-A version fails exactly the two register-writeback
  checks; the current RTL passes all nine and the other eight
  self-tests. No shipped game is known to execute `set/res b,g` with
  `g≠A`, so no behaviour change is expected on the board — NMK16_Raphero and
  NMK16_Gunnail were rebuilt anyway so `releases/` matches the RTL.
  Verification of that rebuild: `gunnail_hw` sim ROM audit 13.3M
  words / 0 wrong, OKI audits 0/0, NMK-215 still emitting its 2 NMK214
  config writes; `raphero_hw` ROM audit 18.9M / 0 wrong, OKI1 0 wrong,
  OKI0 1 wrong of 727,249 — and re-running that exact sim against the
  previous `tlcs90.sv` gives identical instruction counts and the same
  single byte, so it is pre-existing (now tracked as NMK-15), and the
  CPU change has no observable effect on NMK16_Raphero's execution at all.
  Quartus: NMK16_Gunnail +0.444 ns setup, NMK16_Raphero +0.011 ns (positive; SEED
  23 unchanged). Both RBFs deployed, MD5-verified, boot into their
  attract demos with continuous audio (NMK16_Raphero 23/25 s active from
  load, NMK16_Gunnail 21/25 s including the ROM-upload gap). The full
  sim-only sweep of every TLCS-90 user (mustang, bioship, vandyke,
  blkheart, acrobatm, strahl, tdragon, tdragon1, hachamf, hachamfb,
  macross, bjtwin's `run-prot` variant, gunnail, raphero — run
  concurrently) is clean too; the three games sharing the NMK-215
  protection firmware (gunnail, macross, bjtwin-prot) all report the
  identical 2,824,804-instruction / last-PC `$0088` MCU run, so that
  firmware is provably untouched by the writeback change.

### Fifth pass: the residual is a 3-tick Timer-1 phase offset from boot

The fourth pass left one open thread (docs/known-issues.md NMK-3): after
the two CPU fixes the register walk from the 14.60 s anchor still
stopped, ~4,000 instructions in, on "a port-toggle byte one NMI out of
phase". That was a guess. Disassembling the NMK004 boot ROM
(`mame/unidasm -arch tmp90840`, mind that `-skip` needs `-basepc` or
every address prints 0x10 low) pins it: the NMI vector `$0018` jumps to
`$0079`, which only reloads the watchdog countdown `($FF30)` from
`($EFFC)`; the divergent PC `$009C` is in the **Timer-1** handler at
`$0082` — `di; decw ($FF30); jr z,<halt>; …five sequencer calls…;
ld a,($FF80); xor a,$08; ld ($FF80),a; ld (P4),a; reti`. P4.3 is a
heartbeat that flips every T1 tick, so the mismatch means one side had
taken one more Timer-1 interrupt. And MAME's `check_interrupts()`
returns early when IF is clear for *every* source, NMI included, so
NMI gating is identical on both sides — the NMI was never involved.

Counting T1 handler entries in both 16-second register traces
(`t1stats.py`; the MAME trace prints PC as five hex digits, so compare
numerically): steady-state period identical (median 40,316 vs 40,320
cycles; 198-199 entries/s on both), but the cumulative MAME−RTL
difference per second is 0, 1, 3, 3, 3, … 3 — the RTL loses one tick
in second 1 and two in second 2, during the boot phase where the timer
runs its long ~113k-cycle mode, and is then exactly three behind for
the remaining thirteen seconds. Three is odd; hence the parity flip.
The first tick lands 4.5 ms later on the RTL (0.5611 vs 0.5566 s), the
same boot-handshake timing the second pass saw as the poll-loop
iteration difference — where the timer starts relative to the 68000's
boot progress, which MAME resolves at scheduler granularity.

What the offset does: the host's "play track" commands arrive with
the same bytes (`00` then `10`), the same 12.5 ms spacing, on both
sides (`$01DD` is the per-tick command poll: `ld a,($FB00)`, dedup
against `($FF21)`, append at `$FF00+($FF22)`), but relative to a
sequencer running ~15 ms behind they fall on different ticks — at one
tick the RTL's queue holds 2 commands where MAME's holds 0, which is
exactly the "BC′ 0002 vs 0000" the widened trace shows (`$0201`:
`ld b,($FF22)`, the queue count, with the alternate register set
live). From there the two execute the same program one tick apart.
Re-anchoring the register walk later in the window then locks onto the
per-channel loop one iteration out of phase (IX F600 vs F640 is
channel 0's vs channel 1's block) — the tool's limit, not divergence.
The right yardsticks are semantic: the track-start routine `$0A63`
runs 36 times on both sides; YM instrument writes match to 0.1% over
90 s; band correlation 0.968. Closed as benign, with numbers.

One apparent discrepancy fell out (NMK-17) and was run down the same
day: in the boot phase the Timer-1 intervals are ~113k cycles and the
RTL's are 81 cycles (0.07%) shorter than MAME's, while the
free-running mode agrees to 0.01 cycles (40,319.99 vs 40,320.01 =
8 × 16 × 315). A `+define+TIMER_TRACE` in `nmk004_periph.sv` logs every
TREG/TCLK/TMOD/TRUN write, and it shows the boot phase is not a timer
mode: from 0.57 s the sound program stops the timers, rewrites
TMOD=04 / TCLK=aa / TREG0..3 and restarts with TRUN=23 every ~14.1 ms
— each "interval" is one 40,320-cycle hardware period plus ~73k
cycles of software between restarts (its first 0.05 s also use
T0/T1/T2 as one-shot delays, TRUN 27→25→21→20→27, whose start→stop
spans match 8 × prescale × TREG on the RTL exactly). The hardware part
is identical by the free-running measurement, so the 81 cycles are in
the software part: 0.11%, the CPU core's known per-instruction
cycle-cost residual against MAME's cycle table. Not a timer bug; the
free-running mode was always exact. Closed.

## Sound effects corrupted on hardware: the OKI sample fetch

Reported after the fixes above: music fine, sound effects noisy/garbled
in both games. Hardware-only again, and again a consumer that the
reference sim's ideal memory hides.

`rtl/third_party/jt6295/hdl/jt6295_rom.v` shares one ROM port between
the four ADPCM channels and the phrase-table (ctrl) reads. Each channel
slot (cen_sr4, ~412 clk_sys) it puts the sample address on `rom_addr`
for two cen_sr32 periods (~104 clk_sys) and keeps whatever `rom_data`
shows on the last clock of the second one; the rest of the slot
`rom_addr` carries the ctrl address. Only the ctrl read waits for
`rom_ok`; the sample read assumes an asynchronous ROM. Behind
`rom_cache1_byte` (a single 4-byte line) on the arbitrated SDRAM port 1
the two addresses evicted each other every slot, so every sample byte
was a full SDRAM round trip competing with the Z80 and the other OKI,
and any trip that missed the window handed the decoder the previous
line's byte. ADPCM is differential with adaptive step size, so one bad
nibble smears into a burst of noise until the phrase ends.

Measured, not inferred: a Verilator-only audit in `tdragon2_core.sv`
(`g_oki_hw`, hierarchical references into `oki0_chip.u_rom`) counts
sample latches where the cache was not ready. Before the fix, over 211
frames of the `tdragon2_hw` testbench at the 100MHz-equivalent SDRAM
ratio: 218,676 of 582,312 sample bytes stale (37.6%), the same on both
chips. The audit lines are printed by `tb_tdragon2_hw` ("OKI ADPCM
fetch audit", "OKI cen stall audit").

Fix, `rtl/oki_rom_cache.sv`, replacing `rom_cache1_byte` on both OKIs
(HW path only; the sim path keeps its registered arrays):

1. 16 fully-associative 4-byte lines with NRU replacement, so the four
   channels' current lines and the ctrl line all stay resident, plus a
   sequential prefetch of the next line once a channel has consumed
   byte 2 of its current one (ADPCM phrases are read strictly
   sequentially). Unit test `sim/rtl/oki_rom_cache_test` drives the
   jt6295 slot pattern against the real `sdram.sv` + model: 99.95% of
   sample bytes resident on first presentation, 0.10% of time stalled.
2. `stall` = byte not resident, ANDed out of the chip's `cen`. Every
   internal timing pulse of jt6295 derives from `cen`
   (`jt6295_timing.v`), so a miss now freezes the chip for the few
   clocks the fetch takes instead of feeding it a wrong byte; the write
   strobe is sampled on `clk` (`jt6295_ctrl.v` `last_wrn`), so Z80
   writes during a stall are not lost.

Both testbenches also gained `TB_DUMP_AUDIO=<path>` (raw signed 16-bit
mono at 48 kHz from `audio_l`) so sim audio can be compared with MAME's
`-wavwrite` output; until now the sims had no audio output at all,
which is how a 37% sample corruption rate went unnoticed.

### The second bug the first one exposed: the Z80 read mux

The first hardware build with the new cache played clean sound effects
but went completely silent, FM included, from the attract's second
music change until the next one — deterministically, at the same
seconds of the recording every run, while MAME plays through. The
`tdragon2_hw` sim never showed it. Found with a diagnostic overlay
(`DBG_SND_PAINT` parameter on `tdragon2_core`, off by default): the
core paints live status bits into the top-left corner of the picture —
cache-stall flags, Z80 opcode-fetch/wait-state flags, both OKIs' busy
nibbles, the Z80 PC latched at each M1, the sound latch — and the
MiSTer's own `screenshot` command reads them back exactly. During the
silence the Z80 was executing, unstalled, at PC $0018-$001B:

    0018: in   a,($00)   ; YM2203 status
    001a: rlca           ; bit 7 (BUSY) -> carry
    001b: jr   c,$0018

The YM2203 busy-wait. It never saw BUSY clear because it was never
reading the YM2203: the Z80 read mux tested the address-only memory
decodes (`sel_z80_rom` = `z80_a < $8000`, bank, RAM) before the I/O
decodes, and on an `in a,(n)` the Z80 drives register A onto A15..A8 —
so with A below $E0 the "status" was a program-ROM, bank or RAM byte at
`{A, n}`. The loop then chased ROM contents (`rlca` of the byte it just
read becomes the next address's high byte), and whether that chain ever
reached a byte with bit 7 clear depended on which line the Z80's ROM
cache happened to hold at that instant. The old OKI cache's SDRAM
traffic left the cache in a state where the chain terminated; the new
one's did not. Fixed by qualifying every memory select in the read mux
with `z80_mem_re` (the write decodes already were). This bug was
present in every build of both games; MAME reads the real status.
`rtl/gunnailb/gunnailb_core.sv` (sim-only) had the same unqualified mux;
it was fixed the same way as NMK-14 (see `docs/known-issues.md` for the
before/after sim counts).

### The third bug: OKI2 was reading the BG tiles

With the cache and the mux fixed, the `tdragon2_hw` sim still sounded
wrong against the reference sim, so a golden-byte audit was added
(`g_oki_hw`, Verilator only: every sample byte the chip latches is
compared with the ROM image loaded from `OKI1_ROM_FILE`/`OKI2_ROM_FILE`,
which the HW top now passes for this purpose alone). OKI0: 0 wrong of
727,273. OKI1: 608,053 wrong — at address 0, with the cache reporting a
hit. The cache's fill print showed why: it fetched SDRAM word 0x060000,
not 0x460000. `BASE_WORD_OKI2` was written `23'h8C0000 >> 1`, and
0x8C0000 needs 24 bits; the 23-bit literal silently dropped bit 23, so
the constant was 0x0C0000 >> 1 — the BG tile region. The second OKI
had been decoding tile graphics as ADPCM in every build, on hardware
and in the HW sim alike (the reference sim loads the hex directly and
was right, which is why the HW sim's audio was louder and less like
MAME than the reference's). Every 2-chip NMK112 game puts the second
sample ROM above 8MB in this layout, so this affected both games. The
base constants are now 24-bit byte offsets with the word offsets
derived from them.

Note on the MiSTer screenshot rows for the overlay: the native
384x224 screenshot proved to start some lines into the core's frame
and repeat lines (the box now runs the 640x480 output mode), so decode
overlay rows by their marker colour, never by absolute y.

## NMK-15: the one OKI byte the fetch-hazard fix left (2026-09-10)

The `raphero_hw` golden-byte audit had one residual: `oki0 727249
latches / 1 wrong`, and the same latch counted as "unserved" — the chip
latched a sample byte while `rom_ok=0`, which the `cen` stall gating
of the OKI section above exists to make impossible. Identical against
the previous `tlcs90.sv`, so not a CPU-core regression.

**First hypothesis, refuted.** The obvious one-clock hole: jt6295's
internal pulses (`cen_sr32` etc., `jt6295_timing.v`) are *registered*
copies of the gated `cen`, so the ADPCM latch (`adpcm_dout <= rom_data`
on the clock `st` leaves state 2, `jt6295_rom.v`) lands one clock after
the stall check that let the `cen` through. `oki_rom_cache`'s
"never evict the line in use" guard is only evaluated when a prefetch is
*issued*; its fill lands many clocks later, and the chip could have
moved onto that line — a fill in that clock would clobber the byte
being latched. A guard was added to drop such a fill (kept: it closes
a real sibling hazard), and the audit went to 0 wrong — but the
dropped-prefetch counter read **0 on every OKI cache**; the 16 drops
were all in the audio CPU's program cache (also an `oki_rom_cache`),
and OKI0's stall and latch counts had shifted by a few clocks. The
byte had been *displaced*, not fixed. That is exactly the failure
mode a "fix" can hide behind when the only evidence is a count going
to zero.

**The diagnostic that settled it.** The audit's mismatch branch now
prints the previous two clocks' address, residency and fill activity
(`raphero_core.sv`, `g_oki_hw`). On the pre-fix cache: one clock
before the latch the address was `0x1D0000`, resident, gated `cen`
passed; at the latch it was `0x170000`, not resident; **no fill on
either clock**. Same 64 KB-page offset (`0x0000`), different bank —
an **NMK112 bank-register write** landing on the very edge that
sampled the passing `cen`. The bank registers update on `reg_we` on
any clock (the sound CPU's write is sampled on `clk`, not `cen`) and
the remap is combinational, so the cache sees a new, non-resident
address inside the registered-`cen` window and the chip latches
whatever `data` shows for it (the default line's byte, `0xBB`). The
chip's own address pipeline cannot cause this — its updates are
cen-aligned and ten clocks apart — and jt6295's phrase-start address
load is `cen4`-aligned too, so NMK112 writes are the only
asynchronous path. NMK16_Gunnail has no NMK112, hence its permanent 0/0.

**Fix.** `nmk112.sv` gains a `hold` input: a write arriving while
hold is high is captured in a one-entry slot and applied on the next
clock. Each core drives `hold = oki_cen & (~oki0_stall | ~oki1_stall)`
— "a gated cen is passing *this* clock" (combinational: the harmful
write is the one coincident with the `cen`, since it lands on the edge
that samples it; a registered copy would block the wrong clock). The
deferred write lands after the latch; the chip takes the old bank's
byte — a 25 ns shift, inside MAME's own sub-sample write/fetch
ordering, and inside the real ROM's access time. `oki_cen` is 1-in-10,
so one clock always suffices. tdragon2's Z80 `io_we` is a level held
for the whole I/O cycle and simply re-captures the same write each
clock (idempotent); only a *different* write within one clock of a
pending one could be lost, which neither CPU can produce — the
Verilator counter for that case reads 0.

**Proof, the right way round.** The pre-fix cache (no prefetch guard)
with the hold alone, on the *original* timeline — same 727,249
latches, same 10,829,725 stall count as the failing run — gives 0
wrong / 0 unserved, 40 writes deferred, 0 lost. `gunnail_hw`,
`tdragon2_hw` and `macross2_hw` stay clean on the final RTL;
`tdragon2_hw` shows the hold firing on its Z80 path as well. The
`oki_rom_cache` unit test is unchanged (99.94% resident, 0 wrong,
0.12% stall).

**Build note.** NMK16_Gunnail's first rebuild with the cache guard missed
timing by −1.066 ns; a `quartus_sta` path report showed every failing
path on `video_timing hcount[4] → video_macross2 tile_rgb_r[18/19]` —
the compositing path, untouched — i.e. placement wobble, and `SEED 3
→ 11` gave +0.378 ns. NMK16_Raphero then did the same twice on the final
RTL — `SEED 23` −0.132 ns on the framework's `d[14] → hdmi_out_d[14]`
register, `SEED 31` −0.080 ns inside `ascal` (`o_vacpt[0] →
o_vpixq_pre[2].b[5]`) — neither anywhere near the cores; seeds 7, 19
and 43 run in parallel all passed (+0.069, +0.356, +0.429) and 43 is
now the tracked seed. NMK16_Macross2 passed first time (+0.132). Worth
remembering: check *which* paths fail before attributing a miss to the
change that triggered the rebuild — and that three parallel Quartus
runs plus the scratch copies of earlier builds overflow the 16 GB
`/tmp` tmpfs (all three died with "Disk is full"); delete finished
`build_*` copies before launching a batch.

All three RBFs deployed and MD5-verified: tdragon2 20/20 s audio
active from load, gunnail 16/20 s (ROM-upload gap), raphero 18/20 s,
each in its attract demo.

## Autofire (tdragon2 and macross2)

OSD `P1 Autofire` / `P2 Autofire` (status[12:10] / [15:13], default
Off, unconditionally shown — no longer hidden for macross2 as of
2026-09-10; see below). The pattern is clocked by the game's own
vblank (~56 Hz): 10Hz = 3 frames on / 3 off, 12Hz = 2/3, 15Hz = 2/2,
20Hz = 1/2, 30Hz = 1/1. The phase counter restarts on each new press
so a tap fires on its first frame. While a player's autofire is on,
that player's button 3 is OR'd in as a plain non-autofire button 1 and
its own bit is not sent to the game — `af1_en`/`af2_en` (`NMK16_Macross2.sv`)
used to be gated `& ~game_macross2`, both to match the menu being
hidden for that game and because macross2's own `INPUT_PORTS_START`
has no 3rd button at all. Removing the gate is safe, and the OR path
is not dead on macross2 either: since macross2.mra now declares the
full 5-entry `<buttons>` list (the gamepad Coin fix), a gamepad's
Button 3 *is* mapped, and while autofire is on it acts as the plain,
non-autofire Button 1 — exactly as on tdragon2. With autofire off it
does nothing, as the game itself never reads that bit. Saved with the
other status bits by OSD > System > Save settings.

## DIP switches in the OSD

Both .mra files already declared every DSW1/DSW2 option from
nmk16.cpp, but MiSTer only renders its DIP submenu where the core's
CONF_STR carries a `"DIP;"` line — `NMK16_Macross2.sv` now has one, between
Orientation and Reset. The submenu lists the eight options per game,
Enter cycles a value (Right/Left switch OSD pages instead), and MiSTer
saves every change by itself to `config/dips/<setname>.dip` (8 bytes,
the `<switches>` bytes) and restores it on the next load of that .mra;
"Reset to apply" because the games sample the switches at boot. The
core side is unchanged: the bytes arrive through ioctl index 254
(`dip_sw`), with F2's service-mode toggle XORed on top.

Two .mra corrections found while testing: `bits` is a RANGE
("start,end"), so the coin fields must be `bits="8,11"` and
`bits="12,15"` — as `"8,9,10,11"` they were read as a 2-bit field and
1C_1C showed as 1C_4C; and Service Mode is active low
(PORT_SERVICE_DIPLOC), so its ids are "On,Off". Verified on the box by
driving the OSD with `tools/mister_keys.py`: Lives 3 -> 1 saved as
37 FF, still 1 after a core reload, back to 3 (F7 FF) afterwards;
macross2's submenu shows Language and 1C_1C coins. F12 from inside a
submenu returns to the core page; a second F12 closes the OSD.

## Orientation option (vertical games upright over HDMI, both quarter-turn directions)

tdragon2 is MAME ROT270: the board draws it on its side. Same for
gunnail and raphero. `NMK16_Macross2.sv`/`NMK16_Gunnail.sv`/`NMK16_Raphero.sv` each
offer `Orientation: Horz/Vert 270/Vert 90` in the OSD (`H0O[9:8]`,
default Horz — 2 status bits now, was a single bit before 2026-09-10).
Both "Vert" choices enable the framework's `screen_rotate` (the second
module in `sys/arcade_video.v`) and raise FB_EN so the scaler shows
the DDR3 framebuffer it writes into; "Original" aspect follows to 3:4
for either. "Vert 270" is `rotate_ccw=1` — the MAME-correct direction,
same as the original single-choice "Vert" — and "Vert 90" is
`rotate_ccw=0`, the opposite quarter-turn. Both present the game
upright on an HDMI monitor; the reason to offer both is that on a real
vertical cabinet, which physical direction the CRT/LCD is actually
mounted in is a property of that cabinet, not of the game or the
core, and only one of the two choices will match a given cabinet's
DDR3->scaler->HDMI output orientation without the operator manually
rotating the physical display. With Horz selected, `no_rotate` keeps
FB_EN low, nothing touches DDRAM and the scaler takes the direct VGA
path as before — the core's own video pipeline is not in the loop
either way. In `NMK16_Macross2.sv` the entry is hidden (status_menumask bit
0) for macross2, which is horizontal (and gets its own Flip screen
option instead, below, which works for both games); in
`NMK16_Gunnail.sv`/`NMK16_Raphero.sv`, which only serve vertical games, it's shown
unconditionally. All three hide it under direct_video, where the
framebuffer path does not exist; `no_rotate` is forced in that case
too. The framebuffer ports need `MISTER_FB=1` in the .qsf, which is
also what compiles ascal's DDR read path into the framework — that
costs a little slack on the HDMI PLL domain (see the build notes in
the commit).

## H Shift / V Shift options (sync-position trims for CRT users, NMK-2)

**Superseded 2026-09-18:** these two trims were removed and replaced by
the CRT Adjust page (`rtl/crt_chain.sv`; the section "CRT Adjust" at the
end of this file). The nominal sync placement they trimmed around is
unchanged and is what the chain outputs when Off. Kept for the record.

*Closure (2026-09-11): the nominal placement below, as shipped with the
widened ±20-line V range (vsync row 264) and the ±16-px H range, was
reported ideal on CRT equipment — NMK-2 is closed with the constants
unchanged; the trims stay for individual monitors. The 7 MHz powerins
output (NMK-18) keeps the same relative positions.*

The sync placement (`hsync` at hcount 440..471, `vsync` at vcount
244..246 of the 512x278 raster, active x 28..411 / y 16..239) was
always a documented placeholder — this board's real CRT sync timing
isn't published anywhere this project has sourced, and the sim/HDMI
paths don't care (the scaler frames the picture by DE). Rather than
guess, each core now exposes the position as two OSD trims (added
2026-09-10) so a baseline can be measured on real CRT equipment:

- `H Shift` (status[21:18]): 0, +2 .. +14, -16 .. -2 px, listed in
  two's-complement order so the 4-bit value 0 is the shipped
  placement (hsync at 440). `V Shift` (status[27:22]): 0, +1 .. +20,
  -20 .. -1 lines (41 entries, 6 bits, value 0 = default).
- Mechanism: only the sync pulses move; the DE window (the picture)
  does not. Positive = picture right / down on the CRT = sync
  *earlier*, i.e. start = nominal minus the shift. On a CRT, moving
  the sync earlier makes the retrace happen sooner, so the same
  active video lands further right/down on the tube.
- H range: hsync start 426..456 (+32 wide) stays inside hblank
  412..511 for every setting.
- V range and the re-centred nominal (second pass, same day): the
  first cut kept the original vsync start at row 244 and could only
  offer +4 / −8, because only four blank lines precede row 244 (active
  video ends at 239). A ±20 range asked for on the CRT side cannot fit
  around that zero, so the nominal pulse is now placed in the middle of
  the 54-line vblank — which is one contiguous interval, rows 240..277
  followed by rows 0..15 of the next frame — at row 264. The RTL works
  in a blank-relative index (rows 240..277 → 0..37, rows 0..15 → 38..53;
  active rows map to 54..277 and can never match), nominal 24, range
  4..44 = row 244 .. row 6 of the next frame, pulse end ≤ 47: every
  setting stays in blanking, and the pulse may straddle the frame wrap.
  Consequence, stated plainly: the CRT default moved 20 lines compared
  with the previous build (picture 20 lines further *up* the tube at
  V Shift 0); the previous placement is exactly `V Shift +20`. HDMI is
  unaffected either way (DE-framed).
- Persistence is the MiSTer's own (OSD > System > Save settings).
  Once a good baseline is found on a CRT, fold it into the constants
  and keep the trims at 0 = that new baseline.
- Verified on the box (all three RBFs rebuilt first time, NMK16_Macross2
  +0.263 / NMK16_Raphero +0.541 / NMK16_Gunnail +0.359 ns): both entries appear
  and cycle as listed (H wraps 0 → +14 → −16 → −2 → 0, V 0 → +4 →
  −8 → −1 → 0). Over HDMI the picture does not move at all — the lit
  window in a 640x480 capture is x 58..541 / y 26..453 at H+14 and at
  V+4, exactly the documented game area, where a 14-px source shift
  would be ~23 px — because the scaler frames by DE, which the trims
  leave alone. So the trims are analog-only by construction; the CRT
  measurement itself has to happen on real CRT equipment (this
  environment captures HDMI only).
- Second pass (±20 V range, re-centred nominal) verified the same way:
  all three RBFs rebuilt first time (NMK16_Macross2 +0.335 / NMK16_Raphero +0.296
  / NMK16_Gunnail +0.403 ns), deployed, MD5-checked; on tdragon2 the 41-entry
  V list cycles 0 → +20 (twenty presses) → −20 (one more) → 0 (twenty
  more), i.e. the list closes exactly; HDMI framing unchanged at both
  extremes — at −20 the lit window is x 58..541 / y 26..453 (a
  black-background title, identical to every earlier dark-scene
  capture), at +20 it is 21..617 / 16..463 (a bright full-window
  scene, identical to the earlier bright-scene capture at shift 0 —
  the capture box bleeds a few pixels at the edges on bright content),
  where a 20-line source shift would be ~43 px. Box left at 0/0.

## Flip screen option (all four games, upside-down over HDMI)

`screen_rotate`'s own `flip` input only takes effect while `no_rotate`
is asserted (`do_flip <= no_rotate && flip` in `sys/arcade_video.v`) —
it still routes through the DDR3 framebuffer (`fb_en` is raised on
`~no_rotate | flip`, not just `~no_rotate`), but writes pixels into it
in reverse raster order instead of doing a quarter-turn, producing a
180-degree upside-down image with no rotation. Aspect stays 4:3 either
way, since `video_rotated` (which drives the 4:3-vs-3:4 choice) is
tied to `~no_rotate`, and `no_rotate` stays asserted for a flip-only
selection.

macross2 is horizontal, so it doesn't use Orientation — `NMK16_Macross2.sv`
offers `Flip screen: Off/On` (`H2O[17]`, default Off) for it, always
meaningful since macross2 is permanently `no_rotate`. tdragon2,
gunnail and raphero are all MAME ROT270 (vertical), so for them Flip
screen only takes *visible* effect when their own Orientation is left
at Horz — an operator playing one of these games un-rotated (the way
the board naturally outputs it) on a HORIZONTAL monitor that happens
to be mounted upside-down (added 2026-09-10, extending the option
originally built for macross2 alone; requested explicitly for this
use case). `NMK16_Macross2.sv`'s own `flip` wire dropped its `& game_macross2`
term to cover tdragon2 too — the option is hidden (H2) only under
direct_video now, not per-game. `NMK16_Gunnail.sv`/`NMK16_Raphero.sv` reuse
Orientation's own `H0` tag/mask for their new `Flip screen` line
(same direct_video-only hide condition), rather than adding a new
status_menumask bit.

Persistence is the MiSTer's own: OSD > System > "Save settings" writes
`config/<mra name>.CFG`, and the option(s) come back on the next load
of that .mra. The original single-choice Orientation was verified on
the box by driving the OSD with `tools/mister_keys.py` (F12, cursor
keys, Enter; Right/Left switch between the Core and System pages) and
capturing HDMI before/after and after a core reload; the expanded
3-way Orientation and macross2-only Flip screen were added and
verified 2026-09-10; Flip screen extended to tdragon2/gunnail/raphero
and autofire enabled for macross2 followed immediately after, same
session — all confirmed on the box by capturing the un-flipped and
flipped Horz frame for each of tdragon2/gunnail/raphero (HUD/text
elements land on the opposite side and upside-down in the flipped
capture, not just re-colored) and by reading the P1 Autofire OSD value
back after setting it on macross2. Persistence of the new options
(NMK-12) was then verified explicitly on all three cores, both
directions: Orientation Vert 90 / Flip screen On / H Shift +14 /
V Shift +20 saved, core reloaded, all four read back; defaults
restored, saved, reloaded, defaults read back. When scripting this
with `tools/mister_keys.py`, remember F12 *toggles* the OSD: the key
sequence has to track whether the menu is open, or the presses go
into the game. `NMK16_Raphero.qsf`'s `SEED` moved 19 ->
23 in the same pass: the Flip screen addition alone pushed the build
just far enough that `SEED 19` missed timing (setup slack -0.065 ns);
`SEED 23` in a fresh scratch rebuild passed (+0.255 ns) and was
persisted into the tracked .qsf — same chronic near-100%-utilization
sensitivity as every other NMK16_Raphero timing note in this file, not a
new problem.

## Keyboard input (MAME default keys)

`NMK16_Macross2.sv` decodes hps_io's `ps2_key` stream into held-key
registers and ORs them into IN0/IN1 next to the joysticks, always on,
using MAME's default bindings: P1 arrows + LCtrl/LAlt/Space + `1`;
P2 R/F/D/G + A/S/Q + `2`; coins `5`/`6`; service `9`; F2 toggles the
DSW1 SW1:8 service-mode switch (a toggle, like MAME's Service Mode
key, applied on top of the OSD DIP value). Scan codes are PS/2 set 2
with the E0 prefix carried as bit 8 of the matched code.

The game samples the service switch only at boot (checked in MAME:
flipping the field mid-attract from Lua changes nothing until a
reset), so F2 then an OSD reset enters test mode, exactly as F2 then
F3 does in MAME. Verified on the MiSTer without a physical keyboard:
`tools/mister_keys.py` creates a uinput keyboard on the box (python3
and /dev/uinput are present) and presses keys from the command line —
`5 5` gave CREDITS 2, `1` started player 1, `9 9 9` gave CREDITS 3,
`2` started player 2, arrows/R and LCtrl/A moved and fired.

## Gamepad Coin broken on macross2 only (not tdragon2/gunnail/raphero)

Reported: macross2's Coin button did nothing on a gamepad, but worked
fine from a keyboard, and the other three games (sharing this same
`NMK16_Macross2.rbf`/`NMK16_Gunnail.rbf`/`NMK16_Raphero.rbf` codebase) were unaffected.
The keyboard-vs-gamepad split was the key clue: `NMK16_Macross2.sv`'s
keyboard path (`kb_coin1`/etc., see above) decodes PS/2 scancodes
directly in the RTL, entirely independent of any `.mra` metadata — so
a bug specific to gamepads but not keyboards has to live outside the
RTL, in the `.mra`.

Root cause: `NMK16_Macross2.sv`'s CONF_STR declares a single, fixed 5-entry
button list shared by both games it serves — `"J1,Button 1,Button 2,
Button 3,Start,Coin;"` — since the core is a runtime-selected merge of
tdragon2 (3 buttons) and macross2 (2 buttons; see `in0_i`'s own
comment on why the extra bit is harmless to the *core*). `tdragon2.mra`
correctly declares all 5 names in its own `<buttons>` tag,
matching the CONF_STR 1:1. `macross2.mra` (and its two clones,
`macross2g`/`macross2k`, both generated from `tools/gen_family_c_mra.py`)
declared only 4 — `"Button 1,Button 2,Start,Coin"` — since macross2's
own game logic only reads 2 buttons. But MiSTer's default gamepad
button-to-joystick-bit assignment is positional against the `.mra`'s
own `<buttons>` list, not against the core's CONF_STR — so with only 4
entries, the default mapping put "Start" at ordinal position 2 and
"Coin" at position 3, landing them on the bit positions the CORE
actually decodes as Button 3 and Start respectively (not Start and
Coin) — nothing at all reached the bit the core reads as real Coin.
This is the same class of positional-count mismatch the project's own
`docs/mra-workflow.md` warns to keep aligned, just not one this
project had hit yet in the other direction (a shared core across two
games with a different real button count).

Fix (2026-09-10): all three macross2-family `.mra` files now declare
the full 5-name list, adding a placeholder `"Button 3"` (unused by
macross2's own game logic, same as the existing in0_i/in1_i comment
already documents) with default `"A"` — matching tdragon2.mra's own
`"Y,B,A,Start,R"` convention exactly, so both games get the same
default gamepad face-button layout. `tools/gen_family_c_mra.py`'s
`MACROSS2` dict updated to match and re-run to regenerate
`macross2g`/`macross2k`'s `.mra` files (tdragon2's own clones
unaffected — their table entry didn't change).

This environment has no gamepad hardware to attach to the MiSTer, only
the `tools/mister_keys.py` virtual *keyboard*, which doesn't exercise
HPS's own joystick-default-mapping path at all, so the diagnosis
(button count/order must match the CONF_STR the shared core declares)
was inferred from the code-level asymmetry between macross2.mra and
tdragon2.mra being the only meaningful input-related difference
between two games whose CORE-side coin/start decode
(`in0_i`/`kb_coin1`/etc.) is otherwise identical, plus matching the
reported symptom exactly (broken only on gamepad, only on macross2).
**Confirmed fixed by the user with a real gamepad, 2026-09-10** —
Coin now works on macross2 with the corrected `.mra` files.

## Sprite-on-sprite stacking: what MAME really does (a reverted "fix")

Reported as a transparency problem on tdragon2's desert-stage palm
trees and the ocean-stage whale. Native MiSTer screenshots showed the
trees rendered exactly like MAME's; what differed from expectation was
stacking (an enemy plane behind a tree's leaves). A first fix reversed
the draw walk on the strength of `nmk16spr.cpp`'s shape — collect the
table front to back, then draw the list back to front — reasoning that
entry 0 ends up on top. That was wrong, and it made ships fly under
the slot-0 cloud sprite. The complete rule:

* `prio_transpen` ORs bit 31 into `pmask` ("high bit of the mask is
  implicitly on", drawgfx.cpp) and sets the priority buffer to 31
  under every pixel it draws. So once a sprite pixel is on screen no
  later sprite can replace it: in the back-to-front loop the LAST
  collected entry is drawn first and wins. Net effect: the HIGHER table
  slot is on top, which is what a single forward walk with plain
  overwrite (the original `video_macross2.sv` behaviour, restored)
  produces. Verified on MAME frame 1398 of the tdragon2 demo: enemy
  lasers (slots 109/110) over the 128x160 cloud sprite (slot 0), and
  the smoke cloud (139) under later explosions (140-146).
* The TX layer is drawn with priority 2 and the sprites' pmask holds
  bit 2, so TX always covers sprites; BG never does. The core's
  composite (`tx_opaque ? tile : spr_valid ? spr : tile`) matches.

So an enemy at slot 23 behind a tree at slot 24 is MAME-correct too.
Tools kept from the investigation: MAME's sprite table can be dumped at
chosen frames with a Lua `-autoboot_script` (main RAM + $8000, the
sprite DMA source; frames = seconds x 56.2 on the hires boards), and
same-index frame diffs against MAME are not a valid stacking check —
the sim's sprite plane is a frame late and explosion phases change
every frame, so look at a dumped table and a matching crop instead.

## Lines through moving sprites, and flicker

The draw FSM swapped the displayed sprite plane (`disp_buf`) the moment
a pass finished — at whatever scanline the raster had reached. The top
of that frame was therefore scanned from the previous plane and the
bottom from the new one, cutting every sprite that had moved between
the two passes at a swap line that wandered from frame to frame: a
line through the sprite, and, frame after frame, an apparent flicker of
the same sprites. Real hardware swaps its sprite buffer at vblank. The
finished plane now waits (`pass_done`) and is swapped in at the
sprite-DMA trigger (scanline 242, inside vblank); the next pass does not
start until that swap, so it cannot overwrite the waiting plane, and a
pass that outlasts a frame delays its swap by a frame instead of
tearing.

The actual cause of the lines on hardware turned out to be a third
flaw, found only because the sim kept losing sprites on alternate
frames after the swap fix: **the sprite plane was mis-indexed.** The
array has 2 x 86016 entries but was indexed as `{plane, y*384+x}`, i.e.
plane 1 at +131072, so plane 1's rows from 107 down (indices
172032..217087) lay beyond the array. Verilator dropped those writes —
the lower half of every other plane stayed empty, which is what the
per-frame surveys showed (explosions near the top still drawn, the
player near the bottom gone, alternating with the plane in use).
Quartus built a 172032-deep RAM (210 M10K, "Address Too Wide") whose
out-of-range addresses alias onto indices 0..45055 — the top 117 rows
of plane 0 — so drawing plane 1 scribbled the new pass's sprites into
the plane being displayed and its next clear wiped them mid-frame: the
lines through moving sprites and the flicker. Fixed by indexing with a
real offset (`plane * PLANE_PX + addr`) at all six sites; no extra RAM.
The oracle work never saw it: the title screens have no sprites.

A further, independent flaw showed up in the sim while verifying this:
sprites vanishing on random frames. The vblank IRQ fires at scanline
240 and the sprite-DMA trigger at 242, so the 68000's vblank handler is
already running when the table is copied. MAME copies the whole table
in an instant at 242 and the real board's DMA holds the CPU off the bus
(BR/BGACK) for the ~200 µs it takes; this core's copy takes ~2.5
scanlines while the CPU keeps running, and a fast enough CPU (the
zero-latency sim; on hardware the slower CPU usually lost the race,
which is why captures looked fine) gets to clearing or rebuilding the
table before the copy is through, so that pass draws a mostly empty
plane. Fixed the way the board does it: `sprite_dma_busy`
(`snap_active`) holds DTACKn for the CPU's main-RAM accesses and gates
the main-RAM write enables for the duration of the copy.

With all of the above in place the sim still showed each demo frame
twice while MAME advanced every frame. The 68000 was not the reason:
its cycle-stamped PC trace shows the game's frame loop running exactly
once per video frame at a steady ~31.8k instructions. The sprite pass
was: at three cycles per pixel plus a ROM fetch per eight, walking every
pixel of every tile in the table — including the many objects the game
keeps entirely off-screen — it outlasted a frame in this scene even
with zero-latency ROM, so the vblank-synchronous swap landed every
second frame and the sim displayed only MAME's odd frames. Two changes
in `S_SPR_CHECK`: the ROM byte address is now combinational from the
pixel counters, so a cached byte (7 of every 8 pixels) is plotted and
advanced in the same cycle; and a tile lying wholly outside the screen
is skipped on its first pixel, as MAME's clipping does.

And one more, visible only in the core's own native screenshots
(`echo screenshot > /dev/MiSTer_cmd`, exact 384x224 pixels — the
capture box's downscale had hidden it): every sprite row's 2-pixel
column pairs were swapped on hardware, a jagged "combing" along sprite
edges, while the sim was pixel-exact. The sprite ROMs are
`ROM_LOAD16_WORD_SWAP`; MAME's graphics decoder reads that region
byte-wise from the swapped memory image, so byte b is raw file byte
b^1, and the sim's `$readmemh` array is built that way (`mkgfxrom
--mode word_swap`: `sim[i] == raw[i^1]` on every sampled byte). The
SDRAM image holds the raw file order: the download rebuilds words by
byte parity and `rom_cache1_byte` picks the byte by the same parity, so
the two cancel — correct for the 68000's word reads (which is what the
.mra note had verified), wrong for a byte-wise consumer. Fixed by
inverting bit 0 of the sprite byte address on the hardware path.
BG/TX/OKI/Z80 regions are plain `ROM_LOAD`s and were never affected.
Verified two ways: native MiSTer screenshots of the tdragon2 demo
reproduce the player-plane sprite pixel for pixel (all 410 non-water
pixels of a 33x26 masked template) against the MAME-matched reference
sim, and the `tdragon2_hw` testbench — which streams the raw zip bytes
through the same ioctl path as the .mra — reaches the same 100% at its
demo frames 1157/1158. macross2's demo sprites are clean on hardware
too.

Cost, stated plainly: sprites now display one frame after MAME and the
real board. Both render sprites per scanline from the table copied at
scanline 242 of the previous frame, so that table is on screen during
the very next frame; this core draws a whole plane, which takes most of
a frame, so the same table reaches the screen one frame later. In the
sim the sprite-heavy demo frame therefore matches MAME's snapshot on
94.7% of pixels at the same frame index (moving sprites one motion step
behind; tilemaps, HUD and text identical) — the 96.7% of the tearing
version was sprites reaching the screen sooner but cut in two. Removing
the frame of latency would need a scanline (line-buffer) sprite
renderer. Hardware: the same demo instant that showed the cut through a
large explosion before renders it continuous now.

**Correction (2026-09-10, docs/known-issues.md NMK-1):** the "one frame
after MAME and the real board" above is wrong, in both halves. MAME
keeps *two* table copies — `sprite_dma()` in `nmk16.cpp` does
`old2 <- old <- mainram` at line 242 ("2 buffers confirmed on PCB")
and `screen_update_macross`, used by every shipped game, draws `old2`
at VBOUT (line 240, before that frame's DMA) — so MAME's frame *j*
shows the table from DMA *j-2*, the same two-stage pipeline as this
whole-plane renderer. Measured directly: a Verilator-only `SPRLAT`
tag in `video_macross2.sv` numbers every DMA trigger and carries the
number through snapshot, pass and swap, and reports lag 2 on 59/59
steady-state frames. Then sim frames (`TB_DUMP_PPM`) against MAME
snapshots taken at *exact* frame numbers (a Lua `frame_done` hook
calling `video:snapshot()`, since `-str` is seconds, not frames): sim
frame *S* equals MAME frame *S-3* with 0 differing pixels on half the
frames and 126-141 px (one 14-px HUD text column, NMK-16) on the rest,
against 3,000-4,000 px for a one-frame motion step. The 94.7% / 96.7%
figures above are this same comparison at an alignment off by one
frame (offset 2 gives 2,932 px = 96.6%); the tilemaps "matching" at
that offset was a scene that barely scrolls. Moving sprites are on the
right frame. No line-buffer renderer is needed.

## NMK-16: the HUD marquee is two frames out of phase with gameplay (2026-09-10)

The one residual NMK-1's frame comparison left: with gameplay aligned
(sim *S* = MAME *S-3*), 2 of every 4 frames differ by 126-141 px in a
14-px strip at x 353-366 — the vertical HUD text column of this
sideways-drawn game. The first guess, a TX-VRAM write landing between
the strip's scanout and VBOUT, was wrong, and the way it was disproved
is the reusable part.

- Which cells: output x maps to TX x through `tx_sum = rd_x + 28 +
  512 - 92`, i.e. TX x = x - 64, and rows are offset by `BITMAP_Y0` =
  16, so the strip is TX columns 36-39, rows 2-29 (`index = col*32 +
  row`). The game writes them through the 0x1719xx *mirror*
  (`txvram_addr = byte_addr[11:1]` ignores bit 12; MAME maps
  0x170000-0x170FFF with `.mirror(0x1000)`) — a first `TB_LOG_M68K`
  filter on 0x1709xx saw nothing for that reason.
- When: all 84 cells are rewritten every frame at vpos 249-263 (in
  vblank; `frame_done` in the core pulses at vcount 0 and the raster
  numbering matches MAME's `vpos`, active 16..239), and 12 of them step
  through tile codes 321E → 3220 → 3222 → 3224 every 4 frames — a
  16-frame marquee. A vblank write shows on the next frame on both
  sides, so display timing cannot produce the difference.
- MAME's side, from VRAM not pixels: a Lua `frame_done` hook reading
  the `:txvideoram` share shows the same 4-frame stepping. `frame_done`
  fires at VBOUT — `time_until_vblank_start()` returns exactly one
  frame period (17,792 µs) and `time_until_vblank_end()` 3,456 µs (54
  lines) there — so a VRAM read at `frame_done` *f* predates frame f's
  own vblank writes. (`screen:vpos()` is not exposed to Lua in this
  build; the two `time_until_*` calls are the substitute.)
- The model-free answer: a strip-only diff matrix, sim frames
  1148-1166 against MAME snapshots 1150-1165, restricted to the 12
  marquee cells. The marquee aligns at sim *S* = MAME *S-1* (0-6 px on
  that diagonal, 63-105 px everywhere else), while scroll, sprites and
  the other 72 HUD cells align at *S-3*. Two frames of relative phase
  on a 4-frame step is exactly "2 of 4 frames differ".

Both counters are 68000 software started during boot: the RTL's boot
lands gameplay 3 frames later than MAME but the marquee counter only 1
frame later, so they sit 2 frames apart relative to each other. That
is the same boot-handshake timing class as NMK-3 (the NMK004 ran 3
ticks behind for the same reason); the likeliest 68000-side source is
its wait on the Z80/YM2203 initialisation busy-loops, whose duration
depends on FM-chip status timing that MAME and jt03 model differently.
Real hardware has its own arbitrary phase here. Both video paths are
exact on their own diagonals; nothing to fix.

## Rapid Hero / Arcadia (the "NMK16_Raphero" rbf)

`rtl/raphero/raphero_core.sv` is the second hardware core, built on
`tdragon2_core.sv`'s `HW_ROMS=1` machinery with `video_macross2.sv` (now
parameterised: `RASTER_SCROLL=1` for the per-scanline X+Y scroll tables,
`SPRITES_BYTES` for the 6 MB sprite ROM) — `NMK16_Raphero.sv`/`.qsf`/`.sdc`/
`files_nmk16_raphero.qip`, `sim/rtl/raphero_hw/`, three `.mra` files
(`tools/gen_raphero_mra.py`). What is different from the Family C core,
checked against `nmk16.cpp`'s `raphero()`:

- **68000 at 14 MHz** (7/20 clock-enable accumulator), **TMP90841 sound
  CPU** (`rtl/tlcs90/tlcs90.sv` + `nmk004_periph.sv`) at 8 MHz, memory-
  mapped (`raphero_sound_mem_map`), no sound-CPU reset from the 68000
  (`0x100016` is `nopw()`), OKIs at 4 MHz pin 7 low, NMK112 with two 4 MB
  sample ROMs, `VIDEO_START(gunnail)` per-line scroll, tdragon2's main-RAM
  address swap, same V-PROM as tdragon2/macross2.
- **SDRAM image** (bytes): maincpu 0, audiocpu 0x080000, fgtile 0x0A0000,
  bgtile 0x0C0000, sprites 0x2C0000 (6 MB), then `rhp94099.5`, `.6`, `.7`
  once at 0x8C0000 — MAME loads `.6` into both OKI regions (oki1 = .6+.7,
  oki2 = .5+.6), so oki2 reads from 0x8C0000 and oki1 from 0xAC0000 out of
  one 6 MB copy, keeping the whole image (14.75 MB) inside the 16 MB the
  23-bit cache word addresses reach. The `.mra` part order is exactly that.
- **Sound CPU ROM fetch without a WAIT pin.** `tlcs90.sv` and
  `nmk004_periph.sv` gained a `cen` input (the NMK004/protection wrappers
  tie it high); raphero runs them on `clk_sys` with an 8 MHz enable that is
  withheld while the program-ROM cache (`oki_rom_cache`, 16 lines + next-
  line prefetch, not the 1-line `rom_cache1_byte`) does not hold the byte
  being fetched. In the hardware sim 0.1% of clock pulses are withheld.
  `NMK16_Raphero.sdc` declares the CPU/peripheral register-to-register paths as
  5-cycle multicycle paths (they only ever update on the enable) — without
  that the execute logic fails timing by ~10 ns at 40 MHz.
- **Per-scanline scroll.** `bg_update()` in `nmk16_v.cpp` draws bitmap line
  y (16..239) with `yscroll = scrollramy[0] + scrollramy[y]`, tilemap row
  `(y + yscroll) & 0x1ff`, and `xscroll = scrollram[0] + scrollram[y]` — both
  tables indexed by the *bitmap* y (screen y + 16). `video_macross2.sv`
  outputs that row address (`scroll_row_addr`) and adds the taps into the
  BG line calculation for both the use and lookahead pixels; the prefetch
  tags are tile positions, so per-line changes cost nothing. The core keeps
  the tables (plus the plain 0x130400 RAM) in one 1024x16 block RAM with a
  registered CPU port and a registered video port that reads the two rows
  on alternate cycles; word 0 of each table is mirrored in a register for
  the `tilerambank` derivation (`(scrollram[0] >> 12) & 3`) and the video
  taps. Result in the reference sim: pixel-identical to MAME on every frame
  compared (title, starfield, ship intro at frames 450-560).

Two hardware-path bugs the 14 MHz bus exposed that the 10 MHz Family C core
never showed (both found with `sim/rtl/raphero_hw`, whose testbench now has
a `TB_TRAP_PC` ring buffer of the last 64 bus cycles and a golden-word audit
of every ROM read):

1. **Speculative ROM-cache fetches clobbering a hit.** `rom_cache1` refetches
   whenever its address input changes, and the core fed it the raw 68000 bus
   address — every main-RAM/VRAM access started an SDRAM read of an
   unrelated word. When that fill landed during the *next* program fetch,
   after the CPU had sampled DTACK on a cache hit but before it latched the
   data (fx68k samples both on `enPhi2`, one 68000 clock apart), the line
   was overwritten under it: the boot RAM test read `$FFFF` for the opcode
   at `$0025DA` and took an F-line exception into the game's error handler
   (a `clr.b $3.w; bra` watchdog loop, black screen). At 10 MHz the fill
   always landed before the next fetch's DTACK sample. Fix: the cache only
   sees ROM addresses (`rom_cache_addr = sel_rom ? bus : held`). The same
   guard is now in `tdragon2_core.sv` for both the 68000's `rom_cache1`
   and the Z80's `rom_cache1_byte` (whose RAM/latch accesses used to start
   speculative bank-window fetches the same way); the reference sim trace
   is unchanged and the NMK16_Macross2 rbf was rebuilt and re-verified.
2. **Registered `ready` flags stale for one clock.** `mainram_ready <=
   (addr_r == addr)` is high for the first `clk_sys` after the address
   changes (it still reflects the previous address); at 14 MHz `enPhi2`
   can fall in that window. The flags are now combinational on the
   registered address (`ready = (addr_r == addr)`), which is also one clock
   earlier for the sprite-snapshot FSM.

Hardware sim after the fixes: 68000 and TLCS-90 both run the attract
sequence, every ROM word and OKI sample byte matches the images, and the
frames are pixel-identical to the reference sim 14 frames later (the boot
ROM check runs slower through real wait states); the reference sim is
pixel-identical to MAME on every frame compared. Audio from both sims
scores 0.96 band correlation against MAME's `-wavwrite` output
(`tools/audio_compare.py`, whose level column shows the same ~9 dB
MAME-louder offset the Family C hardware captures have).

Real hardware (DE10-Nano, `NMK16_Raphero.rbf`, `Rapid Hero (NMK).mra`): boots
and plays the attract loop; native screenshots of the title screen are
pixel-identical to MAME's snapshots of the same scene, scrolling scenes
match to within the capture-time offset; a 40 s audio capture scores
0.96 band correlation against MAME with the usual level offset. The
15 MB ROM upload takes about 18 s. Quartus: 81% ALMs, 94% of the M10K
blocks, worst setup slack +0.37 ns with the multicycle constraints.

Per-line scroll in the game: a Lua probe of `scrollram`/`scrollramy`
over 150 s of MAME's attract mode (title, demo play on two stages, high
score table) never found a row entry differing from the others — the
game drives the background through entry 0 of each table (X and Y both
change; `tilerambank` comes from entry 0's bits [13:12]), and the
row-table path is exercised with zero rows. So the "dual" X+Y scroll is
verified on hardware against MAME through those scenes; the genuinely
per-line raster case is verified only structurally (same expressions
as `bg_update()`, both taps indexed by bitmap y) until a stage that
uses it is reached.

## GunNail (the "NMK16_Gunnail" rbf): NMK004 sound MCU and NMK-215 protection on hardware

`rtl/gunnail/gunnail_core.sv` is the third hardware core: raphero's
`HW_ROMS=1` machinery around the Family D/NMK004 board — `NMK16_Gunnail.sv`/
`.qsf`/`.sdc`/`files_nmk16_gunnail.qip`, `sim/rtl/gunnail_hw/`, two `.mra`
files (`tools/gen_gunnail_mra.py`, GunNail and the location test).
`video_macross2.sv` gained the gfx_macross parameters (`SPR_COLOUR_BITS=4`,
`TX_PAL_BASE_P=0x200`, `BG_CODE_BITS=13`) and `NMK214=1`, which puts the
two descramblers after the tile/sprite caches (a pure data bitswap keyed
by the logical address, so the SDRAM image stays raw; the sprite word
comes from a new `word` output of `rom_cache1_byte`). Cross-checked
against `nmk16.cpp`'s `gunnail()`/`gunnail_prot()`:

- **68000 at 10 MHz**, `gunnail_map` (I/O at 0x080000, BG VRAM 8192
  words with no `tilerambank`, TX at 0x09C000 mirrored, plain main RAM).
  maincpu is a `ROM_LOAD16_BYTE` pair: the `.mra` interleaves it with the
  low-byte chip `3o.u133` on even stream addresses (`map="01"`) so the
  core's byte-parity word rebuild gives the 68000's words —
  `tools/mk_ioctl_stream.py` gained the matching `lo+hi` region syntax.
- **NMK004** (`rtl/tlcs90/nmk004_core.sv`) on `clk_sys` with an 8 MHz
  enable: the wrapper gained `USE_CEN`/`ROM_EXTERNAL` — its 8 KB boot ROM
  (`nmk004.bin`, delivered by the `.mra` from `nmk004.zip`) and the 64 KB
  game program both come through one `oki_rom_cache` on SDRAM port 1, the
  enable withheld on a miss (0.04% of pulses in the hardware sim). The
  OKIs (4 MHz, pin 7 low) use the NMK004's own bank writes for their upper
  128 KB window, through `oki_rom_cache`s with the golden-byte audit.
- **NMK-215 protection MCU** (`nmk_prot_core.sv`, `USE_CEN`, 4 MHz
  enable): its 8 KB ROM is written into the on-chip array straight from
  the ioctl stream (`rom_we` port). The shared-bus path steals each RAM's
  CPU-side port when the 68000 is not mid-cycle there (the 68000's
  combinational ready flag then holds DTACK one clock), the MCU's enable
  waiting for `prot_rd_ready`/`prot_wr_done`; its 68000-ROM reads have
  their own byte cache on port 1. What the firmware actually does in
  this game (MAME Lua taps, 30 s of attract mode): loads the two NMK214
  configs at boot (port 7 data, port 3 bit 2 strobe — 0x02 for the
  sprite chip, 0x0E for the BG chip), then polls P5 for scanline 116 and
  writes P6 = 0x03/0x0B once per frame; it never accesses the 68000 bus
  and never writes the 0x08 that halts the 68000 in the NMK-110/113
  firmware. `docs/tier2-system.md`'s "macross/gunnail never assert HALT
  so they are not playable" was a misreading of that: the reference sim
  was fine all along and simply ran out of cycles on the "PRESENTS"
  splash, which MAME also holds until frame ~570.
- **Per-line scroll**: `RASTER_SCROLL=1` with both tables indexed by
  bitmap y (the old `video_gunnail.sv`, now deleted, indexed
  `scrollramy` by screen y and had no bitmap offsets — its frames sat
  (28,16) off MAME's). A Lua probe of the tables over 200 s of MAME's
  attract mode never found a row entry differing from the others: like
  raphero, this game drives the background through entry 0 of each
  table; the row path is exercised with zero rows.

Verification (`sim/rtl/gunnail`, `sim/rtl/gunnail_hw`, MAME 0.270):

- Reference sim, 12 s: every MAME snapshot from frame 60 to 660 (ROM
  check, logo animation, PRESENTS, fade) has a pixel-identical sim frame
  within ±4 frames. Audio: 0.977 band correlation against MAME's
  `-wavwrite`, the same silence/sound timeline second by second.
- **NMK004 handshake**: the 68000↔NMK004 latch traffic (`TB_LOG_HOST`,
  `dbg_host_cmd*`/`dbg_mcu_reply*`) reproduces MAME's boot protocol
  byte for byte and frame for frame — reply 02/82 at power-on, then at
  frame 31 (MAME 30) the three command rounds 00→82, 22→C7, 62→00,
  00, 8C→2C, C7→6C, 00 / 3F→C7, 7F→00, 00, 89→29, C7→69, 00 / 2B→C7,
  6B→00, 00, then FE (sound on) at frames 32/111/119 and CC/F0 (music)
  at 152 — MAME: 31/110/117 and 150. The hardware sim (real SDRAM wait
  states, cache-stalled NMK004) does the same one frame later.
- Hardware sim: ROM golden-word audit 0 wrong of 3.8 M reads, OKI
  golden-byte audit 0 wrong of 2 × 242 K sample latches, frames
  pixel-identical to the reference sim ~30 frames later (the ROM check
  is slower through real wait states), NMK214 configs 0x02/0x0E loaded
  at frame 1, protection MCU running (940 K instructions in 2.5 s) with
  0 bus accesses, as in MAME.
- Regressions of the shared TLCS-90 wrappers (`cen`/`ROM_EXTERNAL`
  parameters default off): mustang, hachamf (802 HALTs, unchanged),
  tdragon1 (508 HALTs, unchanged) and macross rebuilt and rerun;
  `sim/rtl/nmk214` self-test 80,102 checks / 0 failures after the
  generate-loop rewrite Quartus 17 needed.

The first hardware build ran the game (ROM check, NMK004 music, demo
play) but drew every BG tile and sprite scrambled while the TX layer
was right. Not the NMK214: rebuilding with its `ADDR_BITSWAP` parameter
flattened to a 65-bit vector gave a byte-identical RBF (the flat form is
kept — Quartus 17 also rejects `for (...) assign` without a named block
and bit-selects on function results, which `tlcs90.sv` hit for raphero).
The cause was the SDRAM layout: the `.mra` loader streams the `<part>`s
back to back and cannot place one at an offset, and the first gunnail
layout had a 0xC000 gap between the protection ROM (ends 0x094000) and
`fgtile` (0x0A0000). Everything after the gap landed 0xC000 too low, so
BG tiles, sprites and OKI samples were read from shifted data (the HUD
font lives high enough in `fgtile` to survive). `tools/mk_ioctl_stream.py`
pads regions to their offsets, so both sims were fine. The layout is now
contiguous (fgtile 0x094000, bgtile 0x0B4000, sprites 0x1B4000, oki1
0x3B4000, oki2 0x434000) — the rule for every core: no gaps between
`BASE_BYTE_*` regions.

Real hardware with the contiguous layout (DE10-Nano, `NMK16_Gunnail.rbf`,
Quartus 61% ALMs / 74% of the M10K blocks, worst setup slack +0.45 ns
with the multicycle constraints on both MCUs): boots through the ROM
check, logo and title into the attract demo. Native screenshots of the
title, the stage high-score table and the demo's static moments are
pixel-identical to MAME's snapshots of the same scenes; the scrolling
demo frames match to within the capture-time offset (boss, ships,
parallax backgrounds, HUD). A 45 s audio capture scores 0.92 band
correlation against MAME's `-wavwrite` output with the same
silence/jingle/music timeline (boot jingles, then the stage music)
second by second, at the usual ~8 dB lower level. Coin/start/joystick/
fire work through the keyboard path (Start and Coin are joystick bits
6/7 on this two-button core), the OSD shows Orientation, both autofire
entries and the DIP submenu, and the location-test set (`gunnailp`,
single word-swapped program ROM from its own zip plus the parent's
files) boots and plays.

Per-line scroll, verified with real data: the game does use it — a
screen shake during the death explosion (MAME frames 5369-5417 and
8226-8250 of the attract demo, up to 223 rows with their own X offset,
±8 px, alternating bands). The attract demo drifts from MAME's by a few
frames well before that point (in the sim and on the board alike — it
depends on timing the sims do not reproduce cycle-exactly), so no
frame-exact comparison is possible there. Instead `sim/rtl/video_state`
renders a MAME video-state dump (Lua: the `:scrollram`/`:scrollramy`/
`:bgvideoram0`/`:txvideoram`/`:palette` shares, the sprite RAM copy and
the tilebank at one `frame_done`, read through the shares because the
scroll regions are write-only through the CPU map) through
`video_macross2.sv` alone: the dump of frame 5396, whose X table holds 14
distinct row values, renders pixel-identical to MAME's snapshot of that
frame (0 differing pixels; the sprite table must be taken at the same
`frame_done` as the snapshot, and the drawn sprite plane only shows
after the next DMA trigger, so the harness pulses it twice). The HDMI
recording of the board through the same explosion shows the same
alternating-band shifts as MAME's frames, within what moving sprites
allow the measurement to say.

## Slowdown in play: 68000 wait states and the sprite pass (2026-09-09)

Thunder Dragon 2 slowed down on the board in busy scenes — many sprites
and explosions — where MAME does not. Two separate mechanisms, both
hardware-path only (the zero-latency reference sims match MAME frame
for frame and never see either):

**1. The 68000 lost about an eighth of its time to ROM wait states.**
MAME and the real board run the 68000 with zero wait states from EPROM.
Through the 1-pair `rom_cache1` on SDRAM port 0, 56% of ROM bus cycles
missed (the instruction stream and the game's ROM data-table reads
thrash one pair), each miss a ~10 clk_sys round trip = 1-2 wait states,
13% (median) to 20% (worst frame) of every frame stalled; instructions
per frame ran 12% below the reference sim. In frames where MAME's CPU
is already near the frame budget that is the difference between
keeping up and dropping a frame. Measured with the CPU audit counters
in `sim/rtl/tdragon2_hw/tdragon2_hw_top.sv` (`CPUFRAME` lines) and a
replay of every ROM access (`TB_ROM_TRACE`) through candidate caches
with `tools/rom_cache_eval.py`: 16 lines alone leave 4% misses
(sequential streaming of code and tables), 16 lines + next-pair
prefetch 0.35%. `rtl/rom_cache_n.sv` (16 aligned pairs, FIFO, next-pair
prefetch, never replacing the pair being read) now serves the program
ROM in all three hardware cores: rom_wait 0.03% of a frame (median),
instructions per frame within 0.1% of the reference sim, and the
gunnail/raphero/macross2 hardware sims run within 1-3 frames of their
references instead of 30 behind.

**2. The sprite compositing pass outlasted the frame.** The attract
demos never showed it (the old build's attract cycle is 33.3 s on the
board, exactly MAME's, with no repeated frames), but MAME autoplay
(`scratchpad/autoplay.lua`: coin, start, fire taps, movement sweeps)
shows the game keeps 800-1200 on-screen 16x16 sprite units per frame
in play (median 835, p99 1130, max 1214 in 4 minutes). The pass costs
one clk_sys per pixel plus its ROM fetch stalls, and with the 1-pair
`rom_cache1_byte` every 4-byte group of a unit was a full arbiter
round trip behind TX: 585 clk per unit, 358 of them stall, plus the
86k-cycle plane clear — a 1070-unit frame no longer fits in the 711k
cycles of a frame, the plane swap waits a frame, and the sprites
update at half rate while the tilemaps keep scrolling. On the board a
measurement build (`DBG_SWAP_MARK`: an 8x8 block at the screen origin
alternating red/white on every plane swap, counted from a 60 fps HDMI
capture with `scratchpad/markerstats.py`, scripted play via
`mister_keys.py`) showed the old build swapping 44-50 times per second
in busy play against 56.2 when light (25 of 45 five-second windows
below 55/s, mean 53.2); the same script with the 8-pair prefetching
sprite cache alone (TX still sharing the port) gave 56.0-56.4 in every
window (mean 56.2 = every frame), as does the final layout (sprites
on their own port): 56.0-56.4 in all 45 windows, mean 56.20. The
release build plays normally on the board and its attract cycle is
33.3 s with no repeated gameplay frames, as in MAME; NMK16_Raphero and
NMK16_Gunnail were rebuilt with the same three changes, their hardware sims
match their reference sims pixel for pixel (raphero now one frame
behind its reference instead of thirty), and both boot and run their
attract demos on the board.
Fix, in two parts: `rtl/rom_cache_n_byte.sv` (8 pairs + next-pair
prefetch) for the sprite fetch, and the sprite fetch alone on SDRAM
port 1 with the TX prefetch moved to the sound port at top priority
(`TX_EXTERNAL`, see the port table). Measured in the hardware sim
playing the game (`TB_AUTOPLAY=1`, `SPRFRAME` lines):

| sprite fetch path | clk per unit (stall) | pass at 852 units | pass at 1214 units |
|---|---|---|---|
| 1 pair, shared with TX | 585 (358) | 585k | 796k — late |
| 8 pairs + prefetch, shared with TX | 467 (240) | 484k | 653k |
| 8 pairs + prefetch, own port | 303 (76) | 344k | 459k |

(frame = 711,744 clk_sys; the plane clear is 86k of each pass; the
1214-unit column extrapolates from the measured per-unit cost, the
852-unit column is the median gameplay frame of the scripted run.) The
final layout's gameplay frames are pixel-identical to the baseline
run's (57 of 57 sampled frames, same lag), i.e. the game itself plays
the same — only the time the pass takes changed.
The OKI cen-stall and unserved-sample audits are unchanged by the TX
move (gunnail 24.755% before and after), and the reference sims are
bit-identical (the change is inside the `HW_ROMS=1` branches).

**Headroom (2026-09-10, NMK-9).** The 1214-unit column above was an
extrapolation from a MAME Lua count of the sprite *table*; the hardware
never draws that many. MAME's `nmk16spr.cpp` charges 16 sprite clocks
per scanned entry plus 128 per 16x16 unit and stops at
`set_max_sprite_clock`, which is 512*263 = 134,656 for every hi-res
game (gunnail, macross2, tdragon2, raphero all use `set_screen_hires`)
— the same `MAX_SPRITE_CLOCK` that `video_macross2.sv` applies in
`S_SPR_HEAD_DECIDE`. So a frame hands the renderer at most ~1,051
units (one large sprite) or 935 (single-unit sprites). Re-measured on
the current RTL with the same `TB_AUTOPLAY=1 TB_RAM_PER2=5` 400 M-cycle
run (347 gameplay frames): pass = 44.7 k + 351 clk x units (fit, max
residual +5.4 k); per-unit cost 303/308/309 clk median/p99/max, of
which 77-81 clk is SDRAM stall; median frame 344 k, worst 354 k
(49.8 % of the frame); no late plane swap after frame 0. At the
1,051-unit bound the fit gives 414-420 k, 58-59 % of a frame — about
41 % headroom in the worst frame the game can construct. The stall
term is structural rather than scene-dependent (a unit's 128 bytes are
contiguous, the next pair is prefetched while the current one is
consumed), which is why the per-unit cost is flat across the run. The
68000 on the same run: 3.9 k clk median / 4.9 k max of ROM wait per
frame (0.55 % / 0.69 %), 32,104 instructions per frame. Re-run this
audit after any change to the ROM caches or SDRAM port assignment.

## Utilization: the palette and the duplicated VRAMs (2026-09-10, NMK-10)

NMK16_Raphero was "at the edge": 82 % ALM, 94 % M10K, `SEED` churning
7 → 19 → 23 → 43, one seed at −0.065 ns. The fitter's entity report
(`NMK16_Raphero.fit.rpt`, "Fitter Resource Utilization by Entity", the
parenthesised *own* column) said the weight was not in the video
pipeline, the CPUs or the caches but in `raphero_core` itself: 14,776
ALMs and 23,855 registers of flat logic, more than half the core, next
to 3,264 for the whole video module. Two causes, both in how the
wrapper cores coded their RAMs.

**1. The palette was flip-flops.** `reg [15:0] palette [0:1023]` with
three asynchronous readers (CPU, tile tap, sprite tap) cannot be block
RAM, so Quartus built 16,384 registers and three 1024:1 x 16 read muxes
— the same thing tdragon2_core (12,343 own ALMs) and, partly, gunnail
had. Fix: every read is registered. The CPU port gets a one-cycle
`palette_wait` in DTACKn (the bgvram pattern; gunnail already had it),
and the two video taps are registered reads in the wrapper, with the
`HW_ROMS=1` composite stage in `video_macross2.sv` restructured to two
register stages (the sprite palette address only exists one clock
after `rd_x`, so its word arrives at stage 2; `rd_rgb` is now two
clk_sys behind `rd_x`, still inside the 5-clk_sys pixel period whose
end is where the framework and the `*_hw` testbenches sample it).
`HW_ROMS=0` is untouched. Quartus then keeps one M10K pair per read
port (three copies, 6 M10K) — see `altsyncram:palette[0][15]__12/18/20`
in the RAM summary.

**2. Every dual-read VRAM was two full copies.** `mainram`, `bgvram`
and `txvram` were 16-bit arrays with byte-lane writes and the CPU's
registered read in the same always block. That read is old-data on a
same-address write, and Quartus 17 can only honour that as a
simple-dual-port M10K set (write on A, read on B,
`READ_DURING_WRITE_MODE_MIXED_PORTS = OLD_DATA`) — so the video read
port got a *second full copy* (`altsyncram:bgvram[0][15]__12` and
`__18`, 32K x 8 each lane, in every wrapper's RAM summary): 64 spare
M10K for bgvram, 16 for mainram, 4 for txvram, per core. An isolated
four-variant `quartus_map` test (4096 deep so a failed inference cannot
explode — the first 32K-deep attempt wedged at 4 GB) settled the coding
shape:

| variant | CPU port | result |
|---|---|---|
| v1 (as shipped) | 16-bit array, lane writes, `q <= mem[a]` | 2 copies, DUAL_PORT |
| v2 | 16-bit array, lane writes, new-data read per lane | **65K flip-flops** (no RAM at all) |
| v3 | two 8-bit lane arrays, `if (we_hi) begin hi[a] <= d; q[15:8] <= d; end else q[15:8] <= hi[a];` | **one BIDIR_DUAL_PORT set**, mixed-port RDW still OLD_DATA |
| v4 | lane arrays, read only when not writing | 2 copies, DUAL_PORT |

v3 is now the shape of all three VRAMs in all three cores (the 68000
never consumes the read of a write cycle, so the new-data read on port
A is free; gunnail's MCU-shared port uses the same template with its
grant/`prot_w` mux feeding `we_hi/we_lo` and `wd_hi/wd_lo`). The sim
branches spell the same arrays as `{hi[a], lo[a]}`.

Results (same seeds as before, no retries; the worst setup path in every
build is the framework's `pll_hdmi` scaler clock, `clk_sys` has more
than 1.9 ns):

| core | ALMs | registers | M10K | setup slack |
|---|---|---|---|---|
| NMK16_Raphero | 34,179 (82 %) → 20,451 (palette) → 20,365 (49 %) | 46,135 → 28,694 | 520 (94 %) → 526 → 442 (80 %) | +0.296 → +0.471 → +0.533 ns |
| NMK16_Macross2 | 29,548 (71 %) → 15,699 → 15,793 (38 %) | 39,114 → 21,504 | 517 (93 %) → 523 → 439 (79 %) | +0.135 → +0.468 → +0.320 ns |
| NMK16_Gunnail | 27,023 (64 %) → 21,525 → 21,244 (51 %) | 36,924 → 25,485 | 407 (74 %) → 411 → 375 (68 %) | +0.403 → +0.403 → +0.535 ns |

`raphero_core`'s own logic went from 14,776 to 3,119 ALMs,
`tdragon2_core`'s from 12,343 to 258. What is left in M10K is the
sprite plane (218 blocks in the video module) and the VRAMs themselves.

Verification, each step separately: the three `*_hw` sims were run
from a `git worktree` of the previous commit and from the working tree
with `TB_DUMP_PPM=1 TB_RAM_PER2=5` for 300 M cycles and every frame
compared byte for byte — 422/422 identical for tdragon2, gunnail and
raphero after the palette change and again after the VRAM change,
with identical 68000/Z80/TLCS-90 instruction and sound-write counts
(the palette wait state never moved the timeline: the games only write
the palette). The three reference sims build. On the board all three
new RBFs boot, play (attract audio recorded) and show correct colours
in native screenshots.

## Power Instinct on the NMK16_Macross2 rbf (2026-09-11)

Power Instinct (Atlus 1993, `powerins`) is a Family C board — 68000 +
Z80 with YM2203 and two NMK112-banked OKIs, the same parts as tdragon2
— but on a "midres" video configuration and with its own memory map,
so it was added to the shared `NMK16_Macross2.rbf` as a third runtime-selected
game rather than a fourth RBF: `tdragon2_core.sv` and `video_macross2.sv`
take a `game_powerins` input (from the `.mra` `<switches>` third byte,
bit 1, or hidden `status[28]`), exactly as `game_macross2` already
selected macross2. `rtl/powerins/` (the earlier zero-latency reference
port, with its documented "black after frame ~345" open item) stays as
it was; nothing in the shipped path uses it.

What the mode changes, all read straight from `nmk16.cpp` /
`nmk16_v.cpp` / `nmk16spr.cpp`:

- **Clocks.** 68000 at XTAL(12 MHz): a 3/10 phase accumulator on the
  40 MHz clk_sys (enPhi1 at ticks 4, 7, 10 mod 10, enPhi2 the next
  clock) beside the existing /4 for 10 MHz; Z80 at 6 MHz (3/20
  accumulator) beside the /10. The registered `*_ready` DTACK flags of
  mainram/bgvram/txvram became combinational compares on the registered
  address (raphero's 14 MHz form): the registered flag is stale-high for
  one clk_sys after an address change, which a CPU whose enPhi2 follows
  enPhi1 by one clock can sample.
- **68000 map** (`powerins_map`): 1 MB program ROM (the cache's
  `LAST_PAIR` and the sim array grew), palette 0x120000-0x120FFF (2048
  entries — the wrapper's palette array is 2048 for every game now,
  the others decode only the low 1024), bgvram 0x140000-0x143FFF (8192
  words, no `tilerambank`: the scroll-register side effect is gated
  off), mainram at 0x180000 with no address swap, 0x100016 a plain
  `nopw` (the Z80 is never reset by the 68000: `z80_reset_n` is forced
  released in this mode), no soundlatch2 read.
- **Z80 map** (`powerins_sound_map`): flat 0000-BFFF ROM (no bank
  register, no A000 hole — `sel_z80_nopr`/`sel_z80_bank`/`E001` bank
  writes are gated off), soundlatch read at E000 instead of F000.
- **SDRAM layout.** The regions are laid out contiguously as the `.mra`
  streams them (maincpu 0, audiocpu 0x100000, fgtile 0x120000, bgtile
  0x140000, sprites 0x3C0000 (8 MB), oki1 0xBC0000, oki2 0xDC0000, end
  0xFC0000), which differs from tdragon2's, so the ROM caches'
  `BASE_WORD_OFFSET` parameters became `base_word` input ports
  (`rom_cache_n_byte`, `rom_cache1_byte`, `oki_rom_cache`,
  `tile_prefetch_byte`) and the core muxes the six bases per game.
  `rom_cache_n_byte` lost its per-region prefetch limit (a prefetch
  past a region's end fills a line nobody addresses).
- **V-PROM.** powerins' `21.u71` differs from tdragon2's `10.bpr`, so
  `nmk_irq` holds two 256-entry tables (a 512-line `VTIMING_FILE`,
  `roms/tdragon2_powerins_vtiming.hex`) and a `table_sel` input;
  every other instantiation ties it 0.
- **Video** (`set_screen_midres`, `gfx_powerins`,
  `powerins_get_bg_tile_info`, `get_colour_6bit`,
  `get_flip_extcode_powerins`), all under `game_powerins` in
  `video_macross2.sv`:
  - 320 x 224 visible at bitmap origin (60, 16). The raster is
    unchanged — 448 px at 7 MHz is the same 64 us line as 512 at 8 MHz
    — and `NMK16_Macross2.sv` places the window at hcount 60..379 (32 px in
    from tdragon2's 28..411 on each side, so the sync trims still apply)
    with its own blanking. `VIDEOSHIFT` is 92 in both (60+32 = 28+64),
    so tilemap and sprite x math only changed through `bitmap_x0`.
    The sprite plane keeps its 384 stride; only the visible width and
    the plot clip change.
  - Sprite coordinates are 10-bit (`set_mask(0x3ff, 0x3ff)`) with wrap
    modulus 1024 instead of 0x1ff/512 (nmk16spr.cpp `sx -= xpos_max`);
    `max_sprite_clock` 448*263.
  - 6-bit sprite colour at palette base 0x400, TX at 0x200, BG at 0
    with 32 rows: BG colour = {code[11], code[15:12]}, BG tile =
    code[10:0] | bgbank << 11 (15-bit index, 22-bit ROM byte address).
    The sprite plane entry became {colour[5:0], pix[3:0]} with "pix ==
    15" as the empty state (pen 15 is never plotted), which fits the
    extra colour bit in the same 10-bit M10K width without a valid
    flag; the other games' entries are the old contents minus a
    redundant bit, verified frame-identical below.
  - Sprite code bit 15 comes from attribute word bit 8 and flipx from
    attribute bit 12: units are placed right to left (`s_w - s_tx`)
    while the code walk stays ascending, and each unit's source columns
    are mirrored (`15 - s_px` feeds the ROM byte address and nibble
    select; the destination column is not mirrored) — nmk16spr.cpp's
    `sx += delta*w`, negated `xinc`, and `flipx_global` through
    `gfx->transpen`. 16-bit codes never wrap (`spr_units` 65536).
- **Inputs.** Four buttons per player (P1_P2 bits 4-7): the CONF_STR
  became `J1,Button 1,Button 2,Button 3,Button 4,Start,Coin` and every
  NMK16_Macross2.rbf `.mra` now declares that six-entry `<buttons>` list
  (positional gamepad mapping, see the gamepad Coin note); bit 7 is
  only driven in this mode. Keyboard: Left Shift / W for the fourth
  buttons. SYSTEM bits 0-4 are the same as the other two games.

**Verification (reference path, `sim/rtl/powerins_tc` — tdragon2_core at
HW_ROMS=0 with game_powerins=1 and the powerins ROM images):** every
frame compared byte for byte with MAME snapshots taken at exact frame
numbers (the Lua `frame_done` recipe from NMK-1, frames 1-620, then
621-1760). Frames 57-421 (self-test screen, the 93.10.20 date screen,
the FBI "Winners Don't Use Drugs" screen with its 5-bit-colour BG
tilemap and TX text) are pixel-identical at a fixed offset (sim S =
MAME S-8 through the self test, S-10 afterwards: the boot lands two
frames further on than MAME after the ROM check, the same class of
software-timed offset as NMK-3/NMK-16); the only differing frames are
the screen-switch transitions (229/230/350, a partially drawn frame
either side of a swap). The self test itself reports every check OK,
including PROGRAM ROM (the 1 MB image) and SOUND. The old
`rtl/powerins` "black after frame ~345" symptom does not occur: frame
351 onward is the FBI screen, 69,257 non-black pixels, matching MAME.
A 1.25 G-cycle run (1,757 frames) covers the title intro (the large
character silhouettes — the sprites that exercise the 6-bit colour,
10-bit coordinates and flip), the scrolling story text and the attract
fight: frames 690-1757 are pixel-identical to MAME on 997 of 1,004
frames within a ±6-frame window, with the sequence running at S = M-1
there (the title sequence's own timer starts 9 frames earlier relative
to the boot-phase alignment, NMK-16's class). The seven exceptions are
all switch frames: a story-text page shown one frame longer (847, 990),
a CREDIT text update (1414: 263 px in the bottom-right corner), a
whole-screen step one frame apart with exact matches either side
(1725, 1756) and the two frames of a scene switch (1718/1719) in which
the raster shows the BG VRAM being refilled row by row while MAME,
rendering at VBOUT, shows the finished fill — the mid-frame state a
progressive raster (and the PCB) has and a frame-granular snapshot
cannot.
The four existing hardware sims were re-run on the final RTL against a
worktree of the previous commit (`TB_DUMP_PPM=1 TB_RAM_PER2=5`, 300 M
cycles, every frame compared byte for byte, instruction and sound-write
counts identical), plus the `oki_rom_cache_test` unit test:

| sim | frames identical |
|---|---|
| tdragon2_hw | 422 / 422 |
| macross2_hw | 422 / 422 |
| gunnail_hw | 422 / 422 |
| raphero_hw | 422 / 422 |

**Hardware path (`sim/rtl/powerins_hw`, the tdragon2_hw harness with
game_powerins=1 and the powerins ioctl stream):** 390 of 392 frames
(30-421) identical to MAME at S = M-12 (two more frames of download
time than the reference path), the same two switch frames excepted;
OKI golden-byte audit 727,272 sample latches, 0 wrong on either chip;
68000 18,030,970 instructions against the reference's 18,037,890 (the
ROM-cache wait states).

**Synthesis.** The first build came back at −54.8 ns setup slack on
`clk_sys`: the sprite coordinate wrap had been written as `x %
spr_wrap` with a *runtime* modulus (512 or 1024), which Quartus
faithfully built as a general divider in the pixel path. Replaced by
`& spr_wrap_mask` (both moduli are powers of two, every operand is
non-negative): 15,720 ALMs (38 %), 21,550 registers, 445 M10K (80 %),
setup slack +0.695 ns — the same footprint as before the port within a
few hundred ALMs, since every powerins path is a mux on the existing
logic.

**Board.** `NMK16_Macross2.rbf` with `Power Instinct (USA).mra` boots on the
DE10-Nano: the self test, the FBI screen, the title intro and the
attract fight render correctly at 320 px (native `screenshot`
captures), coin/start from the keyboard path starts a game and the
four buttons act; audio over the first 60 s of the attract correlates
0.988 band-by-band with MAME's `-wavwrite` (`tools/audio_compare.py
--offset-search 30`, +2.2 dB mean level, the same class as tdragon2's
0.987). The previous RBF is kept on the box as
`NMK16_Macross2.rbf.pre_powerins`. NMK-18 (the 8 MHz pixel clock, 12.5 % narrower than the PCB on a CRT)
was closed the same day by the video retimer, next section. NMK-19
(the prototype sets `powerinspu`/`powerinspj`, whose sprites are
`ROM_LOAD16_BYTE` pairs) was closed with generated `.mra` files whose
sprite pairs are `<interleave output="16">` blocks, odd-offset chip on
even stream addresses (`map="01"`, GunNail's maincpu convention) so
the SDRAM image equals the parent's raw word-swapped file order;
both sets boot and play on the board with intact sprites.

## Video output at the board's pixel clock (2026-09-11, NMK-18)

Power Instinct's PCB clocks its 448-pixel line at 7 MHz; the shared
core draws a 512-pixel line at 8 MHz. Both are 64 us, so nothing about
the game's timing was wrong, but the 320 visible pixels came out 40 us
wide instead of 45.7 us — right on HDMI (the scaler fits the picture to
4:3 regardless), 12.5 % too narrow on an analog monitor. There is no
integer 7 MHz enable from 40 MHz, and a fractional one (40/7) would
alternate 125 ns and 150 ns pixels on the analog output.

`rtl/video_retime.sv` decouples the output from the core's clock. The
core's pixels are written, as drawn, into a two-line buffer (1024 x 24,
dual-clock M10K); a new 56 MHz PLL (`rtl/pll_video.v`, 50 x 28/25 —
40, 96 and 56 MHz have no common VCO, so it cannot be an output of
`rtl/pll.v`) reads them back one line later at an exact pixel rate:
56/7 = 8 MHz over 512 pixels for tdragon2/macross2, 56/8 = 7 MHz over
448 for powerins, 3584 clocks = 64 us per line either way. HS/VS/DE
and the H/V Shift trims are regenerated in the board's pixel units
(the 8 MHz mode reproduces the former placement exactly: hsync 440,
width 32, vsync row 264 nominal; the 7 MHz mode keeps the same 3.5 us
front porch and 4 us pulse: hsync 404, width 28). `CLK_VIDEO` is now
the 56 MHz clock and `CE_PIXEL` its 1-of-7 / 1-of-8 enable. Buffer
parity is the line number's LSB on both sides (VTOTAL 278 is even):
line L is written into `buf[L&1]` during write line L and read during
write line L+1. The read side free-runs — both PLLs lock to the same
50 MHz, and one write frame is exactly 996,352 read clocks — and is
placed once by the first synchronised write frame start; later frame
starts are only compared against the expected read position (a 32-
clock window either side of the line-276/277 wrap) and reload it on a
gross error, so the sync outputs never take a per-frame jitter step.
The `NMK16_Macross2.sdc` PLL clock-group pattern was widened to `emu|pll*`
so the new domain gets its own exclusive group (the buffer and the
frame-toggle synchroniser are the only crossings).

Verification: `sim/rtl/video_retime_test` drives the module with a
40 MHz/8 MHz synthetic raster and a 56 MHz read clock (5:7 tick ratio)
and checks, in both modes with and without shift trims, that every DE
pixel equals f(x, y, frame) — 344,064 (8 MHz) / 286,720 (7 MHz) pixels
per run, 0 mismatches — that lines are 512 / 448 ticks between HS
rises, DE is 384 / 320 wide and 224 lines per frame, HS is 32 / 28
wide and VS 3 lines. Two bugs the test caught before hardware: the
buffer was declared 768 deep but indexed as parity x 512 + x, and the
per-frame phase check expected the read side one clock later than the
free-running counters actually sit at the frame edge, which reloaded
them every frame and shortened one line by a pixel.

Build: 15,767 ALMs (38 %), 447 M10K (81 %), 4 of 6 PLLs, setup slack
+0.547 ns (the `pll_hdmi` path as always; the new video clock is not
among the three tightest domains). Board: tdragon2, macross2 and
powerins all lock on the HDMI scaler and render complete, correctly
proportioned pictures (640x480 captures of attract scenes), and the
native `screenshot` command returns 384 x 224 / 320 x 224 images
matching the scenes on screen. The previous RBF is kept on the box as
`NMK16_Macross2.rbf.pre_retime`.

## The nine lowres NMK004 boards on the NMK16_Gunnail rbf (2026-09-11)

Macross, Black Heart, US AAF Mustang, Bio-ship Paladin, Vandyke,
Acrobat Mission, Koutetsu Yousai Strahl, Thunder Dragon (the
unprotected set and the NMK-110 protected one) and Hacha Mecha Fighter
all share GunNail's sound and protection hardware (NMK004, YM2203, two
OKIM6295, a TLCS-90 protection MCU on some) and differ from it in
memory map, 68000 clock, screen geometry and a few video details. They
now run as runtime game modes of `rtl/gunnail/gunnail_core.sv` —
`game_sel`, from the `.mra` `<switches>` third byte (sent ahead of the ROM as `<rom index="2">` since NMK-41) — the same way
Power Instinct joined the NMK16_Macross2 rbf, rather than as nine more RBFs.
Their earlier single-game sims under `rtl/<game>/` (hi-res geometry,
never built for hardware) stay as register references.

### What the game table muxes

Every value is transcribed from nmk16.cpp (machine configs, memory
maps, GFXDECODE tables, ROM_START blocks) and lives in the `g_*`
wires and `case` blocks at the top of the core:

- 68000 clock: 10 MHz (`clk_sys/4`, as gunnail), 8 MHz (`/5`, phases at
  counts 4 and 2: blkheart, mustang, tdragon, tdragon1) or 12 MHz (the
  3/10 accumulator tdragon2_core uses for Power Instinct: strahl).
- Memory map: one `decode()` function keyed on a map id, used for both
  the 68000 and the protection MCU's shared bus. macross_map (macross,
  blkheart, hachamf), mustang_map (DSW1 only, at +4, one 16-bit port),
  bioship_map (bank register at 0x084001, two scroll blocks on the HIGH
  byte), vandyke_map (four scroll words, TX VRAM at 0x09D000, an
  unknown 16 KB RAM at 0x094000), acrobatm_map (I/O and VRAM at
  0x0C0000+), strahl_map (two scroll blocks, two BG VRAMs, palette at
  0x08C000), tdragon_map (main RAM at 0x080000 mirrored over
  0x080000-0x0BFFFF, I/O at 0x0C0000 mirrored at 0x0E0000).
- `mainram_strange_w` (macross/mustang/bioship/vandyke maps): a 68000
  byte write to main RAM stores the byte in both halves — the 68000
  replicates the byte on both bus halves and this board's RAM takes
  both — so UDS/LDS are ignored there.
- Scroll registers in four formats: the byte-sequenced `scroll_w<L>`
  (low byte; bioship on the high byte), vandyke's `x = v0*256 +
  (v1>>8)`, mustang's one selector word. GunNail keeps its per-line
  tables (`raster_scroll` is now a runtime input of the video module).
- NMI level inverted for bioship (`nmk004_bioship_x0016_w`), sprite
  DMA source 0xF000 for strahl (`m_sprdma_base`), OKI regions of
  0xA0000 bytes for strahl (the physical address is 20 bits now — the
  old 19-bit one would have wrapped bank 3).
- V-PROMs: `nmk_irq` selects one of eight 256-byte tables (633ab1c9,
  98ed1c97, e6ead349, mustangs' de156d99) from a 2048-line file;
  strahl has no dumped PROM and uses MAME's fixed scanline table
  (`nmk_irq_hacky`, instantiated alongside and muxed).
- Protection: one `nmk_prot_core` serves the NMK-215 (gunnail,
  macross: 8 KB ROM, 256 B RAM at 0xFEC0) and the NMK-110/113
  (tdragon1, hachamf: 16 KB, 512 B at 0xFDC0) with the TMP91640 sizes
  as a superset; port 7 reads 0x0C for hachamf (NMK-113's codepath
  select), and it is held in reset on the boards without one. The
  firmware is read into its on-chip array from SDRAM after reset (a
  small loader on the port-3 arbiter, 68000 and MCU held in reset for
  the ~2.5 ms it takes) — NOT copied from the download stream as the
  first build did: on the board the game id (the `.mra` switches block,
  ioctl index 254) is not there yet while the ROM streams in, so the
  copy used gunnail's offset and tdragon1/hachamf booted with a slice
  of their BG tiles as firmware — black and silent on the board while
  the hardware sim, whose game id is a build parameter, played. The
  MCU's reads of the 68000 ROM also go through the byte cache with
  address bit 0 inverted now (the SDRAM word holds the low-byte chip in
  its low half; the old wiring returned every byte pair swapped, unused
  by the NMK-215 but real for the NMK-110/113).
- Sprite ROM byte order: the sprite byte cache inverts address bit 0
  because the ROM_LOAD16_WORD_SWAP regions (and the odd-chip-first byte
  pairs) stream in the opposite byte order to MAME's decoder; bioship,
  strahl and acrobatm have PLAIN ROM_LOAD sprite ROMs, already in
  MAME's order, so the inversion swapped every 2-pixel column pair of
  their sprites on hardware — "corrupted sprites, lines through them",
  reported after the first release build. The reference sim reads its
  byte array directly and never showed it, and the two hardware sims
  that were run (bioship's title fade, strahl's story text) had no
  sprites yet. `spr_swap` on the video module now selects the order per
  game (`spr_plain` in the game table); the bioship hardware sim, run on
  to its title (frame 136), matches the reference sim on every drawn
  frame, and the board screenshots of all three games show clean
  sprites again (tdragon/mustang, the word-swapped and byte-pair cases,
  unchanged).
  The GunNail protection trace with the superset sizes is identical to
  the previous build's over 85 frames, so the NMK-215 never touches
  the addresses the larger internal ROM/RAM now hide.
- NMK214 bypass: the descramblers apply SOME bitswap even unconfigured
  (nmk214.sv follows the reference: no initialized guard), so the
  video module got an `nmk214_en` input that routes the plain ROM
  bytes around them on the boards without an NMK-215.
- SDRAM layout per game (`BASE_BYTE_*` case block), contiguous in
  `.mra` part order: maincpu, NMK004 program, NMK004 boot ROM,
  [protection ROM], fgtile, bgtile, [bg2tile], [tilerom], sprites,
  oki1, oki2, each exactly its ROM_START file total.

### Video: the lowres window, runtime layer configuration, a second BG layer

`set_screen_lowres` is 384 x 278 at 6 MHz with 256 visible pixels from
x 92 — the same 64 us line as the 512 x 8 MHz raster the core already
draws, so the raster is unchanged and the window is hcount 92..347
(`lowres` on `video_macross2.sv`: screen_w_vis 256, bitmap_x0 92,
max_sprite_clock 384*263, a 32-column TX tilemap). scrolldx and the
sprite videoshift are both 92, so tilemap x = screen x + scroll and a
sprite at X lands at screen X. Palette bases, BG tile-code masks
(MAME's `code % elements`) and the sprite unit count became runtime
inputs (`cfg_rt`; every earlier instantiation ties it 0 and is
unchanged): gfx_macross for most, gfx_bioship (TX 0x300, VRAM layer
0x100, sprites 0x200, ROM tilemap 0x000) and gfx_strahl (TX 0x000,
bgvram0 0x300, sprites 0x100, bgvram1 0x200).

bioship and strahl draw two BG layers (`screen_update_strahl`): layer A
opaque underneath, layer B with pen 15 transparent above it, then TX
and the sprites (both layers take tilemap priority 1, so the sprites'
pri_mask passes over both). `BG2_LAYER=1` builds a second pipeline in
the video module — its own VRAM port, scroll, code mask, palette base,
tile ROM region and prefetch stream, which shares SDRAM port 1 with
the sprite fetch (real-time stream first; the sprite pass just runs
slower on those two games, whose MAME budget is 25 % smaller anyway).
The core has a second 8192-word VRAM for it: strahl's bgvideoram1,
vandyke's unknown RAM (plain read/write, never drawn), and bioship's
ROM tilemap. That last one is MAME's `bioship_get_bg_tile_info`
reading tile indices from the "tilerom" region at `(bank << 13) |
tile_index` on every tile fetch; the hardware path cannot afford a
second real-time index stream from SDRAM, so the selected 8192-word
page is copied into that VRAM by a small DMA engine at reset and
whenever `bioship_bank_w` changes the page — about 2.5 ms through the
port-3 arbiter, between stages — and layer A draws it from there
(bioship's layer A draws bg2tile and its VRAM layer bgtile; the
video-side VRAM ports are swapped per game in the core).

The output retimer from NMK-18 runs here at 48 MHz (`rtl/pll_video48.v`;
`video_retime` took its geometry as parameters): 8 MHz pixels (/6) for
gunnail's 512-px line, 6 MHz (/8) for the 384-px lowres line, 3072
clk_vid per line either way. The lowres hsync sits at pixels 20..43 of
the 92-px leading blank (an 8 us back porch, as gunnail's 8.5 us — the
21 us lowres blanking cannot hold a pulse 3.5 us after the active end
without crossing the line wrap). The eight retimer unit-test
configurations (both PLL sets, both modes, with and without trims)
pass.

Inputs: every IN1 layout in the set is the same, acrobatm also reads
button 3 ("used by secret code"), so the CONF_STR became "Button 1,
Button 2, Button 3, Start, Coin" and all 21 NMK16_Gunnail `.mra` files carry
that five-entry list (Space / Q on the keyboard). mustang reads its
single 16-bit DSW port with SW1 in the high byte, so its second switch
byte rides in dsw1's high half. Orientation is hidden and rotation
forced off for the horizontal games (blkheart, mustang, bioship,
strahl, hachamf).

### Verification

Reference sims (`sim/rtl/gunnail_mg`, one build per game on the
shared core at HW_ROMS=0) against MAME exact-frame snapshots, 120M
clk_sys (~170 frames) each, compared with a PNG/PPM pixel diff:

| game | frames compared | identical | the rest |
|---|---|---|---|
| gunnail | 85 | 85 | (bit-identical to the previous build) |
| macross | 150-449 | 299 | frame 373, a screen-wipe column one frame early |
| blkheart | 150-449 | 300 | |
| mustang | 150-449 | 300 | |
| bioship | 150-449 | 300 | |
| vandyke | 150-449 | 291 | 381-389, a scene change (MAME's frame numbering slips by one across it) |
| acrobatm | 150-449 | 299 | frame 249, a scene change |
| strahl | 150-449 | 289 | 316-322, 396-398, 429: scene changes (sprite-DMA frame skew) |
| tdragon | 150-449 | 300 | |
| tdragon1 | 150-449 | 300 | |
| hachamf | 150-449 | 300 | (its title wipe's last TX column, written at VBOUT time, shows one frame later than MAME's whole-frame render — frames 133-149 of the short run) |

The comparison starts at frame 150 because each game boots black for
20-70 frames while MAME shows its uninitialised RAM, and the reference
sim reads the `.mra` DIP defaults (`SIM_DSW`; every switch off gave
macross the Japanese logo and acrobatm a different DIP-menu page).

The pre-boot frames differ because MAME's initial RAM contents are not
ours; from the first frame the game draws itself, every frame is
identical except the single transition frames noted. GunNail on the
refactored core is bit-identical to the previous build (video,
protection-MCU, 68000 and NMK004 traces over 85 frames). Hardware-path
sims (`sim/rtl/gunnail_mg_hw`, real SDRAM model, the `.mra` byte
stream) of bioship and strahl exercise the tilemap DMA, the second
VRAM and the shared sprite port: strahl's 82 drawn frames are identical
to the reference sim's, bioship's first drawn frames land in the run's
last two (the download costs 35 frames) and the ROM/OKI golden audits
are clean (0 wrong words/bytes, 0 unserved samples). tdragon1's
hardware-path protection-bus trace (966 accesses in 60M cycles) is
identical to the reference sim's, before and after the firmware
loader.

Build: 23,186 ALMs (55 %), 52 % of the block memory, 4 PLLs, worst
setup slack +1.95 ns on clk_sys and +3.1 ns on the 96 MHz SDRAM clock
(the framework's HDMI PLL at +0.59 ns is the reported worst). Board:
all eleven parent sets (gunnail, macross, blkheart, mustang, bioship,
vandyke, acrobatm, strahl, tdragon, tdragon1, hachamf) and the seven
clones tested (gunnailp, hachamfp, mustangs, blkheartj, sbsgomo,
vandykejal, strahlj) boot through the `.mra` loader, draw their title
and attract sequences in native screenshots and play sound — the two
protected games only after the firmware-loader fix above (`$SP/
mg_hwtest.sh`: 9 screenshots and 60 s of audio per set). strahl and
its Japanese sets open on a long silent story-text screen: the parent's
first sound comes at 35 s in MAME and 44 s on the board (the loader's
~9 s), strahlj's at 60 s in MAME, just past the 70 s board capture.

## Bombjack Twin, Task Force Harrier, the Vandyke and Hacha Mecha bootlegs on the NMK16_Gunnail rbf (2026-09-12)

Thirteen more sets joined the NMK16_Gunnail rbf's game table, in three groups
that each brought a new piece of hardware to the shared core.

### Bombjack Twin family (bjtwin, bjtwina, bjtwinp, bjtwinpa, sabotenb, sabotenba, cactus, nouryoku, nouryokup)

No sound CPU: the 68000 drives the two OKIM6295 directly (byte
registers at 0x084001/0x084011) and an NMK112 banks their 1 MB sample
ROMs (0x084020-2F). The core's `nmk112` instance (the NMK16_Macross2 rbf's)
sits in front of both OKI caches on these ids, the OKI write strobes
and data are muxed from the 68000, and the NMK004 is held in reset.

The video is one 8x8, 64x32 tilemap (VIDEO_START bjtwin) — exactly the
shared module's "TX" layer geometry, so `tx_bg_mode` turns that layer
opaque, y-scrolls it (`bjtwin_scroll_w`: -data) and puts the sprites
over it; tile code bit 11 selects a second 8x8 ROM (`bjtwin_get_bg_
tile_info`: the "bgtile" region, index | bgbank << 11), which the SDRAM
layout places directly after the fgtile ROM so the one prefetch stream
reaches it through a byte offset (`tx_bank_off`). The NMK214 byte
descrambler is switched onto that stream for bank-1 tiles on the
NMK-215 sets. Sprites are single-buffered here (`screen_update_bjtwin`
draws `m_spriteram_old`, one DMA behind instead of two): `spr_lag1`
swaps a finished plane in at the next visible-area start instead of
the next DMA trigger.

cactus is a bootleg of sabotenb whose ROM data is byte-for-byte
sabotenb's (checked: bgtile identical, sprites identical in MAME's
byte order) but which has no MCU; MAME's `init_nmk` table decode is
the NMK214 scheme with the configs the NMK-215 sends sabotenb — 0x02
for the sprites and 0x0E for the tiles, read off the sabotenb
reference sim's config strobe — so the core writes those two bytes to
the descramblers after reset (`CACTUS_CFG_*`). cactus and vandykeb use
the fixed-scanline interrupt table (no PROM on the bootlegs).

### Family G: Task Force Harrier (tharrier, tharrieru) and the Vandyke bootleg (vandykeb)

Task Force Harrier's sound board is a Z80 at 4.9152 MHz (T80, a
fractional clock enable) with the YM2203 on I/O ports 0/1, the two
OKIs at 0xF400/0xF500 and their bank registers at 0xF600/0xF700
(`tharrier_okibank_w`: entries 0-3, a write of 3 ignored), sound
latches at 0xF000, program ROM through its own byte cache in the SDRAM
slot the NMK004 program uses elsewhere. The YM write path is muxed
between the NMK004 and the Z80, the OKI write path between the NMK004,
the 68000 (bjtwin) and the Z80. The 68000 side (`tharrier_map`) reads
IN0 active HIGH, the coin/start port through the undumped MCU, and the
joysticks at 0x080202 — the three ports are rebuilt from the family's
standard active-low inputs — and the MCU simulation returns MAME's
15-byte sequence on upper-byte reads of 0x080002, except for the two
reads at program counters 0x8A4/0x8C8 (MAME keys on 0x8AA/0x8CE, the
PC after the instruction) which return main RAM word 0x9064 ORed with
0x20/0x60 without advancing the sequence; the core tracks the last
instruction-fetch address for that. The BG X scroll comes from main
RAM word 0x9F00 (`screen_update_tharrier`), snooped from the 68000's
writes. Sprites use `get_sprite_flip` (attribute bits 8/9), so the
sprite pass gained a generic flipx/flipy (`spr_flip_en`; units are
placed bottom-up / right-to-left and the source rows/columns mirrored,
the code walk unchanged, as nmk16spr.cpp does). One boot trap: IN0 bit
15 is an `IPT_CUSTOM` with no handler — active low, so it reads 1 —
and the boot code at 0x88E spins until it does.

vandykeb is vandyke's hardware with the PIC's four scroll words at
0x080010/12/1A/1C (`vandykeb_scroll_w`), no NMK004 (0x08000E reads 0,
its lone OKI is never written — MAME marks it no-sound), and the
fixed-scanline interrupts. Its one input trap: IN0 bit 6 is
`IP_ACTIVE_HIGH` ("tested on boot" in MAME's port definition), and
it must read 0 idle. The bootleg's sound-command routine (program
offset 0x664: `btst #6,$80001` / `bne` back, then `move.b D0,$8001F`)
spins until the bit clears before writing the command to the PIC's
latch — the PIC's busy flag. With the family's usual all-ones idle
word the first sound command never completes: the first board build
sat forever on a green-striped 256x224 screen 4 s after load, right
where the boot sequence (ROM 1/2 CHECK, WRAM 1/2 CHECK, a tile page,
a grid — all normal, MAME walks the same screens before its title at
frame ~630) issues its first sound command. The IN0 read masks bit 6
for this game only. Lesson from the diagnosis: a MAME Lua
`install_read_tap` on an I/O port never fired (0 calls), so "MAME
behaves the same with the bit forced" was no evidence — the 68000
disassembly around the port reference was.

tharrierb (the Lettering bootleg) is NOT included: MAME emulates its
dumped M68705R3 program and this project has no 6805 core.

### hachamfb

hachamf's board with the unprotected bootleg program ROMs: the hachamf
game id without the MCU, the same SDRAM layout as hachamfp.

### Verification

Reference sims against MAME exact-frame snapshots (`sim/rtl/gunnail_mg`):

| game | frames compared | identical | the rest |
|---|---|---|---|
| hachamfb | 20-168, 150-449 | 149 + 286 | 167-183: the title wipe's last TX column (as hachamf) |
| bjtwin | 20-168, 150-449 | 149 + 297 | 258-261: a scene change (three frames, up to 2k px) |
| bjtwinp | 20-168, 150-449 | 149 + 297 | same three frames |
| sabotenb | 20-168, 150-449 | 149 + 280 | 224-246 (demo start) and 2-frame pairs every 20-60 frames, 100-2100 px: the single-buffered sprite swap slipping a frame when the pass runs past the visible-area start |
| cactus | 20-168, 150-449 | 149 + 284 | the same pairs as sabotenb (same program) |
| nouryoku | 20-168, 150-449 | 149 + 299 | 186: a scene change |
| nouryokup | 20-168, 150-449 | 149 + 299 | 186 |
| tharrier | 20-168, 150-449 | 149 + 300 | |
| vandykeb | 20-168, 150-449 | 149 + 291 | 380-388: a scene change (as vandyke's 381-389) |

Hardware-path sims: bjtwin (NMK-215 firmware loader, NMK112 OKIs, the
8x8 layer's two ROMs) 120 of 122 drawn frames identical to the
reference sim, ROM and OKI golden audits clean (0 wrong bytes); sabotenb 119 of 120 drawn frames
identical to the reference, OKI audits clean. tharrier's Z80 sound:
the reference sim's first 12 s of audio against MAME's
(`tools/audio_compare.py`) correlate 0.94-0.96 in every band below
7 kHz (0.925 mean over all bands, level within 2.4 dB), i.e. the Z80,
YM2203 and banked OKIs play the same music.

Build (build 6, with the vandykeb IN0 fix): 25,486 ALMs (61 %, the
Z80 and NMK112 add ~2.2k), 52 % of the block memory, worst setup slack
+1.8 ns on clk_sys and +2.8 ns on the SDRAM clock. Board (2026-09-11, `$SP/mg_hwtest.sh`: nine native
screenshots and 60 s of audio per set): hachamfb, bjtwin, bjtwinp,
bjtwinpa, sabotenb, cactus, nouryoku, nouryokup, tharrier, tharrieru
and vandykeb all boot through their `.mra`, draw their title/attract
scenes and (except the sound-less vandykeb) play sound; gunnail and
vandyke re-checked on the same build. Two board-only lessons: the
Bombjack Twin attract is a "how to play" demonstration on a black
playfield with quiet sound, not a hang (MAME's own frames 600-4800
show the same scene), and `.mra` file names must not carry MAME's
"prototype?" — the SD card's filesystem rejects `?`, the two files
silently never copied and the harness recorded the previous core's
audio. bjtwina and sabotenba (ROM-only clones) were not loaded.

## Five bootleg / clone sets on the two shared rbfs (2026-09-12)

The last five sets that need no new hardware family: one on the NMK16_Gunnail
rbf, four on the NMK16_Macross2 rbf. Each is a small delta on its parent's
runtime mode; every delta below is transcribed from nmk16.cpp.

### mustangb3 (NMK16_Gunnail rbf, game id 22)

The Lettering bootleg of US AAF Mustang: mustang's map, scroll register
and video (`g_mustang` covers all three mustang ids), an 8 MHz 68000
("verified on PCB"), the fixed-scanline interrupts, and Task Force
Harrier's Z80 + YM2203 sound board instead of the NMK004
(`mustangb3_sound_map` = `tharrier_sound_map` with the OKI bank writes
at 0xF600/0xF700 unmapped: 0x20000 unbanked sample ROMs, the Z80 at
14.31818/4 = 3.58 MHz). The core's Z80 board is now selected by
`g_z80snd = g_tharrier | g_mustangb3`; the tharrier-only pieces (MCU
simulation, its input quirks, the F600/F700 banks) stay on `g_tharrier`.
The program ROM goes in the NMK004-program slot as for tharrier; the GFX
ROMs are not dumped on this board and the .mra takes mustang's (MAME
uses them as BAD_DUMP).

Its one protection-ish quirk is MAME's `lr16` lambda at 0x080006:
"return 0x9000 if pc()==0x416, 0x548D if pc()==0x64E, else 0". The
disassembly makes the hack legible: `move.w $80006,D0` at 0x410 loops
(`cmp.w $640.w,D0 / beq / bra $410`) until the word equals ROM $640 =
0x9000, and the same at 0x648 against ROM $3E7C = 0x548D; a third loop
at 0x666 wants 0. MAME's `pc()` in a read handler is the address after
the six-byte instruction, so the core keys on its last instruction-
fetch address being inside [0x410,0x416) / [0x648,0x64E) (the same
`last_fetch_pc` register tharrier's MCU windows use).

### tdragon3h (NMK16_Macross2 rbf, switches byte 04)

Conny's Thunder Dragon 3 is tdragon2 (the 1st Oct. 1993 program, per
MAME) on a 12 MHz 68000 with DSW2 and the Z80's reply latch swapped
(0x10000E / 0x10000B), no YM2203 and only one OKI (the chip on port
0x80 is not fitted). MAME runs it with no sound at all ("needs
emulation of the mechanism used to simulate the missing YM2203's
IRQs"); the sound program is byte-identical to tdragon2's, and the PCB
"can make use of" a YM2203 fitted in its empty socket, so this core
keeps the YM2203 and plays tdragon2's full soundtrack — the one place
it deliberately does more than MAME. The absent chip's writes are
dropped and its output muted; its data (MAME's "oki2") sits in the
oki1 SDRAM slot, so the .mra needs no 2 MB filler. The GFX ROMs are
tdragon2's data split into more files: a ROM_LOAD16_BYTE sprite pair
followed by a WORD_SWAP file, two BG files, two OKI files.

### powerinsa, powerinsb, powerinsc (NMK16_Macross2 rbf, switches bytes 1A / 0A / 2A)

**powerinsc does not ship (2026-09-14).** It boots and runs, but its sprite
ROM format is undeciphered, so its sprites draw wrong here exactly as they do
in MAME. Its `.mra` is still generated — the layout is worth keeping
maintained, and it is the starting point if the format is ever worked out —
but into the gitignored `.non-working/` instead of `releases/`, so it cannot
be shipped or deployed by accident. See `tools/gen_family_c_mra.py`'s
`NON_WORKING` set. The rest of this section is the bring-up record for all
three bootlegs and is unchanged.

The three Power Instinct bootlegs share `game_pi_bootleg`: no interrupt
PROM — `screen_vblank_powerins_bootleg` raises IRQ4 (HOLD_LINE, i.e.
pending until acknowledged) and performs the two-stage sprite buffer
copy at vblank, which the core does at raster line 240 (the first line
after the 224 visible ones). MAME's bootleg raster is 456x262 from a
verified 14.31818 MHz crystal, 59.92 Hz. Until 2026-12-03 the bootlegs ran
the parent's 278-line, 56.2 Hz frame here; they now run 262 lines of the
same 64 us line (`tdragon2_core` `vtotal`, carried to `video_retime` and
`crt_chain`), 59.64 Hz, 0.5% under MAME. powerinsa in `sim/rtl/fc_mg`
against MAME's frames: 488 of 492 frames occur exactly in MAME, every
scene starts within 0-2 frames of MAME's over 490 frames (the 0.5%), where
56.2 Hz would have drifted ~30. Not yet measured on a bootleg board.

- **powerinsa** (`game_pi_nosnd`): no Z80. The 68000 drives one
  OKIM6295 at 0x10003F (990 kHz, pin 7 low) with a bank byte at
  0x100031 (`powerinsa_okibank_w`: 0x30000-0x3FFFF of the chip's space
  is page n of the 0x80000 ROM from +0x30000). The Z80 is held in reset,
  the NMK112 bypassed; a 99/4000 accumulator makes the 990 kHz cen.
- **powerinsb**: the prototype boards' ROM data (identical CRCs) with a
  bootleg program and a Z80 without the YM2203:
  `powerins_bootleg_audio_io_map` reads 1 on port 0 (the "YM status"),
  drops the YM writes, and `set_periodic_int(irq0_line_hold, 120 Hz)`
  replaces the chip's IRQ — a 333333-cycle counter sets the Z80's INT,
  cleared by its acknowledge cycle. The FM contribution is muted.
- **powerinsc** (`game_pi_gfxlsb`, on top of powerinsb's board):
  `gfx_powerinsc` decodes every tile with the `*_packed_lsb` layouts, so
  video_macross2.sv gained `tile_lsb` (the nibble select inverted on the
  BG, TX and sprite paths), and the 8x8 layer's tiles are at +0x280000
  of the BG region (three ROM_LOAD16_BYTE pairs, 0x300000). Checked on
  the dumps: the pair-interleaved, nibble-swapped BG region IS
  powerinsb's BG data, and its +0x280000 slice IS the parent's 8x8 ROM,
  so tiles are right. The sprite ROMs are something else: MAME marks
  the set not working ("different sprites' format not implemented"),
  and a search of its sprite data for powerinsb's tiles under the
  plausible re-encodings (nibble swap, byte swap, 1bpp/2bpp planar,
  row and 8x8-block orders) found nothing, so this core loads them as
  MAME does and draws the same wrong sprites. Its SDRAM layout puts the
  3 MB BG region last (sprites 0x120000, oki1 0x920000, oki2 0xB20000,
  bgtile 0xD20000) so that only the region's blank final 0x60000
  spills past 16 MB; the 23-bit region bases stay as they are.

  **Addendum (2026-09-13):** a second pass, using the actual dumps
  (`mame_roms/{powerins,powerinsb,powerinsc}.zip`) rather than reading
  the driver, re-ran the search with the parent's sprite region
  reconstructed via its own `ROM_LOAD16_WORD_SWAP` and cross-checked
  against powerinsb's — a 100.0% byte-for-byte match, confirming
  powerinsb's sprites really are the parent's mask-ROM data on two
  byte-wide EPROMs and validating the comparison method. powerinsc's
  sprite ROMs, assembled exactly as `ROM_START(powerinsc)` currently
  loads them, matched at 5.6% (chance level for graphics data — mostly
  shared fill bytes). Beyond the nibble/byte/row/8x8-block re-encodings
  the original search already ruled out, this pass additionally ruled
  out:
  - **Odd/even chip role swap** (which physical chip supplies the even
    vs odd stream byte): no improvement over the 5.6% baseline.
  - **Global bit inversion** (`~byte`, since powerinsc's ROMs are ~46%
    0x00-filled where the parent's equivalent is ~47% 0xFF-filled —
    consistent with a different blank-EPROM convention, not a real
    signal): rose to 22.3%, still far from a match.
  - **Exhaustive re-pairing**: all 120 possible pairings of the 16
    sprite-ROM chips, × role × nibble-swap × inversion (7,680 combos),
    each compared against all 8 of the parent's 1 MB blocks — zero
    combos exceeded 40%.
  - **Tile-level, order-independent check** (CRC32 per 128-byte 16x16
    tile, so any pairing/ordering mistake can't hide a real match):
    0.01-0.03% overlap in every variant above, against the ~100% a
    correct decode gives (as powerinsb confirms) — the *tiles
    themselves* aren't present under any of these transforms, not just
    misplaced.
  - **Address-line permutation**: swapping each adjacent pair of the 19
    address bits (18 positions) on the strongest candidate chips, and
    reversing the full 19-bit address, against their best-correlated
    reference chips — no improvement beyond the ~27% noise floor the
    global-inversion test already showed.

  So this isn't a fixed bit-level transform (nibble order, byte order,
  chip pairing/role, address-bit swap, or polarity) at all — the
  earlier search's conclusion stands, now on firmer ground. Two
  explanations remain, neither confirmable from static ROM comparison
  alone: a dynamic/non-linear address descrambler (a PAL/GAL on the
  bootleg board, the same class of problem as this project's own
  NMK214/Afega scramblers — would need hardware bus tracing, not ROM
  diffing, to solve), or the bootlegger independently re-ripped/
  re-encoded the artwork through different tooling rather than
  bit-copying the mask ROM (plausible given powerinsc's bgtile region
  is a different size than the parent's — 0x300000 vs 0x280000 — even
  though that region *did* decode correctly, so a size difference alone
  doesn't rule out a working transform, but it does show the dumps
  aren't simple layout-identical copies). Matches MAME's own upstream
  status: `powerinsc` has shipped `MACHINE_NOT_WORKING` with
  `// different sprites' format not implemented` for years, unsolved
  there either.

.mra conventions the three needed: program and sprite byte pairs put
the ODD chip on even stream addresses (`map="01"`), plain tile pairs
the EVEN chip; split clone zips omit files identical to the parent's,
so those parts carry the parent's file name (the .mra searches
`<set>.zip|<parent>.zip`).

### Verification

Reference sims (`sim/rtl/gunnail_mg` for mustangb3, the new
`sim/rtl/fc_mg` — `make GAME=<set> roms run`, TB_GAME_BYTE = the
switches byte — for the NMK16_Macross2 sets) against MAME exact-frame
snapshots, `$SP/mg_cmp.py`:

| set | frames compared | identical | the rest |
|---|---|---|---|
| mustangb3 | 20-168, 150-449 | 149 + 300 | (the first build spun at 0x410: the PC windows must include the prefetched next opcode word) |
| tdragon3h | 20-168, 150-449 | 142 + 300 | 21-27: MAME's pre-init garbage frames, the sim is black |
| powerinsa | 20-168, 150-449 | 149 + 276 | 353-356 (a screen change) and a 4-frame re-sync after it: MAME's bootleg raster is 59.9 Hz, this core's 56 Hz, so a wait timed by the OKI's sample playback lasts 8 frames less here |
| powerinsb | 20-168, 150-449 | 149 + 276 | the same four frames, 357-360 |
| powerinsc | 20-168, 150-449 | 148 + 299 | 23 (93 px) and 290 (866 px): single frames at screen changes; the intro text and title tiles match MAME, and the sprites match MAME's own wrong decode |

Hardware-path sim (`sim/rtl/gunnail_mg_hw`, the .mra's own ioctl
stream): mustangb3 132 of 132 drawn frames identical to the reference
sim, ROM golden-word audit 4,146,847 words / 0 wrong, OKI golden-byte
audit 0 wrong on both chips.

Builds: NMK16_Gunnail build 8, 25,352 ALMs (60 %), +1.7 ns on clk_sys;
NMK16_Macross2, 15,963 ALMs (38 %), +2.3 ns on clk_sys.

Board (2026-09-12, `$SP/mg_hwtest.sh`, nine native screenshots and 60 s
of audio per set): mustangb3 (NMK16_Gunnail build 8; mustang and tharrier
re-checked on the same build), tdragon3h, powerinsa, powerinsb and
powerinsc (the NMK16_Macross2 build) all load through their .mra, draw their
attract sequences and play sound — tdragon3h with tdragon2's FM music,
powerinsa through its 68000-driven OKI. powerinsc shows its intro text,
title and stages with the fighters missing, as expected from its
undeciphered sprite ROMs. One harness lesson: MiSTer takes ~15 s to
bring a new core up, so anything that reads /tmp/CORENAME or takes a
screenshot earlier sees the previous set.

## The Afega boards (2026-09-13, Family H) — now their own NMK16_Afega rbf

All 27 Afega-hardware sets (`afega_state` in nmk16.cpp: Stagger I / Red
Hawk, Guardian Storm / Hong Hu Zhanji II, Bubble 2000 / Hot Bubble,
Pop's Pop's, Mang-Chi, Spectrum 2000, Fire Hawk) run as game ids 23-43
of `gunnail_core.sv`, one id per distinct configuration; sets that differ
only in ROM contents share one (stagger1 with redhawke/k/c, grdnstrmk
with grdnstrmv, bubl2000 with bubl2000a/hotbubl). Six-bit game ids now:
the `.mra` third switches byte, `NMK16_Gunnail.sv`'s `game_sel`, the hw-sim
top's `GAME_SEL`.

### What the mode muxes

- **68000 at 12 MHz on `afega_map`** (`M_AFEGA`): IN0/IN1, one 16-bit
  DSW port at +4 (the mustang shape: SW2 in the low byte), the
  `afega_unknown_r` word at 0x080012 (0x0100), the sound latch at
  0x08001F, four scroll words at 0x08C000 mirrored at 0x084000, a
  768-entry palette at 0x088000, BG VRAM at 0x090000, TX VRAM at
  0x09C000, and 64 KB of `mainram_strange` RAM reached at both 0x0C0000
  and 0x0F0000. The map has `global_mask(0xfffff)`: the 68000's upper
  address lines are not decoded and the whole map repeats every 1 MB —
  stagger1's initial stack pointer is 0x3C8000, the 0x0C0000 mirror. The
  first build compared 24-bit addresses and every set whose program uses
  a mirror booted to a black screen while the three Red Hawk sets that
  don't were already pixel-exact; the decode masks the address first
  now. `firehawk_map` (`M_FIREHAWK`) is the same map at +0x200000 with a
  1 MB program, main RAM at 0x3C0000/0x3F0000 and a 4 MB mask. Fixed-
  scanline interrupts (`irq_hacky`).
- **Program ROM address scrambling** (`decryptcode`): MAME un-permutes
  address bits 17..13 of the image once at init; the core permutes the
  68000's address per fetch instead (`afega_decrypt`, ten tables: redhawk,
  redhawki, redhawksa, redhawkg, grdnstrm/popspops, grdnstrmg/j,
  grdnstrmau, redfoxwp2a, bubl2000/mangchi/hotbubl, spec2k) so the .mra
  streams the raw files. The ROM cache and its sim array grew to 1 MB
  for firehawk.
- **Video**: lowres, gfx_macross bases (BG 0, sprites 0x100, TX 0x200),
  `get_sprite_flip` (attribute bits 8/9), the sprite table at main RAM
  +0x8000. Four `screen_update` variants select how the scroll words
  feed the layers (`afega_vid`): afega/bubl2000 (BG x = scroll0[1] -
  0x100, y = scroll0[0]; TX x/y = scroll1[1]/[0] — the TX layer gained
  its own x scroll for this), redhawki (BG from scroll1's low bytes, no
  TX), redhawkb (BG y + 0x100) and firehawk/grdnstrm-horizontal (BG y =
  scroll1[1] + 0x100). From grdnstrm on the BG is `tilelayout_8bpp`: the
  ROM region's two halves each hold a col_2x2 4bpp tile, low nibble from
  the first half, high from the second, one 256-colour bank, the whole
  VRAM word as the tile code. video_macross2.sv's layer B (bioship's and
  strahl's second BG) supplies the high nibble: pointed at the region's
  second half, sharing layer A's VRAM read and scroll, its nibble
  concatenated into layer A's palette index (`bg_8bpp`) instead of
  drawn as a layer. Sets with no 8x8 ROM (region ERASEFF) get `tx_off`,
  popspops (no sprite ROM) `spr_off`; redhawkb's packed_lsb tiles and
  sprites reuse powerinsc's `tile_lsb`, its active-high inputs are
  inverted in the read mux. MAME's ORIENTATION_FLIP_Y sets (grdnstrm,
  grdnstrmau, firehawk, spec2kh) draw upside down for their monitors:
  NMK16_Gunnail.sv reads the picture out bottom-up (`game_flip_y` mirrors
  rd_y) so they display upright, as MAME does.
- **Sound**: the tharrier Z80 board block now has three memory maps.
  `afega_sound_map`: ROM 0-0xEFFF, RAM 0xF000-0xF7FF, the latch at
  0xF800, a **YM2151** at 0xF808/9 (jotego's jt51, vendored — deps.lock,
  files_nmk16_gunnail.qip; 4 MHz cen, cen_p1 = cen/2, a one-clock write
  strobe since the chip samples wr_n every clock) and one OKIM6295 at
  0xF80A (4 MHz/4 = 1 MHz, pin 7 HIGH: every fourth 4 MHz pulse, `ss`
  set). The Z80's INT is the latch's data-pending flag OR the YM's IRQ
  (INPUT_MERGER_ANY_HIGH); the flag sets on the 68000's write and clears
  on the Z80's read. `firehawk_sound_map` (firehawk, spec2k, spec2kh):
  RAM 0xF000-0xFFFF with the latch at 0xFFF0, the oki2 bank byte at
  0xFFF2 (0xFE/0xFF = bank 0/1 of an 0x80000 ROM), the two OKIs at
  0xFFF8/0xFFFA, no YM. Mix: YM (l+r)/2 x 1/8 (MAME 0.15), OKI x 2.75
  (MAME 0.70 of the 16-bit scale).
- **SDRAM layouts**: maincpu, Z80 (the NMK004 slot), [fgtile], bgtile,
  [sprites], oki1, [oki2], eleven per-id cases; a missing 8x8 or sprite
  region simply points its (unused) base at the next region.

### .mra generation

`tools/gen_gunnail_mra.py` carries the 27 sets with DIP tables per
INPUT_PORTS_START (stagger1, redhawkb — everything inverted, defaults
00 — grdnstrm/grdnstrk, popspops, bubl2000/bubl2000a, mangchi, firehawk,
spec2k). Two conventions: program and sprite byte pairs put the ODD chip
on even stream addresses (`map="01"`, the core's `^1` sprite fetch and
word rebuild), 8bpp BG regions are plain files in MAME region order
(hotbubl's ROM_START lists them out of order). Split clone zips omit
the files identical to the parent's, so the generator substitutes the
parent's file name for such a part (looked up by CRC — `resolve_name`);
`--simroms <set> <dir>` writes the reference sim's hex files from the
same tables (maincpu words in region order, bg2tile = the second half
of an 8bpp region).

### Verification

Reference sims (`sim/rtl/gunnail_mg`, `run_afega_one.sh <set>`) against
MAME exact-frame snapshots (`-norotate`: the FLIP_Y sets' frames are
upside down in both), `$SP/mg_cmp.py`, frames 20-168 and 150-449:

| configuration | identical | the rest |
|---|---|---|
| stagger1 (23) | 149 + 300 | |
| redhawk (24) | 149 + 300 | |
| redhawki (25) | 149 + 300 | |
| redhawkb (29) | 149 + 300 | |
| grdnstrm (30) | 146 + 300 | 34-37: three frames at a screen change |
| grdnstrmk (31) | 149 + 300 | |
| popspops (37) | 149 + 300 | |
| mangchi (38) | 148 + 300 | 20 |
| bubl2000 (39) | 149 + 300 | |
| firehawk (40) | 148 + 299 | 156 (2 %) |
| spec2k (41) | 148 + 298 | 26, 176, 185 (under 1.5 %) |

Three bugs found on the way, each of which black-screened or garbled
whole groups of sets: the 24-bit address decode against the map's 1 MB
global mask (stagger1's stack pointer 0x3C8000 went nowhere while the
Red Hawk sets, whose programs never use a mirror, were already exact);
the 8bpp nibble order (a Python reconstruction of MAME's frame from
MAME's own VRAM, palette and the ROM files — `$SP/vram_dump.lua` — is
what settled it: with the first half as the LOW nibble it reproduced
the garbled sim frame, with it as the HIGH nibble 51,200 of 57,344
pixels of MAME's frame, the rest sprites); and, in the HW_ROMS=0 sim
path only, layer B's tile ROM index truncated to strahl's 512 KB
(`bg2tile_rom[addr[18:0]]`), which only showed on tiles past 512 KB —
grdnstrm's and mangchi's attract tiles sit below it, so those matched
while popspops/bubl2000/spec2k/firehawk drew posterized photos.
bubl2000's tile codes run past its 12288-tile halves (0xF538): MAME
wraps modulo the element count, hence `bg_code_mod12k`.

Hardware-path sims (`sim/rtl/gunnail_mg_hw`, the .mra's own stream):
stagger1 158 of 160 drawn frames identical to the reference, firehawk
ROM audit 10,997,661 words / 0 wrong, OKI audits clean.

Board (NMK16_Gunnail build 12: 26,862 ALMs / 64 %, +1.6 ns on clk_sys —
build 9 without the address mask was the first to fit the YM2151 and
the second BG pipeline together): the eleven configurations above load
through their .mra, draw their attract sequences with the 8bpp
backgrounds right and play sound; audio against MAME captures
(`tools/audio_compare.py`, 60 s): stagger1 0.992 mean band correlation
(+1.1 dB), grdnstrmk 0.980 (+1.2 dB). The horizontal FLIP_Y sets show
upright. Pop's Pop's needed the board script to double-quote the .mra
name (apostrophe). The sixteen ROM-only clones of those configurations
(redhawks/sa/g/e/k/c, grdnstrmv/j/g/au, redfoxwp2/a, bubl2000a,
hotbubl/a, spec2kh) were not loaded on the board.

## Family E on the NMK16_Gunnail rbf (2026-09-14): the Raiden-sound bootlegs, gunnailb, tomagic

Nine more sets as game ids 44-51 of `gunnail_core.sv`: mustangb and
mustangb2 (44), acrobatmbl (45), hachamfb2 (46), tdragonb (47),
tdragonb3 (48), strahljbl (49), gunnailb (50) and Tom Tom Magic
(tomagic, 51). Seven of them are the parents' boards (mustang, acrobatm,
hachamf, tdragon, strahl) with the Seibu Sound System replacing the
NMK004; gunnailb and tomagic have a macross2-style banked Z80. The
standalone Tier 5 cores under `rtl/mustangb`, `rtl/tdragonb`,
`rtl/acrobatmbl`, `rtl/strahljbl` and `rtl/gunnailb` were the reference
for the port and stay as register references; `rtl/seibu/seibu_sound.sv`
(the Seibu glue, ported from seibusound.cpp) is now instantiated by the
shared core, and jotego's jtopl (YM3812) joins the vendored list
(`files_nmk16_gunnail.qip` SEARCH_PATH + jtopl2.v).

### What the mode muxes

- **68000**: the parent's map and video through the existing `g_mustang`
  / `g_acrobatm` / `g_hachamf` / `g_tdragon` / `g_strahl` / `g_gunnail`
  groupings (each now includes its bootleg), fixed-scanline interrupts
  (`irq_hacky`, no V-PROM on any of these boards), clocks per machine
  config (8 MHz mustangb/acrobatmbl/hachamfb2, 10 MHz tdragonb, 12 MHz
  strahljbl/tomagic, gunnail's 10 MHz for gunnailb). The NMK004
  write at +0x1F of the I/O block is the Seibu board's `main_mustb_w`
  word write (+0x1E/0x1F, each byte lane as its strobe says) and, for
  gunnailb/tomagic, the plain sound latch; +0x0F reads soundlatch2 on
  gunnailb. gunnailb's OKI sits on the 68000 bus at 0x194001 (write
  only), tomagic's at 0x094001/3 (`M_GUNNAILB`/`M_TOMAGIC` = gunnail_map
  plus that select, the bjtwin 68000-bus OKI path reused).
- **Protection / patches applied per fetch** (the .mra streams raw
  files): tdragonb's program words are bitswapped (decode_tdragonb's
  16-entry table, `tdragonb_word` on the word the 68000 reads) and its
  BG/sprite bytes have bits 3 and 4 exchanged (video_macross2's
  `gfx_swap34`); tomagic's sprite bytes are bit-reversed (`spr_bitrev`);
  acrobatmbl's four patched program words (init_acrobatmbl: the jumps
  into the PIC's RAM at 0x6C8/0x6CA/0x6D4/0x6D6 → 0x2D84 / 0x3510) are
  substituted in the read mux; tdragonb's 0x044022 reads 0x0003,
  tdragonb3's 0x060000-0x060021 read 0x00EE and its 0x044022 nothing
  (both "no sprites without this"). gunnailb's GFX are gunnail's
  NMK214-scrambled data on a board without the NMK-215: the cactus
  config injection (0x02 / 0x0E after reset) covers it.
- **Sound**: the Z80 block gained two memory maps. `seibu_sound_map`:
  ROM 0000-1FFF, RAM 2000-27FF, the seibu_sound register block at
  4000-401F (latches, RST10 = YM3812 / RST18 = the 68000, IM0 vector
  arbitration with the vector byte driven during the acknowledge, ROM
  bank at 4007), the OKI at 6000, the 32 KB window 8000-FFFF = the
  0x10000 file's second half (bank 0) or first half (bank 1 — MAME's
  ROM_COPY of 0x0000-0x7FFF to region 0x18000). gunnailb/tomagic: ROM
  0000-7FFF, one of eight 0x4000 banks of the 0x20000 file at 8000-BFFF
  (I/O port 0), RAM C000-DFFF, the FM chip on I/O 2/3 (gunnailb: the
  jt03 YM2203 the NMK004 boards use, driven from the Z80 like tharrier;
  tomagic: the YM3812), port 6 = soundlatch read / soundlatch2 write;
  the latch's data-pending flag is the NMI (held low until the read),
  the FM IRQ the INT. The YM3812 (jtopl2) runs at its Z80's clock
  (14.318/4, 4, 3 MHz) with the write strobe straight from the Z80. One
  OKI per board, pin 7 low, at 1.32 MHz (mustangb/tdragonb), 1 MHz
  (acrobatmbl/hachamfb2/strahljbl) or 3 MHz (gunnailb/tomagic): the OKI
  clock enable is a per-mille accumulator now (100/1000 for the 4 MHz
  chips). Mixes per machine config: Seibu YM 1.0 + OKI 0.40 (jtopl2 +
  OKI x 3/2), tomagic YM 0.50 + OKI 0.50, gunnailb YM2203 + OKI 0.80
  (x 2.75).
- **DIP switches**: acrobatmbl reads its DSW1 word with SW1 in the HIGH
  byte ("changed from move.w to move.b") — NMK16_Gunnail.sv places switch byte
  0 there for id 45; mustangb has mustang's one 16-bit port; the rest
  are two byte ports as their parents.
- **SDRAM layouts**: maincpu, Z80 (the NMK004 slot), fgtile, bgtile,
  [bg2tile], sprites, oki1 — hachamfb2's sprite pair loads each file's
  first half only (ROM_IGNORE): the generator's `pair(..., length)`
  emits `offset`/`length` on the interleave parts and mk_ioctl_stream
  accepts `file@OFF/LEN` inside a `lo+hi` pair; gunnailb's bgtile is the
  first half of its 27c160 (identical halves); acrobatmbl's c.2m the
  same (a `slice`).

### Verification

Reference sims (`sim/rtl/gunnail_mg`, `run_afega_one.sh <set>`, MAME
exact-frame snapshots, frames 20-168 and 150-449):

| set (id) | identical | the rest |
|---|---|---|
| mustangb (44) | 149 + 300 | |
| mustangb2 (44) | 149 + 300 | |
| acrobatmbl (45) | 136 + 300 | 20-32: MAME's pre-init garbage while the core is still black |
| hachamfb2 (46) | 65 + 286 | 20-103: MAME shows uninitialised VRAM (a checkerboard) until the bootleg clears it at frame 106; 189-203: hachamf's title-wipe column |
| tdragonb (47) | 145 + 300 | 20-22 boot; 44: one 1.6 % transitional frame |
| tdragonb3 (48) | 146 + 300 | 20-22 boot |
| strahljbl (49) | 149 + 300 | |
| gunnailb (50) | 139 + 300 | 20-29: MAME's pre-init garbage |
| tomagic (51) | 143 + 300 | 20-25 boot |

The sims must run with the .mra's DIP defaults (`TB_DSW1`/`TB_DSW2`):
acrobatmbl's boot settings screen shows Demo Sounds / Language and
differed for 140 frames until the run used FE,F7. Two bugs found:
tomagic (and gunnailb) drew their BG from the wrong scroll source —
the video instance keyed the per-line scroll RAM path on gunnail alone
(`raster_scroll`), so the whole background was a flat colour (0 of 449
frames); and the Seibu board never serviced an interrupt: seibu_sound.sv
updated its RST18/RST10 acknowledge state on the first clk_sys of the
acknowledge cycle, so by the time the clock-enabled T80 sampled the bus
(~11 clk_sys later) the vector had fallen back to 0xFF (RST 38h). The
Z80 ran, wrote the YM3812 and answered the 68000, but with INT held
low and never taken the sequencer never advanced — the standalone Tier
5 cores had the same flaw (their verification stopped at instruction
cycle costs). The vector chosen at the cycle's start is latched for the
whole cycle now; with it the mustangb reference sim's first 3.5 s of
audio correlate 0.86 with MAME's at matching level.

Three more sound bugs, found with a Verilator-only per-52 ms timeline
of the sound board (Z80 M1 count and PC range, FM/OKI writes and
reads, output peak and mean, interrupt acknowledges, sound commands —
the `FAMILY_E tl` prints in gunnail_core.sv) once the board recordings
came back silent or wrong:

- **tomagic's mix sat at +19000** (clipping, a 28 Hz thump on the
  board). Its mix term `opl_ext >>> 1` lived in a ternary chain that
  also holds an unsigned concatenation, so Verilog evaluated the whole
  chain unsigned and the arithmetic shift became a logical one: every
  negative OPL sample turned into a large positive. Each mix term is a
  signed wire of its own now. Reference audio 0.915 / +0.0 dB vs MAME
  after the fix.
- **gunnailb's Air Buster driver hung at 0x528**: it writes its (absent)
  OKI at port 4 and spins until `in d,(c)` from port 4, masked with a
  channel bit, reads zero. MAME maps port 4 `noprw` and the read
  returns the space's unmap value 0; the core's unmapped I/O reads
  returned 0xFF, so the driver looped forever with the YM2203's timer
  interrupt pending and a note stuck on (a steady 3.9 kHz whistle on
  the board). Unmapped ports read 0 on these boards now.
- **The Seibu boards' OKI was ~6 dB low** (mustangb's OKI-heavy
  passages 3-8 dB under MAME on the board, the FM passages within 1-2
  dB): x3/2 → x3.

Hardware-path sims (`sim/rtl/gunnail_mg_hw`): mustangb, tdragonb,
tomagic and gunnailb ROM audits 0 wrong (5.6-13.6 M words), OKI fetch
audits 0 unserved; their 4 s audio dumps reproduce the reference sims
exactly (which is how tomagic's and gunnailb's faults were pinned to
the core rather than the hardware path).

Board (NMK16_Gunnail build 15: 27,409 ALMs / 65 %, 53 % M10K, +0.15 ns on
clk_sys; builds 13 and 14 were the two intermediate ones): all nine
sets load through their .mra, draw title, story and demo play in
native screenshots, and their 60 s attract audio against MAME
(`tools/audio_compare.py`, `--offset-search 30`):

| set | mean band corr | level diff |
|---|---|---|
| mustangb | 0.948 | +0.2 dB |
| mustangb2 | 0.948 | +0.2 dB |
| acrobatmbl | 0.978 (20-70 s window; its first 25 s are silent) | -1.7 dB |
| hachamfb2 | 0.979 | -1.0 dB |
| tdragonb | 0.866 | +0.0 dB |
| tdragonb3 | 0.984 | -1.3 dB |
| strahljbl | 0.994 (a near-silent attract) | +0.1 dB |
| gunnailb | 0.841 (MAME's own output carries a large DC; the set is MACHINE_IMPERFECT_SOUND there) | -2.3 dB |
| tomagic | 0.936 | -2.1 dB |

## Splitting the Afega boards into their own rbf (2026-09-13)

The 27 Afega sets (game ids 23-43) moved from `NMK16_Gunnail.rbf` to their own
`NMK16_Afega.rbf`. Both are the same `rtl/gunnail/gunnail_core.sv`; the
two top levels differ only in the family parameters:

    NMK16_Gunnail.sv      INCLUDE_AFEGA(0), INCLUDE_NMK(1)   ids 0-22, 44-51
    NMK16_Afega.sv  INCLUDE_AFEGA(1), INCLUDE_NMK(0)   ids 23-43

The parameters gate `generate if` blocks around the family-specific chip
instances, so the other side's hardware is elaborated away:
`INCLUDE_AFEGA=0` drops `jt51` (YM2151); `INCLUDE_NMK=0` drops
`nmk004_core` and `nmk_prot_core` (two TLCS-90 cores), `jt03` (YM2203),
`seibu_sound` and `jtopl2`. Every gated instance has an `else` branch
stubbing its outputs — active-low `irq_n` lines idle HIGH and the
protection MCU's `halt_68k` stubs LOW, since a stuck stub there would
wedge the 68000 or the Z80 of every game on the other rbf.

**This has to be `generate if`, not wire-level constants.** An earlier
attempt (archived, see `/home/vboxuser/archive_post_492c82a/`) remapped
`game_sel` so the excluded family's `g_*` wires were provably constant 0
and expected Quartus to prune the dead logic. It did not: register and
DSP counts came back identical, and `seibu_sound` was still fully
instantiated in a build where it was unreachable. Elaboration-time
gating does work — measured below.

| build | ALMs | worst setup slack |
|---|---|---|
| NMK16_Gunnail, all 71 sets (before the split) | 27,554 (66%) | +0.393 ns |
| NMK16_Gunnail, 44 sets (`INCLUDE_AFEGA(0)`) | 26,554 (63%) | +0.585 ns |
| NMK16_Afega, 27 sets (`INCLUDE_NMK(0)`) | 18,494 (44%) | +0.534 ns |

Both close timing with 0 violations. The Afega rbf keeps 56% of the
device free, which is the headroom the capacity work had been chasing.

### The SDC trap this exposed

The first split build of `NMK16_Gunnail` came back at **-9.563 ns** — a 10 ns
miss on a 25 ns clock, not a marginal one. `NMK16_Gunnail.sdc` gives both
TLCS-90 cores a multicycle exception matched by exact hierarchy path:

    get_registers {*|gunnail_core:core|nmk004_core:nmk004|tlcs90:cpu|* ...}

Wrapping the instances in `generate if` renamed them to
`nmk004_core:g_nmk004.nmk004` and `nmk_prot_core:g_prot_mcu.prot_mcu`,
so those patterns matched nothing and both CPUs were suddenly analysed
at full single-cycle speed. **`get_registers` matching nothing is not an
error** — the constraint vanishes silently and only the slack number
shows it. The patterns now wildcard the generate scope
(`nmk004_core:*nmk004`), which matches with or without it; the rebuild
returned to exactly +0.585 ns. Check this whenever an instance moves
into or out of a generate block.

### Verification

`.mra` routing is generated: `tools/gen_gunnail_mra.py`'s `rbf_for_id()`
emits `<rbf>NMK16_Afega</rbf>` for ids 23-43 and `<rbf>NMK16_Gunnail</rbf>`
for the rest — 44/27, with the 44 NMK16_Gunnail files regenerating
byte-identically. MiSTer prefix-matches the `<rbf>` tag against the
`Arcade-<Core>_YYYYMMDD.rbf` filename, so no other change was needed.

Board (2026-09-13, all 93 files checksum-verified against `releases/`),
one game per gated module:

| set | exercises | result |
|---|---|---|
| stagger1 | `jt51` on the new rbf | loads `Arcade-NMK16_Afega_20260913.rbf`, title correct |
| gunnail | `nmk_prot_core` + `nmk004_core` + `jt03` | in-game, sprites/starfield/HUD clean |
| mustang | `nmk004_core` + `jt03` | clean |
| tomagic | `seibu_sound` + `jtopl2` | clean |

### Reference-sim campaign, part 1 (40 sets)

Each set was then rebuilt in `sim/rtl/gunnail_mg` with **the family
parameters of the rbf that ships it** (`EXTRA_VFLAGS=-GINCLUDE_AFEGA=..
-GINCLUDE_NMK=..`) and compared against MAME over frames 20-81. Building
the sim with the default 1/1 parameters would have tested the *unsplit*
core and proven nothing about the gating, so that step is essential.

40 sets could run, covering 38 of the core's 52 game ids (the rest had
no extracted sim ROMs yet): **27 pixel-exact on all 62 compared frames,
13 partial.**

The 13 partials were then re-run on the **pre-split** core
(`INCLUDE_AFEGA=1, INCLUDE_NMK=1`) as a control. Every one scored
identically — acrobatm 59/62, acrobatmbl 53/62, bioship 26/62, grdnstrm
59/62, gunnailb 56/62, hachamf 37/62, hachamfb 3/62, hachamfb2 0/62,
mangchi 61/62, spec2k 61/62, tdragon1 17/62, tdragonb 61/62, tomagic
56/62 — so those are pre-existing early-boot differences against MAME,
not split regressions. **Zero regressions attributable to the split.**

Harness notes for anyone repeating this: run no more than ~6-8 Verilator
builds in parallel. At 16 the build step races and dies with "opening
dependency file ...d: No such file or directory" — 13 spurious build
failures, with disk, inodes and fd limits all healthy; every one passed
on a retry at lower concurrency. Also note `roms/gunnail_multi_vtiming.hex`
must match `nmk_irq.sv`'s array size: a 2304-line (9-table) file against
the 2048-entry array aborts every Verilator run with "$readmem file
address beyond bounds of array", where Quartus only warns.

### Reference-sim campaign, part 2 (the remaining 14 sets)

The 17 sets skipped above were skipped only for want of extracted sim
ROMs. Sixteen were then extracted (`cactus` turned out not to be missing
at all — it lives in `sim/rtl/bjtwin/roms/`, so it was 16, not 17), MAME
references were generated for them, and the same comparison was run.
`redhawkc` does not exist in the MAME 0.285 build used here — it is only
in the newer source checkout — but it costs no coverage, since it is
game id 23 and that id was already 62/62 via `stagger1`.

All 14 are Afega sets, so all ran with `INCLUDE_AFEGA=1, INCLUDE_NMK=0`:

| result | sets |
|---|---|
| 62/62 pixel-exact | bubl2000a, grdnstrmau, grdnstrmg, grdnstrmj, grdnstrmv, hotbubl, hotbubla, redfoxwp2a, redhawke, redhawkg, redhawkk, redhawksa |
| 61/62 | spec2kh (id 42) |
| 23/62 | redfoxwp2 (id 35) |

Both partials were re-run on the **unsplit** core as controls and scored
identically — spec2kh 61/62, redfoxwp2 23/62 — so both are pre-existing
differences against MAME, not split regressions. **(2026-09-17: redfoxwp2's
"pre-existing difference" was a real defect, NMK-30 — id 35 had no
decryptcode where MAME uses `init_grdnstrm`, so the 68000 crashed at boot
and the 23 matching frames were the blank ones. On id 31 it is 62/62. A
partial that starts matching and never recovers is a crash, not a
rendering difference; look at the first mismatching frame.) Combined with part 1,
**zero regressions are attributable to the split**, and simulation
coverage reaches **48 of the core's 52 game ids** (up from 38).

**The trap that cost the most time here: `-norotate` suppresses
`ORIENTATION_FLIP_Y`, not just rotation.** `machine.video:snapshot()`
honours the driver's orientation, so ROT270 sets come out 224x256 where
the core emits 256x224; `-norotate` fixes that. But four Afega sets
(grdnstrm, grdnstrmau, firehawk, spec2k/spec2kh) are `ORIENTATION_FLIP_Y`
as well, and `-norotate` drops the flip too — so their references come
out upside down relative to the core and score 0/62. grdnstrmau scored
0/62 until an orientation search reported "0 px differing, MAME frame 40,
orientation 'vflip'" — a perfect match, upside down. Vertically flipping
the references for those sets took grdnstrmau to 62/62 and spec2kh to
61/62. If a set reads 0/62 with a plausible-looking picture, test the
flip before hunting for an RTL bug.

### Reference-sim campaign, part 3 (the last 4 ids — coverage complete)

Parts 1 and 2 were reported against a denominator of 57 game ids, which
was never right: `gunnail_core.sv` defines ids 0-51, so the core has
**52**. The real gap after part 2 was therefore four ids, not nine — id
0 `gunnail`, 11 `hachamfp`, 12 `mustangs`, 16 `bjtwinpa` — and the last
three had no sim target at all. Count ids from the `G_*` localparams,
not from the number of sets.

Adding those three meant two small pieces of plumbing worth knowing:

- `gen_gunnail_mra.py --simroms` writes the NMK004 external program as
  `<set>_audiocpu.hex`, which is byte-for-byte what `gunnail_mg` wants
  at `../tlcs90/roms/<set>_ext.hex` (verified: `mustangs_audiocpu.hex`
  and the existing `mustang_ext.hex` are identical files). Copy it
  across; there is no separate extraction step.
- `--simroms` never writes a `_prot.hex`. `bjtwinpa` needs the NMK-215
  boot ROM, which is a single shared 8 KB dump — `bjtwin_prot.hex` and
  `sabotenb_prot.hex` are identical — so any of them serves.

`SEL_hachamfp`/`SEL_mustangs`/`SEL_bjtwinpa` are now in the Makefile,
with `bjtwinpa` added to the EXT-suppression filter and to the PROT
filter. Results, built `INCLUDE_AFEGA=0, INCLUDE_NMK=1` (the shipped
NMK16_Gunnail configuration):

| set | id | result |
|---|---|---|
| mustangs | 12 | 62/62 |
| bjtwinpa | 16 | 62/62 |
| gunnail | 0 | 54/62 |
| hachamfp | 11 | 57/62 |

Both partials are **boot lag, not a rendering difference**: every missed
frame reports `sim nonblack 0` — an entirely black sim frame — and they
are contiguous at the start of the window (gunnail 20-27, hachamfp
20-24). MAME starts drawing a few frames earlier than the sim; from the
first drawn frame onward both match exactly. This is the same shape as
every part-1 partial.

The unsplit control (`INCLUDE_AFEGA=1`) scored identically, 54/62 and
57/62, and going further, **all 99 dumped frames are byte-identical
between the split and unsplit builds** for both games — a stronger
statement than equal scores, and worth preferring when the two builds
are supposed to be behaviourally identical.

**Simulation coverage is now 52 of 52 game ids.** Note this is
reference-sim coverage (`HW_ROMS=0`), which bypasses SDRAM, the arbiter
and the prefetch caches — see the ssmissin episode for what that does
not prove.

One harness note: `gunnail_mg` writes PPMs only when `TB_DUMP_PPM=1` is
set. Without it a run still completes, prints its full statistics and
exits 0, having written no frames at all — so check for the PPMs, not
the exit code. Frames 20-81 are identical regardless of total `CYCLES`
(the sim is deterministic from reset and the count only decides when it
stops), so 70M cycles is enough for this comparison window.

## Restoring ssmissin onto NMK16_Gunnail.rbf (2026-09-13)

S.S. Mission was added back to `NMK16_Gunnail.rbf` as game id 52, and the
defect that got it withdrawn is now **fixed and confirmed on hardware**
(2026-09-14). The "hardware-only" diagnosis was a misdiagnosis: a board
frame of a striped city scene proved byte-identical to the reference
sim's, and the hardware-path sim matched the reference sim 224/224 over
that window at the correct 96MHz-equivalent clock ratio — the memory
path was never involved. The actual cause was `decode_ssmissin()`, a
bit-3/4 permutation of the `bgtile`/`sprites` regions that MAME applies
at init and this port never implemented; a second defect (the
`txvideoram` `.mirror(0x1800)` consumed as an address bit, fatal for
airattck) was found alongside it. See NMK-20 in `docs/known-issues.md`.

It was ported by hand rather than by applying the archived patch.
`archive/e6e7074-five-sets` bundles five sets plus the m68705 core and
manybloc's gating, and predates the Afega split, so its diff against
current `master` mixes "add nine sets" with "undo `INCLUDE_AFEGA`/
`INCLUDE_NMK`" — applying it would have silently reverted the split.
Only the ssmissin-specific pieces were taken, with `g_comad` reduced
from `g_ssmissin | g_twinactn` to just `g_ssmissin`.

What the port touches, as a checklist for the next board of this shape:

- **Game id and family wires** — `G_SSMISSIN`/`G_LAST`, `g_ssmissin`,
  `g_comad`, and `g_comad` folded into `g_z80snd` so the NMK004 is held
  in reset (`has_nmk004`).
- **Clocks** — 8 MHz 68000 (`cpu_8mhz`), 4 MHz Z80 (`z80_inc` 10000),
  1 MHz OKI with pin 7 high (`oki_cen_chip`'s divide-by-4, `ss` on both
  `jt6295` instances).
- **V-PROM** — ssmissin is table 8, so `vprom_sel` widened to `[3:0]`,
  `nmk_irq.sv`'s `table_sel` to `[3:0]` and its array to `[0:4095]`, and
  `roms/gunnail_multi_vtiming.hex` swapped for the 9-table file. That
  file is a strict superset — its first 2048 lines are byte-identical to
  the 8-table one, verified before the swap — so no existing game moves.
- **Memory map** — `M_SSMISSIN` (mainram 0x0B0000, io 0x0C0000, IN1 at
  r=2, DSW1 at r=3, no DSW2), checked line by line against
  `ssmissin_map` in nmk16.cpp including flipscreen at r=0xA, tilebank at
  r=0xC and the soundlatch at r=0xF.
- **Sound board** — `ssmissin_sound_map` is unlike the others on this
  rbf: ROM 0-7FFF, RAM 8000-87FF, **the OKI bank selected by a MEMORY
  write at 0x9000** (not an I/O port — hence the separate
  `sel_z80_okibank_mem`), the OKI at 0x9800, the soundlatch read at
  0xA000, and **no FM chip at all**, so `z80_int_n` is the latch's own
  data-pending flag and the audio mix is the single OKI alone.
- **`NMK16_Gunnail.sv`** — id 52 into `game_vertical` (ROT270) and into
  `game_mustang`, because ssmissin reads **one 16-bit DSW port** at
  0x0C0006 rather than two byte ports. Missing the second of these
  would have mis-mapped every DIP switch while looking fine at defaults.

Reference sim: **54/62** against MAME over frames 20-81. Seven of the
eight misses are the usual boot-lag black frames (20-26, `sim nonblack
0`). The eighth, frame 42, is real but benign: MAME frames 34-40 are
ssmissin's boot colour-flash (magenta, black, dark, black) where
consecutive frames differ by the full 57344 pixels, and the sim runs one
frame behind through it — sim 41 matches MAME 35 exactly and sim 43
matches MAME 42 exactly, so it re-locks immediately.

**That score was not evidence the game works** — and, as it turned out,
neither was its converse. The reference sim reads ROMs from `$readmemh`
arrays and never touches SDRAM, the arbiter or the prefetch caches, so
it was assumed to be blind to NMK-20. On 2026-09-14 the board was shown
to produce output byte-identical to that same reference sim on a striped
scene, which is what disproved the hardware-only diagnosis. See NMK-20.

## Many Block on the NMK16_Gunnail rbf (2026-09-14) — the 256x240 screen and the scroll RAM

`manybloc` (game id 54) is the last NMK16 board in `nmk16.cpp` that has
never been in this tree. It had been left out for one reason, recorded
in the archived attempt's own comment: its 4 KB "scroll" RAM was written
with three combinational reads (the CPU read port and one tap per scroll
word), Quartus could not infer M10K from them, and the 2048 x 16 array
landed as flops — **65K to 163K logic cells**, more than the device has.

### What the board actually is

Read against MAME rather than assumed from the archive:

- `manybloc()` is `tharrier()`'s sound board exactly — Z80 on
  `tharrier_sound_map` (ROM 0-BFFF, RAM C000-C7FF, soundlatch F000,
  OKIs F400/F500, their banks F600/F700, YM2203 on I/O 00/01) — with
  one difference, a 3 MHz Z80 instead of 4.9152 MHz (`z80_inc` 7500).
  `gfx_tharrier`, `get_sprite_flip`, two OKIs at 4 MHz pin 7 low, and
  `init_tharrier`'s `+0x20000` bank entries with a write of 3 ignored.
  `oki2`'s ROM_REGION is `ROMREGION_ERASE00` with nothing in it: the
  chip is fitted and clocked but silent, so the `.mra` zero-fills its
  0x80000 slot to keep the region offsets contiguous.
- `manybloc_map` is its own: I/O at 0x080000 with **DSW1 as one 16-bit
  port at +4** (SW1 low byte, SW2 high — the opposite of mustang's and
  tharrier's), `flipscreen_w` at +0x15, and soundlatch write **and**
  soundlatch2 read sharing 0x08001F (every other board here reads the
  latch at +0xE). Palette 0x088000 (512 entries), bgvideoram 0x090000,
  the scroll RAM 0x09C000-0x09CFFF, txvideoram 0x09D000, mainram
  0x0F0000.
- **Every input and DIP bit is `IP_ACTIVE_HIGH`.** IN0 carries no input
  at all (0x7fff `IPT_UNUSED` active high, bit 15 an active-low
  `IPT_UNKNOWN`), so it is the constant 0x8000; IN1 is tharrier's own
  IN2 bit order with start1/coin1/start2/coin2 filling the four spare
  corners at bits 0/7/8/15. Unmapped reads therefore return 0x0000 here
  (MAME's unmap value), not the 0xFFFF the NMK boards use — 0xFFFF on
  this board reads as "everything pressed". The `.mra` `<switches>`
  default is the raw MAME default word `08,00`, not all-ones.
- `manybloc_scanline` is not a V-PROM: sprite DMA **and** IRQ4 at
  scanline 248, IRQ2 at scanline 0, IRQ1 from `set_periodic_int(56 Hz)`
  — pinned to a mid-frame scanline in `nmk_irq_hacky.sv`, since the
  screen runs at 56 Hz too and the periodic timer's phase against the
  raster is arbitrary. The DMA is a single buffer (`old2 <- mainram`,
  drawn next frame), which is `spr_lag1`, bjtwin's shape.
- `manybloc_scroll_w` keeps the whole 4 KB as plain `.ram()` and
  re-derives the BG scroll from two fixed words on every write to the
  region: `0x82/2` (word 0x41) is scrollx, `0xc2/2` (word 0x61)
  scrolly. `bg_update()` takes its per-line branch only when **both**
  `m_gunnail_scrollram` and `m_gunnail_scrollramy` exist; manybloc
  shares only the first, so it is the plain single-scroll draw.

### The scroll RAM, done as M10K

Byte-lane arrays with a **single registered read port** and a
`manybloc_scr_ready` comparator in the DTACK chain (the same shape as
`g_txvram_hw`), with the two scroll words mirrored into ordinary
registers on write so the video side never reads the array at all.
Cost: the NMK16_Gunnail fit went from 26,554 ALMs to **26,492** and 413/553
M10K, worst setup slack +0.577 ns — i.e. the whole game fits in the
noise, against the +98K logic cells the async version cost.

### The 256x240 screen

`manybloc` is the only board in this driver that calls neither
`set_screen_lowres` nor `_midres`/`_hires`: `set_size(256,256)` with
`set_visarea(0,255,8,247)` and **no `set_videoshift`**, i.e. 240 visible
lines whose bitmap origin is (0,8). Three modules take a `tall240`
input for it:

- `video_timing.sv` — vactive 8..247 instead of 16..239. VTOTAL (278)
  and the 64 us line are unchanged, so the frame rate is
  8 MHz/512/278 = 56.2 Hz, which is `set_refresh_hz(56)`, and MAME's
  scanline callbacks at vpos 0/248 line up with `vcount` 0/248 exactly.
- `video_macross2.sv` — `bitmap_y0` 8 instead of 16 (both for `bm_y`
  and for the sprite `s_sy`), and a `screen_h_vis` of 240. The
  **horizontal** pair needs nothing: every x expression here is
  `rd_x + bitmap_x0 - VIDEOSHIFT`, and MAME's `bitmap_x0` and
  `scrolldx`/`videoshift` are 92/92 for lowres and 0/0 here, so the
  difference cancels exactly. `SCREEN_H` became a parameter (224
  default, 240 from `gunnail_core`) so the NMK16_Macross2/Raphero rbfs do not
  pay the extra ~12 M10K of sprite plane for a mode they cannot enter.
- `video_retime.sv` — the same window on both the write and read sides,
  and `vrel` measured from line 248, so the regenerated VSync sits 24
  lines into the 30-line vblank instead of the usual 38.

### Verification

Reference sim (`make GAME=manybloc` in `sim/rtl/gunnail_mg`, 320M
cycles, 450 frames, `TB_DSW1=0008` for the active-high defaults) against
MAME 0.289 frames captured through `screen:pixels()` — **not**
`machine.video:snapshot()`, which under `-video none` hands back a stale
bitmap and made MAME's first ~50 frames look like colour bars while its
palette RAM was provably all zero.

390 frames compared from the first non-black one: **352 pixel-exact**.
The 38 that are not: one 100 % frame at the boot flash (a one-frame
timing difference), two transition frames, two frames where the
blinking "PLEASE INSERT COIN" is on in the sim and off in the MAME
frame the +-8 search could reach, and a run of **4-7 px** differences
during the demo — one column of a fireball that moves ~1 px per frame,
with the two timelines one frame apart.

Hardware: `Arcade-NMK16_Gunnail_20260914.rbf` on the DE10-Nano outputs
256x240, boots, plays its attract demo and sounds right. Native
screenshots taken one second apart from the core load: **9 of 13 are
byte-identical to a MAME frame**, the title screen among them; the other
four are in the moving demo, where the two runs' timelines diverge as
they do for every game here. A separate 16-shot and a 40-shot burst
added three more exact matches.

## Task Force Harrier (Lettering bootleg) on the NMK16_Gunnail rbf (2026-09-14)

The last set in `nmk16.cpp` that needed a CPU core this project did not
have. Its protection chip is a fully dumped MC68705R3, so it runs the real
thing: jotego's jt6805 under `rtl/m68705/m68705_core.sv`. The full account —
how the CPU was verified against MAME's `m6805` (960,794 instructions, 13
interrupts, zero mismatches), the testbench traps that first looked like CPU
bugs, the 17,782 -> 830 ALM fix, the edge-triggered interrupt latch and the
game port itself — is in `docs/tier7-tharrierb.md`. Three things worth
repeating here:

- **The interrupt is edge triggered and latched.** `m6805_base_device::
  execute_set_input` ORs into `m_pending_interrupts` on the ASSERT edge and
  nothing clears it until the CPU services it; jt6805 samples its `irq` input
  live at an instruction boundary. tharrierb's 68000 pulses the MCU IRQ for
  about 1 us (write 0 then 1 to 0x080010, ten 10 MHz cycles apart) against an
  MCU whose instructions are 2-10 us long, so without a latch the pulse is
  simply missed — the 68000 spun forever at 0x83C on the first handshake with
  a provably correct MCU behind it.
- **NMK-10 for the third time this week, and here it was the blocker.** The
  wrapper read its 4 KB ROM and 112 B RAM combinationally: 17,782 ALMs for
  that module alone, against 41,910 on the device. jt6805 samples `din` on
  its own 2.4576 MHz `cen` (one pulse in ~16 clk_sys) and holds the address
  for that whole window, so a clk_sys-registered read needs no change to
  jt6805 and costs 830 ALMs + 5 M10K instead.
- **The bootleg's 8x8 tile ROM is half the original's** (0x8000, 1024 tiles).
  MAME wraps tile codes modulo the region's own tile count, so the `.mra`
  fills the family's 0x10000 slot with a SECOND COPY rather than zeros, which
  reproduces that wrap exactly.

Fit: 26,492 -> 27,422 ALMs (65 %), 413 -> 427 M10K, worst setup slack
+0.627 ns.

Verification: 430 reference-sim frames against MAME 0.289, **321
pixel-exact**; every frame that is not exact differs by at most 24 px of
57,344 (0.04 %), all of them one palette entry on the title aircraft that the
whole-frame renderer and the scanline renderer disagree about for part of a
frame — the NMK-16 class of residual, not a port defect. On the DE10-Nano the
core boots, plays its attract demo and renders gameplay; 4 of 19 native
screenshots taken a second apart are byte-identical to a MAME frame and three
more differ only by that same palette entry, the rest being in the moving
demo past the end of the 520-frame reference window.

## Status

Four RBFs run on the DE10-Nano and are tracked in `releases/`:
`NMK16_Macross2` (tdragon2, macross2, powerins and their clones — one
runtime-selected core), `NMK16_Raphero` (raphero, rapheroa, arcadian),
`NMK16_Gunnail` (gunnail, gunnailp and, since 2026-09-11, the nine lowres
NMK004 boards with their clones, the Bombjack Twin and Task Force
Harrier boards, since 2026-09-14 the Family E bootlegs, and ssmissin —
45 sets on one runtime-selected core; note ssmissin ships with the
open NMK-20 hardware defect) and, since 2026-09-13, `NMK16_Afega`
(the 27 Afega-hardware sets, game ids 23-43, split out of `NMK16_Gunnail`
— see "Splitting the Afega boards into their own rbf" below). Each one boots through the `.mra` loader with its ROM image
matching simulation, renders its attract demo without the smearing,
tearing or missing-sprite problems the sections above walk through,
and is pixel-identical to MAME in native screenshots of the scenes
that can be compared (the video-state harness covers the ones the
demo's timing drift puts out of reach). Audio is level-corrected and
compared band by band against MAME (`tools/audio_compare.py`): 0.987
on tdragon2, 0.988 on raphero, 0.968 on gunnail over the first 60 s
after the NMK004 sequencer fix. Coin/start/joystick/fire work from
both the keyboard path and a gamepad (the macross2 gamepad Coin bug
was a `.mra` button-count mismatch, fixed above), the OSD carries
Orientation (Horz / Vert 270 / Vert 90), Flip screen, P1/P2 Autofire
and the per-game DIP submenu, and settings persist through the
MiSTer's own save. In-play slowdown on the sprite-heavy stages is
gone (56.2 plane swaps/s in every measured window). The shared TLCS-90
core has a passing nine-target standalone self-test suite (`make
run-selftests` in `sim/rtl/tlcs90/`), and every TLCS-90-using game in
the tree runs clean in simulation on the current core.

What is still open is tracked, one entry per item with a stable ID and
status, in `docs/known-issues.md` — that file, not this paragraph, is
the authoritative list. As of 2026-09-11 no open item is one a player
could notice: the HSync/VSync placement (NMK-2) was confirmed ideal on
CRT equipment with the shipped nominal values — the supposed
one-frame sprite latency (NMK-1) turned out on measurement to be an
off-by-one in the old frame comparison; the core's sprite pipeline
matches MAME's two-buffer PCB behaviour exactly, and the sole frame
residual is a 14-px blinking HUD strip (NMK-16). The build margin
that used to force NMK16_Raphero seed retries (NMK-10) is gone: the palette
and VRAM recoding took every core to about half the ALMs and NMK16_Raphero/
NMK16_Macross2 from 94-95 % to 79-80 % M10K.

## 97-set hardware sweep on the 20260917 bitstreams (commit `d3011df`, 2026-09-17)

The first sweep to require every set to **start a game**, not just boot.
`tools/mister_sweep3.sh` on the board: load `.mra`, 45 s settle, shot A
(attract), coin x2 + start on the keyboard (`mister_keys.py 5 5 1`), shot B
at +12 s, shot C at +22 s; one log line per set so a dropped ssh loses
nothing. `tools/analyse_sweep3.py` judges off-board (A non-blank and varied,
B or C differs from A by more than a fade could) and files the shots as
`<set>_{A,B,C}_*.png` under a capture directory; a labelled contact sheet of
all 97 C frames was then **looked at**, set by set. 97 x ~80 s = 2 h 10 min.

  | | sets |
  |---|---|
  | loaded, drew attract, responded to coin+start | **97/97** |
  | in play at +22 s | 64 |
  | started but still on an intro / select / stage card at +22 s | 32 (see below) |
  | **rendered garbage** | **1 -- redfoxwp2, NMK-30** |

The four judge flags were all attract-only: hachamf/hachamfa/hachamfb2 fade
to black at the 45 s mark (known from the NMK-24 sweep) and tdragon1 shows a
7-colour text screen there; all four responded 100 % and were in play at C.

**redfoxwp2 is the finding.** All three frames were full-screen blue noise.
It had passed every earlier sweep because those scored only "B differs from
A", and noise differs from noise. Cause and fix in NMK-30: the core's id 35
was "no decrypt" where MAME's GAME line says `init_grdnstrm`; the `.mra`
now selects id 31 (grdnstrmk, identical configuration), no rebuild.

**The 32 "started, not yet playing" sets** are a property of the games, not
the core: Acrobat Mission (story crawl), Guardian Storm x6 + redfoxwp2a
(character SELECT), Power Instinct x6 (PLAYER SELECT), Macross II x3 (STAGE
1 card), Nouryoku x2 (round select), Pops Pops (bonus roulette), Firehawk,
Mangchi, spec2k/spec2kh (intros), Red Hawk x9 + stagger1 (ACE 1 card),
Strahl x4 (weapon select), tomagic (stage title). A second pass
(`tools/mister_sweep3_pass2.sh`: same start, then three button presses to
skip/confirm, shots at ~+45 s and ~+65 s) captured gameplay for those; its
result is recorded below when it finished. twinactn was on a CONTINUE screen
at +22 s -- the unattended player had already died -- and its +12 s frame
is gameplay.

Captures: `~/d3011df-sweep-captures/<set>/` (291 native PNGs from the main
pass, plus the second-pass D/E frames), with `judge.txt`, `board_log.txt`
and `manifest.txt` beside them.

**Second pass, Guardian Storm family (grdnstrm x6, redfoxwp2, redfoxwp2a):
healthy, and the +45 s / +65 s frames were simply too late.** All eight came
back on the AFEGA title with `CREDIT 01` at both shots. A MAME oracle
timeline (`grdnstrmk`, Lua: coin x2, start, a frame every 5 s, no other
input) shows why: the SELECT screen holds for ~38 s and auto-starts, the
idle player is dead ~13 s later, a 10 s CONTINUE countdown runs, then the
title -- 65 s end to end. The pass's button press confirmed SELECT at +6 s
instead, so the same sequence ended ~30 s earlier and both shots landed on
the title with the one consumed credit showing. Gameplay frames for these
eight come from a dense timeline (a shot every 4 s after start + confirm),
recorded below.

**Second pass and timelines -- every one of the 97 sets has an in-play
frame.** The 42-set second pass (+45 s / +65 s, with button presses)
captured play for 21 of them (Power Instinct x6, Strahl x4, Macross II x3,
Nouryoku x2, Acrobat Mission x2, Mangchi, Pops Pops, Tom Tom Magic) and
showed the other 21 already on GAME OVER / CONTINUE / RANKING / title with
the start credit consumed -- unattended shooters die fast. Those 21
(Guardian Storm x6 + both Red Fox sets, Red Hawk x9 + stagger1, Firehawk,
spec2k/spec2kh) got a dense timeline (`scratchpad mister_timeline.sh`: a
native shot every 4 s for 48 s after start + one confirm press), which
caught all of them in play between ~+13 s and ~+25 s, then CONTINUE, GAME
OVER and title -- the same cycle the MAME oracle shows. Final count:
**97/97 start and play** on the 20260917 bitstreams; one data defect found
and fixed (NMK-30). Capture directory: 417 PNGs, see its `README.txt`.


## CRT Adjust replaces the H/V Shift trims (2026-09-18)

The two OSD sync trims (H Shift ±16 px, V Shift ±20 lines, moved inside
`video_retime`) are gone. In their place every core has a **CRT Adjust**
page built around rmonic79's
[MiSTer-CRT-Adjust](https://github.com/rmonic79/MiSTer-CRT-Adjust)
(`rtl/third_party/crt_adjust`, GPL-3.0-or-later, pinned in `deps.lock`):

  | control | range | mechanism |
  |---|---|---|
  | CRT Adjust | Off / On | Off = the native stream, wire for wire |
  | CRT H-Size | −16..+15 | DAC read rate in quarter-clock steps; HSync native |
  | CRT H-Position | −48..+48 | HSync moved N pixels, content anchored (`HPOS_SYNCSHIFT`) |
  | CRT V-Shift | −16..+15 | VSync moved N lines |
  | CRT V-Size | ±7 (Macross2 ±4), 3 lines/step | PVM: line retimer; Cabinet: native timing, photometric |
  | CRT V-Size Mode | PVM / Cabinet | |

Status bits 96–108 (the upstream glue's own numbers); "+" is picture
right/down, i.e. sync earlier — this project's convention and a CRT
sweep's physics; the upstream module labels the other way and
`rtl/crt_chain.sv` negates on the way in.

**Where it sits.** `video_retime → crt_vsize → crt_adjust → video_mixer`,
on the board's 15 kHz raster ahead of HQ2X/scandoubler and the rotation
framebuffer, and bypassed (wire-for-wire) whenever either of those is in
use. Raphero, which used to drive the mixer straight from its 40 MHz
`clk_sys` raster, gained the same `video_retime` stage as gunnail so the
chain gets a uniform pixel enable with enough clocks per pixel.

**Three things the modules could not know about this raster, all handled
in the glue or the retimer, all found by the Verilator harness
(`sim/rtl/crt_chain`, 16 cases: Off / On-at-zero bit-identity on both line
lengths, each control against its geometric expectation):**

1. *Line length changes with the game mode* (512 vs 384/448 px) while
   `crt_adjust`'s HSync shift register is sized by a parameter and derives
   a negative offset as `HTOTAL − N`. Built for the longer line; on the
   shorter one the difference is subtracted from the offset.
2. *VBlank phase.* `crt_adjust` samples VBlank at each HSync rise and applies
   it to the active window that follows. Our hires sync sits AFTER the
   active area (440 vs 28..411), so the native VBlank at the pulse still
   belongs to the row that just ended and the first active row was blanked.
   `video_retime` now also emits `vb_hs_r`, VBlank whose edges move to the
   end of the active area, which is right for the nominal pulse and for any
   H-Position shift that keeps the pulse out of the picture.
3. *VBlank latency.* The module emits each line one line late (ping-pong
   buffer) but passes VBlank through undelayed, so the LAST active row came
   out under an asserted VBlank and the mixer blanked it. The upstream glue
   never derives DE from `vb_out`; this mixer needs a VBlank, so the chain
   rebuilds the module's own one-line-later gate and hands that on.

**Geometry limits** (NMK-31): H-Size enlarge is cut at the next sync pulse
— hires +2 steps, lowres about +10; H-Position past the blanking puts the
pulse into the picture (hires +28 / −68). One native pixel of constant
offset while On.

**Clocks.** The Cabinet pipeline runs 8 sub-phases per pixel, so the video
PLLs doubled: `pll_video96` (Gunnail, Afega, Raphero: 8 MHz /12, 6 MHz
/16, 6144 clk per line) and `pll_video112` (Macross2: 8 MHz /14, 7 MHz
/16, 7168). 112 is forced by Macross2's two pixel rates (8 and 7 MHz need
a 56 k clock). The 96 MHz build had been tried before (NMK-27) and closed;
it was reverted then only because it did not explain that symptom.

**Timing, and the one fork.** The first builds put `crt_vsize`'s ring RAM
(then 52 × 384 × 24 = 47 M10K) output mux and the Cabinet 8×8 square in
one clock: −0.860 ns at 112 MHz (Macross2), +0.042 at 96 (Afega). One
pipeline register there, with the Cabinet phases moved one clock later
(needs ≥ 9 clocks per pixel; every mode here has ≥ 12), is the only
change to vendored code, documented in the file header and `deps.lock`.
The next worst path was the glue's own H-Position decode feeding the
module's 512:1 sync-tap mux combinationally (−0.23 ns at 96 MHz); the
decoded offset is static and is now registered. After that, the Cabinet
pipeline's integer square root — four chained compare-subtract steps in
one clock, 8.25 ns of data delay — was −0.06 ns at 112 MHz, so it became
four 2-step stages (phases 7..10; the module now needs ≥ 11 clocks per
pixel, the slowest mode here has 12). HQ2X's blender sits at 8.34 ns on
the same clock, i.e. 112 MHz is about as fast as this framework's mixer
goes; there is no headroom to spend there.

**The M10K trap (Macross2).** With the 52-line ring Macross2 came out at
28,424 ALMs against 17,936 the day before, with the scaler failing timing.
Its chain was small; the registers were in `hq2x_buf:buf1` (9,624),
`ascal` (10,682 vs 4,490 elsewhere) and the shadowmask (3,079): at 539/553
M10K, Quartus 17 had silently stopped inferring the framework's own RAMs
— no "uninferred" message, no balancing message, just registers in the
map report's entity table. Synthesis-only probes (8 min each) put the
threshold between a 46-line and a 32-line ring, so the V-Size range is a
per-core parameter: `VSIZE_MAX` 7 (46 lines) on Gunnail, Afega and
Raphero, 4 (28 lines) on Macross2. Check that table's `hq2x_buf:buf1`
row on any build that comes out heavier than expected.
Raphero's first build failed to ROUTE — hold-time fixing congestion,
because its `.sdc` grouped only `emu|pll|…` and the new video PLL was
treated as synchronous to `clk_sys`; the pattern is now `pll*` like the
other three. Final fit/timing (the `20260918` bitstreams; worst of setup
and hold over the core's own clocks):

  | core | ALMs | M10K | setup | hold | note |
  |---|---|---|---|---|---|
  | NMK16_Gunnail | 30,629 (73 %) | 520 / 553 | +0.851 | +0.242 | 96 MHz |
  | NMK16_Afega | 22,195 (53 %) | 464 / 553 | +0.822 | +0.246 | 96 MHz |
  | NMK16_Raphero | 24,005 (57 %) | 517 / 553 | +0.998 | +0.246 | 96 MHz, new retimer |
  | NMK16_Macross2 | 19,511 (47 %) | 524 / 553 | +0.113 | +0.252 | 112 MHz, seed 2 of six tried |

Macross2's 112 MHz is the framework mixer's ceiling — HQ2X's blender is
8.6 ns of the 8.9 ns period — and its margin is a seed choice (seeds 1,
2, 3, 5, 7, 11 gave +0.091, +0.113, −0.078, −0.145, −0.112, −0.093);
seed 2 is recorded in the `.qsf`. A re-seed is the tool if a later
change moves it, not more pipelining: nothing of this project's is on
that path.

**One more off-by-one, caught on the board.** The first V-Size captures
came back 383 pixels wide: `crt_vsize`'s per-line pixel counter saturates
at `LINE_PX − 1`, so a ring sized exactly to the 384-pixel line records
383 and the last column is lost in both V-Size modes. The harness had
measured the same (a 4596-clock DE width) inside a tolerance meant for
H-Size's pixel-period rounding; it now demands the exact width, and the
ring is 400 slots wide. A tolerance that covers two different effects
hides one of them.

**And one of mine, also caught on the board.** The first Cabinet capture
was blue-only: in splitting the square root I concatenated three 32-bit
function results into a 24-bit register, so only the blue channel's low
bytes survived. The harness had never checked a Cabinet pixel value
(it counted lines). It now drives a flat colour through every mode and
demands every DE pixel back byte-exact; the geometry checks alone were
worth nothing against a colour bug.

**Verification.** Verilator: 20/20 (16 geometry cases, 4 flat-colour
cases). `sim/rtl/video_retime_test` still 4/4 at the new clocks.

**Board** (native screenshots, i.e. the scaler's input; each setting is
its own core load with the bits written into `config/<set>.CFG`, the
tooling in the scratchpad `crt_cfg.py` / `crt_board_test.sh`):

  | set (layout) | Off | On at 0 | Cabinet +2 / −3 | PVM +2 | H-Size +2 | H-Pos +20 | V-Shift +8 |
  |---|---|---|---|---|---|---|---|
  | raphero (hires 384) | 384×224 | 384×224 | 384×230 / 384×215, colours as Off | 384×224 | 384×224 | 384×224 | 384×224 |
  | gunnail (hires 384) | 384×224 | 384×224 | 384×230 / 384×215 | 384×224 | 384×224 | 384×224 | 384×224 |
  | stagger1 (lowres 256) | 256×224 | **identical** to Off | 256×230 / 256×215 | **identical** | **identical** | **identical** | same screen, animation a frame apart |
  | tharrier (lowres 256) | 256×224 | **identical** to Off | 256×230 / 256×215 | **identical** | **identical** | **identical** | **identical** |

"Identical" is a byte-for-byte match of the whole frame on a static
title screen: on HDMI the scaler frames on DE, so H-Size (pixel
duration), H-Position and V-Shift (sync moves) are invisible there by
design and the content path is proven byte-exact; only V-Size shows,
as the active line count. The first two rounds on the board caught the
two defects above (383-wide V-Size frames; blue-only Cabinet), both
fixed and re-confirmed on raphero; the 384-wide sets are the ones the
ring-width bug touched, and the lowres sets never showed it. Macross2's
own layouts on its final (seed 2) bitstream: tdragon2 (hires) Off
384×224, Cabinet +2 / −3 384×230 / 384×215 with Off's colour balance,
PVM +2 384×224; powerins (the 448-px / 7 MHz line) 320×224, 320×230 /
320×215, 320×224 -- the ±4 list decodes as labelled. The final Gunnail
bitstream re-confirmed the same way on gunnail and tharrier. The
superseded 20260917 bitstreams sit in `/media/fat/crt_backup/` on the
board.

## Savestates (2026-09-18)

Every core has a Savestates OSD page (Slot 1-4, Save state, Load state;
F1/F5/F3/F4 load and Alt plus the same key saves on a keyboard; slot 2
moved from F2 to F5 because F2 is Service Mode, see NMK-32) on the MiSTer
savestate framework: the
CONF_STR carries `SS3E000000:40000`, so the firmware maps four 256 KB
slots at DDR3 0x3E000000, writes a slot to `savestates/` whenever its
control word's change counter moves, and presents the files again at the
next launch. `rtl/savestate/`:

  | file | role |
  |---|---|
  | `savestate.sv` | the engine: parks the machine, streams the image to/from the slot (64-bit DDR words, 4 x 16-bit core words each), control word `{size in 32-bit words, counter}` |
  | `ss_m68k_park.sv` | parks fx68k without touching it: level-7 interrupt, vector 31 substituted on the bus, a 52-byte monitor served from a bus overlay at an unmapped address (0x1E8000 on every board here) pushes D0-D7/A0-A6 on the game's stack, records SSP/USP, spins on RESUME, RTEs |
  | `ss_z80_park.sv` | parks T80 the same way with NMI and a 93-byte monitor overlaid at 0x0066 (armed only by the NMI entry fetch); IM is tracked by snooping ED 46/56/5E fetches, IFF2 through LD A,I |
  | `savestate_ui.sv` | OSD/keyboard front end and the info messages |

The TLCS-90 is ours, so it freezes at an instruction boundary on
`ss_freeze` and exposes its registers on a word bus (`tlcs90.sv`,
`nmk004_periph.sv`, `nmk004_core.sv`, `nmk_prot_core.sv`); the
peripheral timers stop while frozen. `nmk112.sv` and
`seibu/seibu_sound.sv` got the same small bus.

Each core exposes its whole state as a flat array of 16-bit words
(`ss_addr`/`ss_rdata`/`ss_wr`/`ss_wdata`, the map is in the port comment):
main RAM, VRAMs, palette, scroll RAMs, the sound RAMs, the MCU images,
the FM register shadow, and a block of registers. While `ss_active` the
CPU-side RAM ports belong to the engine (hiscore/cheats and the
protection MCU are held off), which is why no third RAM port -- and no
extra M10K copy -- was needed. The FM chips (jt03/jtopl2/jt51) are not
touched: every register write is mirrored into a 512-word shadow, and a
load replays it into the chip (key-on registers as key-off). The OKIs
are not restored (NMK-32).

Sequencing: a request waits for the next VBlank edge, raises
`ss_freeze` (68000 level-7 + monitor, Z80 NMI + monitor, TLCS-90 hold;
`ss_frozen` when all report), reads the slot's control word, transfers
the image, writes the control word (save) or runs the FM replay (load),
then releases at the next VBlank edge so a save and a load resume at the
same frame phase (a load waits two further frames first, so the sprite
DMA has refilled the video's two-stage sprite buffer from the restored
RAM -- the buffer is not part of the image). Any CPU that will not park within ~100 ms (in reset,
halted, OSD-paused -- pause is masked during an operation for that
reason) aborts the operation with "Savestate failed".

Two traps, both found on the board after every simulation had passed:

1. **The overlay must outlive the bus cycle that fetches the RTE / RETN.**
   The first version switched the 68000 overlay off on the clock that saw
   the RTE fetch begin. fx68k keeps capturing the data bus on every phi2
   until the cycle ends, so the CPU latched the unmapped 0xFFFF instead of
   0x4E73, took a line-F exception at 0x1E8034 and landed in the game's
   own exception handler (`bra *` at 0x136 on stagger1, error code on the
   sprite layer). Seen as "the game freezes after any save/load"; the
   probes that found it were a debug bitstream reporting the 68000's
   PC / IACK activity through OSD info popups (captured on the analog
   output), and a savestate of the frozen machine, whose supervisor
   stack held the exception frame `SR 2700, PC 001E8034`. The overlay
   enable is now a register that only changes while ASn is high, and
   `left` is set when the RTE fetch cycle has ended. T80 latches DI late
   in its M1 cycle, so the Z80 side had the same defect at the RETN and
   the same fix (overlay off once `mreq_n` is high again).
2. **Async-read arrays behind a muxed address become flops.** The TLCS-90
   RAMs (`nmk004_core.sv` 2 KB + 256 B, `nmk_prot_core.sv` 512 B) are
   read combinationally; Quartus had been absorbing the CPU's address
   register into an M10K. Adding a second read port for the engine, and
   then sharing the port through a combinational address mux, both
   turned them into 16k+ flops (+14k / +8k ALMs, NMK16_Gunnail did not
   fit). The port is shared AND the address is registered in the
   hardware build (`USE_CEN=1`), so the arrays infer as M10K again
   (+0.8k ALMs over the pre-savestate bitstream).

Verification: `sim/rtl/gunnail_hs` with `TB_SS_SAVE=N TB_SS_LOAD=M`
saves at frame N, loads at frame M and compares the 20 frames rendered
after each pixel for pixel (the two must be identical: after the load
the machine replays exactly what it did after the save). Run on
hachamf (protection MCU + NMK004, hiscore active), tharrier (Z80 +
YM2203 + the MCU simulation) and mustangb (the Seibu Z80/YM3812 board).

## High scores did not persist (NMK-33, 2026-09-19)

Reported on Thunder Dragon 2: set a score, Save Scores, reset or reload,
scores gone. On the board the game's `config/nvram/….nvm` was a 00/01 byte
pattern (a real table starts with the 0x18 marker: nine 12-byte entries,
BCD score at +8), and its timestamp matched the moment another core was
loaded. The chain, from the firmware sources (`menu.cpp` `MENU_SAVE_CHECK`,
`support/arcade/mra_loader.cpp` `arcade_nvm_save`) and `hiscore.v`:

1. `hiscore.v` reacts to every OSD_STATUS rising edge -- the menu, an info
   popup, our synthetic Save Scores edge -- by comparing game RAM with its
   buffer, and if anything differs it copies RAM into the buffer and raises
   `ioctl_upload_req`. Nothing in that path looks at its `reset` input.
2. With High Scores Off (the default since NMK-24) the top holds the module
   in reset and gates its pause and RAM-port access, so the "RAM" it reads
   is bus noise: always different, always "changed", noise into the buffer.
3. The upload flag is sticky in `hps_io` until the firmware reads it, which
   it does only on entering the OSD main menu or on a core switch. Then it
   pulls the buffer through the upload port and writes the file. So the
   damage lands later, when the user opens the menu again or loads the next
   core, over a file that may have been saved correctly while the option
   was On.

Fix (all four tops): `hs_active = hs_enable & ~hs_hold` gates both the
module's OSD_STATUS input and its upload request, so an Off module can
neither extract nor ask for a save; Save Scores and Reset Scores are greyed
(`dA`, menumask bit 10) while High Scores is Off.

Verified on the board with the option On, on the pre-fix bitstream (the On
path was never the problem): the first OSD open after a fresh core load
writes the real default table; a distinctive score patched into the file
(5550800) shows in the game's table after a reload; and -- the case the
earlier verification had skipped, defaults compared with defaults -- a
CHANGED score, injected into RAM by loading a patched savestate (7770000,
read back from a second savestate), is extracted by the autosave on the
next OSD open, written to the file, and shows as the HUD's HIGH after a
reload. Trap on the way: `.ss` files are read into DDR only at core start,
so a patched file must be followed by a core reload before F1 loads it.

Follow-up the same day: Rapid Hero "frozen on the high-score entry screen
with garbage". Its `.nvm` dated 09-17 was one of the files the old bug had
written (first byte 0x00 where the hiscore.dat entry demands 0x01, last
0x74 for 0x70), and the now-correct module restored it into the game's
table; putting that file back reproduced the frozen garbage screen, a clean
save on the shipped bitstream matched MAME's default table byte for byte
(a Lua dump of 0x1FE601..0x1FE65B at frame 900). `hiscore.v` gained a
validation pass (states SM_VAL*, a documented fork change like `dpram_hs`):
before the restore it walks the dump and compares each entry's first and
last byte with the config's start/end values; a mismatch discards the dump
(`downloaded_dump` cleared) so nothing is written and the next OSD open
saves the game's own table. `sim/rtl/gunnail_hs` gained `TB_HS_DUMP=<file>`
to feed an alternative dump, but the harness never reaches the restore
(hachamf's boot RAM test outlasts the run, the hs_write counter stays 0),
so the proof is the board: the bad Rapid Hero file boots to a normal attract
and is rewritten with the default table on the first OSD open; a valid file
patched to 155080 restores and shows as the HUD's HIGH; Thunder Dragon 2
with its garbage file boots clean and with the 7770000 file restores.

## Direct-video menu split and an in-core Flip screen (2026-09-19)

Three OSD changes, all four rbfs, on top of `9d29afa`:

- **Scandoubler Fx and Orientation are hidden under direct video**, and
  **CRT Adjust only exists there**: a new menumask bit 11 carries
  `direct_video`, the Scandoubler line is `HB...`, the CRT Adjust page and
  its five items `hBP3...` (the firmware parses the H/h prefixes before the
  `P` page check -- `menu.cpp` -- so a page header hides like any item, and
  `user_io_status_bits` maps `'B'` to 11). Hidden means inert as well: `fx`
  is forced to 0 and `crt_on` gated with `direct_video`, so a value saved
  on the other path cannot act unseen. The framework's own
  `forced_scandoubler` still applies under direct video.
- **Flip screen is offered for every game on both paths.** Over HDMI it is
  still screen_rotate's framebuffer flip. Under direct video, where that
  path does not exist, each core has a new `osd_flip` input XORed into the
  board's own flip (`flip_screen_reg` bit 0, or both Afega DIP axes) --
  the readback-coordinate mirror NMK-21 built for the Flip Screen DIP, so
  it also steers `video_macross2`'s prefetch lookahead. The top drives it
  as `status[17] & direct_video`. That covers tharrier, whose `flipscreen_w`
  is commented out in MAME's map, so its DIP does nothing anywhere.

**Board proof (DE10-Nano, `direct_video=1`).** The native `screenshot`
command still works under direct video (the scaler samples the stream: 298
px wide at 15 kHz, a clean line-doubled 384x448 with `forced_scandoubler=1`),
which is the comparison path; the capture box cannot lock to 15 kHz and
shears at 31 kHz, but the sheared frames are legible enough to read the
OSD. With the game paused from the OSD so both shots are the same frame,
Flip screen on vs off: Thunder Dragon 2 **rot180 = 0.00 mean abs diff**
(unrotated 61.5, single-axis mirrors 30-61), Task Force Harrier **0.00**
(unrotated 78.6). Direct-video OSD: Aspect ratio, Flip screen, CRT Adjust,
DIP Switches, Pause, Scores, Savestates, Cheats, Reset. HDMI OSD
(`direct_video=0`): Aspect ratio, Scandoubler Fx, Orientation, Flip screen,
... with no CRT Adjust page. Two harness traps on the way: the OSD cursor
returns to the top item every time the menu is reopened (a second "toggle"
landed on Aspect ratio), and `tb_tdragon2_hw.cpp`'s PPM name buffer was 64
bytes, so an absolute `TB_PREFIX` silently truncated to a path that does not
exist and no frame was written (now 512). `sim/rtl/tdragon2_hw` gained
`TB_OSD_FLIP=1` (top-level `osd_flip` port); an unflipped and a flipped run
compared frame by frame is the sim-side check.

**Same day, second cut: every output, not just direct video.** The analog
I/O board's VGA is the core's VGA_* stream whether or not the HDMI scaler
is watching it, and the core cannot tell which monitor is connected, so
gating CRT Adjust and the in-core flip on `direct_video` left the I/O-board
path without either. Now `osd_flip = status[17]` on every path and
screen_rotate's flip input is tied off (the `status[17]` term left
`fb_rotating`, so Flip no longer forces the framebuffer on over HDMI and the
scandoubler / CRT chain stay usable with it; Vert + Flip composes to the
other Vert), and the CRT Adjust page is plain `P3` again with `crt_on`
ungated. Only Scandoubler Fx and Orientation stay hidden under direct video
(menumask bit 11). Board proof on the HDMI path (`direct_video=0`) below.
Board proof, HDMI path (`direct_video=0`, tdragon2 with its saved Vert 270
orientation, game paused from the OSD): Flip screen on vs off native
screenshots (the VGA_* stream the scaler and the I/O board both take) are
an exact rot180, **0.00 mean abs diff** (unrotated 42.2, single-axis
mirrors 34-39); the OSD lists Aspect ratio, Scandoubler Fx, Orientation,
Flip screen, CRT Adjust, DIP Switches, Pause, ... All four cores rebuilt
and pass timing first try (Macross2 +0.152 ns on seed 11, Gunnail +0.552,
Raphero +0.480, Afega +0.551).

Later the same day: the Aspect ratio entry joined Scandoubler Fx behind
the direct-video hide (`HB`) on all four tops -- it only steers the scaler's
VIDEO_ARX/ARY, which direct video never consults.
