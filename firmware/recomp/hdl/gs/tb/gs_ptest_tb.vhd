-------------------------------------------------------------------------------
-- Title      : Testbench of gs_ptest with vectors of the CPU GS (PLAN M5)
-- File       : gs_ptest_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in ptest_vectors.cpp). Lines that
-- start with "#" are comments. One P line gives one pixel to gs_ptest in each clock.
-- After each 7th line, the testbench adds an idle clock (i_valid = '0'). The latency
-- of the unit is 2 clocks.
-- Checks for each pixel:
--  1. The new frame word is equal to the "after" word of the CPU GS. The testbench
--     computes it: if o_fb_we = '1', (o_data and not o_mask) or (before and o_mask).
--  2. If the vector has ZCHK = 1, o_z_allow is equal to the Z write flag ZW of the CPU GS.
--  3. o_unsup is '0'. o_valid is '0' in the idle clocks.
-- The simulation stops with a failure if there is an error or no pixel.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_ptest_tb is
  generic (
    VECTORS : string := "ptest_vectors.txt"
  );
end entity gs_ptest_tb;

architecture sim of gs_ptest_tb is

  signal clk       : std_logic := '0';
  signal i_valid   : std_logic := '0';
  signal i_fpsm    : std_logic_vector(5 downto 0) := (others => '0');
  signal i_ate     : std_logic := '0';
  signal i_atst    : std_logic_vector(2 downto 0) := (others => '0');
  signal i_aref    : std_logic_vector(7 downto 0) := (others => '0');
  signal i_afail   : std_logic_vector(1 downto 0) := (others => '0');
  signal i_date    : std_logic := '0';
  signal i_datm    : std_logic := '0';
  signal i_fba     : std_logic := '0';
  signal i_fbmsk   : std_logic_vector(31 downto 0) := (others => '0');
  signal i_fge     : std_logic := '0';
  signal i_fogcol  : std_logic_vector(23 downto 0) := (others => '0');
  signal i_f       : std_logic_vector(7 downto 0) := (others => '0');
  signal i_rgba    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_old     : std_logic_vector(31 downto 0) := (others => '0');
  signal i_addr1   : std_logic := '0';
  signal o_valid   : std_logic;
  signal o_color   : std_logic_vector(31 downto 0);
  signal o_fb_we   : std_logic;
  signal o_z_allow : std_logic;
  signal o_data    : std_logic_vector(31 downto 0);
  signal o_mask    : std_logic_vector(31 downto 0);
  signal o_unsup   : std_logic;

begin

  dut : entity work.gs_ptest
    port map (
      clk       => clk,
      i_valid   => i_valid,
      i_fpsm    => i_fpsm,
      i_ate     => i_ate,
      i_atst    => i_atst,
      i_aref    => i_aref,
      i_afail   => i_afail,
      i_date    => i_date,
      i_datm    => i_datm,
      i_fba     => i_fba,
      i_fbmsk   => i_fbmsk,
      i_fge     => i_fge,
      i_fogcol  => i_fogcol,
      i_f       => i_f,
      i_rgba    => i_rgba,
      i_old     => i_old,
      i_addr1   => i_addr1,
      o_valid   => o_valid,
      o_color   => o_color,
      o_fb_we   => o_fb_we,
      o_z_allow => o_z_allow,
      o_data    => o_data,
      o_mask    => o_mask,
      o_unsup   => o_unsup
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable tag       : character;
    variable psm       : std_logic_vector(7 downto 0);
    variable ate, atst, afail, date, datm, fba, fge, addr1, zchk, zw : integer;
    variable aref, ff  : std_logic_vector(7 downto 0);
    variable fbmsk, rgba, before, aft : std_logic_vector(31 downto 0);
    variable fogcol    : std_logic_vector(23 downto 0);
    variable lines     : natural := 0;
    variable errors    : natural := 0;
    variable writes    : natural := 0;
    variable zchecks   : natural := 0;
    -- the pixel of the last clock and of the clock before (the result comes two clocks later)
    variable p_busy, q_busy : boolean := false;
    variable p_before, p_after, q_before, q_after : std_logic_vector(31 downto 0);
    variable p_zchk, p_zw, q_zchk, q_zw : integer := 0;
    variable p_n, q_n  : natural := 0;
    variable word      : std_logic_vector(31 downto 0);

    procedure error(msg : string; n : natural) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL pixel " & integer'image(n) & ": " & msg severity error;
      end if;
    end procedure;

    procedure check is
    begin
      if not q_busy then
        if o_valid /= '0' then error("o_valid in an idle clock", q_n); end if;
      elsif o_valid /= '1' then
        error("o_valid is not '1'", q_n);
      else
        if o_unsup /= '0' then error("o_unsup", q_n); end if;
        word := q_before;
        if o_fb_we = '1' then
          writes := writes + 1;
          word := (o_data and not o_mask) or (q_before and o_mask);
        end if;
        if word /= q_after then
          error("frame word " & to_hstring(word) & ", CPU GS " & to_hstring(q_after) & " (before " & to_hstring(q_before) &
                ", data " & to_hstring(o_data) & ", mask " & to_hstring(o_mask) & ", we " & std_logic'image(o_fb_we) & ")", q_n);
        end if;
        if q_zchk = 1 then
          zchecks := zchecks + 1;
          if (o_z_allow = '1') /= (q_zw = 1) then
            error("o_z_allow " & std_logic'image(o_z_allow) & ", CPU GS " & integer'image(q_zw), q_n);
          end if;
        end if;
      end if;
    end procedure;

    procedure tick is
    begin
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      check;
      q_busy := p_busy; q_before := p_before; q_after := p_after;
      q_zchk := p_zchk; q_zw := p_zw; q_n := p_n;
    end procedure;

  begin
    tick; tick;
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      next when l(l'left) = '#';
      read(l, tag);
      assert tag = 'P' report "expected a P line, line " & integer'image(lines + 1) severity failure;
      lines := lines + 1;
      hread(l, psm);
      read(l, ate); read(l, atst); hread(l, aref); read(l, afail); read(l, date); read(l, datm); read(l, fba);
      hread(l, fbmsk); read(l, fge); hread(l, fogcol); hread(l, ff); hread(l, rgba);
      read(l, addr1); read(l, zchk); read(l, zw);
      hread(l, before); hread(l, aft);

      i_valid  <= '1';
      i_fpsm   <= psm(5 downto 0);
      i_ate    <= '1' when ate = 1 else '0';
      i_atst   <= std_logic_vector(to_unsigned(atst, 3));
      i_aref   <= aref;
      i_afail  <= std_logic_vector(to_unsigned(afail, 2));
      i_date   <= '1' when date = 1 else '0';
      i_datm   <= '1' when datm = 1 else '0';
      i_fba    <= '1' when fba = 1 else '0';
      i_fbmsk  <= fbmsk;
      i_fge    <= '1' when fge = 1 else '0';
      i_fogcol <= fogcol;
      i_f      <= ff;
      i_rgba   <= rgba;
      i_old    <= before;
      i_addr1  <= '1' when addr1 = 1 else '0';
      p_busy := true; p_before := before; p_after := aft; p_zchk := zchk; p_zw := zw; p_n := lines;
      tick;

      if lines mod 7 = 0 then
        i_valid <= '0';
        i_rgba  <= not rgba;       -- data in the idle clock must not matter
        p_busy := false;
        tick;
      end if;
    end loop;
    file_close(f);
    i_valid <= '0';
    p_busy := false;
    tick; tick; tick;

    report integer'image(lines) & " pixels, " & integer'image(writes) & " colour writes, " & integer'image(zchecks) & " Z checks, " &
           integer'image(errors) & " errors";
    assert lines > 0 report "FAIL: no pixel in the vector file" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "gs_ptest_tb: PASS";
    wait;
  end process stimulus;

end architecture sim;
