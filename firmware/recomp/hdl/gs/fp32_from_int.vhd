-------------------------------------------------------------------------------
-- Title      : Signed 32-bit integer to IEEE binary32, pipelined (PLAN M5)
-- File       : fp32_from_int.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- o_res = float(i_a) for a signed 32-bit integer i_a. This is the C cast float(int).
-- The result has the same bits as the x86 instruction cvtsi2ss (round to nearest
-- even). The result of the value 0 is +0.
-- Interface: one operation in each clock. i_valid goes to o_valid. The latency is
-- FAST=false: 5 clocks. FAST=true: 4 clocks. The unit has no reset. After power-up,
-- o_valid is 0.
-- Stages (the number is the register level):
--  1. Absolute value (the value -2^31 gives 2^31 as an unsigned number). Sign.
--  2. Count the leading zeros.
--  3. Normalise (the leading bit goes to the bit 31).
--  4. Make the record for the rounding. Field E = 126 + 31 - clz. The 7 low bits
--     give the guard bit and the sticky bit. A result is never denormal. A result
--     is never out of range.
--  5. Rounding: fp32_rnd_b. The value 0 replaces the result.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity fp32_from_int is
  generic (
    FAST : boolean := false  -- 4 clocks instead of 5. II remains 1.
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_a     : in  std_logic_vector(31 downto 0);
    o_valid : out std_logic;
    o_res   : out std_logic_vector(31 downto 0)
  );
end entity fp32_from_int;

architecture rtl of fp32_from_int is

  signal vd    : std_logic_vector(1 to 5) := (others => '0');
  signal z_f   : std_logic_vector(1 to 4) := (others => '0');  -- input is 0, level 1 to 4
  signal sg    : std_logic_vector(1 to 3) := (others => '0');

  signal s1_m  : unsigned(31 downto 0) := (others => '0');
  signal s2_m  : unsigned(31 downto 0) := (others => '0');
  signal s2_z  : unsigned(5 downto 0) := (others => '0');
  signal s3_m  : unsigned(31 downto 0) := (others => '0');
  signal s3_z  : unsigned(5 downto 0) := (others => '0');
  signal s4    : fp32_rnd_t := FP32_RND_INIT;
  signal s5    : fp32_t := (others => '0');
  signal fast_res : fp32_t := (others => '0');

begin

  o_valid <= vd(4) when FAST else vd(5);
  o_res   <= fast_res when FAST else s5;

  process (clk)
    variable r : fp32_rnd_t;
  begin
    if rising_edge(clk) then
      vd <= i_valid & vd(1 to 4);

      -- level 1: absolute value
      if i_a(31) = '1' then
        s1_m <= unsigned(not i_a) + 1;
      else
        s1_m <= unsigned(i_a);
      end if;
      if i_a = x"00000000" then
        z_f(1) <= '1';
      else
        z_f(1) <= '0';
      end if;
      sg(1) <= i_a(31);

      -- level 2: leading zeros
      s2_m <= s1_m;
      s2_z <= to_unsigned(fp32_clz(s1_m), 6);
      z_f(2 to 4) <= z_f(1 to 3);
      sg(2) <= sg(1);

      -- level 3: normalise
      s3_m <= shift_left(s2_m, to_integer(s2_z));
      s3_z <= s2_z;
      sg(3) <= sg(2);

      -- level 4: record
      r.sign := sg(3);
      r.sh   := (others => '0');
      r.v    := s3_m(31 downto 7) & (or s3_m(6 downto 0));
      r.ex   := to_signed(157, 12) - signed(resize(s3_z, 12));
      if FAST then
        if z_f(3) = '1' then fast_res <= x"00000000";
        else fast_res <= fp32_rnd_b(r);
        end if;
      else
        s4 <= r;
        -- level 5: rounding
        if z_f(4) = '1' then
          s5 <= x"00000000";
        else
          s5 <= fp32_rnd_b(s4);
        end if;
      end if;
    end if;
  end process;

end architecture rtl;
