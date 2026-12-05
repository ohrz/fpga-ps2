-------------------------------------------------------------------------------
-- Title      : VU1 flag pipeline: cycle model, MAC, status and clip flags (PLAN_PERFORMANCE)
-- File       : vu_flags.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Gives the MAC, status and clip flags that a lower word sees. The rules are the rules of
-- run_reference in runtime/src/vu_micro.cpp and of FlagPipe, vf_use, issue_cycle and pipe_step in
-- runtime/include/ps2/vu_ops.hpp (ps2-native-recomp).
--
-- Cycle model: the unit counts the cycle t of the VU for each pair, not the clocks of the FPGA.
--   The state is the number of cycles until a result is ready: 4 lanes of VF1 .. VF31, VI1 .. VI15
--   (ILW, ILWR) and Q (DIV, SQRT 7, RSQRT 13). For a pair (i_go = 1): wait = the largest state of the
--   lanes and VI registers that the pair reads, and of Q for WAITQ and the divide words. The pair
--   issues at t + max(1, wait). Then each state goes down by that step. The lanes that the pair
--   writes get 4, the VI register of an ILW or ILWR gets 4, a divide sets Q to its latency.
--   At i_start: t = 16 and all states are 0 (FlagPipe::start).
--   Implementation (D6 of PLAN_PERFORMANCE): each state is a thermometer code (bit j = 1: the state is j + 1 or
--   more). The decode register has a mask of the 128 lanes that the pair reads and a mask of the lanes that it
--   writes. Thus the wait is an OR of the masked codes, and the step is a shift of each code.
-- Flag history: two rings of 8 entries (MAC with status, and clip) with the cycle of each entry.
--   A lower word in the pair at cycle t sees the newest entry with ts + 4 <= t, else the oldest
--   entry (FlagPipe::mac_slot, clip). o_mac, o_status and o_clip are these values for the pair at
--   the input (the cycle of the pair is t_new). They come from a register: o_look_ok = 1 when they are
--   valid (two clocks after the pair came to the input: one register for the cycle of the pair, one register for
--   the values). The events that did not execute must not change the result of the lookup (D3 of
--   PLAN_PERFORMANCE): no FSSET or FCSET waits (their entries have ts - 4), each waiting event has ts + 4 > t (its
--   entries are too new), and the entry that the lookup found stays in the ring (its age plus the number of the
--   waiting events is 8 or less). Without a waiting event the lookup is always valid.
--   The decode of the pair (use_of) is a register also: vu1_core gives the next pair on i_nx_* one clock
--   before it comes to the input.
--   FAST (K249): two shorter ways for a lower word that reads the flags.
--     1. Most pairs have the step 1, thus their cycle is t + 1. The register t_p1 has this cycle before the pair comes
--        to the input. In the first clock of the pair at the input the lookup uses t_p1. If the step is 1, the values
--        are valid one clock after the pair came to the input, not two.
--     2. An event with upper flags uses the MAC of the write-back in the clock of the write-back, if no older MAC
--        waits. Without FAST the MAC goes through the FIFO wq first (one clock).
--     3. The first waiting event executes, the pair at the input sees its entries (ts + 4 <= the cycle of the pair),
--        and each later event is too new for the pair: the values of the event go into the output registers in the
--        same clock. They are the values that the lookup of the next clock finds (the newest entries of the rings).
--        Not for an event with FSSET or FCSET (their entries have ts - 4).
--     4. A pair without upper flags, CLIP, FSSET and FCSET makes no event.
--   LNEXT (K281, needs FAST): no wait clock for most lower words that read the flags.
--     1. Early MAC: i_ewb_mac has the MAC of the next write-back with flags one clock before i_wb_mac (i_ewb_ok, EMAC of
--        vu_upper). If the FIFO wq is empty and no write-back with flags comes in this clock, the first event uses
--        it. The write-back of the next clock then does not go into wq (skip).
--     2. Look-ahead: in the clock in which the next pair comes (i_go and i_nx_ld), the unit finds the flags for the
--        cycle t + 2. That is the cycle of the next pair when the pair of this clock and the next pair have the step 1.
--        The step of the next pair is 1 if it reads no lane, VI register or Q with a state of 3 or more, and no lane or
--        VI register that the pair of this clock writes. The values go to the output registers with o_look_ok = 1 if:
--        no FSSET or FCSET waits or issues, each event that waits after this clock has ts + 4 > t + 2, and the found
--        entries stay in the rings (age plus the number of the waiting events is 8 or less). The entry of the event that
--        executes in this clock counts. Thus the pair can issue in its first clock at the input.
--     3. Two events in one clock: if no FSSET or FCSET waits, the events of CLIP use only the clip ring and the other
--        events only the MAC ring and the status. Thus the second event of the FIFO also executes if it is of the
--        other kind (and has a MAC if it needs one). A late MAC (MADD, MSUB) then does not delay the later events.
-- Events: vu_upper writes its results some clocks after the issue. Thus each pair puts an event
--   into a FIFO one clock after its issue: the cycle, "the upper result sets the flags", FSSET,
--   FCSET and the status bits 5 .. 4 (i_stat_d of vu_lower after the lower word). The unit executes
--   the events in order, as run_reference after the lower word of a pair:
--     1. FCSET: clip = imm24, a clip entry with ts = t - 4.
--     2. upper flags (needs the MAC of the next write-back with flags): mac = MAC. The status:
--        bits 3 .. 0 from the MAC, bits 9 .. 6 or the bits 3 .. 0, bits 5 .. 4 of the event.
--        A MAC entry with ts = t.
--     3. FSSET: status = status(5 .. 0) or imm12(11 .. 6), a MAC entry with ts = t - 4.
--     4. CLIP (i_clip_v, i_clip_f of vu_upper at the issue): clip = (clip before step 1) * 64 + the
--        6 bits, mod 2**24. A clip entry with ts = t.
--   o_busy = 1 while an event waits (vu1_core: o_done waits for o_busy = 0).
-- o_cur_*: the registers mac, status (bits 5 .. 4 from i_stat_d), clip after all events.
-- Host port: i_h_*_we writes mac, status or clip from i_h_wd (only while vu1_core does not run).
-- o_own (V1, vu1_dual): which parts of o_mac, o_status and o_clip come from the words of this program (after
-- i_start). Bit 0: the MAC flags and the status bits 3 .. 0. Bit 1: the status bits 11 .. 6 (only after FSSET).
-- Bit 2: the status bits 5 .. 4 (after a divide word). Bits 5 .. 3: the number k of own CLIP results in o_clip
-- (0 .. 4, the bits 6 * k - 1 .. 0 are own. FCSET gives 4).
-- i_fold_we (V1, vu1_dual): the flags of the program before are now known (i_fold_d: clip 51 .. 28, status 27 .. 16,
-- MAC 15 .. 0). The unit puts them into the parts of the registers and of the ring entries that are not own. The
-- sticky status bits 9 .. 6 are the bits of i_fold_d or the own MAC bits since the start. o_dvo = 1: a divide word
-- of this program issued (vu_lower has its own status bits 5 .. 4).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu_flags is
  generic (
    EDEPTH : positive := 16;          -- events
    FAST   : boolean := false;        -- K249: lookup with t + 1 in the first clock, MAC of the write-back at once
    LNEXT  : boolean := false         -- K281 (needs FAST): early MAC and the lookup for the next pair
  );
  port (
    clk, rst     : in  std_logic;
    i_start      : in  std_logic;
    -- the pair at the issue
    i_go         : in  std_logic;
    -- the pair that is at the input after the next clock edge, if i_nx_ld = 1 (decode register)
    i_nx_ld      : in  std_logic;
    i_nx_hi, i_nx_lo : in std_logic_vector(31 downto 0);
    i_hi, i_lo   : in  std_logic_vector(31 downto 0);
    i_up_flags   : in  std_logic;     -- vu_upper o_iss_flags
    i_clip_v     : in  std_logic := '0';                        -- vu_upper o_clip_v (CLIP issues)
    i_clip_f     : in  std_logic_vector(5 downto 0) := (others => '0');
    o_full       : out std_logic;     -- no room for an event: vu1_core must not issue
    -- write-back of vu_upper
    i_wb_valid   : in  std_logic;
    i_wb_flags   : in  std_logic;
    i_wb_mac     : in  std_logic_vector(15 downto 0);
    i_stat_d     : in  std_logic_vector(1 downto 0);
    -- LNEXT: the MAC of the write-back with flags of the next clock (EMAC of vu_upper)
    i_ewb_ok     : in  std_logic := '0';
    i_ewb_mac    : in  std_logic_vector(15 downto 0) := (others => '0');
    -- flags that the pair at the input sees
    o_mac        : out std_logic_vector(15 downto 0);
    o_status     : out std_logic_vector(11 downto 0);
    o_clip       : out std_logic_vector(23 downto 0);
    o_look_ok    : out std_logic;     -- o_mac, o_status and o_clip are the values for the pair at the input
    o_own        : out std_logic_vector(5 downto 0);
    i_fold_we    : in  std_logic := '0';
    i_fold_d     : in  std_logic_vector(51 downto 0) := (others => '0');
    o_dvo        : out std_logic;
    o_busy       : out std_logic;
    -- registers
    o_cur_mac    : out std_logic_vector(15 downto 0);
    o_cur_status : out std_logic_vector(11 downto 0);
    o_cur_clip   : out std_logic_vector(23 downto 0);
    o_t          : out std_logic_vector(31 downto 0);
    i_h_mac_we, i_h_status_we, i_h_clip_we : in std_logic := '0';
    i_h_wd       : in  std_logic_vector(31 downto 0) := (others => '0')
  );
end entity vu_flags;

architecture rtl of vu_flags is
  -- what a pair reads and writes (vf_use)
  type use_t is record
    r_reg  : std_logic_vector(19 downto 0);    -- 4 registers of 5 bits (0: none)
    r_msk  : std_logic_vector(15 downto 0);    -- their lane masks (bit 3: lane x)
    w_reg  : std_logic_vector(9 downto 0);     -- 2 registers
    w_msk  : std_logic_vector(7 downto 0);
    vi_rd  : std_logic_vector(15 downto 0);
    vi_ld  : natural range 0 to 15;
    q_wait : boolean;
    q_set  : natural range 0 to 13;
  end record;

  function use_of (lo, hi : std_logic_vector(31 downto 0)) return use_t is
    variable u : use_t;
    variable nr, nw : natural range 0 to 4;
    variable dest, ldest, fsf, ftf, bc : std_logic_vector(3 downto 0);
    variable ft, fs, fd, lft, lfs : std_logic_vector(4 downto 0);
    variable funct, idx, major, lfun, lidx : natural;
    variable it, is_i : natural range 0 to 15;
    procedure rd (r : std_logic_vector(4 downto 0); m : std_logic_vector(3 downto 0)) is
    begin
      u.r_reg(5 * nr + 4 downto 5 * nr) := r; u.r_msk(4 * nr + 3 downto 4 * nr) := m; nr := nr + 1;
    end procedure;
    procedure wr (r : std_logic_vector(4 downto 0); m : std_logic_vector(3 downto 0)) is
    begin
      u.w_reg(5 * nw + 4 downto 5 * nw) := r; u.w_msk(4 * nw + 3 downto 4 * nw) := m; nw := nw + 1;
    end procedure;
    procedure rvi (r : natural) is
    begin
      if r /= 0 then u.vi_rd(r) := '1'; end if;
    end procedure;
    function bit8 (n : std_logic_vector(1 downto 0)) return std_logic_vector is
    begin
      case n is
        when "00" => return "1000";
        when "01" => return "0100";
        when "10" => return "0010";
        when others => return "0001";
      end case;
    end function;
  begin
    u := ((others => '0'), (others => '0'), (others => '0'), (others => '0'), (others => '0'), 0, false, 0);
    nr := 0; nw := 0;
    dest := hi(24 downto 21); ft := hi(20 downto 16); fs := hi(15 downto 11); fd := hi(10 downto 6);
    bc := bit8(hi(1 downto 0)); funct := to_integer(unsigned(hi(5 downto 0)));
    if funct < 16#3C# then
      if funct < 16#1C# then rd(fs, dest); rd(ft, bc);
      elsif funct < 16#28# then rd(fs, dest);
      elsif funct = 16#2E# then rd(fs, "1110"); rd(ft, "1110");
      else rd(fs, dest); rd(ft, dest);
      end if;
      if funct = 16#2E# then wr(fd, "1110"); else wr(fd, dest); end if;
    else
      idx := to_integer(unsigned(fd)) * 4 + (funct mod 4);
      if idx < 16#10# or (idx >= 16#18# and idx < 16#1C#) then rd(fs, dest); rd(ft, bc);
      elsif idx < 16#18# or idx = 16#1D# then rd(fs, dest); wr(ft, dest);
      elsif idx = 16#1F# then rd(fs, "1110"); rd(ft, "0001");
      elsif idx < 16#28# then rd(fs, dest);
      elsif idx = 16#2E# then rd(fs, "1110"); rd(ft, "1110");
      elsif idx < 16#2F# then rd(fs, dest); rd(ft, dest);
      end if;
    end if;
    if hi(31) = '1' then return u; end if;
    ldest := lo(24 downto 21); lft := lo(20 downto 16); lfs := lo(15 downto 11);
    fsf := bit8(lo(22 downto 21)); ftf := bit8(lo(24 downto 23));
    it := to_integer(unsigned(lo(19 downto 16))); is_i := to_integer(unsigned(lo(14 downto 11)));
    major := to_integer(unsigned(lo(31 downto 25)));
    lfun := to_integer(unsigned(lo(5 downto 0)));
    lidx := to_integer(unsigned(lo(10 downto 6))) * 4 + (lfun mod 4);
    case major is
      when 16#00# | 16#08# | 16#09# | 16#18# | 16#1A# | 16#1B# | 16#24# | 16#25# | 16#2C# to 16#2F# => rvi(is_i);
      when others => null;
    end case;
    if major = 16#01# then rvi(it); end if;
    if major = 16#04# or major = 16#05# or major = 16#28# or major = 16#29# then rvi(is_i); end if;
    if major = 16#05# or major = 16#28# or major = 16#29# then rvi(it); end if;
    if major = 16#04# then u.vi_ld := it; end if;
    if major = 16#40# and lo(5 downto 2) /= "1111" then
      if lfun = 16#30# or lfun = 16#31# or lfun = 16#32# or lfun = 16#34# or lfun = 16#35# then rvi(is_i); end if;
      if lfun = 16#30# or lfun = 16#31# or lfun = 16#34# or lfun = 16#35# then rvi(it); end if;
    end if;
    if major = 16#40# and lo(5 downto 2) = "1111" then
      case lidx is
        when 16#34# | 16#36# | 16#3D# | 16#3E# | 16#3F# | 16#6C# => rvi(is_i);
        when others => null;
      end case;
      if lidx = 16#35# or lidx = 16#37# or lidx = 16#3F# then rvi(it); end if;
      if lidx = 16#3E# then u.vi_ld := it; end if;
    end if;
    if major = 16#00# then wr(lft, ldest);
    elsif major = 16#01# then rd(lfs, ldest);
    elsif major = 16#40# and lo(5 downto 2) = "1111" then
      case lidx is
        when 16#30# => rd(lfs, ldest); wr(lft, ldest);
        when 16#31# => rd(lfs, ldest(0) & ldest(3 downto 1)); wr(lft, ldest);
        when 16#34# | 16#36# | 16#3D# | 16#40# | 16#41# | 16#64# => wr(lft, ldest);
        when 16#35# | 16#37# => rd(lfs, ldest);
        when 16#38# | 16#3A# => rd(lfs, fsf); rd(lft, ftf);
        when 16#39# => rd(lft, ftf);
        when 16#3C# | 16#42# | 16#43# => rd(lfs, fsf);
        when others => if lidx >= 16#70# then rd(lfs, "1111"); end if;
      end case;
      if lidx = 16#38# or lidx = 16#39# then u.q_set := 7; elsif lidx = 16#3A# then u.q_set := 13; end if;
      if u.q_set /= 0 or lidx = 16#3B# then u.q_wait := true; end if;
    end if;
    return u;
  end function;

  -- states as thermometer codes: bit j = 1 if the state is j + 1 or more
  type rem_t is array (0 to 127) of std_logic_vector(3 downto 0);
  type vrem_t is array (0 to 15) of std_logic_vector(3 downto 0);
  signal lrem : rem_t := (others => (others => '0'));
  signal vrem : vrem_t := (others => (others => '0'));
  signal qrem : std_logic_vector(12 downto 0) := (others => '0');
  signal t    : unsigned(31 downto 0) := to_unsigned(16, 32);
  signal step : natural range 1 to 14;
  signal s_eq : std_logic_vector(13 downto 1);         -- one-hot: step = k
  -- lane masks of the pair at the input (bit 4 * r + l: lane l of VF r, l = 0 is x)
  signal us_rm, us_wm : std_logic_vector(127 downto 0) := (others => '0');

  function lane_mask (regs : std_logic_vector; msks : std_logic_vector; n : natural) return std_logic_vector is
    variable m : std_logic_vector(127 downto 0) := (others => '0');
    variable r : natural range 0 to 31;
  begin
    for k in 0 to n - 1 loop
      r := to_integer(unsigned(regs(regs'low + 5 * k + 4 downto regs'low + 5 * k)));
      for l in 0 to 3 loop
        if r /= 0 and msks(msks'low + 4 * k + 3 - l) = '1' then m(4 * r + l) := '1'; end if;
      end loop;
    end loop;
    return m;
  end function;

  -- the state after a step: bit j of the result = bit j + step of the code
  function shift_th (th : std_logic_vector; eq : std_logic_vector(13 downto 1)) return std_logic_vector is
    variable r : std_logic_vector(th'length - 1 downto 0) := (others => '0');
    variable x : std_logic_vector(th'length - 1 downto 0);
  begin
    x := th;
    for j in 0 to th'length - 1 loop
      for k in 1 to 13 loop
        if j + k <= th'length - 1 then r(j) := r(j) or (eq(k) and x(j + k)); end if;
      end loop;
    end loop;
    return r;
  end function;
  signal t_new : unsigned(31 downto 0);
  signal t_look : unsigned(31 downto 0) := (others => '0');   -- register: t_new of the pair at the input
  signal ok1 : std_logic := '0';
  -- FAST: t + 1 (the cycle of a pair with the step 1), the first clock of a pair at the input, the cycle of the lookup
  signal t_p1 : unsigned(31 downto 0) := to_unsigned(17, 32);
  signal first, step1 : std_logic := '0';
  signal t_use : unsigned(31 downto 0);
  -- FAST: the event that executes in this clock goes to the output registers
  signal fw : std_logic;
  signal fw_mac : std_logic_vector(15 downto 0);
  signal fw_st : std_logic_vector(11 downto 0);
  signal fw_own : std_logic_vector(5 downto 0);
  signal fw_clip : std_logic_vector(23 downto 0);
  signal us   : use_t;                            -- register: the decode of the pair at the input
  signal l_mac : std_logic_vector(15 downto 0);
  signal l_status : std_logic_vector(11 downto 0);
  signal l_clip : std_logic_vector(23 downto 0);
  signal busy : std_logic;
  signal set_n : natural range 0 to EDEPTH + 1 := 0;    -- waiting events with FSSET or FCSET
  signal age_m, age_c : natural range 0 to 8;          -- age of the entry that the lookup found (1: newest, 0: none)
  signal e_ok : std_logic;                               -- the waiting events do not change the lookup

  -- flag rings
  type ts8_t is array (0 to 7) of unsigned(31 downto 0);
  type m8_t is array (0 to 7) of std_logic_vector(15 downto 0);
  type s8_t is array (0 to 7) of std_logic_vector(11 downto 0);
  type c8_t is array (0 to 7) of std_logic_vector(23 downto 0);
  signal mts, cts : ts8_t := (others => (others => '0'));
  signal mv : m8_t := (others => (others => '0'));
  signal sv : s8_t := (others => (others => '0'));
  signal cv : c8_t := (others => (others => '0'));
  signal mh, ch : unsigned(2 downto 0) := (others => '0');
  signal c_mac : std_logic_vector(15 downto 0) := (others => '0');
  signal c_st  : std_logic_vector(11 downto 0) := (others => '0');   -- bits 5 .. 4 are not used
  signal c_clip : std_logic_vector(23 downto 0) := (others => '0');

  -- events
  type ev_t is record
    ts    : unsigned(31 downto 0);
    upf   : std_logic;
    fss_v : std_logic;
    fss   : std_logic_vector(5 downto 0);       -- imm12 bits 11 .. 6
    fcs_v : std_logic;
    fcs   : std_logic_vector(23 downto 0);
    d54   : std_logic_vector(1 downto 0);
    clp_v : std_logic;
    clp   : std_logic_vector(5 downto 0);
    dv    : std_logic;                          -- a divide word of this program issued before
  end record;
  constant EV0 : ev_t := ((others => '0'), '0', '0', (others => '0'), '0', (others => '0'), "00", '0', (others => '0'), '0');
  -- own parts (see o_own): of each ring entry and of the registers
  type k8_t is array (0 to 7) of natural range 0 to 4;
  signal mo, sto, dve : std_logic_vector(0 to 7) := (others => '0');
  signal ckk : k8_t := (others => 0);
  signal c_mo, c_so, dvo : std_logic := '0';
  type n8_t is array (0 to 7) of std_logic_vector(3 downto 0);
  signal sor : n8_t := (others => "0000");                -- own MAC bits for the sticky bits 9 .. 6
  signal c_sor : std_logic_vector(3 downto 0) := "0000";
  signal c_ck : natural range 0 to 4 := 0;
  signal l_own : std_logic_vector(5 downto 0);
  type evq_t is array (0 to EDEPTH - 1) of ev_t;
  signal evq : evq_t := (others => EV0);
  signal e_wp, e_rp : natural range 0 to EDEPTH - 1 := 0;
  signal e_n : natural range 0 to EDEPTH := 0;
  signal ev_r : ev_t := EV0;                      -- the event of the last clock (d54 comes now)
  signal ev_v : std_logic := '0';
  -- MAC values of the write-backs with flags that wait for their event
  type wq_t is array (0 to EDEPTH - 1) of std_logic_vector(15 downto 0);
  signal wq : wq_t := (others => (others => '0'));
  signal w_wp, w_rp : natural range 0 to EDEPTH - 1 := 0;
  signal w_n : natural range 0 to EDEPTH := 0;
  -- the MAC for the first event: wq, the write-back of this clock, or (LNEXT) the early MAC
  signal skip : std_logic := '0';                 -- LNEXT: the write-back with flags of this clock was used early
  signal wbf_now, mac_av, ex_now, use_e : std_logic;
  signal ex2, up_now : std_logic;                 -- LNEXT 3: the second event executes, an event uses a MAC now
  signal mac_sel : std_logic_vector(15 downto 0);
  -- LNEXT: the lookup for the next pair
  signal nx_u : use_t;
  signal hot : std_logic_vector(127 downto 0);    -- LNEXT 2: lanes that give a step of more than 1 to the next pair
  signal np_ok : std_logic;
  signal np_mac : std_logic_vector(15 downto 0);
  signal np_st : std_logic_vector(11 downto 0);
  signal np_clip : std_logic_vector(23 downto 0);
  signal np_own : std_logic_vector(5 downto 0);
begin
  wbf_now <= i_wb_valid and i_wb_flags and not skip;
  mac_sel <= wq(w_rp) when w_n > 0 else i_wb_mac when wbf_now = '1' else i_ewb_mac;
  mac_av <= '1' when w_n > 0 or (FAST and wbf_now = '1') or (LNEXT and i_ewb_ok = '1') else '0';
  ex_now <= '1' when e_n > 0 and (evq(e_rp).upf = '0' or mac_av = '1') else '0';
  -- LNEXT 3: the first event and the second event are of different kinds (CLIP or upper flags)
  ex2 <= '1' when LNEXT and ex_now = '1' and e_n > 1 and set_n = 0 and
                  ((evq(e_rp).upf = '1' and evq((e_rp + 1) mod EDEPTH).clp_v = '1') or
                   (evq(e_rp).clp_v = '1' and evq((e_rp + 1) mod EDEPTH).upf = '1' and mac_av = '1')) else '0';
  up_now <= '1' when ex_now = '1' and (evq(e_rp).upf = '1' or (ex2 = '1' and evq((e_rp + 1) mod EDEPTH).upf = '1')) else '0';
  use_e <= '1' when LNEXT and up_now = '1' and w_n = 0 and wbf_now = '0' else '0';
  nx_u <= use_of(i_nx_lo, i_nx_hi);
  g_hot : for k in 0 to 127 generate
    hot(k) <= us_wm(k) or lrem(k)(2);
  end generate;


  -- wait = the largest state that the pair reads: an OR of the thermometer codes. step = max(1, wait).
  p_step : process (all)
    variable w : std_logic_vector(12 downto 0);
    variable n : natural range 1 to 14;
  begin
    w := (others => '0');
    for i in 0 to 127 loop
      if us_rm(i) = '1' then w(3 downto 0) := w(3 downto 0) or lrem(i); end if;
    end loop;
    for k in 1 to 15 loop
      if us.vi_rd(k) = '1' then w(3 downto 0) := w(3 downto 0) or vrem(k); end if;
    end loop;
    if us.q_wait then w := w or qrem; end if;
    w(0) := '1';
    n := 1;
    for j in 1 to 12 loop
      if w(j) = '1' then n := j + 1; end if;
    end loop;
    step <= n;
    step1 <= not w(1);                    -- thermometer codes: no bit 1 means that no higher bit is set
    for k in 1 to 13 loop
      if w(k - 1) = '1' and (k = 13 or w(k mod 13) = '0') then s_eq(k) <= '1'; else s_eq(k) <= '0'; end if;
    end loop;
  end process;
  t_new <= t + step;
  t_use <= t_p1 when FAST and first = '1' else t_look;
  o_t <= std_logic_vector(t);

  -- flags that the pair at cycle t_new sees
  p_look : process (all)
    variable i : natural range 0 to 7;
    variable fm, fc : boolean;
  begin
    i := to_integer(mh); fm := false;
    l_mac <= mv(i); l_status <= sv(i);           -- (mh - 8) mod 8 = mh: the oldest entry
    l_own(2 downto 0) <= dve(i) & sto(i) & mo(i);
    age_m <= 0;
    for k in 1 to 8 loop
      i := to_integer(mh - to_unsigned(k mod 8, 3));
      if not fm and mts(i) + 4 <= t_use then
        fm := true; l_mac <= mv(i); l_status <= sv(i); age_m <= k;
        l_own(2 downto 0) <= dve(i) & sto(i) & mo(i);
      end if;
    end loop;
    i := to_integer(ch); fc := false;
    l_clip <= cv(i);
    l_own(5 downto 3) <= std_logic_vector(to_unsigned(ckk(i), 3));
    age_c <= 0;
    for k in 1 to 8 loop
      i := to_integer(ch - to_unsigned(k mod 8, 3));
      if not fc and cts(i) + 4 <= t_use then
        fc := true; l_clip <= cv(i); age_c <= k;
        l_own(5 downto 3) <= std_logic_vector(to_unsigned(ckk(i), 3));
      end if;
    end loop;
  end process;

  -- the waiting events (ev_r and the FIFO, in the order of their cycles) do not change the lookup of t_look
  p_eok : process (all)
    variable n : natural range 0 to EDEPTH + 1;
    variable ts : unsigned(31 downto 0);
  begin
    n := e_n; ts := ev_r.ts;
    if ev_v = '1' then n := n + 1; end if;
    if e_n > 0 then ts := evq(e_rp).ts; end if;
    if n = 0 then
      e_ok <= '1';
    elsif set_n = 0 and ts + 4 > t_use and age_m /= 0 and age_c /= 0 and age_m + n <= 8 and age_c + n <= 8 then
      e_ok <= '1';
    else
      e_ok <= '0';
    end if;
  end process;

  -- FAST 3: the values of the entries that p_seq writes in this clock (the same rules as there)
  p_fw : process (all)
    variable e : ev_t;
    variable nib : std_logic_vector(3 downto 0);
    variable mac : std_logic_vector(15 downto 0);
    variable n : natural range 0 to EDEPTH + 1;
    variable ts2 : unsigned(31 downto 0);
    variable more, ok : boolean;
  begin
    e := evq(e_rp);
    mac := mac_sel;
    nib(0) := mac(0) or mac(1) or mac(2) or mac(3);
    nib(1) := mac(4) or mac(5) or mac(6) or mac(7);
    nib(2) := mac(8) or mac(9) or mac(10) or mac(11);
    nib(3) := mac(12) or mac(13) or mac(14) or mac(15);
    if e.upf = '1' then
      fw_mac <= mac; fw_st <= c_st(11 downto 10) & (c_st(9 downto 6) or nib) & e.d54 & nib; fw_own(2 downto 0) <= e.dv & c_so & '1';
    else
      fw_mac <= l_mac; fw_st <= l_status; fw_own(2 downto 0) <= l_own(2 downto 0);
    end if;
    if e.clp_v = '1' then
      fw_clip <= c_clip(17 downto 0) & e.clp;
      if c_ck < 4 then fw_own(5 downto 3) <= std_logic_vector(to_unsigned(c_ck + 1, 3)); else fw_own(5 downto 3) <= "100"; end if;
    else
      fw_clip <= l_clip; fw_own(5 downto 3) <= l_own(5 downto 3);
    end if;
    -- the event after the first event: it and all later events are too new for the pair at the input
    n := e_n; if ev_v = '1' then n := n + 1; end if;
    more := n > 1;
    if e_n > 1 then ts2 := evq((e_rp + 1) mod EDEPTH).ts; else ts2 := ev_r.ts; end if;
    -- the first event executes now, it has no FSSET and no FCSET, and the pair at the input sees its entries
    ok := FAST and e_n > 0 and set_n = 0 and e.fss_v = '0' and e.fcs_v = '0' and
          (e.upf = '0' or mac_av = '1') and
          e.ts + 4 <= t_use and (first = '0' or step1 = '1') and (not more or ts2 + 4 > t_use) and n <= 6 and
          (e.upf = '1' or (age_m /= 0 and age_m + n <= 8)) and (e.clp_v = '1' or (age_c /= 0 and age_c + n <= 8));
    if ok then fw <= '1'; else fw <= '0'; end if;
  end process;

  busy <= '1' when e_n /= 0 or ev_v = '1' else '0';
  o_busy <= busy;
  -- lookup registers: t_look, then the values. They are valid two clocks after the pair came to the input and the
  -- last event ended.
  p_lreg : process (clk)
  begin
    if rising_edge(clk) then
      t_look <= t_new;
      o_mac <= l_mac; o_status <= l_status; o_clip <= l_clip; o_own <= l_own;
      if i_go = '0' and i_nx_ld = '0' and i_start = '0' and rst = '0' then
        ok1 <= '1'; o_look_ok <= ok1 and e_ok;
        -- FAST: the lookup of this clock used t + 1. It is the lookup of the pair if its step is 1.
        if FAST and first = '1' and step1 = '1' then o_look_ok <= e_ok; end if;
        if fw = '1' then
          o_mac <= fw_mac; o_status <= fw_st; o_clip <= fw_clip; o_own <= fw_own; o_look_ok <= '1';
        end if;
      else
        ok1 <= '0'; o_look_ok <= '0';
        -- LNEXT 2: the values for the next pair at the cycle t + 2. A flag word reads them only with o_look_ok = 1,
        -- thus the values do not need np_ok (a shorter path from the code memory)
        if LNEXT then
          o_mac <= np_mac; o_status <= np_st; o_clip <= np_clip; o_own <= np_own; o_look_ok <= np_ok;
        end if;
      end if;
      first <= i_nx_ld and not rst;
    end if;
  end process;
  o_full <= '1' when e_n >= EDEPTH - 2 else '0';
  o_cur_mac <= c_mac;
  o_cur_status <= c_st(11 downto 6) & i_stat_d & c_st(3 downto 0);
  o_cur_clip <= c_clip;
  o_dvo <= dvo;

  -- LNEXT 2: the lookup for the next pair (see the description)
  g_np : if LNEXT generate
    p_np : process (all)
      variable e, eu, ek : ev_t;
      variable ok, em, ec : boolean;
      variable n, rm : natural range 0 to EDEPTH + 2;
      variable h : natural range 0 to EDEPTH - 1;
      variable r : natural range 0 to 31;
      variable i : natural range 0 to 7;
      variable am, ac : natural range 0 to 9;
      variable mac : std_logic_vector(15 downto 0);
      variable nib : std_logic_vector(3 downto 0);
      variable t2 : unsigned(31 downto 0);
    begin
      e := evq(e_rp);
      t2 := t + 2;
      ok := i_go = '1' and i_nx_ld = '1' and step1 = '1' and rst = '0' and set_n = 0;
      -- the pair of this clock: no FSSET and no FCSET
      if i_hi(31) = '0' and (i_lo(31 downto 25) = "0010101" or i_lo(31 downto 25) = "0010001") then ok := false; end if;
      if ex_now = '1' and (e.fss_v = '1' or e.fcs_v = '1') then ok := false; end if;
      -- the step of the next pair is 1. A select of the 4 lanes of each read register (from the state registers) is
      -- shorter than the lane mask of 128 bits.
      for k in 0 to 3 loop
        r := to_integer(unsigned(nx_u.r_reg(5 * k + 4 downto 5 * k)));
        for l in 0 to 3 loop
          if r /= 0 and nx_u.r_msk(4 * k + 3 - l) = '1' and hot(4 * r + l) = '1' then ok := false; end if;
        end loop;
      end loop;
      for k in 1 to 15 loop
        if nx_u.vi_rd(k) = '1' and (us.vi_ld = k or vrem(k)(2) = '1') then ok := false; end if;
      end loop;
      if nx_u.q_wait and (us.q_set /= 0 or qrem(2) = '1') then ok := false; end if;
      -- the events that wait after this clock: the FIFO, ev_r, the event of the pair of this clock
      -- LNEXT 3: with ex2 two events execute in this clock
      rm := e_n; h := e_rp;
      if ex_now = '1' and rm > 0 then rm := rm - 1; h := (h + 1) mod EDEPTH; end if;
      if ex2 = '1' and rm > 0 then rm := rm - 1; h := (h + 1) mod EDEPTH; end if;
      n := rm;
      if ev_v = '1' then n := n + 1; end if;
      if i_up_flags = '1' or i_clip_v = '1' then n := n + 1; end if;
      if rm > 0 and evq(h).ts + 4 <= t2 then ok := false; end if;
      -- MAC ring and the entry of the event of this clock
      mac := mac_sel;
      nib(0) := mac(0) or mac(1) or mac(2) or mac(3);
      nib(1) := mac(4) or mac(5) or mac(6) or mac(7);
      nib(2) := mac(8) or mac(9) or mac(10) or mac(11);
      nib(3) := mac(12) or mac(13) or mac(14) or mac(15);
      -- the event with upper flags and the event of CLIP that execute in this clock (ex2: one of each kind)
      eu := e; ek := e;
      if ex2 = '1' then
        if e.upf = '1' then ek := evq((e_rp + 1) mod EDEPTH); else eu := evq((e_rp + 1) mod EDEPTH); end if;
      end if;
      em := ex_now = '1' and eu.upf = '1';
      i := to_integer(mh); am := 0;
      np_mac <= mv(i); np_st <= sv(i); np_own(2 downto 0) <= dve(i) & sto(i) & mo(i);
      if em and eu.ts + 4 <= t2 then
        am := 1; np_mac <= mac; np_st <= c_st(11 downto 10) & (c_st(9 downto 6) or nib) & eu.d54 & nib;
        np_own(2 downto 0) <= eu.dv & c_so & '1';
      else
        for k in 1 to 8 loop
          i := to_integer(mh - to_unsigned(k mod 8, 3));
          if am = 0 and mts(i) + 4 <= t2 then
            am := k; np_mac <= mv(i); np_st <= sv(i); np_own(2 downto 0) <= dve(i) & sto(i) & mo(i);
          end if;
        end loop;
        if em and am /= 0 then am := am + 1; end if;
      end if;
      -- clip ring
      ec := ex_now = '1' and ek.clp_v = '1';
      i := to_integer(ch); ac := 0;
      np_clip <= cv(i); np_own(5 downto 3) <= std_logic_vector(to_unsigned(ckk(i), 3));
      if ec and ek.ts + 4 <= t2 then
        ac := 1; np_clip <= c_clip(17 downto 0) & ek.clp;
        if c_ck < 4 then np_own(5 downto 3) <= std_logic_vector(to_unsigned(c_ck + 1, 3)); else np_own(5 downto 3) <= "100"; end if;
      else
        for k in 1 to 8 loop
          i := to_integer(ch - to_unsigned(k mod 8, 3));
          if ac = 0 and cts(i) + 4 <= t2 then
            ac := k; np_clip <= cv(i); np_own(5 downto 3) <= std_logic_vector(to_unsigned(ckk(i), 3));
          end if;
        end loop;
        if ec and ac /= 0 then ac := ac + 1; end if;
      end if;
      if am = 0 or ac = 0 or am + n > 8 or ac + n > 8 then ok := false; end if;
      if ok then np_ok <= '1'; else np_ok <= '0'; end if;
    end process p_np;
  end generate g_np;
  g_nnp : if not LNEXT generate
    np_ok <= '0'; np_mac <= (others => '0'); np_st <= (others => '0'); np_clip <= (others => '0'); np_own <= (others => '0');
  end generate g_nnp;

  p_seq : process (clk)
    variable e : ev_t;
    variable en, wn : natural range 0 to EDEPTH;
    variable st, so : std_logic_vector(11 downto 0);
    variable mac : std_logic_vector(15 downto 0);
    variable vmh, vch : unsigned(2 downto 0);
    variable nib : std_logic_vector(3 downto 0);
    variable r : natural range 0 to 31;
    variable nl : rem_t;
    variable nv : vrem_t;
    variable sn : natural range 0 to EDEPTH + 1;
    variable kk : natural range 0 to 4;
    variable mo_v, so_v : std_logic;
    variable sor_v : std_logic_vector(3 downto 0);
    variable fm : std_logic_vector(15 downto 0);
    variable fs : std_logic_vector(11 downto 0);
    variable fc : std_logic_vector(23 downto 0);
    variable cs : std_logic_vector(11 downto 0);
    variable cm : std_logic_vector(15 downto 0);
    variable cc, cc0 : std_logic_vector(23 downto 0);
    variable kk0 : natural range 0 to 4;
  begin
    if rising_edge(clk) then
      en := e_n; wn := w_n; vmh := mh; vch := ch; sn := set_n;
      -- write-backs with flags
      if wbf_now = '1' then
        wq(w_wp) <= i_wb_mac; w_wp <= (w_wp + 1) mod EDEPTH; wn := wn + 1;
      end if;
      -- the event of the last clock goes into the FIFO with the status bits 5 .. 4 of now
      if ev_v = '1' then
        e := ev_r; e.d54 := i_stat_d; e.dv := dvo;
        evq(e_wp) <= e; e_wp <= (e_wp + 1) mod EDEPTH; en := en + 1;
      end if;
      ev_v <= '0';
      -- execute the oldest event
      skip <= use_e;
      if ex_now = '1' then
        cs := c_st; cm := c_mac; cc := c_clip;
        kk := c_ck; mo_v := c_mo; so_v := c_so; sor_v := c_sor;
        if ex2 = '1' then e_rp <= (e_rp + 2) mod EDEPTH; en := en - 2; else e_rp <= (e_rp + 1) mod EDEPTH; en := en - 1; end if;
        -- LNEXT 3: the second event in the same clock (it is of the other kind, see ex2)
        for j in 0 to 1 loop
          if j = 0 or ex2 = '1' then
        e := evq((e_rp + j) mod EDEPTH);
        cc0 := cc; kk0 := kk;
        st := cs(11 downto 6) & e.d54 & cs(3 downto 0);
        mac := cm;
        if e.fcs_v = '1' then
          cc := e.fcs; cv(to_integer(vch)) <= e.fcs; cts(to_integer(vch)) <= e.ts - 4;
          ckk(to_integer(vch)) <= 4; kk := 4;
          vch := vch + 1;
        end if;
        -- CLIP: the upper word computed with the clip value from before the FCSET of the same pair
        if e.clp_v = '1' then
          cc := cc0(17 downto 0) & e.clp;
          cv(to_integer(vch)) <= cc; cts(to_integer(vch)) <= e.ts;
          if kk0 < 4 then kk := kk0 + 1; else kk := 4; end if;
          ckk(to_integer(vch)) <= kk;
          vch := vch + 1;
        end if;
        if e.upf = '1' then
          -- FAST with an empty FIFO: the MAC of this clock. The write above put it into the FIFO, the read removes it.
          -- LNEXT: the early MAC is not in the FIFO
          mac := mac_sel;
          if use_e = '0' then w_rp <= (w_rp + 1) mod EDEPTH; wn := wn - 1; end if;
          nib(0) := mac(0) or mac(1) or mac(2) or mac(3);
          nib(1) := mac(4) or mac(5) or mac(6) or mac(7);
          nib(2) := mac(8) or mac(9) or mac(10) or mac(11);
          nib(3) := mac(12) or mac(13) or mac(14) or mac(15);
          so := st(11 downto 4) & nib;
          so(9 downto 6) := so(9 downto 6) or nib;
          so(5 downto 4) := st(5 downto 4);
          st := so;
          mo_v := '1'; sor_v := sor_v or nib;
          mo(to_integer(vmh)) <= '1'; sto(to_integer(vmh)) <= so_v; dve(to_integer(vmh)) <= e.dv;
          sor(to_integer(vmh)) <= sor_v;
          mv(to_integer(vmh)) <= mac; sv(to_integer(vmh)) <= st; mts(to_integer(vmh)) <= e.ts; vmh := vmh + 1;
        end if;
        if e.fss_v = '1' or e.fcs_v = '1' then sn := sn - 1; end if;
        if e.fss_v = '1' then
          st := e.fss & st(5 downto 0);
          so_v := '1'; sor_v := "0000";
          mo(to_integer(vmh)) <= mo_v; sto(to_integer(vmh)) <= '1'; dve(to_integer(vmh)) <= e.dv;
          sor(to_integer(vmh)) <= "0000";
          mv(to_integer(vmh)) <= mac; sv(to_integer(vmh)) <= st; mts(to_integer(vmh)) <= e.ts - 4; vmh := vmh + 1;
        end if;
        cm := mac; cs := st;
          end if;
        end loop;
        c_mac <= cm; c_st <= cs; c_clip <= cc;
        c_ck <= kk; c_mo <= mo_v; c_so <= so_v; c_sor <= sor_v;
      end if;
      -- issue of a pair: the cycle model and the event
      if i_go = '1' then
        for k in 0 to 127 loop
          if us_wm(k) = '1' then nl(k) := "1111"; else nl(k) := shift_th(lrem(k), s_eq); end if;
        end loop;
        for k in 0 to 15 loop
          if us.vi_ld = k and k /= 0 then nv(k) := "1111"; else nv(k) := shift_th(vrem(k), s_eq); end if;
        end loop;
        lrem <= nl; vrem <= nv;
        if us.q_set /= 0 then dvo <= '1'; end if;
        if us.q_set = 13 then qrem <= (others => '1');
        elsif us.q_set = 7 then qrem <= "0000001111111";
        else qrem <= shift_th(qrem, s_eq); end if;
        t <= t_new; t_p1 <= t_new + 1;
        ev_r <= EV0;
        ev_r.ts <= t_new;
        ev_r.upf <= i_up_flags;
        ev_r.clp_v <= i_clip_v; ev_r.clp <= i_clip_f;
        if i_hi(31) = '0' and i_lo(31 downto 25) = "0010101" then          -- FSSET
          ev_r.fss_v <= '1'; ev_r.fss <= i_lo(21) & i_lo(10 downto 6); sn := sn + 1;
        end if;
        if i_hi(31) = '0' and i_lo(31 downto 25) = "0010001" then          -- FCSET
          ev_r.fcs_v <= '1'; ev_r.fcs <= i_lo(23 downto 0); sn := sn + 1;
        end if;
        ev_v <= '1';
        -- FAST 4: an event without upper flags, CLIP, FSSET and FCSET changes nothing (the status bits 5 .. 4 of c_st
        -- are not used). It does not go into the FIFO, thus it does not hold the events after it.
        if FAST and i_up_flags = '0' and i_clip_v = '0' and
           not (i_hi(31) = '0' and (i_lo(31 downto 25) = "0010101" or i_lo(31 downto 25) = "0010001")) then
          ev_v <= '0';
        end if;
      end if;
      e_n <= en; w_n <= wn; mh <= vmh; ch <= vch; set_n <= sn;
      if i_nx_ld = '1' then
        us <= use_of(i_nx_lo, i_nx_hi);
        us_rm <= lane_mask(use_of(i_nx_lo, i_nx_hi).r_reg, use_of(i_nx_lo, i_nx_hi).r_msk, 4);
        us_wm <= lane_mask(use_of(i_nx_lo, i_nx_hi).w_reg, use_of(i_nx_lo, i_nx_hi).w_msk, 2);
      end if;
      -- the flags of the program before (vu1_dual): only while no event waits (vu1_core is quiet)
      if i_fold_we = '1' then
        fm := i_fold_d(15 downto 0); fs := i_fold_d(27 downto 16); fc := i_fold_d(51 downto 28);
        for i in 0 to 7 loop
          if mo(i) = '0' then mv(i) <= fm; sv(i)(3 downto 0) <= fs(3 downto 0); end if;
          if sto(i) = '0' then sv(i)(11 downto 6) <= fs(11 downto 10) & (fs(9 downto 6) or sor(i)); end if;
          if dve(i) = '0' then sv(i)(5 downto 4) <= fs(5 downto 4); end if;
          for k in 0 to 3 loop
            if ckk(i) = k then cv(i)(23 downto 6 * k) <= fc(23 - 6 * k downto 0); end if;
          end loop;
        end loop;
        if c_mo = '0' then c_mac <= fm; c_st(3 downto 0) <= fs(3 downto 0); end if;
        if c_so = '0' then c_st(11 downto 6) <= fs(11 downto 10) & (fs(9 downto 6) or c_sor); end if;
        for k in 0 to 3 loop
          if c_ck = k then c_clip(23 downto 6 * k) <= fc(23 - 6 * k downto 0); end if;
        end loop;
      end if;
      -- host port
      if i_h_mac_we = '1' then c_mac <= i_h_wd(15 downto 0); end if;
      if i_h_status_we = '1' then c_st <= i_h_wd(11 downto 0); end if;
      if i_h_clip_we = '1' then c_clip <= i_h_wd(23 downto 0); end if;
      -- start of a program (FlagPipe::start)
      if i_start = '1' then
        t <= to_unsigned(16, 32); t_p1 <= to_unsigned(17, 32);
        lrem <= (others => (others => '0')); vrem <= (others => (others => '0')); qrem <= (others => '0');
        mts <= (others => (others => '0')); cts <= (others => (others => '0'));
        mv <= (others => c_mac); sv <= (others => c_st(11 downto 6) & i_stat_d & c_st(3 downto 0));
        cv <= (others => c_clip);
        mh <= (others => '0'); ch <= (others => '0');
        mo <= (others => '0'); sto <= (others => '0'); dve <= (others => '0'); ckk <= (others => 0);
        c_mo <= '0'; c_so <= '0'; c_ck <= 0; dvo <= '0'; sor <= (others => "0000"); c_sor <= "0000";
      end if;
      if rst = '1' then
        e_n <= 0; e_wp <= 0; e_rp <= 0; w_n <= 0; w_wp <= 0; w_rp <= 0; ev_v <= '0'; set_n <= 0; skip <= '0';
      end if;
    end if;
  end process p_seq;
end architecture rtl;
