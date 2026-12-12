-------------------------------------------------------------------------------
-- Title      : VU1 lower unit: integer registers, data memory, branches, divide (PLAN_PERFORMANCE)
-- File       : vu_lower.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Executes the lower instruction words of VU1 in order, one word for each pair that vu1_core
-- issues. The rules are the rules of lower() in runtime/src/vu_micro.cpp (ps2-native-recomp).
-- Fields: dest = w(24:21), it/ft = w(20:16), is/fs = w(15:11), id = w(9:6), fsf = w(22:21),
-- ftf = w(24:23), imm11 = w(10:0) (signed), imm15 = w(24:21) & w(10:0), imm5 = w(10:6) (signed).
-- Words of this unit:
--   integer  IADD, ISUB, IADDI, IAND, IOR, IADDIU, ISUBIU (VI0 stays 0, results have 16 bits)
--   memory   LQ, SQ, LQI, SQI, LQD, SQD, ILW, ISW, ILWR, ISWR (data memory 1024 x 128 bits, the
--            address is the qword index mod 1024, lane i of a qword is word i)
--   move     MOVE, MR32, MFIR, MTIR, MFP
--   divide   DIV, SQRT, RSQRT, WAITQ (see the divide unit below)
--   random   RNEXT, RGET, RINIT, RXOR
--   other    XTOP, XITOP (inputs i_top, i_itop), XGKICK (event o_kick)
--   branch   B, BAL, JR, JALR, IBEQ, IBNE, IBLTZ, IBGTZ, IBLEZ, IBGEZ. The unit gives o_br and
--            o_br_target in the clock of the issue. vu1_core changes the address after the delay slot.
--            Branch VI delay (vu_ops.hpp branch_delay_exempt): a conditional branch reads a VI
--            register with the value from before the last lower word, if that word wrote it
--            and is not exempt (ILW, the flag words, BAL, JALR are exempt).
--   flags    FCEQ, FCAND, FCOR, FCGET, FSEQ, FSAND, FSOR, FMEQ, FMAND, FMOR read i_clip, i_status and
--            i_mac (the delayed values of vu_flags). FCSET and FSSET have no effect here: vu_flags
--            executes them. vu1_core makes these words wait until vu_flags has no pending event.
--   EFU      ESADD, ERSADD, ELENG, ERLENG, ESUM, ESQRT, ERSQRT, ERCPR, EEXP, WAITP (vu_efu). The EFU
--            runs in the background and writes P at its end (o_p_busy = 1 until then). MFP, WAITP and
--            the next EFU word wait (o_haz = 1) while the EFU runs. Thus MFP sees the same P as in
--            the interpreter, which writes P at the EFU word.
-- Not in this unit (o_unsup = 1 for one clock, no effect): EATAN, EATANxy, EATANxz, ESIN, all
-- other codes.
-- VF registers: vu_upper has them. The unit reads fs and ft through o_vf_s, o_vf_t (the
-- register numbers of the word at the input) and writes through o_vfw_*. A word waits
-- (o_haz = 1) if a VF register that it reads or writes has a pending write in vu_upper (i_pend).
-- Pair rule (as the interpreter): the lower word reads the registers before the upper result of
-- the same pair. vu_upper writes its result later, thus the upper result wins for the same lane.
-- Timing: most words take one clock. The data memory has a registered read: a memory read word writes its
-- register one clock after the issue (o_busy = 1). After LQ, LQI and LQD to VF1 .. VF31, the next pair issues in
-- that clock (D7 of PLAN_PERFORMANCE). o_ld_reg gives the target. vu_upper makes an upper word wait that reads or
-- writes it. A lower word waits if it reads or writes it, or if it writes a VF register (one write port). After
-- ILW, ILWR and a load to VF0, the next pair waits one clock (o_blk = 1). With LDFAST (K252) the pair after ILW
-- and ILWR waits only if a register field of its lower word is the VI register of the load. With LHAZ (K253) a
-- word waits only for a pending upper write of a VF lane that it reads or writes (i_pend_l). The divide unit runs in the
-- background (o_q_busy = 1 until Q is ready: DIV 9 clocks, SQRT 15, RSQRT 30). The issue only keeps the operands,
-- the first clock of the unit (D_INIT) prepares the steps (D6 of PLAN_PERFORMANCE). vu1_core makes an upper
-- word that reads Q wait while o_q_busy = 1, and the next divide word waits (o_haz = 1). Thus each
-- word sees the same Q as in the interpreter, which writes Q at the divide word. WAITQ has no effect.
-- The status bits 5 .. 4 change at the issue of the divide word.
-- Divide unit (rules of fpu.hpp div, sqrt, rsqrt: a double result with a cut mantissa). The unit
-- computes the same values with integers: the quotient and the root are cut, not rounded.
--   DIV:   b = 0 (after the flush of denormals): sign | 7FFFFFFF, status bit 5 = 1. a = 0: the sign.
--          Else floor(ma * 2^23 / mb) or floor(ma * 2^24 / mb), the exponent ea - eb + 127 (126).
--   SQRT:  floor(sqrt(m * 2^23)) or floor(sqrt(m * 2^24)) for an even or odd exponent.
--   RSQRT: floor(sqrt(floor(ma^2 * 2^26 / mb'))) (mb' = mb * 2 if the exponent of b is odd), then
--          a shift of 0 to 2 bits. floor(sqrt(floor(x))) = floor(sqrt(x)), thus the result is cut.
--   Exponent above 255: sign | 7FFFFFFF. Exponent 0 or less: the sign (fp::pack).
--   DIV and RSQRT clear status bit 4. They set bit 5 (D) for b = 0, else they clear it.
--   SQRT does not change the status.
-- Host port (only while vu1_core does not run): data memory, VI, Q, R, P, status bits 5 .. 4.
-- i_skip = 1 clears the branch VI delay (an I-bit pair, or the start of a program).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu_lower is
  generic (
    POISON : boolean := false;    -- V1: the poison bits of VI, Q, P, R and of the flags (see the port i_pz_clr and below)
    -- K244: the divide unit gives 6 quotient bits in each clock (3 steps of radix 4), and DIV writes Q in the
    -- clock of the last step. Q of DIV is ready 6 clocks after the issue (false: 9 clocks)
    QFAST  : boolean := false;
    EITER  : positive := 1;       -- K251: digit steps of the EFU root and reciprocal in each clock (vu_efu ITER)
    -- K252: after ILW and ILWR, the next pair waits only if its lower word can use the VI register of the load
    LDFAST : boolean := false;
    -- K253: a word waits only for a pending upper write of a lane that it reads or writes (i_pend_l)
    LHAZ   : boolean := false;
    -- M14-T2a (needs LHAZ): the hazard of LHAZ from a compare of each stage of vu_upper with fs and ft (i_stage).
    -- The decision is the same as with i_pend_l
    HZLOC  : boolean := false
  );
  port (
    clk, rst     : in  std_logic;
    -- word of the pair
    i_valid      : in  std_logic;                        -- vu1_core issues the pair (not with the I bit)
    i_skip       : in  std_logic;                        -- vu1_core issues a pair with the I bit, or starts a program
    i_lo         : in  std_logic_vector(31 downto 0);
    i_pc         : in  std_logic_vector(13 downto 0);    -- byte address of the pair
    o_haz        : out std_logic;                        -- the word of i_lo must wait
    o_busy       : out std_logic;                        -- a word of an earlier pair runs
    o_blk        : out std_logic;                        -- the next pair must wait (a VI load runs)
    o_ld_reg     : out std_logic_vector(4 downto 0);     -- target of a VF load that writes in this clock (0: none)
    o_q_busy     : out std_logic;                        -- the divide unit runs (Q is not ready)
    o_p_busy     : out std_logic;                        -- the EFU runs (P is not ready)
    o_unsup      : out std_logic;
    o_br         : out std_logic;                        -- branch of the word at the input (with i_valid)
    o_br_target  : out std_logic_vector(13 downto 0);
    -- VF registers (vu_upper)
    o_vf_s, o_vf_t : out std_logic_vector(4 downto 0);
    i_vf_s, i_vf_t : in  std_logic_vector(127 downto 0);
    i_pend       : in  std_logic_vector(32 downto 0);
    i_pend_l     : in  std_logic_vector(131 downto 0) := (others => '0');   -- LHAZ: bit 4 k + l, lane l of register k
    i_stage      : in  std_logic_vector(87 downto 0) := (others => '0');    -- HZLOC: the stages of vu_upper (o_stage)
    o_vfw_valid  : out std_logic;
    o_vfw_reg    : out std_logic_vector(4 downto 0);
    o_vfw_dest   : out std_logic_vector(3 downto 0);
    o_vfw_data   : out std_logic_vector(127 downto 0);
    -- other registers
    o_q          : out std_logic_vector(31 downto 0);
    o_stat_d     : out std_logic_vector(1 downto 0);     -- status bits 5 .. 4
    o_r          : out std_logic_vector(31 downto 0);
    i_top, i_itop : in std_logic_vector(9 downto 0);
    o_kick       : out std_logic;
    o_kick_addr  : out std_logic_vector(15 downto 0);
    -- host port
    i_h_dm_we    : in  std_logic := '0';
    i_h_dm_be    : in  std_logic_vector(3 downto 0) := "1111";   -- bit l = 1: the write changes lane l (word l)
    i_h_dm_addr  : in  std_logic_vector(9 downto 0) := (others => '0');
    i_h_dm_wd    : in  std_logic_vector(127 downto 0) := (others => '0');
    o_h_dm_rd    : out std_logic_vector(127 downto 0);   -- one clock after i_h_dm_addr
    o_mem        : out std_logic;                        -- the word uses port A of the data memory in this clock
    i_k_addr     : in  std_logic_vector(9 downto 0) := (others => '0');   -- read port of vu_xgkick
    o_k_data     : out std_logic_vector(127 downto 0);   -- one clock after i_k_addr
    o_m_addr     : out std_logic_vector(9 downto 0);     -- qword address of the memory word at i_lo (combinational)
    i_h_vi_we    : in  std_logic := '0';
    i_h_vi_idx   : in  std_logic_vector(3 downto 0) := (others => '0');
    i_h_vi_wd    : in  std_logic_vector(15 downto 0) := (others => '0');
    o_vi         : out std_logic_vector(255 downto 0);   -- VI k at bits 16 k + 15 .. 16 k
    i_h_q_we, i_h_r_we, i_h_p_we : in std_logic := '0';
    i_h_st_we    : in  std_logic := '0';                  -- status bits 5 .. 4 from i_h_wd(5 downto 4)
    -- flag values that the pair can see (vu_flags)
    i_mac        : in  std_logic_vector(15 downto 0) := (others => '0');
    i_status     : in  std_logic_vector(11 downto 0) := (others => '0');
    i_clip       : in  std_logic_vector(23 downto 0) := (others => '0');
    i_h_wd       : in  std_logic_vector(31 downto 0) := (others => '0');
    -- V1 (PLAN_PERFORMANCE 12): events of the word at i_lo (with i_valid) and of the units after it
    o_ev_ld      : out std_logic;                        -- a load (LQ, LQI, LQD, ILW, ILWR) reads the qword o_m_addr
    o_ev_st_we   : out std_logic_vector(15 downto 0);    -- a store writes these bytes of the qword o_ev_st_a
    o_ev_st_a    : out std_logic_vector(9 downto 0);
    o_ev_st_d    : out std_logic_vector(127 downto 0);
    o_rd_vi      : out std_logic_vector(15 downto 0);    -- the word reads these VI registers (can be more)
    o_rd_vf_s, o_rd_vf_t : out std_logic;                -- the word reads VF fs (o_vf_s) and VF ft (o_vf_t)
    o_rd_vf_sl, o_rd_vf_tl : out std_logic_vector(3 downto 0);   -- the lanes of these reads (bit l: lane l, l = 0 is x)
    o_ev_ld_l    : out std_logic_vector(3 downto 0);     -- the lanes of the load of the word at i_lo
    o_rd_p, o_rd_r : out std_logic;
    o_wr_vi      : out std_logic_vector(15 downto 0);    -- VI registers that change at the end of this clock
    o_wr_q, o_wr_p, o_wr_r : out std_logic;             -- Q, P and R change at the end of this clock
    o_p          : out std_logic_vector(31 downto 0);
    o_ld_word    : out std_logic;                        -- the word at i_lo is a load (not a function of i_valid)
    -- V1 poison (POISON = true, see vu_upper). i_inh_*: a read of this register gives a poison. i_pvf_s, i_pvf_t: the
    -- poison of the lanes of the registers o_vf_s and o_vf_t. i_pfl_*, i_pclip_*: the flag words of vu_upper.
    -- o_lpw_v = 1: the word at the issue writes the VF register w(20:16) with the dest w(24:21), o_lpw_p is the poison
    -- of its lanes. o_pq: Q has a poison. o_sink = 1: the word at the issue uses a poison in a way that the unit
    -- does not follow (an address, a store, a branch, a status read, a word that the unit does not know).
    -- o_pz = 1: VI, Q, P, R, the MAC flags of the last 8 words or the clip flags have a poison.
    i_pz_clr     : in  std_logic := '0';
    -- o_own of vu_flags for the flags at i_mac, i_status and i_clip. i_fold_en = 1: a read of a flag part that is
    -- not own gives o_sink (the flags of the program before are not in this core).
    i_fl_own     : in  std_logic_vector(5 downto 0) := (others => '1');
    i_fold_en    : in  std_logic := '0';
    i_inh_vi     : in  std_logic_vector(15 downto 0) := (others => '0');
    i_inh_q, i_inh_p, i_inh_r : in std_logic := '0';
    i_pvf_s, i_pvf_t : in std_logic_vector(3 downto 0) := "0000";
    i_pfl_v      : in  std_logic := '0';
    i_pfl        : in  std_logic_vector(3 downto 0) := "0000";
    i_pclip_v, i_pclip : in std_logic := '0';
    o_lpw_v      : out std_logic;
    o_lpw_p      : out std_logic_vector(3 downto 0);
    o_pq         : out std_logic;
    o_sink       : out std_logic;
    o_pz         : out std_logic
  );
end entity vu_lower;

architecture rtl of vu_lower is
  type vi_t is array (0 to 15) of unsigned(15 downto 0);
  signal vi : vi_t := (others => (others => '0'));
  type dm_t is array (0 to 1023) of std_logic_vector(127 downto 0);
  signal dm : dm_t := (others => (others => '0'));
  signal dm_q : std_logic_vector(127 downto 0) := (others => '0');
  signal dm_k : std_logic_vector(127 downto 0) := (others => '0');
  signal dm_ra : natural range 0 to 1023 := 0;
  -- data memory ports (block RAM: port A read and write, port B read for vu_xgkick)
  signal dm_a    : natural range 0 to 1023;
  signal dm_we   : std_logic_vector(15 downto 0);          -- one bit for each byte
  signal dm_wd   : std_logic_vector(127 downto 0);
  signal dm_kb   : natural range 0 to 1023;
  signal q_r, r_r, p_r : std_logic_vector(31 downto 0) := (others => '0');
  signal stat_d : std_logic_vector(1 downto 0) := "00";

  -- branch VI delay: the VI register that the last lower word wrote and its old value
  signal pv_live : std_logic := '0';
  signal pv_idx  : natural range 0 to 15 := 0;
  signal pv_old  : unsigned(15 downto 0) := (others => '0');

  -- second clock of a memory read word
  type mr_kind_t is (MR_NONE, MR_VF, MR_VI);
  signal mr_kind : mr_kind_t := MR_NONE;
  signal mr_reg  : natural range 0 to 31 := 0;
  signal mr_dest : std_logic_vector(3 downto 0) := "0000";

  -- divide unit
  type d_st_t is (D_IDLE, D_INIT, D_DIVI, D_ROOT, D_DONE);
  signal d_a, d_b : std_logic_vector(31 downto 0) := (others => '0');   -- operands of the divide word
  signal d_st    : d_st_t := D_IDLE;
  signal d_op    : natural range 0 to 2 := 0;          -- 0 DIV, 1 SQRT, 2 RSQRT
  signal d_num   : unsigned(79 downto 0) := (others => '0');   -- dividend (shifts out at the top)
  signal d_den   : unsigned(25 downto 0) := (others => '0');
  signal d_rem   : unsigned(26 downto 0) := (others => '0');
  signal d_quo   : unsigned(79 downto 0) := (others => '0');
  signal d_n     : natural range 0 to 80 := 0;         -- steps left
  signal s_rad   : unsigned(79 downto 0) := (others => '0');   -- root: radicand (2 bits for each step)
  signal s_rem   : unsigned(29 downto 0) := (others => '0');
  signal s_root  : unsigned(27 downto 0) := (others => '0');
  signal d_exp   : integer range -2048 to 2047 := 0;
  signal d_sign  : std_logic := '0';
  signal d_res   : std_logic_vector(31 downto 0) := (others => '0');
  constant DIV_STEPS  : positive := 4;                 -- quotient bits in one clock
  constant ROOT_STEPS : positive := 2;                 -- root bits in one clock (3 or 4 give no gain, K244)
  signal d_den3  : unsigned(27 downto 0) := (others => '0');   -- QFAST: 3 times the divisor
  signal d_spec  : std_logic := '0';                   -- the result is the special value d_res

  -- decode of the word at the input
  type kind_t is (K_NONE, K_UNSUP, K_VI, K_LQ, K_SQ, K_ILW, K_ISW, K_VF, K_DIV, K_SQRT, K_RSQRT,
                  K_RINIT, K_RXOR, K_RNEXT, K_KICK, K_BR, K_EFU);
  signal kind    : kind_t;
  signal vi_we   : std_logic;                            -- VI write in this clock
  signal vi_wi   : natural range 0 to 15;
  signal vi_wv   : unsigned(15 downto 0);
  signal vi_ex   : boolean;                              -- branch delay exempt
  signal vi_blk  : boolean;                              -- a VI load runs and the pair at the input must wait
  signal hz_new, hz_old : boolean := false;              -- HZLOC: the two VF hazards (for the check in the simulation)
  signal hz_ls, hz_lt, hz_ld : std_logic_vector(3 downto 0);   -- LHAZ: the lanes that the word reads (fs, ft) and writes
  signal m_addr  : natural range 0 to 1023;
  signal vf_use_s, vf_use_t, vf_wr : boolean;
  signal vf_wreg : natural range 0 to 31;
  signal go      : std_logic;
  signal mem_use : std_logic;                            -- go with LQ, SQ, ILW or ISW (the word uses port A)
  signal busy    : std_logic;
  -- EFU
  signal e_start, e_busy, e_done : std_logic;
  signal e_p     : std_logic_vector(31 downto 0);

  function sext11 (w : std_logic_vector(31 downto 0)) return unsigned is
  begin
    return unsigned(resize(signed(w(10 downto 0)), 16));
  end function;
  function lane (v : std_logic_vector(127 downto 0); k : natural) return std_logic_vector is
    variable r : std_logic_vector(31 downto 0);
  begin
    r := v(32 * k + 31 downto 32 * k);
    return r;
  end function;
  function first_lane (dest : std_logic_vector(3 downto 0)) return natural is
  begin
    for i in 0 to 3 loop
      if dest(3 - i) = '1' then return i; end if;
    end loop;
    return 4;
  end function;
  function rand_next (r : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable b : std_logic;
  begin
    b := r(4) xor r(22);
    return "000000000" & r(21 downto 0) & b;
  end function;
  -- fp::pack
  function pack (sign : std_logic; e : integer; m : unsigned(22 downto 0)) return std_logic_vector is
  begin
    if e > 255 then return sign & "1111111111111111111111111111111"; end if;
    if e <= 0 then return sign & "0000000000000000000000000000000"; end if;
    return sign & std_logic_vector(to_unsigned(e, 8)) & std_logic_vector(m);
  end function;
begin
  busy <= '1' when mr_kind /= MR_NONE else '0';
  o_q_busy <= '1' when d_st /= D_IDLE else '0';
  o_busy <= busy;
  -- LDFAST: the pair can issue in the clock of the VI write if no register field of its lower word (it, is, id) is
  -- the register of the load. FCEQ, FCAND and FCOR write VI1 without a field. A load to VF0 (register 0) always waits.
  p_blk : process (all)
    variable b : boolean;
  begin
    b := mr_kind = MR_VI;
    if LDFAST and mr_reg /= 0 and mr_reg /= to_integer(unsigned(i_lo(19 downto 16))) and
       mr_reg /= to_integer(unsigned(i_lo(14 downto 11))) and mr_reg /= to_integer(unsigned(i_lo(9 downto 6))) and
       not (mr_reg = 1 and i_lo(31 downto 27) = "00100") then
      b := false;
    end if;
    vi_blk <= b;
  end process;
  o_blk <= '1' when vi_blk else '0';
  o_ld_reg <= std_logic_vector(to_unsigned(mr_reg, 5)) when mr_kind = MR_VF else "00000";
  o_p_busy <= e_busy;

  e_start <= go when kind = K_EFU else '0';
  u_efu : entity work.vu_efu
    generic map (ITER => EITER)
    port map (clk => clk, rst => rst, i_start => e_start, i_op => i_lo(10 downto 6) & i_lo(1 downto 0),
              i_v => i_vf_s, i_fsf => i_lo(22 downto 21), o_busy => e_busy, o_done => e_done, o_p => e_p);
  o_vf_s <= i_lo(15 downto 11);
  o_vf_t <= i_lo(20 downto 16);

  -- decode and the results of one-clock words
  p_dec : process (all)
    variable w : std_logic_vector(31 downto 0);
    variable major, funct, idx : natural;
    variable it, is_i, id : natural range 0 to 15;
    variable ft, fs : natural range 0 to 31;
    variable dest : std_logic_vector(3 downto 0);
    variable imm15 : unsigned(15 downto 0);
    variable fsv, ftv : std_logic_vector(31 downto 0);
    variable k : kind_t;
    variable bt : boolean;
    variable tgt : unsigned(13 downto 0);
    variable hz : boolean;
    variable vw : std_logic_vector(127 downto 0);
    variable vwe : boolean;
    variable bvs, bvt : unsigned(15 downto 0);
    variable pw : boolean;
    -- the signals are parameters: a process (all) does not see the signals that an impure function reads
    function bvi (n : natural; live : std_logic; idx : natural; old : unsigned(15 downto 0); v : vi_t) return unsigned is
    begin
      if live = '1' and idx = n then return old; end if;
      return v(n);
    end function;
  begin
    w := i_lo;
    major := to_integer(unsigned(w(31 downto 25)));
    funct := to_integer(unsigned(w(5 downto 0)));
    it := to_integer(unsigned(w(19 downto 16))); is_i := to_integer(unsigned(w(14 downto 11)));
    id := to_integer(unsigned(w(9 downto 6)));
    ft := to_integer(unsigned(w(20 downto 16))); fs := to_integer(unsigned(w(15 downto 11)));
    dest := w(24 downto 21);
    imm15 := '0' & unsigned(w(24 downto 21)) & unsigned(w(10 downto 0));
    fsv := lane(i_vf_s, to_integer(unsigned(w(22 downto 21))));
    ftv := lane(i_vf_t, to_integer(unsigned(w(24 downto 23))));
    k := K_NONE; vi_we <= '0'; vi_wi <= 0; vi_wv <= (others => '0'); vi_ex <= false;
    m_addr <= 0; vf_use_s <= false; vf_use_t <= false; vf_wr <= false; vf_wreg <= ft;
    vw := (others => '0'); vwe := false; bt := false; pw := false;
    tgt := unsigned(i_pc) + 8 + unsigned(resize(signed(w(10 downto 0)), 14) sll 3);
    bvs := bvi(is_i, pv_live, pv_idx, pv_old, vi); bvt := bvi(it, pv_live, pv_idx, pv_old, vi);
    if major = 16#40# then
      if funct < 16#3C# then
        k := K_VI;
        case funct is
          when 16#30# => vi_wi <= id; vi_wv <= vi(is_i) + vi(it);
          when 16#31# => vi_wi <= id; vi_wv <= vi(is_i) - vi(it);
          when 16#32# => vi_wi <= it; vi_wv <= vi(is_i) + unsigned(resize(signed(w(10 downto 6)), 16));
          when 16#34# => vi_wi <= id; vi_wv <= vi(is_i) and vi(it);
          when 16#35# => vi_wi <= id; vi_wv <= vi(is_i) or vi(it);
          when others => k := K_UNSUP;
        end case;
        if k = K_VI then vi_we <= '1'; end if;
      else
        idx := to_integer(unsigned(w(10 downto 6))) * 4 + funct mod 4;
        case idx is
          when 16#30# =>                                  -- MOVE
            k := K_VF; vf_use_s <= true; vw := i_vf_s; vwe := true;
          when 16#31# =>                                  -- MR32
            k := K_VF; vf_use_s <= true; vwe := true;
            vw := lane(i_vf_s, 0) & lane(i_vf_s, 3) & lane(i_vf_s, 2) & lane(i_vf_s, 1);
          when 16#34# =>                                  -- LQI
            k := K_LQ; m_addr <= to_integer(vi(is_i)) mod 1024;
            vi_we <= '1'; vi_wi <= is_i; vi_wv <= vi(is_i) + 1;
          when 16#35# =>                                  -- SQI
            k := K_SQ; vf_use_s <= true; m_addr <= to_integer(vi(it)) mod 1024;
            vi_we <= '1'; vi_wi <= it; vi_wv <= vi(it) + 1;
          when 16#36# =>                                  -- LQD
            k := K_LQ; m_addr <= to_integer(vi(is_i) - 1) mod 1024;
            vi_we <= '1'; vi_wi <= is_i; vi_wv <= vi(is_i) - 1;
          when 16#37# =>                                  -- SQD
            k := K_SQ; vf_use_s <= true; m_addr <= to_integer(vi(it) - 1) mod 1024;
            vi_we <= '1'; vi_wi <= it; vi_wv <= vi(it) - 1;
          when 16#38# => k := K_DIV; vf_use_s <= true; vf_use_t <= true;
          when 16#39# => k := K_SQRT; vf_use_t <= true;
          when 16#3A# => k := K_RSQRT; vf_use_s <= true; vf_use_t <= true;
          when 16#3B# => k := K_NONE;                       -- WAITQ
          when 16#3C# =>                                  -- MTIR
            k := K_VI; vf_use_s <= true; vi_we <= '1'; vi_wi <= it; vi_wv <= unsigned(fsv(15 downto 0));
          when 16#3D# =>                                  -- MFIR
            k := K_VF; vwe := true;
            vw := std_logic_vector(resize(signed(vi(is_i)), 32)) & std_logic_vector(resize(signed(vi(is_i)), 32)) &
                  std_logic_vector(resize(signed(vi(is_i)), 32)) & std_logic_vector(resize(signed(vi(is_i)), 32));
          when 16#3E# => k := K_ILW; m_addr <= to_integer(vi(is_i)) mod 1024;      -- ILWR
          when 16#3F# => k := K_ISW; m_addr <= to_integer(vi(is_i)) mod 1024;      -- ISWR
          when 16#40# =>                                  -- RNEXT
            k := K_RNEXT; vwe := true;
            vw := (rand_next(r_r) or x"3F800000") & (rand_next(r_r) or x"3F800000") &
                  (rand_next(r_r) or x"3F800000") & (rand_next(r_r) or x"3F800000");
          when 16#41# =>                                  -- RGET
            k := K_VF; vwe := true;
            vw := (("000000000" & r_r(22 downto 0)) or x"3F800000") & (("000000000" & r_r(22 downto 0)) or x"3F800000") &
                  (("000000000" & r_r(22 downto 0)) or x"3F800000") & (("000000000" & r_r(22 downto 0)) or x"3F800000");
          when 16#42# => k := K_RINIT; vf_use_s <= true;
          when 16#43# => k := K_RXOR; vf_use_s <= true;
          when 16#64# => k := K_VF; vwe := true; vw := p_r & p_r & p_r & p_r; pw := true;   -- MFP
          when 16#70# | 16#71# | 16#72# | 16#73# | 16#76# | 16#78# | 16#79# | 16#7A# | 16#7E# =>   -- EFU
            k := K_EFU; vf_use_s <= true; pw := true;
          when 16#68# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_wv <= resize(unsigned(i_top), 16);   -- XTOP
          when 16#69# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_wv <= resize(unsigned(i_itop), 16);  -- XITOP
          when 16#6C# => k := K_KICK;
          when 16#7B# => k := K_NONE; pw := true;           -- WAITP
          when others => k := K_UNSUP;
        end case;
      end if;
    else
      case major is
        when 16#00# => k := K_LQ; m_addr <= to_integer(vi(is_i) + sext11(w)) mod 1024;
        when 16#01# => k := K_SQ; vf_use_s <= true; m_addr <= to_integer(vi(it) + sext11(w)) mod 1024;
        when 16#04# => k := K_ILW; m_addr <= to_integer(vi(is_i) + sext11(w)) mod 1024; vi_ex <= true;
        when 16#05# => k := K_ISW; m_addr <= to_integer(vi(is_i) + sext11(w)) mod 1024;
        when 16#08# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_wv <= vi(is_i) + imm15;
        when 16#09# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_wv <= vi(is_i) - imm15;
        -- flag words: the flag values come from vu_flags (the values that the pair can see)
        when 16#10# => k := K_VI; vi_we <= '1'; vi_wi <= 1; vi_ex <= true;                                   -- FCEQ
          if i_clip = w(23 downto 0) then vi_wv <= x"0001"; end if;
        when 16#11# => k := K_NONE;                                                            -- FCSET (vu_flags)
        when 16#12# => k := K_VI; vi_we <= '1'; vi_wi <= 1; vi_ex <= true;                                   -- FCAND
          if (i_clip and w(23 downto 0)) /= x"000000" then vi_wv <= x"0001"; end if;
        when 16#13# => k := K_VI; vi_we <= '1'; vi_wi <= 1; vi_ex <= true;                                   -- FCOR
          if (i_clip or w(23 downto 0)) = x"FFFFFF" then vi_wv <= x"0001"; end if;
        when 16#14# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true;                                  -- FSEQ
          if i_status = std_logic_vector'(w(21) & w(10 downto 0)) then vi_wv <= x"0001"; end if;
        when 16#15# => k := K_NONE;                                                            -- FSSET (vu_flags)
        when 16#16# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true;                                  -- FSAND
          vi_wv <= resize(unsigned(i_status) and unsigned(std_logic_vector'(w(21) & w(10 downto 0))), 16);
        when 16#17# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true;                                  -- FSOR
          vi_wv <= resize(unsigned(i_status) or unsigned(std_logic_vector'(w(21) & w(10 downto 0))), 16);
        when 16#18# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true;                                  -- FMEQ
          if unsigned(i_mac) = vi(is_i) then vi_wv <= x"0001"; end if;
        when 16#1A# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true; vi_wv <= unsigned(i_mac) and vi(is_i);   -- FMAND
        when 16#1B# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true; vi_wv <= unsigned(i_mac) or vi(is_i);    -- FMOR
        when 16#1C# => k := K_VI; vi_we <= '1'; vi_wi <= it; vi_ex <= true; vi_wv <= resize(unsigned(i_clip(11 downto 0)), 16); -- FCGET
        when 16#20# => k := K_BR; bt := true;
        when 16#21# => k := K_BR; bt := true; vi_ex <= true;
          vi_we <= '1'; vi_wi <= it; vi_wv <= resize((unsigned(i_pc) + 16) srl 3, 16);
        when 16#24# => k := K_BR; bt := true; tgt := resize(vi(is_i) sll 3, 14);
        when 16#25# => k := K_BR; bt := true; tgt := resize(vi(is_i) sll 3, 14); vi_ex <= true;
          vi_we <= '1'; vi_wi <= it; vi_wv <= resize((unsigned(i_pc) + 16) srl 3, 16);
        when 16#28# => k := K_BR; bt := bvs = bvt;
        when 16#29# => k := K_BR; bt := bvs /= bvt;
        when 16#2C# => k := K_BR; bt := signed(bvs) < 0;
        when 16#2D# => k := K_BR; bt := signed(bvs) > 0;
        when 16#2E# => k := K_BR; bt := signed(bvs) <= 0;
        when 16#2F# => k := K_BR; bt := signed(bvs) >= 0;
        when others => k := K_UNSUP;
      end case;
    end if;
    if (k = K_LQ or k = K_VF or k = K_RNEXT) and ft = 0 then vwe := false; end if;
    vf_wr <= k = K_LQ or vwe;
    kind <= k;
    -- hazard: a VF register of the word has a pending upper write
    hz := (vf_use_s and i_pend(fs) = '1') or (vf_use_t and i_pend(ft) = '1') or
          ((k = K_LQ or vwe) and i_pend(ft) = '1');
    if LHAZ and HZLOC then
      hz := false;
      for j in 0 to 7 loop
        if i_stage(11 * j + 10) = '1' then
          if unsigned(i_stage(11 * j + 9 downto 11 * j + 4)) = fs and fs /= 0 and vf_use_s and
             (i_stage(11 * j + 3 downto 11 * j) and hz_ls) /= "0000" then hz := true; end if;
          if unsigned(i_stage(11 * j + 9 downto 11 * j + 4)) = ft and ft /= 0 and
             ((vf_use_t and (i_stage(11 * j + 3 downto 11 * j) and hz_lt) /= "0000") or
              ((k = K_LQ or vwe) and (i_stage(11 * j + 3 downto 11 * j) and hz_ld) /= "0000")) then hz := true; end if;
        end if;
      end loop;
      -- synthesis translate_off
      hz_new <= hz;
      hz_old <= (vf_use_s and (i_pend_l(4 * fs + 3 downto 4 * fs) and hz_ls) /= "0000") or
                (vf_use_t and (i_pend_l(4 * ft + 3 downto 4 * ft) and hz_lt) /= "0000") or
                ((k = K_LQ or vwe) and (i_pend_l(4 * ft + 3 downto 4 * ft) and hz_ld) /= "0000");
      -- synthesis translate_on
    elsif LHAZ then
      hz := (vf_use_s and (i_pend_l(4 * fs + 3 downto 4 * fs) and hz_ls) /= "0000") or
            (vf_use_t and (i_pend_l(4 * ft + 3 downto 4 * ft) and hz_lt) /= "0000") or
            ((k = K_LQ or vwe) and (i_pend_l(4 * ft + 3 downto 4 * ft) and hz_ld) /= "0000");
    end if;
    if pw and e_busy = '1' then hz := true; end if;
    -- the divide unit runs in the background: the next divide word waits for it
    if (k = K_DIV or k = K_SQRT or k = K_RSQRT) and d_st /= D_IDLE then hz := true; end if;
    -- a VF load writes in this clock: a word that reads or writes its target, or that writes a VF register, waits
    if mr_kind = MR_VF then
      if (vf_use_s and fs = mr_reg) or (vf_use_t and ft = mr_reg) or ((k = K_LQ or vwe) and ft = mr_reg) or
         (vwe and k /= K_LQ) then
        hz := true;
      end if;
    end if;
    if hz or vi_blk then o_haz <= '1'; else o_haz <= '0'; end if;
    -- VF write of a one-clock word
    o_vfw_valid <= '0';
    if vwe and k /= K_LQ and go = '1' then o_vfw_valid <= '1'; end if;
    o_vfw_reg <= std_logic_vector(to_unsigned(ft, 5)); o_vfw_dest <= dest; o_vfw_data <= vw;
    if mr_kind = MR_VF then
      o_vfw_valid <= '1'; o_vfw_reg <= std_logic_vector(to_unsigned(mr_reg, 5)); o_vfw_dest <= mr_dest; o_vfw_data <= dm_q;
    end if;
    if bt and go = '1' then o_br <= '1'; else o_br <= '0'; end if;
    o_br_target <= std_logic_vector(tgt);
  end process;

  go <= i_valid and not rst;

  p_seq : process (clk)
    variable w : std_logic_vector(31 downto 0);
    variable it, is_i : natural range 0 to 15;
    variable dest : std_logic_vector(3 downto 0);
    variable fl : natural;
    variable a, b : std_logic_vector(31 downto 0);
    variable ea, eb, xa, xb : integer;
    variable ma, mb : unsigned(25 downto 0);
    variable num : unsigned(79 downto 0);
    variable rem_n : unsigned(26 downto 0);
    variable r4, t1, t2, t3 : unsigned(28 downto 0);
    variable v_rem : unsigned(26 downto 0);
    variable v_num, v_quo, v_rad : unsigned(79 downto 0);
    variable v_srem : unsigned(29 downto 0);
    variable v_root : unsigned(27 downto 0);
    variable v_n : natural range 0 to 80;
    variable sr, st : unsigned(29 downto 0);
    variable rt : unsigned(27 downto 0);
    variable kk : natural;
    variable m24 : unsigned(23 downto 0);
  begin
    if rising_edge(clk) then
      w := i_lo;
      it := to_integer(unsigned(w(19 downto 16))); is_i := to_integer(unsigned(w(14 downto 11)));
      dest := w(24 downto 21);
      o_unsup <= '0'; o_kick <= '0';
      -- second clock of a memory read
      if mr_kind = MR_VI then
        fl := first_lane(mr_dest);
        if fl < 4 and mr_reg /= 0 then vi(mr_reg) <= unsigned(dm_q(32 * fl + 15 downto 32 * fl)); end if;
      end if;
      mr_kind <= MR_NONE;
      if go = '1' then
        -- branch VI delay state for the next word
        if vi_we = '1' and not vi_ex then
          pv_live <= '1'; pv_idx <= vi_wi; pv_old <= vi(vi_wi);
        elsif kind = K_ILW and not vi_ex then              -- ILWR: the VI write comes one clock later
          pv_live <= '1'; pv_idx <= it; pv_old <= vi(it);
        else
          pv_live <= '0';
        end if;
        if vi_we = '1' and vi_wi /= 0 then vi(vi_wi) <= vi_wv; end if;
        case kind is
          when K_UNSUP => o_unsup <= '1';
          when K_LQ =>
            if to_integer(unsigned(w(20 downto 16))) /= 0 then
              mr_kind <= MR_VF; mr_reg <= to_integer(unsigned(w(20 downto 16))); mr_dest <= dest;
            else
              mr_kind <= MR_VI; mr_reg <= 0; mr_dest <= "0000";   -- one more clock, no write
            end if;
          when K_ILW => mr_kind <= MR_VI; mr_reg <= it; mr_dest <= dest;
          when K_SQ | K_ISW => null;                        -- the write is in p_dm
          when K_RNEXT => r_r <= rand_next(r_r);
          when K_RINIT => r_r <= x"00" & '0' & lane(i_vf_s, to_integer(unsigned(w(22 downto 21))))(22 downto 0);
          when K_RXOR => r_r <= x"00" & '0' & (r_r(22 downto 0) xor lane(i_vf_s, to_integer(unsigned(w(22 downto 21))))(22 downto 0));
          when K_KICK => o_kick <= '1'; o_kick_addr <= std_logic_vector(vi(is_i));
          when K_DIV | K_SQRT | K_RSQRT =>
            -- the operands go to the divide unit, the status bits 5 .. 4 change now
            a := lane(i_vf_s, to_integer(unsigned(w(22 downto 21))));
            b := lane(i_vf_t, to_integer(unsigned(w(24 downto 23))));
            d_a <= a; d_b <= b; d_st <= D_INIT;
            if kind = K_DIV then d_op <= 0; elsif kind = K_SQRT then d_op <= 1; else d_op <= 2; end if;
            if kind /= K_SQRT then
              if b(30 downto 23) = x"00" then stat_d <= "10"; else stat_d <= "00"; end if;
            end if;
          when others => null;
        end case;
      end if;
      -- divide unit: DIV_STEPS quotient bits or ROOT_STEPS root bits in each clock
      case d_st is
        when D_IDLE => null;
        when D_INIT =>
          a := d_a; b := d_b;
          ea := to_integer(unsigned(a(30 downto 23))); eb := to_integer(unsigned(b(30 downto 23)));
          ma := "01" & unsigned(a(22 downto 0)) & '0'; ma := ma srl 1;       -- 24-bit mantissa
          mb := "01" & unsigned(b(22 downto 0)) & '0'; mb := mb srl 1;
          if d_op = 0 then
            d_sign <= a(31) xor b(31);
            if eb = 0 then
              d_res <= (a(31) xor b(31)) & "1111111111111111111111111111111"; d_spec <= '1'; d_st <= D_DONE;
            elsif ea = 0 then
              d_res <= (a(31) xor b(31)) & "0000000000000000000000000000000"; d_spec <= '1'; d_st <= D_DONE;
            else
              d_spec <= '0';
              num := (others => '0');
              if ma >= mb then
                num(46 downto 23) := ma(23 downto 0); d_exp <= ea - eb + 127;
              else
                num(47 downto 24) := ma(23 downto 0); d_exp <= ea - eb + 126;
              end if;
              -- the first 24 steps give no quotient bit: start with these bits in the remainder
              d_num <= num sll 56; d_den <= mb; d_rem <= resize(num(47 downto 24), 27); d_quo <= (others => '0');
              d_den3 <= resize(mb, 28) + resize(mb & '0', 28);
              d_n <= 24; d_st <= D_DIVI;
            end if;
          elsif d_op = 1 then
            d_sign <= '0';
            if eb = 0 then
              d_res <= (others => '0'); d_spec <= '1'; d_st <= D_DONE;
            else
              xb := eb - 127; d_spec <= '0';
              num := (others => '0');
              if xb mod 2 = 0 then num(46 downto 23) := mb(23 downto 0); else num(47 downto 24) := mb(23 downto 0); end if;
              d_exp <= (xb - (xb mod 2)) / 2 + 127;
              s_rad <= num sll 32; s_rem <= (others => '0'); s_root <= (others => '0');
              d_n <= 24; d_st <= D_ROOT;
            end if;
          else
            d_sign <= a(31);
            if eb = 0 then
              d_res <= a(31) & "1111111111111111111111111111111"; d_spec <= '1'; d_st <= D_DONE;
            elsif ea = 0 then
              d_res <= a(31) & "0000000000000000000000000000000"; d_spec <= '1'; d_st <= D_DONE;
            else
              d_spec <= '0';
              xa := ea - 150; xb := eb - 150;
              if xb mod 2 /= 0 then mb := mb sll 1; xb := xb - 1; end if;
              d_exp <= 137 + xa - xb / 2;                     -- plus the shift k (D_DONE)
              num := resize(ma(23 downto 0) * ma(23 downto 0), 80) sll 26;   -- 74 bits
              -- the first 23 steps give no quotient bit: start with these bits in the remainder
              d_num <= num sll 29; d_den <= mb; d_rem <= resize(num(73 downto 51), 27); d_quo <= (others => '0');
              d_n <= 51; d_st <= D_DIVI;
              if QFAST then
                -- an even number of steps for radix 4: one step more at the start. Its quotient bit is 0, because
                -- the 22 bits in the remainder are less than the divisor
                d_num <= num sll 28; d_rem <= resize(num(73 downto 52), 27); d_n <= 52;
              end if;
              d_den3 <= resize(mb, 28) + resize(mb & '0', 28);
            end if;
          end if;
        when D_DIVI =>
          v_rem := d_rem; v_num := d_num; v_quo := d_quo; v_n := d_n;
          if QFAST then
            -- radix 4: the remainder is less than the divisor, thus the new remainder with 2 more bits is less than
            -- 4 times the divisor. The three differences give the two quotient bits. The result is the same as
            -- two steps of radix 2.
            for i in 1 to 3 loop
              if v_n /= 0 then
                r4 := resize(v_rem(25 downto 0) & v_num(79 downto 78), 29);
                v_num := v_num sll 2;
                t1 := r4 - resize(d_den, 29);
                t2 := r4 - resize(d_den & '0', 29);
                t3 := r4 - resize(d_den3, 29);
                if t3(28) = '0' then
                  v_rem := t3(26 downto 0); v_quo := v_quo(77 downto 0) & "11";
                elsif t2(28) = '0' then
                  v_rem := t2(26 downto 0); v_quo := v_quo(77 downto 0) & "10";
                elsif t1(28) = '0' then
                  v_rem := t1(26 downto 0); v_quo := v_quo(77 downto 0) & "01";
                else
                  v_rem := r4(26 downto 0); v_quo := v_quo(77 downto 0) & "00";
                end if;
                v_n := v_n - 2;
              end if;
            end loop;
          else
          for i in 1 to DIV_STEPS loop
            if v_n /= 0 then
              rem_n := v_rem(25 downto 0) & v_num(79);
              v_num := v_num sll 1;
              if rem_n >= ('0' & d_den) then
                v_rem := rem_n - ('0' & d_den); v_quo := v_quo(78 downto 0) & '1';
              else
                v_rem := rem_n; v_quo := v_quo(78 downto 0) & '0';
              end if;
              v_n := v_n - 1;
            end if;
          end loop;
          end if;
          d_rem <= v_rem; d_num <= v_num; d_quo <= v_quo; d_n <= v_n;
          if v_n = 0 then
            if d_op = 0 and QFAST then
              -- DIV: Q in the clock of the last step (no D_DONE clock)
              q_r <= pack(d_sign, d_exp, v_quo(22 downto 0)); d_st <= D_IDLE;
            elsif d_op = 0 then d_st <= D_DONE; else
              -- RSQRT: root of the quotient (52 bits), 26 root bits
              d_st <= D_ROOT; d_n <= 26;
              s_rad <= v_quo(51 downto 0) & x"0000000";
              s_rem <= (others => '0'); s_root <= (others => '0');
            end if;
          end if;
        when D_ROOT =>
          -- digit by digit: rem = rem * 4 + next 2 bits, try (root * 4 + 1)
          v_srem := s_rem; v_rad := s_rad; v_root := s_root; v_n := d_n;
          for i in 1 to ROOT_STEPS loop
            if v_n /= 0 then
              sr := v_srem(27 downto 0) & v_rad(79 downto 78);
              st := "00" & v_root(25 downto 0) & "01";
              v_rad := v_rad sll 2;
              if sr >= st then
                v_srem := sr - st; v_root := v_root(26 downto 0) & '1';
              else
                v_srem := sr; v_root := v_root(26 downto 0) & '0';
              end if;
              v_n := v_n - 1;
            end if;
          end loop;
          s_rem <= v_srem; s_rad <= v_rad; s_root <= v_root; d_n <= v_n;
          if v_n = 0 then d_st <= D_DONE; end if;
        when D_DONE =>
          if d_spec = '1' then
            q_r <= d_res;
          elsif d_op = 0 then
            q_r <= pack(d_sign, d_exp, d_quo(22 downto 0));
          elsif d_op = 1 then
            q_r <= pack('0', d_exp, s_root(22 downto 0));
          else
            rt := s_root; kk := 0;
            if rt(25) = '1' then kk := 2; elsif rt(24) = '1' then kk := 1; end if;
            rt := rt srl kk;
            q_r <= pack(d_sign, d_exp + kk, rt(22 downto 0));
          end if;
          d_st <= D_IDLE;
      end case;
      -- host port
      if i_h_vi_we = '1' and i_h_vi_idx /= "0000" then vi(to_integer(unsigned(i_h_vi_idx))) <= unsigned(i_h_vi_wd); end if;
      if i_h_q_we = '1' then q_r <= i_h_wd; end if;
      if i_h_r_we = '1' then r_r <= i_h_wd; end if;
      if e_done = '1' then p_r <= e_p; end if;
      if i_h_p_we = '1' then p_r <= i_h_wd; end if;
      if i_h_st_we = '1' then stat_d <= i_h_wd(5 downto 4); end if;
      if i_skip = '1' then pv_live <= '0'; end if;
      if rst = '1' then
        mr_kind <= MR_NONE; d_st <= D_IDLE; pv_live <= '0';
      end if;
    end if;
  end process;

  -- V1 events
  p_ev : process (all)
    variable w : std_logic_vector(31 downto 0);
    variable major, funct, idx, it, is_i : natural;
    variable rs, rt : boolean;
    variable fl : natural;
    variable dl, ls, lt, lf, lg : std_logic_vector(3 downto 0);
  begin
    w := i_lo;
    major := to_integer(unsigned(w(31 downto 25))); funct := to_integer(unsigned(w(5 downto 0)));
    idx := to_integer(unsigned(w(10 downto 6))) * 4 + funct mod 4;
    it := to_integer(unsigned(w(19 downto 16))); is_i := to_integer(unsigned(w(14 downto 11)));
    rs := false; rt := false;
    o_rd_p <= '0'; o_rd_r <= '0';
    if major = 16#40# then
      if funct < 16#3C# then
        case funct is
          when 16#30# | 16#31# | 16#34# | 16#35# => rs := true; rt := true;
          when 16#32# => rs := true;
          when others => null;
        end case;
      else
        case idx is
          when 16#34# | 16#36# | 16#3D# | 16#3E# | 16#6C# => rs := true;   -- LQI, LQD, MFIR, ILWR, XGKICK
          when 16#35# | 16#37# => rt := true;                              -- SQI, SQD
          when 16#3F# => rs := true; rt := true;                           -- ISWR
          when 16#64# => o_rd_p <= go;                                     -- MFP
          when 16#40# | 16#41# | 16#43# => o_rd_r <= go;                   -- RNEXT, RGET, RXOR
          when others => null;
        end case;
      end if;
    else
      case major is
        when 16#00# | 16#04# | 16#08# | 16#09# | 16#18# | 16#1A# | 16#1B# | 16#24# | 16#25# |
             16#2C# | 16#2D# | 16#2E# | 16#2F# => rs := true;
        when 16#01# => rt := true;
        when 16#05# | 16#28# | 16#29# => rs := true; rt := true;
        when others => null;
      end case;
    end if;
    o_rd_vi <= (others => '0');
    if go = '1' then
      if rs and is_i /= 0 then o_rd_vi(is_i) <= '1'; end if;
      if rt and it /= 0 then o_rd_vi(it) <= '1'; end if;
    end if;
    o_rd_vf_s <= go when vf_use_s else '0';
    o_rd_vf_t <= go when vf_use_t else '0';
    -- the lanes: dl = dest, fsf and ftf select one lane
    for l in 0 to 3 loop dl(l) := w(24 - l); end loop;
    ls := "1111"; lt := "1111";
    lf := (others => '0'); lf(to_integer(unsigned(w(22 downto 21)))) := '1';
    lg := (others => '0'); lg(to_integer(unsigned(w(24 downto 23)))) := '1';
    if major = 16#40# and funct >= 16#3C# then
      case idx is
        when 16#30# | 16#35# | 16#37# => ls := dl;                           -- MOVE, SQI, SQD
        when 16#31# => ls := dl(2 downto 0) & dl(3);                         -- MR32: lane l comes from lane l + 1
        when 16#38# | 16#3A# => ls := lf; lt := lg;                          -- DIV, RSQRT
        when 16#39# => lt := lg;                                             -- SQRT
        when 16#3C# | 16#42# | 16#43# => ls := lf;                           -- MTIR, RINIT, RXOR
        when 16#70# | 16#71# | 16#72# | 16#73# => ls := "0111";              -- ESADD, ERSADD, ELENG, ERLENG
        when 16#78# | 16#79# | 16#7A# | 16#7E# => ls := lf;                  -- ESQRT, ERSQRT, ERCPR, EEXP
        when others => null;
      end case;
    elsif major = 16#01# then
      ls := dl;                                                              -- SQ
    end if;
    o_rd_vf_sl <= ls; o_rd_vf_tl <= lt; o_ev_ld_l <= dl;
    hz_ls <= ls; hz_lt <= lt; hz_ld <= dl;
    o_wr_vi <= (others => '0');
    if go = '1' and vi_we = '1' and vi_wi /= 0 then o_wr_vi(vi_wi) <= '1'; end if;
    if mr_kind = MR_VI then
      fl := first_lane(mr_dest);
      if fl < 4 and mr_reg /= 0 and mr_reg < 16 then o_wr_vi(mr_reg) <= '1'; end if;
    end if;
    o_wr_q <= '1' when d_st = D_DONE else '0';
    o_wr_p <= e_done;
    o_wr_r <= '1' when go = '1' and (kind = K_RNEXT or kind = K_RINIT or kind = K_RXOR) else '0';
    o_ev_ld <= '1' when mem_use = '1' and (kind = K_LQ or kind = K_ILW) else '0';
    o_ev_st_we <= dm_we when mem_use = '1' else (others => '0');
  end process p_ev;
  o_ld_word <= '1' when kind = K_LQ or kind = K_ILW else '0';
  o_ev_st_a <= std_logic_vector(to_unsigned(dm_a, 10));
  o_ev_st_d <= dm_wd;

  o_q <= q_r;
  o_p <= p_r;
  o_r <= r_r;
  o_stat_d <= stat_d;
  o_h_dm_rd <= dm_q;
  o_k_data <= dm_k;
  o_m_addr <= std_logic_vector(to_unsigned(m_addr, 10));
  g_vi : for k in 0 to 15 generate
    o_vi(16 * k + 15 downto 16 * k) <= std_logic_vector(vi(k));
  end generate;
  -- synthesis translate_off
  g_hzchk : if LHAZ and HZLOC generate
    p_hzchk : process (clk)
      variable n : natural := 0;
    begin
      if rising_edge(clk) and rst = '0' then
        assert hz_new = hz_old report "vu_lower: HZLOC changes the VF hazard" severity failure;
        if hz_new then n := n + 1; end if;
        if hz_new and n = 1 then report "vu_lower: covered: VF hazard of HZLOC"; end if;
      end if;
    end process p_hzchk;
  end generate g_hzchk;
  -- synthesis translate_on

  -- Data memory (block RAM template): port A has the address of the memory word (mem_use = 1) or of the host port. It
  -- writes the lanes of SQ, SQI, SQD, ISW and ISWR (or the full host word) and gives a registered read. Port B gives
  -- the registered read of vu_xgkick. A word reads and writes in different clocks, thus the read mode has no effect.
  -- The read of a word is in dm_q only in the clock after the word, thus a host write can use the other clocks (K194).
  mem_use <= '1' when go = '1' and (kind = K_LQ or kind = K_SQ or kind = K_ILW or kind = K_ISW) else '0';
  o_mem <= mem_use;
  dm_a  <= m_addr when mem_use = '1' else to_integer(unsigned(i_h_dm_addr));
  dm_kb <= to_integer(unsigned(i_k_addr));
  p_dm_w : process (all)
    variable it : natural range 0 to 15;
  begin
    it := to_integer(unsigned(i_lo(19 downto 16)));
    dm_we <= (others => '0');
    dm_wd <= i_h_dm_wd;
    if mem_use = '1' and (kind = K_SQ or kind = K_ISW) then
      for l in 0 to 3 loop
        if i_lo(24 - l) = '1' then dm_we(4 * l + 3 downto 4 * l) <= "1111"; end if;
        if kind = K_SQ then dm_wd(32 * l + 31 downto 32 * l) <= lane(i_vf_s, l);
        else dm_wd(32 * l + 31 downto 32 * l) <= x"0000" & std_logic_vector(vi(it)); end if;
      end loop;
    elsif mem_use = '0' and i_h_dm_we = '1' then
      for l in 0 to 3 loop
        if i_h_dm_be(l) = '1' then dm_we(4 * l + 3 downto 4 * l) <= "1111"; end if;
      end loop;
    end if;
  end process p_dm_w;
  p_dm_a : process (clk)
  begin
    if rising_edge(clk) then
      for b in 0 to 15 loop
        if dm_we(b) = '1' then dm(dm_a)(8 * b + 7 downto 8 * b) <= dm_wd(8 * b + 7 downto 8 * b); end if;
      end loop;
      dm_q <= dm(dm_a);
    end if;
  end process p_dm_a;
  p_dm_b : process (clk)
  begin
    if rising_edge(clk) then
      dm_k <= dm(dm_kb);
    end if;
  end process p_dm_b;


  g_npz : if not POISON generate
    o_lpw_v <= '0'; o_lpw_p <= "0000"; o_pq <= '0'; o_sink <= '0'; o_pz <= '0';
  end generate g_npz;
  g_pz : if POISON generate
    type ph_t is array (0 to 7) of std_logic_vector(3 downto 0);
    signal pvi : std_logic_vector(15 downto 0) := (others => '0');
    signal pq, pp, pr, pdiv, pstk : std_logic := '0';
    signal pmh : ph_t := (others => "0000");          -- MAC flags of the last 8 words that set them
    signal pch : std_logic_vector(3 downto 0) := "0000";   -- the last 4 CLIP words
    signal n_vi_we, n_vi_p, n_q_we, n_q_p, n_p_we, n_p_p, n_r_we, n_r_p, n_cclr, sink : std_logic;
    signal n_vi_i : natural range 0 to 15;
  begin
    p_pd : process (all)
      variable w : std_logic_vector(31 downto 0);
      variable major, funct, idx, it, is_i, id : natural;
      variable ps, pt, dl, pml : std_logic_vector(3 downto 0);
      variable lf, lg : natural range 0 to 3;
      variable pis, pit, pmac, pcl, prr, ppp, sk, hit : std_logic;
      variable m : unsigned(15 downto 0);
      variable fold : std_logic;
      variable ck : natural range 0 to 7;
      variable cmask : std_logic_vector(23 downto 0);
    begin
      w := i_lo;
      major := to_integer(unsigned(w(31 downto 25))); funct := to_integer(unsigned(w(5 downto 0)));
      idx := to_integer(unsigned(w(10 downto 6))) * 4 + funct mod 4;
      it := to_integer(unsigned(w(19 downto 16))); is_i := to_integer(unsigned(w(14 downto 11)));
      id := to_integer(unsigned(w(9 downto 6)));
      lf := to_integer(unsigned(w(22 downto 21))); lg := to_integer(unsigned(w(24 downto 23)));
      for l in 0 to 3 loop dl(l) := w(24 - l); end loop;
      ps := i_pvf_s; pt := i_pvf_t;
      pis := '0'; pit := '0';
      if is_i /= 0 then pis := pvi(is_i) or i_inh_vi(is_i); end if;
      if it /= 0 then pit := pvi(it) or i_inh_vi(it); end if;
      pml := "0000";
      for k in 0 to 7 loop pml := pml or pmh(k); end loop;
      pmac := pml(0) or pml(1) or pml(2) or pml(3);
      pcl := pch(0) or pch(1) or pch(2) or pch(3);
      prr := pr or i_inh_r; ppp := pp or i_inh_p;
      sk := '0';
      n_vi_we <= '0'; n_vi_i <= 0; n_vi_p <= '0'; n_q_we <= '0'; n_q_p <= '0'; n_p_we <= '0'; n_p_p <= '0';
      n_r_we <= '0'; n_r_p <= '0'; n_cclr <= '0';
      o_lpw_v <= '0'; o_lpw_p <= "0000";
      if major = 16#40# then
        if funct < 16#3C# then
          case funct is
            when 16#30# | 16#31# | 16#34# | 16#35# => n_vi_we <= '1'; n_vi_i <= id; n_vi_p <= pis or pit;
            when 16#32# => n_vi_we <= '1'; n_vi_i <= it; n_vi_p <= pis;
            when others => sk := '1';
          end case;
        else
          case idx is
            when 16#30# => o_lpw_v <= '1'; o_lpw_p <= ps;                                 -- MOVE
            when 16#31# => o_lpw_v <= '1'; o_lpw_p <= ps(0) & ps(3) & ps(2) & ps(1);      -- MR32: lane l from lane l + 1
            when 16#34# | 16#36# => o_lpw_v <= '1'; sk := pis;                            -- LQI, LQD
            when 16#35# | 16#37# =>                                                       -- SQI, SQD
              if pit = '1' or (ps and dl) /= "0000" then sk := '1'; end if;
            when 16#38# | 16#3A# => n_q_we <= '1'; n_q_p <= ps(lf) or pt(lg);             -- DIV, RSQRT
            when 16#39# => n_q_we <= '1'; n_q_p <= pt(lg);                                -- SQRT
            when 16#3B# | 16#7B# => null;                                                 -- WAITQ, WAITP
            when 16#3C# => n_vi_we <= '1'; n_vi_i <= it; n_vi_p <= ps(lf);                -- MTIR
            when 16#3D# => o_lpw_v <= '1'; o_lpw_p <= (others => pis);                    -- MFIR
            when 16#3E# => n_vi_we <= '1'; n_vi_i <= it; sk := pis;                       -- ILWR
            when 16#3F# => sk := pis or pit;                                              -- ISWR
            when 16#40# | 16#41# => o_lpw_v <= '1'; o_lpw_p <= (others => prr);           -- RNEXT, RGET
            when 16#42# => n_r_we <= '1'; n_r_p <= ps(lf);                                -- RINIT
            when 16#43# => n_r_we <= '1'; n_r_p <= prr or ps(lf);                         -- RXOR
            when 16#64# => o_lpw_v <= '1'; o_lpw_p <= (others => ppp);                    -- MFP
            when 16#70# | 16#71# | 16#72# | 16#73# => n_p_we <= '1'; n_p_p <= ps(0) or ps(1) or ps(2);
            when 16#76# => n_p_we <= '1'; n_p_p <= ps(0) or ps(1) or ps(2) or ps(3);
            when 16#78# | 16#79# | 16#7A# | 16#7E# => n_p_we <= '1'; n_p_p <= ps(lf);
            when 16#68# | 16#69# => n_vi_we <= '1'; n_vi_i <= it;                         -- XTOP, XITOP
            when 16#6C# => sk := pis;                                                     -- XGKICK
            when others => sk := '1';
          end case;
        end if;
      else
        case major is
          when 16#00# => o_lpw_v <= '1'; sk := pis;                                       -- LQ
          when 16#01# =>                                                                  -- SQ
            if pit = '1' or (ps and dl) /= "0000" then sk := '1'; end if;
          when 16#04# => n_vi_we <= '1'; n_vi_i <= it; sk := pis;                         -- ILW
          when 16#05# => sk := pis or pit;                                                -- ISW
          when 16#08# | 16#09# => n_vi_we <= '1'; n_vi_i <= it; n_vi_p <= pis;            -- IADDIU, ISUBIU
          when 16#10# | 16#12# | 16#13# => n_vi_we <= '1'; n_vi_i <= 1; n_vi_p <= pcl;    -- FCEQ, FCAND, FCOR
          when 16#11# => n_cclr <= '1';                                                   -- FCSET
          when 16#14# | 16#16# | 16#17# =>                                                -- FSEQ, FSAND, FSOR
            n_vi_we <= '1'; n_vi_i <= it; sk := pmac or pstk or pdiv;
          when 16#15# => null;                                                            -- FSSET
          when 16#18# | 16#1B# => n_vi_we <= '1'; n_vi_i <= it; n_vi_p <= pmac or pis;    -- FMEQ, FMOR
          when 16#1A# =>                                                                  -- FMAND: the lanes of the mask
            m := vi(is_i); hit := '0';
            for l in 0 to 3 loop
              if pml(l) = '1' and (m(3 - l) or m(7 - l) or m(11 - l) or m(15 - l)) = '1' then hit := '1'; end if;
            end loop;
            n_vi_we <= '1'; n_vi_i <= it; n_vi_p <= hit or pis;
          when 16#1C# => n_vi_we <= '1'; n_vi_i <= it; n_vi_p <= pcl;                     -- FCGET
          when 16#20# => null;                                                            -- B
          when 16#21# => n_vi_we <= '1'; n_vi_i <= it;                                    -- BAL
          when 16#24# => sk := pis;                                                       -- JR
          when 16#25# => n_vi_we <= '1'; n_vi_i <= it; sk := pis;                         -- JALR
          when 16#28# | 16#29# => sk := pis or pit;                                       -- IBEQ, IBNE
          when 16#2C# | 16#2D# | 16#2E# | 16#2F# => sk := pis;                            -- IBLTZ, IBGTZ, IBLEZ, IBGEZ
          when others => sk := '1';
        end case;
      end if;
      -- a flag word reads a part of the flags that is not from this program
      fold := '0';
      ck := to_integer(unsigned(i_fl_own(5 downto 3)));
      cmask := (others => '0');
      for k in 0 to 3 loop
        if ck > k then cmask(6 * k + 5 downto 6 * k) := "111111"; end if;
      end loop;
      case major is
        when 16#14# | 16#17# =>                                                           -- FSEQ, FSOR
          if i_fl_own(2 downto 0) /= "111" then fold := '1'; end if;
        when 16#16# =>                                                                    -- FSAND: the bits of the mask
          if (w(3 downto 0) /= "0000" and i_fl_own(0) = '0') or (w(5 downto 4) /= "00" and i_fl_own(2) = '0') or
             ((w(21) & w(10 downto 6)) /= "000000" and i_fl_own(1) = '0') then fold := '1'; end if;
        when 16#18# | 16#1A# | 16#1B# => fold := not i_fl_own(0);                         -- FMEQ, FMAND, FMOR
        when 16#10# =>                                                                    -- FCEQ
          if ck < 4 then fold := '1'; end if;
        when 16#12# =>                                                                    -- FCAND: the bits of the mask
          if (w(23 downto 0) and not cmask) /= x"000000" then fold := '1'; end if;
        when 16#13# =>                                                                    -- FCOR: the bits that are 0 in the mask
          if (not w(23 downto 0) and not cmask) /= x"000000" then fold := '1'; end if;
        when 16#1C# =>                                                                    -- FCGET: 12 bits
          if ck < 2 then fold := '1'; end if;
        when others => null;
      end case;
      sink <= sk or (fold and i_fold_en);
    end process p_pd;
    o_sink <= sink and go;
    o_pq   <= pq or i_inh_q;
    o_pz   <= '1' when pvi(15 downto 1) /= "000000000000000" or pq = '1' or pp = '1' or pr = '1' or
                       pmh /= ph_t'(others => "0000") or pch /= "0000" else '0';
    p_ps : process (clk)
    begin
      if rising_edge(clk) then
        if go = '1' then
          if n_vi_we = '1' and n_vi_i /= 0 then pvi(n_vi_i) <= n_vi_p; end if;
          if n_q_we = '1' then pq <= n_q_p; pdiv <= n_q_p; end if;
          if n_p_we = '1' then pp <= n_p_p; end if;
          if n_r_we = '1' then pr <= n_r_p; end if;
          if n_cclr = '1' then pch <= "0000"; end if;
        end if;
        if i_pfl_v = '1' then
          pmh(0) <= i_pfl;
          for k in 1 to 7 loop pmh(k) <= pmh(k - 1); end loop;
          if i_pfl /= "0000" then pstk <= '1'; end if;
        end if;
        if i_pclip_v = '1' then pch <= pch(2 downto 0) & i_pclip; end if;
        if i_pz_clr = '1' or rst = '1' then
          pvi <= (others => '0'); pq <= '0'; pp <= '0'; pr <= '0'; pdiv <= '0'; pstk <= '0';
          pmh <= (others => "0000"); pch <= "0000";
        end if;
      end if;
    end process p_ps;
  end generate g_pz;
end architecture rtl;
