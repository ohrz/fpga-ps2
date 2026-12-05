-------------------------------------------------------------------------------
-- Title      : Testbench of the fp32 units with vectors of the x86 float unit (PLAN M5)
-- File       : fp32_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in fp32_vectors.cpp). Each line is
-- one operation: A add, S sub, M mul, D div, I int to float, T truncate, F floor.
-- The testbench has one instance of each unit: fp32_add (A and S), fp32_mul,
-- fp32_div, fp32_from_int and fp32_to_int (T and F). One line goes to the unit in
-- each clock. If the generic BUBBLES is true, the testbench adds an idle clock
-- after some lines. In the idle clocks, i_valid is 0 and the inputs have the values
-- of the last line.
-- The testbench knows the latency of each unit (constants in fp32_pkg). It keeps
-- the expected result of each clock in a queue. Checks of each unit in each clock:
--  1. o_valid is 1 if and only if the unit got a line FP32_x_LATENCY clocks before.
--  2. If o_valid is 1, o_res is equal to the result of the x86 unit, bit by bit.
-- A difference stops the simulation with severity failure. At the end, the
-- testbench reports the number of checked vectors of each operation. The
-- simulation fails if a line has an unknown operation, if a number of an operation
-- is 0 (not if the generic ALL_OPS is false), or if a unit does not give the results of all lines.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.fp32_pkg.all;

entity fp32_tb is
  generic (
    VECTORS : string  := "fp32_vectors.txt";
    BUBBLES : boolean := true;
    ALL_OPS : boolean := true   -- false: a vector file with some operations only
  );
end entity fp32_tb;

architecture sim of fp32_tb is

  constant NUNIT : natural := 5;  -- 0 add, 1 mul, 2 div, 3 from_int, 4 to_int
  type lat_arr_t is array (0 to NUNIT - 1) of natural;
  constant LAT : lat_arr_t := (FP32_ADD_LATENCY, FP32_MUL_LATENCY, FP32_DIV_LATENCY,
                               FP32_FROM_INT_LATENCY, FP32_TO_INT_LATENCY);

  signal clk      : std_logic := '0';
  signal a, b     : fp32_t := (others => '0');
  signal sub, flr : std_logic := '0';
  signal v_in     : std_logic_vector(0 to NUNIT - 1) := (others => '0');
  signal v_out    : std_logic_vector(0 to NUNIT - 1);
  type res_arr_t is array (0 to NUNIT - 1) of fp32_t;
  signal res      : res_arr_t;

  -- queue of the expected results: index is the clock number modulo 64
  type exp_arr_t is array (0 to 63) of fp32_t;
  type exp_unit_t is array (0 to NUNIT - 1) of exp_arr_t;

begin

  clk <= not clk after 5 ns;

  u_add : entity work.fp32_add
    port map (clk => clk, i_valid => v_in(0), i_a => a, i_b => b, i_sub => sub,
              o_valid => v_out(0), o_res => res(0));
  u_mul : entity work.fp32_mul
    port map (clk => clk, i_valid => v_in(1), i_a => a, i_b => b,
              o_valid => v_out(1), o_res => res(1));
  u_div : entity work.fp32_div
    port map (clk => clk, i_valid => v_in(2), i_a => a, i_b => b,
              o_valid => v_out(2), o_res => res(2));
  u_i2f : entity work.fp32_from_int
    port map (clk => clk, i_valid => v_in(3), i_a => a,
              o_valid => v_out(3), o_res => res(3));
  u_f2i : entity work.fp32_to_int
    port map (clk => clk, i_valid => v_in(4), i_a => a, i_floor => flr,
              o_valid => v_out(4), o_res => res(4));

  process
    file     f       : text;
    variable l       : line;
    variable ch      : character;
    variable va, vb  : std_logic_vector(31 downto 0);
    variable vr      : std_logic_vector(31 downto 0);
    variable ok      : boolean;
    variable expq    : exp_unit_t;               -- expected results
    variable aq      : exp_unit_t;               -- operand a of the entry
    variable bq      : exp_unit_t;               -- operand b of the entry
    type lnq_t is array (0 to NUNIT - 1) of integer_vector(0 to 63);
    variable lnq     : lnq_t := (others => (others => 0));
    type valq_t is array (0 to NUNIT - 1) of std_logic_vector(0 to 63);
    variable valq    : valq_t := (others => (others => '0'));
    type opq_t is array (0 to NUNIT - 1) of string(1 to 64);
    variable opq     : opq_t := (others => (others => ' '));
    variable cyc     : natural := 0;
    variable slot    : natural;
    variable u       : natural;
    variable is_line : boolean;
    variable eof     : boolean := false;
    variable drain   : natural := 0;
    variable nline   : natural := 0;
    -- number of lines and of checked results of each operation: A S M D I T F
    type cnt_t is array (0 to 6) of natural;
    variable n_in    : cnt_t := (others => 0);
    variable n_ok    : cnt_t := (others => 0);
    variable opi     : natural;
    variable lvalid  : std_logic_vector(0 to NUNIT - 1);
    constant OPS     : string(1 to 7) := "ASMDITF";
  begin
    file_open(f, VECTORS, read_mode);
    wait for 1 ns;
    loop
      wait until falling_edge(clk);
      -- 1. check the outputs. The queue entry of the clock cyc - LAT is for this clock.
      for k in 0 to NUNIT - 1 loop
        if cyc >= LAT(k) then
          slot := (cyc - LAT(k)) mod 64;
        else
          slot := 63;  -- no entry yet
        end if;
        if cyc >= LAT(k) then
          if v_out(k) /= valq(k)(slot) then
            report "FAIL valid: unit " & integer'image(k) & " clock " & integer'image(cyc)
              & " o_valid=" & std_logic'image(v_out(k)) severity failure;
          end if;
          if valq(k)(slot) = '1' then
            opi := 0;
            for j in 1 to 7 loop
              if OPS(j) = opq(k)(slot + 1) then
                opi := j - 1;
              end if;
            end loop;
            if res(k) /= expq(k)(slot) then
              report "FAIL op " & opq(k)(slot + 1) & " line " & integer'image(lnq(k)(slot)) & ": a="
                & to_hstring(aq(k)(slot)) & " b=" & to_hstring(bq(k)(slot)) & " got " & to_hstring(res(k))
                & " expected " & to_hstring(expq(k)(slot)) severity failure;
            end if;
            n_ok(opi) := n_ok(opi) + 1;
          end if;
        elsif v_out(k) = '1' then
          report "FAIL valid: unit " & integer'image(k) & " o_valid=1 before the first result"
            severity failure;
        end if;
      end loop;

      -- 2. next line or idle clock
      lvalid := (others => '0');
      is_line := false;
      if not eof then
        if BUBBLES and ((cyc mod 7) = 3 or (cyc mod 61) = 17 or (cyc mod 61) = 18) then
          is_line := false;
        else
          -- skip empty lines and comment lines
          loop
            if endfile(f) then
              eof := true;
              exit;
            end if;
            readline(f, l);
            if l'length = 0 then
              deallocate(l);
              next;
            end if;
            read(l, ch);
            if ch = '#' then
              deallocate(l);
              next;
            end if;
            hread(l, va);
            hread(l, vb);
            hread(l, vr);
            deallocate(l);  -- readline allocates a new line each time
            is_line := true;
            exit;
          end loop;
        end if;
      end if;
      slot := cyc mod 64;
      for k in 0 to NUNIT - 1 loop
        valq(k)(slot) := '0';
      end loop;
      if is_line then
        nline := nline + 1;
        opi := 7;
        for j in 1 to 7 loop
          if OPS(j) = ch then
            opi := j - 1;
          end if;
        end loop;
        if opi = 7 then
          report "FAIL unknown operation " & ch & " in line " & integer'image(nline) severity failure;
        end if;
        n_in(opi) := n_in(opi) + 1;
        case ch is
          when 'A' | 'S' => u := 0;
          when 'M'       => u := 1;
          when 'D'       => u := 2;
          when 'I'       => u := 3;
          when others    => u := 4;
        end case;
        a   <= va;
        b   <= vb;
        sub <= '1' when ch = 'S' else '0';
        flr <= '1' when ch = 'F' else '0';
        lvalid(u) := '1';
        valq(u)(slot) := '1';
        opq(u)(slot + 1) := ch;
        expq(u)(slot) := vr;
        aq(u)(slot) := va;
        bq(u)(slot) := vb;
        lnq(u)(slot) := nline;
      end if;
      v_in <= lvalid;
      if eof then
        drain := drain + 1;
        if drain > 40 then
          exit;
        end if;
      end if;
      cyc := cyc + 1;
    end loop;

    -- 3. report
    for j in 1 to 7 loop
      report "operation " & OPS(j) & ": " & integer'image(n_ok(j - 1)) & " of " & integer'image(n_in(j - 1))
        & " vectors checked, all equal" severity note;
      assert n_in(j - 1) > 0 or not ALL_OPS report "FAIL: no vector of operation " & OPS(j) severity failure;
      assert n_ok(j - 1) = n_in(j - 1) report "FAIL: not all results of operation " & OPS(j) severity failure;
    end loop;
    report "PASS fp32_tb: " & integer'image(nline) & " vectors" severity note;
    finish;
  end process;

end architecture sim;
