-------------------------------------------------------------------------------
-- Title      : GS bilinear texture coordinates: 4 texel addresses and the fractions (PLAN M5)
-- File       : gs_texlin_addr.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Finds the 4 texels and the fractions that the bilinear filter of the CPU GS fetches for
-- one texture coordinate. The rules are the rules of the CPU GS of ps2-native-recomp
-- (runtime/src/gs/raster.cpp: shade, sample, fetch). The unit does not read the texture. It
-- is the bilinear partner of gs_tex (nearest filter). The wrap rules (rule 5) are the rules of gs_tex.
-- Rules for one coordinate (u for the U axis, v for the V axis in the same way):
--   1. Coordinate u as an IEEE single float:
--        FST = 1, i_fstf = 0: the UV register, i_u is 12.4 fixed point (signed 16 bits). u = i_u / 16.
--        FST = 1, i_fstf = 1: i_s and i_t are the floats s and t (before the division by 16). u = s / 16.
--                  The sprite and triangle units of the CPU GS give a s with a fraction below 1/16.
--        FST = 0: i_s and i_t are the floats S/Q and T/Q (the division is outside, as in gs_tex).
--                  u = (S/Q) * 2^TW. TW and TH are the 4-bit fields of TEX0, values above 10 give 10.
--      All three factors are exact powers of two. Zero and denormal values give u = 0.
--   2. u' = u - 0.5f (one float operation with round to nearest even, unit fp32_add).
--   3. x0 = floor(u') (the C++ cast of floor, an integer), fx = u' - (float) x0 (one float operation).
--      fx is always a multiple of 2^-24 from 0 to 1 (1 is possible if u' is a tiny negative value).
--      The unit calculates x0 and the integer F = fx * 2^24 (0 to 2^24) with integers:
--        u' >= 0: F is the fraction of u' (24 bits).
--        u' < 0: if u' is an integer, F = 0, else F = round to nearest even of (1 - |fraction|),
--                 the fraction of |u'| is a multiple of 2^-25. This is the one float rounding.
--      The unit gives fx as an IEEE single (exact).
--   4. The 4 texels are (x0, y0), (x0 + 1, y0), (x0, y0 + 1) and (x0 + 1, y0 + 1). The unit
--      gives them in this order in 4 consecutive clocks (beat k = 0 .. 3).
--   5. Wrap of the 4 coordinates x0, x0 + 1, y0 and y0 + 1 with the wrap modes of CLAMP:
--      the same rules as gs_tex (REPEAT, CLAMP, REGION_CLAMP, REGION_REPEAT, the integer is the
--      C++ int). The size is 2^TW or 2^TH (at most 1024).
--   6. The address and the nibble come from gs_addr with TBP0, TBW and PSM of TEX0.
-- Interface: one sample in each i_valid clock, at most one sample in 4 clocks (the next
--   i_valid must come 4 clocks after the one before or later, the unit has no back pressure and no check).
--   i_side (width SIDE_W) goes through the unit and comes out with o_valid. The caller uses it for the data of
--   the sample. o_side, o_fx and o_fy are stable during the 4 beats.
-- Output: 4 beats in 4 consecutive clocks (o_valid = 1, o_k = 0 .. 3). o_x, o_y: the wrapped
--   texel coordinates (0 .. 1023) of the beat. o_addr, o_nibble, o_size: gs_addr of (o_x, o_y).
--   o_fx, o_fy: the fractions fx and fy (IEEE single).
-- Pipeline, no stall: stage 1 coordinates as floats, 2 float subtraction (one fp32_add for u
--   and for v), 3 and 4 integer and fraction, 5 wrap, then the 4 beats through gs_addr.
-- Latency: LATENCY clocks (see the constant). If clock edge n takes a sample, the beat k is valid after
--   clock edge n + LATENCY - 1 + k.
-- QUAD = true (generic): the unit takes one sample in each clock. o_valid is one clock for each sample, and
--   o_quad_addr and o_quad_nib give the 4 addresses and the nibble bits in that clock (latency as beat 0, four gs_addr
--   units). o_fx, o_fy and o_side belong to that clock. o_k, o_x, o_y, o_addr, o_nibble and o_size are not used.
-- FASTSUB = true (generic): the unit calculates |u'| * 2^25 with integers and the round to nearest even of the float
--   subtraction (functions half_prep and half_fin, 2 clocks). The results are identical. LATENCY is 6 clocks, not 16.
--   The unit then has no fp32_add. u and v use their own path in the two modes of QUAD.
--   Cases of u' = u - 0.5f for u = +-m * 2^ev (m with 24 bits):
--     ev >= 24: u' = u. ev = 23: the result is a tie of two integers, the even one wins (2^23 gives 2^23 - 0.5).
--     u >= 0.5 and ev <= 22: exact. 0 <= u < 0.5: |u'| = 0.5 - u, rounded to a multiple of 2^-25 if u < 0.25.
--     u < 0, |u| >= 0.5: |u'| = |u| + 0.5. If the sum has a carry into the next power of two, one bit is rounded.
--     u < 0, |u| < 0.5: |u'| = 0.5 + |u|, rounded to a multiple of 2^-24.
-- Limits (the CPU GS is not defined, as in gs_tex):
--   - |u'| of 2^31 or more, NaN and infinity: the unit gives the saturated coordinate (bits 9..0 = 0, as gs_tex)
--     and fx = 0.
--   - REGION_CLAMP with MIN > MAX: the same rule as gs_tex.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texlin_addr is
  generic (
    SIDE_W : positive := 1;
    QUAD   : boolean  := false;   -- true: 4 addresses in one clock, one sample in each clock (see the description)
    FASTSUB : boolean := false    -- true: integer path for u - 0.5 (LATENCY 6 in place of 16), identical results
  );
  port (
    clk      : in  std_logic;
    i_valid  : in  std_logic;
    i_fst    : in  std_logic;                       -- '1': UV or float s, t (FST), '0': float S/Q, T/Q (STQ)
    i_fstf   : in  std_logic;                       -- '1' with i_fst = '1': i_s and i_t are the floats s and t
    i_u      : in  std_logic_vector(15 downto 0);   -- 12.4 fixed point, two's complement
    i_v      : in  std_logic_vector(15 downto 0);
    i_s      : in  std_logic_vector(31 downto 0);   -- IEEE single
    i_t      : in  std_logic_vector(31 downto 0);
    i_tex0   : in  std_logic_vector(63 downto 0);
    i_clamp  : in  std_logic_vector(63 downto 0);
    i_side   : in  std_logic_vector(SIDE_W - 1 downto 0);
    o_valid  : out std_logic;
    o_k      : out std_logic_vector(1 downto 0);
    o_x      : out std_logic_vector(9 downto 0);
    o_y      : out std_logic_vector(9 downto 0);
    o_addr   : out std_logic_vector(21 downto 0);
    o_nibble : out std_logic;
    o_size   : out std_logic_vector(1 downto 0);
    o_fx     : out std_logic_vector(31 downto 0);
    o_fy     : out std_logic_vector(31 downto 0);
    o_side   : out std_logic_vector(SIDE_W - 1 downto 0);
    -- QUAD = true: the 4 addresses of the sample (lane k: bits 22 * k + 21 downto 22 * k) and the 4 nibble bits
    o_quad_addr : out std_logic_vector(87 downto 0);
    o_quad_nib  : out std_logic_vector(3 downto 0)
  );
end entity gs_texlin_addr;

architecture rtl of gs_texlin_addr is

  -- Clocks from the clock edge that takes the sample to the beat 0 (see the description)
  function latency_f return natural is
  begin
    if FASTSUB then return 6; else return 16; end if;
  end function;
  constant LATENCY : natural := latency_f;

  -- An integer texture coordinate in two parts (as in gs_tex)
  type coord_t is record
    sat : signed(11 downto 0);     -- the integer, limited to -2048 .. 2047
    lo  : unsigned(9 downto 0);    -- bits 9..0 of the integer (two's complement)
  end record;

  -- the data of a sample that goes beside the float unit
  type sb_t is record
    valid : std_logic;
    wms   : std_logic_vector(1 downto 0);
    wmt   : std_logic_vector(1 downto 0);
    lgu   : natural range 0 to 10;
    lgv   : natural range 0 to 10;
    minu  : unsigned(9 downto 0);
    maxu  : unsigned(9 downto 0);
    minv  : unsigned(9 downto 0);
    maxv  : unsigned(9 downto 0);
    tbp   : std_logic_vector(13 downto 0);
    tbw   : std_logic_vector(5 downto 0);
    psm   : std_logic_vector(5 downto 0);
    side  : std_logic_vector(SIDE_W - 1 downto 0);
  end record;
  constant SB_IDLE : sb_t := (valid => '0', wms => "00", wmt => "00", lgu => 0, lgv => 0,
                              minu => (others => '0'), maxu => (others => '0'), minv => (others => '0'),
                              maxv => (others => '0'), tbp => (others => '0'), tbw => (others => '0'),
                              psm => (others => '0'), side => (others => '0'));

  constant FP_HALF : std_logic_vector(31 downto 0) := x"3F000000";

  -- IEEE single of a signed 16-bit fixed point value divided by 16
  function fixed_to_fp(f : std_logic_vector(15 downto 0)) return std_logic_vector is
    variable neg : std_logic;
    variable mag : unsigned(15 downto 0);
    variable p   : natural range 0 to 15;
    variable m   : unsigned(22 downto 0);
  begin
    neg := f(15);
    if neg = '1' then
      mag := unsigned(-signed(f));
    else
      mag := unsigned(f);
    end if;
    if mag = 0 then
      return x"00000000";
    end if;
    p := 0;
    for i in 0 to 15 loop
      if mag(i) = '1' then
        p := i;
      end if;
    end loop;
    m := shift_left(resize(mag, 23), 23 - p);
    return neg & std_logic_vector(to_unsigned(127 + p - 4, 8)) & std_logic_vector(m);
  end function;

  -- f * 2^sc for an IEEE single f (sc from -4 to 10). Zero and denormal values (and the results
  -- that are below the normal range) give a zero, an overflow gives infinity.
  function scale_fp(f : std_logic_vector(31 downto 0); sc : integer) return std_logic_vector is
    variable e  : integer range 0 to 255;
    variable ee : integer range -10 to 270;
  begin
    e := to_integer(unsigned(f(30 downto 23)));
    if e = 255 then
      return f;
    elsif e = 0 then
      return f(31) & "0000000000000000000000000000000";
    end if;
    ee := e + sc;
    if ee <= 0 then
      return f(31) & "0000000000000000000000000000000";
    elsif ee >= 255 then
      return f(31) & x"FF" & "00000000000000000000000";
    end if;
    return f(31) & std_logic_vector(to_unsigned(ee, 8)) & f(22 downto 0);
  end function;

  -- |u'| * 2^25 of an IEEE single (exact for the values that the unit makes, see rule 3)
  type split_t is record
    neg : std_logic;
    oor : std_logic;               -- NaN, infinity, or 2^31 or more
    w   : unsigned(55 downto 0);   -- |u'| * 2^25, the integer part is bits 55..25
  end record;
  constant SPLIT_ZERO : split_t := (neg => '0', oor => '0', w => (others => '0'));

  function to_split(f : std_logic_vector(31 downto 0)) return split_t is
    variable r  : split_t;
    variable e  : integer range 0 to 255;
    variable ev : integer range -127 to 128;
    variable m  : unsigned(23 downto 0);
    variable sh : integer range -200 to 200;
  begin
    r.neg := f(31);
    r.oor := '0';
    r.w   := (others => '0');
    e     := to_integer(unsigned(f(30 downto 23)));
    m     := '1' & unsigned(f(22 downto 0));
    ev    := e - 127;
    if e = 255 then
      r.oor := '1';
    elsif e = 0 then
      null;
    elsif ev > 30 then
      r.oor := '1';
    else
      sh := ev + 2;                -- |u'| * 2^25 = m * 2^(ev - 23 + 25)
      if sh >= 0 then
        r.w := shift_left(resize(m, 56), sh);
      elsif sh > -56 then
        r.w := shift_right(resize(m, 56), -sh);
      end if;
    end if;
    return r;
  end function;

  -- FASTSUB: data of u for the subtraction of 0.5 (first clock)
  type hcls_t is (H_OOR, H_ZERO, H_BIG, H_E23, H_MID, H_SMALL);
  type hprep_t is record
    cls : hcls_t;
    neg : std_logic;
    k   : natural range 1 to 24;   -- H_MID: ev + 2, the position of the bit that a carry removes
    w   : unsigned(55 downto 0);   -- |u| * 2^25 without the fraction (H_SMALL: bits 23..0 are the integer I)
    g   : std_logic;               -- H_SMALL: the first fraction bit of |u| * 2^25
    st  : std_logic;               -- H_SMALL: the other fraction bits are not zero
    m   : unsigned(23 downto 0);   -- H_E23: the mantissa (the integer |u|)
  end record;
  constant HPREP_ZERO : hprep_t := (cls => H_ZERO, neg => '0', k => 1, w => (others => '0'), g => '0', st => '0',
                                    m => (others => '0'));

  function half_prep(f : std_logic_vector(31 downto 0)) return hprep_t is
    variable r  : hprep_t;
    variable e  : integer range 0 to 255;
    variable ev : integer range -127 to 128;
    variable t  : unsigned(49 downto 0);
    variable sh : natural range 0 to 50;
    variable lo : unsigned(24 downto 0);
  begin
    r     := HPREP_ZERO;
    r.neg := f(31);
    e     := to_integer(unsigned(f(30 downto 23)));
    ev    := e - 127;
    r.m   := '1' & unsigned(f(22 downto 0));
    r.w   := to_split(f).w;
    if e = 255 or (e /= 0 and ev > 30) then
      r.cls := H_OOR;
    elsif e = 0 then
      r.cls := H_ZERO;
    elsif ev >= 24 then
      r.cls := H_BIG;
    elsif ev = 23 then
      r.cls := H_E23;
    elsif ev >= -1 then
      r.cls := H_MID;
      r.k   := ev + 2;
    else
      r.cls := H_SMALL;
      -- |u| * 2^25 = m * 2^(ev + 2), a shift to the right by -(ev + 2) (0 or more)
      if -(ev + 2) >= 50 then
        r.w  := (others => '0');
        r.g  := '0';
        r.st := '1';
      else
        sh   := -(ev + 2);
        t    := shift_right(r.m & to_unsigned(0, 26), sh);
        lo   := t(24 downto 0);
        r.w  := resize(t(49 downto 26), 56);
        r.g  := t(25);
        if lo /= 0 then r.st := '1'; else r.st := '0'; end if;
      end if;
    end if;
    return r;
  end function;

  -- FASTSUB: |u - 0.5f| * 2^25 with the float rounding (second clock). The result is to_split of the float result.
  function half_fin(p : hprep_t) return split_t is
    variable r    : split_t;
    variable wsum : unsigned(55 downto 0);
    variable bit_k : unsigned(55 downto 0);
    variable mi   : unsigned(24 downto 0);
    variable base : unsigned(24 downto 0);
    variable half : unsigned(24 downto 0);
    variable i0   : std_logic;
  begin
    r := SPLIT_ZERO;
    case p.cls is
      when H_OOR =>
        r.neg := p.neg;
        r.oor := '1';
      when H_ZERO =>
        r.neg := '1';
        r.w   := shift_left(to_unsigned(1, 56), 24);
      when H_BIG =>
        r.neg := p.neg;
        r.w   := p.w;
      when H_E23 =>
        r.neg := p.neg;
        mi    := '0' & p.m;
        if p.neg = '0' and p.m = shift_left(to_unsigned(1, 24), 23) then
          r.w := p.w - shift_left(to_unsigned(1, 56), 24);
        else
          if p.m(0) = '1' then
            if p.neg = '1' then mi := mi + 1; else mi := mi - 1; end if;
          end if;
          r.w := shift_left(resize(mi, 56), 25);
        end if;
      when H_MID =>
        r.neg := p.neg;
        if p.neg = '0' then
          r.w := p.w - shift_left(to_unsigned(1, 56), 24);
        else
          wsum  := p.w + shift_left(to_unsigned(1, 56), 24);
          bit_k := shift_left(to_unsigned(1, 56), p.k);
          if wsum(p.k + 24) = '1' and wsum(p.k) = '1' then
            if wsum(p.k + 1) = '1' then
              wsum := wsum + bit_k;
            else
              wsum := wsum - bit_k;
            end if;
          end if;
          r.w := wsum;
        end if;
      when H_SMALL =>
        r.neg := '1';
        i0    := p.w(0);
        if p.neg = '0' then
          -- 0.5 - u: 2^24 - I - fraction, to the nearest integer, a tie to the even one
          base := shift_left(to_unsigned(1, 25), 24) - resize(p.w(23 downto 0), 25);
          if (p.g = '1' and p.st = '1') or (p.g = '1' and p.st = '0' and i0 = '1') then
            base := base - 1;
          end if;
          r.w := resize(base, 56);
        else
          -- 0.5 + |u|: 2^24 + I + fraction, to the nearest multiple of 2, a tie to the even half
          base := shift_left(to_unsigned(1, 25), 24) + resize(p.w(23 downto 0), 25);
          half := '0' & base(24 downto 1);
          if i0 = '1' and (p.g = '1' or p.st = '1' or half(0) = '1') then
            half := half + 1;
          end if;
          r.w := resize(half & '0', 56);
        end if;
    end case;
    return r;
  end function;

  -- floor of the value as a coordinate (as gs_tex): sat and lo
  function split_coord(s : split_t) return coord_t is
    variable c    : coord_t;
    variable f12  : unsigned(11 downto 0);
    variable nf   : unsigned(11 downto 0);
    variable big  : boolean;
    variable inex : boolean;
  begin
    f12  := s.w(36 downto 25);
    big  := s.w(55 downto 36) /= to_unsigned(0, 20);
    inex := s.w(24 downto 0) /= to_unsigned(0, 25);
    nf   := not f12;
    if s.oor = '1' then
      c.lo := (others => '0');
      if s.neg = '1' then
        c.sat := to_signed(-2048, 12);
      else
        c.sat := to_signed(2047, 12);
      end if;
    elsif s.neg = '0' then
      c.lo := f12(9 downto 0);
      if big then
        c.sat := to_signed(2047, 12);
      else
        c.sat := signed(std_logic_vector(f12));
      end if;
    else
      if inex then
        c.lo := nf(9 downto 0);
      else
        c.lo := nf(9 downto 0) + 1;
      end if;
      if big then
        c.sat := to_signed(-2048, 12);
      elsif inex then
        c.sat := signed(std_logic_vector(nf));
      else
        c.sat := signed(std_logic_vector(nf + 1));
      end if;
    end if;
    return c;
  end function;

  -- the coordinate x0 + 1
  function next_coord(c : coord_t) return coord_t is
    variable r : coord_t;
  begin
    r.lo := c.lo + 1;
    if c.sat = to_signed(2047, 12) then
      r.sat := c.sat;
    else
      r.sat := c.sat + 1;
    end if;
    return r;
  end function;

  -- F = fx * 2^24 (0 to 2^24), see rule 3
  function split_frac(s : split_t) return unsigned is
    variable fr : unsigned(24 downto 0);   -- the fraction in units of 2^-25
    variable x  : unsigned(25 downto 0);
    variable h  : unsigned(24 downto 0);
    variable r  : unsigned(24 downto 0);
  begin
    if s.oor = '1' then
      return to_unsigned(0, 25);
    end if;
    fr := s.w(24 downto 0);
    if s.neg = '0' then
      r := '0' & fr(24 downto 1);
    elsif fr = 0 then
      r := (others => '0');
    else
      x := to_unsigned(2 ** 25, 26) - resize(fr, 26);       -- 1 - fraction, in units of 2^-25
      h := x(25 downto 1);
      if x(0) = '1' and x(1) = '1' then                     -- round half to even
        r := h + 1;
      else
        r := h;
      end if;
    end if;
    return r;
  end function;

  -- IEEE single of F * 2^-24 (F from 0 to 2^24)
  function frac_to_fp(f : unsigned(24 downto 0)) return std_logic_vector is
    variable p : natural range 0 to 24;
    variable n : unsigned(24 downto 0);
  begin
    if f = 0 then
      return x"00000000";
    end if;
    p := 0;
    for i in 0 to 24 loop
      if f(i) = '1' then
        p := i;
      end if;
    end loop;
    n := shift_left(f, 24 - p);
    return '0' & std_logic_vector(to_unsigned(103 + p, 8)) & std_logic_vector(n(23 downto 1));
  end function;

  -- Wrap of one coordinate (the rule of gs_tex). lg: log2 of the texture size (0 to 10).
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

  -- Stage 1
  signal s1_uf     : std_logic_vector(31 downto 0) := (others => '0');
  signal s1_vf     : std_logic_vector(31 downto 0) := (others => '0');
  signal s1_sb     : sb_t := SB_IDLE;
  -- the float subtraction u - 0.5 (one adder for u and v, v one clock later)
  signal ph1       : std_logic := '0';
  signal add_valid : std_logic;
  signal add_a     : std_logic_vector(31 downto 0);
  signal add_res   : std_logic_vector(31 downto 0);
  signal uq        : std_logic_vector(31 downto 0) := (others => '0');
  type sb_array_t is array (1 to 11) of sb_t;
  signal sb_pipe   : sb_array_t := (others => SB_IDLE);
  -- Stage 3: |u'| * 2^25
  signal s3_u      : split_t := SPLIT_ZERO;
  signal s3_v      : split_t := SPLIT_ZERO;
  signal s3_sb     : sb_t := SB_IDLE;
  -- Stage 4: coordinates and fractions
  signal s4_cu0    : coord_t := (sat => (others => '0'), lo => (others => '0'));
  signal s4_cu1    : coord_t := (sat => (others => '0'), lo => (others => '0'));
  signal s4_cv0    : coord_t := (sat => (others => '0'), lo => (others => '0'));
  signal s4_cv1    : coord_t := (sat => (others => '0'), lo => (others => '0'));
  signal s4_fu     : unsigned(24 downto 0) := (others => '0');
  signal s4_fv     : unsigned(24 downto 0) := (others => '0');
  signal s4_sb     : sb_t := SB_IDLE;
  -- Stage 5: wrapped coordinates, fractions as floats
  signal s5_xa     : unsigned(9 downto 0) := (others => '0');
  signal s5_xb     : unsigned(9 downto 0) := (others => '0');
  signal s5_ya     : unsigned(9 downto 0) := (others => '0');
  signal s5_yb     : unsigned(9 downto 0) := (others => '0');
  signal s5_fx     : std_logic_vector(31 downto 0) := (others => '0');
  signal s5_fy     : std_logic_vector(31 downto 0) := (others => '0');
  signal s5_sb     : sb_t := SB_IDLE;     -- held until the next sample
  signal s1_vf_d   : std_logic_vector(31 downto 0) := (others => '0');
  signal v_res     : std_logic_vector(31 downto 0);
  signal s5_v      : std_logic := '0';    -- one clock: stage 5 has a new sample
  signal hp_u      : hprep_t := HPREP_ZERO;
  signal hp_v      : hprep_t := HPREP_ZERO;
  signal hp_sb     : sb_t := SB_IDLE;
  -- the beats
  signal bact      : std_logic := '0';
  signal bk        : unsigned(1 downto 0) := (others => '0');
  signal b_valid   : std_logic;
  signal b_k       : unsigned(1 downto 0);
  signal b_x       : unsigned(9 downto 0);
  signal b_y       : unsigned(9 downto 0);
  signal o_k_r     : std_logic_vector(1 downto 0) := (others => '0');
  signal o_x_r     : std_logic_vector(9 downto 0) := (others => '0');
  signal o_y_r     : std_logic_vector(9 downto 0) := (others => '0');
  signal o_fx_r    : std_logic_vector(31 downto 0) := (others => '0');
  signal o_fy_r    : std_logic_vector(31 downto 0) := (others => '0');
  signal o_side_r  : std_logic_vector(SIDE_W - 1 downto 0) := (others => '0');

begin

  ----------------------------------------------------------------------------
  -- Stage 1: the coordinates as floats, the data of the sample
  ----------------------------------------------------------------------------
  stage1 : process (clk)
    variable tw_f : natural range 0 to 15;
    variable th_f : natural range 0 to 15;
    variable lgu  : natural range 0 to 10;
    variable lgv  : natural range 0 to 10;
    variable sb   : sb_t;
  begin
    if rising_edge(clk) then
      tw_f := to_integer(unsigned(i_tex0(29 downto 26)));
      th_f := to_integer(unsigned(i_tex0(33 downto 30)));
      lgu  := tw_f when tw_f <= 10 else 10;
      lgv  := th_f when th_f <= 10 else 10;
      -- the coordinates stay in the registers until the next sample (the adder takes v in the second clock)
      if i_valid = '1' then
        if i_fst = '1' and i_fstf = '0' then
          s1_uf <= fixed_to_fp(i_u);
          s1_vf <= fixed_to_fp(i_v);
        elsif i_fst = '1' then
          s1_uf <= scale_fp(i_s, -4);
          s1_vf <= scale_fp(i_t, -4);
        else
          s1_uf <= scale_fp(i_s, lgu);
          s1_vf <= scale_fp(i_t, lgv);
        end if;
      end if;
      sb.valid := i_valid;
      sb.wms   := i_clamp(1 downto 0);
      sb.wmt   := i_clamp(3 downto 2);
      sb.minu  := unsigned(i_clamp(13 downto 4));
      sb.maxu  := unsigned(i_clamp(23 downto 14));
      sb.minv  := unsigned(i_clamp(33 downto 24));
      sb.maxv  := unsigned(i_clamp(43 downto 34));
      sb.lgu   := lgu;
      sb.lgv   := lgv;
      sb.tbp   := i_tex0(13 downto 0);
      sb.tbw   := i_tex0(19 downto 14);
      sb.psm   := i_tex0(25 downto 20);
      sb.side  := i_side;
      s1_sb    <= sb;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- Stage 2: u - 0.5 and v - 0.5 with one fp32_add. The adder takes u in the clock after stage 1
  -- and v one clock later. The result of u is held for one clock.
  ----------------------------------------------------------------------------
  add_valid <= s1_sb.valid or ph1;
  add_a     <= s1_vf when ph1 = '1' and not QUAD else s1_uf;

  g_sub_u : if not FASTSUB generate
    sub_half : entity work.fp32_add
      port map (clk => clk, i_valid => add_valid, i_a => add_a, i_b => FP_HALF, i_sub => '1',
                o_valid => open, o_res => add_res);
  end generate g_sub_u;
  g_fast : if FASTSUB generate
    add_res <= (others => '0');
    fast_prep : process (clk)
    begin
      if rising_edge(clk) then
        hp_u  <= half_prep(s1_uf);
        hp_v  <= half_prep(s1_vf);
        hp_sb <= s1_sb;
      end if;
    end process fast_prep;
  end generate g_fast;

  -- QUAD = true: one sample in each clock, thus v has an own adder. Its input is one clock later, as the v of the shared adder.
  g_sub_v : if QUAD and not FASTSUB generate
    sub_half_v : entity work.fp32_add
      port map (clk => clk, i_valid => ph1, i_a => s1_vf_d, i_b => FP_HALF, i_sub => '1',
                o_valid => open, o_res => v_res);
  end generate g_sub_v;
  g_no_sub_v : if not QUAD or FASTSUB generate
    v_res <= add_res;
  end generate g_no_sub_v;

  stage2 : process (clk)
  begin
    if rising_edge(clk) then
      ph1 <= s1_sb.valid;
      s1_vf_d <= s1_vf;
      uq  <= add_res;
      sb_pipe(1) <= s1_sb;
      for i in 2 to 11 loop
        sb_pipe(i) <= sb_pipe(i - 1);
      end loop;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- Stages 3 to 5: integer and fraction, wrap
  ----------------------------------------------------------------------------
  stages : process (clk)
  begin
    if rising_edge(clk) then
      -- stage 3: |u'| * 2^25 (uq is u', add_res is v')
      if FASTSUB then
        s3_u  <= half_fin(hp_u);
        s3_v  <= half_fin(hp_v);
        s3_sb <= hp_sb;
      else
        s3_u  <= to_split(uq);
        s3_v  <= to_split(v_res);
        s3_sb <= sb_pipe(11);
      end if;
      -- stage 4: coordinates x0 and x0 + 1, fractions
      s4_cu0 <= split_coord(s3_u);
      s4_cu1 <= next_coord(split_coord(s3_u));
      s4_cv0 <= split_coord(s3_v);
      s4_cv1 <= next_coord(split_coord(s3_v));
      s4_fu  <= split_frac(s3_u);
      s4_fv  <= split_frac(s3_v);
      s4_sb  <= s3_sb;
      -- stage 5: wrap, fractions as floats. The registers keep the data of the last sample.
      s5_v <= s4_sb.valid;
      if s4_sb.valid = '1' then
        s5_xa <= wrap(s4_cu0, s4_sb.wms, s4_sb.lgu, s4_sb.minu, s4_sb.maxu);
        s5_xb <= wrap(s4_cu1, s4_sb.wms, s4_sb.lgu, s4_sb.minu, s4_sb.maxu);
        s5_ya <= wrap(s4_cv0, s4_sb.wmt, s4_sb.lgv, s4_sb.minv, s4_sb.maxv);
        s5_yb <= wrap(s4_cv1, s4_sb.wmt, s4_sb.lgv, s4_sb.minv, s4_sb.maxv);
        s5_fx <= frac_to_fp(s4_fu);
        s5_fy <= frac_to_fp(s4_fv);
        s5_sb <= s4_sb;
      end if;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- The 4 beats. Stage 5 holds the data for 4 clocks (the next sample comes 4 clocks later at the earliest).
  ----------------------------------------------------------------------------
  b_valid <= s5_v or bact;
  b_k     <= "00" when s5_v = '1' else bk;
  b_x     <= s5_xb when b_k(0) = '1' else s5_xa;
  b_y     <= s5_yb when b_k(1) = '1' else s5_ya;

  beats : process (clk)
  begin
    if rising_edge(clk) then
      if s5_v = '1' then
        bact     <= '1';
        bk       <= to_unsigned(1, 2);
        o_fx_r   <= s5_fx;
        o_fy_r   <= s5_fy;
        o_side_r <= s5_sb.side;
      elsif bact = '1' then
        bk <= bk + 1;
        if bk = 3 then
          bact <= '0';
        end if;
      end if;
      o_k_r <= std_logic_vector(b_k);
      o_x_r <= std_logic_vector(b_x);
      o_y_r <= std_logic_vector(b_y);
    end if;
  end process;

  g_beat : if not QUAD generate
    addr : entity work.gs_addr
      port map (
        clk      => clk,
        i_valid  => b_valid,
        i_psm    => s5_sb.psm,
        i_bp     => s5_sb.tbp,
        i_bw     => s5_sb.tbw,
        i_x      => '0' & std_logic_vector(b_x),
        i_y      => '0' & std_logic_vector(b_y),
        o_valid  => o_valid,
        o_addr   => o_addr,
        o_nibble => o_nibble,
        o_size   => o_size
      );
    o_quad_addr <= (others => '0');
    o_quad_nib  <= (others => '0');
  end generate g_beat;

  g_quad : if QUAD generate
    type xy_t is array (0 to 3) of std_logic_vector(10 downto 0);
    signal lx, ly : xy_t;
    signal v      : std_logic_vector(3 downto 0);
  begin
    lx <= ('0' & std_logic_vector(s5_xa), '0' & std_logic_vector(s5_xb),
           '0' & std_logic_vector(s5_xa), '0' & std_logic_vector(s5_xb));
    ly <= ('0' & std_logic_vector(s5_ya), '0' & std_logic_vector(s5_ya),
           '0' & std_logic_vector(s5_yb), '0' & std_logic_vector(s5_yb));
    g_lane : for k in 0 to 3 generate
      a : entity work.gs_addr
        port map (
          clk      => clk,
          i_valid  => s5_v,
          i_psm    => s5_sb.psm,
          i_bp     => s5_sb.tbp,
          i_bw     => s5_sb.tbw,
          i_x      => lx(k),
          i_y      => ly(k),
          o_valid  => v(k),
          o_addr   => o_quad_addr(22 * k + 21 downto 22 * k),
          o_nibble => o_quad_nib(k),
          o_size   => open
        );
    end generate g_lane;
    o_valid  <= v(0);
    o_addr   <= (others => '0');
    o_nibble <= '0';
    o_size   <= (others => '0');
  end generate g_quad;

  o_k    <= o_k_r;
  o_x    <= o_x_r;
  o_y    <= o_y_r;
  o_fx   <= o_fx_r;
  o_fy   <= o_fy_r;
  o_side <= o_side_r;

end architecture rtl;
