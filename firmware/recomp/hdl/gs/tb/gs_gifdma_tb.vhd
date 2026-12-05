-------------------------------------------------------------------------------
-- Title      : Testbench of gs_gifdma: unit test and chain test (PLAN M5)
-- File       : gs_gifdma_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- The testbench uses axi_mem_model as the AXI slave (random latency, random gaps
-- in RVALID). It has two modes. The generic CHAIN_STIM selects the mode.
--
-- Unit test (CHAIN_STIM = ""): TRIALS trials. Each trial has a random ring (base,
--   size), a random back pressure at the output and random moves of the write pointer.
--   The software model writes the ring only in the free part (it uses o_rd_ptr).
--   The test compares each output quadword with the data the software wrote, in order.
--   It checks o_rd_ptr in each clock, and that the unit reads exactly the written
--   bytes (no read ahead of the write pointer). Each 8 trials, trial 3 aborts the
--   transfer with i_enable and trial 6 injects an RRESP error into one beat (the
--   response is SLVERR, EXOKAY or DECERR, in turn). The test checks that the unit
--   starts no burst after the error flag. The unit must also start no burst in a clock
--   where i_enable is '0' (check in each clock). A directed sweep of aborts hits this
--   rule: it sets i_enable to '0' at 16 different clock offsets after the address
--   handshake of a burst, for 3 values of the output back pressure. After the trials, two
--   directed tests reset the unit with i_reset: one with a full FIFO and one after an
--   error (bus idle).
--   They check the outputs in the clock after the reset and a new transfer.
--   Any error ends the simulation at once with severity failure.
--
-- Chain test (CHAIN_STIM = name of a stimulus file of gif_vectors): the testbench
--   writes the GIF quadwords of the file into a small ring (CHAIN_RING quadwords)
--   in the model memory. The output of gs_gifdma goes to gif_unpack. The path of
--   each quadword and the GIF resets come from the stimulus file (side band in the
--   testbench, because the ring has the data only). The outputs of gif_unpack are
--   compared with CHAIN_EXP (the reference of the CPU GS, as in gif_unpack_tb).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_gifdma_tb is
  generic (
    SEED       : positive := 1;
    MAX_LAT    : natural  := 12;
    GAP_PCT    : natural  := 30;
    TRIALS     : natural  := 48;
    ADDR_W     : natural  := 32;
    BURST_LEN  : natural  := 16;
    FIFO_DEPTH : natural  := 32;
    CHAIN_STIM : string   := "";
    CHAIN_EXP  : string   := "";
    CHAIN_RING : natural  := 1024;
    CHAIN_LOW  : natural  := 30         -- percent of clocks with i_ready = '0' in the chain test
  );
end entity gs_gifdma_tb;

architecture sim of gs_gifdma_tb is

  constant MEM_BYTES : natural := 4194304;

  signal clk          : std_logic := '0';
  signal i_reset      : std_logic := '1';
  signal i_enable     : std_logic := '0';
  signal i_base       : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
  signal i_size       : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
  signal i_wr_ptr     : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
  signal o_rd_ptr     : std_logic_vector(ADDR_W - 1 downto 0);
  signal o_idle       : std_logic;
  signal o_error      : std_logic;
  signal axi_araddr   : std_logic_vector(ADDR_W - 1 downto 0);
  signal axi_arlen    : std_logic_vector(7 downto 0);
  signal axi_arsize   : std_logic_vector(2 downto 0);
  signal axi_arburst  : std_logic_vector(1 downto 0);
  signal axi_arvalid  : std_logic;
  signal axi_arready  : std_logic;
  signal axi_rdata    : std_logic_vector(127 downto 0);
  signal axi_rresp_m  : std_logic_vector(1 downto 0);
  signal axi_rresp    : std_logic_vector(1 downto 0);
  signal axi_rlast    : std_logic;
  signal axi_rvalid   : std_logic;
  signal axi_rready   : std_logic;
  signal o_valid      : std_logic;
  signal i_ready      : std_logic := '0';
  signal o_data       : std_logic_vector(127 downto 0);
  signal rd_bytes     : natural;

  signal araddr32     : std_logic_vector(31 downto 0);

  -- error injection
  signal beat_cnt     : natural := 0;
  signal inj_en       : std_logic := '0';
  signal inj_target   : natural := 0;
  signal inj_resp     : std_logic_vector(1 downto 0) := "10";

  -- gif_unpack (chain test)
  signal gu_reset     : std_logic := '0';
  signal gu_valid     : std_logic := '0';
  signal gu_path      : std_logic_vector(1 downto 0) := "00";
  signal gu_data      : std_logic_vector(127 downto 0) := (others => '0');
  signal gu_w0_valid  : std_logic;
  signal gu_w0_reg    : std_logic_vector(7 downto 0);
  signal gu_w0_data   : std_logic_vector(63 downto 0);
  signal gu_w1_valid  : std_logic;
  signal gu_w1_reg    : std_logic_vector(7 downto 0);
  signal gu_w1_data   : std_logic_vector(63 downto 0);
  signal gu_img_valid : std_logic;
  signal gu_img_data  : std_logic_vector(127 downto 0);

  shared variable rg : rng_t;

  -- test data of quadword n of a transfer
  function exp_q(n : natural; tseed_i : natural) return std_logic_vector is
    variable v : std_logic_vector(127 downto 0);
  begin
    for k in 0 to 3 loop
      v(32 * k + 31 downto 32 * k) := pattern(n * 4 + k, tseed_i);
    end loop;
    return v;
  end function;

begin

  clk <= not clk after 5 ns;

  araddr32   <= std_logic_vector(resize(unsigned(axi_araddr), 32));
  axi_rresp  <= inj_resp when inj_en = '1' and beat_cnt = inj_target and axi_rvalid = '1' else axi_rresp_m;

  dut : entity work.gs_gifdma
    generic map (ADDR_W => ADDR_W, BURST_LEN => BURST_LEN, FIFO_DEPTH => FIFO_DEPTH)
    port map (
      clk => clk, i_reset => i_reset, i_enable => i_enable, i_base => i_base, i_size => i_size,
      i_wr_ptr => i_wr_ptr, o_rd_ptr => o_rd_ptr, o_idle => o_idle, o_error => o_error,
      o_axi_araddr => axi_araddr, o_axi_arlen => axi_arlen, o_axi_arsize => axi_arsize,
      o_axi_arburst => axi_arburst, o_axi_arvalid => axi_arvalid, i_axi_arready => axi_arready,
      i_axi_rdata => axi_rdata, i_axi_rresp => axi_rresp, i_axi_rlast => axi_rlast,
      i_axi_rvalid => axi_rvalid, o_axi_rready => axi_rready,
      o_valid => o_valid, i_ready => i_ready, o_data => o_data
    );

  mdl : entity work.axi_mem_model
    generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT)
    port map (
      clk => clk,
      i_axi_araddr => araddr32, i_axi_arlen => axi_arlen, i_axi_arsize => axi_arsize,
      i_axi_arburst => axi_arburst, i_axi_arvalid => axi_arvalid, o_axi_arready => axi_arready,
      o_axi_rdata => axi_rdata, o_axi_rresp => axi_rresp_m, o_axi_rlast => axi_rlast,
      o_axi_rvalid => axi_rvalid, i_axi_rready => axi_rready,
      i_axi_awaddr => (31 downto 0 => '0'), i_axi_awlen => (7 downto 0 => '0'),
      i_axi_awsize => "000", i_axi_awburst => "00", i_axi_awvalid => '0', o_axi_awready => open,
      i_axi_wdata => (127 downto 0 => '0'), i_axi_wstrb => (15 downto 0 => '0'),
      i_axi_wlast => '0', i_axi_wvalid => '0', o_axi_wready => open,
      o_axi_bresp => open, o_axi_bvalid => open, i_axi_bready => '1',
      o_rd_bytes => rd_bytes, o_wr_bytes => open, o_wr_strb_bytes => open
    );

  gu : entity work.gif_unpack
    port map (
      clk => clk, i_reset => gu_reset, i_valid => gu_valid, i_path => gu_path, i_data => gu_data,
      o_w0_valid => gu_w0_valid, o_w0_reg => gu_w0_reg, o_w0_data => gu_w0_data,
      o_w1_valid => gu_w1_valid, o_w1_reg => gu_w1_reg, o_w1_data => gu_w1_data,
      o_img_valid => gu_img_valid, o_img_data => gu_img_data
    );

  -----------------------------------------------------------------------------
  -- Unit test
  -----------------------------------------------------------------------------
  g_unit : if CHAIN_STIM'length = 0 generate
    p_unit : process
      variable size_q, size_b, base_b : natural;
      variable total, n, w_n, wrb     : natural;
      variable tseed                  : natural;
      variable low_pct                : natural;
      variable cyc                    : natural;
      variable n_max                  : natural;
      variable active                 : boolean;
      variable rd0, rd1, errbeat      : natural;
      variable kind                   : natural;
      variable cnt_ok, cnt_abort, cnt_err : natural := 0;
      variable q_total                : natural := 0;
      variable stable, k, abort_n     : natural;
      variable fillq, rdp, free_q     : natural;
      variable prev_av, prev_err      : std_logic := '0';
      variable prev_en                : std_logic := '0';

      procedure fail(msg : string) is
      begin
        report "gs_gifdma_tb FAIL (trial, cycle " & integer'image(cyc) & "): " & msg severity failure;
      end procedure;

      procedure step is
      begin
        wait until rising_edge(clk);
        if axi_rvalid = '1' and axi_rready = '1' then
          beat_cnt <= beat_cnt + 1;
        end if;
        if active then
          if unsigned(o_rd_ptr) /= to_unsigned((16 * n) mod size_b, ADDR_W) then
            fail("o_rd_ptr " & integer'image(to_integer(unsigned(o_rd_ptr))) & " expected "
                 & integer'image((16 * n) mod size_b) & " after " & integer'image(n) & " quadwords");
          end if;
          if o_valid = '1' and i_ready = '1' then
            if n >= n_max then
              fail("extra quadword " & integer'image(n));
            end if;
            if o_data /= exp_q(n, tseed) then
              fail("data of quadword " & integer'image(n) & " is " & to_hstring(o_data)
                   & ", expected " & to_hstring(exp_q(n, tseed)));
            end if;
            n := n + 1;
            q_total := q_total + 1;
          end if;
        end if;
        -- a new burst starts one clock after the decision. The decision uses o_error of the clock before.
        if axi_arvalid = '1' and prev_av = '0' and prev_err = '1' then
          fail("new burst after the error flag");
        end if;
        -- the same decision uses i_enable of the clock before: no burst starts while i_enable is '0'
        if axi_arvalid = '1' and prev_av = '0' and prev_en = '0' then
          fail("burst starts in a clock where i_enable is 0");
        end if;
        prev_av := axi_arvalid;
        prev_err := o_error;
        prev_en := i_enable;
        cyc := cyc + 1;
        if cyc > 3000000 then
          fail("timeout, n = " & integer'image(n) & " of " & integer'image(total));
        end if;
        if rg.nxt(100) < low_pct then i_ready <= '0'; else i_ready <= '1'; end if;
      end procedure;

      -- the software writes k quadwords into the ring and moves the write pointer
      procedure provide(kq : natural) is
        variable wi : natural;
      begin
        for j in 0 to kq - 1 loop
          wi := (base_b + wrb) / 4;
          for w in 0 to 3 loop
            axi_mem.set(wi + w, pattern(w_n * 4 + w, tseed));
          end loop;
          wrb := wrb + 16;
          if wrb >= size_b then wrb := 0; end if;
          w_n := w_n + 1;
        end loop;
        i_wr_ptr <= std_logic_vector(to_unsigned(wrb, ADDR_W));
      end procedure;

      procedure sw_move(limit : natural) is
        variable fq, kk : natural;
      begin
        rdp := to_integer(unsigned(o_rd_ptr));
        fq := (((wrb - rdp) mod size_b) / 16);
        free_q := size_q - 1 - fq;
        if free_q > limit - w_n then free_q := limit - w_n; end if;
        if free_q > 0 and rg.nxt(100) < 40 then
          kk := 1 + rg.nxt(free_q);
          if rg.nxt(4) = 0 then kk := free_q; end if;
          if kk > 1 + rg.nxt(40) and rg.nxt(2) = 0 then kk := 1 + rg.nxt(40); end if;
          if kk > free_q then kk := free_q; end if;
          provide(kk);
        end if;
      end procedure;

      procedure do_disable is
      begin
        i_enable <= '0';
        active := false;
        step;
        step;
        if o_valid = '1' then fail("o_valid is 1 while i_enable is 0"); end if;
        k := 0;
        while o_idle /= '1' loop
          step; k := k + 1;
          if k > 20000 then fail("o_idle does not come after disable"); end if;
        end loop;
        if unsigned(o_rd_ptr) /= 0 then fail("o_rd_ptr is not 0 after abort"); end if;
        if o_error /= '0' then fail("o_error is not 0 after abort"); end if;
        if o_valid /= '0' then fail("o_valid is 1 when idle"); end if;
        for i in 1 to 3 loop step; end loop;
      end procedure;

      -- Abort sweep: a ring that is full of valid data, so that the unit has a burst ready at all times.
      -- The unit can start the next burst in the clock after an address handshake. i_enable becomes
      -- '0' d clocks after the second to fourth handshake: d = 0 gives the first clock in which the
      -- next burst can start. The check in step finds a burst that starts in a clock where i_enable
      -- is '0'. lp is the percent of clocks with i_ready = '0'. The data and o_rd_ptr checks of step
      -- stay active up to the abort.
      procedure sweep_case(d : natural; lp : natural; ts : natural) is
        variable nb, kk3 : natural;
      begin
        size_q := 100; size_b := size_q * 16; base_b := 16 * 7003;
        tseed := ts; low_pct := lp;
        n := 0; w_n := 0; wrb := 0; n_max := 1000000;
        i_base   <= std_logic_vector(to_unsigned(base_b, ADDR_W));
        i_size   <= std_logic_vector(to_unsigned(size_b, ADDR_W));
        i_wr_ptr <= (others => '0');
        beat_cnt <= 0;
        inj_en   <= '0';
        step; step;
        i_enable <= '1';
        active := true;
        step;
        provide(size_q - 1);
        nb := 0; kk3 := 0;
        while nb < 2 + (d mod 3) loop
          step;
          -- values before the edge: an address handshake happens at this edge
          if axi_arvalid = '1' and axi_arready = '1' then nb := nb + 1; end if;
          kk3 := kk3 + 1;
          if kk3 > 100000 then fail("abort sweep: the unit starts no burst"); end if;
        end loop;
        for i in 1 to d loop step; end loop;
        do_disable;
      end procedure;

      -- Reset in the middle of a transfer (bus idle). The software sets the write pointer to 0 in the
      -- same clock. Before the reset a few quadwords are taken, then the output stops. Case 1: the FIFO
      -- is full (no credits). Case 2: an RRESP error is flagged. After the reset the unit must show the
      -- idle state in the next clock and must read a new transfer from the start of the ring.
      procedure reset_case(with_err : boolean; ts : natural) is
        variable errb, n_pre, kk2, stable2, rdb : natural;
        variable tot2 : natural;
      begin
        size_q := 40; size_b := size_q * 16; base_b := 16 * 7001;
        tseed := ts; low_pct := 0;
        n := 0; w_n := 0; wrb := 0; n_max := 1000000;
        tot2 := 3 * size_q;
        i_base   <= std_logic_vector(to_unsigned(base_b, ADDR_W));
        i_size   <= std_logic_vector(to_unsigned(size_b, ADDR_W));
        i_wr_ptr <= (others => '0');
        beat_cnt <= 0;
        inj_en   <= '0';
        step; step;
        n_pre := 3;
        if with_err then
          errb := (FIFO_DEPTH + 1) / 2;
          if errb > size_q / 2 then errb := size_q / 2; end if;  -- a beat of the ring data also with a large FIFO
          inj_target <= errb;
          inj_resp   <= "10";
          inj_en     <= '1';
          if n_pre > errb then n_pre := errb; end if;
        end if;
        i_enable <= '1';
        active := true;
        step;
        provide(size_q - 1);
        kk2 := 0;
        while n < n_pre loop
          step;
          kk2 := kk2 + 1;
          if kk2 > 100000 then fail("reset case: no data before the reset"); end if;
        end loop;
        low_pct := 100;
        -- the reads stop: FIFO full or error
        stable2 := 0; rdb := rd_bytes; kk2 := 0;
        while stable2 < 300 loop
          step;
          if rd_bytes = rdb then stable2 := stable2 + 1; else stable2 := 0; rdb := rd_bytes; end if;
          kk2 := kk2 + 1;
          if kk2 > 100000 then fail("reset case: the reads do not stop"); end if;
        end loop;
        if with_err then
          if o_error /= '1' then fail("reset case: no error flag before the reset"); end if;
        else
          if o_valid /= '1' then fail("reset case: no data in the FIFO before the reset"); end if;
          if o_error /= '0' then fail("reset case: o_error before the reset"); end if;
        end if;
        -- reset of one clock
        active := false;
        i_wr_ptr <= (others => '0');
        i_reset <= '1';
        step;
        i_reset <= '0';
        step;
        if o_valid /= '0' then fail("reset case: o_valid after the reset"); end if;
        if unsigned(o_rd_ptr) /= 0 then fail("reset case: o_rd_ptr is not 0 after the reset"); end if;
        if o_error /= '0' then fail("reset case: o_error after the reset"); end if;
        if o_idle /= '1' then fail("reset case: o_idle after the reset"); end if;
        -- a new transfer from the start of the ring
        inj_en <= '0';
        tseed := ts + 1; n := 0; w_n := 0; wrb := 0; n_max := tot2; low_pct := 20;
        active := true;
        kk2 := 0;
        while n < tot2 loop
          sw_move(tot2);
          step;
          kk2 := kk2 + 1;
          if kk2 > 100000 then fail("reset case: no data after the reset, n = " & integer'image(n)); end if;
        end loop;
        for i in 1 to 40 loop
          step;
          if o_valid = '1' then fail("reset case: quadword after the last one"); end if;
        end loop;
        if o_error /= '0' then fail("reset case: o_error in the new transfer"); end if;
        do_disable;
      end procedure;

    begin
      rg.init(SEED + 11, SEED + 23);
      axi_mem.fill_pattern(SEED);
      active := false; cyc := 0; n := 0; n_max := 0; size_b := 16; tseed := 0; low_pct := 0;
      i_reset <= '1';
      for i in 1 to 4 loop step; end loop;
      i_reset <= '0';
      step; step;

      for t in 0 to TRIALS - 1 loop
        -- choose the ring
        case rg.nxt(4) is
          when 0      => size_q := 2 + rg.nxt(4);
          when 1      => size_q := 2 + rg.nxt(64);
          when 2      => size_q := 2 + rg.nxt(600);
          when others => size_q := 250 + rg.nxt(300);
        end case;
        size_b := size_q * 16;
        base_b := 16 * rg.nxt((MEM_BYTES - size_b) / 16 + 1);
        if rg.nxt(4) = 0 then
          base_b := ((base_b / 4096) * 4096) + 4096 - 16 * (1 + rg.nxt(3));   -- near a 4 KiB boundary
          if base_b + size_b > MEM_BYTES then base_b := MEM_BYTES - size_b; end if;
        end if;
        total := size_q * (1 + rg.nxt(4)) + 2 + rg.nxt(50);
        case rg.nxt(4) is
          when 0      => low_pct := 0;
          when 1      => low_pct := 30;
          when 2      => low_pct := 70;
          when others => low_pct := 92;
        end case;
        kind := 0;
        if t mod 8 = 3 then kind := 1; end if;
        if t mod 8 = 6 then kind := 2; if low_pct > 50 then low_pct := 50; end if; end if;
        tseed := 1000 + t;
        n := 0; w_n := 0; wrb := 0; n_max := total;
        i_base   <= std_logic_vector(to_unsigned(base_b, ADDR_W));
        i_size   <= std_logic_vector(to_unsigned(size_b, ADDR_W));
        i_wr_ptr <= (others => '0');
        beat_cnt <= 0;
        inj_en   <= '0';
        step; step;
        rd0 := rd_bytes;
        if kind = 2 then
          errbeat := rg.nxt(total);
          inj_target <= errbeat;
          case (t / 8) mod 3 is
            when 0      => inj_resp <= "10";   -- SLVERR
            when 1      => inj_resp <= "01";   -- EXOKAY (not OKAY: an error for this unit)
            when others => inj_resp <= "11";   -- DECERR
          end case;
          inj_en <= '1';
          n_max := errbeat;
        end if;
        i_enable <= '1';
        active := true;
        step;
        if o_idle /= '0' then null; end if;
        abort_n := rg.nxt(total);

        case kind is
          when 0 =>
            while n < total loop
              sw_move(total);
              step;
            end loop;
            for i in 1 to 60 loop
              step;
              if o_valid = '1' then fail("quadword after the last one"); end if;
            end loop;
            if rd_bytes - rd0 /= total * 16 then
              fail("read " & integer'image(rd_bytes - rd0) & " bytes, expected " & integer'image(total * 16));
            end if;
            if o_error /= '0' then fail("o_error set without an error"); end if;
            do_disable;
            cnt_ok := cnt_ok + 1;

          when 1 =>
            while n < abort_n loop
              sw_move(total);
              step;
            end loop;
            for i in 1 to rg.nxt(30) loop sw_move(total); step; end loop;
            do_disable;
            cnt_abort := cnt_abort + 1;

          when others =>
            while o_error /= '1' loop
              sw_move(total);
              step;
            end loop;
            -- wait until the read traffic stops and the FIFO is empty
            stable := 0; rd1 := rd_bytes;
            while stable < 300 or n < errbeat loop
              sw_move(total);
              step;
              if rd_bytes = rd1 then stable := stable + 1; else stable := 0; rd1 := rd_bytes; end if;
            end loop;
            if n /= errbeat then fail("delivered " & integer'image(n) & " quadwords, expected " & integer'image(errbeat)); end if;
            if o_valid = '1' then fail("o_valid after the error"); end if;
            if axi_arvalid = '1' then fail("new burst after the error"); end if;
            if o_error /= '1' then fail("o_error dropped"); end if;
            do_disable;
            cnt_err := cnt_err + 1;
        end case;
        inj_en <= '0';
      end loop;

      -- abort sweep (burst start in the clock where i_enable becomes 0)
      for d in 0 to 15 loop
        sweep_case(d, 0, 3000 + 3 * d);
        sweep_case(d, 50, 3001 + 3 * d);
        sweep_case(d, 90, 3002 + 3 * d);
      end loop;

      -- reset in the middle
      reset_case(false, 2000);
      reset_case(true, 2100);

      report "gs_gifdma_tb unit: " & integer'image(TRIALS) & " trials (" & integer'image(cnt_ok) & " normal, "
        & integer'image(cnt_abort) & " abort, " & integer'image(cnt_err) & " rresp error), "
        & integer'image(q_total) & " quadwords, 0 errors" severity note;
      assert cnt_ok > 0 report "no normal trial" severity failure;
      report "gs_gifdma_tb PASS" severity note;
      finish;
    end process p_unit;
  end generate g_unit;

  -----------------------------------------------------------------------------
  -- Chain test: ring -> gs_gifdma -> gif_unpack, compare with the CPU GS reference
  -----------------------------------------------------------------------------
  g_chain : if CHAIN_STIM'length > 0 generate
    p_chain : process
      type nat_arr_t is array (natural range <>) of natural;
      constant BASE_B : natural := 1048576;
      constant SIZE_B : natural := CHAIN_RING * 16;
      variable side_path : nat_arr_t(0 to CHAIN_RING - 1) := (others => 0);
      variable side_rst  : nat_arr_t(0 to CHAIN_RING - 1) := (others => 0);
      file fs, fe       : text;
      variable status   : file_open_status;
      variable ls, le   : line;
      variable ch       : character;
      variable path     : integer;
      variable data     : std_logic_vector(127 downto 0);
      variable w_n, n, wrb, rdp, free_q, kk : natural := 0;
      variable pend_rst : boolean := false;
      variable phase    : natural := 0;
      variable cyc      : natural := 0;
      variable outputs  : natural := 0;
      variable resets   : natural := 0;

      procedure fail(msg : string) is
      begin
        report "gs_gifdma_tb chain FAIL at quadword " & integer'image(n) & ", output " & integer'image(outputs)
          & ": " & msg severity failure;
      end procedure;

      procedure expect_reg(r : std_logic_vector(7 downto 0); v : std_logic_vector(63 downto 0)) is
        variable er : std_logic_vector(7 downto 0);
        variable ev : std_logic_vector(63 downto 0);
        variable k  : character;
      begin
        outputs := outputs + 1;
        if endfile(fe) then fail("write " & to_hstring(r) & " " & to_hstring(v) & ", no more expected lines"); end if;
        readline(fe, le);
        read(le, k);
        if k /= 'R' then fail("write " & to_hstring(r) & " " & to_hstring(v) & ", expected an image quadword"); end if;
        hread(le, er);
        hread(le, ev);
        if er /= r or ev /= v then
          fail("write " & to_hstring(r) & " " & to_hstring(v) & ", expected " & to_hstring(er) & " " & to_hstring(ev));
        end if;
      end procedure;

      procedure expect_img(v : std_logic_vector(127 downto 0)) is
        variable ev : std_logic_vector(127 downto 0);
        variable k  : character;
      begin
        outputs := outputs + 1;
        if endfile(fe) then fail("image " & to_hstring(v) & ", no more expected lines"); end if;
        readline(fe, le);
        read(le, k);
        if k /= 'I' then fail("image " & to_hstring(v) & ", expected a register write"); end if;
        hread(le, ev);
        if ev /= v then fail("image " & to_hstring(v) & ", expected " & to_hstring(ev)); end if;
      end procedure;

      procedure step is
      begin
        wait until rising_edge(clk);
        -- outputs of gif_unpack (registered, one clock after the input)
        if gu_w0_valid = '1' then expect_reg(gu_w0_reg, gu_w0_data); end if;
        if gu_w1_valid = '1' then expect_reg(gu_w1_reg, gu_w1_data); end if;
        if gu_img_valid = '1' then expect_img(gu_img_data); end if;
        -- the quadword that gs_gifdma gives to gif_unpack
        if o_valid = '1' and i_ready = '1' then
          gu_valid <= '1';
          gu_path  <= std_logic_vector(to_unsigned(side_path(n mod CHAIN_RING), 2));
          gu_data  <= o_data;
          n := n + 1;
        else
          gu_valid <= '0';
        end if;
        -- GIF reset in its own clock, before the quadword that follows it
        if phase = 1 then
          gu_reset <= '1'; i_ready <= '0'; phase := 2;
        elsif phase = 2 then
          gu_reset <= '0'; side_rst(n mod CHAIN_RING) := 0; phase := 0; resets := resets + 1;
          i_ready <= '1';
        else
          gu_reset <= '0';
          if n < w_n and side_rst(n mod CHAIN_RING) = 1 then
            phase := 1; i_ready <= '0';
          elsif rg.nxt(100) < CHAIN_LOW then
            i_ready <= '0';
          else
            i_ready <= '1';
          end if;
        end if;
        cyc := cyc + 1;
        if cyc > 40000000 then fail("timeout"); end if;
      end procedure;

      procedure fill(maxk : natural) is
        variable fq, k, wi : natural;
      begin
        rdp := to_integer(unsigned(o_rd_ptr));
        fq := ((wrb - rdp) mod SIZE_B) / 16;
        free_q := CHAIN_RING - 1 - fq;
        k := 0;
        while k < maxk and free_q > 0 and not endfile(fs) loop
          readline(fs, ls);
          read(ls, ch);
          if ch = 'X' then
            pend_rst := true;
          else
            read(ls, path);
            hread(ls, data);
            wi := (BASE_B + wrb) / 4;
            for w in 0 to 3 loop
              axi_mem.set(wi + w, data(32 * w + 31 downto 32 * w));
            end loop;
            side_path(w_n mod CHAIN_RING) := path;
            if pend_rst then side_rst(w_n mod CHAIN_RING) := 1; else side_rst(w_n mod CHAIN_RING) := 0; end if;
            pend_rst := false;
            wrb := wrb + 16;
            if wrb >= SIZE_B then wrb := 0; end if;
            w_n := w_n + 1;
            free_q := free_q - 1;
            k := k + 1;
          end if;
        end loop;
        if k > 0 then
          i_wr_ptr <= std_logic_vector(to_unsigned(wrb, ADDR_W));
        end if;
      end procedure;

    begin
      rg.init(SEED + 11, SEED + 23);
      axi_mem.fill_pattern(SEED);
      file_open(status, fs, CHAIN_STIM, read_mode);
      assert status = open_ok report "cannot open " & CHAIN_STIM severity failure;
      file_open(status, fe, CHAIN_EXP, read_mode);
      assert status = open_ok report "cannot open " & CHAIN_EXP severity failure;
      i_reset <= '1';
      for i in 1 to 4 loop step; end loop;
      i_reset <= '0';
      i_base   <= std_logic_vector(to_unsigned(BASE_B, ADDR_W));
      i_size   <= std_logic_vector(to_unsigned(SIZE_B, ADDR_W));
      i_wr_ptr <= (others => '0');
      step; step;
      i_enable <= '1';
      step;
      while not (endfile(fs) and n = w_n) loop
        if rg.nxt(100) < 50 then fill(1 + rg.nxt(30)); end if;
        step;
      end loop;
      for i in 1 to 40 loop step; end loop;
      if not endfile(fe) then fail("expected lines are left after the last quadword"); end if;
      if o_error /= '0' then fail("o_error set"); end if;
      report "gs_gifdma_tb chain: " & integer'image(n) & " quadwords through a ring of " & integer'image(CHAIN_RING)
        & " quadwords, " & integer'image(resets) & " GIF resets, " & integer'image(outputs) & " outputs, 0 errors"
        severity note;
      assert n > 0 report "no quadwords in " & CHAIN_STIM severity failure;
      report "gs_gifdma_tb chain PASS" severity note;
      finish;
    end process p_chain;
  end generate g_chain;

end architecture sim;
