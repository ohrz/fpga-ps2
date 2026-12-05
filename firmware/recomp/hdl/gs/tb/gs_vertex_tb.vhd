-------------------------------------------------------------------------------
-- Title      : Testbench of gs_vertex with vectors of the CPU GS (PLAN M5)
-- File       : gs_vertex_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in vertex_vectors.cpp):
--   X              one clock with i_reset 1
--   I <n>          n clocks with i_valid 0
--   W <reg> <value> <k> [record]   one register write in one clock
-- After each clock, the testbench compares o_valid with k. If k is 1, it compares
-- the record: type, attributes, context, number of vertices, offset, and all
-- fields of the vertices 0 to nv-1. Reports the number of errors. The simulation
-- stops with a failure if a record is wrong or if the file has no writes.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.gs_vertex_pkg.all;

entity gs_vertex_tb is
  generic (
    VECTORS : string := "vertex_vectors.txt"
  );
end entity gs_vertex_tb;

architecture sim of gs_vertex_tb is

  signal clk     : std_logic := '0';
  signal i_reset : std_logic := '0';
  signal i_valid : std_logic := '0';
  signal i_reg   : std_logic_vector(7 downto 0)  := (others => '0');
  signal i_data  : std_logic_vector(63 downto 0) := (others => '0');
  signal o_valid : std_logic;
  signal o_prim  : gs_prim_t;

begin

  dut : entity work.gs_vertex
    port map (
      clk     => clk,
      i_reset => i_reset,
      i_valid => i_valid,
      i_reg   => i_reg,
      i_data  => i_data,
      o_valid => o_valid,
      o_prim  => o_prim
    );

  stimulus : process
    file f            : text;
    variable status   : file_open_status;
    variable l        : line;
    variable kind     : character;
    variable reg      : std_logic_vector(7 downto 0);
    variable value    : std_logic_vector(63 downto 0);
    variable k, nv, n : integer;
    variable attr     : std_logic_vector(11 downto 0);
    variable ofx, ofy : std_logic_vector(15 downto 0);
    variable want     : gs_vertex_array_t;
    variable h16      : std_logic_vector(15 downto 0);
    variable lineno   : natural := 0;
    variable writes   : natural := 0;
    variable prims    : natural := 0;
    variable errors   : natural := 0;
    variable bad      : boolean;

    procedure tick is
    begin
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
    end procedure;

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL line " & integer'image(lineno) & ": " & msg severity error;
      end if;
    end procedure;

    procedure expect_idle is
    begin
      if o_valid /= '0' then
        fail("o_valid 1, expected 0");
      end if;
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      lineno := lineno + 1;
      read(l, kind);
      case kind is
        when 'X' =>
          i_valid <= '0';
          i_reset <= '1';
          tick;
          i_reset <= '0';
          expect_idle;
        when 'I' =>
          read(l, n);
          i_valid <= '0';
          for i in 1 to n loop
            tick;
            expect_idle;
          end loop;
        when 'W' =>
          hread(l, reg);
          hread(l, value);
          read(l, k);
          i_valid <= '1';
          i_reg   <= reg;
          i_data  <= value;
          tick;
          i_valid <= '0';
          writes := writes + 1;
          if k = 0 then
            expect_idle;
          else
            prims := prims + 1;
            hread(l, attr);
            read(l, nv);
            hread(l, ofx);
            hread(l, ofy);
            for i in 0 to nv - 1 loop
              hread(l, want(i).x);
              hread(l, want(i).y);
              hread(l, want(i).z);
              hread(l, want(i).rgba);
              hread(l, want(i).s);
              hread(l, want(i).t);
              hread(l, want(i).q);
              hread(l, h16);
              want(i).u := h16(13 downto 0);
              hread(l, h16);
              want(i).v := h16(13 downto 0);
              hread(l, want(i).f);
            end loop;
            if o_valid /= '1' then
              fail("o_valid 0, expected a primitive of type " & integer'image(to_integer(unsigned(attr(2 downto 0)))));
            else
              bad := o_prim.ptype /= attr(2 downto 0) or o_prim.attr /= attr(10 downto 0) or o_prim.ctxt /= attr(9)
                     or to_integer(o_prim.nvert) /= nv or o_prim.ofx /= ofx or o_prim.ofy /= ofy;
              if bad then
                fail("type " & to_hstring(o_prim.ptype) & " attr " & to_hstring(o_prim.attr) & " nv "
                     & integer'image(to_integer(o_prim.nvert)) & " ofs " & to_hstring(o_prim.ofx) & "," & to_hstring(o_prim.ofy)
                     & ", expected attr " & to_hstring(attr) & " nv " & integer'image(nv) & " ofs "
                     & to_hstring(ofx) & "," & to_hstring(ofy));
              end if;
              for i in 0 to nv - 1 loop
                if o_prim.v(i) /= want(i) then
                  fail("vertex " & integer'image(i) & ": xy " & to_hstring(o_prim.v(i).x) & "," & to_hstring(o_prim.v(i).y)
                       & " z " & to_hstring(o_prim.v(i).z) & " rgba " & to_hstring(o_prim.v(i).rgba)
                       & " stq " & to_hstring(o_prim.v(i).s) & "," & to_hstring(o_prim.v(i).t) & "," & to_hstring(o_prim.v(i).q)
                       & " uv " & to_hstring(o_prim.v(i).u) & "," & to_hstring(o_prim.v(i).v) & " f " & to_hstring(o_prim.v(i).f)
                       & ", expected xy " & to_hstring(want(i).x) & "," & to_hstring(want(i).y)
                       & " z " & to_hstring(want(i).z) & " rgba " & to_hstring(want(i).rgba)
                       & " stq " & to_hstring(want(i).s) & "," & to_hstring(want(i).t) & "," & to_hstring(want(i).q)
                       & " uv " & to_hstring(want(i).u) & "," & to_hstring(want(i).v) & " f " & to_hstring(want(i).f));
                end if;
              end loop;
            end if;
          end if;
        when others =>
          report "unknown line " & integer'image(lineno) & " in " & VECTORS severity failure;
      end case;
    end loop;
    file_close(f);
    report "gs_vertex_tb: " & integer'image(writes) & " writes, " & integer'image(prims) & " primitives, "
      & integer'image(errors) & " errors" severity note;
    assert writes > 0 report "no writes in " & VECTORS severity failure;
    assert errors = 0 report "gs_vertex_tb FAIL" severity failure;
    report "gs_vertex_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
