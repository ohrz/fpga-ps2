-------------------------------------------------------------------------------
-- Title      : IEEE binary32 to signed 32-bit integer, truncate or floor (PLAN M5)
-- File       : fp32_to_int.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- If i_floor = '0': o_res = (int)i_a, a truncation toward zero. The result has the
-- same bits as the x86 instruction cvttss2si.
-- If i_floor = '1': o_res = (int)floorf(i_a), a rounding toward minus infinity and
-- then the C cast. The unit uses the same data path. A negative value with a
-- fraction gets one less than the truncated value.
-- A NaN, an infinity and a value out of the range of int32 give 0x80000000. The
-- value -2^31 gives the same bits. Thus the unit has no special case for it.
-- A denormal value and the value -0.0 give 0 (trunc), or 0 and -1 (floor, if the
-- value is negative and not zero).
-- Interface: one operation in each clock. i_valid goes to o_valid. The latency is
-- FAST=false: 4 clocks. FAST=true: 3 clocks. The unit has no reset. After power-up,
-- o_valid is 0.
-- Stages (the number is the register level):
--  1. Unpack. k = exponent field - 127. Flags: out of range (field 158 or more),
--     below 1 (field less than 127), value not zero.
--  2. Shift right by 31 - k, part 1 (16 and 8). The shifted-out bits go (OR)
--     into the bit 0 (jam).
--  3. Shift right, part 2 (4, 2 and 1). The bit 0 is now the fraction flag.
--  4. Negate for a negative value. For floor, a fraction flag gives -(I + 1). Select
--     the result for a value out of range.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity fp32_to_int is
  generic (
    FAST : boolean := false  -- 3 clocks instead of 4. II remains 1.
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_a     : in  std_logic_vector(31 downto 0);
    i_floor : in  std_logic;
    o_valid : out std_logic;
    o_res   : out std_logic_vector(31 downto 0)
  );
end entity fp32_to_int;

architecture rtl of fp32_to_int is

  signal vd   : std_logic_vector(1 to 4) := (others => '0');
  -- flags of level 1 to 3: sign, out of range, below 1, value not zero, floor
  signal sg   : std_logic_vector(1 to 3) := (others => '0');
  signal ovf  : std_logic_vector(1 to 3) := (others => '0');
  signal tiny : std_logic_vector(1 to 3) := (others => '0');
  signal nz   : std_logic_vector(1 to 3) := (others => '0');
  signal fl   : std_logic_vector(1 to 3) := (others => '0');

  signal s1_v  : unsigned(32 downto 0) := (others => '0');
  signal s1_sh : unsigned(4 downto 0) := (others => '0');
  signal s2_v  : unsigned(32 downto 0) := (others => '0');
  signal s2_sl : unsigned(2 downto 0) := (others => '0');
  signal s3_v  : unsigned(32 downto 0) := (others => '0');
  signal s4    : std_logic_vector(31 downto 0) := (others => '0');

begin

  o_valid <= vd(3) when FAST else vd(4);
  o_res   <= s4;

  process (clk)
    variable ex8  : unsigned(7 downto 0);
    variable k    : unsigned(7 downto 0);
    variable ip   : unsigned(31 downto 0);
    variable fnz  : std_logic;
    variable neg  : unsigned(31 downto 0);
    variable cin  : unsigned(0 downto 0);
    variable shifted : unsigned(32 downto 0);
    variable stage : natural range 2 to 3;
  begin
    if rising_edge(clk) then
      vd <= i_valid & vd(1 to 3);

      -- level 1: unpack. The value is m24 * 2^(k - 23). The vector v has 8 zero bits
      -- below m24 and one jam bit, thus the bit 32 is the leading bit of m24.
      ex8 := unsigned(i_a(30 downto 23));
      k   := ex8 - 127;
      if ex8 = x"00" then
        s1_v <= '0' & unsigned(i_a(22 downto 0)) & to_unsigned(0, 9);
      else
        s1_v <= '1' & unsigned(i_a(22 downto 0)) & to_unsigned(0, 9);
      end if;
      s1_sh   <= not k(4 downto 0);  -- 31 - k
      sg(1)   <= i_a(31);
      fl(1)   <= i_floor;
      if ex8 >= 158 then
        ovf(1) <= '1';
      else
        ovf(1) <= '0';
      end if;
      if ex8 < 127 then
        tiny(1) <= '1';
      else
        tiny(1) <= '0';
      end if;
      if i_a(30 downto 0) /= (30 downto 0 => '0') then
        nz(1) <= '1';
      else
        nz(1) <= '0';
      end if;

      -- level 2: shift, part 1
      s2_v  <= fp32_shr_jam(s1_v, s1_sh(4 downto 3) & "000");
      s2_sl <= s1_sh(2 downto 0);
      sg(2) <= sg(1);  fl(2) <= fl(1);  ovf(2) <= ovf(1);  tiny(2) <= tiny(1);  nz(2) <= nz(1);

      -- level 3: shift, part 2
      s3_v  <= fp32_shr_jam(s2_v, "00" & s2_sl);
      sg(3) <= sg(2);  fl(3) <= fl(2);  ovf(3) <= ovf(2);  tiny(3) <= tiny(2);  nz(3) <= nz(2);

      -- FAST combines the last shift and sign selection at level 3.
      stage := 3;
      shifted := s3_v;
      if FAST then
        stage := 2;
        shifted := fp32_shr_jam(s2_v, "00" & s2_sl);
      end if;
      ip  := shifted(32 downto 1);
      fnz := shifted(0);
      if tiny(stage) = '1' then
        ip  := (others => '0');
        fnz := nz(stage);
      end if;
      if sg(stage) = '1' then
        -- -I = not I + 1. For floor with a fraction: -(I + 1) = not I.
        if fl(stage) = '1' and fnz = '1' then
          cin(0) := '0';
        else
          cin(0) := '1';
        end if;
        neg := (not ip) + resize(cin, 32);
        s4  <= std_logic_vector(neg);
      else
        s4 <= std_logic_vector(ip);
      end if;
      if ovf(stage) = '1' then
        s4 <= x"80000000";
      end if;
    end if;
  end process;

end architecture rtl;
