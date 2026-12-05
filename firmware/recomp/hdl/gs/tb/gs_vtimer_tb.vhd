-------------------------------------------------------------------------------
-- Title      : Testbench of gs_vtimer (PLAN M5)
-- File       : gs_vtimer_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Self-checking test of gs_vtimer. A monitor process has a reference model of
-- the unit. It uses only the inputs and the outputs of the unit and the
-- rational line rate of the specification (15750000 / 1001 Hz for NTSC and
-- 15625 Hz for PAL). It does not use the accumulator constants of the unit.
-- The model checks at each clock:
--  * Each hsync pulse (line tick) comes at the clock that the exact rate gives:
--    tick j at ceil(j * 1001 * CLK_HZ / 15750000) clocks (NTSC) or
--    ceil(j * CLK_HZ / 15625) clocks (PAL) after the start of the phase. The
--    phase starts at a reset, at a restart (change of i_ext_sel), at a PAL change
--    at a vsync and at each external vsync. Thus the period has no drift over
--    all fields of a phase. (The check uses real numbers, exact for these values.)
--  * The number of hsync pulses of each field (263 and 262, 313 and 312, or the
--    progressive count) and the FIELD toggle in interlace, FIELD = 0 without it.
--  * o_vsync is always together with o_hsync. A pulse is one clock long.
--  * o_frame_cnt counts the vsync pulses (also its wrap).
--  * The mode (PAL, interlace) changes only at a vsync pulse. The model takes the
--    value of the inputs of the clock in which the pulse comes out.
--  * Mode B: the inputs i_ext_vsync come from a generator with its own clock
--    period (6.734 ns, the clock has 10 ns) and random phase, width and
--    distance. Each edge gives exactly one o_vsync pulse in the same order. The
--    pulse comes 2 to 4 clocks after the edge. A pulse without an edge and an
--    edge without a pulse are errors. The hsync pulses of a B field follow the
--    line rate and stop after the last line (the model counts them exactly).
-- The phases: NTSC interlace (N_FIELDS fields), NTSC without interlace, PAL
-- with interlace, PAL without interlace, back to NTSC, N_RANDOM random changes of
-- PAL and interlace at random clocks, then mode B (N_EXT external fields with
-- random changes of PAL and interlace), back to A, B again with a reset in the
-- middle, and A with a reset. QUICK = true runs only the first phase (N_FIELDS may
-- be 0), then 60 NTSC lines, a reset with PAL and 60 PAL lines.
-- CLK_HZ is the generic of the unit. It is a scaled value (the clock of the test
-- is 100 MHz). It sets the number of clocks of a line. The default 200 kHz gives
-- 12.7 clocks for an NTSC line. A run with CLK_HZ = 250 MHz, QUICK = true and
-- N_FIELDS = 0 tests the constants of the real design (about 2 million clocks).
-- The testbench writes "N checks, M errors" and gives severity failure at the
-- end if M is not 0.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.env.all;

entity gs_vtimer_tb is
  generic (
    CLK_HZ          : natural := 200_000;      -- clock frequency given to the unit (scaled)
    CNT_W           : positive := 8;           -- width of the frame counter (wraps in the test)
    N_FIELDS        : natural := 300;          -- fields of the first phase
    N_RANDOM        : natural := 80;           -- random changes of PAL and INT
    N_EXT           : natural := 90;           -- external fields (mode B)
    QUICK           : boolean := false;        -- only the first phase and the line test
    EXT_INVERT      : boolean := false;        -- active-low external vsync
    NTSC_PROG_LINES : natural range 262 to 263 := 263;
    PAL_PROG_LINES  : natural range 312 to 313 := 313;
    SEED            : positive := 1
  );
end entity gs_vtimer_tb;

architecture sim of gs_vtimer_tb is

  constant T_CLK : time := 10 ns;
  constant T_EXT : time := 6734 ps;
  constant LOG_N : natural := 8192;
  -- limit of the clocks without a pulse: 3 fields of PAL (a stalled unit gives a failure)
  constant C_STALL : natural := natural(3.0 * 313.0 * real(CLK_HZ) / 15625.0) + 1000;

  function f_idle(inv : boolean) return std_logic is
  begin
    if inv then return '1'; else return '0'; end if;
  end function f_idle;
  constant C_IDLE : std_logic := f_idle(EXT_INVERT);
  constant C_ACT  : std_logic := not C_IDLE;

  -- nominal length of an NTSC field in clocks (at most 4000 for the generator)
  constant F_NOM : real := 262.5 * 1001.0 * real(CLK_HZ) / 15750000.0;
  constant F_CLK : real := realmin(4000.0, F_NOM);

  type time_vec is array (0 to LOG_N - 1) of time;

  type stats_t is protected
    procedure pass;
    procedure fail (msg : string);
    impure function n_checks return natural;
    impure function n_errors return natural;
  end protected stats_t;

  type stats_t is protected body
    variable nchk : natural := 0;
    variable nerr : natural := 0;
    procedure pass is
    begin
      nchk := nchk + 1;
    end procedure pass;
    procedure fail (msg : string) is
    begin
      nchk := nchk + 1;
      nerr := nerr + 1;
      if nerr <= 30 then
        report "ERROR: " & msg severity error;
      end if;
    end procedure fail;
    impure function n_checks return natural is
    begin
      return nchk;
    end function n_checks;
    impure function n_errors return natural is
    begin
      return nerr;
    end function n_errors;
  end protected body stats_t;

  shared variable stats : stats_t;

  signal clk         : std_logic := '0';
  signal rst         : std_logic := '1';
  signal ext_sel     : std_logic := '0';
  signal ext_vs      : std_logic := C_IDLE;
  signal pal         : std_logic := '0';
  signal int         : std_logic := '1';
  signal vsync       : std_logic;
  signal hsync       : std_logic;
  signal field       : std_logic;
  signal fcnt        : std_logic_vector(CNT_W - 1 downto 0);
  signal hold_off    : std_logic := '0';           -- the generator makes no new edge
  signal ext_log     : time_vec := (others => 0 ns);
  signal ext_n       : natural := 0;
  signal done        : boolean := false;

  -- reference: number of lines of a field (the numbers are written again on purpose)
  function r_lines (p, i, f : std_logic) return natural is
  begin
    if i = '0' then
      if p = '1' then return PAL_PROG_LINES; else return NTSC_PROG_LINES; end if;
    elsif p = '1' then
      if f = '0' then return 313; else return 312; end if;
    else
      if f = '0' then return 263; else return 262; end if;
    end if;
  end function r_lines;

  -- reference: clock of the line tick j after the start of a phase (exact values)
  function r_tick (j : natural; p : std_logic) return natural is
    variable a : real;
  begin
    if p = '1' then
      a := real(j) * real(CLK_HZ) / 15625.0;
    else
      a := real(j) * 1001.0 * real(CLK_HZ) / 15750000.0;
    end if;
    return natural(ceil(a));
  end function r_tick;

begin

  clk <= not clk after T_CLK / 2;

  ---------------------------------------------------------------------------
  -- Unit under test
  ---------------------------------------------------------------------------
  dut : entity work.gs_vtimer
    generic map (
      CLK_HZ => CLK_HZ, CNT_W => CNT_W, NTSC_PROG_LINES => NTSC_PROG_LINES,
      PAL_PROG_LINES => PAL_PROG_LINES, EXT_INVERT => EXT_INVERT
    )
    port map (
      clk => clk, rst => rst, i_ext_sel => ext_sel, i_ext_vsync => ext_vs,
      i_pal => pal, i_interlace => int,
      o_vsync => vsync, o_hsync => hsync, o_field => field, o_frame_cnt => fcnt
    );

  ---------------------------------------------------------------------------
  -- Generator of the external vsync: own clock period, random phase
  ---------------------------------------------------------------------------
  p_ext : process
    variable s1    : positive := SEED;
    variable s2    : positive := SEED + 77;
    variable r     : real;
    variable k     : natural := 0;
    variable n_idle, n_act : natural;
    constant N_MIN  : natural := natural(0.3 * F_CLK * 10000.0 / 6734.0);
    constant N_SPAN : natural := natural(1.1 * F_CLK * 10000.0 / 6734.0);
  begin
    ext_vs <= C_IDLE;
    while not done loop
      uniform(s1, s2, r);
      n_idle := N_MIN + natural(floor(r * real(N_SPAN)));
      wait for n_idle * T_EXT;
      while hold_off = '1' loop
        wait for T_EXT;
      end loop;
      ext_vs <= C_ACT;
      ext_log(k mod LOG_N) <= now;
      k := k + 1;
      ext_n <= k;
      uniform(s1, s2, r);
      n_act := 8 + natural(floor(r * 33.0));
      wait for n_act * T_EXT;
      ext_vs <= C_IDLE;
    end loop;
    wait;
  end process p_ext;

  ---------------------------------------------------------------------------
  -- Monitor with the reference model
  ---------------------------------------------------------------------------
  p_mon : process
    variable cyc     : natural := 0;
    variable armed   : boolean := false;
    variable reported : boolean := false;
    variable m_pal   : std_logic := '0';
    variable m_int   : std_logic := '0';
    variable m_field : std_logic := '0';
    variable m_sel   : std_logic := '0';
    variable m_hold  : boolean := false;
    variable m_base  : natural := 0;
    variable m_j     : natural := 0;
    variable m_lines : natural := 1;
    variable m_cnt   : natural := 0;
    variable m_l0    : natural := 1;           -- 1: the pulse of line 0 was made
    variable m_cnt_v : std_logic_vector(CNT_W - 1 downto 0) := (others => '0');
    variable p_vs    : std_logic := '0';
    variable p_hs    : std_logic := '0';
    variable p_pal   : std_logic := '0';
    variable p_int   : std_logic := '0';
    variable ext_ptr : natural := 0;
    variable n_new   : natural;
    variable n_lin   : natural;
    variable e_pal   : std_logic;
    variable e_int   : std_logic;
    variable e_fld   : std_logic;
    variable e_clk   : natural;
    variable lat     : time;
    variable lat_min : time := 1 sec;
    variable lat_max : time := 0 sec;
    variable cnt_a_vs, cnt_b_vs, cnt_hs, cnt_cut, cnt_int0, cnt_pal, cnt_merge : natural := 0;

    procedure chk (ok : boolean; what : string; got, expd : integer) is
    begin
      if ok then
        stats.pass;
      else
        stats.fail(what & ": got " & integer'image(got) & ", expected " & integer'image(expd) &
                   " (clock " & integer'image(cyc) & ")");
      end if;
    end procedure chk;

    -- invariant that holds in each clock (counted only if it fails)
    procedure inv (ok : boolean; what : string) is
    begin
      if not ok then
        stats.fail(what & " (clock " & integer'image(cyc) & ")");
      end if;
    end procedure inv;

    procedure restart_model (new_sel : std_logic; clear_cnt : boolean) is
    begin
      m_pal := pal; m_int := int; m_field := '0'; m_sel := new_sel;
      m_hold := new_sel = '1';
      m_base := cyc + 1; m_j := 0; m_lines := 1; m_l0 := 1;
      if clear_cnt then
        m_cnt := 0;
        m_cnt_v := (others => '0');
      end if;
      ext_ptr := ext_n;
    end procedure restart_model;

  begin
    wait until rising_edge(clk);
    cyc := cyc + 1;
    if armed then
      -- widths of the pulses and the pair vsync + hsync
      inv(not (vsync = '1' and p_vs = '1'), "o_vsync longer than one clock");
      inv(not (hsync = '1' and p_hs = '1'), "o_hsync longer than one clock");
      inv(field = m_field or vsync = '1', "o_field changed outside of a vsync");
      inv(fcnt = m_cnt_v or vsync = '1', "o_frame_cnt changed outside of a vsync");
      -- mode B: an edge that gave no pulse in time
      if m_sel = '1' and ext_ptr < ext_n then
        if now - ext_log(ext_ptr mod LOG_N) > 4 * T_CLK then
          stats.fail("edge of i_ext_vsync without o_vsync pulse (clock " & integer'image(cyc) & ")");
          ext_ptr := ext_ptr + 1;
        end if;
      end if;

      if hsync = '1' then
        cnt_hs := cnt_hs + 1;
      end if;
      if vsync = '1' then
        -- start of a new field. An hsync pulse in the clock before replaces the pulse of line 0 (mode B).
        if hsync = '1' then
          n_lin := 1;
        else
          n_lin := 0;
          cnt_merge := cnt_merge + 1;
          chk(m_sel = '1' and p_hs = '1', "vsync without hsync in the same or the clock before", 0, 1);
        end if;
        if m_sel = '0' then
          cnt_a_vs := cnt_a_vs + 1;
          chk(not m_hold, "A: vsync while the unit holds", 0, 0);
          e_clk := m_base + r_tick(m_j + 1, m_pal);
          chk(cyc = e_clk, "A: clock of the vsync tick", cyc, e_clk);
          chk(m_lines = r_lines(m_pal, m_int, m_field), "A: lines of the field",
              m_lines, r_lines(m_pal, m_int, m_field));
        else
          cnt_b_vs := cnt_b_vs + 1;
          -- edge and latency
          if ext_ptr < ext_n then
            lat := (now - T_CLK) - ext_log(ext_ptr mod LOG_N);
            if lat < lat_min then lat_min := lat; end if;
            if lat > lat_max then lat_max := lat; end if;
            chk(lat >= 2 * T_CLK and lat <= 4 * T_CLK, "B: latency of the vsync (ps)",
                integer(lat / 1 ps), 3 * integer(T_CLK / 1 ps));
            ext_ptr := ext_ptr + 1;
          else
            stats.fail("o_vsync pulse without an edge of i_ext_vsync (clock " & integer'image(cyc) & ")");
          end if;
          if not m_hold then
            -- lines that fit in the time of this field (the tick of this clock is lost)
            n_new := 1;
            while n_new < r_lines(m_pal, m_int, m_field) and
                  m_base + r_tick(n_new, m_pal) <= cyc - 1 loop
              n_new := n_new + 1;
            end loop;
            if n_new < r_lines(m_pal, m_int, m_field) then cnt_cut := cnt_cut + 1; end if;
            n_new := n_new - 1 + m_l0;     -- the pulse of line 0 is missing after a merge
            chk(m_lines = n_new, "B: hsync pulses of the field", m_lines, n_new);
          end if;
        end if;
        -- new field: the mode comes from the inputs of the clock before
        e_pal := p_pal;
        e_int := p_int;
        e_fld := (not m_field) and e_int;
        if m_sel = '1' or e_pal /= m_pal then
          m_base := cyc;
          m_j := 0;
        else
          m_j := m_j + 1;
        end if;
        m_pal := e_pal; m_int := e_int; m_field := e_fld;
        m_lines := n_lin; m_l0 := n_lin; m_hold := false;
        m_cnt := m_cnt + 1;
        m_cnt_v := std_logic_vector(to_unsigned(m_cnt mod (2 ** CNT_W), CNT_W));
        if e_int = '0' then cnt_int0 := cnt_int0 + 1; end if;
        if e_pal = '1' then cnt_pal := cnt_pal + 1; end if;
        chk(field = m_field, "o_field at the vsync", std_logic'pos(field), std_logic'pos(m_field));
        chk(fcnt = m_cnt_v, "o_frame_cnt at the vsync", to_integer(unsigned(fcnt)), m_cnt mod (2 ** CNT_W));
      elsif hsync = '1' then
        -- a line of the field
        chk(not m_hold, "hsync pulse while the unit waits for the vsync", 0, 0);
        e_clk := m_base + r_tick(m_j + 1, m_pal);
        chk(cyc = e_clk, "clock of the line tick", cyc, e_clk);
        m_j := m_j + 1;
        m_lines := m_lines + 1;
        chk(m_lines <= r_lines(m_pal, m_int, m_field), "line number inside of the field",
            m_lines, r_lines(m_pal, m_int, m_field));
      end if;
    end if;

    -- events of this clock edge (the effect comes out one clock later)
    if rst = '1' then
      armed := true;
      restart_model(ext_sel, true);
    elsif armed and ext_sel /= m_sel then
      restart_model(ext_sel, false);
    end if;
    p_vs := vsync; p_hs := hsync; p_pal := pal; p_int := int;

    -- end of the test: the stimulus process sets done
    if done and not reported then
      reported := true;
      report "gs_vtimer_tb: A fields " & integer'image(cnt_a_vs) & ", B fields " & integer'image(cnt_b_vs) &
             " (cut by a short external field: " & integer'image(cnt_cut) & ", vsync after a line pulse: " &
             integer'image(cnt_merge) & "), hsync pulses " & integer'image(cnt_hs) &
             ", fields without interlace " & integer'image(cnt_int0) & ", PAL fields " & integer'image(cnt_pal)
             severity note;
      if cnt_b_vs > 0 then
        report "gs_vtimer_tb: latency of o_vsync after the edge: min " & time'image(lat_min) &
               ", max " & time'image(lat_max) severity note;
      end if;
    end if;
  end process p_mon;

  ---------------------------------------------------------------------------
  -- Stimulus
  ---------------------------------------------------------------------------
  p_stim : process
    variable s1 : positive := SEED + 5;
    variable s2 : positive := SEED + 321;
    variable r  : real;

    procedure tick (n : natural := 1) is
    begin
      for i in 1 to n loop
        wait until rising_edge(clk);
      end loop;
    end procedure tick;

    procedure stall (what : string; w : natural) is
    begin
      report "gs_vtimer_tb: FAIL, stall: no " & what & " pulse for " & integer'image(w) & " clocks, " &
             integer'image(stats.n_checks) & " checks, " & integer'image(stats.n_errors) & " errors"
             severity failure;
    end procedure stall;

    procedure wait_vsync (n : natural) is
      variable w : natural;
    begin
      for i in 1 to n loop
        w := 0;
        loop
          wait until rising_edge(clk);
          exit when vsync = '1';
          w := w + 1;
          if w > C_STALL then stall("vsync", w); end if;
        end loop;
      end loop;
    end procedure wait_vsync;

    procedure wait_lines (n : natural) is
      variable w : natural;
    begin
      for i in 1 to n loop
        w := 0;
        loop
          wait until rising_edge(clk);
          exit when hsync = '1';
          w := w + 1;
          if w > C_STALL then stall("hsync", w); end if;
        end loop;
      end loop;
    end procedure wait_lines;

    -- wait for a vsync with FIELD = 1 (INT is set to 1 first): a restart or a reset then starts with FIELD = 1
    procedure wait_field1 is
    begin
      int <= '1';
      wait_vsync(2);
      loop
        exit when field = '1';
        wait_vsync(1);
      end loop;
    end procedure wait_field1;

    procedure rnd_mode is
    begin
      uniform(s1, s2, r);
      if r < 0.5 then pal <= '1'; else pal <= '0'; end if;
      uniform(s1, s2, r);
      if r < 0.6 then int <= '1'; else int <= '0'; end if;
    end procedure rnd_mode;

    -- change of the mode when no external edge is near
    procedure switch_sel (v : std_logic) is
    begin
      hold_off <= '1';
      tick(20);
      ext_sel <= v;
      tick(20);
      hold_off <= '0';
    end procedure switch_sel;

    procedure do_reset (n : natural) is
    begin
      hold_off <= '1';
      tick(20);
      rst <= '1';
      tick(n);
      rst <= '0';
      tick(20);
      hold_off <= '0';
    end procedure do_reset;

  begin
    pal <= '0'; int <= '1'; ext_sel <= '0'; rst <= '1';
    tick(5);
    rst <= '0';

    -- phase 1: NTSC with interlace
    wait_vsync(N_FIELDS);
    if QUICK then
      -- 60 NTSC lines, then a reset with PAL and 60 PAL lines
      wait_lines(60);
      pal <= '1';
      do_reset(3);
      wait_lines(60);
    else
      -- phase 2: NTSC without interlace
      wait_lines(10); int <= '0';
      wait_vsync(6);
      -- phase 3: PAL with interlace (both inputs change in the middle of a field)
      wait_lines(10); pal <= '1'; int <= '1';
      wait_vsync(8);
      -- phase 4: PAL without interlace
      wait_lines(10); int <= '0';
      wait_vsync(6);
      -- phase 5: back to NTSC with interlace
      wait_lines(10); pal <= '0'; int <= '1';
      wait_vsync(6);
      -- phase 6: random changes at random clocks
      for k in 1 to N_RANDOM loop
        uniform(s1, s2, r);
        tick(1 + natural(floor(r * F_CLK * 1.3)));
        rnd_mode;
      end loop;
      wait_vsync(3);

      -- phase 7: external vsync (the changes of the mode start with FIELD = 1)
      wait_field1;
      wait_lines(10);
      switch_sel('1');
      for k in 1 to N_EXT loop
        wait_vsync(1);
        if k mod 3 = 0 then rnd_mode; end if;
      end loop;
      -- phase 8: back to the internal timer
      wait_field1;
      wait_lines(2);
      switch_sel('0');
      wait_vsync(6);
      -- phase 9: external again, with a reset in the middle
      wait_field1;
      wait_lines(10);
      switch_sel('1');
      wait_vsync(5);
      wait_field1;
      do_reset(3);
      wait_vsync(4);
      -- phase 10: a reset of the internal timer in the middle of a field
      wait_field1;
      wait_lines(2);
      switch_sel('0');
      wait_vsync(3);
      wait_field1;
      wait_lines(30);
      rst <= '1'; tick(2); rst <= '0';
      wait_vsync(3);
    end if;

    tick(50);
    done <= true;
    tick(2);
    if stats.n_errors = 0 then
      report "gs_vtimer_tb: PASS, " & integer'image(stats.n_checks) & " checks, 0 errors" severity note;
    else
      report "gs_vtimer_tb: FAIL, " & integer'image(stats.n_checks) & " checks, " &
             integer'image(stats.n_errors) & " errors" severity failure;
    end if;
    finish;
    wait;
  end process p_stim;

end architecture sim;
