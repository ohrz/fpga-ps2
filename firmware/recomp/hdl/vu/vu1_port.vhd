-------------------------------------------------------------------------------
-- Title      : VU1 in the GIF stream: commands from the ring, PATH1 to gs_core (PLAN_PERFORMANCE)
-- File       : vu1_port.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-12
-------------------------------------------------------------------------------
-- Description:
-- The unit is between the GIF ring reader (gs_gifdma) and gs_core. It has vu1_core inside.
-- The quadwords of the ring go to gs_core with o_path = "11" (PATH3), as without the unit.
-- A GIF tag with FLG = 2 and the value VU1_MAGIC in the bits 47 .. 16 is a VU1 command. The unit
-- takes the tag and its NLOOP quadwords out of the stream. The software that walks the tags of the
-- ring sees a correct IMAGE packet.
-- Commands (bits of the tag, the payload has NLOOP quadwords):
--   op (71 .. 64) = 1  CODE: write the micro memory. addr (82 .. 72) is the first pair. Each quadword
--                      has two pairs: bits 63 .. 0 first, then bits 127 .. 64. In a pair the word
--                      hi is at the bits 63 .. 32. The address wraps at 2048.
--   op = 2             DATA: write the data memory. addr (81 .. 72) is the first qword. wl
--                      (96 .. 88, 1 or more), skip (104 .. 97) and wmask (120 .. 105) give the rules of
--                      the VIF UNPACK: the row of a quadword is its number in the cycle of wl
--                      quadwords (a maximum of 3). Lane j (word j) of the quadword changes only if the
--                      bit 4 * row + j of wmask is 1. After each wl quadwords the address goes
--                      forward by skip more. The address wraps at 1024.
--   op = 3             RUN: start the program. pc (85 .. 72) is the byte address, top (97 .. 88) and
--                      itop (107 .. 98) are the values for XTOP and XITOP. cont (bit 108) = 1 starts at
--                      the address after the last program (MSCNT). NLOOP must be 0.
-- The commands execute in the order of the ring. They wait in a FIFO and do not wait for gs_core:
-- VU1 makes the next PATH1 packets (XGKICK) while gs_core draws. The packets go to gs_core with
-- o_path = "01" through a FIFO of 2 ** PF_LOG2 quadwords (default 2048). A packet of the ring that is not a command goes the same way
-- as an internal command PASS (op 4, bits 19 .. 0: the number of quadwords with the tag). The executor writes its
-- quadwords into the PATH1 FIFO after the last XGKICK packet before it, with a path bit (bit 129 = 1: o_path = "11").
-- Thus the order of the ring data and of the PATH1 data is the order of the ring, and VU1 does not wait until
-- gs_core has the PATH1 packets (KNOWLEDGE K163).
-- A RUN command is complete when the program ended (o_ended of vu1_core). The last XGKICK packet can then still go
-- out. A quadword of a DATA command waits while this packet can still read its qword (o_h_prot, D2).
-- DOVL = true (KNOWLEDGE K194): a DATA command can write while a program runs, as VIF1 UNPACK on the PS2. The program
-- is in work from the start to o_ended (r_busy), and the executor goes on with the next commands. Only a DATA command
-- with sync = 0 (bit 121 of the tag) starts while r_busy = 1. CODE, RUN, PASS (without PB_LOG2) and DATA with sync = 1 wait for the end
-- of the program (as MPG, MSCAL and FLUSH on the PS2). The quadwords go to the host buffer of vu1_core (HOVL), which
-- writes in the clocks without a memory word and protects the qwords of the XGKICK packets. A RUN command waits until
-- the buffer is empty.
-- PB_LOG2 > 0 (needs DOVL, not DUAL, KNOWLEDGE K292): a PASS command also starts while a program runs. Its quadwords go
-- into a buffer of 2 ** PB_LOG2 - 1 quadwords (pass buffer). The buffer has these states: B_E empty. B_H the data goes
-- out after the end of the program in work. B_W the program ended, the last XGKICK packet can still go out. B_D the
-- buffer goes into the PATH1 FIFO, and vu1_core cannot give a PATH1 quadword. Thus a program that starts after the
-- PASS command sends its packets after the PASS data. A PASS command writes into the buffer in B_E and B_H, and in
-- B_W and B_D only while no program started after the program of the buffer data. Else it waits for B_E.
-- DUAL = true (needs DOVL, KNOWLEDGE K202): vu1_dual (two cores) in place of vu1_core. A RUN command without cont
-- also starts while a program runs, when vu1_dual can take it (o_free). The counters count the o_ret pulses. PASS
-- waits until no program runs and all PATH1 packets are out (o_done of vu1_dual).
-- Clocks: clk is the GS clock. vclk is the VU clock. The two clocks can be related or not related (D6 of
-- PLAN_PERFORMANCE). vu1_core and the command executor use vclk. The FIFOs (vu_xfifo) cross between the clocks. The
-- other signals between the clocks: rst (two registers in vclk), the idle state of the executor (two registers in
-- clk), and the counters (a copy in vclk on a request of clk, request and answer as toggles through two registers).
-- The design must limit the delay of the paths between the clocks (set_max_delay -datapath_only).
-- i_tag_reset (the GIF reset of gs_core) clears the tag state of the ring, not the commands in work.
-- o_busy = 1 while a quadword, a command, a program or a PATH1 quadword is in the unit (for the GIF idle value).
-- An open packet that waits for the next quadword of the ring is not busy (the same rule as gs_core).
-- o_runs, o_pairs, o_unsup: programs, pairs and unsupported words since the reset (clk registers, a copy of the vclk
-- counters each 64 clocks or more).
-- o_act (clk): the executor is not idle (a command, a program or an XGKICK packet is in work), through two registers.
-- o_xstall (clk): vu1_core has a PATH1 quadword and the PATH1 FIFO is full, through two registers. For the
-- counters VU1_ACT, VU1_BOTH and VU1_XSTALL of gs_regs (statistics, KNOWLEDGE K165).
-- o_run (clk): a program runs (start or wait for o_ended), through two registers. o_starve (clk): a CODE, DATA or PASS
-- command waits for the next quadword of the ring, through two registers. For VU1_RUN and VU1_STARVE (K168).
-- The registers of VU1 (VF, VI, ACC, Q, I, R, P, flags) start at 0 and keep their values between
-- the programs. No command writes them.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu1_port is
  generic (
    FAST  : boolean := false;
    EXACT : boolean := false;      -- false: the ps2::vuops rules of the compiled VU1 programs
    LEAN  : boolean := true;
    LBYP  : boolean := true;       -- K240: write-back bypass for the VF reads of the lower unit (not with DUAL)
    -- faster VU1 core (not with DUAL), a sum of: 1 vu_fmac with 4 clocks (LAT4, K243), 2 divide unit with radix 4
    -- (QFAST, K244), 4 shorter wait of the flag words (FLFAST, K249), 8 faster EFU (EITER = 3, K251), 16 shorter wait
    -- after ILW and ILWR (LDFAST, K252), 32 VF hazards for each lane (LHAZ, K253, needs LEAN), 64 early MAC and the
    -- lookup of the flags for the next pair (FLNEXT, K281, needs 4), 128 short path of LHAZ (HZLOC, M14-T2a, needs
    -- 33, the same decisions)
    VFAST : natural range 0 to 255 := 0;
    DOVL  : boolean := false;      -- true: DATA commands write while a program runs (see above)
    DUAL  : boolean := false;      -- true: vu1_dual in place of vu1_core (needs DOVL, see above)
    VU1_MAGIC : std_logic_vector(31 downto 0) := x"56553143";
    PF_LOG2   : positive := 11;     -- depth of the PATH1 FIFO: 2 ** PF_LOG2 quadwords
    PF_REG    : boolean := false;   -- output register of the PATH1 FIFO (OUT_REG of vu_xfifo, M14-T1d)
    -- true: vu_p1ddr behind the PATH1 FIFO (overflow ring in DDR, AXI master m_p1, K171)
    P1_DDR      : boolean := false;
    P1_BASE     : std_logic_vector(31 downto 0) := x"71000000";
    P1_LOG2_BLK : positive := 16;
    PB_LOG2     : natural := 0      -- 0: no pass buffer, else 2 ** PB_LOG2 - 1 quadwords (needs DOVL, not DUAL)
  );
  port (
    clk, rst : in  std_logic;
    vclk     : in  std_logic;
    i_tag_reset : in std_logic := '0';   -- GIF reset (clk): the next quadword of the ring is a tag
    -- GIF ring
    i_valid  : in  std_logic;
    o_ready  : out std_logic;
    i_data   : in  std_logic_vector(127 downto 0);
    -- gs_core
    o_valid  : out std_logic;
    i_ready  : in  std_logic;
    o_data   : out std_logic_vector(127 downto 0);
    o_path   : out std_logic_vector(1 downto 0);
    o_busy   : out std_logic;
    o_runs, o_pairs, o_unsup : out std_logic_vector(31 downto 0);
    o_act, o_xstall : out std_logic;
    o_run, o_starve : out std_logic;
    -- P1_DDR: spill mode of vu_p1ddr (clk), sticky AXI error, AXI4 master (128 bits, bursts of 16 beats)
    o_spill, o_p1_err : out std_logic;
    o_p1_awaddr  : out std_logic_vector(31 downto 0);
    o_p1_awlen   : out std_logic_vector(7 downto 0);
    o_p1_awvalid : out std_logic;
    i_p1_awready : in  std_logic := '0';
    o_p1_wdata   : out std_logic_vector(127 downto 0);
    o_p1_wlast   : out std_logic;
    o_p1_wvalid  : out std_logic;
    i_p1_wready  : in  std_logic := '0';
    i_p1_bresp   : in  std_logic_vector(1 downto 0) := "00";
    i_p1_bvalid  : in  std_logic := '0';
    o_p1_araddr  : out std_logic_vector(31 downto 0);
    o_p1_arlen   : out std_logic_vector(7 downto 0);
    o_p1_arvalid : out std_logic;
    i_p1_arready : in  std_logic := '0';
    i_p1_rdata   : in  std_logic_vector(127 downto 0) := (others => '0');
    i_p1_rresp   : in  std_logic_vector(1 downto 0) := "00";
    i_p1_rlast   : in  std_logic := '0';
    i_p1_rvalid  : in  std_logic := '0'
  );
end entity vu1_port;

architecture rtl of vu1_port is
  -- clk side
  type st_t is (T_TAG, T_CMD);
  signal st : st_t := T_TAG;
  signal in_v, out_v : std_logic := '0';
  signal in_d, out_d : std_logic_vector(127 downto 0) := (others => '0');
  signal out_p : std_logic_vector(1 downto 0) := "11";
  signal left : unsigned(19 downto 0) := (others => '0');
  signal in_take, out_acc, is_cmd : std_logic;
  signal n_body : unsigned(19 downto 0);
  signal cf_wv, cf_wr : std_logic;
  signal cf_wd : std_logic_vector(128 downto 0);
  signal pf_v, pf_pop, pf_hi : std_logic;
  -- the stream behind the PATH1 FIFO (or behind vu_p1ddr): bit 128 is the path bit (1 = ring data of PASS)
  signal sv, s_take, p1_ir, p1_spill : std_logic;
  signal sd : std_logic_vector(128 downto 0);
  signal pf_d : std_logic_vector(129 downto 0);
  -- vu_quiet = 1: no command is in the unit, no program runs and the PATH1 FIFO was empty for 24 clocks (o_busy).
  signal quiet : unsigned(4 downto 0) := to_unsigned(24, 5);
  signal vu_quiet : std_logic;
  signal hot : unsigned(4 downto 0) := (others => '0');
  signal ex_idle_f, ex_idle_f1 : std_logic := '1';
  signal xst_v, xst_f1, xst_f : std_logic := '0';
  signal run_v, run_f1, run_f, stv_v, stv_f1, stv_f : std_logic := '0';
  -- copy of the counters: request (clk) and answer (vclk) as toggles
  signal c_req, c_ack1, c_ack2, c_ack3 : std_logic := '0';
  signal c_tick : unsigned(5 downto 0) := (others => '0');
  signal v_req1, v_req2, v_req3, v_ack : std_logic := '0';
  signal h_runs, h_pairs, h_unsup : unsigned(31 downto 0) := (others => '0');      -- vclk: the copy
  signal o_runs_r, o_pairs_r, o_unsup_r : std_logic_vector(31 downto 0) := (others => '0');
  signal v_rst_s : std_logic_vector(1 downto 0) := (others => '1');
  signal v_rst : std_logic;
  attribute async_reg : string;
  attribute async_reg of ex_idle_f1, ex_idle_f, xst_f1, xst_f, run_f1, run_f, stv_f1, stv_f, c_ack1, c_ack2, v_req1, v_req2, v_rst_s : signal is "TRUE";
  -- vclk side
  type xs_t is (X_IDLE, X_CODE, X_CODE2, X_DATA, X_START, X_WAIT, X_PASS);
  signal xs : xs_t := X_IDLE;
  signal cq_v, cq_pop : std_logic;
  signal cq_d : std_logic_vector(128 downto 0);
  signal x_left : unsigned(19 downto 0) := (others => '0');
  signal x_caddr : unsigned(10 downto 0) := (others => '0');
  signal x_maddr : unsigned(9 downto 0) := (others => '0');
  signal x_wl : unsigned(8 downto 0) := (others => '0');
  signal x_cyc : unsigned(8 downto 0) := (others => '0');
  signal x_skip : unsigned(7 downto 0) := (others => '0');
  signal x_wmask : std_logic_vector(15 downto 0) := (others => '1');
  signal x_pc : std_logic_vector(13 downto 0) := (others => '0');
  signal x_top, x_itop : std_logic_vector(9 downto 0) := (others => '0');
  signal ex_idle : std_logic := '0';
  signal v_start, v_done, v_run, v_ended, v_xkb, v_prot : std_logic;
  signal v_tpc : std_logic_vector(13 downto 0);
  signal v_pairs, v_unsup : std_logic_vector(31 downto 0);
  signal code_we, dm_we : std_logic;
  signal code_d : std_logic_vector(63 downto 0);
  signal dm_be : std_logic_vector(3 downto 0);
  signal g_v, g_last, g_rdy : std_logic;
  signal pw_v, pw_rdy, pw_ring : std_logic;              -- input of the PATH1 FIFO: PATH1 of vu1_core or PASS data
  signal pw_d : std_logic_vector(127 downto 0);
  signal g_d : std_logic_vector(127 downto 0);
  signal n_runs, n_pairs, n_unsup : unsigned(31 downto 0) := (others => '0');
  signal r_busy : std_logic := '0';                      -- DOVL: a program is in work (start to o_ended)
  signal x_allow : std_logic;                            -- the command at the head of the FIFO can start
  signal v_rdy, v_hidle : std_logic;
  signal v_free, v_ret, v_busy, v_kb : std_logic;         -- DUAL: o_free, o_ret of vu1_dual, a program in work, packets
  -- pass buffer (PB_LOG2 > 0)
  constant PB : boolean := PB_LOG2 > 0 and DOVL and not DUAL;
  type pb_t is (B_E, B_H, B_W, B_D);
  signal pb_st : pb_t := B_E;
  signal pb_new : std_logic := '0';                      -- a program started after the program of the buffer data
  signal pb_we, pb_re, pb_wok, pb_full, pb_v, pb_empty : std_logic;
  signal pb_q : std_logic_vector(127 downto 0);
begin
  ---------------------------------------------------------------------------
  -- clk side: tags of the ring, commands, PATH1
  ---------------------------------------------------------------------------
  is_cmd <= '1' when in_d(59 downto 58) = "10" and in_d(47 downto 16) = VU1_MAGIC else '0';
  out_acc <= not out_v or i_ready;

  p_body : process (all)
    variable nreg : unsigned(4 downto 0);
    variable tot : unsigned(19 downto 0);
  begin
    nreg := '0' & unsigned(in_d(63 downto 60));
    if nreg = 0 then nreg := "10000"; end if;
    tot := unsigned(in_d(14 downto 0)) * nreg;
    case in_d(59 downto 58) is
      when "00" => n_body <= tot;
      when "01" => n_body <= resize(shift_right(resize(tot, 21) + 1, 1), 20);
      when others => n_body <= resize(unsigned(in_d(14 downto 0)), 20);
    end case;
  end process;

  p_take : process (all)
  begin
    in_take <= '0'; cf_wv <= '0';
    if in_v = '1' then
      case st is
        when T_TAG =>
          cf_wv <= '1';
          if is_cmd = '1' then in_take <= cf_wr; end if;   -- a ring packet: first the PASS command, then its data
        when T_CMD => cf_wv <= '1'; in_take <= cf_wr;
      end case;
    end if;
  end process;
  vu_quiet <= '1' when quiet = 24 else '0';
  p_cfwd : process (all)
    variable h : std_logic_vector(127 downto 0);
  begin
    h := (others => '0');
    h(71 downto 64) := x"04";
    h(19 downto 0) := std_logic_vector(n_body + 1);
    if st = T_CMD then cf_wd <= '0' & in_d;
    elsif is_cmd = '1' then cf_wd <= '1' & in_d;
    else cf_wd <= '1' & h; end if;
  end process;
  o_ready <= not in_v or in_take;
  s_take <= sv and out_acc;
  o_valid <= out_v; o_data <= out_d; o_path <= out_p;

  p_clk : process (clk)
  begin
    if rising_edge(clk) then
      ex_idle_f1 <= ex_idle; ex_idle_f <= ex_idle_f1;
      xst_f1 <= xst_v; xst_f <= xst_f1;
      run_f1 <= run_v; run_f <= run_f1; stv_f1 <= stv_v; stv_f <= stv_f1;
      -- counters: a new request each 64 clocks after the answer; the copy is stable when the answer comes
      c_ack1 <= v_ack; c_ack2 <= c_ack1; c_ack3 <= c_ack2;
      if c_ack3 /= c_ack2 then
        o_runs_r <= std_logic_vector(h_runs); o_pairs_r <= std_logic_vector(h_pairs); o_unsup_r <= std_logic_vector(h_unsup);
      end if;
      if c_ack2 = c_req then
        c_tick <= c_tick + 1;
        if c_tick = 63 then c_req <= not c_req; end if;
      end if;
      if hot /= 0 or ex_idle_f = '0' or pf_v = '1' or p1_spill = '1' or cf_wv = '1' then quiet <= (others => '0');
      elsif quiet /= 24 then quiet <= quiet + 1; end if;
      if hot /= 0 then hot <= hot - 1; end if;
      if in_take = '1' or in_v = '0' then in_v <= i_valid; in_d <= i_data; end if;
      if out_v = '1' and i_ready = '1' then out_v <= '0'; end if;
      if s_take = '1' then
        out_v <= '1'; out_d <= sd(127 downto 0);
        if sd(128) = '1' then out_p <= "11"; else out_p <= "01"; end if;
      end if;
      case st is
        when T_TAG =>
          if in_take = '1' then
            if is_cmd = '1' then
              hot <= (others => '1');
              if in_d(71 downto 64) /= x"03" and unsigned(in_d(14 downto 0)) /= 0 then
                st <= T_CMD; left <= resize(unsigned(in_d(14 downto 0)), 20);
              end if;
            end if;
          elsif in_v = '1' and cf_wr = '1' then   -- the PASS command is in the FIFO: the tag and the body follow
            hot <= (others => '1');
            st <= T_CMD; left <= n_body + 1;
          end if;
        when T_CMD =>
          if in_take = '1' then
            hot <= (others => '1');
            left <= left - 1;
            if left = 1 then st <= T_TAG; end if;
          end if;
      end case;
      -- GIF reset: the software sends it only when the unit is idle. It clears a packet that did not end.
      if i_tag_reset = '1' then st <= T_TAG; in_v <= '0'; out_v <= '0'; end if;
      if rst = '1' then
        st <= T_TAG; in_v <= '0'; out_v <= '0'; hot <= (others => '0'); quiet <= (others => '0');
        o_runs_r <= (others => '0'); o_pairs_r <= (others => '0'); o_unsup_r <= (others => '0');
      end if;
    end if;
  end process;
  o_busy <= '1' when in_v = '1' or out_v = '1' or vu_quiet = '0' else '0';
  o_act <= not ex_idle_f;
  o_xstall <= xst_f;
  o_run <= run_f;
  o_starve <= stv_f;

  -- commands: clk to vclk (bit 128 = 1: the tag of a command)
  u_cf : entity work.vu_xfifo
    generic map (DATA_W => 129, LOG2_DEPTH => 5, MEM_STYLE => "distributed")
    port map (rst => rst, wclk => clk, i_valid => cf_wv, o_ready => cf_wr, i_data => cf_wd,
              rclk => vclk, o_valid => cq_v, i_ready => cq_pop, o_data => cq_d);

  -- PATH1 and PASS data: vclk to clk (bit 129: ring data of PASS, bit 128: the last quadword of a PATH1 packet)
  u_pf : entity work.vu_xfifo
    generic map (DATA_W => 130, LOG2_DEPTH => PF_LOG2, MEM_STYLE => "block", OUT_REG => PF_REG)
    port map (rst => rst, wclk => vclk, i_valid => pw_v, o_ready => pw_rdy, i_data => pw_ring & g_last & pw_d,
              rclk => clk, o_valid => pf_v, i_ready => pf_pop, o_data => pf_d, o_rhalf => pf_hi);

  -- P1_DDR: overflow ring in DDR behind the PATH1 FIFO. It takes the quadwords when the FIFO is half full.
  g_p1 : if P1_DDR generate
    u_p1 : entity work.vu_p1ddr
      generic map (BASE => P1_BASE, LOG2_BLK => P1_LOG2_BLK, RQ_LOG2 => 6)
      port map (clk => clk, rst => rst, i_hi => pf_hi,
                i_valid => pf_v, o_ready => p1_ir, i_data => pf_d(129) & pf_d(127 downto 0),
                o_valid => sv, i_ready => out_acc, o_data => sd, o_spill => p1_spill, o_error => o_p1_err,
                o_awaddr => o_p1_awaddr, o_awlen => o_p1_awlen, o_awvalid => o_p1_awvalid, i_awready => i_p1_awready,
                o_wdata => o_p1_wdata, o_wlast => o_p1_wlast, o_wvalid => o_p1_wvalid, i_wready => i_p1_wready,
                i_bresp => i_p1_bresp, i_bvalid => i_p1_bvalid,
                o_araddr => o_p1_araddr, o_arlen => o_p1_arlen, o_arvalid => o_p1_arvalid, i_arready => i_p1_arready,
                i_rdata => i_p1_rdata, i_rresp => i_p1_rresp, i_rlast => i_p1_rlast, i_rvalid => i_p1_rvalid);
    pf_pop <= pf_v and p1_ir;
  end generate g_p1;
  g_no_p1 : if not P1_DDR generate
    sv <= pf_v; sd <= pf_d(129) & pf_d(127 downto 0); pf_pop <= pf_v and out_acc; p1_spill <= '0';
    o_p1_err <= '0'; o_p1_awaddr <= (others => '0'); o_p1_awlen <= (others => '0'); o_p1_awvalid <= '0';
    o_p1_wdata <= (others => '0'); o_p1_wlast <= '0'; o_p1_wvalid <= '0';
    o_p1_araddr <= (others => '0'); o_p1_arlen <= (others => '0'); o_p1_arvalid <= '0';
  end generate g_no_p1;
  o_spill <= p1_spill;
  g_nopb : if not PB generate
    -- X_PASS writes only when the XGKICK unit is idle (v_xkb = 0). Until then the last XGKICK packet goes out.
    pw_ring <= '1' when xs = X_PASS and v_xkb = '0' else '0';
    pw_v    <= cq_v when pw_ring = '1' else g_v;
    pw_d    <= cq_d(127 downto 0) when pw_ring = '1' else g_d;
    g_rdy   <= pw_rdy when pw_ring = '0' else '0';
    pb_we <= '0'; pb_re <= '0'; pb_wok <= '0'; pb_full <= '0'; pb_v <= '0'; pb_empty <= '1'; pb_q <= (others => '0');
  end generate g_nopb;
  g_pb : if PB generate
    u_pb : entity work.vu_sfifo
      generic map (W => 128, LOG2 => PB_LOG2, STYLE => "block")
      port map (clk => vclk, rst => v_rst, i_we => pb_we, i_d => cq_d(127 downto 0), o_full => pb_full, o_afull => open,
                o_valid => pb_v, o_d => pb_q, i_re => pb_re, o_empty => pb_empty);
    pb_wok  <= '1' when pb_st = B_E or pb_st = B_H or pb_new = '0' else '0';
    pb_we   <= '1' when xs = X_PASS and cq_v = '1' and pb_wok = '1' and pb_full = '0' else '0';
    pw_ring <= '1' when pb_st = B_D and pb_v = '1' else '0';
    -- B_D: only the buffer writes (the output of the buffer can be empty for a clock after a write)
    pw_v    <= pb_v when pb_st = B_D else g_v;
    pw_d    <= pb_q when pb_st = B_D else g_d;
    pb_re   <= pw_ring and pw_rdy;
    g_rdy   <= pw_rdy when pb_st /= B_D else '0';
  end generate g_pb;

  ---------------------------------------------------------------------------
  -- vclk side: command executor and vu1_core
  ---------------------------------------------------------------------------
  p_xc : process (all)
    variable row : natural range 0 to 3;
  begin
    cq_pop <= '0'; code_we <= '0'; dm_we <= '0'; code_d <= cq_d(63 downto 0);
    if x_cyc >= 3 then row := 3; else row := to_integer(x_cyc(1 downto 0)); end if;
    dm_be <= x_wmask(4 * row + 3 downto 4 * row);
    case xs is
      when X_IDLE => cq_pop <= cq_v and x_allow;
      when X_CODE => code_we <= cq_v;
      when X_CODE2 => code_we <= '1'; code_d <= cq_d(127 downto 64); cq_pop <= '1';
      when X_DATA =>
        if DOVL then
          dm_we <= cq_v; cq_pop <= cq_v and v_rdy;                       -- the buffer of vu1_core protects the packets
        else
          dm_we <= cq_v and not v_prot; cq_pop <= cq_v and not v_prot;   -- wait for the XGKICK packet
        end if;
      when X_PASS =>
        if PB then cq_pop <= pb_we; else cq_pop <= cq_v and pw_rdy and not v_kb; end if;
      when others => null;
    end case;
  end process;
  -- DOVL: while a program runs, only a DATA command with sync = 0 (or a quadword that is not a tag) can start
  -- DUAL: also a RUN command without cont
  x_allow <= '1' when not DOVL or v_busy = '0' or cq_d(128) = '0' or
                      (cq_d(71 downto 64) = x"02" and cq_d(121) = '0') or
                      (DUAL and cq_d(71 downto 64) = x"03" and cq_d(108) = '0') or
                      (PB and cq_d(71 downto 64) = x"04") else '0';
  v_start <= '1' when xs = X_START and ((not DOVL and not DUAL) or (DOVL and not DUAL and v_hidle = '1') or
                                         (DUAL and v_free = '1')) else '0';
  v_busy  <= v_run when DUAL else r_busy;
  v_kb    <= not v_done when DUAL else v_xkb;

  p_vclk : process (vclk)
  begin
    if rising_edge(vclk) then
      v_rst_s <= v_rst_s(0) & rst;
      if DOVL and not DUAL and r_busy = '1' and v_ended = '1' then
        r_busy <= '0';
        n_runs <= n_runs + 1; n_pairs <= n_pairs + unsigned(v_pairs); n_unsup <= n_unsup + unsigned(v_unsup);
      end if;
      if DUAL and v_ret = '1' then
        n_runs <= n_runs + 1; n_pairs <= n_pairs + unsigned(v_pairs); n_unsup <= n_unsup + unsigned(v_unsup);
      end if;
      case xs is
        when X_IDLE =>
          if cq_v = '1' and cq_d(128) = '1' and x_allow = '1' then
            x_left <= resize(unsigned(cq_d(14 downto 0)), 20);
            case cq_d(71 downto 64) is
              when x"01" =>
                x_caddr <= unsigned(cq_d(82 downto 72));
                if unsigned(cq_d(14 downto 0)) /= 0 then xs <= X_CODE; end if;
              when x"02" =>
                x_maddr <= unsigned(cq_d(81 downto 72));
                x_wl <= unsigned(cq_d(96 downto 88)); x_skip <= unsigned(cq_d(104 downto 97));
                x_wmask <= cq_d(120 downto 105); x_cyc <= (others => '0');
                if unsigned(cq_d(14 downto 0)) /= 0 then xs <= X_DATA; end if;
              when x"03" =>
                if cq_d(108) = '1' then x_pc <= v_tpc; else x_pc <= cq_d(85 downto 72); end if;
                x_top <= cq_d(97 downto 88); x_itop <= cq_d(107 downto 98);
                xs <= X_START;
              when x"04" =>
                x_left <= unsigned(cq_d(19 downto 0));
                xs <= X_PASS;
              when others => null;
            end case;
          end if;
        when X_CODE =>
          if cq_v = '1' then x_caddr <= x_caddr + 1; xs <= X_CODE2; end if;
        when X_CODE2 =>
          x_caddr <= x_caddr + 1; x_left <= x_left - 1;
          if x_left = 1 then xs <= X_IDLE; else xs <= X_CODE; end if;
        when X_DATA =>
          if cq_v = '1' and ((DOVL and v_rdy = '1') or (not DOVL and v_prot = '0')) then
            x_left <= x_left - 1;
            if x_cyc + 1 >= x_wl then
              x_cyc <= (others => '0'); x_maddr <= x_maddr + 1 + resize(x_skip, 10);
            else
              x_cyc <= x_cyc + 1; x_maddr <= x_maddr + 1;
            end if;
            if x_left = 1 then xs <= X_IDLE; end if;
          end if;
        when X_PASS =>
          if (PB and pb_we = '1') or (not PB and cq_v = '1' and pw_rdy = '1' and v_kb = '0') then
            x_left <= x_left - 1;
            if x_left = 1 then xs <= X_IDLE; end if;
          end if;
        when X_START =>
          if DUAL then
            if v_free = '1' then xs <= X_IDLE; end if;
          elsif not DOVL then
            xs <= X_WAIT;
          elsif v_hidle = '1' then
            xs <= X_IDLE; r_busy <= '1';
          end if;
        when X_WAIT =>
          if v_ended = '1' then
            n_runs <= n_runs + 1; n_pairs <= n_pairs + unsigned(v_pairs); n_unsup <= n_unsup + unsigned(v_unsup);
            xs <= X_IDLE;
          end if;
      end case;
      -- pass buffer: see the description (PB_LOG2)
      if PB then
        if v_start = '1' then pb_new <= '1'; end if;
        case pb_st is
          when B_E =>
            if pb_we = '1' then
              if r_busy = '1' and v_ended = '0' then pb_st <= B_H; else pb_st <= B_W; pb_new <= '0'; end if;
            end if;
          when B_H =>
            if r_busy = '1' and v_ended = '1' then pb_st <= B_W; pb_new <= '0'; end if;
          when B_W =>
            if v_xkb = '0' then pb_st <= B_D; end if;
          when B_D =>
            if pb_empty = '1' and pb_we = '0' then pb_st <= B_E; end if;
        end case;
      end if;
      if xs = X_IDLE and cq_v = '0' and v_kb = '0' and v_busy = '0' and v_hidle = '1' and pb_st = B_E then
        ex_idle <= '1';
      else
        ex_idle <= '0';
      end if;
      xst_v <= g_v and not pw_rdy and not pw_ring;
      if xs = X_START or xs = X_WAIT or v_busy = '1' then run_v <= '1'; else run_v <= '0'; end if;
      if (xs = X_CODE or xs = X_DATA or xs = X_PASS) and cq_v = '0' then stv_v <= '1'; else stv_v <= '0'; end if;
      v_req1 <= c_req; v_req2 <= v_req1; v_req3 <= v_req2;
      if v_req3 /= v_req2 then
        h_runs <= n_runs; h_pairs <= n_pairs; h_unsup <= n_unsup; v_ack <= v_req2;
      end if;
      if v_rst = '1' then
        xs <= X_IDLE; ex_idle <= '0'; r_busy <= '0'; pb_st <= B_E; pb_new <= '0';
        n_runs <= (others => '0'); n_pairs <= (others => '0'); n_unsup <= (others => '0');
      end if;
    end if;
  end process;
  o_runs <= o_runs_r; o_pairs <= o_pairs_r; o_unsup <= o_unsup_r;
  v_rst <= v_rst_s(1);

  g_one : if not DUAL generate
    u_vu : entity work.vu1_core
      generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN, LBYP => LBYP, LAT4 => VFAST mod 2 = 1, QFAST => (VFAST / 2) mod 2 = 1,
                   FLFAST => (VFAST / 4) mod 2 = 1, EITER => 1 + 2 * ((VFAST / 8) mod 2), LDFAST => (VFAST / 16) mod 2 = 1,
                   LHAZ => (VFAST / 32) mod 2 = 1, HZLOC => (VFAST / 128) mod 2 = 1 and (VFAST / 32) mod 2 = 1 and VFAST mod 2 = 1, FLNEXT => (VFAST / 64) mod 2 = 1 and (VFAST / 4) mod 2 = 1,
                   HOVL => DOVL)
      port map (
        clk => vclk, rst => v_rst, i_start => v_start, i_start_pc => x_pc, o_running => v_run, o_done => v_done, o_ended => v_ended, o_xk_busy => v_xkb, o_h_prot => v_prot,
        o_tpc => v_tpc, o_pairs => v_pairs, o_unsup => v_unsup, i_top => x_top, i_itop => x_itop,
        o_kick => open, o_kick_addr => open,
        o_gif_valid => g_v, o_gif_data => g_d, o_gif_last => g_last, i_gif_ready => g_rdy,
        i_h_code_we => code_we, i_h_code_addr => std_logic_vector(x_caddr), i_h_code_data => code_d,
        i_h_vf_we => '0', i_h_vf_reg => (others => '0'), i_h_vf_data => (others => '0'),
        i_h_vf_rreg => (others => '0'), o_h_vf_rd => open,
        i_h_dm_we => dm_we, i_h_dm_be => dm_be, i_h_dm_addr => std_logic_vector(x_maddr), i_h_dm_wd => cq_d(127 downto 0),
        o_h_dm_rd => open, o_h_dm_rdy => v_rdy, o_h_dm_idle => v_hidle,
        i_h_vi_we => '0', i_h_vi_idx => (others => '0'), i_h_vi_wd => (others => '0'), o_vi => open,
        i_h_q_we => '0', i_h_i_we => '0', i_h_r_we => '0', i_h_p_we => '0', i_h_wd => (others => '0'),
        o_q => open, o_i => open, o_r => open, o_stat_d => open, o_mac => open, o_status => open, o_clip => open);
    v_free <= '0'; v_ret <= '0';
  end generate g_one;
  g_dual : if DUAL generate
    assert DOVL report "vu1_port: DUAL needs DOVL" severity failure;
    u_vu : entity work.vu1_dual
      generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN)
      port map (
        clk => vclk, rst => v_rst, i_start => v_start, i_start_pc => x_pc, o_free => v_free, o_running => v_run,
        o_done => v_done, o_tpc => v_tpc, o_pairs => v_pairs, o_unsup => v_unsup, o_ret => v_ret,
        i_top => x_top, i_itop => x_itop,
        o_gif_valid => g_v, o_gif_data => g_d, o_gif_last => g_last, i_gif_ready => g_rdy,
        i_h_code_we => code_we, i_h_code_addr => std_logic_vector(x_caddr), i_h_code_data => code_d,
        o_h_vf_rd => open,
        i_h_dm_we => dm_we, i_h_dm_be => dm_be, i_h_dm_addr => std_logic_vector(x_maddr), i_h_dm_wd => cq_d(127 downto 0),
        o_h_dm_rdy => v_rdy, o_h_dm_idle => v_hidle, o_h_dm_rd => open, o_vi => open,
        o_q => open, o_i => open, o_r => open, o_stat_d => open, o_mac => open, o_status => open, o_clip => open,
        o_c_dual => open, o_c_rb => open, o_c_pwait => open, o_c_copy => open, o_c_ferr => open);
    v_ended <= v_ret; v_xkb <= not v_done; v_prot <= '0';
  end generate g_dual;
end architecture rtl;
