-------------------------------------------------------------------------------
-- Title      : Video timer: vsync, hsync and field source of the FPGA GS (PLAN M5)
-- File       : gs_vtimer.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This unit makes the video events of the GS: the vsync pulse, the hsync pulse
-- (HSINT) and the FIELD bit (CSR bit 13). The outputs connect to i_vsync,
-- i_hsint and i_field of gs_top. The unit has one clock domain (clk, the GS
-- clock). The reset is synchronous and active high. All outputs are registers.
-- Each pulse is one clock long.
--
-- Modes:
--   The input i_ext_sel selects the mode. It must come from a register in the
--   domain of clk (for example a bit of gs_regs).
--   Mode A (i_ext_sel = '0'): internal timer. The unit counts lines and makes
--     the vsync at the PS2 rate.
--   Mode B (i_ext_sel = '1'): external vsync. The unit makes o_vsync from the
--     asynchronous input i_ext_vsync of the video timing.
--
-- Mode A, line timer:
--   The line timer is the master. An accumulator adds NUM in each clock. If
--   the sum reaches DEN, the unit subtracts DEN and a line tick occurs. Thus
--   the line rate is exactly CLK_HZ * NUM / DEN and has no drift over time. The
--   unit does not divide at run time. The generic CLK_HZ gives NUM and DEN at
--   elaboration. The unit removes the common factor of both values.
--     NTSC: line rate 15750000 / 1001 Hz (15734.27 Hz, the same as 4.5 MHz / 286).
--           NUM / DEN = 2250000 / (143 * CLK_HZ).
--     PAL:  line rate 15625 Hz. NUM / DEN = 15625 / CLK_HZ.
--   Example, CLK_HZ = 250 MHz: NTSC 9 / 143000 (a line has 15888.89 clocks),
--   PAL 1 / 16000.
--   The vsync is the line tick that ends a field. The number of lines in a
--   field depends on the mode (a frame has 525 lines in NTSC and 625 lines in PAL):
--     Interlace (INT = 1): field 0 has 263 lines (NTSC) or 313 lines (PAL).
--                          Field 1 has 262 lines (NTSC) or 312 lines (PAL).
--     No interlace (INT = 0): NTSC_PROG_LINES (263) or PAL_PROG_LINES (313).
--   With interlace, two fields take exactly 525 (625) lines. Thus the average
--   field rate is exactly 60000 / 1001 Hz (59.94 Hz) in NTSC and exactly 50 Hz
--   in PAL. Without interlace, the field rate is the line rate divided by 263
--   (59.83 Hz) or by 313 (49.92 Hz). The defaults of the two progressive line
--   counts are an assumption. The author did not measure them on a console.
--   The generics accept 262 and 312 also.
--   A vsync tick is also a line tick: o_vsync and o_hsync are '1' in the same
--   clock. This clock is line 0 of the new field. A field of N lines has N
--   hsync pulses: the pulse of its own line 0 and N - 1 more.
--   The phase of the accumulator stays over the fields. The unit sets the
--   phase to 0 only in these cases: a reset, a change of i_ext_sel, and a
--   vsync with a new value of i_pal.
--
-- Mode B, external vsync:
--   The input i_ext_vsync is asynchronous to clk. Two flip-flops (ASYNC_REG)
--   synchronize it. A third flip-flop and an edge detector give one pulse in
--   the clk domain for the active edge of the input. The output o_vsync comes
--   2 to 3 clocks after the edge at the input (the first flip-flop takes the
--   input at the first clock after the edge). Each edge gives one pulse. The
--   pulse at the input must be 2 clocks long or more. Two pulses must be 3
--   clocks apart or more. A vsync of a video timing is many clocks long.
--   The generic EXT_INVERT = false selects the rising edge. EXT_INVERT = true
--   selects the falling edge (an active-low vsync).
--   Each external vsync starts a new field. o_vsync and o_hsync pulse (line 0),
--   and the line counter and the phase of the line timer go to 0. The unit then
--   makes the hsync pulses at the line rate (as in mode A) up to the last line
--   of the field. After the last line, it makes no hsync pulse until the next
--   external vsync. Thus a field of the video timing that is shorter than the
--   PS2 field loses its last lines. A longer field has no hsync pulse at its end.
--   A line pulse can come in the clock before an external vsync. Then the unit
--   makes no second o_hsync pulse, because two pulses in a row would give a pulse
--   of two clocks. In this case o_vsync comes one clock after an o_hsync pulse.
--   The user takes that pulse as line 0 of the new field. This case occurs only
--   in mode B.
--   After a reset or after a change of i_ext_sel to '1', the unit waits for the
--   first external vsync. It makes no hsync pulse before that vsync.
--
--   Signal in the base system (read on 2026-11-08):
--   The ZCU106 design (firmware/targets/zcu106/scripts/2025.2/zcu106_hdmi.tcl)
--   has no vsync pin. The video timing is inside the subsystem v_hdmi_tx_ss
--   (line 709, C_VID_INTERFACE 0, AXI4-Stream input). The only frame signal in
--   the PL is
--     frmbuf_rd/interrupt   (lines 892 and 893, connected to irq_cat/In4)
--   This is the interrupt of v_frmbuf_rd in the clock domain of
--   frmbuf_rd/ap_clk (pl_clk1, 300 MHz, lines 995 to 1001). It comes at the end
--   of the frame read of the DRM plane, thus once for each displayed frame. An
--   HLS interrupt stays high until software clears it (standard behavior of
--   the Xilinx HLS blocks, not checked in this repository). Thus the rising
--   edge is a frame event only if the driver clears the interrupt in each
--   frame. Use EXT_INVERT = false for this signal.
--   A generic HDMI block with a timing generator (v_tc and v_axi4s_vid_out) has
--   the real vsync (pin vid_vsync, domain pix_clk). For the ZCU106, such a
--   timing generator would be the best source. Measure its polarity first.
--
-- Mode change:
--   i_pal and i_interlace come from gs_regs (DISP_CTRL bit 2 PAL, SMODE2 bit 0
--   INT). The unit takes both values at each vsync pulse, in mode A and in
--   mode B. Thus a change of the inputs starts at a field boundary. The field
--   in progress ends with the old line count and the old line rate.
--   A change of i_ext_sel acts at once (restart). The unit takes i_pal and
--   i_interlace, and sets FIELD, the line counter and the phase to 0. It makes
--   no vsync pulse. In mode A, the first vsync comes after a whole field. In
--   mode B, the unit waits for the first external vsync.
--
-- FIELD:
--   o_field changes at each vsync pulse, with the same clock edge as o_vsync.
--   If the new INT value is 1, o_field toggles. If it is 0, o_field is 0. After
--   a reset or a restart o_field is 0. Thus field 0 (the long field with
--   interlace) comes first. This FIELD rule is an assumption. It is not checked
--   on a console.
--
-- Frame counter:
--   o_frame_cnt counts the o_vsync pulses. It has CNT_W bits, wraps, and goes
--   to 0 at a reset. With interlace it counts fields.
--
-- Ports:
--   i_ext_sel     '0' internal timer, '1' external vsync
--   i_ext_vsync   asynchronous vsync of the video timing (mode B)
--   i_pal         '1' PAL, '0' NTSC (gs_regs o_disp_pal)
--   i_interlace   '1' interlace (gs_regs o_smode2 bit 0)
--   o_vsync       pulse, one clock, start of a field (to i_vsync of gs_top)
--   o_hsync       pulse, one clock, start of a line (to i_hsint of gs_top)
--   o_field       FIELD bit (to i_field of gs_top)
--   o_frame_cnt   counter of the vsync pulses
--
-- Generics:
--   CLK_HZ           clock frequency in Hz (100 kHz to 1 GHz). CLK_HZ / gcd(CLK_HZ,
--                    2250000) must be 7000000 or less (an assert checks it).
--                    Good values: 250 MHz, 200 MHz, 148.5 MHz, 100 MHz.
--   CNT_W            width of o_frame_cnt
--   NTSC_PROG_LINES  lines of a field without interlace in NTSC (262 or 263)
--   PAL_PROG_LINES   lines of a field without interlace in PAL (312 or 313)
--   EXT_INVERT       active level of i_ext_vsync (false: high)
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_vtimer is
  generic (
    CLK_HZ          : positive range 100_000 to 1_000_000_000 := 250_000_000;
    CNT_W           : positive range 1 to 32 := 32;
    NTSC_PROG_LINES : natural range 262 to 263 := 263;
    PAL_PROG_LINES  : natural range 312 to 313 := 313;
    EXT_INVERT      : boolean := false
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                        -- synchronous, active high
    i_ext_sel   : in  std_logic;                        -- '0' internal timer, '1' external vsync
    i_ext_vsync : in  std_logic;                        -- asynchronous vsync of the video timing
    i_pal       : in  std_logic;                        -- '1' PAL, '0' NTSC
    i_interlace : in  std_logic;                        -- '1' interlace (SMODE2 INT)
    o_vsync     : out std_logic;                        -- pulse, one clock
    o_hsync     : out std_logic;                        -- pulse, one clock
    o_field     : out std_logic;
    o_frame_cnt : out std_logic_vector(CNT_W - 1 downto 0)
  );
end entity gs_vtimer;

architecture rtl of gs_vtimer is

  function f_gcd(a, b : natural) return natural is
    variable x : natural := a;
    variable y : natural := b;
    variable t : natural;
  begin
    while y /= 0 loop
      t := x mod y;
      x := y;
      y := t;
    end loop;
    return x;
  end function f_gcd;

  function f_min(a, b : natural) return natural is
  begin
    if a < b then return a; else return b; end if;
  end function f_min;

  function f_max(a, b : natural) return natural is
  begin
    if a > b then return a; else return b; end if;
  end function f_max;

  -- the ratios of the line timers (NUM / DEN lines in each clock)
  constant C_NTSC_G   : positive := f_gcd(2_250_000, CLK_HZ);
  constant C_NTSC_Q   : natural  := CLK_HZ / C_NTSC_G;
  constant C_NTSC_NUM : positive := 2_250_000 / C_NTSC_G;
  constant C_NTSC_DEN : positive := 143 * f_min(C_NTSC_Q, 7_000_000);   -- limit: no overflow (see the assertion)
  constant C_PAL_G    : positive := f_gcd(15_625, CLK_HZ);
  constant C_PAL_NUM  : positive := 15_625 / C_PAL_G;
  constant C_PAL_DEN  : positive := CLK_HZ / C_PAL_G;
  -- the accumulator is an integer with a range (the synthesis makes the width from it)
  constant C_DEN_MAX  : positive := f_max(C_NTSC_DEN, C_PAL_DEN);
  constant C_NUM_MAX  : positive := f_max(C_NTSC_NUM, C_PAL_NUM);

  -- level of the input without a vsync
  function f_idle(inv : boolean) return std_logic is
  begin
    if inv then return '1'; else return '0'; end if;
  end function f_idle;
  constant C_IDLE : std_logic := f_idle(EXT_INVERT);

  -- lines of the field with the given mode
  function f_lines(pal, int, fld : std_logic) return natural is
  begin
    if int = '0' then
      if pal = '1' then return PAL_PROG_LINES; else return NTSC_PROG_LINES; end if;
    elsif pal = '1' then
      if fld = '0' then return 313; else return 312; end if;
    else
      if fld = '0' then return 263; else return 262; end if;
    end if;
  end function f_lines;

  signal ext_s1, ext_s2, ext_s3 : std_logic := C_IDLE;
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of ext_s1 : signal is "TRUE";
  attribute ASYNC_REG of ext_s2 : signal is "TRUE";
  signal ext_edge   : std_logic;
  signal ext_q      : std_logic := '0';                  -- i_ext_sel of the last clock
  signal hold       : std_logic := '0';                  -- '1': no line tick (mode B, wait for vsync)
  signal cur_pal    : std_logic := '0';
  signal cur_int    : std_logic := '0';
  signal field      : std_logic := '0';
  signal acc        : natural range 0 to C_DEN_MAX := 0;     -- always less than DEN
  signal line_cnt   : natural range 0 to 511 := 0;
  signal cnt        : unsigned(CNT_W - 1 downto 0) := (others => '0');
  signal vsync_r    : std_logic := '0';
  signal hsync_r    : std_logic := '0';
  signal num_s      : natural range 0 to C_NUM_MAX := 0;
  signal den_s      : natural range 0 to C_DEN_MAX := 0;
  -- the ranges of diff and acc_next have a margin for the clocks in which the signals are not stable
  signal diff       : integer range -(C_DEN_MAX + C_NUM_MAX) to C_DEN_MAX + C_NUM_MAX := 0;   -- acc + NUM - DEN
  signal tick       : std_logic;
  signal acc_next   : natural range 0 to C_DEN_MAX + C_NUM_MAX := 0;
  signal last_line  : natural range 0 to 511 := 0;
  signal at_last    : std_logic;

begin

  -- CLK_HZ / gcd(2250000, CLK_HZ) must be 7000000 or less, else the limit of C_NTSC_DEN changes the NTSC rate
  -- (KNOWLEDGE K67: 199980010 gave 171 Hz in place of 59.94 Hz). Use a frequency with a large common factor.
  assert C_NTSC_Q <= 7_000_000
    report "gs_vtimer: CLK_HZ " & integer'image(CLK_HZ) & " gives a wrong NTSC rate, use a round frequency"
    severity failure;

  o_vsync     <= vsync_r;
  o_hsync     <= hsync_r;
  o_field     <= field;
  o_frame_cnt <= std_logic_vector(cnt);

  ---------------------------------------------------------------------------
  -- Synchronizer and edge detector of the external vsync
  ---------------------------------------------------------------------------
  p_sync : process (clk)
  begin
    if rising_edge(clk) then
      ext_s1 <= i_ext_vsync;
      ext_s2 <= ext_s1;
      ext_s3 <= ext_s2;
    end if;
  end process p_sync;

  ext_edge <= (ext_s2 and not ext_s3) when not EXT_INVERT else (ext_s3 and not ext_s2);

  ---------------------------------------------------------------------------
  -- Line accumulator: tick if acc + NUM >= DEN
  ---------------------------------------------------------------------------
  num_s    <= C_PAL_NUM when cur_pal = '1' else C_NTSC_NUM;
  den_s    <= C_PAL_DEN when cur_pal = '1' else C_NTSC_DEN;
  diff     <= acc + num_s - den_s;
  tick     <= '1' when diff >= 0 else '0';
  acc_next <= diff when diff >= 0 else acc + num_s;

  last_line <= f_lines(cur_pal, cur_int, field) - 1;
  at_last   <= '1' when line_cnt = last_line else '0';

  ---------------------------------------------------------------------------
  -- Timer: lines, fields, mode
  ---------------------------------------------------------------------------
  p_timer : process (clk)
    variable v_tick : boolean;
    variable v_nf   : boolean;
  begin
    if rising_edge(clk) then
      vsync_r <= '0';
      hsync_r <= '0';
      ext_q   <= i_ext_sel;
      v_tick  := tick = '1';             -- no tick in hold: acc is 0 and NUM < DEN
      v_nf    := (i_ext_sel = '1' and ext_edge = '1') or
                 (i_ext_sel = '0' and v_tick and at_last = '1');
      if rst = '1' then
        hold     <= i_ext_sel;
        ext_q    <= i_ext_sel;
        acc      <= 0;
        line_cnt <= 0;
        field    <= '0';
        cur_pal  <= i_pal;
        cur_int  <= i_interlace;
        cnt      <= (others => '0');
      elsif i_ext_sel /= ext_q then
        -- restart after a change of the mode
        hold     <= i_ext_sel;
        acc      <= 0;
        line_cnt <= 0;
        field    <= '0';
        cur_pal  <= i_pal;
        cur_int  <= i_interlace;
      elsif v_nf then
        -- start of a field
        vsync_r  <= '1';
        hsync_r  <= not hsync_r;       -- no second pulse in the clock after a line pulse
        cnt      <= cnt + 1;
        line_cnt <= 0;
        hold     <= '0';
        cur_pal  <= i_pal;
        cur_int  <= i_interlace;
        field    <= (not field) and i_interlace;
        if i_ext_sel = '1' or i_pal /= cur_pal then
          acc <= 0;
        else
          acc <= acc_next;
        end if;
      elsif v_tick then
        acc <= acc_next;
        if at_last = '0' then
          line_cnt <= line_cnt + 1;
          hsync_r  <= '1';
        end if;                        -- else mode B: no more pulse until the next vsync
      elsif hold = '0' then
        acc <= acc_next;
      else
        acc <= 0;
      end if;
    end if;
  end process p_timer;

end architecture rtl;
