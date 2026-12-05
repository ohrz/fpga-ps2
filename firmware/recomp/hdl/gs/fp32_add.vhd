-------------------------------------------------------------------------------
-- Title      : IEEE binary32 adder and subtractor, pipelined (PLAN M5)
-- File       : fp32_add.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- o_res = i_a + i_b if i_sub = '0', and i_a - i_b if i_sub = '1'. The result has
-- the same bits as the x86 instructions addss and subss (round to nearest even,
-- denormals are real values, NaN rules in fp32_pkg).
-- Interface: one operation in each clock. i_valid goes to o_valid. The latency is
-- FAST=false: FP32_ADD_LATENCY = 10 clocks. FAST=true: 8 clocks.
-- The unit has no reset. After power-up, o_valid is 0.
-- Stages (the number is the register level):
--  1. Compare the magnitudes and swap the operands: x has the larger magnitude.
--     The unit makes the result for a NaN or an infinity here (spec).
--  2. Unpack. The exponent difference d = ex - ey. The effective operation es.
--  3. Align, part 1: shift y right by 16 and 8 (jam).
--  4. Align, part 2: shift y right by 4, 2 and 1 (jam).
--  5. Add or subtract the 27-bit mantissas. Three extra bits are guard, round
--     and sticky. The sticky bit is the OR of all bits shifted out.
--  6. Count the leading zeros of the sum.
--  7. Normalise. Make the record for the rounding. An exact zero sum gives +0
--     if the operands have different signs, else the sign of the operands.
--  8..10. Shared rounding: fp32_rnd_a1, fp32_rnd_a2, fp32_rnd_b.
-- The result of a NaN or an infinity goes in a delay line (spec) and replaces the
-- result of the data path in the last stage.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity fp32_add is
  generic (
    FAST : boolean := false  -- 8 clocks instead of 10. II remains 1.
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_a     : in  std_logic_vector(31 downto 0);
    i_b     : in  std_logic_vector(31 downto 0);
    i_sub   : in  std_logic;
    o_valid : out std_logic;
    o_res   : out std_logic_vector(31 downto 0)
  );
end entity fp32_add;

architecture rtl of fp32_add is

  signal vd   : std_logic_vector(1 to 10) := (others => '0');

  -- result of a NaN or an infinity: flag and word, level 1 to 9
  type word_arr_t is array (1 to 9) of fp32_t;
  signal sp_w : word_arr_t := (others => (others => '0'));
  signal sp_f : std_logic_vector(1 to 9) := (others => '0');

  -- level 1
  signal s1_x, s1_y : fp32_t := (others => '0');
  -- level 2
  signal s2_mx, s2_my : unsigned(23 downto 0) := (others => '0');
  signal s2_d         : unsigned(7 downto 0) := (others => '0');
  signal s2_e         : unsigned(7 downto 0) := (others => '0');
  signal s2_sx, s2_es : std_logic := '0';
  -- level 3
  signal s3_mx, s3_my : unsigned(26 downto 0) := (others => '0');
  signal s3_dl        : unsigned(2 downto 0) := (others => '0');
  signal s3_e         : unsigned(7 downto 0) := (others => '0');
  signal s3_sx, s3_es : std_logic := '0';
  -- level 4
  signal s4_mx, s4_my : unsigned(26 downto 0) := (others => '0');
  signal s4_e         : unsigned(7 downto 0) := (others => '0');
  signal s4_sx, s4_es : std_logic := '0';
  -- level 5
  signal s5_sum       : unsigned(27 downto 0) := (others => '0');
  signal s5_e         : unsigned(7 downto 0) := (others => '0');
  signal s5_sx, s5_es : std_logic := '0';
  -- level 6
  signal s6_sum       : unsigned(27 downto 0) := (others => '0');
  signal s6_clz       : unsigned(4 downto 0) := (others => '0');
  signal s6_e         : unsigned(7 downto 0) := (others => '0');
  signal s6_sx, s6_es : std_logic := '0';
  -- level 7 to 10
  signal s7, s8, s9   : fp32_rnd_t := FP32_RND_INIT;
  signal s10          : fp32_t := (others => '0');
  signal fast_res     : fp32_t := (others => '0');

begin

  o_valid <= vd(8) when FAST else vd(10);
  o_res   <= fast_res when FAST else s10;

  process (clk)
    variable b_eff   : fp32_t;
    variable x, y    : fp32_t;
    variable spf     : std_logic;
    variable spw     : fp32_t;
    variable ex, ey  : unsigned(7 downto 0);
    variable dd      : unsigned(4 downto 0);
    variable sum     : unsigned(27 downto 0);
    variable shifted : unsigned(27 downto 0);
    variable r       : fp32_rnd_t;
    variable e12     : signed(11 downto 0);
  begin
    if rising_edge(clk) then
      vd <= i_valid & vd(1 to 9);

      -- level 1: swap and special cases
      b_eff := (i_b(31) xor i_sub) & i_b(30 downto 0);
      if unsigned(b_eff(30 downto 0)) > unsigned(i_a(30 downto 0)) then
        x := b_eff;
        y := i_a;
      else
        x := i_a;
        y := b_eff;
      end if;
      s1_x <= x;
      s1_y <= y;
      spf := '1';
      spw := (others => '0');
      if fp32_is_nan(i_a) then
        spw := fp32_quiet(i_a);
      elsif fp32_is_nan(i_b) then
        spw := fp32_quiet(i_b);
      elsif fp32_is_inf(i_a) and fp32_is_inf(i_b) then
        if i_a(31) = b_eff(31) then
          spw := i_a;
        else
          spw := FP32_NAN_DEFAULT;
        end if;
      elsif fp32_is_inf(i_a) then
        spw := i_a;
      elsif fp32_is_inf(i_b) then
        spw := b_eff;
      else
        spf := '0';
      end if;
      sp_f <= spf & sp_f(1 to 8);
      sp_w <= spw & sp_w(1 to 8);

      -- level 2: unpack
      if s1_x(30 downto 23) = x"00" then
        ex := x"01";
        s2_mx <= '0' & unsigned(s1_x(22 downto 0));
      else
        ex := unsigned(s1_x(30 downto 23));
        s2_mx <= '1' & unsigned(s1_x(22 downto 0));
      end if;
      if s1_y(30 downto 23) = x"00" then
        ey := x"01";
        s2_my <= '0' & unsigned(s1_y(22 downto 0));
      else
        ey := unsigned(s1_y(30 downto 23));
        s2_my <= '1' & unsigned(s1_y(22 downto 0));
      end if;
      s2_d  <= ex - ey;
      s2_e  <= ex;
      s2_sx <= s1_x(31);
      s2_es <= s1_x(31) xor s1_y(31);

      -- level 3: align, part 1. A difference of 32 or more shifts all bits out.
      if s2_d(7 downto 5) /= "000" then
        dd := (others => '1');
      else
        dd := s2_d(4 downto 0);
      end if;
      s3_mx <= s2_mx & "000";
      s3_my <= fp32_shr_jam(s2_my & "000", dd(4 downto 3) & "000");
      s3_dl <= dd(2 downto 0);
      s3_e  <= s2_e;
      s3_sx <= s2_sx;
      s3_es <= s2_es;

      -- level 4: align, part 2
      s4_mx <= s3_mx;
      s4_my <= fp32_shr_jam(s3_my, "00" & s3_dl);
      s4_e  <= s3_e;
      s4_sx <= s3_sx;
      s4_es <= s3_es;

      -- level 5: add or subtract
      if s4_es = '1' then
        s5_sum <= ('0' & s4_mx) - ('0' & s4_my);
      else
        s5_sum <= ('0' & s4_mx) + ('0' & s4_my);
      end if;
      s5_e  <= s4_e;
      s5_sx <= s4_sx;
      s5_es <= s4_es;

      -- level 6: leading zeros
      s6_sum <= s5_sum;
      s6_clz <= to_unsigned(fp32_clz(s5_sum), 5);
      s6_e   <= s5_e;
      s6_sx  <= s5_sx;
      s6_es  <= s5_es;

      -- level 7: normalise. The leading bit goes to the bit 27. The exponent of the
      -- bit 27 is ex + 1.
      shifted := shift_left(s6_sum, to_integer(s6_clz));
      e12 := signed(resize(s6_e, 12)) + 1 - signed(resize(s6_clz, 12));
      r.sign := s6_sx;
      r.sh   := (others => '0');
      r.v    := shifted(27 downto 3) & (shifted(2) or shifted(1) or shifted(0));
      r.ex   := e12;
      if s6_sum = to_unsigned(0, 28) then
        -- exact zero: field E of the result is 0. The sign is + if the signs differ.
        r.ex   := (others => '0');
        r.sign := s6_sx and not s6_es;
      end if;
      s7 <= r;

      -- level 8 to 10: rounding
      -- The optional path combines the three exact rounding functions.
      -- Its combinational delay needs synthesis before hardware use.
      if FAST then
        if sp_f(7) = '1' then
          fast_res <= sp_w(7);
        else
          fast_res <= fp32_rnd_b(fp32_rnd_a2(fp32_rnd_a1(s7)));
        end if;
      else
        s8 <= fp32_rnd_a1(s7);
        s9 <= fp32_rnd_a2(s8);
        if sp_f(9) = '1' then
          s10 <= sp_w(9);
        else
          s10 <= fp32_rnd_b(s9);
        end if;
      end if;
    end if;
  end process;

end architecture rtl;
