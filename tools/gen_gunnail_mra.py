#!/usr/bin/env python3
"""Generate every "NMK16_Gunnail" rbf .mra file: GunNail (gunnail, gunnailp) and,
since 2026-09-11, the nine lowres NMK004 boards the same rbf runs as
runtime game modes (rtl/gunnail/gunnail_core.sv's game table), with
their straightforward clones. Everything below is transcribed from
mame/src/mame/nmk/nmk16.cpp: GAME() lines, ROM_START blocks and
INPUT_PORTS_START DIP tables. Run from the repo root:
    python3 tools/gen_gunnail_mra.py
then (after gen_hiscore_mra.py and gen_cheats_mra.py) add the early game
id ahead of the ROM (NMK-41) and refresh the git-ignored autofire mirror:
    python3 tools/gen_gameid_mra.py
    python3 tools/gen_autofire_mra.py

Conventions (see docs/hw-bringup.md):
  - The <switches> block is DSW1, DSW2, then the GAME ID byte (game_sel):
    0 gunnail, 1 macross, 2 blkheart, 3 mustang, 4 bioship, 5 vandyke,
    6 acrobatm, 7 strahl, 8 tdragon, 9 hachamf, 10 tdragon1, 11 hachamfp,
    12 mustangs, 13 hachamfb, 14 bjtwin, 15 bjtwinp, 16 bjtwinpa,
    17 sabotenb/nouryoku, 18 cactus, 19 nouryokup, 20 tharrier, 21 vandykeb,
    22 mustangb3, 23-43 the Afega boards (see below), 44 mustangb/mustangb2,
    45 acrobatmbl, 46 hachamfb2, 47 tdragonb, 48 tdragonb3, 49 strahljbl,
    50 gunnailb, 51 tomagic (Family E, 2026-09-14).
    ids are listed in bit-value order (value 0 first).
  - ROM part order = the core's per-game SDRAM layout (BASE_BYTE_* in
    gunnail_core.sv): maincpu, NMK004 program, NMK004 boot ROM
    (nmk004.zip), [protection MCU ROM], fgtile, bgtile, [bg2tile],
    [tilerom], sprites, oki1, oki2 — contiguous, each exactly its
    ROM_START file total.
  - A ROM_LOAD16_BYTE pair is an <interleave output="16"> with the
    ODD-offset chip on even stream addresses (map="01") and the even
    chip on odd (map="10"): the core rebuilds words by byte parity and
    reads sprite bytes with address bit 0 inverted, so this reproduces
    both the 68000's word order and the sprite/tilerom byte order
    (verified on hardware for GunNail's maincpu and Power Instinct's
    prototype sprites).
  - Every file carries the five-entry <buttons> list matching the rbf's
    CONF_STR "J1,Button 1,Button 2,Button 3,Start,Coin" (positional
    gamepad mapping — a shorter list shifts Start/Coin).
"""
import os
from xml.sax.saxutils import escape as _xml_escape


# --- XML well-formedness (2026-09-20) ---------------------------------------
# MiSTer's own .mra reader is lenient and accepts a bare & and a -- inside a
# comment, so every game here has always run correctly on hardware. The
# downloader database builder is not lenient: it reads each .mra with a strict
# XML parser to find out which core the game needs, and on a parse error it
# silently skips EVERY tag derived from the file's contents -- the per-core
# tag, the setname term, and the "alternatives" marker. Ten of these files were
# published to the kuzecores database with only their two path-derived tags,
# which is what sent them missing from per-core filtering.
#
# So everything interpolated into the XML goes through one of these two.

def x(value):
    """Element text or attribute value: & < > have to be entities."""
    return _xml_escape(str(value))


def xc(text):
    """XML comment body. The spec forbids -- anywhere inside a comment and
    forbids a comment ending in -. These are prose notes using the double
    hyphen as a dash, so it becomes the em dash this file already uses."""
    s = str(text).replace('--', '\u2014')
    return s + ' ' if s.endswith('-') else s

# --- nmk_irq V-PROM, streamed as its own <rom index="1"> (2026-09-15) ---
# Each set that uses the real nmk_irq scanline generator carries its own
# 256-byte V-timing PROM. It used to be baked into the bitstream by
# $readmemh, which put arcade PROM content in the shipped .rbf; it now
# arrives over ioctl on its own index, so no SDRAM region base moves.
# Sets absent from this table use the fixed-scanline substitute and need
# no region. ssmissin/airattck/airattcka's dump is half-populated -- the
# core compacts it on load, see gunnail_core.sv's vprom_halfpop.
VPROM = {'vandyke': ('ic100.bpr', '98ed1c97'), 'vandykejal': ('ic100.bpr', '98ed1c97'), 'vandykejal2': ('ic100.bpr', '98ed1c97'), 'tharrier': ('21.bpr', 'fcd5efea'), 'tharrieru': ('21.bpr', 'fcd5efea'), 'tharrierb': ('21.bpr', 'fcd5efea'), 'mustang': ('10.bpr', '633ab1c9'), 'mustangs': ('90058-10', 'de156d99'), 'acrobatm': ('11.ic80', '633ab1c9'), 'macrossbl': ('82s135.bin', '633ab1c9'), 'bioship': ('82s135.ic94', '98ed1c97'), 'sbsgomo': ('82s135.ic94', '98ed1c97'), 'blkheart': ('9.bpr', '98ed1c97'), 'blkheartj': ('9.bpr', '98ed1c97'), 'tdragon': ('91070.10', 'e6ead349'), 'tdragon1': ('91070.10', 'e6ead349'), 'ssmissin': ('ssm-pr1.114', 'ed0bd072'), 'airattck': ('82s147.uh6', 'ed0bd072'), 'airattcka': ('82s147.uh6', 'ed0bd072'), 'hachamf': ('82s135.ic50', '633ab1c9'), 'hachamfa': ('82s135.ic50', '633ab1c9'), 'hachamfb': ('82s135.ic50', '633ab1c9'), 'hachamfp': ('82s135.ic50', '633ab1c9'), 'macross': ('921a09', '633ab1c9'), 'gunnail': ('9_82s135.u72', '633ab1c9'), 'gunnailp': ('9_82s135.u72', '633ab1c9'), 'macross2': ('mcrs2bpr.10', 'e6ead349'), 'macross2k': ('mcrs2bpr.10', 'e6ead349'), 'macross2g': ('mcrs2bpr.10', 'e6ead349'), 'tdragon2': ('10.bpr', 'e6ead349'), 'tdragon3h': ('10.bpr', 'e6ead349'), 'tdragon2a': ('10.bpr', 'e6ead349'), 'bigbang': ('10.bpr', 'e6ead349'), 'bigbanga': ('10.bpr', 'e6ead349'), 'arcadian': ('prom2.u53', 'e6ead349'), 'raphero': ('prom2.u53', 'e6ead349'), 'rapheroa': ('prom2.u53', 'e6ead349'), 'sabotenb': ('8.ic37', '633ab1c9'), 'sabotenba': ('8.ic37', '633ab1c9'), 'bjtwin': ('8.ic37', '633ab1c9'), 'bjtwina': ('8.ic37', '633ab1c9'), 'bjtwinp': ('8.ic37', '633ab1c9'), 'bjtwinpa': ('8.ic37', '633ab1c9'), 'nouryoku': ('8.ic37', '633ab1c9'), 'nouryokup': ('8.ic37', '633ab1c9'), 'powerins': ('21.u71', '182cd81f'), 'powerinsj': ('21.u71', '182cd81f'), 'powerinspu': ('21.u71', '182cd81f'), 'powerinspj': ('21.u71', '182cd81f')}

def vprom_rom_block(setname, zips):
    e = VPROM.get(setname)
    if not e:
        return ""
    fn, crc = e
    return ('\n  <!-- nmk_irq:vtiming -->\n'
            '  <rom index="1" zip="%s" md5="none">\n'
            '    <part crc="%s" name="%s"/>\n'
            '  </rom>\n' % (zips, crc, fn))


RELEASES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "releases")

BUTTONS = ("Button 1,Button 2,Button 3,Start,Coin", "Y,B,A,Start,R")
# Per-set <buttons> overrides (2026-12-02). Same five positions as the
# core's CONF_STR (the gamepad default map is positional), so only the
# NAMES change -- except "-", which MiSTer's mapping wizard skips and which
# its default list does not count (Main_MiSTer joymapping.cpp), so the
# default list loses that position's entry. "-" marks a button the core
# never routes to the game (manybloc's and tharrierb's input ports read
# buttons 1-2 only). Action names: MAME's "Fire"/"Bomb" comments for the
# Comad sets; Black Heart's from the Coin-Op Collection's blkheart .mra.
BUTTONS_BY_SET = {
    "airattck":  ("Fire,Bomb,Button 3,Start,Coin", "Y,B,A,Start,R"),
    "airattcka": ("Fire,Bomb,Button 3,Start,Coin", "Y,B,A,Start,R"),
    "ssmissin":  ("Fire,Bomb,Button 3,Start,Coin", "Y,B,A,Start,R"),
    "blkheart":  ("Energy Fire,Flame Breath,Button 3,Start,Coin", "Y,B,A,Start,R"),
    "blkheartj": ("Energy Fire,Flame Breath,Button 3,Start,Coin", "Y,B,A,Start,R"),
    "manybloc":  ("Button 1,Button 2,-,Start,Coin", "Y,B,Start,R"),
    "tharrierb": ("Button 1,Button 2,-,Start,Coin", "Y,B,Start,R"),
}
# Coin-Op Collection installs its own blkheart core under the plain names;
# "[MD]" (MiSTer-devel) keeps ours from overwriting them (2026-12-03).
FILENAME_BY_SET = {"blkheart": "Black Heart [MD].mra", "blkheartj": "Black Heart (Japan) [MD].mra"}
# <mameversion> is the first MAME release whose romset this .mra loads
# (2026-12-02): tharrierb's MC68705R3 was NO_DUMP until 0.271, the other
# three sets were added in the release named.
MAMEVER_BY_SET = {"tharrierb": "0271", "hachamfb2": "0281", "redhawkc": "0288", "puzlwrld": "0289"}

# Shared coin tables (ids in bit-value order).
COIN16_B = "5C_3C,2C_1C,3C_2C,1C_4C,4C_1C,1C_6C,2C_5C,1C_2C,4C_3C,1C_7C,3C_1C,1C_3C,3C_4C,1C_5C,2C_3C,1C_1C"
COIN16_A = "Free_Play,2C_1C,3C_2C,1C_4C,4C_1C,1C_6C,2C_5C,1C_2C,4C_3C,1C_7C,3C_1C,1C_3C,3C_4C,1C_5C,2C_3C,1C_1C"
COIN8_FREE = "Free_Play,1C_4C,3C_1C,1C_2C,4C_1C,1C_3C,2C_1C,1C_1C"
COIN8_5C = "5C_1C,1C_4C,3C_1C,1C_2C,4C_1C,1C_3C,2C_1C,1C_1C"
ROTATION_TEXT = 'vertical (ccw)'
ROTATION_NOTE = """  <!-- ROT270 in nmk16.cpp. MiSTer matches this tag as TEXT, not as a
       number: mra_loader.cpp does strncasecmp(text, "vertical", 8), so the
       numeric form this file used to carry left is_vertical false and a
       tate cabinet never picked up MiSTer.ini's [arcade_vertical] section.
       The direction is explicit because MiSTer falls back to CW when none
       is given, and ROT270 turns counter-clockwise to stand upright (the
       core's own rotate_ccw=1 case). -->
"""
assert "--" not in ROTATION_NOTE.replace("<!--", "").replace("-->", ""), \
    "XML forbids '--' inside a comment"

COIN8_TD1 = "Free_Play,4C_1C,1C_3C,2C_1C,1C_4C,3C_1C,1C_2C,1C_1C"       # tdragon_prot (tdragon1)
COIN8_STRAHL = "5C_1C,4C_1C,3C_1C,2C_1C,1C_4C,1C_3C,1C_2C,1C_1C"

# Part helpers: ("name", "crc") for a plain file; ("pair", even, odd) for a
# ROM_LOAD16_BYTE pair (each (name, crc)), ("pair", even, odd, length) when
# only each file's first `length` bytes are loaded (ROM_IGNORE);
# ("slice", name, crc, offset, length) for a ROM_CONTINUE chunk; ("fill",
# nbytes) for a zero pad.
def pair(even, odd, length=None):
    return ("pair", even, odd) if length is None else ("pair", even, odd, length)

NMK004_BOOT = ("nmk004.bin", "8ae61a09")

# Per-parent hardware/DIP description. "regions" lists (comment, [parts]).
GUNNAIL = dict(
    id=0, year=1993, manufacturer="NMK / Tecmo", rot=True, switches="FD,FF",
    dips=[
        ('0', "Flip Screen", "On,Off"), ('1', "Language", "English,Japanese"),
        ('2,3', "Difficulty", "Hardest,Hard,Easy,Normal"),
        ('4', "Unused (SW1:4)", "On,Off"), ('5', "Unused (SW1:3)", "On,Off"),
        ('6', "Unused (SW1:2)", "On,Off"), ('7', "Unused (SW1:1)", "On,Off"),
        ('8', "Unused (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"),
        ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coin A", COIN8_FREE),
    ],
    regions=[
        ("maincpu, 0x080000", [pair(("3e.u131", "61d985b2"), ("3o.u133", "f114e89c"))]),
        ("NMK004 external program, 0x010000", [("92077_2.u101", "cd4e55f8")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("NMK-215 protection MCU ROM, 0x002000 (read into the MCU from SDRAM after reset)", [("nmk-215.bin", "d355a06f")]),
        ("fgtile, 0x020000", [("1.u21", "3d00a9f4")]),
        ("bgtile, 0x100000 (NMK214-scrambled, decoded per fetch)", [("92077-4.u19", "a9ea2804")]),
        ("sprites, 0x200000 (ROM_LOAD16_WORD_SWAP, NMK214-scrambled)", [("92077-7.u134", "d49169b3")]),
        ("oki1, 0x080000", [("92077-5.u56", "feb83c73")]),
        ("oki2, 0x080000", [("92077-6.u57", "6d133f0d")]),
    ],
)

MACROSS = dict(
    id=1, year=1992, manufacturer="Banpresto", rot=True, switches="F7,FF",
    dips=[
        ('0', "Service Mode", "On,Off"), ('1', "Demo Sounds", "Off,On"), ('2', "Flip Screen", "On,Off"),
        ('3', "Language", "English,Japanese"), ('4,5', "Difficulty", "Hardest,Easy,Hard,Normal"),
        ('6,7', "Lives", "1,2,4,3"),
        ('8,11', "Coin B", COIN16_B), ('12,15', "Coin A", COIN16_A),
    ],
    regions=[
        ("maincpu, 0x080000 (ROM_LOAD16_WORD_SWAP)", [("921a03", "33318d55")]),
        ("NMK004 external program, 0x010000", [("921a02", "77c082c7")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("NMK-215 protection MCU ROM, 0x002000 (byte-identical to gunnail's)", [("nmk-215.bin", "d355a06f")]),
        ("fgtile, 0x020000", [("921a01", "bbd8242d")]),
        ("bgtile, 0x200000 (NMK214-scrambled, decoded per fetch)", [("921a04", "4002e4bb")]),
        ("sprites, 0x200000 (ROM_LOAD16_WORD_SWAP, NMK214-scrambled)", [("921a07", "7d2bf112")]),
        ("oki1, 0x080000", [("921a05", "d5a1eddd")]),
        ("oki2, 0x080000", [("921a06", "89461d0f")]),
    ],
)

BLKHEART = dict(
    id=2, year=1991, manufacturer="UPL", rot=False, switches="FF,FF",
    dips=[
        ('0', "Flip Screen", "On,Off"), ('1', "Service Mode", "On,Off"),
        ('2,3', "Difficulty", "Hardest,Hard,Normal,Easy"),
        ('4', "Unknown (SW1:4)", "On,Off"), ('5', "Unknown (SW1:3)", "On,Off"),
        ('6,7', "Lives", "5,2,4,3"),
        ('8', "Unknown (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"),
        ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coin A", COIN8_FREE),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("blkhrt.7", "5bd248c0"), ("blkhrt.6", "6449e50d"))]),
        ("NMK004 external program, 0x010000", [("4.bin", "7cefa295")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x020000", [("3.bin", "a1ab3a16")]),
        ("bgtile, 0x100000", [("90068-5.bin", "a1ab4f24")]),
        ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP)", [("90068-8.bin", "9d3204b2")]),
        ("oki1, 0x080000", [("90068-2.bin", "3a583184")]),
        ("oki2, 0x080000", [("90068-1.bin", "e7af69d2")]),
    ],
)

MUSTANG = dict(
    id=3, year=1990, manufacturer="UPL", rot=False, switches="FF,FF",
    # One 16-bit DSW port: SW2 in the low byte (switch byte 0), SW1 in the high byte (byte 1).
    dips=[
        ('0', "Unknown (SW2:8)", "On,Off"), ('1', "Demo Sounds", "Off,On"),
        ('2,4', "Coin B", COIN8_FREE), ('5,7', "Coin A", COIN8_FREE),
        ('8', "Flip Screen", "On,Off"), ('9', "Unknown (SW1:7)", "On,Off"),
        ('10,11', "Difficulty", "Hardest,Easy,Hard,Normal"),
        ('12', "Unknown (SW1:4)", "On,Off"), ('13', "Unknown (SW1:3)", "On,Off"),
        ('14,15', "Lives", "5,2,4,3"),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("2.bin", "bd9f7c89"), ("3.bin", "0eec36a5"))]),
        ("NMK004 external program, 0x010000", [("90058-7", "920a93c8")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x020000", [("90058-1", "81ccfcad")]),
        ("bgtile, 0x080000", [("90058-4", "a07a2002")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("90058-8", "560bff04"), ("90058-9", "b9d72a03"))]),
        ("oki1, 0x080000", [("90058-5", "c60c883e")]),
        ("oki2, 0x080000", [("90058-6", "233c1776")]),
    ],
)

BIOSHIP = dict(
    id=4, year=1990, manufacturer="UPL (American Sammy license)", rot=False, switches="FF,FF",
    dips=[
        ('0', "Flip Screen", "On,Off"), ('1,2', "Difficulty", "Easy,Hard,Hardest,Normal"),
        ('3', "Service Mode", "On,Off"), ('4', "Unknown (SW1:4)", "On,Off"),
        ('5', "Demo Sounds", "Off,On"), ('6,7', "Lives", "2,5,4,3"),
        ('8', "Unknown (SW2:8)", "On,Off"), ('9', "Unknown (SW2:7)", "On,Off"),
        ('10,12', "Coin B", COIN8_5C), ('13,15', "Coin A", COIN8_5C),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("2.ic14", "acf56afb"), ("1.ic15", "820ef303"))]),
        ("NMK004 external program, 0x010000", [("6.ic120", "5f39a980")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x010000", [("7", "2f3f5a10")]),
        ("bgtile, 0x080000 (the VRAM layer, gfx1)", [("sbs-g_01.ic9", "21302e78")]),
        ("bg2tile, 0x080000 (the ROM tilemap's tiles, gfx3)", [("sbs-g_02.ic4", "f31eb668")]),
        ("tilerom, 0x020000 (ROM tilemap indices, ROM_LOAD16_BYTE pair)", [pair(("8.ic27", "75a46fea"), ("9.ic26", "d91448ee"))]),
        ("sprites, 0x080000", [("sbs-g_03.ic194", "60e00d7b")]),
        ("oki1, 0x080000", [("sbs-g_04.ic139", "7c74cc4e")]),
        ("oki2, 0x080000", [("sbs-g_05.ic160", "f0a782e3")]),
    ],
)

VANDYKE = dict(
    id=5, year=1990, manufacturer="UPL", rot=True, switches="FF,FF",
    dips=[
        ('0', "Lives", "2,3"), ('1', "Unused (SW1:7)", "On,Off"), ('2', "Unused (SW1:6)", "On,Off"),
        ('3', "Service Mode", "On,Off"), ('4', "Unused (SW1:4)", "On,Off"),
        ('5', "Demo Sounds", "Off,On"), ('6,7', "Difficulty", "Easy,Hard,Hardest,Normal"),
        ('8', "Flip Screen", "On,Off"), ('9', "Unknown (SW2:7)", "On,Off"),
        ('10,12', "Coin B", COIN8_5C), ('13,15', "Coin A", COIN8_5C),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("vdk-1.16", "c1d01c59"), ("vdk-2.15", "9d741cc2"))]),
        ("NMK004 external program, 0x010000", [("vdk-4.127", "eba544f0")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x010000", [("vdk-3.222", "5a547c1b")]),
        ("bgtile, 0x080000", [("vdk-01.13", "195a24be")]),
        ("sprites, 0x200000 (two ROM_LOAD16_BYTE pairs)", [pair(("vdk-07.202", "42d41f06"), ("vdk-06.203", "d54722a8")),
                                                            pair(("vdk-04.2-1", "0a730547"), ("vdk-05.3-1", "ba456d27"))]),
        ("oki1, 0x080000", [("vdk-02.126", "b2103274")]),
        ("oki2, 0x080000", [("vdk-03.165", "631776d3")]),
    ],
)

ACROBATM = dict(
    id=6, year=1991, manufacturer="UPL (Taito license)", rot=True, switches="FE,F7",
    dips=[
        ('0', "Demo Sounds", "On,Off"), ('1', "Flip Screen", "On,Off"),
        ('2,4', "Coin B", COIN8_5C), ('5,7', "Coin A", COIN8_5C),
        ('8', "Service Mode", "On,Off"),
        ('9,10', "Bonus Life", "None,50k and 100k,100k and 200k,100k and 100k"),
        ('11', "Language", "English,Japanese"), ('12,13', "Difficulty", "Hardest,Easy,Hard,Normal"),
        ('14,15', "Lives", "5,2,4,3"),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("2.ic100", "3fe487f4"), ("1.ic101", "17175753"))]),
        ("NMK004 external program, 0x010000", [("4.ic74", "176905fb")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x010000", [("3.ic79", "d86c186e")]),
        ("bgtile, 0x100000", [("am-03.ic8", "7c12afed")]),
        ("sprites, 0x180000 (2 files)", [("am-01.ic42", "5672bdaa"), ("am-02.ic29", "b4c0ace3")]),
        ("oki1, 0x080000", [("am-05.ic54", "3b8c2b0e")]),
        ("oki2, 0x080000", [("am-04.ic53", "c1517cd4")]),
    ],
)

def strahl_oki(name, crc):
    # ROM_START(strahl): the 0x80000 chip's four 0x20000 quarters land at
    # region 0x00000, 0x60000, 0x40000, 0x20000 ("this is a mess"); the
    # 0xA0000 region's last 0x20000 is unfilled (bank 3, silence).
    return [("slice", name, crc, 0x00000, 0x20000), ("slice", name, crc, 0x60000, 0x20000),
            ("slice", name, crc, 0x40000, 0x20000), ("slice", name, crc, 0x20000, 0x20000),
            ("fill", 0x20000)]

STRAHL = dict(
    id=7, year=1992, manufacturer="UPL", rot=False, switches="7F,FF",
    dips=[
        ('0,2', "Coin A", COIN8_STRAHL), ('3,5', "Coin B", COIN8_STRAHL),
        ('6', "Flip Screen", "On,Off"), ('7', "Demo Sounds", "On,Off"),
        ('8,9', "Lives", "5,4,2,3"), ('10,11', "Difficulty", "Hardest,Hard,Easy,Normal"),
        ('12', "Unused (SW2:5)", "On,Off"),
        ('13,14', "Bonus Life", "None,300k and every 300k,100k and every 200k,200k and every 200k"),
        ('15', "Service Mode", "On,Off"),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("strahl-02.ic82", "e6709a0d"), ("strahl-01.ic83", "bfd021cf"))]),
        ("NMK004 external program, 0x010000", [("strahl-4.66", "60a799c4")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x010000", [("strahl-3.73", "2273b33e")]),
        ("bgtile, 0x040000 (bgvideoram0's tiles, gfx1)", [("str7b2r0.275", "5769e3e1")]),
        ("bg2tile, 0x080000 (bgvideoram1's tiles, gfx3)", [("str6b1w1.776", "bb1bb155")]),
        ("sprites, 0x180000 (3 files)", [("strl3-01.32", "d8337f15"), ("strl4-02.57", "2a38552b"), ("strl5-03.58", "a0e7d210")]),
        ("oki1, 0x0A0000 (the chip's quarters in ROM_CONTINUE order 0,3,2,1, then 0x20000 unfilled)", strahl_oki("str8pmw1.540", "01d6bb6a")),
        ("oki2, 0x0A0000 (same arrangement)", strahl_oki("str9pew1.639", "6bb3eb9f")),
    ],
)

TDRAGON_DIPS = [
    ('0', "Flip Screen", "On,Off"), ('1', "Unused (SW1:7)", "On,Off"),
    ('2,3', "Difficulty", "Hardest,Easy,Hard,Normal"),
    ('4', "Unused (SW1:4)", "On,Off"), ('5', "Unused (SW1:3)", "On,Off"),
    ('6,7', "Lives", "1,2,4,3"),
    ('8', "Unused (SW2:8)", "Off,On"), ('9', "Demo Sounds", "Off,On"),
    ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coin A", COIN8_FREE),
]
TDRAGON = dict(
    id=8, year=1991, manufacturer="NMK (Tecmo license)", rot=True, switches="FF,FF",
    dips=TDRAGON_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("91070_68k.8", "121c3ae7"), ("91070_68k.7", "6e154d8e"))]),
        ("NMK004 external program, 0x010000", [("91070.1", "bf493d74")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x020000", [("91070.6", "fe365920")]),
        ("bgtile, 0x100000", [("91070.5", "d0bde826")]),
        ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP)", [("91070.4", "3eedc2fe")]),
        ("oki1, 0x080000", [("91070.3", "ae6875a8")]),
        ("oki2, 0x080000", [("91070.2", "ecfea43e")]),
    ],
)
TDRAGON1 = dict(
    id=10, year=1991, manufacturer="NMK (Tecmo license)", rot=True, switches="FF,FF",
    dips=[d if d[1] not in ("Coin A", "Coin B") else (d[0], d[1], COIN8_TD1) for d in TDRAGON_DIPS],
    regions=[
        ("maincpu, 0x040000", [pair(("thund.8", "edd02831"), ("thund.7", "52192fe5"))]),
        ("NMK004 external program, 0x010000", [("91070.1", "bf493d74")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("NMK-110 protection MCU ROM, 0x004000 (read into the MCU from SDRAM after reset)", [("nmk-110-tdragon.bin", "cf66a660")]),
        ("fgtile, 0x020000", [("91070.6", "fe365920")]),
        ("bgtile, 0x100000", [("91070.5", "d0bde826")]),
        ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP)", [("91070.4", "3eedc2fe")]),
        ("oki1, 0x080000", [("91070.3", "ae6875a8")]),
        ("oki2, 0x080000", [("91070.2", "ecfea43e")]),
    ],
)

HACHAMF_DIPS = [
    ('0', "Flip Screen", "On,Off"), ('1', "Language", "English,Japanese"),
    ('2,3', "Difficulty", "Hardest,Easy,Hard,Normal"),
    ('4', "Unknown (SW1:4)", "On,Off"), ('5', "Unknown (SW1:3)", "On,Off"),
    ('6,7', "Lives", "1,2,4,3"),
    ('8', "Unused (SW2:8)", "Off,On"), ('9', "Demo Sounds", "Off,On"),
    ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coin A", COIN8_FREE),
]
HACHAMF = dict(
    id=9, year=1991, manufacturer="NMK", rot=False, switches="FD,FF",
    dips=HACHAMF_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("7.93", "9d847c31"), ("6.94", "de6408a0"))]),
        ("NMK004 external program, 0x010000", [("1.70", "9e6f48fc")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("NMK-113 protection MCU ROM, 0x004000 (read into the MCU from SDRAM after reset)", [("nmk-113.bin", "f3072715")]),
        ("fgtile, 0x020000", [("5.95", "29fb04a2")]),
        ("bgtile, 0x100000", [("91076-4.101", "df9653a4")]),
        ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP)", [("91076-8.57", "7fd0f556")]),
        ("oki1, 0x080000", [("91076-2.46", "3f1e67f2")]),
        ("oki2, 0x080000", [("91076-3.45", "b25ed93b")]),
    ],
)
HACHAMFP = dict(
    id=11, year=1991, manufacturer="NMK", rot=False, switches="FF,FF",
    dips=[d if d[0] != '1' else ('1', "Unused (SW1:7)", "English,Japanese") for d in HACHAMF_DIPS],
    regions=[
        ("maincpu, 0x040000", [pair(("kf-68-pe-b.ic7", "b98a525e"), ("kf-68-po-b.ic6", "b62ad179"))]),
        ("NMK004 external program, 0x010000", [("kf-snd.ic4", "f7cace47")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x020000", [("kf-vram.ic3", "a2c1e25d")]),
        ("bgtile, 0x100000 (2 files)", [("kf-scl0.ic5", "8604adff"), ("kf-scl1.ic12", "05a624e3")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("kf-obj0.ic8", "a471bbd8"), ("kf-obj1.ic11", "81594aad"))]),
        ("oki1, 0x080000", [("kf-a0.ic2", "e068d2cf")]),
        ("oki2, 0x080000", [("kf-a1.ic1", "d945aabb")]),
    ],
)

MUSTANGS = dict(MUSTANG, id=12, manufacturer="UPL (Seoul Trading license)")

HACHAMFB = dict(HACHAMFP, id=13, switches="FD,FF", dips=HACHAMF_DIPS, manufacturer="bootleg",
    regions=[
        ("maincpu, 0x040000", [pair(("8.bin", "14845b65"), ("7.bin", "069ca579"))]),
        ("NMK004 external program, 0x010000", [("1.70", "9e6f48fc")]),
        ("NMK004 internal boot ROM, 0x002000 (nmk004.zip)", [NMK004_BOOT]),
        ("fgtile, 0x020000", [("5.95", "29fb04a2")]),
        ("bgtile, 0x100000", [("91076-4.101", "df9653a4")]),
        ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP)", [("91076-8.57", "7fd0f556")]),
        ("oki1, 0x080000", [("91076-2.46", "3f1e67f2")]),
        ("oki2, 0x080000", [("91076-3.45", "b25ed93b")]),
    ])

# Bombjack Twin family: no sound CPU (68000-driven OKIs with NMK112), one
# 8x8 tile layer with two ROMs (fgtile then bgtile, contiguous), NMK-215
# on the protected sets. Coin tables are the 8-entry Free_Play ones.
BJTWIN_DIPS = [
    ('0', "Flip Screen", "On,Off"),
    ('1,3', "Starting level", "China,Hong_Kong,Thailand,Korea,Germany,England,Nevada,Japan"),
    ('4,5', "Difficulty", "Hardest,Hard,Easy,Normal"), ('6,7', "Lives", "1,2,4,3"),
    ('8', "Unknown (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"),
    ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coin A", COIN8_FREE),
]
BJTWIN = dict(
    id=14, year=1993, manufacturer="NMK", rot=True, switches="FF,FF", dips=BJTWIN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("93087-1.bin", "93c84e2d"), ("93087-2.bin", "30ff678a"))]),
        ("NMK-215 protection MCU ROM, 0x002000 (read into the MCU from SDRAM after reset)", [("nmk-215.bin", "d355a06f")]),
        ("fgtile, 0x010000 (8x8, the tile layer's bank-0 ROM)", [("93087-3.bin", "aa13df7c")]),
        ("bgtile, 0x100000 (8x8, bank 1, NMK214-scrambled)", [("93087-4.bin", "8a4f26d0")]),
        ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP, NMK214-scrambled)", [("93087-5.bin", "bb06245d")]),
        ("oki1, 0x100000 (NMK112-banked)", [("93087-6.bin", "372d46dd")]),
        ("oki2, 0x100000 (NMK112-banked)", [("93087-7.bin", "8da67808")]),
    ])
BJTWINP = dict(
    id=15, year=1993, manufacturer="NMK", rot=True, switches="FF,FF", dips=BJTWIN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("ic76", "c2847f0d"), ("ic75", "dd8fdfce"))]),
        ("fgtile, 0x010000", [("ic35", "45d67683")]),
        ("bgtile, 0x180000 (3 files, plain)", [("u1.ic32", "b4960ba0"), ("u2.ic32", "99ee571d"), ("u3.ic32", "25720ffb")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair, plain)", [pair(("u4.ic100", "6501b1fb"), ("u5.ic100", "8394e2ba"))]),
        ("oki1, 0x100000 (2 files)", [("bottom.ic30", "b5ef197f"), ("top.ic30", "ab50531d")]),
        ("oki2, 0x100000 (2 files)", [("top.ic27", "adb2f256"), ("bottom.ic27", "6ebeb9e4")]),
    ])
BJTWINPA = dict(
    id=16, year=1993, manufacturer="NMK", rot=True, switches="FF,FF", dips=BJTWIN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("ic76.bin", "81106d1e"), ("ic75.bin", "7c99b97f"))]),
        ("NMK-215 protection MCU ROM, 0x002000 (read into the MCU from SDRAM after reset)", [("nmk-215.bin", "d355a06f")]),
        ("fgtile, 0x010000", [("ic35.bin", "aa13df7c")]),
        ("bgtile, 0x180000 (3 files, NMK214-scrambled)", [("ic32_1.bin", "e2d2b331"), ("ic32_2.bin", "28a3a845"), ("ic32_3.bin", "ecce80c9")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair, NMK214-scrambled)", [pair(("ic100_1.bin", "2ea7e460"), ("ic100_2.bin", "ec85e1b7"))]),
        ("oki1, 0x100000 (2 files)", [("bottom.ic30", "b5ef197f"), ("top.ic30", "ab50531d")]),
        ("oki2, 0x100000 (2 files)", [("top.ic27", "adb2f256"), ("bottom.ic27", "6ebeb9e4")]),
    ])
SABOTENB_DIPS = [
    ('0', "Flip Screen", "On,Off"), ('1', "Language", "English,Japanese"),
    ('2,3', "Difficulty", "Hardest,Hard,Easy,Normal"), ('4', "Unused (SW1:4)", "On,Off"), ('5', "Unused (SW1:3)", "On,Off"),
    ('6,7', "Lives", "1,2,4,3"),
    ('8', "Unused (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"),
    ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coin A", COIN8_FREE),
]
SABOTENB = dict(
    id=17, year=1992, manufacturer="NMK / Tecmo", rot=False, switches="FF,FF", dips=SABOTENB_DIPS,
    regions=[
        ("maincpu, 0x080000", [pair(("ic76.sb1", "b2b0b2cf"), ("ic75.sb2", "367e87b7"))]),
        ("NMK-215 protection MCU ROM, 0x002000 (read into the MCU from SDRAM after reset)", [("nmk-215.bin", "d355a06f")]),
        ("fgtile, 0x010000 (8x8, bank 0)", [("ic35.sb3", "eb7bc99d")]),
        ("bgtile, 0x200000 (8x8, bank 1, NMK214-scrambled)", [("ic32.sb4", "24c62205")]),
        ("sprites, 0x200000 (ROM_LOAD16_WORD_SWAP, NMK214-scrambled)", [("ic100.sb5", "b20f166e")]),
        ("oki1, 0x100000 (NMK112-banked)", [("ic30.sb6", "288407af")]),
        ("oki2, 0x100000 (NMK112-banked)", [("ic27.sb7", "43e33a7e")]),
    ])
CACTUS = dict(
    id=18, year=1992, manufacturer="bootleg", rot=False, switches="FF,FF", dips=SABOTENB_DIPS,
    regions=[
        ("maincpu, 0x080000", [pair(("02.bin", "15b2ff2f"), ("01.bin", "5b8ba46a"))]),
        ("fgtile, 0x010000 (sabotenb's ic35.sb3 — cactus.zip has no separate copy)", [("ic35.sb3", "eb7bc99d")]),
        ("bgtile, 0x200000 (2 files; sabotenb's data, descrambled with the NMK-215's fixed configs)", [("s-05.bin", "fce962b9"), ("s-06.bin", "16768fbc")]),
        ("sprites, 0x200000 (ROM_LOAD16_BYTE pair)", [pair(("s-04.bin", "f823885e"), ("s-03.bin", "bc1781b8"))]),
        ("oki1, 0x100000 (sabotenb's ic30.sb6, same data as the driver's s-01.bin)", [("ic30.sb6", "288407af")]),
        ("oki2, 0x100000 (sabotenb's ic27.sb7)", [("ic27.sb7", "43e33a7e")]),
    ])
NOURYOKU_DIPS = [
    ('0,1', "Life Decrease Speed", "Very Fast,Fast,Slow,Normal"), ('2,3', "Difficulty", "Hardest,Hard,Easy,Normal"),
    ('4', "Free Play", "On,Off"), ('5,7', "Coinage", "2C_3C,4C_1C,1C_3C,2C_1C,1C_4C,3C_1C,1C_2C,1C_1C"),
    ('8', "Unused (SW2:8)", "On,Off"), ('9', "Unused (SW2:7)", "On,Off"), ('10', "Unused (SW2:6)", "On,Off"),
    ('11', "Unused (SW2:5)", "On,Off"), ('12', "Unused (SW2:4)", "On,Off"), ('13', "Flip Screen", "On,Off"),
    ('14', "Demo Sounds", "Off,On"), ('15', "Service Mode", "On,Off"),
]
NOURYOKU = dict(
    id=17, year=1995, manufacturer="Tecmo", rot=False, switches="FF,FF", dips=NOURYOKU_DIPS,
    regions=[
        ("maincpu, 0x080000", [pair(("ic76.1", "26075988"), ("ic75.2", "75ab82cd"))]),
        ("NMK-215 protection MCU ROM, 0x002000 (read into the MCU from SDRAM after reset)", [("nmk-215.bin", "d355a06f")]),
        ("fgtile, 0x010000 (8x8, bank 0)", [("ic35.3", "03d0c3b1")]),
        ("bgtile, 0x200000 (8x8, bank 1, NMK214-scrambled)", [("ic32.4", "88d454fd")]),
        ("sprites, 0x200000 (ROM_LOAD16_WORD_SWAP, NMK214-scrambled)", [("ic100.5", "24d3e24e")]),
        ("oki1, 0x100000 (NMK112-banked)", [("ic30.6", "feea34f4")]),
        ("oki2, 0x100000 (NMK112-banked)", [("ic27.7", "8a69fded")]),
    ])
NOURYOKUP = dict(
    id=19, year=1995, manufacturer="Tecmo", rot=False, switches="FF,FF", dips=NOURYOKU_DIPS,
    regions=[
        ("maincpu, 0x080000", [pair(("ic76.1", "26075988"), ("ic75.2", "75ab82cd"))]),
        ("fgtile, 0x010000", [("ic35.3", "03d0c3b1")]),
        ("bgtile, 0x200000 (4 files, plain)", [("bg0.u1.ic32", "1fec8e14"), ("bg1.u2.ic32", "7b8ea3f0"), ("bg2.u3.ic32", "6f4eb408"), ("bg3.u4.ic32", "dea8c120")]),
        ("sprites, 0x200000 (two ROM_LOAD16_BYTE pairs, plain)", [pair(("obj0even.u7.ic100", "7966ce07"), ("obj0odd.u6.ic100", "d4913a08")),
                                                                    pair(("obj1even.u9.ic100", "e01567e8"), ("obj1odd.u8.ic100", "4a383085"))]),
        ("oki1, 0x100000 (2 files)", [("soundpcm0.bottom.ic30", "34ded136"), ("soundpcm1.top.ic30", "a8d2abf7")]),
        ("oki2, 0x100000 (2 files)", [("soundpcm2.top.ic27", "29d0a15d"), ("soundpcm3.bottom.ic27", "c764e749")]),
    ])
THARRIER = dict(
    id=20, year=1989, manufacturer="UPL", rot=True, switches="FF,FF",
    # One 16-bit DSW port: SW2 in the low byte (switch byte 0), SW1 in the high byte (byte 1).
    # NMK-23: Coin A and Coin B are DELIBERATELY NOT LISTED here. tharrier's
    # MCU is undumped -- MAME fakes it with a 15-byte canned table, and its own
    # comment at that read path says DSW1 is "almost certainly" read through
    # the MCU too. The coinage logic is in silicon nobody has, so changing
    # these settings does nothing (MAME is pixel-identical between default and
    # Free Play across 41 sampled attract frames, so we match the reference).
    # Offering a setting that cannot work is worse than not offering it.
    # The bits stay at the switches="FF,FF" default = all ones = the last id in
    # COIN8_FREE = 1C_1C, which does work. tharrierb keeps both entries: it
    # runs a real, fully dumped MC68705R3 and honours Free Play.
    dips=[
        ('0', "Unknown (SW2:8)", "On,Off"), ('1', "Demo Sounds", "Off,On"),
        ('8', "Cabinet", "Cocktail,Upright"), ('9', "Unknown (SW1:7)", "On,Off"),
        ('10,11', "Difficulty", "Hardest,Easy,Hard,Normal"),
        ('12,13', "Bonus Life", "200k 500k & 1 2 3 5 Mil,None,200k and 1 Mil,200k"),
        ('14,15', "Lives", "5,2,4,3"),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("2.18b", "f3887a44"), ("3.21b", "65c247f6"))]),
        ("Z80 sound program, 0x010000", [("12.4l", "b959f837")]),
        ("fgtile, 0x010000", [("1.13b", "005c26c3")]),
        ("bgtile, 0x080000", [("89050-4.16f", "64d7d687")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("89050-13.16d", "24db3fa4"), ("89050-17.16e", "7f715421"))]),
        ("oki1, 0x080000", [("89050-8.4j", "11ee4c39")]),
        ("oki2, 0x080000", [("89050-10.14j", "893552ab")]),
    ])
VANDYKEB = dict(VANDYKE, id=21, manufacturer="bootleg",
    regions=[
        ("maincpu, 0x040000", [pair(("2.bin", "9c269702"), ("1.bin", "dd6303a1"))]),
        ("fgtile, 0x010000 (vandyke's vdk-3.222)", [("vdk-3.222", "5a547c1b")]),
        ("bgtile, 0x080000 (2 files)", [("4.bin", "4ba4138d"), ("5.bin", "9a1ac697")]),
        ("sprites, 0x180000 (four ROM_LOAD16_BYTE pairs)", [pair(("13.bin", "bb561871"), ("17.bin", "346e3b66")), pair(("12.bin", "cdef9b17"), ("16.bin", "beda678c")),
                                                            pair(("11.bin", "823185d9"), ("15.bin", "149f3247")), pair(("10.bin", "388b1abc"), ("14.bin", "32eeba37"))]),
        ("oki1, 0x080000 (4 files; never played — the board has no sound CPU)", [("9.bin", "56bf774f"), ("8.bin", "89851fcf"), ("7.bin", "d7bf0f6a"), ("6.bin", "a7fcf709")]),
    ])

# mustangb3 (Lettering bootleg, 2026-09-12): mustang's game with the
# Task Force Harrier-style Z80 + YM2203 sound board (tharrier_sound_map,
# the OKI bank writes unmapped: 0x20000 sample ROMs), 8 MHz 68000, fixed-
# scanline IRQs and a PC-keyed read at 0x080006 (gunnail_core.sv id 22).
# Its GFX ROMs are not dumped; MAME uses the parent's (BAD_DUMP), so the
# .mra takes them from mustang.zip.
MUSTANGB3 = dict(MUSTANG, id=22, manufacturer="bootleg (Lettering)",
    regions=[
        ("maincpu, 0x040000", [pair(("u2.bin", "1c6c0aaf"), ("u1.bin", "e954d6da"))]),
        ("Z80 sound program, 0x010000", [("u14.bin", "26041abd")]),
        ("fgtile, 0x020000 (mustang's, undumped on this board)", [("90058-1", "81ccfcad")]),
        ("bgtile, 0x080000 (mustang's)", [("90058-4", "a07a2002")]),
        ("sprites, 0x100000 (mustang's ROM_LOAD16_BYTE pair)", [pair(("90058-8", "560bff04"), ("90058-9", "b9d72a03"))]),
        ("oki1, 0x020000 (unbanked)", [("u13.bin", "90961f37")]),
        ("oki2, 0x020000 (unbanked)", [("u12.bin", "0a28eaca")]),
    ])

# ---------------------------------------------------------------------------
# Family E (2026-09-14): the "Raiden sound" bootlegs — the parent's map and
# video with the Seibu Sound System board (Z80 on seibu_sound_map, YM3812,
# one OKI), the 68000 writing its sound command word at +0x1E of the I/O
# block — plus gunnailb and tomagic (a macross2-style banked Z80 with the
# FM chip on I/O ports 2/3, the OKI on the 68000 bus). The Seibu Z80 file
# is 0x10000 bytes: the core maps 0000-1FFF to its start, the 8000-FFFF
# bank window to its second half (bank 0) or first half (bank 1, MAME's
# ROM_COPY). tdragonb's program-word and GFX-byte bitswaps, tomagic's
# bit-reversed sprite bytes and acrobatmbl's PIC patch are applied by the
# core per fetch; the files stream raw. Split clone zips omit the files
# identical to the parent's — resolve_name() substitutes the parent's
# names (mustangb's GFX, strahljbl's tiles, tdragonb3's GFX, ...).
SEIBU_Z80 = "Z80 sound program, 0x010000 (seibu_sound_map: 0000-1FFF = the file's start, the 8000-FFFF window = its second half (bank 0) or first half (bank 1))"
M2_Z80 = "Z80 sound program, 0x020000 (0000-7FFF fixed, 8000-BFFF = one of eight 0x4000 banks)"
MUSTANGB = dict(MUSTANG, id=44, manufacturer="bootleg", regions=[
    ("maincpu, 0x040000", [pair(("mustang.14", "13c6363b"), ("mustang.13", "d8ccce31"))]),
    (SEIBU_Z80, [("mustang.16", "99ee7505")]),
    ("fgtile, 0x020000 (mustang's)", [("90058-1", "81ccfcad")]),
    ("bgtile, 0x080000 (mustang's)", [("90058-4", "a07a2002")]),
    ("sprites, 0x100000 (mustang's ROM_LOAD16_BYTE pair)", [pair(("90058-8", "560bff04"), ("90058-9", "b9d72a03"))]),
    ("oki1, 0x010000 (1.32 MHz, unbanked)", [("mustang.17", "f6f6c4bf")])])
MUSTANGB2 = dict(MUSTANGB, manufacturer="bootleg (TAB Austria)", regions=[
    ("maincpu, 0x040000", [pair(("05.bin", "13c6363b"), ("04.bin", "0d06f723"))]),
    (SEIBU_Z80, [("01.bin", "90820499")]),
    ("fgtile, 0x020000 (mustang's 90058-1 data)", [("06.bin", "81ccfcad")]),
    ("bgtile, 0x080000 (4 files)", [("07.bin", "5f8fdfb1"), ("10.bin", "39757d6a"), ("08.bin", "b3dd5243"), ("09.bin", "c6c9752f")]),
    ("sprites, 0x100000 (four ROM_LOAD16_BYTE pairs)", [pair(("18.bin", "d13f0722"), ("13.bin", "54773f95")), pair(("17.bin", "87c1fb43"), ("14.bin", "932d3e33")),
                                                        pair(("16.bin", "23d03ad5"), ("15.bin", "a62b2f87")), pair(("12.bin", "42a6cfc2"), ("11.bin", "9d3bee66"))]),
    ("oki1, 0x010000 (1.32 MHz, unbanked)", [("02.bin", "f6f6c4bf")])])
# acrobatmbl reads its DSW1 word with SW1 in the HIGH byte ("changed from
# move.w to move.b"): the same switch bytes, placed there by NMK16_Gunnail.sv.
ACROBATMBL = dict(ACROBATM, id=45, manufacturer="bootleg", regions=[
    ("maincpu, 0x040000 (the PIC patch of init_acrobatmbl is applied by the core)", [pair(("4.10c", "c516dac3"), ("3.10f", "ae6d2349"))]),
    (SEIBU_Z80, [("2.12w", "99ee7505")]),
    ("fgtile, 0x010000 (acrobatm's 3.ic79 data)", [("10m", "d86c186e")]),
    ("bgtile, 0x100000 (acrobatm's am-03.ic8 data)", [("a.9x", "7c12afed")]),
    ("sprites, 0x180000 (2 plain files; c.2m's identical second half is not loaded)", [("b.2k", "5672bdaa"), ("slice", "c.2m", "a3f5a3e0", 0, 0x80000)]),
    ("oki1, 0x010000 (1 MHz, unbanked)", [("1.14y", "f6f6c4bf")])])
HACHAMFB2 = dict(HACHAMFB, id=46, switches="FD,FF", regions=[
    ("maincpu, 0x040000", [pair(("10e", "45867475"), ("10c", "8c8e6a3c"))]),
    (SEIBU_Z80, [("2.12w", "99ee7505")]),
    ("fgtile, 0x020000", [("tile.10l", "a2c1e25d")]),
    ("bgtile, 0x100000 (hachamf's 91076-4.101 data)", [("bg.9w", "df9653a4")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair, each file's identical halves: the first is loaded)", [pair(("b.2k", "cb213740"), ("c.2m", "4d7ddc5e"), 0x80000)]),
    ("oki1, 0x010000 (1 MHz, unbanked)", [("1.14y", "f6f6c4bf")])])
COIN8_TDB = "Free_Play,1C_4C,1C_3C,1C_2C,4C_1C,3C_1C,2C_1C,1C_1C"
TDRAGONB_DIPS = [
    ('0,1', "Lives", "1,4,2,3"), ('2', "Unused (SW1:3)", "On,Off"), ('3', "Unused (SW1:4)", "On,Off"),
    ('4,5', "Difficulty", "Hardest,Hard,Easy,Normal"), ('6', "Unused (SW1:7)", "On,Off"), ('7', "Flip Screen", "On,Off"),
    ('8,10', "Coin A", COIN8_TDB), ('11,13', "Coin B", COIN8_TDB), ('14', "Demo Sounds", "Off,On"), ('15', "Unused (SW2:8)", "On,Off"),
]
TDRAGONB = dict(id=47, year=1991, manufacturer="bootleg", rot=True, switches="FF,FF", dips=TDRAGONB_DIPS, regions=[
    ("maincpu, 0x040000 (bitswapped words: decode_tdragonb, applied by the core per fetch)", [pair(("td_04.bin", "e8a62d3e"), ("td_03.bin", "2fa1aa04"))]),
    (SEIBU_Z80, [("td_02.bin", "99ee7505")]),
    ("fgtile, 0x020000", [("td_08.bin", "5144dc69")]),
    ("bgtile, 0x100000 (2 files; bits 3/4 of every byte swapped per fetch)", [("td_06.bin", "c1be8a4d"), ("td_07.bin", "2c3e371f")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair; bits 3/4 swapped per fetch)", [pair(("td_10.bin", "bfd0ec5d"), ("td_09.bin", "b6e074eb"))]),
    ("oki1, 0x010000 (1.32 MHz, unbanked)", [("td_01.bin", "f6f6c4bf")])])
TDRAGONB3 = dict(TDRAGONB, id=48, regions=[
    ("maincpu, 0x040000 (unencrypted)", [pair(("tms27c010a.19e", "659167c4"), ("tms27c010a.19c", "02f5befc"))]),
    (SEIBU_Z80, [("d27512.4b", "99ee7505")]),
    ("fgtile, 0x020000", [("tms27c010a.2k", "5144dc69")]),
    ("bgtile, 0x100000 (undumpable on this PCB: tdragon's 91070.5 data)", [("unreadable.18h", "d0bde826")]),
    ("sprites, 0x100000 (ROM_LOAD16_WORD_SWAP; tdragon's 91070.4 data)", [("upd27c8000.18f", "3eedc2fe")]),
    ("oki1, 0x010000 (1.32 MHz, unbanked)", [("m27c512.1c", "f6f6c4bf")])])
STRAHLJBL = dict(STRAHL, id=49, manufacturer="bootleg", regions=[
    ("maincpu, 0x040000", [pair(("a7.u3", "3ddca4f7"), ("a8.u2", "890f74d0"))]),
    (SEIBU_Z80, [("a6.u417", "99ee7505")]),
    ("fgtile, 0x010000 (strahl's strahl-3.73 data)", [("cha.38", "2273b33e")]),
    ("bgtile, 0x040000 (bgvideoram0's tiles, gfx1; strahl's str7b2r0.275 data)", [("6.2m", "5769e3e1")]),
    ("bg2tile, 0x080000 (bgvideoram1's tiles, gfx3; strahl's str6b1w1.776 data)", [("4.4m", "bb1bb155")]),
    ("sprites, 0x180000 (2 plain files; 5.4m = strahl's strl5-03.58 data)", [("d.8m", "09ede4d4"), ("5.4m", "a0e7d210")]),
    ("oki1, 0x010000 (1 MHz, unbanked)", [("a5.u304", "f6f6c4bf")])])
GUNNAILB = dict(GUNNAIL, id=50, year=1992, manufacturer="bootleg", regions=[
    ("maincpu, 0x080000", [pair(("27c020.6d", "b9566c46"), ("27c020.6e", "6ba7c54d"))]),
    (M2_Z80 + " (Kaneko's Air Buster sound program)", [("27c010.3b", "6e0a5df0")]),
    ("fgtile, 0x020000", [("27c010.5g", "6d2ca620")]),
    ("bgtile, 0x100000 (the 27c160's first half, its halves are identical; NMK214-scrambled, decoded per fetch)", [("slice", "27c160.k10", "062100a9", 0, 0x100000)]),
    ("sprites, 0x200000 (ROM_LOAD16_WORD_SWAP, NMK214-scrambled; gunnail's 92077-7.u134 data)", [("27c160.a9", "d49169b3")]),
    ("oki1, 0x040000 (3 MHz, unbanked, written by the 68000 at 0x194001)", [("27c020.1c", "c5f7c0d9")])])
TOMAGIC_DIPS = [
    ('0', "Unknown (SW1:1)", "On,Off"), ('1', "Unknown (SW1:2)", "On,Off"), ('2', "Unknown (SW1:3)", "On,Off"), ('3', "Unknown (SW1:4)", "On,Off"),
    ('4', "Demo Sounds", "Off,On"), ('5,7', "Coin A", COIN8_FREE),
    ('8', "Unknown (SW2:1)", "On,Off"), ('9', "Unknown (SW2:2)", "On,Off"), ('10', "Unknown (SW2:3)", "On,Off"),
    ('11', "Unknown (SW2:4)", "On,Off"), ('12', "Unknown (SW2:5)", "On,Off"), ('13', "Unknown (SW2:6)", "On,Off"),
    ('14,15', "Balls", "5,2,4,3"),
]
TOMAGIC = dict(id=51, year=1997, manufacturer="Hobbitron T.K.Trading Co. Ltd.", rot=False, switches="FF,FF", dips=TOMAGIC_DIPS, regions=[
    ("maincpu, 0x080000", [pair(("4.bin", "5055664a"), ("3.bin", "3731ecbb"))]),
    (M2_Z80, [("2.bin", "10359b6a")]),
    ("fgtile, 0x020000", [("9.bin", "fcceb24b")]),
    ("bgtile, 0x080000", [("10.bin", "14ef466c")]),
    ("sprites, 0x200000 (two ROM_LOAD16_BYTE pairs; every byte's bits reversed per fetch: init_tomagic)", [pair(("6.bin", "83ae90ba"), ("8.bin", "1708d3fb")), pair(("5.bin", "88ef65e0"), ("7.bin", "0a297c78"))]),
    ("oki1, 0x040000 (3 MHz, unbanked, on the 68000 bus at 0x094001/3)", [("1.bin", "02b042e3")])])

# ---------------------------------------------------------------------------
# Comad Family F (2026-09-13): ssmissin, gunnail_core.sv id 52. Its own
# small Z80+OKI sound board (ssmissin_sound_map: ROM 0-7FFF, RAM 8000-87FF,
# the OKI bank selected by a MEMORY write at 0x9000, the OKI at 0x9800, the
# soundlatch read at 0xA000, no FM chip — the latch's data-pending flag
# drives the Z80's IRQ0 directly). The oki1 region is the canonical
# [fixed 0x20000][bank0..3] layout the NMK112-less banking expects.
# NMK-20: highway/field scenes render with 1-pixel vertical striping. The
# long-standing "hardware-only" diagnosis was disproven 2026-09-14 — see
# docs/known-issues.md.
# ---------------------------------------------------------------------------
# Comad board DIPs (2026-12-02): value order from MAME's ssmissin/airattck
# INPUT_PORTS -- Difficulty 0x04 is Easy and 0x08 Hard (the reverse of the
# NMK boards' usual order), and Coinage is its own table with Free Play at 0.
COIN8_COMAD = "Free_Play,4C_1C,1C_3C,2C_1C,1C_4C,3C_1C,1C_2C,1C_1C"
SSMISSIN_DIPS = [
    ('0', "Flip Screen", "On,Off"), ('1', "Unused (SW1:7)", "On,Off"),
    ('2,3', "Difficulty", "Hardest,Easy,Hard,Normal"), ('4', "Unused (SW1:4)", "On,Off"), ('5', "Unused (SW1:3)", "On,Off"),
    ('6,7', "Lives", "1,2,4,3"), ('8', "Unused (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"),
    ('10,12', "Coin B", COIN8_FREE), ('13,15', "Coinage", COIN8_COMAD)]
SSMISSIN = dict(
    id=52, year=1992, manufacturer="Comad", rot=True, switches="FF,FF", dips=SSMISSIN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("ssm15.166", "aff15927"), ("ssm14.165", "eda61b74"))]),
        ("Z80 sound program, 0x008000", [("ssm11.188", "8be6dce3")]),
        ("fgtile, 0x020000", [("ssm16.172", "5cf6eb1f")]),
        ("bgtile, 0x100000 (2 files)", [("ssm17.147", "c9c28455"), ("ssm18.148", "ebfdaad6")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("ssm19.33", "b1943657"), ("ssm20.34", "a0c16c4d"))]),
        ("oki1, 0x0A0000 (fixed 0x20000 = ssm13.190, banked = ssm12.189's own 4 quarters)", [("ssm13.190", "618f66f0"), ("ssm12.189", "e8219c83")])])
# Air Attack: ssmissin's board and game id 52 (same map, same
# decode_ssmissin, same V-PROM). Its own INPUT_PORTS (SW2:6/5/4 are three
# separate Unused switches where ssmissin has a Coin B field) and its own
# ROMs. Unlike ssmissin it writes the TX layer EXCLUSIVELY through
# ssmissin_map's .mirror(0x1800) -- see NMK-20.
AIRATTCK_DIPS = [
    ('0', "Flip Screen", "On,Off"), ('1', "Unused (SW1:7)", "On,Off"),
    ('2,3', "Difficulty", "Hardest,Easy,Hard,Normal"), ('4', "Unused (SW1:4)", "On,Off"), ('5', "Unused (SW1:3)", "On,Off"),
    ('6,7', "Lives", "1,2,4,3"), ('8', "Unused (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"),
    ('10', "Unused (SW2:6)", "On,Off"), ('11', "Unused (SW2:5)", "On,Off"), ('12', "Unused (SW2:4)", "On,Off"),
    ('13,15', "Coinage", COIN8_COMAD)]
AIRATTCK = dict(
    id=52, year=1996, manufacturer="Comad", rot=True, switches="FF,FF", dips=AIRATTCK_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("ue10.bin", "71deb9d8"), ("uc10.bin", "1837d4ba"))]),
        ("Z80 sound program, 0x008000", [("3.su6", "3e352370")]),
        ("fgtile, 0x020000", [("4.ul10", "e9362ab4")]),
        ("bgtile, 0x100000 (2 files)", [("9.uw9", "86e59966"), ("10.ux9", "122c8d04")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7.uo81", "3c38d671"), ("8.uo82", "9a83e3d8"))]),
        ("oki1, 0x0A0000 (fixed 0x20000 = 2.su12, banked = 1.su13's own 4 quarters)", [("2.su12", "93ab615b"), ("1.su13", "09a836bb")])])
# Air Attack set 2: identical to set 1 except the two program ROMs, which
# are different dumps AND swap the byte lanes by filename (6.uc10 even /
# 5.ue10 odd, where set 1 has ue10 even / uc10 odd). Everything else
# resolves from the parent zip.
AIRATTCKA = dict(
    id=52, year=1996, manufacturer="Comad", rot=True, switches="FF,FF", dips=AIRATTCK_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("6.uc10", "3572baf0"), ("5.ue10", "6589c005"))]),
        ("Z80 sound program, 0x008000", [("3.su6", "3e352370")]),
        ("fgtile, 0x020000", [("4.ul10", "e9362ab4")]),
        ("bgtile, 0x100000 (2 files)", [("9.uw9", "86e59966"), ("10.ux9", "122c8d04")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7.uo81", "3c38d671"), ("8.uo82", "9a83e3d8"))]),
        ("oki1, 0x0A0000 (fixed 0x20000 = 2.su12, banked = 1.su13's own 4 quarters)", [("2.su12", "93ab615b"), ("1.su13", "09a836bb")])])
# ---------------------------------------------------------------------------
# Afega-published hacks of Mustang (2026-09-14): nmk16_state, not afega_state.
# twinactn_map is mustang_map with the NMK004 replaced by ssmissin's Comad
# Z80+OKI board, so these are gunnail_core ids 53/56 on NMK16_Gunnail.rbf, NOT the
# Afega rbf. init_twinactn does no ROM decode; the map has no .mirror().
# The family shares one set of SDRAM slots, so puzlwrld's smaller bgtile and
# sprite ROMs are padded up to them.
# ---------------------------------------------------------------------------
OKI_TWIN_NOTE = ("oki1, 0x0A0000 -- init_twinactn banks from the region BASE (not +0x80000 as "
                 "ssmissin does), so the canonical [fixed][bank0..3] slots are: su12, su12, the "
                 "region's own 0x20000-0x3FFFF GAP (MAME leaves it unfilled = zeros; su13 sits "
                 "at 0x40000), then su13's two halves.")
# (2026-12-02) Value order from MAME's twinactn/dolmen INPUT_PORTS: Twin
# Action's Difficulty is Hardest/Normal/Hard/Easy and its Lives 5/2/4/3;
# Dolmen's Difficulty is Hardest/Hard/Easy/Normal. Coin value 0 is MAME's
# "Credits Don't Register", not Free Play. Free Credit (SW1:2,1) is read
# only by Puzzle World (a 4-word table at 0x7CE: 800k/500k/1000k/1500k for
# the inverted field, i.e. MAME's order); Dolmen and Goindol never read
# those two switches, so they are listed there as plain Unknown switches.
COIN8_NOCREDIT = "No Credits,1C_4C,3C_1C,1C_2C,4C_1C,1C_3C,2C_1C,1C_1C"
TWINACTN_DIPS = [
    ('0', "Unknown (SW2:8)", "On,Off"), ('1', "Demo Sounds", "Off,On"), ('2,4', "Coin B", COIN8_FREE), ('5,7', "Coin A", COIN8_FREE),
    ('8', "Flip Screen", "On,Off"), ('9', "Unknown (SW1:7)", "On,Off"), ('10,11', "Difficulty", "Hardest,Normal,Hard,Easy"),
    ('12', "Unknown (SW1:4)", "On,Off"), ('13', "Unknown (SW1:3)", "On,Off"), ('14,15', "Lives", "5,2,4,3")]
DOLMEN_DIPS = [
    ('0', "Unknown (SW1:8)", "On,Off"), ('1', "Unknown (SW1:7)", "On,Off"), ('2,3', "Difficulty", "Hardest,Hard,Easy,Normal"),
    ('4', "Unknown (SW1:4)", "On,Off"), ('5', "Unknown (SW1:3)", "On,Off"), ('6', "Unknown (SW1:2)", "On,Off"), ('7', "Unknown (SW1:1)", "On,Off"),
    ('8', "Unknown (SW2:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"), ('10,12', "Coin B", COIN8_NOCREDIT), ('13,15', "Coin A", COIN8_NOCREDIT)]
PUZLWRLD_DIPS = [('6,7', "Free Credit", "1500k,1000k,500k,800k") if d[0] == '6' else d
                 for d in DOLMEN_DIPS if d[0] != '7']
TWINACTN = dict(
    id=56, year=1995, manufacturer="Afega", rot=False, switches="FF,FF", dips=TWINACTN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("afega.uj13", "9187701d"), ("afega.uj12", "fe8cff9c"))]),
        ("Z80 sound program, 0x008000 (padded to the family's 0x010000 slot)", [("afega.su6", "3a52dc88"), ("fill", 0x8000)]),
        ("fgtile, 0x020000", [("afega.uj11", "3f439e92")]),
        ("bgtile, 0x080000", [("afega.ui20", "237c8f92")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("afega.ub11", "287f20d8"), ("afega.ub13", "f525f819"))]),
        (OKI_TWIN_NOTE, [("afega.su12", "91d665f3"), ("afega.su12", "91d665f3"), ("fill", 0x20000), ("afega.su13", "30e1c306")])])
DOLMEN = dict(
    id=53, year=1995, manufacturer="Afega", rot=False, switches="FF,FF", dips=DOLMEN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("afega8.uj3", "f1b73e4c"), ("afega7.uj2", "c91bda0b"))]),
        ("Z80 sound program, 0x008000 (padded to the family's 0x010000 slot)", [("afega1.su6", "166b53cb"), ("fill", 0x8000)]),
        ("fgtile, 0x020000", [("afega6.uj11", "13fa4415")]),
        ("bgtile, 0x080000", [("afega9.ui20", "b3fa7be6")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("afega4.ub11", "5a259393"), ("afega5.ub13", "7f6a683d"))]),
        (OKI_TWIN_NOTE, [("afega2.su12", "1a2ce1c2"), ("afega2.su12", "1a2ce1c2"), ("fill", 0x20000), ("afega3.su13", "d3531018")])])
DOLMENK = dict(
    id=56, year=1995, manufacturer="Afega", rot=False, switches="FF,FF", dips=DOLMEN_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("afega_6.uj3", "834cc396"), ("afega_5.uj2", "38491cad"))]),
        ("Z80 sound program, 0x010000 (1st and 2nd half identical)", [("afega_1.su6", "3d52d5f4")]),
        ("fgtile, 0x020000", [("afega_4.uj11", "13fa4415")]),
        ("bgtile, 0x080000", [("afega_9.ui20", "b3fa7be6")]),
        ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("afega_7.ub11", "f32554d4"), ("afega_8.ub13", "65f85cfe"))]),
        (OKI_TWIN_NOTE, [("afega_2.su12", "1a2ce1c2"), ("afega_2.su12", "1a2ce1c2"), ("fill", 0x20000), ("afega_3.su13", "d3531018")])])
PUZLWRLD = dict(
    id=53, year=1996, manufacturer="Afega", rot=False, switches="FF,FF", dips=PUZLWRLD_DIPS,
    regions=[
        ("maincpu, 0x040000", [pair(("afega8.uj3", "be64d452"), ("afega7.uj2", "d812eca4"))]),
        ("Z80 sound program, 0x008000 (padded to the family's 0x010000 slot)", [("afega1.su6", "17e11c06"), ("fill", 0x8000)]),
        ("fgtile, 0x020000", [("afega6.uj11", "8db1a7c1")]),
        ("bgtile, 0x040000 (padded to the family's 0x080000 slot)", [("afega9.ui20", "7edd3c4e"), ("fill", 0x40000)]),
        ("sprites, 0x080000 (pair, padded to the family's 0x100000 slot)", [pair(("afega4.ub11", "ba1d2fde"), ("afega5.ub13", "223da2b4")), ("fill", 0x80000)]),
        (OKI_TWIN_NOTE, [("afega2.su12", "667c208a"), ("afega2.su12", "667c208a"), ("fill", 0x20000), ("afega3.su13", "1f042b9c")])])

# ---------------------------------------------------------------------------
# Many Block (Bee-Oh, 1991) -- gunnail_core id 54, NMK16_Gunnail.rbf. tharrier's
# board (Z80 + YM2203 + two OKIs, tharrier_sound_map, gfx_tharrier) with its
# own 68000 map, its own 256x240 screen (set_size(256,256) +
# set_visarea(0,255,8,247), no set_videoshift -- see video_timing.sv's
# tall240) and a 4 KB scroll RAM at 0x09C000 whose words 0x41/0x61 are the BG
# scroll (manybloc_scroll_w). Interrupts are manybloc_scanline's own fixed
# table, not a V-PROM: sprite DMA + IRQ4 at line 248, IRQ2 at line 0, IRQ1
# periodic at 56 Hz.
#
# EVERY input and DIP bit on this board is IP_ACTIVE_HIGH, so unlike every
# other set here the <switches> default is the raw MAME default word rather
# than all-ones: only Cabinet (SW1:4, 0x0008) defaults on. DSW1 is one 16-bit
# port at 0x080004 with SW1 in the LOW byte and SW2 in the HIGH byte (the
# opposite of mustang/tharrier, which is why the ids below run SW1 first).
#
# oki2's ROM_REGION is ROMREGION_ERASE00 with nothing loaded -- the chip is
# fitted and clocked but has no samples -- so the .mra zero-fills its 0x80000
# slot to keep the region offsets the core computes contiguous.
# ---------------------------------------------------------------------------
MANYBLOC = dict(
    id=54, year=1991, manufacturer="Bee-Oh", rot=True, switches="08,00", category="Puzzle",
    dips=[
        ('0', "Slot System", "Off,On"), ('1', "Explanation", "English,Japanese"),
        ('2', "Demo Sounds", "On,Off"), ('3', "Cabinet", "Cocktail,Upright"),
        ('4', "Test Mode", "Off,On"),
        ('5,6', "Difficulty", "Normal,Hard,Hardest,Easy"), ('7', "Flip Screen", "Off,On"),
        ('8,10', "Coin A", "1C_1C,1C_2C,1C_3C,1C_4C,2C_1C,3C_1C,4C_1C,5C_1C"),
        ('11,13', "Coin B", "1C_1C,1C_2C,1C_3C,1C_4C,2C_1C,3C_1C,4C_1C,5C_1C"),
        ('14,15', "Plate Probability", "Normal,Better,Best,Bad"),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("2-u35.bin", "04acd8c1"), ("1-u33.bin", "07473154"))]),
        ("Z80 sound program, 0x010000", [("3-u146.bin", "7bf5fafa")]),
        ("fgtile, 0x010000", [("12-u39.bin", "413b5438")]),
        ("bgtile, 0x080000 (2 files)", [("5-u97.bin", "536699e6"), ("4-u96.bin", "28af2640")]),
        ("sprites, 0x080000 (two ROM_LOAD16_BYTE pairs)",
         [pair(("8-u54b.bin", "03eede77"), ("10-u86b.bin", "9eab216f")),
          pair(("9-u53b.bin", "dfcfa040"), ("11-u85b.bin", "fe747dd5"))]),
        ("oki1, 0x080000 (fixed 0x20000 = the first quarter of 6-u131.bin; banks 0-2 are the rest)",
         [("6-u131.bin", "79a4ae75"), ("7-u132.bin", "21db875e")]),
        ("oki2, 0x080000 (ROM_REGION ERASE00 -- the chip is fitted but has no samples)", [("fill", 0x80000)]),
    ])

# ---------------------------------------------------------------------------
# Task Force Harrier (Lettering bootleg) -- gunnail_core id 55, NMK16_Gunnail.rbf.
# tharrier's board with a real, fully dumped MC68705R3 where the original has
# its undumped MCU, and its own I/O block (tharrierb_map). The MCU image rides
# in the protection-firmware slot the NMK-215/113 boards use, which the core
# reads back out of SDRAM after reset (BASE_BYTE_PROT), so it sits between the
# Z80 program and the 8x8 tiles.
#
# Every input and DIP bit is IP_ACTIVE_HIGH and all five ports are read
# THROUGH the MCU (Port D, muxed by Port C[2:0]: 0 DSW1, 1 DSW2, 2 BUTTONS,
# 3 P1, 4 P2), so the .mra <switches> default is the raw MAME default word
# 00,00 rather than the usual all-ones, and DSW1/DSW2 are two byte ports.
#
# The ROMs are the original's content in smaller chips, except: fgtile is a
# single 0x8000 ROM (half the original's) padded to the family's 0x10000 slot,
# and bgtile 0x60000-0x67fff / sprites 0xf8000-0xfffff hold duplicated data
# where the original is 0xff-filled.
# ---------------------------------------------------------------------------
THARRIERB = dict(
    id=55, year=1989, manufacturer="bootleg (Lettering)", rot=True, switches="00,00",
    dips=[
        ('0,1', "Lives", "3,2,4,5"), ('2,3', "Bonus Life", "200k,None,200k 1000k,200k 500k 1000k 2000k 3000k 5000k"),
        ('4,5', "Difficulty", "Normal,Easy,Hard,Hardest"), ('6', "Unused (DSW1:7)", "Off,On"),
        ('7', "Cabinet", "Upright,Cocktail"),
        ('8,10', "Coin B", "1C_1C,1C_2C,1C_3C,1C_4C,2C_1C,3C_1C,4C_1C,Free Play"),
        ('11,13', "Coin A", "1C_1C,1C_2C,1C_3C,1C_4C,2C_1C,3C_1C,4C_1C,Free Play"),
        ('14', "Demo Sounds", "On,Off"), ('15', "Unused (DSW2:8)", "Off,On"),
    ],
    regions=[
        ("maincpu, 0x040000", [pair(("cpua", "d55d21c7"), ("cpub", "65c247f6"))]),
        ("Z80 sound program, 0x010000", [("s1.512", "b959f837")]),
        ("mcu, 0x001000 (the whole MC68705R3 image: user EPROM, bootstrap ROM and vectors)",
         [("mc68705r35.bin", "c560798b")]),
        ("fgtile, 0x008000 -- half the original's. MAME wraps tile codes modulo the "
         "region's own tile count (gfx_element::get_data does code %= total), so the "
         "family's 0x010000 slot is filled with a SECOND COPY rather than zeros: that "
         "reproduces the wrap exactly for the codes above 1023.",
         [("t.256", "4e9a7e0b"), ("t.256", "4e9a7e0b")]),
        ("bgtile, 0x080000 (8 files)", [
            ("10h.512", "9b97073c"), ("21h.512", "d5a90bd5"), ("12h.512", "3d4a03ac"), ("24h.512", "edecb4c8"),
            ("11h.512", "c20d20ed"), ("23h.512", "c7949c45"), ("22h.512", "7f38e700"), ("9h.512", "43499c11")]),
        ("sprites, 0x100000 (8 ROM_LOAD16_BYTE pairs)", [
            pair(("l3.512", "b1537a3b"), ("l10.512", "203b88f8")),
            pair(("l1.512", "060ed368"), ("l15.512", "0c5cef0e")),
            pair(("l2.512", "d62b4a9e"), ("l16.512", "6b637cda")),
            pair(("l6.512", "5f249283"), ("l14.512", "dfabc192")),
            pair(("l5.512", "5e51cdfa"), ("l11.512", "3ac04d8f")),
            pair(("l8.512", "0a8b8eca"), ("l12.512", "85445005")),
            pair(("l4.512", "19f82acd"), ("l13.512", "5cf2b63b")),
            pair(("l7.512", "fc99519f"), ("l9.512", "4c5a8f33"))]),
        ("oki1, 0x080000 (8 files)", [
            ("8h.512", "f509f5ca"), ("7h.512", "1a0ec174"), ("6h.512", "55e704f7"), ("5h.512", "ad459ad3"),
            ("4h.512", "5ee53d1d"), ("3h.512", "91c27b64"), ("2h.512", "8d11ce0d"), ("1h.512", "b42203c4")]),
        ("oki2, 0x080000 (8 files)", [
            ("13h.512", "024878b1"), ("14h.512", "3544758d"), ("15h.512", "6929577a"), ("16h.512", "c909d929"),
            ("17h.512", "09e7635b"), ("18h.512", "370a2fbd"), ("19h.512", "64e58cfe"), ("20h.512", "5ccd9205")]),
    ])

# ---------------------------------------------------------------------------
# Afega boards (Family H, 2026-09-13): gunnail_core.sv ids 23-43, one per
# distinct configuration (decryptcode table, screen_update variant, ROM
# sizes); every set below carries its own region list transcribed from
# its ROM_START. One 16-bit DSW port at 0x080004: bits 0-7 = SW2 (switch
# byte 0), bits 8-15 = SW1 (byte 1), as mustang. The program ROM pairs are
# streamed raw (the core un-scrambles the address lines per fetch); 8bpp
# BG regions are their two 4bpp halves back to back (region order). The
# generator substitutes the parent's file name for a part a split clone
# zip omits (looked up by CRC) — see resolve_name().
COIN_AFEGA = "4C_1C,2C_3C,2C_1C,1C_2C,3C_1C,1C_3C,3C_2C,1C_1C"
COIN_POPS = "4C_1C,3C_1C,2C_1C,3C_2C,2C_3C,1C_3C,1C_2C,1C_1C"
COIN_BUBL = "Disabled,1C_4C,3C_1C,1C_2C,4C_1C,1C_3C,2C_1C,1C_1C"
STAGGER1_DIPS = [
    ('0', "Service Mode", "On,Off"), ('1', "Demo Sounds", "Off,On"),
    ('2', "Unused (SW2:6)", "On,Off"), ('3', "Unused (SW2:5)", "On,Off"), ('4', "Unused (SW2:4)", "On,Off"), ('5', "Unused (SW2:3)", "On,Off"),
    ('6,7', "Lives", "1,5,2,3"), ('8,9', "Flip Screen", "On,Vertically,Horizontally,Off"), ('10', "Unused (SW1:6)", "On,Off"),
    ('11,12', "Difficulty", "Hardest,Easy,Hard,Normal"), ('13,15', "Coinage", COIN_AFEGA)]
REDHAWKB_DIPS = [  # "probably just redhawk but inverted" — every switch reads active high, defaults 0
    ('0', "Unused (SW2:8)", "Off,On"), ('1', "Demo Sounds", "On,Off"),
    ('2', "Unused (SW2:6)", "Off,On"), ('3', "Unused (SW2:5)", "Off,On"), ('4', "Unused (SW2:4)", "Off,On"), ('5', "Unused (SW2:3)", "Off,On"),
    ('6,7', "Lives", "3,2,5,1"), ('8,9', "Flip Screen", "Off,Horizontally,Vertically,On"), ('10', "Unused (SW1:6)", "Off,On"),
    ('11,12', "Difficulty", "Normal,Hard,Easy,Hardest"), ('13,15', "Coinage", "1C_1C,3C_2C,1C_3C,3C_1C,1C_2C,2C_1C,2C_3C,4C_1C")]
GRDNSTRM_DIPS = [
    ('0', "Service Mode", "On,Off"), ('1', "Demo Sounds", "Off,On"), ('2', "Free Play", "On,Off"), ('3', "Bombs", "3,2"),
    ('4', "Unused (SW1:4)", "On,Off"), ('5', "Unused (SW1:3)", "On,Off"), ('6,7', "Lives", "1,5,2,3"),
    ('8', "Mirror Screen", "On,Off"), ('9', "Flip Screen", "On,Off"), ('10', "Unused (SW2:6)", "On,Off"),
    ('11,12', "Difficulty", "Hardest,Easy,Hard,Normal"), ('13,15', "Coinage", COIN_AFEGA)]
GRDNSTRK_DIPS = [d if d[0] not in ('8', '9') else (d[0], "Flip Screen" if d[0] == '8' else "Mirror Screen", "On,Off") for d in GRDNSTRM_DIPS]
# The horizontal Red Hawk / Guardian Storm conversions (2026-12-02): MAME
# draws them with screen_update_redhawki/_redhawkb/_firehawk, none of which
# reads the flip/mirror switches, and the core follows it (gunnail_core.sv
# g_afega_dswflip), so those entries are left out of the menu rather than
# offered with no effect. The bits keep their Off default; the OSD's own
# Flip screen still turns the picture 180 degrees.
def _no_flip_dips(dips):
    return [d for d in dips if d[0] not in ('8', '9', '8,9')]
STAGGER1H_DIPS = _no_flip_dips(STAGGER1_DIPS)
REDHAWKBH_DIPS = _no_flip_dips(REDHAWKB_DIPS)
GRDNSTRMH_DIPS = _no_flip_dips(GRDNSTRM_DIPS)
POPSPOPS_DIPS = [
    ('0', "Service Mode", "On,Off"), ('1', "Demo Sounds", "Off,On"), ('2', "Unknown (tells the answers)", "On,Off"),
    ('3', "Unknown (SW:4)", "On,Off"), ('4', "Unknown (SW:5)", "On,Off"), ('5', "Unknown (SW:6)", "On,Off"), ('6', "Free Play", "On,Off"),
    ('7', "Unknown (SW:8)", "On,Off"), ('8', "Unknown (SW:9)", "On,Off"), ('9', "Unknown (SW:10)", "On,Off"), ('10', "Unknown (SW:11)", "On,Off"),
    ('11,12', "Difficulty", "Hardest,Hard,Easy,Normal"), ('13,15', "Coinage", COIN_POPS)]
BUBL2000_DIPS = [
    ('0', "Unused (SW2:8)", "On,Off"), ('1', "Unused (SW2:7)", "On,Off"), ('2,3', "Difficulty", "Hardest,Hard,Easy,Normal"),
    ('4', "Unused (SW2:4)", "On,Off"), ('5', "Unused (SW2:3)", "On,Off"), ('6,7', "Free Credit", "1500k,1000k,500k,800k"),
    ('8', "Unused (SW1:8)", "On,Off"), ('9', "Demo Sounds", "Off,On"), ('10,12', "Coin B", COIN_BUBL), ('13,15', "Coin A", COIN_BUBL)]
BUBL2000A_DIPS = [
    ('0', "Unused (SW1:8)", "On,Off"), ('1', "Unused (SW1:7)", "On,Off"), ('2,4', "Coin B", COIN_BUBL), ('5,7', "Coin A", COIN_BUBL),
    ('8', "Unused (SW2:8)", "On,Off"), ('9', "Unused (SW2:7)", "On,Off"), ('10,11', "Difficulty", "Hardest,Hard,Easy,Normal"),
    ('12', "Unused (SW2:4)", "On,Off"), ('13', "Unused (SW2:3)", "On,Off"), ('14,15', "Free Credit", "1500k,1000k,500k,800k")]
MANGCHI_DIPS = [
    ('0', "DSWS", "On,Off"), ('1', "Demo Sounds", "Off,On"), ('2', "Unknown (SW:3)", "On,Off"), ('3,4', "Vs Rounds", "5,4,3,2"),
    ('5', "Unknown (SW:6)", "On,Off"), ('6', "Free Play", "On,Off"), ('7', "Unknown (SW:8)", "On,Off"), ('8', "Unknown (SW:9)", "On,Off"),
    ('9', "Unknown (SW:10)", "On,Off"), ('10', "Unknown (SW:11)", "On,Off"), ('11,12', "Difficulty", "Hardest,Easy,Hard,Normal"), ('13,15', "Coinage", COIN_POPS)]
FIREHAWK_DIPS = [
    ('0', "Service Mode", "On,Off"), ('1,3', "Difficulty", "Hard,Hard,Hardest,Very_Easy,Easy,Easy,Very_Hard,Normal"),
    ('4', "Demo Sounds", "Off,On"), ('5', "Number of Bombs", "3,2"), ('6,7', "Lives", "1,4,2,3"), ('8', "Unknown (SW2:8)", "On,Off"),
    ('9', "Region", "China,World"), ('10', "Free Play", "On,Off"), ('11,12', "Continue Coins", "4 Coins,2 Coins,3 Coins,1 Coin"),
    ('13,15', "Coinage", COIN_AFEGA)]
SPEC2K_DIPS = [
    ('0', "Service Mode", "On,Off"), ('1', "Demo Sounds", "Off,On"), ('2', "Free Play", "On,Off"), ('3', "Number of Bombs", "3,2"),
    ('4', "Copyright Notice", "Off,On"), ('5', "Unknown (SW1:3)", "On,Off"), ('6,7', "Lives", "1,5,2,3"),
    ('8', "Unknown (SW2:8)", "On,Off"), ('9', "Unknown (SW2:7)", "On,Off"), ('10', "Unknown (SW2:6)", "On,Off"),
    ('11,12', "Difficulty", "Hardest,Easy,Hard,Normal"), ('13,15', "Coinage", COIN_AFEGA)]

def afega(id, year, manufacturer, rot, dips, regions, switches="FF,FF", bg8=False):
    return dict(id=id, year=year, manufacturer=manufacturer, rot=rot, switches=switches, dips=dips, regions=regions, afega=True, bg8=bg8)

Z80 = "Z80 sound program, 0x010000"
RH = lambda *a: afega(*a)  # noqa
STAGGER1 = afega(23, 1998, "Afega", True, STAGGER1_DIPS, [
    ("maincpu, 0x040000 (address-scrambled: none)", [pair(("2.bin", "8555929b"), ("3.bin", "5b0b63ac"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("4.bin", "46463d36")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7.bin", "048f7683"), ("6.bin", "051d4a77"))]),
    ("oki1, 0x040000", [("5", "e911ce33")])])
REDHAWKE = afega(23, 1997, "Afega (Excellent Co. license)", True, STAGGER1_DIPS, [
    ("maincpu, 0x040000", [pair(("rhawk2.bin", "6d2e23b4"), ("rhawk3.bin", "5e0d6188"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("rhawk4.bin", "d79aa288")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("rhawk7.bin", "0264ef54"), ("rhawk6.bin", "3f980ab6"))]),
    ("oki1, 0x040000", [("5", "e911ce33")])])
REDHAWKK = afega(23, 1997, "Afega", True, STAGGER1_DIPS, [
    ("maincpu, 0x040000", [pair(("2", "8c02e81d"), ("3", "ab3597ee"))]),
    (Z80, [("1", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("4", "6255d6a1")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7", "f4fa8211"), ("6", "6a0b8224"))]),
    ("oki1, 0x040000", [("5", "e911ce33")])])
REDHAWKC = afega(23, 1997, "Afega (Zhuojia Co. license)", True, STAGGER1_DIPS, [
    ("maincpu, 0x040000", [pair(("afega_2.bin", "34356a0f"), ("afega_3.bin", "cbaa0229"))]),
    (Z80, [("afega_1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("afega_4.bin", "d6427b8a")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("afega_7.bin", "45d000e6"), ("afega_6.bin", "5a505a56"))]),
    ("oki1, 0x040000", [("afega_5.bin", "e911ce33")])])
REDHAWK = afega(24, 1997, "Afega (New Vision Ent. license)", True, STAGGER1_DIPS, [
    ("maincpu, 0x040000 (address lines 13-17 scrambled: init_redhawk, decoded per fetch)", [pair(("2", "3ef5f326"), ("3", "9b3a10ef"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("4", "d6427b8a")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7", "66a8976d"), ("6", "61560164"))]),
    ("oki1, 0x040000", [("5", "e911ce33")])])
REDHAWKI = afega(25, 1997, "Afega (Hae Dong Corp license)", False, STAGGER1H_DIPS, [
    ("maincpu, 0x040000 (init_redhawki scramble)", [pair(("rhit-2.bin", "30cade0e"), ("rhit-3.bin", "37dbb3c2"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("rhit-4.bin", "aafb3cc4")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("rhit-7.bin", "bcb367c7"), ("rhit-6.bin", "7cbd5c60"))]),
    ("oki1, 0x040000", [("5", "e911ce33")])])
REDHAWKS = afega(26, 1997, "Afega (Hae Dong Corp license)", False, STAGGER1H_DIPS, [
    ("maincpu, 0x040000", [pair(("2.bin", "8b427ef8"), ("3.bin", "117e3813"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("4.bin", "03a8d952")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7.bin", "5c5b5fa1"), ("6.bin", "aa6564e6"))]),
    ("oki1, 0x040000", [("5.bin", "e911ce33")])])
REDHAWKSA = afega(27, 1997, "Afega (Hae Dong Corp license)", False, STAGGER1H_DIPS, [
    ("maincpu, 0x040000 (init_redhawksa scramble)", [pair(("2.bin", "0e428cbb"), ("3.bin", "e944627f"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("4.bin", "aafb3cc4")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7.bin", "1a8c8560"), ("6.bin", "533cb5f2"))]),
    ("oki1, 0x040000", [("5.bin", "e911ce33")])])
REDHAWKG = afega(28, 1997, "Afega", False, STAGGER1H_DIPS, [
    ("maincpu, 0x040000 (init_redhawkg scramble)", [pair(("2.bin", "ccd459eb"), ("3.bin", "483802fd"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp)", [("4.bin", "aafb3cc4")]),
    ("sprites, 0x100000 (ROM_LOAD16_BYTE pair)", [pair(("7.bin", "a28c8454"), ("6.bin", "710c9e3c"))]),
    ("oki1, 0x040000", [("5", "e911ce33")])])
REDHAWKB = afega(29, 1997, "bootleg (Vince)", False, REDHAWKBH_DIPS, [
    ("maincpu, 0x040000", [pair(("rhb-1.bin", "e733ea07"), ("rhb-2.bin", "f9fa5684"))]),
    (Z80, [("1.bin", "5d8cf28e")]),
    ("bgtile, 0x080000 (4bpp, packed_lsb)", [("rhb-5.bin", "d0eaf6f2")]),
    ("sprites, 0x100000 (two plain files, packed_lsb)", [("rhb-3.bin", "0318d68b"), ("rhb-4.bin", "ba21c1ef")]),
    ("oki1, 0x040000", [("5", "e911ce33")])], switches="00,00")
GS_BG = ("bgtile, 0x400000 (8bpp: two 4bpp halves)", [("afega_af1-b2.uc8", "d68588c2"), ("afega_af1-b1.uc3", "f8b200a8")])
GRDNSTRM = afega(30, 1998, "Afega (Apples Industries license)", False, GRDNSTRMH_DIPS, [
    ("maincpu, 0x080000", [pair(("afega4.u112", "2244713a"), ("afega5.u107", "5815c806"))]),
    (Z80, [("afega7.u92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("afega1.u4", "9e7ef086")]), GS_BG,
    ("sprites, 0x200000 (plain)", [("afega3.uc13", "0218017c")]),
    ("oki1, 0x040000", [("afega1.u95", "e911ce33")])], bg8=True)
GRDNSTRMK = afega(31, 1998, "Afega", True, GRDNSTRK_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrm scramble)", [pair(("gst-04.u112", "922c931a"), ("gst-05.u107", "d22ca2dc"))]),
    (Z80, [("afega7.u92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("gst-03.u4", "a1347297")]), GS_BG,
    ("sprites, 0x200000 (plain)", [("afega_af1-sp.uc13", "7d4d4985")]),
    ("oki1, 0x040000", [("afega1.u95", "e911ce33")])], bg8=True)
GRDNSTRMV = afega(31, 1998, "Afega (Apples Industries license)", True, GRDNSTRK_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrm scramble)", [pair(("afega2.u112", "16d41050"), ("afega3.u107", "05920a99"))]),
    (Z80, [("afega7.u92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("afega1.u4", "9e7ef086")]), GS_BG,
    ("sprites, 0x200000 (plain)", [("afega6.uc13", "9b54ff84")]),
    ("oki1, 0x040000", [("afega1.u95", "e911ce33")])], bg8=True)
GRDNSTRMJ = afega(32, 1998, "Afega", True, GRDNSTRK_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrmg scramble)", [pair(("afega_3.u112", "e51a35fb"), ("afega_4.u107", "cb10aa54"))]),
    (Z80, [("afega7.u92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("gst-03.u4", "a1347297")]), GS_BG,
    ("sprites, 0x200000 (plain)", [("afega_af1-sp.uc13", "7d4d4985")]),
    ("oki1, 0x040000", [("afega1.u95", "e911ce33")])], bg8=True)
GRDNSTRMG = afega(33, 1998, "Afega", True, GRDNSTRK_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrmg scramble; uc9 = even MAME offsets)", [pair(("gs6_c2.uc9", "ea363e4d"), ("gs5_c1.uc1", "c0263e4a"))]),
    (Z80, [("gs1_s1.uc14", "5d8cf28e")]),
    ("fgtile, 0x010000", [("gs3_t1.uc2", "88c423ef")]),
    ("bgtile, 0x200000 (8bpp: two 4bpp halves, four files)", [("gs10_cr5.uc15", "2c8c23e3"), ("gs4_cr7.uc19", "c3f6c908"), ("gs8_cr1.uc6", "dc0125f0"), ("gs9_cr3.uc12", "d8a0636b")]),
    ("sprites, 0x200000 (two ROM_LOAD16_BYTE pairs)", [pair(("gs7_br1.uc3", "e6794265"), ("gs8_br3.uc10", "7b42a57a")), pair(("gs9_br2.uc4", "4d2c220b"), ("gs10_br4.uc11", "1d3b57e1"))]),
    ("oki1, 0x040000", [("gs2_s2.uc18", "e911ce33")])], bg8=True)
GRDNSTRMAU = afega(34, 1998, "Afega", False, GRDNSTRMH_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrmau scramble)", [pair(("uc9_27c020.10", "548932b4"), ("uc1_27c020.9", "269e2fbc"))]),
    (Z80, [("uc14_27c512.8", "5d8cf28e")]),
    ("fgtile, 0x010000", [("uc2_27c512.9", "b38d8446")]),
    ("bgtile, 0x200000 (8bpp: two 4bpp halves, four files)", [("uc15_27c040.10", "0822f7e0"), ("uc19_27c040.8", "fa078e35"), ("uc6_27c040.9", "ec288b95"), ("uc12_27c040.10", "a9ceec33")]),
    ("sprites, 0x200000 (two ROM_LOAD16_BYTE pairs)", [pair(("uc3_27c040.8", "9fc36932"), ("uc10_27c040.9", "6e809d09")), pair(("uc4_27c040.10", "73bd6451"), ("uc11_27c040.8", "e699a3c9"))]),
    ("oki1, 0x040000", [("uc18_27c020.9", "e911ce33")])], bg8=True)
# NMK-30: redfoxwp2 is GAME(... grdnstrmk, grdnstrk, init_grdnstrm ...) -- the
# same configuration as grdnstrmk in every column -- so it shares game id 31.
# It shipped on id 35, which the core had as "no decrypt": scrambled code,
# 68000 crash at boot, noise on screen (found by the 2026-09-17 sweep).
REDFOXWP2 = afega(31, 1998, "Afega", True, GRDNSTRK_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrm scramble)", [pair(("u112", "3f31600b"), ("u107", "daa44ab4"))]),
    (Z80, [("u92", "864b55c2")]),
    ("fgtile, 0x010000", [("u4", "19239401")]), GS_BG,
    ("sprites, 0x200000 (plain)", [("afega_af1-sp.uc13", "7d4d4985")]),
    ("oki1, 0x040000", [("afega1.u95", "e911ce33")])], bg8=True)
REDFOXWP2A = afega(36, 1998, "Afega", True, GRDNSTRK_DIPS, [
    ("maincpu, 0x080000 (init_redfoxwp2a scramble)", [pair(("afega_4.u112", "e6e6682a"), ("afega_5.u107", "2faa2ed6"))]),
    (Z80, [("afega_1.u92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("afega_3.u4", "64608687")]), GS_BG,
    ("sprites, 0x200000 (plain)", [("afega_af1-sp.uc13", "7d4d4985")]),
    ("oki1, 0x040000", [("afega_2.u95", "e911ce33")])], bg8=True)
POPSPOPS = afega(37, 1999, "Afega", False, POPSPOPS_DIPS, [
    ("maincpu, 0x080000 (init_grdnstrm scramble)", [pair(("afega4.u112", "db191762"), ("afega5.u107", "17e0c48b"))]),
    (Z80, [("afega1.u92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("afega3.u4", "f39dd5d2")]),
    ("bgtile, 0x400000 (8bpp: two 4bpp halves); no sprite ROM on this board", [("afega6.uc8", "6d506c97"), ("afega7.uc3", "02d7f9de")]),
    ("oki1, 0x040000", [("afega2.u95", "ecd8eeac")])], switches="FB,FF", bg8=True)
MANGCHI = afega(38, 2000, "Afega", False, MANGCHI_DIPS, [
    ("maincpu, 0x080000 (init_bubl2000 scramble)", [pair(("afega9.u112", "0b1517a5"), ("afega10.u107", "b1d0f33d"))]),
    (Z80, [("sound.u92", "bec4f9aa")]),
    ("bgtile, 0x100000 (8bpp: two 4bpp halves); no 8x8 ROM", [("afega5.uc6", "c73261e0"), ("afega4.uc1", "73940917")]),
    ("sprites, 0x080000 (ROM_LOAD16_BYTE pair)", [pair(("afega6.uc11", "979efc30"), ("afega7.uc14", "c5cbcc38"))]),
    ("oki1, 0x040000", [("afega2.u95", "78c8c1f9")])], bg8=True)
BUBL_TAIL = [
    (Z80, [("rom01.92", "5d8cf28e")]),
    ("fgtile, 0x010000", [("rom03.4", "f4c15588")]),
    ("bgtile, 0x300000 (8bpp: two 4bpp halves, six files)", [("rom06.6", "ac1aabf5"), ("rom07.9", "69aff769"), ("rom13.7", "3a5b7226"), ("rom04.1", "46acd054"), ("rom05.3", "37deb6a1"), ("rom12.2", "1fdc59dd")]),
    ("sprites, 0x080000 (ROM_LOAD16_BYTE pair)", [pair(("rom08.11", "519dfd82"), ("rom09.14", "04fcb5c6"))]),
    ("oki1, 0x040000", [("rom02.95", "859a86e5")])]
BUBL2000 = afega(39, 1998, "Afega (Tuning license)", False, BUBL2000_DIPS,
    [("maincpu, 0x040000 (init_bubl2000 scramble)", [pair(("rom10.112", "87f960d7"), ("rom11.107", "b386041a"))])] + BUBL_TAIL, bg8=True)
BUBL2000A = afega(39, 1998, "Afega (Tuning license)", False, BUBL2000A_DIPS,
    [("maincpu, 0x040000 (init_bubl2000 scramble)", [pair(("b-2000_n_v1.2.112", "da28624b"), ("b-2000_n_v1.2.107", "c766c1fb"))])] + BUBL_TAIL, bg8=True)
HOTBUBL = afega(39, 1998, "Afega (Pandora license)", False, BUBL2000_DIPS, [
    ("maincpu, 0x040000 (init_bubl2000 scramble; uc9 = even MAME offsets)", [pair(("afega9.c2.uc9", "4537c6d9"), ("afega8.c1.uc1", "d1e72a31"))]),
    (Z80, [("afega8.s1.uc14", "5d8cf28e")]),
    ("fgtile, 0x010000", [("afega9.t1.uc2", "ce683a93")]),
    ("bgtile, 0x300000 (8bpp: two 4bpp halves, six files in region order)", [("afega10.cr5.uc15", "65bd5159"), ("afega10.cr7.uc19", "a89d9ce4"), ("afega9.cr6.uc16", "99d6523c"), ("afega8.cr1.uc6", "fc9101d2"), ("afega9.cr3.uc12", "c841a4f6"), ("afega9.cr2.uc7", "27ad6fc8")]),
    ("sprites, 0x080000 (ROM_LOAD16_BYTE pair)", [pair(("afega10.br1.uc3", "7e132eff"), ("afega8.br3.uc10", "22707728"))]),
    ("oki1, 0x040000", [("afega8.s2.uc18", "401c980f")])], bg8=True)
HOTBUBLA = afega(43, 1998, "Afega (Pandora license)", False, BUBL2000_DIPS, [
    ("maincpu, 0x080000 (init_bubl2000 scramble; 0x40000 files, halves identical; uc9 = even MAME offsets)", [pair(("7_c2.uc9", "74eb11c3"), ("6_c1.uc1", "7c65bf47"))]),
    (Z80, [("1_s1.uc14", "5d8cf28e")]),
    ("fgtile, 0x010000", [("2_t1.uc2", "ce683a93")]),
    ("bgtile, 0x300000 (8bpp: two 4bpp halves, six files in region order)", [("2_cr5.uc15", "dd7e92de"), ("5_cr7.uc19", "d293f1d0"), ("5_cr6.uc16", "324429c5"), ("8_cr1.uc6", "7e2840b4"), ("10_cr3.uc12", "312c38d8"), ("9_cr2.uc7", "c5516087")]),
    ("sprites, 0x080000 (ROM_LOAD16_BYTE pair)", [pair(("8_br1.uc3", "7e132eff"), ("9_br3.uc10", "22707728"))]),
    ("oki1, 0x040000", [("1_s2.uc18", "401c980f")])], bg8=True)
FIREHAWK = afega(40, 2001, "ESD", False, FIREHAWK_DIPS, [
    ("maincpu, 0x100000 (firehawk_map; u60 = even MAME offsets)", [pair(("fhawk_p2.u60", "9f35d245"), ("fhawk_p1.u59", "d6d71a50"))]),
    ("Z80 sound program, 0x020000", [("fhawk_s1.u40", "c6609c39")]),
    ("bgtile, 0x400000 (8bpp: two 4bpp halves); no 8x8 ROM", [("fhawk_g1.uc6", "2ab0b06b"), ("fhawk_g2.uc5", "d11bfa20")]),
    ("sprites, 0x200000 (plain)", [("fhawk_g3.uc2", "cae72ff4")]),
    ("oki1, 0x040000", [("fhawk_s2.u36", "d16aaaad")]),
    ("oki2, 0x040000", [("fhawk_s3.u41", "3fdcfac2")])], bg8=True)
SPEC2K = afega(41, 2000, "Yona Tech", True, SPEC2K_DIPS, [
    ("maincpu, 0x080000 (init_spec2k scramble)", [pair(("u124", "dbd6f65d"), ("u120", "be53e243"))]),
    (Z80, [("u103", "f4e4fb10")]),
    ("fgtile, 0x020000", [("u3", "921503b8")]),
    ("bgtile, 0x400000 (8bpp: two 4bpp halves)", [("uc3", "1d087122"), ("uc2", "998dc05c")]),
    ("sprites, 0x200000 (plain)", [("uc1", "3139a213")]),
    ("oki1, 0x040000", [("u101", "d16aaaad")]),
    ("oki2, 0x080000 (two banks, Z80 0xFFF2)", [("u106", "65d61f3a")])], bg8=True)
SPEC2KH = afega(42, 2000, "Yona Tech", False, SPEC2K_DIPS, [
    ("maincpu, 0x080000 (init_spec2k scramble)", [pair(("yonatech5.u124", "72ab5c05"), ("yonatech6.u120", "7e44bd9c"))]),
    (Z80, [("yonatech1.u103", "ef5acda7")]),
    ("fgtile, 0x020000", [("yonatech4.u3", "5626b08e")]),
    ("bgtile, 0x400000 (8bpp: two 4bpp halves)", [("u153.bin", "a00bbf8f"), ("u152.bin", "f6423fab")]),
    ("sprites, 0x200000 (plain)", [("u154.bin", "f77b764e")]),
    ("oki1, 0x020000", [("yonatech2.u101", "4160f172")]),
    ("oki2, 0x080000 (two banks, Z80 0xFFF2)", [("yonatech3.u106", "6644c404")])], bg8=True)

# setname, description, GAME() line, parent spec, parent setname (for the zip
# search list) and region overrides: {old part name: (new name, crc)}.
SETS = [
    ("gunnail",     "GunNail (28th May. 1992)",                                   10732, GUNNAIL,  None, {}),
    ("gunnailp",    "GunNail (location test)",                                     10733, dict(GUNNAIL, year=1992, manufacturer="NMK"), "gunnail",
     {"pair:3e.u131": ("3.u132", "93570f03"), "1.u21": ("1.u21", "bdf427e4")}),
    ("macross",     "Super Spacefortress Macross / Chou-Jikuu Yousai Macross",     10730, MACROSS,  None, {}),
    ("blkheart",    "Black Heart",                                                 10713, BLKHEART, None, {}),
    ("blkheartj",   "Black Heart (Japan)",                                         10714, BLKHEART, "blkheart",
     {"blkhrt.7": ("7.bin", "e0a5c667"), "blkhrt.6": ("6.bin", "7cce45e8")}),
    ("mustang",     "US AAF Mustang (25th May. 1990)",                             10702, MUSTANG,  None, {}),
    ("mustangs",    "US AAF Mustang (25th May. 1990 / Seoul Trading)",             10703, MUSTANGS, "mustang",
     {"2.bin": ("90058-2", "833aa458"), "3.bin": ("90058-3", "e4b80f06")}),
    ("bioship",     "Bio-ship Paladin",                                            10705, BIOSHIP,  None, {}),
    ("sbsgomo",     "Space Battle Ship Gomorrah (Japan)",                          10706, dict(BIOSHIP, manufacturer="UPL"), "bioship",
     {"2.ic14": ("11.ic14", "7916150b"), "1.ic15": ("10.ic15", "1d7accb8"), "7": ("7.ic46", "f2b77f80")}),
    ("vandyke",     "Vandyke (Japan)",                                             10708, VANDYKE,  None, {}),
    ("vandykejal",  "Vandyke (Jaleco, set 1)",                                     10709, dict(VANDYKE, manufacturer="UPL (Jaleco license)"), "vandyke",
     {"vdk-2.15": ("jaleco2.15", "170e4d2e")}),
    ("vandykejal2", "Vandyke (Jaleco, set 2)",                                     10710, dict(VANDYKE, manufacturer="UPL (Jaleco license)"), "vandyke",
     {"vdk-1.16": ("vdk-even.16", "cde05a84"), "vdk-2.15": ("vdk-odd.15", "0f6fea40")}),
    ("acrobatm",    "Acrobat Mission",                                             10716, ACROBATM, None, {}),
    ("strahl",      "Koutetsu Yousai Strahl (World)",                              10718, STRAHL,   None, {}),
    ("strahlj",     "Koutetsu Yousai Strahl (Japan set 1)",                        10719, STRAHL,   "strahl",
     {"strahl-02.ic82": ("strahl-2.82", "c9d008ae"), "strahl-01.ic83": ("strahl-1.83", "afc3c4d6")}),
    ("strahlja",    "Koutetsu Yousai Strahl (Japan set 2)",                        10720, STRAHL,   "strahl",
     {"strahl-02.ic82": ("rom2", "f80a22ef"), "strahl-01.ic83": ("rom1", "802ecbfc")}),
    ("tdragon",     "Thunder Dragon (8th Jan. 1992, unprotected)",                 10722, TDRAGON,  None, {}),
    ("tdragon1",    "Thunder Dragon (4th Jun. 1991, protected)",                   10723, TDRAGON1, "tdragon", {}),
    ("hachamf",     "Hacha Mecha Fighter (19th Sep. 1991, protected, set 1)",      10725, HACHAMF,  None, {}),
    ("hachamfa",    "Hacha Mecha Fighter (19th Sep. 1991, protected, set 2)",      10726, HACHAMF,  "hachamf",
     {"7.93": ("7.ic93", "f437e52b"), "6.94": ("6.ic94", "60d340d0"), "5.95": ("5.ic95", "a2c1e25d")}),
    ("hachamfp",    "Hacha Mecha Fighter (Location Test Prototype, 19th Sep. 1991)", 10728, HACHAMFP, "hachamf", {}),
    ("hachamfb",    "Hacha Mecha Fighter (19th Sep. 1991, unprotected, bootleg Thunder Dragon conversion)", 10727, HACHAMFB, "hachamf", {}),
    ("bjtwin",      "Bombjack Twin (set 1)",                                       10755, BJTWIN,   None, {}),
    ("bjtwina",     "Bombjack Twin (set 2)",                                       10756, BJTWIN,   "bjtwin",
     {"93087-1.bin": ("93087.1", "c82b3d8e"), "93087-2.bin": ("93087.2", "9be1ec47")}),
    ("bjtwinp",     "Bombjack Twin (prototype? with adult pictures, set 1)",       10757, BJTWINP,  "bjtwin", {}),
    ("bjtwinpa",    "Bombjack Twin (prototype? with adult pictures, set 2)",       10758, BJTWINPA, "bjtwin", {}),
    ("sabotenb",    "Saboten Bombers (set 1)",                                     10751, SABOTENB, None, {}),
    ("sabotenba",   "Saboten Bombers (set 2)",                                     10752, SABOTENB, "sabotenb",
     {"ic76.sb1": ("sb1.76", "df6f65e2"), "ic75.sb2": ("sb2.75", "0d2c1ab8")}),
    ("cactus",      "Cactus (bootleg of Saboten Bombers)",                         10753, CACTUS,   "sabotenb", {}),
    ("nouryoku",    "Nouryoku Koujou Iinkai",                                      10760, NOURYOKU, None, {}),
    ("nouryokup",   "Nouryoku Koujou Iinkai (prototype)",                          10761, NOURYOKUP, "nouryoku", {}),
    ("mustangb3",   "US AAF Mustang (Lettering bootleg)",                          10791, MUSTANGB3, "mustang", {}),
    ("tharrier",    "Task Force Harrier",                                          10699, THARRIER, None, {}),
    ("manybloc",    "Many Block",                                                  10775, MANYBLOC, None, {}),
    ("tharrierb",   "Task Force Harrier (Lettering bootleg)",                      10792, THARRIERB, "tharrier", {}),
    ("tharrieru",   "Task Force Harrier (US)",                                     10700, THARRIER, "tharrier",
     {"2.18b": ("u_2.18b", "78923aaa"), "3.21b": ("u_3.21b", "99cea259"), "1.13b": ("1.13b", "c7402e4a")}),
    ("vandykeb",    "Vandyke (bootleg with PIC16c57)",                             10711, VANDYKEB, "vandyke", {}),
    # Afega (Family H)
    ("stagger1",    "Stagger I (Japan)",                                           10815, STAGGER1, None, {}),
    ("redhawk",     "Red Hawk (USA, Canada & South America)",                      10816, REDHAWK, "stagger1", {}),
    ("redhawki",    "Red Hawk (horizontal, Italy)",                                10817, REDHAWKI, "stagger1", {}),
    ("redhawks",    "Red Hawk (horizontal, Spain, set 1)",                         10818, REDHAWKS, "stagger1", {}),
    ("redhawksa",   "Red Hawk (horizontal, Spain, set 2)",                         10819, REDHAWKSA, "stagger1", {}),
    ("redhawkg",    "Red Hawk (horizontal, Greece)",                               10820, REDHAWKG, "stagger1", {}),
    ("redhawke",    "Red Hawk (Excellent Co., Ltd)",                               10821, REDHAWKE, "stagger1", {}),
    ("redhawkk",    "Red Hawk (Korea)",                                            10822, REDHAWKK, "stagger1", {}),
    ("redhawkc",    "Red Hawk (China & Hong Kong)",                                10823, REDHAWKC, "stagger1", {}),
    ("redhawkb",    "Red Hawk (horizontal, bootleg)",                              10824, REDHAWKB, "stagger1", {}),
    ("grdnstrm",    "Guardian Storm (horizontal, not encrypted)",                  10826, GRDNSTRM, None, {}),
    ("grdnstrmv",   "Guardian Storm (vertical)",                                   10827, GRDNSTRMV, "grdnstrm", {}),
    ("grdnstrmj",   "Sen Jing - Guardian Storm (Japan)",                           10828, GRDNSTRMJ, "grdnstrm", {}),
    ("grdnstrmk",   "Jeon Sin - Guardian Storm (Korea)",                           10829, GRDNSTRMK, "grdnstrm", {}),
    ("redfoxwp2",   "Hong Hu Zhanji II (China, set 1)",                            10830, REDFOXWP2, "grdnstrm", {}),
    ("redfoxwp2a",  "Hong Hu Zhanji II (China, set 2)",                            10831, REDFOXWP2A, "grdnstrm", {}),
    ("grdnstrmg",   "Guardian Storm (Germany)",                                    10832, GRDNSTRMG, "grdnstrm", {}),
    ("grdnstrmau",  "Guardian Storm (horizontal, Australia)",                      10833, GRDNSTRMAU, "grdnstrm", {}),
    ("bubl2000",    "Bubble 2000",                                                 10836, BUBL2000, None, {}),
    ("bubl2000a",   "Bubble 2000 V1.2",                                            10837, BUBL2000A, "bubl2000", {}),
    ("hotbubl",     "Hot Bubble (Korea, with adult pictures)",                     10838, HOTBUBL, "bubl2000", {}),
    ("hotbubla",    "Hot Bubble (Korea)",                                          10839, HOTBUBLA, "bubl2000", {}),
    ("popspops",    "Pop's Pop's",                                                 10841, POPSPOPS, None, {}),
    ("mangchi",     "Mang-Chi",                                                    10843, MANGCHI, None, {}),
    ("spec2k",      "Spectrum 2000 (vertical, Korea)",                             10846, SPEC2K, None, {}),
    ("spec2kh",     "Spectrum 2000 (horizontal, buggy) (Europe)",                  10847, SPEC2KH, "spec2k", {}),
    ("firehawk",    "Fire Hawk (World) / Huohu Chuanshuo (China) (horizontal)",    10848, FIREHAWK, "spec2k", {}),
    # Family E (Raiden-sound bootlegs, gunnailb, tomagic)
    ("mustangb",    "US AAF Mustang (bootleg, set 1)",                             10781, MUSTANGB, "mustang", {}),
    ("mustangb2",   "US AAF Mustang (TAB Austria bootleg)",                        10782, MUSTANGB2, "mustang", {}),
    ("acrobatmbl",  "Acrobat Mission (bootleg with Raiden sounds)",                10783, ACROBATMBL, "acrobatm", {}),
    ("hachamfb2",   "Hacha Mecha Fighter (bootleg with Raiden sounds)",            10784, HACHAMFB2, "hachamf", {}),
    ("tdragonb",    "Thunder Dragon (bootleg with Raiden sounds, encrypted)",      10785, TDRAGONB, "tdragon", {}),
    ("tdragonb3",   "Thunder Dragon (bootleg with Raiden sounds, unencrypted)",    10786, TDRAGONB3, "tdragon", {}),
    ("strahljbl",   "Koutetsu Yousai Strahl (Japan, bootleg)",                     10787, STRAHLJBL, "strahl", {}),
    ("gunnailb",    "GunNail (bootleg)",                                           10798, GUNNAILB, "gunnail", {}),
    ("tomagic",     "Tom Tom Magic",                                               10778, TOMAGIC, None, {}),
    ("ssmissin",    "S.S. Mission",                                                10801, SSMISSIN, None, {}),
    ("airattck",    "Air Attack (set 1)",                                          10803, AIRATTCK, None, {}),
    ("airattcka",   "Air Attack (set 2)",                                          10804, AIRATTCKA, "airattck", {}),
    ("twinactn",    "Twin Action",                                                 10807, TWINACTN, None, {}),
    ("dolmen",      "Dolmen",                                                      10809, DOLMEN, None, {}),
    ("dolmenk",     "Goindol (Afega)",                                             10810, DOLMENK, "dolmen", {}),
    ("puzlwrld",    "Puzzle World",                                                10813, PUZLWRLD, None, {}),
]


_ZIP_CACHE = {}
def _zip_index(setname, parent):
    """{name: crc} over the set's zips (set, parent, nmk004) and {crc: name} over the parent's."""
    key = (setname, parent)
    if key not in _ZIP_CACHE:
        import zipfile
        roms = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mame_roms")
        names, bycrc = {}, {}
        for z in [setname + ".zip"] + ([parent + ".zip"] if parent else []):
            p = os.path.join(roms, z)
            if not os.path.exists(p):
                continue
            for i in zipfile.ZipFile(p).infolist():
                names.setdefault(i.filename, "%08x" % i.CRC)
                bycrc.setdefault("%08x" % i.CRC, i.filename)
        _ZIP_CACHE[key] = (names, bycrc)
    return _ZIP_CACHE[key]

_RESOLVE = None  # (setname, parent) of the set being generated, see main()
def resolve_name(name, crc):
    """A split clone zip omits the files identical to its parent's; the .mra
    (MiSTer matches by name) then needs the PARENT's name for that file."""
    if _RESOLVE is None:
        return name
    names, bycrc = _zip_index(*_RESOLVE)
    if name in names or crc not in bycrc:
        return name
    return bycrc[crc]

def part_lines(parts, overrides):
    out = []
    for p in parts:
        if p[0] == "pair":
            even, odd = p[1], p[2]
            if "pair:" + even[0] in overrides:  # a clone replaced the pair with one WORD_SWAP file
                n, c = overrides["pair:" + even[0]]
                out.append(f'    <part crc="{c}" name="{n}"/>\n')
                continue
            even = overrides.get(even[0], even)
            odd = overrides.get(odd[0], odd)
            ln = f' offset="0x0" length="0x{p[3]:X}"' if len(p) > 3 else ""
            out.append('    <interleave output="16">\n')
            out.append(f'      <part crc="{odd[1]}" name="{resolve_name(odd[0], odd[1])}"{ln} map="01"/>\n')
            out.append(f'      <part crc="{even[1]}" name="{resolve_name(even[0], even[1])}"{ln} map="10"/>\n')
            out.append('    </interleave>\n')
        elif p[0] == "slice":
            _, n, c, off, ln = p
            n, c = overrides.get(n, (n, c))
            out.append(f'    <part crc="{c}" name="{n}" offset="0x{off:05X}" length="0x{ln:05X}"/>\n')
        elif p[0] == "fill":
            out.append(f'    <part repeat="0x{p[1]:X}">00</part>\n')
        else:
            n, c = overrides.get(p[0], p)
            out.append(f'    <part crc="{c}" name="{resolve_name(n, c)}"/>\n')
    return "".join(out)


def rbf_for_id(game_id):
    """2026-09-13: the 27 Afega-hardware sets (ids 23-43) build into their
    own NMK16_Afega.rbf — gunnail_core with INCLUDE_AFEGA(1)/INCLUDE_NMK(0),
    so the NMK004/protection TLCS-90 cores, the YM2203 and the Seibu/YM3812
    board are elaborated out. Every other id stays on NMK16_Gunnail.rbf."""
    return "NMK16_AfegaMD" if 23 <= game_id <= 43 else "NMK16_GunnailMD"   # rbf files Arcade-NMK16_<X>MD_<date>.rbf (2026-12-03)


def mra(setname, desc, game_line, spec, parent, overrides):
    zips = [setname + ".zip"] + ([parent + ".zip"] if parent else []) + ["nmk004.zip"]
    rbf = rbf_for_id(spec["id"])
    out = []
    out.append(f"""<!--
  {xc(desc)} — NMK16 "{rbf}" rbf (rtl/gunnail/gunnail_core.sv game id {spec['id']}).
  {'Clone of ' + parent + '; files it shares with the parent are looked up in the parent zip.' if parent else 'Parent set.'}

  Transcribed from mame/src/mame/nmk/nmk16.cpp: GAME(... {setname} ...)
  line {game_line}, ROM_START({setname}), its INPUT_PORTS_START DIP tables.
  ROM part order = the core's per-game SDRAM layout (contiguous — the
  loader streams the parts back to back). The nmk_irq timing PROMs are
  fixed at synthesis and not downloaded. Generated by
  tools/gen_gunnail_mra.py.
-->
<misterromdescription>
  <name>{x(desc)}</name>
  <mratimestamp>202609110000</mratimestamp>
  <mameversion>{MAMEVER_BY_SET.get(setname, "0270")}</mameversion>
  <setname>{setname}</setname>
  <year>{spec['year']}</year>
  <manufacturer>{x(spec['manufacturer'])}</manufacturer>
  <category>{x(spec.get("category", "Shooter"))}</category>
  <rbf>{rbf}</rbf>
""")
    if spec["rot"]:
        out.append("\n" + ROTATION_NOTE + "  <rotation>%s</rotation>\n" % ROTATION_TEXT)
    else:
        out.append("  <rotation>horizontal</rotation>\n")
    out.append(f"""
  <!-- DSW1, DSW2 (defaults from the PORT_DIPNAME default values; ids in
       bit-value order, value 0 first), then the game-id byte the core
       selects the board with. -->
  <switches default="{spec['switches']},{spec['id']:02X}">
""")
    for bits, name, ids in spec["dips"]:
        out.append(f'    <dip bits="{bits}" name="{x(name)}" ids="{x(ids)}"/>\n')
    out.append("  </switches>\n\n")
    names, default = BUTTONS_BY_SET.get(setname, BUTTONS)
    out.append(f'  <buttons names="{names}" default="{default}"/>\n\n')
    out.append(f'  <rom index="0" zip="{"|".join(zips)}" md5="none" address="0x30000000">\n')
    for comment, parts in spec["regions"]:
        out.append(f"    <!-- {xc(comment)} -->\n")
        out.append(part_lines(parts, overrides))
    out.append("  </rom>\n")
    out.append(vprom_rom_block(setname, "|".join(zips)))
    out.append("</misterromdescription>\n")
    return "".join(out)


def ioctl_args(setname):
    """mk_ioctl_stream.py arguments for a set's hardware-sim download stream
    (the same layout as the .mra): region offsets from the zip member sizes."""
    import zipfile
    global _RESOLVE
    entry = [e for e in SETS if e[0] == setname][0]
    _, _, _, spec, parent, overrides = entry
    _RESOLVE = (setname, parent)  # parent-name substitution for split clone zips, as in the .mra
    zips = [setname + ".zip"] + ([parent + ".zip"] if parent else []) + ["nmk004.zip"]
    roms = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mame_roms")
    zf = [zipfile.ZipFile(os.path.join(roms, z)) for z in zips]
    def size(name):
        for z in zf:
            if name in z.namelist():
                return z.getinfo(name).file_size
        raise SystemExit(f"{name} not in {zips}")
    args = [f"--zip mame_roms/{z}" for z in zips]
    off = 0
    for comment, parts in spec["regions"]:
        elems, ln = [], 0
        for p in parts:
            if p[0] == "pair":
                even, odd = p[1], p[2]
                if "pair:" + even[0] in overrides:
                    n = overrides["pair:" + even[0]][0]; elems.append(n); ln += size(n); continue
                even = overrides.get(even[0], even); odd = overrides.get(odd[0], odd)
                en, on = resolve_name(even[0], even[1]), resolve_name(odd[0], odd[1])
                if len(p) > 3:
                    elems.append(f"{on}@0x0/0x{p[3]:X}+{en}@0x0/0x{p[3]:X}"); ln += 2 * p[3]
                else:
                    elems.append(f"{on}+{en}"); ln += size(en) + size(on)
            elif p[0] == "slice":
                n = overrides.get(p[1], (p[1], p[2]))[0]
                elems.append(f"{n}@0x{p[3]:X}/0x{p[4]:X}"); ln += p[4]
            elif p[0] == "fill":
                elems.append(f"zero/0x{p[1]:X}"); ln += p[1]
            else:
                n, c = overrides.get(p[0], p); n = resolve_name(n, c); elems.append(n); ln += size(n)
        args.append(f"--region 0x{off:06X}:{','.join(elems)}")
        off += ln
    return " ".join(args)


def sim_roms(setname, outdir):
    """Write the HW_ROMS=0 reference-sim hex files for a set from its zips:
    <set>_maincpu.hex (16-bit words, MAME region order), and byte hex files
    for audiocpu, fgtile, bgtile (+ bg2tile = the second half of an 8bpp
    region), sprites (region order), oki1, oki2. Absent regions get a
    small all-FF file so $readmemh has something to open."""
    import zipfile
    global _RESOLVE
    entry = [e for e in SETS if e[0] == setname][0]
    _, _, _, spec, parent, overrides = entry
    _RESOLVE = (setname, parent)
    roms = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mame_roms")
    zf = [zipfile.ZipFile(os.path.join(roms, z)) for z in [setname + ".zip"] + ([parent + ".zip"] if parent else []) + ["nmk004.zip"]
          if os.path.exists(os.path.join(roms, z))]
    def rd(name, crc):
        name = resolve_name(overrides.get(name, (name, crc))[0], overrides.get(name, (name, crc))[1])
        for z in zf:
            if name in z.namelist():
                return z.read(name)
        raise SystemExit(f"{name} not found for {setname}")
    regions = {}
    for comment, parts in spec["regions"]:
        kind = comment.split(",")[0].split(" ")[0]
        if kind == "Z80" or kind == "NMK004" and "external" in comment: kind = "audiocpu"
        buf = bytearray()
        for p in parts:
            if p[0] == "pair":
                e, o = rd(p[1][0], p[1][1]), rd(p[2][0], p[2][1])
                if len(p) > 3:
                    e, o = e[:p[3]], o[:p[3]]
                b = bytearray(len(e) * 2); b[0::2] = e; b[1::2] = o; buf += b
            elif p[0] == "slice":
                buf += rd(p[1], p[2])[p[3]:p[3] + p[4]]
            elif p[0] == "fill":
                buf += bytes(p[1])
            else:
                buf += rd(p[0], p[1])
        regions[kind] = bytes(buf)
    os.makedirs(outdir, exist_ok=True)
    def wbytes(kind, data):
        with open(os.path.join(outdir, f"{setname}_{kind}.hex"), "w") as f:
            f.write("".join("%02x\n" % b for b in data))
    m = regions["maincpu"]
    with open(os.path.join(outdir, f"{setname}_maincpu.hex"), "w") as f:
        f.write("".join("%02x%02x\n" % (m[i], m[i + 1]) for i in range(0, len(m), 2)))
    for kind in ("audiocpu", "fgtile", "bgtile", "sprites", "oki1", "oki2", "mcu"):
        data = regions.get(kind)
        if data is None:
            if kind == "mcu":
                continue   # only tharrierb has one
            data = bytes([0xFF]) * (0x10000 if kind in ("fgtile", "audiocpu") else 0x1000)
        wbytes(kind, data)
    if spec.get("bg8"):
        b = regions["bgtile"]
        wbytes("bgtile", b[:len(b) // 2])
        wbytes("bg2tile", b[len(b) // 2:])
    elif "bg2tile" in regions:  # strahl-class second tile ROM (strahljbl)
        wbytes("bg2tile", regions["bg2tile"])
    print("wrote", setname, "sim roms to", outdir, {k: hex(len(v)) for k, v in regions.items()})


def main():
    import sys
    global _RESOLVE
    if len(sys.argv) > 2 and sys.argv[1] == "--ioctl":
        print(ioctl_args(sys.argv[2]))
        return
    if len(sys.argv) > 3 and sys.argv[1] == "--simroms":
        sim_roms(sys.argv[2], sys.argv[3])
        return
    for setname, desc, line, spec, parent, overrides in SETS:
        _RESOLVE = (setname, parent)
        # exFAT/FAT (the MiSTer SD card) reject '?' and '/' in file names — the
        # bjtwinp/bjtwinpa .mra files silently failed to copy with MAME's title.
        fname = desc.replace(" / ", " - ").replace("/", "-").replace("?", "") + " [MD].mra"   # [MD] = MiSTer-devel (2026-12-03)
        # Coin-Op Collection ships its own blkheart core under the same two
        # paths (_Arcade/Black Heart.mra, _alternatives/_Black Heart/Black
        # Heart (Japan).mra); a distinct file name keeps both launchers on a
        # card that has both collections (2026-12-02). <name> is unchanged.
        fname = FILENAME_BY_SET.get(setname, fname)
        path = os.path.join(RELEASES, fname)
        with open(path, "w") as f:
            f.write(mra(setname, desc, line, spec, parent, overrides))
        print("wrote", fname)


if __name__ == "__main__":
    main()
