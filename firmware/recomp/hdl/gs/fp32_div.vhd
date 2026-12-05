-------------------------------------------------------------------------------
-- Title      : IEEE binary32 divider, pipelined digit recurrence (PLAN M5)
-- File       : fp32_div.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- o_res = i_a / i_b. The result has the same bits as the x86 instruction divss
-- (round to nearest even, denormals are real values, NaN rules in fp32_pkg).
-- Interface: one operation in each clock (throughput 1 per clock). i_valid goes to
-- o_valid. FAST=false: 33 clocks. FAST=true: 20 clocks. The unit has no reset.
-- After power-up, o_valid is 0. The unit is large: it has one stage for each
-- quotient bit (26 stages), or two bits per stage with FAST=true (13 stages).
-- Stages (the number is the register level):
--  1. Unpack the operands. A denormal operand has the exponent 1 and no hidden bit.
--     The unit makes the result for a NaN, an infinity or a zero here (spec).
--  2. Count the leading zeros of both mantissas.
--  3. Normalise both mantissas (the bit 23 is 1). Exponent: ea - cza - eb + czb + 127.
--  4..29. Restoring division, one quotient bit in each stage. The unit computes
--     Q = floor(N * 2^25 / D) with 26 bits (N and D are the normalised mantissas).
--     N / D is greater than 1/2 and less than 2. Thus the bit 24 or the bit 25 of Q is 1.
--     The remainder after the last stage gives the sticky bit.
--  30. Make the record for the rounding. If Q(25) = 1, the value is Q(25 downto 1)
--     and the sticky bit is Q(0) or the remainder. Else the value is Q(24 downto 0),
--     the sticky bit is the remainder, and the exponent is one less.
--  31..33. Shared rounding: fp32_rnd_a1, fp32_rnd_a2, fp32_rnd_b.
-- The result of a NaN, an infinity or a zero goes in a delay line (spec) and replaces
-- the result of the data path in the last stage.
-- Special cases: x/0 is infinity (x not zero and not NaN). 0/0 and inf/inf are
-- the default NaN. 0/x is zero. x/inf is zero. inf/x is infinity.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity fp32_div is
  generic (
    FAST : boolean := false  -- 20 clocks instead of 33. II remains 1.
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_a     : in  std_logic_vector(31 downto 0);
    i_b     : in  std_logic_vector(31 downto 0);
    o_valid : out std_logic;
    o_res   : out std_logic_vector(31 downto 0)
  );
end entity fp32_div;

architecture rtl of fp32_div is

  constant NQ : natural := 26;  -- quotient bits
  function bits_per_stage return positive is
  begin
    if FAST then return 2; else return 1; end if;
  end function;
  constant BPS : positive := bits_per_stage;
  constant NS : positive := NQ / BPS;
  constant LAT : positive := NS + 7;

  signal vd   : std_logic_vector(1 to LAT) := (others => '0');

  type word_arr_t is array (1 to LAT - 1) of fp32_t;
  signal sp_w : word_arr_t := (others => (others => '0'));
  signal sp_f : std_logic_vector(1 to LAT - 1) := (others => '0');

  -- exponent and sign of the data path, level 3 to 29
  type ex_arr_t is array (3 to 3 + NS) of signed(11 downto 0);
  signal ex_d : ex_arr_t := (others => (others => '0'));
  signal sg_d : std_logic_vector(1 to 3 + NS) := (others => '0');

  -- level 1
  signal s1_ma, s1_mb : unsigned(23 downto 0) := (others => '0');
  signal s1_ea, s1_eb : unsigned(7 downto 0) := (others => '0');
  -- level 2
  signal s2_ma, s2_mb : unsigned(23 downto 0) := (others => '0');
  signal s2_ea, s2_eb : unsigned(7 downto 0) := (others => '0');
  signal s2_za, s2_zb : unsigned(4 downto 0) := (others => '0');

  -- division stages: level 3 + i holds the state after i quotient bits
  type rem_arr_t is array (0 to NS - 1) of unsigned(24 downto 0);
  type den_arr_t is array (0 to NS - 1) of unsigned(23 downto 0);
  type quo_arr_t is array (0 to NS) of unsigned(NQ - 1 downto 0);
  signal d_rem  : rem_arr_t := (others => (others => '0'));
  signal d_den  : den_arr_t := (others => (others => '0'));
  signal d_quo  : quo_arr_t := (others => (others => '0'));
  signal d_nz   : std_logic := '0';

  -- level 30 to 33
  signal s30, s31, s32 : fp32_rnd_t := FP32_RND_INIT;
  signal s33           : fp32_t := (others => '0');

begin

  o_valid <= vd(LAT);
  o_res   <= s33;

  process (clk)
    variable spf   : std_logic;
    variable spw   : fp32_t;
    variable sgn   : std_logic;
    variable za, zb : natural;
    variable t     : unsigned(24 downto 0);
    variable dd    : unsigned(24 downto 0);
    variable rm    : unsigned(24 downto 0);
    variable g     : std_logic;
    variable r     : fp32_rnd_t;
    variable q     : unsigned(NQ - 1 downto 0);
    variable e12   : signed(11 downto 0);
  begin
    if rising_edge(clk) then
      vd <= i_valid & vd(1 to LAT - 1);

      -- level 1: unpack and special cases
      sgn := i_a(31) xor i_b(31);
      sg_d(1) <= sgn;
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
      elsif (fp32_is_inf(i_a) and fp32_is_inf(i_b)) or (fp32_is_zero(i_a) and fp32_is_zero(i_b)) then
        spw := FP32_NAN_DEFAULT;
      elsif fp32_is_inf(i_a) or fp32_is_zero(i_b) then
        spw := sgn & "11111111" & (22 downto 0 => '0');
      elsif fp32_is_inf(i_b) or fp32_is_zero(i_a) then
        spw := sgn & (30 downto 0 => '0');
      else
        spf := '0';
      end if;
      sp_f <= spf & sp_f(1 to LAT - 2);
      sp_w <= spw & sp_w(1 to LAT - 2);

      -- level 2: leading zeros
      s2_ma <= s1_ma;
      s2_mb <= s1_mb;
      s2_ea <= s1_ea;
      s2_eb <= s1_eb;
      s2_za <= to_unsigned(fp32_clz(s1_ma), 5);
      s2_zb <= to_unsigned(fp32_clz(s1_mb), 5);
      sg_d(2) <= sg_d(1);

      -- level 3: normalise and exponent. The remainder starts as N.
      d_rem(0) <= '0' & shift_left(s2_ma, to_integer(s2_za));
      d_den(0) <= shift_left(s2_mb, to_integer(s2_zb));
      d_quo(0) <= (others => '0');
      ex_d(3)  <= signed(resize(s2_ea, 12)) - signed(resize(s2_za, 12))
                  - signed(resize(s2_eb, 12)) + signed(resize(s2_zb, 12)) + 127;
      sg_d(3)  <= sg_d(2);

      -- Each stage evaluates one or two exact restoring steps.
      -- Keep the unshifted final remainder for the sticky bit.
      for i in 1 to NS loop
        t  := d_rem(i - 1);
        dd := '0' & d_den(i - 1);
        q := d_quo(i - 1);
        for bit_index in 1 to BPS loop
          if t >= dd then
            rm := t - dd;
            g  := '1';
          else
            rm := t;
            g  := '0';
          end if;
          q := q(NQ - 2 downto 0) & g;
          t := rm(23 downto 0) & '0';
        end loop;
        d_quo(i) <= q;
        ex_d(3 + i) <= ex_d(2 + i);
        sg_d(3 + i) <= sg_d(2 + i);
        if i < NS then
          d_rem(i) <= t;
          d_den(i) <= d_den(i - 1);
        else
          d_nz <= or rm;
        end if;
      end loop;

      -- level 30: record for the rounding
      q := d_quo(NS);
      r.sign := sg_d(3 + NS);
      r.sh   := (others => '0');
      if q(25) = '1' then
        r.v  := q(25 downto 1) & (q(0) or d_nz);
        r.ex := ex_d(3 + NS);
      else
        r.v  := q(24 downto 0) & d_nz;
        r.ex := ex_d(3 + NS) - 1;
      end if;
      s30 <= r;

      -- level 31 to 33: rounding
      s31 <= fp32_rnd_a1(s30);
      s32 <= fp32_rnd_a2(s31);
      if sp_f(LAT - 1) = '1' then
        s33 <= sp_w(LAT - 1);
      else
        s33 <= fp32_rnd_b(s32);
      end if;
    end if;
  end process;

end architecture rtl;
