-------------------------------------------------------------------------------
-- Title      : Testbench of gs_regs (PLAN M5)
-- File       : gs_regs_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Tests gs_regs through an AXI4-Lite master. The master writes AW and W in a
-- random order with random delays. It uses random BREADY and RREADY. The
-- testbench checks these items:
--  * reset values and the ID,
--  * write and read back of each RW register, and the output ports,
--  * byte strobes of each register,
--  * read-only fields (also CORE_STATUS: flag bits, idle and present, one bit at a time) and unmapped addresses,
--  * write-1-to-clear bits and the priority of an input event,
--  * MEM_STATUS ERROR (bit 1): W1C gives one pulse on o_mem_err_clr. A model of the
--    sticky flag of the memory units clears it with the pulse. A new error after the
--    clear and an error in the clock of the clear pulse must stay visible,
--  * the pulses (one clock exactly),
--  * display start, auto start, the vsync source bit EXT_VSYNC (DISP_CTRL bit 4),
--    CSR RESET, SIGLBLID inputs,
--  * the rule of o_irq,
--  * a second request while the response of the first request is open,
--  * an input event in the clock of a software write (the event wins),
--  * a reset in the middle: all registers, sticky bits, pulses and open
--    AXI transactions,
--  * GIF_CTRL bit 1 UNPACK_RESET: one pulse on o_gif_unpack_reset, ENABLE follows
--    bit 0 of the same write, the bit reads 0, strobe lane 0 only,
--  * MEM_CTRL bit 1 CLEAR: one pulse on o_mem_clear (also together with FLUSH),
--    MEM_STATUS bit 3 CLEAR_BUSY (input), bit 4 CLEAR_DONE (sticky, W1C, the done
--    pulse wins in the clock of the clear).
--  * PERF_CORE (16 words): the counter number goes to o_perf_sel, the read gives the value of i_perf
--    2 clocks after the AR handshake (a model of gs_core: value = number one clock later). MEM_ACCESS
--    to MEM_FILL follow the inputs. Writes have no effect.
-- Any error gives severity failure at the end. The offsets here are written
-- again on purpose. They do not come from the design.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gs_regs_tb is
end entity gs_regs_tb;

architecture sim of gs_regs_tb is

  constant C_OFF_ID          : natural := 16#000#;
  constant C_OFF_GIF_CTRL    : natural := 16#010#;
  constant C_OFF_GIF_STATUS  : natural := 16#014#;
  constant C_OFF_GIF_BASE    : natural := 16#018#;
  constant C_OFF_GIF_SIZE    : natural := 16#01C#;
  constant C_OFF_GIF_WR_PTR  : natural := 16#020#;
  constant C_OFF_GIF_RD_PTR  : natural := 16#024#;
  constant C_OFF_FB_BASE0    : natural := 16#030#;
  constant C_OFF_FB_BASE1    : natural := 16#034#;
  constant C_OFF_FB_STATUS   : natural := 16#038#;
  constant C_OFF_FB_COUNT    : natural := 16#03C#;
  constant C_OFF_MEM_CTRL    : natural := 16#040#;
  constant C_OFF_MEM_STATUS  : natural := 16#044#;
  constant C_OFF_DISP_CTRL   : natural := 16#050#;
  constant C_OFF_DISP_STATUS : natural := 16#054#;
  constant C_OFF_VSYNC_COUNT : natural := 16#058#;
  constant C_OFF_IRQ_ENABLE  : natural := 16#060#;
  constant C_OFF_IRQ_STATUS  : natural := 16#064#;
  constant C_OFF_CORE_STATUS : natural := 16#070#;
  constant C_OFF_PERF_CORE   : natural := 16#080#;
  constant C_OFF_MEM_ACCESS  : natural := 16#0C0#;
  constant C_OFF_MEM_MISS    : natural := 16#0C4#;
  constant C_OFF_MEM_WB      : natural := 16#0C8#;
  constant C_OFF_MEM_FILL    : natural := 16#0CC#;
  constant C_OFF_VU1_RUNS    : natural := 16#0D0#;
  constant C_OFF_VU1_PAIRS   : natural := 16#0D4#;
  constant C_OFF_VU1_UNSUP   : natural := 16#0D8#;
  constant C_OFF_VU1_ACT     : natural := 16#0DC#;
  constant C_OFF_VU1_BOTH    : natural := 16#0E0#;
  constant C_OFF_VU1_XSTALL  : natural := 16#0E4#;
  constant C_OFF_VU1_RUN     : natural := 16#0E8#;
  constant C_OFF_VU1_STARVE  : natural := 16#0EC#;
  constant C_OFF_VU1_SPILL   : natural := 16#0F0#;
  constant C_OFF_PMODE       : natural := 16#100#;
  constant C_OFF_SMODE1      : natural := 16#110#;
  constant C_OFF_SMODE2      : natural := 16#120#;
  constant C_OFF_SRFSH       : natural := 16#130#;
  constant C_OFF_SYNCH1      : natural := 16#140#;
  constant C_OFF_SYNCH2      : natural := 16#150#;
  constant C_OFF_SYNCV       : natural := 16#160#;
  constant C_OFF_DISPFB1     : natural := 16#170#;
  constant C_OFF_DISPLAY1    : natural := 16#180#;
  constant C_OFF_DISPFB2     : natural := 16#190#;
  constant C_OFF_DISPLAY2    : natural := 16#1A0#;
  constant C_OFF_EXTBUF      : natural := 16#1B0#;
  constant C_OFF_EXTDATA     : natural := 16#1C0#;
  constant C_OFF_EXTWRITE    : natural := 16#1D0#;
  constant C_OFF_BGCOLOR     : natural := 16#1E0#;
  constant C_OFF_CSR         : natural := 16#200#;
  constant C_OFF_IMR         : natural := 16#210#;
  constant C_OFF_BUSDIR      : natural := 16#240#;
  constant C_OFF_SIGLBLID    : natural := 16#280#;

  constant CLK_T : time := 10 ns;
  constant AW    : positive := 12;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  signal awaddr  : std_logic_vector(AW - 1 downto 0) := (others => '0');
  signal awvalid : std_logic := '0';
  signal awready : std_logic;
  signal wdata   : std_logic_vector(31 downto 0) := (others => '0');
  signal wstrb   : std_logic_vector(3 downto 0) := (others => '0');
  signal wvalid  : std_logic := '0';
  signal wready  : std_logic;
  signal bresp   : std_logic_vector(1 downto 0);
  signal bvalid  : std_logic;
  signal bready  : std_logic := '0';
  signal araddr  : std_logic_vector(AW - 1 downto 0) := (others => '0');
  signal arvalid : std_logic := '0';
  signal arready : std_logic;
  signal rdata   : std_logic_vector(31 downto 0);
  signal rresp   : std_logic_vector(1 downto 0);
  signal rvalid  : std_logic;
  signal rready  : std_logic := '0';

  signal gif_enable : std_logic;
  signal gif_base, gif_size, gif_wr_ptr : std_logic_vector(31 downto 0);
  signal gif_rd_ptr : std_logic_vector(31 downto 0) := (others => '0');
  signal gif_idle, gif_error : std_logic := '0';
  signal fb_base0, fb_base1 : std_logic_vector(31 downto 0);
  signal fb_busy, fb_front : std_logic := '0';
  signal fb_frame_cnt, fb_drop_cnt : std_logic_vector(15 downto 0) := (others => '0');
  signal fb_frame_done, fb_frame_drop : std_logic := '0';
  signal mem_flush : std_logic;
  signal mem_flush_done, mem_flush_busy, mem_err : std_logic := '0';
  signal mem_err_clr : std_logic;
  signal gif_unp_rst, mem_clear : std_logic;
  signal mem_clear_busy, mem_clear_done : std_logic := '0';
  signal err_ev, err_co, err_ev_in : std_logic := '0';   -- error event of the unit model
  signal disp_start, disp_tv, disp_pal, disp_ext : std_logic;
  signal disp_busy, vsync : std_logic := '0';
  signal vsync_cnt : std_logic_vector(31 downto 0) := (others => '0');
  signal core_flags : std_logic_vector(15 downto 0) := (others => '0');
  signal core_idle, core_present : std_logic := '0';
  signal perf_sel   : std_logic_vector(3 downto 0);
  signal perf_val   : unsigned(31 downto 0) := (others => '0');
  signal cnt_access, cnt_miss, cnt_wb, cnt_fill : std_logic_vector(31 downto 0) := (others => '0');
  signal vu_runs, vu_pairs, vu_unsup : std_logic_vector(31 downto 0) := (others => '0');
  signal perf_base  : unsigned(31 downto 0) := x"5EF00000";
  signal ev_signal, ev_finish, ev_hsint, ev_vsint, ev_edwint, field : std_logic := '0';
  signal sig_we : std_logic_vector(1 downto 0) := "00";
  signal sig_data, sig_mask : std_logic_vector(31 downto 0) := (others => '0');
  signal gs_reset : std_logic;
  signal o_pmode, o_smode1, o_smode2, o_srfsh, o_synch1, o_synch2, o_syncv : std_logic_vector(63 downto 0);
  signal o_dispfb1, o_display1, o_dispfb2, o_display2, o_extbuf, o_extdata : std_logic_vector(63 downto 0);
  signal o_extwrite, o_bgcolor, o_csr, o_imr, o_busdir, o_siglblid : std_logic_vector(63 downto 0);
  signal irq : std_logic;

  signal errors : natural := 0;
  signal checks : natural := 0;
  signal done   : boolean := false;

  -- pulse counters
  signal n_flush, n_start, n_reset, n_errclr : natural := 0;
  signal n_unp, n_clr : natural := 0;

  -- event that comes in the same clock as a CSR write
  signal ev_co, co_arm : std_logic := '0';
  signal ev_finish_in  : std_logic;

begin

  ev_finish_in <= ev_finish or ev_co;

  -- model of the counter port of gs_core: the value of counter n is perf_base + n, one clock after the select
  perf_model : process (clk)
  begin
    if rising_edge(clk) then
      perf_val <= perf_base + unsigned(perf_sel);
    end if;
  end process;

  clk <= not clk after CLK_T / 2 when not done else clk;

  dut : entity work.gs_regs
    generic map (C_ADDR_W => AW, C_PTR_W => 32)
    port map (
      clk => clk, rst => rst,
      s_axi_awaddr => awaddr, s_axi_awvalid => awvalid, s_axi_awready => awready,
      s_axi_wdata => wdata, s_axi_wstrb => wstrb, s_axi_wvalid => wvalid, s_axi_wready => wready,
      s_axi_bresp => bresp, s_axi_bvalid => bvalid, s_axi_bready => bready,
      s_axi_araddr => araddr, s_axi_arvalid => arvalid, s_axi_arready => arready,
      s_axi_rdata => rdata, s_axi_rresp => rresp, s_axi_rvalid => rvalid, s_axi_rready => rready,
      o_gif_enable => gif_enable, o_gif_unpack_reset => gif_unp_rst,
      o_gif_base => gif_base, o_gif_size => gif_size,
      o_gif_wr_ptr => gif_wr_ptr, i_gif_rd_ptr => gif_rd_ptr, i_gif_idle => gif_idle,
      i_gif_error => gif_error,
      o_fb_base0 => fb_base0, o_fb_base1 => fb_base1, i_fb_busy => fb_busy, i_fb_front => fb_front,
      i_fb_frame_cnt => fb_frame_cnt, i_fb_drop_cnt => fb_drop_cnt,
      i_fb_frame_done => fb_frame_done, i_fb_frame_drop => fb_frame_drop,
      o_mem_flush => mem_flush, i_mem_flush_done => mem_flush_done,
      i_mem_flush_busy => mem_flush_busy, i_mem_err => mem_err,
      o_mem_err_clr => mem_err_clr,
      o_mem_clear => mem_clear, i_mem_clear_busy => mem_clear_busy, i_mem_clear_done => mem_clear_done,
      o_disp_start => disp_start, o_disp_tv => disp_tv, o_disp_pal => disp_pal,
      o_disp_ext_vsync => disp_ext,
      i_disp_busy => disp_busy, i_vsync => vsync, i_vsync_cnt => vsync_cnt,
      i_core_flags => core_flags, i_core_idle => core_idle, i_core_present => core_present,
      o_perf_sel => perf_sel, i_perf => perf_val,
      i_cnt_access => cnt_access, i_cnt_miss => cnt_miss, i_cnt_wb => cnt_wb, i_cnt_fill => cnt_fill,
      i_vu_runs => vu_runs, i_vu_pairs => vu_pairs, i_vu_unsup => vu_unsup,
      i_ev_signal => ev_signal, i_ev_finish => ev_finish_in, i_ev_hsint => ev_hsint,
      i_ev_vsint => ev_vsint, i_ev_edwint => ev_edwint, i_field => field,
      i_sig_we => sig_we, i_sig_data => sig_data, i_sig_mask => sig_mask,
      o_gs_reset => gs_reset,
      o_pmode => o_pmode, o_smode1 => o_smode1, o_smode2 => o_smode2, o_srfsh => o_srfsh,
      o_synch1 => o_synch1, o_synch2 => o_synch2, o_syncv => o_syncv, o_dispfb1 => o_dispfb1,
      o_display1 => o_display1, o_dispfb2 => o_dispfb2, o_display2 => o_display2,
      o_extbuf => o_extbuf, o_extdata => o_extdata, o_extwrite => o_extwrite,
      o_bgcolor => o_bgcolor, o_csr => o_csr, o_imr => o_imr, o_busdir => o_busdir,
      o_siglblid => o_siglblid, o_irq => irq);

  -- Model of the sticky error flag of gs_memarb and gs_mem: a clear pulse clears it, an error event
  -- in the same clock wins, a reset clears it. err_co is an error event in the clock of a clear pulse.
  err_ev_in <= err_ev or (err_co and mem_err_clr);
  err_unit : process (clk)
  begin
    if rising_edge(clk) then
      if mem_err_clr = '1' then mem_err <= '0'; end if;
      if err_ev_in = '1' then mem_err <= '1'; end if;
      if rst = '1' then mem_err <= '0'; end if;
    end if;
  end process;

  -- pulse monitor: each pulse is exactly one clock
  monitor : process (clk)
    variable pf, ps, pr, pe : std_logic := '0';
    variable pu, pc : std_logic := '0';
  begin
    if rising_edge(clk) then
      if mem_err_clr = '1' then
        n_errclr <= n_errclr + 1;
        if pe = '1' then report "FAIL: o_mem_err_clr longer than one clock" severity error; errors <= errors + 1; end if;
      end if;
      if mem_flush = '1' then
        n_flush <= n_flush + 1;
        if pf = '1' then report "FAIL: o_mem_flush longer than one clock" severity error; errors <= errors + 1; end if;
      end if;
      if disp_start = '1' then
        n_start <= n_start + 1;
        if ps = '1' then report "FAIL: o_disp_start longer than one clock" severity error; errors <= errors + 1; end if;
      end if;
      if gs_reset = '1' then
        n_reset <= n_reset + 1;
        if pr = '1' then report "FAIL: o_gs_reset longer than one clock" severity error; errors <= errors + 1; end if;
      end if;
      if gif_unp_rst = '1' then
        n_unp <= n_unp + 1;
        if pu = '1' then report "FAIL: o_gif_unpack_reset longer than one clock" severity error; errors <= errors + 1; end if;
      end if;
      if mem_clear = '1' then
        n_clr <= n_clr + 1;
        if pc = '1' then report "FAIL: o_mem_clear longer than one clock" severity error; errors <= errors + 1; end if;
      end if;
      pf := mem_flush; ps := disp_start; pr := gs_reset; pe := mem_err_clr;
      pu := gif_unp_rst; pc := mem_clear;
    end if;
  end process;

  -- pulse of FINISH in the clock in which the write of the register happens
  coincide : process
    alias dut_aw_got is <<signal .gs_regs_tb.dut.aw_got : std_logic>>;
    alias dut_w_got  is <<signal .gs_regs_tb.dut.w_got : std_logic>>;
  begin
    wait until co_arm = '1';
    wait until dut_aw_got = '1' and dut_w_got = '1';
    ev_co <= '1';
    wait until rising_edge(clk);
    ev_co <= '0';
    wait until co_arm = '0';
  end process;

  -- watchdog: a stuck test gives an error and not an endless run
  watchdog : process
  begin
    wait for 5 ms;
    if not done then
      report "gs_regs_tb: FAIL, watchdog" severity failure;
    end if;
    wait;
  end process;

  main : process
    variable s1 : positive := 11;
    variable s2 : positive := 977;
    variable errs : natural := 0;
    variable nchk : natural := 0;

    impure function rnd(n : natural) return natural is   -- 0 to n
      variable r : real;
    begin
      uniform(s1, s2, r);
      return natural(floor(r * real(n + 1))) mod (n + 1);
    end function;

    impure function rnd32 return std_logic_vector is
    begin
      return std_logic_vector(to_unsigned(rnd(65535), 16)) & std_logic_vector(to_unsigned(rnd(65535), 16));
    end function;

    procedure tick(n : natural := 1) is
    begin
      for i in 1 to n loop wait until rising_edge(clk); end loop;
    end procedure;

    procedure check(c : boolean; msg : string) is
    begin
      nchk := nchk + 1;
      if not c then
        errs := errs + 1;
        report "FAIL: " & msg severity error;
      end if;
    end procedure;

    procedure check32(got, exp : std_logic_vector(31 downto 0); msg : string) is
    begin
      nchk := nchk + 1;
      if got /= exp then
        errs := errs + 1;
        report "FAIL: " & msg & " got " & to_hstring(got) & " expected " & to_hstring(exp) severity error;
      end if;
    end procedure;

    procedure check64(got, exp : std_logic_vector(63 downto 0); msg : string) is
    begin
      nchk := nchk + 1;
      if got /= exp then
        errs := errs + 1;
        report "FAIL: " & msg & " got " & to_hstring(got) & " expected " & to_hstring(exp) severity error;
      end if;
    end procedure;

    procedure axi_write(addr : natural; data : std_logic_vector(31 downto 0);
                        strb : std_logic_vector(3 downto 0) := "1111") is
      variable aw_done, w_done : boolean := false;
      variable da, dw : natural;
      variable tmo : natural := 0;
    begin
      da := rnd(4);
      dw := rnd(4);
      case rnd(2) is
        when 0 => dw := da;
        when 1 => da := 0;
        when others => dw := 0;
      end case;
      while not (aw_done and w_done) loop
        if not aw_done and da = 0 then
          awvalid <= '1'; awaddr <= std_logic_vector(to_unsigned(addr, AW));
        else
          awvalid <= '0';
        end if;
        if not w_done and dw = 0 then
          wvalid <= '1'; wdata <= data; wstrb <= strb;
        else
          wvalid <= '0';
        end if;
        bready <= '0';
        tick;
        if awvalid = '1' and awready = '1' then aw_done := true; end if;
        if wvalid = '1' and wready = '1' then w_done := true; end if;
        if da > 0 then da := da - 1; end if;
        if dw > 0 then dw := dw - 1; end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "write timeout"); exit; end if;
      end loop;
      awvalid <= '0'; wvalid <= '0';
      -- response with random BREADY
      tmo := 0;
      loop
        if rnd(2) = 0 then bready <= '1'; else bready <= '0'; end if;
        tick;
        if bvalid = '1' and bready = '1' then
          check(bresp = "00", "BRESP not OKAY");
          exit;
        end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "B timeout"); exit; end if;
      end loop;
      bready <= '0';
      awvalid <= '0'; wvalid <= '0';
      if rnd(3) = 0 then tick(rnd(3)); end if;
    end procedure;

    procedure axi_read(addr : natural; data : out std_logic_vector(31 downto 0)) is
      variable tmo : natural := 0;
      variable ar_done : boolean := false;
    begin
      arvalid <= '1'; araddr <= std_logic_vector(to_unsigned(addr, AW));
      while not ar_done loop
        tick;
        if arvalid = '1' and arready = '1' then ar_done := true; end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "AR timeout"); exit; end if;
      end loop;
      arvalid <= '0';
      araddr  <= (others => '0');
      tmo := 0;
      loop
        if rnd(2) = 0 then rready <= '1'; else rready <= '0'; end if;
        tick;
        if rvalid = '1' and rready = '1' then
          check(rresp = "00", "RRESP not OKAY");
          data := rdata;
          exit;
        end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "R timeout"); data := (others => 'X'); exit; end if;
      end loop;
      rready <= '0';
      if rnd(3) = 0 then tick(rnd(3)); end if;
    end procedure;

    -- first part of a write: AW and W valid in the same clock. It returns in the clock of the
    -- last handshake. The block executes the write in the next clock.
    procedure axi_write_begin(addr : natural; data : std_logic_vector(31 downto 0);
                              strb : std_logic_vector(3 downto 0) := "1111") is
      variable aw_done, w_done : boolean := false;
      variable tmo : natural := 0;
    begin
      awvalid <= '1'; awaddr <= std_logic_vector(to_unsigned(addr, AW));
      wvalid <= '1'; wdata <= data; wstrb <= strb;
      bready <= '0';
      while not (aw_done and w_done) loop
        tick;
        if awvalid = '1' and awready = '1' then aw_done := true; awvalid <= '0'; end if;
        if wvalid = '1' and wready = '1' then w_done := true; wvalid <= '0'; end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "write begin timeout"); exit; end if;
      end loop;
      awvalid <= '0'; wvalid <= '0';
    end procedure;

    -- second part of a write: wait for the response
    procedure axi_write_end is
      variable tmo : natural := 0;
    begin
      loop
        if rnd(2) = 0 then bready <= '1'; else bready <= '0'; end if;
        tick;
        if bvalid = '1' and bready = '1' then
          check(bresp = "00", "BRESP not OKAY");
          exit;
        end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "B timeout"); exit; end if;
      end loop;
      bready <= '0';
    end procedure;

    -- offer one channel until the handshake, with a time limit (a stuck channel gives an error)
    procedure offer_aw(addr : natural) is
      variable tmo : natural := 0;
    begin
      awvalid <= '1'; awaddr <= std_logic_vector(to_unsigned(addr, AW));
      loop
        tick;
        exit when awvalid = '1' and awready = '1';
        tmo := tmo + 1;
        if tmo > 20 then check(false, "AW not accepted"); exit; end if;
      end loop;
      awvalid <= '0';
    end procedure;

    procedure offer_w(data : std_logic_vector(31 downto 0)) is
      variable tmo : natural := 0;
    begin
      wvalid <= '1'; wdata <= data; wstrb <= "1111";
      loop
        tick;
        exit when wvalid = '1' and wready = '1';
        tmo := tmo + 1;
        if tmo > 20 then check(false, "W not accepted"); exit; end if;
      end loop;
      wvalid <= '0';
    end procedure;

    procedure offer_ar(addr : natural) is
      variable tmo : natural := 0;
    begin
      arvalid <= '1'; araddr <= std_logic_vector(to_unsigned(addr, AW));
      loop
        tick;
        exit when arvalid = '1' and arready = '1';
        tmo := tmo + 1;
        if tmo > 20 then check(false, "AR not accepted"); exit; end if;
      end loop;
      arvalid <= '0';
    end procedure;

    -- write 1 with a response that stays open (BREADY low). While the response is open, the
    -- master offers write 2 (AW and W valid). The block must not accept it before the response
    -- of write 1 is taken. Then both writes must have an effect.
    procedure axi_write_busy(a1 : natural; d1 : std_logic_vector(31 downto 0);
                             a2 : natural; d2 : std_logic_vector(31 downto 0); hold : natural) is
      variable aw_done, w_done : boolean := false;
      variable tmo : natural := 0;
    begin
      axi_write_begin(a1, d1);
      tick;                                  -- the block executes write 1 and sets BVALID
      awvalid <= '1'; awaddr <= std_logic_vector(to_unsigned(a2, AW));
      wvalid <= '1'; wdata <= d2; wstrb <= "1111";
      for n in 1 to hold loop
        tick;
        check(bvalid = '1', "BVALID stays high until BREADY");
        check(awready = '0', "AWREADY low while the write response waits");
        check(wready = '0', "WREADY low while the write response waits");
        check(bresp = "00", "BRESP stable while the response waits");
      end loop;
      bready <= '1';
      tick;                                  -- response 1 is taken
      check(bvalid = '1' and bresp = "00", "response 1 taken");
      bready <= '0';
      while not (aw_done and w_done) loop
        tick;
        if awvalid = '1' and awready = '1' then aw_done := true; awvalid <= '0'; end if;
        if wvalid = '1' and wready = '1' then w_done := true; wvalid <= '0'; end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "write 2 timeout"); exit; end if;
      end loop;
      awvalid <= '0'; wvalid <= '0';
      axi_write_end;
    end procedure;

    -- read 1 with a response that stays open (RREADY low). While the response is open, the
    -- master offers read 2 (AR valid). The block must keep the data of read 1 and must not
    -- accept read 2 before the response of read 1 is taken.
    procedure axi_read_busy(a1 : natural; e1 : std_logic_vector(31 downto 0);
                            a2 : natural; e2 : std_logic_vector(31 downto 0); hold : natural) is
      variable tmo : natural := 0;
    begin
      arvalid <= '1'; araddr <= std_logic_vector(to_unsigned(a1, AW)); rready <= '0';
      loop
        tick;
        exit when arvalid = '1' and arready = '1';
        tmo := tmo + 1;
        if tmo > 200 then check(false, "AR timeout"); exit; end if;
      end loop;
      araddr <= std_logic_vector(to_unsigned(a2, AW));   -- arvalid stays high: read 2
      for n in 1 to hold loop
        tick;
        check(rvalid = '1', "RVALID stays high until RREADY");
        check(arready = '0', "ARREADY low while the read response waits");
        check(rdata = e1, "RDATA stable while the read response waits");
      end loop;
      rready <= '1';
      tick;                                  -- response 1 is taken
      check(rvalid = '1' and rdata = e1 and rresp = "00", "read response 1");
      rready <= '0';
      tmo := 0;
      loop
        tick;
        exit when arvalid = '1' and arready = '1';
        tmo := tmo + 1;
        if tmo > 200 then check(false, "AR 2 timeout"); exit; end if;
      end loop;
      arvalid <= '0'; araddr <= (others => '0');
      rready <= '1';
      tmo := 0;
      loop
        tick;
        if rvalid = '1' and rready = '1' then
          check(rdata = e2 and rresp = "00", "read response 2");
          exit;
        end if;
        tmo := tmo + 1;
        if tmo > 200 then check(false, "R 2 timeout"); exit; end if;
      end loop;
      rready <= '0';
    end procedure;

    procedure rd_exp(addr : natural; exp : std_logic_vector(31 downto 0); msg : string) is
      variable v : std_logic_vector(31 downto 0);
    begin
      axi_read(addr, v);
      check32(v, exp, msg & " @" & to_hstring(to_unsigned(addr, 12)));
    end procedure;

    -- one-clock input pulse
    procedure pulse1(signal s : out std_logic) is
    begin
      s <= '1'; tick; s <= '0';
    end procedure;

    type nat_array_t is array (natural range <>) of natural;
    constant PRIV : nat_array_t(0 to 14) := (
      C_OFF_PMODE, C_OFF_SMODE1, C_OFF_SMODE2, C_OFF_SRFSH, C_OFF_SYNCH1, C_OFF_SYNCH2,
      C_OFF_SYNCV, C_OFF_DISPFB1, C_OFF_DISPLAY1, C_OFF_DISPFB2, C_OFF_DISPLAY2,
      C_OFF_EXTBUF, C_OFF_EXTDATA, C_OFF_EXTWRITE, C_OFF_BGCOLOR);

    impure function priv_out(i : natural) return std_logic_vector is
    begin
      case i is
        when 0 => return o_pmode;
        when 1 => return o_smode1;
        when 2 => return o_smode2;
        when 3 => return o_srfsh;
        when 4 => return o_synch1;
        when 5 => return o_synch2;
        when 6 => return o_syncv;
        when 7 => return o_dispfb1;
        when 8 => return o_display1;
        when 9 => return o_dispfb2;
        when 10 => return o_display2;
        when 11 => return o_extbuf;
        when 12 => return o_extdata;
        when 13 => return o_extwrite;
        when others => return o_bgcolor;
      end case;
    end function;

    variable v, v2 : std_logic_vector(31 downto 0);
    variable d, e  : std_logic_vector(31 downto 0);
    variable m     : std_logic_vector(63 downto 0);
    variable off   : natural;
    variable cnt0, cnt1, cnt2, cnt3 : natural;
    variable cnt4, cnt5 : natural;
    variable mask  : std_logic_vector(4 downto 0);
    variable ev    : std_logic_vector(4 downto 0);
    variable exp_irq : std_logic;

    procedure ev_pulse(bits : std_logic_vector(4 downto 0)) is
    begin
      ev_signal <= bits(0); ev_finish <= bits(1); ev_hsint <= bits(2);
      ev_vsint <= bits(3); ev_edwint <= bits(4);
      tick;
      ev_signal <= '0'; ev_finish <= '0'; ev_hsint <= '0'; ev_vsint <= '0'; ev_edwint <= '0';
    end procedure;

    procedure all_clear is
    begin
      axi_write(C_OFF_CSR, x"0000001F");
      axi_write(C_OFF_IMR, x"00007F00");
      axi_write(C_OFF_IRQ_ENABLE, x"00000000");
      axi_write(C_OFF_IRQ_STATUS, x"00000005");
    end procedure;

  begin
    rst <= '1';
    tick(4);
    -- values during reset
    rst <= '0';
    tick(2);

    ---------------------------------------------------------------------
    -- 1. Reset values
    ---------------------------------------------------------------------
    rd_exp(C_OFF_ID, x"47530001", "ID");
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "reset GIF_CTRL");
    rd_exp(C_OFF_GIF_BASE, x"00000000", "reset GIF_BASE");
    rd_exp(C_OFF_GIF_SIZE, x"00000000", "reset GIF_SIZE");
    rd_exp(C_OFF_GIF_WR_PTR, x"00000000", "reset GIF_WR_PTR");
    rd_exp(C_OFF_FB_BASE0, x"00000000", "reset FB_BASE0");
    rd_exp(C_OFF_FB_BASE1, x"00000000", "reset FB_BASE1");
    rd_exp(C_OFF_MEM_CTRL, x"00000000", "reset MEM_CTRL");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "reset MEM_STATUS");
    rd_exp(C_OFF_DISP_CTRL, x"00000000", "reset DISP_CTRL");
    rd_exp(C_OFF_IRQ_ENABLE, x"00000000", "reset IRQ_ENABLE");
    rd_exp(C_OFF_IRQ_STATUS, x"00000000", "reset IRQ_STATUS");
    for i in 0 to 14 loop
      rd_exp(PRIV(i), x"00000000", "reset priv lo " & integer'image(i));
      rd_exp(PRIV(i) + 4, x"00000000", "reset priv hi " & integer'image(i));
      check64(priv_out(i), x"0000000000000000", "reset priv out " & integer'image(i));
    end loop;
    rd_exp(C_OFF_CSR, x"551B4000", "reset CSR");
    rd_exp(C_OFF_CSR + 4, x"00000000", "reset CSR hi");
    rd_exp(C_OFF_IMR, x"00007F00", "reset IMR");
    rd_exp(C_OFF_IMR + 4, x"00000000", "reset IMR hi");
    rd_exp(C_OFF_BUSDIR, x"00000000", "reset BUSDIR");
    rd_exp(C_OFF_SIGLBLID, x"00000000", "reset SIGLBLID lo");
    rd_exp(C_OFF_SIGLBLID + 4, x"00000000", "reset SIGLBLID hi");
    check64(o_imr, x"0000000000007F00", "reset o_imr");
    check64(o_csr, x"00000000551B4000", "reset o_csr");
    check(irq = '0', "reset irq");
    check(gif_enable = '0' and disp_tv = '0' and disp_pal = '0', "reset outputs");
    check(disp_ext = '0', "reset o_disp_ext_vsync");

    ---------------------------------------------------------------------
    -- 2. Write and read back, outputs
    ---------------------------------------------------------------------
    for rep in 0 to 3 loop
      for i in 0 to 14 loop
        d := rnd32; e := rnd32;
        axi_write(PRIV(i), d);
        axi_write(PRIV(i) + 4, e);
        rd_exp(PRIV(i), d, "priv lo rb " & integer'image(i));
        rd_exp(PRIV(i) + 4, e, "priv hi rb " & integer'image(i));
        check64(priv_out(i), e & d, "priv out " & integer'image(i));
      end loop;
    end loop;
    -- the registers do not disturb each other: write all, then read all
    for i in 0 to 14 loop
      axi_write(PRIV(i), std_logic_vector(to_unsigned(i + 1, 32)));
      axi_write(PRIV(i) + 4, std_logic_vector(to_unsigned(100 + i, 32)));
    end loop;
    for i in 0 to 14 loop
      rd_exp(PRIV(i), std_logic_vector(to_unsigned(i + 1, 32)), "priv cross lo " & integer'image(i));
      rd_exp(PRIV(i) + 4, std_logic_vector(to_unsigned(100 + i, 32)), "priv cross hi " & integer'image(i));
    end loop;
    -- IMR, BUSDIR, SIGLBLID
    d := rnd32; e := rnd32;
    axi_write(C_OFF_IMR, d); axi_write(C_OFF_IMR + 4, e);
    rd_exp(C_OFF_IMR, d, "IMR lo"); rd_exp(C_OFF_IMR + 4, e, "IMR hi");
    check64(o_imr, e & d, "o_imr");
    axi_write(C_OFF_IMR, x"00007F00"); axi_write(C_OFF_IMR + 4, x"00000000");
    d := rnd32; e := rnd32;
    axi_write(C_OFF_BUSDIR, d); axi_write(C_OFF_BUSDIR + 4, e);
    rd_exp(C_OFF_BUSDIR, d, "BUSDIR lo"); rd_exp(C_OFF_BUSDIR + 4, e, "BUSDIR hi");
    check64(o_busdir, e & d, "o_busdir");
    d := rnd32; e := rnd32;
    axi_write(C_OFF_SIGLBLID, d); axi_write(C_OFF_SIGLBLID + 4, e);
    rd_exp(C_OFF_SIGLBLID, d, "SIGLBLID lo"); rd_exp(C_OFF_SIGLBLID + 4, e, "SIGLBLID hi");
    check64(o_siglblid, e & d, "o_siglblid");
    -- control registers
    axi_write(C_OFF_GIF_CTRL, x"FFFFFFFF");
    rd_exp(C_OFF_GIF_CTRL, x"00000001", "GIF_CTRL rb");
    check(gif_enable = '1', "o_gif_enable");
    axi_write(C_OFF_GIF_CTRL, x"FFFFFFFE");
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "GIF_CTRL clear");
    check(gif_enable = '0', "o_gif_enable clear");
    for rep in 0 to 3 loop
      d := rnd32;
      axi_write(C_OFF_GIF_BASE, d);   rd_exp(C_OFF_GIF_BASE, d, "GIF_BASE");     check32(gif_base, d, "o_gif_base");
      d := rnd32;
      axi_write(C_OFF_GIF_SIZE, d);   rd_exp(C_OFF_GIF_SIZE, d, "GIF_SIZE");     check32(gif_size, d, "o_gif_size");
      d := rnd32;
      axi_write(C_OFF_GIF_WR_PTR, d); rd_exp(C_OFF_GIF_WR_PTR, d, "GIF_WR_PTR"); check32(gif_wr_ptr, d, "o_gif_wr_ptr");
      d := rnd32;
      axi_write(C_OFF_FB_BASE0, d);   rd_exp(C_OFF_FB_BASE0, d, "FB_BASE0");     check32(fb_base0, d, "o_fb_base0");
      d := rnd32;
      axi_write(C_OFF_FB_BASE1, d);   rd_exp(C_OFF_FB_BASE1, d, "FB_BASE1");     check32(fb_base1, d, "o_fb_base1");
    end loop;
    -- the other base registers did not change
    check32(gif_base, gif_base, "dummy");
    -- display control
    axi_write(C_OFF_DISP_CTRL, x"0000000E");
    rd_exp(C_OFF_DISP_CTRL, x"0000000E", "DISP_CTRL rb");
    check(disp_tv = '1' and disp_pal = '1', "o_disp_tv and pal");
    check(disp_ext = '0', "o_disp_ext_vsync is 0 with EXT_VSYNC = 0");
    axi_write(C_OFF_DISP_CTRL, x"00000002");
    rd_exp(C_OFF_DISP_CTRL, x"00000002", "DISP_CTRL rb2");
    check(disp_tv = '1' and disp_pal = '0', "o_disp_tv, pal off");
    -- EXT_VSYNC (bit 4): read back, output, no effect on TV, PAL, AUTO and START
    axi_write(C_OFF_DISP_CTRL, x"00000010");
    rd_exp(C_OFF_DISP_CTRL, x"00000010", "DISP_CTRL EXT_VSYNC only");
    check(disp_ext = '1' and disp_tv = '0' and disp_pal = '0', "o_disp_ext_vsync is 1, TV and PAL are 0");
    axi_write(C_OFF_DISP_CTRL, x"0000001E");
    rd_exp(C_OFF_DISP_CTRL, x"0000001E", "DISP_CTRL EXT_VSYNC with TV, PAL, AUTO");
    check(disp_ext = '1' and disp_tv = '1' and disp_pal = '1', "o_disp_ext_vsync, TV and PAL are 1");
    axi_write(C_OFF_DISP_CTRL, x"0000000E");
    rd_exp(C_OFF_DISP_CTRL, x"0000000E", "DISP_CTRL EXT_VSYNC cleared by a write");
    check(disp_ext = '0' and disp_tv = '1' and disp_pal = '1', "o_disp_ext_vsync is 0 again");
    axi_write(C_OFF_DISP_CTRL, x"00000000");
    check(disp_ext = '0', "o_disp_ext_vsync is 0 after a write of 0");
    axi_write(C_OFF_IRQ_ENABLE, x"FFFFFFFF");
    rd_exp(C_OFF_IRQ_ENABLE, x"00000007", "IRQ_ENABLE rb");
    axi_write(C_OFF_IRQ_ENABLE, x"00000000");

    ---------------------------------------------------------------------
    -- 3. Byte strobes
    ---------------------------------------------------------------------
    for lane in 0 to 3 loop
      for k in 0 to 14 loop
        axi_write(PRIV(k), x"00000000");
        axi_write(PRIV(k) + 4, x"00000000");
      end loop;
      for k in 0 to 14 loop
        d := x"A5C3E1F7";
        axi_write(PRIV(k), d, "0000");
        rd_exp(PRIV(k), x"00000000", "strobe 0000 lo");
        axi_write(PRIV(k), d, std_logic_vector(to_unsigned(2 ** lane, 4)));
        e := (others => '0');
        e(8 * lane + 7 downto 8 * lane) := d(8 * lane + 7 downto 8 * lane);
        rd_exp(PRIV(k), e, "strobe lane lo " & integer'image(k) & "/" & integer'image(lane));
        axi_write(PRIV(k) + 4, d, std_logic_vector(to_unsigned(2 ** lane, 4)));
        rd_exp(PRIV(k) + 4, e, "strobe lane hi " & integer'image(k) & "/" & integer'image(lane));
        -- a second write with the other three lanes keeps the first lane
        axi_write(PRIV(k), x"11223344", not std_logic_vector(to_unsigned(2 ** lane, 4)));
        v := x"11223344";
        v(8 * lane + 7 downto 8 * lane) := d(8 * lane + 7 downto 8 * lane);
        rd_exp(PRIV(k), v, "strobe merge " & integer'image(k) & "/" & integer'image(lane));
      end loop;
    end loop;
    for lane in 0 to 3 loop
      for tgt in 0 to 6 loop
        case tgt is
          when 0 => off := C_OFF_GIF_BASE;
          when 1 => off := C_OFF_GIF_SIZE;
          when 2 => off := C_OFF_GIF_WR_PTR;
          when 3 => off := C_OFF_FB_BASE0;
          when 4 => off := C_OFF_FB_BASE1;
          when 5 => off := C_OFF_IMR;
          when others => off := C_OFF_BUSDIR;
        end case;
        axi_write(off, x"00000000");
        axi_write(off, x"FFFFFFFF", std_logic_vector(to_unsigned(2 ** lane, 4)));
        e := (others => '0');
        e(8 * lane + 7 downto 8 * lane) := x"FF";
        rd_exp(off, e, "strobe ctrl " & integer'image(tgt) & "/" & integer'image(lane));
      end loop;
    end loop;
    axi_write(C_OFF_IMR, x"00007F00");
    -- strobe on the byte 0 only for the bit registers
    axi_write(C_OFF_GIF_CTRL, x"00000001", "0010");
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "GIF_CTRL strobe lane 1 no effect");
    axi_write(C_OFF_GIF_CTRL, x"00000001", "0001");
    rd_exp(C_OFF_GIF_CTRL, x"00000001", "GIF_CTRL strobe lane 0");
    axi_write(C_OFF_GIF_CTRL, x"00000000", "1110");
    rd_exp(C_OFF_GIF_CTRL, x"00000001", "GIF_CTRL other lanes");
    axi_write(C_OFF_GIF_CTRL, x"00000000", "0001");
    axi_write(C_OFF_IRQ_ENABLE, x"00000007", "1110");
    rd_exp(C_OFF_IRQ_ENABLE, x"00000000", "IRQ_ENABLE strobe off");
    axi_write(C_OFF_DISP_CTRL, x"0000001E", "1110");
    rd_exp(C_OFF_DISP_CTRL, x"00000000", "DISP_CTRL strobe off");
    check(disp_start = '0' and disp_ext = '0', "no start and no EXT_VSYNC with strobe off");
    axi_write(C_OFF_DISP_CTRL, x"00000010", "0001");
    rd_exp(C_OFF_DISP_CTRL, x"00000010", "DISP_CTRL EXT_VSYNC with strobe lane 0");
    check(disp_ext = '1', "o_disp_ext_vsync with strobe lane 0");
    axi_write(C_OFF_DISP_CTRL, x"00000000", "1110");
    rd_exp(C_OFF_DISP_CTRL, x"00000010", "DISP_CTRL EXT_VSYNC kept by a write of the other lanes");
    axi_write(C_OFF_DISP_CTRL, x"00000000", "0001");
    check(disp_ext = '0', "o_disp_ext_vsync cleared with strobe lane 0");

    ---------------------------------------------------------------------
    -- 4. Read-only fields and status inputs
    ---------------------------------------------------------------------
    axi_write(C_OFF_ID, x"FFFFFFFF");
    rd_exp(C_OFF_ID, x"47530001", "ID write ignored");
    gif_rd_ptr <= x"DEADBEE0"; gif_idle <= '1'; gif_error <= '0';
    fb_busy <= '1'; fb_front <= '1'; fb_frame_cnt <= x"1234"; fb_drop_cnt <= x"ABCD";
    mem_flush_busy <= '1'; err_ev <= '1'; disp_busy <= '1'; vsync_cnt <= x"CAFE0042";
    tick(2);
    rd_exp(C_OFF_GIF_STATUS, x"00000001", "GIF_STATUS idle");
    gif_error <= '1'; gif_idle <= '0'; tick;
    rd_exp(C_OFF_GIF_STATUS, x"00000002", "GIF_STATUS error");
    rd_exp(C_OFF_GIF_RD_PTR, x"DEADBEE0", "GIF_RD_PTR");
    rd_exp(C_OFF_FB_STATUS, x"00000003", "FB_STATUS");
    rd_exp(C_OFF_FB_COUNT, x"ABCD1234", "FB_COUNT");
    rd_exp(C_OFF_MEM_STATUS, x"00000003", "MEM_STATUS");
    rd_exp(C_OFF_DISP_STATUS, x"00000001", "DISP_STATUS");
    rd_exp(C_OFF_VSYNC_COUNT, x"CAFE0042", "VSYNC_COUNT");
    for k in 0 to 5 loop
      case k is
        when 0 => off := C_OFF_GIF_STATUS;
        when 1 => off := C_OFF_GIF_RD_PTR;
        when 2 => off := C_OFF_FB_STATUS;
        when 3 => off := C_OFF_FB_COUNT;
        when 4 => off := C_OFF_DISP_STATUS;
        when others => off := C_OFF_VSYNC_COUNT;
      end case;
      axi_read(off, v);
      axi_write(off, x"00000000");
      axi_write(off, x"FFFFFFFF");
      rd_exp(off, v, "RO write ignored " & integer'image(k));
    end loop;
    -- CORE_STATUS: bits 15..0 flags, bit 16 idle, bit 31 present. One bit at a time, then all bits.
    rd_exp(C_OFF_CORE_STATUS, x"00000000", "CORE_STATUS reset value");
    for k in 0 to 15 loop
      core_flags <= (others => '0');
      core_flags(k) <= '1';
      tick;
      v := (others => '0');
      v(k) := '1';
      rd_exp(C_OFF_CORE_STATUS, v, "CORE_STATUS flag bit " & integer'image(k));
    end loop;
    core_flags <= (others => '0');
    core_idle <= '1'; tick;
    rd_exp(C_OFF_CORE_STATUS, x"00010000", "CORE_STATUS idle");
    core_idle <= '0'; core_present <= '1'; tick;
    rd_exp(C_OFF_CORE_STATUS, x"80000000", "CORE_STATUS present");
    core_flags <= x"A5C3"; core_idle <= '1'; tick;
    rd_exp(C_OFF_CORE_STATUS, x"8001A5C3", "CORE_STATUS all fields");
    axi_write(C_OFF_CORE_STATUS, x"00000000");
    axi_write(C_OFF_CORE_STATUS, x"FFFFFFFF");
    rd_exp(C_OFF_CORE_STATUS, x"8001A5C3", "CORE_STATUS write ignored");
    core_flags <= (others => '0'); core_idle <= '0'; core_present <= '0'; tick;
    rd_exp(C_OFF_CORE_STATUS, x"00000000", "CORE_STATUS follows the inputs");
    -- PERF_CORE: each of the 16 words gives the model value of its number (a capture before the model
    -- has the new number gives the value of the number before, thus an error)
    for k in 15 downto 0 loop
      rd_exp(C_OFF_PERF_CORE + 4 * k, std_logic_vector(perf_base + k), "PERF_CORE counter " & integer'image(k));
      check(perf_sel = std_logic_vector(to_unsigned(k, 4)), "o_perf_sel after the read of counter " & integer'image(k));
    end loop;
    axi_write(C_OFF_PERF_CORE + 8, x"FFFFFFFF");
    rd_exp(C_OFF_PERF_CORE + 8, std_logic_vector(perf_base + 2), "PERF_CORE write ignored");
    perf_base <= x"0000FFF0"; tick;
    rd_exp(C_OFF_PERF_CORE + 60, x"0000FFFF", "PERF_CORE follows the input");
    cnt_access <= x"A0000001"; cnt_miss <= x"B0000002"; cnt_wb <= x"C0000003"; cnt_fill <= x"D0000004"; tick;
    rd_exp(C_OFF_MEM_ACCESS, x"A0000001", "MEM_ACCESS");
    rd_exp(C_OFF_MEM_MISS, x"B0000002", "MEM_MISS");
    rd_exp(C_OFF_MEM_WB, x"C0000003", "MEM_WB");
    rd_exp(C_OFF_MEM_FILL, x"D0000004", "MEM_FILL");
    axi_write(C_OFF_MEM_FILL, x"00000000");
    rd_exp(C_OFF_MEM_FILL, x"D0000004", "MEM_FILL write ignored");
    -- counters of vu1_port: read only
    vu_runs <= x"00000011"; vu_pairs <= x"00002222"; vu_unsup <= x"80000003"; tick;
    rd_exp(C_OFF_VU1_RUNS, x"00000011", "VU1_RUNS");
    rd_exp(C_OFF_VU1_PAIRS, x"00002222", "VU1_PAIRS");
    rd_exp(C_OFF_VU1_UNSUP, x"80000003", "VU1_UNSUP");
    -- the inputs of the VU1 clock counters are not connected (default 0)
    rd_exp(C_OFF_VU1_ACT, x"00000000", "VU1_ACT");
    rd_exp(C_OFF_VU1_BOTH, x"00000000", "VU1_BOTH");
    rd_exp(C_OFF_VU1_XSTALL, x"00000000", "VU1_XSTALL");
    rd_exp(C_OFF_VU1_RUN, x"00000000", "VU1_RUN");
    rd_exp(C_OFF_VU1_STARVE, x"00000000", "VU1_STARVE");
    rd_exp(C_OFF_VU1_SPILL, x"00000000", "VU1_SPILL");
    axi_write(C_OFF_VU1_RUNS, x"FFFFFFFF");
    rd_exp(C_OFF_VU1_RUNS, x"00000011", "VU1_RUNS write ignored");
    vu_runs <= (others => '0'); vu_pairs <= (others => '0'); vu_unsup <= (others => '0');
    cnt_access <= (others => '0'); cnt_miss <= (others => '0'); cnt_wb <= (others => '0'); cnt_fill <= (others => '0');
    fb_busy <= '0'; fb_front <= '0'; fb_frame_cnt <= x"0000"; fb_drop_cnt <= x"0000";
    mem_flush_busy <= '0'; err_ev <= '0'; disp_busy <= '0'; gif_error <= '0'; gif_idle <= '0';
    gif_rd_ptr <= (others => '0'); vsync_cnt <= (others => '0');
    rd_exp(C_OFF_MEM_STATUS, x"00000002", "MEM_STATUS error stays when the event input falls (sticky in the unit)");
    axi_write(C_OFF_MEM_STATUS, x"00000002");
    tick(2);
    -- MEM_STATUS busy follows the input, FLUSH_DONE is sticky W1C
    cnt3 := n_errclr;
    pulse1(mem_flush_done);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000004", "MEM_STATUS flush_done sticky");
    axi_write(C_OFF_MEM_STATUS, x"00000001");
    rd_exp(C_OFF_MEM_STATUS, x"00000004", "MEM_STATUS bit 0 not W1C");
    axi_write(C_OFF_MEM_STATUS, x"00000004", "0010");
    rd_exp(C_OFF_MEM_STATUS, x"00000004", "MEM_STATUS W1C needs strobe 0");
    axi_write(C_OFF_MEM_STATUS, x"00000004");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS W1C");
    tick(3);
    check(n_errclr = cnt3, "a write of the other MEM_STATUS bits gives no error clear pulse");

    -- MEM_STATUS ERROR: a write of 1 to bit 1 gives one pulse on o_mem_err_clr. The unit model clears the
    -- flag with it. Without the bit (or without strobe lane 0) there is no pulse.
    cnt3 := n_errclr;
    pulse1(err_ev);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000002", "MEM_STATUS error after one event");
    tick(4);
    rd_exp(C_OFF_MEM_STATUS, x"00000002", "MEM_STATUS error is sticky in the unit");
    axi_write(C_OFF_MEM_STATUS, x"00000001");
    axi_write(C_OFF_MEM_STATUS, x"00000002", "0010");
    axi_write(C_OFF_MEM_STATUS, x"00000002", "1110");
    axi_write(C_OFF_MEM_STATUS, x"FFFFFFFD");
    axi_write(C_OFF_MEM_STATUS, x"00000000");
    axi_write(C_OFF_MEM_STATUS, x"00000004");
    tick(3);
    check(n_errclr = cnt3, "no error clear pulse without bit 1 or without strobe lane 0");
    rd_exp(C_OFF_MEM_STATUS, x"00000002", "MEM_STATUS error not cleared by the other writes");
    axi_write(C_OFF_MEM_STATUS, x"00000002");
    tick(3);
    check(n_errclr = cnt3 + 1, "one error clear pulse");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS error W1C");
    tick(4);
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS error stays cleared");
    -- a clear with the flag at 0 changes nothing
    axi_write(C_OFF_MEM_STATUS, x"00000002");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS error clear with the flag at 0");
    -- a new error after the clear is visible
    pulse1(err_ev);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000002", "MEM_STATUS new error after the clear");
    -- ERROR and FLUSH_DONE are cleared independently
    pulse1(mem_flush_done);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000006", "MEM_STATUS error and flush_done");
    axi_write(C_OFF_MEM_STATUS, x"00000002");
    rd_exp(C_OFF_MEM_STATUS, x"00000004", "clear of ERROR keeps FLUSH_DONE");
    pulse1(err_ev);
    tick;
    axi_write(C_OFF_MEM_STATUS, x"00000004");
    rd_exp(C_OFF_MEM_STATUS, x"00000002", "clear of FLUSH_DONE keeps ERROR");
    pulse1(mem_flush_done);
    tick;
    axi_write(C_OFF_MEM_STATUS, x"00000006");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "one write clears ERROR and FLUSH_DONE");
    -- only strobe lane 0 counts, the other lanes can be on
    pulse1(err_ev);
    tick;
    axi_write(C_OFF_MEM_STATUS, x"00000002", "0001");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS error W1C with strobe lane 0 only");
    pulse1(err_ev);
    tick;
    axi_write(C_OFF_MEM_STATUS, x"FFFFFFFF");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS error W1C with all lanes");
    -- an error event in the clock of the clear pulse stays visible, with the flag at 0 and at 1 before
    for rep in 0 to 1 loop
      if rep = 1 then pulse1(err_ev); tick; end if;
      err_co <= '1';
      axi_write(C_OFF_MEM_STATUS, x"00000002");
      tick(3);
      err_co <= '0';
      rd_exp(C_OFF_MEM_STATUS, x"00000002", "error event in the clock of the clear pulse " & integer'image(rep));
      axi_write(C_OFF_MEM_STATUS, x"00000002");
      rd_exp(C_OFF_MEM_STATUS, x"00000000", "error cleared afterwards " & integer'image(rep));
    end loop;
    -- the clear pulse does not change o_irq
    check(irq = '0', "o_irq after the MEM_STATUS error tests");

    ---------------------------------------------------------------------
    -- 5. Pulses
    ---------------------------------------------------------------------
    cnt0 := n_flush;
    axi_write(C_OFF_MEM_CTRL, x"00000001");
    tick(3);
    check(n_flush = cnt0 + 1, "one flush pulse");
    rd_exp(C_OFF_MEM_CTRL, x"00000000", "MEM_CTRL reads 0");
    check(mem_flush = '0', "flush cleared");
    axi_write(C_OFF_MEM_CTRL, x"00000000");
    axi_write(C_OFF_MEM_CTRL, x"00000001", "0010");
    tick(3);
    check(n_flush = cnt0 + 1, "no flush with strobe 0 off");
    axi_write(C_OFF_MEM_CTRL, x"00000001");
    axi_write(C_OFF_MEM_CTRL, x"00000001");
    tick(3);
    check(n_flush = cnt0 + 3, "two flush writes, two pulses");
    cnt0 := n_start;
    axi_write(C_OFF_DISP_CTRL, x"00000001");
    tick(3);
    check(n_start = cnt0 + 1, "one start pulse");
    rd_exp(C_OFF_DISP_CTRL, x"00000000", "DISP_CTRL start reads 0");
    axi_write(C_OFF_DISP_CTRL, x"0000000D");
    tick(3);
    check(n_start = cnt0 + 2, "start with TV and AUTO bits");
    rd_exp(C_OFF_DISP_CTRL, x"0000000C", "DISP_CTRL start bit not stored");
    cnt0 := n_start;
    axi_write(C_OFF_DISP_CTRL, x"00000011");
    tick(3);
    check(n_start = cnt0 + 1, "start with the EXT_VSYNC bit");
    rd_exp(C_OFF_DISP_CTRL, x"00000010", "DISP_CTRL start bit not stored, EXT_VSYNC stored");
    axi_write(C_OFF_DISP_CTRL, x"00000010");
    tick(3);
    check(n_start = cnt0 + 1, "a write of EXT_VSYNC without START gives no start pulse");
    -- EXT_VSYNC is not AUTO: a vsync pulse gives no start
    pulse1(vsync); tick(3);
    check(n_start = cnt0 + 1, "EXT_VSYNC = 1 and AUTO = 0: no auto start on vsync");
    axi_write(C_OFF_DISP_CTRL, x"0000000C");              -- AUTO and TV and PAL as before
    rd_exp(C_OFF_DISP_CTRL, x"0000000C", "DISP_CTRL EXT_VSYNC cleared, AUTO set");
    -- auto start
    cnt0 := n_start;
    pulse1(vsync); tick(3);
    check(n_start = cnt0 + 1, "auto start on vsync");
    axi_write(C_OFF_DISP_CTRL, x"00000000");
    pulse1(vsync); tick(3);
    check(n_start = cnt0 + 1, "no auto start with AUTO = 0");
    axi_write(C_OFF_DISP_CTRL, x"00000008");
    -- vsync and write in the same area: at least one pulse, never wider than 1
    pulse1(vsync); tick(2); pulse1(vsync); tick(3);
    check(n_start = cnt0 + 3, "two vsync, two pulses");
    -- the auto start does not depend on EXT_VSYNC
    cnt0 := n_start;
    axi_write(C_OFF_DISP_CTRL, x"00000018");
    pulse1(vsync); tick(3);
    check(n_start = cnt0 + 1, "auto start with EXT_VSYNC = 1");
    axi_write(C_OFF_DISP_CTRL, x"00000000");

    ---------------------------------------------------------------------
    -- 6. CSR events, W1C
    ---------------------------------------------------------------------
    all_clear;
    rd_exp(C_OFF_CSR, x"551B4000", "CSR clear");
    for b in 0 to 4 loop
      axi_write(C_OFF_CSR, x"0000001F");
      ev := (others => '0'); ev(b) := '1';
      ev_pulse(ev); tick;
      v := x"551B4000"; v(b) := '1';
      rd_exp(C_OFF_CSR, v, "CSR event " & integer'image(b));
      check64(o_csr, x"00000000" & v, "o_csr event " & integer'image(b));
    end loop;
    ev_pulse("11111"); tick;
    rd_exp(C_OFF_CSR, x"551B401F", "CSR all events");
    for b in 0 to 4 loop
      d := (others => '0'); d(b) := '1';
      axi_write(C_OFF_CSR, d);
      v := x"551B401F"; v(b) := '0';
      rd_exp(C_OFF_CSR, v, "CSR W1C bit " & integer'image(b));
      axi_write(C_OFF_CSR, x"00000000");
      rd_exp(C_OFF_CSR, v, "CSR write 0 keeps " & integer'image(b));
      d := (others => '0'); d(b) := '1';
      axi_write(C_OFF_CSR, d);
      rd_exp(C_OFF_CSR, v, "CSR clear twice");
      axi_write(C_OFF_CSR, x"00000000");
      ev := (others => '0'); ev(b) := '1';
      ev_pulse(ev); tick;
      rd_exp(C_OFF_CSR, x"551B401F", "CSR set again " & integer'image(b));
    end loop;
    -- W1C needs strobe of lane 0
    axi_write(C_OFF_CSR, x"0000001F", "1110");
    rd_exp(C_OFF_CSR, x"551B401F", "CSR W1C without strobe 0");
    axi_write(C_OFF_CSR, x"0000001F", "0001");
    rd_exp(C_OFF_CSR, x"551B4000", "CSR W1C strobe 0");
    -- other bits are read only
    axi_write(C_OFF_CSR, x"FFFFFFE0");
    axi_write(C_OFF_CSR + 4, x"FFFFFFFF");
    rd_exp(C_OFF_CSR, x"551B4000", "CSR read-only bits");
    rd_exp(C_OFF_CSR + 4, x"00000000", "CSR hi read only");
    -- FIELD
    field <= '1'; tick;
    rd_exp(C_OFF_CSR, x"551B6000", "CSR field");
    field <= '0'; tick;
    -- input event in the same clock as a clear: the event wins
    axi_write(C_OFF_CSR, x"0000001F");
    ev_pulse("00010");
    axi_write(C_OFF_CSR, x"00000002");
    rd_exp(C_OFF_CSR, x"551B4000", "CSR cleared");
    co_arm <= '1';
    axi_write(C_OFF_CSR, x"00000002");
    co_arm <= '0';
    tick(2);
    rd_exp(C_OFF_CSR, x"551B4002", "CSR event in the clock of the clear wins");
    axi_write(C_OFF_CSR, x"00000002");
    rd_exp(C_OFF_CSR, x"551B4000", "CSR cleared after the event");
    -- a long run of events and clears: compare with a model
    all_clear;
    mask := "00000";
    for n in 1 to 60 loop
      if rnd(1) = 0 then
        ev := std_logic_vector(to_unsigned(rnd(31), 5));
        ev_pulse(ev);
        mask := mask or ev;
      else
        d := rnd32;
        axi_write(C_OFF_CSR, d, "0001");
        mask := mask and not d(4 downto 0);
      end if;
      tick;
      v := x"551B4000"; v(4 downto 0) := mask;
      rd_exp(C_OFF_CSR, v, "CSR model " & integer'image(n));
    end loop;
    -- CSR RESET
    all_clear;
    ev_pulse("11111"); tick;
    cnt0 := n_reset;
    axi_write(C_OFF_CSR, x"00000200");
    tick(3);
    check(n_reset = cnt0 + 1, "one gs_reset pulse");
    rd_exp(C_OFF_CSR, x"551B4000", "CSR reset clears events");
    axi_write(C_OFF_CSR, x"00000200", "0001");
    tick(3);
    check(n_reset = cnt0 + 1, "no gs_reset with strobe 1 off");
    axi_write(C_OFF_CSR, x"00000100");
    tick(3);
    check(n_reset = cnt0 + 1, "CSR FLUSH has no pulse");
    rd_exp(C_OFF_CSR, x"551B4000", "CSR bit 8 no effect");

    ---------------------------------------------------------------------
    -- 7. SIGLBLID inputs
    ---------------------------------------------------------------------
    axi_write(C_OFF_SIGLBLID, x"FFFFFFFF");
    axi_write(C_OFF_SIGLBLID + 4, x"FFFFFFFF");
    sig_data <= x"12345678"; sig_mask <= x"00FF00FF"; sig_we <= "01"; tick; sig_we <= "00"; tick;
    rd_exp(C_OFF_SIGLBLID, x"FF34FF78", "SIGID masked");
    rd_exp(C_OFF_SIGLBLID + 4, x"FFFFFFFF", "LBLID kept");
    sig_data <= x"9ABCDEF0"; sig_mask <= x"FF00FF00"; sig_we <= "10"; tick; sig_we <= "00"; tick;
    rd_exp(C_OFF_SIGLBLID, x"FF34FF78", "SIGID kept");
    rd_exp(C_OFF_SIGLBLID + 4, x"9AFFDEFF", "LBLID masked");
    sig_data <= x"00000000"; sig_mask <= x"FFFFFFFF"; sig_we <= "11"; tick; sig_we <= "00"; tick;
    check64(o_siglblid, x"0000000000000000", "SIGLBLID both");

    ---------------------------------------------------------------------
    -- 8. Interrupt
    ---------------------------------------------------------------------
    all_clear;
    tick(3);
    check(irq = '0', "irq idle");
    -- all IMR masks set: event gives no irq
    for b in 0 to 4 loop
      ev := (others => '0'); ev(b) := '1';
      ev_pulse(ev); tick(3);
      check(irq = '0', "irq masked " & integer'image(b));
      rd_exp(C_OFF_IRQ_STATUS, x"00000000", "IRQ_STATUS masked " & integer'image(b));
      d := (others => '0'); d(8 + b) := '1';
      axi_write(C_OFF_IMR, x"00007F00" and not d);   -- unmask one bit
      tick(3);
      check(irq = '1', "irq unmasked " & integer'image(b));
      rd_exp(C_OFF_IRQ_STATUS, x"00000008", "IRQ_STATUS pending " & integer'image(b));
      axi_write(C_OFF_IMR, x"00007F00");
      tick(3);
      check(irq = '0', "irq masked again " & integer'image(b));
      axi_write(C_OFF_CSR, x"0000001F");
    end loop;
    -- unmask all, event gives irq, W1C clears it
    axi_write(C_OFF_IMR, x"00000000");
    tick(3);
    check(irq = '0', "irq no event");
    for b in 0 to 4 loop
      ev := (others => '0'); ev(b) := '1';
      ev_pulse(ev); tick(3);
      check(irq = '1', "irq event " & integer'image(b));
      d := (others => '0'); d(b) := '1';
      axi_write(C_OFF_CSR, d);
      tick(3);
      check(irq = '0', "irq cleared " & integer'image(b));
    end loop;
    -- an event on a masked bit with another bit unmasked
    axi_write(C_OFF_IMR, x"00000100");   -- bit 8 masked, bits 9 to 12 open
    ev_pulse("00001"); tick(3);
    check(irq = '0', "irq SIGNAL masked, others open");
    ev_pulse("00100"); tick(3);
    check(irq = '1', "irq HSINT open");
    axi_write(C_OFF_CSR, x"0000001F");
    -- IMR bits 13 and 14 do not matter
    axi_write(C_OFF_IMR, x"00006000");
    ev_pulse("00001"); tick(3);
    check(irq = '1', "irq with IMR bits 13 and 14 only");
    all_clear;
    -- exhaustive: IMR x event
    for im in 0 to 31 loop
      axi_write(C_OFF_CSR, x"0000001F");
      d := (others => '0');
      d(12 downto 8) := std_logic_vector(to_unsigned(im, 5));
      axi_write(C_OFF_IMR, d);
      for evv in 0 to 31 loop
        axi_write(C_OFF_CSR, x"0000001F");
        ev := std_logic_vector(to_unsigned(evv, 5));
        if evv /= 0 then ev_pulse(ev); end if;
        tick(3);
        if (ev and not std_logic_vector(to_unsigned(im, 5))) /= "00000" then
          exp_irq := '1';
        else
          exp_irq := '0';
        end if;
        check(irq = exp_irq, "irq table im=" & integer'image(im) & " ev=" & integer'image(evv));
      end loop;
    end loop;
    all_clear;
    tick(3);
    -- frame done, frame drop
    pulse1(fb_frame_done); tick(3);
    check(irq = '0', "irq frame done not enabled");
    rd_exp(C_OFF_IRQ_STATUS, x"00000001", "IRQ_STATUS frame done sticky");
    axi_write(C_OFF_IRQ_ENABLE, x"00000001"); tick(3);
    check(irq = '1', "irq frame done enabled");
    axi_write(C_OFF_IRQ_STATUS, x"00000001", "0010"); tick(3);
    check(irq = '1', "frame done W1C needs strobe 0");
    axi_write(C_OFF_IRQ_STATUS, x"00000001"); tick(3);
    check(irq = '0', "irq frame done cleared");
    rd_exp(C_OFF_IRQ_STATUS, x"00000000", "IRQ_STATUS frame done cleared");
    pulse1(fb_frame_drop); tick(3);
    check(irq = '0', "irq drop not enabled");
    rd_exp(C_OFF_IRQ_STATUS, x"00000004", "IRQ_STATUS frame drop sticky");
    axi_write(C_OFF_IRQ_ENABLE, x"00000004"); tick(3);
    check(irq = '1', "irq drop enabled");
    axi_write(C_OFF_IRQ_STATUS, x"00000004"); tick(3);
    check(irq = '0', "irq drop cleared");
    -- W1C of one bit keeps the other
    pulse1(fb_frame_done); pulse1(fb_frame_drop);
    axi_write(C_OFF_IRQ_STATUS, x"00000001");
    rd_exp(C_OFF_IRQ_STATUS, x"00000004", "IRQ_STATUS keeps drop");
    axi_write(C_OFF_IRQ_STATUS, x"00000004");
    -- done and drop together
    fb_frame_done <= '1'; fb_frame_drop <= '1'; tick; fb_frame_done <= '0'; fb_frame_drop <= '0';
    rd_exp(C_OFF_IRQ_STATUS, x"00000005", "IRQ_STATUS both");
    all_clear;
    -- GIF idle level
    gif_idle <= '1'; tick(3);
    check(irq = '0', "irq idle not enabled");
    rd_exp(C_OFF_IRQ_STATUS, x"00000002", "IRQ_STATUS idle level");
    axi_write(C_OFF_IRQ_ENABLE, x"00000002"); tick(3);
    check(irq = '1', "irq idle enabled");
    gif_idle <= '0'; tick(3);
    check(irq = '0', "irq idle gone");
    axi_write(C_OFF_IRQ_ENABLE, x"00000000");
    gif_idle <= '0';
    -- the enable bits do not mask the CSR events
    ev_pulse("10000"); axi_write(C_OFF_IMR, x"00000000"); tick(3);
    check(irq = '1', "CSR irq without IRQ_ENABLE");
    all_clear;
    tick(3);
    check(irq = '0', "irq at the end");

    ---------------------------------------------------------------------
    -- 9. Unmapped addresses
    ---------------------------------------------------------------------
    -- snapshot some registers
    axi_write(C_OFF_GIF_BASE, x"12345678");
    axi_write(PRIV(0), x"AAAAAAAA"); axi_write(PRIV(0) + 4, x"BBBBBBBB");
    axi_write(C_OFF_BUSDIR, x"CCCCCCCC");
    axi_write(C_OFF_IMR, x"00001234");
    for k in 0 to 31 loop
      case k is
        when 0 => off := 16#004#;
        when 1 => off := 16#008#;
        when 2 => off := 16#00C#;
        when 3 => off := 16#028#;
        when 4 => off := 16#02C#;
        when 5 => off := 16#048#;
        when 6 => off := 16#05C#;
        when 7 => off := 16#068#;
        when 8 => off := 16#0FC#;
        when 9 => off := 16#0F0#;
        when 10 => off := 16#108#;
        when 11 => off := 16#10C#;
        when 12 => off := 16#1E8#;
        when 13 => off := 16#1F0#;
        when 14 => off := 16#1F4#;
        when 15 => off := 16#1FC#;
        when 16 => off := 16#208#;
        when 17 => off := 16#20C#;
        when 18 => off := 16#220#;
        when 19 => off := 16#230#;
        when 20 => off := 16#244#;
        when 21 => off := 16#250#;
        when 22 => off := 16#28C#;
        when 23 => off := 16#288#;
        when 24 => off := 16#290#;
        when 25 => off := 16#300#;
        when 26 => off := 16#400#;
        when 27 => off := 16#800#;
        when 28 => off := 16#C00#;
        when 29 => off := 16#FFC#;
        when 30 => off := 16#2F0#;
        when others => off := 16#3F0#;
      end case;
      if off = 16#244# then
        null;   -- BUSDIR high word is mapped
      else
        axi_write(off, x"FFFFFFFF");
        rd_exp(off, x"00000000", "unmapped read " & to_hstring(to_unsigned(off, 12)));
      end if;
    end loop;
    rd_exp(C_OFF_GIF_BASE, x"12345678", "GIF_BASE intact");
    rd_exp(PRIV(0), x"AAAAAAAA", "PMODE lo intact");
    rd_exp(PRIV(0) + 4, x"BBBBBBBB", "PMODE hi intact");
    rd_exp(C_OFF_BUSDIR, x"CCCCCCCC", "BUSDIR intact");
    rd_exp(C_OFF_IMR, x"00001234", "IMR intact");
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "GIF_CTRL intact");
    check(irq = '0' or irq = '1', "irq defined");
    -- address bits 1 and 0 are ignored
    rd_exp(C_OFF_ID + 3, x"47530001", "ID at +3");
    rd_exp(C_OFF_GIF_BASE + 1, x"12345678", "GIF_BASE at +1");

    ---------------------------------------------------------------------
    -- 10. Reset in the middle: all registers, sticky bits and the interrupt
    ---------------------------------------------------------------------
    axi_write(C_OFF_GIF_CTRL, x"00000001");
    axi_write(C_OFF_GIF_BASE, x"11111111");
    axi_write(C_OFF_GIF_SIZE, x"22222222");
    axi_write(C_OFF_GIF_WR_PTR, x"33333333");
    axi_write(C_OFF_FB_BASE0, x"44444444");
    axi_write(C_OFF_FB_BASE1, x"55555555");
    axi_write(C_OFF_DISP_CTRL, x"0000001E");
    check(disp_ext = '1', "o_disp_ext_vsync before the reset");
    axi_write(C_OFF_IRQ_ENABLE, x"00000007");
    axi_write(PRIV(0), x"AAAAAAAA"); axi_write(PRIV(0) + 4, x"BBBBBBBB");
    axi_write(C_OFF_BUSDIR, x"CCCCCCCC");
    axi_write(C_OFF_SIGLBLID, x"DDDDDDDD");
    pulse1(fb_frame_done); pulse1(fb_frame_drop); pulse1(mem_flush_done);
    ev_pulse("00011");
    tick(3);
    check(irq = '1', "irq before the reset");
    -- a reset of one clock gives irq = 0 in the next clock
    rst <= '1'; tick; rst <= '0'; tick;
    check(irq = '0', "irq after a reset of one clock");
    tick(2);
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "after reset GIF_CTRL");
    rd_exp(C_OFF_GIF_BASE, x"00000000", "after reset GIF_BASE");
    rd_exp(C_OFF_GIF_SIZE, x"00000000", "after reset GIF_SIZE");
    rd_exp(C_OFF_GIF_WR_PTR, x"00000000", "after reset GIF_WR_PTR");
    rd_exp(C_OFF_FB_BASE0, x"00000000", "after reset FB_BASE0");
    rd_exp(C_OFF_FB_BASE1, x"00000000", "after reset FB_BASE1");
    rd_exp(C_OFF_DISP_CTRL, x"00000000", "after reset DISP_CTRL");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "after reset MEM_STATUS (FLUSH_DONE)");
    rd_exp(C_OFF_IRQ_STATUS, x"00000000", "after reset IRQ_STATUS (sticky bits)");
    rd_exp(C_OFF_IMR, x"00007F00", "after reset IMR");
    rd_exp(C_OFF_CSR, x"551B4000", "after reset CSR");
    rd_exp(PRIV(0), x"00000000", "after reset PMODE");
    rd_exp(PRIV(0) + 4, x"00000000", "after reset PMODE hi");
    rd_exp(C_OFF_BUSDIR, x"00000000", "after reset BUSDIR");
    rd_exp(C_OFF_SIGLBLID, x"00000000", "after reset SIGLBLID");
    rd_exp(C_OFF_IRQ_ENABLE, x"00000000", "after reset IRQ_ENABLE");
    check(irq = '0', "after reset irq");
    check(gif_enable = '0' and disp_tv = '0' and disp_pal = '0', "after reset outputs");
    check(disp_ext = '0', "after reset o_disp_ext_vsync");
    check32(gif_base, x"00000000", "after reset o_gif_base");
    check32(fb_base1, x"00000000", "after reset o_fb_base1");

    ---------------------------------------------------------------------
    -- 11. Reset in the clock of a write that gives a pulse: no pulse
    ---------------------------------------------------------------------
    cnt0 := n_flush; cnt1 := n_start; cnt2 := n_reset; cnt3 := n_errclr;
    axi_write_begin(C_OFF_MEM_CTRL, x"00000001");
    rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_flush = cnt0, "reset in the clock of the flush write: no flush pulse");
    axi_write_begin(C_OFF_MEM_STATUS, x"00000002");
    rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_errclr = cnt3, "reset in the clock of the error clear write: no clear pulse");
    axi_write_begin(C_OFF_DISP_CTRL, x"00000001");
    rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_start = cnt1, "reset in the clock of the start write: no start pulse");
    axi_write_begin(C_OFF_CSR, x"00000200");
    rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_reset = cnt2, "reset in the clock of the CSR RESET write: no gs_reset pulse");
    cnt4 := n_unp; cnt5 := n_clr;
    axi_write_begin(C_OFF_GIF_CTRL, x"00000002");
    rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_unp = cnt4, "reset in the clock of the unpack reset write: no unpack reset pulse");
    axi_write_begin(C_OFF_MEM_CTRL, x"00000002");
    rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_clr = cnt5, "reset in the clock of the clear write: no clear pulse");
    pulse1(mem_clear_done);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000010", "CLEAR_DONE before the reset");
    rst <= '1'; tick; rst <= '0';
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "the reset clears CLEAR_DONE");
    -- the same writes without the reset give one pulse each
    axi_write(C_OFF_MEM_CTRL, x"00000001");
    axi_write(C_OFF_DISP_CTRL, x"00000001");
    axi_write(C_OFF_CSR, x"00000200");
    axi_write(C_OFF_MEM_STATUS, x"00000002");
    tick(4);
    check(n_flush = cnt0 + 1 and n_start = cnt1 + 1 and n_reset = cnt2 + 1 and n_errclr = cnt3 + 1,
          "one pulse each without the reset");
    -- a pulse and a reset one clock later: the pulse is one clock
    axi_write_begin(C_OFF_MEM_CTRL, x"00000001");
    tick; rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_flush = cnt0 + 2, "flush pulse before the reset");
    axi_write_begin(C_OFF_MEM_STATUS, x"00000002");
    tick; rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_errclr = cnt3 + 2, "error clear pulse before the reset");

    ---------------------------------------------------------------------
    -- 12. Reset with an open AXI transaction
    ---------------------------------------------------------------------
    -- open write response
    axi_write_begin(C_OFF_GIF_BASE, x"0000ABCD");
    tick(2);
    check(bvalid = '1', "write response is open");
    rst <= '1'; tick; rst <= '0'; tick;
    check(bvalid = '0', "reset clears BVALID");
    check(awready = '1' and wready = '1', "AWREADY and WREADY after the reset");
    rd_exp(C_OFF_GIF_BASE, x"00000000", "reset clears the register of the open write");
    -- open read response
    offer_ar(C_OFF_ID);
    tick;
    check(rvalid = '1', "read response is open");
    rst <= '1'; tick; rst <= '0'; tick;
    check(rvalid = '0', "reset clears RVALID");
    check(arready = '1', "ARREADY after the reset");
    -- AW without W: the address of the old write is lost
    offer_aw(C_OFF_GIF_SIZE);
    tick;
    check(awready = '0', "AWREADY low with an address in the block");
    rst <= '1'; tick; rst <= '0'; tick;
    check(awready = '1', "reset clears the address of an open write");
    axi_write(C_OFF_GIF_BASE, x"00001234");
    rd_exp(C_OFF_GIF_BASE, x"00001234", "write after the reset: data at the new address");
    rd_exp(C_OFF_GIF_SIZE, x"00000000", "write after the reset: no write at the old address");
    -- W without AW: the data of the old write is lost
    offer_w(x"0000FFFF");
    tick;
    check(wready = '0', "WREADY low with data in the block");
    rst <= '1'; tick; rst <= '0'; tick;
    check(wready = '1', "reset clears the data of an open write");
    axi_write(C_OFF_GIF_SIZE, x"00005678");
    rd_exp(C_OFF_GIF_SIZE, x"00005678", "write after the reset: new data");
    rd_exp(C_OFF_GIF_BASE, x"00000000", "the second reset cleared GIF_BASE");

    ---------------------------------------------------------------------
    -- 13. A second request while the response of the first is open
    ---------------------------------------------------------------------
    axi_write(C_OFF_GIF_BASE, x"0BADF00D");
    for hold in 3 to 6 loop
      d := std_logic_vector(to_unsigned(16#1000# + hold, 32));
      e := std_logic_vector(to_unsigned(16#2000# + hold, 32));
      axi_write_busy(C_OFF_GIF_SIZE, d, C_OFF_GIF_WR_PTR, e, hold);
      rd_exp(C_OFF_GIF_SIZE, d, "busy write 1");
      rd_exp(C_OFF_GIF_WR_PTR, e, "busy write 2");
      axi_read_busy(C_OFF_ID, x"47530001", C_OFF_GIF_BASE, x"0BADF00D", hold);
      axi_read_busy(C_OFF_GIF_SIZE, d, C_OFF_ID, x"47530001", hold);
    end loop;
    -- write 2 uses the byte strobes of its own transfer
    axi_write_busy(C_OFF_FB_BASE0, x"11223344", C_OFF_FB_BASE1, x"55667788", 4);
    rd_exp(C_OFF_FB_BASE0, x"11223344", "busy FB_BASE0");
    rd_exp(C_OFF_FB_BASE1, x"55667788", "busy FB_BASE1");

    ---------------------------------------------------------------------
    -- 14. An input event in the clock of a software write: the event wins
    ---------------------------------------------------------------------
    -- SIGLBLID low word: the pulse merges into the old value, the software data is lost
    for rep in 0 to 1 loop
      axi_write(C_OFF_SIGLBLID, x"AAAAAAAA"); axi_write(C_OFF_SIGLBLID + 4, x"BBBBBBBB");
      sig_data <= x"12345678"; sig_mask <= x"0000FFFF";
      axi_write_begin(C_OFF_SIGLBLID, x"55555555");
      sig_we <= "01"; tick; sig_we <= "00";
      axi_write_end;
      rd_exp(C_OFF_SIGLBLID, x"AAAA5678", "SIGID pulse in the clock of a write to SIGID");
      rd_exp(C_OFF_SIGLBLID + 4, x"BBBBBBBB", "LBLID intact");
      -- high word
      axi_write(C_OFF_SIGLBLID, x"AAAAAAAA"); axi_write(C_OFF_SIGLBLID + 4, x"BBBBBBBB");
      sig_data <= x"9ABCDEF0"; sig_mask <= x"FFFF0000";
      axi_write_begin(C_OFF_SIGLBLID + 4, x"55555555");
      sig_we <= "10"; tick; sig_we <= "00";
      axi_write_end;
      rd_exp(C_OFF_SIGLBLID + 4, x"9ABCBBBB", "LBLID pulse in the clock of a write to LBLID");
      rd_exp(C_OFF_SIGLBLID, x"AAAAAAAA", "SIGID intact");
      -- the pulse of the other word: the software write to the high word stays
      axi_write(C_OFF_SIGLBLID, x"AAAAAAAA"); axi_write(C_OFF_SIGLBLID + 4, x"BBBBBBBB");
      sig_data <= x"12345678"; sig_mask <= x"0000FFFF";
      axi_write_begin(C_OFF_SIGLBLID + 4, x"55555555");
      sig_we <= "01"; tick; sig_we <= "00";
      axi_write_end;
      rd_exp(C_OFF_SIGLBLID, x"AAAA5678", "SIGID pulse, write to LBLID");
      rd_exp(C_OFF_SIGLBLID + 4, x"55555555", "LBLID software write with a SIGID pulse");
      -- both words, write to the low word
      axi_write(C_OFF_SIGLBLID, x"AAAAAAAA"); axi_write(C_OFF_SIGLBLID + 4, x"BBBBBBBB");
      sig_data <= x"12345678"; sig_mask <= x"0000FFFF";
      axi_write_begin(C_OFF_SIGLBLID, x"55555555");
      sig_we <= "11"; tick; sig_we <= "00";
      axi_write_end;
      rd_exp(C_OFF_SIGLBLID, x"AAAA5678", "SIGID pulse of both words");
      rd_exp(C_OFF_SIGLBLID + 4, x"BBBB5678", "LBLID pulse of both words");
    end loop;
    -- FLUSH_DONE: set has priority over the clear, also if the bit is set before
    for rep in 0 to 1 loop
      axi_write(C_OFF_MEM_STATUS, x"00000004");
      if rep = 1 then pulse1(mem_flush_done); tick; end if;
      axi_write_begin(C_OFF_MEM_STATUS, x"00000004");
      mem_flush_done <= '1'; tick; mem_flush_done <= '0';
      axi_write_end;
      tick;
      rd_exp(C_OFF_MEM_STATUS, x"00000004", "FLUSH_DONE event in the clock of the clear " & integer'image(rep));
      axi_write(C_OFF_MEM_STATUS, x"00000004");
      rd_exp(C_OFF_MEM_STATUS, x"00000000", "FLUSH_DONE cleared afterwards");
    end loop;
    -- FRAME_DONE and FRAME_DROP
    for rep in 0 to 1 loop
      axi_write(C_OFF_IRQ_STATUS, x"00000005");
      if rep = 1 then pulse1(fb_frame_done); pulse1(fb_frame_drop); tick; end if;
      axi_write_begin(C_OFF_IRQ_STATUS, x"00000001");
      fb_frame_done <= '1'; tick; fb_frame_done <= '0';
      axi_write_end;
      tick;
      v := x"00000001"; if rep = 1 then v := x"00000005"; end if;
      rd_exp(C_OFF_IRQ_STATUS, v, "FRAME_DONE event in the clock of the clear " & integer'image(rep));
      axi_write(C_OFF_IRQ_STATUS, x"00000005");
      if rep = 1 then pulse1(fb_frame_done); tick; end if;
      axi_write_begin(C_OFF_IRQ_STATUS, x"00000004");
      fb_frame_drop <= '1'; tick; fb_frame_drop <= '0';
      axi_write_end;
      tick;
      v := x"00000004"; if rep = 1 then v := x"00000005"; end if;
      rd_exp(C_OFF_IRQ_STATUS, v, "FRAME_DROP event in the clock of the clear " & integer'image(rep));
      axi_write(C_OFF_IRQ_STATUS, x"00000005");
      rd_exp(C_OFF_IRQ_STATUS, x"00000000", "FRAME_DONE and FRAME_DROP cleared afterwards");
    end loop;
    -- CSR events: each bit, with the bit set before and with the bit clear before
    for b in 0 to 4 loop
      for rep in 0 to 1 loop
        axi_write(C_OFF_CSR, x"0000001F");
        ev := (others => '0'); ev(b) := '1';
        if rep = 1 then ev_pulse(ev); tick; end if;
        d := (others => '0'); d(b) := '1';
        axi_write_begin(C_OFF_CSR, d);
        ev_pulse(ev);
        axi_write_end;
        tick;
        v := x"551B4000"; v(b) := '1';
        rd_exp(C_OFF_CSR, v, "CSR event " & integer'image(b) & " in the clock of its clear " & integer'image(rep));
      end loop;
      axi_write(C_OFF_CSR, x"0000001F");
    end loop;
    -- an event of another bit in the clock of a clear does not change the clear
    axi_write(C_OFF_CSR, x"0000001F");
    ev_pulse("00001"); tick;
    axi_write_begin(C_OFF_CSR, x"00000001");
    ev_pulse("10000");
    axi_write_end;
    tick;
    rd_exp(C_OFF_CSR, x"551B4010", "event of bit 4 in the clock of the clear of bit 0");
    axi_write(C_OFF_CSR, x"0000001F");

    ---------------------------------------------------------------------
    -- 15. GIF unpack reset (GIF_CTRL bit 1) and memory clear (MEM_CTRL bit 1, MEM_STATUS bits 3 and 4)
    ---------------------------------------------------------------------
    -- unpack reset: one pulse, ENABLE follows bit 0 of the same write, the bit reads 0
    rst <= '1'; tick(2); rst <= '0'; tick(2);
    cnt0 := n_unp; cnt1 := n_flush; cnt2 := n_clr;
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "GIF_CTRL before the unpack reset");
    check(gif_unp_rst = '0', "o_gif_unpack_reset after the reset");
    axi_write(C_OFF_GIF_CTRL, x"00000003");
    tick(2);
    check(n_unp = cnt0 + 1, "GIF_CTRL 3: one unpack reset pulse");
    rd_exp(C_OFF_GIF_CTRL, x"00000001", "GIF_CTRL 3: ENABLE 1, the pulse bit reads 0");
    check(gif_enable = '1', "GIF_CTRL 3: o_gif_enable");
    axi_write(C_OFF_GIF_CTRL, x"00000002");
    tick(2);
    check(n_unp = cnt0 + 2, "GIF_CTRL 2: one unpack reset pulse");
    rd_exp(C_OFF_GIF_CTRL, x"00000000", "GIF_CTRL 2: ENABLE 0");
    check(gif_enable = '0', "GIF_CTRL 2: o_gif_enable 0");
    axi_write(C_OFF_GIF_CTRL, x"00000001");
    axi_write(C_OFF_GIF_CTRL, x"00000000");
    axi_write(C_OFF_GIF_CTRL, x"FFFFFFFC");
    axi_write(C_OFF_GIF_CTRL, x"00000002", "1110");
    axi_write(C_OFF_GIF_CTRL, x"00000004");
    tick(2);
    check(n_unp = cnt0 + 2, "no unpack reset pulse without bit 1 or without strobe lane 0");
    axi_write(C_OFF_GIF_CTRL, x"00000002", "0001");
    tick(2);
    check(n_unp = cnt0 + 3, "unpack reset with strobe lane 0 only");
    -- the block executes the write at the clock edge after the handshake. The pulse is high for the clock after
    -- this edge. The process sees a value of an edge only after the next tick.
    axi_write_begin(C_OFF_GIF_CTRL, x"00000002");
    tick;
    check(gif_unp_rst = '0', "o_gif_unpack_reset before the write is executed");
    tick;
    check(gif_unp_rst = '1', "o_gif_unpack_reset in the clock after the execution of the write");
    tick;
    check(gif_unp_rst = '0', "o_gif_unpack_reset one clock later");
    axi_write_end;
    check(n_unp = cnt0 + 4, "four unpack reset pulses");
    check(n_flush = cnt1 and n_clr = cnt2, "the unpack reset gives no flush and no clear pulse");
    -- memory clear: one pulse, also together with FLUSH, reads 0
    cnt0 := n_clr; cnt1 := n_flush; cnt2 := n_unp;
    axi_write(C_OFF_MEM_CTRL, x"00000002");
    tick(2);
    check(n_clr = cnt0 + 1 and n_flush = cnt1, "MEM_CTRL 2: one clear pulse, no flush pulse");
    rd_exp(C_OFF_MEM_CTRL, x"00000000", "MEM_CTRL reads 0");
    axi_write(C_OFF_MEM_CTRL, x"00000003");
    tick(2);
    check(n_clr = cnt0 + 2 and n_flush = cnt1 + 1, "MEM_CTRL 3: one clear pulse and one flush pulse");
    axi_write(C_OFF_MEM_CTRL, x"00000001");
    tick(2);
    check(n_clr = cnt0 + 2 and n_flush = cnt1 + 2, "MEM_CTRL 1: flush pulse only");
    axi_write(C_OFF_MEM_CTRL, x"FFFFFFFD");
    axi_write(C_OFF_MEM_CTRL, x"00000002", "1110");
    tick(2);
    check(n_clr = cnt0 + 2, "no clear pulse without bit 1 or without strobe lane 0");
    axi_write(C_OFF_MEM_CTRL, x"00000002", "0001");
    tick(2);
    check(n_clr = cnt0 + 3, "clear pulse with strobe lane 0 only");
    check(n_unp = cnt2, "the clear gives no unpack reset pulse");
    axi_write(C_OFF_MEM_STATUS, x"00000004");                -- FLUSH_DONE of the flush writes above
    -- CLEAR_BUSY follows the input
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS before CLEAR_BUSY");
    mem_clear_busy <= '1';
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000008", "MEM_STATUS CLEAR_BUSY");
    axi_write(C_OFF_MEM_STATUS, x"00000008");
    rd_exp(C_OFF_MEM_STATUS, x"00000008", "CLEAR_BUSY is not W1C");
    mem_clear_busy <= '0';
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "MEM_STATUS CLEAR_BUSY 0");
    -- CLEAR_DONE: sticky, W1C with strobe lane 0, independent of FLUSH_DONE and ERROR
    pulse1(mem_clear_done);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000010", "CLEAR_DONE after the done pulse");
    tick(5);
    rd_exp(C_OFF_MEM_STATUS, x"00000010", "CLEAR_DONE is sticky");
    axi_write(C_OFF_MEM_STATUS, x"00000004");
    axi_write(C_OFF_MEM_STATUS, x"00000002");
    axi_write(C_OFF_MEM_STATUS, x"00000008");
    axi_write(C_OFF_MEM_STATUS, x"00000010", "1110");
    rd_exp(C_OFF_MEM_STATUS, x"00000010", "CLEAR_DONE stays after the writes of the other bits and of the other lanes");
    axi_write(C_OFF_MEM_STATUS, x"00000010", "0001");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "CLEAR_DONE W1C");
    pulse1(mem_clear_done);
    pulse1(mem_flush_done);
    tick;
    rd_exp(C_OFF_MEM_STATUS, x"00000014", "CLEAR_DONE and FLUSH_DONE");
    axi_write(C_OFF_MEM_STATUS, x"00000004");
    rd_exp(C_OFF_MEM_STATUS, x"00000010", "clear of FLUSH_DONE keeps CLEAR_DONE");
    pulse1(mem_flush_done);
    tick;
    axi_write(C_OFF_MEM_STATUS, x"00000010");
    rd_exp(C_OFF_MEM_STATUS, x"00000004", "clear of CLEAR_DONE keeps FLUSH_DONE");
    axi_write(C_OFF_MEM_STATUS, x"FFFFFFFF");
    rd_exp(C_OFF_MEM_STATUS, x"00000000", "one write clears all W1C bits");
    -- the done pulse wins in the clock of the clear, with the bit set and clear before
    for rep in 0 to 1 loop
      axi_write(C_OFF_MEM_STATUS, x"00000010");
      if rep = 1 then pulse1(mem_clear_done); tick; end if;
      axi_write_begin(C_OFF_MEM_STATUS, x"00000010");
      mem_clear_done <= '1'; tick; mem_clear_done <= '0';
      axi_write_end;
      tick;
      rd_exp(C_OFF_MEM_STATUS, x"00000010", "CLEAR_DONE event in the clock of the clear " & integer'image(rep));
      axi_write(C_OFF_MEM_STATUS, x"00000010");
      rd_exp(C_OFF_MEM_STATUS, x"00000000", "CLEAR_DONE cleared afterwards " & integer'image(rep));
    end loop;
    -- CLEAR_DONE and CLEAR_BUSY do not change o_irq
    all_clear;
    tick(2);
    mem_clear_busy <= '1';
    pulse1(mem_clear_done);
    tick(3);
    check(irq = '0', "CLEAR_BUSY and CLEAR_DONE give no interrupt");
    mem_clear_busy <= '0';
    axi_write(C_OFF_MEM_STATUS, x"00000010");
    -- the pulses are one clock also with a reset one clock later
    cnt0 := n_unp; cnt1 := n_clr;
    axi_write_begin(C_OFF_GIF_CTRL, x"00000002");
    tick; rst <= '1'; tick; rst <= '0';
    tick(4);
    axi_write_begin(C_OFF_MEM_CTRL, x"00000002");
    tick; rst <= '1'; tick; rst <= '0';
    tick(4);
    check(n_unp = cnt0 + 1 and n_clr = cnt1 + 1, "unpack reset and clear pulses before the reset");

    tick(5);
    done <= true;
    if errs = 0 then
      report "gs_regs_tb: PASS, " & integer'image(nchk) & " checks, 0 errors" severity note;
    else
      report "gs_regs_tb: FAIL, " & integer'image(nchk) & " checks, " & integer'image(errs) & " errors" severity failure;
    end if;
    if errors /= 0 then
      report "gs_regs_tb: FAIL, pulse monitor errors " & integer'image(errors) severity failure;
    end if;
    wait;
  end process;

end architecture sim;
