-------------------------------------------------------------------------------
-- Title      : Testbench of vu1_core with the programs of vu1_vectors.cpp
-- File       : vu1_core_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- For each program of the file: loads the code, VF, ACC, VI, the data memory, Q, I, R, P and
-- TOP, ITOP through the host ports, starts at address 0 and waits for o_done (time limit
-- 2000000 clocks). Then it compares VF 1 .. 31, ACC, VI 1 .. 15, all 1024 qwords of the data
-- memory, Q, I, R, the MAC flags, the status (12 bits), the clip flags and the end address with the
-- interpreter results. The start state also has the MAC, status and clip flags.
-- PATH1: the testbench takes the qwords of o_gif_* (i_gif_ready is random, RDY_PCT) and compares
-- each packet, its length and the last flag with the K and k lines of the interpreter.
-- Checks also that no word was unsupported. Reports the programs, the pairs, the clocks to o_done and the clocks to
-- o_ended (the next program can start, the last XGKICK packet can still go out).
-- NEG = true changes bit 0 of the first expected VF value (negative control).
-- TRACE /= "": the testbench writes the byte address of each issued pair (hex) into this file, and a line "G"
-- at each start. A cycle model (firmware/recomp/tools/vu1model) reads the file with the vectors.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use std.env.all;

entity vu1_core_tb is
  generic (
    VECTORS : string := "vu1_vectors.txt";
    NEG     : boolean := false;
    RDY_PCT : natural := 70;           -- PATH1: i_gif_ready = 1 in this part of the clocks (percent)
    EXACT   : boolean := true;         -- true: the vectors use the ps2::fp rules, false: the ps2::vuops rules
    LEAN    : boolean := false;        -- the short float unit of the vuops rules (needs EXACT = false)
    LBYP    : boolean := false;        -- write-back bypass for the VF reads of the lower unit (needs LEAN, K240)
    LAT4    : boolean := false;        -- vu_fmac with 4 clocks (needs LEAN, K243)
    QFAST   : boolean := false;        -- divide unit with radix 4 (K244)
    FLFAST  : boolean := false;        -- shorter wait of the flag words (K249)
    EITER   : positive := 1;           -- digit steps of the EFU root and reciprocal in each clock (K251)
    LDFAST  : boolean := false;        -- shorter wait after ILW and ILWR (K252)
    LHAZ    : boolean := false;        -- VF hazards for each lane (K253)
    HZLOC   : boolean := false;        -- short path of LHAZ, the same decisions (M14-T2a)
    FLNEXT  : boolean := false;        -- early MAC and the lookup of the flags for the next pair (K281, needs FLFAST)
    TRACE   : string := ""             -- file for the addresses of the issued pairs (empty: no file)
  );
end entity vu1_core_tb;

architecture sim of vu1_core_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal start, running, done, ended, kick : std_logic := '0';
  signal spc : std_logic_vector(13 downto 0) := (others => '0');
  signal tpc : std_logic_vector(13 downto 0);
  signal npairs, nuns : std_logic_vector(31 downto 0);
  signal top, itop : std_logic_vector(9 downto 0) := (others => '0');
  signal kaddr : std_logic_vector(15 downto 0);
  signal c_we, vf_we, dm_we, vi_we, q_we, i_we, r_we, p_we, st_we, mac_we, clip_we : std_logic := '0';
  signal c_addr : std_logic_vector(10 downto 0) := (others => '0');
  signal c_data : std_logic_vector(63 downto 0) := (others => '0');
  signal vf_reg, vf_rreg : std_logic_vector(5 downto 0) := (others => '0');
  signal vf_data, vf_rd, dm_wd, dm_rd : std_logic_vector(127 downto 0) := (others => '0');
  signal dm_addr : std_logic_vector(9 downto 0) := (others => '0');
  signal vi_idx : std_logic_vector(3 downto 0) := (others => '0');
  signal vi_wd : std_logic_vector(15 downto 0) := (others => '0');
  signal vi : std_logic_vector(255 downto 0);
  signal wd, q, ir, r : std_logic_vector(31 downto 0) := (others => '0');
  signal stat : std_logic_vector(1 downto 0);
  signal mac : std_logic_vector(15 downto 0);
  signal status : std_logic_vector(11 downto 0);
  signal clip : std_logic_vector(23 downto 0);
  signal gif_v, gif_l : std_logic;
  signal gif_r : std_logic := '1';
  signal gif_d : std_logic_vector(127 downto 0);
  type flw_h_t is array (0 to 7) of natural;
  signal flw_n, flw_w : natural := 0;
  signal flw_h : flw_h_t := (others => 0);
begin
  clk <= not clk after 2.5 ns;

  dut : entity work.vu1_core
    generic map (EXACT => EXACT, LEAN => LEAN, LBYP => LBYP, LAT4 => LAT4, QFAST => QFAST, FLFAST => FLFAST, EITER => EITER, LDFAST => LDFAST, LHAZ => LHAZ, HZLOC => HZLOC, FLNEXT => FLNEXT)
    port map (clk => clk, rst => rst, i_start => start, i_start_pc => spc, o_running => running,
      o_done => done, o_ended => ended, o_xk_busy => open, o_h_prot => open, o_tpc => tpc, o_pairs => npairs, o_unsup => nuns, i_top => top, i_itop => itop,
      o_kick => kick, o_kick_addr => kaddr,
      i_h_code_we => c_we, i_h_code_addr => c_addr, i_h_code_data => c_data,
      i_h_vf_we => vf_we, i_h_vf_reg => vf_reg, i_h_vf_data => vf_data, i_h_vf_rreg => vf_rreg, o_h_vf_rd => vf_rd,
      i_h_dm_we => dm_we, i_h_dm_addr => dm_addr, i_h_dm_wd => dm_wd, o_h_dm_rd => dm_rd,
      i_h_vi_we => vi_we, i_h_vi_idx => vi_idx, i_h_vi_wd => vi_wd, o_vi => vi,
      i_h_q_we => q_we, i_h_i_we => i_we, i_h_r_we => r_we, i_h_p_we => p_we, i_h_st_we => st_we, i_h_mac_we => mac_we,
      i_h_clip_we => clip_we, i_h_wd => wd,
      o_q => q, o_i => ir, o_r => r, o_stat_d => stat, o_mac => mac, o_status => status, o_clip => clip,
      o_gif_valid => gif_v, o_gif_data => gif_d, o_gif_last => gif_l, i_gif_ready => gif_r);

  g_trace : if TRACE'length > 0 generate
    alias go_a  is << signal .vu1_core_tb.dut.go : std_logic >>;
    alias cur_a is << signal .vu1_core_tb.dut.cur : unsigned(13 downto 0) >>;
    alias run_a is << signal .vu1_core_tb.dut.run : std_logic >>;
    alias ur_a  is << signal .vu1_core_tb.dut.up_rdy : std_logic >>;
    alias lb_a  is << signal .vu1_core_tb.dut.lw_busy : std_logic >>;
    alias ff_a  is << signal .vu1_core_tb.dut.fl_full : std_logic >>;
    alias lh_a  is << signal .vu1_core_tb.dut.lw_haz : std_logic >>;
    alias ib_a  is << signal .vu1_core_tb.dut.ibit : std_logic >>;
  begin
    p_trace : process (clk)
      file tf : text open write_mode is TRACE;
      variable tl : line;
    begin
      if rising_edge(clk) then
        if start = '1' then write(tl, string'("G")); writeline(tf, tl); end if;
        if go_a = '1' then hwrite(tl, std_logic_vector(cur_a)); writeline(tf, tl);
        elsif run_a = '1' then
          -- the cause of a clock without an issue: u upper unit, b lower unit busy, f flag queue full,
          -- h lower hazard, o other (flag word, store or XGKICK while a packet goes out)
          if ur_a = '0' then write(tl, string'("u"));
          elsif lb_a = '1' then write(tl, string'("b"));
          elsif ff_a = '1' then write(tl, string'("f"));
          elsif lh_a = '1' and ib_a = '0' then write(tl, string'("h"));
          else write(tl, string'("o")); end if;
          writeline(tf, tl);
        end if;
      end if;
    end process;
  end generate;

  -- the flag words: their number, the clocks in which only the flags stop the issue, and the longest such wait
  b_flw : block
    alias go_a  is << signal .vu1_core_tb.dut.go : std_logic >>;
    alias run_a is << signal .vu1_core_tb.dut.run : std_logic >>;
    alias ur_a  is << signal .vu1_core_tb.dut.up_rdy : std_logic >>;
    alias lk_a  is << signal .vu1_core_tb.dut.lw_blk : std_logic >>;
    alias lh_a  is << signal .vu1_core_tb.dut.lw_haz : std_logic >>;
    alias ib_a  is << signal .vu1_core_tb.dut.ibit : std_logic >>;
    alias fw_a  is << signal .vu1_core_tb.dut.fl_word : std_logic >>;
    alias fo_a  is << signal .vu1_core_tb.dut.fl_ok : std_logic >>;
  begin
    process (clk)
      variable w : natural := 0;
    begin
      if rising_edge(clk) and run_a = '1' and ib_a = '0' and fw_a = '1' then
        if go_a = '1' then
          flw_n <= flw_n + 1; flw_h(minimum(w, 7)) <= flw_h(minimum(w, 7)) + 1; w := 0;
        elsif fo_a = '0' and ur_a = '1' and lk_a = '0' and lh_a = '0' then
          flw_w <= flw_w + 1; w := w + 1;
        end if;
      end if;
    end process;
  end block;

  process
    file f : text;
    variable st : file_open_status;
    variable l : line;
    variable tag : character;
    variable k, n, progs, pairs, clocks, errors, t0, t_e, clocks_e : natural := 0;
    variable a, b, c, d : std_logic_vector(31 downto 0);
    variable v128 : std_logic_vector(127 downto 0);
    variable h16 : std_logic_vector(15 downto 0);
    variable h12 : std_logic_vector(11 downto 0);
    variable h4 : std_logic_vector(3 downto 0);
    variable h24 : std_logic_vector(23 downto 0);
    type mem_t is array (0 to 1023) of std_logic_vector(127 downto 0);
    variable mem : mem_t;
    variable first : boolean := true;
    -- PATH1 qwords of the program (last & data) and the start of each packet
    constant QMAX : positive := 32768;
    constant PMAX : positive := 256;
    type cap_t is array (0 to QMAX - 1) of std_logic_vector(128 downto 0);
    type pst_t is array (0 to PMAX) of natural;
    variable cap : cap_t;
    variable pst : pst_t;
    variable nq, np, kp, kb, kn, kicks : natural := 0;
    variable hs, rdy : boolean := true;
    variable hq : std_logic_vector(128 downto 0);
    variable s1, s2 : positive := 7;
    variable u : real;
    procedure tick is begin wait until rising_edge(clk); wait for 1 ns; end procedure;
    procedure err (s : string) is
    begin
      errors := errors + 1;
      if errors <= 20 then report "program " & integer'image(progs) & ": " & s severity error; end if;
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
        when 'P' => read(l, n); progs := progs + 1;
          -- clear the code memory of the last program (the new one can be shorter)
          for j in 0 to 127 loop
            c_we <= '1'; c_addr <= std_logic_vector(to_unsigned(j, 11)); c_data <= (others => '0'); tick;
          end loop;
          c_we <= '0';
        when 'A' => hread(l, h16); spc <= h16(13 downto 0);
        when 'C' => read(l, k); hread(l, a); hread(l, b);
          c_we <= '1'; c_addr <= std_logic_vector(to_unsigned(k, 11)); c_data <= a & b; tick; c_we <= '0';
        when 'F' => read(l, k); hread(l, v128);
          vf_we <= '1'; vf_reg <= std_logic_vector(to_unsigned(k, 6)); vf_data <= v128; tick; vf_we <= '0';
        when 'V' => read(l, k); hread(l, h16);
          vi_we <= '1'; vi_idx <= std_logic_vector(to_unsigned(k, 4)); vi_wd <= h16; tick; vi_we <= '0';
        when 'M' => read(l, k); hread(l, v128); mem(k) := v128;
          dm_we <= '1'; dm_addr <= std_logic_vector(to_unsigned(k, 10)); dm_wd <= v128; tick; dm_we <= '0';
        when 'S' => hread(l, a); hread(l, b); hread(l, c); hread(l, d); hread(l, h12);
          wd <= a; q_we <= '1'; tick; q_we <= '0';
          wd <= b; i_we <= '1'; tick; i_we <= '0';
          wd <= c; r_we <= '1'; tick; r_we <= '0';
          wd <= d; p_we <= '1'; tick; p_we <= '0';
          top <= h12(9 downto 0); hread(l, h12); itop <= h12(9 downto 0);
          hread(l, h16); wd <= x"0000" & h16; mac_we <= '1'; tick; mac_we <= '0';
          hread(l, h12); wd <= x"00000" & h12; st_we <= '1'; tick; st_we <= '0';
          hread(l, h24); wd <= x"00" & h24; clip_we <= '1'; tick; clip_we <= '0';
        when 'G' =>
          start <= '1'; tick; start <= '0'; t0 := 0; t_e := 0;
          nq := 0; np := 0; pst(0) := 0; kp := 0;
          loop
            -- handshake at the next clock edge
            hs := gif_v = '1' and rdy; hq := gif_l & gif_d;   -- rdy: the new value of gif_r
            tick; t0 := t0 + 1;
            if ended = '0' then t_e := t0 + 1; end if;
            if hs then
              if nq < QMAX then cap(nq) := hq; end if;
              nq := nq + 1;
              if hq(128) = '1' and np < PMAX then np := np + 1; pst(np) := nq; end if;
            end if;
            uniform(s1, s2, u);
            rdy := u * 100.0 < real(RDY_PCT);
            if rdy then gif_r <= '1'; else gif_r <= '0'; end if;
            exit when done = '1';
            if t0 > 2000000 then err("time limit"); exit; end if;
          end loop;
          report "program " & integer'image(progs) & ": " & integer'image(to_integer(unsigned(npairs))) & " pairs, " &
            integer'image(t0) & " clocks, tpc " & to_hstring(tpc) severity note;
          clocks := clocks + t0; clocks_e := clocks_e + t_e; pairs := pairs + to_integer(unsigned(npairs));
          if to_integer(unsigned(nuns)) /= 0 then err(integer'image(to_integer(unsigned(nuns))) & " unsupported words"); end if;
        when 'f' => read(l, k); hread(l, v128);
          if NEG and first then v128(0) := not v128(0); first := false; end if;
          vf_rreg <= std_logic_vector(to_unsigned(k, 6)); wait for 1 ns;
          if vf_rd /= v128 then err("VF" & integer'image(k) & " dut " & to_hstring(vf_rd) & " expected " & to_hstring(v128)); end if;
        when 'v' => read(l, k); hread(l, h16);
          if vi(16 * k + 15 downto 16 * k) /= h16 then
            err("VI" & integer'image(k) & " dut " & to_hstring(vi(16 * k + 15 downto 16 * k)) & " expected " & to_hstring(h16));
          end if;
        when 'm' => read(l, k); hread(l, v128); mem(k) := v128;
        when 's' => hread(l, a); hread(l, b); hread(l, c); hread(l, h12); hread(l, h16);
          if q /= a then err("Q dut " & to_hstring(q) & " expected " & to_hstring(a)); end if;
          if ir /= b then err("I dut " & to_hstring(ir) & " expected " & to_hstring(b)); end if;
          if r /= c then err("R dut " & to_hstring(r) & " expected " & to_hstring(c)); end if;
          if status /= h12 then err("status dut " & to_hstring(status) & " expected " & to_hstring(h12)); end if;
          if stat /= h12(5 downto 4) then err("status bits 5 .. 4 of vu_lower dut " & to_hstring(stat)); end if;
          if tpc /= h16(13 downto 0) then err("tpc dut " & to_hstring(tpc) & " expected " & to_hstring(h16)); end if;
          hread(l, h16);
          if mac /= h16 then err("MAC dut " & to_hstring(mac) & " expected " & to_hstring(h16)); end if;
          hread(l, h24);
          if clip /= h24 then err("clip dut " & to_hstring(clip) & " expected " & to_hstring(h24)); end if;
        when 'K' => read(l, kn);
          -- the next packet of the interpreter: compare the length
          if kp >= np then
            err("XGKICK packet " & integer'image(kp) & " missing");
            kb := QMAX;
          else
            kb := pst(kp);
            if pst(kp + 1) - kb /= kn then
              err("XGKICK packet " & integer'image(kp) & " dut " & integer'image(pst(kp + 1) - kb) & " qwords expected " &
                integer'image(kn));
            end if;
          end if;
          kp := kp + 1; kicks := kicks + 1;
        when 'k' => read(l, k); hread(l, v128);
          if kb + k < QMAX and kb + k < pst(kp) then
            if cap(kb + k)(127 downto 0) /= v128 then
              err("XGKICK packet " & integer'image(kp - 1) & " qword " & integer'image(k) & " dut " &
                to_hstring(cap(kb + k)(127 downto 0)) & " expected " & to_hstring(v128));
            end if;
            if (cap(kb + k)(128) = '1') /= (kb + k + 1 = pst(kp)) then
              err("XGKICK packet " & integer'image(kp - 1) & " qword " & integer'image(k) & ": last flag wrong");
            end if;
          end if;
        when 'E' =>
          if kp /= np then err("XGKICK packets dut " & integer'image(np) & " expected " & integer'image(kp)); end if;
          -- all qwords of the data memory: the start value or the changed value
          for j in 0 to 1023 loop
            dm_addr <= std_logic_vector(to_unsigned(j, 10)); tick;
            if dm_rd /= mem(j) then err("qword " & integer'image(j) & " dut " & to_hstring(dm_rd) & " expected " & to_hstring(mem(j))); end if;
          end loop;
        when others => null;
      end case;
    end loop;
    report "vu1_core_tb: " & integer'image(progs) & " programs, " & integer'image(pairs) & " pairs in " &
      integer'image(clocks) & " clocks (" & integer'image(clocks_e) & " to the ends of the programs), " &
      integer'image(kicks) & " XGKICK packets, " & integer'image(errors) & " errors";
    report "vu1_core_tb: " & integer'image(flw_n) & " flag words, " & integer'image(flw_w) & " clocks wait only for the flags, words with a wait of 0, 1, 2, 3, 4, 5, 6 and 7 or more clocks: " &
      integer'image(flw_h(0)) & " " & integer'image(flw_h(1)) & " " & integer'image(flw_h(2)) & " " & integer'image(flw_h(3)) & " " &
      integer'image(flw_h(4)) & " " & integer'image(flw_h(5)) & " " & integer'image(flw_h(6)) & " " & integer'image(flw_h(7));
    if errors = 0 and progs > 0 then report "vu1_core_tb PASS"; else report "vu1_core_tb FAIL" severity failure; end if;
    finish;
  end process;
end architecture sim;
