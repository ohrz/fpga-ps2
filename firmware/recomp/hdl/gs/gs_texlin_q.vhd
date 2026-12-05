-------------------------------------------------------------------------------
-- Title      : GS bilinear texture filter: 4 texels in one clock (PLAN M9f)
-- File       : gs_texlin_q.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-- License    : MIT
-------------------------------------------------------------------------------
-- Description:
-- The function of gs_texlin with one float chain for each of the 4 channels. The unit takes the 4 texels of a sample
-- in one clock and takes one sample in each clock. The float rules are the rules of gs_texlin (the CPU GS function
-- sample). The default path uses 12 fp32_mul and 16 fp32_add.
-- COMPACT selects finite filter arithmetic with eight 8 x 24 horizontal products.
-- FIXED selects fixed point arithmetic (PLAN D17, class R). The result is not the result of the float path.
--   The reference is the CPU GS function sample with PS2_GS_LIN_FIXED=8. Each weight is floor(fraction * 256), 0 to 256.
--   top = a * 256 + (b - a) * wx and bottom = c * 256 + (d - c) * wx are exact.
--   texel = (top * 256 + (bottom - top) * wy + 32768) / 65536 without the fraction. The latency is 3 clocks.
-- Interface: i_valid, i_a, i_b, i_c, i_d (the texels (x0, y0), (x0 + 1, y0), (x0, y0 + 1), (x0 + 1, y0 + 1)), i_fx, i_fy
--   and i_side belong to the same clock. If clock edge e takes a sample, o_valid is 1 after clock edge e + LATENCY - 1,
--   with o_texel and o_side. The unit has no back pressure.
-- Limits: as gs_texlin.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity gs_texlin_q is
  generic (
    SIDE_W : positive := 1;
    FAST   : boolean := false; -- 41 clocks instead of 51. II remains 1.
    COMPACT : boolean := false; -- 16 clocks. Takes priority over FAST. Fractions in [0, 1].
    FIXED   : boolean := false  -- 3 clocks, fixed point (class R). Takes priority over COMPACT. Fractions in [0, 1].
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_a     : in  std_logic_vector(31 downto 0);
    i_b     : in  std_logic_vector(31 downto 0);
    i_c     : in  std_logic_vector(31 downto 0);
    i_d     : in  std_logic_vector(31 downto 0);
    i_fx    : in  std_logic_vector(31 downto 0);
    i_fy    : in  std_logic_vector(31 downto 0);
    i_side  : in  std_logic_vector(SIDE_W - 1 downto 0);
    o_valid : out std_logic;
    o_texel : out std_logic_vector(31 downto 0);
    o_side  : out std_logic_vector(SIDE_W - 1 downto 0)
  );
end entity gs_texlin_q;

architecture rtl of gs_texlin_q is

  constant ML : positive := fp32_cycles(1, FAST);
  constant AL : positive := fp32_cycles(0, FAST);
  constant CHAIN   : natural := 2 * ML + 3 * AL;
  constant LATENCY : natural := CHAIN + 3;

  type fp_line_t is array (1 to ML + 2 * AL) of std_logic_vector(31 downto 0);
  type side_line_t is array (1 to LATENCY - 1) of std_logic_vector(SIDE_W - 1 downto 0);

  signal ch_v      : std_logic := '0';
  signal ch_fx     : std_logic_vector(31 downto 0) := (others => '0');
  signal ch_fy     : std_logic_vector(31 downto 0) := (others => '0');
  signal y_line    : fp_line_t := (others => (others => '0'));
  signal tag_line  : std_logic_vector(1 to CHAIN) := (others => '0');
  signal side_line : side_line_t := (others => (others => '0'));
  signal res_v     : std_logic := '0';
  signal ov        : std_logic := '0';
  signal res8      : std_logic_vector(31 downto 0) := (others => '0');
  signal otex      : std_logic_vector(31 downto 0) := (others => '0');
  signal oside     : std_logic_vector(SIDE_W - 1 downto 0) := (others => '0');

begin

  fixed_path : if FIXED generate
    type side3_t is array (1 to 3) of std_logic_vector(SIDE_W - 1 downto 0);
    type u8x4_t  is array (0 to 3) of unsigned(7 downto 0);
    type s9x4_t  is array (0 to 3) of signed(8 downto 0);
    type s10x4_t is array (0 to 3) of signed(9 downto 0);
    type u16x4_t is array (0 to 3) of unsigned(15 downto 0);
    type s18x4_t is array (0 to 3) of signed(17 downto 0);

    -- floor(f * 256) of a float f in [0, 1]. f = 1.m * 2^(e - 127), thus the result is the 24 bit mantissa
    -- shifted right by 142 - e. An exponent below 119 gives 0. An exponent of 127 gives 256.
    function weight (f : std_logic_vector(31 downto 0)) return unsigned is
      variable e : natural range 0 to 255;
      variable m : unsigned(23 downto 0);
    begin
      e := to_integer(unsigned(f(30 downto 23)));
      m := '1' & unsigned(f(22 downto 0));
      if e >= 127 then
        return to_unsigned(256, 9);
      elsif e < 119 then
        return to_unsigned(0, 9);
      else
        return resize(shift_right(m, 142 - e), 9);
      end if;
    end function weight;

    signal v_line : std_logic_vector(1 to 3) := (others => '0');
    signal s_line : side3_t := (others => (others => '0'));
    signal wx1    : unsigned(8 downto 0) := (others => '0');
    signal wy1, wy2 : unsigned(8 downto 0) := (others => '0');
    signal a1     : u8x4_t := (others => (others => '0'));
    signal dx1, dca1 : s9x4_t := (others => (others => '0'));
    signal ddx1   : s10x4_t := (others => (others => '0'));
    signal top2   : u16x4_t := (others => (others => '0'));
    signal dv2    : s18x4_t := (others => (others => '0'));
    signal tex3   : std_logic_vector(31 downto 0) := (others => '0');
  begin
    o_valid <= v_line(3);
    o_texel <= tex3;
    o_side  <= s_line(3);

    fixed_filter : process (clk)
      variable t     : signed(18 downto 0);
      variable r     : signed(27 downto 0);
      variable ba, dc : signed(8 downto 0);
    begin
      if rising_edge(clk) then
        v_line <= i_valid & v_line(1 to 2);
        s_line(1) <= i_side;
        for i in 2 to 3 loop
          s_line(i) <= s_line(i - 1);
        end loop;
        -- Stage 1: the weights and the differences. bottom - top = (c - a) * 256 + ((d - c) - (b - a)) * wx.
        wx1 <= weight(i_fx);
        wy1 <= weight(i_fy);
        for n in 0 to 3 loop
          ba := signed('0' & i_b(8 * n + 7 downto 8 * n)) - signed('0' & i_a(8 * n + 7 downto 8 * n));
          dc := signed('0' & i_d(8 * n + 7 downto 8 * n)) - signed('0' & i_c(8 * n + 7 downto 8 * n));
          a1(n)   <= unsigned(i_a(8 * n + 7 downto 8 * n));
          dx1(n)  <= ba;
          dca1(n) <= signed('0' & i_c(8 * n + 7 downto 8 * n)) - signed('0' & i_a(8 * n + 7 downto 8 * n));
          ddx1(n) <= resize(dc, 10) - resize(ba, 10);
        end loop;
        -- Stage 2: top and bottom - top, scale 256. top is in 0 to 65280, the difference is in -65280 to 65280.
        wy2 <= wy1;
        for n in 0 to 3 loop
          t := signed(shift_left(resize(a1(n), 19), 8)) + dx1(n) * signed('0' & wx1);
          top2(n) <= unsigned(t(15 downto 0));
          dv2(n)  <= resize(shift_left(resize(dca1(n), 18), 8) + resize(ddx1(n) * signed('0' & wx1), 18), 18);
        end loop;
        -- Stage 3: the vertical step, scale 65536, and the round to the nearest integer. The result is in 0 to 255.
        for n in 0 to 3 loop
          r := signed(shift_left(resize(top2(n), 28), 8)) + resize(dv2(n) * signed('0' & wy2), 28) + to_signed(32768, 28);
          tex3(8 * n + 7 downto 8 * n) <= std_logic_vector(r(23 downto 16));
        end loop;
      end if;
    end process fixed_filter;
  end generate;

  compact_path : if COMPACT and not FIXED generate
    filter_unit : entity work.gs_texlin_compact
      generic map (SIDE_W => SIDE_W)
      port map (clk, i_valid, i_a, i_b, i_c, i_d, i_fx, i_fy, i_side, o_valid, o_texel, o_side);
  end generate;

  original_path : if not COMPACT and not FIXED generate

  o_valid <= ov;
  o_texel <= otex;
  o_side  <= oside;

  ctl : process (clk)
  begin
    if rising_edge(clk) then
      ch_v  <= i_valid;
      ch_fx <= i_fx;
      ch_fy <= i_fy;
      y_line(1) <= ch_fy;
      for i in 2 to ML + 2 * AL loop
        y_line(i) <= y_line(i - 1);
      end loop;
      tag_line(1) <= ch_v;
      for i in 2 to CHAIN loop
        tag_line(i) <= tag_line(i - 1);
      end loop;
      side_line(1) <= i_side;
      for i in 2 to LATENCY - 1 loop
        side_line(i) <= side_line(i - 1);
      end loop;
      res_v <= tag_line(CHAIN);
      ov    <= res_v;
      if res_v = '1' then
        otex <= res8;
      end if;
      oside <= side_line(LATENCY - 1);
    end if;
  end process ctl;

  g_ch : for n in 0 to 3 generate
    signal ch_fa, ch_fc, ch_d1, ch_d2 : std_logic_vector(31 downto 0) := (others => '0');
    signal a_line, c_line, t_line     : fp_line_t := (others => (others => '0'));
    signal p1, p2, top, bot, ee, m3, fsum : std_logic_vector(31 downto 0);
  begin
    stage : process (clk)
      variable ca, cb, cc, cd : std_logic_vector(7 downto 0);
      variable da, db         : signed(8 downto 0);
      variable ma, mb         : unsigned(8 downto 0);
    begin
      if rising_edge(clk) then
        ca := i_a(8 * n + 7 downto 8 * n);
        cb := i_b(8 * n + 7 downto 8 * n);
        cc := i_c(8 * n + 7 downto 8 * n);
        cd := i_d(8 * n + 7 downto 8 * n);
        da := signed('0' & cb) - signed('0' & ca);
        db := signed('0' & cd) - signed('0' & cc);
        ma := unsigned(abs (da));
        mb := unsigned(abs (db));
        ch_d1 <= int_to_fp(std_logic(da(8)), ma(7 downto 0));
        ch_d2 <= int_to_fp(std_logic(db(8)), mb(7 downto 0));
        ch_fa <= int_to_fp('0', unsigned(ca));
        ch_fc <= int_to_fp('0', unsigned(cc));
        a_line(1) <= ch_fa;
        c_line(1) <= ch_fc;
        t_line(1) <= top;
        for i in 2 to ML loop
          a_line(i) <= a_line(i - 1);
          c_line(i) <= c_line(i - 1);
        end loop;
        for i in 2 to AL + ML loop
          t_line(i) <= t_line(i - 1);
        end loop;
        if tag_line(CHAIN) = '1' then
          res8(8 * n + 7 downto 8 * n) <= round_final(fsum);
        end if;
      end if;
    end process stage;

    mul_a : entity work.fp32_mul
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => ch_v, i_a => ch_d1, i_b => ch_fx, o_valid => open, o_res => p1);
    mul_b : entity work.fp32_mul
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => ch_v, i_a => ch_d2, i_b => ch_fx, o_valid => open, o_res => p2);
    add_top : entity work.fp32_add
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => '1', i_a => a_line(ML), i_b => p1, i_sub => '0', o_valid => open, o_res => top);
    add_bot : entity work.fp32_add
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => '1', i_a => c_line(ML), i_b => p2, i_sub => '0', o_valid => open, o_res => bot);
    add_dif : entity work.fp32_add
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => '1', i_a => bot, i_b => top, i_sub => '1', o_valid => open, o_res => ee);
    mul_c : entity work.fp32_mul
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => '1', i_a => ee, i_b => y_line(ML + 2 * AL), o_valid => open, o_res => m3);
    add_sum : entity work.fp32_add
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => '1', i_a => t_line(AL + ML), i_b => m3, i_sub => '0', o_valid => open, o_res => fsum);
  end generate g_ch;
  end generate original_path;

end architecture rtl;
