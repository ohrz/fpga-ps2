-------------------------------------------------------------------------------
-- Title      : GS tile stage: 8 pixels of a SPRITE without texture in each clock (PLAN_PERFORMANCE S4 part 2)
-- File       : gs_tile.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-11
-------------------------------------------------------------------------------
-- Description:
-- This unit draws the rectangle of a SPRITE without texture in tiles. A tile is 4 x 2 pixels (x aligned to 4,
-- y aligned to 2). In the 32-bit formats (PSMCT32, PSMCT24, PSMZ32, PSMZ24) the 8 pixels of a tile are 8 words in
-- sequence in the GS memory (the first half or the second half of a GS column). Word k of a tile is the pixel
-- (dx, dy) with k = 4 * (dx / 2) + 2 * dy + (dx mod 2). The tile lane of gs_pcache reads or writes a tile in
-- one clock. In PSMCT16 and PSMCT16S (external tile stream only, generic TT_CT16 of gs_core) a tile has the same
-- 8 words with the same order k, but only one half of each word: the low half for x mod 16 < 8, else the high half
-- (bit 1 of the byte address). The gs_pixel units get this bit and write only their half (byte enables).
-- The unit has 8 gs_pixel units. Each one gets the colour and the Z of the primitive (a SPRITE has one colour
-- and one Z) and the old words of its pixel. Thus the result of each pixel is the result of the pixel path of
-- gs_core. Each pixel of the rectangle is in one tile only, thus the order of the tiles has no effect, if the
-- frame words and the Z words of the primitive are different words (see "Checks").
--
-- Start: i_start is a pulse with the rectangle (i_x0 to i_x1, i_y0 to i_y1, not empty, after the scissor).
-- The values of the primitive (i_frame to i_nz) must be stable from the clock after i_start to o_done.
-- i_en = '0' at i_start: the unit gives o_reject (a pulse) and does nothing. The user sets i_en = '1' only for
-- a frame format and a Z format with 32-bit words and for SCANMSK = 0 or 1.
-- Checks (2 clocks after i_start): the unit gives o_reject, if
--   1. FBW is 0 or the rectangle is wider than the buffer (x1 / 64 >= FBW): two pixels can have the same word.
--   2. The primitive reads or writes Z words (ZTE = 1 and (i_nz = '1' or ZMSK = 0)), and the page range of the
--      frame words touches the page range of the Z words (also modulo 4 MiB).
--   3. The page range has more than 255 pages.
-- After o_reject the user draws the primitive with the pixel path.
-- Run: the unit waits until i_quiet is '1' in 2 clocks in sequence (all word writes of the earlier primitives
-- are in the memory). Then it makes the tiles line pair by line pair, left to right. For each tile:
--   1. Two gs_addr units give the tile address of the frame and of the Z buffer.
--   2. The unit reads the frame tile if i_nf = '1' and the Z tile if i_nz = '1' (the read plan of gs_core).
--   3. The 8 gs_pixel units get the pixels of the tile that are in the rectangle.
--   4. The unit writes the frame tile, if a pixel has a frame write, and the Z tile, if a pixel has a Z write.
-- A tile with 2 reads needs 2 clocks at the read port, a tile with 2 writes needs 2 clocks at the write port.
-- The two ports work in parallel. Credit rule: a tile gets its first read only if the result FIFO has room.
-- Page not on chip (i_tr_miss or i_tw_miss): the unit sends a word read of the page (o_ld_valid, o_ld_addr,
-- i_ld_ready) and waits for the response (i_ld_rsp). Then it repeats the request.
-- End: after the last write the unit waits until i_quiet is '1' in 2 clocks in sequence. Then it gives o_done.
-- o_live is '1' in the run state of an external tile stream (after the wait for i_quiet, until the end state).
-- External tile stream (i_xmode = '1' at i_start, PLAN_PERFORMANCE S5): the tiles come from gs_ttile (i_xt_*),
--   each with a pixel mask and with the colour and the Z of its 8 pixels (word order of the tile). The rectangle
--   at i_start is an area that holds all tiles (the scissor area). The unit does the checks with this area and
--   gives o_reject or o_accept (a pulse). After o_accept it takes tiles until i_xt_end = '1' and all tiles are
--   written. i_xt_end must be '0' while i_xt_valid = '1'. i_rgba and i_z are not used.
-- CHAIN = true (S9a of PLAN_PERFORMANCE): the tiles of the external stream can come from more than one triangle, thus
--   two tiles can have the same address. A tile with reads (i_nf or i_nz) sends its first read request only if no
--   tile before it with the same frame tile address is between its read request and its last write (tile FIFO from
--   tf_po to tf_rq, result FIFO). The frame address gives the position, thus also the Z address. The read then sees
--   the write of the tile before (the write port takes it before the read).
-- TILE_RQ (M14-T1): structure of the read request. All values give the same decisions in the same clocks.
--   0: the address check compares all tiles in the two FIFOs with the tile at tf_rq in the clock of the request.
--   1: as 0, but a launch without a read does not use the address check.
--   2: as 1, and the address check uses a table. Each tile goes through the two FIFOs, thus it has the same slot in
--      each FIFO. The address stage compares the address of a new tile with the last 16 tiles (the slots of tf) and
--      writes the 16 results into mt. pend has a bit for each slot from the read request to the pop of the result.
--      A request needs infl < RFD, thus a slot has at most one tile in work at this time.
-- Copy mode (TCOPY = true and i_cmode = '1' at i_start, not with i_xmode, KNOWLEDGE K256): the rectangle is a SPRITE
--   with a texture that has no CLUT and exactly one texel for each pixel. The pixel (x, y) uses the texel
--   (x + i_sx, y + i_sy) of the texture (TBP0, TBW and PSM of i_tex0). i_sx is a multiple of 4 and i_sy is a
--   multiple of 2, thus the 8 texels of a tile are the 8 words of one tile of the texture (the source tile), with the
--   same order k. This is true for each pair of formats, because all formats have the same order of the 4 x 2 pixels
--   of a tile. The texture format is PSMCT32, PSMCT24, PSMCT16, PSMCT16S or the Z format with the same bits.
--   The colour of a pixel is its texel as RGBA32 (gs_texfn: a 16-bit texel with expand16, the alpha of a texel
--   without alpha bits from TEXA). The alpha is the alpha of the texel if TCC of i_tex0 is 1, else the alpha of
--   i_rgba. The user gives i_cmode only if this is the result of the texture path (TFX = DECAL, or MODULATE with the
--   colour 0x80) and if the primitive does not read or write Z.
--   The unit reads the source tile with the second address unit (the address unit of Z). A tile has two reads if the
--   primitive reads the frame (i_nf) and the source tile is not the frame tile: first the source tile, then the
--   frame tile. Else it has one read. The unit makes the colours when the source tile comes from the memory and
--   keeps them in a register (c_rgba), thus the path into the pixel units starts at a register.
--   No frame read for FBMSK: if FBMSK is the only cause of the frame read (i_nfo = '0') and each byte of the mask
--   of a pixel (16 bits for PSMCT16 and PSMCT16S) is 0x00 or 0xFF, the unit does not read the frame tile. A pixel
--   then writes only the bytes that FBMSK does not protect (byte enables).
--   The user must give a rectangle whose texels do not need the wrap mode. No pixel of the rectangle may read a
--   texel that the primitive writes (overlap rules of gs_core). The source tile can hold other pixels of the
--   rectangle: each pixel writes only the bytes of its half of the word.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_tile is
  generic (
    PIX_SHORT : boolean := false;                              -- generic SHORT of gs_pixel
    CHAIN     : boolean := false;                              -- S9a: address check of the tiles (see above)
    TCOPY     : boolean := false;                              -- K256: copy mode (see above)
    TILE_RQ   : natural range 0 to 2 := 0                      -- M14-T1: structure of the read request (see above)
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start
    i_start    : in  std_logic;
    i_en       : in  std_logic;
    i_x0       : in  std_logic_vector(10 downto 0);
    i_x1       : in  std_logic_vector(10 downto 0);
    i_y0       : in  std_logic_vector(10 downto 0);
    i_y1       : in  std_logic_vector(10 downto 0);
    o_reject   : out std_logic;
    o_done     : out std_logic;
    o_busy     : out std_logic;
    o_live     : out std_logic;                                -- external tile stream after the start wait (ZPRE)
    -- values of the primitive
    i_frame    : in  std_logic_vector(63 downto 0);
    i_zbuf     : in  std_logic_vector(63 downto 0);
    i_test     : in  std_logic_vector(63 downto 0);
    i_alpha    : in  std_logic_vector(63 downto 0);
    i_fba      : in  std_logic;
    i_abe      : in  std_logic;
    i_pabe     : in  std_logic;
    i_colclamp : in  std_logic;
    i_rgba     : in  std_logic_vector(31 downto 0);
    i_z        : in  std_logic_vector(31 downto 0);
    i_nf       : in  std_logic;                                -- the primitive reads the frame word
    i_nz       : in  std_logic;                                -- the primitive reads the Z word
    -- tile lane of the memory
    i_quiet    : in  std_logic;
    o_tr_valid : out std_logic;
    o_tr_sel   : out std_logic;                                -- '0' frame, '1' Z
    o_tr_addr  : out std_logic_vector(16 downto 0);
    i_tr_ready : in  std_logic;
    i_tr_miss  : in  std_logic;
    i_tr_rvalid: in  std_logic;
    i_tr_rdata : in  std_logic_vector(255 downto 0);
    o_tw_valid : out std_logic;
    o_tw_sel   : out std_logic;
    o_tw_addr  : out std_logic_vector(16 downto 0);
    o_tw_data  : out std_logic_vector(255 downto 0);
    o_tw_be    : out std_logic_vector(31 downto 0);
    i_tw_ready : in  std_logic;
    i_tw_miss  : in  std_logic;
    -- page load: a word read through the read port of the core
    o_ld_valid : out std_logic;
    o_ld_addr  : out std_logic_vector(19 downto 0);
    i_ld_ready : in  std_logic;
    i_ld_rsp   : in  std_logic;
    -- counters for the test: tiles and pixels
    o_cnt_tile : out std_logic_vector(31 downto 0);
    o_cnt_pix  : out std_logic_vector(31 downto 0);
    -- external tile stream
    i_xmode    : in  std_logic := '0';
    o_accept   : out std_logic;
    i_xt_valid : in  std_logic := '0';
    o_xt_ready : out std_logic;
    i_xt_x     : in  std_logic_vector(10 downto 0) := (others => '0');
    i_xt_y     : in  std_logic_vector(10 downto 0) := (others => '0');
    i_xt_mask  : in  std_logic_vector(7 downto 0) := (others => '0');
    i_xt_rgba  : in  std_logic_vector(255 downto 0) := (others => '0');
    i_xt_z     : in  std_logic_vector(255 downto 0) := (others => '0');
    i_xt_end   : in  std_logic := '0';
    -- copy mode
    i_cmode    : in  std_logic := '0';
    i_tex0     : in  std_logic_vector(63 downto 0) := (others => '0');
    i_texa     : in  std_logic_vector(63 downto 0) := (others => '0');
    i_sx       : in  std_logic_vector(10 downto 0) := (others => '0');
    i_sy       : in  std_logic_vector(10 downto 0) := (others => '0');
    i_nfo      : in  std_logic := '1'                          -- the primitive reads the frame word for a cause other than FBMSK
  );
end entity gs_tile;

architecture rtl of gs_tile is

  constant TFD : natural := 16;                                -- tile FIFO (from the address stage to the pixel result)
  constant RFD : natural := 16;                                -- result FIFO

  type state_t is (T_IDLE, T_CHK1, T_CHK2, T_WAITQ, T_RUN, T_LDREQ, T_LDWAIT, T_END);
  signal state : state_t := T_IDLE;

  signal x0, x1, y0, y1 : unsigned(10 downto 0) := (others => '0');
  signal en_r     : std_logic := '0';
  signal c_span   : unsigned(12 downto 0) := (others => '0');
  signal c_d      : unsigned(8 downto 0) := (others => '0');
  signal c_wide   : std_logic := '0';
  signal qcnt     : natural range 0 to 2 := 0;

  attribute ram_style : string;

  -- generator
  signal g_run    : std_logic := '0';
  signal gx       : unsigned(10 downto 0) := (others => '0');
  signal gy       : unsigned(10 downto 0) := (others => '0');
  signal emit     : std_logic;
  signal g_mask   : std_logic_vector(7 downto 0);
  signal a_v      : std_logic := '0';
  signal a_mask   : std_logic_vector(7 downto 0) := (others => '0');
  signal fa_addr  : std_logic_vector(21 downto 0);
  signal za_addr  : std_logic_vector(21 downto 0);

  -- tile FIFO: frame tile address, Z tile address, pixel mask
  -- bit 42: bit 1 of the byte address of the frame tile (the half of the words for PSMCT16 and PSMCT16S)
  -- copy mode: bit 43 is the half of the words of the source tile, bit 44 = '1': the source tile is the frame tile
  type tf_t is array (0 to TFD - 1) of std_logic_vector(44 downto 0);
  signal tf       : tf_t := (others => (others => '0'));
  signal tf_wr    : natural range 0 to TFD - 1 := 0;
  signal tf_rq    : natural range 0 to TFD - 1 := 0;           -- next tile for a read request
  signal tf_rs    : natural range 0 to TFD - 1 := 0;           -- next tile for a read response
  signal tf_po    : natural range 0 to TFD - 1 := 0;           -- next tile at the output of the pixel units
  signal tf_cnt   : natural range 0 to TFD := 0;               -- entries from tf_po to tf_wr
  signal rq_cnt   : natural range 0 to TFD := 0;               -- entries from tf_rq to tf_wr
  signal rq_ph    : std_logic := '0';
  signal rs_ph    : std_logic := '0';
  signal hold_f   : std_logic_vector(255 downto 0) := (others => '0');
  signal infl     : natural range 0 to RFD := 0;               -- tiles from the first request to the pop of the result
  signal e_rq     : std_logic_vector(44 downto 0);
  signal e_rs     : std_logic_vector(44 downto 0);
  signal e_rr     : std_logic_vector(44 downto 0);              -- the tile of the read response
  signal e_po     : std_logic_vector(44 downto 0);
  signal cm       : std_logic := '0';                          -- copy mode
  signal lv       : std_logic := '0';                          -- copy mode: launch of a tile with one read (from hold_f)
  signal nz_e     : std_logic;
  signal nf_e     : std_logic;                                 -- the tile reads the frame word
  signal cm_bm    : std_logic := '0';                          -- copy mode: FBMSK with the byte enables, no frame read
  signal bm4      : std_logic_vector(3 downto 0) := "0000";    -- copy mode: the bytes of a word that FBMSK does not protect
  signal both_q   : std_logic;                                 -- the tile at tf_rq has two reads
  signal both_s   : std_logic;                                 -- the tile of the read response has two reads
  signal src_rq   : std_logic;                                 -- the request uses the second address (Z or source tile)
  signal za_psm   : std_logic_vector(5 downto 0);
  signal za_bp    : std_logic_vector(13 downto 0);
  signal za_bw    : std_logic_vector(5 downto 0);
  signal za_x, za_y : std_logic_vector(10 downto 0);
  signal sgx, sgy : unsigned(10 downto 0) := (others => '0');  -- gx + i_sx and gy + i_sy
  type c_rgba_t is array (0 to 7) of std_logic_vector(31 downto 0);
  signal c_rgba   : c_rgba_t := (others => (others => '0'));  -- copy mode: the colours of the source tile
  signal n_rgba   : c_rgba_t;                                  -- copy mode: the colours of the tile at i_tr_rdata
  signal l_half   : std_logic;
  signal both     : std_logic;
  signal reads    : std_logic;
  signal rq_ok    : std_logic;
  signal haz      : std_logic;                                 -- CHAIN: a tile before with the same address is in work
  signal haz_c    : std_logic;                                 -- TILE_RQ < 2: the address check without its enables
  signal haz_t    : std_logic := '0';                          -- TILE_RQ = 2: the address check without its enables
  type mt_t is array (0 to TFD - 1) of std_logic_vector(TFD - 1 downto 0);
  signal mt       : mt_t := (others => (others => '0'));       -- bit s: the tile of slot s before has the same address
  attribute ram_style of mt : signal is "distributed";
  signal pend     : std_logic_vector(TFD - 1 downto 0) := (others => '0');  -- slots with a tile in work
  signal rq_adv   : std_logic;                                 -- tf_rq goes to the next tile
  signal tr_v     : std_logic;
  signal tr_take  : std_logic;
  signal first_rq : std_logic;
  signal direct   : std_logic;                                 -- launch of a tile without a read
  signal launch   : std_logic;
  signal l_mask   : std_logic_vector(7 downto 0);
  signal l_oldf   : std_logic_vector(255 downto 0);
  signal l_oldz   : std_logic_vector(255 downto 0);

  -- pixel units
  signal po_v     : std_logic_vector(7 downto 0);
  signal po_fwe   : std_logic_vector(7 downto 0);
  signal po_zwe   : std_logic_vector(7 downto 0);
  signal po_fd    : std_logic_vector(255 downto 0);
  signal po_zd    : std_logic_vector(255 downto 0);
  signal po_fbe   : std_logic_vector(31 downto 0);
  signal po_zbe   : std_logic_vector(31 downto 0);
  signal r_v      : std_logic;
  signal r_fbe    : std_logic_vector(31 downto 0);
  signal r_zbe    : std_logic_vector(31 downto 0);
  signal r_fany   : std_logic;
  signal r_zany   : std_logic;

  -- result FIFO: flags and addresses, data
  type rfa_t is array (0 to RFD - 1) of std_logic_vector(35 downto 0);
  type rfd_t is array (0 to RFD - 1) of std_logic_vector(287 downto 0);
  signal rf_a     : rfa_t := (others => (others => '0'));
  signal rf_f     : rfd_t := (others => (others => '0'));
  signal rf_z     : rfd_t := (others => (others => '0'));
  attribute ram_style of rf_f : signal is "distributed";
  attribute ram_style of rf_z : signal is "distributed";
  signal rf_wr    : natural range 0 to RFD - 1 := 0;
  signal rf_rd    : natural range 0 to RFD - 1 := 0;
  signal rf_cnt   : natural range 0 to RFD := 0;
  signal h_a      : std_logic_vector(35 downto 0);
  signal h_f      : std_logic_vector(287 downto 0);
  signal h_z      : std_logic_vector(287 downto 0);
  signal w_fdone  : std_logic := '0';
  signal want_f   : std_logic;
  signal want_z   : std_logic;
  signal tw_v     : std_logic;
  signal tw_take  : std_logic;
  signal rf_pop   : std_logic;

  -- page load
  signal tr_pres  : std_logic := '0';
  signal tw_pres  : std_logic := '0';
  signal tr_last  : std_logic_vector(16 downto 0) := (others => '0');
  signal tw_last  : std_logic_vector(16 downto 0) := (others => '0');
  signal ld_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal run      : std_logic;

  signal cnt_tile : unsigned(31 downto 0) := (others => '0');

  -- external tile stream
  signal xm       : std_logic := '0';
  signal emit_x   : std_logic;
  signal ax, ay   : std_logic_vector(10 downto 0);
  signal a_xd     : std_logic_vector(511 downto 0) := (others => '0');
  type xd_t is array (0 to TFD - 1) of std_logic_vector(511 downto 0);
  signal xd       : xd_t := (others => (others => '0'));
  attribute ram_style of xd : signal is "distributed";
  signal xd_h     : std_logic_vector(511 downto 0);
  signal gen_end  : std_logic;
  signal cnt_pix  : unsigned(31 downto 0) := (others => '0');

  function ones (v : std_logic_vector(7 downto 0)) return natural is
    variable n : natural range 0 to 8 := 0;
  begin
    for i in v'range loop
      if v(i) = '1' then n := n + 1; end if;
    end loop;
    return n;
  end function;

begin

  run    <= '1' when state = T_RUN else '0';
  o_busy <= '0' when state = T_IDLE else '1';
  -- The writes of the primitives before the stream are in the memory (T_WAITQ is over). gs_ttile with ZPRE reads
  -- the Z tiles only in this state.
  o_live <= '1' when xm = '1' and (state = T_RUN or state = T_LDREQ or state = T_LDWAIT) else '0';
  o_cnt_tile <= std_logic_vector(cnt_tile);
  o_cnt_pix  <= std_logic_vector(cnt_pix);

  ---------------------------------------------------------------------------
  -- generator: tile origin and pixel mask, then the two tile addresses (1 clock)
  ---------------------------------------------------------------------------
  emit <= '1' when g_run = '1' and run = '1' and tf_cnt < TFD - 2 else '0';
  o_xt_ready <= '1' when xm = '1' and run = '1' and tf_cnt < TFD - 2 else '0';
  emit_x  <= '1' when xm = '1' and run = '1' and tf_cnt < TFD - 2 and i_xt_valid = '1' else '0';
  ax      <= i_xt_x when xm = '1' else std_logic_vector(gx);
  ay      <= i_xt_y when xm = '1' else std_logic_vector(gy);
  xd_h    <= xd(tf_rq) when reads = '0' else xd(tf_rs);
  gen_end <= (i_xt_end and not i_xt_valid) when xm = '1' else not g_run;

  p_mask : process (all)
    variable px : unsigned(10 downto 0);
    variable py : unsigned(10 downto 0);
    variable xi : std_logic_vector(3 downto 0);
    variable yi : std_logic_vector(1 downto 0);
  begin
    for dx in 0 to 3 loop
      px := gx(10 downto 2) & to_unsigned(dx, 2);
      if px >= x0 and px <= x1 then xi(dx) := '1'; else xi(dx) := '0'; end if;
    end loop;
    for dy in 0 to 1 loop
      py := gy(10 downto 1) & to_unsigned(dy, 1);
      if py >= y0 and py <= y1 then yi(dy) := '1'; else yi(dy) := '0'; end if;
    end loop;
    for dx in 0 to 3 loop
      for dy in 0 to 1 loop
        g_mask(4 * (dx / 2) + 2 * dy + (dx mod 2)) <= xi(dx) and yi(dy);
      end loop;
    end loop;
  end process;

  u_fa : entity work.gs_addr
    port map (
      clk => clk, i_valid => '1', i_en => '1',
      i_psm => i_frame(29 downto 24), i_bp => i_frame(8 downto 0) & "00000", i_bw => i_frame(21 downto 16),
      i_x => ax, i_y => ay,
      o_valid => open, o_addr => fa_addr, o_nibble => open, o_size => open);

  -- the second address: the Z tile, or the source tile in the copy mode
  za_psm <= i_tex0(25 downto 20) when cm = '1' else "11" & i_zbuf(27 downto 24);
  za_bp  <= i_tex0(13 downto 0) when cm = '1' else i_zbuf(8 downto 0) & "00000";
  za_bw  <= i_tex0(19 downto 14) when cm = '1' else i_frame(21 downto 16);
  za_x   <= std_logic_vector(sgx) when cm = '1' else ax;
  za_y   <= std_logic_vector(sgy) when cm = '1' else ay;

  u_za : entity work.gs_addr
    port map (
      clk => clk, i_valid => '1', i_en => '1',
      i_psm => za_psm, i_bp => za_bp, i_bw => za_bw,
      i_x => za_x, i_y => za_y,
      o_valid => open, o_addr => za_addr, o_nibble => open, o_size => open);

  ---------------------------------------------------------------------------
  -- read requests and responses, launch of the pixel units
  ---------------------------------------------------------------------------
  e_rq   <= tf(tf_rq);
  e_rs   <= tf(tf_rs);
  e_po   <= tf(tf_po);
  nz_e   <= i_nz or cm;
  both   <= i_nf and i_nz;
  nf_e   <= i_nf and not cm_bm;
  both_q <= nf_e and nz_e and not e_rq(44);
  e_rr   <= tf((tf_rs + 1) mod TFD) when lv = '1' else tf(tf_rs);
  both_s <= nf_e and nz_e and not e_rr(44);
  reads  <= nf_e or nz_e;
  rq_ok  <= '1' when rq_cnt /= 0 and (rq_ph = '1' or (infl < RFD and haz = '0')) else '0';

  -- CHAIN: address check of the tile at tf_rq (only for a tile with reads)
  haz <= haz_c and xm and reads when TILE_RQ < 2 else haz_t and xm and reads;
  g_nohaz : if not CHAIN or TILE_RQ = 2 generate
    haz_c <= '0';
  end generate g_nohaz;
  g_haz : if CHAIN and TILE_RQ < 2 generate
    p_haz : process (all)
      variable h : std_logic;
      variable nt : natural range 0 to TFD;
    begin
      h := '0';
      nt := tf_cnt - rq_cnt;                                   -- tiles from tf_po to tf_rq
      for i in 0 to TFD - 1 loop
        if i < nt and tf((tf_po + i) mod TFD)(41 downto 25) = e_rq(41 downto 25) then h := '1'; end if;
      end loop;
      for j in 0 to RFD - 1 loop
        if j < rf_cnt and rf_a((rf_rd + j) mod RFD)(33 downto 17) = e_rq(41 downto 25) then h := '1'; end if;
      end loop;
      haz_c <= h;
    end process p_haz;
  end generate g_haz;
  g_mt : if CHAIN and TILE_RQ = 2 generate
    haz_t <= or (mt(tf_rq) and pend);

    p_mt : process (clk)
    begin
      if rising_edge(clk) then
        if a_v = '1' then
          for s in 0 to TFD - 1 loop
            if tf(s)(41 downto 25) = fa_addr(21 downto 5) then mt(tf_wr)(s) <= '1'; else mt(tf_wr)(s) <= '0'; end if;
          end loop;
        end if;
        if rf_pop = '1' then
          pend(rf_rd) <= '0';
        end if;
        if rq_adv = '1' then
          pend(tf_rq) <= '1';
        end if;
        if rst = '1' then
          pend <= (others => '0');
        end if;
      end if;
    end process p_mt;
  end generate g_mt;

  tr_v   <= rq_ok and reads and run;
  o_tr_valid <= tr_v;
  -- copy mode: the source tile first, then the frame tile. One read: the frame tile if it is the source tile.
  src_rq <= (not i_nf or rq_ph) when cm = '0' else
            ((both_q and not rq_ph) or (not both_q and (not e_rq(44) or not nf_e)));
  o_tr_sel   <= src_rq;
  o_tr_addr  <= e_rq(24 downto 8) when src_rq = '1' else e_rq(41 downto 25);
  tr_take  <= tr_v and i_tr_ready;
  first_rq <= (tr_take and not rq_ph) or direct;
  g_dir0 : if TILE_RQ = 0 generate
    direct <= rq_ok and not reads and run;
  end generate g_dir0;
  -- haz is '0' for a tile without a read
  g_dir1 : if TILE_RQ > 0 generate
    direct <= '1' when reads = '0' and run = '1' and rq_cnt /= 0 and (rq_ph = '1' or infl < RFD) else '0';
  end generate g_dir1;
  rq_adv   <= direct or (tr_take and not (both_q and not rq_ph));
  launch   <= direct or lv or (i_tr_rvalid and both_s and rs_ph) or (i_tr_rvalid and not both_s and not cm);
  l_mask   <= e_rq(7 downto 0) when reads = '0' else e_rs(7 downto 0);
  l_half   <= e_rq(42) when reads = '0' else e_rs(42);
  l_oldf   <= (others => '0') when nf_e = '0' else
              i_tr_rdata when (cm = '1' and lv = '0') or (cm = '0' and both = '0') else hold_f;
  l_oldz   <= i_tr_rdata when i_nz = '1' else (others => '0');
  -- copy mode: the colour of each pixel is its texel in the source tile as RGBA32 (the rules of gs_texfn). e_rr is
  -- the tile of the response, bit 43 is the half of its words.
  p_copy : process (all)
    variable w : std_logic_vector(31 downto 0);
    variable t : std_logic_vector(15 downto 0);
    variable a : std_logic_vector(7 downto 0);
  begin
    for k in 0 to 7 loop
      w := i_tr_rdata(32 * k + 31 downto 32 * k);
      if e_rr(43) = '1' then t := w(31 downto 16); else t := w(15 downto 0); end if;
      if i_tex0(21) = '1' then
        -- 16 bits
        if t(15) = '1' then
          a := i_texa(39 downto 32);
        elsif i_texa(15) = '1' and t(14 downto 0) = (14 downto 0 => '0') then
          a := (others => '0');
        else
          a := i_texa(7 downto 0);
        end if;
        n_rgba(k) <= a & t(14 downto 10) & "000" & t(9 downto 5) & "000" & t(4 downto 0) & "000";
      else
        if i_tex0(20) = '0' then
          a := w(31 downto 24);                                -- 32 bits
        elsif i_texa(15) = '1' and w(23 downto 0) = x"000000" then
          a := (others => '0');                                -- 24 bits, AEM
        else
          a := i_texa(7 downto 0);                             -- 24 bits: TA0
        end if;
        n_rgba(k) <= a & w(23 downto 0);
      end if;
      if i_tex0(34) = '0' then
        n_rgba(k)(31 downto 24) <= i_rgba(31 downto 24);
      end if;
    end loop;
  end process;

  g_pix : for k in 0 to 7 generate
    signal iv  : std_logic;
    signal fbe : std_logic_vector(3 downto 0);
    signal zbe : std_logic_vector(3 downto 0);
    signal prgba, pz : std_logic_vector(31 downto 0);
  begin
    prgba <= xd_h(32 * k + 31 downto 32 * k) when xm = '1' else c_rgba(k) when cm = '1' else i_rgba;
    pz    <= xd_h(256 + 32 * k + 31 downto 256 + 32 * k) when xm = '1' else i_z;
    iv <= launch and l_mask(k);
    u_pix : entity work.gs_pixel
      generic map (SHORT => PIX_SHORT)
      port map (
        clk        => clk,
        i_valid    => iv,
        i_rgba     => prgba,
        i_f        => (others => '0'),
        i_z        => pz,
        i_old_fb   => l_oldf(32 * k + 31 downto 32 * k),
        i_old_z    => l_oldz(32 * k + 31 downto 32 * k),
        i_fb_addr1 => l_half,
        i_z_addr1  => '0',
        i_fpsm     => i_frame(29 downto 24),
        i_fbmsk    => i_frame(63 downto 32),
        i_zpsm     => i_zbuf(27 downto 24),
        i_zmsk     => i_zbuf(32),
        i_ate      => i_test(0),
        i_atst     => i_test(3 downto 1),
        i_aref     => i_test(11 downto 4),
        i_afail    => i_test(13 downto 12),
        i_date     => i_test(14),
        i_datm     => i_test(15),
        i_zte      => i_test(16),
        i_ztst     => i_test(18 downto 17),
        i_abe      => i_abe,
        i_a_sel    => i_alpha(1 downto 0),
        i_b_sel    => i_alpha(3 downto 2),
        i_c_sel    => i_alpha(5 downto 4),
        i_d_sel    => i_alpha(7 downto 6),
        i_fix      => i_alpha(39 downto 32),
        i_pabe     => i_pabe,
        i_fba      => i_fba,
        i_colclamp => i_colclamp,
        i_fge      => '0',
        i_fogcol   => (others => '0'),
        o_valid    => po_v(k),
        o_fb_we    => po_fwe(k),
        o_fb_data  => po_fd(32 * k + 31 downto 32 * k),
        o_fb_be    => fbe,
        o_z_we     => po_zwe(k),
        o_z_data   => po_zd(32 * k + 31 downto 32 * k),
        o_z_be     => zbe
      );
    po_fbe(4 * k + 3 downto 4 * k) <= "0000" when (po_v(k) = '0' or po_fwe(k) = '0') else
                                      fbe and bm4 when cm_bm = '1' else fbe;
    po_zbe(4 * k + 3 downto 4 * k) <= zbe when (po_v(k) = '1' and po_zwe(k) = '1') else "0000";
  end generate g_pix;

  r_v    <= '1' when (po_v(0) = '1' or po_v(1) = '1' or po_v(2) = '1' or po_v(3) = '1' or
                      po_v(4) = '1' or po_v(5) = '1' or po_v(6) = '1' or po_v(7) = '1') else '0';
  r_fbe  <= po_fbe;
  r_zbe  <= po_zbe;
  r_fany <= '1' when po_fbe /= x"00000000" else '0';
  r_zany <= '1' when po_zbe /= x"00000000" else '0';

  ---------------------------------------------------------------------------
  -- result FIFO and the writes
  ---------------------------------------------------------------------------
  h_a     <= rf_a(rf_rd);
  h_f     <= rf_f(rf_rd);
  h_z     <= rf_z(rf_rd);
  want_f  <= h_a(35) and not w_fdone;
  want_z  <= h_a(34);
  tw_v    <= '1' when rf_cnt /= 0 and (want_f = '1' or want_z = '1') and run = '1' else '0';
  o_tw_valid <= tw_v;
  o_tw_sel   <= not want_f;
  o_tw_addr  <= h_a(33 downto 17) when want_f = '1' else h_a(16 downto 0);
  o_tw_data  <= h_f(255 downto 0) when want_f = '1' else h_z(255 downto 0);
  o_tw_be    <= h_f(287 downto 256) when want_f = '1' else h_z(287 downto 256);
  tw_take <= tw_v and i_tw_ready;
  rf_pop  <= '1' when rf_cnt /= 0 and run = '1' and
                      ((want_f = '0' and want_z = '0') or (tw_take = '1' and not (want_f = '1' and want_z = '1'))) else '0';

  o_ld_valid <= '1' when state = T_LDREQ else '0';
  o_ld_addr  <= ld_addr;

  -- synthesis translate_off
  -- TILE_RQ: the decisions of the request are the decisions of TILE_RQ = 0
  g_chk : if TILE_RQ > 0 generate
    p_chk : process (clk)
      variable ht, hr : std_logic;
      variable hz, ok : std_logic;
      variable s_d, s_t, s_r, s_w : boolean := false;
      variable np : natural;
    begin
      if rising_edge(clk) and rst = '0' then
        ht := '0'; hr := '0';
        for i in 0 to TFD - 1 loop
          if i < tf_cnt - rq_cnt and tf((tf_po + i) mod TFD)(41 downto 25) = e_rq(41 downto 25) then ht := '1'; end if;
        end loop;
        for j in 0 to RFD - 1 loop
          if j < rf_cnt and rf_a((rf_rd + j) mod RFD)(33 downto 17) = e_rq(41 downto 25) then hr := '1'; end if;
        end loop;
        hz := '0';
        if CHAIN then hz := (ht or hr) and xm and reads; end if;
        ok := '0';
        if rq_cnt /= 0 and (rq_ph = '1' or (infl < RFD and hz = '0')) then ok := '1'; end if;
        assert rq_ok = ok report "gs_tile: TILE_RQ changes the read request" severity failure;
        assert direct = (ok and not reads and run) report "gs_tile: TILE_RQ changes the launch without a read" severity failure;
        assert tf_wr = (rf_wr + tf_cnt) mod TFD and tf_po = rf_wr
          report "gs_tile: a tile has two different slots" severity failure;
        if CHAIN and TILE_RQ = 2 then
          np := 0;
          for i in pend'range loop
            if pend(i) = '1' then np := np + 1; end if;
          end loop;
          assert np = tf_cnt - rq_cnt + rf_cnt report "gs_tile: wrong number of tiles in work" severity failure;
        end if;
        -- coverage: a note for the first clock of each case
        if direct = '1' and not s_d then s_d := true; report "gs_tile: covered: launch without a read"; end if;
        if hz = '1' and rq_cnt /= 0 and ht = '1' and not s_t then s_t := true; report "gs_tile: covered: wait for a tile FIFO entry"; end if;
        if hz = '1' and rq_cnt /= 0 and hr = '1' and not s_r then s_r := true; report "gs_tile: covered: wait for a result FIFO entry"; end if;
        if infl = RFD and rq_cnt /= 0 and not s_w then s_w := true; report "gs_tile: covered: result FIFO reserved"; end if;
      end if;
    end process p_chk;
  end generate g_chk;
  -- synthesis translate_on

  p_main : process (clk)
    variable n_tf, n_rq : natural range 0 to TFD;
    variable n_in, n_rf : natural range 0 to RFD;
    variable span : unsigned(12 downto 0);
    variable dn   : unsigned(9 downto 0);
  begin
    if rising_edge(clk) then
      o_reject <= '0';
      o_accept <= '0';
      o_done   <= '0';
      n_tf := tf_cnt;
      n_rq := rq_cnt;
      n_in := infl;
      n_rf := rf_cnt;

      -- generator
      a_v    <= emit or emit_x;
      if xm = '1' then
        a_mask <= i_xt_mask;
      else
        a_mask <= g_mask;
      end if;
      a_xd   <= i_xt_z & i_xt_rgba;
      if emit = '1' then
        if gx(10 downto 2) = x1(10 downto 2) then
          gx  <= x0(10 downto 2) & "00";
          sgx <= (x0(10 downto 2) & "00") + unsigned(i_sx);
          if gy(10 downto 1) = y1(10 downto 1) then
            g_run <= '0';
          else
            gy  <= gy + 2;
            sgy <= sgy + 2;
          end if;
        else
          gx  <= gx + 4;
          sgx <= sgx + 4;
        end if;
      end if;
      if a_v = '1' then
        -- synthesis translate_off
        assert fa_addr(4 downto 2) = "000" and fa_addr(0) = '0' and (za_addr(4 downto 0) = "00000" or i_test(16) = '0' or cm = '1')
          report "gs_tile: a tile address is not aligned" severity failure;
        assert cm = '0' or (za_addr(4 downto 2) = "000" and za_addr(0) = '0' and i_nz = '0')
          report "gs_tile: copy mode with a source tile that is not aligned, or with a Z read" severity failure;
        -- synthesis translate_on
        if cm = '1' and fa_addr(21 downto 5) = za_addr(21 downto 5) then
          tf(tf_wr) <= '1' & za_addr(1) & fa_addr(1) & fa_addr(21 downto 5) & za_addr(21 downto 5) & a_mask;
        else
          tf(tf_wr) <= '0' & (za_addr(1) and cm) & fa_addr(1) & fa_addr(21 downto 5) & za_addr(21 downto 5) & a_mask;
        end if;
        xd(tf_wr) <= a_xd;
        tf_wr <= (tf_wr + 1) mod TFD;
        n_tf  := n_tf + 1;
        n_rq  := n_rq + 1;
        cnt_tile <= cnt_tile + 1;
        cnt_pix  <= cnt_pix + ones(a_mask);
      end if;

      -- read requests
      if tr_take = '1' then
        if both_q = '1' and rq_ph = '0' then
          rq_ph <= '1';
        else
          rq_ph <= '0';
          tf_rq <= (tf_rq + 1) mod TFD;
          n_rq  := n_rq - 1;
        end if;
      end if;
      if direct = '1' then
        tf_rq <= (tf_rq + 1) mod TFD;
        n_rq  := n_rq - 1;
      end if;
      if first_rq = '1' then
        n_in := n_in + 1;
      end if;
      -- read responses
      lv <= '0';
      if i_tr_rvalid = '1' then
        if both_s = '1' and rs_ph = '0' then
          hold_f <= i_tr_rdata;
          c_rgba <= n_rgba;
          rs_ph  <= '1';
        else
          rs_ph <= '0';
          -- copy mode, one read: the tile goes into the register and the pixel units start in the next clock
          if cm = '1' and both_s = '0' then
            hold_f <= i_tr_rdata;
            c_rgba <= n_rgba;
            lv     <= '1';
          end if;
        end if;
      end if;
      -- tf_rs follows each launch (also a launch without a read)
      if launch = '1' then
        tf_rs <= (tf_rs + 1) mod TFD;
      end if;

      -- result of the pixel units
      if r_v = '1' then
        rf_a(rf_wr) <= r_fany & r_zany & e_po(41 downto 25) & e_po(24 downto 8);
        rf_f(rf_wr) <= r_fbe & po_fd;
        rf_z(rf_wr) <= r_zbe & po_zd;
        rf_wr <= (rf_wr + 1) mod RFD;
        n_rf  := n_rf + 1;
        tf_po <= (tf_po + 1) mod TFD;
        n_tf  := n_tf - 1;
      end if;
      -- writes
      if tw_take = '1' and want_f = '1' and want_z = '1' then
        w_fdone <= '1';
      end if;
      if rf_pop = '1' then
        w_fdone <= '0';
        rf_rd <= (rf_rd + 1) mod RFD;
        n_rf  := n_rf - 1;
        n_in  := n_in - 1;
      end if;
      tf_cnt <= n_tf;
      rq_cnt <= n_rq;
      infl   <= n_in;
      rf_cnt <= n_rf;

      -- the requests of the clock before (for the miss flags)
      tr_pres <= tr_v;
      tr_last <= o_tr_addr;
      tw_pres <= tw_v;
      tw_last <= o_tw_addr;

      if i_quiet = '1' then
        if qcnt < 2 then qcnt <= qcnt + 1; end if;
      else
        qcnt <= 0;
      end if;

      case state is
        when T_IDLE =>
          if i_start = '1' then
            x0 <= unsigned(i_x0); x1 <= unsigned(i_x1); y0 <= unsigned(i_y0); y1 <= unsigned(i_y1);
            en_r  <= i_en;
            xm    <= i_xmode;
            if TCOPY and i_xmode = '0' then cm <= i_cmode; else cm <= '0'; end if;
            state <= T_CHK1;
          end if;

        when T_CHK1 =>
          -- page offset of a pixel: (y / 32) * FBW + x / 64 (the same for the frame and for the Z buffer)
          span := resize((y1(10 downto 5) - y0(10 downto 5)) * unsigned(i_frame(21 downto 16)), 13) +
                  resize(x1(10 downto 6) - x0(10 downto 6), 13);
          c_span <= span;
          c_d    <= unsigned(i_zbuf(8 downto 0)) - unsigned(i_frame(8 downto 0));
          -- copy mode: the 16-bit mask of FBMSK is A (bit 31), B (23 to 19), G (15 to 11), R (7 to 3)
          cm_bm <= '0';
          if i_frame(25) = '1' then
            if cm = '1' and i_nfo = '0' and
               (i_frame(45 downto 43) & i_frame(39 downto 35) = "00000000" or i_frame(45 downto 43) & i_frame(39 downto 35) = "11111111") and
               (i_frame(63) & i_frame(55 downto 51) & i_frame(47 downto 46) = "00000000" or
                i_frame(63) & i_frame(55 downto 51) & i_frame(47 downto 46) = "11111111") then
              cm_bm <= '1';
            end if;
            bm4 <= not (i_frame(63) & i_frame(35) & i_frame(63) & i_frame(35));
          else
            -- PSMCT32 and PSMCT24 (the pixel unit does not write byte 3 of PSMCT24)
            if cm = '1' and i_nfo = '0' and
               (i_frame(39 downto 32) = x"00" or i_frame(39 downto 32) = x"FF") and
               (i_frame(47 downto 40) = x"00" or i_frame(47 downto 40) = x"FF") and
               (i_frame(55 downto 48) = x"00" or i_frame(55 downto 48) = x"FF") and
               (i_frame(63 downto 56) = x"00" or i_frame(63 downto 56) = x"FF" or i_frame(24) = '1') then
              cm_bm <= '1';
            end if;
            bm4 <= not (i_frame(63) & i_frame(55) & i_frame(47) & i_frame(39));
          end if;
          if unsigned(i_frame(21 downto 16)) = 0 or resize(x1(10 downto 6), 6) >= unsigned(i_frame(21 downto 16)) then
            c_wide <= '1';
          else
            c_wide <= '0';
          end if;
          state <= T_CHK2;

        when T_CHK2 =>
          dn := to_unsigned(512, 10) - resize(c_d, 10);
          if en_r = '0' or c_wide = '1' or c_span > 255 or
             (i_test(16) = '1' and (i_nz = '1' or i_zbuf(32) = '0') and
              (resize(c_d, 13) <= c_span or resize(dn, 13) <= c_span)) then
            o_reject <= '1';
            state    <= T_IDLE;
          else
            gx    <= x0(10 downto 2) & "00";
            gy    <= y0(10 downto 1) & '0';
            sgx   <= (x0(10 downto 2) & "00") + unsigned(i_sx);
            sgy   <= (y0(10 downto 1) & '0') + unsigned(i_sy);
            g_run <= not xm;
            o_accept <= '1';
            qcnt  <= 0;
            state <= T_WAITQ;
          end if;

        when T_WAITQ =>
          if qcnt = 2 and i_quiet = '1' then
            state <= T_RUN;
          end if;

        when T_RUN =>
          if tr_pres = '1' and i_tr_miss = '1' then
            ld_addr <= tr_last & "000";
            state   <= T_LDREQ;
          elsif tw_pres = '1' and i_tw_miss = '1' then
            ld_addr <= tw_last & "000";
            state   <= T_LDREQ;
          elsif gen_end = '1' and a_v = '0' and tf_cnt = 0 and rf_cnt = 0 and r_v = '0' then
            qcnt  <= 0;
            state <= T_END;
          end if;

        when T_LDREQ =>
          if i_ld_ready = '1' then
            state <= T_LDWAIT;
          end if;

        when T_LDWAIT =>
          if i_ld_rsp = '1' then
            state <= T_RUN;
          end if;

        when T_END =>
          if qcnt = 2 and i_quiet = '1' then
            o_done <= '1';
            state  <= T_IDLE;
          end if;
      end case;

      if rst = '1' then
        state   <= T_IDLE;
        g_run   <= '0';
        a_v     <= '0';
        tf_wr   <= 0; tf_rq <= 0; tf_rs <= 0; tf_po <= 0; tf_cnt <= 0; rq_cnt <= 0;
        rq_ph   <= '0'; rs_ph <= '0';
        lv      <= '0'; cm <= '0'; cm_bm <= '0';
        infl    <= 0;
        rf_wr   <= 0; rf_rd <= 0; rf_cnt <= 0;
        w_fdone <= '0';
        tr_pres <= '0'; tw_pres <= '0';
        qcnt    <= 0;
        o_reject <= '0';
        o_accept <= '0';
        o_done   <= '0';
        cnt_tile <= (others => '0');
        cnt_pix  <= (others => '0');
      end if;
    end if;
  end process;

end architecture rtl;
