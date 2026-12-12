-------------------------------------------------------------------------------
-- Title      : VU upper unit: decode, register file and issue around vu_fmac (PLAN_PERFORMANCE)
-- File       : vu_upper.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Executes a stream of upper instruction words (bits 63..32 of a VU instruction) in order.
-- Decode: the table of upper() in runtime/src/vu_micro.cpp.
--   dest = w(24:21), ft = w(20:16), fs = w(15:11), fd = w(10:6), bc = w(1:0), funct = w(5:0).
--   funct < 0x3C: ADD, SUB, MADD, MSUB, MAX, MINI, MUL with the broadcast bc, Q, I or the
--     vector ft. Target fd. OPMSUB (0x2E): dest xyz, fs.yzx and ft.zxy.
--   funct >= 0x3C: index = fd * 4 + funct(1:0). ADDA, SUBA, MADDA, MSUBA, MULA with bc, Q, I
--     or vector, target ACC. ABS (0x1D): target ft, no flags. OPMULA (0x2E): target ACC.
--   ITOF0/4/12/15 and FTOI0/4/12/15 (index 0x10 .. 0x17, target ft, no flags): fp::from_fixed and fp::to_fixed
--   of fpu.hpp. ITOF: the integer / 2^n, the magnitude cut off to 24 bits. FTOI: the integer part of x * 2^n
--   (cut off), 0x7FFFFFFF or 0x80000000 if it does not fit, 0 for an exponent 0. The conversion path has the
--   latency of vu_fmac (LAT) and uses the same write-back.
--   CLIP: see p_clip.
--   Other words (NOP and the free codes) give no result.
-- Register file: VF0 to VF31 and ACC (index 32). VF0 reads as (0, 0, 0, 1.0). A write to VF0
-- has no effect (the MAC flags of the instruction come).
-- Issue: one instruction in each clock if it has no hazard. Hazard: a source (fs, ft, ACC)
-- or the target has a write in vu_fmac that is not complete. The unit then waits (o_ready = 0).
-- VF0 gives no hazard (a constant, writes have no effect). o_pend(0) is always 0.
-- LHAZ (K253, needs LEAN): a source waits only for a pending write of a lane that the word reads. The read lanes
-- are the lanes of p_rd. The write-back changes only the lanes of dest, thus a lane without a pending write has
-- its last value in the register file.
-- LEAN: the write-back has a bypass to the operands (D5 of PLAN_PERFORMANCE). A source with one pending write
-- gives no hazard in the clock of that write-back: the lanes of its dest come from the write-back.
-- Thus the results are the results of a sequential execution. The cycle rules of the VU
-- (the stall table of vu_ops.hpp) are not modelled.
-- Write-back: o_wb_* shows each result: target, value after the dest merge, MAC flags and
-- whether the instruction sets the flags (not MAX, MINI, ABS).
-- i_ld_*: load port of the register file (only when no instruction is in the unit).
-- i_ld_wait: a load of vu_lower writes this VF register in this clock (D7). A word that reads or writes it waits.
-- Ports of the lower unit (vu1_core): two read ports (i_lr_s, i_lr_t, combinational), one write
-- port with a dest mask (i_lw_*), and o_pend (bit k = 1: register k has a write in vu_fmac).
-- The write-back of a result changes only the lanes of its dest mask. Thus a lane that the
-- lower unit writes after the issue keeps its value.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.vu_fmac_pkg.all;

entity vu_upper is
  generic (
    FAST  : boolean := false;
    EXACT : boolean := false;
    LEAN  : boolean := false;    -- vu_fmac with the short data path and the issue rules for it (see p_haz)
    POISON : boolean := false;   -- V1: the poison bits of the VF registers and of ACC (see the ports i_inh and below)
    -- K240 (needs LEAN): the read ports of the lower unit use the bypass of the write-back, as the upper sources
    -- do. o_pend of a register is then '0' if its only pending write is in the write-back in this clock.
    LBYP   : boolean := false;
    -- K253 (needs LEAN): a read waits only for a pending write of a lane that it reads. false: for a pending write
    -- of the register
    LHAZ   : boolean := false;
    -- K243 (needs LEAN): vu_fmac with 4 clocks (LAT4 of vu_fmac)
    LAT4   : boolean := false;
    -- K281 (needs LEAN): o_ewb_mac has the MAC flags of the next write-back with flags one clock before o_wb_mac
    -- (EMAC of vu_fmac for ADD and SUB, the conversion path), when o_ewb_ok = 1
    EMAC   : boolean := false
  );
  port (
    clk, rst    : in  std_logic;
    i_valid     : in  std_logic;
    o_ready     : out std_logic;
    i_hi        : in  std_logic_vector(31 downto 0);
    i_i, i_q    : in  std_logic_vector(31 downto 0);   -- I and Q registers
    i_q_busy    : in  std_logic := '0';                -- the divide unit runs: a word that reads Q waits
    o_unsup     : out std_logic;
    o_wb_valid  : out std_logic;
    o_wb_reg    : out std_logic_vector(5 downto 0);    -- 0 .. 31 VF, 32 ACC
    o_wb_data   : out std_logic_vector(127 downto 0);
    o_wb_mac    : out std_logic_vector(15 downto 0);
    o_wb_flags  : out std_logic;
    o_ewb_ok    : out std_logic;                       -- EMAC: the write-back of the next clock has flags, they are o_ewb_mac
    o_ewb_mac   : out std_logic_vector(15 downto 0);
    o_idle      : out std_logic;
    i_ld_valid  : in  std_logic;
    i_ld_reg    : in  std_logic_vector(5 downto 0);
    i_ld_data   : in  std_logic_vector(127 downto 0);
    i_ld_lanes  : in  std_logic_vector(3 downto 0) := "1111";   -- bit l = 1: the load writes lane l (l = 0 is x)
    i_lr_s, i_lr_t : in  std_logic_vector(5 downto 0) := (others => '0');   -- 0 .. 31 VF, 32 ACC
    o_lr_s, o_lr_t : out std_logic_vector(127 downto 0);
    i_lw_valid  : in  std_logic := '0';
    i_lw_reg    : in  std_logic_vector(4 downto 0) := (others => '0');
    i_lw_dest   : in  std_logic_vector(3 downto 0) := (others => '0');
    i_lw_data   : in  std_logic_vector(127 downto 0) := (others => '0');
    o_pend      : out std_logic_vector(32 downto 0);
    -- LHAZ: bit 4 k + l = 1: lane l of register k has a write in vu_fmac (the write-back is not in it with LBYP)
    o_pend_l    : out std_logic_vector(131 downto 0);
    -- the same writes for each stage k = 1 .. 8 (M14-T2a), bits 11 (k - 1) + 10 .. 11 (k - 1): valid, register
    -- (6 bits), lanes (bit l = lane l). The bits come from registers, only valid has logic. Only for LAT <= 8.
    o_stage     : out std_logic_vector(87 downto 0);
    i_ld_wait   : in  std_logic_vector(4 downto 0) := (others => '0');   -- a lower load writes this VF in this clock
    o_iss_flags : out std_logic;     -- the instruction of this clock issues and its result sets the MAC flags
    o_clip_v    : out std_logic;     -- a CLIP issues in this clock
    o_clip_f    : out std_logic_vector(5 downto 0);  -- its 6 judgement bits (+x, -x, +y, -y, +z, -z)
    -- V1 (PLAN_PERFORMANCE 12): the register lanes that the word at i_hi reads (bit 4 r + l: VF r lane l, l = 0 is x,
    -- bits 131 .. 128: ACC), and Q and I. The set can be larger than the real set. o_wb_dest: the lanes of o_wb_reg.
    o_rd_vf     : out std_logic_vector(131 downto 0);
    o_rd_q, o_rd_i : out std_logic;
    o_wb_dest   : out std_logic_vector(3 downto 0);
    -- the register lanes that the word at i_hi writes (same bits as o_rd_vf). The write itself comes LAT clocks later.
    o_wr_vf     : out std_logic_vector(131 downto 0);
    -- V1 poison (POISON = true). A lane has a poison if its value can be different from the value of a run of the
    -- programs one after the other. i_inh: a read of this lane (bits as o_rd_vf) gives a poison. A result lane has a
    -- poison if a lane that it uses has one. The unit sets the poison bits of the target at the issue.
    -- i_pz_clr = 1: all poison bits become 0. i_pq, i_pi: Q and I have a poison.
    -- o_pvf_s, o_pvf_t: the poison of the lanes (bit l: lane l) of the registers i_lr_s and i_lr_t.
    -- i_lpw_v = 1: the lower word at the issue writes the lanes i_lpw_dest (bit 3 is x) of VF i_lpw_reg, with the
    -- poison i_lpw_p (bit l: lane l).
    -- o_pfl_v = 1: the word at the issue sets the MAC flags, o_pfl: its lanes with a poison. o_pclip_v = 1: a CLIP
    -- issues, o_pclip: it uses a poison. o_pz_vf = 1: a lane of VF or ACC has a poison.
    i_pz_clr    : in  std_logic := '0';
    i_inh       : in  std_logic_vector(131 downto 0) := (others => '0');
    i_pq, i_pi  : in  std_logic := '0';
    o_pvf_s, o_pvf_t : out std_logic_vector(3 downto 0);
    -- Sign read: a multiply of a lane of i_inh with a lane that is zero and that has no poison. The result is a zero,
    -- only its sign comes from the old value. The result gets no poison. o_sr_vf: these lanes (bits as o_rd_vf),
    -- o_sr_sg: the signs that the word used. The signs must be equal to the signs of the final values.
    o_sr_vf, o_sr_sg : out std_logic_vector(131 downto 0);
    i_lpw_v     : in  std_logic := '0';
    i_lpw_reg   : in  std_logic_vector(4 downto 0) := (others => '0');
    i_lpw_dest  : in  std_logic_vector(3 downto 0) := "0000";
    i_lpw_p     : in  std_logic_vector(3 downto 0) := "0000";
    o_pfl_v     : out std_logic;
    o_pfl       : out std_logic_vector(3 downto 0);
    o_pclip_v, o_pclip : out std_logic;
    o_pz_vf     : out std_logic
  );
end entity vu_upper;

architecture rtl of vu_upper is
  constant LAT : positive := vu_lat(FAST, EXACT, LEAN, LAT4);
  constant LEAN_ON : boolean := LEAN and not EXACT;
  constant ACC : natural := 32;
  -- LEAN (V4, KNOWLEDGE K204): ACC with the fix rule for the one-clock adder of vu_fmac. The results of vu_fmac are
  -- fixed values, a host write of ACC gets the fix here.
  signal accf : std_logic_vector(127 downto 0) := (others => '0');
  -- the fix rule of vu_fmac: field E = 0 gives the zero with the sign, field E = 255 the largest float with the sign
  function bool_sl(b : boolean) return std_logic is
  begin
    if b then return '1'; end if;
    return '0';
  end function;
  function fixv(x : std_logic_vector(31 downto 0)) return std_logic_vector is
  begin
    if x(30 downto 23) = x"00" then return x(31) & (30 downto 0 => '0');
    elsif x(30 downto 23) = x"FF" then return x(31) & "1111111011111111111111111111111"; end if;
    return x;
  end function;
  constant ONE_W : std_logic_vector(127 downto 0) := x"3F800000" & x"00000000" & x"00000000" & x"00000000";

  type rf_t is array (0 to 32) of std_logic_vector(127 downto 0);
  signal rf : rf_t := (others => (others => '0'));
  type pend_t is array (0 to 32) of natural range 0 to LAT + 1;
  signal pend : pend_t := (others => 0);
  -- LEAN: clocks until the register file has the last result for ACC
  signal acc_cnt : natural range 0 to LAT + 1 := 0;

  type src_t is (SRC_VEC, SRC_BC, SRC_Q, SRC_I);
  type dec_t is record
    ok    : boolean;           -- an instruction of this unit
    unsup : boolean;
    op    : std_logic_vector(2 downto 0);
    src   : src_t;
    tgt   : natural range 0 to 32;
    dest  : std_logic_vector(3 downto 0);
    fs, ft : natural range 0 to 31;
    bc    : natural range 0 to 3;
    flags : std_logic;
    opm   : boolean;           -- OPMULA, OPMSUB: lane permutation
    clip  : boolean;           -- CLIP: no result, the clip flags go to o_clip_*
    conv  : boolean;           -- ITOF or FTOI
    cto   : boolean;           -- FTOI
    cfr   : natural range 0 to 15;   -- fraction bits 0, 4, 12, 15
    uses_ft, uses_acc : boolean;
  end record;

  function decode (w : std_logic_vector(31 downto 0)) return dec_t is
    variable d : dec_t;
    variable f, idx : natural;
  begin
    d.ok := false; d.unsup := false; d.op := VU_ADD; d.src := SRC_VEC; d.opm := false; d.clip := false;
    d.conv := false; d.cto := false; d.cfr := 0;
    d.dest := w(24 downto 21); d.ft := to_integer(unsigned(w(20 downto 16)));
    d.fs := to_integer(unsigned(w(15 downto 11))); d.bc := to_integer(unsigned(w(1 downto 0)));
    d.tgt := to_integer(unsigned(w(10 downto 6))); d.flags := '1';
    f := to_integer(unsigned(w(5 downto 0)));
    if f < 16#3C# then
      idx := f;
    else
      idx := to_integer(unsigned(w(10 downto 6))) * 4 + f mod 4;
      d.tgt := ACC;
    end if;
    d.ok := true;
    case idx is
      when 16#00# to 16#03# => d.op := VU_ADD;  d.src := SRC_BC;
      when 16#04# to 16#07# => d.op := VU_SUB;  d.src := SRC_BC;
      when 16#08# to 16#0B# => d.op := VU_MADD; d.src := SRC_BC;
      when 16#0C# to 16#0F# => d.op := VU_MSUB; d.src := SRC_BC;
      when 16#18# to 16#1B# => d.op := VU_MUL;  d.src := SRC_BC;
      when 16#1C# => d.op := VU_MUL;  d.src := SRC_Q;
      when 16#1E# => d.op := VU_MUL;  d.src := SRC_I;
      when 16#20# => d.op := VU_ADD;  d.src := SRC_Q;
      when 16#21# => d.op := VU_MADD; d.src := SRC_Q;
      when 16#22# => d.op := VU_ADD;  d.src := SRC_I;
      when 16#23# => d.op := VU_MADD; d.src := SRC_I;
      when 16#24# => d.op := VU_SUB;  d.src := SRC_Q;
      when 16#25# => d.op := VU_MSUB; d.src := SRC_Q;
      when 16#26# => d.op := VU_SUB;  d.src := SRC_I;
      when 16#27# => d.op := VU_MSUB; d.src := SRC_I;
      when 16#28# => d.op := VU_ADD;
      when 16#29# => d.op := VU_MADD;
      when 16#2A# => d.op := VU_MUL;
      when 16#2C# => d.op := VU_SUB;
      when 16#2D# => d.op := VU_MSUB;
      when 16#2E# =>
        d.opm := true; d.dest := "1110";
        if f < 16#3C# then d.op := VU_MSUB; else d.op := VU_MUL; end if;
      when others => d.ok := false;
    end case;
    if f < 16#3C# then
      -- the table of the three-operand codes differs above 0x0F
      case f is
        when 16#10# to 16#13# => d.ok := true; d.op := VU_MAX;  d.src := SRC_BC; d.flags := '0';
        when 16#14# to 16#17# => d.ok := true; d.op := VU_MINI; d.src := SRC_BC; d.flags := '0';
        when 16#1D# => d.ok := true; d.op := VU_MAX;  d.src := SRC_I; d.flags := '0';
        when 16#1F# => d.ok := true; d.op := VU_MINI; d.src := SRC_I; d.flags := '0';
        when 16#2B# => d.ok := true; d.op := VU_MAX;  d.flags := '0';
        when 16#2F# => d.ok := true; d.op := VU_MINI; d.flags := '0';
        when others => null;
      end case;
    else
      case idx is
        when 16#10# to 16#17# =>                                               -- ITOF, FTOI
          d.ok := true; d.conv := true; d.tgt := d.ft; d.flags := '0'; d.src := SRC_Q;
          d.cto := idx >= 16#14#;
          case idx mod 4 is
            when 0 => d.cfr := 0;
            when 1 => d.cfr := 4;
            when 2 => d.cfr := 12;
            when others => d.cfr := 15;
          end case;
        when 16#1F# => d.ok := true; d.clip := true; d.tgt := 0; d.flags := '0';   -- CLIP fs.xyz, ft.w
        when 16#1D# => d.ok := true; d.op := VU_ABS; d.tgt := d.ft; d.flags := '0';
        when 16#2F# => d.ok := false;                                          -- NOP
        when others => null;
      end case;
    end if;
    d.uses_ft := d.src = SRC_VEC or d.src = SRC_BC;
    d.uses_acc := d.op = VU_MADD or d.op = VU_MSUB;
    return d;
  end function;

  signal dc : dec_t;
  signal haz, issue, issue_f : std_logic;
  signal f_fs, f_ft, f_acc, f_old : std_logic_vector(127 downto 0);
  signal f_op : std_logic_vector(2 downto 0);
  signal f_tacc : std_logic;
  signal f_dest : std_logic_vector(3 downto 0);
  signal r_v : std_logic;
  signal r_res : std_logic_vector(127 downto 0);
  signal r_mac : std_logic_vector(15 downto 0);
  signal e_ok : std_logic;
  signal e_mac : std_logic_vector(15 downto 0);
  type tl_t is array (1 to LAT) of natural range 0 to 32;
  signal tl : tl_t := (others => 0);
  signal fl : std_logic_vector(1 to LAT) := (others => '0');
  type dl_t is array (1 to LAT) of std_logic_vector(3 downto 0);
  signal dl : dl_t := (others => (others => '0'));
  signal vl : std_logic_vector(1 to LAT) := (others => '0');   -- LHAZ: stage k has a write of tl(k) with dl(k)
  signal unsup_q : std_logic := '0';
  -- conversion path (ITOF, FTOI): c1 operands, c2 result, then the delay to LAT
  signal c1_v, c1_to : std_logic := '0';
  signal c1_fr : natural range 0 to 15 := 0;
  signal c1_s, c1_old : std_logic_vector(127 downto 0) := (others => '0');
  signal c1_dest : std_logic_vector(3 downto 0) := (others => '0');
  type cres_t is array (2 to LAT) of std_logic_vector(127 downto 0);
  signal cres : cres_t := (others => (others => '0'));
  signal cv : std_logic_vector(2 to LAT) := (others => '0');
  type cmac_t is array (2 to LAT) of std_logic_vector(15 downto 0);
  signal cmac : cmac_t := (others => (others => '0'));      -- MAC bits of the result (no flag update, flags = 0)
  signal w_v : std_logic;
  signal w_res : std_logic_vector(127 downto 0);


  -- fp::from_fixed: v / 2^fr as a float, the magnitude cut off (from_double of the exact double)
  function itof (v : std_logic_vector(31 downto 0); fr : natural) return std_logic_vector is
    variable m : unsigned(31 downto 0);
    variable p : integer;
    variable f : unsigned(22 downto 0);
    variable x : unsigned(54 downto 0);
  begin
    if v = x"00000000" then return x"00000000"; end if;
    if v(31) = '1' then m := unsigned(not v) + 1; else m := unsigned(v); end if;
    p := 0;
    for k in 0 to 31 loop if m(k) = '1' then p := k; end if; end loop;
    x := shift_left(resize(m, 55), 54 - p);            -- the leading one at bit 54
    f := x(53 downto 31);
    return v(31) & std_logic_vector(to_unsigned(127 + p - fr, 8)) & std_logic_vector(f);
  end function;

  -- fp::to_fixed: integer part of x * 2^fr
  function ftoi (x : std_logic_vector(31 downto 0); fr : natural) return std_logic_vector is
    variable e, sh : integer;
    variable m, v : unsigned(31 downto 0);
  begin
    e := to_integer(unsigned(x(30 downto 23))) + fr;
    if e <= 126 or x(30 downto 23) = x"00" then return x"00000000"; end if;
    if e >= 158 then
      if x(31) = '1' then return x"80000000"; else return x"7FFFFFFF"; end if;
    end if;
    sh := e - 150;
    m := resize(unsigned('1' & x(22 downto 0)), 32);
    if sh >= 0 then v := shift_left(m, sh); else v := shift_right(m, -sh); end if;
    if x(31) = '1' then v := 0 - v; end if;
    return std_logic_vector(v);
  end function;

  function rd (r : rf_t; k : natural) return std_logic_vector is
  begin
    if k = 0 then return ONE_W; end if;
    return r(k);
  end function;

  -- LEAN: register k with the lanes of the write-back of this clock (bypass). Pure functions: a process (all) does not
  -- see the signals that an impure function reads.
  function rdb (r : rf_t; k : natural; wv : std_logic; wt : natural; wd : std_logic_vector(3 downto 0);
                wr : std_logic_vector(127 downto 0); byp : boolean) return std_logic_vector is
    variable v : std_logic_vector(127 downto 0);
  begin
    v := rd(r, k);
    if byp and wv = '1' and wt = k and k /= 0 then
      for l in 0 to 3 loop
        if wd(3 - l) = '1' then v(32 * l + 31 downto 32 * l) := wr(32 * l + 31 downto 32 * l); end if;
      end loop;
    end if;
    return v;
  end function;
begin
  dc <= decode(i_hi);

  p_haz : process (all)
    variable h : boolean;
    variable lw : natural range 0 to 31;
    variable ls, lt : std_logic_vector(3 downto 0);   -- lanes, bit l = lane l
  begin
    -- VF0 is a constant and ignores writes: it gives no hazard
    -- a source with a pending write waits, except for one write in its write-back (LEAN: bypass)
    h := dc.fs /= 0 and pend(dc.fs) /= 0 and
         not (LEAN_ON and pend(dc.fs) = 1 and w_v = '1' and tl(LAT) = dc.fs);
    if dc.uses_ft and dc.ft /= 0 and pend(dc.ft) /= 0 and
       not (LEAN_ON and pend(dc.ft) = 1 and w_v = '1' and tl(LAT) = dc.ft) then h := true; end if;
    if LHAZ and LEAN_ON then
      -- the lanes that the word reads (as p_rd). The stage LAT is in its write-back: the read has a bypass for it.
      for l in 0 to 3 loop ls(l) := dc.dest(3 - l); end loop;
      lt := ls;
      if dc.src = SRC_BC then lt := (others => '0'); lt(dc.bc) := '1'; end if;
      if dc.clip then ls := "0111"; lt := "1000"; end if;
      h := false;
      for k in 1 to LAT - 1 loop
        if vl(k) = '1' and tl(k) /= 0 then
          for l in 0 to 3 loop
            if dl(k)(3 - l) = '1' then
              if tl(k) = dc.fs and ls(l) = '1' then h := true; end if;
              if dc.uses_ft and tl(k) = dc.ft and lt(l) = '1' then h := true; end if;
            end if;
          end loop;
        end if;
      end loop;
    end if;
    if LEAN_ON then
      -- The target gives no hazard: the results come in the order of the issue and the write-back changes only the
      -- lanes of dest. vu_fmac reads ACC VU_LEAN_ACC clocks after the issue. The write-back of ACC (here) has a
      -- bypass to this read. Thus MADD and MSUB wait only until
      -- the last word that writes ACC issued VU_LEAN_ACC_D clocks before (acc_cnt is LAT one clock after the issue).
      if dc.uses_acc and acc_cnt > LAT + 1 - VU_LEAN_ACC_D then h := true; end if;
    else
      if dc.tgt /= 0 and pend(dc.tgt) /= 0 then h := true; end if;
      if dc.uses_acc and pend(ACC) /= 0 then h := true; end if;
    end if;
    if dc.src = SRC_Q and not dc.conv and i_q_busy = '1' then h := true; end if;
    -- a lower load writes a VF register in this clock (D7): the word waits if it reads or writes the register
    lw := to_integer(unsigned(i_ld_wait));
    if lw /= 0 and (dc.fs = lw or (dc.uses_ft and dc.ft = lw) or dc.tgt = lw) then
      h := true;
    end if;
    if h and dc.ok then haz <= '1'; else haz <= '0'; end if;
  end process;

  issue <= i_valid and not haz and not rst when dc.ok else '0';
  issue_f <= issue when not dc.clip and not dc.conv else '0';   -- CLIP, ITOF and FTOI do not go into vu_fmac

  -- CLIP (vu.hpp clip): lim = key(|ft.w|), bit 2 i: key(fs lane i) > lim, bit 2 i + 1: key < -lim.
  -- key flushes a denormal to 0, thus a lane with exponent 0 sets no bit.
  p_clip : process (all)
    variable s, t : std_logic_vector(127 downto 0);
    variable lim, m : unsigned(30 downto 0);
    variable f : std_logic_vector(5 downto 0);
  begin
    s := rdb(rf, dc.fs, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON); t := rdb(rf, dc.ft, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON);
    lim := unsigned(t(126 downto 96));
    if t(126 downto 119) = x"00" then lim := (others => '0'); end if;
    f := (others => '0');
    for i in 0 to 2 loop
      m := unsigned(s(32 * i + 30 downto 32 * i));
      if s(32 * i + 30 downto 32 * i + 23) /= x"00" and m > lim then
        if s(32 * i + 31) = '0' then f(2 * i) := '1'; else f(2 * i + 1) := '1'; end if;
      end if;
    end loop;
    o_clip_f <= f;
  end process;
  o_clip_v <= issue when dc.clip else '0';
  o_ready <= not haz and not rst;

  -- operands
  p_op : process (all)
    variable s, t, b : std_logic_vector(127 downto 0);
    variable x : std_logic_vector(31 downto 0);
  begin
    s := rdb(rf, dc.fs, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON);
    t := rdb(rf, dc.ft, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON);
    case dc.src is
      when SRC_BC  => x := t(32 * dc.bc + 31 downto 32 * dc.bc); b := x & x & x & x;
      when SRC_Q   => b := i_q & i_q & i_q & i_q;
      when SRC_I   => b := i_i & i_i & i_i & i_i;
      when SRC_VEC => b := t;
    end case;
    if dc.opm then
      -- lane x: fs.y * ft.z, lane y: fs.z * ft.x, lane z: fs.x * ft.y
      s := s(127 downto 96) & s(31 downto 0) & s(95 downto 64) & s(63 downto 32);
      b := t(127 downto 96) & t(63 downto 32) & t(31 downto 0) & t(95 downto 64);
    end if;
    f_fs <= s; f_ft <= b; f_acc <= rf(ACC); f_old <= rd(rf, dc.tgt);
    if LEAN_ON and w_v = '1' and tl(LAT) = ACC then
      for l in 0 to 3 loop
        if dl(LAT)(3 - l) = '1' then f_acc(32 * l + 31 downto 32 * l) <= w_res(32 * l + 31 downto 32 * l); end if;
      end loop;
    end if;
    f_op <= dc.op; f_dest <= dc.dest;
    if dc.tgt = ACC then f_tacc <= '1'; else f_tacc <= '0'; end if;
  end process;

  u_fmac : entity work.vu_fmac
    generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN_ON, LAT4 => LAT4, EMAC => EMAC)
    port map (clk => clk, i_valid => issue_f, i_op => f_op, i_dest => f_dest, i_fs => f_fs, i_ft => f_ft,
              i_acc => f_acc, i_tacc => f_tacc, i_acc_rf => accf, i_old => f_old, o_valid => r_v, o_res => r_res, o_mac => r_mac,
              o_emac_ok => e_ok, o_emac => e_mac);

  -- conversion path: the same latency as vu_fmac
  p_conv : process (clk)
    variable r : std_logic_vector(127 downto 0);
    variable x : std_logic_vector(31 downto 0);
    variable m : std_logic_vector(15 downto 0);
  begin
    if rising_edge(clk) then
      c1_v <= '0';
      if issue = '1' and dc.conv then c1_v <= '1'; end if;
      if dc.cto then c1_to <= '1'; else c1_to <= '0'; end if;
      c1_fr <= dc.cfr; c1_s <= rdb(rf, dc.fs, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON); c1_old <= rd(rf, dc.tgt); c1_dest <= dc.dest;
      m := (others => '0');
      for l in 0 to 3 loop
        if c1_to = '1' then x := ftoi(c1_s(32 * l + 31 downto 32 * l), c1_fr);
        else x := itof(c1_s(32 * l + 31 downto 32 * l), c1_fr); end if;
        if c1_dest(3 - l) = '1' then
          r(32 * l + 31 downto 32 * l) := x;
          if x(30 downto 23) = x"00" then m(3 - l) := '1'; end if;
          m(7 - l) := x(31);
          if x(30 downto 0) = "111" & x"FFFFFFF" then m(15 - l) := '1'; end if;
        else r(32 * l + 31 downto 32 * l) := c1_old(32 * l + 31 downto 32 * l); end if;
      end loop;
      cv(2) <= c1_v; cres(2) <= r; cmac(2) <= m;
      for k in 3 to LAT loop cv(k) <= cv(k - 1); cres(k) <= cres(k - 1); cmac(k) <= cmac(k - 1); end loop;
      if rst = '1' then c1_v <= '0'; cv <= (others => '0'); end if;
    end if;
  end process p_conv;
  w_v   <= r_v or cv(LAT);
  w_res <= cres(LAT) when cv(LAT) = '1' else r_res;

  p_seq : process (clk)
    variable p : pend_t;
  begin
    if rising_edge(clk) then
      tl(1) <= dc.tgt; fl(1) <= dc.flags; dl(1) <= dc.dest;
      for k in 2 to LAT loop tl(k) <= tl(k - 1); fl(k) <= fl(k - 1); dl(k) <= dl(k - 1); end loop;
      vl(1) <= issue_f or (issue and bool_sl(dc.conv));
      for k in 2 to LAT loop vl(k) <= vl(k - 1); end loop;
      if rst = '1' then vl <= (others => '0'); end if;
      p := pend;
      if issue_f = '1' or (issue = '1' and dc.conv) then p(dc.tgt) := p(dc.tgt) + 1; end if;
      if w_v = '1' then
        p(tl(LAT)) := p(tl(LAT)) - 1;
        if tl(LAT) /= 0 then
          for l in 0 to 3 loop
            if dl(LAT)(3 - l) = '1' then rf(tl(LAT))(32 * l + 31 downto 32 * l) <= w_res(32 * l + 31 downto 32 * l); end if;
            if dl(LAT)(3 - l) = '1' and tl(LAT) = ACC then accf(32 * l + 31 downto 32 * l) <= w_res(32 * l + 31 downto 32 * l); end if;
          end loop;
        end if;
      end if;
      pend <= p;
      if issue_f = '1' and dc.tgt = ACC then acc_cnt <= LAT;
      elsif acc_cnt /= 0 then acc_cnt <= acc_cnt - 1; end if;
      if i_lw_valid = '1' and i_lw_reg /= "00000" then
        for l in 0 to 3 loop
          if i_lw_dest(3 - l) = '1' then
            rf(to_integer(unsigned(i_lw_reg)))(32 * l + 31 downto 32 * l) <= i_lw_data(32 * l + 31 downto 32 * l);
          end if;
        end loop;
      end if;
      if i_ld_valid = '1' then
        for l in 0 to 3 loop
          if i_ld_lanes(l) = '1' then
            rf(to_integer(unsigned(i_ld_reg)))(32 * l + 31 downto 32 * l) <= i_ld_data(32 * l + 31 downto 32 * l);
            if to_integer(unsigned(i_ld_reg)) = ACC then
              accf(32 * l + 31 downto 32 * l) <= fixv(i_ld_data(32 * l + 31 downto 32 * l));
            end if;
          end if;
        end loop;
      end if;
      unsup_q <= '0';
      if i_valid = '1' and dc.unsup and haz = '0' then unsup_q <= '1'; end if;
      if rst = '1' then pend <= (others => 0); acc_cnt <= 0; end if;
    end if;
  end process;

  o_wb_valid <= w_v;
  o_wb_dest <= dl(LAT);

  -- V1: read lanes of the word at the input. Lane l of a mask m is bit 3 - l of dest (x is bit 3).
  p_rd : process (all)
    variable v : std_logic_vector(131 downto 0);
    variable ls, lt : std_logic_vector(3 downto 0);   -- lanes, bit l = lane l
  begin
    v := (others => '0');
    for l in 0 to 3 loop ls(l) := dc.dest(3 - l); end loop;
    lt := ls;
    if dc.src = SRC_BC then lt := (others => '0'); lt(dc.bc) := '1'; end if;
    if dc.clip then ls := "0111"; lt := "1000"; end if;
    if dc.ok then
      for l in 0 to 3 loop
        if ls(l) = '1' then v(4 * dc.fs + l) := '1'; end if;
        if lt(l) = '1' and (dc.clip or (dc.uses_ft and not dc.conv and dc.op /= VU_ABS)) then v(4 * dc.ft + l) := '1'; end if;
        if dc.uses_acc and ls(l) = '1' then v(128 + l) := '1'; end if;
      end loop;
    end if;
    v(3 downto 0) := "0000";                          -- VF0 is a constant
    o_rd_vf <= v;
    v := (others => '0');
    if dc.ok and not dc.clip and dc.tgt /= 0 then
      for l in 0 to 3 loop
        if dc.dest(3 - l) = '1' then v(4 * dc.tgt + l) := '1'; end if;
      end loop;
    end if;
    o_wr_vf <= v;
    if dc.ok and dc.src = SRC_Q and not dc.conv then o_rd_q <= '1'; else o_rd_q <= '0'; end if;
    if dc.ok and dc.src = SRC_I then o_rd_i <= '1'; else o_rd_i <= '0'; end if;
  end process p_rd;
  o_wb_reg <= std_logic_vector(to_unsigned(tl(LAT), 6));
  -- o_wb_data: the register after the write. The lanes that are not in dest come from the register file: with LEAN
  -- an earlier word can change them after the issue of this word.
  p_wbd : process (all)
    variable old : std_logic_vector(127 downto 0);
  begin
    old := rd(rf, tl(LAT));
    for l in 0 to 3 loop
      if dl(LAT)(3 - l) = '1' then o_wb_data(32 * l + 31 downto 32 * l) <= w_res(32 * l + 31 downto 32 * l);
      else o_wb_data(32 * l + 31 downto 32 * l) <= old(32 * l + 31 downto 32 * l); end if;
    end loop;
  end process;
  o_wb_mac <= cmac(LAT) when cv(LAT) = '1' else r_mac;
  o_wb_flags <= fl(LAT);
  -- EMAC: the word of the next write-back (stage LAT - 1). The conversion path has its MAC bits there already.
  o_ewb_mac <= cmac(LAT - 1) when cv(LAT - 1) = '1' else e_mac;
  o_ewb_ok <= '1' when EMAC and vl(LAT - 1) = '1' and fl(LAT - 1) = '1' and (cv(LAT - 1) = '1' or e_ok = '1') else '0';
  o_unsup <= unsup_q;
  o_iss_flags <= issue_f and dc.flags;

  g_npz : if not POISON generate
    o_pvf_s <= "0000"; o_pvf_t <= "0000"; o_pfl_v <= '0'; o_pfl <= "0000"; o_pclip_v <= '0'; o_pclip <= '0';
    o_pz_vf <= '0'; o_sr_vf <= (others => '0'); o_sr_sg <= (others => '0');
  end generate g_npz;
  g_pz : if POISON generate
    type pv_t is array (0 to 32) of std_logic_vector(3 downto 0);
    signal pvf : pv_t := (others => "0000");
    signal upin : std_logic_vector(3 downto 0);
    signal upclip : std_logic;
    -- the poison of the lanes of a register: its bits, or a read of an old value. VF0 is a constant.
    function pr (p : pv_t; inh : std_logic_vector(131 downto 0); r : natural) return std_logic_vector is
    begin
      if r = 0 then return "0000"; end if;
      return p(r) or inh(4 * r + 3 downto 4 * r);
    end function;
  begin
    p_pin : process (all)
      variable a, b, c, pin : std_logic_vector(3 downto 0);
      variable anyv : std_logic;
      variable s, t : std_logic_vector(127 downto 0);
      variable x : std_logic_vector(31 downto 0);
      variable lb : natural range 0 to 3;
      variable bp, bz, ap, az, ai, bi : std_logic;
      variable sr, sg : std_logic_vector(131 downto 0);
    begin
      a := pr(pvf, i_inh, dc.fs); b := pr(pvf, i_inh, dc.ft); c := pr(pvf, i_inh, ACC);
      pin := a;
      if dc.uses_ft and not dc.conv and dc.op /= VU_ABS then
        if dc.src = SRC_BC then pin := pin or (3 downto 0 => b(dc.bc)); else pin := pin or b; end if;
      end if;
      if dc.uses_acc then pin := pin or c; end if;
      if dc.src = SRC_Q and not dc.conv and i_pq = '1' then pin := "1111"; end if;
      if dc.src = SRC_I and i_pi = '1' then pin := "1111"; end if;
      if dc.opm then
        anyv := a(0) or a(1) or a(2) or b(0) or b(1) or b(2);
        if dc.uses_acc then anyv := anyv or c(0) or c(1) or c(2); end if;
        pin := '0' & anyv & anyv & anyv;
      end if;
      -- sign read: a product with a zero that has no poison (see o_sr_vf)
      sr := (others => '0'); sg := (others => '0');
      if dc.ok and dc.op = VU_MUL and not dc.opm and not dc.conv and not dc.clip then
        s := rdb(rf, dc.fs, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON);
        t := rdb(rf, dc.ft, w_v, tl(LAT), dl(LAT), w_res, LEAN_ON);
        for l in 0 to 3 loop
          if dc.dest(3 - l) = '1' then
            lb := l;
            if dc.src = SRC_BC then lb := dc.bc; end if;
            -- the second operand: its poison, its zero test, a lane of i_inh without an own poison
            case dc.src is
              when SRC_Q  => bp := i_pq; x := i_q; bi := '0';
              when SRC_I  => bp := i_pi; x := i_i; bi := '0';
              when others =>
                bp := b(lb); x := t(32 * lb + 31 downto 32 * lb);
                bi := '0';
                if dc.ft /= 0 and i_inh(4 * dc.ft + lb) = '1' and pvf(dc.ft)(lb) = '0' then bi := '1'; end if;
            end case;
            bz := '0';
            if x(30 downto 23) = x"00" then bz := '1'; end if;
            ap := a(l); az := '0'; ai := '0';
            if s(32 * l + 30 downto 32 * l + 23) = x"00" then az := '1'; end if;
            if dc.fs /= 0 and i_inh(4 * dc.fs + l) = '1' and pvf(dc.fs)(l) = '0' then ai := '1'; end if;
            if ai = '1' and bp = '0' and bz = '1' then
              pin(l) := '0'; sr(4 * dc.fs + l) := '1'; sg(4 * dc.fs + l) := s(32 * l + 31);
            elsif bi = '1' and ap = '0' and az = '1' then
              pin(l) := '0'; sr(4 * dc.ft + lb) := '1'; sg(4 * dc.ft + lb) := x(31);
            end if;
          end if;
        end loop;
      end if;
      o_sr_vf <= sr; o_sr_sg <= sg;
      upin <= pin;
      upclip <= a(0) or a(1) or a(2) or b(3);
      o_pvf_s <= pr(pvf, i_inh, to_integer(unsigned(i_lr_s)));
      o_pvf_t <= pr(pvf, i_inh, to_integer(unsigned(i_lr_t)));
      anyv := '0';
      for r in 1 to 32 loop
        if pvf(r) /= "0000" then anyv := '1'; end if;
      end loop;
      o_pz_vf <= anyv;
    end process p_pin;
    o_pfl_v <= issue_f and dc.flags;
    p_pfl : process (all)
    begin
      for l in 0 to 3 loop o_pfl(l) <= upin(l) and dc.dest(3 - l); end loop;
    end process p_pfl;
    o_pclip_v <= issue when dc.clip else '0';
    o_pclip   <= upclip;
    p_pzs : process (clk)
      variable lr : natural range 0 to 31;
      variable up_w : std_logic_vector(3 downto 0);
    begin
      if rising_edge(clk) then
        up_w := "0000";
        if issue = '1' and not dc.clip and dc.tgt /= 0 then
          for l in 0 to 3 loop
            if dc.dest(3 - l) = '1' then pvf(dc.tgt)(l) <= upin(l); up_w(l) := '1'; end if;
          end loop;
        end if;
        lr := to_integer(unsigned(i_lpw_reg));
        if i_lpw_v = '1' and lr /= 0 then
          for l in 0 to 3 loop
            if i_lpw_dest(3 - l) = '1' then
              if issue = '1' and not dc.clip and dc.tgt = lr and up_w(l) = '1' then
                pvf(lr)(l) <= upin(l) or i_lpw_p(l);            -- the two words write the lane
              else
                pvf(lr)(l) <= i_lpw_p(l);
              end if;
            end if;
          end loop;
        end if;
        if i_pz_clr = '1' or rst = '1' then pvf <= (others => "0000"); end if;
      end if;
    end process p_pzs;
  end generate g_pz;
  o_lr_s <= rdb(rf, to_integer(unsigned(i_lr_s)), w_v, tl(LAT), dl(LAT), w_res, LEAN_ON and LBYP);
  o_lr_t <= rdb(rf, to_integer(unsigned(i_lr_t)), w_v, tl(LAT), dl(LAT), w_res, LEAN_ON and LBYP);
  p_pend_l : process (all)
    variable v : std_logic_vector(131 downto 0);
    variable last : natural;
  begin
    v := (others => '0');
    if LEAN_ON and LBYP then last := LAT - 1; else last := LAT; end if;
    if LHAZ then
      for k in 1 to last loop
        if vl(k) = '1' and tl(k) /= 0 then
          for l in 0 to 3 loop
            if dl(k)(3 - l) = '1' then v(4 * tl(k) + l) := '1'; end if;
          end loop;
        end if;
      end loop;
    end if;
    o_pend_l <= v;
  end process;
  p_stage : process (all)
    variable last : natural;
  begin
    o_stage <= (others => '0');
    if LEAN_ON and LBYP then last := LAT - 1; else last := LAT; end if;
    if LHAZ and LAT <= 8 then
      for k in 1 to last loop
        o_stage(11 * (k - 1) + 10) <= vl(k);
        o_stage(11 * (k - 1) + 9 downto 11 * (k - 1) + 4) <= std_logic_vector(to_unsigned(tl(k), 6));
        for l in 0 to 3 loop o_stage(11 * (k - 1) + l) <= dl(k)(3 - l); end loop;
      end loop;
    end if;
  end process;
  g_pend : for k in 0 to 32 generate
    o_pend(k) <= '1' when pend(k) /= 0 and k /= 0 and
                          not (LEAN_ON and LBYP and pend(k) = 1 and w_v = '1' and tl(LAT) = k) else '0';
  end generate;
  p_idle : process (all)
    variable b : boolean;
  begin
    b := false;
    for k in 0 to 32 loop if pend(k) /= 0 then b := true; end if; end loop;
    if b then o_idle <= '0'; else o_idle <= '1'; end if;
  end process;
end architecture rtl;
