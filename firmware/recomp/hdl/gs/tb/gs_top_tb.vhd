-------------------------------------------------------------------------------
-- Title      : Testbench of gs_top: registers, GIF ring, display chain (PLAN M5ag)
-- File       : gs_top_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This testbench drives gs_top like the Linux driver does. An AXI4-Lite master
-- writes and reads the registers (offsets of gs_regs.h, written again here on
-- purpose). Three AXI slave models serve the three AXI masters of gs_top:
--   GS memory   axi_mem_model (random latency and gaps), at GS_BASE
--   GIF ring    slave in this file (read only, up to 4 open bursts, random timing)
--   frame buffer slave in this file (write only, random timing, checks the area)
-- The model axi_mem_model keeps its memory in one global array. Thus the GIF ring and
-- the frame buffer have their own slaves.
-- The core is not inside gs_top. A sink process takes the GIF quadwords at the core
-- port with random gaps, and it checks the data and the order. It also drives
-- i_core_idle (busy for CORE_BUSY clocks after each quadword).
--
-- Phases:
--  A  ID, reset values and read back of registers.
--  B  Frames from the vectors file of pcrtc_vectors (display registers, memory image
--     and pixels of the CPU GS). For each frame:
--       1. The image goes into the GS memory. Mode "host" (every HOST_EVERY-th frame):
--          word writes at the host port, MEM_CTRL flush, MEM_STATUS poll, W1C of
--          FLUSH_DONE, and a compare of the DDR model with the reference array. Mode
--          "direct": reset of gs_top and a direct write of the model.
--       2. The driver writes the registers (FB_BASE, IRQ_ENABLE, PMODE, SMODE2, DISPFB,
--          DISPLAY, DISP_CTRL). The start is a START write, or AUTO and a pulse on
--          i_vsync (every second frame).
--       3. The driver polls IRQ_STATUS. At frame done o_irq must be '1'. The driver
--          clears the bit (W1C) and o_irq must go to '0'. FB_STATUS, FB_COUNT and
--          VSYNC_COUNT must match. The pixels in the frame buffer must be the pixels
--          of the CPU GS. The number of write beats must match the picture.
--     The first picture also runs with an AXI write error of the frame buffer slave. It
--     must give a dropped frame (IRQ_STATUS bit 2, FB_COUNT, o_irq), and no change of
--     the front buffer. Then the same frame runs again without the error.
--     A frame without a picture must give no frame done and no frame drop.
--  C  Events: VSINT, FINISH, SIGNAL, EDWINT (port i_edwint), HSINT, FIELD, IMR mask, W1C of CSR,
--     SIGLBLID update, and the CSR RESET bit (pulse on o_gs_reset, one clock).
--  D  GIF ring: 3 sessions with a driver that reads GIF_RD_PTR and keeps one quadword
--     free (ring wrap, 4 KiB crossing). The data at the core port must be the data of
--     the ring, in order. GIF idle in GIF_STATUS and in o_irq with the core busy. An
--     abort in the middle of a transfer and a restart.
--  E  Core ports: word writes at client 1 and reads at client 2 (in order, 16 reads
--     in flight), a partial byte write, host reads, and the flush by register. The DDR
--     model must differ from the reference before the flush and must be equal after it.
--  E2 AXI error responses of the GS memory slave (read and write) and a response of gs_mem without a read:
--     MEM_STATUS bit 1 is sticky in the units. A write of 1 to bit 1 (W1C) clears it, a new error sets it
--     again, and a reset clears it. The testbench changes the response code between the slave and gs_top.
--     It forces the signal m_rvalid in gs_top for one clock (error flag of gs_memarb, K57).
--  F  Video timer (only with VT_ENABLE = true, see below).
-- Display status: one picture runs again with a frame buffer slave that holds the last write response.
-- gs_pcrtc is idle then and gs_fbout is busy. DISP_STATUS bit 0 must be '1' and must go to '0' after the response.
-- Stall: o_ready of gs_fbout drives i_ready of gs_pcrtc (generic STALL_EN, default true). A monitor with external names
-- checks that wiring, checks that o_ready stays '1' with STALL_EN = false, and counts the clocks where gs_fbout holds a
-- pixel (stall clocks). STALL_MIN is the least count at the end of the run. A 2x2 repeat needs the stall: without it,
-- gs_fbout drops frame 197 of the vectors (fast frame buffer slave). The configuration with STALL_MIN has gaps in the
-- frame buffer slave (FB_GAP_PCT 40) to get stall clocks.
-- GIF idle: a monitor checks the clocks between the last quadword (or the end of the busy time of the core)
-- and the rise of o_irq (GIF idle interrupt). The rise needs more than IDLE_SETTLE clocks.
-- Video timer: with VT_ENABLE = true, gs_top has gs_vtimer (VT_CLK_HZ is a small value, so
-- that a field has few clocks). The ports i_vsync, i_hsint and i_field have no function then.
-- A monitor process reads the signals ev_vsync, ev_hsint and ev_field in gs_top through
-- external names and logs the clock number of each event. The expected times come from
-- exact integer formulas of the PS2 line rate (NTSC 15750000 / 1001 Hz, PAL 15625 Hz).
--  Phase B: the AUTO frames alternate. Odd AUTO frames start from the timer (mode A): the
--     start must come after a vsync of the timer, never before. Even AUTO frames start from
--     a pulse on i_ext_vsync (mode B, asynchronous, random phase). VSYNC_COUNT must match the
--     counter that the monitor holds. Phase C skips the checks of the input pulses.
--  Phase F: i_vsync, i_hsint and i_field have no effect. Mode A with PAL 0 and 1 and INT 0
--     and 1: 3 fields each, the clock of each vsync and each hsync, FIELD, CSR (VSINT, HSINT,
--     FIELD), VSYNC_COUNT, o_irq and W1C. Mode B: random pulses of i_ext_vsync (width, phase,
--     distance), including fields that are shorter and longer than the PS2 field. One vsync
--     for each pulse, 2 clocks after the first clock edge that sees the pulse, the hsync
--     pulses of each field, no event before the first pulse.
-- The mode select is the register bit EXT_VSYNC (DISP_CTRL bit 4). The driver writes it through AXI4-Lite like
-- TV, PAL and AUTO: each DISP_CTRL write of the driver carries the bit (variable ext_sel). A reset gives
-- mode A. Without VT_ENABLE (the 4 first configurations), the bit EXT_VSYNC and the port i_ext_vsync must
-- have no effect (phase C). Phase A reads the reset value of DISP_CTRL.
-- The testbench counts the checks. Each error is printed. The last lines are the report
-- with "N checks, M errors" and PASS. Any error ends with severity failure.
--
-- Frame selection: a frame runs if FIRST_FRAME <= n <= LAST_FRAME and (n - FIRST_FRAME)
-- mod FRAME_STEP = 0, or if ALWAYS_FROM > 0 and n >= ALWAYS_FROM. At most MAX_FRAMES
-- frames run. Frames that are wider than MAX_W are skipped.
-- The generics set the timing of the three slaves, the sink and the core (CORE_BUSY), the
-- sizes of gs_fbout and the GIF FIFO.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use std.env.finish;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_top_tb is
  generic (
    VECTORS      : string   := "pcrtc_vectors.txt";
    SEED         : positive := 1;
    -- GS memory model
    MAX_LAT      : natural  := 12;
    GAP_PCT      : natural  := 30;
    SET_BITS     : natural range 4 to 8 := 6;
    -- GS memory on chip (gs_top MEM_ONCHIP, gs_pcache)
    MEM_ONCHIP   : boolean  := false;
    PC_NU        : natural  := 384;
    PC_NBR       : natural  := 64;
    PC_NB        : positive := 4;
    PC_RD_PIPE   : natural  := 1;
    -- frame buffer slave
    FB_LAT       : natural  := 12;
    FB_GAP_PCT   : natural  := 30;
    FB_W         : positive := 640;
    FB_H         : positive := 1096;
    STRIDE_BYTES : positive := 2560;
    H_REP        : positive range 1 to 2 := 1;
    V_REP        : positive range 1 to 2 := 1;
    MAX_W        : positive := 640;
    LINES        : positive := 8;
    STALL_EN     : boolean  := true;    -- gs_fbout stalls gs_pcrtc (false: a full line buffer drops the frame)
    STALL_MIN    : natural  := 0;       -- least number of stall clocks in the run (check at the end)
    -- GIF ring slave, sink and core
    GIF_LAT      : natural  := 12;
    GIF_GAP_PCT  : natural  := 30;
    GIF_BURST    : natural range 1 to 16 := 16;
    GIF_FIFO     : natural range 2 to 1024 := 32;
    GIF_QWORDS   : natural  := 300;
    SINK_GAP_PCT : natural  := 30;
    CORE_BUSY    : natural  := 40;
    -- video timer (gs_vtimer in gs_top)
    VT_ENABLE    : boolean  := false;
    VT_CLK_HZ    : positive range 100_000 to 1_000_000_000 := 1_000_000;
    -- frames
    HOST_EVERY   : natural  := 2;
    FIRST_FRAME  : positive := 1;
    LAST_FRAME   : positive := 1000000;
    FRAME_STEP   : positive := 14;
    ALWAYS_FROM  : natural  := 203;
    MAX_FRAMES   : positive := 20;
    VERBOSE      : natural  := 0
  );
end entity gs_top_tb;

architecture sim of gs_top_tb is

  -- register offsets (gs_regs.h)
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
  constant C_OFF_PMODE       : natural := 16#100#;
  constant C_OFF_SMODE2      : natural := 16#120#;
  constant C_OFF_DISPFB1     : natural := 16#170#;
  constant C_OFF_DISPLAY1    : natural := 16#180#;
  constant C_OFF_DISPFB2     : natural := 16#190#;
  constant C_OFF_DISPLAY2    : natural := 16#1A0#;
  constant C_OFF_CSR         : natural := 16#200#;
  constant C_OFF_IMR         : natural := 16#210#;
  constant C_OFF_SIGLBLID    : natural := 16#280#;

  -- address map of the test
  constant GS_BASE       : std_logic_vector(31 downto 0) := x"30000000";
  constant FB_ADDR0      : unsigned(31 downto 0) := x"70000000";
  constant BUF_BYTES     : natural := STRIDE_BYTES * FB_H;
  constant FB_ADDR1      : unsigned(31 downto 0) := FB_ADDR0 + to_unsigned(BUF_BYTES, 32);
  constant GIF_BASE_ADDR : unsigned(31 downto 0) := x"08000000";
  constant GIF_MEM_QW    : natural := 512;                -- quadwords of the GIF slave (8 KiB)
  constant MAX_PIX       : natural := MAX_W * 2048;

  function to_sl(b : boolean) return std_logic is
  begin
    if b then return '1'; else return '0'; end if;
  end function;

  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  -- video timer: input and monitor. The mode select is the register bit EXT_VSYNC (variable ext_sel in main).
  signal stall_clk  : natural := 0;                         -- clocks where gs_fbout holds a pixel of gs_pcrtc
  signal ext_vsync  : std_logic := '0';
  signal mon_vs     : natural := 0;                         -- the monitor copy of the VSYNC_COUNT counter

  -- AXI4-Lite master
  signal s_awaddr, s_araddr : std_logic_vector(11 downto 0) := (others => '0');
  signal s_awvalid, s_wvalid, s_bready, s_arvalid, s_rready : std_logic := '0';
  signal s_wdata   : std_logic_vector(31 downto 0) := (others => '0');
  signal s_wstrb   : std_logic_vector(3 downto 0) := "1111";
  signal s_awready, s_wready, s_bvalid, s_arready, s_rvalid : std_logic;
  signal s_bresp, s_rresp : std_logic_vector(1 downto 0);
  signal s_rdata   : std_logic_vector(31 downto 0);

  -- events and core ports
  signal irq, gs_reset : std_logic;
  signal t_vsync, t_signal, t_finish, t_hsint, t_edwint, t_field : std_logic := '0';
  signal t_sig_we : std_logic_vector(1 downto 0) := "00";
  signal t_sig_data, t_sig_mask : std_logic_vector(31 downto 0) := (others => '0');
  signal gif_valid : std_logic;
  signal gif_data : std_logic_vector(127 downto 0);
  signal core_idle : std_logic := '1';
  signal cw_valid, cw_ready, cr_valid, cr_ready, cr_rvalid : std_logic := '0';
  signal cw_addr, cr_addr : std_logic_vector(19 downto 0) := (others => '0');
  signal cw_data : std_logic_vector(31 downto 0) := (others => '0');
  signal cw_be   : std_logic_vector(3 downto 0) := "1111";
  signal h_valid, h_ready, h_we, h_rvalid : std_logic := '0';
  signal h_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal h_data  : std_logic_vector(31 downto 0) := (others => '0');
  signal mem_rdata : std_logic_vector(31 downto 0);
  signal mem_idle : std_logic;
  signal cnt_access, cnt_miss, cnt_wb, cnt_fill : std_logic_vector(31 downto 0);

  -- AXI master 1: GIF ring
  signal g_araddr : std_logic_vector(31 downto 0);
  signal g_arlen : std_logic_vector(7 downto 0);
  signal g_arsize : std_logic_vector(2 downto 0);
  signal g_arburst : std_logic_vector(1 downto 0);
  signal g_arvalid, g_arready : std_logic;
  signal g_arlock : std_logic;
  signal g_arcache, g_arqos : std_logic_vector(3 downto 0);
  signal g_arprot : std_logic_vector(2 downto 0);
  signal g_rdata : std_logic_vector(127 downto 0) := (others => '0');
  signal g_rresp : std_logic_vector(1 downto 0) := "00";
  signal g_rlast, g_rvalid, g_rready : std_logic := '0';

  -- AXI master 2: GS memory
  signal d_araddr, d_awaddr : std_logic_vector(31 downto 0);
  signal d_arlen, d_awlen : std_logic_vector(7 downto 0);
  signal d_arsize, d_awsize : std_logic_vector(2 downto 0);
  signal d_arburst, d_awburst : std_logic_vector(1 downto 0);
  signal d_arvalid, d_arready, d_awvalid, d_awready : std_logic;
  signal d_arlock, d_awlock : std_logic;
  signal d_arcache, d_arqos, d_awcache, d_awqos : std_logic_vector(3 downto 0);
  signal d_arprot, d_awprot : std_logic_vector(2 downto 0);
  signal d_rdata, d_wdata : std_logic_vector(127 downto 0);
  signal d_rresp, d_bresp : std_logic_vector(1 downto 0);
  signal dm_rresp, dm_bresp : std_logic_vector(1 downto 0);   -- response of the memory model
  signal mem_inj_r, mem_inj_b : std_logic := '0';            -- '1': error response (SLVERR) to gs_top
  signal spur : std_logic := '0';                            -- '1': m_rvalid in gs_top forced to '1'
  signal d_rlast, d_rvalid, d_rready, d_wlast, d_wvalid, d_wready, d_bvalid, d_bready : std_logic;
  signal d_wstrb : std_logic_vector(15 downto 0);

  -- AXI master 3: frame buffer
  signal fb_awaddr : std_logic_vector(31 downto 0);
  signal fb_awlen : std_logic_vector(7 downto 0);
  signal fb_awsize : std_logic_vector(2 downto 0);
  signal fb_awburst : std_logic_vector(1 downto 0);
  signal fb_awlock : std_logic;
  signal fb_awcache, fb_awqos : std_logic_vector(3 downto 0);
  signal fb_awprot : std_logic_vector(2 downto 0);
  signal fb_awvalid : std_logic;
  signal fb_awready, fb_wready, fb_bvalid : std_logic := '0';
  signal fb_wdata : std_logic_vector(127 downto 0);
  signal fb_wstrb : std_logic_vector(15 downto 0);
  signal fb_wlast, fb_wvalid, fb_bready : std_logic;
  signal fb_bresp : std_logic_vector(1 downto 0) := "00";

  -- unused outputs
  signal u_smode1, u_srfsh, u_synch1, u_synch2, u_syncv, u_extbuf, u_extdata, u_extwrite : std_logic_vector(63 downto 0);
  signal u_bgcolor, u_busdir, u_siglblid : std_logic_vector(63 downto 0);

  -- frame buffer slave status
  signal fb_open   : natural := 0;
  signal fb_err    : natural := 0;
  signal fb_bursts, fb_beats : natural := 0;
  signal fb_inject : std_logic := '0';
  signal fb_hold_at : natural := 0;                  -- beat number: the response of the burst with this beat waits
  signal fb_release : std_logic := '0';              -- '1': the held response goes out
  signal exp_x0, exp_y0, exp_w, exp_h, exp_back : natural := 0;
  signal exp_on    : std_logic := '0';

  -- GIF slave and sink status
  signal gs_err    : natural := 0;
  signal gs_max_open, gs_bursts : natural := 0;
  signal sink_stall : std_logic := '0';
  signal sink_rdy  : std_logic := '0';
  signal sink_n, sink_err : natural := 0;

  -- monitor of o_gs_reset
  signal gsr_pulses, gsr_wide : natural := 0;

  -- monitor of the GIF idle interrupt
  constant IDLE_SETTLE   : natural := 4;                   -- clocks of gs_top (the value is a rule of the unit)
  constant IDLE_MIN_DIST : natural := IDLE_SETTLE + 2;     -- clocks from the last busy clock to the rise of o_irq
  signal idle_mon_on : std_logic := '0';
  signal idle_rises, idle_early : natural := 0;
  signal idle_min    : natural := natural'high;

  -- protected memory of the frame buffer
  type fbmem_t is protected
    procedure init (n_in : natural);
    procedure setw (i : natural; v : std_logic_vector(31 downto 0));
    impure function getw (i : natural) return std_logic_vector;
  end protected fbmem_t;

  type fbmem_t is protected body
    type arr_t is array (natural range <>) of integer;
    type ptr_t is access arr_t;
    variable p : ptr_t;
    procedure init (n_in : natural) is
    begin
      p := new arr_t(0 to n_in - 1);
      for i in 0 to n_in - 1 loop p(i) := 0; end loop;
    end procedure;
    procedure setw (i : natural; v : std_logic_vector(31 downto 0)) is
    begin
      p(i) := to_integer(signed(v));
    end procedure;
    impure function getw (i : natural) return std_logic_vector is
    begin
      return std_logic_vector(to_signed(p(i), 32));
    end function;
  end protected body fbmem_t;

  shared variable fbm : fbmem_t;

  -- protected memory of the GIF slave (quadwords)
  type gifmem_t is protected
    procedure setq (i : natural; v : std_logic_vector(127 downto 0));
    impure function getq (i : natural) return std_logic_vector;
  end protected gifmem_t;

  type gifmem_t is protected body
    type arr_t is array (0 to GIF_MEM_QW - 1) of std_logic_vector(127 downto 0);
    variable a : arr_t := (others => x"DEADBEEFDEADBEEFDEADBEEFDEADBEEF");
    procedure setq (i : natural; v : std_logic_vector(127 downto 0)) is
    begin
      a(i) := v;
    end procedure;
    impure function getq (i : natural) return std_logic_vector is
    begin
      return a(i);
    end function;
  end protected body gifmem_t;

  shared variable gifm : gifmem_t;

  -- log of the video events. The time of an event is the number of the clock edge in which the
  -- register of gs_vtimer takes the value (the monitor sees it one edge later).
  type vtlog_t is protected
    procedure clear;
    procedure add_vs (t : natural; f : std_logic);
    procedure add_hs (t : natural);
    procedure add_ext (k : natural);
    procedure set_restart (e : natural);
    impure function n_vs return natural;
    impure function n_hs return natural;
    impure function n_ext return natural;
    impure function restart return natural;
    impure function vs_t (i : natural) return natural;
    impure function vs_f (i : natural) return std_logic;
    impure function hs_t (i : natural) return natural;
    impure function ext_k (i : natural) return natural;
  end protected vtlog_t;

  type vtlog_t is protected body
    constant HS_MAX : natural := 4096;
    constant VS_MAX : natural := 64;
    type nat_arr_t is array (natural range <>) of natural;
    variable hs : nat_arr_t(0 to HS_MAX - 1);
    variable vs : nat_arr_t(0 to VS_MAX - 1);
    variable vf : std_logic_vector(0 to VS_MAX - 1);
    variable ex : nat_arr_t(0 to VS_MAX - 1);
    variable nh, nv, ne, rs : natural := 0;
    procedure clear is
    begin
      nh := 0; nv := 0; ne := 0;
    end procedure;
    procedure add_vs (t : natural; f : std_logic) is
    begin
      if nv < VS_MAX then vs(nv) := t; vf(nv) := f; nv := nv + 1; end if;
    end procedure;
    procedure add_hs (t : natural) is
    begin
      if nh < HS_MAX then hs(nh) := t; nh := nh + 1; end if;
    end procedure;
    procedure add_ext (k : natural) is
    begin
      if ne < VS_MAX then ex(ne) := k; ne := ne + 1; end if;
    end procedure;
    procedure set_restart (e : natural) is
    begin
      rs := e;
    end procedure;
    impure function n_vs return natural is begin return nv; end function;
    impure function n_hs return natural is begin return nh; end function;
    impure function n_ext return natural is begin return ne; end function;
    impure function restart return natural is begin return rs; end function;
    impure function vs_t (i : natural) return natural is begin return vs(i); end function;
    impure function vs_f (i : natural) return std_logic is begin return vf(i); end function;
    impure function hs_t (i : natural) return natural is begin return hs(i); end function;
    impure function ext_k (i : natural) return natural is begin return ex(i); end function;
  end protected body vtlog_t;

  shared variable vtlog : vtlog_t;

  -- expected GIF quadword number n
  function qw(n : natural) return std_logic_vector is
  begin
    return pattern(4 * n + 3, 11) & pattern(4 * n + 2, 11) & pattern(4 * n + 1, 11) & pattern(4 * n, 11);
  end function;

  -- Parse a hex number of a text line, starting at position pos (skips blanks)
  procedure next_hex(s : in string; pos : inout integer; v : out unsigned(63 downto 0)) is
    variable acc : unsigned(63 downto 0) := (others => '0');
    variable c   : character;
    variable d   : integer;
  begin
    while pos <= s'high and s(pos) = ' ' loop pos := pos + 1; end loop;
    while pos <= s'high and s(pos) /= ' ' loop
      c := s(pos);
      if c >= '0' and c <= '9' then d := character'pos(c) - character'pos('0');
      elsif c >= 'a' and c <= 'f' then d := character'pos(c) - character'pos('a') + 10;
      elsif c >= 'A' and c <= 'F' then d := character'pos(c) - character'pos('A') + 10;
      else d := 0;
      end if;
      acc := acc(59 downto 0) & to_unsigned(d, 4);
      pos := pos + 1;
    end loop;
    v := acc;
  end procedure;

  function sel_mode(h : boolean) return string is
  begin
    if h then return "host"; else return "direct"; end if;
  end function;

begin

  clk <= not clk after 5 ns;

  ---------------------------------------------------------------------------
  -- unit under test
  ---------------------------------------------------------------------------
  u_dut : entity work.gs_top
    generic map (
      FB_W => FB_W, FB_H => FB_H, STRIDE_BYTES => STRIDE_BYTES, H_REP => H_REP, V_REP => V_REP,
      MAX_W => MAX_W, LINES => LINES, STALL_EN => STALL_EN, SET_BITS => SET_BITS, GS_MEM_BASE => GS_BASE,
      MEM_ONCHIP => MEM_ONCHIP, PC_NU => PC_NU, PC_NBR => PC_NBR, PC_NB => PC_NB, PC_RD_PIPE => PC_RD_PIPE,
      GIF_BURST => GIF_BURST, GIF_FIFO => GIF_FIFO, VT_ENABLE => VT_ENABLE, VT_CLK_HZ => VT_CLK_HZ
    )
    port map (
      clk => clk, rst => rst,
      s_axi_awaddr => s_awaddr, s_axi_awvalid => s_awvalid, s_axi_awready => s_awready,
      s_axi_wdata => s_wdata, s_axi_wstrb => s_wstrb, s_axi_wvalid => s_wvalid, s_axi_wready => s_wready,
      s_axi_bresp => s_bresp, s_axi_bvalid => s_bvalid, s_axi_bready => s_bready,
      s_axi_araddr => s_araddr, s_axi_arvalid => s_arvalid, s_axi_arready => s_arready,
      s_axi_rdata => s_rdata, s_axi_rresp => s_rresp, s_axi_rvalid => s_rvalid, s_axi_rready => s_rready,
      o_irq => irq, o_gs_reset => gs_reset, i_vsync => t_vsync,
      o_gif_valid => gif_valid, i_gif_ready => sink_rdy, o_gif_data => gif_data, i_core_idle => core_idle,
      i_core_signal => t_signal, i_core_finish => t_finish, i_core_sig_we => t_sig_we,
      i_core_sig_data => t_sig_data, i_core_sig_mask => t_sig_mask,
      i_hsint => t_hsint, i_edwint => t_edwint, i_field => t_field,
      i_ext_vsync => ext_vsync,
      i_core_wr_valid => cw_valid, o_core_wr_ready => cw_ready, i_core_wr_addr => cw_addr,
      i_core_wr_data => cw_data, i_core_wr_be => cw_be, i_core_wr_nmask => x"FF",
      i_core_rd_valid => cr_valid, o_core_rd_ready => cr_ready, i_core_rd_addr => cr_addr,
      o_core_rd_rvalid => cr_rvalid,
      i_host_valid => h_valid, o_host_ready => h_ready, i_host_we => h_we, i_host_addr => h_addr,
      i_host_wdata => h_data, i_host_be => "1111", i_host_nmask => x"FF", o_host_rvalid => h_rvalid,
      o_mem_rdata => mem_rdata, o_mem_idle => mem_idle,
      o_cnt_access => cnt_access, o_cnt_miss => cnt_miss, o_cnt_wb => cnt_wb, o_cnt_fill => cnt_fill,
      o_smode1 => u_smode1, o_srfsh => u_srfsh, o_synch1 => u_synch1, o_synch2 => u_synch2,
      o_syncv => u_syncv, o_extbuf => u_extbuf, o_extdata => u_extdata, o_extwrite => u_extwrite,
      o_bgcolor => u_bgcolor, o_busdir => u_busdir, o_siglblid => u_siglblid,
      m_gif_axi_araddr => g_araddr, m_gif_axi_arlen => g_arlen, m_gif_axi_arsize => g_arsize,
      m_gif_axi_arburst => g_arburst, m_gif_axi_arlock => g_arlock, m_gif_axi_arcache => g_arcache,
      m_gif_axi_arprot => g_arprot, m_gif_axi_arqos => g_arqos, m_gif_axi_arvalid => g_arvalid,
      m_gif_axi_arready => g_arready, m_gif_axi_rdata => g_rdata, m_gif_axi_rresp => g_rresp,
      m_gif_axi_rlast => g_rlast, m_gif_axi_rvalid => g_rvalid, m_gif_axi_rready => g_rready,
      m_mem_axi_araddr => d_araddr, m_mem_axi_arlen => d_arlen, m_mem_axi_arsize => d_arsize,
      m_mem_axi_arburst => d_arburst, m_mem_axi_arlock => d_arlock, m_mem_axi_arcache => d_arcache,
      m_mem_axi_arprot => d_arprot, m_mem_axi_arqos => d_arqos, m_mem_axi_arvalid => d_arvalid,
      m_mem_axi_arready => d_arready, m_mem_axi_rdata => d_rdata, m_mem_axi_rresp => d_rresp,
      m_mem_axi_rlast => d_rlast, m_mem_axi_rvalid => d_rvalid, m_mem_axi_rready => d_rready,
      m_mem_axi_awaddr => d_awaddr, m_mem_axi_awlen => d_awlen, m_mem_axi_awsize => d_awsize,
      m_mem_axi_awburst => d_awburst, m_mem_axi_awlock => d_awlock, m_mem_axi_awcache => d_awcache,
      m_mem_axi_awprot => d_awprot, m_mem_axi_awqos => d_awqos, m_mem_axi_awvalid => d_awvalid,
      m_mem_axi_awready => d_awready, m_mem_axi_wdata => d_wdata, m_mem_axi_wstrb => d_wstrb,
      m_mem_axi_wlast => d_wlast, m_mem_axi_wvalid => d_wvalid, m_mem_axi_wready => d_wready,
      m_mem_axi_bresp => d_bresp, m_mem_axi_bvalid => d_bvalid, m_mem_axi_bready => d_bready,
      m_fb_axi_awaddr => fb_awaddr, m_fb_axi_awlen => fb_awlen, m_fb_axi_awsize => fb_awsize,
      m_fb_axi_awburst => fb_awburst, m_fb_axi_awlock => fb_awlock, m_fb_axi_awcache => fb_awcache,
      m_fb_axi_awprot => fb_awprot, m_fb_axi_awqos => fb_awqos, m_fb_axi_awvalid => fb_awvalid,
      m_fb_axi_awready => fb_awready, m_fb_axi_wdata => fb_wdata, m_fb_axi_wstrb => fb_wstrb,
      m_fb_axi_wlast => fb_wlast, m_fb_axi_wvalid => fb_wvalid, m_fb_axi_wready => fb_wready,
      m_fb_axi_bresp => fb_bresp, m_fb_axi_bvalid => fb_bvalid, m_fb_axi_bready => fb_bready
    );

  u_ddr : entity work.axi_mem_model
    generic map (SEED => SEED, MAX_LAT => MAX_LAT, GAP_PCT => GAP_PCT, C_BASE => GS_BASE)
    port map (
      clk => clk,
      i_axi_araddr => d_araddr, i_axi_arlen => d_arlen, i_axi_arsize => d_arsize,
      i_axi_arburst => d_arburst, i_axi_arvalid => d_arvalid, o_axi_arready => d_arready,
      o_axi_rdata => d_rdata, o_axi_rresp => dm_rresp, o_axi_rlast => d_rlast,
      o_axi_rvalid => d_rvalid, i_axi_rready => d_rready,
      i_axi_awaddr => d_awaddr, i_axi_awlen => d_awlen, i_axi_awsize => d_awsize,
      i_axi_awburst => d_awburst, i_axi_awvalid => d_awvalid, o_axi_awready => d_awready,
      i_axi_wdata => d_wdata, i_axi_wstrb => d_wstrb, i_axi_wlast => d_wlast,
      i_axi_wvalid => d_wvalid, o_axi_wready => d_wready,
      o_axi_bresp => dm_bresp, o_axi_bvalid => d_bvalid, i_axi_bready => d_bready
    );

  -- error injection: the response codes to gs_top (the model always gives OKAY)
  d_rresp <= "10" when mem_inj_r = '1' else dm_rresp;
  d_bresp <= "10" when mem_inj_b = '1' else dm_bresp;

  -- a response of gs_mem without a read: the signal between gs_mem and gs_memarb is forced to '1' while
  -- spur = '1'. gs_memarb sets o_err if no read is in flight. gs_mem does not see this signal.
  p_spur : process
    alias m_rvalid_a is <<signal .gs_top_tb.u_dut.m_rvalid : std_logic>>;
  begin
    wait on spur;
    if spur = '1' then
      m_rvalid_a <= force '1';
    else
      m_rvalid_a <= release;
    end if;
  end process p_spur;

  ---------------------------------------------------------------------------
  -- ties that the top level must give
  ---------------------------------------------------------------------------
  p_ties : process (clk)
  begin
    if rising_edge(clk) then
      assert g_arlock = '0' and g_arcache = "0011" and g_arprot = "000" and g_arqos = "0000"
        report "FAIL gs_top: ties of the GIF AXI port" severity failure;
      assert d_arlock = '0' and d_arcache = "0011" and d_arprot = "000" and d_arqos = "0000"
         and d_awlock = '0' and d_awcache = "0011" and d_awprot = "000" and d_awqos = "0000"
        report "FAIL gs_top: ties of the GS memory AXI port" severity failure;
      assert fb_awlock = '0' and fb_awcache = "0011" and fb_awprot = "000" and fb_awqos = "0000"
        report "FAIL gs_top: ties of the frame buffer AXI port" severity failure;
    end if;
  end process p_ties;

  ---------------------------------------------------------------------------
  -- stall of the display chain: o_ready of gs_fbout must drive i_ready of gs_pcrtc, and o_ready must stay '1'
  -- without STALL_EN. The process counts the clocks where gs_pcrtc has a pixel and gs_fbout holds it.
  ---------------------------------------------------------------------------
  p_stall : process (clk)
    alias fb_ready_a is <<signal .gs_top_tb.u_dut.fb_ready : std_logic>>;
    alias pc_ready_a is <<signal .gs_top_tb.u_dut.u_pcrtc.i_ready : std_logic>>;
    alias px_valid_a is <<signal .gs_top_tb.u_dut.px_valid : std_logic>>;
    alias fb_stall_a is <<constant .gs_top_tb.u_dut.u_fbout.STALL_EN : boolean>>;
  begin
    if rising_edge(clk) then
      assert fb_stall_a = STALL_EN
        report "FAIL gs_top: STALL_EN of gs_fbout is not the generic of gs_top" severity failure;
      assert pc_ready_a = fb_ready_a
        report "FAIL gs_top: i_ready of gs_pcrtc is not o_ready of gs_fbout" severity failure;
      assert STALL_EN or fb_ready_a = '1'
        report "FAIL gs_top: o_ready of gs_fbout is low with STALL_EN = false" severity failure;
      if px_valid_a = '1' and fb_ready_a = '0' then stall_clk <= stall_clk + 1; end if;
    end if;
  end process p_stall;

  ---------------------------------------------------------------------------
  -- monitor of o_gs_reset: each pulse is one clock wide
  ---------------------------------------------------------------------------
  p_gsr : process (clk)
    variable prev : std_logic := '0';
  begin
    if rising_edge(clk) then
      if gs_reset = '1' and prev = '0' then gsr_pulses <= gsr_pulses + 1; end if;
      if gs_reset = '1' and prev = '1' then gsr_wide <= gsr_wide + 1; end if;
      prev := gs_reset;
    end if;
  end process p_gsr;

  ---------------------------------------------------------------------------
  -- monitor of the video events (ev_vsync, ev_hsint, ev_field in gs_top), always active
  ---------------------------------------------------------------------------
  p_vt_mon : process (clk)
    -- external names: the video events inside gs_top (the instance u_dut must be elaborated first)
    alias ev_vsync_a is <<signal .gs_top_tb.u_dut.ev_vsync : std_logic>>;
    alias ev_hsint_a is <<signal .gs_top_tb.u_dut.ev_hsint : std_logic>>;
    alias ev_field_a is <<signal .gs_top_tb.u_dut.ev_field : std_logic>>;
    -- the register bit EXT_VSYNC (DISP_CTRL bit 4): the mode select of gs_vtimer
    alias sel_a is <<signal .gs_top_tb.u_dut.r_disp_ext_vsync : std_logic>>;
    variable e      : natural := 0;
    variable first  : boolean := true;
    variable sel_q  : std_logic := '0';
    variable ext_q  : std_logic := '0';
  begin
    if rising_edge(clk) then
      e := e + 1;
      -- the same rule as the counter in gs_top
      if rst = '1' then
        mon_vs <= 0;
      elsif ev_vsync_a = '1' then
        mon_vs <= mon_vs + 1;
      end if;
      if ev_vsync_a = '1' then vtlog.add_vs(e - 1, ev_field_a); end if;
      if ev_hsint_a = '1' then vtlog.add_hs(e - 1); end if;
      -- a change of the mode select restarts gs_vtimer in this clock edge
      if not first and sel_a /= sel_q then vtlog.set_restart(e); end if;
      -- the first clock edge that sees the input at '1'
      if ext_vsync = '1' and ext_q = '0' then vtlog.add_ext(e); end if;
      ext_q := ext_vsync;
      sel_q := sel_a;
      first := false;
    end if;
  end process p_vt_mon;

  ---------------------------------------------------------------------------
  -- monitor of the GIF idle interrupt (o_irq with IRQ_ENABLE bit 1). The rule of gs_top: the idle value
  -- is '1' only after IDLE_SETTLE clocks with an empty ring and an idle core. The core takes the last
  -- quadword in one clock edge and is busy after it (CORE_BUSY clocks). The monitor logs the distance from the
  -- last clock edge with a quadword or a busy core to each rise of o_irq. A rise that is too early is an error.
  ---------------------------------------------------------------------------
  p_idle_mon : process (clk)
    variable e, q_edge : natural := 0;
    variable irq_q     : std_logic := '0';
    variable dist      : natural;
  begin
    if rising_edge(clk) then
      e := e + 1;
      if idle_mon_on = '1' and irq = '1' and irq_q = '0' then
        dist := e - q_edge;
        idle_rises <= idle_rises + 1;
        if dist < IDLE_MIN_DIST then idle_early <= idle_early + 1; end if;
        if dist < idle_min then idle_min <= dist; end if;
      end if;
      if (gif_valid = '1' and sink_rdy = '1') or core_idle = '0' then q_edge := e; end if;
      irq_q := irq;
    end if;
  end process p_idle_mon;

  ---------------------------------------------------------------------------
  -- random ready of the sink (the core)
  ---------------------------------------------------------------------------
  p_rdy : process
    variable s1 : positive := SEED + 31;
    variable s2 : positive := 5;
    variable u  : real;
  begin
    wait until rising_edge(clk);
    uniform(s1, s2, u);
    if sink_stall = '1' or u * 100.0 < real(SINK_GAP_PCT) then sink_rdy <= '0'; else sink_rdy <= '1'; end if;
  end process p_rdy;

  ---------------------------------------------------------------------------
  -- sink: takes the GIF quadwords, checks data, order and hold, drives core_idle
  ---------------------------------------------------------------------------
  p_sink : process
    variable n      : natural := 0;
    variable errs   : natural := 0;
    variable busy   : natural := 0;
    variable held   : boolean := false;
    variable held_d : std_logic_vector(127 downto 0);
    variable m      : line;
  begin
    wait until rising_edge(clk);
    -- values before the edge
    if held and gif_valid = '1' and gif_data /= held_d then
      errs := errs + 1;
      if errs <= 10 then
        write(m, string'("ERROR sink: data changed while the core was not ready"));
        writeline(output, m);
      end if;
    end if;
    held := false;
    if gif_valid = '1' and sink_rdy = '1' then
      if gif_data /= qw(n) then
        errs := errs + 1;
        if errs <= 10 then
          write(m, string'("ERROR sink: quadword ") & integer'image(n) & string'(" is ") & to_hstring(gif_data) &
                string'(" expected ") & to_hstring(qw(n)));
          writeline(output, m);
        end if;
      end if;
      n := n + 1;
      busy := CORE_BUSY;
    else
      if gif_valid = '1' then
        held := true;
        held_d := gif_data;
      end if;
      if busy > 0 then busy := busy - 1; end if;
    end if;
    if busy = 0 then core_idle <= '1'; else core_idle <= '0'; end if;
    sink_n   <= n;
    sink_err <= errs;
  end process p_sink;

  ---------------------------------------------------------------------------
  -- AXI4 read slave of the GIF ring
  ---------------------------------------------------------------------------
  p_gif : process
    constant QD : natural := 4;
    type qa_t is array (0 to QD - 1) of unsigned(31 downto 0);
    type ql_t is array (0 to QD - 1) of natural;
    variable q_a    : qa_t;
    variable q_l, q_t : ql_t;
    variable q_h, q_n : natural := 0;
    variable beat   : natural := 0;
    variable now_c  : natural := 0;
    variable offer  : boolean := false;
    variable s1     : positive := SEED + 701;
    variable s2     : positive := 17;
    variable u      : real;
    variable off    : unsigned(31 downto 0);
    variable len    : natural;
    variable errs, nbur, mx : natural := 0;
    variable m      : line;

    procedure verr(msg : string) is
    begin
      errs := errs + 1;
      if errs <= 10 then
        write(m, string'("ERROR GIF slave: ") & msg);
        writeline(output, m);
      end if;
    end procedure;
  begin
    g_arready <= '0';
    g_rvalid  <= '0';
    g_rlast   <= '0';
    loop
      wait until rising_edge(clk);
      now_c := now_c + 1;
      -- read address handshake (values before the edge)
      if g_arvalid = '1' and g_arready = '1' then
        len := to_integer(unsigned(g_arlen)) + 1;
        if g_arburst /= "01" then verr("burst is not INCR"); end if;
        if g_arsize /= "100" then verr("size is not 16 bytes"); end if;
        if to_integer(unsigned(g_araddr(11 downto 0))) + len * 16 > 4096 then verr("burst crosses 4 KiB"); end if;
        if g_araddr(3 downto 0) /= "0000" then verr("address is not aligned"); end if;
        if unsigned(g_araddr) < GIF_BASE_ADDR or
           unsigned(g_araddr) - GIF_BASE_ADDR + to_unsigned(len * 16, 32) > to_unsigned(GIF_MEM_QW * 16, 32) then
          verr("burst outside the memory");
          off := (others => '0');
        else
          off := unsigned(g_araddr) - GIF_BASE_ADDR;
        end if;
        q_a((q_h + q_n) mod QD) := off;
        q_l((q_h + q_n) mod QD) := len;
        uniform(s1, s2, u);
        q_t((q_h + q_n) mod QD) := now_c + natural(floor(u * real(GIF_LAT + 1)));
        q_n := q_n + 1;
        nbur := nbur + 1;
        if q_n > mx then mx := q_n; end if;
      end if;
      -- read data handshake
      if offer and g_rready = '1' then
        offer := false;
        if beat = q_l(q_h) - 1 then
          beat := 0;
          q_h := (q_h + 1) mod QD;
          q_n := q_n - 1;
        else
          beat := beat + 1;
        end if;
      end if;
      -- outputs for the next clock
      uniform(s1, s2, u);
      if q_n < QD and u * 100.0 >= real(GIF_GAP_PCT) then g_arready <= '1'; else g_arready <= '0'; end if;
      if not offer and q_n > 0 and q_t(q_h) <= now_c then
        uniform(s1, s2, u);
        if u * 100.0 >= real(GIF_GAP_PCT) then
          g_rdata  <= gifm.getq(to_integer(q_a(q_h)(31 downto 4)) + beat);
          g_rresp  <= "00";
          if beat = q_l(q_h) - 1 then g_rlast <= '1'; else g_rlast <= '0'; end if;
          g_rvalid <= '1';
          offer := true;
        end if;
      end if;
      if not offer then
        g_rvalid <= '0';
        g_rlast  <= '0';
      end if;
      gs_err      <= errs;
      gs_bursts   <= nbur;
      gs_max_open <= mx;
    end loop;
  end process p_gif;

  ---------------------------------------------------------------------------
  -- AXI4 write slave of the frame buffer (checks the area of each write)
  ---------------------------------------------------------------------------
  p_fb : process
    constant QD : natural := 8;
    type qa_t is array (0 to QD - 1) of unsigned(31 downto 0);
    type ql_t is array (0 to QD - 1) of natural;
    variable aq_a   : qa_t;
    variable aq_l   : ql_t;
    variable aq_h, aq_n : natural := 0;
    variable bq_d   : ql_t;
    variable bq_h, bq_n : natural := 0;
    variable now_c  : natural := 0;
    variable beat   : natural := 0;
    variable bv     : boolean := false;
    variable hold_b : boolean := false;               -- the last response of a frame waits for fb_release
    variable s1     : positive := SEED + 211;
    variable s2     : positive := 9;
    variable u      : real;
    variable addr   : unsigned(31 downto 0);
    variable len    : natural;
    variable wa     : natural;
    variable off, row, col, bufi : natural;
    variable wv     : std_logic_vector(31 downto 0);
    variable errs   : natural := 0;
    variable nbur, nbeat : natural := 0;
    variable m      : line;

    procedure verr(msg : string) is
    begin
      errs := errs + 1;
      if errs <= 10 then
        write(m, string'("ERROR fb slave: ") & msg);
        writeline(output, m);
      end if;
    end procedure;
  begin
    fb_awready <= '0';
    fb_wready  <= '0';
    fb_bvalid  <= '0';
    fb_bresp   <= "00";
    fbm.init(2 * (BUF_BYTES / 4));
    loop
      wait until rising_edge(clk);
      now_c := now_c + 1;
      -- handshakes (values before the edge)
      if fb_awvalid = '1' and fb_awready = '1' then
        len := to_integer(unsigned(fb_awlen)) + 1;
        if fb_awburst /= "01" then verr("burst is not INCR"); end if;
        if fb_awsize /= "100" then verr("size is not 16 bytes"); end if;
        if to_integer(unsigned(fb_awaddr(11 downto 0))) + len * 16 > 4096 then verr("burst crosses 4 KiB"); end if;
        if fb_awaddr(3 downto 0) /= "0000" then verr("address is not aligned"); end if;
        if unsigned(fb_awaddr) < FB_ADDR0 or
           unsigned(fb_awaddr) - FB_ADDR0 + to_unsigned(len * 16, 32) > to_unsigned(2 * BUF_BYTES, 32) then
          verr("burst is outside the two buffers");
          addr := (others => '0');
        else
          addr := unsigned(fb_awaddr) - FB_ADDR0;
        end if;
        aq_a((aq_h + aq_n) mod QD) := addr;
        aq_l((aq_h + aq_n) mod QD) := len;
        aq_n := aq_n + 1;
        nbur := nbur + 1;
      end if;
      if fb_wvalid = '1' and fb_wready = '1' then
        if aq_n = 0 then
          verr("W beat without a burst");
        else
          addr := aq_a(aq_h);
          len  := aq_l(aq_h);
          wa   := to_integer(addr) + 16 * beat;
          if wa + 16 <= 2 * BUF_BYTES then
            for k in 0 to 3 loop
              if fb_wstrb(4 * k + 3 downto 4 * k) /= "0000" then
                off  := (wa + 4 * k) mod BUF_BYTES;
                bufi := (wa + 4 * k) / BUF_BYTES;
                row  := off / STRIDE_BYTES;
                col  := (off mod STRIDE_BYTES) / 4;
                if exp_on = '0' then
                  verr("write without a frame");
                elsif bufi /= exp_back or row < exp_y0 or row >= exp_y0 + exp_h
                      or col < exp_x0 or col >= exp_x0 + exp_w then
                  verr("write outside the picture: buffer " & integer'image(bufi) & " row " &
                       integer'image(row) & " column " & integer'image(col));
                end if;
                if fb_wstrb(4 * k + 3 downto 4 * k) /= "1111" then verr("partial strobe in a word"); end if;
                wv := fb_wdata(32 * k + 31 downto 32 * k);
                fbm.setw((wa + 4 * k) / 4, wv);
              end if;
            end loop;
          end if;
          nbeat := nbeat + 1;
          if fb_hold_at /= 0 and nbeat = fb_hold_at then hold_b := true; end if;
          if (fb_wlast = '1') /= (beat = len - 1) then verr("WLAST wrong"); end if;
          if beat = len - 1 then
            beat := 0;
            aq_h := (aq_h + 1) mod QD;
            aq_n := aq_n - 1;
            uniform(s1, s2, u);
            bq_d((bq_h + bq_n) mod QD) := now_c + natural(floor(u * real(FB_LAT + 1)));
            bq_n := bq_n + 1;
          else
            beat := beat + 1;
          end if;
        end if;
      end if;
      if fb_bvalid = '1' and fb_bready = '1' then
        bv := false;
        if hold_b and bq_n = 1 then hold_b := false; end if;
        bq_h := (bq_h + 1) mod QD;
        bq_n := bq_n - 1;
      end if;
      -- outputs for the next clock
      uniform(s1, s2, u);
      if aq_n + bq_n < QD - 1 and u * 100.0 >= real(FB_GAP_PCT) then fb_awready <= '1'; else fb_awready <= '0'; end if;
      uniform(s1, s2, u);
      if aq_n > 0 and bq_n < QD - 1 and u * 100.0 >= real(FB_GAP_PCT) then fb_wready <= '1'; else fb_wready <= '0'; end if;
      if not bv and bq_n > 0 and bq_d(bq_h) <= now_c and not (hold_b and bq_n = 1 and fb_release = '0') then
        fb_bvalid <= '1';
        if fb_inject = '1' then fb_bresp <= "10"; else fb_bresp <= "00"; end if;
        bv := true;
      else
        if not bv then fb_bvalid <= '0'; end if;
      end if;
      fb_open   <= aq_n + bq_n;
      fb_err    <= errs;
      fb_bursts <= nbur;
      fb_beats  <= nbeat;
    end loop;
  end process p_fb;

  ---------------------------------------------------------------------------
  -- main process: the driver and all checks
  ---------------------------------------------------------------------------
  main : process
    file f : text open read_mode is VECTORS;
    type int_arr_t is array (natural range <>) of integer;
    type int_ptr_t is access int_arr_t;
    type bool_ptr_t is access boolean_vector;
    variable mem    : int_ptr_t := new int_arr_t(0 to MEM_WORDS - 1);
    variable newf   : bool_ptr_t := new boolean_vector(0 to MEM_WORDS - 1);
    variable pix    : int_ptr_t := new int_arr_t(0 to MAX_PIX - 1);
    variable old_l  : int_ptr_t := new int_arr_t(0 to MEM_WORDS - 1);
    variable new_l  : int_ptr_t := new int_arr_t(0 to MEM_WORDS - 1);
    variable nold, nnew : natural := 0;
    variable l      : line;
    variable pos    : integer;
    variable v, a, d : unsigned(63 downto 0);
    variable pmode, smode2, fb1, fb2, d1, d2 : std_logic_vector(63 downto 0);
    variable e_tv, e_pal, e_active : std_logic;
    variable e_w, e_h, nwords : natural;
    variable idx : natural := 0;
    variable sel, host, auto : boolean;
    variable frames, inactive, skipped, hostf, autof, dropf, pixels : natural := 0;
    variable clocks : natural := 0;
    variable host_words : natural := 0;
    variable front_i : natural := 1;
    variable fcnt_exp, drop_exp, vs_exp : natural := 0;
    variable drop_done : boolean := false;
    variable start_c, beats0 : natural;
    variable nchk, nerr : natural := 0;
    variable s1     : positive := SEED + 901;
    variable s2     : positive := 23;
    variable u      : real;
    -- the busy flags of gs_pcrtc and gs_fbout inside gs_top (the instance u_dut must be elaborated first)
    alias pc_busy_a is <<signal .gs_top_tb.u_dut.pc_busy : std_logic>>;
    alias fb_busy_a is <<signal .gs_top_tb.u_dut.fb_busy : std_logic>>;
    variable ext_sel : std_logic := '0';                  -- DISP_CTRL bit 4 (EXT_VSYNC) of the driver
    variable split_done : boolean := false;
    variable n_split : natural := 0;
    variable n_pc_only : natural := 0;                    -- DISP_STATUS reads with gs_pcrtc busy and gs_fbout idle
    variable pb0, fbb0 : std_logic;

    procedure tick(n : natural := 1) is
    begin
      for i in 1 to n loop
        wait until rising_edge(clk);
        clocks := clocks + 1;
      end loop;
    end procedure;

    procedure say(msg : string) is
      variable ml : line;
    begin
      write(ml, msg);
      writeline(output, ml);
    end procedure;

    -- one check
    procedure chk(c : boolean; msg : string) is
    begin
      nchk := nchk + 1;
      if not c then
        nerr := nerr + 1;
        if nerr <= 30 then say("ERROR: " & msg); end if;
      end if;
    end procedure;

    -- one error of an aggregated check
    procedure bad(msg : string) is
    begin
      nerr := nerr + 1;
      if nerr <= 30 then say("ERROR: " & msg); end if;
    end procedure;

    impure function urand(n : natural) return natural is
    begin
      uniform(s1, s2, u);
      return natural(floor(u * real(n))) mod n;
    end function;

    -------------------------------------------------------------------------
    -- AXI4-Lite master
    -------------------------------------------------------------------------
    procedure wr(off : natural; dd : std_logic_vector(31 downto 0)) is
      variable aw_d, w_d : boolean := false;
      variable t : natural := 0;
    begin
      s_awaddr  <= std_logic_vector(to_unsigned(off, 12));
      s_wdata   <= dd;
      s_awvalid <= '1';
      s_wvalid  <= '1';
      loop
        tick;
        if not aw_d and s_awready = '1' then aw_d := true; s_awvalid <= '0'; end if;
        if not w_d and s_wready = '1' then w_d := true; s_wvalid <= '0'; end if;
        exit when aw_d and w_d;
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite write timeout" severity failure;
      end loop;
      s_bready <= '1';
      t := 0;
      loop
        tick;
        exit when s_bvalid = '1';
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite write response timeout" severity failure;
      end loop;
      chk(s_bresp = "00", "BRESP of a write is not OKAY");
      s_bready <= '0';
    end procedure;

    procedure wr64(off : natural; dd : std_logic_vector(63 downto 0)) is
    begin
      wr(off, dd(31 downto 0));
      wr(off + 4, dd(63 downto 32));
    end procedure;

    -- DISP_CTRL write of the driver: bits 0 to 3 from dv, bit 4 (EXT_VSYNC) from the variable ext_sel
    procedure wr_dc(dv : std_logic_vector(31 downto 0)) is
      variable w : std_logic_vector(31 downto 0) := dv;
    begin
      w(4) := ext_sel;
      wr(C_OFF_DISP_CTRL, w);
    end procedure;

    procedure rd(off : natural; dd : out std_logic_vector(31 downto 0)) is
      variable t : natural := 0;
    begin
      s_araddr  <= std_logic_vector(to_unsigned(off, 12));
      s_arvalid <= '1';
      loop
        tick;
        exit when s_arready = '1';
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite read address timeout" severity failure;
      end loop;
      s_arvalid <= '0';
      s_rready  <= '1';
      t := 0;
      loop
        tick;
        exit when s_rvalid = '1';
        t := t + 1;
        assert t < 1000 report "FAIL AXI-Lite read data timeout" severity failure;
      end loop;
      dd := s_rdata;
      chk(s_rresp = "00", "RRESP of a read is not OKAY");
      s_rready <= '0';
    end procedure;

    procedure rd_eq(off : natural; e : std_logic_vector(31 downto 0); msg : string) is
      variable x : std_logic_vector(31 downto 0);
    begin
      rd(off, x);
      chk(x = e, msg & ": read " & to_hstring(x) & " expected " & to_hstring(e));
    end procedure;

    procedure pulse(signal s : out std_logic) is
    begin
      s <= '1';
      tick;
      s <= '0';
    end procedure;

    -- wait until the GS memory and the frame buffer slave are quiet
    procedure wait_quiet is
      variable n : natural := 0;
      variable t : natural := 0;
    begin
      loop
        tick;
        if mem_idle = '1' and fb_open = 0 and h_valid = '0' and cw_valid = '0' and cr_valid = '0' then
          n := n + 1;
        else
          n := 0;
        end if;
        exit when n >= 8;
        t := t + 1;
        assert t < 400000 report "FAIL units do not become quiet" severity failure;
      end loop;
    end procedure;

    -- write one word through the host port (client 3 of gs_memarb)
    procedure host_write(wa : natural; wd : integer) is
      variable t : natural := 0;
    begin
      h_we    <= '1';
      h_addr  <= std_logic_vector(to_unsigned(wa, 20));
      h_data  <= std_logic_vector(to_signed(wd, 32));
      h_valid <= '1';
      loop
        tick;
        exit when h_ready = '1';
        t := t + 1;
        assert t < 100000 report "FAIL host write timeout" severity failure;
      end loop;
      host_words := host_words + 1;
    end procedure;

    -- read one word through the host port
    procedure host_read(ra : natural; rdd : out std_logic_vector(31 downto 0)) is
      variable t : natural := 0;
    begin
      h_we    <= '0';
      h_addr  <= std_logic_vector(to_unsigned(ra, 20));
      h_valid <= '1';
      loop
        tick;
        exit when h_ready = '1';
        t := t + 1;
        assert t < 100000 report "FAIL host read timeout" severity failure;
      end loop;
      h_valid <= '0';
      t := 0;
      loop
        tick;
        exit when h_rvalid = '1';
        t := t + 1;
        assert t < 100000 report "FAIL host read response timeout" severity failure;
      end loop;
      rdd := mem_rdata;
    end procedure;

    -- poll DISP_STATUS until the display chain is not busy
    procedure wait_disp_idle is
      variable x : std_logic_vector(31 downto 0);
      variable t : natural := 0;
    begin
      loop
        rd(C_OFF_DISP_STATUS, x);
        exit when x(0) = '0';
        t := t + 1;
        assert t < 20000 report "FAIL the display chain stays busy" severity failure;
        tick(5);
      end loop;
    end procedure;

    -- flush by register: MEM_CTRL, poll MEM_STATUS, W1C of FLUSH_DONE
    procedure flush_by_register is
      variable x : std_logic_vector(31 downto 0);
      variable t : natural := 0;
    begin
      wr(C_OFF_MEM_CTRL, x"00000001");
      loop
        rd(C_OFF_MEM_STATUS, x);
        exit when x(2) = '1';
        t := t + 1;
        assert t < 20000 report "FAIL no flush done in MEM_STATUS" severity failure;
        tick(10);
      end loop;
      chk(x(0) = '0', "FLUSH_BUSY is still 1 at FLUSH_DONE");
      chk(x(1) = '0', "MEM_STATUS error bit");
      wr(C_OFF_MEM_STATUS, x"00000004");
      rd(C_OFF_MEM_STATUS, x);
      chk(x(2) = '0', "FLUSH_DONE is not cleared by W1C");
    end procedure;

    procedure compare_fb(front : natural; w : natural; h : natural) is
      variable wfull, hfull, offx, offy, nout, rows, nbad, widx : natural;
      variable e : std_logic_vector(31 downto 0);
      variable g : std_logic_vector(31 downto 0);
    begin
      wfull := w * H_REP; hfull := h * V_REP;
      if wfull >= FB_W then offx := 0; nout := FB_W; else offx := ((FB_W - wfull) / 2 / 4) * 4; nout := wfull; end if;
      if hfull >= FB_H then offy := 0; rows := FB_H; else offy := (FB_H - hfull) / 2; rows := hfull; end if;
      nbad := 0;
      for y in 0 to rows - 1 loop
        for x in 0 to nout - 1 loop
          widx := front * (BUF_BYTES / 4) + (offy + y) * (STRIDE_BYTES / 4) + offx + x;
          e := x"FF" & std_logic_vector(to_unsigned(pix((y / V_REP) * w + (x / H_REP)), 24));
          g := fbm.getw(widx);
          if g /= e then
            nbad := nbad + 1;
            if nbad <= 3 then
              bad("frame " & integer'image(idx) & " buffer pixel " & integer'image(x) & "," & integer'image(y) &
                  " is " & to_hstring(g) & " expected " & to_hstring(e));
            end if;
          end if;
        end loop;
      end loop;
      nchk := nchk + rows * nout;
      if nbad > 3 then bad(integer'image(nbad) & " wrong buffer pixels in total"); end if;
    end procedure;

    -- GIF session: ring at byte offset ring_off of the GIF memory, ring_bytes long, nq quadwords
    procedure gif_setup(ring_off : natural; ring_bytes : natural) is
    begin
      wr(C_OFF_GIF_BASE, std_logic_vector(GIF_BASE_ADDR + to_unsigned(ring_off, 32)));
      wr(C_OFF_GIF_SIZE, std_logic_vector(to_unsigned(ring_bytes, 32)));
      wr(C_OFF_GIF_WR_PTR, x"00000000");
      wr(C_OFF_GIF_CTRL, x"00000001");
    end procedure;

    -- driver: write nq quadwords with the numbers first .. first + nq - 1, update the write pointer
    procedure gif_send(ring_off : natural; ring_bytes : natural; first : natural; nq : natural; wp : inout natural) is
      variable rq    : natural := ring_bytes / 16;
      variable sent  : natural := 0;
      variable rp, free, chunk : natural;
      variable x     : std_logic_vector(31 downto 0);
      variable guard : natural := 0;
    begin
      while sent < nq loop
        rd(C_OFF_GIF_RD_PTR, x);
        rp := to_integer(unsigned(x)) / 16;
        free := (rp + rq - wp - 1) mod rq;
        chunk := 1 + urand(10);
        if chunk > free then chunk := free; end if;
        if chunk > nq - sent then chunk := nq - sent; end if;
        if chunk > 0 then
          for i in 0 to chunk - 1 loop
            gifm.setq(ring_off / 16 + ((wp + i) mod rq), qw(first + sent + i));
          end loop;
          wp := (wp + chunk) mod rq;
          wr(C_OFF_GIF_WR_PTR, std_logic_vector(to_unsigned(wp * 16, 32)));
          sent := sent + chunk;
        end if;
        tick(urand(30));
        guard := guard + 1;
        assert guard < 100000 report "FAIL GIF driver does not move" severity failure;
      end loop;
    end procedure;

    -- wait until the sink has taken target quadwords
    procedure wait_sink(target : natural) is
      variable t : natural := 0;
    begin
      while sink_n < target loop
        tick;
        t := t + 1;
        assert t < 200000 report "FAIL the sink does not get all GIF quadwords, got " & integer'image(sink_n) &
                                 " expected " & integer'image(target) severity failure;
      end loop;
    end procedure;

    -- poll GIF_STATUS until the idle bit is 1
    procedure wait_gif_idle is
      variable x : std_logic_vector(31 downto 0);
      variable t : natural := 0;
    begin
      loop
        rd(C_OFF_GIF_STATUS, x);
        exit when x(0) = '1';
        t := t + 1;
        assert t < 2000 report "FAIL GIF_STATUS idle does not become 1" severity failure;
        tick(2);
      end loop;
    end procedure;

    ---------------------------------------------------------------------------
    -- video timer: helpers (VT_ENABLE)
    ---------------------------------------------------------------------------
    -- clocks of n lines at the line rate: ceil(n * clocks of a line), exact integer arithmetic
    -- NTSC: 143 * CLK_HZ / 2250000 clocks of a line (15750000 / 1001 Hz), PAL: CLK_HZ / 15625
    function line_clk(n : natural; pal : boolean) return natural is
      variable na, nb : unsigned(63 downto 0);
    begin
      na := resize(to_unsigned(n, 64) * to_unsigned(VT_CLK_HZ, 64), 64);
      if pal then
        nb := to_unsigned(15625, 64);
      else
        na := resize(na * to_unsigned(143, 64), 64);
        nb := to_unsigned(2250000, 64);
      end if;
      return to_integer((na + nb - 1) / nb);
    end function;

    -- lines of a field (the field value is the value of FIELD in this field)
    function fld_lines(pal, intl, fld : std_logic) return natural is
    begin
      if intl = '0' then
        if pal = '1' then return 313; else return 263; end if;
      elsif pal = '1' then
        if fld = '0' then return 313; else return 312; end if;
      elsif fld = '0' then
        return 263;
      else
        return 262;
      end if;
    end function;

    function mode_name(pal, intl : std_logic) return string is
    begin
      if pal = '1' and intl = '1' then return "PAL INT=1";
      elsif pal = '1' then return "PAL INT=0";
      elsif intl = '1' then return "NTSC INT=1";
      else return "NTSC INT=0";
      end if;
    end function;

    -- a pulse on the asynchronous input i_ext_vsync: w clocks long, starts o1 ps after a clock edge
    procedure ext_pulse(w : natural; o1 : natural) is
    begin
      tick;
      ext_vsync <= transport '1' after o1 * 1 ps;
      ext_vsync <= transport '0' after o1 * 1 ps + w * 10 ns;
      tick(w + 1);
    end procedure;

    -- read VSYNC_COUNT. The value is between the counts of the monitor before and after the read.
    procedure rd_vcnt(msg : string) is
      variable lo, hi : natural;
      variable x      : std_logic_vector(31 downto 0);
    begin
      lo := mon_vs;
      rd(C_OFF_VSYNC_COUNT, x);
      hi := mon_vs;
      chk(unsigned(x) >= lo and unsigned(x) <= hi,
          msg & ": VSYNC_COUNT " & integer'image(to_integer(unsigned(x))) & " expected " &
          integer'image(lo) & " to " & integer'image(hi));
    end procedure;

    -- wait until the monitor has logged j vsync events
    procedure wait_vs(j : natural) is
      variable t : natural := 0;
    begin
      while vtlog.n_vs < j loop
        tick;
        t := t + 1;
        assert t < line_clk(330, true) + 2000
          report "FAIL gs_vtimer gives no vsync " & integer'image(j) severity failure;
      end loop;
      tick(2);
    end procedure;

    -- Mode A: the timer restarts with the given PAL and INT. 3 fields run. The time of each vsync
    -- and of each hsync, FIELD, and the registers are checked.
    procedure vt_mode_a(pal, intl : std_logic) is
      variable r, m, nbad : natural := 0;
      variable fld : std_logic := '0';
      variable x   : std_logic_vector(31 downto 0);
      variable cv  : std_logic_vector(31 downto 0);
      variable dc  : std_logic_vector(31 downto 0) := (others => '0');
      constant NF  : natural := 3;
    begin
      dc(2) := pal;
      ext_sel := '1';                                     -- the timer waits (mode B)
      wr_dc(dc);
      cv := (others => '0'); cv(0) := intl;
      wr(C_OFF_SMODE2, cv);
      wr(C_OFF_SMODE2 + 4, x"00000000");
      wr(C_OFF_CSR, x"0000001F");
      tick(10);
      vtlog.clear;
      ext_sel := '0';                                     -- restart, the first field begins
      wr_dc(dc);
      for j in 1 to NF loop
        wait_vs(j);
        r := vtlog.restart;
        m := m + fld_lines(pal, intl, fld);               -- lines up to this vsync
        chk(vtlog.vs_t(j - 1) = r + line_clk(m, pal = '1'),
            mode_name(pal, intl) & ": vsync " & integer'image(j) & " at " & integer'image(vtlog.vs_t(j - 1) - r) &
            " clocks, expected " & integer'image(line_clk(m, pal = '1')));
        if intl = '1' then fld := not fld; else fld := '0'; end if;
        chk(vtlog.vs_f(j - 1) = fld, mode_name(pal, intl) & ": FIELD at vsync " & integer'image(j));
        rd(C_OFF_CSR, x);
        chk(x(3) = '1', mode_name(pal, intl) & ": CSR VSINT after vsync " & integer'image(j));
        chk(x(2) = '1', mode_name(pal, intl) & ": CSR HSINT after vsync " & integer'image(j));
        chk(x(13) = fld, mode_name(pal, intl) & ": CSR FIELD after vsync " & integer'image(j));
        chk(irq = '1', mode_name(pal, intl) & ": o_irq at VSINT (VSMSK = 0)");
        rd_vcnt(mode_name(pal, intl) & " vsync " & integer'image(j));
        wr(C_OFF_CSR, x"0000000C");                       -- W1C of HSINT and VSINT
        tick(3);
        chk(irq = '0', mode_name(pal, intl) & ": o_irq after W1C of VSINT");
        rd(C_OFF_CSR, x);
        chk(x(3) = '0', mode_name(pal, intl) & ": CSR VSINT after W1C");
      end loop;
      chk(vtlog.n_vs = NF, mode_name(pal, intl) & ": number of vsync events " & integer'image(vtlog.n_vs));
      chk(vtlog.n_hs >= m, mode_name(pal, intl) & ": hsync events " & integer'image(vtlog.n_hs) & " expected " &
          integer'image(m) & " or more");
      -- each line tick gives one hsync pulse (also the tick of a vsync)
      if vtlog.n_hs >= m then
        for k in 0 to m - 1 loop
          nchk := nchk + 1;
          if vtlog.hs_t(k) /= r + line_clk(k + 1, pal = '1') then
            nbad := nbad + 1;
            if nbad <= 3 then
              bad(mode_name(pal, intl) & ": hsync " & integer'image(k) & " at " & integer'image(vtlog.hs_t(k) - r) &
                  " clocks, expected " & integer'image(line_clk(k + 1, pal = '1')));
            end if;
          end if;
        end loop;
      end if;
      ext_sel := '1';
      wr_dc(dc);
    end procedure;

    -- Mode B: random pulses on the asynchronous input. The timer must make one vsync for each
    -- pulse and the hsync pulses of the model.
    procedure vt_mode_b is
      constant K : natural := 8;
      type nat_k_t is array (0 to K - 1) of natural;
      type nat_l_t is array (0 to 4095) of natural;
      -- clocks from the end of one pulse to the start of the next. 17900 and 19000 are longer than the PS2 field.
      constant GAP : nat_k_t := (300, 1500, 97, 17900, 400, 1200, 19000, 6);
      variable exp_hs : nat_l_t;
      variable nh, nl, prev_nl, vv, vn, t, nbad : natural := 0;
      variable own : boolean;
      variable x   : std_logic_vector(31 downto 0);
      variable cd  : std_logic_vector(31 downto 0);
    begin
      cd := (others => '0');                              -- NTSC
      ext_sel := '1';
      wr_dc(cd);
      cd(0) := '1';                                       -- INT = 1
      wr(C_OFF_SMODE2, cd);
      tick(10);
      ext_sel := '0';                                     -- two restarts: the timer takes PAL and INT
      wr_dc(x"00000000");                                 -- (the two writes need less clocks than the first line)
      ext_sel := '1';                                     -- and waits in mode B
      wr_dc(x"00000000");
      tick(5);
      wr(C_OFF_CSR, x"0000001F");
      vtlog.clear;
      tick(600);
      chk(vtlog.n_vs = 0 and vtlog.n_hs = 0,
          "mode B: events before the first external vsync: " & integer'image(vtlog.n_vs) & " vsync, " &
          integer'image(vtlog.n_hs) & " hsync");
      for i in 0 to K - 1 loop
        tick(GAP(i));
        ext_pulse(3 + urand(30), 500 + urand(9000));
      end loop;
      tick(line_clk(264, false) + 50);
      chk(vtlog.n_ext = K, "mode B: pulses seen by the monitor " & integer'image(vtlog.n_ext));
      chk(vtlog.n_vs = K, "mode B: vsync events " & integer'image(vtlog.n_vs) & " expected " & integer'image(K));
      if vtlog.n_vs = K and vtlog.n_ext = K then
        for i in 0 to K - 1 loop
          chk(vtlog.vs_t(i) = vtlog.ext_k(i) + 2,
              "mode B: vsync " & integer'image(i) & " is " & integer'image(vtlog.vs_t(i) - vtlog.ext_k(i)) &
              " clocks after the input, expected 2");
          chk(vtlog.vs_f(i) = to_sl((i + 1) mod 2 = 1), "mode B: FIELD at vsync " & integer'image(i));
        end loop;
        -- the model of the hsync pulses: the own pulse of line 0, then a pulse at each line tick up to
        -- the last line of the field or the next vsync. A line pulse in the clock before a vsync
        -- replaces the own pulse of that vsync.
        for i in 0 to K - 1 loop
          vv := vtlog.vs_t(i);
          if i < K - 1 then vn := vtlog.vs_t(i + 1); else vn := natural'high; end if;
          nl := fld_lines('0', '1', vtlog.vs_f(i));
          own := true;
          if i > 0 then
            for n in 1 to prev_nl - 1 loop
              if vtlog.vs_t(i - 1) + line_clk(n, false) = vv - 1 then own := false; end if;
            end loop;
          end if;
          if own then exp_hs(nh) := vv; nh := nh + 1; end if;
          for n in 1 to nl - 1 loop
            t := vv + line_clk(n, false);
            exit when t >= vn;
            exp_hs(nh) := t; nh := nh + 1;
          end loop;
          prev_nl := nl;
        end loop;
        chk(vtlog.n_hs = nh, "mode B: hsync events " & integer'image(vtlog.n_hs) & " expected " & integer'image(nh));
        if vtlog.n_hs = nh then
          nbad := 0;
          for q in 0 to nh - 1 loop
            nchk := nchk + 1;
            if vtlog.hs_t(q) /= exp_hs(q) then
              nbad := nbad + 1;
              if nbad <= 3 then
                bad("mode B: hsync " & integer'image(q) & " at clock " & integer'image(vtlog.hs_t(q)) &
                    ", expected " & integer'image(exp_hs(q)));
              end if;
            end if;
          end loop;
        end if;
      end if;
      rd_vcnt("mode B");
      rd(C_OFF_CSR, x);
      chk(x(3) = '1', "mode B: CSR VSINT");
    end procedure;

    variable g_first, g_wp, g_rec : natural;
    variable x1, x2 : std_logic_vector(31 downto 0);
    variable n_ni, n_nr : natural;
    type wl_t is array (0 to 63) of natural;
    variable wlist : wl_t;
    variable wdat, wold, wnew : std_logic_vector(31 downto 0);
    variable core_t : natural;
    variable cdiff : natural;
    variable nv0, nv1 : natural;
    variable n_m0 : natural;
    variable acc_e, miss_e : natural := 0;                -- cache counters at the end of phase E

  begin
    ---------------------------------------------------------------------------
    -- start
    ---------------------------------------------------------------------------
    for i in 0 to MEM_WORDS - 1 loop
      axi_mem.set(i, x"00000000");
      axi_mem.rset(i, x"00000000");
      newf(i) := false;
    end loop;
    for i in 1 to 4 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    for i in 1 to 6 loop wait until rising_edge(clk); end loop;

    ---------------------------------------------------------------------------
    -- A: ID, reset values, read back
    ---------------------------------------------------------------------------
    rd_eq(C_OFF_ID, x"47530001", "ID");
    rd_eq(C_OFF_DISP_CTRL, x"00000000", "DISP_CTRL reset value (EXT_VSYNC = 0)");
    if VT_ENABLE then
      -- the reset value of EXT_VSYNC is 0: gs_vtimer runs in mode A. The first line comes after more
      -- than 60 clocks. The driver writes the mode B select, so that the timer waits (no event).
      ext_sel := '1';
      wr_dc(x"00000000");
      rd_eq(C_OFF_DISP_CTRL, x"00000010", "DISP_CTRL EXT_VSYNC read back");
    end if;
    rd_eq(C_OFF_IMR, x"00007F00", "IMR reset value");
    rd_eq(C_OFF_CSR, x"551B4000", "CSR reset value");
    rd_eq(C_OFF_IRQ_ENABLE, x"00000000", "IRQ_ENABLE reset value");
    rd_eq(C_OFF_FB_COUNT, x"00000000", "FB_COUNT reset value");
    rd_eq(C_OFF_VSYNC_COUNT, x"00000000", "VSYNC_COUNT reset value");
    rd_eq(C_OFF_GIF_STATUS, x"00000001", "GIF_STATUS after reset (idle, no error)");
    rd_eq(C_OFF_DISP_STATUS, x"00000000", "DISP_STATUS after reset");
    rd_eq(C_OFF_FB_STATUS, x"00000002", "FB_STATUS after reset (front buffer 1, not busy)");
    chk(irq = '0', "o_irq after reset");
    chk(gif_valid = '0', "o_gif_valid after reset");
    wr(C_OFF_FB_BASE0, std_logic_vector(FB_ADDR0));
    wr(C_OFF_FB_BASE1, std_logic_vector(FB_ADDR1));
    rd_eq(C_OFF_FB_BASE0, std_logic_vector(FB_ADDR0), "FB_BASE0 read back");
    rd_eq(C_OFF_FB_BASE1, std_logic_vector(FB_ADDR1), "FB_BASE1 read back");
    wr(C_OFF_GIF_BASE, x"08000F00");
    wr(C_OFF_GIF_SIZE, x"00000400");
    rd_eq(C_OFF_GIF_BASE, x"08000F00", "GIF_BASE read back");
    rd_eq(C_OFF_GIF_SIZE, x"00000400", "GIF_SIZE read back");
    wr64(C_OFF_DISPFB1, x"0123456789ABCDEF");
    rd_eq(C_OFF_DISPFB1, x"89ABCDEF", "DISPFB1 low word");
    rd_eq(C_OFF_DISPFB1 + 4, x"01234567", "DISPFB1 high word");
    chk(u_siglblid = x"0000000000000000", "SIGLBLID output after reset");

    ---------------------------------------------------------------------------
    -- B: frames
    ---------------------------------------------------------------------------
    while not endfile(f) loop
      readline(f, l);
      if l'length = 0 then next; end if;
      assert l.all(1) = 'F' report "bad line: " & l.all severity failure;
      pos := 2;
      next_hex(l.all, pos, v); pmode  := std_logic_vector(v);
      next_hex(l.all, pos, v); smode2 := std_logic_vector(v);
      next_hex(l.all, pos, v); fb1    := std_logic_vector(v);
      next_hex(l.all, pos, v); fb2    := std_logic_vector(v);
      next_hex(l.all, pos, v); d1     := std_logic_vector(v);
      next_hex(l.all, pos, v); d2     := std_logic_vector(v);
      next_hex(l.all, pos, v); e_tv     := v(0);
      next_hex(l.all, pos, v); e_pal    := v(0);
      next_hex(l.all, pos, v); e_active := v(0);
      next_hex(l.all, pos, v); e_w := to_integer(v(31 downto 0));
      next_hex(l.all, pos, v); e_h := to_integer(v(31 downto 0));
      next_hex(l.all, pos, v); nwords := to_integer(v(31 downto 0));
      idx := idx + 1;
      sel := (idx >= FIRST_FRAME and idx <= LAST_FRAME and (idx - FIRST_FRAME) mod FRAME_STEP = 0)
             or (ALWAYS_FROM > 0 and idx >= ALWAYS_FROM and idx <= LAST_FRAME);
      if e_active = '1' and (e_w > MAX_W or e_w * e_h > MAX_PIX) then
        if sel then skipped := skipped + 1; end if;
        sel := false;
      end if;
      if frames >= MAX_FRAMES then sel := false; end if;

      if not sel then
        for i in 1 to nwords loop readline(f, l); end loop;
        if e_active = '1' then
          for i in 1 to e_w * e_h loop readline(f, l); end loop;
        end if;
        next;
      end if;

      frames := frames + 1;
      host := HOST_EVERY /= 0 and (frames - 1) mod HOST_EVERY = 0;
      auto := frames mod 2 = 0;
      start_c := clocks;

      -- read the image into the arrays
      nnew := 0;
      for i in 1 to nwords loop
        readline(f, l);
        pos := 2;
        next_hex(l.all, pos, a);
        next_hex(l.all, pos, d);
        mem(to_integer(a(19 downto 0))) := to_integer(signed(d(31 downto 0)));
        new_l(nnew) := to_integer(a(19 downto 0));
        newf(to_integer(a(19 downto 0))) := true;
        nnew := nnew + 1;
      end loop;
      if e_active = '1' then
        for i in 0 to e_w * e_h - 1 loop
          readline(f, l);
          pos := 2;
          next_hex(l.all, pos, d);
          pix(i) := to_integer(d(23 downto 0));
        end loop;
      end if;

      -- 1. load the image into the GS memory
      wait_quiet;
      if host then
        hostf := hostf + 1;
        for i in 0 to nold - 1 loop
          if not newf(old_l(i)) then
            host_write(old_l(i), 0);
            axi_mem.rset(old_l(i), x"00000000");
          end if;
        end loop;
        for i in 0 to nnew - 1 loop
          host_write(new_l(i), mem(new_l(i)));
          axi_mem.rset(new_l(i), std_logic_vector(to_signed(mem(new_l(i)), 32)));
        end loop;
        h_valid <= '0';
        tick;
        flush_by_register;
        wait_quiet;
        cdiff := axi_mem.count_diff;
        chk(cdiff = 0, "frame " & integer'image(idx) & ": DDR differs from the image after the flush: " &
            integer'image(cdiff) & " words, first at " & integer'image(axi_mem.first_diff));
      else
        rst <= '1';
        tick(4);
        rst <= '0';
        tick(4);
        ext_sel := '0';                                  -- the reset clears EXT_VSYNC (mode A)
        front_i := 1; fcnt_exp := 0; drop_exp := 0; vs_exp := 0;
        for i in 0 to nold - 1 loop
          axi_mem.set(old_l(i), x"00000000");
          axi_mem.rset(old_l(i), x"00000000");
        end loop;
        for i in 0 to nnew - 1 loop
          axi_mem.set(new_l(i), std_logic_vector(to_signed(mem(new_l(i)), 32)));
          axi_mem.rset(new_l(i), std_logic_vector(to_signed(mem(new_l(i)), 32)));
        end loop;
      end if;
      for i in 0 to nnew - 1 loop
        old_l(i) := new_l(i);
        newf(new_l(i)) := false;
      end loop;
      nold := nnew;

      -- expected rectangle of the picture in the frame buffer
      if e_active = '1' then
        if e_w * H_REP >= FB_W then exp_x0 <= 0; exp_w <= FB_W; else exp_x0 <= ((FB_W - e_w * H_REP) / 2 / 4) * 4; exp_w <= e_w * H_REP; end if;
        if e_h * V_REP >= FB_H then exp_y0 <= 0; exp_h <= FB_H; else exp_y0 <= (FB_H - e_h * V_REP) / 2; exp_h <= e_h * V_REP; end if;
      end if;
      exp_back <= 1 - front_i;
      tick;

      -- 2. the driver writes the registers
      wr(C_OFF_FB_BASE0, std_logic_vector(FB_ADDR0));
      wr(C_OFF_FB_BASE1, std_logic_vector(FB_ADDR1));
      wr(C_OFF_IRQ_ENABLE, x"00000005");
      wr64(C_OFF_PMODE, pmode);
      wr64(C_OFF_SMODE2, smode2);
      wr64(C_OFF_DISPFB1, fb1);
      wr64(C_OFF_DISPFB2, fb2);
      wr64(C_OFF_DISPLAY1, d1);
      wr64(C_OFF_DISPLAY2, d2);
      rd_eq(C_OFF_DISPLAY2, d2(31 downto 0), "DISPLAY2 read back");
      chk(irq = '0', "frame " & integer'image(idx) & ": o_irq before the start");

      if e_active = '0' then
        ---------------------------------------------------------------------
        -- a frame without a picture: no frame done, no frame drop
        ---------------------------------------------------------------------
        inactive := inactive + 1;
        beats0 := fb_beats;
        x1 := (others => '0'); x1(1) := e_tv; x1(2) := e_pal; x1(0) := '1';
        wr_dc(x1);
        tick(20);
        core_t := 0;
        loop
          rd(C_OFF_DISP_STATUS, x2);
          exit when x2(0) = '0';
          core_t := core_t + 1;
          assert core_t < 500 report "FAIL display busy for a frame without a picture" severity failure;
          tick(5);
        end loop;
        tick(30);
        rd(C_OFF_IRQ_STATUS, x2);
        chk(x2(0) = '0' and x2(2) = '0', "frame " & integer'image(idx) & ": frame done or drop without a picture");
        chk(irq = '0', "frame " & integer'image(idx) & ": o_irq without a picture");
        chk(fb_beats = beats0, "frame " & integer'image(idx) & ": frame buffer writes without a picture");
        rd_eq(C_OFF_FB_COUNT, std_logic_vector(to_unsigned(drop_exp, 16)) & std_logic_vector(to_unsigned(fcnt_exp, 16)),
              "frame " & integer'image(idx) & ": FB_COUNT");
      else
        ---------------------------------------------------------------------
        -- a frame with a picture
        ---------------------------------------------------------------------
        -- the first picture runs once with an AXI write error: a dropped frame
        if not drop_done then
          drop_done := true;
          dropf := dropf + 1;
          exp_on <= '1';
          fb_inject <= '1';
          x1 := (others => '0'); x1(1) := e_tv; x1(2) := e_pal; x1(0) := '1';
          wr_dc(x1);
          core_t := clocks;
          loop
            rd(C_OFF_IRQ_STATUS, x2);
            exit when x2(0) = '1' or x2(2) = '1';
            assert clocks - core_t < 20000 + e_w * e_h * 200 report "FAIL timeout of the dropped frame" severity failure;
            tick(10);
          end loop;
          chk(x2(2) = '1' and x2(0) = '0', "frame " & integer'image(idx) & ": drop run gives frame drop only, IRQ_STATUS " & to_hstring(x2));
          chk(irq = '1', "frame " & integer'image(idx) & ": o_irq at the dropped frame");
          drop_exp := drop_exp + 1;
          wait_disp_idle;
          wait_quiet;
          rd_eq(C_OFF_FB_COUNT, std_logic_vector(to_unsigned(drop_exp, 16)) & std_logic_vector(to_unsigned(fcnt_exp, 16)),
                "frame " & integer'image(idx) & ": FB_COUNT after the dropped frame");
          rd(C_OFF_FB_STATUS, x2);
          chk((x2(1) = '1') = (front_i = 1), "front buffer changed at a dropped frame");
          wr(C_OFF_IRQ_STATUS, x"00000004");
          tick(4);
          chk(irq = '0', "frame " & integer'image(idx) & ": o_irq after W1C of the drop");
          rd(C_OFF_IRQ_STATUS, x2);
          chk(x2(2) = '0', "FRAME_DROP not cleared by W1C");
          fb_inject <= '0';
          tick(2);
          exp_on <= '0';
        end if;

        exp_on <= '1';
        beats0 := fb_beats;
        -- 3. start: START write, or AUTO and a pulse on i_vsync
        x1 := (others => '0'); x1(1) := e_tv; x1(2) := e_pal;
        if auto then
          autof := autof + 1;
          x1(3) := '1';
          if not VT_ENABLE then
            wr_dc(x1);
            tick(30);
            rd(C_OFF_DISP_STATUS, x2);
            chk(x2(0) = '0', "frame " & integer'image(idx) & ": AUTO starts without a vsync");
            pulse(t_vsync);
            vs_exp := vs_exp + 1;
          elsif autof mod 2 = 1 then
            -- mode A: the timer restarts. The start must come after a vsync of the timer.
            ext_sel := '0';
            nv0 := mon_vs;
            wr_dc(x1);
            core_t := 0;
            loop
              rd(C_OFF_DISP_STATUS, x2);
              exit when x2(0) = '1';
              core_t := core_t + 1;
              assert core_t < line_clk(330, true) / 10 + 1000
                report "FAIL frame " & integer'image(idx) & ": AUTO does not start from the timer" severity failure;
              tick(10);
            end loop;
            chk(mon_vs > nv0, "frame " & integer'image(idx) & ": AUTO starts without a vsync of the timer");
            -- the frame runs: clear AUTO, or the next vsync of the timer starts a new frame
            x1(3) := '0';
            wr_dc(x1);
          else
            -- mode B: the start must come after a pulse on the external vsync input
            ext_sel := '1';                                -- first only the mode select, AUTO is still 0
            x1(3) := '0';
            wr_dc(x1);
            tick(4);
            x1(3) := '1';
            wr_dc(x1);
            tick(30);
            rd(C_OFF_DISP_STATUS, x2);
            chk(x2(0) = '0', "frame " & integer'image(idx) & ": AUTO starts without an external vsync");
            ext_pulse(4 + urand(20), 500 + urand(9000));
          end if;
        else
          x1(0) := '1';
          wr_dc(x1);
        end if;
        core_t := clocks;
        -- 4. the driver polls IRQ_STATUS
        loop
          rd(C_OFF_IRQ_STATUS, x2);
          exit when x2(0) = '1' or x2(2) = '1';
          assert clocks - core_t < 20000 + e_w * e_h * 200
            report "FAIL timeout of frame " & integer'image(idx) severity failure;
          tick(10);
        end loop;
        chk(x2(0) = '1' and x2(2) = '0', "frame " & integer'image(idx) & ": IRQ_STATUS " & to_hstring(x2) & " (frame done expected)");
        chk(irq = '1', "frame " & integer'image(idx) & ": o_irq at frame done");
        chk(fb_open = 0, "frame " & integer'image(idx) & ": frame done before all write responses");
        fcnt_exp := fcnt_exp + 1;
        wr(C_OFF_IRQ_STATUS, x"00000001");
        tick(4);
        chk(irq = '0', "frame " & integer'image(idx) & ": o_irq after W1C of frame done");
        rd(C_OFF_IRQ_STATUS, x2);
        chk(x2(0) = '0', "FRAME_DONE not cleared by W1C");
        wait_disp_idle;
        wait_quiet;
        exp_on <= '0';
        -- registers
        rd(C_OFF_DISP_STATUS, x2);
        chk(x2(0) = '0', "frame " & integer'image(idx) & ": DISP_STATUS busy after the frame");
        rd(C_OFF_FB_STATUS, x2);
        chk(x2(0) = '0', "frame " & integer'image(idx) & ": FB_STATUS busy after the frame");
        chk((x2(1) = '1') = (front_i = 0), "frame " & integer'image(idx) & ": FB_STATUS front buffer " & to_hstring(x2));
        rd_eq(C_OFF_FB_COUNT, std_logic_vector(to_unsigned(drop_exp, 16)) & std_logic_vector(to_unsigned(fcnt_exp, 16)),
              "frame " & integer'image(idx) & ": FB_COUNT");
        if VT_ENABLE then
          rd_vcnt("frame " & integer'image(idx));
        else
          rd_eq(C_OFF_VSYNC_COUNT, std_logic_vector(to_unsigned(vs_exp, 32)), "frame " & integer'image(idx) & ": VSYNC_COUNT");
        end if;
        if auto then
          -- VSINT is set in CSR, but IMR masks it: no interrupt. W1C clears it.
          rd(C_OFF_CSR, x2);
          chk(x2(3) = '1', "frame " & integer'image(idx) & ": CSR VSINT after the vsync");
          nv0 := mon_vs;
          wr(C_OFF_CSR, x"00000008");
          rd(C_OFF_CSR, x2);
          -- the timer can set VSINT again in mode A: check only if no vsync came in the two accesses
          if not VT_ENABLE or mon_vs = nv0 then
            chk(x2(3) = '0', "CSR VSINT is not cleared by W1C");
          end if;
        end if;
        -- pixels and write beats
        compare_fb(1 - front_i, e_w, e_h);
        front_i := 1 - front_i;
        chk(fb_beats - beats0 = exp_h * ((exp_w + 3) / 4),
            "frame " & integer'image(idx) & ": write beats " & integer'image(fb_beats - beats0) & " expected " &
            integer'image(exp_h * ((exp_w + 3) / 4)));
        pixels := pixels + e_w * e_h;

        -----------------------------------------------------------------
        -- DISP_STATUS covers gs_fbout: the first picture runs again. The frame buffer slave holds the
        -- response of the last write burst. gs_pcrtc has sent all pixels (idle) and gs_fbout waits.
        -----------------------------------------------------------------
        if not split_done then
          split_done := true;
          n_split := n_split + 1;
          exp_on <= '1';
          exp_back <= 1 - front_i;
          tick;
          beats0 := fb_beats;
          fb_release <= '0';
          fb_hold_at <= fb_beats + exp_h * ((exp_w + 3) / 4);
          tick;
          x1 := (others => '0'); x1(1) := e_tv; x1(2) := e_pal; x1(0) := '1';
          wr_dc(x1);
          -- just after the start gs_pcrtc is busy and gs_fbout has no pixel yet: DISP_STATUS must be busy
          for k in 1 to 8 loop
            pb0 := pc_busy_a; fbb0 := fb_busy_a;
            rd(C_OFF_DISP_STATUS, x2);
            if pb0 = '1' and fbb0 = '0' and pc_busy_a = '1' and fb_busy_a = '0' then
              n_pc_only := n_pc_only + 1;
              chk(x2(0) = '1', "held frame " & integer'image(idx) & ": DISP_STATUS busy bit is 0 while only gs_pcrtc is busy");
            end if;
          end loop;
          chk(n_pc_only > 0, "held frame " & integer'image(idx) & ": no DISP_STATUS read with only gs_pcrtc busy");
          core_t := clocks;
          while fb_beats - beats0 < exp_h * ((exp_w + 3) / 4) loop
            assert clocks - core_t < 20000 + e_w * e_h * 200
              report "FAIL timeout of the held frame " & integer'image(idx) severity failure;
            tick(10);
          end loop;
          core_t := clocks;
          while pc_busy_a = '1' loop
            assert clocks - core_t < 20000 + e_w * e_h * 200
              report "FAIL gs_pcrtc stays busy in the held frame " & integer'image(idx) severity failure;
            tick;
          end loop;
          tick(20);
          chk(pc_busy_a = '0' and fb_busy_a = '1',
              "held frame " & integer'image(idx) & ": gs_pcrtc idle and gs_fbout busy expected, pcrtc " &
              std_logic'image(pc_busy_a) & " fbout " & std_logic'image(fb_busy_a));
          rd(C_OFF_DISP_STATUS, x2);
          chk(x2(0) = '1', "held frame " & integer'image(idx) & ": DISP_STATUS busy bit is 0 while gs_fbout waits");
          rd(C_OFF_FB_STATUS, x2);
          chk(x2(0) = '1', "held frame " & integer'image(idx) & ": FB_STATUS busy bit is 0 while gs_fbout waits");
          rd(C_OFF_IRQ_STATUS, x2);
          chk(x2(0) = '0' and x2(2) = '0', "held frame " & integer'image(idx) & ": frame done before the last response, IRQ_STATUS " & to_hstring(x2));
          chk(irq = '0', "held frame " & integer'image(idx) & ": o_irq before the last response");
          fb_release <= '1';
          core_t := clocks;
          loop
            rd(C_OFF_IRQ_STATUS, x2);
            exit when x2(0) = '1' or x2(2) = '1';
            assert clocks - core_t < 20000 + e_w * e_h * 200
              report "FAIL timeout of the held frame " & integer'image(idx) & " after the release" severity failure;
            tick(10);
          end loop;
          chk(x2(0) = '1' and x2(2) = '0', "held frame " & integer'image(idx) & ": IRQ_STATUS " & to_hstring(x2) & " (frame done expected)");
          chk(irq = '1', "held frame " & integer'image(idx) & ": o_irq at frame done");
          fcnt_exp := fcnt_exp + 1;
          wr(C_OFF_IRQ_STATUS, x"00000001");
          tick(4);
          chk(irq = '0', "held frame " & integer'image(idx) & ": o_irq after W1C of frame done");
          wait_disp_idle;
          wait_quiet;
          fb_hold_at <= 0;
          fb_release <= '0';
          exp_on <= '0';
          rd(C_OFF_DISP_STATUS, x2);
          chk(x2(0) = '0', "held frame " & integer'image(idx) & ": DISP_STATUS busy after the frame");
          rd_eq(C_OFF_FB_COUNT, std_logic_vector(to_unsigned(drop_exp, 16)) & std_logic_vector(to_unsigned(fcnt_exp, 16)),
                "held frame " & integer'image(idx) & ": FB_COUNT");
          compare_fb(1 - front_i, e_w, e_h);
          front_i := 1 - front_i;
          chk(fb_beats - beats0 = exp_h * ((exp_w + 3) / 4),
              "held frame " & integer'image(idx) & ": write beats " & integer'image(fb_beats - beats0));
          pixels := pixels + e_w * e_h;
        end if;
      end if;

      chk(fb_err = 0, "frame buffer slave has errors");
      chk(gs_err = 0, "GIF slave has errors");
      if VERBOSE > 0 then
        say("frame " & integer'image(idx) & " " & integer'image(e_w) & "x" & integer'image(e_h) & " words " &
            integer'image(nwords) & " " & sel_mode(host) & " clocks " & integer'image(clocks - start_c));
      end if;
      assert nerr = 0 report "FAIL gs_top: " & integer'image(nerr) & " errors up to frame " & integer'image(idx) severity failure;
    end loop;
    chk(frames > 0, "no frame ran");

    ---------------------------------------------------------------------------
    -- C: events, IMR, W1C, SIGLBLID, CSR RESET (start from a reset state)
    ---------------------------------------------------------------------------
    wait_quiet;
    rst <= '1';
    tick(4);
    rst <= '0';
    ext_sel := '0';                                      -- the reset clears EXT_VSYNC
    tick(2);
    if VT_ENABLE then
      ext_sel := '1';                                    -- gs_vtimer waits: no event of the timer
      wr_dc(x"00000000");
    end if;
    tick(4);
    rd_eq(C_OFF_DISP_CTRL, x"000000" & "000" & ext_sel & "0000", "DISP_CTRL after reset (EXT_VSYNC)");
    rd_eq(C_OFF_IMR, x"00007F00", "IMR after reset");
    if not VT_ENABLE then
      -- the input i_vsync is the vsync event. The video timer inputs have no function.
      pulse(t_vsync);
      tick(4);
      rd(C_OFF_CSR, x1);
      chk(x1(3) = '1', "CSR VSINT after vsync");
      chk(irq = '0', "VSINT is masked by IMR: o_irq");
      rd_eq(C_OFF_VSYNC_COUNT, x"00000001", "VSYNC_COUNT after one pulse");
      wr(C_OFF_IMR, x"00007700");                        -- VSMSK = 0
      tick(4);
      chk(irq = '1', "VSINT pending and unmasked: o_irq");
      rd(C_OFF_IRQ_STATUS, x1);
      chk(x1(3) = '1', "IRQ_STATUS GS_PENDING");
      wr(C_OFF_CSR, x"00000008");
      tick(4);
      chk(irq = '0', "o_irq after W1C of VSINT");
      rd(C_OFF_CSR, x1);
      chk(x1(3) = '0', "CSR VSINT after W1C");
      pulse(t_vsync);
      tick(4);
      chk(irq = '1', "second vsync: o_irq");
      wr(C_OFF_CSR, x"00000008");
      tick(4);
      chk(irq = '0', "second vsync: o_irq after W1C");
    else
      wr(C_OFF_IMR, x"00007700");                        -- VSMSK = 0, as in the other configurations
    end if;
    -- FINISH
    wr(C_OFF_IMR, x"00007500");                          -- VSMSK = 0, FINMSK = 0
    pulse(t_finish);
    tick(4);
    rd(C_OFF_CSR, x1);
    chk(x1(1) = '1', "CSR FINISH after the core event");
    chk(irq = '1', "FINISH unmasked: o_irq");
    wr(C_OFF_CSR, x"00000002");
    tick(4);
    chk(irq = '0', "o_irq after W1C of FINISH");
    -- SIGNAL
    wr(C_OFF_IMR, x"00007400");
    pulse(t_signal);
    tick(4);
    rd(C_OFF_CSR, x1);
    chk(x1(0) = '1', "CSR SIGNAL after the core event");
    chk(irq = '1', "SIGNAL unmasked: o_irq");
    wr(C_OFF_CSR, x"00000001");
    tick(4);
    chk(irq = '0', "o_irq after W1C of SIGNAL");
    -- EDWINT: the input i_edwint (masked by IMR bit 12 first)
    wr(C_OFF_IMR, x"00007F00");
    pulse(t_edwint);
    tick(4);
    rd(C_OFF_CSR, x1);
    chk(x1(4) = '1', "CSR EDWINT after i_edwint");
    chk(x1(3 downto 0) = "0000", "CSR other events after i_edwint: " & to_hstring(x1));
    chk(irq = '0', "EDWINT is masked: o_irq");
    wr(C_OFF_IMR, x"00006F00");                          -- EDWMSK = 0
    tick(4);
    chk(irq = '1', "EDWINT unmasked: o_irq");
    rd(C_OFF_IRQ_STATUS, x1);
    chk(x1(3) = '1', "IRQ_STATUS GS_PENDING at EDWINT");
    wr(C_OFF_CSR, x"00000010");
    tick(4);
    chk(irq = '0', "o_irq after W1C of EDWINT");
    rd(C_OFF_CSR, x1);
    chk(x1(4) = '0', "CSR EDWINT after W1C");
    wr(C_OFF_IMR, x"00007400");                          -- as before the EDWINT test
    -- HSINT (masked) and FIELD (inputs of the ports, without VT_ENABLE)
    if not VT_ENABLE then
      pulse(t_hsint);
      tick(4);
      rd(C_OFF_CSR, x1);
      chk(x1(2) = '1', "CSR HSINT");
      chk(irq = '0', "HSINT is masked: o_irq");
      wr(C_OFF_CSR, x"00000004");
      t_field <= '1';
      tick(2);
      rd(C_OFF_CSR, x1);
      chk(x1(13) = '1', "CSR FIELD follows i_field");
      t_field <= '0';
    end if;
    -- SIGLBLID
    t_sig_data <= x"12345678"; t_sig_mask <= x"FFFFFFFF"; t_sig_we <= "01";
    tick;
    t_sig_we <= "00";
    t_sig_data <= x"9ABCDEF0"; t_sig_mask <= x"00FF00FF"; t_sig_we <= "10";
    tick;
    t_sig_we <= "00";
    tick(2);
    rd_eq(C_OFF_SIGLBLID, x"12345678", "SIGID");
    rd_eq(C_OFF_SIGLBLID + 4, x"00BC00F0", "LBLID with a mask");
    chk(u_siglblid = x"00BC00F012345678", "o_siglblid output");
    -- CSR RESET: one pulse on o_gs_reset, events cleared
    wr(C_OFF_IMR, x"00007F00");
    pulse(t_finish);
    tick(2);
    rd(C_OFF_CSR, x1);
    chk(x1(1) = '1', "FINISH before the reset bit");
    chk(gsr_pulses = 0, "o_gs_reset before the reset bit");
    wr(C_OFF_CSR, x"00000200");
    tick(4);
    chk(gsr_pulses = 1, "o_gs_reset: pulses " & integer'image(gsr_pulses));
    chk(gsr_wide = 0, "o_gs_reset is longer than one clock");
    rd(C_OFF_CSR, x1);
    chk(x1(4 downto 0) = "00000", "CSR events after the reset bit");
    if not VT_ENABLE then
      -- without gs_vtimer, the bit EXT_VSYNC and i_ext_vsync have no function: no VSINT, no HSINT, no count
      rd(C_OFF_VSYNC_COUNT, x2);
      ext_sel := '0';
      wr_dc(x"00000000");
      rd_eq(C_OFF_DISP_CTRL, x"00000000", "DISP_CTRL with EXT_VSYNC = 0");
      ext_pulse(5, 3000);
      ext_sel := '1';
      wr_dc(x"00000000");
      rd_eq(C_OFF_DISP_CTRL, x"00000010", "DISP_CTRL with EXT_VSYNC = 1");
      ext_pulse(9, 7000);
      tick(100);
      ext_sel := '0';
      wr_dc(x"00000000");
      rd(C_OFF_CSR, x1);
      chk(x1(3 downto 2) = "00", "the video timer ports gave a VSINT or a HSINT: CSR " & to_hstring(x1));
      rd_eq(C_OFF_VSYNC_COUNT, x2, "the video timer ports changed VSYNC_COUNT");
    end if;

    ---------------------------------------------------------------------------
    -- D: GIF ring
    ---------------------------------------------------------------------------
    -- session 1: ring of 1024 bytes at offset 0xF00 (crosses 4 KiB), GIF idle with the busy core
    g_first := sink_n; g_wp := 0;
    gif_setup(16#F00#, 1024);
    wr(C_OFF_IRQ_ENABLE, x"00000002");                   -- GIF idle interrupt: the monitor p_idle_mon logs each rise
    idle_mon_on <= '1';
    rd_eq(C_OFF_GIF_BASE, std_logic_vector(GIF_BASE_ADDR + 16#F00#), "session 1: GIF_BASE");
    rd_eq(C_OFF_GIF_CTRL, x"00000001", "session 1: GIF_CTRL");
    tick(10);
    rd(C_OFF_GIF_STATUS, x1);
    chk(x1(0) = '1' and x1(1) = '0', "session 1: empty ring is idle, GIF_STATUS " & to_hstring(x1));
    gif_send(16#F00#, 1024, g_first, GIF_QWORDS, g_wp);
    wait_sink(g_first + GIF_QWORDS);
    if CORE_BUSY >= 24 then
      -- the ring is empty for more than IDLE_SETTLE clocks, but the core is busy
      tick(12);
      rd(C_OFF_GIF_STATUS, x1);
      chk(x1(0) = '0', "session 1: not idle while the core is busy after the last quadword");
    end if;
    wait_gif_idle;
    rd_eq(C_OFF_GIF_RD_PTR, std_logic_vector(to_unsigned(g_wp * 16, 32)), "session 1: GIF_RD_PTR = write pointer");
    rd(C_OFF_GIF_STATUS, x1);
    chk(x1(1) = '0', "session 1: GIF_STATUS error bit");
    chk(gif_valid = '0', "session 1: o_gif_valid with an empty ring");
    -- idle interrupt: level, low while data is pending
    wr(C_OFF_IRQ_ENABLE, x"00000002");
    tick(6);
    chk(irq = '1', "GIF idle interrupt with an empty ring");
    sink_stall <= '1';
    tick(4);
    g_first := sink_n;
    gif_send(16#F00#, 1024, g_first, 3, g_wp);
    tick(30);
    chk(irq = '0', "GIF idle interrupt is low while quadwords are pending");
    rd(C_OFF_GIF_STATUS, x1);
    chk(x1(0) = '0', "GIF_STATUS idle is 0 while quadwords are pending");
    chk(gif_valid = '1', "o_gif_valid while the core is not ready");
    sink_stall <= '0';
    wait_sink(g_first + 3);
    wait_gif_idle;
    tick(4);
    chk(irq = '1', "GIF idle interrupt after the last quadword");
    idle_mon_on <= '0';
    chk(idle_rises >= 2, "GIF idle monitor: rises of o_irq " & integer'image(idle_rises));
    chk(idle_early = 0, "GIF idle interrupt came too early " & integer'image(idle_early) & " times, shortest distance " &
        integer'image(idle_min) & " clocks, expected at least " & integer'image(IDLE_MIN_DIST));
    wr(C_OFF_IRQ_ENABLE, x"00000000");
    tick(4);
    chk(irq = '0', "GIF idle interrupt disabled");
    -- session 2: abort in the middle of a transfer
    wr(C_OFF_GIF_CTRL, x"00000000");
    wait_gif_idle;
    tick(10);
    rd_eq(C_OFF_GIF_RD_PTR, x"00000000", "after the disable: GIF_RD_PTR is 0");
    g_first := sink_n; g_wp := 0;
    gif_setup(16#400#, 512);
    sink_stall <= '1';
    tick(4);
    gif_send(16#400#, 512, g_first, 25, g_wp);
    tick(100);
    sink_stall <= '0';
    tick(2);
    wr(C_OFF_GIF_CTRL, x"00000000");
    wait_gif_idle;
    tick(10);
    chk(gif_valid = '0', "session 2: o_gif_valid after the abort");
    g_rec := sink_n;
    chk(g_rec - g_first < 25, "session 2: the abort came too late, taken " & integer'image(g_rec - g_first));
    tick(60);
    chk(sink_n = g_rec, "session 2: quadwords after the abort");
    rd_eq(C_OFF_GIF_RD_PTR, x"00000000", "session 2: GIF_RD_PTR after the abort");
    -- session 3: restart, small ring with many wraps
    g_first := sink_n; g_wp := 0;
    gif_setup(16#400#, 256);
    gif_send(16#400#, 256, g_first, 100, g_wp);
    wait_sink(g_first + 100);
    wait_gif_idle;
    rd_eq(C_OFF_GIF_RD_PTR, std_logic_vector(to_unsigned(g_wp * 16, 32)), "session 3: GIF_RD_PTR = write pointer");
    wr(C_OFF_GIF_CTRL, x"00000000");
    wait_gif_idle;
    tick(10);
    chk(sink_err = 0, "the sink found " & integer'image(sink_err) & " wrong quadwords");
    chk(gs_err = 0, "GIF slave has errors");
    chk(gs_max_open >= 1, "the GIF slave saw no burst");

    ---------------------------------------------------------------------------
    -- E: core ports, host read, flush
    ---------------------------------------------------------------------------
    wait_quiet;
    cdiff := axi_mem.count_diff;
    chk(cdiff = 0, "DDR and reference differ before the core writes: " & integer'image(cdiff) & " words");
    -- 1. core writes (client 1): 64 words, each in its own line. The reference array follows.
    for k in 0 to 63 loop
      wlist(k) := 16#A0000# + k * 64 + urand(64);
    end loop;
    for k in 0 to 63 loop
      wdat := std_logic_vector(to_unsigned(urand(65536), 16)) & std_logic_vector(to_unsigned(urand(65536), 16));
      cw_addr  <= std_logic_vector(to_unsigned(wlist(k), 20));
      cw_data  <= wdat;
      cw_be    <= "1111";
      cw_valid <= '1';
      core_t := 0;
      loop
        tick;
        exit when cw_ready = '1';
        core_t := core_t + 1;
        assert core_t < 100000 report "FAIL core write timeout" severity failure;
      end loop;
      axi_mem.rset(wlist(k), wdat);
    end loop;
    -- a partial write (bytes 0 and 2) to the word 5
    wdat := std_logic_vector(to_unsigned(urand(65536), 16)) & std_logic_vector(to_unsigned(urand(65536), 16));
    cw_addr <= std_logic_vector(to_unsigned(wlist(5), 20));
    cw_data <= wdat;
    cw_be   <= "0101";
    core_t := 0;
    loop
      tick;
      exit when cw_ready = '1';
      core_t := core_t + 1;
      assert core_t < 100000 report "FAIL core write timeout" severity failure;
    end loop;
    wold := axi_mem.rget(wlist(5));
    wnew := wold;
    wnew(7 downto 0)   := wdat(7 downto 0);
    wnew(23 downto 16) := wdat(23 downto 16);
    axi_mem.rset(wlist(5), wnew);
    cw_valid <= '0';
    cw_be    <= "1111";
    tick;
    -- the data is in the cache only: the DDR must differ from the reference
    wait_quiet;
    cdiff := axi_mem.count_diff;
    chk(cdiff > 0, "the DDR has the core writes before the flush");
    -- 2. core reads (client 2): 64 reads, in order, back to back
    n_ni := 0; n_nr := 0;
    cr_addr  <= std_logic_vector(to_unsigned(wlist(0), 20));
    cr_valid <= '1';
    core_t := 0;
    loop
      tick;
      if cr_rvalid = '1' then
        chk(mem_rdata = axi_mem.rget(wlist(n_nr)),
            "core read " & integer'image(n_nr) & " is " & to_hstring(mem_rdata) & " expected " &
            to_hstring(axi_mem.rget(wlist(n_nr))));
        n_nr := n_nr + 1;
      end if;
      if cr_valid = '1' and cr_ready = '1' then
        n_ni := n_ni + 1;
        if n_ni < 64 then
          cr_addr <= std_logic_vector(to_unsigned(wlist(n_ni), 20));
        else
          cr_valid <= '0';
        end if;
      end if;
      exit when n_nr = 64;
      core_t := core_t + 1;
      assert core_t < 100000 report "FAIL core read timeout" severity failure;
    end loop;
    -- 3. host reads (client 3) of some of the words
    for k in 0 to 7 loop
      host_read(wlist(k * 8), wdat);
      chk(wdat = axi_mem.rget(wlist(k * 8)), "host read " & integer'image(k) & " is " & to_hstring(wdat));
    end loop;
    -- 4. flush by register: now the DDR must be equal to the reference
    flush_by_register;
    wait_quiet;
    cdiff := axi_mem.count_diff;
    chk(cdiff = 0, "DDR differs from the reference after the flush: " & integer'image(cdiff) & " words, first at " &
        integer'image(axi_mem.first_diff));
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "MEM_STATUS error bit at the end");
    chk(unsigned(cnt_access) > 0 and unsigned(cnt_miss) > 0, "cache counters of gs_mem");
    acc_e := to_integer(unsigned(cnt_access));
    miss_e := to_integer(unsigned(cnt_miss));

    ---------------------------------------------------------------------------
    -- E2: error flags of gs_mem (AXI response not OKAY) and of gs_memarb (response without a read).
    -- MEM_STATUS bit 1 shows both. The flags are sticky in the units. A write of 1 to bit 1 gives a
    -- clear pulse to both units (W1C). A write of the other bits does not clear it. A new error sets the
    -- bit again after the clear. A reset clears it.
    -- The testbench changes the response code (SLVERR) between the model and gs_top.
    ---------------------------------------------------------------------------
    wait_quiet;
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: MEM_STATUS error bit before the injection");
    -- read error: host reads of words that are not in the cache. A line fill gets the error response.
    n_m0 := to_integer(unsigned(cnt_miss));
    mem_inj_r <= '1';
    for k in 0 to 3 loop
      host_read(16#F8000# + k * 256, wdat);
    end loop;
    wait_quiet;
    mem_inj_r <= '0';
    chk(to_integer(unsigned(cnt_miss)) > n_m0, "E2: no cache miss, the read response error was not given");
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: MEM_STATUS error bit after a read response error: " & to_hstring(x1));
    chk(irq = '0', "E2: o_irq after a memory error");
    -- a write of the other bits does not clear the bit
    wr(C_OFF_MEM_STATUS, x"00000001");
    wr(C_OFF_MEM_STATUS, x"00000004");
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: MEM_STATUS error bit is cleared by a write without bit 1");
    host_read(16#F8000#, wdat);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: MEM_STATUS error bit is sticky");
    -- W1C of bit 1 clears the flag of gs_mem
    wr(C_OFF_MEM_STATUS, x"00000002");
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: W1C does not clear MEM_STATUS error bit after a read response error: " & to_hstring(x1));
    -- no new error: a read of a line in the cache and a quiet time. The bit stays 0.
    host_read(16#F8000# + 3 * 256, wdat);
    wait_quiet;
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: MEM_STATUS error bit comes back without a new error");
    -- a new read response error sets the bit again (other lines in another page, so that the fill also
    -- happens with MEM_ONCHIP = true: gs_pcache holds the whole page of the first reads)
    mem_inj_r <= '1';
    for k in 4 to 7 loop
      host_read(16#FA000# + k * 256, wdat);
    end loop;
    wait_quiet;
    mem_inj_r <= '0';
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: a new read response error after the W1C does not set the bit: " & to_hstring(x1));
    -- a reset clears the flag
    rst <= '1';
    tick(4);
    rst <= '0';
    ext_sel := '0';
    tick(4);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: MEM_STATUS error bit after the reset");
    -- write error: a core write (the line is dirty in the cache), then the flush writes it back.
    -- The second pass (w = 1) is a new error after the W1C of the first one.
    for w in 0 to 1 loop
      cw_addr  <= std_logic_vector(to_unsigned(16#F9000# + 5 + w * 256, 20));
      cw_data  <= x"5A5AA5A5";
      cw_be    <= "1111";
      cw_valid <= '1';
      core_t := 0;
      loop
        tick;
        exit when cw_ready = '1';
        core_t := core_t + 1;
        assert core_t < 100000 report "FAIL core write timeout" severity failure;
      end loop;
      cw_valid <= '0';
      tick;
      axi_mem.rset(16#F9000# + 5 + w * 256, x"5A5AA5A5");
      mem_inj_b <= '1';
      wr(C_OFF_MEM_CTRL, x"00000001");
      core_t := 0;
      loop
        rd(C_OFF_MEM_STATUS, x1);
        exit when x1(2) = '1';
        core_t := core_t + 1;
        assert core_t < 20000 report "FAIL no flush done in MEM_STATUS (E2)" severity failure;
        tick(10);
      end loop;
      wait_quiet;
      mem_inj_b <= '0';
      rd(C_OFF_MEM_STATUS, x1);
      chk(x1(1) = '1', "E2: MEM_STATUS error bit after a write response error " & integer'image(w) & ": " &
          to_hstring(x1));
      wr(C_OFF_MEM_STATUS, x"00000004");
      rd(C_OFF_MEM_STATUS, x1);
      chk(x1(1) = '1' and x1(2) = '0', "E2: MEM_STATUS error bit is sticky, FLUSH_DONE cleared " & integer'image(w) &
          ": " & to_hstring(x1));
      cdiff := axi_mem.count_diff;
      chk(cdiff = 0, "E2: DDR differs from the reference after the write with an error response: " & integer'image(cdiff));
      if w = 0 then
        wr(C_OFF_MEM_STATUS, x"00000002");
        rd(C_OFF_MEM_STATUS, x1);
        chk(x1(1) = '0', "E2: W1C does not clear MEM_STATUS error bit after a write response error: " & to_hstring(x1));
      end if;
    end loop;
    rst <= '1';
    tick(4);
    rst <= '0';
    ext_sel := '0';
    tick(4);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: MEM_STATUS error bit after the second reset");
    -- a response of gs_mem without a read (flag of gs_memarb): the signal m_rvalid is forced for one clock
    wait_quiet;
    spur <= '1'; tick; spur <= '0';
    tick(4);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: MEM_STATUS error bit after a response without a read: " & to_hstring(x1));
    chk(irq = '0', "E2: o_irq after a response without a read");
    wr(C_OFF_MEM_STATUS, x"00000002");
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: W1C does not clear MEM_STATUS error bit after a response without a read: " & to_hstring(x1));
    tick(8);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: error bit of gs_memarb comes back without a new error");
    spur <= '1'; tick; spur <= '0';
    tick(4);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: a new response without a read after the W1C does not set the bit: " & to_hstring(x1));
    -- both flags set: one W1C clears both
    mem_inj_r <= '1';
    for k in 8 to 9 loop
      host_read(16#F8000# + k * 256, wdat);
    end loop;
    wait_quiet;
    mem_inj_r <= '0';
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '1', "E2: MEM_STATUS error bit with both flags set");
    wr(C_OFF_MEM_STATUS, x"00000002");
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: one W1C does not clear both flags: " & to_hstring(x1));
    tick(8);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: one flag comes back after the W1C of both");
    rst <= '1';
    tick(4);
    rst <= '0';
    ext_sel := '0';
    tick(4);
    rd(C_OFF_MEM_STATUS, x1);
    chk(x1(1) = '0', "E2: MEM_STATUS error bit after the third reset");

    ---------------------------------------------------------------------------
    -- F: video timer gs_vtimer in gs_top (VT_ENABLE)
    ---------------------------------------------------------------------------
    if VT_ENABLE then
      wait_quiet;
      rst <= '1';
      tick(4);
      rst <= '0';
      ext_sel := '0';
      -- the reset value of EXT_VSYNC is 0: the timer runs in mode A and makes hsync events without a write
      vtlog.clear;
      tick(line_clk(1, false) + 40);
      chk(vtlog.n_hs >= 1, "VT_ENABLE: no hsync event of the timer after a reset (mode A is the reset mode)");
      ext_sel := '1';                                    -- mode B: the timer waits
      wr_dc(x"00000000");
      wr(C_OFF_CSR, x"0000001F");                        -- clear the events of mode A
      tick(6);
      -- the ports i_vsync, i_hsint and i_field have no function: no event, no count
      pulse(t_vsync);
      pulse(t_hsint);
      t_field <= '1';
      tick(6);
      rd(C_OFF_CSR, x1);
      chk(x1(3 downto 2) = "00", "VT_ENABLE: i_vsync or i_hsint gave an event, CSR " & to_hstring(x1));
      chk(x1(13) = '0', "VT_ENABLE: i_field gave FIELD, CSR " & to_hstring(x1));
      rd_eq(C_OFF_VSYNC_COUNT, x"00000000", "VT_ENABLE: i_vsync gave a count");
      chk(mon_vs = 0, "VT_ENABLE: i_vsync gave a vsync event");
      t_field <= '0';
      tick(4);
      wr(C_OFF_IMR, x"00007700");                        -- VSMSK = 0
      vt_mode_a('0', '1');
      vt_mode_a('0', '0');
      vt_mode_a('1', '1');
      vt_mode_a('1', '0');
      vt_mode_b;
      wr(C_OFF_IMR, x"00007F00");
      tick(4);
    end if;

    ---------------------------------------------------------------------------
    -- end
    ---------------------------------------------------------------------------
    chk(fb_err = 0, "frame buffer slave has " & integer'image(fb_err) & " errors");
    chk(gs_err = 0, "GIF slave has " & integer'image(gs_err) & " errors");
    chk(sink_err = 0, "the sink found " & integer'image(sink_err) & " wrong quadwords");
    chk(irq = '0', "o_irq at the end");
    if VT_ENABLE then
      say("gs_top_tb: video timer (VT_CLK_HZ " & integer'image(VT_CLK_HZ) & "): mode A 4 modes of 3 fields, mode B " &
          integer'image(vtlog.n_ext) & " pulses");
    end if;
    say("gs_top_tb: " & integer'image(frames) & " frames (" & integer'image(inactive) & " without picture, " &
        integer'image(skipped) & " skipped, " & integer'image(hostf) & " with host writes, " & integer'image(autof) &
        " with AUTO, " & integer'image(dropf) & " with an AXI error), " & integer'image(pixels) & " pixels, " &
        integer'image(sink_n) & " GIF quadwords, " & integer'image(gs_bursts) & " GIF bursts (at most " &
        integer'image(gs_max_open) & " open), " & integer'image(fb_bursts) & " frame buffer bursts, " &
        integer'image(host_words) & " host words, " & integer'image(clocks) & " clocks, cache access in phase E " &
        integer'image(acc_e) & " miss " & integer'image(miss_e));
    say("gs_top_tb: GIF idle interrupt: " & integer'image(idle_rises) & " rises, shortest distance " &
        integer'image(idle_min) & " clocks (limit " & integer'image(IDLE_MIN_DIST) & "), " &
        integer'image(n_split) & " frame with a held response, E2 with read, write and spurious response errors");
    chk(stall_clk >= STALL_MIN, "stall clocks " & integer'image(stall_clk) & ", expected at least " & integer'image(STALL_MIN));
    say("gs_top_tb: display chain stall: " & integer'image(stall_clk) & " clocks where gs_fbout held a pixel of gs_pcrtc");
    say(integer'image(nchk) & " checks, " & integer'image(nerr) & " errors");
    assert nerr = 0 report "FAIL gs_top" severity failure;
    report "PASS gs_top";
    finish;
    wait;
  end process main;

end architecture sim;
