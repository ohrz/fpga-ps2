-------------------------------------------------------------------------------
-- Title      : Test bench for vu1_port.vhd
-- File       : vu1_port_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-12
-------------------------------------------------------------------------------
-- Description:
-- Sends a ring stream with GIF packets (PACKED, REGLIST, IMAGE, NLOOP = 0) and VU1 commands (CODE,
-- DATA with wl, skip and wmask, RUN, RUN with cont) to vu1_port. The programs do an XGKICK of a
-- packet in the data memory. An IMAGE packet over a range of the data memory shows the result of
-- the DATA commands. The test bench has a model of the data memory.
-- Checks: the quadwords at the output and their path, in the order of the ring. The PATH1 packets
-- come at the position of their RUN. o_busy = 0 and o_runs at the end.
-- VLD_PCT and RDY_PCT: part of the clocks with i_valid = 1 and i_ready = 1 (percent).
-- NEG = true changes one expected quadword: the test must fail.
-- DOVL: generic of vu1_port. A DATA command with sync = 1 overwrites the packet of the program before it, a DATA
-- command with sync = 0 writes another range while a program runs, and one writes the packet of the program while
-- the packet goes out (KNOWLEDGE K194).
-- PB_LOG2: generic of vu1_port (pass buffer, K292). The end of the stream has ring packets while a program runs that
-- sends its packet at the end, and a program that sends its packet at the start after ring packets.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity vu1_port_tb is
  generic (
    VLD_PCT : natural := 80;
    RDY_PCT : natural := 70;
    SEED    : natural := 1;
    NEG     : boolean := false;
    VFAST   : natural := 0;           -- faster VU1 core (VFAST of vu1_port, K243 to K253, K281)
    VPER_PS : natural := 0;           -- 0: vclk is clk / 2 (aligned edges), else the period of vclk in ps (not related)
    DOVL    : boolean := false;
    DUAL    : boolean := false;       -- vu1_dual in place of vu1_core (needs DOVL)
    PB_LOG2 : natural := 0;           -- pass buffer of vu1_port (needs DOVL)
    PF_REG  : boolean := false        -- output register of the PATH1 FIFO (M14-T1d)
  );
end entity vu1_port_tb;

architecture sim of vu1_port_tb is
  constant MAGIC : std_logic_vector(31 downto 0) := x"56553143";
  constant UP_NOP : std_logic_vector(31 downto 0) := x"000002FF";
  constant LO_NOP : std_logic_vector(31 downto 0) := x"8000033C";
  constant NMAX : natural := 4096;
  subtype qw_t is std_logic_vector(127 downto 0);
  type qa_t is array (0 to NMAX - 1) of qw_t;
  type pa_t is array (0 to NMAX - 1) of std_logic_vector(1 downto 0);
  signal clk, vclk, vclk_a, vclk_b : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, irdy, ov, ordy, busy : std_logic := '0';
  signal idat, odat : qw_t := (others => '0');
  signal opath : std_logic_vector(1 downto 0);
  signal runs, pairs, unsup : std_logic_vector(31 downto 0);
  signal ring, expd : qa_t;
  signal expp : pa_t;
  signal n_ring, n_exp : natural := 0;
  signal built, in_done, out_done : boolean := false;
begin
  -- VPER_PS = 0: vclk_a is clk / 2 with aligned edges
  p_clk : process
  begin
    if VPER_PS = 0 then
      clk <= '1'; vclk_a <= '1'; wait for 2.5 ns;
      clk <= '0'; wait for 2.5 ns;
      clk <= '1'; vclk_a <= '0'; wait for 2.5 ns;
      clk <= '0'; wait for 2.5 ns;
    else
      clk <= '1'; wait for 2.5 ns;
      clk <= '0'; wait for 2.5 ns;
    end if;
  end process;
  p_vclk : process
  begin
    if VPER_PS = 0 then wait; end if;
    wait for 1.3 ns;                    -- an offset to the edges of clk
    loop
      vclk_b <= '1'; wait for (VPER_PS / 2) * 1 ps;
      vclk_b <= '0'; wait for (VPER_PS - VPER_PS / 2) * 1 ps;
    end loop;
  end process;
  -- vclk comes one delta cycle after the edge of clk. vu1_port has synchronizers on all paths between the clocks, thus
  -- the order of the delta cycles changes only the clock in which a value crosses.
  vclk <= vclk_a when VPER_PS = 0 else vclk_b;

  dut : entity work.vu1_port
    generic map (DOVL => DOVL, DUAL => DUAL, VFAST => VFAST, PB_LOG2 => PB_LOG2, PF_REG => PF_REG)
    port map (clk => clk, rst => rst, vclk => vclk, i_valid => iv, o_ready => irdy, i_data => idat,
              o_valid => ov, i_ready => ordy, o_data => odat, o_path => opath, o_busy => busy,
              o_runs => runs, o_pairs => pairs, o_unsup => unsup);

  p_build : process
    type mem_t is array (0 to 1023) of qw_t;
    variable mem : mem_t := (others => (others => '0'));
    variable s : unsigned(31 downto 0) := to_unsigned(16#1234ABCD# + SEED, 32);
    variable nr, ne : natural := 0;
    impure function rnd return std_logic_vector is
    begin
      s := s xor shift_left(s, 13); s := s xor shift_right(s, 17); s := s xor shift_left(s, 5);
      return std_logic_vector(s);
    end function;
    impure function rq return qw_t is
      variable q : qw_t;
    begin
      for i in 0 to 3 loop q(32 * i + 31 downto 32 * i) := rnd; end loop;
      return q;
    end function;
    procedure ring_q (q : qw_t) is
    begin
      ring(nr) <= q; nr := nr + 1;
    end procedure;
    procedure exp_q (p : std_logic_vector(1 downto 0); q : qw_t) is
    begin
      expd(ne) <= q; expp(ne) <= p;
      if NEG and ne = 20 then expd(ne)(17) <= not q(17); end if;
      ne := ne + 1;
    end procedure;
    function tag (nloop : natural; eop : std_logic; flg : natural; nreg : natural; hi : std_logic_vector(63 downto 0)) return qw_t is
      variable q : qw_t := (others => '0');
    begin
      q(14 downto 0) := std_logic_vector(to_unsigned(nloop, 15)); q(15) := eop;
      q(59 downto 58) := std_logic_vector(to_unsigned(flg, 2)); q(63 downto 60) := std_logic_vector(to_unsigned(nreg mod 16, 4));
      q(127 downto 64) := hi;
      return q;
    end function;
    -- a GIF packet of the ring: it goes to the output with path 3
    procedure gif (nloop : natural; flg : natural; nreg : natural) is
      variable q : qw_t;
      variable n : natural;
    begin
      q := tag(nloop, '1', flg, nreg, rnd & rnd);
      q(57 downto 16) := (others => '0');
      ring_q(q); exp_q("11", q);
      if flg = 0 then n := nloop * nreg; elsif flg = 1 then n := (nloop * nreg + 1) / 2; else n := nloop; end if;
      for i in 1 to n loop q := rq; ring_q(q); exp_q("11", q); end loop;
    end procedure;
    function cmd (op : natural; nloop : natural; hi : std_logic_vector(63 downto 0)) return qw_t is
      variable q : qw_t;
    begin
      q := tag(nloop, '0', 2, 0, hi);
      q(47 downto 16) := MAGIC;
      q(71 downto 64) := std_logic_vector(to_unsigned(op, 8));
      return q;
    end function;
    -- a program at the pair addr: XGKICK of the packet at the qword kick, then the end
    procedure code (addr : natural; kick : natural) is
      variable hi : std_logic_vector(63 downto 0) := (others => '0');
      variable q : qw_t;
    begin
      hi(18 downto 8) := std_logic_vector(to_unsigned(addr, 11));
      ring_q(cmd(1, 2, hi));
      q(63 downto 32) := UP_NOP; q(31 downto 0) := x"1001" & std_logic_vector(to_unsigned(kick, 16));   -- IADDIU vi1, vi0, kick
      q(127 downto 96) := UP_NOP; q(95 downto 64) := x"80000EFC";                                        -- XGKICK vi1
      ring_q(q);
      q(63 downto 32) := x"400002FF"; q(31 downto 0) := LO_NOP;                                         -- NOP with the E bit
      q(127 downto 96) := UP_NOP; q(95 downto 64) := LO_NOP;
      ring_q(q);
    end procedure;
    -- a long program at the pair addr: XGKICK of the packet at kick before (first) or after nnop NOP pairs, then the end
    procedure code_long (addr : natural; kick : natural; nnop : natural; first : boolean) is
      type pairs_t is array (0 to 1023) of std_logic_vector(63 downto 0);
      variable p : pairs_t;
      variable n : natural := 0;
      variable hi : std_logic_vector(63 downto 0) := (others => '0');
      variable q : qw_t;
    begin
      p(n) := UP_NOP & x"1001" & std_logic_vector(to_unsigned(kick, 16)); n := n + 1;   -- IADDIU vi1, vi0, kick
      if first then p(n) := UP_NOP & x"80000EFC"; n := n + 1; end if;                   -- XGKICK vi1
      for i in 1 to nnop loop p(n) := UP_NOP & LO_NOP; n := n + 1; end loop;
      if not first then p(n) := UP_NOP & x"80000EFC"; n := n + 1; end if;
      p(n) := x"400002FF" & LO_NOP; n := n + 1;                                          -- NOP with the E bit
      p(n) := UP_NOP & LO_NOP; n := n + 1;
      if n mod 2 = 1 then p(n) := UP_NOP & LO_NOP; n := n + 1; end if;
      hi(18 downto 8) := std_logic_vector(to_unsigned(addr, 11));
      ring_q(cmd(1, n / 2, hi));
      for i in 0 to n / 2 - 1 loop q := p(2 * i + 1) & p(2 * i); ring_q(q); end loop;
    end procedure;
    -- DATA command with n quadwords: the model has the same rules
    procedure data (addr : natural; n : natural; wl : natural; skip : natural; wmask : std_logic_vector(15 downto 0); first : qw_t; use_first : boolean;
                    sync : boolean := false) is
      variable hi : std_logic_vector(63 downto 0) := (others => '0');
      variable q : qw_t;
      variable a : natural := addr;
      variable cyc, row : natural := 0;
    begin
      hi(17 downto 8) := std_logic_vector(to_unsigned(addr, 10));
      hi(32 downto 24) := std_logic_vector(to_unsigned(wl, 9));
      hi(40 downto 33) := std_logic_vector(to_unsigned(skip, 8));
      hi(56 downto 41) := wmask;
      if sync then hi(57) := '1'; end if;
      ring_q(cmd(2, n, hi));
      for i in 0 to n - 1 loop
        if i = 0 and use_first then q := first; else q := rq; end if;
        ring_q(q);
        if cyc >= 3 then row := 3; else row := cyc; end if;
        for l in 0 to 3 loop
          if wmask(4 * row + l) = '1' then mem(a mod 1024)(32 * l + 31 downto 32 * l) := q(32 * l + 31 downto 32 * l); end if;
        end loop;
        a := a + 1; cyc := cyc + 1;
        if cyc >= wl then cyc := 0; a := a + skip; end if;
      end loop;
    end procedure;
    -- RUN: the packet at kick (an IMAGE tag with n quadwords) goes to the output with path 1
    procedure run (pc : natural; cont : boolean; kick : natural; n : natural) is
      variable hi : std_logic_vector(63 downto 0) := (others => '0');
    begin
      hi(21 downto 8) := std_logic_vector(to_unsigned(pc, 14));
      hi(33 downto 24) := std_logic_vector(to_unsigned(77, 10));
      hi(43 downto 34) := std_logic_vector(to_unsigned(99, 10));
      if cont then hi(44) := '1'; end if;
      ring_q(cmd(3, 0, hi));
      for i in 0 to n loop exp_q("01", mem((kick + i) mod 1024)); end loop;
    end procedure;
  begin
    gif(3, 0, 2);
    code(0, 16);
    data(16, 4, 1, 0, x"FFFF", tag(3, '1', 2, 0, x"0123456789ABCDEF"), true);
    gif(3, 1, 3);
    run(0, false, 16, 3);
    gif(2, 2, 0);
    gif(0, 0, 1);
    -- a base pattern, then a write with wl = 2, skip = 1 and a mask for each row
    data(31, 1, 1, 0, x"FFFF", tag(12, '1', 2, 0, x"1111222233334444"), true);
    data(32, 12, 1, 0, x"FFFF", (others => '0'), false);
    data(32, 8, 2, 1, x"F5AF", (others => '0'), false);
    data(1020, 6, 3, 0, x"3C96", (others => '0'), false);       -- wraps at 1024
    code(0, 31);
    run(0, false, 31, 12);
    gif(1, 0, 16);
    -- MSCNT: the program at the pair 4 follows the last program
    code(4, 16);
    run(0, true, 16, 3);
    -- the qwords 1020 .. 1 through a packet at 1019
    data(1019, 1, 1, 0, x"FFFF", tag(6, '1', 2, 0, x"5555666677778888"), true);
    code(8, 1019);
    run(64, false, 1019, 6);
    -- sync = 1: the DATA waits for the end of the program, then the same program sends the new packet
    data(1019, 2, 1, 0, x"FFFF", tag(1, '1', 2, 0, x"9999AAAABBBBCCCC"), true, true);
    run(64, false, 1019, 1);
    -- sync = 0: the DATA can write while the program runs (another range)
    data(500, 3, 1, 0, x"FFFF", tag(2, '1', 2, 0, x"DDDDEEEEFFFF0000"), true);
    code(12, 500);
    run(96, false, 500, 2);
    -- sync = 1 while a long program runs: the packet at its end must have the old data
    data(600, 3, 1, 0, x"FFFF", tag(2, '1', 2, 0, x"0A0A0B0B0C0C0D0D"), true);
    code_long(16, 600, 300, false);
    run(128, false, 600, 2);
    data(600, 3, 1, 0, x"FFFF", tag(2, '1', 2, 0, x"1A1A1B1B1C1C1D1D"), true, true);
    -- sync = 0 into the packet that the program sent at its start: the packet must have the old data (o_prot2).
    -- A DATA command of 20 qwords to another range comes first: the XGKICK is then before the writes to the packet.
    data(700, 100, 1, 0, x"FFFF", tag(99, '1', 2, 0, x"2A2A2B2B2C2C2D2D"), true);
    code_long(400, 700, 300, true);
    run(3200, false, 700, 99);
    data(850, 20, 1, 0, x"FFFF", (others => '0'), false);
    data(790, 10, 1, 0, x"FFFF", (others => '0'), false);                -- the end of the packet (read after about 90 clocks)
    gif(5, 0, 3);
    -- ring packets while a program runs: they go out after its packet (at its end). The next program sends its packet
    -- at its start: the packet goes out after the ring packets. A long ring packet fills a small pass buffer.
    run(128, false, 600, 2);
    gif(40, 0, 1);
    gif(2, 1, 2);
    run(3200, false, 700, 99);
    gif(3, 0, 2);
    run(128, false, 600, 2);
    gif(1, 0, 1);
    data(600, 3, 1, 0, x"FFFF", tag(2, '1', 2, 0, x"3A3A3B3B3C3C3D3D"), true, true);
    gif(2, 0, 1);
    run(128, false, 600, 2);
    n_ring <= nr; n_exp <= ne;
    built <= true;
    wait;
  end process;

  p_in : process
    variable s : unsigned(31 downto 0) := to_unsigned(16#0F0F1234# + SEED, 32);
    variable k : natural := 0;
  begin
    wait until built;
    for j in 0 to 7 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    while k < n_ring loop
      s := s xor shift_left(s, 13); s := s xor shift_right(s, 17); s := s xor shift_left(s, 5);
      if to_integer(s(15 downto 0)) mod 100 < VLD_PCT then
        iv <= '1'; idat <= ring(k);
        loop
          wait until rising_edge(clk);
          exit when irdy = '1';
        end loop;
        k := k + 1;
        iv <= '0';
      else
        wait until rising_edge(clk);
      end if;
    end loop;
    in_done <= true;
    wait;
  end process;

  p_out : process
    variable s : unsigned(31 downto 0) := to_unsigned(16#0BADF00D# + SEED, 32);
    variable k, errors : natural := 0;
    variable idle : natural := 0;
  begin
    wait until built;
    loop
      wait until rising_edge(clk);
      if ov = '1' and ordy = '1' then
        idle := 0;
        if k >= n_exp then
          errors := errors + 1;
          report "quadword " & integer'image(k) & " is not expected" severity error;
        elsif odat /= expd(k) or opath /= expp(k) then
          errors := errors + 1;
          if errors < 10 then
            report "quadword " & integer'image(k) & ": dut path " & to_string(opath) & " " & to_hstring(odat) &
                   ", expected path " & to_string(expp(k)) & " " & to_hstring(expd(k)) severity error;
          end if;
        end if;
        k := k + 1;
      else
        idle := idle + 1;
      end if;
      s := s xor shift_left(s, 13); s := s xor shift_right(s, 17); s := s xor shift_left(s, 5);
      if to_integer(s(15 downto 0)) mod 100 < RDY_PCT then ordy <= '1'; else ordy <= '0'; end if;
      exit when in_done and k >= n_exp and busy = '0' and idle > 200;
      if idle > 20000 then
        errors := errors + 1;
        report "no quadword for 20000 clocks (" & integer'image(k) & " of " & integer'image(n_exp) & ")" severity error;
        exit;
      end if;
    end loop;
    if unsigned(runs) /= 12 then errors := errors + 1; report "o_runs = " & integer'image(to_integer(unsigned(runs))) severity error; end if;
    if unsigned(unsup) /= 0 then errors := errors + 1; report "o_unsup is not 0" severity error; end if;
    report "vu1_port_tb: " & integer'image(n_ring) & " ring quadwords, " & integer'image(k) & " output quadwords, " &
           integer'image(to_integer(unsigned(runs))) & " programs, " & integer'image(to_integer(unsigned(pairs))) & " pairs, " &
           integer'image(errors) & " errors";
    assert errors = 0 report "vu1_port_tb FAIL" severity failure;
    report "vu1_port_tb PASS";
    finish;
  end process;
end architecture sim;
