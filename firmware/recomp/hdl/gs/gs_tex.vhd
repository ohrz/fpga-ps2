-------------------------------------------------------------------------------
-- Title      : GS texture coordinate wrap and texel address, nearest filter (PLAN M5)
-- File       : gs_tex.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Finds the texel that the GS fetches for one texture coordinate (nearest filter
-- only, no bilinear filter, no MIP levels). The rules are the rules of the CPU GS of
-- ps2-native-recomp (runtime/src/gs/raster.cpp: shade, sample, fetch, make_setup).
-- The unit does not read the texture and does not do the CLUT lookup, the TEXA
-- alpha rules or the TFX colour function.
-- Inputs: the texture coordinate of one sample, TEX0 and CLAMP of the drawing context.
-- Rules:
--   1. Coordinate in FST mode (i_fst = 1): the UV register, 12.4 fixed point (two's
--      complement, 16 bits). The texel coordinate is the integer part, bits 15..4
--      (floor). The UV register has 14 bits (10.4), thus bits 15..14 are 0.
--      raster.cpp: u = U / 16, then floor.
--   2. Coordinate in STQ mode (i_fst = 0): i_s and i_t are IEEE single floats that are
--      S/Q and T/Q (the division is not in this unit, see the limits). The unit
--      does u = (S/Q) * 2^TW and v = (T/Q) * 2^TH, then floor, with the exact
--      value of the product (a power of two is exact). The CPU GS uses Q = 1 if Q = 0
--      (the caller does that). raster.cpp: shade.
--   3. TW and TH are the 4-bit fields of TEX0. Values above 10 give 10, as the CPU GS does
--      (make_setup). The texture size is 2^TW by 2^TH texels, at most 1024.
--   4. Wrap of one coordinate v, size = 2^TW (U) or 2^TH (V), mode WMS (U) or WMT (V),
--      MIN and MAX are MINU, MAXU or MINV, MAXV (10 bits). raster.cpp: fetch, wrap.
--        0 REPEAT        v and (size - 1)     (negative v: two's complement)
--        1 CLAMP         v < 0: 0, v > size - 1: size - 1, else v
--        2 REGION_CLAMP  v < MIN: MIN, MAX < v: MAX, else v
--        3 REGION_REPEAT (v and MIN) or MAX
--      The result has 10 bits (0 to 1023). The modes 2 and 3 can give coordinates
--      outside the texture size. The CPU GS does that too.
--   5. The address comes from gs_addr with TBP0, TBW and PSM of TEX0 and the wrapped
--      texel coordinates. See gs_addr for the byte address and the nibble select.
-- Exact range: the unit gives the exact result for all integer coordinates that the
-- CPU GS can calculate (the C++ cast to int, -2^31 to 2^31 - 1). The unit keeps the
-- integer in two parts: the value limited to -2048 .. 2047 (for the compare
-- operations of CLAMP and REGION_CLAMP) and bits 9..0 (for the mask operations of
-- REPEAT and REGION_REPEAT). Both give the same result as the full integer.
-- Stage 1 does not add 32 bits. The unit needs only bits 11..0 of the floor of the magnitude
-- and the flag "floor of 2048 or more" (the exponent is 11 or more). The negative value is
-- not(floor) + 1 - inex, a 12-bit operation. This keeps the logic of stage 1 short for 3.0 ns.
-- Pipeline, 3 clocks, no back pressure, no stall:
--   stage 1: field extraction of the registers, conversion of the coordinate to an integer
--   stage 2: wrap
--   stage 3: gs_addr (1 clock). o_x and o_y have a delay of 1 clock to match o_addr.
-- Latency: 3 clocks (as for gs_addr, latency 1 means: the output is valid after the clock
-- edge that takes the input). If clock edge n takes a sample, o_* is valid after clock
-- edge n + 2. Each clock can start a new sample.
-- The registers TEX0 and CLAMP are part of the sample. They can change in each clock.
-- Limits:
--   - Nearest filter only. The unit does not check TEX1 (MMAG, MMIN). The bilinear filter is in
--     gs_texlin_addr (coordinates and fractions), gs_texlin (blend) and gs_texture (generic LINEAR).
--   - STQ: the division by Q must be done outside. For Q = 1 (the usual 2D case, and
--     the case that the CPU GS gets for Q = 0) i_s and i_t are S and T.
--   - STQ with |S/Q * 2^TW| of 2^31 or more, or NaN or Inf: not defined in the CPU GS
--     (the cast to int). The unit gives a saturated value and bits 9..0 = 0.
--   - REGION_CLAMP with MIN > MAX: not defined in the CPU GS (std::clamp with
--     lo > hi, the result depends on the compiler). The unit uses
--     "v < MIN: MIN, MAX < v: MAX, else v".
--   - Negative coordinates are possible only in STQ mode, as the UV register has 14 bits.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_tex is
  port (
    clk      : in  std_logic;
    i_valid  : in  std_logic;
    i_fst    : in  std_logic;                       -- '1': UV (i_u, i_v), '0': STQ (i_s, i_t)
    i_u      : in  std_logic_vector(15 downto 0);   -- 12.4 fixed point, two's complement
    i_v      : in  std_logic_vector(15 downto 0);
    i_s      : in  std_logic_vector(31 downto 0);   -- IEEE single: S/Q
    i_t      : in  std_logic_vector(31 downto 0);   -- IEEE single: T/Q
    i_tex0   : in  std_logic_vector(63 downto 0);   -- TEX0_1 or TEX0_2
    i_clamp  : in  std_logic_vector(63 downto 0);   -- CLAMP_1 or CLAMP_2
    o_valid  : out std_logic;
    o_x      : out std_logic_vector(9 downto 0);    -- texel coordinates after the wrap
    o_y      : out std_logic_vector(9 downto 0);
    o_addr   : out std_logic_vector(21 downto 0);   -- byte address (gs_addr)
    o_nibble : out std_logic;                       -- '1': bits 7..4 of the byte (4-bit formats)
    o_size   : out std_logic_vector(1 downto 0)     -- "00" 4 bits, "01" 8 bits, "10" 16 bits, "11" 32 bits
  );
end entity gs_tex;

architecture rtl of gs_tex is

  -- An integer texture coordinate in two parts (see the description)
  type coord_t is record
    sat : signed(11 downto 0);     -- the integer, limited to -2048 .. 2047
    lo  : unsigned(9 downto 0);    -- bits 9..0 of the integer (two's complement)
  end record;

  -- UV register: the integer part of the 12.4 value
  function from_fixed(f : std_logic_vector(15 downto 0)) return coord_t is
    variable c : coord_t;
  begin
    c.sat := signed(f(15 downto 4));
    c.lo  := unsigned(f(13 downto 4));
    return c;
  end function;

  -- '1' if one bit of v is '1'
  function or_reduce_u(v : unsigned) return std_logic is
  begin
    if v /= (v'range => '0') then
      return '1';
    end if;
    return '0';
  end function;

  -- floor(f * 2^tw) of an IEEE single float f
  -- Only bits 11..0 of the floor of the magnitude are necessary (see the description).
  function from_float(f : std_logic_vector(31 downto 0); tw : natural range 0 to 10) return coord_t is
    variable c    : coord_t;
    variable neg  : std_logic;
    variable e    : integer range 0 to 255;
    variable ee   : integer range -127 to 138;       -- exponent after the product with 2^tw
    variable mant : unsigned(23 downto 0);           -- 1.mantissa as an integer
    variable w    : unsigned(54 downto 0);           -- mant * 2^ee, the binary point is after bit 22
    variable f12  : unsigned(11 downto 0);           -- bits 11..0 of the floor of the magnitude
    variable big  : boolean;                         -- the floor of the magnitude is 2048 or more
    variable inex : std_logic;                       -- '1': the magnitude has a fraction
    variable oor  : boolean;                         -- out of range or not a number
    variable nf   : unsigned(11 downto 0);           -- not f12
  begin
    neg  := f(31);
    e    := to_integer(unsigned(f(30 downto 23)));
    mant := '1' & unsigned(f(22 downto 0));
    w    := (others => '0');
    f12  := (others => '0');
    big  := false;
    inex := '0';
    oor  := false;
    ee   := 0;
    if e = 255 then
      oor := true;
    elsif e = 0 then
      -- zero or a denormal number: the magnitude is below 1
      if f(22 downto 0) /= (22 downto 0 => '0') then
        inex := '1';
      end if;
    else
      ee := e - 127 + tw;
      if ee < 0 then
        inex := '1';                                  -- the magnitude is below 1
      elsif ee > 30 then
        oor := true;                                  -- 2^31 or more
      else
        w    := shift_left(resize(mant, 55), ee);
        f12  := w(34 downto 23);
        inex := or_reduce_u(w(22 downto 0));
        big  := ee >= 11;                             -- the leading one of the floor is bit ee
      end if;
    end if;
    nf := not f12;
    if oor then
      c.lo := (others => '0');
      if neg = '1' then
        c.sat := to_signed(-2048, 12);
      else
        c.sat := to_signed(2047, 12);
      end if;
    elsif neg = '0' then
      -- floor of a positive value: the magnitude without the fraction
      c.lo := f12(9 downto 0);
      if big then
        c.sat := to_signed(2047, 12);
      else
        c.sat := signed(std_logic_vector(f12));
      end if;
    else
      -- floor of a negative value: minus the magnitude rounded up, that is not(floor) + 1 - inex
      if inex = '1' then
        c.lo := nf(9 downto 0);
      else
        c.lo := nf(9 downto 0) + 1;
      end if;
      if big then
        c.sat := to_signed(-2048, 12);                -- the floor is 2048 or more
      elsif inex = '1' then
        c.sat := signed(std_logic_vector(nf));
      else
        c.sat := signed(std_logic_vector(nf + 1));
      end if;
    end if;
    return c;
  end function;

  -- Wrap of one coordinate. lg: log2 of the texture size (0 to 10).
  function wrap(c : coord_t; mode : std_logic_vector(1 downto 0); lg : natural range 0 to 10;
                mn : unsigned(9 downto 0); mx : unsigned(9 downto 0)) return unsigned is
    variable size_m1 : unsigned(9 downto 0);
    variable lim     : signed(11 downto 0);
    variable mn_s    : signed(11 downto 0);
    variable mx_s    : signed(11 downto 0);
    variable r       : unsigned(9 downto 0);
  begin
    size_m1 := shift_right(to_unsigned(1023, 10), 10 - lg);   -- 2^lg - 1
    lim     := signed("00" & std_logic_vector(size_m1));
    mn_s    := signed("00" & std_logic_vector(mn));
    mx_s    := signed("00" & std_logic_vector(mx));
    case mode is
      when "00" =>                                            -- REPEAT
        r := c.lo and size_m1;
      when "01" =>                                            -- CLAMP
        if c.sat < 0 then
          r := (others => '0');
        elsif c.sat > lim then
          r := size_m1;
        else
          r := unsigned(c.sat(9 downto 0));
        end if;
      when "10" =>                                            -- REGION_CLAMP
        if c.sat < mn_s then
          r := mn;
        elsif mx_s < c.sat then
          r := mx;
        else
          r := unsigned(c.sat(9 downto 0));
        end if;
      when others =>                                          -- REGION_REPEAT
        r := (c.lo and mn) or mx;
    end case;
    return r;
  end function;

  constant COORD_ZERO : coord_t := (sat => (others => '0'), lo => (others => '0'));

  -- Stage 1: coordinates as integers, the register fields
  -- (all registers have the start value 0, thus the unit has no unknown values after the start)
  signal s1_valid : std_logic := '0';
  signal s1_cu    : coord_t := COORD_ZERO;
  signal s1_cv    : coord_t := COORD_ZERO;
  signal s1_wms   : std_logic_vector(1 downto 0) := (others => '0');
  signal s1_wmt   : std_logic_vector(1 downto 0) := (others => '0');
  signal s1_lgu   : natural range 0 to 10 := 0;
  signal s1_lgv   : natural range 0 to 10 := 0;
  signal s1_minu  : unsigned(9 downto 0) := (others => '0');
  signal s1_maxu  : unsigned(9 downto 0) := (others => '0');
  signal s1_minv  : unsigned(9 downto 0) := (others => '0');
  signal s1_maxv  : unsigned(9 downto 0) := (others => '0');
  signal s1_tbp   : std_logic_vector(13 downto 0) := (others => '0');
  signal s1_tbw   : std_logic_vector(5 downto 0) := (others => '0');
  signal s1_psm   : std_logic_vector(5 downto 0) := (others => '0');

  -- Stage 2: wrapped texel coordinates
  signal s2_valid : std_logic := '0';
  signal s2_x     : unsigned(9 downto 0) := (others => '0');
  signal s2_y     : unsigned(9 downto 0) := (others => '0');
  signal s2_tbp   : std_logic_vector(13 downto 0) := (others => '0');
  signal s2_tbw   : std_logic_vector(5 downto 0) := (others => '0');
  signal s2_psm   : std_logic_vector(5 downto 0) := (others => '0');

  -- Stage 3: texel coordinates that match the output of gs_addr
  signal s3_x     : unsigned(9 downto 0) := (others => '0');
  signal s3_y     : unsigned(9 downto 0) := (others => '0');

begin

  stages : process (clk)
    variable tw_f : natural range 0 to 15;
    variable th_f : natural range 0 to 15;
    variable lgu  : natural range 0 to 10;
    variable lgv  : natural range 0 to 10;
  begin
    if rising_edge(clk) then
      -- stage 1
      tw_f := to_integer(unsigned(i_tex0(29 downto 26)));
      th_f := to_integer(unsigned(i_tex0(33 downto 30)));
      lgu  := tw_f when tw_f <= 10 else 10;   -- the CPU GS limits TW and TH to 10
      lgv  := th_f when th_f <= 10 else 10;
      if i_fst = '1' then
        s1_cu <= from_fixed(i_u);
        s1_cv <= from_fixed(i_v);
      else
        s1_cu <= from_float(i_s, lgu);
        s1_cv <= from_float(i_t, lgv);
      end if;
      s1_valid <= i_valid;
      s1_wms   <= i_clamp(1 downto 0);
      s1_wmt   <= i_clamp(3 downto 2);
      s1_minu  <= unsigned(i_clamp(13 downto 4));
      s1_maxu  <= unsigned(i_clamp(23 downto 14));
      s1_minv  <= unsigned(i_clamp(33 downto 24));
      s1_maxv  <= unsigned(i_clamp(43 downto 34));
      s1_lgu   <= lgu;
      s1_lgv   <= lgv;
      s1_tbp   <= i_tex0(13 downto 0);
      s1_tbw   <= i_tex0(19 downto 14);
      s1_psm   <= i_tex0(25 downto 20);

      -- stage 2
      s2_valid <= s1_valid;
      s2_x     <= wrap(s1_cu, s1_wms, s1_lgu, s1_minu, s1_maxu);
      s2_y     <= wrap(s1_cv, s1_wmt, s1_lgv, s1_minv, s1_maxv);
      s2_tbp   <= s1_tbp;
      s2_tbw   <= s1_tbw;
      s2_psm   <= s1_psm;

      -- stage 3 (gs_addr has its own register)
      s3_x     <= s2_x;
      s3_y     <= s2_y;
    end if;
  end process;

  addr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => s2_valid,
      i_psm    => s2_psm,
      i_bp     => s2_tbp,
      i_bw     => s2_tbw,
      i_x      => '0' & std_logic_vector(s2_x),
      i_y      => '0' & std_logic_vector(s2_y),
      o_valid  => o_valid,
      o_addr   => o_addr,
      o_nibble => o_nibble,
      o_size   => o_size
    );

  o_x <= std_logic_vector(s3_x);
  o_y <= std_logic_vector(s3_y);

end architecture rtl;
