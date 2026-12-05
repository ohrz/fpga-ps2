-------------------------------------------------------------------------------
-- Title      : VU1 elementary function unit (EFU) for vu_lower (PLAN_PERFORMANCE)
-- File       : vu_efu.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Computes the P value of an EFU word with the rules of vu_ops.hpp efu_value (ps2-native-recomp).
-- Words (lower index):
--   0x70 ESADD   x*x + y*y + z*z (fp::mul, fp::add in this order)
--   0x71 ERSADD  reciprocal of ESADD
--   0x72 ELENG   root of ESADD
--   0x73 ERLENG  reciprocal of the root of ESADD
--   0x76 ESUM    ((x + y) + z) + w
--   0x78 ESQRT   root of the lane fsf
--   0x79 ERSQRT  reciprocal of the root of the lane fsf
--   0x7A ERCPR   reciprocal of the lane fsf
--   0x7E EEXP    efu_exponential of the lane fsf
-- The other EFU words (EATAN, EATANxy, EATANxz, ESIN) are not in this unit. The caller does not
-- start them.
-- Rules:
--   Reciprocal (efu_reciprocal): flush of a denormal. Zero gives sign | 7FFFFFFF. Else the exact
--     quotient 2^48 / m (m = 24-bit mantissa) rounded to nearest (ties to even) at 24 bits.
--     The runtime rounds the double quotient a second time. Both roundings give the same value:
--     the quotient of 1 by a 24-bit mantissa is not near a midpoint of 25 bits (2^-53 relative),
--     except for m = 2^23, where the quotient is exact.
--   Root (efu_root): flush, the sign is removed, zero gives 0. The integer root of m * 2^27
--     (odd biased exponent) or m * 2^28 (even biased exponent) gives 26 bits. An odd biased
--     exponent rounds to nearest (efu_nearest), an even one cuts off (fp::from_double).
--     The root of a 24-bit mantissa is also not near a midpoint or a step of the double.
--   fp::pack: an exponent above 255 gives sign | 7FFFFFFF, an exponent of 0 or less gives the sign.
-- Sequencer: a small program of steps (MUL, ADD) on 8 registers and 7 constants. Each step takes
-- 3 clocks: the operand registers, then the first half and the second half of fpx_mul or fpx_add of
-- vu_fmac_pkg (the same results: add_a, add_b, mul_a, mul_b below, D6 of PLAN_PERFORMANCE). After the
-- program, the unit can do a root and then a reciprocal of t5. Root and reciprocal take 26 clocks each,
-- plus 2 clocks.
-- ITER (K251): the root and the reciprocal do ITER digit steps in each clock (ITER = 3: 9 clocks each). With
-- ITER > 1 a step of the program takes 2 clocks. ERLENG then takes 35 clocks (ITER = 1: 74 clocks). The results
-- do not change: the steps are the same steps in the same order.
-- Interface: i_start = '1' with o_busy = '0' starts the word (i_v: register fs, i_fsf: lane).
-- o_done = '1' for one clock with the result on o_p. o_busy = '1' from i_start to o_done and in the
-- clock of o_done: the user writes P at the end of that clock, thus a reader waits for it.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vu_fmac_pkg.all;

entity vu_efu is
  generic (
    -- K251: the number of digit steps of the root and of the reciprocal in each clock (1: 26 clocks each).
    -- With ITER > 1, a step of the program takes 2 clocks: the operands of the next step load in the clock that
    -- writes the result (with a bypass for this result), and the end of the program needs no clock.
    ITER : positive := 1
  );
  port (
    clk, rst : in  std_logic;
    i_start  : in  std_logic;
    i_op     : in  std_logic_vector(6 downto 0);     -- lower index 0x70 .. 0x7E
    i_v      : in  std_logic_vector(127 downto 0);   -- register fs (lane i = bits 32 i + 31 .. 32 i)
    i_fsf    : in  std_logic_vector(1 downto 0);
    o_busy   : out std_logic;
    o_done   : out std_logic;
    o_p      : out std_logic_vector(31 downto 0)
  );
end entity vu_efu;

architecture rtl of vu_efu is

  type kind_t is (K_MUL, K_ADD, K_END);
  type step_t is record
    k    : kind_t;
    a, b : natural range 0 to 15;    -- 0 .. 7 registers, 8 .. 15 constants
    d    : natural range 0 to 7;
  end record;
  type rom_t is array (0 to 31) of step_t;
  constant SE : step_t := (K_END, 0, 0, 0);
  function mul (a, b, d : natural) return step_t is begin return (K_MUL, a, b, d); end function;
  function add (a, b, d : natural) return step_t is begin return (K_ADD, a, b, d); end function;

  -- program start addresses
  constant P_SQ  : natural := 0;     -- t5 = x*x + y*y + z*z
  constant P_SUM : natural := 6;     -- t5 = ((x + y) + z) + w
  constant P_NOP : natural := 10;    -- t5 = lane fsf (loaded at the start)
  constant P_EXP : natural := 11;    -- t5 = (1 + sum of the terms)^4
  constant ROM : rom_t := (
    -- ESADD
    0 => mul(0, 0, 5), 1 => mul(1, 1, 6), 2 => add(5, 6, 5), 3 => mul(2, 2, 6), 4 => add(5, 6, 5), 5 => SE,
    -- ESUM
    6 => add(0, 1, 5), 7 => add(5, 2, 5), 8 => add(5, 3, 5), 9 => SE,
    10 => SE,
    -- EEXP (x in t4): the terms E1 x .. E6 x^6, the powers one multiplication after the other
    11 => mul(4, 9, 0),  12 => mul(4, 4, 5),  13 => mul(5, 10, 1), 14 => mul(5, 4, 5),
    15 => mul(5, 11, 2), 16 => mul(5, 4, 5),  17 => mul(5, 12, 3), 18 => mul(5, 4, 5),
    19 => mul(5, 13, 6), 20 => mul(5, 4, 5),  21 => mul(5, 14, 7),
    -- (E1 x + E3 x^3) + (E2 x^2 + E4 x^4), 1 +, + E5 x^5, + E6 x^6, squared twice
    22 => add(0, 2, 0),  23 => add(1, 3, 1),  24 => add(0, 1, 0),  25 => add(8, 0, 0),
    26 => add(0, 6, 0),  27 => add(0, 7, 5),  28 => mul(5, 5, 5),  29 => mul(5, 5, 5), 30 => SE,
    others => SE);
  type const_t is array (8 to 15) of std_logic_vector(31 downto 0);
  constant CST : const_t := (x"3F800000", x"3E7FFFA8", x"3D0007F4", x"3B29D3FF", x"3933E553", x"36B63510",
                             x"353961AC", x"00000000");

  type regs_t is array (0 to 7) of std_logic_vector(31 downto 0);
  signal t : regs_t := (others => (others => '0'));

  type st_t is (S_IDLE, S_RD, S_EX, S_EX2, S_POST, S_ROOT, S_RFIN, S_RCP, S_CFIN, S_DONE);
  signal st        : st_t := S_IDLE;
  signal pc        : natural range 0 to 31 := 0;
  signal opa, opb  : std_logic_vector(31 downto 0) := (others => '0');
  signal do_root, do_rcp : std_logic := '0';
  -- root and reciprocal
  signal n         : natural range 0 to 31 := 0;
  signal rad       : unsigned(51 downto 0) := (others => '0');
  signal rrem      : unsigned(29 downto 0) := (others => '0');
  signal root      : unsigned(25 downto 0) := (others => '0');
  signal crem      : unsigned(25 downto 0) := (others => '0');
  signal den       : unsigned(23 downto 0) := (others => '0');
  signal quo       : unsigned(25 downto 0) := (others => '0');
  signal ex        : natural range 0 to 255 := 0;
  signal sgn       : std_logic := '0';
  signal p_q       : std_logic_vector(31 downto 0) := (others => '0');
  signal done_q    : std_logic := '0';

  function lane (v : std_logic_vector(127 downto 0); k : natural) return std_logic_vector is
  begin
    return v(32 * k + 31 downto 32 * k);
  end function;
  function pack (s : std_logic; e : integer; m : unsigned(22 downto 0)) return std_logic_vector is
  begin
    if e > 255 then return s & "1111111111111111111111111111111"; end if;
    if e <= 0 then return s & "0000000000000000000000000000000"; end if;
    return s & std_logic_vector(to_unsigned(e, 8)) & std_logic_vector(m);
  end function;
  function flush (x : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    if x(30 downto 23) = x"00" then return x(31) & (30 downto 0 => '0'); end if;
    return x;
  end function;

  -- fpx_add and fpx_mul of vu_fmac_pkg in two halves. The first half gives a direct result (zero operands,
  -- exact cancellation) or the sign, the exponent and the sum (or the product) before the normalisation.
  type half_t is record
    direct : boolean;
    r      : std_logic_vector(31 downto 0);
    sub    : boolean;                      -- add: the signs differ
    mul    : boolean;
    s      : std_logic;
    e      : integer range -512 to 511;
    ma     : unsigned(25 downto 0);
    m      : unsigned(47 downto 0);
  end record;
  constant H0 : half_t := (false, (others => '0'), false, false, '0', 0, (others => '0'), (others => '0'));

  function add_a (a, b : std_logic_vector(31 downto 0)) return half_t is
    variable h : half_t := H0;
    variable x, y : std_logic_vector(31 downto 0);
    variable d : integer;
    variable ma, mb : unsigned(25 downto 0);
  begin
    x := flush(a); y := flush(b);
    if y(30 downto 0) = (30 downto 0 => '0') then
      h.direct := true;
      if x(30 downto 0) /= (30 downto 0 => '0') then h.r := x; else h.r := x and y; end if;
      return h;
    end if;
    if x(30 downto 0) = (30 downto 0 => '0') then h.direct := true; h.r := y; return h; end if;
    if unsigned(y(30 downto 0)) > unsigned(x(30 downto 0)) then
      x := flush(b); y := flush(a);
    end if;
    h.e := to_integer(unsigned(x(30 downto 23)));
    d := h.e - to_integer(unsigned(y(30 downto 23)));
    ma := "01" & unsigned(x(22 downto 0)) & '0';
    if d > 25 then mb := (others => '0');
    else mb := shift_right("01" & unsigned(y(22 downto 0)) & '0', d); end if;
    h.s := x(31);
    if x(31) /= y(31) then
      h.sub := true; ma := ma - mb;
      if ma = 0 then h.direct := true; h.r := (others => '0'); end if;
    else
      ma := ma + mb;
    end if;
    h.ma := ma;
    return h;
  end function;

  function mul_a (a, b : std_logic_vector(31 downto 0)) return half_t is
    variable h : half_t := H0;
  begin
    h.mul := true; h.s := a(31) xor b(31);
    if a(30 downto 23) = x"00" or b(30 downto 23) = x"00" then
      h.direct := true; h.r := h.s & (30 downto 0 => '0'); return h;
    end if;
    h.m := ('1' & unsigned(a(22 downto 0))) * ('1' & unsigned(b(22 downto 0)));
    h.e := to_integer(unsigned(a(30 downto 23))) + to_integer(unsigned(b(30 downto 23))) - 127;
    return h;
  end function;

  function half_b (h : half_t) return std_logic_vector is
    variable ma : unsigned(25 downto 0);
    variable e, sh : integer;
  begin
    if h.direct then return h.r; end if;
    if h.mul then
      if h.m(47) = '1' then return pack(h.s, h.e + 1, h.m(46 downto 24)); end if;
      return pack(h.s, h.e, h.m(45 downto 23));
    end if;
    ma := h.ma; e := h.e;
    if h.sub then
      sh := 0;
      for k in 24 downto 0 loop     -- leading zeros below bit 24
        if ma(k) = '1' then sh := 24 - k; exit; end if;
      end loop;
      ma := shift_left(ma, sh);
      e := e - sh;
    elsif ma(25) = '1' then
      ma := shift_right(ma, 1);
      e := e + 1;
    end if;
    return pack(h.s, e, ma(23 downto 1));
  end function;

  signal hr : half_t := H0;

begin

  p_seq : process (clk)
    variable s, sn : step_t;
    variable x   : std_logic_vector(31 downto 0);
    variable sr  : unsigned(29 downto 0);
    variable tr  : unsigned(29 downto 0);
    variable cr  : unsigned(25 downto 0);
    variable sig : unsigned(24 downto 0);
    variable rb, sb : boolean;
    variable e   : integer;
    variable idx : natural range 0 to 127;
    variable v_rem : unsigned(29 downto 0);
    variable v_root, v_crem, v_quo : unsigned(25 downto 0);
    variable v_rad : unsigned(51 downto 0);
    variable v_n : natural range 0 to 31;
  begin
    if rising_edge(clk) then
      done_q <= '0';
      case st is
        when S_IDLE =>
          if i_start = '1' then
            for k in 0 to 3 loop t(k) <= lane(i_v, k); end loop;
            t(4) <= lane(i_v, to_integer(unsigned(i_fsf)));
            t(5) <= lane(i_v, to_integer(unsigned(i_fsf)));
            idx := to_integer(unsigned(i_op));
            do_root <= '0'; do_rcp <= '0';
            case idx is
              when 16#70# => pc <= P_SQ;
              when 16#71# => pc <= P_SQ; do_rcp <= '1';
              when 16#72# => pc <= P_SQ; do_root <= '1';
              when 16#73# => pc <= P_SQ; do_root <= '1'; do_rcp <= '1';
              when 16#76# => pc <= P_SUM;
              when 16#78# => pc <= P_NOP; do_root <= '1';
              when 16#79# => pc <= P_NOP; do_root <= '1'; do_rcp <= '1';
              when 16#7A# => pc <= P_NOP; do_rcp <= '1';
              when 16#7E# => pc <= P_EXP; do_rcp <= '1';
              when others => pc <= P_NOP;
            end case;
            st <= S_RD;
          end if;
        when S_RD =>
          s := ROM(pc);
          if s.k = K_END then
            st <= S_POST;
          else
            if s.a < 8 then opa <= t(s.a); else opa <= CST(s.a); end if;
            if s.b < 8 then opb <= t(s.b); else opb <= CST(s.b); end if;
            st <= S_EX;
          end if;
        when S_EX =>
          s := ROM(pc);
          if s.k = K_MUL then hr <= mul_a(opa, opb); else hr <= add_a(opa, opb); end if;
          st <= S_EX2;
        when S_EX2 =>
          s := ROM(pc);
          x := half_b(hr);
          t(s.d) <= x;
          pc <= pc + 1;
          st <= S_RD;
          if ITER > 1 then
            sn := ROM(pc + 1);
            if sn.k = K_END then
              st <= S_POST;
            else
              if sn.a = s.d then opa <= x; elsif sn.a < 8 then opa <= t(sn.a); else opa <= CST(sn.a); end if;
              if sn.b = s.d then opb <= x; elsif sn.b < 8 then opb <= t(sn.b); else opb <= CST(sn.b); end if;
              st <= S_EX;
            end if;
          end if;
        when S_POST =>
          x := t(5);
          ex <= to_integer(unsigned(x(30 downto 23)));
          sgn <= x(31);
          if do_root = '1' then
            do_root <= '0';
            if x(30 downto 23) = x"00" then
              t(5) <= (others => '0');            -- root of zero (or of a denormal): 0, the next step reads it
            else
              if x(23) = '1' then rad <= '0' & '1' & unsigned(x(22 downto 0)) & to_unsigned(0, 27);
              else rad <= '1' & unsigned(x(22 downto 0)) & to_unsigned(0, 28); end if;
              rrem <= (others => '0'); root <= (others => '0'); n <= 26;
              st <= S_ROOT;
            end if;
          elsif do_rcp = '1' then
            do_rcp <= '0';
            if x(30 downto 23) = x"00" then
              t(5) <= x(31) & "1111111111111111111111111111111";
            else
              den <= '1' & unsigned(x(22 downto 0));
              crem <= to_unsigned(2 ** 22, 26); quo <= (others => '0'); n <= 26;
              st <= S_RCP;
            end if;
          else
            p_q <= t(5); done_q <= '1';
            st <= S_IDLE;
          end if;
        when S_ROOT =>
          -- digit by digit: rem = rem * 4 + next 2 bits, try root * 4 + 1
          v_rem := rrem; v_root := root; v_rad := rad; v_n := n;
          for i in 1 to ITER loop
            if v_n /= 0 then
              sr := v_rem(27 downto 0) & v_rad(51 downto 50);
              tr := "00" & v_root & "01";
              v_rad := v_rad sll 2;
              if sr >= tr then v_rem := sr - tr; v_root := v_root(24 downto 0) & '1';
              else v_rem := sr; v_root := v_root(24 downto 0) & '0'; end if;
              v_n := v_n - 1;
            end if;
          end loop;
          rrem <= v_rem; root <= v_root; rad <= v_rad; n <= v_n;
          if v_n = 0 then st <= S_RFIN; end if;
        when S_RFIN =>
          sig := '0' & root(25 downto 2);
          if ex mod 2 = 1 then
            e := 152 + (ex - 177) / 2;
            rb := root(1) = '1'; sb := root(0) = '1' or rrem /= 0;
            if rb and (sb or sig(0) = '1') then sig := sig + 1; end if;
            if sig(24) = '1' then sig := '0' & sig(24 downto 1); e := e + 1; end if;
          else
            e := 138 + (ex - 150) / 2;
          end if;
          t(5) <= pack('0', e, sig(22 downto 0));
          st <= S_POST;
        when S_RCP =>
          v_crem := crem; v_quo := quo; v_n := n;
          for i in 1 to ITER loop
            if v_n /= 0 then
              cr := v_crem(24 downto 0) & '0';
              if cr >= ('0' & '0' & den) then v_crem := cr - ("00" & den); v_quo := v_quo(24 downto 0) & '1';
              else v_crem := cr; v_quo := v_quo(24 downto 0) & '0'; end if;
              v_n := v_n - 1;
            end if;
          end loop;
          crem <= v_crem; quo <= v_quo; n <= v_n;
          if v_n = 0 then st <= S_CFIN; end if;
        when S_CFIN =>
          if quo(25) = '1' then
            sig := '0' & x"800000"; e := 254 - ex;
          else
            sig := '0' & quo(24 downto 1); e := 253 - ex;
            rb := quo(0) = '1'; sb := crem /= 0;
            if rb and (sb or sig(0) = '1') then sig := sig + 1; end if;
            if sig(24) = '1' then sig := '0' & sig(24 downto 1); e := e + 1; end if;
          end if;
          t(5) <= pack(sgn, e, sig(22 downto 0));
          st <= S_POST;
        when S_DONE =>
          st <= S_IDLE;
      end case;
      if rst = '1' then st <= S_IDLE; done_q <= '0'; end if;
    end if;
  end process p_seq;

  o_busy <= '0' when st = S_IDLE and done_q = '0' else '1';   -- also in the clock of o_done (P is written then)
  o_done <= done_q;
  o_p    <= p_q;

end architecture rtl;
