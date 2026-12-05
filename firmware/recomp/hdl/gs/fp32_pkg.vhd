-------------------------------------------------------------------------------
-- Title      : IEEE binary32 package: types and helpers of the fp32 units (PLAN M5)
-- File       : fp32_pkg.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Types, constants and functions for the units fp32_add, fp32_mul, fp32_div,
-- fp32_from_int and fp32_to_int. The units give the same bits as the x86 SSE
-- instructions addss, subss, mulss, divss, cvtsi2ss and cvttss2si.
-- Rules of all units:
--  * Rounding: round to nearest, ties to even. No other mode.
--  * Denormals are real values. There is no flush to zero (FTZ) and no denormals
--    are zero (DAZ). This is the default of the x86 SSE unit.
--  * NaN: if the first operand is a NaN, the result is this NaN with the quiet bit
--    set. Else, if the second operand is a NaN, the result is this NaN with the
--    quiet bit set. The sign and the payload do not change. This is the rule of the
--    x86 SSE unit. The operation subss does not flip the sign of a NaN.
--  * An invalid operation (inf - inf, 0 * inf, 0 / 0, inf / inf) gives the default
--    NaN of the x86 unit: 0xFFC00000. Its sign bit is 1.
--  * The conversion to integer gives 0x80000000 for a NaN, for an infinity and for
--    a value out of the range of int32. This is the integer indefinite of x86.
-- The shared rounding steps are three stages. Each unit builds a record
-- (fp32_rnd_t) of a normalised result. Then the unit calls the functions
-- fp32_rnd_a1, fp32_rnd_a2 and fp32_rnd_b, one in each clock:
--  * a1 (input: biased exponent of the normalised value): decides overflow, normal
--    or denormal result and the shift amount for a denormal result.
--  * a2: shifts the mantissa right with a sticky bit (jam).
--  * b: rounds and packs. The rounding increment is added to the 31 bits
--    "exponent and fraction". A carry of the fraction then goes into the exponent.
--    A carry out of the largest exponent gives infinity.
-- The mantissa v has 26 bits: 24 bits of the value, the guard bit and the sticky bit.
-- The value is normalised if the bit 25 is 1. The sticky bit is the OR of all bits
-- below the guard bit.
-- The latency constants give the clocks from i_valid to o_valid of each unit.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package fp32_pkg is

  subtype fp32_t is std_logic_vector(31 downto 0);

  -- Default NaN of the x86 SSE unit (the result of an invalid operation)
  constant FP32_NAN_DEFAULT : fp32_t := x"FFC00000";

  -- Latency in clocks from i_valid to o_valid. Each unit takes one operation in each clock.
  constant FP32_ADD_LATENCY      : natural := 10;
  constant FP32_MUL_LATENCY      : natural := 9;
  constant FP32_DIV_LATENCY      : natural := 33;
  constant FP32_FROM_INT_LATENCY : natural := 5;
  constant FP32_TO_INT_LATENCY   : natural := 4;

  -- Unit IDs: add, multiply, divide, from integer, to integer.
  -- FAST is opt-in. Hardware timing is not established by simulation.
  function fp32_cycles(unit_id : natural; fast : boolean) return positive;

  -- Record of the shared rounding steps
  type fp32_rnd_t is record
    sign : std_logic;
    ex   : signed(11 downto 0);    -- before a1: biased exponent. After a1: field E.
    sh   : unsigned(4 downto 0);   -- shift amount of a denormal result, set by a1
    v    : unsigned(25 downto 0);  -- 24 value bits, guard bit, sticky bit
  end record fp32_rnd_t;

  constant FP32_RND_INIT : fp32_rnd_t := (sign => '0', ex => (others => '0'), sh => (others => '0'),
                                          v => (others => '0'));

  function fp32_is_nan  (x : fp32_t) return boolean;
  function fp32_is_inf  (x : fp32_t) return boolean;
  function fp32_is_zero (x : fp32_t) return boolean;
  -- Quiet NaN of a NaN: the quiet bit (bit 22) is set
  function fp32_quiet   (x : fp32_t) return fp32_t;

  -- Number of leading zeros of x. The result is the length of x if x is 0.
  function fp32_clz (x : unsigned) return natural;
  -- Shift right by sh. The bits that leave the vector go (OR) into the bit 0.
  function fp32_shr_jam (v : unsigned; sh : unsigned) return unsigned;

  function fp32_rnd_a1 (r : fp32_rnd_t) return fp32_rnd_t;
  function fp32_rnd_a2 (r : fp32_rnd_t) return fp32_rnd_t;
  function fp32_rnd_b  (r : fp32_rnd_t) return fp32_t;

  -- Helper functions of the bilinear filter (gs_texlin and gs_texlin_q)
  function int_to_fp(neg : std_logic; mag : unsigned(7 downto 0)) return std_logic_vector;
  function round_final(f : std_logic_vector(31 downto 0)) return std_logic_vector;
end package fp32_pkg;

package body fp32_pkg is

  function fp32_cycles(unit_id : natural; fast : boolean) return positive is
  begin
    case unit_id is
      when 0 => if fast then return 8; else return FP32_ADD_LATENCY; end if;
      when 1 => if fast then return 7; else return FP32_MUL_LATENCY; end if;
      when 2 => if fast then return 20; else return FP32_DIV_LATENCY; end if;
      when 3 => if fast then return 4; else return FP32_FROM_INT_LATENCY; end if;
      when 4 => if fast then return 3; else return FP32_TO_INT_LATENCY; end if;
      when others => assert false report "unknown fp32 unit" severity failure; return 1;
    end case;
  end function;

  function fp32_is_nan (x : fp32_t) return boolean is
  begin
    return x(30 downto 23) = x"FF" and x(22 downto 0) /= (22 downto 0 => '0');
  end function fp32_is_nan;

  function fp32_is_inf (x : fp32_t) return boolean is
  begin
    return x(30 downto 23) = x"FF" and x(22 downto 0) = (22 downto 0 => '0');
  end function fp32_is_inf;

  function fp32_is_zero (x : fp32_t) return boolean is
  begin
    return x(30 downto 0) = (30 downto 0 => '0');
  end function fp32_is_zero;

  function fp32_quiet (x : fp32_t) return fp32_t is
  begin
    return x or x"00400000";
  end function fp32_quiet;

  function fp32_clz (x : unsigned) return natural is
    variable v : unsigned(x'length - 1 downto 0) := x;
    variable n : natural := x'length;
  begin
    -- The loop goes up. The highest set bit makes the last assignment.
    for i in 0 to v'high loop
      if v(i) = '1' then
        n := v'high - i;
      end if;
    end loop;
    return n;
  end function fp32_clz;

  function fp32_shr_jam (v : unsigned; sh : unsigned) return unsigned is
    variable r    : unsigned(v'length - 1 downto 0) := v;
    variable s    : unsigned(sh'length - 1 downto 0) := sh;
    variable n    : natural;
    variable lost : std_logic;
  begin
    for i in 0 to s'high loop
      n := 2 ** i;
      if s(i) = '1' then
        lost := '0';
        for j in 0 to r'high loop
          if j < n then
            lost := lost or r(j);
          end if;
        end loop;
        if n < r'length then
          r := shift_right(r, n);
        else
          r := (others => '0');
        end if;
        r(0) := r(0) or lost;
      end if;
    end loop;
    return r;
  end function fp32_shr_jam;

  function fp32_rnd_a1 (r : fp32_rnd_t) return fp32_rnd_t is
    variable o : fp32_rnd_t := r;
  begin
    o.sh := (others => '0');
    if r.ex >= 255 then
      -- overflow: infinity
      o.ex := to_signed(255, 12);
      o.v  := (others => '0');
    elsif r.ex >= 1 then
      o.ex := r.ex - 1;
    else
      -- denormal result: field E is 0, the mantissa shifts right by 1 - ex
      o.ex := (others => '0');
      if r.ex <= -30 then
        o.sh := (others => '1');
      else
        o.sh := resize(unsigned(1 - r.ex), 5);
      end if;
    end if;
    return o;
  end function fp32_rnd_a1;

  function fp32_rnd_a2 (r : fp32_rnd_t) return fp32_rnd_t is
    variable o : fp32_rnd_t := r;
  begin
    o.v  := fp32_shr_jam(r.v, r.sh);
    o.sh := (others => '0');
    return o;
  end function fp32_rnd_a2;

  function fp32_rnd_b (r : fp32_rnd_t) return fp32_t is
    variable m24  : unsigned(23 downto 0);
    variable inc  : std_logic;
    variable pack : unsigned(30 downto 0);
  begin
    m24 := r.v(25 downto 2);
    -- RNE: round up if the guard bit is 1 and (the sticky bit is 1 or the LSB is 1)
    inc := r.v(1) and (r.v(0) or m24(0));
    pack := unsigned(r.ex(7 downto 0)) & to_unsigned(0, 23);
    pack := pack + resize(m24, 31) + resize(unsigned'(0 => inc), 31);
    return r.sign & std_logic_vector(pack);
  end function fp32_rnd_b;

  -- IEEE single of an integer of 9 bits (sign and magnitude, 0 .. 255)
  function int_to_fp(neg : std_logic; mag : unsigned(7 downto 0)) return std_logic_vector is
    variable p : natural range 0 to 7;
    variable m : unsigned(22 downto 0);
    variable r : std_logic_vector(31 downto 0);
  begin
    if mag = 0 then
      return x"00000000";
    end if;
    p := 0;
    for i in 0 to 7 loop
      if mag(i) = '1' then
        p := i;
      end if;
    end loop;
    -- the leading one is bit p: the mantissa is the bits below it, left aligned
    m := shift_left(resize(mag, 23), 23 - p);
    r := neg & std_logic_vector(to_unsigned(127 + p, 8)) & std_logic_vector(m);
    return r;
  end function;

  -- out = floor(f + 0.5) for 0 <= f <= 255 with the one rounding case (see the description)
  function round_final(f : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable e    : natural range 0 to 255;
    variable m    : unsigned(23 downto 0);
    variable ev   : integer range -127 to 128;
    variable ip   : unsigned(23 downto 0);
    variable half : unsigned(0 downto 0);
    variable o    : unsigned(8 downto 0);
  begin
    e := to_integer(unsigned(f(30 downto 23)));
    m := '1' & unsigned(f(22 downto 0));
    if f(31) = '1' then
      return x"00";
    elsif e < 126 then
      if f = x"3EFFFFFF" then
        return x"01";
      end if;
      return x"00";
    end if;
    ev := e - 127;
    if ev >= 8 then
      return x"FF";
    elsif ev = -1 then
      return x"01";
    end if;
    ip   := shift_right(m, 23 - ev);
    half := shift_right(m, 22 - ev)(0 downto 0);
    o    := resize(ip(8 downto 0), 9) + resize(half, 9);
    if o > 255 then
      return x"FF";
    end if;
    return std_logic_vector(o(7 downto 0));
  end function;

end package body fp32_pkg;
