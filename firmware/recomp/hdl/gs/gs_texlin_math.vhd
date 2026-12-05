-------------------------------------------------------------------------------
-- Title      : Finite arithmetic for the compact bilinear filter
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Inputs are finite. Fractions are in [0, 1]. Keep each binary32 rounding.
-- These functions describe logic between registers, not sequential software.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

package gs_texlin_math is
  type aligned_t is record
    x, y : unsigned(26 downto 0);
    e : unsigned(7 downto 0);
    sign, subtract : std_logic;
  end record;
  constant ALIGNED_ZERO : aligned_t := (x => (others => '0'), y => (others => '0'),
    e => (others => '0'), sign => '0', subtract => '0');
  type sum_t is record
    value : unsigned(27 downto 0);
    e : unsigned(7 downto 0);
    sign, subtract : std_logic;
  end record;
  constant SUM_ZERO : sum_t := (value => (others => '0'), e => (others => '0'),
    sign => '0', subtract => '0');
  type product_t is record
    value : unsigned(47 downto 0);
    e : signed(11 downto 0);
    sign : std_logic;
  end record;
  constant PRODUCT_ZERO : product_t := (value => (others => '0'),
    e => (others => '0'), sign => '0');
  type small_product_t is record
    value : unsigned(31 downto 0);
    e : unsigned(7 downto 0);
    sign : std_logic;
  end record;
  constant SMALL_ZERO : small_product_t := (value => (others => '0'),
    e => (others => '0'), sign => '0');
  function align(a, b : fp32_t; subtract : std_logic) return aligned_t;
  function add(a : aligned_t) return sum_t;
  function finish(a : sum_t) return fp32_t;
  function norm(a : sum_t) return fp32_rnd_t;            -- finish = rounded(norm), for 2 register stages
  function product(a, b : fp32_t) return product_t;
  function normalize(a : product_t) return fp32_rnd_t;
  function small_product(delta : signed(8 downto 0); fraction : fp32_t) return small_product_t;
  function finish(a : small_product_t) return fp32_t;
  function norm(a : small_product_t) return fp32_rnd_t;  -- finish = rounded(norm), for 2 register stages
  function rounded(a : fp32_rnd_t) return fp32_t;
end package;

package body gs_texlin_math is
  function exponent(a : fp32_t) return unsigned is
  begin
    if a(30 downto 23) = x"00" then return unsigned'(x"01"); end if;
    return unsigned(a(30 downto 23));
  end function;
  function mantissa(a : fp32_t) return unsigned is
  begin
    if a(30 downto 23) = x"00" then return '0' & unsigned(a(22 downto 0)); end if;
    return '1' & unsigned(a(22 downto 0));
  end function;
  function rounded(a : fp32_rnd_t) return fp32_t is
  begin
    return fp32_rnd_b(fp32_rnd_a2(fp32_rnd_a1(a)));
  end function;
  function align(a, b : fp32_t; subtract : std_logic) return aligned_t is
    variable x, y, effective : fp32_t;
    variable r : aligned_t;
    variable distance : unsigned(7 downto 0);
    variable sh : unsigned(4 downto 0);
  begin
    effective := (b(31) xor subtract) & b(30 downto 0);
    x := a; y := effective;
    if unsigned(effective(30 downto 0)) > unsigned(a(30 downto 0)) then
      x := effective; y := a;
    end if;
    r.e := exponent(x);
    distance := exponent(x) - exponent(y);
    sh := distance(4 downto 0);
    if distance >= 32 then sh := (others => '1'); end if;
    r.x := mantissa(x) & "000";
    r.y := fp32_shr_jam(mantissa(y) & "000", sh);
    r.sign := x(31); r.subtract := x(31) xor y(31);
    return r;
  end function;
  function add(a : aligned_t) return sum_t is
    variable r : sum_t;
  begin
    if a.subtract = '1' then r.value := ('0' & a.x) - ('0' & a.y);
    else r.value := ('0' & a.x) + ('0' & a.y); end if;
    r.e := a.e; r.sign := a.sign; r.subtract := a.subtract;
    return r;
  end function;
  function norm(a : sum_t) return fp32_rnd_t is
    variable r : fp32_rnd_t := FP32_RND_INIT;
    variable shifted : unsigned(27 downto 0);
    variable zeros : natural range 0 to 28;
  begin
    zeros := fp32_clz(a.value);
    shifted := shift_left(a.value, zeros);
    r.ex := signed(resize(a.e, 12)) + 1 - to_signed(zeros, 12);
    r.sign := a.sign;
    r.v := shifted(27 downto 3) & (or shifted(2 downto 0));
    if a.value = 0 then r.ex := (others => '0'); r.sign := a.sign and not a.subtract; end if;
    return r;
  end function;
  function finish(a : sum_t) return fp32_t is
  begin
    return rounded(norm(a));
  end function;
  function product(a, b : fp32_t) return product_t is
    variable r : product_t;
  begin
    r.value := mantissa(a) * mantissa(b);
    r.e := signed(resize(exponent(a), 12)) + signed(resize(exponent(b), 12)) - 173;
    r.sign := a(31) xor b(31);
    return r;
  end function;
  function normalize(a : product_t) return fp32_rnd_t is
    variable r : fp32_rnd_t := FP32_RND_INIT;
    variable shifted : unsigned(47 downto 0);
    variable zeros : natural range 0 to 48;
  begin
    zeros := fp32_clz(a.value);
    shifted := shift_left(a.value, zeros);
    r.ex := a.e + 47 - to_signed(zeros, 12);
    r.v := shifted(47 downto 23) & (or shifted(22 downto 0));
    r.sign := a.sign;
    if a.value = 0 then r.ex := (others => '0'); end if;
    return r;
  end function;
  function small_product(delta : signed(8 downto 0); fraction : fp32_t) return small_product_t is
    variable r : small_product_t;
    variable magnitude : unsigned(8 downto 0);
  begin
    magnitude := unsigned(abs(delta));
    r.value := magnitude(7 downto 0) * mantissa(fraction);
    r.e := exponent(fraction); r.sign := delta(8) xor fraction(31);
    return r;
  end function;
  function norm(a : small_product_t) return fp32_rnd_t is
    variable r : fp32_rnd_t := FP32_RND_INIT;
    variable shifted : unsigned(31 downto 0);
    variable zeros : natural range 0 to 32;
  begin
    zeros := fp32_clz(a.value);
    shifted := shift_left(a.value, zeros);
    r.ex := signed(resize(a.e, 12)) + 8 - to_signed(zeros, 12);
    r.v := shifted(31 downto 7) & (or shifted(6 downto 0));
    r.sign := a.sign;
    if a.value = 0 then r.ex := (others => '0'); end if;
    return r;
  end function;
  function finish(a : small_product_t) return fp32_t is
  begin
    return rounded(norm(a));
  end function;
end package body;
