-------------------------------------------------------------------------------
-- Title      : GS tile source of the textured triangle: 2 pixels in each clock (PLAN_PERFORMANCE S5)
-- File       : gs_ttile.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-11
-------------------------------------------------------------------------------
-- Description:
-- The unit is between gs_tri_dda (tile mode) and gs_tile (external tile stream). It gives each tile of a
-- TRIANGLE with the bilinear filter with the colour and the Z of its pixels.
-- Flow:
--   1. A tile record comes from gs_tri_dda (i_tr_*): tile origin and one mask bit for each of the 8
--      positions (lane j is the position x + j mod 4, y + j / 4).
--   2. The unit sends the pixels of the record as groups of 1 to LANES pixels, one group in each clock. The
--      group has the lowest positions of the record that are not sent. Path k gets the pixel k of the group.
--   3. Each path has a gs_dda_eval unit (colour, Z, texture coordinate) and a gs_texlane unit (texture colour).
--      A path gives its results in the order of its pixels.
--   4. The unit collects the groups of a record. After the last group it gives the tile to gs_tile (o_xt_*).
--      o_xt_mask, o_xt_rgba and o_xt_z use the word order of gs_tile: the position (dx, dy) is the word
--      4 * (dx / 2) + 2 * dy + (dx mod 2).
-- Flow control: the unit sends a group only if fewer than CRED groups are between step 2 and step 4.
-- End: i_fin = '1' tells that gs_tri_dda gave all records. o_xt_end is '1' when i_fin = '1' and the unit
--   is empty. gs_core sets i_fin to '0' before the next triangle.
-- i_tme = '0' (a triangle without texture): the colour of gs_dda_eval is the colour of the pixel. The lanes get
--   no sample.
-- The planes (i_pl_*), i_minx, i_miny, i_fst, i_tme, i_tw, i_th, i_ctx, i_tex0 and i_clamp must be stable while the
-- unit is not empty.
-- CHAIN = true (S9a of PLAN_PERFORMANCE): the records of the next triangle can come while the unit is not empty.
--   i_pnew = '1' (a pulse at the start of gs_tri_dda, or at o_swap of its setup pipe) marks the next record as the
--   first record of a triangle. The
--   unit keeps a copy of the planes, i_minx, i_miny, i_fst, i_tw and i_th for gs_dda_eval. It loads the copy before
--   the first group of the marked record, after the last group of the triangle before has left gs_dda_eval. Thus
--   the values on i_pl_* etc. must be stable only from i_pnew to the first group of the record. i_fin is '1' only
--   after the last record of the last triangle. i_tme, i_lin, i_clut, i_ctx, i_tex0 and i_clamp must be stable
--   while the unit is not empty (gs_core starts a chain only for triangles with the same context).
--   CP_EARLY = true (KNOWLEDGE K239): gs_dda_eval uses the planes, i_minx and i_miny only in its stages 1 to 4. It
--   uses i_fst, i_tw and i_th also in its later stages. Thus the copy loads when no group is in the stages 1 to 4,
--   if i_fst, i_tw and i_th are equal to the values of the triangle before. If they are not equal, the copy waits
--   for the last group as before.
--   o_empty = '1': no record and no group is in the unit. o_cwait = '1': a copy is not loaded. gs_core starts the
--   next triangle only if o_cwait = '0' (the values on i_pl_* etc. then change). The register port, the fill ports and the coherence port go to the gs_texlane
-- units (see gs_texlane). Lane k has the fill port bits k.
-------------------------------------------------------------------------------
-- ZPRE = true (early Z test, KNOWLEDGE K263, needs CHAIN): a queue of QD records is between i_tr_* and the issue
--   step. For each record in the queue the unit reads the Z tile (o_zr_*, the tile read port of gs_pcache through
--   gs_core) and computes an upper bound of the Z of its 8 positions from the Z plane: the plane at the lowest
--   position in the box plus max(0, 3 DX) plus max(0, DY), clamped as in gs_dda_eval and to the largest value of
--   the Z format. If the bound fails the Z test (ZTST GEQUAL: bound < old Z, GREATER: bound <= old Z) against the
--   old Z of each pixel of the record, no pixel of the record can pass. The record then does not go to the issue
--   step: it uses no lane and no gs_tile clock.
--   The test is conservative also if the Z read is not the newest value: in a tile chain with ZTST GEQUAL or GREATER
--   each Z write makes the Z of its pixel larger, thus an old value is smaller or equal. gs_core gives i_zp_en only
--   if the chain has these tests and gs_tile is in its run state (the writes of the primitives before the chain are
--   in the memory).
--   The reads use their own page register in gs_pcache (o_tir_sel2 of gs_core), thus they do not change the page
--   registers of gs_tile. gs_tile has the priority on the port. A request whose record left the queue stops.
--   The requests go through a FIFO of 2 entries: the ready of the port does not control the address unit (timing).
--   The bits 3 downto 0 of the number of a record are its place in the queue. A reset (also the CSR RESET of a game)
--   sets both to zero.
--   The head of the queue waits for the result of its read if the port took the request (the result comes after a
--   fixed time, at most 12 clocks of wait). A record without a request goes to the issue step as without ZPRE.
--   The first record of a triangle always goes to the issue step (it loads the copy of the planes). A read with a
--   page miss gives no result.
--   The bound uses the planes on i_pl_* at the clock where the unit takes the record. These are the planes of the
--   triangle of the record, because gs_tri_dda changes the planes only after the last record of a triangle.
--   o_cwait is '1' while a first record is in the queue, thus gs_tri_dda keeps the planes until the copy is loaded.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_ttile is
  generic (
    TEX_COMPACT : boolean := true;
    LIN_FIXED   : boolean := true;
    LANES       : positive := 2;                      -- number of pixel paths: 2 or 4
    CHAIN       : boolean := false;                   -- S9a: a copy of the planes, the next triangle can come early
    CP_EARLY    : boolean := false;                   -- K239 (needs CHAIN): the copy loads after stage 4 of gs_dda_eval
    SET_BITS    : natural range 2 to 7 := 5;          -- 2 ** SET_BITS sets of the cache of each texture lane (K175)
    PREF        : boolean := false;                   -- true: prefetch in the cache of each texture lane (K182)
    LOOK        : natural := 0;                       -- look ahead quads of each texture lane (gs_texlane, K183)
    SBUF        : boolean := false;                   -- line buffer of each texture lane (gs_texlane, needs LOOK > 0)
    ZPRE        : boolean := false;                   -- early Z test of each record (see above, needs CHAIN)
    ZPART       : boolean := false                    -- remove hidden pixels from a mixed record
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;
    -- tile records of gs_tri_dda
    i_tr_valid  : in  std_logic;
    o_tr_ready  : out std_logic;
    i_tr_x      : in  std_logic_vector(10 downto 0);
    i_tr_y      : in  std_logic_vector(10 downto 0);
    i_tr_mask   : in  std_logic_vector(7 downto 0);
    i_fin       : in  std_logic;
    i_pnew      : in  std_logic := '0';               -- CHAIN: the next record is the first record of a triangle
    o_empty     : out std_logic;
    o_cwait     : out std_logic;
    -- planes of gs_tri_dda
    i_pl_o      : in  std_logic_vector(415 downto 0);
    i_pl_dx     : in  std_logic_vector(415 downto 0);
    i_pl_dy     : in  std_logic_vector(415 downto 0);
    i_minx      : in  std_logic_vector(10 downto 0);
    i_miny      : in  std_logic_vector(10 downto 0);
    i_fst       : in  std_logic;
    i_tme       : in  std_logic := '1';                -- '0': a triangle without texture, the lanes are not used
    i_lin       : in  std_logic := '1';                -- '1' bilinear filter, '0' nearest filter
    i_clut      : in  std_logic := '1';                -- '1': i_mem_data is a CLUT word of the load of gs_core
    i_tw        : in  std_logic_vector(3 downto 0);
    i_th        : in  std_logic_vector(3 downto 0);
    -- texture: registers and values of the primitive
    i_reg_we    : in  std_logic;
    i_reg_addr  : in  std_logic_vector(7 downto 0);
    i_reg_data  : in  std_logic_vector(63 downto 0);
    i_mem_data  : in  std_logic_vector(31 downto 0);
    o_ready     : out std_logic_vector(LANES - 1 downto 0);
    o_mem_valid : out std_logic_vector(LANES - 1 downto 0);
    i_ctx       : in  std_logic;
    i_tex0      : in  std_logic_vector(63 downto 0);
    i_clamp     : in  std_logic_vector(63 downto 0);
    -- fill ports of the lanes (lane k has the address bits 20 * k + 19 to 20 * k)
    o_fl_valid  : out std_logic_vector(LANES - 1 downto 0);
    o_fl_addr   : out std_logic_vector(20 * LANES - 1 downto 0);
    i_fl_ready  : in  std_logic_vector(LANES - 1 downto 0);
    i_fl_rsp    : in  std_logic_vector(LANES - 1 downto 0);
    i_fl_data   : in  std_logic_vector(511 downto 0);
    -- coherence of the texture caches
    i_wr_valid  : in  std_logic;
    i_wr_addr   : in  std_logic_vector(19 downto 0);
    i_wr2_valid : in  std_logic;
    i_wr2_addr  : in  std_logic_vector(19 downto 0);
    i_inval     : in  std_logic;
    -- tile stream to gs_tile
    o_xt_valid  : out std_logic;
    i_xt_ready  : in  std_logic;
    o_xt_x      : out std_logic_vector(10 downto 0);
    o_xt_y      : out std_logic_vector(10 downto 0);
    o_xt_mask   : out std_logic_vector(7 downto 0);
    o_xt_rgba   : out std_logic_vector(255 downto 0);
    o_xt_z      : out std_logic_vector(255 downto 0);
    o_xt_end    : out std_logic;
    -- events for counters: a group, a cache fill, a clock with a sample that waits in a cache
    o_ev_pair   : out std_logic;
    o_ev_fill   : out std_logic_vector(LANES - 1 downto 0);
    o_ev_wait   : out std_logic_vector(LANES - 1 downto 0);
    -- ZPRE: values of the chain (stable while i_zp_en = '1') and the Z tile reads
    i_zp_en     : in  std_logic := '0';                -- '1': the unit can read the Z tiles (see the header)
    i_zp_gt     : in  std_logic := '0';                -- '1' ZTST GREATER, '0' GEQUAL
    i_zp_z24    : in  std_logic := '0';                -- '1' PSMZ24, '0' PSMZ32
    i_zp_psm    : in  std_logic_vector(5 downto 0) := (others => '0');    -- gs_addr values of the Z buffer
    i_zp_bp     : in  std_logic_vector(13 downto 0) := (others => '0');
    i_zp_bw     : in  std_logic_vector(5 downto 0) := (others => '0');
    o_zr_valid  : out std_logic;                       -- read request of the Z tile (tile address, word bits 19..3)
    o_zr_addr   : out std_logic_vector(16 downto 0);
    i_zr_ready  : in  std_logic := '0';
    i_zr_miss   : in  std_logic := '0';                -- the request of the clock before has a page miss
    i_zr_rvalid : in  std_logic := '0';                -- the 8 words of the oldest request that the port took
    i_zr_rdata  : in  std_logic_vector(255 downto 0) := (others => '0');
    o_ev_zrej   : out std_logic                        -- a record that the early Z test removed
  );
end entity gs_ttile;

architecture rtl of gs_ttile is
  constant D    : natural := 128;                    -- entries of the FIFOs
  constant CRED : natural := 100;                    -- groups between the issue and the collect step
  constant TW   : natural := 20 + 4 * LANES;         -- tag: last, has (LANES), position (3 bits for each path), tile y, tile x

  subtype lane_t is natural range 0 to 7;
  type sel_t is array (0 to LANES - 1) of lane_t;
  type tag_t is array (0 to D - 1) of std_logic_vector(TW - 1 downto 0);
  type zq_t  is array (0 to D - 1) of std_logic_vector(32 * LANES - 1 downto 0);
  type oq_t  is array (0 to D - 1) of std_logic_vector(31 downto 0);
  signal tag_fifo : tag_t := (others => (others => '0'));
  signal zq_fifo  : zq_t  := (others => (others => '0'));
  signal tag_wr, tag_rd, zq_wr, zq_rd : natural range 0 to D - 1 := 0;
  signal infl     : natural range 0 to D := 0;

  -- record source of the issue step (i_tr_* or the queue of ZPRE)
  signal r_valid, r_first, take : std_logic;
  signal r_x      : std_logic_vector(10 downto 0);
  signal r_y      : std_logic_vector(10 downto 0);
  signal r_mask   : std_logic_vector(7 downto 0);
  signal r_idle   : std_logic;
  signal zp_cw    : std_logic;

  -- issue step
  signal rem_m    : std_logic_vector(7 downto 0) := (others => '0');
  signal rx       : std_logic_vector(8 downto 0) := (others => '0');   -- tile x / 4
  signal ry       : std_logic_vector(9 downto 0) := (others => '0');   -- tile y / 2
  signal sel      : sel_t;
  signal has      : std_logic_vector(LANES - 1 downto 0);
  signal nxt_m    : std_logic_vector(7 downto 0);
  signal issue    : std_logic;
  signal load     : std_logic;
  signal tag_in   : std_logic_vector(TW - 1 downto 0);

  -- CHAIN: copy of the values of the triangle for gs_dda_eval
  signal pq_o, pq_dx, pq_dy : std_logic_vector(415 downto 0) := (others => '0');
  signal pq_minx, pq_miny   : std_logic_vector(10 downto 0) := (others => '0');
  signal pq_fst   : std_logic := '0';
  signal pq_tw, pq_th : std_logic_vector(3 downto 0) := (others => '0');
  signal e_o, e_dx, e_dy : std_logic_vector(415 downto 0);
  signal e_minx, e_miny  : std_logic_vector(10 downto 0);
  signal e_fst    : std_logic;
  signal e_tw, e_th : std_logic_vector(3 downto 0);
  signal nw       : std_logic := '0';                -- i_pnew came, the next record is the first of a triangle
  signal sw       : std_logic := '0';                -- the record in rem_m waits for the copy
  signal ev_n     : natural range 0 to 255 := 0;     -- groups in gs_dda_eval
  signal ev_m     : natural range 0 to 7 := 0;       -- CP_EARLY: groups in the stages 1 to 4 of gs_dda_eval
  signal iss_d    : std_logic_vector(4 downto 1) := (others => '0');
  signal cp_same  : std_logic;

  -- pixel paths
  type v32_t is array (0 to LANES - 1) of std_logic_vector(31 downto 0);
  signal ev_v     : std_logic_vector(LANES - 1 downto 0);
  signal ev_z     : v32_t;
  signal o_head   : v32_t;
  signal o_ne     : std_logic_vector(LANES - 1 downto 0);

  -- collect step
  signal tag_h    : std_logic_vector(TW - 1 downto 0);
  signal zq_h     : std_logic_vector(32 * LANES - 1 downto 0);
  signal zq_in    : std_logic_vector(32 * LANES - 1 downto 0);
  signal t_has    : std_logic_vector(LANES - 1 downto 0);
  signal collect  : std_logic;
  signal as_mask  : std_logic_vector(7 downto 0) := (others => '0');
  signal as_rgba, as_z : std_logic_vector(255 downto 0) := (others => '0');
  signal xt_v     : std_logic := '0';

  function word_of (j : lane_t) return natural is
    variable dx : natural range 0 to 3;
    variable dy : natural range 0 to 1;
  begin
    dx := j mod 4;
    dy := j / 4;
    return 4 * (dx / 2) + 2 * dy + (dx mod 2);
  end function;
begin
  assert LANES = 2 or LANES = 4 report "gs_ttile: LANES must be 2 or 4" severity failure;

  ---------------------------------------------------------------------------
  -- issue: the lowest positions of the record
  ---------------------------------------------------------------------------
  p_sel : process (all)
    variable m : std_logic_vector(7 downto 0);
    variable a : lane_t;
    variable h : std_logic;
  begin
    m := rem_m;
    for k in 0 to LANES - 1 loop
      a := 0;
      h := '0';
      for j in 7 downto 0 loop
        if m(j) = '1' then a := j; h := '1'; end if;
      end loop;
      m(a) := '0';
      sel(k) <= a;
      has(k) <= h;
    end loop;
    nxt_m <= m;
  end process p_sel;

  issue <= '1' when rem_m /= x"00" and infl < CRED and sw = '0' else '0';
  take  <= '1' when rem_m = x"00" or (issue = '1' and nxt_m = x"00") else '0';
  load  <= r_valid and take;
  o_ev_pair  <= issue;

  p_tag : process (all)
  begin
    tag_in <= (others => '0');
    tag_in(8 downto 0)   <= rx;
    tag_in(18 downto 9)  <= ry;
    for k in 0 to LANES - 1 loop
      tag_in(19 + 3 * k + 2 downto 19 + 3 * k) <= std_logic_vector(to_unsigned(sel(k), 3));
    end loop;
    tag_in(19 + 4 * LANES - 1 downto 19 + 3 * LANES) <= has;
    if nxt_m = x"00" then tag_in(TW - 1) <= '1'; end if;
  end process p_tag;

  ---------------------------------------------------------------------------
  -- the pixel paths
  ---------------------------------------------------------------------------
  g_path : for k in 0 to LANES - 1 generate
    signal px, py : std_logic_vector(10 downto 0);
    signal go     : std_logic;
    signal e_rgba, e_s, e_t, l_s, l_t, l_rgba, c_rgba : std_logic_vector(31 downto 0);
    signal e_u, e_vv : std_logic_vector(15 downto 0);
    signal l_iv, l_v, c_v : std_logic;
    signal o_fifo : oq_t := (others => (others => '0'));
    signal o_wr, o_rd : natural range 0 to D - 1 := 0;
    signal o_cnt  : natural range 0 to D := 0;
  begin
    px <= rx & std_logic_vector(to_unsigned(sel(k) mod 4, 2));
    py <= ry & std_logic_vector(to_unsigned(sel(k) / 4, 1));
    go <= issue and has(k);
    u_ev : entity work.gs_dda_eval
      port map (
        clk => clk, rst => rst, i_pl_o => e_o, i_pl_dx => e_dx, i_pl_dy => e_dy,
        i_minx => e_minx, i_miny => e_miny, i_fst => e_fst, i_tw => e_tw, i_th => e_th,
        i_valid => go, i_x => px, i_y => py,
        o_valid => ev_v(k), o_rgba => e_rgba, o_z => ev_z(k), o_s => e_s, o_t => e_t,
        o_u => e_u, o_v => e_vv);
    -- nearest filter with FST: the 12.4 coordinate for gs_tex
    l_s <= (x"0000" & e_u) when e_fst = '1' and i_lin = '0' else e_s;
    l_t <= (x"0000" & e_vv) when e_fst = '1' and i_lin = '0' else e_t;
    u_ln : entity work.gs_texlane
      generic map (TEX_COMPACT => TEX_COMPACT, LIN_FIXED => LIN_FIXED, D => D, SET_BITS => SET_BITS, PREF => PREF, LOOK => LOOK, SBUF => SBUF)
      port map (
        clk => clk, rst => rst,
        i_reg_we => i_reg_we, i_reg_addr => i_reg_addr, i_reg_data => i_reg_data, i_mem_data => i_mem_data,
        o_ready => o_ready(k), o_mem_valid => o_mem_valid(k),
        i_ctx => i_ctx, i_fst => i_fst, i_lin => i_lin, i_clut => i_clut, i_tex0 => i_tex0, i_clamp => i_clamp,
        i_valid => l_iv, i_s => l_s, i_t => l_t, i_rgba => e_rgba,
        o_valid => l_v, o_rgba => l_rgba, o_empty => open,
        o_fl_valid => o_fl_valid(k), o_fl_addr => o_fl_addr(20 * k + 19 downto 20 * k),
        i_fl_ready => i_fl_ready(k), i_fl_rsp => i_fl_rsp(k), i_fl_data => i_fl_data,
        i_wr_valid => i_wr_valid, i_wr_addr => i_wr_addr, i_wr2_valid => i_wr2_valid, i_wr2_addr => i_wr2_addr,
        i_inval => i_inval, o_ev_fill => o_ev_fill(k), o_ev_wait => o_ev_wait(k));
    -- no texture: the colour of gs_dda_eval is the colour of the pixel
    l_iv   <= ev_v(k) and i_tme;
    c_v    <= l_v when i_tme = '1' else ev_v(k);
    c_rgba <= l_rgba when i_tme = '1' else e_rgba;

    -- the colours of the path
    o_head(k) <= o_fifo(o_rd);
    o_ne(k)   <= '1' when o_cnt /= 0 else '0';
    p_of : process (clk)
      variable n : natural range 0 to D;
    begin
      if rising_edge(clk) then
        n := o_cnt;
        if c_v = '1' then
          o_fifo(o_wr) <= c_rgba;
          o_wr <= (o_wr + 1) mod D;
          n := n + 1;
        end if;
        if collect = '1' and t_has(k) = '1' then
          o_rd <= (o_rd + 1) mod D;
          n := n - 1;
        end if;
        o_cnt <= n;
        if rst = '1' then
          o_wr <= 0; o_rd <= 0; o_cnt <= 0;
        end if;
      end if;
    end process p_of;
    zq_in(32 * k + 31 downto 32 * k) <= ev_z(k);
  end generate g_path;

  ---------------------------------------------------------------------------
  -- CHAIN: the values of the triangle for gs_dda_eval
  ---------------------------------------------------------------------------
  g_nochain : if not CHAIN generate
    e_o <= i_pl_o; e_dx <= i_pl_dx; e_dy <= i_pl_dy; e_minx <= i_minx; e_miny <= i_miny;
    e_fst <= i_fst; e_tw <= i_tw; e_th <= i_th;
  end generate g_nochain;
  g_chain : if CHAIN generate
    e_o <= pq_o; e_dx <= pq_dx; e_dy <= pq_dy; e_minx <= pq_minx; e_miny <= pq_miny;
    e_fst <= pq_fst; e_tw <= pq_tw; e_th <= pq_th;
    p_copy : process (clk)
      variable n : natural range 0 to 255;
      variable m : natural range 0 to 7;
    begin
      if rising_edge(clk) then
        -- groups in gs_dda_eval: path 0 has a pixel in each group
        n := ev_n;
        if issue = '1' then n := n + 1; end if;
        if ev_v(0) = '1' then n := n - 1; end if;
        ev_n <= n;
        -- CP_EARLY: a group is in the stages 1 to 4 for 4 clocks after its issue (gs_dda_eval has no back pressure)
        m := ev_m;
        if issue = '1' then m := m + 1; end if;
        if iss_d(4) = '1' then m := m - 1; end if;
        ev_m <= m;
        iss_d <= iss_d(3 downto 1) & issue;
        if i_pnew = '1' and not ZPRE then nw <= '1'; end if;
        if load = '1' and ((not ZPRE and (nw = '1' or i_pnew = '1')) or (ZPRE and r_first = '1')) then
          sw <= '1'; nw <= '0';
        end if;
        -- the copy: the groups of the triangle before have left gs_dda_eval
        if sw = '1' and (ev_n = 0 or (CP_EARLY and ev_m = 0 and cp_same = '1')) then
          pq_o <= i_pl_o; pq_dx <= i_pl_dx; pq_dy <= i_pl_dy; pq_minx <= i_minx; pq_miny <= i_miny;
          pq_fst <= i_fst; pq_tw <= i_tw; pq_th <= i_th;
          sw <= '0';
        end if;
        if rst = '1' then ev_n <= 0; ev_m <= 0; iss_d <= (others => '0'); nw <= '0'; sw <= '0'; end if;
      end if;
    end process p_copy;
    cp_same <= '1' when i_fst = pq_fst and i_tw = pq_tw and i_th = pq_th else '0';
  end generate g_chain;
  o_cwait <= sw or zp_cw;
  o_empty <= '1' when rem_m = x"00" and r_idle = '1' and infl = 0 and xt_v = '0' and sw = '0' else '0';

  ---------------------------------------------------------------------------
  -- record source: the input directly, or the queue with the early Z test (ZPRE)
  ---------------------------------------------------------------------------
  g_nozp : if not ZPRE generate
    r_valid <= i_tr_valid; r_x <= i_tr_x; r_y <= i_tr_y; r_mask <= i_tr_mask; r_first <= '0';
    o_tr_ready <= take;
    r_idle <= not i_tr_valid;
    zp_cw <= '0';
    o_zr_valid <= '0'; o_zr_addr <= (others => '0'); o_ev_zrej <= '0';
  end generate g_nozp;

  g_zp : if ZPRE generate
    constant QD : natural := 16;                     -- entries of the queue
    constant ND : natural := 8;                      -- read requests that the port took and that have no response
    subtype id_t is unsigned(4 downto 0);            -- number of a record (modulo 32), the entry is id mod QD
    type x_t  is array (0 to QD - 1) of std_logic_vector(8 downto 0);
    type y_t  is array (0 to QD - 1) of std_logic_vector(9 downto 0);
    type m_t  is array (0 to QD - 1) of std_logic_vector(7 downto 0);
    type b_t  is array (0 to QD - 1) of std_logic_vector(31 downto 0);
    type id_a is array (0 to QD - 1) of id_t;
    type st_t is array (0 to QD - 1) of std_logic_vector(1 downto 0);   -- 00 no result, 01 pass, 10 reject
    type rq_t is array (0 to ND - 1) of id_t;
    signal q_x   : x_t := (others => (others => '0'));
    signal q_y   : y_t := (others => (others => '0'));
    signal q_m   : m_t := (others => (others => '0'));
    signal q_b   : b_t := (others => (others => '0'));
    signal q_id  : id_a := (others => (others => '0'));
    signal q_st  : st_t := (others => "00");
    signal q_f, q_bv, q_live, q_rqa : std_logic_vector(0 to QD - 1) := (others => '0');
    signal h_wait : std_logic;
    signal h_cnt  : natural range 0 to 15 := 0;
    signal q_wr, q_rd, q_rq : natural range 0 to QD - 1 := 0;
    signal q_cnt, q_ahead : natural range 0 to QD := 0;
    signal n_id  : id_t := (others => '0');            -- id of the next record
    signal pn    : std_logic := '0';                   -- i_pnew came, the next record is the first of a triangle
    signal nfq   : natural range 0 to QD := 0;         -- first records in the queue
    signal acc, h_rej, drop : std_logic;
    -- bound pipeline
    signal b1_v, b2_v, b3_v, b4_v : std_logic := '0';
    signal b1_id, b2_id, b3_id, b4_id : id_t := (others => '0');
    signal b1_x, b1_y : std_logic_vector(10 downto 0) := (others => '0');
    signal b1_o, b1_dx, b1_dy, b2_o, b3_o : std_logic_vector(51 downto 0) := (others => '0');
    signal b_v   : std_logic_vector(51 downto 0);
    -- read requests
    signal zr_v  : std_logic := '0';                   -- the output of u_za is valid (stage U)
    signal zr_id : id_t := (others => '0');
    signal a_adv, a_go, zr_ok : std_logic;
    -- requests: a FIFO of 2 entries after stage U. Its head goes to the port. The ready of the port changes only
    -- the FIFO, not u_za (timing).
    type fad_t is array (0 to 1) of std_logic_vector(16 downto 0);
    type fid_t is array (0 to 1) of id_t;
    signal f_ad   : fad_t := (others => (others => '0'));
    signal f_id   : fid_t := (others => (others => '0'));
    signal f_rd, f_wr : natural range 0 to 1 := 0;
    signal f_cnt  : natural range 0 to 2 := 0;
    signal f_full : std_logic := '0';
    signal hd_v, hd_pop, f_push : std_logic;
    signal hd_id  : id_t;
    signal a_x, a_y : std_logic_vector(10 downto 0);
    signal za    : std_logic_vector(21 downto 0);
    signal rq_f  : rq_t := (others => (others => '0'));
    signal rq_wr, rq_rd : natural range 0 to ND - 1 := 0;
    -- responses
    signal rr_v  : std_logic := '0';
    signal rr_id : id_t := (others => '0');
    signal rr_d  : std_logic_vector(255 downto 0) := (others => '0');
    signal rr_b  : std_logic_vector(31 downto 0) := (others => '0');
    signal rr_m  : std_logic_vector(7 downto 0) := (others => '0');
    signal rr_ok : std_logic := '0';
  begin
    assert CHAIN report "gs_ttile: ZPRE needs CHAIN" severity failure;
    acc   <= '1' when i_tr_valid = '1' and q_cnt < QD else '0';
    o_tr_ready <= '1' when q_cnt < QD else '0';
    h_rej <= '1' when q_cnt /= 0 and q_st(q_rd) = "10" else '0';
    drop  <= h_rej;
    -- The head waits for the result of its read (the port took the request, the result comes after a fixed time).
    h_wait  <= '1' when q_cnt /= 0 and q_st(q_rd) = "00" and q_rqa(q_rd) = '1' and q_f(q_rd) = '0' and h_cnt < 12 else '0';
    r_valid <= '1' when q_cnt /= 0 and h_rej = '0' and h_wait = '0' else '0';
    r_x     <= q_x(q_rd) & "00";
    r_y     <= q_y(q_rd) & '0';
    r_mask  <= q_m(q_rd);
    r_first <= q_f(q_rd);
    r_idle  <= '1' when i_tr_valid = '0' and q_cnt = 0 else '0';
    -- The planes on i_pl_* must stay until the copy of a first record in the queue is loaded. Not pn: a triangle
    -- without a record never clears pn. gs_tri_dda changes the planes only after the last record of a triangle.
    zp_cw   <= '1' when nfq /= 0 else '0';
    o_ev_zrej <= drop;

    -- the plane of Z (attribute 4) at the lowest position of the record in the box (gs_dda_plane, latency 3)
    u_bpl : entity work.gs_dda_plane
      generic map (W => 52)
      port map (clk => clk, i_o => b3_o, i_dx => b1_dx, i_dy => b1_dy, i_x => b1_x, i_y => b1_y, o_v => b_v);

    -- address of the Z tile of the record at q_rq (gs_addr, latency 1, i_en keeps the output)
    a_go  <= '1' when i_zp_en = '1' and q_ahead /= 0 else '0';
    -- A request waits while gs_tile uses the port. If its record leaves the queue in this time, the request stops
    -- (zr_ok = '0'): else after 32 records the number of the record is again in use, and the result goes to an
    -- other record.
    hd_v   <= '1' when f_cnt /= 0 else '0';
    hd_id  <= f_id(f_rd);
    zr_ok  <= '1' when q_live(to_integer(hd_id(3 downto 0))) = '1' and q_id(to_integer(hd_id(3 downto 0))) = hd_id else '0';
    hd_pop <= '1' when hd_v = '1' and (i_zr_ready = '1' or i_zr_miss = '1' or i_zp_en = '0' or zr_ok = '0') else '0';
    f_push <= zr_v and not f_full;
    a_adv  <= not (zr_v and f_full);
    a_x   <= q_x(q_rq) & "00";
    a_y   <= q_y(q_rq) & '0';
    u_za : entity work.gs_addr
      port map (clk => clk, i_valid => '1', i_en => a_adv, i_psm => i_zp_psm, i_bp => i_zp_bp, i_bw => i_zp_bw,
                i_x => a_x, i_y => a_y, o_valid => open, o_addr => za, o_nibble => open, o_size => open);
    o_zr_valid <= hd_v and i_zp_en and zr_ok;
    o_zr_addr  <= f_ad(f_rd);

    p_zq : process (clk)
      variable n, na, nf : natural range 0 to QD;
      variable sl : natural range 0 to QD - 1;
      variable s36 : signed(35 downto 0);
      variable bz  : unsigned(31 downto 0);
      variable w   : natural range 0 to 7;
      variable zo  : unsigned(31 downto 0);
      variable visible : std_logic_vector(7 downto 0);
      variable adj : signed(51 downto 0);
    begin
      if rising_edge(clk) then
        n := q_cnt; na := q_ahead; nf := nfq;
        -- take a record
        if i_pnew = '1' then pn <= '1'; end if;
        if acc = '1' then
          q_x(q_wr) <= i_tr_x(10 downto 2);
          q_y(q_wr) <= i_tr_y(10 downto 1);
          q_m(q_wr) <= i_tr_mask;
          q_f(q_wr) <= pn or i_pnew;
          q_st(q_wr) <= "00";
          q_bv(q_wr) <= '0';
          q_live(q_wr) <= '1';
          q_rqa(q_wr) <= '0';
          q_id(q_wr) <= n_id;
          if pn = '1' or i_pnew = '1' then nf := nf + 1; end if;
          pn <= '0';
          q_wr <= (q_wr + 1) mod QD;
          n_id <= n_id + 1;
          n := n + 1; na := na + 1;
          -- stage 1 of the bound: the lowest position of the record in the box
          if unsigned(i_tr_x) >= unsigned(i_minx) then
            b1_x <= std_logic_vector(unsigned(i_tr_x) - unsigned(i_minx));
          else
            b1_x <= (others => '0');
          end if;
          if unsigned(i_tr_y) >= unsigned(i_miny) then
            b1_y <= std_logic_vector(unsigned(i_tr_y) - unsigned(i_miny));
          else
            b1_y <= (others => '0');
          end if;
          b1_o  <= i_pl_o(4 * 52 + 51 downto 4 * 52);
          b1_dx <= i_pl_dx(4 * 52 + 51 downto 4 * 52);
          b1_dy <= i_pl_dy(4 * 52 + 51 downto 4 * 52);
        end if;
        b1_v <= acc; b1_id <= n_id;
        -- stage 2: the largest step inside the tile (3 DX if DX > 0, DY if DY > 0)
        adj := (others => '0');
        if b1_dx(51) = '0' then adj := adj + signed(b1_dx) + shift_left(signed(b1_dx), 1); end if;
        if b1_dy(51) = '0' then adj := adj + signed(b1_dy); end if;
        b2_o <= std_logic_vector(signed(b1_o) + adj);
        b2_v <= b1_v; b2_id <= b1_id;
        b3_o <= b2_o; b3_v <= b2_v; b3_id <= b2_id;
        b4_v <= b3_v; b4_id <= b3_id;
        -- stage 5: the clamp of gs_dda_eval and of the Z format
        if b4_v = '1' then
          s36 := signed(b_v(51 downto 16));
          if s36 < 0 then
            bz := (others => '0');
          elsif s36(35 downto 32) /= "0000" then
            bz := (others => '1');
          else
            bz := unsigned(s36(31 downto 0));
          end if;
          if i_zp_z24 = '1' and bz > x"00FFFFFF" then bz := x"00FFFFFF"; end if;
          sl := to_integer(b4_id(3 downto 0));
          if q_id(sl) = b4_id and q_live(sl) = '1' then
            q_b(sl) <= std_logic_vector(bz);
            q_bv(sl) <= '1';
          end if;
        end if;

        -- read requests: the record at q_rq, if it is in the queue and has no request
        if a_adv = '1' then
          zr_v <= a_go;
          zr_id <= q_id(q_rq);
          if a_go = '1' then
            q_rq <= (q_rq + 1) mod QD;
            na := na - 1;
          end if;
        end if;
        -- the FIFO of the requests
        if f_push = '1' then
          f_ad(f_wr) <= za(21 downto 5);
          f_id(f_wr) <= zr_id;
          f_wr <= (f_wr + 1) mod 2;
        end if;
        if hd_pop = '1' then
          f_rd <= (f_rd + 1) mod 2;
        end if;
        if f_push = '1' and hd_pop = '0' then
          f_cnt <= f_cnt + 1;
          if f_cnt = 1 then f_full <= '1'; end if;
        elsif f_push = '0' and hd_pop = '1' then
          f_cnt <= f_cnt - 1;
          f_full <= '0';
        end if;
        if hd_v = '1' and i_zp_en = '1' and zr_ok = '1' and i_zr_ready = '1' then
          q_rqa(to_integer(hd_id(3 downto 0))) <= '1';
          rq_f(rq_wr) <= hd_id;
          rq_wr <= (rq_wr + 1) mod ND;
        end if;
        -- responses: the entry and its bound, then the test of the covered words
        rr_v <= '0';
        if i_zr_rvalid = '1' then
          sl := to_integer(rq_f(rq_rd)(3 downto 0));
          rr_v  <= '1';
          rr_id <= rq_f(rq_rd);
          rr_d  <= i_zr_rdata;
          rr_b  <= q_b(sl);
          rr_m  <= q_m(sl);
          rr_ok <= q_bv(sl) and not q_f(sl);
          rq_rd <= (rq_rd + 1) mod ND;
        end if;
        if rr_v = '1' then
          visible := rr_m;
          for j in 0 to 7 loop
            if rr_m(j) = '1' then
              w  := word_of(j);
              zo := unsigned(rr_d(32 * w + 31 downto 32 * w));
              if i_zp_z24 = '1' then zo(31 downto 24) := x"00"; end if;
              if unsigned(rr_b) < zo or (i_zp_gt = '1' and unsigned(rr_b) = zo) then
                visible(j) := '0';
              end if;
            end if;
          end loop;
          sl := to_integer(rr_id(3 downto 0));
          if q_id(sl) = rr_id and q_live(sl) = '1' then
            if rr_ok = '1' and visible = x"00" then
              q_st(sl) <= "10";
            else
              q_st(sl) <= "01";
              -- The issue step reads the old mask on this edge. Do not write a slot that leaves the queue.
              if ZPART and rr_ok = '1' and not (sl = q_rd and load = '1') then
                q_m(sl) <= visible;
              end if;
            end if;
          end if;
        end if;

        -- the head leaves: to the issue step (load) or removed (drop)
        if load = '1' or drop = '1' then
          q_live(q_rd) <= '0';
          if q_f(q_rd) = '1' then nf := nf - 1; end if;
          q_rd <= (q_rd + 1) mod QD;
          n := n - 1;
          -- a record without a request: the request pointer goes with the head
          if q_rq = q_rd and na /= 0 and not (a_adv = '1' and a_go = '1') then
            q_rq <= (q_rq + 1) mod QD;
            na := na - 1;
          end if;
        end if;
        q_cnt <= n; q_ahead <= na; nfq <= nf;
        if h_wait = '1' and take = '1' then h_cnt <= h_cnt + 1; else h_cnt <= 0; end if;
        if rst = '1' then
          -- n_id also: the bits 3 downto 0 of the number of a record are its place in the queue (q_wr)
          q_wr <= 0; q_rd <= 0; q_rq <= 0; q_cnt <= 0; q_ahead <= 0; nfq <= 0; pn <= '0'; n_id <= (others => '0');
          q_live <= (others => '0'); zr_v <= '0'; rq_wr <= 0; rq_rd <= 0; rr_v <= '0';
          f_rd <= 0; f_wr <= 0; f_cnt <= 0; f_full <= '0';
          b1_v <= '0'; b2_v <= '0'; b3_v <= '0'; b4_v <= '0';
        end if;
      end if;
    end process p_zq;
    -- synthesis translate_off
    p_zcnt : process (clk)
      variable nrej, nrd : natural := 0;
    begin
      if rising_edge(clk) then
        if hd_v = '1' and i_zp_en = '1' and zr_ok = '1' and i_zr_ready = '1' then nrd := nrd + 1; end if;
        -- the bits 3 downto 0 of the number of a record are its place in the queue (also after a reset)
        assert acc = '0' or rst = '1' or to_integer(unsigned(n_id(3 downto 0))) = q_wr
          report "gs_ttile: the number of the record does not agree with its place in the queue" severity failure;
        if drop = '1' then
          nrej := nrej + 1;
          if nrej = 1 or nrej mod 4096 = 0 then
            report "gs_ttile: " & integer'image(nrej) & " records removed by the early Z test, " &
                   integer'image(nrd) & " Z reads" severity note;
          end if;
        end if;
      end if;
    end process p_zcnt;
    -- synthesis translate_on
  end generate g_zp;

  ---------------------------------------------------------------------------
  -- collect
  ---------------------------------------------------------------------------
  tag_h   <= tag_fifo(tag_rd);
  zq_h    <= zq_fifo(zq_rd);
  t_has   <= tag_h(19 + 4 * LANES - 1 downto 19 + 3 * LANES);
  -- infl > 0: the tag of the group is in the FIFO. Each path of the group has its colour.
  collect <= '1' when infl /= 0 and (o_ne or not t_has) = (o_ne'range => '1') and (xt_v = '0' or i_xt_ready = '1') else '0';
  o_xt_valid <= xt_v;
  o_xt_end   <= '1' when i_fin = '1' and rem_m = x"00" and r_idle = '1' and infl = 0 and xt_v = '0' else '0';

  p_main : process (clk)
    variable n_in : natural range 0 to D;
    variable w  : natural range 0 to 7;
    variable vm : std_logic_vector(7 downto 0);
    variable vr, vz : std_logic_vector(255 downto 0);
  begin
    if rising_edge(clk) then
      n_in := infl;

      -- issue and load
      if issue = '1' then
        rem_m <= nxt_m;
        tag_fifo(tag_wr) <= tag_in;
        tag_wr <= (tag_wr + 1) mod D;
        n_in := n_in + 1;
      end if;
      if load = '1' then
        rem_m <= r_mask;
        rx    <= r_x(10 downto 2);
        ry    <= r_y(10 downto 1);
      end if;

      -- the Z of a group (path 0 has a pixel in each group, the gs_dda_eval units work in step)
      if ev_v(0) = '1' then
        zq_fifo(zq_wr) <= zq_in;
        zq_wr <= (zq_wr + 1) mod D;
      end if;

      -- collect a group
      if xt_v = '1' and i_xt_ready = '1' then
        xt_v <= '0';
      end if;
      if collect = '1' then
        vm := as_mask; vr := as_rgba; vz := as_z;
        for k in 0 to LANES - 1 loop
          if t_has(k) = '1' then
            w := word_of(to_integer(unsigned(tag_h(19 + 3 * k + 2 downto 19 + 3 * k))));
            vm(w) := '1';
            vr(32 * w + 31 downto 32 * w) := o_head(k);
            vz(32 * w + 31 downto 32 * w) := zq_h(32 * k + 31 downto 32 * k);
          end if;
        end loop;
        if tag_h(TW - 1) = '1' then
          xt_v      <= '1';
          o_xt_x    <= tag_h(8 downto 0) & "00";
          o_xt_y    <= tag_h(18 downto 9) & '0';
          o_xt_mask <= vm;
          o_xt_rgba <= vr;
          o_xt_z    <= vz;
          as_mask   <= (others => '0');
        else
          as_mask <= vm;
        end if;
        as_rgba <= vr;
        as_z    <= vz;
        tag_rd <= (tag_rd + 1) mod D;
        zq_rd  <= (zq_rd + 1) mod D;
        n_in := n_in - 1;
      end if;
      infl <= n_in;

      if rst = '1' then
        rem_m <= (others => '0');
        tag_wr <= 0; tag_rd <= 0; zq_wr <= 0; zq_rd <= 0;
        infl <= 0;
        as_mask <= (others => '0');
        xt_v <= '0';
      end if;
    end if;
  end process p_main;
end architecture rtl;
