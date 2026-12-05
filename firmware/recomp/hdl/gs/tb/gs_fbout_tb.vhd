-------------------------------------------------------------------------------
-- Title      : Testbench of gs_fbout (PLAN M5)
-- File       : gs_fbout_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Drives gs_fbout with a pixel stream like gs_pcrtc (random sizes, random
-- pixels, one pixel in each clock, optional gaps). The driver holds a pixel and its
-- flags while o_ready = '0' (the stall of gs_pcrtc). The AXI side is the model
-- axi_mem_model with random latency and random gaps. The model has 4 MiB.
-- Buffer 0 is at byte 0 and buffer 1 is at byte 0x200000.
-- After each frame the testbench builds the expected layout in the reference
-- array of the memory. It compares the whole memory (both buffers) with the
-- reference array. Thus a write outside of the picture is an error too.
-- It also checks:
--  * the count of the bytes with a write strobe,
--  * o_frame_done, o_frame_drop, o_front and the counters,
--  * the buffer change after a complete frame,
--  * that a frame with an error does not change the front buffer,
--  * that a frame that starts while o_busy = '1' is ignored,
--  * the stability of the AXI address and data channel,
--  * that no write response is open when a frame ends.
-- The testbench gives each row at least MIN_ROW clocks (like a line blank).
-- Each error is a failure. A frame with an error is allowed only if the
-- generic ALLOW_DROP is not 0. With ALLOW_DROP = 2 at least one such frame
-- is required.
-- AXI slave: AW_Q = 0 (default) uses the model axi_mem_model. It accepts one burst address at a time and needs
-- 3 clocks between two bursts. AW_Q > 0 uses a slave with an address queue (up to AW_Q open bursts). It accepts
-- the address in advance. It accepts the beats of the open bursts in order, never before the address. GAP_PCT gives
-- gaps in AWREADY and WREADY. MAX_LAT gives a random delay of each write response. With GAP_PCT = 0 the slave gives
-- WREADY = '1' in each clock with an open burst. This slave tests bursts without a gap.
-- W_BEFORE_AW (needs AW_Q = 0) goes to axi_mem_model: the model gives AWREADY only after WVALID of the burst
-- and accepts all beats of about half of the bursts before the address. A unit that waits for AWREADY before
-- WVALID stops then. The time limit of a frame finds it.
-- The generics MAX_BEATS and AW_AHEAD go to the unit (short bursts, a small burst queue).
-- Rate test (generic RATE_CHECK): it needs AW_Q > 0, GAP_PCT = 0, MAX_LAT = 0, MIN_ROW = 0 and IN_GAP_PCT = 0. It
-- sends a large frame and frames of narrow rows. The unit must give a beat in each clock where the slave is ready
-- and has an open burst. The stall of the input must be short. The slave counts the clocks with an open burst
-- and no data.
-- Stall (generic STALL_EN, default true): with the stall the line buffer cannot overrun.
-- The random frames must have no drop. STALL_MIN is the least number of stall clocks
-- (o_ready = '0' while the driver has a pixel) in the random frames. With STALL_EN =
-- false o_ready must be '1' all the time, and a full line buffer drops the frame (the
-- safety path, ALLOW_DROP = 1 or 2 for it).
-- After the random frames, directed tests run (in each configuration):
--  * frames with an error: width 0, height 0, width above MAX_W, a short row,
--    a long row. Each frame must give o_frame_drop, no change of o_front and
--    the write strobe bytes of the rows that the unit accepted.
--  * a write response that is not OKAY (SLVERR, EXOKAY and DECERR, in the first
--    and in later bursts). The data are in the memory, the frame is dropped.
--  * a line buffer overrun with a stopped AXI side. With STALL_EN = false the unit
--    writes the first n rows and drops the frame. With STALL_EN = true the unit
--    takes exactly n rows, then o_ready goes to '0'. The testbench starts the AXI
--    side again after 40 clocks of stall. The frame must be complete and exact.
--    n = LINES + 1 for a row of one beat and V_REP = 1 (the W output register holds
--    the beat of the first row, because W does not wait for AWREADY), else n = LINES.
--  * a frame that starts at the first clock edge after the end of the last frame (two
--    frames, 1x3 and 1x3, and 16x2 and 5x4). The test checks the stall output at the
--    first clock of a frame (LINES = 1 and rows of one pixel need it).
--  * a reset between frames: o_front, the buffer roles and the counters.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_fbout_tb is
  generic (
    SEED         : positive := 1;
    MAX_LAT      : natural  := 12;
    GAP_PCT      : natural  := 30;
    IN_GAP_PCT   : natural  := 0;       -- chance in percent of a gap in the pixel stream
    FB_W         : positive := 704;
    FB_H         : positive := 512;
    STRIDE_BYTES : positive := 2816;
    H_REP        : positive := 1;
    V_REP        : positive := 1;
    MAX_W        : positive := 640;     -- largest width of the adapter
    TEST_W       : positive := 640;     -- largest width of a test frame
    TEST_H       : positive := 512;     -- largest height of a test frame
    LINES        : positive := 8;
    NFRAMES      : positive := 24;
    MIN_ROW      : natural  := 32;      -- smallest clocks for a row (narrow rows are slower than the AXI side)
    B2B_PCT      : natural  := 15;      -- chance in percent of a frame that starts while busy
    ALLOW_DROP   : natural  := 0;
    STALL_EN     : boolean  := true;
    STALL_MIN    : natural  := 0;       -- least stall clocks in the random frames (STALL_EN = true)
    AW_Q         : natural  := 0;       -- 0: model axi_mem_model, else slave with an address queue of this depth
    MAX_BEATS    : positive range 1 to 256 := 16;   -- generic of the unit
    AW_AHEAD     : positive range 1 to 100 := 4;    -- generic of the unit
    RATE_CHECK   : boolean  := false;   -- rate test at the end (needs AW_Q > 0, no gaps, no latency)
    W_BEFORE_AW  : boolean  := false    -- model: AWREADY only after WVALID of the burst (needs AW_Q = 0)
  );
end entity gs_fbout_tb;

architecture sim of gs_fbout_tb is
  constant BASE1 : natural := 16#200000#;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  signal i_valid, i_sof, i_eol, i_eof : std_logic := '0';
  signal i_r, i_g, i_b : std_logic_vector(7 downto 0) := (others => '0');
  signal i_width, i_height : std_logic_vector(11 downto 0) := (others => '0');
  signal base0_s, base1_s : std_logic_vector(31 downto 0);

  signal o_busy, o_done, o_drop, o_front : std_logic;
  signal o_ready : std_logic;
  signal o_fcnt, o_dcnt : std_logic_vector(15 downto 0);

  signal awaddr  : std_logic_vector(31 downto 0);
  signal awlen   : std_logic_vector(7 downto 0);
  signal awsize  : std_logic_vector(2 downto 0);
  signal awburst : std_logic_vector(1 downto 0);
  signal awvalid, awready : std_logic;
  signal wdata   : std_logic_vector(127 downto 0);
  signal wstrb   : std_logic_vector(15 downto 0);
  signal wlast, wvalid, wready : std_logic;
  signal bresp   : std_logic_vector(1 downto 0);
  signal bvalid, bready : std_logic := '0';
  signal wr_strb_bytes : natural := 0;

  signal done_cnt, drop_cnt : natural := 0;
  signal quit : boolean := false;

  -- controls of the directed tests
  signal axi_stall : std_logic := '0';       -- no handshake on the AW and W channels
  signal awvalid_m, wvalid_m : std_logic;
  signal awready_m, wready_m : std_logic := '0';
  signal w_bub     : natural := 0;           -- AW_Q > 0: clocks with a ready slave, an open burst and no data
  signal bresp_m   : std_logic_vector(1 downto 0);
  signal b_inj_en  : std_logic := '0';       -- the response number b_inj_idx is not OKAY
  signal b_inj_idx : natural := 0;
  signal b_inj_val : std_logic_vector(1 downto 0) := "10";
  signal b_cnt     : natural := 0;
  signal b_clr     : std_logic := '0';

  shared variable rng : rng_t;
  shared variable rngf : rng_t;
begin
  clk <= not clk after 5 ns when not quit else '0';
  awvalid_m <= awvalid and not axi_stall;
  wvalid_m  <= wvalid and not axi_stall;
  awready   <= awready_m and not axi_stall;
  wready    <= wready_m and not axi_stall;
  bresp     <= b_inj_val when (b_inj_en = '1' and bvalid = '1' and b_cnt = b_inj_idx) else bresp_m;
  base0_s <= x"00000000";
  base1_s <= std_logic_vector(to_unsigned(BASE1, 32));

  dut : entity work.gs_fbout
    generic map (FB_W => FB_W, FB_H => FB_H, STRIDE_BYTES => STRIDE_BYTES, H_REP => H_REP, V_REP => V_REP,
                 MAX_W => MAX_W, LINES => LINES, STALL_EN => STALL_EN, MAX_BEATS => MAX_BEATS, AW_AHEAD => AW_AHEAD)
    port map (clk => clk, rst => rst,
              i_valid => i_valid, i_sof => i_sof, i_eol => i_eol, i_eof => i_eof,
              i_r => i_r, i_g => i_g, i_b => i_b, i_width => i_width, i_height => i_height,
              o_ready => o_ready,
              i_base0 => base0_s, i_base1 => base1_s,
              o_busy => o_busy, o_frame_done => o_done, o_frame_drop => o_drop, o_front => o_front,
              o_frame_cnt => o_fcnt, o_drop_cnt => o_dcnt,
              o_axi_awaddr => awaddr, o_axi_awlen => awlen, o_axi_awsize => awsize, o_axi_awburst => awburst,
              o_axi_awvalid => awvalid, i_axi_awready => awready,
              o_axi_wdata => wdata, o_axi_wstrb => wstrb, o_axi_wlast => wlast, o_axi_wvalid => wvalid,
              i_axi_wready => wready, i_axi_bresp => bresp, i_axi_bvalid => bvalid, o_axi_bready => bready);

  g_model : if AW_Q = 0 generate
    mem : entity work.axi_mem_model
      generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT, W_BEFORE_AW => W_BEFORE_AW)
      port map (clk => clk,
                i_axi_araddr => (others => '0'), i_axi_arlen => (others => '0'), i_axi_arsize => "100",
                i_axi_arburst => "01", i_axi_arvalid => '0', o_axi_arready => open, o_axi_rdata => open,
                o_axi_rresp => open, o_axi_rlast => open, o_axi_rvalid => open, i_axi_rready => '1',
                i_axi_awaddr => awaddr, i_axi_awlen => awlen, i_axi_awsize => awsize, i_axi_awburst => awburst,
                i_axi_awvalid => awvalid_m, o_axi_awready => awready_m,
                i_axi_wdata => wdata, i_axi_wstrb => wstrb, i_axi_wlast => wlast, i_axi_wvalid => wvalid_m,
                o_axi_wready => wready_m, o_axi_bresp => bresp_m, o_axi_bvalid => bvalid, i_axi_bready => bready,
                o_rd_bytes => open, o_wr_bytes => open, o_wr_strb_bytes => wr_strb_bytes);
  end generate g_model;

  -- Slave with an address queue. The values of the signals before the clock edge are the values that the master sees.
  g_fast : if AW_Q > 0 generate
    p_fast : process (clk)
      type q_arr_t is array (0 to AW_Q - 1) of natural;
      variable q_base, q_len : q_arr_t;
      variable q_hd, q_n : natural := 0;     -- first open burst, number of open bursts
      variable got       : natural := 0;     -- beats of the first open burst that the slave has taken
      type bt_arr_t is array (0 to 1023) of natural;
      variable b_t       : bt_arr_t;         -- clock number from which the response of a burst can go
      variable b_hd, b_n : natural := 0;     -- first burst without response, number of such bursts
      variable now_n     : natural := 0;     -- clock number
      variable sb        : natural := 0;
      variable bub       : natural := 0;
      variable a         : unsigned(31 downto 0);
      variable len, tl   : natural;
      variable w         : std_logic_vector(31 downto 0);
      variable bv        : std_logic := '0';
    begin
      if rising_edge(clk) then
        if rst = '0' then
          -- address handshake
          if awready_m = '1' and awvalid_m = '1' then
            a := unsigned(awaddr);
            len := to_integer(unsigned(awlen)) + 1;
            assert awburst = "01" report "slave: write burst is not INCR" severity failure;
            assert awsize = "100" report "slave: write size is not 16 bytes" severity failure;
            assert (to_integer(a(11 downto 0)) + len * 16) <= 4096 report "slave: write burst crosses a 4 KiB boundary" severity failure;
            assert a(31 downto 22) = 0 and a(3 downto 0) = "0000" report "slave: write address out of range or not aligned" severity failure;
            assert len <= MAX_BEATS report "slave: burst longer than MAX_BEATS" severity failure;
            assert q_n < AW_Q report "slave: address queue overflow" severity failure;
            tl := (q_hd + q_n) mod AW_Q;
            q_base(tl) := to_integer(a(21 downto 2));
            q_len(tl)  := len;
            q_n := q_n + 1;
          end if;
          -- data: a beat of the first open burst
          if wvalid_m = '1' and wready_m = '1' then
            assert q_n > 0 report "slave: data before the address" severity failure;
            for k in 0 to 3 loop
              if wstrb(4 * k + 3 downto 4 * k) = "1111" then
                axi_mem.set(q_base(q_hd) + 4 * got + k, wdata(32 * k + 31 downto 32 * k));
                sb := sb + 4;
              else
                assert wstrb(4 * k + 3 downto 4 * k) = "0000" report "slave: partial strobe not supported" severity failure;
              end if;
            end loop;
            assert (wlast = '1') = (got = q_len(q_hd) - 1) report "slave: WLAST wrong" severity failure;
            got := got + 1;
            wr_strb_bytes <= sb;
            if got = q_len(q_hd) then
              got := 0;
              q_hd := (q_hd + 1) mod AW_Q;
              q_n := q_n - 1;
              assert b_n < 1024 report "slave: too many bursts without a response" severity failure;
              b_t((b_hd + b_n) mod 1024) := now_n + rngf.nxt(1 + MAX_LAT);
              b_n := b_n + 1;
            end if;
          elsif wready_m = '1' and wvalid_m = '0' and q_n > 0 then
            bub := bub + 1;
            w_bub <= bub;
          end if;
          -- write response (in order)
          if bv = '1' and bready = '1' then bv := '0'; end if;
          if bv = '0' and b_n > 0 and now_n >= b_t(b_hd) then
            bv := '1'; b_hd := (b_hd + 1) mod 1024; b_n := b_n - 1;
          end if;
          bvalid <= bv;
          bresp_m <= "00";
        else
          q_hd := 0; q_n := 0; got := 0; b_hd := 0; b_n := 0; bv := '0'; bvalid <= '0';
        end if;
        now_n := now_n + 1;
        -- ready signals for the next clock
        if q_n < AW_Q and rngf.nxt(100) >= GAP_PCT then awready_m <= '1'; else awready_m <= '0'; end if;
        if q_n > 0 and rngf.nxt(100) >= GAP_PCT then wready_m <= '1'; else wready_m <= '0'; end if;
      end if;
    end process;
  end generate g_fast;

  -- count the pulses and the write responses of a frame
  p_cnt : process (clk)
  begin
    if rising_edge(clk) then
      if b_clr = '1' then
        b_cnt <= 0;
      elsif bvalid = '1' and bready = '1' then
        b_cnt <= b_cnt + 1;
      end if;
      if o_done = '1' then done_cnt <= done_cnt + 1; end if;
      if o_drop = '1' then drop_cnt <= drop_cnt + 1; end if;
    end if;
  end process;

  -- AXI stability: a valid request holds its data until the ready signal
  p_axi_chk : process (clk)
    variable aw_wait, w_wait : boolean := false;
    variable aw_a  : std_logic_vector(31 downto 0);
    variable aw_l  : std_logic_vector(7 downto 0);
    variable w_d   : std_logic_vector(127 downto 0);
    variable w_s   : std_logic_vector(15 downto 0);
    variable w_l   : std_logic;
    variable out_b : integer := 0;       -- bursts without a response
  begin
    if rising_edge(clk) then
      if awvalid = '1' and awready = '1' then out_b := out_b + 1; end if;
      if bvalid = '1' and bready = '1' then out_b := out_b - 1; end if;
      assert out_b >= 0 report "AXI: response without a burst" severity failure;
      if o_done = '1' or (o_drop = '1' and o_busy = '0') then
        assert out_b = 0 report "AXI: frame ends with outstanding write responses" severity failure;
      end if;
      if aw_wait then
        assert awvalid = '1' and awaddr = aw_a and awlen = aw_l
          report "AXI: AW request changed before awready" severity failure;
      end if;
      if w_wait then
        assert wvalid = '1' and wdata = w_d and wstrb = w_s and wlast = w_l
          report "AXI: W data changed before wready" severity failure;
      end if;
      aw_wait := (awvalid = '1' and awready = '0');
      w_wait  := (wvalid = '1' and wready = '0');
      aw_a := awaddr; aw_l := awlen; w_d := wdata; w_s := wstrb; w_l := wlast;
      assert not is_x(awvalid) and not is_x(wvalid) report "AXI: valid is unknown" severity failure;
    end if;
  end process;

  p_main : process
    type pix_arr_t is array (0 to 640 * 512 - 1) of integer;
    type pix_ptr_t is access pix_arr_t;
    variable pix     : pix_ptr_t := new pix_arr_t;
    variable tw, th  : natural;
    variable n_ov    : natural;      -- rows that the unit takes with a stopped AXI side
    variable wb      : natural := 0;       -- expected back buffer
    variable exp_done, exp_drop : natural := 0;
    variable strb0   : natural;
    variable errors  : natural := 0;
    variable n_done, n_drop, n_lost : natural := 0;
    variable l       : line;
    variable bytes_exp : natural;
    variable d0, dr0 : natural;
    variable lost_w, lost_h : natural;
    variable tmo     : natural;
    variable fi      : natural := 0;
    variable v       : integer;
    variable b2b     : boolean;
    variable rw      : std_logic_vector(31 downto 0);
    variable n_taken : natural := 0;       -- pixels that the unit took
    variable n_stall : natural := 0;       -- clocks with a pixel and o_ready = '0'
    variable n_stall_rand : natural := 0;  -- the same, at the end of the random frames
    variable rel_wait : natural := 0;      -- not 0: start the AXI side after this number of stall clocks in a row
    variable rel_done : boolean := false;
    variable taken_at_rel : natural := 0;

    -- The driver has put a pixel on the inputs. Wait until the unit takes it (i_valid = '1' and
    -- o_ready = '1' at one clock edge). The value of o_ready after the edge is the value that
    -- the unit saw at the edge.
    procedure tick_take is
      variable low : natural := 0;
    begin
      loop
        wait until rising_edge(clk);
        exit when o_ready = '1';
        n_stall := n_stall + 1;
        low := low + 1;
        if rel_wait /= 0 and low = rel_wait and not rel_done then
          taken_at_rel := n_taken;
          rel_done := true;
          axi_stall <= '0';
        end if;
        assert not is_x(o_ready) report "FAIL: o_ready is unknown" severity failure;
        assert low < 200000 report "TIMEOUT: o_ready stays low" severity failure;
      end loop;
      n_taken := n_taken + 1;
    end procedure;

    -- send one frame from the array pix
    procedure send (w : natural; h : natural) is
      variable x, y : natural;
      variable r, g, b : natural;
    begin
      for yy in 0 to h - 1 loop
        for xx in 0 to w - 1 loop
          while rng.nxt(100) < IN_GAP_PCT loop
            i_valid <= '0'; i_sof <= '0'; i_eol <= '0'; i_eof <= '0';
            wait until rising_edge(clk);
          end loop;
          v := pix(yy * 640 + xx);
          i_valid <= '1';
          if xx = 0 and yy = 0 then i_sof <= '1'; else i_sof <= '0'; end if;
          if xx = w - 1 then i_eol <= '1'; else i_eol <= '0'; end if;
          if xx = w - 1 and yy = h - 1 then i_eof <= '1'; else i_eof <= '0'; end if;
          i_r <= std_logic_vector(to_unsigned(v / 65536, 8));
          i_g <= std_logic_vector(to_unsigned((v / 256) mod 256, 8));
          i_b <= std_logic_vector(to_unsigned(v mod 256, 8));
          if xx = 0 and yy = 0 then
            i_width  <= std_logic_vector(to_unsigned(w, 12));
            i_height <= std_logic_vector(to_unsigned(h, 12));
          end if;
          tick_take;
        end loop;
        if w < MIN_ROW and yy < h - 1 then
          i_valid <= '0'; i_sof <= '0'; i_eol <= '0'; i_eof <= '0';
          for k in w + 1 to MIN_ROW loop wait until rising_edge(clk); end loop;
        end if;
      end loop;
      i_valid <= '0'; i_sof <= '0'; i_eol <= '0'; i_eof <= '0';
    end procedure;

    procedure fill (w : natural; h : natural) is
    begin
      for yy in 0 to h - 1 loop
        for xx in 0 to w - 1 loop
          pix(yy * 640 + xx) := rng.nxt(16777216);
        end loop;
      end loop;
    end procedure;

    -- wait until done_cnt + drop_cnt reaches the target
    procedure wait_events (target : natural) is
    begin
      tmo := 0;
      while done_cnt + drop_cnt < target loop
        wait until rising_edge(clk);
        tmo := tmo + 1;
        assert tmo < 400000 report "TIMEOUT: frame does not end" severity failure;
      end loop;
      -- let the unit settle
      for i in 1 to 3 loop wait until rising_edge(clk); end loop;
    end procedure;

    -- the expected layout of a complete frame goes to the reference array
    procedure expect_frame (w : natural; h : natural; buf : natural) is
      variable wfull, hfull, offx, offy, nout, rows : natural;
      variable baseword : natural;
      variable px : integer;
      variable word : std_logic_vector(31 downto 0);
    begin
      wfull := w * H_REP; hfull := h * V_REP;
      if wfull >= FB_W then offx := 0; nout := FB_W; else offx := ((FB_W - wfull) / 8) * 4; nout := wfull; end if;
      if hfull >= FB_H then offy := 0; rows := FB_H; else offy := (FB_H - hfull) / 2; rows := hfull; end if;
      baseword := buf * (BASE1 / 4);
      for y in 0 to rows - 1 loop
        for x in 0 to nout - 1 loop
          px := pix((y / V_REP) * 640 + (x / H_REP));
          word := x"FF" & std_logic_vector(to_unsigned(px, 24));
          axi_mem.rset(baseword + (offy + y) * (STRIDE_BYTES / 4) + offx + x, word);
        end loop;
      end loop;
      bytes_exp := nout * rows * 4;
    end procedure;

    procedure resync (buf : natural) is
      variable baseword : natural;
    begin
      baseword := buf * (BASE1 / 4);
      for i in baseword to baseword + (BASE1 / 4) - 1 loop
        axi_mem.rset(i, axi_mem.get(i));
      end loop;
    end procedure;

    procedure compare (what : string) is
      variable nd : natural;
    begin
      nd := axi_mem.count_diff;
      if nd /= 0 then
        errors := errors + 1;
        write(l, what & ": " & integer'image(nd) & " words differ, first at word " & integer'image(axi_mem.first_diff));
        writeline(output, l);
        assert false report "frame buffer differs from the expected layout" severity failure;
      end if;
    end procedure;


    -- ---- directed tests ------------------------------------------------------
    -- A frame of LINES rows or less never overruns the line buffer, also with a slow AXI side.
    constant dh : natural := LINES;
    type len_arr_t is array (natural range <>) of natural;

    procedure chk (c : boolean; msg : string) is
    begin
      if not c then
        errors := errors + 1;
        report "FAIL: " & msg severity failure;
      end if;
    end procedure;

    procedure idle_clk (n : natural) is
    begin
      for i in 1 to n loop wait until rising_edge(clk); end loop;
    end procedure;

    procedure wait_idle is
    begin
      while o_busy = '1' loop wait until rising_edge(clk); end loop;
      idle_clk(5);
    end procedure;

    -- Send nrows rows. Row y has lens(y) pixels (data from pix). The fields wf and hf go to
    -- i_width and i_height. The row length can differ from wf (a frame with an error).
    procedure send_rows (wf : natural; hf : natural; nrows : natural; lens : len_arr_t) is
      variable v2 : integer;
    begin
      for yy in 0 to nrows - 1 loop
        for xx in 0 to lens(yy) - 1 loop
          v2 := pix(yy * 640 + xx);
          i_valid <= '1';
          if xx = 0 and yy = 0 then i_sof <= '1'; else i_sof <= '0'; end if;
          if xx = lens(yy) - 1 then i_eol <= '1'; else i_eol <= '0'; end if;
          if xx = lens(yy) - 1 and yy = nrows - 1 then i_eof <= '1'; else i_eof <= '0'; end if;
          i_r <= std_logic_vector(to_unsigned(v2 / 65536, 8));
          i_g <= std_logic_vector(to_unsigned((v2 / 256) mod 256, 8));
          i_b <= std_logic_vector(to_unsigned(v2 mod 256, 8));
          if xx = 0 and yy = 0 then
            i_width  <= std_logic_vector(to_unsigned(wf, 12));
            i_height <= std_logic_vector(to_unsigned(hf, 12));
          end if;
          tick_take;
        end loop;
        if lens(yy) < MIN_ROW and yy < nrows - 1 then
          i_valid <= '0'; i_sof <= '0'; i_eol <= '0'; i_eof <= '0';
          for k in lens(yy) + 1 to MIN_ROW loop wait until rising_edge(clk); end loop;
        end if;
      end loop;
      i_valid <= '0'; i_sof <= '0'; i_eol <= '0'; i_eof <= '0';
    end procedure;

    -- The expected layout of the first nin input rows (full frame: nin = h) goes to the reference
    -- array. The next ngarb rows are written with unknown pixels: the reference follows the memory.
    procedure expect_rows (w : natural; h : natural; buf : natural; nin : natural; ngarb : natural) is
      variable wfull, hfull, offx, offy, nout, rows, wr, wg : natural;
      variable baseword : natural;
      variable px : integer;
      variable word : std_logic_vector(31 downto 0);
    begin
      wfull := w * H_REP; hfull := h * V_REP;
      if wfull >= FB_W then offx := 0; nout := FB_W; else offx := ((FB_W - wfull) / 8) * 4; nout := wfull; end if;
      if hfull >= FB_H then offy := 0; rows := FB_H; else offy := (FB_H - hfull) / 2; rows := hfull; end if;
      wr := nin * V_REP; if wr > rows then wr := rows; end if;
      wg := (nin + ngarb) * V_REP; if wg > rows then wg := rows; end if;
      baseword := buf * (BASE1 / 4);
      for y in 0 to wr - 1 loop
        for x in 0 to nout - 1 loop
          px := pix((y / V_REP) * 640 + (x / H_REP));
          word := x"FF" & std_logic_vector(to_unsigned(px, 24));
          axi_mem.rset(baseword + (offy + y) * (STRIDE_BYTES / 4) + offx + x, word);
        end loop;
      end loop;
      for y in wr to wg - 1 loop
        for x in 0 to nout - 1 loop
          axi_mem.rset(baseword + (offy + y) * (STRIDE_BYTES / 4) + offx + x,
                       axi_mem.get(baseword + (offy + y) * (STRIDE_BYTES / 4) + offx + x));
        end loop;
      end loop;
      bytes_exp := nout * wg * 4;
    end procedure;

    -- A frame with an error: o_frame_drop, no complete frame, o_front and the counter of the complete
    -- frames stay, the first ngood rows are in the back buffer, the next ngarb rows are written too.
    procedure run_bad (name : string; wf : natural; hf : natural; nrows : natural; lens : len_arr_t;
                       ngood : natural; ngarb : natural) is
      variable d1, dr1, s1, fc1, dc1 : natural;
      variable f1 : std_logic;
    begin
      fill(640, nrows);
      wait_idle;
      d1 := done_cnt; dr1 := drop_cnt; s1 := wr_strb_bytes; f1 := o_front;
      fc1 := to_integer(unsigned(o_fcnt)); dc1 := to_integer(unsigned(o_dcnt));
      send_rows(wf, hf, nrows, lens);
      wait_events(d1 + dr1 + 1);
      chk(done_cnt = d1, name & ": the unit reports a complete frame");
      chk(drop_cnt = dr1 + 1, name & ": no o_frame_drop pulse");
      chk(o_front = f1, name & ": o_front changed");
      chk(to_integer(unsigned(o_fcnt)) = fc1, name & ": o_frame_cnt changed");
      chk(to_integer(unsigned(o_dcnt)) = dc1 + 1, name & ": o_drop_cnt did not count");
      expect_rows(wf, hf, wb, ngood, ngarb);
      compare(name);
      chk(wr_strb_bytes - s1 = bytes_exp,
          name & ": " & integer'image(wr_strb_bytes - s1) & " strobe bytes, expected " & integer'image(bytes_exp));
    end procedure;

    -- A frame with a write response that is not OKAY (response number idx of the frame). The unit
    -- has written all data. It drops the frame and keeps the buffer roles.
    procedure run_berr (w : natural; h : natural; idx : natural; val : std_logic_vector(1 downto 0)) is
      variable d1, dr1, s1, fc1, dc1 : natural;
      variable f1 : std_logic;
      variable lens : len_arr_t(0 to h - 1);
      constant nm : string := "BRESP " & to_string(val) & " at " & integer'image(idx);
    begin
      for k in 0 to h - 1 loop lens(k) := w; end loop;
      fill(w, h);
      wait_idle;
      d1 := done_cnt; dr1 := drop_cnt; s1 := wr_strb_bytes; f1 := o_front;
      fc1 := to_integer(unsigned(o_fcnt)); dc1 := to_integer(unsigned(o_dcnt));
      b_inj_val <= val; b_inj_idx <= idx; b_inj_en <= '1';
      b_clr <= '1'; wait until rising_edge(clk); b_clr <= '0';
      send_rows(w, h, h, lens);
      wait_events(d1 + dr1 + 1);
      b_inj_en <= '0';
      chk(done_cnt = d1, nm & ": the unit reports a complete frame");
      chk(drop_cnt = dr1 + 1, nm & ": no o_frame_drop pulse");
      chk(o_front = f1, nm & ": o_front changed");
      chk(to_integer(unsigned(o_fcnt)) = fc1, nm & ": o_frame_cnt changed");
      chk(to_integer(unsigned(o_dcnt)) = dc1 + 1, nm & ": o_drop_cnt did not count");
      expect_rows(w, h, wb, h, 0);
      compare(nm);
      chk(wr_strb_bytes - s1 = bytes_exp, nm & ": strobe bytes " & integer'image(wr_strb_bytes - s1) &
          " expected " & integer'image(bytes_exp));
    end procedure;

    -- A complete frame of the size w x h goes to the back buffer.
    procedure run_good (w : natural; h : natural; msg : string) is
      variable d1, dr1, s1 : natural;
      variable lens : len_arr_t(0 to h - 1);
    begin
      for k in 0 to h - 1 loop lens(k) := w; end loop;
      fill(w, h);
      wait_idle;
      d1 := done_cnt; dr1 := drop_cnt; s1 := wr_strb_bytes;
      send_rows(w, h, h, lens);
      wait_events(d1 + dr1 + 1);
      chk(done_cnt = d1 + 1 and drop_cnt = dr1, msg & ": the frame is not complete");
      chk(o_front = to_unsigned(wb, 1)(0), msg & ": o_front is wrong");
      expect_rows(w, h, wb, h, 0);
      compare(msg);
      chk(wr_strb_bytes - s1 = bytes_exp, msg & ": strobe bytes");
      wb := 1 - wb;
    end procedure;

    -- Rate test: a frame of w x h pixels with an ideal slave (AW_Q > 0, no gaps, no latency) and an input without gaps.
    -- The slave needs one clock for each beat. Case 1: the beats of the frame are not fewer than its pixels. The AXI
    -- side is the limit. The unit must keep the slave busy: at most max_bub clocks with a ready slave, an open burst
    -- and no data in the unit. The first burst and the last burst of the frame need one clock each.
    -- Case 2: the input is the limit. The unit may wait for the next row.
    -- In both cases the input may stall at most max_stall clocks more than the beats need.
    -- The test checks the content of the frame too.
    procedure run_rate (w : natural; h : natural; max_bub : natural; max_stall : natural; msg : string) is
      variable d1, dr1, s1, st1, bub1 : natural;
      variable nout, rows, beats, need : natural;
    begin
      nout := w * H_REP; if nout > FB_W then nout := FB_W; end if;
      rows := h * V_REP; if rows > FB_H then rows := FB_H; end if;
      beats := ((nout + 3) / 4) * rows;
      need := 0;
      if beats > w * h then need := beats - w * h; end if;
      fill(w, h);
      wait_idle;
      d1 := done_cnt; dr1 := drop_cnt; s1 := wr_strb_bytes; st1 := n_stall; bub1 := w_bub;
      send(w, h);
      wait_events(d1 + dr1 + 1);
      chk(done_cnt = d1 + 1 and drop_cnt = dr1, msg & ": the frame is not complete");
      chk(o_front = to_unsigned(wb, 1)(0), msg & ": o_front is wrong");
      expect_frame(w, h, wb);
      compare(msg);
      chk(wr_strb_bytes - s1 = bytes_exp, msg & ": strobe bytes");
      write(l, string'("gs_fbout_tb: rate ") & msg & ": " & integer'image(beats) & " beats, " & integer'image(w * h) &
            " pixels, " & integer'image(w_bub - bub1) & " clocks without data, " & integer'image(n_stall - st1) &
            " stall clocks (beats need " & integer'image(need) & ")");
      writeline(output, l);
      if beats >= w * h then
        chk(w_bub - bub1 <= max_bub, msg & ": " & integer'image(w_bub - bub1) & " clocks without data, limit " & integer'image(max_bub));
      end if;
      chk(n_stall - st1 <= need + max_stall, msg & ": " & integer'image(n_stall - st1) & " stall clocks, limit " &
          integer'image(need + max_stall));
      wb := 1 - wb;
    end procedure;

    -- Frame B starts at the first clock edge after the end of frame A (the clock after o_frame_done). The data
    -- channel clears w_line at this edge. With LINES = 1 and rows of one pixel, a stale w_line gives a wrong
    -- o_ready. Both frames must be complete and exact. After the two frames wb has the old value.
    procedure run_b2b_start (wa : natural; ha : natural; wc : natural; hc : natural; msg : string) is
      variable d1, dr1, s1, ba : natural;
      variable la : len_arr_t(0 to ha - 1);
      variable lc : len_arr_t(0 to hc - 1);
    begin
      for k in 0 to ha - 1 loop la(k) := wa; end loop;
      for k in 0 to hc - 1 loop lc(k) := wc; end loop;
      wait_idle;
      d1 := done_cnt; dr1 := drop_cnt; s1 := wr_strb_bytes;
      fill(wa, ha);
      expect_frame(wa, ha, wb);
      ba := bytes_exp;
      send_rows(wa, ha, ha, la);
      wait until o_done = '1';
      fill(wc, hc);
      expect_frame(wc, hc, 1 - wb);
      send_rows(wc, hc, hc, lc);
      wait_events(d1 + dr1 + 2);
      chk(done_cnt = d1 + 2 and drop_cnt = dr1, msg & ": the frames are not complete");
      chk(o_front = to_unsigned(1 - wb, 1)(0), msg & ": o_front is wrong");
      compare(msg);
      chk(wr_strb_bytes - s1 = ba + bytes_exp, msg & ": strobe bytes " & integer'image(wr_strb_bytes - s1) &
          " expected " & integer'image(ba + bytes_exp));
    end procedure;

    procedure pick_size (k : natural) is
    begin
      case k is
        when 0 => tw := 1; th := 1;
        when 1 => tw := 1; th := 7;
        when 2 => tw := 9; th := 1;
        when 3 => tw := 4; th := 4;
        when 4 => tw := 3; th := 5;
        when 5 => tw := TEST_W; th := TEST_H;
        when 6 => tw := TEST_W; th := 1;
        when 7 => tw := 1; th := TEST_H;
        when others =>
          tw := 1 + rng.nxt(TEST_W);
          th := 1 + rng.nxt(TEST_H);
          if rng.nxt(4) = 0 then tw := 1 + rng.nxt(40); end if;
          if rng.nxt(4) = 0 then th := 1 + rng.nxt(12); end if;
      end case;
      if tw > TEST_W then tw := TEST_W; end if;
      if th > TEST_H then th := TEST_H; end if;
    end procedure;
  begin
    rng.init(SEED + 11, SEED + 313);
    rngf.init(SEED + 7, SEED + 91);
    axi_mem.fill_pattern(SEED);
    rst <= '1';
    for i in 1 to 5 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    for i in 1 to 5 loop wait until rising_edge(clk); end loop;

    for f in 0 to NFRAMES - 1 loop
      pick_size(f);
      fill(tw, th);
      while o_busy = '1' loop wait until rising_edge(clk); end loop;
      for i in 1 to rng.nxt(30) loop wait until rising_edge(clk); end loop;
      d0 := done_cnt; dr0 := drop_cnt;
      strb0 := wr_strb_bytes;
      b2b := (rng.nxt(100) < B2B_PCT);
      send(tw, th);
      if b2b then
        -- second frame without wait: the unit is busy and must ignore it. A frame of one pixel starts at the
        -- last clock edge, thus o_busy shows '1' one delta later.
        wait for 1 ns;
        assert o_busy = '1' report "TB: unit is not busy after the eof" severity failure;
        lost_w := 1 + rng.nxt(8); lost_h := 1 + rng.nxt(8);
        -- random data: the testbench does not use it again
        for yy in 0 to lost_h - 1 loop
          for xx in 0 to lost_w - 1 loop
            i_valid <= '1';
            if xx = 0 and yy = 0 then i_sof <= '1'; else i_sof <= '0'; end if;
            if xx = lost_w - 1 then i_eol <= '1'; else i_eol <= '0'; end if;
            if xx = lost_w - 1 and yy = lost_h - 1 then i_eof <= '1'; else i_eof <= '0'; end if;
            rw := rng.word;
            i_r <= rw(7 downto 0); i_g <= rw(15 downto 8); i_b <= rw(23 downto 16);
            i_width <= std_logic_vector(to_unsigned(lost_w, 12));
            i_height <= std_logic_vector(to_unsigned(lost_h, 12));
            tick_take;
          end loop;
        end loop;
        i_valid <= '0'; i_sof <= '0'; i_eol <= '0'; i_eof <= '0';
        wait_events(d0 + dr0 + 2);
        n_lost := n_lost + 1;
        assert drop_cnt >= dr0 + 1 report "lost frame was not reported as dropped" severity failure;
        if done_cnt = d0 then
          assert drop_cnt = dr0 + 2 report "TB: drop count wrong after lost frame" severity failure;
        else
          assert drop_cnt = dr0 + 1 and done_cnt = d0 + 1 report "TB: counts wrong after lost frame" severity failure;
        end if;
      else
        wait_events(d0 + dr0 + 1);
      end if;
      if done_cnt = d0 + 1 then
        -- complete frame
        n_done := n_done + 1;
        assert o_front = to_unsigned(wb, 1)(0) report "o_front is wrong" severity failure;
        expect_frame(tw, th, wb);
        compare("frame " & integer'image(f) & " (" & integer'image(tw) & "x" & integer'image(th) & ")");
        assert wr_strb_bytes - strb0 = bytes_exp
          report "strobe bytes " & integer'image(wr_strb_bytes - strb0) & " expected " & integer'image(bytes_exp)
          severity failure;
        wb := 1 - wb;
      else
        -- frame with an error (the line buffer was full)
        assert ALLOW_DROP /= 0 report "frame " & integer'image(f) & " has an error but ALLOW_DROP = 0" severity failure;
        assert not STALL_EN report "frame " & integer'image(f) & " has an error with STALL_EN = true" severity failure;
        n_drop := n_drop + 1;
        resync(wb);       -- the back buffer has any data
        compare("after drop in frame " & integer'image(f));   -- the front buffer is unchanged
      end if;
      assert unsigned(o_fcnt) = n_done report "o_frame_cnt is wrong" severity failure;
      assert unsigned(o_dcnt) = drop_cnt report "o_drop_cnt is wrong" severity failure;
    end loop;

    if ALLOW_DROP = 2 then
      assert n_drop > 0 report "ALLOW_DROP = 2 but no frame had an error" severity failure;
    end if;
    n_stall_rand := n_stall;
    if STALL_EN then
      assert n_drop = 0 report "the stall is on but " & integer'image(n_drop) & " frames had an error" severity failure;
      assert n_stall_rand >= STALL_MIN
        report "only " & integer'image(n_stall_rand) & " stall clocks, STALL_MIN is " & integer'image(STALL_MIN) severity failure;
    else
      assert n_stall = 0 report "STALL_EN is false but o_ready was low" severity failure;
    end if;
    assert drop_cnt = n_drop + n_lost report "drop count is wrong: " & integer'image(drop_cnt) severity failure;

    ---------------------------------------------------------------------------
    -- directed tests
    ---------------------------------------------------------------------------
    wait_idle;
    -- frames with a wrong size or a wrong row length
    run_bad("width 0", 0, 4, 1, (0 => 4), 0, 0);
    run_bad("height 0", 4, 0, 2, (4, 4), 0, 0);
    run_bad("width above MAX_W", MAX_W + 4, 4, 2, (8, 8), 0, 0);
    run_bad("width 4095", 4095, 3, 2, (8, 8), 0, 0);
    -- a short row is counted and written (with unknown pixels), the rest of the frame is ignored
    run_bad("short row 2 of 5", 8, 5, 5, (8, 8, 6, 8, 8), 2, 1);
    run_bad("short first row", 8, 3, 3, (5, 8, 8), 0, 1);
    run_bad("short last row", 8, 3, 3, (8, 8, 7), 2, 1);
    -- a long row is not counted, the rest of the frame is ignored
    run_bad("long row 2 of 5", 8, 5, 5, (8, 8, 12, 8, 8), 2, 0);
    run_bad("long first row", 8, 3, 3, (9, 8, 8), 0, 0);
    run_bad("long last row", 8, 3, 3, (8, 8, 20), 2, 0);
    run_good(8, dh, "frame after the errors");
    -- a write response that is not OKAY: SLVERR, EXOKAY and DECERR, in an early and a later burst
    for vi in 0 to 2 loop
      for ii in 0 to 3 loop
        case vi is
          when 0 => rw(1 downto 0) := "10";
          when 1 => rw(1 downto 0) := "01";
          when others => rw(1 downto 0) := "11";
        end case;
        -- response number in the frame (one burst for each row, thus dh responses; dh = 1 gives 0 only)
        case ii is
          when 0 => fi := 0;
          when 1 => if dh >= 2 then fi := 1; else fi := 0; end if;
          when 2 => if dh >= 2 then fi := dh - 2; else fi := 0; end if;
          when others => fi := dh - 1;
        end case;
        run_berr(40, dh, fi, rw(1 downto 0));
      end loop;
    end loop;
    run_good(40, dh, "frame after the response errors");
    -- a frame that starts at the first clock after the end of the last frame
    -- (without the stall a frame of more than LINES rows can drop, thus only with STALL_EN or LINES >= 4)
    if STALL_EN or LINES >= 4 then
      run_b2b_start(1, 3, 1, 3, "back to back 1x3 and 1x3");
      run_b2b_start(16, 2, 5, 4, "back to back 16x2 and 5x4");
    end if;
    -- Line buffer overrun with a stopped AXI side, for the widths 16, 1 and 4.
    --  STALL_EN = false: the unit writes the first n_ov rows and drops the frame.
    --  STALL_EN = true: the unit takes the pixels of exactly n_ov rows. Then o_ready goes to '0'. The driver
    --  holds the next pixel. The driver starts the AXI side after 40 clocks. The frame is complete and exact.
    --  n_ov = LINES + 1 for a row of one beat and V_REP = 1, else LINES. The data channel does not wait for
    --  the AW handshake (AXI4). Thus it puts the only beat of the first row into its output register while
    --  the AXI side is stopped, and that row of the line buffer becomes free.
    for wi in 0 to 2 loop
      case wi is
        when 0 => tw := 16;
        when 1 => tw := 1;
        when others => tw := 4;
      end case;
      if V_REP = 1 and ((minimum(tw * H_REP, FB_W) + 3) / 4) = 1 then n_ov := LINES + 1; else n_ov := LINES; end if;
      axi_stall <= '1';
      idle_clk(3);
      th := LINES + 3;
      fill(tw, th);
      d0 := done_cnt; dr0 := drop_cnt; strb0 := wr_strb_bytes;
      if STALL_EN then
        rel_wait := 40; rel_done := false; n_taken := 0; taken_at_rel := 0;
        send(tw, th);
        rel_wait := 0;
        axi_stall <= '0';
        chk(rel_done, "stall w " & integer'image(tw) & ": o_ready did not go low with a full line buffer");
        chk(taken_at_rel = n_ov * tw, "stall w " & integer'image(tw) & ": " & integer'image(taken_at_rel) &
            " pixels taken before the stall, expected " & integer'image(n_ov * tw));
        wait_events(d0 + dr0 + 1);
        chk(done_cnt = d0 + 1 and drop_cnt = dr0, "stall w " & integer'image(tw) & ": the frame is not complete");
        chk(o_front = to_unsigned(wb, 1)(0), "stall w " & integer'image(tw) & ": o_front is wrong");
        expect_frame(tw, th, wb);
        compare("stall w " & integer'image(tw));
        chk(wr_strb_bytes - strb0 = bytes_exp, "stall w " & integer'image(tw) & ": strobe bytes " &
            integer'image(wr_strb_bytes - strb0) & " expected " & integer'image(bytes_exp));
        wb := 1 - wb;
      else
        send(tw, th);
        idle_clk(30);
        axi_stall <= '0';
        wait_events(d0 + dr0 + 1);
        chk(done_cnt = d0 and drop_cnt = dr0 + 1, "overrun w " & integer'image(tw) & ": the frame is not dropped");
        expect_rows(tw, th, wb, n_ov, 0);
        compare("overrun w " & integer'image(tw));
        chk(wr_strb_bytes - strb0 = bytes_exp, "overrun w " & integer'image(tw) & ": strobe bytes " &
            integer'image(wr_strb_bytes - strb0) & " expected " & integer'image(bytes_exp));
      end if;
      run_good(16, dh, "frame after the overrun");
    end loop;
    -- rate test with an ideal slave: the data channel has no idle clock between two bursts and between two rows
    if RATE_CHECK then
      chk(AW_Q > 0 and GAP_PCT = 0 and MAX_LAT = 0 and MIN_ROW = 0 and IN_GAP_PCT = 0, "TB: RATE_CHECK needs an ideal slave and no input gaps");
      run_rate(TEST_W, 96, 4, 4, "large frame");
      run_rate(1, 64, 4, 4, "narrow rows 1 pixel");
      run_rate(4, 64, 4, 4, "narrow rows 4 pixels");
      run_rate(20, 64, 4, 4, "rows of 20 pixels");
    end if;
    -- reset between frames: the roles, o_front and the counters. wb must be 1 before the reset.
    if wb = 0 then run_good(12, dh, "frame before the reset"); end if;
    chk(wb = 1, "TB: back buffer is not 1 before the reset");
    chk(to_integer(unsigned(o_fcnt)) > 0 and to_integer(unsigned(o_dcnt)) > 0, "TB: counters are 0 before the reset");
    rst <= '1';
    idle_clk(2);
    rst <= '0';
    idle_clk(1);
    chk(o_front = '1', "reset: o_front is not 1");
    chk(to_integer(unsigned(o_fcnt)) = 0, "reset: o_frame_cnt is not 0");
    chk(to_integer(unsigned(o_dcnt)) = 0, "reset: o_drop_cnt is not 0");
    chk(o_busy = '0', "reset: o_busy");
    idle_clk(4);
    wb := 0;
    run_good(20, dh, "first frame after the reset");
    chk(to_integer(unsigned(o_fcnt)) = 1, "reset: o_frame_cnt after one frame");
    run_good(20, dh, "second frame after the reset");
    chk(to_integer(unsigned(o_fcnt)) = 2, "reset: o_frame_cnt after two frames");

    write(l, string'("gs_fbout_tb: ") & integer'image(NFRAMES) & " frames, " & integer'image(n_done) & " complete, "
          & integer'image(n_drop) & " with error, " & integer'image(n_lost) & " started while busy, "
          & integer'image(n_stall_rand) & " stall clocks, " & integer'image(errors) & " errors");
    writeline(output, l);
    quit <= true;
    wait;
  end process;
end architecture sim;
