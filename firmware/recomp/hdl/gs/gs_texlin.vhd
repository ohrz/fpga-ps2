-------------------------------------------------------------------------------
-- Title      : GS bilinear texture filter: blend of 4 texels (PLAN M5)
-- File       : gs_texlin.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Mixes the 4 texels of a bilinear texture sample into one texel. The rules are the
-- rules of the CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp, function sample).
-- For each of the 4 channels (R, G, B, A, each 8 bits), with the texels a (x0, y0), b (x0+1, y0),
-- c (x0, y0+1), d (x0+1, y0+1) and the fractions fx and fy (IEEE single floats, 0 to 1):
--   top    = a + (b - a) * fx
--   bottom = c + (d - c) * fx
--   out    = (int) clamp(top + (bottom - top) * fy + 0.5f, 0, 255)
-- Each float operation is an IEEE single operation with round to nearest even. The CPU
-- GS has no FMA instruction (objdump of raster.cpp.o). The unit uses the units fp32_mul
-- and fp32_add (bit for bit as the x86 SSE instructions, K56) for these operations. The
-- difference b - a is an integer of 9 bits and exact in float, thus the unit makes it as an
-- integer. The last step is a function: out = floor(f + 0.5) for f of 0.5 or more, 1 for
-- f = 0x3EFFFFFF (the float below 0.5: f + 0.5 rounds up to 1.0), else 0. A check
-- of all floats from 0 to 256 shows that this is the same as the C++ expression.
-- Texel format: 32-bit word, byte 0 is R, byte 1 is G, byte 2 is B, byte 3 is A. This is
-- the word of the CPU GS (r | g << 8 | b << 16 | a << 24).
-- Interface: one sample is 4 beats in 4 consecutive clocks (i_valid = 1, i_k = 0, 1, 2, 3 in this order).
--   i_k = 0: texel a, 1: b, 2: c, 3: d. i_fx, i_fy and i_side are taken in the beat with i_k = 3.
--   The unit has no back pressure. The next sample can start in the clock after the beat
--   with i_k = 3 (a sample every 4 clocks at most, the beats of two samples must not overlap).
-- Sideband: i_side goes through the unit and comes out with the result (o_side). The width is the
--   generic SIDE_W. The caller uses it for the data of the sample (vertex colour, TFX).
-- Pipeline (clock edge e takes the beat with i_k = 3):
--   after e        quad register
--   after e + 1    channel 0 in the stage CH (exact integer differences, converted to float)
--   channel c goes through: fp32_mul (fx), fp32_add (top and bottom), fp32_add (bottom - top),
--   fp32_mul (fy), fp32_add (sum), final function, then the 4 channels go into one word.
-- Latency: LATENCY clocks. If clock edge e takes the beat with i_k = 3, o_valid is 1 after
--   clock edge e + LATENCY - 1, with o_texel and o_side. LATENCY is a constant of the unit
--   (see the architecture), 55 clocks. The unit gives one result for each sample.
-- Throughput: one sample (4 channels) in 4 clocks. The units fp32_mul and fp32_add take one
--   operation in each clock. The unit uses 3 fp32_mul and 4 fp32_add.
-- Limits:
--   - fx and fy are in 0 to 1. For other values the result can be outside 0 to 255 and the
--     unit does not clamp it. NaN and infinity: not defined.
--   - The beats of two samples must not overlap. The unit does not check it.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity gs_texlin is
  generic (
    SIDE_W : positive := 1                           -- width of the sideband
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;                         -- one beat of a sample
    i_k     : in  std_logic_vector(1 downto 0);      -- texel index 0 .. 3 (a, b, c, d)
    i_texel : in  std_logic_vector(31 downto 0);     -- RGBA, byte 0 is R
    i_fx    : in  std_logic_vector(31 downto 0);     -- IEEE single, 0 .. 1 (beat 3)
    i_fy    : in  std_logic_vector(31 downto 0);     -- IEEE single, 0 .. 1 (beat 3)
    i_side  : in  std_logic_vector(SIDE_W - 1 downto 0);  -- sideband (beat 3)
    o_valid : out std_logic;                         -- the mixed texel of one sample
    o_texel : out std_logic_vector(31 downto 0);
    o_side  : out std_logic_vector(SIDE_W - 1 downto 0)
  );
end entity gs_texlin;

architecture rtl of gs_texlin is

  -- Clocks from the beat with i_k = 3 to o_valid (see the description)
  -- quad register 1, stage CH 1, the 5 float units, final function 1, output word 1, channel 3 comes 3 clocks after channel 0
  constant LATENCY : natural := 1 + 1 + FP32_MUL_LATENCY + FP32_ADD_LATENCY + FP32_ADD_LATENCY
                                + FP32_MUL_LATENCY + FP32_ADD_LATENCY + 1 + 1 + 3;
  constant CHAIN   : natural := FP32_MUL_LATENCY + FP32_ADD_LATENCY + FP32_ADD_LATENCY
                                + FP32_MUL_LATENCY + FP32_ADD_LATENCY;     -- 48 clocks of float units

  -- the 4 texels of a sample (collected), and the quad register
  type word_arr_t is array (0 to 3) of std_logic_vector(31 downto 0);
  signal tx        : word_arr_t := (others => (others => '0'));
  signal q         : word_arr_t := (others => (others => '0'));
  signal q_fx      : std_logic_vector(31 downto 0) := (others => '0');
  signal q_fy      : std_logic_vector(31 downto 0) := (others => '0');

  -- channel sequencer
  signal ch_busy   : std_logic := '0';
  signal ch_cnt    : unsigned(1 downto 0) := (others => '0');

  -- stage CH: one channel
  signal ch_v      : std_logic := '0';
  signal ch_n      : unsigned(1 downto 0) := (others => '0');
  signal ch_fa     : std_logic_vector(31 downto 0) := (others => '0');
  signal ch_fc     : std_logic_vector(31 downto 0) := (others => '0');
  signal ch_d1     : std_logic_vector(31 downto 0) := (others => '0');
  signal ch_d2     : std_logic_vector(31 downto 0) := (others => '0');
  signal ch_fx     : std_logic_vector(31 downto 0) := (others => '0');
  signal ch_fy     : std_logic_vector(31 downto 0) := (others => '0');

  -- delay lines (the data of a channel goes beside the float units)
  type fp_line_t is array (1 to 29) of std_logic_vector(31 downto 0);
  signal a_line    : fp_line_t := (others => (others => '0'));    -- a: 9 stages
  signal c_line    : fp_line_t := (others => (others => '0'));    -- c: 9 stages
  signal t_line    : fp_line_t := (others => (others => '0'));    -- top: 19 stages
  signal y_line    : fp_line_t := (others => (others => '0'));    -- fy: 29 stages
  type tag_line_t is array (1 to CHAIN) of std_logic_vector(2 downto 0);
  signal tag_line  : tag_line_t := (others => (others => '0'));   -- valid and channel: CHAIN stages
  type side_line_t is array (1 to LATENCY - 1) of std_logic_vector(SIDE_W - 1 downto 0);
  signal side_line : side_line_t := (others => (others => '0'));

  signal p1, p2    : std_logic_vector(31 downto 0);
  signal top, bot  : std_logic_vector(31 downto 0);
  signal ee        : std_logic_vector(31 downto 0);
  signal m3        : std_logic_vector(31 downto 0);
  signal fsum      : std_logic_vector(31 downto 0);

  signal res_v     : std_logic := '0';
  signal res_n     : unsigned(1 downto 0) := (others => '0');
  signal res8      : std_logic_vector(7 downto 0) := (others => '0');
  signal acc       : std_logic_vector(23 downto 0) := (others => '0');

  signal ov        : std_logic := '0';
  signal otex      : std_logic_vector(31 downto 0) := (others => '0');
  signal oside     : std_logic_vector(SIDE_W - 1 downto 0) := (others => '0');

begin

  o_valid <= ov;
  o_texel <= otex;
  o_side  <= oside;

  ----------------------------------------------------------------------------
  -- Collect the 4 texels, then the channel sequencer, stage CH
  ----------------------------------------------------------------------------
  collect : process (clk)
    variable ca, cb, cc, cd : std_logic_vector(7 downto 0);
    variable da, db         : signed(8 downto 0);
    variable ma, mb         : unsigned(8 downto 0);
    variable n              : natural range 0 to 3;
  begin
    if rising_edge(clk) then
      -- collect
      if i_valid = '1' then
        case i_k is
          when "00"   => tx(0) <= i_texel;
          when "01"   => tx(1) <= i_texel;
          when "10"   => tx(2) <= i_texel;
          when others =>
            q(0)    <= tx(0);
            q(1)    <= tx(1);
            q(2)    <= tx(2);
            q(3)    <= i_texel;
            q_fx    <= i_fx;
            q_fy    <= i_fy;
        end case;
      end if;
      -- channel sequencer
      if i_valid = '1' and i_k = "11" then
        ch_busy <= '1';
        ch_cnt  <= (others => '0');
      elsif ch_busy = '1' then
        ch_cnt <= ch_cnt + 1;
        if ch_cnt = 3 then
          ch_busy <= '0';
        end if;
      end if;
      -- stage CH
      ch_v <= ch_busy;
      ch_n <= ch_cnt;
      n    := to_integer(ch_cnt);
      ca   := q(0)(8 * n + 7 downto 8 * n);
      cb   := q(1)(8 * n + 7 downto 8 * n);
      cc   := q(2)(8 * n + 7 downto 8 * n);
      cd   := q(3)(8 * n + 7 downto 8 * n);
      da   := signed('0' & cb) - signed('0' & ca);
      db   := signed('0' & cd) - signed('0' & cc);
      ma   := unsigned(abs (da));
      mb   := unsigned(abs (db));
      ch_d1 <= int_to_fp(std_logic(da(8)), ma(7 downto 0));
      ch_d2 <= int_to_fp(std_logic(db(8)), mb(7 downto 0));
      ch_fa <= int_to_fp('0', unsigned(ca));
      ch_fc <= int_to_fp('0', unsigned(cc));
      ch_fx <= q_fx;
      ch_fy <= q_fy;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- Float units. The inputs of a unit are the registers of the stage before.
  ----------------------------------------------------------------------------
  mul_a : entity work.fp32_mul
    port map (clk => clk, i_valid => ch_v, i_a => ch_d1, i_b => ch_fx, o_valid => open, o_res => p1);

  mul_b : entity work.fp32_mul
    port map (clk => clk, i_valid => ch_v, i_a => ch_d2, i_b => ch_fx, o_valid => open, o_res => p2);

  add_top : entity work.fp32_add
    port map (clk => clk, i_valid => '1', i_a => a_line(9), i_b => p1, i_sub => '0', o_valid => open, o_res => top);

  add_bot : entity work.fp32_add
    port map (clk => clk, i_valid => '1', i_a => c_line(9), i_b => p2, i_sub => '0', o_valid => open, o_res => bot);

  add_dif : entity work.fp32_add
    port map (clk => clk, i_valid => '1', i_a => bot, i_b => top, i_sub => '1', o_valid => open, o_res => ee);

  mul_c : entity work.fp32_mul
    port map (clk => clk, i_valid => '1', i_a => ee, i_b => y_line(29), o_valid => open, o_res => m3);

  add_sum : entity work.fp32_add
    port map (clk => clk, i_valid => '1', i_a => t_line(19), i_b => m3, i_sub => '0', o_valid => open, o_res => fsum);

  ----------------------------------------------------------------------------
  -- Delay lines, the final function and the output word
  ----------------------------------------------------------------------------
  lines : process (clk)
  begin
    if rising_edge(clk) then
      a_line(1) <= ch_fa;
      c_line(1) <= ch_fc;
      y_line(1) <= ch_fy;
      t_line(1) <= top;
      tag_line(1) <= ch_v & std_logic_vector(ch_n);
      side_line(1) <= i_side;
      for i in 2 to 9 loop
        a_line(i) <= a_line(i - 1);
        c_line(i) <= c_line(i - 1);
      end loop;
      for i in 2 to 29 loop
        y_line(i) <= y_line(i - 1);
      end loop;
      for i in 2 to 19 loop
        t_line(i) <= t_line(i - 1);
      end loop;
      for i in 2 to CHAIN loop
        tag_line(i) <= tag_line(i - 1);
      end loop;
      for i in 2 to LATENCY - 1 loop
        side_line(i) <= side_line(i - 1);
      end loop;
      -- final function
      res_v <= tag_line(CHAIN)(2);
      res_n <= unsigned(tag_line(CHAIN)(1 downto 0));
      if tag_line(CHAIN)(2) = '1' then
        res8 <= round_final(fsum);
      end if;
      -- the four channels go into one word
      ov <= '0';
      if res_v = '1' then
        case res_n is
          when "00"   => acc(7 downto 0)   <= res8;
          when "01"   => acc(15 downto 8)  <= res8;
          when "10"   => acc(23 downto 16) <= res8;
          when others =>
            ov    <= '1';
            otex  <= res8 & acc;
        end case;
      end if;
      oside <= side_line(LATENCY - 1);
    end if;
  end process;

end architecture rtl;
