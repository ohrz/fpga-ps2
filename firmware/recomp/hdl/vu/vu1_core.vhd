-------------------------------------------------------------------------------
-- Title      : VU1 core: micro memory, sequencer, vu_upper and vu_lower (PLAN_PERFORMANCE)
-- File       : vu1_core.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Executes a VU1 microprogram from the micro memory (2048 pairs of 64 bits, word hi at bits
-- 63 .. 32, word lo at bits 31 .. 0). The rules are the rules of the interpreter of
-- ps2-native-recomp (runtime/src/vu_micro.cpp, run_reference):
--   - One pair in each issue. The upper word goes to vu_upper, the lower word to vu_lower.
--     Both read the registers before the pair. The upper result comes later (it wins a lane
--     that both write).
--   - I bit (hi bit 31): lo is the new value of I. The upper word of the pair reads the old I.
--   - Branch: the pair after the branch (delay slot) executes, then the target.
--   - E bit (hi bit 30): the program ends after the next pair. o_tpc is the next address.
--   - Issue rule: vu_upper has no hazard for the upper word, vu_lower does not block (o_blk), and
--     vu_lower has no hazard for the lower word (not for an I-bit pair). A VF load writes its register one clock
--     after the issue. The next pair can issue in that clock (D7 of PLAN_PERFORMANCE, o_ld_reg of vu_lower).
-- The M, D and T bits have no effect.
-- XGKICK: vu_xgkick reads the GIF packet from the data memory and gives it on o_gif_* (PATH1).
-- While a packet goes out, the next XGKICK waits. A store word waits in the clock of the XGKICK event and
-- while the packet can still read its qword (o_prot of vu_xgkick, D2). Thus the packet is the memory
-- at the XGKICK, as in the interpreter. o_done waits for the end of the packet.
-- Host port (while o_running = 0): micro memory, VF and ACC (vu_upper load port and read
-- port), the ports of vu_lower, I. i_start starts at i_start_pc (byte address). The first branch
-- of a program reads the VI registers with no delay (as run_reference).
-- o_done = 1 when the program ended, no result is pending and no XGKICK packet goes out.
-- o_ended = 1 when the program ended and no result is pending. A packet can still go out (o_xk_busy = 1). The host can
-- then start the next program, and it can write the data memory if o_h_prot = 0 (D2 of PLAN_PERFORMANCE):
-- o_h_prot = 1 if the packet can still read the qword i_h_dm_addr.
-- HOVL = true (KNOWLEDGE K194): the host writes of the data memory (i_h_dm_we) go into a buffer of 2 entries, also
-- while a program runs. i_h_dm_we is a request: the buffer takes it in a clock with o_h_dm_rdy = 1. The buffer writes
-- its first entry in a clock without a word that uses the memory port (o_mem of vu_lower), and only if no XGKICK packet can still
-- read the qword (o_prot2 of vu_xgkick, the same rule as a store word). o_h_dm_idle = 1 when the buffer is empty. The host
-- must not start a program before o_h_dm_idle = 1. The words of the program and the host writes to the same qword
-- have no defined order (as VIF1 UNPACK and a VU1 program on the PS2).
-- Flags: vu_flags counts the cycles of the VU (the cycle model of run_reference) and gives the
-- delayed MAC, status and clip flags to vu_lower. A word that reads the flags waits until vu_flags
-- has the flags that it can see (o_look_ok, D3 of PLAN_PERFORMANCE).
-- Limits: the units of vu_upper and vu_lower (no EATAN, ESIN). o_done also waits for the EFU.
-- Clocks: the issue rule above. The cycle model of vu_flags changes only the flag values.
-- Fetch: two registers hold the pair at the issue and the next pair. The start of a program fills them in two
-- clocks. A word that reads the flags waits one clock more for the lookup register of vu_flags.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu1_core is
  generic (
    FAST  : boolean := false;
    EXACT : boolean := true;       -- ps2::fp rules (the interpreter)
    LEAN  : boolean := false;      -- EXACT = false: the short float unit and its issue rules (vu_upper)
    LBYP  : boolean := false;      -- K240 (needs LEAN): write-back bypass for the VF reads of the lower unit (vu_upper)
    LAT4  : boolean := false;      -- K243 (needs LEAN): vu_fmac with 4 clocks (vu_upper)
    QFAST : boolean := false;      -- K244: divide unit with radix 4, Q of DIV 6 clocks after the issue (vu_lower)
    FLFAST : boolean := false;     -- K249: shorter wait of a lower word that reads the flags (vu_flags FAST)
    EITER : positive := 1;         -- K251: digit steps of the EFU root and reciprocal in each clock (vu_efu ITER)
    LDFAST : boolean := false;     -- K252: after ILW and ILWR the next pair waits only if it uses the VI register
    LHAZ : boolean := false;       -- K253: VF hazards for each lane (needs LEAN)
    HZLOC : boolean := false;      -- M14-T2a (needs LHAZ): the hazard of LHAZ for a lower word from the stages of vu_upper
    FLNEXT : boolean := false;     -- K281 (needs LEAN and FLFAST): early MAC of ADD, SUB and the conversions, lookup for the next pair
    HOVL  : boolean := false;      -- true: buffer for the host writes of the data memory, also while a program runs
    SPEC  : boolean := false;      -- true: the bitmaps and the rules of a speculative program (V1, needs HOVL)
    CODE_RAM : string := "auto";   -- ram_style of the micro memory
    NLT      : positive := 8        -- SPEC: entries of the lane table
  );
  port (
    clk, rst      : in  std_logic;
    i_start       : in  std_logic;
    i_start_pc    : in  std_logic_vector(13 downto 0);
    o_running     : out std_logic;
    o_done        : out std_logic;
    o_ended       : out std_logic;
    o_xk_busy     : out std_logic;                        -- an XGKICK packet goes out
    o_h_prot      : out std_logic;                        -- the packet can still read the qword i_h_dm_addr
    o_tpc         : out std_logic_vector(13 downto 0);
    o_pairs       : out std_logic_vector(31 downto 0);    -- issued pairs of the last run
    o_unsup       : out std_logic_vector(31 downto 0);    -- unsupported words of the last run
    i_top, i_itop : in  std_logic_vector(9 downto 0);
    o_kick        : out std_logic;                        -- an XGKICK executes (event)
    o_kick_addr   : out std_logic_vector(15 downto 0);
    -- PATH1: the GIF packets of XGKICK (vu_xgkick)
    o_gif_valid   : out std_logic;
    o_gif_data    : out std_logic_vector(127 downto 0);
    o_gif_last    : out std_logic;
    i_gif_ready   : in  std_logic := '1';
    -- host port
    i_h_code_we   : in  std_logic;
    i_h_code_addr : in  std_logic_vector(10 downto 0);
    i_h_code_data : in  std_logic_vector(63 downto 0);
    i_h_vf_we     : in  std_logic;
    i_h_vf_reg    : in  std_logic_vector(5 downto 0);
    i_h_vf_data   : in  std_logic_vector(127 downto 0);
    i_h_vf_rreg   : in  std_logic_vector(5 downto 0);
    o_h_vf_rd     : out std_logic_vector(127 downto 0);
    i_h_dm_we     : in  std_logic;
    i_h_dm_be     : in  std_logic_vector(3 downto 0) := "1111";   -- lanes of the data memory write
    i_h_dm_addr   : in  std_logic_vector(9 downto 0);
    i_h_dm_wd     : in  std_logic_vector(127 downto 0);
    o_h_dm_rdy    : out std_logic;                        -- HOVL: the buffer takes i_h_dm_we in this clock
    o_h_dm_idle   : out std_logic;                        -- HOVL: the buffer is empty (else always 1)
    o_h_dm_rd     : out std_logic_vector(127 downto 0);
    i_h_vi_we     : in  std_logic;
    i_h_vi_idx    : in  std_logic_vector(3 downto 0);
    i_h_vi_wd     : in  std_logic_vector(15 downto 0);
    o_vi          : out std_logic_vector(255 downto 0);
    i_h_q_we, i_h_i_we, i_h_r_we, i_h_p_we : in std_logic;
    i_h_st_we     : in  std_logic := '0';                 -- status (12 bits) from i_h_wd
    i_h_mac_we    : in  std_logic := '0';                 -- MAC flags from i_h_wd
    i_h_clip_we   : in  std_logic := '0';                 -- clip flags from i_h_wd
    i_h_wd        : in  std_logic_vector(31 downto 0);
    o_q, o_i, o_r : out std_logic_vector(31 downto 0);
    o_stat_d      : out std_logic_vector(1 downto 0);     -- status bits 5 .. 4
    o_mac         : out std_logic_vector(15 downto 0);    -- the registers after the program
    o_status      : out std_logic_vector(11 downto 0);
    o_clip        : out std_logic_vector(23 downto 0);
    -- V1 (PLAN_PERFORMANCE 12): control of two cores (vu1_dual). Register index: VF r lane l is 4 r + l (l = 0 is x),
    -- ACC lane l is 128 + l, VI k is 132 + k, Q 148, P 149, I 150, R 151.
    i_hold        : in  std_logic := '0';                 -- no issue in this clock
    i_abort       : in  std_logic := '0';                 -- stop the program now (o_ended comes when the units are empty)
    o_ev_rd       : out std_logic_vector(151 downto 0);   -- the pair at the issue reads these registers (can be more)
    o_ev_wr       : out std_logic_vector(151 downto 0);   -- these registers change now, or the pair at the issue writes them
    o_ev_ld       : out std_logic;                        -- a load reads the qword o_ev_ld_a
    o_ev_ld_a     : out std_logic_vector(9 downto 0);
    o_ev_st_we    : out std_logic_vector(15 downto 0);    -- a store writes these bytes of the qword o_ev_st_a
    o_ev_st_a     : out std_logic_vector(9 downto 0);
    o_ev_st_d     : out std_logic_vector(127 downto 0);
    o_ev_pk       : out std_logic;                        -- vu_xgkick can read the qword o_ev_pk_a
    o_ev_pk_a     : out std_logic_vector(9 downto 0);
    o_p           : out std_logic_vector(31 downto 0);
    i_h_vf_lanes  : in  std_logic_vector(3 downto 0) := "1111";   -- lanes of the host VF write (bit l: lane l)
    -- SPEC = true. i_spec = 1: the program of this core is speculative (an older program runs in the other core, or
    -- its last stores are still in the buffer). The core has two bitmaps of the 1024 qwords, clear at i_start:
    --   W: the program wrote all lanes of the qword. R: the program read the qword before it wrote all its lanes (a
    --   load, a store of some lanes, or a packet read of vu_xgkick). A host write without i_h_dm_fwd counts as a
    --   store of the program: it is newer than the stores of the older program.
    -- i_h_dm_fwd = 1 with i_h_dm_we: the write is a store of the older program. When it leaves the buffer and
    -- i_spec = 1: W = 1 drops the write (the own store is newer). R = 1 gives o_mconf = 1 for one clock with the
    -- address o_mconf_a (the program read an old value), and the write executes.
    i_spec        : in  std_logic := '0';
    i_h_dm_fwd    : in  std_logic := '0';
    o_mconf       : out std_logic;
    o_mconf_a     : out std_logic_vector(9 downto 0);
    o_hq_fwd      : out std_logic;                        -- a write with i_h_dm_fwd = 1 leaves the buffer (address o_mconf_a)
    o_quiet       : out std_logic;                        -- no word is in the units (with i_hold = 1: the registers are stable)
    o_ld_pre      : out std_logic;                        -- the pair at the issue has a load of the qword o_ev_ld_a
    -- The lane table (SPEC = true): NLT qword addresses for which the core keeps the W and R sets for each lane
    -- (bit l: lane l). For these qwords a store of some lanes is not a read, and a forward writes only the lanes that
    -- the program did not write. i_lt_we writes the entry i_lt_idx: address i_lt_a and the lanes i_lt_m that an older
    -- program can write late. i_lt_new = 1: the address is new, the sets of the entry become empty.
    -- A load of a lane of i_lt_m waits (o_phold = 1) while i_spec = 1, until a forward with that lane came. i_got: the
    -- lanes of each entry that the older program stored before i_start (o_ltw of the other core).
    -- o_mconf_l: the lanes of the conflict. o_mconf_n = 1: the conflict has no qword (a packet blocks a write).
    i_lt_we       : in  std_logic := '0';
    i_lt_new      : in  std_logic := '0';
    i_lt_idx      : in  natural range 0 to NLT - 1 := 0;
    i_lt_a        : in  std_logic_vector(9 downto 0) := (others => '0');
    i_lt_m        : in  std_logic_vector(3 downto 0) := "0000";
    i_got         : in  std_logic_vector(4 * NLT - 1 downto 0) := (others => '0');
    o_ltw         : out std_logic_vector(4 * NLT - 1 downto 0);
    o_mconf_l     : out std_logic_vector(3 downto 0);
    o_mconf_n     : out std_logic;
    o_phold       : out std_logic;
    -- The poison bits (SPEC = true, see vu_upper and vu_lower). i_inh: a read of this register lane gives a poison
    -- (the lane has an old value and the older program can still write it). o_psink = 1 for one clock: a pair used a
    -- poison in a way that the core does not follow (the program must start again). o_pz = 1: a register or the
    -- flags of the last words have a poison (the program cannot become the older program now).
    i_inh         : in  std_logic_vector(151 downto 0) := (others => '0');
    o_psink       : out std_logic;
    o_pz          : out std_logic;
    -- i_fold_en = 1: the flags of the program before are not in this core. A read of them gives o_psink.
    i_fold_en     : in  std_logic := '0';
    -- i_fold_we: the flags of the program before (i_fold_d, see vu_flags). Only with o_quiet = 1.
    i_fold_we     : in  std_logic := '0';
    i_fold_d      : in  std_logic_vector(51 downto 0) := (others => '0');
    -- sign reads of the pair at the issue (o_sr_vf, o_sr_sg of vu_upper)
    o_ev_sr       : out std_logic_vector(131 downto 0);
    o_ev_sg       : out std_logic_vector(131 downto 0)
  );
end entity vu1_core;

architecture rtl of vu1_core is
  type code_t is array (0 to 2047) of std_logic_vector(63 downto 0);
  signal code : code_t := (others => (others => '0'));
  attribute ram_style : string;
  attribute ram_style of code : signal is CODE_RAM;
  signal lw_ld_word : std_logic;
  signal run, ending, done_q, end_q : std_logic := '0';
  signal chk_addr : std_logic_vector(9 downto 0);
  signal cur, nxt, tpc : unsigned(13 downto 0) := (others => '0');
  signal i_r : std_logic_vector(31 downto 0) := (others => '0');
  signal pair, pair_c, pair_n, nx_pair : std_logic_vector(63 downto 0) := (others => '0');
  signal f_en : std_logic;
  signal f_st : natural range 0 to 2 := 0;             -- 1, 2: the fetch fills pair_c, pair_n at the start
  signal f_addr : unsigned(13 downto 0);
  signal nx_ld, fl_ok : std_logic;
  signal hi, lo : std_logic_vector(31 downto 0);
  signal ibit, ebit, go, up_rdy, up_idle, up_uns, lw_haz, lw_busy, lw_blk, lw_uns, lw_br, lw_pbusy, lw_qbusy : std_logic;
  signal lw_tgt : std_logic_vector(13 downto 0);
  signal ld_reg : std_logic_vector(4 downto 0);
  signal vf_s, vf_t : std_logic_vector(4 downto 0);
  signal lr_s, lr_t : std_logic_vector(5 downto 0);
  signal vs, vt : std_logic_vector(127 downto 0);
  signal pend : std_logic_vector(32 downto 0);
  signal pend_l : std_logic_vector(131 downto 0);
  signal stage : std_logic_vector(87 downto 0);
  signal vw_v : std_logic;
  signal vw_r : std_logic_vector(4 downto 0);
  signal vw_d : std_logic_vector(3 downto 0);
  signal vw_x : std_logic_vector(127 downto 0);
  signal q : std_logic_vector(31 downto 0);
  signal n_pairs, n_uns : unsigned(31 downto 0) := (others => '0');
  signal up_hi : std_logic_vector(31 downto 0);
  signal up_isf, wb_v, wb_f, fl_full, fl_busy, fl_word, start : std_logic;
  signal wb_mac, fl_mac, ewb_mac : std_logic_vector(15 downto 0);
  signal ewb_ok : std_logic;
  signal fl_st : std_logic_vector(11 downto 0);
  signal fl_clip : std_logic_vector(23 downto 0);
  signal fl_own : std_logic_vector(5 downto 0);
  signal fl_dvo, lw_st_we : std_logic;
  signal lw_hwd : std_logic_vector(31 downto 0);
  signal stat_d : std_logic_vector(1 downto 0);
  signal clip_v : std_logic;
  signal clip_f : std_logic_vector(5 downto 0);
  signal kick, xk_busy, xk_prot, st_word, kick_word : std_logic;
  signal st_addr : std_logic_vector(9 downto 0);
  signal kick_addr : std_logic_vector(15 downto 0);
  signal xk_addr : std_logic_vector(9 downto 0);
  signal xk_data : std_logic_vector(127 downto 0);
  -- HOVL: buffer of the host writes (entry 0 is the oldest)
  type hq_a_t is array (0 to 1) of std_logic_vector(9 downto 0);
  type hq_be_t is array (0 to 1) of std_logic_vector(3 downto 0);
  type hq_d_t is array (0 to 1) of std_logic_vector(127 downto 0);
  signal hq_a : hq_a_t := (others => (others => '0'));
  signal hq_be : hq_be_t := (others => (others => '0'));
  signal hq_d : hq_d_t := (others => (others => '0'));
  signal hq_n : natural range 0 to 2 := 0;
  signal hq_acc, hq_drain, xk_prot2 : std_logic;
  signal lw_dm_we, lw_mem : std_logic;
  signal lw_dm_be : std_logic_vector(3 downto 0);
  signal lw_dm_addr : std_logic_vector(9 downto 0);
  signal lw_dm_wd : std_logic_vector(127 downto 0);
  -- V1 events
  signal up_rd_vf, up_wr_vf, up_sr_vf, up_sr_sg : std_logic_vector(131 downto 0);
  signal up_rd_q, up_rd_i, lw_rd_s, lw_rd_t, lw_rd_p, lw_rd_r, lw_wr_q, lw_wr_p, lw_wr_r, lw_ld : std_logic;
  signal wb_reg : std_logic_vector(5 downto 0);
  signal wb_dest : std_logic_vector(3 downto 0);
  signal lw_rd_vi, lw_wr_vi : std_logic_vector(15 downto 0);
  signal ev_st_we : std_logic_vector(15 downto 0);
  signal ev_st_a : std_logic_vector(9 downto 0);
  signal hq_f : std_logic_vector(0 to 1) := "00";
  signal wbit, rbit : std_logic_vector(1023 downto 0) := (others => '0');
  signal hq_skip, gif_v, phold : std_logic;
  signal lw_pq, lpw_v, lpw_vg, pfl_v, pclip_v, pclip, pz_vf, pz_lw, lw_sink, sink_r : std_logic := '0';
  signal pvf_s, pvf_t, lpw_p, pfl : std_logic_vector(3 downto 0);
  signal hq_bem, lw_rd_sl, lw_rd_tl, lw_ld_l : std_logic_vector(3 downto 0);
begin
  o_gif_valid <= gif_v;
  -- fetch: pair is the register pair_c (the pair at cur), pair_n is the pair at nxt (the read register of the micro
  -- memory). The address of the read is the address after nxt: the branch target of the pair at the issue, or
  -- nxt + 8. At the start the unit reads cur, then nxt.
  pair <= pair_c;
  f_addr <= cur when f_st = 1 else nxt when f_st = 2 else
            unsigned(lw_tgt(13 downto 3)) & "000" when lw_br = '1' and ibit = '0' else nxt + 8;
  f_en <= '1' when go = '1' or f_st /= 0 else '0';
  nx_ld <= '1' when go = '1' or f_st = 2 else '0';
  nx_pair <= pair_n;
  hi <= pair(63 downto 32); lo <= pair(31 downto 0);
  ibit <= hi(31); ebit <= hi(30);
  -- lower words that read the flags: FCEQ, FCAND, FCOR, FSEQ, FSAND, FSOR, FMEQ, FMAND, FMOR, FCGET
  with lo(31 downto 25) select fl_word <=
    '1' when "0010000" | "0010010" | "0010011" | "0010100" | "0010110" | "0010111" | "0011000" | "0011010" |
             "0011011" | "0011100",
    '0' when others;
  -- lower words that write the data memory (SQ, ISW, SQI, SQD, ISWR) wait while the packet can read their qword,
  -- XGKICK waits while a packet goes out: vu_xgkick reads the memory as it was at the XGKICK (the interpreter copies
  -- the packet at once)
  st_word <= '1' when lo(31 downto 25) = "0000001" or lo(31 downto 25) = "0000101" or
                      (lo(31 downto 25) = "1000000" and lo(10 downto 6) = "01101" and
                       (lo(5 downto 0) = "111101" or lo(5 downto 0) = "111111")) or        -- SQI, SQD
                      (lo(31 downto 25) = "1000000" and lo(5 downto 0) = "111111" and lo(10 downto 6) = "01111") else '0';  -- ISWR
  kick_word <= '1' when lo(31 downto 25) = "1000000" and lo(5 downto 0) = "111100" and lo(10 downto 6) = "11011" else '0';
  go <= '1' when run = '1' and i_hold = '0' and i_abort = '0' and phold = '0' and up_rdy = '1' and lw_blk = '0' and fl_full = '0' and
                 (ibit = '1' or (lw_haz = '0' and not (fl_word = '1' and fl_ok = '0') and
                                 not (st_word = '1' and (kick = '1' or xk_prot = '1')) and
                                 not (kick_word = '1' and (kick = '1' or xk_busy = '1')))) else '0';
  start <= '1' when i_start = '1' and run = '0' and f_st = 0 else '0';
  up_hi <= hi when run = '1' else x"000002FF";      -- NOP while the core does not run

  u_up : entity work.vu_upper
    generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN, POISON => SPEC, LBYP => LBYP, LAT4 => LAT4, LHAZ => LHAZ, EMAC => FLNEXT)
    port map (clk => clk, rst => rst, i_valid => go, o_ready => up_rdy, i_hi => up_hi, i_i => i_r, i_q => q, i_q_busy => lw_qbusy,
      o_unsup => up_uns, o_wb_valid => wb_v, o_wb_reg => wb_reg, o_wb_data => open, o_wb_mac => wb_mac,
      o_wb_flags => wb_f, o_ewb_ok => ewb_ok, o_ewb_mac => ewb_mac, o_idle => up_idle, i_ld_valid => i_h_vf_we, i_ld_reg => i_h_vf_reg, i_ld_data => i_h_vf_data, i_ld_lanes => i_h_vf_lanes,
      i_lr_s => lr_s, i_lr_t => lr_t, o_lr_s => vs, o_lr_t => vt,
      i_lw_valid => vw_v, i_lw_reg => vw_r, i_lw_dest => vw_d, i_lw_data => vw_x, o_pend => pend, o_pend_l => pend_l, o_stage => stage, i_ld_wait => ld_reg,
      o_iss_flags => up_isf, o_clip_v => clip_v, o_clip_f => clip_f,
      o_rd_vf => up_rd_vf, o_rd_q => up_rd_q, o_rd_i => up_rd_i, o_wb_dest => wb_dest,
      o_wr_vf => up_wr_vf,
      i_pz_clr => start, i_inh => i_inh(131 downto 0), i_pq => lw_pq, i_pi => i_inh(150), o_pvf_s => pvf_s, o_pvf_t => pvf_t,
      i_lpw_v => lpw_vg, i_lpw_reg => lo(20 downto 16), i_lpw_dest => lo(24 downto 21), i_lpw_p => lpw_p,
      o_pfl_v => pfl_v, o_pfl => pfl, o_pclip_v => pclip_v, o_pclip => pclip, o_pz_vf => pz_vf,
      o_sr_vf => up_sr_vf, o_sr_sg => up_sr_sg);

  u_fl : entity work.vu_flags
    generic map (FAST => FLFAST, LNEXT => FLNEXT)
    port map (clk => clk, rst => rst, i_start => start, i_go => go, i_nx_ld => nx_ld, i_nx_hi => nx_pair(63 downto 32), i_nx_lo => nx_pair(31 downto 0),
      i_hi => hi, i_lo => lo, i_up_flags => up_isf, i_clip_v => clip_v, i_clip_f => clip_f,
      o_full => fl_full, i_wb_valid => wb_v, i_wb_flags => wb_f, i_wb_mac => wb_mac, i_stat_d => stat_d,
      i_ewb_ok => ewb_ok, i_ewb_mac => ewb_mac,
      o_mac => fl_mac, o_status => fl_st, o_clip => fl_clip, o_look_ok => fl_ok, o_own => fl_own, i_fold_we => i_fold_we,
      i_fold_d => i_fold_d, o_dvo => fl_dvo, o_busy => fl_busy,
      o_cur_mac => o_mac, o_cur_status => o_status, o_cur_clip => o_clip, o_t => open,
      i_h_mac_we => i_h_mac_we, i_h_status_we => i_h_st_we, i_h_clip_we => i_h_clip_we, i_h_wd => i_h_wd);
  o_stat_d <= stat_d;
  o_kick <= kick; o_kick_addr <= kick_addr;

  u_xk : entity work.vu_xgkick
    port map (clk => clk, rst => rst, i_start => kick, i_addr => kick_addr(9 downto 0), o_busy => xk_busy,
      o_m_addr => xk_addr, i_m_data => xk_data, o_valid => gif_v, o_data => o_gif_data,
      o_last => o_gif_last, i_ready => i_gif_ready, i_chk_addr => chk_addr, o_prot => xk_prot,
      i_chk2_addr => hq_a(0), o_prot2 => xk_prot2);
  chk_addr <= st_addr when run = '1' else i_h_dm_addr;

  lr_s <= ('0' & vf_s) when run = '1' else i_h_vf_rreg;
  lr_t <= '0' & vf_t;
  o_h_vf_rd <= vs;

  u_lw : entity work.vu_lower
    generic map (POISON => SPEC, QFAST => QFAST, EITER => EITER, LDFAST => LDFAST, LHAZ => LHAZ, HZLOC => HZLOC)
    port map (clk => clk, rst => rst, i_valid => go and not ibit, i_skip => (go and ibit) or start, i_lo => lo,
      i_pc => std_logic_vector(cur), o_haz => lw_haz, o_busy => lw_busy, o_blk => lw_blk, o_ld_reg => ld_reg, o_q_busy => lw_qbusy, o_p_busy => lw_pbusy, o_unsup => lw_uns, o_br => lw_br,
      o_br_target => lw_tgt, o_vf_s => vf_s, o_vf_t => vf_t, i_vf_s => vs, i_vf_t => vt, i_pend => pend, i_pend_l => pend_l, i_stage => stage,
      o_vfw_valid => vw_v, o_vfw_reg => vw_r, o_vfw_dest => vw_d, o_vfw_data => vw_x,
      o_q => q, o_stat_d => stat_d, o_r => o_r, i_top => i_top, i_itop => i_itop,
      o_kick => kick, o_kick_addr => kick_addr, i_k_addr => xk_addr, o_k_data => xk_data, o_m_addr => st_addr,
      i_h_dm_we => lw_dm_we, i_h_dm_be => lw_dm_be, i_h_dm_addr => lw_dm_addr, i_h_dm_wd => lw_dm_wd, o_h_dm_rd => o_h_dm_rd, o_mem => lw_mem,
      i_h_vi_we => i_h_vi_we, i_h_vi_idx => i_h_vi_idx, i_h_vi_wd => i_h_vi_wd, o_vi => o_vi,
      i_h_q_we => i_h_q_we, i_h_r_we => i_h_r_we, i_h_p_we => i_h_p_we, i_h_st_we => lw_st_we, i_h_wd => lw_hwd,
      i_mac => fl_mac, i_status => fl_st, i_clip => fl_clip,
      o_ev_ld => lw_ld, o_ev_st_we => ev_st_we, o_ev_st_a => ev_st_a, o_ev_st_d => o_ev_st_d, o_p => o_p, o_ld_word => lw_ld_word,
      o_rd_vi => lw_rd_vi, o_rd_vf_s => lw_rd_s, o_rd_vf_t => lw_rd_t, o_rd_p => lw_rd_p, o_rd_r => lw_rd_r,
      o_rd_vf_sl => lw_rd_sl, o_rd_vf_tl => lw_rd_tl, o_ev_ld_l => lw_ld_l,
      i_fl_own => fl_own, i_fold_en => i_fold_en,
      i_pz_clr => start, i_inh_vi => i_inh(147 downto 132), i_inh_q => i_inh(148), i_inh_p => i_inh(149),
      i_inh_r => i_inh(151), i_pvf_s => pvf_s, i_pvf_t => pvf_t, i_pfl_v => pfl_v, i_pfl => pfl,
      i_pclip_v => pclip_v, i_pclip => pclip, o_lpw_v => lpw_v, o_lpw_p => lpw_p, o_pq => lw_pq, o_sink => lw_sink,
      o_pz => pz_lw,
      o_wr_vi => lw_wr_vi, o_wr_q => lw_wr_q, o_wr_p => lw_wr_p, o_wr_r => lw_wr_r);
  o_ev_ld <= lw_ld; o_ev_ld_a <= st_addr;
  o_ev_st_we <= ev_st_we; o_ev_st_a <= ev_st_a;
  o_ld_pre <= '1' when run = '1' and ibit = '0' and lw_ld_word = '1' else '0';
  o_quiet <= '1' when up_idle = '1' and lw_busy = '0' and lw_pbusy = '0' and lw_qbusy = '0' and fl_busy = '0' and f_st = 0 else '0';
  o_hq_fwd <= hq_drain and hq_f(0);

  g_nspec : if not SPEC generate
    hq_skip <= '0'; o_mconf <= '0'; o_mconf_a <= (others => '0'); phold <= '0'; hq_bem <= hq_be(0);
    o_ltw <= (others => '0'); o_mconf_l <= "0000"; o_mconf_n <= '0';
  end generate g_nspec;
  g_spec : if SPEC generate
    type lta_t is array (0 to NLT - 1) of std_logic_vector(9 downto 0);
    type ltm_t is array (0 to NLT - 1) of std_logic_vector(3 downto 0);
    signal lt_a : lta_t := (others => (others => '0'));
    signal lt_v : std_logic_vector(0 to NLT - 1) := (others => '0');
    signal lt_m, lt_w, lt_r, lt_g : ltm_t := (others => (others => '0'));
    signal f_hit, l_hit, fwd0, pkc : std_logic;
    signal f_w, f_r, l_m, l_w, l_g, cl : std_logic_vector(3 downto 0);
  begin
    -- the table entries of the first buffer entry (f_*) and of the load address (l_*)
    p_hit : process (all)
    begin
      f_hit <= '0'; f_w <= "0000"; f_r <= "0000"; l_hit <= '0'; l_m <= "0000"; l_w <= "0000"; l_g <= "0000";
      for i in 0 to NLT - 1 loop
        if lt_v(i) = '1' and lt_a(i) = hq_a(0) then f_hit <= '1'; f_w <= lt_w(i); f_r <= lt_r(i); end if;
        if lt_v(i) = '1' and lt_a(i) = st_addr then l_hit <= '1'; l_m <= lt_m(i); l_w <= lt_w(i); l_g <= lt_g(i); end if;
        o_ltw(4 * i + 3 downto 4 * i) <= lt_w(i);
      end loop;
    end process p_hit;
    fwd0 <= '1' when hq_n > 0 and hq_f(0) = '1' and i_spec = '1' else '0';
    -- a forward: the core drops the lanes that the program wrote. No lane stays: no write.
    hq_bem  <= hq_be(0) and not f_w when fwd0 = '1' and f_hit = '1' else hq_be(0);
    hq_skip <= '1' when fwd0 = '1' and ((f_hit = '0' and wbit(to_integer(unsigned(hq_a(0)))) = '1') or
                                         (f_hit = '1' and (hq_be(0) and not f_w) = "0000")) else '0';
    -- the lanes of the forward that the program read before
    cl <= hq_be(0) and f_r when f_hit = '1' else
          hq_be(0) when rbit(to_integer(unsigned(hq_a(0)))) = '1' else "0000";
    -- a conflict also: a write waits for a packet of the speculative program, and that packet cannot go out
    pkc <= '1' when i_spec = '1' and hq_n > 0 and hq_skip = '0' and xk_prot2 = '1' and gif_v = '1' and
                    i_gif_ready = '0' else '0';
    o_mconf   <= '1' when (hq_drain = '1' and fwd0 = '1' and cl /= "0000") or pkc = '1' else '0';
    o_mconf_l <= cl when hq_drain = '1' and fwd0 = '1' else "0000";
    o_mconf_n <= '0' when hq_drain = '1' and fwd0 = '1' and cl /= "0000" else '1';
    o_mconf_a <= hq_a(0);
    -- a load of a lane that the older program can still write waits for the forward
    phold <= '1' when i_spec = '1' and run = '1' and ibit = '0' and lw_ld_word = '1' and l_hit = '1' and
                      (lw_ld_l and l_m and not l_w and not l_g) /= "0000" else '0';
    p_bits : process (clk)
      variable a : natural range 0 to 1023;
      variable vw, vr, vg : ltm_t;
      variable hit : boolean;
      variable ls : std_logic_vector(3 downto 0);
    begin
      if rising_edge(clk) then
        vw := lt_w; vr := lt_r; vg := lt_g;
        -- a store of the program
        a := to_integer(unsigned(ev_st_a));
        ls := ev_st_we(12) & ev_st_we(8) & ev_st_we(4) & ev_st_we(0);
        hit := false;
        for i in 0 to NLT - 1 loop
          if lt_v(i) = '1' and lt_a(i) = ev_st_a then hit := true; vw(i) := vw(i) or ls; end if;
        end loop;
        if not hit then
          if ev_st_we = x"FFFF" then wbit(a) <= '1';
          elsif ev_st_we /= x"0000" and wbit(a) = '0' then rbit(a) <= '1'; end if;
        end if;
        -- a load of the program
        a := to_integer(unsigned(st_addr));
        if lw_ld = '1' then
          hit := false;
          for i in 0 to NLT - 1 loop
            if lt_v(i) = '1' and lt_a(i) = st_addr then hit := true; vr(i) := vr(i) or (lw_ld_l and not lt_w(i)); end if;
          end loop;
          if not hit and wbit(a) = '0' then rbit(a) <= '1'; end if;
        end if;
        -- a packet read
        a := to_integer(unsigned(xk_addr));
        if xk_busy = '1' then
          hit := false;
          for i in 0 to NLT - 1 loop
            if lt_v(i) = '1' and lt_a(i) = xk_addr then hit := true; vr(i) := vr(i) or not lt_w(i); end if;
          end loop;
          if not hit and wbit(a) = '0' then rbit(a) <= '1'; end if;
        end if;
        -- a forward leaves the buffer
        if hq_drain = '1' and hq_f(0) = '1' then
          for i in 0 to NLT - 1 loop
            if lt_v(i) = '1' and lt_a(i) = hq_a(0) then vg(i) := vg(i) or hq_be(0); end if;
          end loop;
        end if;
        -- a host write leaves the buffer: it is newer than the stores of the older program (same rule as a store)
        if hq_drain = '1' and hq_f(0) = '0' then
          a := to_integer(unsigned(hq_a(0)));
          hit := false;
          for i in 0 to NLT - 1 loop
            if lt_v(i) = '1' and lt_a(i) = hq_a(0) then hit := true; vw(i) := vw(i) or hq_be(0); end if;
          end loop;
          if not hit then
            if hq_be(0) = "1111" then wbit(a) <= '1';
            elsif wbit(a) = '0' then rbit(a) <= '1'; end if;
          end if;
        end if;
        if i_lt_we = '1' then
          lt_a(i_lt_idx) <= i_lt_a; lt_v(i_lt_idx) <= '1'; lt_m(i_lt_idx) <= i_lt_m;
          if i_lt_new = '1' then vw(i_lt_idx) := "0000"; vr(i_lt_idx) := "0000"; vg(i_lt_idx) := "0000"; end if;
        end if;
        if start = '1' or rst = '1' then
          wbit <= (others => '0'); rbit <= (others => '0');
          for i in 0 to NLT - 1 loop
            vw(i) := "0000"; vr(i) := "0000"; vg(i) := i_got(4 * i + 3 downto 4 * i);
          end loop;
        end if;
        lt_w <= vw; lt_r <= vr; lt_g <= vg;
        if rst = '1' then lt_v <= (others => '0'); end if;
      end if;
    end process p_bits;
  end generate g_spec;
  o_phold <= phold;
  lpw_vg  <= lpw_v and go and not ibit;
  o_psink <= sink_r;
  -- the status bits 5 .. 4 of vu_lower: from the program before if no divide word of this program issued
  lw_st_we <= i_h_st_we or (i_fold_we and not fl_dvo);
  lw_hwd   <= (31 downto 6 => '0') & i_fold_d(21 downto 20) & "0000" when i_fold_we = '1' else i_h_wd;
  o_ev_sr <= up_sr_vf when go = '1' else (others => '0');
  o_ev_sg <= up_sr_sg;
  o_pz    <= pz_vf or pz_lw;
  o_ev_pk <= kick or xk_busy; o_ev_pk_a <= xk_addr;

  -- V1: register events
  p_ev : process (all)
    variable r, w : std_logic_vector(151 downto 0);
  begin
    r := (others => '0'); w := (others => '0');
    if go = '1' then
      r(131 downto 0) := up_rd_vf;
      r(148) := up_rd_q; r(150) := up_rd_i;
      if ibit = '0' then
        r(147 downto 132) := lw_rd_vi; r(149) := lw_rd_p; r(151) := lw_rd_r;
        if lw_rd_s = '1' and vf_s /= "00000" then
          r(4 * to_integer(unsigned(vf_s)) + 3 downto 4 * to_integer(unsigned(vf_s))) :=
            r(4 * to_integer(unsigned(vf_s)) + 3 downto 4 * to_integer(unsigned(vf_s))) or lw_rd_sl;
        end if;
        if lw_rd_t = '1' and vf_t /= "00000" then
          r(4 * to_integer(unsigned(vf_t)) + 3 downto 4 * to_integer(unsigned(vf_t))) :=
            r(4 * to_integer(unsigned(vf_t)) + 3 downto 4 * to_integer(unsigned(vf_t))) or lw_rd_tl;
        end if;
      end if;
      if ibit = '1' then w(150) := '1'; end if;
      w(131 downto 0) := up_wr_vf;                    -- the write of the upper word, at its issue
    end if;
    if wb_v = '1' and wb_reg /= "000000" then
      for l in 0 to 3 loop
        if wb_dest(3 - l) = '1' then w(4 * to_integer(unsigned(wb_reg)) + l) := '1'; end if;
      end loop;
    end if;
    if vw_v = '1' and vw_r /= "00000" then
      for l in 0 to 3 loop
        if vw_d(3 - l) = '1' then w(4 * to_integer(unsigned(vw_r)) + l) := '1'; end if;
      end loop;
    end if;
    w(147 downto 132) := w(147 downto 132) or lw_wr_vi;
    w(148) := lw_wr_q; w(149) := lw_wr_p; w(151) := lw_wr_r;
    o_ev_rd <= r; o_ev_wr <= w;
  end process p_ev;

  -- host writes of the data memory: direct (HOVL = false) or through the buffer hq
  g_hdir : if not HOVL generate
    lw_dm_we <= i_h_dm_we; lw_dm_be <= i_h_dm_be; lw_dm_addr <= i_h_dm_addr; lw_dm_wd <= i_h_dm_wd;
    o_h_dm_rdy <= '1'; o_h_dm_idle <= '1'; hq_acc <= '0'; hq_drain <= '0';
  end generate g_hdir;
  g_hovl : if HOVL generate
    hq_acc <= '1' when i_h_dm_we = '1' and hq_n < 2 else '0';
    -- the first entry writes in a clock without a memory word (port A is free) if no packet can still read its qword
    -- SPEC: a forward that the core drops needs no memory port and no protection check
    hq_drain <= '1' when hq_n > 0 and (hq_skip = '1' or (lw_mem = '0' and kick = '0' and xk_prot2 = '0')) else '0';
    lw_dm_we <= hq_drain and not hq_skip; lw_dm_be <= hq_bem;
    lw_dm_addr <= hq_a(0) when hq_n > 0 else i_h_dm_addr;       -- an empty buffer: the read address of the host
    lw_dm_wd <= hq_d(0);
    o_h_dm_rdy <= '1' when hq_n < 2 else '0';
    o_h_dm_idle <= '1' when hq_n = 0 else '0';
    p_hq : process (clk)
      variable n : natural range 0 to 2;
    begin
      if rising_edge(clk) then
        n := hq_n;
        if hq_drain = '1' then
          hq_a(0) <= hq_a(1); hq_be(0) <= hq_be(1); hq_d(0) <= hq_d(1); hq_f(0) <= hq_f(1); n := n - 1;
        end if;
        if hq_acc = '1' then
          hq_a(n) <= i_h_dm_addr; hq_be(n) <= i_h_dm_be; hq_d(n) <= i_h_dm_wd; hq_f(n) <= i_h_dm_fwd; n := n + 1;
        end if;
        hq_n <= n;
        if rst = '1' then hq_n <= 0; end if;
      end if;
    end process p_hq;
  end generate g_hovl;

  p_seq : process (clk)
  begin
    if rising_edge(clk) then
      if i_h_code_we = '1' then code(to_integer(unsigned(i_h_code_addr))) <= i_h_code_data; end if;
      if f_en = '1' then pair_n <= code(to_integer(f_addr(13 downto 3))); end if;   -- registered read (block RAM)
      sink_r <= lw_sink and not ibit;
      if i_h_i_we = '1' then i_r <= i_h_wd; end if;
      if up_uns = '1' or lw_uns = '1' then n_uns <= n_uns + 1; end if;
      if f_st = 1 then f_st <= 2;
      elsif f_st = 2 then pair_c <= pair_n; f_st <= 0; run <= '1'; end if;
      if start = '1' then
        f_st <= 1; ending <= '0'; done_q <= '0'; end_q <= '0';
        cur <= unsigned(i_start_pc(13 downto 3)) & "000";
        nxt <= (unsigned(i_start_pc(13 downto 3)) & "000") + 8;
        n_pairs <= (others => '0'); n_uns <= (others => '0');
      elsif go = '1' then
        n_pairs <= n_pairs + 1;
        cur <= nxt;
        pair_c <= pair_n;
        if lw_br = '1' and ibit = '0' then nxt <= unsigned(lw_tgt(13 downto 3)) & "000"; else nxt <= nxt + 8; end if;
        if ibit = '1' then i_r <= lo; end if;
        if ending = '1' then
          run <= '0'; tpc <= nxt;
        end if;
        if ebit = '1' then ending <= '1'; end if;
      end if;
      if i_start = '0' and run = '0' and f_st = 0 and up_idle = '1' and lw_busy = '0' and lw_pbusy = '0' and lw_qbusy = '0' and fl_busy = '0' and ending = '1' then
        end_q <= '1';
        if kick = '0' and xk_busy = '0' then done_q <= '1'; end if;
      end if;
      if i_abort = '1' and (run = '1' or f_st /= 0) then
        run <= '0'; f_st <= 0; ending <= '1'; tpc <= cur;
      end if;
      if rst = '1' then run <= '0'; ending <= '0'; done_q <= '0'; end_q <= '0'; f_st <= 0; end if;
    end if;
  end process;

  o_running <= '1' when run = '1' or f_st /= 0 else '0';
  o_done <= done_q;
  o_ended <= end_q;
  o_xk_busy <= '1' when kick = '1' or xk_busy = '1' else '0';
  o_h_prot <= '1' when kick = '1' or xk_prot = '1' else '0';
  o_tpc <= std_logic_vector(tpc);
  o_pairs <= std_logic_vector(n_pairs);
  o_unsup <= std_logic_vector(n_uns);
  o_q <= q;
  o_i <= i_r;
end architecture rtl;
