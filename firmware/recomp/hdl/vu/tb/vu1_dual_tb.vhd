-------------------------------------------------------------------------------
-- Title      : Testbench of vu1_dual with a record of consecutive VU1 programs (PLAN_PERFORMANCE section 12)
-- File       : vu1_dual_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-15
-------------------------------------------------------------------------------
-- Description:
-- The file has the records of vu1_core_tb (PS2_VU_STATE of the runtime, or vu1_vectors): for each program the start
-- state, and the end state and the XGKICK packets of the interpreter.
-- The testbench does not wait for the end of a program. For each program:
--   - Data memory: it writes only the qwords that are different from the end state of the program before (the
--     writes of VIF1), through the host write port, while the programs before run.
--   - Micro memory and registers: if a value is different from the end state of the program before, the testbench
--     waits until no program runs, and writes the value. The record has no end value of P: the testbench writes P
--     if the start value is different from the start value of the program before.
--   - It starts the program when o_free = '1'.
--   - Record Y: the testbench waits until no program runs. The host writes after this record change qwords that a
--     program before uses (vu1_vectors with CHAIN, or the access list of a game record).
--   - Record A: the start address of the program.
-- A second process takes the qwords of o_gif_* (i_gif_ready is random, RDY_PCT) and compares them with the packets
-- of the interpreter in the order of the programs.
-- After the last program, the testbench compares VF 1 .. 31, ACC, VI 1 .. 15, Q, I, R and the 1024 qwords of the data
-- memory with the end state of the last program. It does not compare the flags (see vu1_dual).
-- Reports the programs, the clocks, and the counters of vu1_dual. NEG = true changes one expected packet qword.
-- SERIAL = true: the testbench waits for the end of each program before the next start (reference clocks).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use std.env.all;

entity vu1_dual_tb is
  generic (
    VECTORS : string := "vu1_vectors.txt";
    NEG     : boolean := false;
    SERIAL  : boolean := false;
    RDY_PCT : natural := 100;
    EXACT   : boolean := true;
    LEAN    : boolean := false;
    PRED    : natural := 8;
    MAXP    : natural := 1000000       -- maximum number of programs
  );
end entity vu1_dual_tb;

architecture sim of vu1_dual_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal start, free, running, done, ret : std_logic := '0';
  signal spc : std_logic_vector(13 downto 0) := (others => '0');
  signal tpc : std_logic_vector(13 downto 0);
  signal npairs, nuns : std_logic_vector(31 downto 0);
  signal top, itop : std_logic_vector(9 downto 0) := (others => '0');
  signal c_we, vf_we, dm_we, vi_we, q_we, i_we, r_we, p_we, st_we, mac_we, clip_we : std_logic := '0';
  signal dm_rdy, dm_idle : std_logic;
  signal c_addr : std_logic_vector(10 downto 0) := (others => '0');
  signal c_data : std_logic_vector(63 downto 0) := (others => '0');
  signal vf_reg, vf_rreg : std_logic_vector(5 downto 0) := (others => '0');
  signal vf_data, vf_rd, dm_wd, dm_rd : std_logic_vector(127 downto 0) := (others => '0');
  signal dm_addr : std_logic_vector(9 downto 0) := (others => '0');
  signal vi_idx : std_logic_vector(3 downto 0) := (others => '0');
  signal vi_wd : std_logic_vector(15 downto 0) := (others => '0');
  signal vi : std_logic_vector(255 downto 0);
  signal wd, q, ir, r : std_logic_vector(31 downto 0) := (others => '0');
  signal gif_v, gif_l : std_logic;
  signal gif_r : std_logic := '1';
  signal gif_d : std_logic_vector(127 downto 0);
  signal c_dual, c_rb, c_pwait, c_copy : std_logic_vector(31 downto 0);
  signal c_ferr : std_logic_vector(31 downto 0);
  signal fin : boolean := false;
  signal n_out, n_perr, n_unsup : natural := 0;

  -- the expected packet qwords (last & data)
  constant QMAX : positive := 8000000;
  type q_t is array (natural range <>) of std_logic_vector(128 downto 0);
  type exp_t is protected
    procedure put(v : std_logic_vector(128 downto 0));
    impure function get(i : natural) return std_logic_vector;
    impure function count return natural;
  end protected exp_t;
  type exp_t is protected body
    type q_p is access q_t;
    variable a : q_p := new q_t(0 to QMAX - 1);
    variable n : natural := 0;
    procedure put(v : std_logic_vector(128 downto 0)) is
    begin
      if n < QMAX then a(n) := v; end if;
      n := n + 1;
    end procedure;
    impure function get(i : natural) return std_logic_vector is
    begin
      return a(i);
    end function;
    impure function count return natural is
    begin
      return n;
    end function;
  end protected body exp_t;
  shared variable exp : exp_t;
begin
  clk <= not clk after 2.5 ns when not fin else '0';

  dut : entity work.vu1_dual
    generic map (EXACT => EXACT, LEAN => LEAN, PRED => PRED)
    port map (clk => clk, rst => rst, i_start => start, i_start_pc => spc, o_free => free, o_running => running,
      o_done => done, o_tpc => tpc, o_pairs => npairs, o_unsup => nuns, o_ret => ret, i_top => top, i_itop => itop,
      o_gif_valid => gif_v, o_gif_data => gif_d, o_gif_last => gif_l, i_gif_ready => gif_r,
      i_h_code_we => c_we, i_h_code_addr => c_addr, i_h_code_data => c_data,
      i_h_vf_we => vf_we, i_h_vf_reg => vf_reg, i_h_vf_data => vf_data, i_h_vf_rreg => vf_rreg, o_h_vf_rd => vf_rd,
      i_h_dm_we => dm_we, i_h_dm_addr => dm_addr, i_h_dm_wd => dm_wd, o_h_dm_rdy => dm_rdy, o_h_dm_idle => dm_idle,
      o_h_dm_rd => dm_rd,
      i_h_vi_we => vi_we, i_h_vi_idx => vi_idx, i_h_vi_wd => vi_wd, o_vi => vi,
      i_h_q_we => q_we, i_h_i_we => i_we, i_h_r_we => r_we, i_h_p_we => p_we, i_h_st_we => st_we,
      i_h_mac_we => mac_we, i_h_clip_we => clip_we, i_h_wd => wd,
      o_q => q, o_i => ir, o_r => r, o_stat_d => open, o_mac => open, o_status => open, o_clip => open,
      o_c_dual => c_dual, o_c_rb => c_rb, o_c_pwait => c_pwait, o_c_copy => c_copy, o_c_ferr => c_ferr);

  -- the packets
  p_out : process (clk)
    variable s1, s2 : positive := 9;
    variable u : real;
    variable e : std_logic_vector(128 downto 0);
  begin
    if rising_edge(clk) then
      if ret = '1' then n_unsup <= n_unsup + to_integer(unsigned(nuns)); end if;
      if gif_v = '1' and gif_r = '1' then
        if n_out >= exp.count then
          n_perr <= n_perr + 1;
          if n_perr < 10 then report "packet qword " & integer'image(n_out) & ": not expected" severity error; end if;
        else
          e := exp.get(n_out);
          if e /= gif_l & gif_d then
            n_perr <= n_perr + 1;
            if n_perr < 10 then
              report "packet qword " & integer'image(n_out) & ": dut " & to_hstring(gif_l & gif_d) & " expected " &
                to_hstring(e) severity error;
            end if;
          end if;
        end if;
        n_out <= n_out + 1;
      end if;
      uniform(s1, s2, u);
      if u * 100.0 < real(RDY_PCT) then gif_r <= '1'; else gif_r <= '0'; end if;
    end if;
  end process p_out;

  process
    file f : text;
    variable st : file_open_status;
    variable l : line;
    variable tag : character;
    variable k, n, kn, progs, errors, t0, t1 : natural := 0;
    variable a, b, c, d : std_logic_vector(31 downto 0);
    variable v128 : std_logic_vector(127 downto 0);
    variable h16 : std_logic_vector(15 downto 0);
    variable h12 : std_logic_vector(11 downto 0);
    variable h24 : std_logic_vector(23 downto 0);
    type mem_t is array (0 to 1023) of std_logic_vector(127 downto 0);
    variable mem : mem_t := (others => (others => 'U'));
    type code_t is array (0 to 2047) of std_logic_vector(63 downto 0);
    variable code : code_t := (others => (others => '0'));
    type vf_t is array (0 to 32) of std_logic_vector(127 downto 0);
    variable vf : vf_t := (others => (others => 'U'));
    type vi_t is array (0 to 15) of std_logic_vector(15 downto 0);
    variable vis : vi_t := (others => (others => 'U'));
    variable sq, si, sr, sp : std_logic_vector(31 downto 0) := (others => 'U');
    variable first : boolean := true;
    variable negd : boolean := false;
    variable now_c : natural := 0;
    procedure tick is begin wait until rising_edge(clk); wait for 1 ns; now_c := now_c + 1; end procedure;
    procedure err (s : string) is
    begin
      errors := errors + 1;
      if errors <= 20 then report "program " & integer'image(progs) & ": " & s severity error; end if;
    end procedure;
    procedure idle is
    begin
      while running = '1' or dm_idle = '0' loop
        tick;
      end loop;
    end procedure;
  begin
    file_open(st, f, VECTORS, read_mode);
    assert st = open_ok report "cannot open " & VECTORS severity failure;
    for j in 0 to 3 loop tick; end loop;
    rst <= '0'; tick;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      case tag is
        when 'P' => read(l, n);
          exit when progs = MAXP;
          if SERIAL then idle; end if;
          progs := progs + 1;
        when 'Y' => idle;                                    -- the changes of the memory wait for the end (sync)
        when 'A' => hread(l, h16); spc <= h16(13 downto 0);
        when 'C' => read(l, k); hread(l, a); hread(l, b);
          if code(k) /= a & b then
            idle;
            code(k) := a & b;
            c_we <= '1'; c_addr <= std_logic_vector(to_unsigned(k, 11)); c_data <= a & b; tick; c_we <= '0';
          end if;
        when 'F' => read(l, k); hread(l, v128);
          if vf(k) /= v128 then
            idle;
            vf(k) := v128;
            vf_we <= '1'; vf_reg <= std_logic_vector(to_unsigned(k, 6)); vf_data <= v128; tick; vf_we <= '0';
          end if;
        when 'V' => read(l, k); hread(l, h16);
          if vis(k) /= h16 then
            idle;
            vis(k) := h16;
            vi_we <= '1'; vi_idx <= std_logic_vector(to_unsigned(k, 4)); vi_wd <= h16; tick; vi_we <= '0';
          end if;
        when 'M' => read(l, k); hread(l, v128);
          if mem(k) /= v128 then
            mem(k) := v128;
            dm_we <= '1'; dm_addr <= std_logic_vector(to_unsigned(k, 10)); dm_wd <= v128;
            while dm_rdy = '0' loop tick; end loop;
            tick; dm_we <= '0';
          end if;
        when 'S' => hread(l, a); hread(l, b); hread(l, c); hread(l, d); hread(l, h12);
          if sq /= a then idle; sq := a; wd <= a; q_we <= '1'; tick; q_we <= '0'; end if;
          if si /= b then idle; si := b; wd <= b; i_we <= '1'; tick; i_we <= '0'; end if;
          if sr /= c then idle; sr := c; wd <= c; r_we <= '1'; tick; r_we <= '0'; end if;
          top <= h12(9 downto 0); hread(l, h12); itop <= h12(9 downto 0);
          hread(l, h16);
          if sp /= d then idle; sp := d; wd <= d; p_we <= '1'; tick; p_we <= '0'; end if;
          if first then
            wd <= x"0000" & h16; mac_we <= '1'; tick; mac_we <= '0';
            hread(l, h12); wd <= x"00000" & h12; st_we <= '1'; tick; st_we <= '0';
            hread(l, h24); wd <= x"00" & h24; clip_we <= '1'; tick; clip_we <= '0';
            first := false;
          end if;
        when 'G' =>
          if SERIAL then idle; end if;
          if t0 = 0 then t0 := now_c; end if;
          while free = '0' loop tick; end loop;
          start <= '1'; tick; start <= '0';
        when 'f' => read(l, k); hread(l, v128); vf(k) := v128;
        when 'v' => read(l, k); hread(l, h16); vis(k) := h16;
        when 'm' => read(l, k); hread(l, v128); mem(k) := v128;
        when 's' => hread(l, a); hread(l, b); hread(l, c); sq := a; si := b; sr := c;
        when 'K' => read(l, kn);
        when 'k' => read(l, k); hread(l, v128);
          if NEG and not negd then v128(0) := not v128(0); negd := true; end if;
          if k = kn - 1 then exp.put('1' & v128); else exp.put('0' & v128); end if;
        when others => null;
      end case;
    end loop;
    -- the end: all programs are complete and all packets are out
    while done = '0' or dm_idle = '0' loop
      tick;
      if now_c > 2000000000 then err("time limit"); exit; end if;
    end loop;
    t1 := now_c;
    for j in 0 to 20 loop tick; end loop;
    if n_out /= exp.count then err("packet qwords dut " & integer'image(n_out) & " expected " & integer'image(exp.count)); end if;
    if n_unsup /= 0 then err(integer'image(n_unsup) & " unsupported words"); end if;
    if unsigned(c_ferr) /= 0 then err(integer'image(to_integer(unsigned(c_ferr))) & " reads of a poison or of old flags in a program that is not speculative"); end if;
    for j in 1 to 32 loop
      vf_rreg <= std_logic_vector(to_unsigned(j, 6)); wait for 1 ns;
      if vf_rd /= vf(j) then err("VF" & integer'image(j) & " dut " & to_hstring(vf_rd) & " expected " & to_hstring(vf(j))); end if;
    end loop;
    for j in 1 to 15 loop
      if vi(16 * j + 15 downto 16 * j) /= vis(j) then
        err("VI" & integer'image(j) & " dut " & to_hstring(vi(16 * j + 15 downto 16 * j)) & " expected " & to_hstring(vis(j)));
      end if;
    end loop;
    if q /= sq then err("Q dut " & to_hstring(q) & " expected " & to_hstring(sq)); end if;
    if ir /= si then err("I dut " & to_hstring(ir) & " expected " & to_hstring(si)); end if;
    if r /= sr then err("R dut " & to_hstring(r) & " expected " & to_hstring(sr)); end if;
    for j in 0 to 1023 loop
      dm_addr <= std_logic_vector(to_unsigned(j, 10)); tick;
      if dm_rd /= mem(j) then err("qword " & integer'image(j) & " dut " & to_hstring(dm_rd) & " expected " & to_hstring(mem(j))); end if;
    end loop;
    report "vu1_dual_tb: " & integer'image(progs) & " programs in " & integer'image(t1 - t0) & " clocks, " &
      integer'image(n_out) & " packet qwords, " & integer'image(n_perr) & " packet errors, " &
      integer'image(errors) & " other errors, second starts " & integer'image(to_integer(unsigned(c_dual))) &
      " clocks, rollbacks " & integer'image(to_integer(unsigned(c_rb))) & ", predictor wait " &
      integer'image(to_integer(unsigned(c_pwait))) & " clocks, copy " & integer'image(to_integer(unsigned(c_copy))) & " clocks";
    if errors = 0 and n_perr = 0 and progs > 0 then report "vu1_dual_tb PASS"; else report "vu1_dual_tb FAIL" severity failure; end if;
    fin <= true;
    finish;
  end process;
end architecture sim;
