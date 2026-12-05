-------------------------------------------------------------------------------
-- Title      : Two VU1 cores: the next program starts while the program before runs (PLAN_PERFORMANCE section 12)
-- File       : vu1_dual.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-15
-------------------------------------------------------------------------------
-- Description:
-- The unit has two vu1_core units (SPEC = true, HOVL = true). The programs start in the order of i_start. Program
-- k + 1 (the younger program) can start in the free core while program k (the older program) runs in the other
-- core. The results are the results of a run of the programs one after the other (KNOWLEDGE K201).
-- Start: i_start has an effect only with o_free = '1'. i_start_pc, i_top and i_itop are the values of that program.
-- Data memory: each core has its own memory.
--   - Each store of a core goes into its store queue (vu_sfifo). The queue of a core writes into the other core. The
--     queue of the younger program waits until the older program is complete.
--   - A queue entry that goes to the core of a younger program is a forward (i_h_dm_fwd of vu1_core): the core drops
--     it if the younger program wrote the qword, and it gives a conflict if the younger program read the qword.
--   - A host write (i_h_dm_we, o_h_dm_rdy) goes to the core of the newest program and into its store queue.
-- Registers: the cores report the register lanes that a pair reads and that change (o_ev_rd, o_ev_wr of vu1_core).
--   stale(c): lanes for which core c does not have the newest value. vol: lanes that an older program wrote after
--   the younger program read them (the unit learns this set).
--   A read of the younger program from a lane of stale or vol that it did not write gives a poison (i_inh of
--   vu1_core): the core follows the poison through the registers and the flags. A conflict: a poison gets to a place
--   that the core does not follow (o_psink of vu1_core), or the older program writes a lane that the younger
--   program read before without a poison.
--   Sign read (o_ev_sr of vu1_core): a product of an old lane with a zero uses only the sign of the lane. It gives
--   no poison. The unit keeps the sign (rds, sgn). Before the younger program becomes the older program, the unit
--   compares these signs with the registers of the older core (P_SCHK). A different sign is a conflict.
--   The flags (MAC, status, clip): each core keeps its own flags. A program that started as the younger program
--   does not have the flags of the program before (fsp). A read of them (i_fold_en of vu1_core) is a conflict.
--   After a conflict the unit copies the flags of the older core, then the program starts again. When the younger
--   program becomes the older program, the unit gives the flags of the older core to it (i_fold_we of vu1_core).
--   o_c_ferr counts the reads of old flags in a program that is not speculative (must be 0).
-- End of the older program: its queue must be empty and the younger program must have no poison (o_pz of vu1_core).
-- The unit waits for that, at most PZ_WAIT clocks. Then it copies the stale register lanes to the core of the
-- younger program (that core waits, i_hold), and the younger program becomes the older program.
-- Conflict (rollback): the unit stops the younger program (i_abort). After the end of the older program it writes
-- the qwords and the register lanes that the younger program wrote with the values of the other core. Then the
-- program starts again, alone.
-- Lane table: PRED qword addresses that gave a memory conflict (i_lt_* of vu1_core). For these qwords the cores keep
-- the read and write sets for each lane. A load of the younger program from a lane that gave a conflict waits until
-- a store of the older program to that lane is in the memory of the younger core, or until the older program is
-- complete.
-- XGKICK: the packets of each core go into a packet FIFO (vu_sfifo) with a mark at the end of each program. The
-- output reads the FIFOs in the order of the programs. A rollback removes the packets of the stopped program.
-- Host ports: the writes of the micro memory and of the registers go to the two cores (only while o_running = '0').
-- The register outputs come from the core of the last program. i_h_dm_addr is the read address for o_h_dm_rd.
-- o_running = '1': a program is in work. o_done = '1': no program is in work and all packets are out.
-- o_h_dm_idle = '1': all host writes are in the two memories.
-- Counters (o_c_*): programs that started as the younger program, rollbacks, clocks of the predictor wait, clocks
-- of the copy states.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu1_dual is
  generic (
    FAST    : boolean := false;
    EXACT   : boolean := true;
    LEAN    : boolean := false;
    PRED    : positive := 8;           -- entries of the lane table
    PZ_WAIT : natural := 255;          -- clocks that the end of the older program waits for a younger program with a poison
    OQ_LOG2 : positive := 9;           -- store queue: 2 ** OQ_LOG2 entries
    PF_LOG2 : positive := 9            -- packet FIFO: 2 ** PF_LOG2 qwords
  );
  port (
    clk, rst      : in  std_logic;
    i_start       : in  std_logic;
    i_start_pc    : in  std_logic_vector(13 downto 0);
    o_free        : out std_logic;
    o_running     : out std_logic;
    o_done        : out std_logic;
    o_tpc         : out std_logic_vector(13 downto 0);
    o_pairs       : out std_logic_vector(31 downto 0);    -- of the last program that ended
    o_unsup       : out std_logic_vector(31 downto 0);
    o_ret         : out std_logic;                        -- pulse: a program is complete (o_pairs, o_unsup)
    i_top, i_itop : in  std_logic_vector(9 downto 0);
    o_gif_valid   : out std_logic;
    o_gif_data    : out std_logic_vector(127 downto 0);
    o_gif_last    : out std_logic;
    i_gif_ready   : in  std_logic := '1';
    -- host port
    i_h_code_we   : in  std_logic;
    i_h_code_addr : in  std_logic_vector(10 downto 0);
    i_h_code_data : in  std_logic_vector(63 downto 0);
    i_h_vf_we     : in  std_logic := '0';
    i_h_vf_reg    : in  std_logic_vector(5 downto 0) := (others => '0');
    i_h_vf_data   : in  std_logic_vector(127 downto 0) := (others => '0');
    i_h_vf_rreg   : in  std_logic_vector(5 downto 0) := (others => '0');
    o_h_vf_rd     : out std_logic_vector(127 downto 0);
    i_h_dm_we     : in  std_logic;
    i_h_dm_be     : in  std_logic_vector(3 downto 0) := "1111";
    i_h_dm_addr   : in  std_logic_vector(9 downto 0);
    i_h_dm_wd     : in  std_logic_vector(127 downto 0);
    o_h_dm_rdy    : out std_logic;
    o_h_dm_idle   : out std_logic;
    o_h_dm_rd     : out std_logic_vector(127 downto 0);
    i_h_vi_we     : in  std_logic := '0';
    i_h_vi_idx    : in  std_logic_vector(3 downto 0) := (others => '0');
    i_h_vi_wd     : in  std_logic_vector(15 downto 0) := (others => '0');
    o_vi          : out std_logic_vector(255 downto 0);
    i_h_q_we, i_h_i_we, i_h_r_we, i_h_p_we : in std_logic := '0';
    i_h_st_we, i_h_mac_we, i_h_clip_we : in std_logic := '0';
    i_h_wd        : in  std_logic_vector(31 downto 0) := (others => '0');
    o_q, o_i, o_r : out std_logic_vector(31 downto 0);
    o_stat_d      : out std_logic_vector(1 downto 0);
    o_mac         : out std_logic_vector(15 downto 0);
    o_status      : out std_logic_vector(11 downto 0);
    o_clip        : out std_logic_vector(23 downto 0);
    o_c_dual, o_c_rb, o_c_pwait, o_c_copy : out std_logic_vector(31 downto 0);
    o_c_ferr      : out std_logic_vector(31 downto 0)     -- reads of flags that the core does not have (see above, must be 0)
  );
end entity vu1_dual;

architecture rtl of vu1_dual is
  constant NR : natural := 152;
  subtype rv_t is std_logic_vector(NR - 1 downto 0);
  type rv2_t is array (0 to 1) of rv_t;
  type v128_t is array (0 to 1) of std_logic_vector(127 downto 0);
  type v32_t is array (0 to 1) of std_logic_vector(31 downto 0);
  type v16_t is array (0 to 1) of std_logic_vector(15 downto 0);
  type v14_t is array (0 to 1) of std_logic_vector(13 downto 0);
  type v10_t is array (0 to 1) of std_logic_vector(9 downto 0);
  type v6_t is array (0 to 1) of std_logic_vector(5 downto 0);
  type v4_t is array (0 to 1) of std_logic_vector(3 downto 0);
  type v256_t is array (0 to 1) of std_logic_vector(255 downto 0);
  subtype b2_t is std_logic_vector(0 to 1);

  -- cores
  signal c_start, c_running, c_done, c_ended, c_hold, c_abort, c_spec, c_quiet, c_mconf, c_mcn, c_phold : b2_t;
  signal c_psink, c_pz : b2_t;
  type ltw_t is array (0 to 1) of std_logic_vector(4 * PRED - 1 downto 0);
  signal c_ltw : ltw_t;
  signal c_mcl : v4_t;
  signal c_pc, c_tpc : v14_t;
  signal c_top, c_itop : v10_t;
  signal c_pairs, c_unsup, c_q, c_i, c_r, c_p, c_hwd : v32_t;
  signal c_evrd, c_evwr, c_inh : rv2_t;
  type sv2_t is array (0 to 1) of std_logic_vector(131 downto 0);
  signal c_evsr, c_evsg : sv2_t;
  signal rds, sgn : sv2_t := (others => (others => '0'));
  signal sc_todo : rv_t := (others => '0');
  signal c_stwe : v16_t;
  signal c_sta, c_mca, c_dma : v10_t;
  signal c_std, c_dmwd, c_dmrd, c_vfd, c_vfrd, c_gd : v128_t;
  signal c_dmwe, c_dmfwd, c_dmrdy, c_dmidle, c_gv, c_gl, c_grdy : b2_t;
  signal c_dmbe, c_vfl : v4_t;
  signal c_vfwe, c_viwe, c_qwe, c_iwe, c_rwe, c_pwe : b2_t;
  signal c_vfreg, c_vfrreg : v6_t;
  signal c_viidx : v4_t;
  signal c_viwd : v16_t;
  signal c_vi : v256_t;
  type v2_t is array (0 to 1) of std_logic_vector(1 downto 0);
  type v12_t is array (0 to 1) of std_logic_vector(11 downto 0);
  type v24_t is array (0 to 1) of std_logic_vector(23 downto 0);
  signal c_statd : v2_t;
  signal c_mac : v16_t;
  signal c_status : v12_t;
  signal c_clip : v24_t;

  -- programs
  type ph_t is (P_RUN, P_DRAIN, P_HOLD, P_SCHK, P_RCOPY, P_RBWAIT, P_MREST, P_MREST2, P_RST);
  signal ph : ph_t := P_RUN;
  type kind_t is (K_SINGLE, K_COMMIT, K_ROLLB);
  signal cp_kind : kind_t := K_SINGLE;
  signal cp_todo : rv_t := (others => '0');
  signal act, rb, rb_d : b2_t := "00";
  signal spec, fsp : b2_t := "00";
  signal fc_cnt : natural range 0 to 3 := 0;
  -- copy and sign test: the register of the last clock (62: none yet, 63: no more registers) and its lanes
  signal cp_n, sc_n : natural range 0 to 63 := 62;
  signal cp_m, sc_m : std_logic_vector(3 downto 0) := "0000";
  signal c_fmwe, c_fswe, c_fcwe, c_fold : b2_t;
  type v52_t is array (0 to 1) of std_logic_vector(51 downto 0);
  signal c_foldd : v52_t;
  signal old, last : natural range 0 to 1 := 0;
  signal stale, wr, rd : rv2_t := (others => (others => '0'));
  signal vol : rv_t := (others => '0');
  signal pz_cnt : natural range 0 to 65535 := 0;
  signal pc_r : v14_t := (others => (others => '0'));
  signal top_r, itop_r : v10_t := (others => (others => '0'));
  signal free, two : std_logic;
  signal yng : natural range 0 to 1;
  signal conf_y : std_logic;

  -- store queues: tag (142, 1 = host write), lanes (141 .. 138), address (137 .. 128), data
  constant OW : natural := 143;
  type ow_t is array (0 to 1) of std_logic_vector(OW - 1 downto 0);
  signal oq_we, oq_full, oq_afull, oq_v, oq_re, oq_empty : b2_t;
  signal oq_wd, oq_d : ow_t;
  signal drain_ok : b2_t;
  -- host write register
  signal sk_v : std_logic := '0';
  signal sk_be : std_logic_vector(3 downto 0) := "0000";
  signal sk_a : std_logic_vector(9 downto 0) := (others => '0');
  signal sk_d : std_logic_vector(127 downto 0) := (others => '0');
  signal sk_go : std_logic;
  -- sk_c = 1: the core sk_l has the host write, the queue entry comes in the first clock without a store of that core
  signal sk_c, sk_ow : std_logic := '0';
  signal sk_l : natural range 0 to 1 := 0;

  -- packet FIFOs: mark (129), last (128), data
  type pw_t is array (0 to 1) of std_logic_vector(129 downto 0);
  signal pf_we, pf_full, pf_v, pf_re, pf_mark, pf_undo, pf_empty : b2_t;
  signal pf_wd, pf_d : pw_t;
  signal ord : std_logic_vector(0 to 15) := (others => '0');
  signal ord_h, ord_t : unsigned(3 downto 0) := (others => '0');
  signal ord_n : unsigned(4 downto 0) := (others => '0');
  signal sel : natural range 0 to 1;
  signal mk_push : b2_t;

  -- lane table: the addresses and the lanes that gave a conflict. lt_*: the write of an entry into the two cores
  type pa_t is array (0 to PRED - 1) of std_logic_vector(9 downto 0);
  type pm_t is array (0 to PRED - 1) of std_logic_vector(3 downto 0);
  signal pr_a : pa_t := (others => (others => '0'));
  signal pr_m : pm_t := (others => (others => '0'));
  signal pr_v : std_logic_vector(0 to PRED - 1) := (others => '0');
  signal pr_p : natural range 0 to PRED - 1 := 0;
  signal lt_we, lt_new : std_logic := '0';
  signal lt_idx : natural range 0 to PRED - 1 := 0;
  signal lt_a : std_logic_vector(9 downto 0) := (others => '0');
  signal lt_m : std_logic_vector(3 downto 0) := "0000";

  signal n_dual, n_rb, n_pwait, n_copy, n_ferr, n_sbad : unsigned(31 downto 0) := (others => '0');
  signal ret_pairs, ret_unsup : std_logic_vector(31 downto 0) := (others => '0');
  signal ret_q : std_logic := '0';

  -- first register of a set: 0 .. 32 VF and ACC, 33 .. 48 VI, 49 Q, 50 P, 51 I, 52 R, 63 none
  function first_reg(v : rv_t) return natural is
  begin
    for n in 0 to 32 loop
      if v(4 * n + 3 downto 4 * n) /= "0000" then return n; end if;
    end loop;
    for k in 0 to 15 loop
      if v(132 + k) = '1' then return 33 + k; end if;
    end loop;
    for k in 0 to 3 loop
      if v(148 + k) = '1' then return 49 + k; end if;
    end loop;
    return 63;
  end function;
begin
  two  <= act(0) and act(1);
  yng  <= 1 - old;                                         -- the core of the younger program (two = 1)
  -- a start is possible: no retire in work, the host write register is empty, the order list has space
  p_free : process (all)
    variable b : natural range 0 to 1;
  begin
    free <= '0';
    b := 1 - old;
    if ph = P_RUN and sk_v = '0' and ord_n < 14 and rst = '0' then
      if act = "00" then
        if c_dmidle(last) = '1' and c_running(last) = '0' then free <= '1'; end if;
      elsif two = '0' then
        -- the other core starts the younger program: it must have all stores of the running program
        if c_ended(old) = '0' and oq_empty(old) = '1' and oq_empty(b) = '1' and c_dmidle(b) = '1' and
           c_dmidle(old) = '1' and c_running(b) = '0' then
          free <= '1';
        end if;
      end if;
    end if;
  end process p_free;
  o_free <= free;

  g_core : for c in 0 to 1 generate
    constant CRAM : string := "auto";
  begin
    u_core : entity work.vu1_core
      generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN, HOVL => true, SPEC => true, NLT => PRED)
      port map (
        clk => clk, rst => rst, i_start => c_start(c), i_start_pc => c_pc(c), o_running => c_running(c),
        o_done => c_done(c), o_ended => c_ended(c), o_xk_busy => open, o_h_prot => open, o_tpc => c_tpc(c),
        o_pairs => c_pairs(c), o_unsup => c_unsup(c), i_top => c_top(c), i_itop => c_itop(c),
        o_kick => open, o_kick_addr => open,
        o_gif_valid => c_gv(c), o_gif_data => c_gd(c), o_gif_last => c_gl(c), i_gif_ready => c_grdy(c),
        i_h_code_we => i_h_code_we, i_h_code_addr => i_h_code_addr, i_h_code_data => i_h_code_data,
        i_h_vf_we => c_vfwe(c), i_h_vf_reg => c_vfreg(c), i_h_vf_data => c_vfd(c), i_h_vf_rreg => c_vfrreg(c),
        o_h_vf_rd => c_vfrd(c),
        i_h_dm_we => c_dmwe(c), i_h_dm_be => c_dmbe(c), i_h_dm_addr => c_dma(c), i_h_dm_wd => c_dmwd(c),
        o_h_dm_rdy => c_dmrdy(c), o_h_dm_idle => c_dmidle(c), o_h_dm_rd => c_dmrd(c),
        i_h_vi_we => c_viwe(c), i_h_vi_idx => c_viidx(c), i_h_vi_wd => c_viwd(c), o_vi => c_vi(c),
        i_h_q_we => c_qwe(c), i_h_i_we => c_iwe(c), i_h_r_we => c_rwe(c), i_h_p_we => c_pwe(c),
        i_h_st_we => c_fswe(c), i_h_mac_we => c_fmwe(c), i_h_clip_we => c_fcwe(c), i_h_wd => c_hwd(c),
        o_q => c_q(c), o_i => c_i(c), o_r => c_r(c), o_stat_d => c_statd(c), o_mac => c_mac(c),
        o_status => c_status(c), o_clip => c_clip(c),
        i_hold => c_hold(c), i_abort => c_abort(c), o_ev_rd => c_evrd(c), o_ev_wr => c_evwr(c),
        o_ev_ld => open, o_ev_ld_a => open, o_ev_st_we => c_stwe(c), o_ev_st_a => c_sta(c),
        o_ev_st_d => c_std(c), o_ev_pk => open, o_ev_pk_a => open, o_p => c_p(c), i_h_vf_lanes => c_vfl(c),
        i_spec => c_spec(c), i_h_dm_fwd => c_dmfwd(c), o_mconf => c_mconf(c), o_mconf_a => c_mca(c),
        o_hq_fwd => open, o_quiet => c_quiet(c), o_ld_pre => open,
        i_lt_we => lt_we, i_lt_new => lt_new, i_lt_idx => lt_idx, i_lt_a => lt_a, i_lt_m => lt_m,
        i_got => c_ltw(1 - c), o_ltw => c_ltw(c), o_mconf_l => c_mcl(c), o_mconf_n => c_mcn(c), o_phold => c_phold(c),
        i_inh => c_inh(c), o_psink => c_psink(c), o_pz => c_pz(c), i_fold_en => fsp(c), i_fold_we => c_fold(c), i_fold_d => c_foldd(c),
        o_ev_sr => c_evsr(c), o_ev_sg => c_evsg(c));

    u_oq : entity work.vu_sfifo
      generic map (W => OW, LOG2 => OQ_LOG2)
      port map (clk => clk, rst => rst, i_we => oq_we(c), i_d => oq_wd(c), o_full => oq_full(c),
        o_afull => oq_afull(c), o_valid => oq_v(c), o_d => oq_d(c), i_re => oq_re(c), o_empty => oq_empty(c));

    u_pf : entity work.vu_sfifo
      generic map (W => 130, LOG2 => PF_LOG2)
      port map (clk => clk, rst => rst, i_we => pf_we(c), i_d => pf_wd(c), o_full => pf_full(c),
        o_afull => open, i_mark => pf_mark(c), i_undo => pf_undo(c), o_valid => pf_v(c), o_d => pf_d(c),
        i_re => pf_re(c), o_empty => pf_empty(c));

    c_pc(c)   <= i_start_pc when ph = P_RUN else pc_r(c);
    c_top(c)  <= i_top when c_start(c) = '1' and ph = P_RUN else top_r(c);
    c_itop(c) <= i_itop when c_start(c) = '1' and ph = P_RUN else itop_r(c);
    c_spec(c) <= spec(c);
    c_inh(c)  <= (stale(c) or vol) and not wr(c) when spec(c) = '1' else (others => '0');
    -- the packets of a stopped program do not go into the FIFO
    c_grdy(c)  <= '1' when rb(c) = '1' else not pf_full(c) and not mk_push(c);
    pf_we(c)   <= mk_push(c) or (c_gv(c) and c_grdy(c) and not rb(c));
    pf_wd(c)   <= ('1' & '0' & x"00000000000000000000000000000000") when mk_push(c) = '1' else ('0' & c_gl(c) & c_gd(c));
    pf_mark(c) <= mk_push(c);
    pf_undo(c) <= rb(c) and not rb_d(c);
    -- the queue of core c goes to the other core, but not the queue of a younger program
    drain_ok(c) <= '1' when (ph = P_RUN or ph = P_DRAIN) and not (two = '1' and old /= c) else '0';
  end generate g_core;

  -- the start pulses
  p_start : process (all)
  begin
    c_start <= "00";
    if ph = P_RST then
      c_start(last) <= '1';
    elsif i_start = '1' and free = '1' then
      if act = "00" then c_start(last) <= '1'; else c_start(1 - old) <= '1'; end if;
    end if;
  end process p_start;

  -- the data memory writes of the cores, the store queues, the host write register
  p_dm : process (all)
    variable d, c : natural range 0 to 1;
    variable fw : b2_t;
    variable o, y : natural range 0 to 1;
  begin
    o := old; y := 1 - old;
    oq_re <= "00"; sk_go <= '0'; fw := "00";
    for i in 0 to 1 loop
      c_dmwe(i) <= '0'; c_dmbe(i) <= "1111"; c_dma(i) <= i_h_dm_addr; c_dmwd(i) <= (others => '0'); c_dmfwd(i) <= '0';
    end loop;
    if ph = P_MREST then
      -- restore: a host write of the queue goes to the two cores, a store address goes to the read port of the older core
      if oq_v(y) = '1' then
        if oq_d(y)(142) = '1' then
          for i in 0 to 1 loop
            c_dmwe(i) <= c_dmrdy(o) and c_dmrdy(y); c_dmbe(i) <= oq_d(y)(141 downto 138);
            c_dma(i) <= oq_d(y)(137 downto 128); c_dmwd(i) <= oq_d(y)(127 downto 0);
          end loop;
          oq_re(y) <= c_dmrdy(o) and c_dmrdy(y);
        else
          c_dma(o) <= oq_d(y)(137 downto 128);
        end if;
      end if;
    elsif ph = P_MREST2 then
      c_dmwe(y) <= '1'; c_dma(y) <= oq_d(y)(137 downto 128); c_dmwd(y) <= c_dmrd(o);
      oq_re(y) <= '1';
    else
      for i in 0 to 1 loop
        d := i; c := 1 - i;
        if drain_ok(c) = '1' and oq_v(c) = '1' and c_dmrdy(d) = '1' then
          c_dmwe(d) <= '1'; c_dmbe(d) <= oq_d(c)(141 downto 138); c_dma(d) <= oq_d(c)(137 downto 128);
          c_dmwd(d) <= oq_d(c)(127 downto 0); c_dmfwd(d) <= spec(d);
          oq_re(c) <= '1'; fw(d) := '1';
        end if;
      end loop;
      -- the host write: to the core of the newest program and into its queue (in a clock without a store)
      if ph = P_RUN and sk_v = '1' and sk_c = '0' and fw(last) = '0' and c_dmrdy(last) = '1' and oq_afull(last) = '0' then
        c_dmwe(last) <= '1'; c_dmbe(last) <= sk_be; c_dma(last) <= sk_a; c_dmwd(last) <= sk_d;
        sk_go <= '1';
      end if;
    end if;
    sk_ow <= '0';
    for i in 0 to 1 loop
      oq_we(i) <= '0';
      oq_wd(i) <= '0' & c_stwe(i)(12) & c_stwe(i)(8) & c_stwe(i)(4) & c_stwe(i)(0) & c_sta(i) & c_std(i);
      if c_stwe(i) /= x"0000" then
        oq_we(i) <= '1';
      elsif sk_c = '1' and i = sk_l then
        oq_we(i) <= '1'; sk_ow <= '1';
        oq_wd(i) <= '1' & sk_be & sk_a & sk_d;
      end if;
    end loop;
  end process p_dm;
  o_h_dm_rdy  <= not sk_v;
  o_h_dm_idle <= '1' when sk_v = '0' and c_dmidle = "11" and oq_empty = "11" else '0';
  o_h_dm_rd   <= c_dmrd(last);

  -- register copy and the host register ports
  p_reg : process (all)
    variable n : natural range 0 to 63;
    variable s, d : natural range 0 to 1;
  begin
    for i in 0 to 1 loop
      c_vfwe(i) <= i_h_vf_we; c_vfreg(i) <= i_h_vf_reg; c_vfd(i) <= i_h_vf_data; c_vfl(i) <= "1111";
      c_vfrreg(i) <= i_h_vf_rreg;
      c_viwe(i) <= i_h_vi_we; c_viidx(i) <= i_h_vi_idx; c_viwd(i) <= i_h_vi_wd;
      c_qwe(i) <= i_h_q_we; c_iwe(i) <= i_h_i_we; c_rwe(i) <= i_h_r_we; c_pwe(i) <= i_h_p_we; c_hwd(i) <= i_h_wd;
      c_fmwe(i) <= i_h_mac_we; c_fswe(i) <= i_h_st_we; c_fcwe(i) <= i_h_clip_we;
      c_fold(i) <= '0'; c_foldd(i) <= c_clip(1 - i) & c_status(1 - i) & c_mac(1 - i);
    end loop;
    if ph = P_SCHK then
      -- the sign test reads the registers of the older core
      n := sc_n;
      if n <= 32 then c_vfrreg(old) <= std_logic_vector(to_unsigned(n, 6)); end if;
    end if;
    if ph = P_RCOPY then
      s := old; d := 1 - old;
      n := cp_n;
      c_vfwe <= "00"; c_viwe <= "00"; c_qwe <= "00"; c_iwe <= "00"; c_rwe <= "00"; c_pwe <= "00";
      if n <= 32 then
        c_vfrreg(s) <= std_logic_vector(to_unsigned(n, 6));
        c_vfwe(d) <= '1'; c_vfreg(d) <= std_logic_vector(to_unsigned(n, 6)); c_vfd(d) <= c_vfrd(s);
        c_vfl(d) <= cp_m;
      elsif n <= 48 then
        c_viwe(d) <= '1'; c_viidx(d) <= std_logic_vector(to_unsigned(n - 33, 4));
        c_viwd(d) <= c_vi(s)(16 * (n - 33) + 15 downto 16 * (n - 33));
      elsif n = 49 then c_qwe(d) <= '1'; c_hwd(d) <= c_q(s);
      elsif n = 50 then c_pwe(d) <= '1'; c_hwd(d) <= c_p(s);
      elsif n = 51 then c_iwe(d) <= '1'; c_hwd(d) <= c_i(s);
      elsif n = 52 then c_rwe(d) <= '1'; c_hwd(d) <= c_r(s);
      elsif n = 63 and cp_kind = K_COMMIT then
        c_fold(d) <= '1';                                     -- the last clock of the copy
      elsif n = 63 and cp_kind = K_ROLLB then
        -- the flags of the older core for the program that starts again
        c_hwd(d) <= (others => '0');
        case fc_cnt is
          when 0 => c_fmwe(d) <= '1'; c_hwd(d)(15 downto 0) <= c_mac(s);
          when 1 => c_fswe(d) <= '1'; c_hwd(d)(11 downto 0) <= c_status(s);
          when 2 => c_fcwe(d) <= '1'; c_hwd(d)(23 downto 0) <= c_clip(s);
          when others => null;
        end case;
      end if;
    end if;
  end process p_reg;

  -- conflicts of the younger program, the predictor wait, hold and abort
  p_conf : process (all)
    variable o, y : natural range 0 to 1;
    variable newrd : rv_t;
  begin
    o := old; y := 1 - old;
    newrd := c_evrd(y) and not wr(y) and not c_inh(y);
    conf_y <= '0';
    if two = '1' and rb(y) = '0' then
      if (c_evwr(o) and (rd(y) or newrd)) /= (rv_t'range => '0') or c_mconf(y) = '1' or c_psink(y) = '1' then
        conf_y <= '1';
      end if;
    end if;
    c_hold <= "00"; c_abort <= "00";
    for i in 0 to 1 loop
      if oq_afull(i) = '1' then c_hold(i) <= '1'; end if;
      if rb(i) = '1' and rb_d(i) = '0' then c_abort(i) <= '1'; end if;
    end loop;
    if (ph = P_HOLD or ph = P_SCHK or ph = P_RCOPY) and two = '1' then c_hold(y) <= '1'; end if;
  end process p_conf;

  -- output of the packets in the order of the programs
  sel <= 1 when ord(to_integer(ord_h)) = '1' else 0;
  o_gif_valid <= '1' when ord_n /= 0 and pf_v(sel) = '1' and pf_d(sel)(129) = '0' else '0';
  o_gif_data  <= pf_d(sel)(127 downto 0);
  o_gif_last  <= pf_d(sel)(128);
  p_pfre : process (all)
  begin
    pf_re <= "00";
    if ord_n /= 0 and pf_v(sel) = '1' then
      if pf_d(sel)(129) = '1' or i_gif_ready = '1' then pf_re(sel) <= '1'; end if;
    end if;
  end process p_pfre;

  p_main : process (clk)
    variable o, y : natural range 0 to 1;
    variable newrd : rv_t;
    variable wrn : rv2_t;
    variable n : natural range 0 to 63;
    variable ok : boolean;
    variable on_v : unsigned(4 downto 0);
    variable todo : rv_t;
    variable hit : boolean;

    procedure retire(c : natural) is
    begin
      act(c) <= '0';
      ret_q <= '1'; ret_pairs <= c_pairs(c); ret_unsup <= c_unsup(c);
    end procedure;
  begin
    if rising_edge(clk) then
      o := old; y := 1 - old;
      ret_q <= '0';
      mk_push <= "00";
      rb_d <= rb;

      -- host write register
      if sk_go = '1' then sk_c <= '1'; sk_l <= last; end if;
      if sk_ow = '1' then sk_v <= '0'; sk_c <= '0'; end if;
      if i_h_dm_we = '1' and sk_v = '0' then
        sk_v <= '1'; sk_be <= i_h_dm_be; sk_a <= i_h_dm_addr; sk_d <= i_h_dm_wd;
      end if;

      -- the order list of the packets
      on_v := ord_n;
      if ord_n /= 0 and pf_v(sel) = '1' and pf_d(sel)(129) = '1' then
        ord_h <= ord_h + 1; on_v := on_v - 1;
      end if;

      -- register sets
      wrn := wr;
      if two = '1' then wrn(y) := wr(y) or c_evwr(y); end if;
      newrd := c_evrd(y) and not wr(y) and not c_inh(y);
      for c in 0 to 1 loop
        if c_psink(c) = '1' and spec(c) = '0' then n_ferr <= n_ferr + 1; end if;
        stale(c) <= (stale(c) and not (c_evwr(c) and not wrn(1 - c))) or (c_evwr(1 - c) and not wrn(c));
      end loop;
      if two = '1' then
        wr(y) <= wrn(y);
        rd(y) <= rd(y) or newrd;
        for k in 4 to 131 loop
          if c_evsr(y)(k) = '1' and wr(y)(k) = '0' then
            rds(y)(k) <= '1'; sgn(y)(k) <= c_evsg(y)(k);
          end if;
        end loop;
        if conf_y = '1' then rb(y) <= '1'; end if;
        if rb(y) = '0' then vol <= vol or (c_evwr(o) and (rd(y) or newrd)); end if;
        n_dual <= n_dual + 1;
        if c_phold(y) = '1' then n_pwait <= n_pwait + 1; end if;
      end if;

      -- lane table: a memory conflict with a qword adds its address, or it adds the lanes to the entry
      lt_we <= '0';
      if two = '1' and c_mconf(y) = '1' and c_mcn(y) = '0' and rb(y) = '0' then
        hit := false;
        for i in 0 to PRED - 1 loop
          if pr_v(i) = '1' and pr_a(i) = c_mca(y) then
            hit := true;
            pr_m(i) <= pr_m(i) or c_mcl(y);
            lt_we <= '1'; lt_new <= '0'; lt_idx <= i; lt_a <= c_mca(y); lt_m <= pr_m(i) or c_mcl(y);
          end if;
        end loop;
        if not hit then
          pr_a(pr_p) <= c_mca(y); pr_v(pr_p) <= '1'; pr_m(pr_p) <= c_mcl(y);
          lt_we <= '1'; lt_new <= '1'; lt_idx <= pr_p; lt_a <= c_mca(y); lt_m <= c_mcl(y);
          if pr_p = PRED - 1 then pr_p <= 0; else pr_p <= pr_p + 1; end if;
        end if;
      end if;

      case ph is
        when P_RUN =>
          if i_start = '1' and free = '1' then
            if act = "00" then
              act(last) <= '1'; old <= last; spec(last) <= '0'; fsp(last) <= '0';
              pc_r(last) <= i_start_pc; top_r(last) <= i_top; itop_r(last) <= i_itop;
              ord(to_integer(ord_t)) <= '1' when last = 1 else '0';
            else
              act(y) <= '1'; spec(y) <= '1'; fsp(y) <= '1'; last <= y;
              wr(y) <= (others => '0'); rd(y) <= (others => '0'); rb(y) <= '0';
              rds(y) <= (others => '0');
              pc_r(y) <= i_start_pc; top_r(y) <= i_top; itop_r(y) <= i_itop;
              ord(to_integer(ord_t)) <= '1' when y = 1 else '0';
            end if;
            ord_t <= ord_t + 1; on_v := on_v + 1;
          elsif act(o) = '1' and c_ended(o) = '1' and c_running(o) = '0' then
            ph <= P_DRAIN; pz_cnt <= 0;
          end if;
        when P_DRAIN =>
          n_copy <= n_copy + 1;
          ok := c_done(o) = '1' and pf_full(o) = '0';
          if act(y) = '1' then ok := ok and oq_empty(o) = '1' and c_dmidle(y) = '1'; end if;
          if ok then
            if act(y) = '0' then
              cp_todo <= stale(y); cp_kind <= K_SINGLE; ph <= P_RCOPY; cp_n <= 62;
            elsif rb(y) = '1' then
              ph <= P_RBWAIT;
            elsif c_pz(y) = '1' then
              -- the younger program has a poison: wait until it is gone. The program ends first, or the limit: again.
              if (c_ended(y) = '1' and c_running(y) = '0') or pz_cnt >= PZ_WAIT then rb(y) <= '1'; else pz_cnt <= pz_cnt + 1; end if;
            else
              ph <= P_HOLD;
            end if;
          end if;
        when P_HOLD =>
          n_copy <= n_copy + 1;
          -- conf_y sets rb(y) one clock later. P_SCHK also reads rb(y), thus a late conflict is not lost.
          if rb(y) = '1' then
            ph <= P_RBWAIT;
          elsif c_quiet(y) = '1' then
            if c_pz(y) = '1' then ph <= P_DRAIN;                -- a pair after the test gave a poison
            else
              sc_todo <= (others => '0'); sc_todo(131 downto 0) <= rds(y); ph <= P_SCHK; sc_n <= 62;
            end if;
          end if;
        when P_SCHK =>
          -- the signs that the younger program used must be the signs of the final values of the older program
          n_copy <= n_copy + 1;
          -- stage 1: the next register. Stage 2 (sc_n): the compare with the read port of the older core.
          n := first_reg(sc_todo);
          sc_n <= n;
          if n <= 32 then
            sc_m <= sc_todo(4 * n + 3 downto 4 * n);
            sc_todo(4 * n + 3 downto 4 * n) <= "0000";
          end if;
          if rb(y) = '1' then
            ph <= P_RBWAIT;
          elsif sc_n <= 32 then
            ok := true;
            for l in 0 to 3 loop
              if sc_m(l) = '1' and c_vfrd(o)(32 * l + 31) /= sgn(y)(4 * sc_n + l) then ok := false; end if;
            end loop;
            if not ok then rb(y) <= '1'; n_sbad <= n_sbad + 1; ph <= P_RBWAIT; end if;
          elsif sc_n = 63 then
            cp_todo <= stale(y); cp_kind <= K_COMMIT; ph <= P_RCOPY; cp_n <= 62;
          end if;
        when P_RCOPY =>
          n_copy <= n_copy + 1;
          -- stage 1: the next register (cp_n, cp_m). Stage 2: p_reg copies cp_n.
          n := first_reg(cp_todo);
          cp_n <= n;
          if n <= 32 then cp_m <= cp_todo(4 * n + 3 downto 4 * n); end if;
          todo := cp_todo;
          if n <= 32 then todo(4 * n + 3 downto 4 * n) := "0000";
          elsif n <= 48 then todo(132 + n - 33) := '0';
          elsif n <= 52 then todo(148 + n - 49) := '0';
          end if;
          cp_todo <= todo;
          if cp_n = 63 and cp_kind = K_ROLLB and fc_cnt < 3 then
            fc_cnt <= fc_cnt + 1;
          elsif cp_n = 63 then
            fc_cnt <= 0;
            retire(o); mk_push(o) <= '1';
            stale(y) <= (others => '0');
            case cp_kind is
              when K_SINGLE =>
                ph <= P_RUN;
              when K_COMMIT =>
                fsp(y) <= '0'; spec(y) <= '0'; old <= y; wr(y) <= (others => '0'); rd(y) <= (others => '0');
                ph <= P_RUN;
              when K_ROLLB =>
                spec(y) <= '0'; old <= y; wr(y) <= (others => '0'); rd(y) <= (others => '0');
                stale(o) <= (others => '0'); rb(y) <= '0'; fsp(y) <= '0';
                n_rb <= n_rb + 1;
                ph <= P_RST;
            end case;
          end if;
        when P_RBWAIT =>
          n_copy <= n_copy + 1;
          if c_ended(y) = '1' and c_done(y) = '1' and c_running(y) = '0' then ph <= P_MREST; end if;
        when P_MREST =>
          n_copy <= n_copy + 1;
          if oq_v(y) = '1' then
            if oq_d(y)(142) = '0' and c_dmidle(o) = '1' and c_dmrdy(y) = '1' then ph <= P_MREST2; end if;
          elsif oq_empty(y) = '1' and c_dmidle = "11" then
            cp_todo <= stale(y) or wr(y); cp_kind <= K_ROLLB; ph <= P_RCOPY; cp_n <= 62;
          end if;
        when P_MREST2 =>
          n_copy <= n_copy + 1;
          ph <= P_MREST;
        when P_RST =>
          -- the program of the stopped core starts again (c_start of p_start), alone
          ph <= P_RUN;
      end case;
      ord_n <= on_v;

      if rst = '1' then
        ph <= P_RUN; act <= "00"; spec <= "00"; rb <= "00"; rb_d <= "00"; old <= 0; last <= 0;
        stale <= (others => (others => '0')); wr <= (others => (others => '0')); rd <= (others => (others => '0'));
        sk_v <= '0'; sk_c <= '0'; ord_h <= (others => '0'); ord_t <= (others => '0'); ord_n <= (others => '0');
        pr_v <= (others => '0'); pr_p <= 0; lt_we <= '0';
        n_dual <= (others => '0'); n_rb <= (others => '0'); n_pwait <= (others => '0'); n_copy <= (others => '0');
        n_ferr <= (others => '0'); vol <= (others => '0'); n_sbad <= (others => '0');
        rds <= (others => (others => '0')); fsp <= "00"; fc_cnt <= 0;
      end if;
    end if;
  end process p_main;

  o_running <= '1' when act /= "00" or ph /= P_RUN else '0';
  o_done    <= '1' when act = "00" and ph = P_RUN and ord_n = 0 else '0';
  o_tpc     <= c_tpc(last);
  o_pairs   <= ret_pairs;
  o_unsup   <= ret_unsup;
  o_ret     <= ret_q;
  o_h_vf_rd <= c_vfrd(last);
  o_vi <= c_vi(last); o_q <= c_q(last); o_i <= c_i(last); o_r <= c_r(last);
  o_stat_d <= c_statd(last); o_mac <= c_mac(last); o_status <= c_status(last); o_clip <= c_clip(last);
  o_c_dual <= std_logic_vector(n_dual); o_c_rb <= std_logic_vector(n_rb);
  o_c_pwait <= std_logic_vector(n_pwait); o_c_copy <= std_logic_vector(n_copy);
  o_c_ferr <= std_logic_vector(n_ferr);
end architecture rtl;
