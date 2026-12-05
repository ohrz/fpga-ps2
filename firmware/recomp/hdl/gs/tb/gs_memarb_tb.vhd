-------------------------------------------------------------------------------
-- Title      : Testbench of gs_memarb with gs_mem and an AXI4 memory model (PLAN M5)
-- File       : gs_memarb_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Tests gs_memarb with 4 random clients (0: display read, 1: core write, 2: core
-- read, 3: host read and write). Each client uses its own address region and a
-- shared region. A reference array (the second array of axi_mem_pkg) follows the
-- requests in the order of the handshakes at the client ports. This is the order
-- rule of gs_memarb. A read must give the reference data to the right client.
-- Memory behind the arbiter:
--   USE_MODEL false: the real gs_mem with axi_mem_model (random latency and gaps).
--   USE_MODEL true : a simple in-order model with random latency (fast).
-- Phases: A (client roles, random gaps), B (no gaps, all clients busy, starvation
-- bound), C (all clients read and write, large gaps). Random flush requests run
-- in the phases A and C. Checks (severity failure):
--   * the data and the client of each response, in order
--   * at most one grant in each clock, no grant during a flush
--   * the flush pulse at gs_mem comes only with no read in flight and an empty stage
--   * the starvation bound: a request waits for at most STARVE_LIMIT + 2 * 4 grants
--   * the number of flush done pulses, o_err, and the memory after the last flush
-- Directed tests (phase D) take the client ports from the testbench:
--   * the order of the grants (client number, starved clients, stream of one client)
--   * the wait of a starved client in grants (exactly STARVE_LIMIT)
--   * a flush request in the states F_RUN and in the clock of the flush done
--   * USE_MODEL true only: the throughput of one request in each clock, a response
--     without a read (o_err), the clear pulse i_err_clr (clear, new error after the
--     clear, error in the clock of the clear), a reset in the middle (stage, tags,
--     wait counters, flush state, pulses and the response in the clock of the reset)
-- In the phases A, B and C a clear pulse comes every 37 clocks. It must change nothing.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_memarb_tb is
  generic (
    SEED         : positive := 1;
    MAX_LAT      : natural  := 12;
    GAP_PCT      : natural  := 30;     -- gaps in ready and valid of the memory
    SET_BITS     : natural  := 4;
    N_REQ        : natural  := 2000;   -- requests of each client in each phase
    USE_MODEL    : boolean  := false;
    TAG_DEPTH    : natural  := 16;
    STARVE_LIMIT : natural  := 16;
    W_DELAY      : natural  := 8;
    RECYCLE_TAGS : boolean  := false
  );
end entity gs_memarb_tb;

architecture sim of gs_memarb_tb is

  constant NC : natural := 4;

  type nat_arr_t is array (0 to NC - 1) of natural;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal cyc : natural := 0;

  -- client side (the ports of the DUT come from the random clients or, in phase D, from p_main)
  signal i_valid : std_logic_vector(NC - 1 downto 0);
  signal o_ready : std_logic_vector(NC - 1 downto 0);
  signal i_we    : std_logic_vector(NC - 1 downto 0);
  signal i_addr  : std_logic_vector(20 * NC - 1 downto 0);
  signal i_wdata : std_logic_vector(32 * NC - 1 downto 0);
  signal i_be    : std_logic_vector(4 * NC - 1 downto 0);
  signal i_nmask : std_logic_vector(8 * NC - 1 downto 0);
  signal c_valid : std_logic_vector(NC - 1 downto 0) := (others => '0');
  signal c_we    : std_logic_vector(NC - 1 downto 0) := (others => '0');
  signal c_addr  : std_logic_vector(20 * NC - 1 downto 0) := (others => '0');
  signal c_wdata : std_logic_vector(32 * NC - 1 downto 0) := (others => '0');
  signal c_be    : std_logic_vector(4 * NC - 1 downto 0) := (others => '1');
  signal c_nmask : std_logic_vector(8 * NC - 1 downto 0) := (others => '1');
  signal d_valid : std_logic_vector(NC - 1 downto 0) := (others => '0');
  signal d_we    : std_logic_vector(NC - 1 downto 0) := (others => '0');
  signal d_addr  : std_logic_vector(20 * NC - 1 downto 0) := (others => '0');
  signal d_wdata : std_logic_vector(32 * NC - 1 downto 0) := (others => '0');
  signal d_be    : std_logic_vector(4 * NC - 1 downto 0) := (others => '1');
  signal d_nmask : std_logic_vector(8 * NC - 1 downto 0) := (others => '1');
  signal d_en    : std_logic := '0';
  signal o_rvalid : std_logic_vector(NC - 1 downto 0);
  signal o_rdata  : std_logic_vector(31 downto 0);
  signal i_flush, o_fdone, o_fbusy, o_err : std_logic;
  signal i_flush_r : std_logic := '0';       -- from p_flush
  signal i_flush_m : std_logic := '0';       -- from p_main
  signal i_flush_co : std_logic;             -- p_main: flush request in the clock of the flush done
  signal fl_co_arm : std_logic := '0';
  signal rst_dut   : std_logic;              -- reset of the DUT (rst or a reset in a chosen clock)
  signal rst_co    : std_logic;
  signal rst_arm_fd, rst_arm_rv : std_logic := '0';
  -- controls of the in-order model (USE_MODEL true)
  signal mem_stall, mem_fast, inj_rv : std_logic := '0';
  signal m_ready_r : std_logic := '0';
  signal spur_ok   : std_logic := '0';       -- a response without a read is on purpose
  signal i_err_clr, err_clr_d, err_clr_r, err_co : std_logic := '0';   -- clear pulse of o_err

  -- memory side of the arbiter
  signal m_valid, m_ready, m_we, m_rvalid, m_flush, m_fdone : std_logic;
  signal m_addr   : std_logic_vector(19 downto 0);
  signal m_wdata, m_rdata : std_logic_vector(31 downto 0);
  signal m_be     : std_logic_vector(3 downto 0);
  signal m_nmask  : std_logic_vector(7 downto 0);

  -- gs_mem and AXI
  signal g_idle, g_err : std_logic;
  signal cnt_access, cnt_miss, cnt_wb, cnt_fill : std_logic_vector(31 downto 0);
  signal araddr, awaddr : std_logic_vector(31 downto 0);
  signal arlen, awlen   : std_logic_vector(7 downto 0);
  signal arsize, awsize : std_logic_vector(2 downto 0);
  signal arburst, awburst : std_logic_vector(1 downto 0);
  signal arvalid, arready, rvalid, rready, rlast : std_logic;
  signal rdata  : std_logic_vector(127 downto 0);
  signal rresp  : std_logic_vector(1 downto 0);
  signal awvalid, awready, wvalid, wready, wlast, bvalid, bready : std_logic;
  signal wdata  : std_logic_vector(127 downto 0);
  signal wstrb  : std_logic_vector(15 downto 0);
  signal bresp  : std_logic_vector(1 downto 0);
  signal rd_bytes, wr_bytes, wr_sbytes : natural;

  -- phase control
  signal ph_en    : std_logic := '0';
  signal ph_gap   : nat_arr_t := (others => 0);
  signal ph_wpct  : nat_arr_t := (others => 0);
  signal ph_tgt   : nat_arr_t := (others => 0);     -- cumulative target
  signal cli_done : nat_arr_t := (others => 0);
  signal fl_en    : std_logic := '0';
  signal n_fl_req, n_fl_done : natural := 0;   -- n_fl_req: requests of p_flush
  signal n_fl_man : natural := 0;                -- requests of p_main
  signal n_grants, n_resp : natural := 0;
  signal infl_tb  : natural := 0;
  signal max_wait : natural := 0;
  signal min_lat  : natural := 1000000;

  type rq_t is protected
    procedure push (c : natural; v : std_logic_vector(31 downto 0));
    impure function pop (c : natural) return std_logic_vector;
    impure function count (c : natural) return natural;
    impure function total return natural;
    procedure clear;
  end protected rq_t;

  type rq_t is protected body
    type arr_t is array (0 to 63) of std_logic_vector(31 downto 0);
    type arr2_t is array (0 to NC - 1) of arr_t;
    type ptr_t is array (0 to NC - 1) of natural;
    variable a : arr2_t;
    variable h, t, n : ptr_t := (others => 0);
    procedure push (c : natural; v : std_logic_vector(31 downto 0)) is
    begin
      assert n(c) < 64 report "expected queue overflow" severity failure;
      a(c)(t(c)) := v; t(c) := (t(c) + 1) mod 64; n(c) := n(c) + 1;
    end procedure;
    impure function pop (c : natural) return std_logic_vector is
      variable r : std_logic_vector(31 downto 0);
    begin
      assert n(c) > 0 report "response to client " & integer'image(c) & " without a read" severity failure;
      r := a(c)(h(c)); h(c) := (h(c) + 1) mod 64; n(c) := n(c) - 1;
      return r;
    end function;
    impure function count (c : natural) return natural is
    begin
      return n(c);
    end function;
    impure function total return natural is
    begin
      return n(0) + n(1) + n(2) + n(3);
    end function;
    procedure clear is
    begin
      h := (others => 0); t := (others => 0); n := (others => 0);
    end procedure;
  end protected body rq_t;

  shared variable expq : rq_t;
  shared variable tsq  : rq_t;      -- clock number of each read request (for the latency)
  shared variable rg   : rng_t;
  shared variable rf   : rng_t;
  shared variable rm   : rng_t;

  -- reference model of a write (written independent of the DUT)
  function ref_merge (o : std_logic_vector(31 downto 0); d : std_logic_vector(31 downto 0);
                      be : std_logic_vector(3 downto 0); nm : std_logic_vector(7 downto 0))
    return std_logic_vector is
    variable r : std_logic_vector(31 downto 0) := o;
  begin
    for b in 0 to 3 loop
      for n in 0 to 1 loop
        if be(b) = '1' and nm(2 * b + n) = '1' then
          r(8 * b + 4 * n + 3 downto 8 * b + 4 * n) := d(8 * b + 4 * n + 3 downto 8 * b + 4 * n);
        end if;
      end loop;
    end loop;
    return r;
  end function;

begin

  clk <= not clk after 5 ns;
  cyc <= cyc + 1 when rising_edge(clk);

  dut : entity work.gs_memarb
    generic map (N_CLIENTS => NC, TAG_DEPTH => TAG_DEPTH, STARVE_LIMIT => STARVE_LIMIT, RECYCLE_TAGS => RECYCLE_TAGS)
    port map (
      clk => clk, rst => rst_dut,
      i_valid => i_valid, o_ready => o_ready, i_we => i_we, i_addr => i_addr,
      i_wdata => i_wdata, i_be => i_be, i_nmask => i_nmask,
      o_rvalid => o_rvalid, o_rdata => o_rdata,
      i_flush => i_flush, o_flush_done => o_fdone, o_flush_busy => o_fbusy, o_err => o_err,
      i_err_clr => i_err_clr,
      o_m_valid => m_valid, i_m_ready => m_ready, o_m_we => m_we, o_m_addr => m_addr,
      o_m_wdata => m_wdata, o_m_be => m_be, o_m_nmask => m_nmask,
      i_m_rvalid => m_rvalid, i_m_rdata => m_rdata,
      o_m_flush => m_flush, i_m_flush_done => m_fdone);

  i_flush <= i_flush_r or i_flush_m or i_flush_co;
  -- clear pulse of o_err: directed (D7), every 37 clocks in the random phases, and in the clock of
  -- a response without a read (err_co)
  err_clr_r <= '1' when d_en = '0' and cyc mod 37 = 5 else '0';
  i_err_clr <= err_clr_d or err_clr_r or (err_co and m_rvalid);
  i_flush_co <= m_fdone and fl_co_arm;
  rst_co  <= (m_fdone and rst_arm_fd) or (m_rvalid and rst_arm_rv);
  rst_dut <= rst or rst_co;

  i_valid <= d_valid when d_en = '1' else c_valid;
  i_we    <= d_we    when d_en = '1' else c_we;
  i_addr  <= d_addr  when d_en = '1' else c_addr;
  i_wdata <= d_wdata when d_en = '1' else c_wdata;
  i_be    <= d_be    when d_en = '1' else c_be;
  i_nmask <= d_nmask when d_en = '1' else c_nmask;

  g_real : if not USE_MODEL generate
    mem : entity work.gs_mem
      generic map (SET_BITS => SET_BITS)
      port map (
        clk => clk, rst => rst,
        i_valid => m_valid, o_ready => m_ready, i_we => m_we, i_addr => m_addr,
        i_wdata => m_wdata, i_be => m_be, i_nmask => m_nmask,
        o_rvalid => m_rvalid, o_rdata => m_rdata,
        i_flush => m_flush, o_flush_done => m_fdone, o_idle => g_idle, o_axi_err => g_err,
        o_cnt_access => cnt_access, o_cnt_miss => cnt_miss, o_cnt_wb => cnt_wb, o_cnt_fill => cnt_fill,
        o_axi_araddr => araddr, o_axi_arlen => arlen, o_axi_arsize => arsize, o_axi_arburst => arburst,
        o_axi_arvalid => arvalid, i_axi_arready => arready,
        i_axi_rdata => rdata, i_axi_rresp => rresp, i_axi_rlast => rlast, i_axi_rvalid => rvalid,
        o_axi_rready => rready,
        o_axi_awaddr => awaddr, o_axi_awlen => awlen, o_axi_awsize => awsize, o_axi_awburst => awburst,
        o_axi_awvalid => awvalid, i_axi_awready => awready,
        o_axi_wdata => wdata, o_axi_wstrb => wstrb, o_axi_wlast => wlast, o_axi_wvalid => wvalid,
        i_axi_wready => wready,
        i_axi_bresp => bresp, i_axi_bvalid => bvalid, o_axi_bready => bready);

    mdl : entity work.axi_mem_model
      generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT, W_DELAY => W_DELAY)
      port map (
        clk => clk,
        i_axi_araddr => araddr, i_axi_arlen => arlen, i_axi_arsize => arsize, i_axi_arburst => arburst,
        i_axi_arvalid => arvalid, o_axi_arready => arready,
        o_axi_rdata => rdata, o_axi_rresp => rresp, o_axi_rlast => rlast, o_axi_rvalid => rvalid,
        i_axi_rready => rready,
        i_axi_awaddr => awaddr, i_axi_awlen => awlen, i_axi_awsize => awsize, i_axi_awburst => awburst,
        i_axi_awvalid => awvalid, o_axi_awready => awready,
        i_axi_wdata => wdata, i_axi_wstrb => wstrb, i_axi_wlast => wlast, i_axi_wvalid => wvalid,
        o_axi_wready => wready, o_axi_bresp => bresp, o_axi_bvalid => bvalid, i_axi_bready => bready,
        o_rd_bytes => rd_bytes, o_wr_bytes => wr_bytes, o_wr_strb_bytes => wr_sbytes);
  end generate;

  g_model : if USE_MODEL generate
    -- simple in-order memory: ready is random, a read answers 2 + random clocks
    -- after the request, a flush ends after 1 to 8 clocks
    -- mem_stall holds ready at '0', mem_fast holds ready at '1' (no gaps), inj_rv gives one
    -- response without a read, rst_dut clears the queue and the flush
    m_ready <= m_ready_r and not mem_stall;
    p_model : process (clk)
      type d_arr_t is array (0 to 63) of std_logic_vector(31 downto 0);
      type t_arr_t is array (0 to 63) of natural;
      variable qd : d_arr_t;
      variable qt : t_arr_t;
      variable h, t, n : natural := 0;
      variable last : natural := 0;
      variable flushing : boolean := false;
      variable fcnt : natural := 0;
      variable lat : natural;
      variable a : natural;
      variable rr : natural;
    begin
      if rising_edge(clk) then
        m_rvalid <= '0';
        m_fdone  <= '0';
        if m_valid = '1' and m_ready = '1' then
          a := to_integer(unsigned(m_addr));
          if m_we = '1' then
            axi_mem.set(a, ref_merge(axi_mem.get(a), m_wdata, m_be, m_nmask));
          else
            lat := cyc + 2 + rm.nxt(1 + MAX_LAT);
            if lat <= last then lat := last + 1; end if;
            last := lat;
            qd(t) := axi_mem.get(a); qt(t) := lat; t := (t + 1) mod 64; n := n + 1;
          end if;
        end if;
        if n > 0 and qt(h) <= cyc then
          m_rvalid <= '1'; m_rdata <= qd(h); h := (h + 1) mod 64; n := n - 1;
        end if;
        if m_flush = '1' then
          flushing := true;
          fcnt := 1 + rm.nxt(8);
        end if;
        if flushing then
          m_ready_r <= '0';
          if fcnt = 0 then
            m_fdone <= '1';
            flushing := false;
          else
            fcnt := fcnt - 1;
          end if;
        else
          rr := rm.nxt(100);
          if rr >= GAP_PCT or mem_fast = '1' then
            m_ready_r <= '1';
          else
            m_ready_r <= '0';
          end if;
        end if;
        if inj_rv = '1' then
          m_rvalid <= '1';
          m_rdata  <= x"DEADBEEF";
        end if;
        if rst_dut = '1' then
          h := 0; t := 0; n := 0; last := 0;
          flushing := false;
          m_rvalid <= '0';
          m_fdone  <= '0';
        end if;
      end if;
    end process;
  end generate;

  -- random clients
  p_cli : process (clk)
    variable v     : std_logic_vector(NC - 1 downto 0) := (others => '0');
    variable we    : std_logic_vector(NC - 1 downto 0) := (others => '0');
    variable done  : nat_arr_t := (others => 0);
    variable iss   : nat_arr_t := (others => 0);
    variable prev  : nat_arr_t := (0, 16#10000#, 16#20000#, 16#30000#);
    variable ad    : natural;
    variable bs    : natural;
    variable r     : natural;
    variable be    : std_logic_vector(3 downto 0);
    variable nm    : std_logic_vector(7 downto 0);
  begin
    if rising_edge(clk) then
      for c in 0 to NC - 1 loop
        if v(c) = '1' and o_ready(c) = '1' then
          v(c) := '0';
          done(c) := done(c) + 1;
        end if;
        if v(c) = '0' and ph_en = '1' and iss(c) < ph_tgt(c) and rst = '0' then
          if rg.nxt(100) >= ph_gap(c) then
            -- address: near the last one, in the own region or in the shared region
            r := rg.nxt(100);
            if prev(c) >= 16#80000# then bs := 16#80000#; else bs := c * 16#10000#; end if;
            if r < 55 then
              ad := bs + (prev(c) - bs + rg.nxt(33) + 8192 - 16) mod 8192;
            elsif r < 80 then
              ad := 16#80000# + rg.nxt(8192);
            else
              ad := c * 16#10000# + rg.nxt(8192);
            end if;
            prev(c) := ad;
            if rg.nxt(100) < ph_wpct(c) then we(c) := '1'; else we(c) := '0'; end if;
            be := (others => '1');
            nm := (others => '1');
            if rg.nxt(100) < 40 then be := std_logic_vector(to_unsigned(rg.nxt(16), 4)); end if;
            if rg.nxt(100) < 30 then nm := std_logic_vector(to_unsigned(rg.nxt(256), 8)); end if;
            c_we(c)                          <= we(c);
            c_addr(20 * c + 19 downto 20 * c) <= std_logic_vector(to_unsigned(ad, 20));
            c_wdata(32 * c + 31 downto 32 * c) <= rg.word;
            c_be(4 * c + 3 downto 4 * c)     <= be;
            c_nmask(8 * c + 7 downto 8 * c)  <= nm;
            v(c) := '1';
            iss(c) := iss(c) + 1;
          end if;
        end if;
      end loop;
      c_valid  <= v;
      cli_done <= done;
    end if;
  end process;

  -- random flush requests from the host side
  p_flush : process (clk)
    variable cnt : natural := 100;
  begin
    if rising_edge(clk) then
      i_flush_r <= '0';
      if fl_en = '1' and o_fbusy = '0' and i_flush_r = '0' then
        if cnt = 0 then
          i_flush_r <= '1';
          n_fl_req  <= n_fl_req + 1;
          cnt := 50 + rf.nxt(600);
        else
          cnt := cnt - 1;
        end if;
      end if;
      if o_fdone = '1' then
        n_fl_done <= n_fl_done + 1;
      end if;
    end if;
  end process;

  -- checker at the client ports
  p_check : process (clk)
    variable ng    : natural;
    variable a     : natural;
    variable e     : std_logic_vector(31 downto 0);
    variable oth   : nat_arr_t := (others => 0);
    variable nr    : natural;
    variable infl  : natural := 0;
    variable mw    : natural := 0;
    variable ml    : natural := 1000000;
    variable ts    : natural;
    constant BOUND : natural := STARVE_LIMIT + 2 * NC;
  begin
    if rising_edge(clk) then
      nr := 0;
      for c in 0 to NC - 1 loop
        if o_rvalid(c) = '1' then
          nr := nr + 1;
          e := expq.pop(c);
          ts := to_integer(unsigned(tsq.pop(c)));
          if cyc - ts < ml then ml := cyc - ts; end if;
          infl := infl - 1;
          if o_rdata /= e then
            report "READ DATA ERROR client " & integer'image(c) & ": got " & to_hstring(o_rdata) &
              " expected " & to_hstring(e) severity failure;
          end if;
        end if;
      end loop;
      assert nr <= 1 report "two responses in one clock" severity failure;
      n_resp <= n_resp + nr;
      ng := 0;
      for c in 0 to NC - 1 loop
        if i_valid(c) = '1' and o_ready(c) = '1' then
          ng := ng + 1;
          a := to_integer(unsigned(i_addr(20 * c + 19 downto 20 * c)));
          if i_we(c) = '1' then
            axi_mem.rset(a, ref_merge(axi_mem.rget(a), i_wdata(32 * c + 31 downto 32 * c),
                                      i_be(4 * c + 3 downto 4 * c), i_nmask(8 * c + 7 downto 8 * c)));
          else
            expq.push(c, axi_mem.rget(a));
            tsq.push(c, std_logic_vector(to_unsigned(cyc, 32)));
            infl := infl + 1;
          end if;
        end if;
      end loop;
      assert ng <= 1 report "two grants in one clock" severity failure;
      assert not (ng > 0 and o_fbusy = '1') report "grant during a flush" severity failure;
      n_grants <= n_grants + ng;
      if ng = 1 then
        for c in 0 to NC - 1 loop
          if i_valid(c) = '1' and o_ready(c) = '1' then
            oth(c) := 0;
          elsif i_valid(c) = '1' and infl + 2 < TAG_DEPTH then
            oth(c) := oth(c) + 1;
            if oth(c) > mw then mw := oth(c); end if;
            assert oth(c) <= BOUND
              report "STARVATION: client " & integer'image(c) & " waited for " & integer'image(oth(c)) &
                     " grants of other clients" severity failure;
          end if;
        end loop;
      end if;
      assert o_err = '0' or spur_ok = '1' report "o_err is set" severity failure;
      if rst_dut = '1' then              -- a reset removes the reads in flight
        expq.clear; tsq.clear; infl := 0; oth := (others => 0);
      end if;
      infl_tb  <= infl;
      max_wait <= mw;
      min_lat  <= ml;
    end if;
  end process;

  -- checker at the memory port: a flush starts only with no read in flight
  p_mport : process (clk)
    variable rd : integer := 0;
  begin
    if rising_edge(clk) then
      if m_flush = '1' then
        assert rd = 0 and m_valid = '0'
          report "FLUSH while " & integer'image(rd) & " reads are in flight or the stage is full"
          severity failure;
      end if;
      if m_valid = '1' and m_ready = '1' and m_we = '0' then
        rd := rd + 1;
      end if;
      if m_rvalid = '1' and spur_ok = '0' then
        rd := rd - 1;
        assert rd >= 0 report "response at the memory port without a read" severity failure;
      end if;
      if rst_dut = '1' then rd := 0; end if;
    end if;
  end process;

  p_main : process
    variable t0, g0 : natural;
    variable tmo    : natural;
    variable fl0    : natural;
    variable tot_c, tot_r : natural := 0;

    procedure wait_clk (n : natural) is
    begin
      for i in 1 to n loop wait until rising_edge(clk); end loop;
    end procedure;

    procedure drain is
    begin
      tmo := 0;
      while expq.total > 0 or o_fbusy = '1' loop
        wait until rising_edge(clk);
        tmo := tmo + 1;
        assert tmo < 200000 report "timeout: responses or flush do not end (lost request)" severity failure;
      end loop;
      wait_clk(4);
    end procedure;

    procedure phase (name : string; g : nat_arr_t; w : nat_arr_t; n : natural; flush : std_logic) is
      variable tgt : nat_arr_t;
    begin
      tgt := ph_tgt;
      for c in 0 to NC - 1 loop tgt(c) := tgt(c) + n; end loop;
      ph_gap <= g; ph_wpct <= w; ph_tgt <= tgt; fl_en <= flush;
      wait until rising_edge(clk);
      ph_en <= '1';
      t0 := cyc; g0 := n_grants;
      tmo := 0;
      while cli_done /= tgt loop
        wait until rising_edge(clk);
        tmo := tmo + 1;
        assert tmo < 20000000 report "timeout in phase " & name severity failure;
      end loop;
      ph_en <= '0';
      fl_en <= '0';
      report "phase " & name & ": " & integer'image(n_grants - g0) & " requests in " &
             integer'image(cyc - t0) & " clocks, " & integer'image((cyc - t0) * 100 / (n_grants - g0)) &
             " (clocks per request x100)" severity note;
      tot_c := tot_c + (cyc - t0);
      tot_r := tot_r + (n_grants - g0);
      drain;
    end procedure;

    procedure flush_now is
    begin
      i_flush_m <= '1';
      n_fl_man <= n_fl_man + 1;
      wait until rising_edge(clk);
      i_flush_m <= '0';
      tmo := 0;
      wait until rising_edge(clk);
      while o_fbusy = '1' loop
        wait until rising_edge(clk);
        tmo := tmo + 1;
        assert tmo < 200000 report "timeout: no flush done" severity failure;
      end loop;
      wait_clk(3);
    end procedure;


    ---------------------------------------------------------------------------
    -- phase D: directed tests. The client ports come from p_main (d_en = '1').
    ---------------------------------------------------------------------------
    constant SBASE : natural := 16#7F000#;             -- 256 words for the directed writes
    constant RBASE : natural := 16#7F100#;             -- 256 words for the directed reads
    type seq_t is array (0 to 255) of natural;
    variable hs       : std_logic_vector(NC - 1 downto 0) := (others => '0');
    variable seq      : seq_t;
    variable exp_seq  : seq_t;
    variable nseq     : natural := 0;
    variable stream_c : integer := -1;                 -- client that gives a stream of writes
    variable saddr    : natural := 0;
    variable fl1      : natural;
    variable kk       : natural;
    variable cnt_m    : natural;

    procedure dcheck (c : boolean; msg : string) is
    begin
      if not c then
        report "FAIL: " & msg severity failure;
      end if;
    end procedure;

    procedure present (c : natural; we : std_logic; ad : natural; dat : natural) is
    begin
      d_valid(c) <= '1';
      d_we(c)    <= we;
      d_addr(20 * c + 19 downto 20 * c)  <= std_logic_vector(to_unsigned(ad, 20));
      d_wdata(32 * c + 31 downto 32 * c) <= std_logic_vector(to_unsigned(dat, 32));
      d_be(4 * c + 3 downto 4 * c)       <= "1111";
      d_nmask(8 * c + 7 downto 8 * c)    <= x"FF";
    end procedure;

    -- One clock. It samples the handshakes at the client ports (as the DUT does), records the
    -- number of the client in seq and gives the next write of a stream.
    procedure dstep is
    begin
      wait until rising_edge(clk);
      hs := d_valid and o_ready;
      for c in 0 to NC - 1 loop
        if hs(c) = '1' then
          if nseq < 256 then seq(nseq) := c; end if;
          nseq := nseq + 1;
          if c = stream_c then
            saddr := saddr + 1;
            present(c, '1', SBASE + (saddr mod 256), saddr);
          else
            d_valid(c) <= '0';
          end if;
        end if;
      end loop;
    end procedure;

    procedure dsteps (n : natural) is
    begin
      for i in 1 to n loop dstep; end loop;
    end procedure;

    procedure dwait_hs (c : natural; msg : string) is
      variable k : natural := 0;
    begin
      loop
        dstep;
        exit when hs(c) = '1';
        k := k + 1;
        dcheck(k < 5000, "timeout: no grant of client " & integer'image(c) & " (" & msg & ")");
      end loop;
    end procedure;

    procedure ddrain (msg : string) is
      variable k : natural := 0;
    begin
      while expq.total > 0 loop
        dstep;
        k := k + 1;
        dcheck(k < 5000, "timeout: responses missing (" & msg & ")");
      end loop;
      dsteps(3);
    end procedure;

    procedure ddrop is
    begin
      d_valid <= (others => '0');
      stream_c := -1;
    end procedure;

    -- reset of n clocks, the clients are silent
    procedure dreset (n : natural) is
    begin
      ddrop;
      rst <= '1';
      dsteps(n);
      rst <= '0';
    end procedure;

    -- flush request and wait until the unit is idle (does not change n_fl_man)
    procedure dflush (msg : string) is
      variable k : natural := 0;
    begin
      i_flush_m <= '1'; dstep; i_flush_m <= '0';
      dstep;
      while o_fbusy = '1' loop
        dstep;
        k := k + 1;
        dcheck(k < 200000, "timeout: no flush done (" & msg & ")");
      end loop;
      dsteps(3);
    end procedure;

    -- A reset can lose a write in the stage register. The reference array follows the memory.
    procedure dresync is
    begin
      for k in 0 to 255 loop
        axi_mem.rset(SBASE + k, axi_mem.get(SBASE + k));
      end loop;
    end procedure;

    -- Model of the rule of the priority (written again, not copied): client 0 gives requests without a
    -- stop, the clients 1 to 3 give one request each at the same time. A client that has waited
    -- STARVE_LIMIT grants of other clients wins against all others (lowest number first). Else the lowest
    -- number wins. A client that is not granted counts one wait (up to STARVE_LIMIT).
    procedure model_d3 (variable e : out seq_t; n : natural) is
      type bool_arr_t is array (0 to NC - 1) of boolean;
      variable el : bool_arr_t := (others => true);
      variable w  : nat_arr_t := (others => 0);
      variable p  : integer;
    begin
      for k in 0 to n - 1 loop
        p := -1;
        for i in 0 to NC - 1 loop
          if el(i) and w(i) >= STARVE_LIMIT and p < 0 then p := i; end if;
        end loop;
        if p < 0 then
          for i in 0 to NC - 1 loop
            if el(i) and p < 0 then p := i; end if;
          end loop;
        end if;
        e(k) := p;
        for i in 0 to NC - 1 loop
          if el(i) then
            if i = p then w(i) := 0;
            elsif w(i) < STARVE_LIMIT then w(i) := w(i) + 1;
            end if;
          end if;
        end loop;
        if p /= 0 then el(p) := false; end if;
      end loop;
    end procedure;

    -- Client 0 gives a stream of writes. Client c gives one write. The unit must give the grant of
    -- client c after exactly STARVE_LIMIT grants of client 0.
    procedure starve_count (c : natural; msg : string) is
      variable k : natural := 0;
    begin
      stream_c := 0; saddr := 0;
      present(0, '1', SBASE, 0);
      dsteps(6);
      present(c, '1', SBASE + 200 + c, 16#C000# + c);
      nseq := 0;
      loop
        dstep;
        k := k + 1;
        exit when hs(c) = '1';
        dcheck(k < 5000, "timeout: no grant of client " & integer'image(c) & " (" & msg & ")");
      end loop;
      dcheck(nseq = STARVE_LIMIT + 1, msg & ": client " & integer'image(c) & " waited for " &
             integer'image(nseq - 1) & " grants of client 0, expected " & integer'image(STARVE_LIMIT));
      for i in 0 to nseq - 2 loop
        dcheck(seq(i) = 0, msg & ": a grant of another client before the starved client");
      end loop;
      ddrop;
      dsteps(4);
    end procedure;

    variable g_a, g_b, g_c : nat_arr_t;
    variable w_a, w_b, w_c : nat_arr_t;
    variable bad : natural;
  begin
    rg.init(SEED, SEED + 11);
    rf.init(SEED + 3, SEED + 5);
    rm.init(SEED + 7, SEED + 13);
    axi_mem.fill_pattern(SEED);
    report "gs_memarb_tb: start, SEED " & integer'image(SEED) & " MAX_LAT " & integer'image(MAX_LAT) &
           " GAP_PCT " & integer'image(GAP_PCT) & " USE_MODEL " & boolean'image(USE_MODEL) &
           " TAG_DEPTH " & integer'image(TAG_DEPTH) & " STARVE_LIMIT " & integer'image(STARVE_LIMIT);
    wait_clk(5);
    rst <= '0';
    wait_clk(3);

    -- A: roles of the clients, random gaps
    g_a := (10, 5, 15, 40);  w_a := (0, 100, 0, 50);
    phase("A roles", g_a, w_a, N_REQ, '1');
    -- B: no gaps, all clients busy, starvation bound
    g_b := (0, 0, 0, 0);     w_b := (30, 60, 30, 40);
    phase("B busy", g_b, w_b, N_REQ, '0');
    -- C: all clients read and write, large gaps, flushes
    g_c := (60, 70, 50, 80); w_c := (40, 40, 40, 40);
    phase("C mixed", g_c, w_c, N_REQ / 2, '1');
    -- B again with flushes while all clients are busy
    phase("B busy with flush", g_b, w_b, N_REQ / 2, '1');

    -- directed: two flush pulses in two clocks give two flushes
    fl0 := n_fl_done;
    i_flush_m <= '1'; n_fl_man <= n_fl_man + 2;
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    i_flush_m <= '0';
    tmo := 0;
    while n_fl_done < fl0 + 2 loop
      wait until rising_edge(clk);
      tmo := tmo + 1;
      assert tmo < 200000 report "timeout: second flush missing" severity failure;
    end loop;
    wait_clk(20);
    assert n_fl_done = fl0 + 2 report "more than 2 flush done pulses" severity failure;

    flush_now;
    assert n_fl_done = n_fl_req + n_fl_man
      report "flush done pulses " & integer'image(n_fl_done) & " flush requests " & integer'image(n_fl_req + n_fl_man)
      severity failure;
    bad := axi_mem.count_diff;
    if bad > 0 then
      report "memory differs at word " & integer'image(axi_mem.first_diff) severity error;
    end if;
    assert bad = 0 report integer'image(bad) & " words differ after the flush" severity failure;
    assert o_err = '0' report "o_err is set" severity failure;
    assert expq.total = 0 report "reads without a response" severity failure;

    ---------------------------------------------------------------------------
    -- phase D: directed tests
    ---------------------------------------------------------------------------
    d_en <= '1';
    wait_clk(3);
    -- D1: the order of the grants. All requests wait together: the lowest number comes first.
    for msk in 1 to 15 loop
      nseq := 0; stream_c := -1; cnt_m := 0;
      for c in 0 to NC - 1 loop
        if (msk / (2 ** c)) mod 2 = 1 then
          present(c, '1', SBASE + 100 + c, 16#D000# + c);
          cnt_m := cnt_m + 1;
        end if;
      end loop;
      kk := 0;
      while nseq < cnt_m loop
        dstep;
        kk := kk + 1;
        dcheck(kk < 5000, "timeout in D1");
      end loop;
      dsteps(2);
      dcheck(nseq = cnt_m, "D1: more grants than requests");
      for i in 0 to cnt_m - 2 loop
        dcheck(seq(i) < seq(i + 1), "D1: the order of the grants is not ascending, mask " & integer'image(msk));
      end loop;
    end loop;
    -- D2: a starved client waits for STARVE_LIMIT grants, then it wins against client 0
    for c in 1 to NC - 1 loop
      starve_count(c, "D2");
    end loop;
    -- D3: three starved clients: the lowest number of the starved clients wins first
    stream_c := 0; saddr := 0;
    present(0, '1', SBASE, 0);
    dsteps(6);
    for c in 1 to NC - 1 loop
      present(c, '1', SBASE + 160 + c, 16#F000# + c);
    end loop;
    nseq := 0; kk := 0;
    while nseq < STARVE_LIMIT + 6 loop
      dstep;
      kk := kk + 1;
      dcheck(kk < 5000, "timeout in D3");
    end loop;
    model_d3(exp_seq, STARVE_LIMIT + 6);
    for i in 0 to STARVE_LIMIT + 5 loop
      dcheck(seq(i) = exp_seq(i), "D3: grant " & integer'image(i) & " goes to client " & integer'image(seq(i)) &
             ", expected client " & integer'image(exp_seq(i)));
    end loop;
    ddrop;
    dsteps(4);

    -- D4: a flush request in the state F_RUN gives one more flush
    fl1 := n_fl_done;
    i_flush_m <= '1'; dstep; i_flush_m <= '0';
    kk := 0;
    loop
      dstep;
      exit when m_flush = '1';
      kk := kk + 1;
      dcheck(kk < 200000, "timeout in D4: no flush pulse");
    end loop;
    i_flush_m <= '1'; dstep; i_flush_m <= '0';
    kk := 0;
    while n_fl_done < fl1 + 2 loop
      dstep;
      kk := kk + 1;
      dcheck(kk < 200000, "FAIL: a flush request in the state F_RUN is lost");
    end loop;
    dsteps(80);
    dcheck(n_fl_done = fl1 + 2, "D4: two flush done pulses for two requests");
    -- D5: a flush request in the clock of the flush done gives one more flush
    fl1 := n_fl_done;
    fl_co_arm <= '1';
    i_flush_m <= '1'; dstep; i_flush_m <= '0';
    kk := 0;
    loop
      dstep;
      exit when i_flush_co = '1';
      kk := kk + 1;
      dcheck(kk < 200000, "timeout in D5: no flush done");
    end loop;
    fl_co_arm <= '0';
    kk := 0;
    while n_fl_done < fl1 + 2 loop
      dstep;
      kk := kk + 1;
      dcheck(kk < 200000, "FAIL: a flush request in the clock of the flush done is lost");
    end loop;
    dsteps(80);
    dcheck(n_fl_done = fl1 + 2, "D5: two flush done pulses for two requests");

    if USE_MODEL then
      -- D6: one request in each clock when the memory is always ready
      mem_fast <= '1';
      dsteps(4);
      stream_c := 0; saddr := 0;
      present(0, '1', SBASE, 0);
      dsteps(4);
      nseq := 0;
      dsteps(64);
      dcheck(nseq >= 63, "D6: " & integer'image(nseq) & " grants in 64 clocks, expected 64");
      mem_fast <= '0';
      ddrop;
      dsteps(6);

      -- D7: a response without a read sets o_err. A reset clears it.
      spur_ok <= '1';
      inj_rv <= '1'; dstep; inj_rv <= '0';
      dsteps(3);
      dcheck(o_err = '1', "D7: a response without a read does not set o_err");
      dcheck(o_rvalid = "0000", "D7: a response without a read goes to a client");
      -- a clear pulse clears o_err and does nothing else
      err_clr_d <= '1'; dstep; err_clr_d <= '0'; dstep;
      dcheck(o_err = '0', "D7: a clear pulse does not clear o_err");
      dsteps(3);
      dcheck(o_err = '0', "D7: o_err comes back after the clear pulse");
      -- a clear pulse of several clocks with o_err = 0 changes nothing
      err_clr_d <= '1'; dsteps(3); err_clr_d <= '0'; dstep;
      dcheck(o_err = '0', "D7: a clear pulse of several clocks sets o_err");
      -- a new response without a read sets o_err again
      inj_rv <= '1'; dstep; inj_rv <= '0';
      dsteps(3);
      dcheck(o_err = '1', "D7: a new response without a read after a clear does not set o_err");
      dcheck(o_rvalid = "0000", "D7: the second response without a read goes to a client");
      -- the response without a read in the clock of the clear pulse: the set wins (o_err before = 1)
      err_co <= '1';
      inj_rv <= '1'; dstep; inj_rv <= '0';
      dsteps(3);
      err_co <= '0';
      dcheck(o_err = '1', "D7: the clear pulse hides a response without a read in the same clock (o_err before = 1)");
      -- the same with o_err = 0 before
      err_clr_d <= '1'; dstep; err_clr_d <= '0'; dsteps(2);
      dcheck(o_err = '0', "D7: the clear pulse does not clear o_err (before the same-clock test)");
      err_co <= '1';
      inj_rv <= '1'; dstep; inj_rv <= '0';
      dsteps(3);
      err_co <= '0';
      dcheck(o_err = '1', "D7: the clear pulse hides a response without a read in the same clock (o_err before = 0)");
      -- the clear pulse one clock after the response wins
      inj_rv <= '1'; dstep; inj_rv <= '0';
      dstep;
      err_clr_d <= '1'; dstep; err_clr_d <= '0'; dstep;
      dcheck(o_err = '0', "D7: the clear pulse one clock after the response does not clear o_err");
      dsteps(3);
      dcheck(o_err = '0', "D7: o_err comes back after the late clear pulse");
      -- a reset clears o_err
      inj_rv <= '1'; dstep; inj_rv <= '0';
      dsteps(3);
      dcheck(o_err = '1', "D7: no o_err before the reset");
      dreset(1);
      dstep;
      dcheck(o_err = '0', "D7: reset does not clear o_err");
      spur_ok <= '0';
      dsteps(4);

      -- D8: reset with a read in the stage register. Three reads of client 2 move the tag pointers first.
      for k in 0 to 2 loop
        present(2, '0', RBASE + k, 0);
        dwait_hs(2, "D8 read");
      end loop;
      ddrain("D8");
      mem_stall <= '1';
      present(2, '0', RBASE + 3, 0);
      dwait_hs(2, "D8 read in the stage");
      dsteps(3);
      dcheck(m_valid = '1', "D8: the read is in the stage register");
      dreset(1);
      dstep;
      dcheck(m_valid = '0', "D8: reset does not clear the stage register");
      mem_stall <= '0';
      dsteps(6);
      for k in 0 to 3 loop
        present(1, '0', RBASE + 8 + k, 0);
        dwait_hs(1, "D8 read after the reset");
      end loop;
      ddrain("D8 after the reset");
      dcheck(o_err = '0', "D8: o_err after the reset");
      dflush("D8");

      -- D9: reset with wait counters that are not 0. Client 3 waits STARVE_LIMIT - 1 grants of client 0.
      if STARVE_LIMIT >= 2 then
        stream_c := 0; saddr := 0;
        present(0, '1', SBASE, 0);
        dsteps(6);
        present(3, '1', SBASE + 203, 16#C003#);
        nseq := 0; kk := 0;
        while nseq < STARVE_LIMIT - 1 loop
          dstep;
          kk := kk + 1;
          dcheck(kk < 5000, "timeout in D9");
        end loop;
        mem_stall <= '1';
        dreset(1);
        dstep;
        mem_stall <= '0';
        dsteps(4);
        dresync;
        starve_count(3, "D9 after the reset");
      end if;

      -- D10: reset in the flush state with a second request. The reset ends both.
      -- The stage register can still hold a request of D9 (random READY): wait until it is empty.
      kk := 0;
      while m_valid = '1' loop
        dstep;
        kk := kk + 1;
        dcheck(kk < 5000, "timeout in D10: the stage register does not empty");
      end loop;
      mem_stall <= '1';
      present(2, '0', RBASE + 16, 0);
      dwait_hs(2, "D10 read");
      dsteps(2);
      fl1 := n_fl_done;
      i_flush_m <= '1'; dstep; i_flush_m <= '0';
      dsteps(3);
      dcheck(o_fbusy = '1', "D10: the flush waits for the stage register");
      i_flush_m <= '1'; dstep; i_flush_m <= '0';
      dsteps(3);
      dreset(1);
      dstep;
      dcheck(o_fbusy = '0', "D10: reset does not end the flush state");
      mem_stall <= '0';
      present(3, '1', SBASE + 220, 16#E003#);
      dwait_hs(3, "D10 write after the reset");
      dsteps(4);
      i_flush_m <= '1'; dstep; i_flush_m <= '0';
      dsteps(100);
      dcheck(n_fl_done = fl1 + 1, "D10: " & integer'image(n_fl_done - fl1) & " flush done pulses after the reset, expected 1");
      dcheck(o_fbusy = '0', "D10: the flush ends");

      -- D11: reset in the clock where the unit gives the flush pulse
      i_flush_m <= '1'; dstep; i_flush_m <= '0';
      rst <= '1'; dstep; rst <= '0';
      dstep;
      dcheck(m_flush = '0', "D11: reset does not clear the flush pulse");
      dsteps(40);
      dcheck(o_fbusy = '0', "D11: flush state after the reset");

      -- D12: reset in the clock of the flush done
      rst_arm_fd <= '1';
      i_flush_m <= '1'; dstep; i_flush_m <= '0';
      kk := 0;
      loop
        dstep;
        exit when rst_co = '1';
        kk := kk + 1;
        dcheck(kk < 200000, "timeout in D12: no flush done");
      end loop;
      rst_arm_fd <= '0';
      dstep;
      dcheck(o_fdone = '0', "D12: reset does not clear the flush done pulse");
      dsteps(6);
      dcheck(o_fbusy = '0', "D12: flush state after the reset");

      -- D13: reset in the clock of a response
      rst_arm_rv <= '1';
      present(2, '0', RBASE + 24, 0);
      dwait_hs(2, "D13 read");
      kk := 0;
      loop
        dstep;
        exit when rst_co = '1';
        kk := kk + 1;
        dcheck(kk < 5000, "timeout in D13: no response");
      end loop;
      rst_arm_rv <= '0';
      dstep;
      dcheck(o_rvalid = "0000", "D13: reset does not clear the response");
      dsteps(6);
      dcheck(o_err = '0', "D13: o_err after the reset");
    end if;

    -- end of phase D: write back and compare the memory
    ddrop;
    dsteps(6);
    ddrain("end of D");
    dflush("end of D");
    bad := axi_mem.count_diff;
    if bad > 0 then
      report "memory differs at word " & integer'image(axi_mem.first_diff) severity error;
    end if;
    dcheck(bad = 0, integer'image(bad) & " words differ after phase D");
    dcheck(o_err = '0', "o_err is set after phase D");
    d_en <= '0';
    wait_clk(3);

    report "gs_memarb_tb: ALL TESTS PASS, requests " & integer'image(n_grants) & " responses " &
           integer'image(n_resp) & " flushes " & integer'image(n_fl_done) &
           " max wait (grants of others) " & integer'image(max_wait) &
           " min latency " & integer'image(min_lat) &
           " clocks per request x1000 " & integer'image(tot_c * 1000 / tot_r) severity note;
    finish;
    wait;
  end process;

end architecture sim;
