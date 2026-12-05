-------------------------------------------------------------------------------
-- Title      : GS triangle rasterizer with Gouraud colour and Z (PLAN O6 study)
-- File       : gs_tri_iip.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Draws one TRIANGLE primitive with colour (IIP = 0 or 1) and Z, no texture, no fog.
-- The coverage rules are the rules of gs_tri.vhd. This unit adds the interpolation
-- of R, G, B, A and Z. It repeats the float operations of the CPU GS of
-- ps2-native-recomp (runtime/src/gs/raster.cpp: triangle, lerp3) bit for bit.
-- Float sequence of one triangle and of one pixel (see tb/tri_iip_big_vectors.cpp):
--   ma, mb = the two products of the area, each rounded to 24 bits (RN24)
--   area = RN24(ma - mb)
--   inv = 1.0f / area       (one divide for each triangle, serial radix 4, 13 clocks)
--   e0, e1 = the edge values: RN24 of the difference of two RN24 products
--   w0 = e0 * inv, w1 = e1 * inv, w2 = (1.0f - w0) - w1
--   colour = (c0 + (c1 - c0) * w1) + (c2 - c0) * w2      (float, cut toward zero, low 8 bits)
--   Z      = (z0 + (z1 - z0) * w1) + (z2 - z0) * w2      (double, clamp, cut toward zero)
-- RN24 and RN53 mean: round to nearest even at 24 bits (float) and at 53 bits (double).
-- Each operation gives the exact result of its two operands, rounded once. This is the rule of
-- the CPU GS (no FMA instruction). The positions have 1/16 pixel steps, thus they are exact in
-- float. Only a product of two positions needs the rounding. The coverage uses the order of the
-- rounded products (see gs_tri.vhd). The rule is exact for all 16-bit vertex positions. The port
-- o_over stays for the compatibility and is always 0.
-- IIP = 0: the colour of vertex 2 for all pixels (the CPU GS uses it). Z is always interpolated.
--
-- Number format of the data path (float steps with integer mantissas, no wide integer):
--   A value is (sign, m, e) = (-1)^sign * m * 2^e. The mantissa m is an unsigned integer of 24 bits
--   (53 bits for Z). Its top bit is 1, or m = 0 (the value 0). The exponent e has 9 bits (signed).
--   A value has no denormal form, no infinity and no NaN. The ranges of this unit do not need them:
--   the weights are between 2**-60 and 2**12, the colour values and Z are at most 2**44.
-- Units in this file (each takes one operation in each clock and has a fixed latency):
--   iipf_add  adder (N = 24 or 53): compare the exponents, swap, align with guard, round and sticky
--             bit, add or subtract, count the leading zeros, normalise, round. ADD_LAT = 9 clocks.
--   iipf_mul  multiplier of two mantissas with the top bit 1: the product has its top bit at one of
--             two positions. Thus a window of two cases selects the 24 or 53 bits. The rounding bits
--             are the next bit (guard) and the OR of all lower bits (sticky). MUL_LAT = 6 clocks.
--             The mantissa products use DSP48E2 blocks: 24 x 16 bits and 24 x 8 or 24 x 16 bits.
-- Z (the argument for the data path of Z): z0, z1 and z2 have 32 bits, a difference has at most 32
--   bits and a weight has 24 bits. The exact product of a difference and a weight has at most 56
--   bits. The rounding to 53 bits removes only 3 bits (case 1) or 2 bits (case 0). Thus the double
--   rounding of a product is the same two-case window as in the float units. A narrower data path is
--   not exact: the rounding of z0 + product to 53 bits decides the integer part if the exact sum is
--   less than 2**-21 below an integer (K48: a Z product without rounding changes one pixel in a million).
--   A wider data path is not necessary: the sum of two values with 53 bits needs 53 bits and the three
--   bits guard, round and sticky, for any exponent difference. The shift of the smaller value stops at
--   56 positions, because the lost bits then only give the sticky bit. z0 and the differences become
--   normalised floats once for each triangle (setup states). The cut of the last sum to the integer
--   is a shift of the mantissa by the exponent, a clamp to 0 and 2**32 - 1, no rounding.
-- The colour channels use the same units: the differences c1 - c0 and c2 - c0 have at most 8 bits.
--   The product of such a difference and a weight has 32 bits, thus RN24 removes at most 8 bits.
--   The cut to the integer is a shift of the 24-bit mantissa: only the low 8 bits of the integer are
--   needed. A value of 2**31 or more gives 0 in the low 8 bits, as the x86 conversion does.
-- Inputs: SCISSOR, XYOFFSET, SCANMSK, IIP, the three XYZ2 values (X, Y in bits
-- 31..0, Z in bits 63..32) and the RGBAQ value of each vertex (colour in bits
-- 31..0). The unit keeps a copy of the inputs at the start pulse.
-- Interface: as gs_tri. i_start (pulse, only if o_busy = 0) starts the unit. Then
-- o_valid = 1 shows one pixel (o_x, o_y, o_rgba, o_z). The pixel passes if
-- i_ready = 1 at the clock. o_done is a pulse of 1 clock after the last pixel.
-- o_valid is 0 with o_done.
-- Sequence for one triangle (clocks):
--   S_U1 .. S_U5  differences, box, Z and colour values as floats (5 clocks)
--   S_AREA        the two products of the area go through the pipeline of the edge values (the area is
--                 the edge value e0 at the first vertex): 1 clock to start, 12 clocks to the result
--   S_DIV         serial division inv = 1.0f / area, radix 4, 13 clocks, S_U9 rounds the result (1 clock)
--   S_RUN         one scan position in each clock (box of the vertices, clipped to SCISSOR).
--                 STEP = 2: only the positions of the lattice LAT_X, LAT_Y (one quarter of the box)
--   Latency from i_start to the first pixel: 101 clocks (the version with wide integers: 71 clocks).
-- Pixel pipeline (register levels t1 to t12, then the float units):
--   t1 sizes and signs of the 6 position differences
--   t2 products of the sizes (6 DSP, 17 x 17 bits)
--   t3 one-hot code of the bits that the RN24 of a product removes (0 to 10)
--   t4 guard, lsb and sticky bit, product with the low bits cleared
--   t5 rounded products (add the rounding bit)
--   t6 differences of the rounded products (exact, 36 bits)
--   t7 size, sign and zero flag of the differences
--   t8 inside rule (sign of the differences, tie rule for 0), leading zeros of the size
--   t9 .. t12 normalise to 24 bits, round to nearest even: the edge values e0 and e1 as floats
--   then: w0 and w1 (iipf_mul), 1 - w0, w2 = (1 - w0) - w1 (iipf_add), the colour and Z (iipf_mul
--   and iipf_add), the cut to the integer (2 clocks). Latency from the scan position to the FIFO
--   input: 53 clocks.
-- Flow control: the pipeline does not stop. Each scan position takes one credit. A pixel gives the
--   credit back when the consumer takes it out of the FIFO (DEPTH = 64 entries). A position that
--   is not in the triangle gives it back at t8. The scan stops if no credit is left. Thus the FIFO
--   never overflows and i_ready needs no path into the pipeline.
-- A stage changes its registers only if its data are valid (valid bit in each unit). This saves
--   power and simulation time. The valid bits have no reset in the units. The valid bits of the pixel
--   path have a reset (vpd, vp8 .. vp12).
-- The code has no loop with a variable range.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-------------------------------------------------------------------------------
-- Constants and functions of the float units iipf_add and iipf_mul.
-- EW is the width of an exponent. ADD_LAT and MUL_LAT are the latencies of the units in clocks.
-------------------------------------------------------------------------------
package iipf_pkg is
  constant EW      : natural := 9;
  constant ADD_LAT : natural := 9;
  constant MUL_LAT : natural := 6;
  subtype exp_t is signed(EW - 1 downto 0);
  -- number of leading zeros of x (the length of x if x is 0)
  function clz(x : unsigned) return natural;
end package iipf_pkg;

package body iipf_pkg is
  function clz(x : unsigned) return natural is
    variable v : unsigned(x'length - 1 downto 0) := x;
    variable n : natural := x'length;
  begin
    for i in 0 to v'high loop
      if v(i) = '1' then
        n := v'high - i;
      end if;
    end loop;
    return n;
  end function clz;
end package body iipf_pkg;

-------------------------------------------------------------------------------
-- iipf_add: adder of two floats (sign, m, e) = (-1)^sign * m * 2^e with N-bit mantissas.
-- The result is the exact sum rounded to nearest even at N bits (24: float, 53: double).
-- A mantissa has the top bit 1 or is 0. The sign of a zero result is 0.
-- Stages (the number is the register level, ADD_LAT = 9):
--  1. The exponent difference d. A zero operand gets the smallest exponent. Mantissa order.
--  2. The operand with the larger size is "big", the other is "small". Distance |d|.
--  3. Shift amount (at most N + 3) and the mask of the small mantissa bits that leave the vector.
--  4. Align the small mantissa. It has 3 bits more (guard, round, sticky). The sticky bit is the
--     OR of all bits that leave the vector. It goes into bit 0.
--  5. Add or subtract (the two's complement of the small value, the carry-in is a bit of the sum).
--  6. Count the leading zeros of the sum.
--  7. Normalise (shift left). The exponent follows.
--  8. Rounding decision: the guard bit and (sticky bit or lsb).
--  9. Add the rounding bit. A carry out gives the mantissa 100..0 and the exponent plus 1.
-- A distance of 2 or more gives at most 1 bit of cancellation, thus the 3 extra bits are enough.
-- A distance of 0 or 1 gives an exact result (the sticky bit is 0). Unit test (testbench in the
-- work directory, not in the repository): 1 million random and edge vectors for each width,
-- 70 percent valid clocks, against the float and double instructions of the PC.
-- i_v is the valid bit of the data. Each stage changes its registers only if its input is valid.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.iipf_pkg.all;

entity iipf_add is
  generic (N : natural := 24);
  port (
    clk  : in  std_logic;
    i_v  : in  std_logic;
    i_as : in  std_logic;
    i_am : in  unsigned(N - 1 downto 0);
    i_ae : in  exp_t;
    i_bs : in  std_logic;
    i_bm : in  unsigned(N - 1 downto 0);
    i_be : in  exp_t;
    o_v  : out std_logic := '0';
    o_s  : out std_logic := '0';
    o_m  : out unsigned(N - 1 downto 0) := (others => '0');
    o_e  : out exp_t := (others => '0')
  );
end entity iipf_add;

architecture rtl of iipf_add is
  constant EWI  : natural := EW + 2;
  constant L    : natural := N + 3;
  constant SMAX : natural := N + 3;
  constant SHW  : natural := 6;
  constant SENT : signed(EWI - 1 downto 0) := to_signed(-(2 ** EW), EWI);

  signal v1, v2, v3, v4, v5, v6, v7, v8, v9 : std_logic := '0';   -- valid bit of each stage
  signal s1_as, s1_bs, s1_mge : std_logic := '0';
  signal s1_am, s1_bm : unsigned(N - 1 downto 0) := (others => '0');
  signal s1_ae, s1_be : signed(EWI - 1 downto 0) := (others => '0');
  signal s1_d : signed(EWI - 1 downto 0) := (others => '0');

  signal s2_bs, s2_eop : std_logic := '0';
  signal s2_bm, s2_sm : unsigned(N - 1 downto 0) := (others => '0');
  signal s2_be : signed(EWI - 1 downto 0) := (others => '0');
  signal s2_ad : unsigned(EWI - 1 downto 0) := (others => '0');

  signal s3_bs, s3_eop : std_logic := '0';
  signal s3_bm, s3_sm, s3_th : unsigned(N - 1 downto 0) := (others => '0');
  signal s3_be : signed(EWI - 1 downto 0) := (others => '0');
  signal s3_sh : unsigned(SHW - 1 downto 0) := (others => '0');

  signal s4_bs, s4_eop, s4_stk : std_logic := '0';
  signal s4_bm : unsigned(N - 1 downto 0) := (others => '0');
  signal s4_be : signed(EWI - 1 downto 0) := (others => '0');
  signal s4_va : unsigned(L - 1 downto 0) := (others => '0');

  signal s5_bs : std_logic := '0';
  signal s5_be : signed(EWI - 1 downto 0) := (others => '0');
  signal s5_sum : unsigned(N + 3 downto 0) := (others => '0');

  signal s6_bs, s6_z : std_logic := '0';
  signal s6_be : signed(EWI - 1 downto 0) := (others => '0');
  signal s6_sum : unsigned(N + 3 downto 0) := (others => '0');
  signal s6_c : unsigned(SHW - 1 downto 0) := (others => '0');

  signal s7_bs, s7_z : std_logic := '0';
  signal s7_e : signed(EWI - 1 downto 0) := (others => '0');
  signal s7_rn : unsigned(N + 3 downto 0) := (others => '0');

  signal s8_bs, s8_z, s8_inc : std_logic := '0';
  signal s8_e : signed(EWI - 1 downto 0) := (others => '0');
  signal s8_m : unsigned(N - 1 downto 0) := (others => '0');

  signal r_s : std_logic := '0';
  signal r_m : unsigned(N - 1 downto 0) := (others => '0');
  signal r_e : exp_t := (others => '0');
begin

  o_v <= v9;
  o_s <= r_s;
  o_m <= r_m;
  o_e <= r_e;

  process (clk)
    variable ea, eb : signed(EWI - 1 downto 0);
    variable ge     : std_logic;
    variable vpre   : unsigned(L - 1 downto 0);
    variable a, b   : unsigned(L downto 0);
    variable ta, tb : unsigned(L + 1 downto 0);
    variable tt     : unsigned(L + 1 downto 0);
    variable g, st, inc : std_logic;
    variable sm     : unsigned(N downto 0);
    variable stk    : std_logic;
    variable acc    : std_logic;
  begin
    if rising_edge(clk) then
      -- The valid bit moves with the data. A stage does not change its registers if the data are not valid.
      v1 <= i_v; v2 <= v1; v3 <= v2; v4 <= v3; v5 <= v4; v6 <= v5; v7 <= v6; v8 <= v7; v9 <= v8;

      -- stage 1: exponent difference (a zero operand gets the smallest exponent) and mantissa order
      if i_v = '1' then
        if i_am = 0 then ea := SENT; else ea := resize(i_ae, EWI); end if;
        if i_bm = 0 then eb := SENT; else eb := resize(i_be, EWI); end if;
        s1_as <= i_as; s1_bs <= i_bs; s1_am <= i_am; s1_bm <= i_bm;
        s1_ae <= ea; s1_be <= eb;
        s1_d  <= ea - eb;
        if i_am >= i_bm then s1_mge <= '1'; else s1_mge <= '0'; end if;
      end if;

      -- stage 2: the operand with the larger size is "big"
      if v1 = '1' then
        if s1_d > 0 or (s1_d = 0 and s1_mge = '1') then ge := '1'; else ge := '0'; end if;
        if ge = '1' then
          s2_bs <= s1_as; s2_bm <= s1_am; s2_be <= s1_ae; s2_sm <= s1_bm; s2_ad <= unsigned(s1_d);
        else
          s2_bs <= s1_bs; s2_bm <= s1_bm; s2_be <= s1_be; s2_sm <= s1_am; s2_ad <= unsigned(-s1_d);
        end if;
        s2_eop <= s1_as xor s1_bs;
      end if;

      -- stage 3: shift amount and the mask of the mantissa bits that leave the vector
      if v2 = '1' then
        if s2_ad > SMAX then
          s3_sh <= to_unsigned(SMAX, SHW);
        else
          s3_sh <= resize(s2_ad, SHW);
        end if;
        for i in 0 to N - 1 loop
          if s2_ad > i + 3 then s3_th(i) <= '1'; else s3_th(i) <= '0'; end if;
        end loop;
        s3_bs <= s2_bs; s3_bm <= s2_bm; s3_be <= s2_be; s3_sm <= s2_sm; s3_eop <= s2_eop;
      end if;

      -- stage 4: align the small operand
      if v3 = '1' then
        vpre := s3_sm & "000";
        s4_va  <= shift_right(vpre, to_integer(s3_sh));
        s4_stk <= or (s3_sm and s3_th);
        s4_bs <= s3_bs; s4_bm <= s3_bm; s4_be <= s3_be; s4_eop <= s3_eop;
      end if;

      -- stage 5: add or subtract (the sticky bit goes into bit 0 of the small operand)
      if v4 = '1' then
        a := resize(s4_bm & "000", L + 1);
        b := resize(s4_va, L + 1);
        b(0) := b(0) or s4_stk;
        if s4_eop = '1' then
          b := not b;
        end if;
        ta := a & s4_eop;
        tb := b & s4_eop;
        tt := ta + tb;
        s5_sum <= tt(N + 4 downto 1);
        s5_bs <= s4_bs; s5_be <= s4_be;
      end if;

      -- stage 6: leading zeros
      if v5 = '1' then
        s6_c   <= to_unsigned(clz(s5_sum), SHW);
        if s5_sum = 0 then s6_z <= '1'; else s6_z <= '0'; end if;
        s6_sum <= s5_sum; s6_bs <= s5_bs; s6_be <= s5_be;
      end if;

      -- stage 7: normalise
      if v6 = '1' then
        s7_rn <= shift_left(s6_sum, to_integer(s6_c));
        s7_e  <= s6_be + 1 - signed(resize(s6_c, EWI));
        s7_z  <= s6_z; s7_bs <= s6_bs;
      end if;

      -- stage 8: rounding decision
      if v7 = '1' then
        g   := s7_rn(3);
        st  := or s7_rn(2 downto 0);
        inc := g and (st or s7_rn(4));
        s8_m <= s7_rn(N + 3 downto 4);
        s8_inc <= inc;
        s8_e <= s7_e; s8_z <= s7_z; s8_bs <= s7_bs;
      end if;

      -- stage 9: round and pack
      if v8 = '1' then
        sm := ('0' & s8_m) + resize(unsigned'(0 => s8_inc), N + 1);
        if s8_z = '1' then
          r_s <= '0'; r_m <= (others => '0'); r_e <= (others => '0');
        elsif sm(N) = '1' then
          r_s <= s8_bs; r_m <= (others => '0'); r_m(N - 1) <= '1'; r_e <= resize(s8_e + 1, EW);
        else
          r_s <= s8_bs; r_m <= sm(N - 1 downto 0); r_e <= resize(s8_e, EW);
        end if;
      end if;
    end if;
  end process;

end architecture rtl;

-------------------------------------------------------------------------------
-- iipf_mul: multiplier of two floats. The mantissa of x has 24 bits, the mantissa of y has NY bits
-- (8, 24 or 32). The result has NR bits (24 or 53) and is the exact product rounded to nearest even.
-- Both mantissas have the top bit 1 (or are 0). Thus the product has its top bit at the bit
-- W - 1 or W - 2 (W = 24 + NY): two cases select the NR bits. The guard bit is the next bit,
-- the sticky bit is the OR of all lower bits.
-- Stages (MUL_LAT = 6):
--  0. Input registers (the DSP48E2 uses them).
--  1. Partial products x * y(15 downto 0) and x * y(NY - 1 downto 16): at most 24 x 16 bits each.
--  2. Product (sum of the partial products).
--  3. The two cases: window, guard bit, sticky bit, exponent.
--  4. Rounding decision: guard bit and (sticky bit or lsb).
--  5. Add the rounding bit. A carry out gives the mantissa 100..0 and the exponent plus 1.
-- i_v is the valid bit of the data. Each stage changes its registers only if its input is valid.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.iipf_pkg.all;

entity iipf_mul is
  generic (NY : natural := 24; NR : natural := 24);
  port (
    clk  : in  std_logic;
    i_v  : in  std_logic;
    i_xs : in  std_logic;
    i_xm : in  unsigned(23 downto 0);
    i_xe : in  exp_t;
    i_ys : in  std_logic;
    i_ym : in  unsigned(NY - 1 downto 0);
    i_ye : in  exp_t;
    o_v  : out std_logic := '0';
    o_s  : out std_logic := '0';
    o_m  : out unsigned(NR - 1 downto 0) := (others => '0');
    o_e  : out exp_t := (others => '0')
  );
end entity iipf_mul;

architecture rtl of iipf_mul is
  constant W  : natural := 24 + NY;
  constant YL : natural := minimum(NY, 16);

  signal v0, v1, v2, v3, v4, v5 : std_logic := '0';   -- valid bit of each stage
  signal m0_xs, m0_ys : std_logic := '0';
  signal m0_xm : unsigned(23 downto 0) := (others => '0');
  signal m0_ym : unsigned(NY - 1 downto 0) := (others => '0');
  signal m0_xe, m0_ye : exp_t := (others => '0');

  signal m1_s : std_logic := '0';
  signal m1_e : signed(EW downto 0) := (others => '0');
  signal m1_lo : unsigned(23 + YL downto 0) := (others => '0');
  signal m1_hi : unsigned(23 + NY - YL downto 0) := (others => '0');

  signal m2_s : std_logic := '0';
  signal m2_e : signed(EW downto 0) := (others => '0');
  signal m2_p : unsigned(W - 1 downto 0) := (others => '0');

  signal m3_s, m3_g, m3_st : std_logic := '0';
  signal m3_e : signed(EW downto 0) := (others => '0');
  signal m3_m : unsigned(NR - 1 downto 0) := (others => '0');

  signal m4_s, m4_inc : std_logic := '0';
  signal m4_e : signed(EW downto 0) := (others => '0');
  signal m4_m : unsigned(NR - 1 downto 0) := (others => '0');

  signal r_s : std_logic := '0';
  signal r_m : unsigned(NR - 1 downto 0) := (others => '0');
  signal r_e : exp_t := (others => '0');

  attribute use_dsp : string;
  attribute use_dsp of m1_lo : signal is "yes";
  attribute use_dsp of m1_hi : signal is "yes";
begin

  o_v <= v5;
  o_s <= r_s;
  o_m <= r_m;
  o_e <= r_e;

  process (clk)
    variable top : std_logic;
    variable sm  : unsigned(NR downto 0);
    variable p   : unsigned(W - 1 downto 0);
  begin
    if rising_edge(clk) then
      -- The valid bit moves with the data. A stage does not change its registers if the data are not valid.
      v0 <= i_v; v1 <= v0; v2 <= v1; v3 <= v2; v4 <= v3; v5 <= v4;

      -- stage 0: input registers
      if i_v = '1' then
        m0_xs <= i_xs; m0_xm <= i_xm; m0_xe <= i_xe;
        m0_ys <= i_ys; m0_ym <= i_ym; m0_ye <= i_ye;
      end if;

      -- stage 1: partial products
      if v0 = '1' then
        m1_lo <= m0_xm * m0_ym(YL - 1 downto 0);
        if NY > 16 then
          m1_hi <= m0_xm * m0_ym(NY - 1 downto YL);
        end if;
        m1_s <= m0_xs xor m0_ys;
        m1_e <= resize(m0_xe, EW + 1) + resize(m0_ye, EW + 1);
      end if;

      -- stage 2: product
      if v1 = '1' then
        p := resize(m1_lo, W);
        if NY > 16 then
          p := p + shift_left(resize(m1_hi, W), YL);
        end if;
        m2_p <= p;
        m2_s <= m1_s; m2_e <= m1_e;
      end if;

      -- stage 3: two cases for the top bit, guard bit and sticky bit
      if v2 = '1' then
        top := m2_p(W - 1);
        if top = '1' then
          m3_m  <= m2_p(W - 1 downto W - NR);
          m3_g  <= m2_p(W - NR - 1);
          m3_st <= or m2_p(W - NR - 2 downto 0);
          m3_e  <= m2_e + (W - NR);
        else
          m3_m  <= m2_p(W - 2 downto W - 1 - NR);
          m3_g  <= m2_p(W - NR - 2);
          m3_st <= or m2_p(W - NR - 3 downto 0);
          m3_e  <= m2_e + (W - NR - 1);
        end if;
        m3_s <= m2_s;
      end if;

      -- stage 4: rounding decision
      if v3 = '1' then
        m4_inc <= m3_g and (m3_st or m3_m(0));
        m4_m <= m3_m; m4_e <= m3_e; m4_s <= m3_s;
      end if;

      -- stage 5: round
      if v4 = '1' then
        sm := ('0' & m4_m) + resize(unsigned'(0 => m4_inc), NR + 1);
        r_s <= m4_s;
        if sm(NR) = '1' then
          r_m <= (others => '0'); r_m(NR - 1) <= '1'; r_e <= resize(m4_e + 1, EW);
        else
          r_m <= sm(NR - 1 downto 0); r_e <= resize(m4_e, EW);
        end if;
      end if;
    end if;
  end process;

end architecture rtl;
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.iipf_pkg.all;

entity gs_tri_iip is
  generic (
    -- Scan lattice (gs_tri_quad): STEP = 2 scans only the pixels with x mod 2 = LAT_X and
    -- y mod 2 = LAT_Y. STEP = 1 scans all pixels of the box (LAT_X and LAT_Y have no effect).
    STEP : positive range 1 to 2 := 1;
    LAT_X : natural range 0 to 1 := 0;
    LAT_Y : natural range 0 to 1 := 0;
    -- COV = true (PLAN_PERFORMANCE S1): gs_tri_cov gives the positions of the pixels (8 scan positions in
    -- each clock). The unit does not scan the box. Only a position inside the triangle uses a clock of the
    -- pipeline. The pixels and their order are the same. Use COV only with STEP = 1.
    COV   : boolean := false
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_iip      : in  std_logic;                      -- PRIM.IIP
    i_xyz0     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 0
    i_xyz1     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 1
    i_xyz2     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 2
    i_rgbaq0   : in  std_logic_vector(63 downto 0);  -- RGBAQ of vertex 0
    i_rgbaq1   : in  std_logic_vector(63 downto 0);  -- RGBAQ of vertex 1
    i_rgbaq2   : in  std_logic_vector(63 downto 0);  -- RGBAQ of vertex 2
    o_busy     : out std_logic;
    o_done     : out std_logic;
    o_over     : out std_logic;                      -- always 0 (the old box limit is gone)
    -- pixel stream
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);
    o_y        : out std_logic_vector(10 downto 0);
    o_rgba     : out std_logic_vector(31 downto 0);  -- R in bits 7..0, A in bits 31..24
    o_z        : out std_logic_vector(31 downto 0);
    -- events for counters (COV = true, else 0): a clock of the scan state without a position from gs_tri_cov,
    -- a scan step of gs_tri_cov (8 positions), a record of gs_tri_cov
    o_ev_starve : out std_logic;
    o_ev_step   : out std_logic;
    o_ev_rec    : out std_logic
  );
end entity gs_tri_iip;

architecture rtl of gs_tri_iip is

  constant DEPTH   : natural := 64;    -- credits and entries of the pixel FIFO
  constant LD      : natural := MUL_LAT + 3 * ADD_LAT + MUL_LAT + 2;   -- clocks from the edge values to the cut

  type state_t is (S_IDLE, S_U1, S_U2, S_U3, S_U4, S_U5, S_AREA, S_AWAIT, S_DIV, S_U9, S_RUN, S_DRAIN, S_DONE);
  subtype coord_t is signed(19 downto 0);   -- position in 1/16 pixel or in pixel
  subtype crd_t   is signed(17 downto 0);   -- difference of two positions in 1/16 pixel
  subtype mag17_t is unsigned(16 downto 0); -- size of such a difference
  subtype prod_t  is unsigned(33 downto 0); -- product of two sizes
  subtype dif_t   is signed(35 downto 0);   -- difference of two rounded products
  subtype dmag_t  is unsigned(34 downto 0); -- size of the difference
  type crd_arr_t   is array (0 to 2) of crd_t;
  type coord_arr_t is array (0 to 2) of coord_t;
  type mag17_arr_t is array (0 to 2) of mag17_t;
  type prod_arr_t  is array (0 to 5) of prod_t;
  type oh_arr_t    is array (0 to 5) of std_logic_vector(9 downto 0);
  type dif_arr_t   is array (0 to 1) of dif_t;
  type dmag_arr_t  is array (0 to 1) of dmag_t;
  type m24_arr_t   is array (0 to 3) of unsigned(23 downto 0);
  type m8_arr_t    is array (0 to 3) of unsigned(7 downto 0);
  type exp_arr_t   is array (0 to 3) of exp_t;
  type exp2_arr_t  is array (0 to 1) of exp_t;
  type bit4_t      is array (0 to 3) of std_logic;
  type lz_arr_t    is array (0 to 1) of unsigned(5 downto 0);
  type u24_2_t     is array (0 to 1) of unsigned(23 downto 0);
  type u25_2_t     is array (0 to 1) of unsigned(24 downto 0);

  constant ONE_M : unsigned(23 downto 0) := x"800000";
  constant ONE_E : exp_t := to_signed(-23, EW);

  signal state    : state_t := S_IDLE;

  -- copy of the inputs
  signal r_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal r_off     : std_logic_vector(63 downto 0) := (others => '0');
  signal r_scanmsk : std_logic_vector(1 downto 0)  := (others => '0');
  signal r_iip     : std_logic := '0';
  signal r_xyz0    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz1    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz2    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_z0      : unsigned(31 downto 0) := (others => '0');
  signal r_z1      : unsigned(31 downto 0) := (others => '0');
  signal r_z2      : unsigned(31 downto 0) := (others => '0');
  signal r_c0      : std_logic_vector(31 downto 0) := (others => '0');
  signal r_c1      : std_logic_vector(31 downto 0) := (others => '0');
  signal r_c2      : std_logic_vector(31 downto 0) := (others => '0');

  -- setup registers (1/16 pixel)
  signal x0, y0, x1, y1, x2, y2 : coord_t;     -- vertex positions relative to the offset
  signal ax, ay, bx, byy : coord_t := (others => '0');  -- x1-x0, y2-y0, x2-x0, y1-y0
  signal g0x, g0y        : coord_t := (others => '0');  -- y1-y2, x2-x1
  signal rminx, rmaxx, rminy, rmaxy : coord_t := (others => '0');
  signal cminx, cmaxx, cminy, cmaxy : coord_t := (others => '0');
  signal empty           : std_logic := '0';

  -- setup results
  signal neg       : std_logic := '0';      -- area < 0
  signal minx      : coord_t := (others => '0');
  signal maxx      : coord_t := (others => '0');
  signal maxy      : coord_t := (others => '0');
  signal miny      : coord_t := (others => '0');
  signal tb        : std_logic_vector(2 downto 0) := (others => '0');  -- inside rule for e = 0
  signal ux, vy    : coord_arr_t := (others => (others => '0'));  -- vertex minus the first sample point

  -- area (float) and 1.0f / area
  signal ar_e      : exp_t := (others => '0');   -- exponent of the float area
  signal amag      : unsigned(25 downto 0) := (others => '0');
  signal amag3     : unsigned(27 downto 0) := (others => '0');   -- 3 * amag for the radix-4 divider
  signal qfin      : unsigned(25 downto 0) := (others => '0');
  signal qstk      : std_logic := '0';
  signal inv_s     : std_logic := '0';
  signal inv_m     : unsigned(23 downto 0) := (others => '0');
  signal inv_e     : exp_t := (others => '0');

  -- divider
  signal dq        : unsigned(25 downto 0) := (others => '0');
  signal dr        : unsigned(25 downto 0) := (others => '0');
  signal dcnt      : integer range 0 to 25 := 0;

  -- scan position and the offsets of the vertices to the sample point (1/16 pixel)
  signal px, py    : coord_t := (others => '0');
  signal sx, sy    : crd_arr_t := (others => (others => '0'));
  signal iss       : std_logic := '0';
  signal cok       : std_logic := '1';   -- cred /= 0, register
  -- COV: position stream of gs_tri_cov, and a valid bit for the position in px, py, sx, sy
  signal cv_valid, cv_ready, cv_fin : std_logic := '0';
  signal cv_x, cv_y : std_logic_vector(10 downto 0) := (others => '0');
  signal cv_step, cv_rec : std_logic := '0';
  signal p0v       : std_logic := '0';

  -- colour setup: start value (24 bits) and the two differences (sign, 8 bits) of each channel
  signal cm_a      : m8_arr_t := (others => (others => '0'));   -- start value, size
  signal cm_1, cm_2 : m8_arr_t := (others => (others => '0'));  -- differences, size
  signal cn_1, cn_2 : bit4_t := (others => '0');                -- differences, sign
  signal ca_m      : m24_arr_t := (others => (others => '0'));  -- start value as float
  signal ca_e      : exp_arr_t := (others => (others => '0'));
  signal cd1_m, cd2_m : m8_arr_t := (others => (others => '0'));
  signal cd1_e, cd2_e : exp_arr_t := (others => (others => '0'));
  signal cd1_s, cd2_s : bit4_t := (others => '0');

  -- Z setup: start value (53 bits) and the two differences (32 bits)
  signal zd1, zd2  : signed(33 downto 0) := (others => '0');
  signal zm1, zm2  : unsigned(31 downto 0) := (others => '0');
  signal zs1, zs2  : std_logic := '0';
  signal zlz       : natural range 0 to 32 := 0;
  signal z0_m      : unsigned(52 downto 0) := (others => '0');
  signal z0_e      : exp_t := (others => '0');
  signal dz1_m, dz2_m : unsigned(31 downto 0) := (others => '0');
  signal dz1_e, dz2_e : exp_t := (others => '0');

  -- scan pipeline. Stage t1: sizes and signs of the differences.
  signal v1, a1    : std_logic := '0';
  signal x1r, y1r  : std_logic_vector(10 downto 0) := (others => '0');
  signal asx1, asy1 : mag17_arr_t := (others => (others => '0'));
  signal nsx1, nsy1 : std_logic_vector(0 to 2) := (others => '0');
  -- t2: products (DSP48E2)
  signal v2, a2    : std_logic := '0';
  signal x2r, y2r  : std_logic_vector(10 downto 0) := (others => '0');
  signal m2        : prod_arr_t := (others => (others => '0'));
  signal ns2       : std_logic_vector(0 to 5) := (others => '0');
  -- t3: one-hot code of the number of bits to round
  signal v3, a3    : std_logic := '0';
  signal x3r, y3r  : std_logic_vector(10 downto 0) := (others => '0');
  signal m3        : prod_arr_t := (others => (others => '0'));
  signal oh3       : oh_arr_t := (others => (others => '0'));
  signal ns3       : std_logic_vector(0 to 5) := (others => '0');
  -- t4: cleared product, guard, lsb and sticky bit
  signal v4, a4    : std_logic := '0';
  signal x4r, y4r  : std_logic_vector(10 downto 0) := (others => '0');
  signal m4        : prod_arr_t := (others => (others => '0'));
  signal oh4       : oh_arr_t := (others => (others => '0'));
  signal g4, l4, st4 : std_logic_vector(0 to 5) := (others => '0');
  signal ns4       : std_logic_vector(0 to 5) := (others => '0');
  -- t5: rounded products
  signal v5, a5    : std_logic := '0';
  signal x5r, y5r  : std_logic_vector(10 downto 0) := (others => '0');
  signal r5        : prod_arr_t := (others => (others => '0'));
  signal ns5       : std_logic_vector(0 to 5) := (others => '0');
  -- t6: differences of the rounded products
  signal v6, a6    : std_logic := '0';
  signal x6r, y6r  : std_logic_vector(10 downto 0) := (others => '0');
  signal d6        : dif_arr_t := (others => (others => '0'));
  signal d6e       : dif_t := (others => '0');
  signal sa6       : std_logic_vector(0 to 2) := (others => '0');
  -- t7: size, sign and zero flag
  signal v7, a7    : std_logic := '0';
  signal x7r, y7r  : std_logic_vector(10 downto 0) := (others => '0');
  signal mg7       : dmag_arr_t := (others => (others => '0'));
  signal sd7, zr7  : std_logic_vector(0 to 2) := (others => '0');
  -- t8: leading zeros, inside rule
  signal vp8, a8   : std_logic := '0';
  signal ret8      : std_logic := '0';
  signal x8r, y8r  : std_logic_vector(10 downto 0) := (others => '0');
  signal mg8       : dmag_arr_t := (others => (others => '0'));
  signal lz8       : lz_arr_t := (others => (others => '0'));
  signal sd8, zr8  : std_logic_vector(0 to 1) := (others => '0');
  -- t9: normalised value
  signal vp9, a9   : std_logic := '0';
  signal x9r, y9r  : std_logic_vector(10 downto 0) := (others => '0');
  signal mj9       : dmag_arr_t := (others => (others => '0'));
  signal ee9       : exp2_arr_t := (others => (others => '0'));
  signal sd9, zr9  : std_logic_vector(0 to 1) := (others => '0');
  -- t10: mantissa and rounding decision
  signal vp10, a10 : std_logic := '0';
  signal x10r, y10r : std_logic_vector(10 downto 0) := (others => '0');
  signal mm10      : u24_2_t := (others => (others => '0'));
  signal inc10     : std_logic_vector(0 to 1) := (others => '0');
  signal ee10      : exp2_arr_t := (others => (others => '0'));
  signal sd10, zr10 : std_logic_vector(0 to 1) := (others => '0');
  -- t11: sum
  signal vp11, a11 : std_logic := '0';
  signal x11r, y11r : std_logic_vector(10 downto 0) := (others => '0');
  signal sm11      : u25_2_t := (others => (others => '0'));
  signal ee11      : exp2_arr_t := (others => (others => '0'));
  signal sd11, zr11 : std_logic_vector(0 to 1) := (others => '0');
  -- t12: edge values as float
  signal vp12, a12 : std_logic := '0';
  signal x12r, y12r : std_logic_vector(10 downto 0) := (others => '0');
  signal ev_s      : std_logic_vector(0 to 1) := (others => '0');
  signal ev_m      : u24_2_t := (others => (others => '0'));
  signal ev_e      : exp2_arr_t := (others => (others => '0'));

  -- weights
  signal w0_s, w1_s, tt_s, w2_s : std_logic := '0';
  signal w0_m, w1_m, tt_m, w2_m : unsigned(23 downto 0) := (others => '0');
  signal w0_e, w1_e, tt_e, w2_e : exp_t := (others => '0');
  signal nw0_s, nw1d_s : std_logic := '0';
  signal w0_v, w1_v, tt_v, w2_v, q1_v, q2_v, zs1_v : std_logic := '0';
  signal p1_v, p2_v, s1_v : bit4_t := (others => '0');
  signal w1d_s     : std_logic := '0';
  signal w1d_m     : unsigned(23 downto 0) := (others => '0');
  signal w1d_e     : exp_t := (others => '0');
  type wdl_t is array (1 to ADD_LAT) of std_logic_vector(33 downto 0);
  signal w1dl      : wdl_t := (others => (others => '0'));

  -- colour channels
  signal p1_s, p2_s, s1_s, s2_s : bit4_t := (others => '0');
  signal p1_m, p2_m, s1_m, s2_m : m24_arr_t := (others => (others => '0'));
  signal p1_e, p2_e, s1_e, s2_e : exp_arr_t := (others => (others => '0'));

  -- Z
  signal q1_s, q2_s, zs1_s, zz_s : std_logic := '0';
  signal q1_m, q2_m, zs1_m, zz_m : unsigned(52 downto 0) := (others => '0');
  signal q1_e, q2_e, zs1_e, zz_e : exp_t := (others => '0');

  -- cut of the colour and Z
  signal cb1_u     : m8_arr_t := (others => (others => '0'));
  signal cb1_n     : bit4_t := (others => '0');
  signal cb         : m8_arr_t := (others => (others => '0'));
  signal zc1_m     : unsigned(31 downto 0) := (others => '0');
  signal zc1_sh    : unsigned(4 downto 0) := (others => '0');
  signal zc1_mode  : unsigned(1 downto 0) := (others => '0');
  signal zc         : unsigned(31 downto 0) := (others => '0');

  -- delay of the pixel valid bit and the position
  signal vpd       : std_logic_vector(1 to LD) := (others => '0');
  type xyd_t is array (1 to LD) of std_logic_vector(21 downto 0);
  signal xyd       : xyd_t := (others => (others => '0'));

  -- pixel FIFO
  type fifo_t is array (0 to DEPTH - 1) of std_logic_vector(85 downto 0);
  signal fmem      : fifo_t := (others => (others => '0'));
  signal wr_ptr, rd_ptr : natural range 0 to DEPTH - 1 := 0;
  signal fcnt      : natural range 0 to DEPTH := 0;
  signal cred      : natural range 0 to DEPTH := DEPTH;
  signal ov        : std_logic := '0';
  signal ox, oy    : std_logic_vector(10 downto 0) := (others => '0');
  signal orgba     : std_logic_vector(31 downto 0) := (others => '0');
  signal oz        : std_logic_vector(31 downto 0) := (others => '0');

  attribute use_dsp : string;
  attribute use_dsp of m2 : signal is "yes";

  function rel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return coord_t is
  begin
    return signed(resize(unsigned(v), 20)) - signed(resize(unsigned(o), 20));
  end function;

  -- ceil(v / 16)
  function ceil16(v : coord_t) return coord_t is
  begin
    return shift_right(v + 15, 4);
  end function;

  function smin(a, b : coord_t) return coord_t is
  begin
    if a < b then return a; else return b; end if;
  end function;

  function smax(a, b : coord_t) return coord_t is
  begin
    if a > b then return a; else return b; end if;
  end function;

  function tie(gx : coord_t; gy : coord_t; n : std_logic) return std_logic is
  begin
    if n = '0' then
      if gx > 0 or (gx = 0 and gy > 0) then return '1'; end if;
    else
      if gx < 0 or (gx = 0 and gy < 0) then return '1'; end if;
    end if;
    return '0';
  end function;

  -- size of a signed value
  function absu(s : crd_t) return mag17_t is
  begin
    if s < 0 then
      return unsigned(resize(-s, 17));
    end if;
    return unsigned(resize(s, 17));
  end function;

  -- one-hot code of the number sh (1 to 10) of the bits that the rounding to 24 bits removes
  -- from a product of 34 bits: the top bit of the product is the bit 23 + sh. Bit 0 of the
  -- result stands for sh = 1.
  function onehot(m : prod_t) return std_logic_vector is
    variable r   : std_logic_vector(9 downto 0) := (others => '0');
    variable hit : std_logic := '0';
  begin
    for s in 10 downto 1 loop
      if hit = '0' and m(23 + s) = '1' then
        r(s - 1) := '1';
        hit := '1';
      end if;
    end loop;
    return r;
  end function;

  -- round the product to 24 bits: clear the bits below position sh
  function clear_low(m : prod_t; oh : std_logic_vector(9 downto 0)) return prod_t is
    variable r  : prod_t := m;
    variable gt : std_logic;
  begin
    for i in 0 to 9 loop
      gt := '0';
      for s in 1 to 10 loop
        if s > i then gt := gt or oh(s - 1); end if;
      end loop;
      if gt = '1' then r(i) := '0'; end if;
    end loop;
    return r;
  end function;

begin

  x0 <= rel(r_xyz0(15 downto 0),  r_off(15 downto 0));
  y0 <= rel(r_xyz0(31 downto 16), r_off(47 downto 32));
  x1 <= rel(r_xyz1(15 downto 0),  r_off(15 downto 0));
  y1 <= rel(r_xyz1(31 downto 16), r_off(47 downto 32));
  x2 <= rel(r_xyz2(15 downto 0),  r_off(15 downto 0));
  y2 <= rel(r_xyz2(31 downto 16), r_off(47 downto 32));

  iss     <= '1' when state = S_RUN and cok = '1' and (not COV or p0v = '1') else '0';

  g_cov : if COV generate
    assert STEP = 1 report "gs_tri_iip: COV needs STEP = 1" severity failure;
    u_cov : entity work.gs_tri_cov
      port map (
        clk => clk, rst => rst, i_start => i_start,
        i_scissor => i_scissor, i_xyoffset => i_xyoffset, i_scanmsk => i_scanmsk,
        i_xy0 => i_xyz0(31 downto 0), i_xy1 => i_xyz1(31 downto 0), i_xy2 => i_xyz2(31 downto 0),
        o_fin => cv_fin, o_valid => cv_valid, i_ready => cv_ready, o_x => cv_x, o_y => cv_y,
        o_ev_step => cv_step, o_ev_rec => cv_rec);
    cv_ready    <= '1' when state = S_RUN and (p0v = '0' or iss = '1') else '0';
    o_ev_starve <= '1' when state = S_RUN and cok = '1' and p0v = '0' and cv_fin = '0' else '0';
  end generate g_cov;
  g_ncov : if not COV generate
    o_ev_starve <= '0';
  end generate g_ncov;
  o_ev_step <= cv_step;
  o_ev_rec  <= cv_rec;
  o_busy  <= '0' when state = S_IDLE else '1';
  o_done  <= '1' when state = S_DONE else '0';
  o_over  <= '0';
  o_valid <= ov;
  o_x     <= ox;
  o_y     <= oy;
  o_rgba  <= orgba;
  o_z     <= oz;

  ---------------------------------------------------------------------------
  -- setup, scan position and control
  ---------------------------------------------------------------------------
  p_fsm : process (clk)
    variable n     : std_logic;
    variable rn_v  : unsigned(25 downto 0);
    variable qv    : unsigned(25 downto 0);
    variable stk   : std_logic;
    variable c     : natural;
    variable inc   : std_logic;
    variable sum   : unsigned(25 downto 0);
    variable ae    : signed(EW downto 0);
    variable zdv   : signed(33 downto 0);
    variable lx, ly : coord_t;
    variable cxv, cyv : coord_t;
    variable r4v   : unsigned(27 downto 0);
    variable qd    : std_logic_vector(1 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= S_IDLE;
      else
        case state is

          when S_IDLE =>
            p0v <= '0';
            if i_start = '1' then
              r_scissor <= i_scissor;
              r_off     <= i_xyoffset;
              r_scanmsk <= i_scanmsk;
              r_iip     <= i_iip;
              r_xyz0    <= i_xyz0(31 downto 0);
              r_xyz1    <= i_xyz1(31 downto 0);
              r_xyz2    <= i_xyz2(31 downto 0);
              r_z0      <= unsigned(i_xyz0(63 downto 32));
              r_z1      <= unsigned(i_xyz1(63 downto 32));
              r_z2      <= unsigned(i_xyz2(63 downto 32));
              r_c0      <= i_rgbaq0(31 downto 0);
              r_c1      <= i_rgbaq1(31 downto 0);
              r_c2      <= i_rgbaq2(31 downto 0);
              state     <= S_U1;
            end if;

          when S_U1 =>
            -- differences and the corners of the box
            ax  <= x1 - x0;
            ay  <= y2 - y0;
            bx  <= x2 - x0;
            byy <= y1 - y0;
            g0x <= y1 - y2;
            g0y <= x2 - x1;
            rminx <= smin(x0, smin(x1, x2));
            rmaxx <= smax(x0, smax(x1, x2));
            rminy <= smin(y0, smin(y1, y2));
            rmaxy <= smax(y0, smax(y1, y2));
            -- colour: start value and differences (IIP = 0: the colour of vertex 2, differences 0)
            for k in 0 to 3 loop
              if r_iip = '1' then
                cm_a(k) <= unsigned(r_c0(8 * k + 7 downto 8 * k));
              else
                cm_a(k) <= unsigned(r_c2(8 * k + 7 downto 8 * k));
              end if;
              if r_iip = '1' then
                if unsigned(r_c1(8 * k + 7 downto 8 * k)) >= unsigned(r_c0(8 * k + 7 downto 8 * k)) then
                  cm_1(k) <= unsigned(r_c1(8 * k + 7 downto 8 * k)) - unsigned(r_c0(8 * k + 7 downto 8 * k));
                  cn_1(k) <= '0';
                else
                  cm_1(k) <= unsigned(r_c0(8 * k + 7 downto 8 * k)) - unsigned(r_c1(8 * k + 7 downto 8 * k));
                  cn_1(k) <= '1';
                end if;
                if unsigned(r_c2(8 * k + 7 downto 8 * k)) >= unsigned(r_c0(8 * k + 7 downto 8 * k)) then
                  cm_2(k) <= unsigned(r_c2(8 * k + 7 downto 8 * k)) - unsigned(r_c0(8 * k + 7 downto 8 * k));
                  cn_2(k) <= '0';
                else
                  cm_2(k) <= unsigned(r_c0(8 * k + 7 downto 8 * k)) - unsigned(r_c2(8 * k + 7 downto 8 * k));
                  cn_2(k) <= '1';
                end if;
              else
                cm_1(k) <= (others => '0');
                cn_1(k) <= '0';
                cm_2(k) <= (others => '0');
                cn_2(k) <= '0';
              end if;
            end loop;
            -- Z differences
            zd1 <= signed(resize(r_z1, 34)) - signed(resize(r_z0, 34));
            zd2 <= signed(resize(r_z2, 34)) - signed(resize(r_z0, 34));
            state <= S_U2;

          when S_U2 =>
            -- The edge pipeline makes the products of the area (state S_AREA).
            cminx <= ceil16(rminx);
            cmaxx <= ceil16(rmaxx) - 1;
            cminy <= ceil16(rminy);
            cmaxy <= ceil16(rmaxy) - 1;
            -- colour: normalise the sizes (the top bit goes to the top of the mantissa)
            for k in 0 to 3 loop
              c := clz(cm_a(k));
              ca_m(k) <= shift_left(cm_a(k), c) & x"0000";
              if cm_a(k) = 0 then
                ca_e(k) <= (others => '0');
              else
                ca_e(k) <= to_signed(-16, EW) - signed(to_unsigned(c, EW));
              end if;
              c := clz(cm_1(k));
              cd1_m(k) <= shift_left(cm_1(k), c);
              cd1_s(k) <= cn_1(k);
              if cm_1(k) = 0 then cd1_e(k) <= (others => '0'); else cd1_e(k) <= -signed(to_unsigned(c, EW)); end if;
              c := clz(cm_2(k));
              cd2_m(k) <= shift_left(cm_2(k), c);
              cd2_s(k) <= cn_2(k);
              if cm_2(k) = 0 then cd2_e(k) <= (others => '0'); else cd2_e(k) <= -signed(to_unsigned(c, EW)); end if;
            end loop;
            -- Z: sizes of the differences, leading zeros of z0
            zdv := zd1;
            if zd1 < 0 then zdv := -zd1; zs1 <= '1'; else zs1 <= '0'; end if;
            zm1 <= unsigned(zdv(31 downto 0));
            zdv := zd2;
            if zd2 < 0 then zdv := -zd2; zs2 <= '1'; else zs2 <= '0'; end if;
            zm2 <= unsigned(zdv(31 downto 0));
            zlz <= clz(r_z0);
            state <= S_U3;

          when S_U3 =>
            -- clip the box to the scissor
            -- STEP = 2: the first position of the lattice (x mod 2 = LAT_X, y mod 2 = LAT_Y)
            lx := smax(signed(resize(unsigned(r_scissor(10 downto 0)), 20)),  cminx);
            ly := smax(signed(resize(unsigned(r_scissor(42 downto 32)), 20)), cminy);
            if STEP = 2 and (lx(0) = '1') /= (LAT_X = 1) then lx := lx + 1; end if;
            if STEP = 2 and (ly(0) = '1') /= (LAT_Y = 1) then ly := ly + 1; end if;
            minx <= lx;
            maxx <= smin(signed(resize(unsigned(r_scissor(26 downto 16)), 20)), cmaxx);
            miny <= ly;
            maxy <= smin(signed(resize(unsigned(r_scissor(58 downto 48)), 20)), cmaxy);
            -- Z: z0 as float with 53 bits, leading zeros of the first difference
            z0_m <= shift_left(r_z0, zlz) & to_unsigned(0, 21);
            if r_z0 = 0 then z0_e <= (others => '0'); else z0_e <= to_signed(-21, EW) - signed(to_unsigned(zlz, EW)); end if;
            zlz  <= clz(zm1);
            state <= S_U4;

          when S_U4 =>
            -- flags, offsets of the vertices to the first sample point
            if minx > maxx or miny > maxy then empty <= '1'; else empty <= '0'; end if;
            ux(0) <= x0 - shift_left(minx, 4);
            ux(1) <= x1 - shift_left(minx, 4);
            ux(2) <= x2 - shift_left(minx, 4);
            vy(0) <= y0 - shift_left(miny, 4);
            vy(1) <= y1 - shift_left(miny, 4);
            vy(2) <= y2 - shift_left(miny, 4);
            -- Z: first difference as float, leading zeros of the second difference
            dz1_m <= shift_left(zm1, zlz);
            if zm1 = 0 then dz1_e <= (others => '0'); else dz1_e <= -signed(to_unsigned(zlz, EW)); end if;
            zlz  <= clz(zm2);
            state <= S_U5;

          when S_U5 =>
            -- Z: second difference as float. Load the operands of the area pass into the scan registers:
            -- the products (x1-x0)(y2-y0) and (x2-x0)(y1-y0) are the two products of the edge value e0.
            dz2_m <= shift_left(zm2, zlz);
            if zm2 = 0 then dz2_e <= (others => '0'); else dz2_e <= -signed(to_unsigned(zlz, EW)); end if;
            sx(0) <= (others => '0');
            sy(0) <= (others => '0');
            sx(1) <= resize(ax, 18);
            sx(2) <= resize(bx, 18);
            sy(2) <= resize(ay, 18);
            sy(1) <= resize(byy, 18);
            px <= minx;
            py <= miny;
            if empty = '1' then
              state <= S_DONE;
            else
              state <= S_AREA;
            end if;

          when S_AREA =>
            -- The operands of the area are in the pipeline now. Load the first sample point.
            for k in 0 to 2 loop
              sx(k) <= resize(ux(k), 18);
              sy(k) <= resize(vy(k), 18);
            end loop;
            state <= S_AWAIT;

          when S_AWAIT =>
            -- The area comes out of the edge pipeline as the float edge value e0 (valid bit a12).
            if a12 = '1' then
              ar_e <= ev_e(0);
              if ev_m(0) = 0 then
                state <= S_DONE;   -- the float area is 0
              else
                n := ev_s(0);
                neg   <= n;
                tb(0) <= tie(g0x,  g0y,  n);
                tb(1) <= tie(ay,   -bx,  n);
                tb(2) <= tie(-byy, ax,   n);
                amag  <= resize(ev_m(0), 26);
                amag3 <= resize(ev_m(0), 28) + shift_left(resize(ev_m(0), 28), 1);
                dq    <= (others => '0');
                dr    <= to_unsigned(2 ** 22, 26);   -- the first 23 steps of the division give 0 bits
                dcnt  <= 25;
                state <= S_DIV;
              end if;
            end if;

          when S_DIV =>
            -- radix-4 restoring divider: two steps of the radix-2 divider in one clock.
            -- q = floor(2**48 / m), remainder in dr. The digit is floor(4 r / m) (0 to 3).
            r4v := shift_left(resize(dr, 28), 2);
            if r4v >= amag3 then
              r4v := r4v - amag3; qd := "11";
            elsif r4v >= shift_left(resize(amag, 28), 1) then
              r4v := r4v - shift_left(resize(amag, 28), 1); qd := "10";
            elsif r4v >= resize(amag, 28) then
              r4v := r4v - resize(amag, 28); qd := "01";
            else
              qd := "00";
            end if;
            rn_v := resize(r4v, 26);
            qv := dq;
            qv(dcnt)     := qd(1);
            qv(dcnt - 1) := qd(0);
            dr <= rn_v;
            dq <= qv;
            if dcnt = 1 then
              if rn_v /= 0 then stk := '1'; else stk := '0'; end if;
              qfin <= qv;
              qstk <= stk;
              state <= S_U9;
            else
              dcnt <= dcnt - 2;
            end if;

          when S_U9 =>
            -- inv = RN24(q): q has 25 bits (or is 2**25) and the remainder gives a sticky bit. A tie cannot occur.
            -- The mantissa is q >> 1 plus the rounding bit. The exponent is -47 - the exponent of the area.
            inc := qfin(0) and (qstk or qfin(1));
            sum := resize(qfin(25 downto 1), 26) + resize(unsigned'(0 => inc), 26);
            ae  := resize(ar_e, EW + 1);
            inv_s <= neg;
            if sum(24) = '1' then
              inv_m <= ONE_M;
              inv_e <= resize(to_signed(-46, EW + 1) - ae, EW);
            else
              inv_m <= sum(23 downto 0);
              inv_e <= resize(to_signed(-47, EW + 1) - ae, EW);
            end if;
            state <= S_RUN;

          when S_RUN =>
            if COV then
              -- the positions come from gs_tri_cov: load the position and the differences to the vertices
              if iss = '1' then p0v <= '0'; end if;
              if cv_valid = '1' and cv_ready = '1' then
                cxv := shift_left(resize(signed('0' & cv_x), 20), 4);
                cyv := shift_left(resize(signed('0' & cv_y), 20), 4);
                px <= resize(signed('0' & cv_x), 20);
                py <= resize(signed('0' & cv_y), 20);
                sx(0) <= resize(x0 - cxv, 18);
                sx(1) <= resize(x1 - cxv, 18);
                sx(2) <= resize(x2 - cxv, 18);
                sy(0) <= resize(y0 - cyv, 18);
                sy(1) <= resize(y1 - cyv, 18);
                sy(2) <= resize(y2 - cyv, 18);
                p0v <= '1';
              elsif cv_fin = '1' and p0v = '0' then
                state <= S_DRAIN;
              end if;
            elsif iss = '1' then
              if px + STEP > maxx then
                for k in 0 to 2 loop
                  sx(k) <= resize(ux(k), 18);
                end loop;
                if py + STEP > maxy then
                  state <= S_DRAIN;
                else
                  px <= minx;
                  py <= py + STEP;
                  for k in 0 to 2 loop
                    sy(k) <= sy(k) - 16 * STEP;
                  end loop;
                end if;
              else
                px <= px + STEP;
                for k in 0 to 2 loop
                  sx(k) <= sx(k) - 16 * STEP;
                end loop;
              end if;
            end if;

          when S_DRAIN =>
            if cred = DEPTH and ov = '0' then
              state <= S_DONE;
            end if;

          when S_DONE =>
            state <= S_IDLE;

        end case;
      end if;
    end if;
  end process p_fsm;

  ---------------------------------------------------------------------------
  -- edge pipeline: t1 to t12
  ---------------------------------------------------------------------------
  p_edge : process (clk)
    variable ja, jb : natural range 0 to 2;
    variable g, l, st : std_logic;
    variable inc    : std_logic;
    variable addv   : prod_t;
    variable eqs    : std_logic;
    variable ra, rb : unsigned(35 downto 0);
    variable ta, tbv : unsigned(36 downto 0);
    variable tt     : unsigned(36 downto 0);
    variable ins    : std_logic;
    variable gv     : std_logic_vector(1 to 12);
  begin
    if rising_edge(clk) then
      -- A stage does not change its registers if its data are not valid (a pixel or the area).
      gv := (v1 or a1) & (v2 or a2) & (v3 or a3) & (v4 or a4) & (v5 or a5) & (v6 or a6) & (v7 or a7) &
            (vp8 or a8) & (vp9 or a9) & (vp10 or a10) & (vp11 or a11) & (vp12 or a12);
      if rst = '1' then
        v1 <= '0'; v2 <= '0'; v3 <= '0'; v4 <= '0'; v5 <= '0'; v6 <= '0'; v7 <= '0';
        vp8 <= '0'; vp9 <= '0'; vp10 <= '0'; vp11 <= '0'; vp12 <= '0';
        a1 <= '0'; a2 <= '0'; a3 <= '0'; a4 <= '0'; a5 <= '0'; a6 <= '0'; a7 <= '0';
        a8 <= '0'; a9 <= '0'; a10 <= '0'; a11 <= '0'; a12 <= '0';
        ret8 <= '0';
      else
        -- valid bits
        vp12 <= vp11; a12 <= a11;
        vp11 <= vp10; a11 <= a10;
        vp10 <= vp9; a10 <= a9;
        vp9 <= vp8; a9 <= a8;
        a8 <= a7;
        v7 <= v6; a7 <= a6;
        v6 <= v5; a6 <= a5;
        v5 <= v4; a5 <= a4;
        v4 <= v3; a4 <= a3;
        v3 <= v2; a3 <= a2;
        v2 <= v1; a2 <= a1;
        if iss = '1' then v1 <= '1'; else v1 <= '0'; end if;
        if state = S_AREA then a1 <= '1'; else a1 <= '0'; end if;

        -- t12: float edge values
        if gv(11) = '1' then
          x12r <= x11r; y12r <= y11r;
          for i in 0 to 1 loop
            if zr11(i) = '1' or sm11(i) = 0 then
              ev_m(i) <= (others => '0');
              ev_e(i) <= (others => '0');
              ev_s(i) <= '0';
            elsif sm11(i)(24) = '1' then
              ev_m(i) <= ONE_M;
              ev_e(i) <= ee11(i) + 1;
              ev_s(i) <= sd11(i);
            else
              ev_m(i) <= sm11(i)(23 downto 0);
              ev_e(i) <= ee11(i);
              ev_s(i) <= sd11(i);
            end if;
          end loop;
        end if;
        -- t11: round
        if gv(10) = '1' then
          x11r <= x10r; y11r <= y10r;
          for i in 0 to 1 loop
            sm11(i) <= resize(mm10(i), 25) + resize(unsigned'(0 => inc10(i)), 25);
            ee11(i) <= ee10(i);
            sd11(i) <= sd10(i);
            zr11(i) <= zr10(i);
          end loop;
        end if;
        -- t10: mantissa, rounding decision
        if gv(9) = '1' then
          x10r <= x9r; y10r <= y9r;
          for i in 0 to 1 loop
            mm10(i) <= mj9(i)(34 downto 11);
            inc10(i) <= mj9(i)(10) and ((or mj9(i)(9 downto 0)) or mj9(i)(11));
            ee10(i) <= ee9(i);
            sd10(i) <= sd9(i);
            zr10(i) <= zr9(i);
          end loop;
        end if;
        -- t9: normalise
        if gv(8) = '1' then
          x9r <= x8r; y9r <= y8r;
          for i in 0 to 1 loop
            mj9(i) <= shift_left(mg8(i), to_integer(lz8(i)));
            ee9(i) <= to_signed(11, EW) - signed(resize(lz8(i), EW));
            sd9(i) <= sd8(i);
            zr9(i) <= zr8(i);
          end loop;
        end if;
        -- t8: leading zeros and inside rule
        if gv(7) = '1' then
          x8r <= x7r; y8r <= y7r;
          for i in 0 to 1 loop
            lz8(i) <= to_unsigned(clz(mg7(i)), 6);
            mg8(i) <= mg7(i);
            sd8(i) <= sd7(i);
            zr8(i) <= zr7(i);
          end loop;
        end if;
        ins := '1';
        for i in 0 to 2 loop
          if zr7(i) = '1' then
            ins := ins and tb(i);
          elsif sd7(i) /= neg then
            ins := '0';
          end if;
        end loop;
        if (r_scanmsk = "10" and y7r(0) = '0') or (r_scanmsk = "11" and y7r(0) = '1') then
          ins := '0';
        end if;
        vp8  <= v7 and ins;
        ret8 <= v7 and not ins;
        -- t7: size, sign and zero flag of the differences
        if gv(6) = '1' then
          x7r <= x6r; y7r <= y6r;
          for i in 0 to 1 loop
            if d6(i)(35) = '1' then
              mg7(i) <= unsigned(resize(-d6(i), 35));
            else
              mg7(i) <= unsigned(resize(d6(i), 35));
            end if;
            sd7(i) <= sa6(i) xor d6(i)(35);
            if d6(i) = 0 then zr7(i) <= '1'; else zr7(i) <= '0'; end if;
          end loop;
          sd7(2) <= sa6(2) xor d6e(35);
          if d6e = 0 then zr7(2) <= '1'; else zr7(2) <= '0'; end if;
        end if;
        -- t6: differences of the rounded products
        if gv(5) = '1' then
          x6r <= x5r; y6r <= y5r;
          for i in 0 to 2 loop
            if ns5(2 * i) = ns5(2 * i + 1) then eqs := '1'; else eqs := '0'; end if;
            ra := resize(r5(2 * i), 36);
            rb := resize(r5(2 * i + 1), 36);
            if eqs = '1' then rb := not rb; end if;
            ta := ra & eqs;
            tbv := rb & eqs;
            tt := ta + tbv;
            if i < 2 then
              d6(i) <= signed(tt(36 downto 1));
            else
              d6e <= signed(tt(36 downto 1));
            end if;
            sa6(i) <= ns5(2 * i);
          end loop;
        end if;
        -- t5: rounded products
        if gv(4) = '1' then
          x5r <= x4r; y5r <= y4r;
          for j in 0 to 5 loop
            inc := g4(j) and (st4(j) or l4(j));
            addv := (others => '0');
            for s in 1 to 10 loop
              addv(s) := inc and oh4(j)(s - 1);
            end loop;
            r5(j) <= m4(j) + addv;
          end loop;
          ns5 <= ns4;
        end if;
        -- t4: clear the low bits, guard, lsb and sticky bit
        if gv(3) = '1' then
          x4r <= x3r; y4r <= y3r;
          for j in 0 to 5 loop
            g := '0'; l := '0'; st := '0';
            for s in 1 to 10 loop
              if oh3(j)(s - 1) = '1' then
                g := g or m3(j)(s - 1);
                l := l or m3(j)(s);
              end if;
            end loop;
            for s in 2 to 10 loop
              if oh3(j)(s - 1) = '1' and m3(j)(s - 2 downto 0) /= 0 then
                st := '1';
              end if;
            end loop;
            g4(j) <= g; l4(j) <= l; st4(j) <= st;
            m4(j) <= clear_low(m3(j), oh3(j));
            oh4(j) <= oh3(j);
          end loop;
          ns4 <= ns3;
        end if;
        -- t3: one-hot code of the rounding position
        if gv(2) = '1' then
          x3r <= x2r; y3r <= y2r;
          for j in 0 to 5 loop
            m3(j)  <= m2(j);
            oh3(j) <= onehot(m2(j));
          end loop;
          ns3 <= ns2;
        end if;
        -- t2: products of the sizes
        if gv(1) = '1' then
          x2r <= x1r; y2r <= y1r;
          for j in 0 to 5 loop
            case j is
              when 0 => ja := 1; jb := 2;
              when 1 => ja := 2; jb := 1;
              when 2 => ja := 2; jb := 0;
              when 3 => ja := 0; jb := 2;
              when 4 => ja := 0; jb := 1;
              when others => ja := 1; jb := 0;
            end case;
            m2(j)  <= asx1(ja) * asy1(jb);
            ns2(j) <= nsx1(ja) xor nsy1(jb);
          end loop;
        end if;
        -- t1: sizes and signs of the differences
        if iss = '1' or state = S_AREA then
          x1r <= std_logic_vector(px(10 downto 0));
          y1r <= std_logic_vector(py(10 downto 0));
          for k in 0 to 2 loop
            asx1(k) <= absu(sx(k));
            asy1(k) <= absu(sy(k));
            if sx(k) < 0 then nsx1(k) <= '1'; else nsx1(k) <= '0'; end if;
            if sy(k) < 0 then nsy1(k) <= '1'; else nsy1(k) <= '0'; end if;
          end loop;
        end if;
      end if;
    end if;
  end process p_edge;

  ---------------------------------------------------------------------------
  -- weights, colour and Z (float units)
  ---------------------------------------------------------------------------
  mul_w0 : entity work.iipf_mul
    generic map (NY => 24, NR => 24)
    port map (clk => clk, i_v => vp12, o_v => w0_v, i_xs => ev_s(0), i_xm => ev_m(0), i_xe => ev_e(0),
              i_ys => inv_s, i_ym => inv_m, i_ye => inv_e, o_s => w0_s, o_m => w0_m, o_e => w0_e);
  mul_w1 : entity work.iipf_mul
    generic map (NY => 24, NR => 24)
    port map (clk => clk, i_v => vp12, o_v => w1_v, i_xs => ev_s(1), i_xm => ev_m(1), i_xe => ev_e(1),
              i_ys => inv_s, i_ym => inv_m, i_ye => inv_e, o_s => w1_s, o_m => w1_m, o_e => w1_e);

  nw0_s <= not w0_s;
  add_t : entity work.iipf_add
    generic map (N => 24)
    port map (clk => clk, i_v => w0_v, o_v => tt_v, i_as => '0', i_am => ONE_M, i_ae => ONE_E,
              i_bs => nw0_s, i_bm => w0_m, i_be => w0_e, o_s => tt_s, o_m => tt_m, o_e => tt_e);

  w1d_s <= w1dl(ADD_LAT)(33);
  w1d_m <= unsigned(w1dl(ADD_LAT)(32 downto 9));
  w1d_e <= signed(w1dl(ADD_LAT)(8 downto 0));
  nw1d_s <= not w1d_s;
  add_w2 : entity work.iipf_add
    generic map (N => 24)
    port map (clk => clk, i_v => tt_v, o_v => w2_v, i_as => tt_s, i_am => tt_m, i_ae => tt_e,
              i_bs => nw1d_s, i_bm => w1d_m, i_be => w1d_e, o_s => w2_s, o_m => w2_m, o_e => w2_e);

  gen_ch : for k in 0 to 3 generate
    mul_p1 : entity work.iipf_mul
      generic map (NY => 8, NR => 24)
      port map (clk => clk, i_v => tt_v, o_v => p1_v(k), i_xs => w1d_s, i_xm => w1d_m, i_xe => w1d_e,
                i_ys => cd1_s(k), i_ym => cd1_m(k), i_ye => cd1_e(k), o_s => p1_s(k), o_m => p1_m(k), o_e => p1_e(k));
    add_s1 : entity work.iipf_add
      generic map (N => 24)
      port map (clk => clk, i_v => p1_v(k), o_v => s1_v(k), i_as => '0', i_am => ca_m(k), i_ae => ca_e(k),
                i_bs => p1_s(k), i_bm => p1_m(k), i_be => p1_e(k), o_s => s1_s(k), o_m => s1_m(k), o_e => s1_e(k));
    mul_p2 : entity work.iipf_mul
      generic map (NY => 8, NR => 24)
      port map (clk => clk, i_v => w2_v, o_v => p2_v(k), i_xs => w2_s, i_xm => w2_m, i_xe => w2_e,
                i_ys => cd2_s(k), i_ym => cd2_m(k), i_ye => cd2_e(k), o_s => p2_s(k), o_m => p2_m(k), o_e => p2_e(k));
    add_s2 : entity work.iipf_add
      generic map (N => 24)
      port map (clk => clk, i_v => p2_v(k), o_v => open, i_as => s1_s(k), i_am => s1_m(k), i_ae => s1_e(k),
                i_bs => p2_s(k), i_bm => p2_m(k), i_be => p2_e(k), o_s => s2_s(k), o_m => s2_m(k), o_e => s2_e(k));
  end generate;

  mul_q1 : entity work.iipf_mul
    generic map (NY => 32, NR => 53)
    port map (clk => clk, i_v => tt_v, o_v => q1_v, i_xs => w1d_s, i_xm => w1d_m, i_xe => w1d_e,
              i_ys => zs1, i_ym => dz1_m, i_ye => dz1_e, o_s => q1_s, o_m => q1_m, o_e => q1_e);
  add_z1 : entity work.iipf_add
    generic map (N => 53)
    port map (clk => clk, i_v => q1_v, o_v => zs1_v, i_as => '0', i_am => z0_m, i_ae => z0_e,
              i_bs => q1_s, i_bm => q1_m, i_be => q1_e, o_s => zs1_s, o_m => zs1_m, o_e => zs1_e);
  mul_q2 : entity work.iipf_mul
    generic map (NY => 32, NR => 53)
    port map (clk => clk, i_v => w2_v, o_v => q2_v, i_xs => w2_s, i_xm => w2_m, i_xe => w2_e,
              i_ys => zs2, i_ym => dz2_m, i_ye => dz2_e, o_s => q2_s, o_m => q2_m, o_e => q2_e);
  add_z2 : entity work.iipf_add
    generic map (N => 53)
    port map (clk => clk, i_v => q2_v, o_v => open, i_as => zs1_s, i_am => zs1_m, i_ae => zs1_e,
              i_bs => q2_s, i_bm => q2_m, i_be => q2_e, o_s => zz_s, o_m => zz_m, o_e => zz_e);

  ---------------------------------------------------------------------------
  -- delay lines, cut to integers, pixel FIFO and credits
  ---------------------------------------------------------------------------
  p_out : process (clk)
    variable pbyte : unsigned(7 downto 0);
    variable xv    : unsigned(30 downto 0);
    variable xs8   : unsigned(30 downto 0);
    variable pk    : signed(9 downto 0);
    variable zk    : signed(9 downto 0);
    variable pop   : std_logic;
    variable push  : std_logic;
    variable cr    : integer;
    variable fc    : integer;
    variable zres  : unsigned(31 downto 0);
  begin
    if rising_edge(clk) then
      -- delay lines (no reset: the valid bits are separate)
      w1dl(1) <= w1_s & std_logic_vector(w1_m) & std_logic_vector(w1_e);
      for i in 2 to ADD_LAT loop
        w1dl(i) <= w1dl(i - 1);
      end loop;
      xyd(1) <= x12r & y12r;
      for i in 2 to LD loop
        xyd(i) <= xyd(i - 1);
      end loop;

      -- cut of the colour: stage c1 selects 8 bits, stage c2 applies the sign. The valid bit decides.
      for k in 0 to 3 loop
        if vpd(LD - 2) = '1' then
          pk := to_signed(7, 10) - resize(s2_e(k), 10);   -- first bit of the window: 7 - exponent
          xv := s2_m(k) & "0000000";
          xs8 := shift_right(xv, to_integer(unsigned(pk(4 downto 0))));
          if s2_m(k) = 0 or pk < 0 or pk > 30 then
            cb1_u(k) <= (others => '0');
          else
            cb1_u(k) <= xs8(7 downto 0);
          end if;
          cb1_n(k) <= s2_s(k);
        end if;
        if vpd(LD - 1) = '1' then
          if cb1_n(k) = '1' then
            cb(k) <= 0 - cb1_u(k);
          else
            cb(k) <= cb1_u(k);
          end if;
        end if;
      end loop;
      -- cut of Z
      if vpd(LD - 2) = '1' then
        zc1_m <= zz_m(52 downto 21);
        zk := to_signed(-21, 10) - resize(zz_e, 10);   -- shift of the 32 top bits: -exponent - 21
        zc1_sh <= unsigned(zk(4 downto 0));
        if zz_m = 0 or zz_s = '1' or zz_e < -52 then
          zc1_mode <= "00";   -- 0
        elsif zz_e >= -20 then
          zc1_mode <= "01";   -- 0xFFFFFFFF
        else
          zc1_mode <= "10";
        end if;
      end if;
      if vpd(LD - 1) = '1' then
        case zc1_mode is
          when "01"   => zc <= (others => '1');
          when "10"   => zc <= shift_right(zc1_m, to_integer(zc1_sh));
          when others => zc <= (others => '0');
        end case;
      end if;

      if rst = '1' then
        vpd <= (others => '0');
        wr_ptr <= 0; rd_ptr <= 0; fcnt <= 0; cred <= DEPTH; cok <= '1'; ov <= '0';
      else
        vpd(1) <= vp12;
        for i in 2 to LD loop
          vpd(i) <= vpd(i - 1);
        end loop;

        -- pixel FIFO
        push := vpd(LD);
        if push = '1' then
          fmem(wr_ptr) <= xyd(LD) & std_logic_vector(cb(3)) & std_logic_vector(cb(2)) & std_logic_vector(cb(1)) & std_logic_vector(cb(0)) & std_logic_vector(zc);
          wr_ptr <= (wr_ptr + 1) mod DEPTH;
        end if;
        pop := '0';
        if fcnt > 0 and (ov = '0' or i_ready = '1') then
          pop := '1';
          ov  <= '1';
          ox    <= fmem(rd_ptr)(85 downto 75);
          oy    <= fmem(rd_ptr)(74 downto 64);
          orgba <= fmem(rd_ptr)(63 downto 32);
          oz    <= fmem(rd_ptr)(31 downto 0);
          rd_ptr <= (rd_ptr + 1) mod DEPTH;
        elsif ov = '1' and i_ready = '1' then
          ov <= '0';
        end if;
        fc := fcnt;
        if push = '1' then fc := fc + 1; end if;
        if pop = '1' then fc := fc - 1; end if;
        fcnt <= fc;

        -- credits: one for each scan position in the pipeline or in the FIFO
        cr := cred;
        if state = S_IDLE then
          cr := DEPTH;
        else
          if iss = '1' then cr := cr - 1; end if;
          if ret8 = '1' then cr := cr + 1; end if;
          if pop = '1' then cr := cr + 1; end if;
        end if;
        cred <= cr;
        if cr /= 0 then cok <= '1'; else cok <= '0'; end if;
      end if;
    end if;
  end process p_out;

end architecture rtl;
