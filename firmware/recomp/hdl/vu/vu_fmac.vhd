-------------------------------------------------------------------------------
-- Title      : VU FMAC: 4-lane upper float unit of the vector units (PLAN_PERFORMANCE)
-- File       : vu_fmac.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- First unit of the VU1 micro program in the FPGA. It does the upper instructions
-- ADD, SUB, MUL, MADD, MSUB, MAX, MINI and ABS on 4 lanes (x, y, z, w) with the rules of the
-- runtime of ps2-native-recomp (runtime/include/ps2/vu_ops.hpp, fpu.hpp):
--   fix(v): field E = 255 gives the largest float with the sign (0x7F7FFFFF), field E = 0
--           (a zero or a denormal) gives a zero with the sign. Other values do not change.
--   ADD  = fix(fix(fs) + fix(ft))          SUB  = fix(fix(fs) - fix(ft))
--   MUL  = fix(fix(fs) * fix(ft))
--   MADD = fix(fix(acc) + fix(fix(fs) * fix(ft)))
--   MSUB = fix(fix(acc) - fix(fix(fs) * fix(ft)))
--   MAX, MINI: order key = sign and magnitude (-0 = +0), the first operand wins if equal.
--           No fix: the result is one of the two operands with all its bits.
--   + and * are the x86 instructions addss, subss and mulss (round to nearest even).
-- fp32_add and fp32_mul of the GS study give the bits of addss, subss and mulss.
-- A fixed operand is never a NaN, an infinity or a denormal.
--
-- Data path of a lane: fix of the inputs (stage 1), fp32_mul, fix of the product,
-- fp32_add, fix and merge (last stage). MUL uses the adder with the second operand -0:
-- p + (-0) = p for each p (also for +0 and -0). ADD and SUB take the delayed operands.
-- MAX and MINI take a delay line. Thus all operations have the same latency LAT.
--
-- Merge: lane i (i = 0 is x, bits 31..0) takes the result if i_dest(3 - i) = 1, else
-- the lane of i_old (the old value of the target register, VU field order: dest bit 3 is x).
-- MAC flags (o_mac, the rule of vuops::flags for the lanes of dest), bit numbers for lane i:
--   bit 3 - i   Z: field E of the result is 0
--   bit 7 - i   S: sign of the result is 1
--   bit 15 - i  O: magnitude of the result is 0x7FFFFFFF (only MAX and MINI can give it)
--   The U bits (11 .. 8) are 0.
-- EXACT = true: the rules of ps2::fp (runtime/include/ps2/fpu.hpp). vurecomp uses them for VU0
-- programs, the micro interpreter (vu_micro.cpp) for both units:
--   add: flush of denormals, 1 guard bit, cut toward zero, exact cancellation gives +0.
--   mul: 24 x 24 bit product, cut toward zero. Field E = 255 is a normal value.
--   Overflow gives the sign and 0x7FFFFFFF, underflow gives the zero with the sign.
--   MAX, MINI: fp::max and fp::min (bit order, -0 below +0).
--   This data path has no fp32 unit (4 stages, LAT = 4, the stages are not balanced).
-- EXACT = false: the rules above with fix (vuops). vurecomp uses them for VU1 programs.
-- Interface: one operation in each clock, no stop. o_valid comes LAT clocks after i_valid.
-- EMAC (KNOWLEDGE K281, only with LEAN): o_emac has the MAC flags of an ADD or SUB one clock before o_mac, when
--   o_emac_ok = 1. The Z and S flags of a sum come from the operands without the add: both exponents 0 gives Z
--   and the sign "both signs 1"; the same magnitude with opposite signs gives +0; else the sign of the larger
--   magnitude and no Z. This is the result of the adder only if the larger exponent is 27 or more (the close path
--   removes at most 26 bits, thus no underflow). Else o_emac_ok is 0. The adder never gives the O flag.
-- The broadcast field (bc) and the register file are outside this unit: i_ft has the
-- broadcast value in each lane.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

package vu_fmac_pkg is
  constant VU_ADD  : std_logic_vector(2 downto 0) := "000";
  constant VU_SUB  : std_logic_vector(2 downto 0) := "001";
  constant VU_MUL  : std_logic_vector(2 downto 0) := "010";
  constant VU_MADD : std_logic_vector(2 downto 0) := "011";
  constant VU_MSUB : std_logic_vector(2 downto 0) := "100";
  constant VU_MAX  : std_logic_vector(2 downto 0) := "101";
  constant VU_MINI : std_logic_vector(2 downto 0) := "110";
  constant VU_ABS  : std_logic_vector(2 downto 0) := "111";   -- fs with sign 0, no fix (both rule sets)
  function vu_lat(fast, exact : boolean) return positive;
  -- LEAN (only with EXACT = false): the short float unit of the vuops rules, 5 clocks
  function vu_lat(fast, exact, lean : boolean) return positive;
  -- LAT4 (KNOWLEDGE K243, only with LEAN): 4 clocks, the stage A1 is a part of the stage M2
  function vu_lat(fast, exact, lean, lat4 : boolean) return positive;
  constant VU_LEAN_ACC : positive := 4;    -- LEAN: vu_fmac reads i_acc in this clock after the clock of i_valid
  -- LEAN: a word that reads ACC can issue this number of clocks after the word that writes ACC (bypass of the adder
  -- result in vu_fmac, D1 of PLAN_PERFORMANCE)
  constant VU_LEAN_ACC_D : positive := 1;    -- V4 (KNOWLEDGE K204): the adder of MADD and MSUB is one clock
  -- ps2::fp rules (fpu.hpp), bit for bit
  function fpx_add(a, b : std_logic_vector(31 downto 0)) return std_logic_vector;
  function fpx_mul(a, b : std_logic_vector(31 downto 0)) return std_logic_vector;
  function fpx_max(a, b : std_logic_vector(31 downto 0)) return std_logic_vector;
  function fpx_min(a, b : std_logic_vector(31 downto 0)) return std_logic_vector;
end package vu_fmac_pkg;

package body vu_fmac_pkg is
  function vu_lat(fast, exact : boolean) return positive is
  begin
    if exact then return 4; end if;
    return 1 + fp32_cycles(1, fast) + 1 + fp32_cycles(0, fast) + 1;
  end function;

  function vu_lat(fast, exact, lean : boolean) return positive is
  begin
    if lean and not exact then return 5; end if;
    return vu_lat(fast, exact);
  end function;

  function vu_lat(fast, exact, lean, lat4 : boolean) return positive is
  begin
    if lean and not exact and lat4 then return 4; end if;
    return vu_lat(fast, exact, lean);
  end function;

  function flush(x : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    if x(30 downto 23) = x"00" then return x(31) & (30 downto 0 => '0'); end if;
    return x;
  end function;

  -- fp::pack: e > 255 gives sign | 0x7FFFFFFF, e <= 0 gives the sign, else the fields
  function pack(s : std_logic; e : integer; m : unsigned(22 downto 0)) return std_logic_vector is
  begin
    if e > 255 then return s & (30 downto 0 => '1'); end if;
    if e <= 0 then return s & (30 downto 0 => '0'); end if;
    return s & std_logic_vector(to_unsigned(e, 8)) & std_logic_vector(m);
  end function;

  function fpx_add(a, b : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable x, y : std_logic_vector(31 downto 0);
    variable e, d, sh : integer;
    variable ma, mb : unsigned(25 downto 0);
  begin
    x := flush(a); y := flush(b);
    if y(30 downto 0) = (30 downto 0 => '0') then
      if x(30 downto 0) /= (30 downto 0 => '0') then return x; end if;
      return x and y;
    end if;
    if x(30 downto 0) = (30 downto 0 => '0') then return y; end if;
    if unsigned(y(30 downto 0)) > unsigned(x(30 downto 0)) then
      x := flush(b); y := flush(a);
    end if;
    e := to_integer(unsigned(x(30 downto 23)));
    d := e - to_integer(unsigned(y(30 downto 23)));
    ma := "01" & unsigned(x(22 downto 0)) & '0';
    if d > 25 then
      mb := (others => '0');
    else
      mb := shift_right("01" & unsigned(y(22 downto 0)) & '0', d);
    end if;
    if x(31) /= y(31) then
      ma := ma - mb;
      if ma = 0 then return (31 downto 0 => '0'); end if;
      sh := 0;
      for k in 24 downto 0 loop     -- leading zeros below bit 24 (countl_zero(ma) - 7)
        if ma(k) = '1' then sh := 24 - k; exit; end if;
      end loop;
      ma := shift_left(ma, sh);
      e := e - sh;
    else
      ma := ma + mb;
      if ma(25) = '1' then
        ma := shift_right(ma, 1);
        e := e + 1;
      end if;
    end if;
    return pack(x(31), e, ma(23 downto 1));
  end function;

  function fpx_mul(a, b : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable s : std_logic;
    variable e : integer;
    variable m : unsigned(47 downto 0);
  begin
    s := a(31) xor b(31);
    if a(30 downto 23) = x"00" or b(30 downto 23) = x"00" then return s & (30 downto 0 => '0'); end if;
    m := ('1' & unsigned(a(22 downto 0))) * ('1' & unsigned(b(22 downto 0)));
    e := to_integer(unsigned(a(30 downto 23))) + to_integer(unsigned(b(30 downto 23))) - 127;
    if m(47) = '1' then
      return pack(s, e + 1, m(46 downto 24));
    end if;
    return pack(s, e, m(45 downto 23));
  end function;

  -- fp::max and fp::min: signed compare of the bits, the order of two negative values reversed
  function fpx_max(a, b : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    if a(31) = '1' and b(31) = '1' then
      if signed(a) < signed(b) then return a; end if;
      return b;
    end if;
    if signed(a) > signed(b) then return a; end if;
    return b;
  end function;

  function fpx_min(a, b : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    if a(31) = '1' and b(31) = '1' then
      if signed(a) > signed(b) then return a; end if;
      return b;
    end if;
    if signed(a) < signed(b) then return a; end if;
    return b;
  end function;
end package body vu_fmac_pkg;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;
use work.vu_fmac_pkg.all;

entity vu_fmac is
  generic (
    FAST  : boolean := false;   -- fast fp32 units (LAT = 18 instead of 22)
    EXACT : boolean := false;   -- ps2::fp rules (LAT = 4)
    LEAN  : boolean := false;   -- vuops rules with a short data path (LAT = 5), only with EXACT = false.
                                -- The unit reads i_acc VU_LEAN_ACC clocks after the clock of i_valid.
                                -- i_acc must then have the results of all earlier words that write ACC (also
                                -- the result of o_res in this clock).
    LAT4  : boolean := false;   -- K243 (needs LEAN): LAT = 4, the stage A1 is a part of the stage M2. The unit
                                -- then reads i_acc VU_LEAN_ACC - 1 clocks after the clock of i_valid.
    EMAC  : boolean := false    -- K281 (needs LEAN): the MAC flags of ADD and SUB one clock before o_mac (o_emac)
  );
  port (
    clk     : in  std_logic;
    i_valid : in  std_logic;
    i_op    : in  std_logic_vector(2 downto 0);
    i_dest  : in  std_logic_vector(3 downto 0);     -- bit 3 = x
    i_fs    : in  std_logic_vector(127 downto 0);   -- lane i in bits 32 i + 31 .. 32 i
    i_ft    : in  std_logic_vector(127 downto 0);
    i_acc   : in  std_logic_vector(127 downto 0);
    i_tacc  : in  std_logic := '0';                 -- LEAN: the target of the word is ACC (bypass to i_acc)
    -- LEAN: ACC of the register file without the bypass of the write-back, a fixed value (only results of this unit
    -- write ACC). The unit adds this value and its own last result in parallel and selects after the adder (V4, K204).
    i_acc_rf : in std_logic_vector(127 downto 0) := (others => '0');
    i_old   : in  std_logic_vector(127 downto 0);
    o_valid : out std_logic;
    o_res   : out std_logic_vector(127 downto 0);
    o_mac   : out std_logic_vector(15 downto 0);
    o_emac_ok : out std_logic;                      -- EMAC: o_emac has the flags of the word of the next o_mac
    o_emac  : out std_logic_vector(15 downto 0)
  );
end entity vu_fmac;

architecture rtl of vu_fmac is
  constant LM : positive := fp32_cycles(1, FAST);
  constant LA : positive := fp32_cycles(0, FAST);
  constant LAT : positive := vu_lat(FAST, EXACT, LEAN, LAT4);
  constant NEG0 : std_logic_vector(31 downto 0) := x"80000000";

  function fix(x : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    if x(30 downto 23) = x"00" then
      return x(31) & (30 downto 0 => '0');
    elsif x(30 downto 23) = x"FF" then
      return x(31) & "1111111011111111111111111111111";
    end if;
    return x;
  end function;

  function key(x : std_logic_vector(31 downto 0)) return signed is
    variable m : signed(32 downto 0);
  begin
    m := signed("00" & x(30 downto 0));
    if x(31) = '1' then return -m; end if;
    return m;
  end function;

  type ctl_t is record
    v    : std_logic;
    op   : std_logic_vector(2 downto 0);
    dest : std_logic_vector(3 downto 0);
    old  : std_logic_vector(127 downto 0);
    mm   : std_logic_vector(127 downto 0);      -- result of MAX or MINI
    a, b : std_logic_vector(127 downto 0);      -- fixed fs, ft (for ADD and SUB)
    acc  : std_logic_vector(127 downto 0);      -- fixed acc
    tacc : std_logic;                           -- the target is ACC
  end record;
  constant CZ : ctl_t := ('0', "000", "0000", (others => '0'), (others => '0'), (others => '0'),
                          (others => '0'), (others => '0'), '0');
  type ctl_arr_t is array (1 to LAT - 1) of ctl_t;
  signal c : ctl_arr_t := (others => CZ);

  signal s1_a, s1_b : std_logic_vector(127 downto 0) := (others => '0');
  signal mv : std_logic_vector(3 downto 0);
  signal mo : std_logic_vector(127 downto 0);
  signal p2_a, p2_b : std_logic_vector(127 downto 0) := (others => '0');
  signal p2_sub, p2_v : std_logic := '0';
  signal av : std_logic_vector(3 downto 0);
  signal ao : std_logic_vector(127 downto 0);
  signal xp, res : std_logic_vector(127 downto 0) := (others => '0');
  signal r_v : std_logic := '0';
  signal r_res : std_logic_vector(127 downto 0) := (others => '0');
  signal r_mac : std_logic_vector(15 downto 0) := (others => '0');
  signal r_emac : std_logic_vector(15 downto 0) := (others => '0');
  signal r_emac_ok : std_logic := '0';
begin

  -- stage 1: fix of the inputs, MAX and MINI, control
  p_s1 : process (clk)
    variable n : ctl_t;
    variable a, b : std_logic_vector(31 downto 0);
  begin
    if rising_edge(clk) then
      n.v := i_valid; n.op := i_op; n.dest := i_dest; n.old := i_old; n.tacc := i_tacc;
      for i in 0 to 3 loop
        a := i_fs(32 * i + 31 downto 32 * i);
        b := i_ft(32 * i + 31 downto 32 * i);
        if EXACT then
          n.a(32 * i + 31 downto 32 * i) := a;
          n.b(32 * i + 31 downto 32 * i) := b;
          n.acc(32 * i + 31 downto 32 * i) := i_acc(32 * i + 31 downto 32 * i);
        else
          n.a(32 * i + 31 downto 32 * i) := fix(a);
          n.b(32 * i + 31 downto 32 * i) := fix(b);
          n.acc(32 * i + 31 downto 32 * i) := fix(i_acc(32 * i + 31 downto 32 * i));
        end if;
        if i_op = VU_ABS then
          n.mm(32 * i + 31 downto 32 * i) := '0' & a(30 downto 0);
        elsif EXACT then
          if i_op = VU_MAX then
            n.mm(32 * i + 31 downto 32 * i) := fpx_max(a, b);
          else
            n.mm(32 * i + 31 downto 32 * i) := fpx_min(a, b);
          end if;
        elsif (i_op = VU_MAX and key(a) >= key(b)) or (i_op = VU_MINI and key(a) <= key(b)) then
          n.mm(32 * i + 31 downto 32 * i) := a;
        else
          n.mm(32 * i + 31 downto 32 * i) := b;
        end if;
      end loop;
      c(1) <= n;
      s1_a <= n.a;
      s1_b <= n.b;
      for k in 2 to LAT - 1 loop
        c(k) <= c(k - 1);
      end loop;
    end if;
  end process p_s1;

  g_host : if not EXACT and not LEAN generate
  g_lane : for i in 0 to 3 generate
    u_mul : entity work.fp32_mul
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => c(1).v, i_a => s1_a(32 * i + 31 downto 32 * i),
                i_b => s1_b(32 * i + 31 downto 32 * i), o_valid => mv(i), o_res => mo(32 * i + 31 downto 32 * i));
    u_add : entity work.fp32_add
      generic map (FAST => FAST)
      port map (clk => clk, i_valid => p2_v, i_a => p2_a(32 * i + 31 downto 32 * i),
                i_b => p2_b(32 * i + 31 downto 32 * i), i_sub => p2_sub,
                o_valid => av(i), o_res => ao(32 * i + 31 downto 32 * i));
  end generate;

  -- stage 1 + LM + 1: fix of the product, operands of the adder
  p_s2 : process (clk)
    variable k : ctl_t;
    variable p : std_logic_vector(31 downto 0);
  begin
    if rising_edge(clk) then
      k := c(1 + LM);
      p2_v <= k.v;
      p2_sub <= '0';
      if k.op = VU_SUB or k.op = VU_MSUB then p2_sub <= '1'; end if;
      for i in 0 to 3 loop
        p := fix(mo(32 * i + 31 downto 32 * i));
        case k.op is
          when VU_ADD | VU_SUB =>
            p2_a(32 * i + 31 downto 32 * i) <= k.a(32 * i + 31 downto 32 * i);
            p2_b(32 * i + 31 downto 32 * i) <= k.b(32 * i + 31 downto 32 * i);
          when VU_MADD | VU_MSUB =>
            p2_a(32 * i + 31 downto 32 * i) <= k.acc(32 * i + 31 downto 32 * i);
            p2_b(32 * i + 31 downto 32 * i) <= p;
          when others =>
            p2_a(32 * i + 31 downto 32 * i) <= p;
            p2_b(32 * i + 31 downto 32 * i) <= NEG0;
        end case;
      end loop;
    end if;
  end process p_s2;
  res <= ao;
  end generate g_host;

  -- LEAN: multiplier in 2 clocks, adder in 2 clocks. The operands are fixed values (a normal value or a zero).
  -- The results are the bits of mulss, addss and subss with the fix rule: an overflow gives the largest float,
  -- a result below the smallest normal float gives the zero with the sign.
  g_lean : if not EXACT and LEAN generate
    constant FMAX : std_logic_vector(30 downto 0) := "1111111011111111111111111111111";
    type m1_t is record
      sign, zero : std_logic;
      e    : unsigned(8 downto 0);
      prod : unsigned(47 downto 0);
    end record;
    type m1_arr_t is array (0 to 3) of m1_t;
    signal m1 : m1_arr_t;
    signal lp : std_logic_vector(127 downto 0) := (others => '0');     -- products, fixed
    -- A1: the operands of the adder (V4, KNOWLEDGE K204). MADD and MSUB read ACC in A2: the add of A2 is one clock,
    -- thus a word that reads ACC can issue in the clock after the word that writes it (ACC distance 1).
    type a1_t is record
      x, y : std_logic_vector(31 downto 0);          -- y has the sign of SUB and MSUB. MADD and MSUB: x is ACC (see A1)
      ma   : std_logic;                              -- MADD or MSUB: x is ACC
      sb   : std_logic;                              -- MSUB: invert the sign of y
      byp  : std_logic_vector(31 downto 0);          -- the product (MUL)
    end record;
    type a1_arr_t is array (0 to 3) of a1_t;
    signal a1 : a1_arr_t;
    -- p_sel(i) = 1: the word in the write-back (o_res of this clock) writes lane i of ACC
    signal p_sel : std_logic_vector(3 downto 0) := "0000";

    function lzc27(x : unsigned(26 downto 0)) return natural is
    begin
      for k in 26 downto 0 loop
        if x(k) = '1' then return 26 - k; end if;
      end loop;
      return 27;
    end function;

    -- sum of two values (addss with the fix rule). The operand with the larger exponent is A. The far path
    -- aligns B with the sticky bit and adds. It also adds the round increment of each of the three
    -- normalisation cases in parallel, thus the round step has no carry chain after the sum. The close path
    -- (opposite signs, exponent difference 0 or 1) subtracts exactly, counts the leading zeros and shifts.
    -- Only its case without leading zeros can round, and that sum with the increment is also parallel.
    -- The result is the same as the earlier form with a magnitude compare, swap and serial round (K204).
    function ladd(xi, yi : std_logic_vector(31 downto 0)) return std_logic_vector is
      variable x, y, r : std_logic_vector(31 downto 0);
      variable sx, sy, sr, bz, yz, cl, g, st, rnd : std_logic;
      variable ex : unsigned(7 downto 0);
      variable mx, my24, m : unsigned(23 downto 0);
      variable my, sc, sh, t : unsigned(26 downto 0);
      variable lz : natural range 0 to 27;
      variable d : natural range 0 to 255;
      variable e : integer range -1024 to 1023;
      variable m25 : unsigned(24 downto 0);
      variable sa, sb : unsigned(24 downto 0);
      variable s28 : unsigned(27 downto 0);
      variable a29, a16, a8, a4, b29, r16, r8, r4, c8 : unsigned(28 downto 0);
    begin
      -- order by the exponent only: with equal exponents the far path is symmetric, and the close path
      -- computes the two differences
      if unsigned(yi(30 downto 23)) > unsigned(xi(30 downto 23)) then
        x := yi; y := xi;
      else
        x := xi; y := yi;
      end if;
      d := to_integer(unsigned(x(30 downto 23)) - unsigned(y(30 downto 23)));
      sx := x(31); sy := y(31); ex := unsigned(x(30 downto 23));
      bz := '0'; yz := '0';
      if x(30 downto 23) = x"00" then bz := '1'; end if;
      if y(30 downto 23) = x"00" then yz := '1'; end if;
      mx := '1' & unsigned(x(22 downto 0));
      my24 := '1' & unsigned(y(22 downto 0));
      my := my24 & "000";
      st := '0';
      if yz = '1' then
        my := (others => '0');
      elsif d >= 27 then
        my := (0 => '1', others => '0');
      else
        -- the bits that the shift removes: a mask from a compare with d, no carry chain
        for q in 0 to 26 loop
          if q < d then sh(q) := '1'; else sh(q) := '0'; end if;
        end loop;
        if (my and sh) /= 0 then st := '1'; end if;
        my := shift_right(my, d);
        my(0) := my(0) or st;
      end if;
      if sx /= sy and yz = '0' and bz = '0' and d <= 1 then cl := '1'; else cl := '0'; end if;
      -- close path: d = 0 gives |mx - my| (the sign of the larger magnitude), d = 1 gives mx - my / 2
      sr := sx;
      sa := ('0' & mx) - ('0' & my24);
      sb := ('0' & my24) - ('0' & mx);
      if d = 0 then
        if sa(24) = '1' then sc := sb(23 downto 0) & "000"; sr := sy; else sc := sa(23 downto 0) & "000"; end if;
      else
        sc := (mx & "000") - ("01" & unsigned(y(22 downto 0)) & "00");
      end if;
      c8 := resize(resize(mx, 25) + 1, 26) & "000";
      c8 := c8 - resize("01" & unsigned(y(22 downto 0)) & "00", 29);
      -- far path: the sum and the three sums with the round increment
      a29 := resize(mx, 26) & "000";
      a16 := resize(resize(mx, 25) + 2, 26) & "000";
      a8 := resize(resize(mx, 25) + 1, 26) & "000";
      a4 := resize(mx, 26) & "100";
      b29 := resize(my, 29);
      if sx /= sy then
        s28 := resize(a29 - b29, 28); r16 := a16 - b29; r8 := a8 - b29; r4 := a4 - b29;
      else
        s28 := resize(a29 + b29, 28); r16 := a16 + b29; r8 := a8 + b29; r4 := a4 + b29;
      end if;
      lz := lzc27(sc);
      r := sr & (30 downto 0 => '0');
      if bz = '1' then
        r(31) := sx and sy;
      elsif cl = '1' then
        if sc = 0 then
          r(31) := '0';
        else
          e := to_integer(ex) - lz;
          if lz = 0 then
            -- g = sc(2), the sticky bits are 0
            if sc(2) = '1' and sc(3) = '1' then m25 := c8(27 downto 3); else m25 := '0' & sc(26 downto 3); end if;
          else
            -- a shift of 1 or more gives g = 0: no round
            t := shift_left(sc, lz);
            m25 := '0' & t(26 downto 3);
          end if;
          if m25(24) = '1' then e := e + 1; m25 := (others => '0'); end if;
          if e >= 1 then r(30 downto 0) := std_logic_vector(to_unsigned(e, 8)) & std_logic_vector(m25(22 downto 0)); end if;
        end if;
      else
        if s28(27) = '1' then
          m := s28(27 downto 4); g := s28(3);
          if s28(2 downto 0) /= 0 then st := '1'; else st := '0'; end if;
          e := to_integer(ex) + 1;
          rnd := g and (st or m(0));
          if rnd = '1' then m25 := r16(28 downto 4); else m25 := '0' & m; end if;
        elsif s28(26) = '1' then
          m := s28(26 downto 3); g := s28(2); st := s28(1) or s28(0);
          e := to_integer(ex);
          rnd := g and (st or m(0));
          if rnd = '1' then m25 := r8(27 downto 3); else m25 := '0' & m; end if;
        else
          m := s28(25 downto 2); g := s28(1); st := s28(0);
          e := to_integer(ex) - 1;
          rnd := g and (st or m(0));
          if rnd = '1' then m25 := r4(26 downto 2); else m25 := '0' & m; end if;
        end if;
        if m25(24) = '1' then e := e + 1; m25 := (others => '0'); end if;
        if e >= 255 then r(30 downto 0) := FMAX;
        elsif e >= 1 then r(30 downto 0) := std_logic_vector(to_unsigned(e, 8)) & std_logic_vector(m25(22 downto 0)); end if;
      end if;
      return r;
    end function;
  begin
    p_lean : process (clk)
      variable a, b, x, y, r, pm : std_logic_vector(31 downto 0);
      variable ma, mb : unsigned(23 downto 0);
      variable m : unsigned(23 downto 0);
      variable m25 : unsigned(24 downto 0);
      variable g, st, sub : std_logic;
      variable e : integer range -1024 to 1023;
      variable d : natural range 0 to 255;
      variable my, t : unsigned(26 downto 0);
      variable sh : unsigned(26 downto 0);
      variable k : ctl_t;
      variable n1 : a1_t;
      variable s28 : unsigned(27 downto 0);
      variable mf : std_logic_vector(15 downto 0);
      variable yz, z : std_logic;
    begin
      if rising_edge(clk) then
        mf := (others => '0');
        for i in 0 to 3 loop
          -- M1: product of the two values of stage 1
          a := c(1).a(32 * i + 31 downto 32 * i); b := c(1).b(32 * i + 31 downto 32 * i);
          m1(i).sign <= a(31) xor b(31);
          if a(30 downto 23) = x"00" or b(30 downto 23) = x"00" then m1(i).zero <= '1'; else m1(i).zero <= '0'; end if;
          m1(i).e <= resize(unsigned(a(30 downto 23)), 9) + resize(unsigned(b(30 downto 23)), 9);
          ma := '1' & unsigned(a(22 downto 0)); mb := '1' & unsigned(b(22 downto 0));
          m1(i).prod <= ma * mb;
          -- M2: normalise, round to nearest even, fix
          if m1(i).prod(47) = '1' then
            m := m1(i).prod(47 downto 24); g := m1(i).prod(23);
            if m1(i).prod(22 downto 0) /= 0 then st := '1'; else st := '0'; end if;
            e := to_integer(m1(i).e) - 126;
          else
            m := m1(i).prod(46 downto 23); g := m1(i).prod(22);
            if m1(i).prod(21 downto 0) /= 0 then st := '1'; else st := '0'; end if;
            e := to_integer(m1(i).e) - 127;
          end if;
          r := m1(i).sign & (30 downto 0 => '0');
          if m1(i).zero = '1' then
            null;
          elsif e <= 0 then
            -- below the smallest normal float: only the value that rounds to it is not a zero
            if e = 0 and m = x"FFFFFF" then r(23) := '1'; end if;
          else
            m25 := '0' & m;
            if g = '1' and (st = '1' or m(0) = '1') then m25 := m25 + 1; end if;
            if m25(24) = '1' then e := e + 1; m25 := (others => '0'); end if;
            if e >= 255 then r(30 downto 0) := FMAX;
            else r(30 downto 0) := std_logic_vector(to_unsigned(e, 8)) & std_logic_vector(m25(22 downto 0)); end if;
          end if;
          lp(32 * i + 31 downto 32 * i) <= r;
          -- A1: operands of the adder (control of stage 3). LAT4: A1 is in the clock of M2 (control of stage 2) and
          -- takes the product of this clock
          if LAT4 then k := c(2); pm := r; else k := c(3); pm := lp(32 * i + 31 downto 32 * i); end if;
          n1.ma := '0'; n1.sb := '0';
          n1.x := k.a(32 * i + 31 downto 32 * i); n1.y := k.b(32 * i + 31 downto 32 * i);
          if k.op = VU_MADD or k.op = VU_MSUB then
            n1.ma := '1'; n1.y := pm;
            -- ACC as the register file has it in the next clock: i_acc_rf and the word in the write-back of this
            -- clock (p_sel, r_res). Thus A2 has no select in front of the adder. The word in the write-back of the
            -- next clock is the second adder of A2. A host write of ACC does not occur while a program runs.
            if p_sel(i) = '1' then n1.x := r_res(32 * i + 31 downto 32 * i); else n1.x := i_acc_rf(32 * i + 31 downto 32 * i); end if;
          end if;
          if k.op = VU_SUB or k.op = VU_MSUB then n1.y(31) := not n1.y(31); end if;
          n1.byp := pm;
          a1(i) <= n1;
          -- A2: the sum in one clock. ACC: a1.x, or r_res when the word in the write-back writes ACC (p_sel). Then the last stage of the other data paths: MAX, MINI and ABS, merge with dest,
          -- MAC flags (register distance 5)
          k := c(LAT - 1);
          -- two adders: the last result (r_res, already fixed) and a1.x, the select after the adders.
          -- ACC needs no fix: only results of this unit write ACC, and they are fixed values
          x := a1(i).x;
          -- the Z flag of each source before the select (a shorter path to r_mac)
          r := ladd(x, a1(i).y);
          if r(30 downto 23) = x"00" then z := '1'; else z := '0'; end if;
          if a1(i).ma = '1' and p_sel(i) = '1' then
            r := ladd(r_res(32 * i + 31 downto 32 * i), a1(i).y);
            if r(30 downto 23) = x"00" then z := '1'; else z := '0'; end if;
          end if;
          if k.op = VU_MUL then
            r := a1(i).byp;
            if r(30 downto 23) = x"00" then z := '1'; else z := '0'; end if;
          end if;
          if k.op = VU_MAX or k.op = VU_MINI or k.op = VU_ABS then
            r := k.mm(32 * i + 31 downto 32 * i);
            if r(30 downto 23) = x"00" then z := '1'; else z := '0'; end if;
          end if;
          if k.dest(3 - i) = '1' then
            r_res(32 * i + 31 downto 32 * i) <= r;
            mf(3 - i) := z;
            mf(7 - i) := r(31);
            -- O: only MAX, MINI and ABS can give the magnitude 0x7FFFFFFF (the adder gives at most 0x7F7FFFFF)
            if (k.op = VU_MAX or k.op = VU_MINI or k.op = VU_ABS) and k.mm(32 * i + 30 downto 32 * i) = (30 downto 0 => '1') then
              mf(15 - i) := '1';
            end if;
          else
            r_res(32 * i + 31 downto 32 * i) <= k.old(32 * i + 31 downto 32 * i);
          end if;
        end loop;
        r_mac <= mf;
        r_v <= c(LAT - 1).v;
        for i in 0 to 3 loop
          p_sel(i) <= c(LAT - 1).v and c(LAT - 1).tacc and c(LAT - 1).dest(3 - i);
        end loop;
      end if;
    end process p_lean;
  end generate g_lean;

  -- EXACT: product (stage 2), sum (stage 3)
  g_exact : if EXACT generate
    p_x : process (clk)
      variable k : ctl_t;
      variable p, a, r : std_logic_vector(31 downto 0);
    begin
      if rising_edge(clk) then
        k := c(1);
        for i in 0 to 3 loop
          xp(32 * i + 31 downto 32 * i) <= fpx_mul(k.a(32 * i + 31 downto 32 * i), k.b(32 * i + 31 downto 32 * i));
        end loop;
        k := c(2);
        for i in 0 to 3 loop
          p := xp(32 * i + 31 downto 32 * i);
          a := k.a(32 * i + 31 downto 32 * i);
          case k.op is
            when VU_ADD  => r := fpx_add(a, k.b(32 * i + 31 downto 32 * i));
            when VU_SUB  => r := fpx_add(a, k.b(32 * i + 31 downto 32 * i) xor x"80000000");
            when VU_MADD => r := fpx_add(k.acc(32 * i + 31 downto 32 * i), p);
            when VU_MSUB => r := fpx_add(k.acc(32 * i + 31 downto 32 * i), p xor x"80000000");
            when others  => r := p;
          end case;
          res(32 * i + 31 downto 32 * i) <= r;
        end loop;
      end if;
    end process p_x;
  end generate g_exact;

  -- last stage: fix, MAX and MINI, merge with dest, MAC flags (LEAN: in the stage A2 of g_lean)
  g_out : if EXACT or not LEAN generate
  p_out : process (clk)
    variable k : ctl_t;
    variable x : std_logic_vector(31 downto 0);
    variable m : std_logic_vector(15 downto 0);
  begin
    if rising_edge(clk) then
      k := c(LAT - 1);
      r_v <= k.v;
      m := (others => '0');
      for i in 0 to 3 loop
        if k.op = VU_MAX or k.op = VU_MINI or k.op = VU_ABS then
          x := k.mm(32 * i + 31 downto 32 * i);
        else
          x := res(32 * i + 31 downto 32 * i);
          if not EXACT then x := fix(x); end if;
        end if;
        if k.dest(3 - i) = '1' then
          r_res(32 * i + 31 downto 32 * i) <= x;
          if x(30 downto 23) = x"00" then m(3 - i) := '1'; end if;
          m(7 - i) := x(31);
          if x(30 downto 0) = (30 downto 0 => '1') then m(15 - i) := '1'; end if;
        else
          r_res(32 * i + 31 downto 32 * i) <= k.old(32 * i + 31 downto 32 * i);
        end if;
      end loop;
      r_mac <= m;
    end if;
  end process p_out;
  end generate g_out;

  -- EMAC: the flags of an ADD or SUB from the operands of the stage before the last stage (see the description)
  g_emac : if EMAC and LEAN and not EXACT generate
    p_emac : process (clk)
      variable k : ctl_t;
      variable a, b : std_logic_vector(31 downto 0);
      variable mf : std_logic_vector(15 downto 0);
      variable ok : std_logic;
      -- pragma translate_off
      variable d_ok : std_logic := '0';
      variable d_mac : std_logic_vector(15 downto 0) := (others => '0');
      -- pragma translate_on
    begin
      if rising_edge(clk) then
        -- pragma translate_off
        -- the word of the early flags of the last clock is now in o_mac
        if d_ok = '1' then
          assert r_mac = d_mac report "vu_fmac EMAC: early MAC " & to_hstring(d_mac) & " differs from the MAC " & to_hstring(r_mac)
            severity failure;
        end if;
        d_ok := r_emac_ok; d_mac := r_emac;
        -- pragma translate_on
        k := c(LAT - 2);
        mf := (others => '0');
        ok := '0';
        if k.v = '1' and (k.op = VU_ADD or k.op = VU_SUB) then
          ok := '1';
          for i in 0 to 3 loop
            a := k.a(32 * i + 31 downto 32 * i); b := k.b(32 * i + 31 downto 32 * i);
            if k.op = VU_SUB then b(31) := not b(31); end if;
            if k.dest(3 - i) = '1' then
              if a(30 downto 23) = x"00" and b(30 downto 23) = x"00" then
                mf(3 - i) := '1'; mf(7 - i) := a(31) and b(31);
              elsif unsigned(a(30 downto 23)) < 27 and unsigned(b(30 downto 23)) < 27 then
                ok := '0';
              elsif a(30 downto 0) = b(30 downto 0) then
                if a(31) /= b(31) then mf(3 - i) := '1'; else mf(7 - i) := a(31); end if;
              elsif unsigned(a(30 downto 0)) > unsigned(b(30 downto 0)) then
                mf(7 - i) := a(31);
              else
                mf(7 - i) := b(31);
              end if;
            end if;
          end loop;
        end if;
        r_emac <= mf; r_emac_ok <= ok;
      end if;
    end process p_emac;
  end generate g_emac;

  o_valid <= r_v;
  o_res <= r_res;
  o_mac <= r_mac;
  o_emac <= r_emac;
  o_emac_ok <= r_emac_ok;
end architecture rtl;
