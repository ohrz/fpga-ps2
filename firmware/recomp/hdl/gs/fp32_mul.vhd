-------------------------------------------------------------------------------
-- Title      : IEEE binary32 multiplier, pipelined (PLAN M5)
-- File       : fp32_mul.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- o_res = i_a * i_b. The result has the same bits as the x86 instruction mulss
-- (round to nearest even, denormals are real values, NaN rules in fp32_pkg).
-- Interface: one operation in each clock. i_valid goes to o_valid. The latency is
-- FAST=false: FP32_MUL_LATENCY = 9 clocks. FAST=true: 7 clocks.
-- The unit has no reset. After power-up, o_valid is 0.
-- Stages (the number is the register level):
--  1. Unpack the operands. A denormal operand has the exponent 1 and no hidden bit.
--     The unit makes the result for a NaN, an infinity or a zero here (spec).
--  2. Two partial products of the 24-bit mantissas: 24 x 17 bits and 24 x 7 bits.
--     This is the size of one DSP48E2 (27 x 18 bits, signed). The unit uses 2 DSPs.
--     The exponent sum is e = ea + eb - 173.
--  3. Add the partial products. The product has 48 bits.
--  4. Count the leading zeros of the product (up to 47 for denormal operands).
--  5. Normalise the product. The biased exponent is e + 47 - clz.
--  6. Make the record for the rounding. The sticky bit is the OR of the low 23 bits.
--  7..9. Shared rounding: fp32_rnd_a1, fp32_rnd_a2, fp32_rnd_b.
-- The result of a NaN, an infinity or a zero goes in a delay line (spec) and replaces
-- the result of the data path in the last stage.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity fp32_mul is
  generic (
    FAST : boolean := false  -- 7 clocks instead of 9. II remains 1.
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_a     : in  std_logic_vector(31 downto 0);
    i_b     : in  std_logic_vector(31 downto 0);
    o_valid : out std_logic;
    o_res   : out std_logic_vector(31 downto 0)
  );
end entity fp32_mul;

architecture rtl of fp32_mul is

  signal vd   : std_logic_vector(1 to 9) := (others => '0');

  type word_arr_t is array (1 to 8) of fp32_t;
  signal sp_w : word_arr_t := (others => (others => '0'));
  signal sp_f : std_logic_vector(1 to 8) := (others => '0');
  signal sg   : std_logic_vector(1 to 5) := (others => '0');  -- sign of the result, level 1 to 5

  -- level 1
  signal s1_ma, s1_mb : unsigned(23 downto 0) := (others => '0');
  signal s1_ea, s1_eb : unsigned(7 downto 0) := (others => '0');
  -- level 2
  signal s2_p0        : unsigned(40 downto 0) := (others => '0');
  signal s2_p1        : unsigned(30 downto 0) := (others => '0');
  signal s2_e         : signed(11 downto 0) := (others => '0');
  -- level 3
  signal s3_p         : unsigned(47 downto 0) := (others => '0');
  signal s3_e         : signed(11 downto 0) := (others => '0');
  -- level 4
  signal s4_p         : unsigned(47 downto 0) := (others => '0');
  signal s4_clz       : unsigned(5 downto 0) := (others => '0');
  signal s4_e         : signed(11 downto 0) := (others => '0');
  -- level 5
  signal s5_m         : unsigned(47 downto 0) := (others => '0');
  signal s5_e         : signed(11 downto 0) := (others => '0');
  -- level 6 to 9
  signal s6, s7, s8   : fp32_rnd_t := FP32_RND_INIT;
  signal s9           : fp32_t := (others => '0');
  signal fast_res     : fp32_t := (others => '0');

begin

  o_valid <= vd(7) when FAST else vd(9);
  o_res   <= fast_res when FAST else s9;

  process (clk)
    variable spf : std_logic;
    variable spw : fp32_t;
    variable sgn : std_logic;
    variable r   : fp32_rnd_t;
  begin
    if rising_edge(clk) then
      vd <= i_valid & vd(1 to 8);

      -- level 1: unpack and special cases
      sgn := i_a(31) xor i_b(31);
      sg  <= sgn & sg(1 to 4);
      if i_a(30 downto 23) = x"00" then
        s1_ea <= x"01";
        s1_ma <= '0' & unsigned(i_a(22 downto 0));
      else
        s1_ea <= unsigned(i_a(30 downto 23));
        s1_ma <= '1' & unsigned(i_a(22 downto 0));
      end if;
      if i_b(30 downto 23) = x"00" then
        s1_eb <= x"01";
        s1_mb <= '0' & unsigned(i_b(22 downto 0));
      else
        s1_eb <= unsigned(i_b(30 downto 23));
        s1_mb <= '1' & unsigned(i_b(22 downto 0));
      end if;
      spf := '1';
      spw := (others => '0');
      if fp32_is_nan(i_a) then
        spw := fp32_quiet(i_a);
      elsif fp32_is_nan(i_b) then
        spw := fp32_quiet(i_b);
      elsif (fp32_is_inf(i_a) and fp32_is_zero(i_b)) or (fp32_is_zero(i_a) and fp32_is_inf(i_b)) then
        spw := FP32_NAN_DEFAULT;
      elsif fp32_is_inf(i_a) or fp32_is_inf(i_b) then
        spw := sgn & "11111111" & (22 downto 0 => '0');
      elsif fp32_is_zero(i_a) or fp32_is_zero(i_b) then
        spw := sgn & (30 downto 0 => '0');
      else
        spf := '0';
      end if;
      sp_f <= spf & sp_f(1 to 7);
      sp_w <= spw & sp_w(1 to 7);

      -- level 2: partial products (DSP48E2) and exponent sum
      s2_p0 <= s1_ma * s1_mb(16 downto 0);
      s2_p1 <= s1_ma * s1_mb(23 downto 17);
      s2_e  <= signed(resize(s1_ea, 12)) + signed(resize(s1_eb, 12)) - 173;

      -- level 3: sum of the partial products
      s3_p <= resize(s2_p0, 48) + shift_left(resize(s2_p1, 48), 17);
      s3_e <= s2_e;

      -- level 4: leading zeros
      s4_p   <= s3_p;
      s4_clz <= to_unsigned(fp32_clz(s3_p), 6);
      s4_e   <= s3_e;

      -- level 5: normalise. The leading bit goes to the bit 47.
      s5_m <= shift_left(s4_p, to_integer(s4_clz));
      s5_e <= s4_e + 47 - signed(resize(s4_clz, 12));

      -- level 6: record for the rounding
      r.sign := sg(5);
      r.sh   := (others => '0');
      r.v    := s5_m(47 downto 23) & (or s5_m(22 downto 0));
      r.ex   := s5_e;
      s6 <= r;

      -- level 7 to 9: rounding
      if FAST then
        if sp_f(6) = '1' then
          fast_res <= sp_w(6);
        else
          fast_res <= fp32_rnd_b(fp32_rnd_a2(fp32_rnd_a1(s6)));
        end if;
      else
        s7 <= fp32_rnd_a1(s6);
        s8 <= fp32_rnd_a2(s7);
        if sp_f(8) = '1' then
          s9 <= sp_w(8);
        else
          s9 <= fp32_rnd_b(s8);
        end if;
      end if;
    end if;
  end process;

end architecture rtl;
