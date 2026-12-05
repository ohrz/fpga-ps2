-------------------------------------------------------------------------------
-- Title      : Texture stage of 4 pixel lanes in front of gs_quad_path (PLAN_PERFORMANCE)
-- File       : gs_quad_tex.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Gives the textured colour of each pixel of a quad and sends the quad to gs_quad_path.
-- One quad in each clock. The unit uses the existing units and does not change them:
--   gs_texq         16 texel words of the quad (4 caches, shared line buffer).
--   gs_texfn x 16   texel word to RGBA (PSM rules, TEXA), with TFX = DECAL and TCC = 1.
--   gs_texlin_q x 4 bilinear mix of the 4 texels of each pixel (float rules of the CPU GS).
--   gs_texfn x 4    TFX function with the vertex colour (TFX, TCC of TEX0).
-- Input of a quad: x, y, pixel mask, vertex colour and Z of each pixel (they go through to
-- gs_quad_path), 16 texel word addresses (pixel l, texel t: bits 20 (4 l + t) + 19 ..), the low
-- byte address bits of each texel (bits 2 (4 l + t) + 1 ..), the texel mask (as gs_texq), and the
-- fractions fx and fy of each pixel (IEEE single, 0 to 1).
-- Nearest filter: the caller gives texel 0 only (mask 0001) and fx = fy = 0. The mix then gives
-- texel 0 exactly (a + (b - a) x 0 = a for each value of b).
-- Limits: no CLUT formats (PSMT8, PSMT4: the lookup port gives 0), no MIP levels.
-- Flow control: the unit takes a quad from gs_texq only if its output FIFO has a free place for
-- each quad in the filter pipeline (credit ODEPTH). Thus the pipeline needs no back pressure.
-- The registers (PSM, TFX, TCC, TEXA) must not change while o_idle = '0'.
-- Coherence: the texture must not be in a page that gs_quad_path writes. i_inval clears
-- the caches (TEXFLUSH).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_quad_tex is
  generic (
    SET_BITS : natural range 2 to 7 := 5;
    NS       : positive := 6;
    COMPACT  : boolean := true;           -- gs_texlin_q COMPACT (16 clocks)
    ODEPTH   : positive := 32;            -- output FIFO and credit (more than the filter latency)
    WIDE     : boolean := true;           -- line-wide texture port (gs_quad_path TLINE)
    LANE_Q   : natural := 8;              -- gs_texq lane input FIFOs (0: the lanes take a quad together)
    FW       : positive := 4              -- gs_texq FW: words of each L1 fill response (4: the same block RAMs as 1)
  );
  port (
    clk, rst  : in  std_logic;
    -- quad input
    i_valid   : in  std_logic;
    o_ready   : out std_logic;
    i_x, i_y  : in  std_logic_vector(10 downto 0);
    i_mask    : in  std_logic_vector(3 downto 0);
    i_rgba    : in  std_logic_vector(127 downto 0);   -- vertex colour of each pixel
    i_z       : in  std_logic_vector(127 downto 0);
    i_taddr   : in  std_logic_vector(319 downto 0);
    i_tlo     : in  std_logic_vector(31 downto 0);
    i_tmask   : in  std_logic_vector(15 downto 0);
    i_fx, i_fy : in std_logic_vector(127 downto 0);
    -- registers
    i_psm     : in  std_logic_vector(5 downto 0);
    i_tcc     : in  std_logic;
    i_tfx     : in  std_logic_vector(1 downto 0);
    i_ta0     : in  std_logic_vector(7 downto 0);
    i_aem     : in  std_logic;
    i_ta1     : in  std_logic_vector(7 downto 0);
    i_inval   : in  std_logic;
    -- quad output (gs_quad_path input)
    o_valid   : out std_logic;
    i_ready   : in  std_logic;
    o_x, o_y  : out std_logic_vector(10 downto 0);
    o_mask    : out std_logic_vector(3 downto 0);
    o_rgba    : out std_logic_vector(127 downto 0);
    o_z       : out std_logic_vector(127 downto 0);
    -- texture read port (gs_quad_path i_t_*)
    o_m_valid : out std_logic;
    o_m_addr  : out std_logic_vector(19 downto 0);
    i_m_ready : in  std_logic;
    i_m_rsp   : in  std_logic;
    i_m_data  : in  std_logic_vector(31 downto 0);
    i_m_line  : in  std_logic_vector(511 downto 0) := (others => '0');
    o_idle    : out std_logic;
    -- events of gs_texq (one clock pulses)
    o_ev_fill1 : out std_logic_vector(3 downto 0);   -- line fill of each lane cache
    o_ev_fill2 : out std_logic;                      -- line fill of the shared line buffer (memory)
    o_ev_wait  : out std_logic                       -- input valid, not taken
  );
end entity gs_quad_tex;

architecture rtl of gs_quad_tex is
  -- side data of a quad: x, y, mask, vertex colour, Z
  constant SW : natural := 11 + 11 + 4 + 128 + 128;
  type side_arr is array (natural range <>) of std_logic_vector(SW - 1 downto 0);
  type frac_arr is array (natural range <>) of std_logic_vector(415 downto 0);  -- vertex colour, tlo, fy, fx
  type rgba_arr is array (natural range <>) of std_logic_vector(127 downto 0);

  signal tq_ordy, tq_ov, tq_ird : std_logic;
  signal tq_data : std_logic_vector(511 downto 0);
  -- FIFO A: side and fractions from the input to the gs_texq output (at most 16 quads in gs_texq)
  signal fa_s : side_arr(0 to 31);
  signal fa_f : frac_arr(0 to 31);
  signal fa_rp, fa_wp : natural range 0 to 31 := 0;
  -- FIFO F: fractions from the gs_texq output to the gs_texlin_q input
  signal ff : frac_arr(0 to 15);
  signal ff_rp, ff_wp : natural range 0 to 15 := 0;
  -- FIFO B: side from the gs_texq output to the output FIFO
  signal fb : side_arr(0 to ODEPTH - 1);
  signal fb_rp, fb_wp : natural range 0 to ODEPTH - 1 := 0;
  -- output FIFO C: colour of the quad
  signal fc : rgba_arr(0 to ODEPTH - 1);
  signal fc_rp, fc_wp : natural range 0 to ODEPTH - 1 := 0;
  signal fc_n : natural range 0 to ODEPTH := 0;
  signal credit : natural range 0 to ODEPTH := 0;      -- quads after the gs_texq output, before the output pop
  signal in_tq : natural range 0 to 32 := 0;           -- quads in gs_texq

  signal t_go : std_logic;                             -- gs_texq output handshake
  signal d_v  : std_logic_vector(15 downto 0);
  type c32_arr is array (0 to 15) of std_logic_vector(31 downto 0);
  signal d_col : c32_arr;
  signal l_v  : std_logic_vector(3 downto 0);
  type l_arr is array (0 to 3) of std_logic_vector(31 downto 0);
  signal l_tex : l_arr;
  signal x_v  : std_logic_vector(3 downto 0);
  signal x_col : l_arr;
  signal o_go : std_logic;
  signal side_o : std_logic_vector(SW - 1 downto 0);
begin
  u_tq : entity work.gs_texq
    generic map (SET_BITS => SET_BITS, NS => NS, DEPTH => 16, WIDE => WIDE, LANE_Q => LANE_Q, FW => FW)
    port map (clk => clk, rst => rst, i_valid => i_valid, o_ready => tq_ordy, i_addr => i_taddr, i_mask => i_tmask,
      o_valid => tq_ov, i_ready => tq_ird, o_data => tq_data, o_m_valid => o_m_valid, o_m_addr => o_m_addr,
      i_m_ready => i_m_ready, i_m_rsp => i_m_rsp, i_m_data => i_m_data, i_m_line => i_m_line, i_wr_valid => '0',
      i_wr_addr => (others => '0'), i_inval => i_inval, o_ev_fill1 => o_ev_fill1, o_ev_fill2 => o_ev_fill2, o_ev_wait => o_ev_wait);

  o_ready <= tq_ordy and not rst;
  tq_ird  <= '1' when credit < ODEPTH else '0';
  t_go    <= tq_ov and tq_ird;

  -- texel decode: 16 gs_texfn, TFX = DECAL, TCC = 1 (the texel of the CPU GS function fetch)
  g_dec : for k in 0 to 15 generate
    signal r, g, b, a : std_logic_vector(7 downto 0);
  begin
    u_fn : entity work.gs_texfn
      port map (clk => clk, i_valid => t_go, i_word => tq_data(32 * k + 31 downto 32 * k),
        i_addr_lo => fa_f(fa_rp)(256 + 2 * k + 1 downto 256 + 2 * k), i_nibble => '0', i_psm => i_psm,
        i_tcc => '1', i_tfx => "01", i_cpsm => "0000", i_csa => "00000", i_ta0 => i_ta0, i_aem => i_aem,
        i_ta1 => i_ta1, i_r => x"80", i_g => x"80", i_b => x"80", i_a => x"80",
        o_lk_four => open, o_lk_csa => open, o_lk_idx => open, i_lk_data => (others => '0'),
        o_valid => d_v(k), o_r => r, o_g => g, o_b => b, o_a => a);
    d_col(k) <= a & b & g & r;
  end generate;

  -- bilinear mix and TFX of each pixel
  g_lane : for l in 0 to 3 generate
    signal r, g, b, a : std_logic_vector(7 downto 0);
    signal v : std_logic_vector(31 downto 0);
  begin
    u_lin : entity work.gs_texlin_q
      generic map (SIDE_W => 32, COMPACT => COMPACT)
      port map (clk => clk, i_valid => d_v(0), i_a => d_col(4 * l), i_b => d_col(4 * l + 1),
        i_c => d_col(4 * l + 2), i_d => d_col(4 * l + 3),
        i_fx => ff(ff_rp)(32 * l + 31 downto 32 * l), i_fy => ff(ff_rp)(128 + 32 * l + 31 downto 128 + 32 * l),
        i_side => ff(ff_rp)(288 + 32 * l + 31 downto 288 + 32 * l),   -- vertex colour of the pixel
        o_valid => l_v(l), o_texel => l_tex(l), o_side => v);
    u_tfx : entity work.gs_texfn
      port map (clk => clk, i_valid => l_v(l), i_word => l_tex(l), i_addr_lo => "00", i_nibble => '0',
        i_psm => "000000", i_tcc => i_tcc, i_tfx => i_tfx, i_cpsm => "0000", i_csa => "00000",
        i_ta0 => i_ta0, i_aem => i_aem, i_ta1 => i_ta1,
        i_r => v(7 downto 0), i_g => v(15 downto 8), i_b => v(23 downto 16), i_a => v(31 downto 24),
        o_lk_four => open, o_lk_csa => open, o_lk_idx => open, i_lk_data => (others => '0'),
        o_valid => x_v(l), o_r => r, o_g => g, o_b => b, o_a => a);
    x_col(l) <= a & b & g & r;
  end generate;

  p_seq : process (clk)
    variable c, n : natural;
  begin
    if rising_edge(clk) then
      -- FIFO A
      if i_valid = '1' and tq_ordy = '1' and rst = '0' then
        fa_s(fa_wp) <= i_x & i_y & i_mask & i_rgba & i_z;
        fa_f(fa_wp) <= i_rgba & i_tlo & i_fy & i_fx;
        fa_wp <= (fa_wp + 1) mod 32;
      end if;
      if t_go = '1' then
        fa_rp <= (fa_rp + 1) mod 32;
        ff(ff_wp) <= fa_f(fa_rp); ff_wp <= (ff_wp + 1) mod 16;
        fb(fb_wp) <= fa_s(fa_rp); fb_wp <= (fb_wp + 1) mod ODEPTH;
      end if;
      if d_v(0) = '1' then ff_rp <= (ff_rp + 1) mod 16; end if;
      -- output FIFO
      if x_v(0) = '1' then
        fc(fc_wp) <= x_col(3) & x_col(2) & x_col(1) & x_col(0);
        fc_wp <= (fc_wp + 1) mod ODEPTH;
      end if;
      if o_go = '1' then
        fc_rp <= (fc_rp + 1) mod ODEPTH; fb_rp <= (fb_rp + 1) mod ODEPTH;
      end if;
      n := fc_n;
      if x_v(0) = '1' then n := n + 1; end if;
      if o_go = '1' then n := n - 1; end if;
      fc_n <= n;
      c := credit;
      if t_go = '1' then c := c + 1; end if;
      if o_go = '1' then c := c - 1; end if;
      credit <= c;
      n := in_tq;
      if i_valid = '1' and tq_ordy = '1' and rst = '0' then n := n + 1; end if;
      if t_go = '1' then n := n - 1; end if;
      in_tq <= n;
      if rst = '1' then
        fa_rp <= 0; fa_wp <= 0; ff_rp <= 0; ff_wp <= 0; fb_rp <= 0; fb_wp <= 0;
        fc_rp <= 0; fc_wp <= 0; fc_n <= 0; credit <= 0; in_tq <= 0;
      end if;
    end if;
  end process;

  o_valid <= '1' when fc_n > 0 else '0';
  o_go    <= '1' when fc_n > 0 and i_ready = '1' else '0';
  side_o  <= fb(fb_rp);
  o_x     <= side_o(SW - 1 downto SW - 11);
  o_y     <= side_o(SW - 12 downto SW - 22);
  o_mask  <= side_o(SW - 23 downto SW - 26);
  o_rgba  <= fc(fc_rp);
  o_z     <= side_o(127 downto 0);
  o_idle  <= '1' when in_tq = 0 and credit = 0 else '0';
end architecture rtl;
