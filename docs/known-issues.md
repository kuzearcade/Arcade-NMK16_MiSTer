# Known issues and areas for improvement — released cores

Tracked list for the four RBFs shipped in `releases/` (`NMK16_Macross2`,
`NMK16_Raphero`, `NMK16_Gunnail`, `NMK16_Afega`). One entry per issue with a stable ID; update the
**Status** line in place rather than deleting entries, so the history
stays readable. Details and evidence for each live in
`docs/hw-bringup.md` (section named in **Ref**). Started 2026-09-10.

Status values: `open`, `in progress`, `fixed (unreleased)` (fix committed,
RBF not yet rebuilt/shipped), `fixed`, `wontfix` (with reason).

Severity: `bug` (behaviour differs from MAME/board in a way a player can
notice), `limitation` (known, documented gap in fidelity), `gap` (works,
but not proven), `infra` (build/test/doc health).

---

## Cross-core

### NMK-1 · Sprites display one frame late
- **Cores:** NMK16_Macross2, NMK16_Raphero, NMK16_Gunnail · **Severity:** limitation · **Status:** not a bug (measured 2026-09-10 — the core matches MAME and the PCB exactly)
- **Ref:** "Lines through moving sprites, and flicker" (with its dated correction)
- The premise was that MAME/the board show the DMA'd table on the
  *next* frame while the whole-plane renderer shows it a frame later.
  Both halves were wrong. MAME (`nmk16_v.cpp`) keeps two copies —
  `sprite_dma()` does `old2 <- old <- mainram` at line 242, with the
  comment "2 buffers confirmed on PCB" — and every shipped game's
  `screen_update_macross` draws `old2`, rendered at VBOUT (240) before
  that frame's DMA: frame *j* shows the table from DMA *j-2*. A
  Verilator-only tag in `video_macross2.sv` (`SPRLAT`, numbering each
  DMA and carrying it through snapshot, pass and swap) reports the core
  at lag 2 on 59/59 steady-state frames — identical. Then a direct
  frame comparison (sim `TB_DUMP_PPM` vs MAME snapshots taken at exact
  frame numbers by a Lua `frame_done` hook) shows sim frame *S* equal to
  MAME frame *S-3* with **0 differing pixels** on half the frames and
  126-141 px on the rest (see NMK-16), where one motion step is
  3,000-4,000 px. The earlier "94.7% at the same index" figure is what
  this same table gives at an off-by-one alignment (2,932 px = 96.6%),
  i.e. the old comparison was misaligned by one frame — MAME's `-str`
  is *seconds*, not frames, so the index pairing was empirical.
- No line-buffer renderer is needed; NMK-9/NMK-10's budget concern for
  it is moot.

### NMK-2 · HSync/VSync placement is an untuned placeholder
- **Cores:** all three · **Severity:** limitation · **Status:** closed (2026-09-11 — the nominal placement with the H/V Shift trims in place was reported ideal on CRT equipment; nothing to fold in). **2026-09-18: the H/V Shift trims were REPLACED by the CRT Adjust page** (`rtl/crt_chain.sv` around rmonic79's MiSTer-CRT-Adjust: H-Size, H-Position, V-Shift, V-Size) — the nominal sync placement described below is unchanged and is what "CRT Adjust Off" outputs; see NMK-31 and `docs/hw-bringup.md` "CRT Adjust".
- **Ref:** "H Shift / V Shift options (sync-position trims for CRT users, NMK-2)"
- Scaler locks and reports 384x224 @ 56.2 Hz; sync *position* has never
  been tuned against a reference (real board sync timing isn't
  documented anywhere this project has sourced). Cosmetic on HDMI;
  matters more for direct/analog video users.
- Each core now has `H Shift` (±16 px, 2-px steps) and `V Shift`
  (±20 lines) OSD trims that move the sync pulses inside blanking with
  the picture (DE) fixed. H's 0 is the original placement. V's range
  was widened from +4/−8 to ±20 the same day, which required
  re-centring the nominal vsync in the 54-line vblank (row 264 instead
  of the original 244, which had only four blank lines before it); the
  original placement is exactly `V Shift +20`. On real CRT equipment
  the shipped nominal placement (H 0 / V 0, i.e. hsync at 440 and
  vsync at row 264 of the 512x278 raster; the same relative positions
  in the 7 MHz powerins mode) was reported ideal, so the constants stay
  as they are and the trims remain available for individual monitors.

### NMK-3 · Residual TLCS-90 register divergence vs MAME (NMI phase)
- **Cores:** NMK16_Gunnail, NMK16_Raphero (shared `tlcs90.sv`) · **Severity:** gap · **Status:** closed — characterized as a benign boot-phase timer phase offset (2026-09-10)
- **Ref:** "Fifth pass: the residual is a 3-tick Timer-1 phase offset from boot"
- The "port-toggle byte" is `$009C` in the NMK004 boot ROM's Timer-1
  handler — `ld a,($FF80); xor a,$08; ld (P4),a`, a heartbeat that
  flips P4.3 every tick — so a mismatch there means one side has taken
  one more T1 interrupt. It was never the NMI: the NMI handler only
  reloads the watchdog countdown, and MAME gates NMI on IF exactly as
  the RTL does. Counting T1 entries in both register traces: steady-
  state period identical (median 40,316 vs 40,320 cycles, 198-199/s on
  both), but the RTL loses one tick in second 1 and two in second 2
  of the boot phase and then stays exactly 3 behind for the rest of
  the trace (cumulative MAME−RTL: 0,1,3,3,3,…). Three is odd, hence
  the parity flip. The offset comes from where the timer starts
  relative to the 68000 boot handshake (first tick 0.5611 vs 0.5566 s;
  the previously-noted boot poll-loop iteration difference) — the same
  cross-CPU-timing class already accepted for mustang, now measured.
- Consequence: the host's "play track" commands (`00`, `10`, same
  bytes, same 12.5 ms spacing on both sides) land on different ticks
  relative to the sequencer, so at one tick the RTL's command queue
  holds 2 where MAME's holds 0 (`$0201`: B′ ← ($FF22) is the queue
  count — the "BC′ 0002 vs 0000" the trace shows). From there the two
  run the same program one tick (~5 ms) apart, so register-exact
  comparison stops being the right yardstick; the semantic ones are:
  the track-start routine `$0A63` executes 36 times on both sides,
  YM instrument writes match to 0.1% over 90 s, band correlation 0.968.
  Nothing left to fix here. Re-traced on the final core (after the
  SET/RES `b,g` writeback fix): byte-identical instruction stream,
  same 2,791 Timer-1 entries, same 3-tick offset — that fix touches
  nothing GunNail's firmware executes.

### NMK-17 · Timer-1 "long-mode period" ~0.1% shorter than MAME's — not a timer difference
- **Cores:** NMK16_Gunnail, NMK16_Raphero (NMK004 / bare TLCS-90) · **Severity:** gap · **Status:** closed — explained (2026-09-10)
- **Ref:** "Fifth pass…" (addendum); `nmk004_periph.sv` `+define+TIMER_TRACE`
- Found while characterizing NMK-3: with partial intervals excluded,
  the free-running mode agrees to 0.01 cycles (40,319.99 vs 40,320.01 =
  8 × 16 × 315, the boot ROM's 16-bit T0/T1 setup) while the boot
  phase's ~113k-cycle Timer-1 intervals were 81 cycles shorter on the
  RTL (113,347 vs 113,428). Tracing every TREG/TCLK/TMOD/TRUN write
  (`TIMER_TRACE`) shows the boot phase is not a timer mode at all: from
  0.57 s the sound program stops the timers, rewrites TMOD=04 / TCLK=aa
  / TREG0..3 and restarts with TRUN=23 every ~14.1 ms, so each interval
  is one 40,320-cycle hardware period plus ~73k cycles of software
  between restarts (the game's own program also uses T0/T1/T2 as
  one-shot delays, TRUN 27→25→21→20→27, in its first 0.05 s). The
  hardware part is identical by the free-running measurement; the 81
  cycles sit in the software part — 0.11%, the CPU core's known
  per-instruction cycle-cost residual against MAME's TLCS-90 cycle
  table (cf. 2/7779 on mustang). Restart semantics were checked too:
  both models reset the count and prescaler phase on a TRUN start (the
  RTL's free-running ÷8 base gives 0..7 cycles of start jitter, mean
  3.5). Nothing to fix in the timer; the cycle-cost residual is
  inaudible and already documented.

### NMK-4 · TLCS-90 standalone self-tests were silently not running
- **Cores:** NMK16_Gunnail, NMK16_Raphero (+ every sim-only TLCS-90 game) · **Severity:** infra · **Status:** fixed (unreleased — harness only, no RBF change)
- **Ref:** this file; `sim/rtl/tlcs90/`
- All seven opcode self-tests (`banktest`, `blocktest`, `rldtest`,
  `muldivtest`, `ldarcallrtest`, `switest`, `extest`) and the base `run`
  target failed with every result reading `0x00`. Root cause: `tlcs90.sv`
  gained a `cen` clock-enable input for NMK16_Raphero's 14 MHz path; the
  NMK004/protection wrappers tie it high, but the eight raw-module
  testbenches never drove it, so Verilator left it 0 and the CPU never
  stepped. Fixed 2026-09-10 by setting `top.cen = 1` alongside reset in
  each testbench; all eight pass, plus `run-irqtest`/`run-nmk004`.
- **Follow-up (open, see NMK-5):** none of these tests cover the two
  bugs found via register tracing.

### NMK-5 · No regression test for the XCF-on-INC/DEC and SET/RES-on-register fixes
- **Cores:** NMK16_Gunnail, NMK16_Raphero · **Severity:** infra · **Status:** fixed (unreleased until the NMK16_Raphero/Gunnail RBF rebuild lands — see below)
- **Ref:** "Fourth pass…"; `sim/rtl/tlcs90/gen_flagtest_rom.py`, `tb_flagtest.cpp`, `make run-flagtest` / `make run-selftests`
- Added 2026-09-10: nine checks covering XCF recompute on 8-bit
  INC/DEC (set on zero, cleared on non-zero, CF preserved), INCX/DECX
  chaining in both the fires and must-not-fire directions on a memory
  pair, and SET/RES `b,g` register writeback for `g=A` *and* `g=B/C`.
- **Writing the test found a third bug:** the first GunNail fix wrote
  the SET/RES `b,g` result back to A unconditionally. That is right for
  prefix `0xFE` (`g=A`, the only form GunNail's firmware uses) and wrong
  for `0xF8..0xFD` (`g=B..L`) — MAME's decode is
  `R8( 2, b0 - 0xf8 )`, i.e. the prefix byte's own register, which the
  RTL already loads into `r2`/`val2` but was not writing back to.
  Fixed in `tlcs90.sv` (`a_or_r8_write(r2[2:0], rv)`). Negative
  controls: the pre-fix RTL fails 6/9 checks, the write-to-A RTL fails
  exactly the two register-writeback checks, current RTL passes all
  nine plus the other eight self-tests. No shipped game is known to
  execute `set/res b,g` with `g≠A`, so no audible/visible change is
  expected — the RBFs are rebuilt so `releases/` matches the RTL.

### NMK-21 · Flip Screen DIP did nothing on any core
- **Cores:** all four · **Severity:** bug · **Status:** **fixed and confirmed
  on hardware 2026-09-14** (three separate defects — a dropped register, a
  backwards prefetch, and an unimplemented Afega mechanism)
- The games read their Flip Screen DIP and write bit 0 of the flipscreen
  register (`nmk16_v.cpp`'s `flipscreen_w` -> `flip_screen_set` +
  `m_spritegen->set_flip_screen`). Every core decoded that write and latched
  it into `flip_screen_reg` — and **nothing ever read that register**.
  `video_macross2.sv` had no screen-flip input at all (`spr_flip_en` is the
  unrelated per-sprite attribute flip). So the DIP was wired correctly all
  the way to the 68000 and then dropped on the floor.
- Confirmed the chain is intact up to that point by tapping MAME's 68000
  writes: tdragon2 writes `0x100014 = 0000` with the DIP off and `0001` with
  it on (566 times over 600 frames — re-asserted per frame); gunnail writes
  `0x080014` once at boot, `0000` vs `0001`.
- **What flip actually is, measured rather than assumed:** MAME flips the
  tilemaps and mirrors the sprite coordinates internally, but for a
  full-screen window the net result is exactly a 180-degree rotation of the
  visible area. tdragon2 frame 600 with the DIP on is bit-identical to
  rot180 of the same frame with it off — 0 of 86,016 pixels differ, where a
  vertical-only mirror differs by 57,822 and a horizontal-only by 21,854.
  gunnail agrees on 229 of 260 frames, the other 31 being the boot frames
  *before* its single register write lands.
- Fixed by mirroring the readback coordinates in each core
  (`rd_x_flip`/`rd_y_flip` feeding `video_macross2`), which reproduces MAME
  by construction and leaves the tilemap/sprite/prefetch pipeline untouched.
  The mirror is blanking-safe: off-screen positions arrive >= the visible
  size and the modular subtraction keeps them there. `vandyke`/`vandykeb`
  take the inverted sense (`vandyke_flipscreen_w` calls `flipscreen_w(~data)`).
- **The same mirror now serves the OSD's Flip screen on every output**
  (2026-09-19): each core has an `osd_flip` input, XORed into the board's
  flip (both Afega axes), driven straight from the status bit; the
  framework's framebuffer flip (screen_rotate) is tied off. So the option
  reaches the analog I/O board's VGA and direct video, which the framebuffer
  flip never did, no longer forces the framebuffer on over HDMI (the
  scandoubler and CRT Adjust keep working with it), composes with a Vert
  orientation as the other Vert, and works for every set, including
  tharrier, whose map has `flipscreen_w` commented out in MAME, so its DIP
  does nothing on the real board either.
- Verified in the reference sim against MAME for both DIP settings:
  tdragon2 194 of 211 frames pixel-exact, gunnail 69 of 85 — every
  non-exact frame a blank boot-lag frame (`sim nonblack 0`), and the
  statistics *identical* with the DIP on and off, so turning flip on costs
  nothing in fidelity.
- **Do not measure "RTL flip == rot180(RTL no-flip)" and call it
  verification.** In the reference sim the only thing the flip bit does is
  drive this mirror, so that identity holds by construction whatever the
  rest of the pipeline does — it was reported as "211/211 frames" in an
  earlier draft of this entry and is worthless. The load-bearing numbers are
  RTL-vs-MAME and hardware-path-vs-reference-path, both below.
- `tdragon2_core.sv` gained a `SIM_DSW` parameter (as `gunnail_core.sv`
  already had) so a HW_ROMS=0 reference sim can drive the DIPs at all;
  without it `sel_dsw1` reads a hardcoded 0xFFFF and no DIP-selected
  behaviour can be exercised.

#### NMK-21b · …and the first fix broke the picture on real hardware only
The coordinate mirror above is correct and is invisible to the reference
sim, but it inverted an assumption the **hardware** tile fetch depends on.
`video_macross2.sv` prefetches tiles for the pixel 16 ahead of the one being
drawn (`tile_prefetch_byte`, PF=16 — see NMK-16). That lookahead was a fixed
`rd_x + 16`. With the raster mirrored, `rd_x` counts **down**, so `+16`
pointed 16 pixels *behind* the beam: every prefetch fetched a tile already
drawn, and every drawn pixel missed. The board showed vertical striping; the
HW_ROMS=0 sim, which has zero-latency `$readmemh` arrays and no prefetch at
all, showed nothing. Fixed by making the lookahead direction-aware:

```systemverilog
wire [8:0] x_look = flip_screen ? (rd_x - 9'd16) : (rd_x + 9'd16);
```

The 9-bit wrap stays symmetric — unflipped, the pre-line blank `rd_x`
496..511 gives `x_look` 0..15; flipped, the mirrored 399..384 gives 383..368,
the flipped line's own first pixels, fetched just as early. `video_macross2`'s
`flip_screen` input therefore means the **horizontal** axis specifically: it
only steers this lookahead, and a vertical mirror just reorders whole lines.

How it was found, after a long detour: `DBG_MISS_PAINT` reported 0 BG-miss
and 0 TX-miss pixels under flip, and a coordinate dump showed `rd_x_flip`,
`tx_line_x` and `bg_line_x` **identical** in both paths, which looked like the
fault had to be downstream of the tilemaps. It was not — the cache was
hitting, on the wrong entry. What settled it was widening the dump to carry
the *data* alongside the coordinates: the TX ROM byte (`fgtile_rom_byte`),
the VRAM word travelling with it (`tx_vram_use`) and the resulting palette
nibble, logged per pixel on one scanline in both paths and diffed
frame-by-frame. **Dump the value, not just the address** — a cache that
serves stale data from a correctly-computed address is invisible to an
address-only trace, and `hit` flags cannot see it either.

Two traps in that harness, both of which wasted time:
- `tb_tdragon2_hw.cpp` opens its dump file *after* the multi-minute ioctl
  ROM-download loop, so short runs produce an empty (or stale) file that
  looks like broken instrumentation. Check the file's **format**, not just
  its existence, before concluding the probe is dead.
- Verilator `--public-flat-rw` makes the hardware build roughly 10x slower.
  Add explicit `output` ports to `tdragon2_hw_top.sv` instead.

The probe itself is committed (the `TB_XDUMP` blocks in `tb_tdragon2.cpp` /
`tb_tdragon2_hw.cpp` and the `dbg_*` ports on `tdragon2_hw_top.sv`), so the
dumps are regenerable and none was kept — they run to several MB. Write them
as `TB_XDUMP=<name>.xdump`: that extension is gitignored, where a blanket
`sim/rtl/*/*.txt` rule would wrongly cover the tracked
`sim/rtl/powerins_*/cmp_*.txt`.

#### NMK-21c · Afega boards flip from the DIP bus, not from a CPU write
`afega_map` has **no `flipscreen_w` at all**, so `flip_screen_reg` is never
written and the fix above does nothing for that family.
`afega_state::video_update` reads the DIP word live every frame instead, as
two independent axes:

```cpp
flip_screen_x_set(BIT(~m_dsw_io[0]->read(), 8));   // horizontal
flip_screen_y_set(BIT(~m_dsw_io[0]->read(), 9));   // vertical
```

Always bit 8 = X and bit 9 = Y regardless of which one that port set happens
to *label* "Flip Screen" — `grdnstrm` names bit 9 Flip and bit 8 Mirror,
`grdnstrk` names them the other way round. Implemented in `gunnail_core.sv`
as `flip_x`/`flip_y` driving `rd_x_flip`/`rd_y_flip` separately, gated to the
seven game ids whose machine config keeps `screen_update_afega`:
`G_STAGGER1`, `G_REDHAWK`, `G_GRDNSTRMK/J/G`, `G_REDFOXWP2/A`. The sets on
`screen_update_firehawk` (grdnstrm, grdnstrmau, firehawk, spec2k),
`screen_update_redhawki`, `screen_update_redhawkb` and
`screen_update_bubl2000` (popspops, mangchi, bubl2000, hotbubl) read no DIP
in MAME and correctly ignore it here too.

**Deliberate divergence from MAME:** MAME flips only the tilemaps on these
boards and leaves the sprites in place (the `grdnstrm` GAME line says
"flip-screen doesn't work on sprites for all sets"). That reads as a MAME
limitation rather than board behaviour, so this core mirrors the whole
composed output, as the other three families already do. Measured on
grdnstrmk against MAME frame 600:

| | differing pixels (of 57,344) |
|---|---|
| our unflipped vs MAME unflipped | **0** |
| our Y-flipped vs MAME Y-flipped | 5,038 |
| MAME Y-flipped vs Ymirror(MAME unflipped) | **5,038** |

i.e. the entire difference is the sprite set MAME declines to mirror, and
nothing outside it. Our sim frame 598 corresponds to MAME frame 600 (the
neighbours differ by ~1,000 px; only 598 hits zero).

#### Verification on the DE10-Nano (2026-09-14)
Two boot-to-attract runs per game, DIP off and on, compared as
`flipped == rot180(unflipped)` on native `screenshot` PNGs (**not** the
capture box — its downscale hides pixel differences):

| core | game | exact matches | frame content |
|---|---|---|---|
| NMK16_Macross2 | tdragon2 | 9/11 | demo, ~80k lit px |
| NMK16_Gunnail | gunnail | **10/10** | demo, ~80k lit px |
| NMK16_Raphero | raphero | 8/10 | demo, ~80k lit px |
| NMK16_Afega | grdnstrmk, X axis | **8/8** | demo, ~55k lit px |
| NMK16_Afega | grdnstrmk, Y axis | 7/8 | demo, ~55k lit px |

Non-matching frames are attract-animation drift between separate boots, not
geometry: on the one grdnstrmk Y miss the flipped frame differs from
`Ymirror(off)` by 5,617 px while the competing hypotheses differ by 25,000+.
Regression controls: grdnstrm (the no-flip Afega set) stays byte-identical
with the DIP on, and gunnail is unaffected by the shared `gunnail_core.sv`
edit. Corroborated in simulation — hardware path vs reference path under
flip, tdragon2 frames 210-390 sampled every 10, **19/19 pixel-exact** (all
title-screen frames; the sim's attract had not reached the demo, so the
sprite-and-scroll evidence for that core is the board captures).

- **Harness trap that faked a null result:** MiSTer reads DIP overrides from
  `config/dips/<mra name>.dip`, **not** `<setname>.dip`. The stale
  `tdragon2.dip` left over from the 2026-09-09 .mra rename was being ignored,
  so the first "flipped" run came back byte-identical to the unflipped one
  and looked like the core still dropping the DIP.
- Earlier readings in this entry that the x_look fix superseded — "0 of 31
  non-blank frames equal rot180", "ROM CHECK text renders at the unmirrored
  x" — were taken against the pre-fix build and no longer describe this RTL.
  A related retraction: an intermediate "68/99 frames exact" was vacuous
  because all 68 were blank boot frames. **Always report the non-blank count
  alongside any frame-match statistic.**

### NMK-22 · The V-PROM was compiled into the bitstream
- **Cores:** all four · **Severity:** bug (redistribution) · **Status:** **fixed
  and swept on hardware 2026-09-15**
- `nmk_irq.sv` read its scanline-timing V-PROM with `$readmemh` at synthesis,
  so every shipped `.rbf` carried 256-2304 bytes of arcade PROM dump, and the
  Quartus build needed locally generated `roms/*_vtiming.hex` that could not
  be committed. A clone therefore could not build, and the distributed
  bitstreams contained ROM data.
- Now streamed like every other ROM: each `.mra` carries the PROM as its own
  **`<rom index="1">`** region and the core writes it into `nmk_irq` from
  `ioctl_download`. Index 1 has its own address space, so **no SDRAM region
  base moves** — the constraint that makes adding a region to index 0
  dangerous (see NMK-17). 48 of the 97 sets get a region; the other 49 are all
  `irq_hacky` boards that read no PROM, verified set by set.
- **Adding a write port turned the array from a constant into a RAM, so the
  read had to become registered** — an asynchronous read would have cost 4096
  flops. NMK-10 for the fourth time. The sample now runs off a one-cycle
  delayed `line_start`, which is safe because `line_start` is
  `ce_pix & (hcount==0)`, exactly one cycle wide, and `vcount` is already the
  new line's value at that edge. The fit confirms it: **M10K +3 and ALMs
  slightly DOWN on every core**, which is what a real block RAM looks like.
- **ssmissin/airattck/airattcka needed a transform, and the recipe for it had
  been lost** — the baked table was built by an undocumented one-off step. It
  was recovered by analysis: `ssm-pr1.114` (and `82s147.uh6`, same CRC
  ed0bd072) is a **half-populated 512-byte dump of a 256-byte device** in
  which every 32-byte block with address bit 5 set was never programmed and
  reads 0x00. The real table is `table[i] == dump[{i[7:5], 1'b0, i[4:0]}]` —
  exact for all 256 entries, with all 256 skipped bytes zero. `gunnail_core`
  originally dropped the hole blocks and compacted the address **on load**
  (`vprom_halfpop`) -- which turned out to be wrong, because `game_sel` (from
  ioctl index 254) arrives *after* the PROM streams, so the gate was 0 and the
  raw dump went in. **Now compacted at read time in `nmk_irq` (`halfpop`)** --
  see NMK-29. An `.mra` cannot express a transform, so it belongs in RTL.
- **Verified before building**: the whole load path was modelled off-board —
  extract each PROM from the zips its `.mra` actually names, push it through
  the RTL's address logic — and compared against the tables the bitstream used
  to bake in. **48 of 48 reproduce byte-for-byte, 0 failures.** That also
  proved the zip lists cover the clones that inherit a parent's PROM.
- **Swept on hardware**: all 97 `.mra` loaded one at a time, each given a
  settle, a screenshot, an injected coin-coin-start and a second screenshot.
  **97/97 boot, render and respond to input** (`tools/mister_sweep.sh`,
  `tools/analyse_sweep.py`). Four initially flagged — raphero, rapheroa,
  strahlj, strahlja — were the 26 s settle being too short, not defects:
  raphero's 15 MB upload alone takes ~18 s, and the flag was a colour-count
  heuristic firing on a legitimately 2-colour title logo and a text-mode DIP
  page. At 45 s all four pass. **Judge a "flat screen" by what the game draws
  next, not by the colour count of one frame.**

## NMK16_Gunnail

### NMK-6 · Audio band correlation not re-measured since the sequencer fix
- **Severity:** gap · **Status:** fixed (measured 2026-09-10)
- **Ref:** "OKI still ~8-13 dB too quiet" (table) and "Fourth pass…"
- Last `tools/audio_compare.py` figure on hardware was 0.849 (90 s,
  +2.4 dB) *before* the TLCS-90 fixes; post-fix verification had been
  YM-write activity only. Re-measured on the board with the shipped
  `NMK16_Gunnail.rbf` (attract from boot, MAME `-wavwrite` 100 s vs board 110 s,
  `--offset-search 20`): **0.919 mean band corr / 0.951 envelope over
  100 s, −1.1 dB**; **0.968 / 0.997 over the first 60 s, −1.3 dB** — the
  same range as Thunder Dragon 2 on hardware (0.987). The 100 s figure
  is pulled down by NMK-7 (demo diverges after ~1 min), not by audio.

### NMK-23 · tharrier ignores Coin A = Free Play (its MCU is undumped)
- **Cores:** NMK16_Gunnail · **Severity:** limitation · **Status:** wontfix —
  matches MAME; not fixable without a dump of the MCU
- Setting **Coin A (or Coin B) to Free Play** in the DIP Switches menu has no
  effect on `tharrier`/`tharrieru`: the attract still reads INSERT COIN and
  Start does not begin a game.
- **The DIP reaches the core correctly** — checked end to end before blaming
  the game. The `.mra` field is `bits="5,7"`, matching MAME's `0x00E0` mask,
  with `ids` in value order so `Free_Play` is value 0; `NMK16_Gunnail.sv`'s
  `game_mustang` list includes game id 20, so `dsw1_i = {dip_sw[1], dip_sw[0]}`
  and Coin A lands in `dsw1_i[7:5]`. Nothing is dropped or mis-ordered.
- **MAME behaves identically.** With Coin A forced to Free Play from a cfg file
  (`:DSW1` verified reading `FF1F`), MAME's attract is **pixel-identical to the
  default DIPs across 41 sampled frames** of a 22 s run. We match the reference.
- **The cause is in MAME's own source.** tharrier's MCU is undumped and MAME
  fakes it with a 15-byte canned table (`to_main[]` in `tharrier_mcu_r`). At
  that read path the comment reads: *"it should also read DSW1 from here,
  almost certainly through the MCU. The weird 0x080202 address where we read
  IN2 is also probably just a mirror of 0x080002"*. The coinage logic lives in
  silicon nobody has dumped, so neither MAME nor this core can honour Free Play.
- **`tharrierb` DOES honour it**, which is what isolates the cause: the
  Lettering bootleg runs a real, fully dumped MC68705R3 here (NMK-22 era work,
  `docs/tier7-tharrierb.md`). Same core, same DIP plumbing, same setting —
  Start with Free Play boots straight into a game. On the board, `tharrier`
  differed from its default run by **0 px** while `tharrierb` differed by
  **43,885 / 57,334 px** (attract vs. a game in progress). **Use the Lettering
  bootleg set if you want Free Play on this game.**
- **Both Coin entries are now hidden on `tharrier`/`tharrieru` (2026-09-16).**
  Offering a setting that provably cannot work is worse than not offering it,
  so the two `<dip>` lines are gone from those two `.mra` and from the
  `THARRIER` spec in `tools/gen_gunnail_mra.py`. The bits keep the
  `switches="FF,FF"` default (all ones = the last id = **1C_1C**, which does
  work), and `tharrierb` keeps both entries because its MCU is dumped and it
  honours them.
- **Method caveat worth repeating:** MAME's Lua `field:set_value()` silently
  does nothing in this build — the same failure as the DIP-setting attempt in
  NMK-21 — so the MAME half of this rests on attract comparison, not on
  pressing Start. Force DIPs through a `-cfg_directory` file and verify with
  `port:read()`; drive Start on the board instead, where `mister_keys.py`
  works. A control that fails (here: coin+start also changed nothing in MAME)
  is the signal the harness is broken, not the game.

### NMK-25 · Sprite tile codes above 3x the ROM's tile count fetched the wrong graphics
- **Cores:** all four · **Severity:** bug · **Status:** fixed (2026-09-16)
- **Symptom:** a sprite renders correctly one moment and as a block of
  *coherent but wrong* graphics the next. Reported on hachamf's character over
  **GAME OVER** and on the name-entry screen; it flickers because the game
  alternates that sprite with others, not because anything is racing.
- **Cause:** `video_macross2.sv` wrapped the tile code with **two** conditional
  subtractions, which is only correct below `3 * spr_units`. MAME does a true
  `code %= total_elements` (`gfx_element`). hachamf draws its big character
  with code **0x81D6 = 33238** against `spr_units = 8192`:

  | | tile | result |
  |---|---|---|
  | MAME | `33238 % 8192` | **470** |
  | old RTL | `33238 - 2*8192` | **16854** |

  16854 is not merely the wrong tile: `16854 * 128 = 0x20D700` is past the end
  of the 1 MB sprite ROM, so the fetch returned a different region's graphics.
  That is why the corruption looked like real artwork rather than noise.
- **Not specific to hachamf, and not new.** The old chain was wrong for
  **206,072** of the reachable code values (a 16-bit code plus up to 255 units
  for a 16x16 sprite): 41,215 bad codes at `spr_units=8192`, 53,503 at 4096.
  Confirmed pre-existing by running the **pre-NMK-24 bitstream** on hardware
  with the same `.mra` and no `.nvm` -- identical signature, 6 corruption
  events over 240 GAME OVER frames.
- **Fix:** every `spr_units` these cores use is either `2^k` (1, 4096, 8192,
  16384, 65536) or `3*2^k` (12288 acrobatm/strahl, 49152 raphero). Powers of
  two now use an exact mask; the rest use four conditional subtractions, exact
  below `16*spr_units` and therefore for any reachable code when
  `spr_units >= 4112`. **Keep that bound in mind before adding a smaller odd
  size.** Checked exhaustively against MAME's modulo over the whole code range
  for every value in use: **0 mismatches**.
- **It must not sit in the per-pixel path.** The first attempt put four chained
  32-bit compare-subtracts in series with the address multiply and the sprite
  cache's same-cycle `ready`, and **Afega failed timing at -6.248 ns**
  (TNS -6,157). The wrap depends only on `s_unit_code`, which is registered
  once per 16x16 unit in `S_SPR_UNIT`, so it is computed there into
  `s_unit_wrapped_r` at 21 bits: same value, same cycle, per-pixel path
  unchanged. Afega went **-6.248 -> +0.119**. Verilator compiled the bad
  version happily; only Quartus caught it.
- **Evidence (hardware, 60 fps capture, identical detector and conditions):**

  | build | GAME OVER frames | sprite-corruption events |
  |---|---|---|
  | pre-NMK-24 (seed 11) | 240 | 6 |
  | NMK-24 rework | 240 | 6 |
  | **NMK-25 fix** | 240 | **0** |

  Method: record the screen at 60 fps, select frames that are the GAME OVER
  screen, and count frame-to-frame changes confined to the sprite's bounding
  box. On a static screen any such change is corruption. Each event changed
  exactly 2,894 pixels -- the sprite toggling between two fixed renderings.

### NMK-31 · CRT Adjust (H-Size / H-Position / V-Shift / V-Size): what it can and cannot do
- **Cores:** all four · **Severity:** limitation · **Status:** open (documented limits of the 2026-09-18 feature; nothing broken)
- **Ref:** `docs/hw-bringup.md` "CRT Adjust", `rtl/crt_chain.sv`, `sim/rtl/crt_chain`
- The OSD page **CRT Adjust** replaces the old H Shift / V Shift trims. It
  is a 15 kHz analog feature: with the scandoubler/HQ2X on, or the
  rotation framebuffer active (Vert orientation, Flip screen), the chain
  is bypassed and the native stream goes out. **Off is bit-identical to the
  native stream** (a wire-for-wire mux, proven in Verilator), and so is
  On with every control at 0 apart from the two constants below.
  **Since 2026-09-19 Flip screen no longer bypasses it**: the OSD flip is
  the core's own readback mirror (NMK-21's path) on every output, so the
  chain stays active with the picture flipped. The page is offered on every
  path -- the analog I/O board's VGA carries the same stream the scaler
  sees and the core cannot tell which monitor is watching -- while the
  Aspect ratio, Scandoubler Fx and Orientation options are hidden under
  direct video (menumask bit 11), where the scaler paths they drive do not
  exist.
- **H-Size enlarge is limited by the raster's own blanking.** The stretched
  line must finish before the next sync pulse or its right edge is cut.
  Hires lines (gunnail, tdragon2, macross2, raphero, bjtwin…: active 28..411,
  sync at 440 of 512) leave room for **+2** steps (about +4 %); lowres lines
  (the 256-wide boards: sync at 20, active 92..347 of 384) about **+10**
  (+15 %). Shrink is unbounded either way. Moving the picture left
  (H-Position −) buys enlarge room; moving it right spends it.
- **H-Position beyond the blanking puts the sync pulse inside the picture**
  (hires: more than +28 earlier or −68 later; lowres: about +56 / −48).
  The OSD list is ±48 on every core; values past the blanking are not
  clamped, the picture simply tears until the value is brought back.
- **Sign convention: "+" = picture right / down = sync EARLIER**, as the old
  H/V Shift had it and as a CRT sweep works (a pixel's beam position is its
  distance from the retrace). The upstream module labels the opposite way
  (its +N delays the pulse); `crt_chain.sv` negates both offsets. Not yet
  confirmed on a CRT — it cannot be: HDMI frames on DE, so sync moves are
  invisible there. If a CRT shows it inverted, flip the two negations.
- **Two constants while On:** the picture sits **one native pixel** further
  left relative to the sync than when Off (the module's registered read
  side), and its content is one line late relative to VSync (line-buffer
  latency) which the chain's own re-timed VSync/VBlank already account for.
  H-Position +1 restores the pixel if it matters.
- **V-Size**: one step is 3 lines (about 1.1 %); **±7 steps on Gunnail,
  Afega and Raphero, ±4 on Macross2.** The ring buffer behind it is 6×MAX+4
  lines of 384 px (46 lines = 42 M10K, 28 lines = 26). Macross2 sits at
  539/553 blocks with the 46-line ring and, from about there, Quartus 17
  **silently** stops inferring the framework's own memories (hq2x's second
  line buffer, ascal's buffers, the shadowmask: some 20,000 flip-flops, +10k
  ALMs, and the scaler missing timing) with no message in either report —
  the tell is `hq2x_buf:buf1` showing registers instead of memory bits in
  the map report's entity table. 28 lines keeps Macross2 clear of it. PVM
  mode changes the line rate (a broadcast monitor follows it, an arcade
  chassis holds only a couple of steps); Cabinet mode keeps native timing
  and resamples the active lines (2-tap, linear light) — enlarge grows
  downward, shrink retracts the top, recentre with V-Shift. Ramped one line
  per frame.
- **Video PLLs doubled** to make it possible: Gunnail/Afega/Raphero 96 MHz
  (12 / 16 clocks per pixel), Macross2 112 MHz (14 / 16). crt_vsize's
  Cabinet pipeline needs ≥ 9 clocks per pixel in this project's copy (see
  the next point); Raphero, which drove the mixer straight from its 40 MHz
  clk_sys, gained a `video_retime` stage for the same reason.
- **`crt_vsize.sv` is a documented fork** (deps.lock): one register between
  the ring's read mux (42 M10K on the 46-line ring) and the Cabinet square
  multiplier, that pipeline moved one clock later (unmodified: −0.86 ns at
  112 MHz, +0.04 at 96), and its integer square root split from two 4-step
  stages into four 2-step ones (the 4 chained compare-subtracts were
  −0.06 ns at 112 MHz). The module now needs ≥ 11 clocks per pixel
  (upstream ≥ 8); every mode here has ≥ 12. `crt_adjust.sv` is untouched.
  The glue also registers the decoded H-Position before the module's
  512:1 sync-tap mux (−0.23 ns at 96 MHz when combinational).
- **The V-Size ring is 400 slots wide, not 384.** `crt_vsize`'s per-line
  pixel counter saturates at `LINE_PX − 1`, so a ring exactly as wide as
  the active line records 383 of 384 pixels and every V-Size mode drops
  the last column — seen on the board as 383×230 native frames, and in the
  harness as a 4596-clock DE width that a 2-pixel tolerance had let pass.
  The harness now demands the exact width. Costs one or two M10K.
- **Verilator 5.032 crashes on `crt_vsize.sv`** (internal error on a function
  call inside a non-blocking assignment's index); `sim/rtl/crt_chain` uses a
  sed-generated copy with the calls inlined, regenerated by its Makefile.
  Quartus compiles the real file.

### NMK-32 · Savestates: what a state does not carry
- **Cores:** all four · **Severity:** limitation · **Status:** open (by design, 2026-09-18)
- **Ref:** `docs/hw-bringup.md` "Savestates"; `rtl/savestate/`
- A state is the complete CPU/MCU/RAM/register image (see the core-side
  map in each core's `ss_*` port comment) plus a shadow of every FM
  register write, replayed into the chip after a load. Not restored:
  - the OKIM6295s' internal playback state (a sample that was sounding at
    the save is silent after a load; the next trigger plays normally);
  - the FM chips' envelopes and phases -- the register file is replayed,
    key-on registers are replayed as key-off, so a note that was held at
    the save is cut and the tune resumes at the game's next key-on;
  - the raster position: the machine is parked and resumed at a VBlank
    edge, so a load lands at the start of a frame (interrupts pending in
    the V-PROM state machine at that moment are taken after the resume,
    the same way after a save and after a load, which is what the
    round-trip test relies on);
  - the video's two-stage sprite buffer: it is refilled by the sprite DMA,
    which keeps running while the machine is parked, so a load is held
    two extra frames before the release to let both stages take the
    restored table (otherwise the first two frames show the old sprites);
  - `tharrierb` (id 55): its MC68705R3 (`rtl/m68705`) has no park
    mechanism, so the Savestates page is hidden there (`status_menumask`
    bit 2).
- A save takes ~2 frames (park at VBlank, transfer, release at the next
  VBlank), a load ~4 (two more for the sprite buffers, above). While it runs the core's Pause (OSD, hiscore, cheats)
  is masked, since the CPUs must execute a few instructions to park. If
  a CPU cannot park (held in reset by the NMK004 watchdog, halted by the
  protection MCU during its boot handshake) the operation aborts after
  ~100 ms with "Savestate failed" and the game continues untouched.
- With a Vert orientation (the DDR3 rotation framebuffer) the engine
  shares the DDRAM port with `screen_rotate` and yields to every one of
  its writes, so the rotated picture is unaffected; a save takes a little
  longer there.

### NMK-33 · High scores did not persist: the disabled hiscore module still extracted and uploaded, and the firmware wrote that over the .nvm
- **Cores:** all four · **Severity:** data loss · **Status:** fixed (2026-09-19)
- **Ref:** `NMK16_*.sv` hiscore wiring (`hs_active`, `hs_osd`, `ioctl_upload_req`); `docs/hw-bringup.md` "High score save/load"
- Reported as: set a high score, Save Scores, reset the game or reload the
  core, and the scores are gone. Reproduced on the board with Thunder
  Dragon 2: its `config/nvram/….nvm` held a 00/01 byte pattern instead of a
  score table (a real one starts with the 0x18 marker and nine 12-byte
  entries), rewritten at the moment another core was loaded.
- Cause: `hiscore.v` runs its OSD-open extraction and autosave whenever a
  config has been downloaded, with no regard for its `reset` input. With
  High Scores **Off** (the default since NMK-24) the top holds the module in
  reset and never grants it the RAM port, so any OSD open -- the menu, the
  savestate info popups, or "Save Scores" itself -- made it read bus noise,
  find it "changed", write it into its own buffer and raise the upload flag.
  The firmware acts on that flag at the next OSD main-menu entry or core
  switch (`MENU_SAVE_CHECK` in menu.cpp), so the noise landed in the file
  later, destroying whatever had been saved while the option was On.
- Fix: the module's OSD input and its upload request are gated by the
  option (`hs_active = hs_enable & ~hs_hold`), so an Off module can neither
  extract nor request a save; Save Scores and Reset Scores are greyed out
  (`dA`, menumask bit 10) while High Scores is Off.
- Verified on the board (tdragon2, High Scores On): the autosave on OSD
  open writes the real table; a distinctive score patched into the file
  (5550800) shows in the game's table after a core reload; a changed score
  injected into RAM through a savestate is extracted by the autosave and
  survives a core reload. High Scores must be **On** for any of this -- the
  option is Off by default.
- **Leftover files.** A `.nvm` written by a pre-fix bitstream while the
  option was Off is bus noise, and a correct module restores it faithfully:
  Rapid Hero then sits on its high-score screen full of garbage (reported
  and reproduced 2026-09-19 with the file the old bitstream had left on the
  card). `hiscore.v` now validates a dump before touching RAM -- each
  entry's first and last byte must match the config's start/end values,
  exactly the check MAME's hiscore.dat carries -- and discards a dump that
  fails, so the game boots with its own defaults and the next OSD open
  writes a good file over the bad one. Deleting `config/nvram/<game>.nvm`
  or using Reset Scores does the same by hand.
- **2026-10-05:** the dump validation is removed again (NMK-37): its
  start/end comparison also rejected real saves once a new score changed
  the table's first or last byte. Old noise files are restored again;
  Reset Scores or deleting the `.nvm` clears one.

### NMK-30 · redfoxwp2 (Hong Hu Zhanji II, China set 1): noise on screen, never ran (FIXED, data-only)

**Found by the 2026-09-17 97-set hardware sweep** (`tools/mister_sweep3.sh`
+ `tools/analyse_sweep3.py`, three shots per set). All three redfoxwp2
frames -- attract, +12 s and +22 s after coin+start -- were a full-screen
field of blue noise. It had **passed every earlier sweep**, because those
judged only "shot B differs from shot A" and noise changes frame to frame;
and the reference-sim campaign had it at **23/62 with the note "pre-existing
difference, not a split regression"** -- the 23 matching frames were the
blank boot frames, and nobody looked at frame 24.

**Cause: a wrong game-id table entry.** `gunnail_core.sv` declared
`G_REDFOXWP2 = 35 // no decrypt`, but MAME's GAME line is
`GAME( 1998, redfoxwp2, grdnstrm, grdnstrmk, grdnstrk, afega_state, init_grdnstrm, ROT270, ...)`
-- `init_grdnstrm`, the same address scramble as grdnstrmk (bits 17/16 and
15/14 swapped). Id 35 handed the 68000 scrambled code; it crashed at boot
and the uninitialised tilemap RAM was drawn. Every column of that GAME
line matches grdnstrmk's, so the set never needed its own id.

**Fix (no rebuild):** the `.mra` now selects **id 31** (grdnstrmk):
`<switches default="FF,FF,1F">`, via `tools/gen_gunnail_mra.py`'s
`REDFOXWP2 = afega(31, ...)`. For the next build, id 35 also maps to decrypt
table 5 in the RTL so an old `.mra` keeps working. The sim harness's
`SEL_redfoxwp2` is 31 as well.

**Verification, reference sim** (`sim/rtl/gunnail_mg`, `TB_GAME_SEL=31`,
320M cycles, `mg_cmp.py` against the MAME snapshot set, which covers frames
20-100): **81/81 pixel-exact on every frame that has a reference**, and
**62/62** on the campaign's original 20-81 window where id 35 scored 23/62.
(The runner's "0/300" for frames 150-449 is vacuous -- there are no MAME
references past frame 100 for this set -- and `mg_cmp.py` crashes on the
first missing one rather than saying so.)

**Verified on the board** with the corrected `.mra` on the unchanged
`Arcade-NMK16_Afega_20260917.rbf` (same scripted coin x2 + start): the
AFEGA title, `PLAY`/`PUSH START` and `CREDIT 01` render correctly and the
set behaves exactly like grdnstrmk beside it -- no noise anywhere. A dense
timeline (a native shot every 4 s after start + confirm) then showed the
whole cycle: SELECT, STAGE 1, **in play from ~+13 s to ~+25 s**, CONTINUE
countdown, GAME OVER, title -- frame for frame the same sequence as the
seven healthy sets of its family run beside it. Data fix only; no
bitstream changed.

**Lesson:** a smoke test that scores "changed after input" cannot tell a
running game from noise. Look at the frames -- a contact sheet of 97
gameplay shots takes two minutes to scan -- and treat any "pre-existing
partial" in a sim campaign as an open defect until someone has looked at
the first non-matching frame.

### NMK-29 · ssmissin/airattck: no coins, no audio -- V-PROM loaded untransformed (FIXED)

**User report:** S.S. Mission and Air Attack have no audio and coin-up does not
work. Both are `game_sel 52` (ssmissin, airattck, airattcka share it).

**Not from the 2026-09-16 work -- but it IS a regression, from NMK-22 the day
before.** The `20260916` bitstream (extracted from git at `af15364^`) fails
identically, so nothing from 09-16 caused it. These sets worked when added on
09-14 with a baked, pre-expanded V-PROM table; NMK-22 (09-15) moved the PROM
to `.mra` streaming and introduced the load-time dependency described below.
The 97/97 sweep after NMK-22 passed because it only checks attract animation.

**The two symptoms are probably ONE bug.** With coins not registering you never
reach gameplay, so only the sparse attract audio is ever heard. Measured with
`arecord` off the capture box (8-10 s windows), with gunnail as the control:

  | | RMS |
  |---|---|
  | gunnail (control) | 1308.8 -- capture path good |
  | ssmissin | 133.4 one run, 0.0 another |
  | airattck | 0.0 one run, 22.7 another |
  | twinactn | 268.5 |

The readings **flip between runs**, because an 8-10 s sample lands randomly in
the attract loop's silent stretches. A single short sample is NOT a valid audio
measure for these games -- record across a full attract cycle, or fix the coin
problem first and measure in-game.

**MAME registers the coin; we do not.** Oracle run with a deterministic control
(`scratchpad/ss4.lua`, screen-hash at fixed frames):

```
frame 400 (before input):  with-coin 879538   no-coin 879538   <- identical, deterministic
frame 600 (after 2 coins): with-coin 366219   no-coin 834979   <- differs, so the coin took
```

**Everything obvious already checks out**, so the cause is subtler than a
mis-decode:
- `ssmissin_map` vs our decode: IN0 `0x0C0000` (r=0), IN1 `0x0C0004` (r=2),
  DSW1 `0x0C0006` (r=3), flip r=0xA, tilebank r=0xC, soundlatch r=0xF -- all match.
- Regions: mainram `0x0B0000-0x0BFFFF`, scroll `0x0C4000`, palette `0x0C8000`,
  bgvram `0x0CC000`, txvram `0x0D0000` mirror 0x1800 -- all match.
- Inputs: MAME IN0 is `IP_ACTIVE_LOW` with bit0 COIN1, bit1 COIN2, bit2 service,
  bit3 START1, bit4 START2. Our `in0_i` is `~{...}` with exactly that order, so
  unpressed = `0xFF` low byte and coin = `0xFE`, matching MAME's measured
  `00FF` -> `00FE`.
- DIPs: ssmissin IS in `game_mustang` (id 52), so `dsw1_i = {dip_sw[1],
  dip_sw[0]}` = `0xFFFF`; Coinage `0xe000` = 1C/1C. The `.mra` default
  `FF,FF,34` equals MAME's computed default.
- The keyboard coin path works on this core -- tharrier started a game with the
  same key earlier the same session.

**Disproven:** the high byte. MAME returns `0x00FF` (8-bit port in a 16-bit
space) where we return `0xFFFF`. The game reads IN0 as a word
(`$000412: MOVE.W $0C0000,$0BFFFC` and `$00CAE8: MOVE.W $0C0000,D7`) but tests
it with `BTST D5,D7` at `$00CB04` against a 5-entry table at `$00CB3A` holding
bits **1,0,2,4,3** -- all in the low byte. The high byte is never tested.

**MEASURED with a hardware debug overlay -- the input path is CORRECT end to
end, so the fault is elsewhere.** A temporary build painted 32 cells (8x8 px,
white = 1) along the top of the active area: `in0_i` live, a sticky "bit seen
LOW", a sticky AND-accumulate of every value handed to the 68000, and an IN0
read counter. With three 1.5 s coin presses:

```
sticky input low  = 01   <- in0_i[0] does go low: the coin reaches the core
STICKY value read = FE   <- bit 0 CLEAR: the CPU IS handed the coin
read count        = climbing   <- the decode fires; the CPU polls IN0
```

So keyboard -> `in0_i` -> CPU read all work, and the 68000 receives exactly the
`0xFE` low byte MAME's does. **The bug is not in the input path.**

*Probe-design note:* the first build showed "last value read" instead of a
sticky one and read `FF`, which looks like "the CPU never saw the coin" but is
meaningless -- the coin is released seconds before the screenshot, so the most
recent read is always `FF` either way. Latch brief events in hardware; do not
try to sample them from outside. Same mistake as the short `arecord` windows
above.

**The high byte is now fully disproven, not just argued.** MAME returns `00FE`
where we return `FFFE`, but all **ten** sites that read IN0 or the copy the game
stores at `$0BFFFC` mask it away -- `NOT.W` + `ANDI.W #$0018` (`$00AC8A`,
`$00B8AE`), `BTST #3` (`$00B000`, `$00B0BA`), `ANDI.L #$3F3F0018` (`$00C8C0`,
`$00C8DC`). The earlier argument rested on one site; this covers all of them.

Also identified: the `BTST` loop at `$00CB02` that scans bits 1,0,2,4,3 writes
to `A0 = $000D05E0`, which is **TXVRAM** -- it is the service-mode input
*display*, not the credit logic. The actual coin-credit path has not been
located in the ROM yet.

**MEASURED: the Z80 is innocent; the 68000 barely runs its game loop.** A
second overlay build counted four links of the Comad sound chain (Z80 M1
fetches / 68000 soundlatch writes / Z80 latch reads / Z80 OKI writes), with
gunnail as a control (all zero -- it is on the NMK004 path, so the counters are
correctly gated):

  | | soundlatch writes | OKI writes |
  |---|---|---|
  | MAME, ~20 s attract | **341** | **334** |
  | MAME, after 2 coins | 470 | 521 |
  | ours, ~34 s | **4** | **1** |

The Z80 executes (M1 counter wrapping), reads the latch, and services every
command it is given -- it is simply given four. **The 68000 is the problem**:
MAME writes the soundlatch ~17x/second, we manage 4 in 34 seconds. That one
fact accounts for both reported symptoms at once -- no sound commands means
silence, and a game loop not doing its per-frame work will not credit a coin
either.

**And the interrupt path is NOT the cause either.** A third overlay counted
68000 program fetches, `nmk_irq` IPL assertions, IACK cycles and soundlatch
writes, with mustang as a working control:

```
ssmissin  fetch 3F->0C (wrapping)  IPL 49->7D (+52)  IACK 49->7D (+52)  latchWr 03->03
mustang   fetch DB->83 (wrapping)  IPL 60->D4 (+116) IACK 62->D6 (+116) latchWr 00->00
```

The CPU executes, IPL is raised, and **every interrupt is acknowledged** (IACK
tracks IPL exactly). So the handler runs and simply never reaches the sound or
credit code.

**Also cleared, so nobody re-checks them:**
- V-PROM addressing matches MAME exactly -- `nmk_irq.sv`'s `PROM_START = 9'd117`
  against MAME's `set_prom_start_offset(0x75)`, `set_vtiming_prom_usage(0x100)`,
  same address formula. `table_sel` is forced to 0 on hardware, so we read bytes
  0-255 of `ssm-pr1.114`, which is the range MAME addresses (the 82S147 is
  half-populated, "A5 tied to GND").
- Z80 reset (`~reset & g_z80snd`, `g_comad` included), its 4 MHz clock enable,
  latch-pending -> IRQ0, and the `0x9800`/`0x9000`/`0xA000` decodes all match
  `ssmissin_sound_map`.

**MEASURED: a coin sends our 68000 back through initialisation.** A fourth
overlay build reports a 32-bit map of which 8 KB regions of the 256 KB program
ROM the CPU touched in the last ~1.7 s (one bucket per overlay cell, windowed
rather than sticky so it shows where the CPU is *now*; a sticky map saturates to
all-ones and says nothing). `sim/rtl/nmk29_probes/sspc.lua` makes the identical
measurement in MAME via a read tap on the same address range, so the two are
directly comparable:

  | | ours | MAME |
  |---|---|---|
  | boot window | `0x003EFE7B` | `0x000048FF` |
  | steady attract | `0x0000007B` | `0x00000079` |
  | **after a coin** | **`0x003AEE7B`** | `0x00000079` |

Two divergences:
1. In steady attract we touch **bucket 1** (`0x02000-0x03FFF`), which MAME never
   touches.
2. After a coin our CPU scatters across **buckets 9-21**, far more than MAME's
   map showed in the same window.

**RETRACTION (same day): "code MAME never executes" was a SAMPLING ARTIFACT.**
The coverage windows are ~1.7 s and MAME touches those regions only rarely --
a direct count gives **22 bucket-9 reads pre-coin and 38 post-coin**, and the
sequencer routine at `0x008876` runs **3275/7435** times. The windows simply
missed them. Only a *counted* comparison over a full run is valid here; a
coverage bitmap sampled in short windows is not. The conclusion that the coin
"sends the machine back through init" rests on that artifact and is **not
established**.

**So the coin is not being credited; it is sending the machine back through
init.** That accounts for every symptom at once: credits never accumulate, the
sound commands stop with the loop, and attract restarts. It also explains why
every component check passed -- inputs, CPU, interrupts, Z80 and OKI are all
fine, and the game is simply being restarted before it can use them.

**Bus-cycle trap built (two revisions) -- one genuine anomaly found.** A
16-row x 32-cell overlay (row 0 the trapped cycle, rows 1-13 a frozen ring of
the preceding completed bus cycles, row 14 the ring pointer, row 15
`{coin_seen, frozen, armed, sentinel}`). Word format
`{FC[2:0], R/W, addr[23:1]}`.

*v1 trapped the wrong thing and looked convincing.* Threshold "bucket >= 7",
armed on a timer: it fired on `0x00E35A`, a supervisor-data read from the
**coinage table**, reached from the DSW/coinage setup routine at `0x007D3C`
(`MOVE.W D2,$0C0014` flipscreen, then index by DSW bits 15,14 into the 4-entry
table). Exactly the right neighbourhood, so easy to build a theory on -- but the
capture was byte-identical before and after the coin (it armed on a timer and
fired before any coin), and MAME runs the same routine (12 fetches, 4 table
reads in 23 s). **Bucket 7 is legitimate.**

*v2 armed on the coin input itself* (`dbg_coin_seen`) with threshold
`bucket >= 9`, and captured cleanly -- `frozen=0` before the coin, `frozen=1`
after:

```
TRAPPED: 013FF0 R fc5
  008876/8/A/C R fc6   0B5A3C R fc5   00887E R fc6   0B5A3C W fc5
  008880/2/4  R fc6    0B5A38 R fc5   0B5A3A R fc5   008886 R fc6
```

which disassembles to an object-script interpreter:

```
008878: 536E 003C      SUBQ.W  #1,$3C(A6)     ; timer  -> the 0B5A3C read/write
00887C: 6600 007C      BNE     +0x7C
008880: 2A6E 0038      MOVEA.L $38(A6),A5     ; script pointer -> 0B5A38/3A
008884: 3C1D           MOVE.W  (A5)+,D6       ; -> the trapped 013FF0 read
```

**The genuine finding: MAME reads `0x013FF0` ZERO times** (pre- and post-coin),
while our script pointer at RAM `0x0B5A38` points there. So that pointer value
is real divergence -- but it is RAM state, i.e. downstream of whatever actually
goes wrong, not the cause.

**Write trap on `0x0B5A38` -- the script engine runs ~60x too often.** Same
overlay, trapping the first post-coin write to that long and separately keeping
the most recent value written and a write counter. Against
`sim/rtl/nmk29_probes/ssptr.lua` (MAME reading the same address):

  | | ours | MAME |
  |---|---|---|
  | pointer, pre-coin | **`00000000`** | `0001506C` |
  | pointer, post-coin | `00014116` | `00000000` |
  | writes to it | **216, then ~171 more in 9 s (~19/s)** | **36 total (~2 per 7 s)** |

Two divergences:
1. **Rate**: we write the script pointer ~19 times a second; MAME twice in seven
   seconds -- about **60x** too often.
2. **State is inverted**: MAME holds an active script pointer during attract and
   **nulls it on the coin** (the attract object is deactivated as the game leaves
   attract). Ours is null during attract and becomes active after the coin.

The trapped write came from the same routine MAME reports -- its
`lastWritePC = 0x0088FA` appears in our ring at slot 6 -- so both run the same
code at wildly different rates:

```
TRAPPED: 0B5A38 W fc5
  0088BC/BE R fc6   0088EE/F0/F2/F4 R fc6   014002 R fc5 (script data)
  0088F6 R fc6      0B5A06 W fc5            0088F8/FA R fc6
  0B5A3C W fc5 (the timer)                  0B5A38 W fc5 (the pointer)
```

The sequencer advances when the timer at `$3C(A6)` reaches zero
(`SUBQ.W #1,$3C(A6)` / `BNE`), so a ~60x advance rate means **the timer is being
loaded with a far smaller value than MAME's** -- or ticked far more often.

**ROOT CAUSE: the half-populated V-PROM was loaded untransformed, because the
transform was keyed on `game_sel` and `game_sel` is not known yet when the
PROM streams.** Every link measured or documented:

1. `ssm-pr1.114` / `82s147.uh6` (CRC ed0bd072) is a half-populated 512-byte
   dump of a 256-byte 82S147 with A5 tied to GND. Checked the file: **all 256
   bytes with address bit 5 set are zero.** Real table:
   `table[i] == dump[{i[7:5], 1'b0, i[4:0]}]`.
2. `gunnail_core` applied that compaction **at load time**, gated on
   `vprom_halfpop = g_ssmissin`.
3. `game_sel` comes from the `.mra` `<switches>` block on ioctl **index 254**
   (`game_sel_comb = dip_sw[2]...`, reset value 0 = gunnail).
4. **MiSTer sends index 254 AFTER the `<rom>` parts** -- `docs/hw-bringup.md`
   states it and it was verified on hardware (`ioctl_last_index=254`); it is
   also the only ordering consistent with the earlier "254 overwrote the reset
   vector" bug.
5. So during the index-1 stream `g_ssmissin == 0`: no hole-dropping, no
   compaction, raw dump written verbatim. Consequence, computed from the file:
   **139 of the 139 entries `nmk_irq` reads in `[0x75,0x100)` are wrong, 75 of
   them zero** -- and a zero entry decodes as trigger-active, IPL 0, with
   VBLANK/VSYNC/sprite-DMA all asserted at the wrong scanlines.

That accounts for every measurement above without contradiction: interrupts
still fire and are acknowledged (same 3 triggers/frame, wrong lines and levels);
the object-script engine ticks ~60x too fast and the main loop starves the
soundlatch; inputs, Z80, OKI and DIPs all test clean because they *are* clean;
attract still animates; and **only game_sel 52 is affected**, because it is the
only set whose PROM load depended on `game_sel` at all. NMK-22's off-board
verification modelled the transform but **not the ioctl sequencing** -- that
was the gap.

**Fix:** the PROM is now always loaded raw (512 bytes at 0..511, holes
included) and the compaction is applied in **`nmk_irq`'s read path** via a new
`halfpop` input (`{3'd0, addr[7:5], 1'b0, addr[4:0]}`), driven by
`(HW_ROMS != 0) && g_ssmissin`, which is valid by the time anything is read.
Sims keep the baked table 8. Every other `nmk_irq` instance ties `halfpop` low.

**Verified on hardware** (Gunnail rebuilt: setup +0.636 / hold +0.193; Afega
+0.462 / +0.248), identical scripted sequence -- coin x2, start, in-game
`arecord`:

  | set | after start | in-game audio RMS |
  |---|---|---|
  | **ssmissin** | **gameplay** (player plane, enemies, no INSERT COIN) | **542.5** (was 0.0) |
  | **airattck** | **gameplay** (player plane, score HUD) | **311.4** (was 0.0) |
  | mustang (control) | gameplay | 1833.1 |
  | gunnail (control) | gameplay | 1504.7 |

Both reported symptoms were one bug, as suspected.

**Lessons worth keeping:** (a) any per-game decision made *during* an ioctl
stream must not depend on `game_sel` -- index 254 arrives last; make the
decision at read/run time instead. (b) The sims never see this class of bug:
they pass `GAME_SEL` as a parameter and stream only index 0, so `game_sel` is
valid from t=0. **Done:** `make GAME=ssmissin SWL=1 run` in `gunnail_hs`
streams the V-PROM on index 1 and the switches on index 254 last, like the
loader, and reproduces this bug on the pre-fix RTL -- 562 sprite-DMA
triggers in 281 raster frames (two per frame) and half the soundlatch
writes, against an identical, healthy `SWL=0` run of the same binary; the
fixed RTL is clean in both modes. Table and usage in `docs/sim-harness.md`.

**Regression introduced by the fix itself, caught on the board before the
bitstream shipped (2026-09-17).** The `.halfpop(1'b0)` tie-off was added to
the 13 other `nmk_irq` instances by a regex whose replacement put its `//
NMK-29:` comment on the **same line** as the ports that followed, so in
`raphero_core.sv` the line became
`.halfpop(1'b0), // ...board.prom_we(vprom_we), .prom_addr(vprom_addr), .prom_data(ioctl_dout),`
-- the V-PROM write port silently commented out. Quartus warns about
unconnected ports and carries on; the PROM never loads, `nmk_irq` never
raises an interrupt, and the Raphero build came up **black with audio RMS
0.0** while the Macross2 build from the same commit (tdragon2, hand-edited)
played normally. The other 12 instances are sim-only reference cores whose
swallowed ports were already `1'b0` tie-offs, so they were behaviourally
unchanged. Fixed by moving the comment onto its own line in all 13 files;
Raphero rebuilt (emu setup slack +0.431, hold +0.242) and verified on the
board with the same scripted coin/start: in-game, audio RMS **946.8** (was a
1.2 KB solid frame and 0.0). Two lessons: (a) after any regex edit across many files,
`grep` for the replacement text *and what follows it on the line*; (b) the
smoke test after a "neutral" rebuild is not optional -- a black-and-silent
board is exactly the signature this would have shipped with.

**Superseded hypothesis (kept so it is not retried): suspect the sound
subsystem.**
The user reports no audio *and* no coins on both sets, and these Comad boards
run a Z80 + OKI (`ssmissin_sound_map`: ROM 0-7FFF, RAM 8000-87FF, OKI bank
`0x9000`, OKI r/w `0x9800`, latch read `0xA000`, no FM, latch-pending drives
Z80 IRQ0). Probe whether the Z80 runs at all and whether the 68000's soundlatch
write at `0x0C001F` reaches it -- a dead or wedged sound CPU would explain the
silence directly, and is the most plausible single cause left that could also
gate crediting.

### NMK-28 · Rotated + scandoubler cut the picture off (FIXED)

**Update 2026-12-02 (NMK-46):** `screen_rotate` now takes the native stream
ahead of the mixer, so the scandoubler no longer changes what it writes, and
MiSTer.ini's `forced_scandoubler` is honoured while rotating (the OSD's own
Scandoubler Fx is still ignored there). The account below is the original fix.

**Reported by the user:** with HQ2X on, switching Gunnail's Orientation to
"Vert 270" showed only part of the screen, and scanlines stopped working. Two
separate causes.

**1. Cut-off picture -- caused by wiring the mixer ahead of `screen_rotate`.**
`screen_rotate` in `sys/arcade_video.v` has **no backpressure**: it asserts
`ram_wr` on every `CE_PIXEL & VGA_DE` and never looks at `DDRAM_BUSY`. With the
scandoubler active the rotated path was writing **4x the pixels per frame**
into the DDR framebuffer with no flow control, so writes were dropped and the
frame came out partial. Fixed by gating the scandoubler off whenever the
rotation framebuffer is active:

```systemverilog
wire fb_rotating    = ~no_rotate | flip;        // matches screen_rotate's own fb_en
wire scandoubler_en = ((fx != 3'd0) || forced_scandoubler) && ~fb_rotating;
```

So Vert orientation is byte-for-byte the pre-HQ2X behaviour again. Verified on
hardware, gunnail, native raster per mode:

  | | Horz | Vert 270 |
  |---|---|---|
  | None | 384x224 | 384x224 |
  | HQ2x | (doubled) | **384x224** |
  | CRT 50% | 384x448 | **384x224** |

i.e. in Vert the raster no longer changes with Fx, and the rotated picture is
complete (full playfield, HUD, shields).

**2. Scanlines stopping in Vert -- NOT a regression, and not fixable here.**
`sys/sys_top.v:364` is `sl_r <= FB_EN ? 2'b00 : scanlines;` -- the framework
force-disables scanlines whenever the rotation framebuffer is active. They have
never worked in a rotated orientation on any MiSTer core and cannot without
modifying vendored framework code.

**Consequence: "Scandoubler Fx" has no effect while Orientation is Vert, or
while Flip screen is on.** That is inherent to the framebuffer path: the scaler
does the scaling there, and scanlines are disabled upstream. The option is left
visible rather than menu-masked; if that proves confusing it could be hidden
with `status_menumask` keyed on the same `fb_rotating` term.

**Also from this exchange:** the user identified `video_mode=6` in
`/media/fat/MiSTer.ini` as the reason the native screenshot geometry looked odd
and changed it to `video_mode=0` (1280x720@60). HQ2X and scanlines confirmed
working. Note the horizontal HQ2X screenshot still reads 597 rather than 768
even at `video_mode=0`, so the NMK-27 caveat stands: that tool is not a reliable
raster measure for a scandoubled picture. The core's output is 768, proven in
`sim/rtl/video_mixer_hq2x`.

### NMK-27 · HQ2X: RESOLVED, there was no defect

`sys/video_mixer.sv` (wrapping `hq2x.sv` + `scandoubler.v`) is wired into all
four cores as `"O[3:1],Scandoubler Fx,None,HQ2x,CRT 25%,CRT 50%,CRT 75%;"`.
`VGA_SL` is driven from the selection; `forced_scandoubler` still forces it on.
The mixer sits between the raster and `VGA_*`, ahead of `screen_rotate`.
Gunnail/Macross2/Afega feed it from `video_retime` (which gained `hb_r`/`vb_r`,
since the mixer needs both blanking axes and `de_r` cannot be split); Raphero
already carried `hblank_core`/`vblank_core` separately.

**The "597 px instead of 768" was a MEASUREMENT ARTIFACT of MiSTer's native
screenshot, not a video defect.** Two hypotheses were tested and both disproven
by experiment before that became clear:

1. **Clock ratio -- DISPROVEN.** `video_mixer`'s header says CLK_VIDEO should be
   an integer multiple of `ce_pix*4`, and 48/(8*4) = 1.5 fit the symptom
   perfectly. Gunnail and Afega were rebuilt at 96 MHz (both rates exact:
   96/32 = 3, 96/24 = 4), closed timing (Gunnail +0.428, Afega +0.321), were
   deployed -- and gunnail measured **597 again**. Reverted; see the note in
   `rtl/pll_video48.v`.
2. **`LINE_LENGTH` -- DISPROVEN.** Raised 400 -> 1024 on Gunnail (fits, +12 RAM
   blocks, setup +0.423). Still **597**. Reverted to 400.

**What settled it was simulating the mixer instead of guessing.**
`scratchpad/vmsim` builds `sys/video_mixer.sv` + `scandoubler.v` + `hq2x.sv`
under Verilator (no Altera primitives, so it compiles; Verilator does reject
`hq2x.sv`'s procedural assignment to the `Result` wire, so the sim uses a
patched COPY -- do not edit `sys/`). Driven with gunnail's exact raster, and
then driven through the **real `rtl/video_retime.sv`**:

```
M0 (384 active): output DE = 768 x 30205 lines     <- correct 2x
M1 (256 active): output DE = 512 x 30204 lines     <- correct 2x
identical at LINE_LENGTH 400 and 1024
```

So the core's raster is genuinely 768 wide and the wiring is right. Confirmed
on hardware from the HDMI output (what the display actually shows), gunnail
with HQ2X on vs off:

  | | active bbox | distinct colours | mean horizontal delta |
  |---|---|---|---|
  | HQ2x off | 573 x 414 | 350 | 4.29 |
  | HQ2x on | 572 x 414 | **1383** | **3.38** |

Same framing and aspect either way (the display aspect comes from
`VIDEO_ARX`/`VIDEO_ARY`, not the raster width), with 4x the colours and
measurably softer edges -- HQ2X blending doing exactly its job.

**Lesson: `echo screenshot > /dev/MiSTer_cmd` is not a reliable measure of
raster width for a scandoubled/HQ2X raster.** It is exact for the plain modes
(and reported 512 correctly for 256-wide HQ2X), which is what made 597 look
like a real defect. Measure the HDMI output, or simulate, before believing it.

### NMK-26 · "High scores do not load after saving and reloading the core"

**The save and restore paths are both CORRECT. Two other things caused this.**

**1. The `High Scores` toggle does not survive a core reload — this is the
actual cause.** MiSTer only writes status bits to `config/<SETNAME>.CFG` on an
explicit **System -> Save settings**; toggling an option alone persists nothing.
The option defaults OFF (NMK-24 mitigation), and the cores hold the module in
reset while it is off (`NMK16_Macross2.sv:628`:
`.reset(reset | hs_hold | ~hs_enable)`), so after a reload nothing is restored.

Reproduced on tdragon2 with no `.CFG` present, which is exactly a user who never
used Save settings:

  | step | High Scores | HIGH shown |
  |---|---|---|
  | fresh load | Off | 18000 (game default) |
  | toggled On in the OSD | On | -- |
  | **core reloaded** | **Off again** | **18000** |

and no `config/tdragon2.CFG` was created. **Workaround: after switching High
Scores on, do System (Right) -> Save settings.** The real fix is a product
decision: the reason the option defaults OFF was NMK-24, which is now fixed, so
defaulting it ON would make this just work.

**2. Every pre-fix `.nvm` in `/media/fat/hs_nvms/` is CORRUPT, and restoring one
overwrites the game's real table with garbage.** Those dumps were captured
before the NMK-24 fixes, when hiscore was reading the RAM port through a broken
path, so what it saved was garbage. Bulk-checked against each `.mra`'s own
config -- a faithful dump's first and last byte must equal the first record's
`start` and the last record's `end` check values:

```
dumps checked: 56       consistent: 4       INCONSISTENT: 52
```

On tdragon2 the corrupt dump visibly corrupted the table: HIGH went from 18000
to `54004400` (ASCII 'T','D' landing in the score field). **All 64 were
quarantined to `/media/fat/hs_nvms_corrupt_20260916/`** so fresh, correct dumps
get captured. Note the 2026-09-16 sweep restored these 64 -- that does not
invalidate the sweep (it measured *freezes*, and a corrupt dump still exercises
the pause path) but it does retract the claim that hachamf's `HIGH 1013210` was
a genuinely restored score: hachamf's dump is one of the corrupt ones.

**Proof the current save path is correct:** with the dump deleted and High
Scores on, Scores -> Save Scores wrote a 107-byte file matching MAME's work RAM
at `$1FF101` **byte for byte**:

```
saved:  1800 1400 0c50 0000 0180 0000 0800 0c00 ...
MAME:   18 00 14 00 0C 50 00 00 01 80 00 00 08 00 0C 00 ...
```

`01 80 00` is BCD 18000, the displayed HIGH, and `18`/`00` match the config's
start/end checks. Reloading with that dump restores **HIGH = 18000** correctly.

**Proof the restore path reaches game RAM** (the patch-the-dump method, not a
round trip -- a round trip cannot tell "restored" from "never changed"):
patching the dump's initials bytes to `0x5A` made HIGH display `5A0050A0`, the
unpatched dump gave `54004400`, and hiscore off gave `18000`. The displayed
value tracks the dump contents exactly.

### NMK-23b · tharrier's Cabinet=Cocktail cannot flip the screen (undumped MCU)

**Not fixable without the MCU dump, and the core already matches MAME.** Two
independent blockers, both tracing to `upl.13m` being `NO_DUMP`:

1. **The flipscreen write is not decoded.** `tharrier_map` in `nmk16.cpp` has

   ```cpp
   //  map(0x080015, 0x080015).w(FUNC(nmk16_state::flipscreen_w));
   ```

   commented out (and `tharrierb_map` explicitly `unmaprw()`s `0x080014-15`
   with the comment `// flipscreen`). `gunnail_core.sv` mirrors that exactly:
   `decode[S_FLIP] = io && (r == 4'hA) && (m != M_THARRIER) && ...`. The game
   *does* issue the writes -- found in the 68000 ROM (`2.18b`/`3.21b`
   interleaved):

   | ROM | instruction |
   |---|---|
   | `0004F4` | `33C2 00080014`  `MOVE.W D2,$00080014` (D2 = a computed 0/1) |
   | `007972` | `33FC 0001 00080014`  `MOVE.W #$0001,$00080014` |
   | `0078E0`, `007958`, `007A2E` | `42F9 ...`  `CLR.W $00080014` |

   -- and both MAME and this core discard them.

2. **The flip bit is read from the wrong source, and nobody knows the right
   one.** The value written at `0004F4` is built as:

   ```
   0004D4: 3239 00080002    MOVE.W  $00080002,D1     ; tharrier_mcu_r
   0004E2: 0241 7FFF        ANDI.W  #$7FFF,D1
   0004EC: 3401             MOVE.W  D1,D2
   0004EE: E31A             ROL.B   #1,D2            ; bit7 -> bit0
   0004F0: 0242 0001        ANDI.W  #$0001,D2
   0004F4: 33C2 00080014    MOVE.W  D2,$00080014
   ```

   i.e. **flipscreen = bit 7 of the word read from `$080002`**. That address is
   `tharrier_mcu_r`, and for a *word* access MAME returns `~IN1`, whose bit 7
   is `IPT_COIN1` -- not Cabinet. MAME says so itself in that handler:
   *"it should also read DSW1 from here, almost certainly through the MCU"*.

   **So enabling the decode would make it worse, not better:** the screen would
   flip whenever a coin is held. The missing piece is the MCU's DSW routing,
   which is undumped -- the same root cause as NMK-23 (Coin A/Coin B hidden on
   tharrier/tharrieru).

Verified against MAME 0.289 with the Cabinet DIP genuinely set to Cocktail
(`DSW1 via bus = FEFF`): the only write to `$080014` in ~900 frames is a single
`0000` at boot.

**MAME Lua trap worth remembering:** `emu.add_machine_frame_notifier()` and
`space:install_write_tap()` return subscription tokens that must be stored in a
**global** -- when they are garbage-collected the callback silently stops
firing, which looks exactly like a script that never ran. Also
`manager.machine.screens[":screen"]` threw here, killing the notifier after its
first call; count frames in the callback instead. And the earlier note that
`field:set_value()` "does not stick" was wrong -- it was this same GC bug;
`f.user_value = 0` works, confirmed by reading the DSW back over the bus.

**Fixed in passing (NMK-23b), and CONFIRMED ON HARDWARE.** `th_in1` was a
17-bit concatenation assigned to a 16-bit wire (verilator `WIDTHTRUNC`), so the
MSB was dropped and every field above it sat one bit high -- `IPT_START2`
"in game" landed on bit 9 instead of MAME's `0x0100`, meaning **player 2 could
not join mid-game**. Corrected to sum to exactly 16 bits.

Verified by A/B on the DE10-Nano, identical scripted sequence both times
(4 coins, start 1P, play ~16 s, then two 0.8 s START2 presses), reading the
top HUD from the native screenshot:

  | | before START2 | after START2 |
  |---|---|---|
  | **pre-fix** (`20260917`, first build) | `1UP 2 0 ... PUSH START 2UP` | `1UP 0 100 ... PUSH START 2UP` |
  | **post-fix** (`20260917`, rebuilt) | `1UP 2 0 ... PUSH START 2UP` | `1UP 0 100 ... `**`2UP 2 0`** |

i.e. the "PUSH START 2UP" invite is replaced by a live 2UP score with 2 lives.
Rebuilt Gunnail fits at setup **+0.697** / hold **+0.246**.

The baseline was deliberately re-run with longer key holds and two presses
first: a press too short to register would fail identically in both halves of
the A/B and look like a fix that did not work. The input path was also checked
independently -- `NMK16_Gunnail.sv:264` maps keyboard `2` to `kb_start2` and
`in0_i` bit 4 is START2, so the press was reaching `th_in1` all along and
landing on the bit the game never reads.

**`NMK16_Afega` rebuilt to match** (it shares `gunnail_core`): setup **+0.541**,
hold **+0.213**, deployed and md5-verified. All four shipped bitstreams are now
built from the same commit. Smoke-tested with a hiscore dump loaded so the
NMK-24 path is live -- stagger1, grdnstrmk, bubl2000 and grdnstrm all reach
gameplay and respond to input (A->B diff 99.1-100%).

### NMK-24 · FIXED (2026-09-16). Was: eleven games halt once a high-score dump exists

**Resolved by `0c1a389`** -- `pause` was masking fx68k's `enPhi1`/`enPhi2`
independently, breaking the strict phase alternation the sequencer requires.
Verified on hardware by a full 82-set sweep on the post-fix `20260917`
bitstreams, with the 64 stashed `.nvm` dumps restored so the failing condition
was actually reached: **81/82 pass, and 10 of the 11 originally-broken sets are
recovered** (hachamf, hachamfa, hachamfb, hachamfp, strahl, strahlj, strahlja,
strahljbl, acrobatmbl, macross2g).

The one holdout, **macross2k, turned out to be a different bug entirely** -- a
data error, not the clock gating. See `HS_CHECK_OVERRIDE` in
`tools/gen_hiscore_mra.py`: its hiscore.dat block matches its siblings' except
the final record's check bytes at `1fd600` (`00,73` vs their `01,63`), and with
`00,73` the module's check never passes so it retries forever and hammers the
CPU. Given the parent's bytes it runs. Measured, hiscore ON with a dump:

  | macross2k config | result |
  |---|---|
  | hiscore OFF | runs |
  | `00,73` (dat as written) | FROZEN, both shots byte-identical, reproduced twice |
  | final record dropped | runs |
  | `01,63` (parent's bytes) | runs |

`HS_EXCLUDE` is now **empty**, and all 82 hiscore-enabled `.mra` ship their
regions.

Sweep-method notes worth keeping:
- The discriminator is the **A->B screenshot diff**, not whether shot A is
  blank. A wedged game freezes ~5 s after load so both shots are the same
  frozen frame; a blank shot A is just an attract fade at the 45 s mark.
  hachamf and hachamfa both read `A lit% = 0.0` while being perfectly healthy,
  and scoring on blankness would have reported them as failures.
- Status bits live in `config/<SETNAME>.CFG`, 16 bytes, little-endian:
  `status[39]` (High Scores) is **byte 4, bit 7 = 0x80**. Writing that file
  directly is equivalent to toggling it in the OSD (verified byte-identical
  against one MiSTer wrote itself), which is how 82 games get enabled without
  82 OSD navigations. `.nvm` files are named by MRA DESCRIPTION, `.CFG` by
  SETNAME -- they do not match.
- The dumps live in `/media/fat/hs_nvms/`. They had been moved out of
  `config/nvram/` to stop the games breaking, so **a sweep that does not
  restore them passes vacuously**.

---

#### Original investigation (kept for the method, and because the chain was wrong twice)

### NMK-24 · Eleven games halt themselves once a high-score dump exists
- **Cores:** NMK16_Gunnail, NMK16_Macross2 · **Severity:** bug ·
  **Status:** mitigated (hiscore removed from the affected sets and the whole
  feature off by default); **root cause confirmed 2026-09-16** — the NMK004
  resets the 68000 and the reboot never completes. Not yet fixed.
- **Symptom:** with a saved `.nvm` present, the game boots, draws, then stops
  responding, with audio at exactly 0.0 RMS. Delete the `.nvm` and it is
  perfect.
- **THE CAUSE (confirmed on hardware 2026-09-16): the NMK004 sound MCU resets
  the 68000, and the game never finishes rebooting.** `gunnail_core.sv`'s
  `m68k_extReset = reset | (nmk004_p4[0] & has_nmk004) | prot_loading | ...`
  gives the sound MCU a direct line to the main CPU's reset. Probing each term
  separately with a sticky latch (armed only after `reset` has been low ~1.7 s,
  so the power-on reset cannot pollute it) and reading it off a screenshot:

  | | `reset` | **`nmk004_p4[0]`** | `prot_loading` | extReset edges |
  |---|---|---|---|---|
  | healthy | 0 | **0** | 0 | **0** |
  | frozen | 0 | **1** | 0 | **2** |

  The full chain: hiscore becomes active -> the NMK004 asserts its host-reset
  line -> the 68000 is reset mid-game -> boot re-runs from the reset vector
  `$007E42` -> boot writes the `BRA *` placeholder to `$0FEF00` and jumps
  there before the real routine is copied over it -> the CPU spins forever.
  Four independent measurements agree: the PC-trap (CPU spinning in RAM), the
  crash context (`JMP $0FEF00` reached from boot), the `$0FEF00` write snoop
  (the boot placeholder `60FE` is the LAST write, so boot ran after the game
  was already up), and this reset probe naming the term.
- **WHY the NMK004 asserts it: it takes a TRAP through vector `$0038`.** A
  4-deep history of the MCU's fetch PCs, frozen at the instant it asserts
  `p4[0]`, reads `$0082 <- $0083 <- $0085 <- $00A7` -- sequential execution in
  the boot ROM's low region. The vector table entry at `$0038` is
  `1A 82 00` = **`JP $0082`**, so that is the trap handler, and it ends:

  ```
  00A7: 37 C8 01    LD (FFC8),#$01   ; assert the 68000 reset (port 4 bit 0)
  00AA: 1A 00 00    JP  $0000        ; restart the MCU itself
  00AD: "All Music,E..."             ; ASCII diagnostic string
  ```

  So the sound MCU hits an error trap, deliberately resets the 68000 and
  restarts. The `$018B` assert caught by the earlier probe is the SECOND
  pass -- boot init after that restart. Full chain: trap at `$0038` ->
  handler `$0082` -> reset the 68000 at `$00A7` -> 68000 reboots -> `BRA *`
  at `$0FEF00` -> spin.
- **The `$0038` trap is INTT1, and the handler is a WATCHDOG.**
  `tlcs90.sv:1337` computes `irq_vector = 0x0010 + (irq_idx+3)*8`, so `$0038`
  is `irq_idx = 2` -- the third source, a timer interrupt. The handler decodes
  as:

  ```
  0082: 02       DI            ; disable interrupts
  0083: 9F 30    DECW ($30)    ; decrement the counter at $FF30
  0085: C6 20    JR Z,+$20     ; at ZERO -> $00A7, otherwise fall through
  0087: 09       EX AF,AF'     ; \ the ordinary music-tick work
  0088: 0A       EXX           ; /
  00A6: 1F       RETI
  00A7: 37 C8 01 LD (FFC8),#01 ; assert the 68000 reset (port 4 bit 0)
  00AA: 1A 00 00 JP $0000      ; restart the MCU
  ```

  `cc = 6` is ZF (`tlcs90.sv:559`), so the reset fires only when the counter
  reaches **zero**. Direct 8-bit addressing is the `$FF00+n` short form, so
  `($30)` is `$FF30` -- inside the internal RAM window `0xfec0-0xffbf`
  (`nmk004_core.sv:22`), not an SFR. `$0082` is just the normal music-tick
  ISR; the watchdog check is its first two instructions. (The ASCII after the
  handler is only a copyright banner, "All Music,Effect Software(C)1990 N M K
  Corporation" -- not a diagnostic.)
- **The reload is the NMI handler, and NMI means "the host sent a command".**
  The vector table is sparse -- only two live entries, everything else a bare
  `RETI`:

  | vector | source | target |
  |---|---|---|
  | `$0018` | NMI | `JP $0079` |
  | `$0038` | INTT1 (idx 2) | `JP $0082` |

  and `$0079` does nothing but reload the counter:

  ```
  0079: 0A            EXX
  007A: E3 FC EF 4A   LD HL,($EFFC)    ; per-game constant; hachamf: $0800 = 2048
  007E: 4F 30         LDW ($FF30),HL   ; reload the watchdog
  0080: 0A            EXX
  0081: 1F            RETI
  ```

  The same two instructions appear once more at `$0175`/`$0179`, in boot,
  immediately before the `37 C8 00 / 37 C8 01 / 37 C8 00` pulse at `$0188`
  that releases the 68000 -- i.e. boot arms the watchdog, then starts the CPU.

  **So the NMK004 resets the 68000 if it goes 2048 INTT1 ticks without a sound
  command.** The timeout constant lives at the top of the per-game external
  ROM (`$EFFC`), which is why the shared boot ROM can implement it generically.

  Note the search trap that hid this for a whole session: a scan for writes to
  `$FF30` found *nothing*, because the reload is opcode `0x4F`
  (`LDW ($FF00+n),HL`, `tlcs90.sv:480`) -- the register-store form. Scanning
  only the immediate (`0x3F`/`0x37`) and prefixed (`0xEF`/`0xEB`) forms misses
  it. When a byte-pattern scan over a ROM returns zero hits, enumerate the
  addressing modes from the decoder before concluding the write does not exist.
- **The watchdog does not drift from the pause.** `nmk004_core` passes the
  same `cen_eff` to BOTH the CPU core and `nmk004_periph`, and the timers are
  `cen`-gated (`nmk004_periph.sv` lines 166/236/333), so pausing the MCU
  pauses its timers too. The counter and the main loop stay in step -- a pause
  alone cannot expire the watchdog.
- **MEASURED: the watchdog is DOWNSTREAM. The causal chain recorded earlier in
  this entry was backwards.** The NMI that reloads the counter is raised by an
  ordinary 68000 register write (`sel_nmi & cpu_write`,
  `gunnail_core.sv:2021`), not by a RAM access -- so a *paused* 68000 still
  reloads it, and only a *wedged* one stops. `sim/rtl/gunnail_hs` with the real
  `hiscore.v`, hiscore ON, 260M ticks (`tb_gunnail_hs.cpp`, the `$0082` /
  `$00A7` / `$0FEF00` taps):

  ```
  watchdog ISR($0082) 939 entries (first tick 26147266)
  watchdog FIRE($00A7) 0
  68000 spin($0FEF00) 409199 fetches (first tick 10144920)
  ```

  The 939 ISR entries span ~234M ticks, i.e. one per ~249k ticks: at
  clk_sys = 40 MHz that is **INTT1 ~= 160 Hz**, so the 2048-tick timeout is
  **~12.8 seconds of continuous silence**. Two consequences:

  1. The watchdog cannot be the initiating cause of a freeze that appears
     immediately -- it needs ~13 s of silence to expire. The **two** reset
     edges the hardware probe measured are two such cycles: wedge -> watchdog
     -> reset -> reboot -> wedge again.
  2. This sim can never exercise the watchdog at all: 260M ticks is 6.5 s,
     half a single timeout. Any future test of the reset path needs ~800M+
     ticks (45+ min), and the `wd_fire = 0` above is therefore **not**
     evidence that the reset does not happen -- only that it is out of range.

  So the first cause remains the hiscore arbitration wedging the 68000, and
  the whole `$0038` -> `$00A7` -> reboot -> `$0FEF00` chain documented above is
  a *symptom*. Work the arbitration, not the MCU.
- **The hiscore-OFF control, same binary, same 260M ticks** (`gunnail_hs`,
  `run_wd_on.log` / `run_wd_off.log`):

  | metric | OFF | ON |
  |---|---|---|
  | frames rendered | 366 | 366 |
  | 68000 instructions | 10,942,638 | 8,470,348 (**-22.6%**) |
  | watchdog ISR entries | 1127 | 939 (-16.7%) |
  | host commands | 22 | 23 |
  | distinct PCs, final quarter | 366 | 473 |
  | `$0FEF00` spins | 409,202 | 409,199 |
  | last-frame nonzero px | 57,344/86,016 | 13,835/86,016 |

  Three metrics are now **retired as useless** for this bug, each having
  briefly looked like evidence:
  - **`$0FEF00` spin count** -- 409,202 vs 409,199. Identical. It is the
    game's normal idle-until-interrupt loop, entered every frame.
  - **host-command count** -- 22 vs 23. The "23 vs 243" reading was a
    comparison against a *differently configured* older run, not a control.
  - **distinct PCs in the final quarter** -- ON is *higher* (473 vs 366).

  What does separate them is the 68000 losing **22.6% of its instructions**,
  and the frame content diverging. Note the MCU only loses 16.7%, so the CPU
  is slowed ~7% more than the sound MCU rather than exactly in step -- far too
  little to matter against a 12.8 s watchdog, but worth knowing.
- **Caveat on the `$0FEF00` tap:** first-spin tick 10.1M is 0.25 s, which is
  *boot* -- `$007F2A` jumps there on every power-up, so "first spin" fires even
  on a healthy run. The control above then showed the *count* is useless too.
- **hachamfp (NO protection MCU) is CLEAN in sim on current master, and that
  puts the MCU path back in scope.** Same harness, `SEL=11`, 260M ticks, using
  hachamf's hiscore config -- which is legitimate: hiscore.dat gives
  `hachamfa`/`hachamfp` `fc000,3df,01,4e` and `hachamf`/`hachamfb`
  `fc000,3f0,01,4e`, i.e. the **same address and the same start/end check
  bytes**, differing only in length, so the module engages identically.

  | | hachamfp OFF | hachamfp ON |
  |---|---|---|
  | distinct PCs, final quarter | 387 | 387 |
  | 68000 instructions | 11,579,446 | 11,415,789 (**-1.4%**) |
  | last-frame nonzero px | 57,344 | 57,344 (identical) |

  1.4% and identical frames = hiscore engages, completes and settles. Compare
  hachamf's -22.6% with diverging frames: something there keeps thrashing.

  **So the split is the opposite of what this entry assumed.** The set WITHOUT
  the protection MCU is fine; the set WITH it is not. The earlier note that
  "the MCU-less hachamfp fails too, so this is not about protection" was
  measured on the shipped `20260916` bitstreams, which **predate both committed
  fixes** (`b22abee` `~pause`, `52963f3` CPU read latch). The sim builds from
  master and has them.
- **`HS_EXCLUDE` in `tools/gen_hiscore_mra.py` is STALE and must be
  re-measured.** Every set on that list was determined on pre-fix bitstreams.
  hachamfp already looks clean in sim with the fixes present, and the release
  chore (rebuild all four cores from master, re-run the hiscore sweep) is the
  thing that decides which entries can come off. Do not treat the current list
  as the set of genuinely broken games.
- **Caveat on the pixel count:** 13,835 vs 57,344 px is not yet established as
  a wedge. The ON run is 22.6% slower, so it is at a different point in the
  attract loop, and a blank-ish screen may simply be a transition. Deciding
  this needs the frame *series* (`TB_DUMP_PPM=1 TB_PPM_FROM=330`, run in
  separate directories or the second run overwrites the first's PPMs): a
  wedged game shows a STATIC picture across many frames, a healthy one does
  not. Do not quote the single-frame number as a failure metric until that
  check is done.
- **What remains: what makes the MCU take that trap.** Freezing it mid-fetch
  is NOT it -- deferring `pause` to a fetch-free point (`snd_pause_eff`,
  sampled only while `~nmk004_rom_rd`) removed the `pause & snd_stall`
  coincidence entirely and changed nothing: hachamf 1, hachamfp 1, with
  hachamfb still 8 (no regression). Suspect instead either a bad opcode
  reaching the decoder or our TLCS-90 raising this trap spuriously when `cen`
  is gated. Identify which vector `$0038` is on the TMP90C840 and probe the
  trap condition directly.
- **Superseded:** `pause` does land mid-ROM-fetch (`pause & snd_stall` is 1
  frozen, 0 healthy -- that measurement stands), but it is benign; the model
  that it caused a stale-word latch was wrong.
- **What NOT to try: simply not pausing the sound MCU.** Splitting `pause` so
  hiscore gates only the 68000 (leaving NMK004/Z80 running) **regressed**
  `hachamfb` from 7/8 to 3 and fixed nothing -- it breaks the 68000<->NMK004
  handshake in a new way. Pausing both together is also not enough, since that
  is what the shipped build does. The fix must stop the MCU deciding to assert
  the line, not change who gets paused.
- **Earlier framing, now superseded:** the halt at `$0FEF00` was first read as
  an error handler the game jumps to on failure. It is not -- `$007E42` is the
  **reset vector**, so that code is boot, and `BRA *` is a placeholder boot
  installs before copying the real routine over it. hachamf's 68000 is not
  crashed, stalled or starved — it is *executing an infinite loop it installed
  on purpose*. From the ROM (`mame_roms/hachamf.zip`, `7.93`/`6.94`
  interleaved):

  ```
  007E82: 33F9 00007F30 000FEF00   MOVE.W  $00007F30,$000FEF00  ; copy 60FE...
  007E8C: 2E0F                     MOVE.L  A7,D7                ; ...i.e. BRA *
  ...
  007F1E: 2E47                     MOVEA.L D7,A7                ; restore SP
  007F20: 598F                     SUBQ.L  #4,A7
  007F22: 33FC 00FF 000FEF18       MOVE.W  #$00FF,$000FEF18     ; set a flag
  007F2A: 4EF9 000F EF00           JMP     $000FEF00            ; jump to it
  007F30: 60FE                     BRA     *                    ; the loop word
  ```

  `$0FEF00` is **main RAM**. The game copies `BRA *` there, stashes the stack
  pointer, and jumps in. So NMK-24 is an **error path in the game's own code**,
  reached because something upstream decided the machine was faulty.
- **How it was found, after six wrong answers.** Six candidate fixes were
  derived by reading the RTL. Every one was a real defect; **none was the
  cause.** What settled it was looking at the hardware instead: two debug
  bitstreams with an on-screen overlay (a few 8-px cells along the top of the
  active area, read back out of a native screenshot).

  | probe | what it showed |
  |---|---|
  | `hiscore.v` FSM state + `pause_cpu` | `pause_cpu` **0** while frozen for 48 s — *not* a stuck pause |
  | last instruction-fetch PC + fetch counter | PC `$0FEF00` (RAM, not ROM) and the counter still moving — CPU **alive** |
  | last in-ROM PC + first out-of-ROM PC (sticky) | jumped from `$007F2A`, stable across frames |

  Healthy hachamf runs at `$008DB2–$008DF6`. **Build the probe; do not reason
  about the symptom.** Each overlay build was ~35 minutes and worth more than
  every hypothesis that preceded it.
- **This explains what defeated every earlier theory.** It freezes even when
  hiscore provably never writes a byte (the never-matching-marker variant);
  slowing its retry rate **220x** (135,600/s -> 610/s) changes nothing; a
  single 5 s OSD pause is harmless (5/5 distinct frames after release); and
  `acrobatm` vs `acrobatmbl` land on opposite sides of a **byte-identical**
  hiscore config, as do `macross2` and `macross2k` on the **same 5504-byte
  dump**. Those are different games' self-checks reacting to the same
  perturbation — which is exactly why the affected set follows no structural
  rule and **must be measured per `game_sel`, never predicted**.
- **Affected (measured):** NMK16_Gunnail `hachamf`, `hachamfa`, `hachamfb`,
  `hachamfp`, `strahl`, `strahlj`, `strahlja`, `strahljbl`, `acrobatmbl`;
  NMK16_Macross2 `macross2k`, `macross2g` — 11 `.mra`, 7 `game_sel`. Their
  `<rom index="3">`/`<nvram index="4">` are removed and the sets are in
  `tools/gen_hiscore_mra.py`'s `HS_EXCLUDE`. The other **71** sets keep
  working high scores. All four cores have been swept with the feature ON.
- **Four real defects were fixed along the way. Keep them; none is the cause.**

  | fix | evidence it is real | why it is not the cause |
  |---|---|---|
  | `grant` ignored `hs_access`, so MCU writes were acknowledged then dropped | 242 -> 0; MCU bus 4,402 -> 22,885 | MCU-less `hachamfp` fails too |
  | `hs_access` held across the whole pause (`ram_intent_*` unconnected) | hard freeze -> boots further, animates | still stops short of play |
  | hiscore overrode the RAM port instead of yielding | stress sim 2 PCs -> 367, 1,000 px -> 57,344 | hardware unchanged |
  | `cpu_wants`/`grant` not qualified with `~pause`, and the CPU read the shared port live (DTACK-to-latch race) | recovered `hachamfb` and `strahl` (1 -> 7/8) | the other five still halt |

  The last two are cumulative and independent: `~pause` fixed `hachamfb` and
  not `strahl`; the CPU read latch fixed `strahl`. Both are in
  (`b22abee`, `52963f3`).
- **`hiscore.v` has NO synchronous reset** — `reset` appears only as
  `reset_last` (falling-edge detect) and a `reset == 0` guard, and nothing
  clears `pause_cpu`. Holding the module in reset therefore cannot release the
  CPU, so the "High Scores" option gates `pause_cpu` at the **output**
  (`hs_pause = hs_pause_raw & hs_enable`), not just the module's reset.
- **Where to resume:** the code at `$007EE0–$007F1E` — a series of
  `MOVE.W <ROM addr>,Dn` / `DBF` loops, with `$007E8C` stashing the stack
  pointer that `$007F1E` restores — has the shape of a self-test or protection
  check. Identifying which condition routes into `$007F2A` would name the
  exact thing the hiscore module disturbs. Note no arbiter work can prevent
  this: the game halts *itself*.


### NMK-20 · ssmissin BG "corruption": two missing driver behaviours
- **Severity:** bug · **Status:** **FIXED and confirmed on hardware
  2026-09-14**; the original "hardware-only" diagnosis was a
  misdiagnosis
- **Ref:** `/home/vboxuser/archive_e6e7074/FINDINGS.md` (superseded on
  this point), "Restoring ssmissin onto NMK16_Gunnail.rbf" in
  `docs/hw-bringup.md`
- S.S. Mission's highway/field scenes rendered with dense 1-pixel
  vertical striping. This was recorded as corruption appearing **only on
  real hardware** — the reason the set was withdrawn from `master`. That
  premise was wrong: the cause was `decode_ssmissin()`, a graphics ROM
  decode the port never implemented, which affected every path equally.

**Confirmed fixed on the DE10-Nano (2026-09-14)** with the rebuilt
`Arcade-NMK16_Gunnail_20260913.rbf` (md5 `536a6426…`, 0 timing violations,
+0.640 ns, 26,560 ALMs), on the same attract city scene that produced
the original report:

| terrain box | h-run | v/h |
|---|---|---|
| board **before** | 1.18 | **3.74** (hard 1-px vertical stripes) |
| board **after** | 7.62 | **0.30** |
| MAME, city scene | 2.13 | 1.55 |

  The zoomed terrain now shows the same **isotropic green/tan dither**
  MAME draws, with clean horizontal lane markings. (The residual numeric
  gap to MAME is only a different scroll position inside the crop box —
  the texture character is the thing that matters, and it matches.)

**No collateral damage** — both changed signals are shared, so four sets
were re-checked on the same bitstream: **tdragonb** (the other
`gfx_swap34` user, the one set that would break if the OR were wrong) —
coastline/boats/foliage correct; **Bombjack Twin** (exercises the
`txvram_addr` mux with a busy TX layer) — round 1-1 and HUD correct;
GunNail — in-game starfield/sprites/HUD clean; US AAF Mustang — Normandy
map intact.

**What was measured (2026-09-14):**

| comparison | result |
|---|---|
| board frame vs reference sim frame (city scene) | **byte-identical (md5)** |
| hw-path sim vs reference sim (city window, 96MHz-equivalent) | **224/224 pixel-identical** |
| hw-path sim vs reference sim (coastline window) | 202/202 pixel-identical |
| hw-path sim 96MHz- vs 120MHz-equivalent (coastline) | 203/203 identical |

  The reference sim (`gunnail_mg`, `HW_ROMS=0`) has **no SDRAM, no
  arbiter and no prefetch cache** — it reads ROMs from `$readmemh`
  arrays. The board producing a byte-identical frame therefore rules out
  the entire memory path. **The SDRAM controller, arbiter and
  `tile_prefetch_byte` caches are exonerated**, on the failing scene and
  at the correct clock ratio.

**The two defects, both found by reading nmk16.cpp rather than pixels
(2026-09-14).** Neither is observable in any ssmissin attract/title
frame, which is exactly why every pixel-based test — including the
archive's "477/477 pixel-exact" claim — missed them.

1. **`decode_ssmissin()` was never implemented** (`gunnail_core.sv`,
   `g_gfx_swap34`). MAME permutes every byte of the **`bgtile` and
   `sprites`** regions at init with `{0x7,0x6,0x5,0x3,0x4,0x2,0x1,0x0}`
   — i.e. **bits 3 and 4 swapped** — and that table is byte-identical to
   `decode_data_tdragonbgfx`; the source comment says so outright
   ("Like Thunder Dragon Bootleg without the Program Rom Swapping").
   This core already had the exact transform as video_macross2's
   `gfx_swap34`, applied to BG tiles and sprites, but wired only to
   tdragonb. It now reads `g_gfx_swap34 = g_tdb_dec | g_ssmissin`, which
   needs its **own** signal: `g_tdb_dec` also drives the program-ROM word
   swap, and `decode_ssmissin` explicitly does not touch the program ROM.
   Corrupts BG and sprite *graphics* wherever real artwork is drawn —
   ssmissin's title and early attract have an all-tile-0 BG, so they look
   perfect.

2. **`txvideoram`'s `.mirror(0x1800)` was treated as address bits**
   (`gunnail_core.sv`, `txvram_addr`). `ssmissin_map` maps 1024 words at
   0x0D0000-0x0D07FF with bits 12 **and 11** don't-care. The index was
   `byte_addr[11:1]`, which consumes bit 11, so a mirrored write lands at
   word 1024+ instead of aliasing into 0-1023. Measured in MAME over 1200
   frames: **ssmissin 4096 base / 0 mirrored; airattck 0 base / 4096
   mirrored** — airattck writes through the mirror *exclusively*, using
   both bits. So this is inert for ssmissin and **fatal for
   airattck/airattcka**, which share this map and game id 52: their TX
   layer would be entirely lost. That is a strong candidate for
   airattck's own long-standing "vertical streaks over the background/
   starfield". Now masked for this map only — every other board maps
   0x800 of TX with no mirror (bit 11 never set), and tomagic maps a real
   0x1000 with bit 12 as its mirror.

Neither fix moves ssmissin's reference-sim score (54/62 before and
after), as expected: frames 20-81 exercise neither path. They were found
by reading the driver source. Defect 1 is **confirmed on hardware**
(table above); defect 2 is **confirmed in simulation on airattck**:

| airattck vs MAME, frames 20-81 | pixel-exact |
|---|---|
| **with** the TX mirror fix | **55/62** |
| without it (control, same build) | 10/62 |

  The 7 remaining misses are 6 boot-lag black frames (`sim nonblack 0`)
  and one transition frame — the usual shape. Visually the unfixed build
  draws a column of garbage blocks down the right edge of the AIR ATTACK
  title, which is precisely the "vertical streaks" airattck was recorded
  as suffering; the fixed build is pixel-identical to MAME there. So the
  prediction made from reading `.mirror(0x1800)` — that ssmissin is inert
  but airattck loses its whole TX layer — is borne out, and **airattck is
  now shipped**, together with airattcka.

**A third defect on this map, found while shipping them (2026-09-14).**
airattcka boots into a black screen: it reads **0x0C000C**, which
`ssmissin_map` leaves unmapped and MAME's 68000 space returns as
**0x0000**, while this core's read mux has always defaulted unmapped
reads to **0xFFFF**. On 0xFFFF it computes a bad jump target and spins
forever in unmapped space at PC 0x5F0C56 — 1.37M instructions and 853k
writes in the window, against airattck's 2.53M/212k. Matched to MAME
**for this map only**: the 0xFFFF default is wrong everywhere in
principle, but no other shipped game reads an unmapped address, and
flipping it globally under 50 working games is not worth the risk.

| set | before | after |
|---|---|---|
| airattcka | 24/62 (black from frame ~50) | **55/62** |
| airattck | 55/62 | 55/62 (unchanged) |
| ssmissin | 54/62 | 54/62 (unchanged) |

  All three verified in gameplay on the DE10-Nano: clean BG, TX and
  sprites, no streaking.
Note the same-scene `video_state` harness still disagrees with MAME for
unrelated, unresolved reasons (see below), so it played no part in
validating either fix.

**Also disproven, each with evidence:**
- *Prefetch-cache false hit on an in-flight entry* — `tile_prefetch_byte`
  writes tags only together with `sd_valid`.
- *Tile bank* — exactly one `tilebank_w` in the whole attract, value 0,
  so every scene reads the same half of the BG ROM.
- *SDRAM row-thrash from the scene's tile codes* — the striped city
  scene thrashes **less** than the clean coastline (85.7 vs 93.5 row
  changes per tilemap row).
- *Sprite/gameplay load* — the attract demo stripes too.
- *SDRAM timing margin* — a build with `RASCAS_DELAY=3`,
  `PRECHARGE_DELAY=1` (both clean, +0.384 ns) changed nothing, matching
  `rtl/sdram.sv`'s own record of both failing before.
- *Anything analog* (setup/hold, clock phase, refresh decay) — a striped
  frame reproduced **bit-for-bit across two runs on two different
  bitstreams and separate power cycles**. Marginal analog behaviour does
  not repeat bit-exactly.

**What is still open:** whether the two fixes above fully account for
the reported appearance. They cannot be confirmed against ssmissin's own
attract frames (which exercise neither), and the striped scenes only
appear ~5000 frames in, by which point the demo has drifted from MAME
(best same-index match 34% differing — see NMK-7).

`sim/rtl/video_state` was extended for exactly this: it now takes the
runtime layer configuration as parameters (`RASTER`, `LOWRES`,
`NMK214_EN`, `CFG_RT`, palette bases/masks) plus whole-layer scroll
inputs for non-raster games, and `gunnail_core.sv` gained `STATE_*` file
parameters with `VIDEO_ONLY=1` so a MAME dump can be rendered through the
**full shipping core** instead of a hand-mirrored standalone
`video_macross2` (`make GCGAME=ssmissin GCSEL=52 GCDUMP=<dir>/ssm_
gcrun`). The gunnail control renders byte-identical to the committed
`render_05394.ppm`, and injection is verified live by a zeroed-VRAM
probe.

**That harness still disagrees with MAME on ssmissin (~52% at frame 900)
for reasons not yet isolated, so it has NOT validated the two fixes.**
What has been checked and is correct: the BG VRAM dump equals MAME's own
`:bgvideoram0` share; the tile ROM equals MAME's region; the snapshot is
the right frame; `m_scroll[0]` is genuinely {0,0,0,0} (no writes at all
in frames 898-901); the BG VRAM index mapping matches MAME's geometry
(marker probe: VRAM row N renders at screen row N-1, which is right
because `set_raw(...,278,16,240)` puts the visible area at y>=16 against
our `BITMAP_Y0=16`, and x cancels via `scrolldx(92)` vs visible-x-92);
and the core's tile decode is bit-identical to an independent Python
decode. Two dead ends worth not repeating: a Lua `write_u16` marker probe
into MAME's VRAM proves nothing, because the debug path writes the RAM
share **without** calling `bgvideoram_w`, so `mark_tile_dirty` never
fires and MAME keeps rendering cached tiles; and `register_frame_done`
state produces frame N+1, not N.

**The methodological lesson, which is the most reusable part.** This bug
carried four wrong conclusions — stale-serve, a 1-pixel shift, timing
closure, and "hardware-only" — plus several more during the 2026-09-14
session (sprite load, SDRAM bandwidth via `TB_RAM_PER2`, the whole
analog-timing line). **Every one of them traces to comparing frames that
were not the same scene.** The defects were then found in about twenty
minutes by reading `nmk16.cpp`'s `ssmissin_map()` and `init_ssmissin()`
line by line against the RTL. **When a game-specific rendering fault
resists pixel comparison, diff the driver source against the port before
investing further in measurement** — a missing `init_*` decode or a
mishandled `.mirror()` is invisible to every frame statistic and cheap to
find by reading. The archive's own headline
numbers — terrain mean colour-run 1.34 (hw) / 1.74 (MAME) / 2.28
(reference sim) — were measured on non-corresponding frames and
therefore never meant anything. Two specific traps:
- A colour-run or anisotropy statistic does **not** separate defect from
  artwork here. ssmissin's terrain is genuinely dithered, and its
  highway scenes are genuinely full of vertical structure: the reference
  sim scores v/h 3.56 on a city frame that is provably correct output.
  Whole-frame variants are confounded further by sprite coverage.
- Before comparing two frames, prove they are the same scene (a
  near-zero pixel diff), rather than assuming equal frame indices
  correspond.

### NMK-7 · Attract demo diverges from MAME after ~1 minute
- **Severity:** limitation (verification only) · **Status:** wontfix
- **Ref:** "GunNail (the "NMK16_Gunnail" rbf)"
- RNG / non-cycle-exact timing; only static scenes are pixel-comparable
  on the board. Not a gameplay bug. Use `sim/rtl/video_state` (MAME RAM
  dump rendered through the video module) for pixel-exact checks of
  later scenes.

## NMK16_Macross2 (tdragon2 / macross2 / powerins)

### NMK-18 · powerins is drawn with an 8 MHz pixel clock, not the board's 7 MHz
- **Cores:** NMK16_Macross2 (powerins only) · **Severity:** limitation · **Status:** fixed (2026-09-11) — see "Video output at the board's pixel clock" in hw-bringup
- **Ref:** "Power Instinct on the NMK16_Macross2 rbf"
- The shared raster is 512 px at 8 MHz; the real board is 448 px at
  7 MHz (`set_screen_midres`). The line period is identical (64 us), so
  timing, interrupts and the frame rate were already exact, but the 320
  visible pixels spanned 40 us instead of 45.7 us — invisible on HDMI
  (the scaler stretches to 4:3), 12.5 % narrower than the PCB on an
  analog monitor. A 7 MHz enable from 40 MHz is fractional (40/7).
- Fix: `rtl/video_retime.sv` re-clocks the core's raster through a
  two-line buffer onto a new 56 MHz video PLL (`rtl/pll_video.v`,
  50 x 28/25), reading it out at an exact 8 MHz (56/7, tdragon2 and
  macross2, 512 px) or 7 MHz (56/8, powerins, 448 px) — 3584 clocks =
  64 us per line either way — one line behind, and regenerates HS/VS/DE
  with the H/V Shift trims in the board's own pixel units. CLK_VIDEO is
  now 56 MHz. Verified by a two-clock Verilator unit test
  (`sim/rtl/video_retime_test`: pixel-exact readback, HTOTAL 512/448,
  DE 384/320 x 224 lines, sync widths, with and without trims) and on
  the board (native screenshots unchanged, HDMI stable on all three
  games).

### NMK-19 · Power Instinct prototype sets have no .mra yet
- **Cores:** NMK16_Macross2 · **Severity:** gap · **Status:** fixed (2026-09-11)
- `powerinspu` / `powerinspj` use a different board layout in MAME —
  `ROM_LOAD16_BYTE` sprite pairs and split BG/OKI files. Both `.mra`
  files are now generated by `tools/gen_family_c_mra.py` (parent spec
  `POWERINSP`): the eight sprite pairs are `<interleave output="16">`
  blocks with the odd-offset chip (`fo*`) on even stream addresses
  (`map="01"`) and `fe*` on odd — the convention GunNail's maincpu pair
  already used — which reproduces the parent's raw word-swapped file
  order that the core's parity word rebuild and sprite byte-swap expect.
  Verified on the board: both sets boot, the attract fight and a played
  round show intact sprites, backgrounds and text, audio plays. The
  bootlegs `powerinsa`/`powerinsb`/`powerinsc` remain out of scope:
  different sound hardware (`powerinsa` has no Z80; `powerinsc` is not
  working in MAME either).
  **Update (2026-09-12/14):** `powerinsa` and `powerinsb` are no longer
  out of scope — both were ported as NMK16_Macross2 runtime clone modes and
  ship (`powerinsa` really does have no Z80; its OKI is driven straight
  off the 68000). `powerinsc` does not: MAME cannot run it either
  (*"different sprites' format not implemented"*), and although the port
  boots, its sprites draw wrong the same way. Its `.mra` is generated
  into the gitignored `.non-working/` rather than `releases/`, so it is
  never shipped or deployed — see `tools/gen_family_c_mra.py`'s
  `NON_WORKING` set.

### NMK-8 · macross2 shows a dead "Button 3" in the OSD button wizard
- **Severity:** limitation (cosmetic) · **Status:** fixed (2026-09-10 — not dead after all)
- **Ref:** "Gamepad Coin broken on macross2 only", "Autofire (tdragon2 and macross2)"
- The shared core's CONF_STR has one fixed 5-slot `J1` list and
  MiSTer's default gamepad mapping is positional against the `.mra`'s
  `<buttons>`, so macross2.mra must declare 5 names even though the
  game's own input port reads 2. That third slot was assumed to be a
  dead placeholder — but the autofire mux gives it a job: while P1/P2
  Autofire is on (enabled for macross2 the same day), the player's
  Button 3 is OR'd into Button 1 as a plain, non-autofire fire, exactly
  as on tdragon2. So the button a user is asked to define is the
  "hold-to-fire-normally" button when autofire is active, and only
  unused when autofire is off. Documented as such in `NMK16_Macross2.sv` and
  the Autofire section rather than as a dead slot.

### NMK-9 · tdragon2 heavy-sprite slowdown: how much margin is left?
- **Severity:** limitation · **Status:** closed — headroom measured, not thin (2026-09-10)
- **Ref:** "Slowdown in play: 68000 wait states and the sprite pass"
  (see its dated "Headroom" addendum)
- Board holds 56.2 plane-swaps/s in all 45 measured windows (was
  44-50 in busy play). The original worry was that the margin was
  unknown: the old table extrapolated to a 1,214-unit frame from a
  MAME Lua count of the sprite *table*, not of what the hardware draws.
- The hardware itself bounds the pass. MAME's sprite-clock budget
  (`nmk16spr.cpp`: 16 clocks per scanned sprite + 128 per 16x16 unit,
  cut off at 512*263 = 134,656 for every hi-res game — gunnail,
  macross2, tdragon2 and raphero all call `set_screen_hires`) is the
  same constant `MAX_SPRITE_CLOCK` in `video_macross2.sv`, so no frame
  can ever hand the renderer more than ~1,051 units (1,051 with one
  large sprite, 935 with single-unit sprites).
- Re-measured on the current RTL (`sim/rtl/tdragon2_hw`, `TB_AUTOPLAY=1
  TB_RAM_PER2=5`, 400 M cycles, 347 gameplay frames): pass = 44.7 k +
  351 clk x units (r.m.s. fit, max residual +5.4 k), per-unit cost
  303/308/309 clk median/p99/max with 77-81 clk of it SDRAM stall,
  median frame 344 k, worst observed 354 k (49.8 % of the 711,744-clk
  frame), 0 late plane swaps after boot. At the 1,051-unit hardware
  bound the fit gives 414-420 k = 58-59 % of a frame, i.e. ~41 %
  headroom in the worst frame the game can construct. The stall
  component is structural, not scene-dependent: a unit's 128 bytes
  are contiguous and the next pair is prefetched while the current one
  is consumed, so the per-unit stall is the first-fetch latency only.
- 68000 ROM wait states on the same run: 3.9 k clk median / 4.9 k max
  per frame (0.55 % / 0.69 %), 32,104 instructions per frame. The
  "any added ROM-bus latency reappears here first" caveat still holds
  for future SDRAM changes; re-run the audit after any change to the
  ROM caches or port assignment.

## NMK16_Raphero

### NMK-10 · NMK16_Raphero build is at the edge of timing/utilization
- **Severity:** infra · **Status:** fixed (2026-09-10) — see "Utilization: the palette and the duplicated VRAMs" in hw-bringup
- **Ref:** "Rapid Hero / Arcadia", "OKI still…", "Flip screen option"
- Was ~82% ALM / 94% M10K with `SEED` churning 7 → 19 → 23 → 43 and
  the Flip-screen change alone pushing one seed to −0.065 ns.
- Two causes, both in how the wrapper cores coded their RAMs, neither
  in the video logic: (1) the 1024 x 16 palette lived in flip-flops
  behind three asynchronous 1024:1 read muxes (raphero_core's own
  logic: 14,776 ALMs / 23,855 registers, i.e. more than half the core);
  (2) every dual-read VRAM (mainram, bgvram, txvram) was a 16-bit array
  with lane writes whose old-data read-during-write Quartus can only
  meet with a simple-dual-port M10K set PLUS a second full copy for the
  video read (bgvram alone: 64 spare M10K).
- Fix: palette taps registered (block RAM, one M10K pair per read port;
  the video composite gained a stage), and the three VRAMs recoded as
  two 8-bit lane arrays with the CPU port in Quartus's true-dual-port
  template, which infers one BIDIR_DUAL_PORT set. Same seeds, no
  retries:

  | core | ALMs before → after | registers | M10K | setup slack |
  |---|---|---|---|---|
  | NMK16_Raphero | 34,179 (82 %) → 20,365 (49 %) | 46,135 → 28,694 | 520 (94 %) → 442 (80 %) | +0.296 → +0.533 ns |
  | NMK16_Macross2 | 29,548 (71 %) → 15,793 (38 %) | 39,114 → 21,504 | 517 (93 %) → 439 (79 %) | +0.135 → +0.320 ns |
  | NMK16_Gunnail | 27,023 (64 %) → 21,244 (51 %) | 36,924 → 25,485 | 407 (74 %) → 375 (68 %) | +0.403 → +0.535 ns |

- Verified: the three hardware sims are frame-identical (422/422) and
  instruction-count-identical before and after each step; the three
  reference sims build; the new RBFs boot, play sound and show correct
  colours on the board. The worst setup path in every build is the
  framework's `pll_hdmi` scaler clock, not core logic (`clk_sys` has
  > 1.9 ns). NMK-1's "practical blocker" no longer applies.

## Verification gaps (works, not proven)

### NMK-11 · macross2 autofire verified via OSD only
- **Severity:** gap · **Status:** fixed (2026-09-10 — confirmed by the user in manual play on the board)
- The setting had only been seen to take hold in the OSD; no gameplay
  firing-rate capture was made for macross2 specifically (mechanism is
  tdragon2's already-proven path with the `& ~game_macross2` gate
  removed). Manual testing on the DE10-Nano confirmed autofire fires
  in macross2 gameplay, closing the gap.

### NMK-12 · New Orientation/Flip options not re-verified for settings persistence
- **Cores:** all three · **Severity:** gap · **Status:** fixed — verified on the box (2026-09-10)
- Vert 270 / Vert 90 / Flip screen were each verified by HDMI capture,
  but "Save settings → reload core → option still set" had only been
  checked for the original single-choice Orientation on tdragon2.
- Verified now on tdragon2 (NMK16_Macross2.rbf), gunnail and raphero, both
  directions: set Orientation Vert 90 / Flip screen On / H Shift +14 /
  V Shift +20 → OSD > System > Save settings (cursor confirmed on
  "Save settings", not "Reset settings", before each Enter) → reload
  the .mra → all four values come back; then restore Horz / Off / 0 /
  0 → save → reload → defaults come back. The box is left at defaults
  with a saved `config/<mra>.CFG` for each of the three .mra files.
  One procedural note for `tools/mister_keys.py` scripting: F12
  toggles the OSD, so a sequence must track whether the menu is open —
  a first pass sent the restore key presses into the game on two cores
  because the OSD had been left open after a capture.

## Documentation

### NMK-13 · `docs/hw-bringup.md` "Status" section and picture-offset item 2 are stale
- **Severity:** infra · **Status:** fixed (2026-09-10)
- The "## Status" section said input mapping was "not yet exercised in
  play on hardware" and the picture-offset section's item 2 listed the
  Orientation OSD option as "the remaining follow-up" — both long
  resolved. Rewritten: Status now summarizes the three shipped cores'
  verified state and defers the open-item list to this file (so it
  can't drift again), and item 2 points forward to the Orientation
  section.

### NMK-15 · raphero_hw sim: one OKI0 sample byte unserved at latch
- **Cores:** NMK16_Raphero, NMK16_Macross2 (both have NMK112) · **Severity:** gap (sim-observed residual) · **Status:** fixed (2026-09-10; all three RBFs rebuilt, deployed and board-checked)
- **Ref:** "NMK-15: the one OKI byte the fetch-hazard fix left" in hw-bringup; `rtl/nmk112/nmk112.sv` `hold`
- Symptom: `raphero_hw`'s golden-byte audit reported `oki0 727249
  latches / 1 wrong`, also "unserved at latch" — i.e. the chip latched
  a byte while `rom_ok=0`, which the `cen` stall gating is supposed to
  make impossible. Pre-existing (identical against the previous
  `tlcs90.sv`).
- Root cause (from a per-mismatch diagnostic that prints the previous
  two clocks): one clock before the latch the address was `0x1D0000`,
  resident, and the gated `cen` passed; at the latch it was
  `0x170000`, not resident — same 64 KB-page offset, different bank,
  **no cache fill on either clock**. jt6295 registers its internal
  pulses (`cen_sr32`) one clock after the gated `cen`, so the ADPCM
  latch lands one clock *after* the stall check; an NMK112 bank-register
  write from the sound CPU (sampled on `clk`, not `cen`) landing on the
  edge that sampled the passing `cen` changes the remapped address
  combinationally inside that window. The chip's own address pipeline
  can't do this (its updates are cen-aligned, ten clocks apart); only
  clk-asynchronous CPU writes can, and only NMK112 bank writes are
  (jt6295's phrase-start address load is cen4-aligned). NMK16_Gunnail has no
  NMK112 — hence its permanent 0/0.
- Fix: `nmk112.sv` gains a `hold` input; each core drives it with "a
  gated OKI cen is passing this clock" and a write arriving then is
  captured and applied one clock later, after the latch (a 25 ns shift,
  far inside MAME's own sub-sample write/fetch ordering). Decisive
  check: the pre-fix cache with the hold alone, on the *original*
  timeline (same 727,249 latches, same stall count), gives 0 wrong / 0
  unserved with 40 writes deferred and 0 lost. A first hypothesis — a
  prefetch fill overwriting the line being read in the same window —
  was refuted by the diagnostic (no fill occurred); the guard written
  for it is kept in `oki_rom_cache.sv` since it closes a real sibling
  hazard, but it fired 0 times on every OKI cache in every run and was
  not the fix (its 0-wrong result came from perturbing the audio-CPU
  cache's timing, which is why the diagnostic was needed).

### NMK-16 · tdragon2 HUD text column differs from MAME on alternating frames (~130 px)
- **Cores:** NMK16_Macross2 (tdragon2 measured) · **Severity:** limitation (0.15% of the frame) · **Status:** closed — boot-phase software timing, not the video path (2026-09-10)
- **Ref:** "NMK-16: the HUD marquee is two frames out of phase with gameplay"
- With the sim and MAME frame-aligned on gameplay (sim *S* = MAME
  *S-3*), 2 of every 4 frames differ by 126-141 px in one 14-px strip
  (x 353-366) — the vertical HUD text column. The first guess (a TX
  write landing between the strip's scanout and VBOUT) was wrong:
  `TB_LOG_M68K` shows the strip is TX columns 36-39 (written through
  the 0x1719xx mirror — `txvram_addr = byte_addr[11:1]`, and MAME maps
  0x170000-0x170FFF with `.mirror(0x1000)`, so both fold it the same
  way), rewritten *every* frame in vblank (vpos 249-263), with 12 of
  its 84 cells stepping through tile codes 321E → 3220 → 3222 → 3224
  every 4 frames — a 16-frame marquee. A vblank write is visible on
  the next frame on both sides, so display timing cannot separate
  them. A strip-only diff matrix (sim frames 1148-1166 × MAME
  1150-1165) then shows the marquee cells aligning at sim *S* = MAME
  *S-1* (0-6 px on that diagonal, 63-105 px off it) while everything
  else aligns at *S-3*: the marquee runs 2 frames out of phase with
  gameplay, exactly the 2-of-4 pattern. Both are 68000 software
  counters started during boot; the RTL's boot lands gameplay 3 frames
  later than MAME but the marquee counter only 1 frame later — the
  same boot-handshake timing class as NMK-3 (most plausibly the
  68000's wait on the Z80/YM2203 init busy-loops). Both video paths
  are exact on their own diagonals; nothing to fix.

## Not shipped (for completeness)

### NMK-14 · `gunnailb_core.sv` (sim-only) had the unqualified Z80 read mux
- **Severity:** bug (sim-only, no RBF) · **Status:** fixed (2026-09-10)
- **Ref:** "The second bug the first one exposed: the Z80 read mux"
- The three hardware cores qualify every memory select with
  `z80_mem_re`; the bootleg's core did not. Fixed the same way: the
  `sel_z80_rom`/`sel_z80_bank`/`sel_z80_ram` arms of the read mux are
  now `z80_mem_re & sel_z80_*`, so an `in a,(n)` (which drives A on
  A15..A8) can no longer be answered with a ROM/bank/RAM byte instead of
  the YM2203 status or sound-latch port.
- Evidence (`sim/rtl/gunnailb`, `make run`, 300 M clk_sys cycles, same
  timeline before/after; the 68000 side is identical in both runs —
  13,198,403 instructions, 345,205 writes, last PC $00C35C, 3 NMIs):

  | metric | before | after |
  |---|---|---|
  | Z80 instructions | 7,442,532 | 4,093,349 |
  | Z80 writes to YM2203 | 9 | 563 |
  | last Z80 fetch PC | $0AA5 | $0570 |

  Before the fix the bootleg's Seibu-style driver spun in its YM2203
  busy-wait reading program ROM (9 FM writes in 422 frames); after it,
  the driver runs its normal sequencer loop and programs the chip.

---

### NMK-34 · F2 was bound twice: Service Mode and savestate slot 2 (CLOSED, fixed and verified on hardware)

Every top level here binds **F2** to the Service Mode toggle, which is MAME's
own binding for it, and `rtl/savestate/savestate_ui.sv` bound the same set-2
scancode (`8'h06`) to **savestate slot 2**. Both acted on the same press, so a
Service Mode toggle was also a slot-2 savestate command and the reverse.

Found on the board in the sibling `Arcade-SandScrp_MiSTer`, which shares this
`savestate_ui.sv` and makes the same Service Mode binding; the collision is
identical here and had simply never been exercised.

**Slot 2 moved to F5** (`8'h03`). The slot keys are now **F1, F5, F3, F4** for
slots 1-4, a plain press to load and Alt+press to save, on all four cores. The
OSD entries and the F-key help string in each top level say so.

Moving the savestate side rather than the Service Mode side keeps MAME's
binding. The cost is a gap in the F1-F4 convention other MiSTer cores follow;
moving all four slots clear of F2 would have broken that convention for the
three keys that never collided.

Verified on a DE10-Nano with the rebuilt `NMK16_Macross2` running Thunder
Dragon 2:

| | |
|---|---|
| Alt+F2, the old slot-2 key | no savestate file appears |
| Alt+F5 | writes `Thunder Dragon 2 (9th Nov. 1993)_2.ss`, 149,512 bytes |

All four cores rebuilt for the change, 0 errors, timing closed on every one:
Macross2 +0.567 ns setup, Gunnail +0.268, Raphero +0.362, Afega +0.620.

One thing this does **not** fix, because it is the game's behaviour and not the
core's: toggling Service Mode mid-game does nothing, since these boards sample
that switch at boot. The keyboard toggle only bites across a reset.

### NMK-35 · `.mra` rotation was written as a number, so no vertical game was vertical (CLOSED, fixed)

Reported as issue #7 by matijaerceg, with the cause already correct in the
report. Every vertical game's `.mra` carried

```xml
  <rotation>1</rotation>
```

and MiSTer Main matches that tag as **text**, not as a number:

```c
// Main_MiSTer/support/arcade/mra_loader.cpp
is_vertical = strncasecmp(text, "vertical", 8) == 0;
```

`"1"` is not `"vertical"`, so `is_vertical` stayed false, and `is_vertical` is
what gates the `[arcade_vertical]` section of `MiSTer.ini` (`cfg.cpp`). A tate
cabinet therefore never picked up its video settings for any of these games.
Nothing was wrong inside the core: its own Orientation option was unaffected.

**Scope was wider than the report.** The report named 14 games and one
generator; the tag is emitted by **three** (`gen_gunnail_mra.py`,
`gen_raphero_mra.py`, `gen_family_c_mra.py`), the scaffold
`tools/mra-template.xml` had `<rotation>0</rotation>`, and clones get their own
files, so **45 shipped `.mra` files** carried it.

**Direction.** The report suggested an explicit direction rather than bare
`vertical`, because MiSTer falls back to CW when none is given. Checked: all 17
affected sets are `ROT270` in `nmk16.cpp`, and this family's own top level says
so of itself ("ROT270 in MAME: the board's image is turned counter-clockwise to
stand upright, which is screen_rotate's rotate_ccw=1 case"). So every one of
them is **`vertical (ccw)`**, and no per-set direction is needed.

Confirmed against a real MiSTer's arcade collection (1063 `.mra`): 177
`vertical (ccw)`, 176 `vertical (cw)`, 555 `horizontal` — and 16 files carrying
`<rotation>1</rotation>`, which were this project's, installed on that board.

### Two traps hit while fixing it, both worth keeping

**The base generators are destructive if run alone.** `gen_gunnail_mra.py` and
friends rewrite each `.mra` from scratch, which drops the `<rom index="3">`
hiscore block, `<nvram>` and the cheat block that `gen_hiscore_mra.py` and
`gen_cheats_mra.py` add as *later* stages — 616 deleted lines across 27 files
on the first attempt here. They also write clones flat into `releases/`, where
the committed tree keeps them under `_alternatives/_Parent/`, adding 66
duplicate files. The regeneration was reverted and the tag fixed textually in
place instead; the generators are corrected for the next full pipeline run.
**Run the whole pipeline or none of it.**

**`--` is illegal inside an XML comment.** The first version of the explanatory
comment above contained `strncasecmp(text, "vertical", 8) --` and broke
well-formedness in all 45 files at once. That is precisely what commit 08b52ad
("make every file well-formed XML so the downloader db can tag it") was about:
the downloader's strict parser silently drops every content-derived tag from a
file it cannot parse. Caught by parsing all 97 `.mra` with ElementTree before
committing, which is now also asserted inside the generators.

**Status:** fixed. 45 `.mra` rewritten, 3 generators and the template
corrected, all 97 files verified well-formed and carrying either
`vertical (ccw)` (45) or no tag (52, horizontal). Not yet confirmed on a tate
cabinet — the behavioural claim rests on the `mra_loader.cpp` quote in the
report.

### NMK-36 · High scores saved corrupt on NMK16_Gunnail and NMK16_Afega: every even byte after an entry's first was the byte two addresses before (CLOSED, fixed and verified on hardware)

Reported as issue #8 for Bombjack Twin and GunNail: High Scores on, the OSD
says it saved, and after a reload the scores are not there.

**Cause.** NMK-24 made hiscore the lowest-priority master of
`gunnail_core`'s work-RAM port and gave it its own read register, `hs_word`,
loaded only on a cycle the port served hiscore. That costs a clock: the port
registers the word, then `hs_word` registers it again. `hiscore.v`'s dump read
(SM_COMPAREREAD/SM_COMPAREDONE) samples one clock after it moves the address,
which is what `tdragon2_core`'s and `raphero_core`'s ports give and where
every earlier high-score check (NMK-26, NMK-33) was made. On this core it
sampled the previous word, with the byte lane of the current address: each
odd byte was right (same word as the byte before), each even byte after an
entry's first was the byte two addresses back. The restore path writes, so
it was never affected. Both rbfs build `gunnail_core`, so all their sets with
a high-score entry were affected.

What a user sees depends on the entry's last byte:
- **GunNail** (its third entry ends on an even address): the dump fails the
  NMK-33 start/end validation on load, is discarded, and the game boots with
  its default table -- "the scores are not there".
- **Bombjack Twin** (ends on an odd address): the dump passes validation and
  the corrupt table is restored.

**Fix.** `hs_dout_word = port_hs_r ? mainram_dout : hs_word`: on the clock
after the port served hiscore its own read is on the port's register, so it
is taken from there; `hs_word` holds it afterwards. Another master's word
still never reaches hiscore (`port_hs_r` is set only by a hiscore cycle).
A hiscore read delayed by a protection MCU taking the port can still be
sampled late; this fix does not change that case.

**Verified.**
- Simulation: `hiscore.v` against a model of each core's port, every table
  byte a function of its address. On the `gunnail_core` model the save was
  79/160 (bjtwin) and 2106/4217 (gunnail) bytes wrong, and 0 with the fix;
  the `tdragon2_core` model was 0 either way.
- DE10-Nano: High Scores On, no `.nvm`, 30 s of attract, OSD opened, the
  written `.nvm` compared with MAME's RAM at frame 1200. On the
  20260920 rbfs bjtwin 35/160, gunnail 1675/4217 and stagger1 (Afega) 9/60
  bytes differed; on the rebuilt rbfs (`Arcade-NMK16_Gunnail_20261004.rbf`,
  `Arcade-NMK16_Afega_20261004.rbf`) all three were identical. Restore: each
  saved file patched to a top score of 7777 and the core reloaded; Bombjack
  Twin's ranking showed `1st 7777 PPP` and GunNail's `1 STAGE1 7777 SMK`.

**Leftover files.** A `.nvm` these games wrote before the fix is corrupt:
delete `config/nvram/<game>.nvm` or use Reset Scores. (Until NMK-37 removed
the file check, GunNail's was discarded automatically; it no longer is.) High Scores is still Off by
default and needs System -> Save settings to survive a reload (NMK-26).

**Status:** fixed (2026-10-04, release v2026-10-04).

### NMK-37 · High scores that never restored: the NMK-33 file check discarded real saves, and six hiscore.dat records never matched their games (CLOSED, fixed and verified on hardware)

Found by a board sweep of all 83 `.mra` with a high-score table (2026-10-04,
the v2026-10-04 bitstreams): High Scores On, no `.nvm`, 30 s of attract, OSD
opened, the written file compared with MAME's RAM at frame 1200; then one
score byte of that file changed, the core reloaded and the OSD opened again
(a restore that did not land leaves RAM unlike the file, and the autosave
writes the game's own table over it). 76 sets saved and restored. Seven did
not, for two reasons, and the second turned out to reach every set.

**1. The NMK-33 file check.** `hiscore.v` compared each entry's first and
last byte in the downloaded file with the config's start/end values and
discarded the file on a mismatch. Those values are hiscore.dat's checks of
the game's RAM at boot, against its default table; nothing says the saved
table keeps them. In most games they are part of the table -- bjtwin's end
byte is the 10th name's last initial, raphero's the low byte of the 3rd
score -- so once a player's score entered the table and shifted it, the next
load threw the file away. Shown on the board with the v2026-10-04 Gunnail
rbf: bjtwin's saved table with only its last byte changed (`4C` -> `41`) was
discarded. Acrobat Mission hit it with no play at all: its third record is a
single flag byte at 0x80021 that must read 0x48 at boot and that the game
rewrites continually afterwards (0xDB, 0xBC, 0xDD in different runs), so
its saved file never passed. MAME's plugin does not inspect the file and
restores both.

Fix: the check is gone (`hiscore.v` back to upstream's restore path, the
RAM-side start/end check unchanged). The cost is NMK-33's protection: a
`.nvm` of bus noise written by a pre-2026-09-19 bitstream is restored again
instead of being ignored. Reset Scores, or deleting
`config/nvram/<game>.nvm`, clears one.

**2. Six records that never match.** In MAME 0.289's own plugin too (it
never reports "scores read OK" for them), the range does not end or start
where the game's table does, so the check byte is a 00 outside it:

| Sets | hiscore.dat | Now |
|---|---|---|
| hachamf, hachamfb | fc000, 0x3f0, 01/4e | fc000, 0x3e0, 01/4e (62 records of 16 bytes end on the 'N' at fc3df) |
| hachamfa, hachamfp | fc000, 0x3df, 01/4e | fc000, 0x3e0, 01/4e |
| strahl | f30d9, 0x18f, 55/88 | f30d9, 0x103, 55/88 (the World set's names are 8 bytes, strahlj's longer) |
| rapheroa | 1fe600, 0x60, 00/01 | 1fe601, 0x5b, 01/42 (raphero's layout; its default last byte is 0x42) |

`tools/gen_hiscore_mra.py` carries them as `HS_RECORD_OVERRIDE`; the six
`.mra` were rewritten in place (re-running the generator's record code over
all 83 changes only these six). With a hiscore.dat carrying the new records,
MAME's plugin restores a patched table byte for byte on all six.

**Verified** on a DE10-Nano with the rebuilt rbfs (all four: `hiscore.v` is
in each): the seven sets save (byte for byte as MAME, Acrobat Mission apart
from its flag byte) and restore; with the saved table's last byte changed,
the file is kept and restored on hachamf, hachamfa, hachamfb, hachamfp,
strahl, rapheroa, bjtwin, gunnail, raphero, tdragon2, stagger1 and grdnstrm.
(Acrobat Mission's last table byte is padding the game clears after boot, so
that change cannot survive there; its restore is shown by the score-byte
test.) Afega needed a new seed: 17 missed `pll_hdmi` setup by 0.118 ns,
seed 9 meets it.

**Status:** fixed (2026-10-05, release v2026-10-05).

### NMK-38 — No sync on analog or direct video while the ROM loads (closed, measured)

The core's raster is held at 0 by the game reset, which covers the ROM
download. `video_retime`'s read side, which makes the sync for analog and
direct video, only started at the first frame edge from that raster, so on a
fresh load there was no sync until the game ran: a CRT or a direct-video
converter lost the picture, the menu's loading screen with it. HDMI was
unaffected (the scaler makes its own timing). Arcade-GingaNin_MiSTer's GN-14
found it; the same fix here.

- `video_retime` (marked MODIFIED): the read side runs from configuration
  (its counters initialised, `running` set), so sync is there from the
  moment the FPGA is loaded. The first frame edge from the core's raster
  re-places it once, as it always did at the first frame: that is the one
  timing jump left, at the game's start.
- The picture is black while the raster is stopped: the read side counts
  its own frames since the last write-side frame start, and two without one
  blank it (the two-line buffer then holds stale lines). No reset wiring, so
  the file is the same in every core that has it.
- Not done: running the raster through the reset, which would remove the
  jump; it changes the frame phase the CPUs start in.

On the board, direct video on (the capture card cannot decode the 15 kHz
picture, but shows one only when there is a signal), the largest set loaded
through its `.mra`, seconds from the load to the first signal:

| Bitstream (set) | release (20261005) | this change |
|---|---|---|
| Afega (Fire Hawk, 8.0 MB) | 11 s | 4.5 s |
| Gunnail (Nouryoku Koujou Iinkai, 6.9 MB) | 15 s | 5.0 s |
| Macross2 (Power Instinct) | not measured | not measured |
| Raphero (Rapid Hero) | not measured | not measured |

The capture card hangs on the Macross2 and Raphero direct-video modes
(release and change alike), so those two were checked over HDMI only: both
load and play as before.

With direct video off, HDMI is as before (the game boots the same way); the
menu's "Sending" screen is now on black, where it showed whatever the
stopped core was putting out.

Timing met at each bitstream's seed: Afega +0.729 / +0.245 ns, Gunnail
+0.515 / +0.160, Macross2 +0.386 / +0.253, Raphero +0.437 / +0.246 (setup /
hold).

### NMK-39 — DDR3 ROM loading (closed, measured)

With `address="0x30000000"` on an `.mra`'s `<rom index="0">`, Main_MiSTer
assembles the ROM image straight into DDR3 and only frames it with a
download (ioctl_addr carrying the length, no writes); streamed, the image
crosses the HPS bridge at about 1 MB/s (one byte per HPS transfer).
`rtl/ddr_rom_load.sv` sits between hps_io and the core:

- a streamed download passes straight through (an `.mra` without `address=`
  still loads, checked on the board);
- a download on index 0 that ends with no write is a DDR3 load: the image
  is read back from DDR3 (one 64-bit read at a time, one word prefetched)
  and replayed to the core's loaders as the download it replaces, one write
  at a time, at least 8 clocks apart and never while the core holds
  ioctl_wait. The core sees one download from the first rise to the last
  replayed byte, so its reset and settling span the replay;
- hps_io's later downloads (the `<switches>`, the hiscore config, the
  `.nvm`) wait on ioctl_wait until the replay is done.

The reads take the savestate engine's place on the DDRAM port (that engine
is idle during a download) and give way to screen_rotate's writes. The
`.mra` generators write `address=`, and every `.mra` in `releases/` has it.
A unit test (both widths, unrelated clocks, a random DDR3 latency, busy and
rotation cycles, a random ioctl_wait) checks every byte and address, the
`<switches>` download started during a replay, and a streamed download after
it.

On the board, the largest set loaded through its `.mra`, how much earlier
the game runs than on the release (the two HDMI recordings aligned on the
game's own frames):

| Bitstream (set) | Image | Earlier |
|---|---|---|
| Macross2 (Power Instinct) | 16.5 MB | 11.8 s |
| Raphero (Rapid Hero) | 15.5 MB | 11.3 s |
| Afega (Fire Hawk) | 8.0 MB | 6.0 s |
| Gunnail (Nouryoku Koujou Iinkai) | 6.9 MB | 5.1 s |

Power Instinct's own ROM check passes after a DDR3 load (PROGRAM, SPRITE and
SOUND ROM CHECK OK); the old `.mra` (no `address=`) loads the same as on the
release on all four. The replay runs at about 3.5 MB/s, the loaders'
ioctl_wait the limit. Timing met at each bitstream's seed: Afega +0.568 /
+0.245 ns, Gunnail +0.552 / +0.247, Macross2 +0.373 / +0.252, Raphero +0.421
/ +0.246 (setup / hold).

### NMK-40 — No re-lock after a load or a reset (closed, measured)

NMK-38 gave analog and direct video a sync from the moment the core is
loaded, but when the core's reset ended its raster started wherever that
moment fell, and `video_retime` re-placed its read side to it: the sync
jumped once, and a CRT or a direct-video converter had to lock again, after
every load and every reset.

- The top ends the reset on `video_retime`'s `rel_tog`, which flips once a
  frame where the read side wants the core's raster to begin (a quarter of a
  line after its frame start, less the lines from the reset to the core's
  frame start: `rel_lead`, 38, or 30 for Many Block: video_timing leaves
  reset at line 240 (248) of 278). The reset is held for at most a frame
  more (`reset`).
- After the raster has been stopped (two frames without a frame start, or
  the reset) the first frame start that comes within an eighth of a line
  before to three quarters of a line after the read side's own is taken as
  it is: no move of the read side, so no jump. The two-line buffer has room
  for that much (the write side up to a line ahead of the read, and less
  than any core's blanking behind it). Any other frame start places the read
  side as before.
- The phase tests are constant compares on registered counters (the frame
  position, and the position against the expected start), a clock ahead: the
  first version, with a wrap-around subtraction, missed timing at 96 MHz.
- The picture is black from the reset to the core's first frame start after
  it (that is its vertical blank), and from the clock the reset is seen (the
  two-frame stall test alone left a short reset showing stale lines).

A Verilator test (`video_retime` with a raster model held in reset and
released on rel_tog, a download-length reset and a half-frame one, raster
start latencies up to 900 clk_r, the geometries of GingaNin, NMK16,
SandScrp, NS2 and MS1) checks that the hsync interval never changes, the
read side is never re-placed, and every pixel shown is its line's and
column's.

On the board, direct video on, an OSD Reset 25 s into the game (the capture
card shows a signal only while there is one): on the release (v2026-10-06.1)
the card lost the picture after the reset on Afega (Fire Hawk) and Gunnail
(Nouryoku Koujou Iinkai); with this change the signal runs through it. The
card cannot take the Macross2 and Raphero direct-video modes; over HDMI they
load and play as before, as do the other two.

Timing met at each bitstream's seed: Afega +0.663 / +0.245 ns, Gunnail
+0.448 / +0.253, Macross2 +0.633 / +0.248, Raphero +0.523 / +0.196 (setup /
hold).

### NMK-41 — The video timing changed at the end of every load (closed, measured)

NMK-40 kept the sync through the core's reset, but a load of most sets
still moved it once. The Gunnail, Afega and Macross2 cores take the game —
and with it the video timing — from the `.mra` `<switches>` third byte,
and Main_MiSTer sends the switches only after every `<rom>`. Until they
came the core ran as the idle-0xFF game: GunNail's 384-px line on Gunnail
and Afega, Power Instinct's 320-px one on Macross2. The low-res boards'
line has the same length but its hsync at clock 320 of 6144 instead of
5280, so the hsync jumped when the switches arrived; on Many Block the
vsync moved 8 lines as well. A CRT re-locked; the capture card lost
Spectrum 2000 (vertical) for 2–3 s on every load, and on HDMI the picture
slid sideways and the scaler showed its new-mode banner as the game started.

- Each `.mra` on those three RBFs now sends the game id first, as a
  one-byte `<rom index="2">` (the switches' third byte, bits 5:0) placed
  ahead of `<rom index="0">`: Main_MiSTer sends each `<rom>` as its parser
  closes it, in file order. `tools/gen_gameid_mra.py` writes it (97 files;
  it runs after the hiscore and cheat stages, before the autofire mirror).
- The tops latch that byte and select the game from it once it has come,
  from the switches otherwise, so an `.mra` without it still loads. The
  Autofire unlock (bit 6) stays a switches-only flag.
- The one timing change left is at the id's download, a moment after the
  core is configured, before the ROM; from then on the load, the reset and
  the game run in one timing.
- Raphero has one timing for every set and reads no id; its three `.mra`
  files are unchanged.

On the board, direct video on, every Gunnail and Afega `.mra` loaded from
the menu with the capture started 2 s after the load command: 79 of 82
held one signal from the loading screen into the game, Spectrum 2000
(vertical) included (5 of 5 lost it on the release). The other three
(GunNail, its trap15 hack, Task Force Harrier) have CRT Adjust on in the
test board's saved settings, a mode the card does not capture at all. All
97 also loaded over HDMI to the game's picture (Macross2's, whose modes
the card cannot take in direct video, with the same timeline as the
release), and the release's Spectrum 2000 `.mra`, without the id, still
loads and plays.

Timing met at each bitstream's seed: Afega +0.524 / +0.190 ns, Gunnail
+0.454 / +0.250, Macross2 +0.653 / +0.252 (setup / hold). Raphero is not
rebuilt.

### NMK-42 — A savestate let the cheat walk take main RAM from a running CPU (closed, measured)

Macross2 and Raphero only. Gunnail and Afega serve the back door only on
clocks the CPU and the MCU leave the port free (`hs_serve`), with a write
held until then, so the running CPU is never cut off there.

Found from NMKBP964's MP-20, where a save in Macross Plus with cheats on
crashed the game back to its boot every time; this top had the same wiring.
The savestate engine masks every pause source while it runs (`ss_busy`),
because the CPUs have to execute to reach their park monitors, and the mask
covered `ch_pause` too. The cheat engine still started its poke walk at each
vblank, and the walk drives main RAM's back door (`hs_access` takes the
RAM's address and turns the CPU's writes off) believing the CPU is held. So
during a save the walk and the running CPU could meet on the port: a CPU read
gets the walk's word and a CPU write is dropped. The park starts on the same
vblank as the walk, and its level-7 exception pushes the 68000's PC and SR to
the stack in main RAM: a dropped push resumes the game at a wrong address.

- No walk starts while `ss_busy` is set (`.vblank(vblank_core & ~ss_busy)`).
- `ch_pause` is outside the `ss_busy` mask, so a walk already under way when
  a save starts holds the CPU until it ends (a few dozen clocks). No walk
  starts after that, so the park is never held up.
- `ss_busy` is declared ahead of the cheat block.

The releases were not tried for it here. GingaNin's release, with the same
wiring, wrote 15 of 15 saves with every cheat on: Macross Plus's 68EC020 met
the walk every time, while a 68000's exception push evidently comes after
the walk has ended, so the hole is there without showing. With this change,
on the board, every cheat on, 12 saves in play at ~5 s intervals, each one
written (the `.ss` file's time moved) with the game running on, then an F1
that went back to the saved point with play going on: Thunder Dragon 2
(Macross2, 52330 points back to 51970) and Rapid Hero (Raphero).

Timing met at each bitstream's seed: Macross2 +0.135 / +0.199 ns, Raphero
+0.423 / +0.147 (setup / hold). Gunnail and Afega are not rebuilt.

### NMK-43 — A sound command during a savestate could stop the Z80 and every later save (closed, measured)

Found from Sand Scorpion's SS-21, on the same wiring. On gunnailb and tomagic
(`g_m2snd`, the Gunnail RBF) the sound driver takes every 68000 command
through NMI: the line was `~z80_latch_pending & ~z80_nmi_park`, and the park
monitor is served from the first NMI-entry fetch at 0x0066 while `ss_freeze`
is up. A command's NMI arriving in that window entered the monitor instead of
the driver's handler, the latch was never read, and `z80_latch_pending` held
the line low: no NMI edge again, so no further command and no later park. On
Sand Scorpion it stopped every save after the fourth to sixth.

- While `ss_freeze` is up the latch is kept off the line, and the park NMI is
  raised only after the line has been high for 2048 clocks; a command NMI
  already pending enters the monitor by then and the park NMI is not raised.
- When `ss_freeze` drops, a command still pending gives a fresh falling edge
  to the driver's handler.
- The other sets on the RBF keep the park NMI alone, as before.

On the board the release did not show it on GunNail (bootleg): 20 of 20 saves
in play were written (its commands evidently do not land in the park's
window). With this change, GunNail (bootleg) 15 of 15 and Tom Tom Magic 10 of
10 saves in play, each followed by a load back to the saved point with play
going on, and the parent GunNail 3 of 3.

Gunnail rebuilt at seed 3 (setup +0.471 ns, hold +0.250 ns). Afega shares
`gunnail_core` but ships neither set and is not rebuilt.

### NMK-44 — The YM2203's SSG was ~9 dB too loud, and Macross II's music lost ticks (closed, measured)

Reported by a PCB owner (Macross II, Macross, Task Force Harrier): the higher
notes too pronounced on every game, and heavy music slowdown on Macross II's
Medium stage 3.

**SSG level.** jt12 wires jt49 with its compressed `COMP=1` volume table
(~29 dB range); the real chip and MAME's ymfm have ~44 dB. Macross II only
uses SSG volumes 1-7, where that put the square waves 7-18 dB loud, and the
cores added the SSG to FM 1:1 instead of at MAME's 0.50 (per channel) vs 1.20
(FM) routes. jt49's own `COMP=0` table is no answer either: it puts fixed
volumes one envelope step low (`{v,v[3]}` instead of ymfm's `2v+1`) and comes
out 3.5 dB quiet. Fix: a `SSG_COMP` parameter through jt03/jt12_top, a sixth
jt49 table (`COMP=5`) that is ymfm's `s_amplitudes` rescaled to 8 bits with
fixed volumes on its odd steps (vendored change, see `deps.lock`), and the
mix `fm + psg x 27` (Power Instinct `x 64`, MAME routes both at 2.0) on all
three YM2203 cores.

Measured by replaying MAME's YM2203 write log for 90 s of Macross II into a
jt03-only Verilator harness against MAME renders with all but one source
muted (`device_channel_volume`, ymsnd outputs 0-2 = SSG, 3 = FM): FM +0.03 dB,
SSG +0.14 dB (was +9.1). On the board, 150 s of attract vs MAME: Macross II
band correlation 0.965 -> 0.989, its 344 Hz-11 kHz bands from up to 3.6 dB
over MAME to a flat ~1 dB under, like the lows; Task Force Harrier 0.921 ->
0.936. Still open: above ~14.5 kHz the board is 6-18 dB over MAME on all
three games, Rapid Hero too (its attract is OKI only), so not the SSG --
probably the OKI output's zero-order hold against MAME's resampler; not
changed.

**Follow-up, 2026-10-27.** Upstream jt12 (efa4068, jt49 6f1247f) now picks
a `COMP=5` YM2203 table itself, with the same odd-step fixed volumes, so the
vendored change is gone and jt12 is unmodified again. Same replay: FM
bit-identical to the previous build, SSG +0.38 dB against MAME; the `x 27`
mix is kept.

**Music slowdown.** Macross II's Z80 runs one music tick per YM2203 Timer A
overflow and clears the flag at the end of the handler, so a handler longer
than the period loses a tick. MAME at 4 MHz already spends ~83% of the
Medium stage track in it and loses 6-10% of ticks (boss track ~18%); a
model from MAME's per-tick times puts +10% Z80 cost at 19% lost and +25% at
48%. The Macross2 RBF fetched the Z80 program through the one-line
`rom_cache1_byte`; it now uses `oki_rom_cache` (16 lines, next-line
prefetch) like Raphero and Gunnail. In the HW_ROMS=1 sim: 0-3 WAIT cycles per
frame of ~71,000 Z80 cycles, no tick lost. Stage 3 itself has not been
reached on the board; attract music stays aligned with MAME over 150 s. If
the PCB's Z80 turns out faster than MAME's unverified "Z8400B 4 MHz ?", the
clock is the next thing to change.

Macross2 seed 11 (setup +0.746 ns, hold +0.247 ns), Gunnail seed 3 (+0.244 /
+0.237 ns), Raphero seed 11 (+0.479 / +0.252 ns; 23 missed by 0.010 ns).
Afega has no YM2203 and is not rebuilt.

### NMK-45 — jt51 on upstream 2ca6601: the YM2151's measured envelope, timers and stereo windows (closed, measured)

Upstream jt51 985a573 -> 2ca6601 (unmodified; the Afega boards are its only
user here). From the YM2151 itself, per upstream's silicon captures: D1L=15
is the bottom of the envelope (93 dB, as ymfm) instead of 48 dB; decay
rates 2-3 now progress; attack rates 62/63 hold their level; a timer's flag
is set only while its IRQ is enabled (the IRQ line itself is unchanged);
CSM key-on at a Timer-A start; noise silent at full attenuation; the
channel sum wraps at 18 bits; and left and right are summed over different
16-slot windows, as the chip serializes them to the YM3012.

**Measured, jt51 alone.** MAME's YM2151 writes (a Lua tap on the Z80's
F808-F809, 125 s of attract) replayed into jt51 at both pins, against ymfm
(MAME's YM2151, built from MAME's tree) given the same writes. Level and
per-channel spectrum are as close to ymfm as before or closer:

| set | level, old -> new | 20 ms envelope corr. | SNR vs ymfm, old -> new |
|---|---|---|---|
| redhawk | -0.05 -> -0.04 dB | 1.000 | 18.5 -> 18.9 dB |
| stagger1 | -0.06 -> -0.03 dB | 1.000 | 18.1 -> 18.5 dB |
| grdnstrm | -0.06 -> -0.03 dB | 1.000 | 16.0 -> 15.7 dB |

The one change MAME does not share is the stereo windows: summed to mono,
the half-sample offset between left and right is a comb, -1.4 dB at 8 kHz
and about -7 dB at 16 kHz against ymfm on redhawk's music. The Afega boards
sum the two channels (`ym51_sum`), so they take it, as a real board would if
upstream's measurement holds. Kept as upstream has it (decision 2026-10-28).

**On the board** (175 s of attract against MAME's full mix, v2026-10-07 ->
this build): Stagger I band corr. 0.978 -> 0.973, Guardian Storm 0.962 ->
0.966, RMS unchanged (70.1 / 70.0 against MAME's 76.5 / 76.1). Above 8 kHz
the core was already louder than MAME (by 2.4-10.7 dB); the bump brings
it 0.3-2.5 dB nearer.

**Closed 2026-12-03 (see NMK-46):** the Afega mix was 4-6 dB under MAME
from 100 Hz to 2.5 kHz (RMS 70 against 76.5). Per source it was the OKI:
fitting these recordings to MAME's isolated YM2151 and OKI renders gave
YM -2.4..-2.8 dB and OKI -12.1..-12.4 dB, flat from 80 Hz to 12 kHz -- the
OKI gain took jt6295's four-voice 14-bit sum as full scale where MAME's is
one 12-bit voice (NMK-44's mistake). Fixed in `gunnail_core.sv`.

### NMK-46 — External review, 2026-12-02: savestates, OKI clocks, retime, rotation, MRA data (closed, measured)

An outside review of the v2026-11-14 tree. Every item was checked against the
code, MAME or the firmware source before anything changed; all were real.

**Savestates (`rtl/savestate/savestate.sv`, all four rbfs).**
- A save rewrote the slot under a header that still said "loadable", so a
  reset part-way through left a mixture that loaded as success. The engine
  now writes `{size 0, counter}` before the first image word (same counter:
  the firmware persists only a counter change) and the full header last.
- A DDR request abandoned by a timeout (or a reset) was answered later, and
  that answer could be taken as the next request's: an empty slot then
  loaded with the previous slot's header. Requests now stay pending (`pend`)
  until their acknowledge is consumed; nothing new starts before that.
- A load that times out after writing part of the image now resets the core
  (`reset_req`) instead of resuming a half-restored machine; a replay
  timeout reports failure.
- A slow exit from the park monitors after the release (`S_RELWAIT`) is NOT
  treated that way. The first build of this round did (failure + reset), and
  the board answered: Stagger I reset itself after 2 of 20 saves in a
  scripted 20-cycle save/load loop (HDMI recording: "Saving the state", the
  game back on its boot Notice screen, "Savestate failed"), both times at a
  scene change, while all 20 loads were fine. The image and its header are
  complete before that step; the reset threw a good save's game away. In
  simulation (`gunnail_hs GAME=stagger1 TB_SS_REPEAT=2 TB_SS_FROM=30`, new)
  every release took 260-290 clocks for the 68000 and under 3,100 for the
  Z80, of the 2^22 allowed, so what holds a CPU past the timeout at a
  scene change on the board is still unexplained. The engine is back to
  dropping `ss_freeze` there (overlays off, CPUs back in the game), as it
  did from 2026-09-18 on, with the operation's own result; unit test case 8
  covers it.
- `ss_resume` was raised for one clock on the way into `S_RELEASE`, ahead of
  the VBlank wait (the MCU freezes act on it); it now rises only there.
- The result message used the slot selected when it arrived, not the one
  the operation used (`done_slot`).
- A save could start while the hiscore module held the RAM port. On
  Macross2/Raphero the CPU then ran (pause was masked by `ss_busy`) while its
  writes were turned off, acknowledged and lost. The engine now waits for
  the transfer (`hold`), and no hiscore transfer starts while a savestate
  claims the machine (`ss_claim` gates its OSD edge and stalls its timers).
- Unit test `sim/rtl/savestate_unit` (`make run`; `make run_old OLD=<file>`):
  the previous engine fails 10 of its checks, this one none. The
  `gunnail_hs`/`tdragon2_hw`/`raphero_hw` round trips still pass (below).

**OKI clocks (`gunnail_core.sv`, `tdragon2_core.sv`).** The fractional
accumulators compared a sum one bit too narrow; when it passed 1023 (4095)
it wrapped, dropped that tick and restarted the count: mustangb/mustangb2/
tdragonb/tdragonb3 ran their OKI at 0.652 MHz instead of 1.32, gunnailb and
tomagic at 1.420 instead of 3, powerinsa at 0.855 instead of 0.990. Widened;
the RTL expressions, run in Verilator, give 1.3200 / 3.0000 / 0.9900 MHz.

**Pause.** The OKIs' clock enables are gated by `pause` as well, so a sample
resumes where it stopped instead of finishing in the muted output.

**Video (`rtl/video_retime.sv`, `rtl/crt_chain.sv`).**
- The read side took `mode1` (and `tall240`) the moment it changed. The game
  id arrives during the load, so the Gunnail/Afega retimer left its 512-px
  line for the 384-px one part-way through a line; with `hcount_r` past 383 it
  counted on to 1023 without stepping the line, and every later frame read
  rows two out of place. The geometry is now taken at a frame boundary and
  the line wrap follows the clock count, so pixel, line and frame counters
  stay together. `sim/rtl/video_retime_test/tb_mode_switch.cpp` (numbered
  rows, switch swept over 32 points of a line, 224 and 240 lines): previous
  RTL 24/32 each, this one 32/32.
- VSync changed at the start of a line, between two HSync pulses, which put an
  extra edge into MiSTer's composite sync once a frame. `vs_al_r` moves the
  edges onto the HSync rise (as `sys/arcade_video.v` does) and is the CRT
  Adjust OFF path's VSync; the ON path keeps `vs_r`, which crt_vsize counts
  lines from. Same test: every csync pulse 6144 clk_r apart.
- With a vertical game rotated on HDMI, the rotation framebuffer forced the
  scandoubler off even with `forced_scandoubler=1` (NMK-28's workaround).
  `screen_rotate` now takes the native stream, so the forced scandoubler
  stays on for the VGA output.

**sys/.** Template_MiSTer afd7808 (analog audio from registers) and d6324f2
(screen_rotate triple buffering) applied on the 3ea1134 pin; see deps.lock.

**MRA data.** Comad (airattck/airattcka/ssmissin) Difficulty and Coinage,
Twin Action Difficulty and Lives, Dolmen/Goindol/Puzzle World Difficulty and
coin value 0 ("No Credits", not Free Play) now follow MAME's value order.
Free Credit: Puzzle World's table at 0x7CE (800k/500k/1000k/1500k for the
inverted field) matches MAME, so its labels were swapped; Dolmen and Goindol
never read SW1:1-2, so those are Unknown switches there. 52 horizontal MRAs
gained `<rotation>horizontal</rotation>`. Buttons the core never routes to the
game are `-` (the firmware skips them and leaves them out of the default
list): Button 4 on the nine non-Power-Instinct Macross2 sets, Button 3 on
manybloc and tharrierb; Comad sets Fire/Bomb, Black Heart Energy Fire/Flame
Breath, Thunder Dragon 2 family Shot/Bomb. `<mameversion>` is 0271 for
tharrierb (its MCU was NO_DUMP in 0.270), 0281 hachamfb2, 0288 redhawkc, 0289
puzlwrld. Arcadia (MAME's parent) is the primary .mra with both Rapid Hero
sets under `_alternatives/_Arcadia/`. Black Heart's files are now
`Black Heart [MD].mra` / `Black Heart (Japan) [MD].mra`: Coin-Op
Collection ships its blkheart core under the old two paths (the only
collision with Coin-Op or jtbin). Since 2026-12-03 every name the project
installs carries `MD` (MiSTer-devel, which is adopting it): all 100 `.mra`
files are `<game> [MD].mra`, the bitstreams `Arcade-NMK16_<family>MD_<date>.rbf`
(`<rbf>NMK16_<family>MD</rbf>`), the OSD names `NMK16_<family> [MD]`.
`<name>` is unchanged. MiSTer keys saved DIPs and NVRAM on the `.mra` file
name, so `tools/md_rename_userdata.sh` carries them over. S.S. Mission's Coin B selector (SW2:6-4,
eight prices) is gone too (2026-12-03, a follow-up from the same reviewer):
MAME keeps that field under `#if 0` ("initialised but not read back") and
lists the three switches as Unused, as on Air Attack; in MAME, 000 and 111
there give pixel-identical screens after a coin in each slot. The two
boards now share one DIP list in the generator. The flip/mirror DIPs are gone from the
seven horizontal Afega conversions, whose video (MAME's and ours) ignores
them; OSD Flip screen still turns those 180 degrees. Three .qip lists no
longer name the pre-rename top-level files and SDCs.

**The three items the review left for a board (2026-12-03, done from MAME
and the existing recordings; not yet measured on the original PCBs):**
- *Power Instinct bootlegs* (powerinsa/b/c): MAME's 456 x 262 raster from a
  verified 14.31818 MHz crystal, 59.92 Hz. The core keeps its 64 us line and
  runs 262 lines (59.64 Hz, -0.5%) instead of the parent's 278 (56.2 Hz);
  vblank still starts at line 240 (IRQ4 + sprite copy). `sim/rtl/fc_mg`
  powerinsa vs MAME's frames: 488/492 frames occur exactly in MAME, scenes
  within 0-2 frames over 490 (56.2 Hz: ~30).
- *Vertical Guardian Storm / Hong Hu Zhanji II* (grdnstrmv/k/j/g,
  redfoxwp2/2a, MAME's grdnstrmk config, `set_refresh_hz(57)`): 274 lines,
  57.03 Hz. All interrupt/DMA lines (16, 68, 196, 240, 242) are unchanged.
  gunnail_hs grdnstrmk vs MAME at 57 Hz: 818/827 frames occur in MAME, 753
  at one constant offset through 14.5 s.
- The line count (`vtotal`, 278/274/262) now runs through `video_timing_v`,
  `video_retime` (frame length, phase window, release point and VSync, which
  keeps a 27-line back porch and gives up front porch) and `crt_chain` /
  `crt_adjust` (negative V-Shift tap; deps.lock). `tb_mode_switch` 32/32 at
  all three lengths with exact frame periods and 6144-clk csync; the
  crt_chain suite 20/20, Off and On at all three lengths. Board: both run.
- *Afega mix* (NMK-45): YM2151 0.15 x (L+R), OKI x 11.25 (0.70) and x 16 for
  firehawk/spec2k (1.0). Board, Stagger I, 182 s against MAME's sources: YM
  -1.1 dB, OKI -2.6 dB (were -2.8 / -12.1), RMS 76.0 against 76.5.
- *The same OKI scale on two more boards*: gunnailb's OKI (0.80) beside
  gunnail's YM2203 path, now x 12 (was 12.8 dB low against the FM; sim vs
  MAME: FM -1.9, OKI -1.0 dB), and the Comad boards (ssmissin, airattck,
  twinactn, dolmen, puzlwrld; one OKI at 1.0), now x 16 (were 15.3 dB quiet;
  twinactn sim vs MAME +0.03 dB).
