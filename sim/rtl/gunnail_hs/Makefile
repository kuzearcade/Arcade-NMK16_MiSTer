# Hardware-mode (HW_ROMS=1) sims of the multi-game Gunnail core (2026-09-11):
# sim/rtl/gunnail_hw's harness with the game selected per build — real
# rtl/sdram.sv + sdram_model, loaded by the game's ioctl stream in the
# .mra layout (tools/gen_gunnail_mra.py --ioctl <set> lists the regions).
#   make GAME=bioship run          # obj_dir_bioship, roms/bioship_ioctl.bin
#   TB_DUMP_PPM=1 make GAME=strahl run
#   make GAME=ssmissin SWL=1 run   # NMK-29 loader order: V-PROM on index 1,
#                                  # <switches> on index 254 LAST (game_sel is
#                                  # 0 while the ROMs stream, as on the board)
GAME   ?= hachamf
CYCLES ?=

FX68K_DIR := ../../../rtl/third_party/fx68k
TLCS90_DIR := ../../../rtl/tlcs90
JT12_DIR := ../../../rtl/third_party/jt12
JT6295_DIR := ../../../rtl/third_party/jt6295
NMK_IRQ_DIR := ../../../rtl/nmk_irq
NMK112_DIR := ../../../rtl/nmk112
BJTWIN_DIR := ../../../rtl/bjtwin
MACROSS2_DIR := ../../../rtl/macross2
CORE_DIR := ../../../rtl/gunnail
NMK214_DIR := ../../../rtl/nmk214
M68705_DIR := ../../../rtl/m68705
JT680X_DIR := ../../../rtl/third_party/jt680x/hdl
RTL_DIR := ../../../rtl
MODEL_DIR := ../../models
# NMK-29: SWL=1 builds the top with SWITCHES_FROM_IOCTL=1; the tb then pushes
# the raw V-PROM on index 1 and the <switches> block on index 254 LAST.
SWL ?= 0
OBJ_DIR := obj_dir_$(GAME)$(if $(filter 1,$(SWL)),_swl,)
VPROM_ssmissin := ssm-pr1.114
VPROM_airattck := 82s147.uh6
VPROM_airattcka := 82s147.uh6
TOP := gunnail_hs_top
R := ../$(GAME)/roms/$(GAME)
ifneq ($(filter $(GAME),bjtwin cactus),)
R := ../bjtwin/roms/$(GAME)
endif

SEL_gunnail  := 0
SEL_macross  := 1
SEL_blkheart := 2
SEL_mustang  := 3
SEL_bioship  := 4
SEL_vandyke  := 5
SEL_acrobatm := 6
SEL_strahl   := 7
SEL_tdragon  := 8
SEL_hachamf  := 9
SEL_tdragon1 := 10
SEL_hachamfb := 13
SEL_bjtwin   := 14
SEL_bjtwinp  := 15
SEL_sabotenb := 17
SEL_nouryoku := 17
SEL_cactus   := 18
SEL_nouryokup := 19
SEL_tharrier := 20
SEL_vandykeb := 21
SEL_mustangb3 := 22
SEL_stagger1 := 23
SEL_redhawk  := 24
SEL_redhawki := 25
SEL_redhawkb := 29
SEL_grdnstrm := 30
SEL_grdnstrmk := 31
SEL_popspops := 37
SEL_mangchi  := 38
SEL_bubl2000 := 39
SEL_firehawk := 40
SEL_spec2k   := 41
SEL_mustangb := 44
SEL_mustangb2 := 44
SEL_acrobatmbl := 45
SEL_hachamfb2 := 46
SEL_tdragonb := 47
SEL_tdragonb3 := 48
SEL_strahljbl := 49
SEL_gunnailb := 50
SEL_tomagic  := 51
SEL_ssmissin := 52
SEL_twinactn := 56
SEL := $(SEL_$(GAME))

SOURCES := $(TOP).sv $(CORE_DIR)/gunnail_core.sv $(MACROSS2_DIR)/video_macross2.sv \
           $(TLCS90_DIR)/tlcs90.sv $(TLCS90_DIR)/nmk004_periph.sv $(TLCS90_DIR)/nmk004_core.sv $(TLCS90_DIR)/nmk_prot_core.sv $(NMK214_DIR)/nmk214.sv \
           $(NMK112_DIR)/nmk112.sv $(BJTWIN_DIR)/video_timing.sv $(BJTWIN_DIR)/nmk_irq_hacky.sv $(NMK_IRQ_DIR)/nmk_irq.sv \
           $(M68705_DIR)/m68705_core.sv $(JT680X_DIR)/jt6805.v $(JT680X_DIR)/jt6805_ctrl.v \
           $(JT680X_DIR)/jt6805_alu.v $(JT680X_DIR)/jt6805_regs.v \
           $(JT12_DIR)/hdl/jt03.v $(JT6295_DIR)/hdl/jt6295.v \
           $(RTL_DIR)/third_party/hiscore/hiscore.v $(RTL_DIR)/sdram.sv $(RTL_DIR)/sdram_req.sv $(RTL_DIR)/sdram_arb.sv \
           $(RTL_DIR)/third_party_gen/t80/T80s.v $(RTL_DIR)/third_party/jt51/hdl/jt51.v $(RTL_DIR)/seibu/seibu_sound.sv $(RTL_DIR)/third_party/jtopl/hdl/jtopl2.v $(RTL_DIR)/rom_cache1.sv $(RTL_DIR)/rom_cache_n.sv $(RTL_DIR)/rom_cache_n_byte.sv $(RTL_DIR)/rom_cache1_byte.sv $(RTL_DIR)/oki_rom_cache.sv $(RTL_DIR)/tile_prefetch_byte.sv $(MODEL_DIR)/sdram_model.sv \
           $(RTL_DIR)/savestate/savestate.sv $(RTL_DIR)/savestate/ss_m68k_park.sv $(RTL_DIR)/savestate/ss_z80_park.sv

.PHONY: all roms run clean

all: run

roms/$(GAME)_ioctl.bin:
	cd ../../.. && python3 tools/mk_ioctl_stream.py $$(python3 tools/gen_gunnail_mra.py --ioctl $(GAME)) --out sim/rtl/gunnail_mg_hw/roms/$(GAME)_ioctl.bin

roms/$(GAME)_vprom.bin:
	unzip -p ../../../mame_roms/$(GAME).zip $(VPROM_$(GAME)) > $@

roms: roms/$(GAME)_ioctl.bin

# ROM_FILE/OKI*_ROM_FILE only feed the golden audits of the HW-path caches.
$(OBJ_DIR)/V$(TOP): $(SOURCES) tb_gunnail_hs.cpp $(FX68K_DIR)/fx68k.sv roms/$(GAME)_ioctl.bin
	verilator --cc --exe --build -Wall -Wno-fatal -Wno-BLKANDNBLK -Wno-UNOPTFLAT -Wno-UNUSED -Wno-PINCONNECTEMPTY --top-module $(TOP) $(EXTRA_VFLAGS) \
		--Mdir $(OBJ_DIR) +define+SIMULATION +define+OKI_CACHE_DIAG \
		-GGAME_SEL=$(SEL) -GSWITCHES_FROM_IOCTL=$(SWL) -GVTIMING_FILE=\"../../../roms/gunnail_multi_vtiming.hex\" \
		-GROM_FILE=\"$(R)_maincpu.hex\" -GOKI1_ROM_FILE=\"$(R)_oki1.hex\" -GOKI2_ROM_FILE=\"$(R)_oki2.hex\" \
		-I$(M68705_DIR) -y $(FX68K_DIR) -y $(JT680X_DIR) -y $(JT12_DIR)/hdl -y $(JT12_DIR)/jt49/hdl -y $(JT6295_DIR)/hdl -y $(RTL_DIR)/third_party/jt51/hdl -y $(RTL_DIR)/third_party/jtopl/hdl \
		$(SOURCES) $(FX68K_DIR)/fx68k.sv $(FX68K_DIR)/fx68kAlu.sv $(FX68K_DIR)/uaddrPla.sv \
		tb_gunnail_hs.cpp \
		-o V$(TOP)
	cp $(FX68K_DIR)/microrom.mem $(FX68K_DIR)/nanorom.mem $(M68705_DIR)/6805.uc .

SWITCHES ?= FF,FF,$(shell printf %02X $(SEL))
ifeq ($(SWL),1)
RUN_ENV := TB_VPROM=roms/$(GAME)_vprom.bin TB_SWITCHES=$(SWITCHES)
RUN_DEPS := roms/$(GAME)_vprom.bin
endif
run: $(OBJ_DIR)/V$(TOP) $(RUN_DEPS)
	$(RUN_ENV) TB_PREFIX=$(GAME) ./$(OBJ_DIR)/V$(TOP) $(CYCLES)

clean:
	rm -rf obj_dir_* roms/*_ioctl.bin *_hw_68k.trace *_hw_frame_*.ppm microrom.mem nanorom.mem
