-------------------------------------------------------------------------------
-- Title      : Texture of the quads of a TRIANGLE (bilinear filter, PLAN_PERFORMANCE)
-- File       : gs_tri_qtex.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Gives the textured colour of each pixel of the quads of gs_tri_quad and sends the quads to
-- gs_quad_path. The unit joins existing units and does not change them:
--   gs_tri_stq x 4      texture coordinate of each pixel (lane l: pixel (x + l mod 2, y + l / 2)).
--   gs_texlin_addr x 4  QUAD mode: the 4 texel addresses and the fractions of the bilinear filter.
--   gs_quad_tex         texel words, bilinear mix and TFX, then the quad output.
-- Each pixel has the float steps of the CPU GS: gs_tri_stq is the unit of gs_core (K_TTR) and
-- gs_texlin_addr and gs_texlin_q (in gs_quad_tex) are the units of the bilinear filter of gs_core.
-- Limits: the bilinear filter only (TEX1 MMAG = 1), no CLUT formats (PSMT8, PSMT4), no MIP levels.
--   The caller uses the unit only for TEX0 PSM PSMCT32, PSMCT24, PSMCT16 and PSMCT16S.
--   Coherence (gs_quad_tex): the texture must not be in a page that the primitive writes.
-- Interface:
--   i_start (pulse) with the vertex values (as gs_tri_stq) and the registers TEX0, CLAMP and TEXA.
--   The registers must not change while o_busy = 1. i_inval clears the texture caches.
--   Quad input (gs_tri_quad output): the unit takes a quad at the clock edge with i_valid and o_ready.
--   o_ready does not depend on i_valid. It is 1 if the 4 gs_tri_stq units are ready and the FIFOs have room
--   (DEPTH quads from the input to gs_quad_tex).
--   Quad output (gs_quad_path input) and texture port (gs_quad_path i_t_*, TLINE = true): see gs_quad_tex.
--   o_busy = 1 if a quad is in the unit.
-- gs_tri_stq and gs_texlin_addr have no back pressure. The credit counter cnt counts the quads from the input
-- to the input of gs_quad_tex. Thus the FIFOs never overflow.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_tri_qtex is
  generic (
    FAST    : boolean  := false;          -- FAST fp32 units in gs_tri_stq
    DEPTH   : positive := 128;            -- quads from the input to gs_quad_tex (more than the latency)
    COMPACT : boolean  := true            -- gs_texlin_q COMPACT in gs_quad_tex
  );
  port (
    clk, rst   : in  std_logic;
    -- primitive
    i_start    : in  std_logic;
    i_fst      : in  std_logic;
    i_xyoffset : in  std_logic_vector(63 downto 0);
    i_xy0, i_xy1, i_xy2 : in std_logic_vector(31 downto 0);
    i_st0, i_st1, i_st2 : in std_logic_vector(63 downto 0);
    i_q0, i_q1, i_q2    : in std_logic_vector(31 downto 0);
    i_uv0, i_uv1, i_uv2 : in std_logic_vector(31 downto 0);
    i_tex0     : in  std_logic_vector(63 downto 0);
    i_clamp    : in  std_logic_vector(63 downto 0);
    i_texa     : in  std_logic_vector(63 downto 0);
    i_inval    : in  std_logic;
    -- quad input
    i_valid    : in  std_logic;
    o_ready    : out std_logic;
    i_x, i_y   : in  std_logic_vector(10 downto 0);
    i_mask     : in  std_logic_vector(3 downto 0);
    i_rgba     : in  std_logic_vector(127 downto 0);
    i_z        : in  std_logic_vector(127 downto 0);
    -- quad output
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x, o_y   : out std_logic_vector(10 downto 0);
    o_mask     : out std_logic_vector(3 downto 0);
    o_rgba     : out std_logic_vector(127 downto 0);
    o_z        : out std_logic_vector(127 downto 0);
    -- texture port
    o_m_valid  : out std_logic;
    o_m_addr   : out std_logic_vector(19 downto 0);
    i_m_ready  : in  std_logic;
    i_m_rsp    : in  std_logic;
    i_m_data   : in  std_logic_vector(31 downto 0);
    i_m_line   : in  std_logic_vector(511 downto 0);
    o_busy     : out std_logic
  );
end entity gs_tri_qtex;

architecture rtl of gs_tri_qtex is
  constant SW : natural := 11 + 11 + 4 + 128 + 128;        -- side: x, y, mask, colour, Z
  constant TW : natural := 4 * 88 + 4 * 32 + 4 * 32;        -- texel addresses, fx, fy of the 4 lanes
  type side_arr is array (0 to DEPTH - 1) of std_logic_vector(SW - 1 downto 0);
  type tex_arr  is array (0 to DEPTH - 1) of std_logic_vector(TW - 1 downto 0);
  signal fs : side_arr;
  signal ft : tex_arr;
  signal fs_wp, fs_rp, ft_wp, ft_rp : natural range 0 to DEPTH - 1 := 0;
  signal ft_n : natural range 0 to DEPTH := 0;
  signal cnt  : natural range 0 to DEPTH := 0;
  signal fst_r : std_logic := '0';

  type v32_arr is array (0 to 3) of std_logic_vector(31 downto 0);
  type v16_arr is array (0 to 3) of std_logic_vector(15 downto 0);
  type v88_arr is array (0 to 3) of std_logic_vector(87 downto 0);
  signal st_rdy, st_ov, al_v : std_logic_vector(3 downto 0);
  signal st_s, st_t, st_sf, st_tf, ls, lt, al_fx, al_fy : v32_arr;
  signal st_u, st_v : v16_arr;
  signal al_q : v88_arr;
  signal take, pop, qt_rdy, qt_idle : std_logic;
  signal hs : std_logic_vector(SW - 1 downto 0);
  signal ht : std_logic_vector(TW - 1 downto 0);
  signal taddr : std_logic_vector(319 downto 0);
  signal tlo : std_logic_vector(31 downto 0);
  signal fx, fy : std_logic_vector(127 downto 0);
begin
  o_ready <= '1' when st_rdy = "1111" and cnt < DEPTH else '0';
  take    <= '1' when i_valid = '1' and st_rdy = "1111" and cnt < DEPTH else '0';

  g_lane : for l in 0 to 3 generate
    signal px, py : std_logic_vector(10 downto 0);
  begin
    px <= i_x(10 downto 1) & '1' when l mod 2 = 1 else i_x;
    py <= i_y(10 downto 1) & '1' when l / 2 = 1 else i_y;
    u_stq : entity work.gs_tri_stq
      generic map (FAST => FAST)
      port map (clk => clk, rst => rst, i_start => i_start, i_fst => i_fst, i_xyoffset => i_xyoffset,
        i_xy0 => i_xy0, i_xy1 => i_xy1, i_xy2 => i_xy2, i_st0 => i_st0, i_st1 => i_st1, i_st2 => i_st2,
        i_q0 => i_q0, i_q1 => i_q1, i_q2 => i_q2, i_uv0 => i_uv0, i_uv1 => i_uv1, i_uv2 => i_uv2,
        o_ready => st_rdy(l), i_valid => take, i_x => px, i_y => py,
        o_valid => st_ov(l), o_u => st_u(l), o_v => st_v(l), o_s => st_s(l), o_t => st_t(l),
        o_sf => st_sf(l), o_tf => st_tf(l));
    -- bilinear filter: FST = 1 gives the floats s and t, FST = 0 gives S/Q and T/Q (as gs_core)
    ls(l) <= st_sf(l) when fst_r = '1' else st_s(l);
    lt(l) <= st_tf(l) when fst_r = '1' else st_t(l);
    u_alx : entity work.gs_texlin_addr
      generic map (QUAD => true)
      port map (clk => clk, i_valid => st_ov(l), i_fst => fst_r, i_fstf => fst_r,
        i_u => (others => '0'), i_v => (others => '0'), i_s => ls(l), i_t => lt(l),
        i_tex0 => i_tex0, i_clamp => i_clamp, i_side => "0",
        o_valid => al_v(l), o_k => open, o_x => open, o_y => open, o_addr => open, o_nibble => open,
        o_size => open, o_fx => al_fx(l), o_fy => al_fy(l), o_side => open,
        o_quad_addr => al_q(l), o_quad_nib => open);
  end generate g_lane;

  -- FIFO heads to gs_quad_tex: the side entry of a quad is older than its texel entry
  hs <= fs(fs_rp);
  ht <= ft(ft_rp);
  pop <= '1' when ft_n > 0 and qt_rdy = '1' else '0';
  g_map : for l in 0 to 3 generate
    g_t : for t in 0 to 3 generate
      taddr(20 * (4 * l + t) + 19 downto 20 * (4 * l + t)) <= ht(88 * l + 22 * t + 21 downto 88 * l + 22 * t + 2);
      tlo(2 * (4 * l + t) + 1 downto 2 * (4 * l + t)) <= ht(88 * l + 22 * t + 1 downto 88 * l + 22 * t);
    end generate g_t;
    fx(32 * l + 31 downto 32 * l) <= ht(352 + 32 * l + 31 downto 352 + 32 * l);
    fy(32 * l + 31 downto 32 * l) <= ht(480 + 32 * l + 31 downto 480 + 32 * l);
  end generate g_map;

  u_qt : entity work.gs_quad_tex
    generic map (COMPACT => COMPACT, WIDE => true)
    port map (clk => clk, rst => rst,
      i_valid => pop, o_ready => qt_rdy,
      i_x => hs(281 downto 271), i_y => hs(270 downto 260), i_mask => hs(259 downto 256),
      i_rgba => hs(255 downto 128), i_z => hs(127 downto 0),
      i_taddr => taddr, i_tlo => tlo, i_tmask => x"FFFF", i_fx => fx, i_fy => fy,
      i_psm => i_tex0(25 downto 20), i_tcc => i_tex0(34), i_tfx => i_tex0(36 downto 35),
      i_ta0 => i_texa(7 downto 0), i_aem => i_texa(15), i_ta1 => i_texa(39 downto 32), i_inval => i_inval,
      o_valid => o_valid, i_ready => i_ready, o_x => o_x, o_y => o_y, o_mask => o_mask, o_rgba => o_rgba,
      o_z => o_z,
      o_m_valid => o_m_valid, o_m_addr => o_m_addr, i_m_ready => i_m_ready, i_m_rsp => i_m_rsp,
      i_m_data => i_m_data, i_m_line => i_m_line, o_idle => qt_idle,
      o_ev_fill1 => open, o_ev_fill2 => open, o_ev_wait => open);

  o_busy <= '1' when cnt /= 0 or qt_idle = '0' else '0';

  p_seq : process (clk)
    variable n, c : natural range 0 to DEPTH;
    variable w : std_logic_vector(TW - 1 downto 0);
  begin
    if rising_edge(clk) then
      if i_start = '1' then fst_r <= i_fst; end if;
      n := ft_n; c := cnt;
      if take = '1' then
        fs(fs_wp) <= i_x & i_y & i_mask & i_rgba & i_z;
        fs_wp <= (fs_wp + 1) mod DEPTH;
        c := c + 1;
      end if;
      if al_v(0) = '1' then
        for l in 0 to 3 loop
          w(88 * l + 87 downto 88 * l) := al_q(l);
          w(352 + 32 * l + 31 downto 352 + 32 * l) := al_fx(l);
          w(480 + 32 * l + 31 downto 480 + 32 * l) := al_fy(l);
        end loop;
        ft(ft_wp) <= w;
        ft_wp <= (ft_wp + 1) mod DEPTH;
        n := n + 1;
      end if;
      if pop = '1' then
        fs_rp <= (fs_rp + 1) mod DEPTH;
        ft_rp <= (ft_rp + 1) mod DEPTH;
        n := n - 1; c := c - 1;
      end if;
      ft_n <= n; cnt <= c;
      if rst = '1' then
        fs_wp <= 0; fs_rp <= 0; ft_wp <= 0; ft_rp <= 0; ft_n <= 0; cnt <= 0;
      end if;
    end if;
  end process p_seq;
end architecture rtl;
