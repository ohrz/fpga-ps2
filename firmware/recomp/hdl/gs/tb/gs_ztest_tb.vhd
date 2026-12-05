-------------------------------------------------------------------------------
-- Title      : Testbench of gs_ztest with vectors of the CPU GS (PLAN M5)
-- File       : gs_ztest_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in ztest_vectors.cpp).
-- One Z line gives one pixel to gs_ztest in each clock. After each 7th line, the
-- testbench adds an idle clock (i_valid = '0'). The latency of the unit is 2 clocks.
-- Checks for each pixel:
--  1. o_pass is equal to the pass flag of the CPU GS (colour written).
--  2. The Z word after the write (the "before" word with o_data and o_be applied
--     if o_we = '1') is equal to the "after" word of the CPU GS.
--  3. If o_we = '1', o_be is the byte enable of the format (1111, 0111, 0011 or 1100).
--  4. o_unsup is '0'. o_valid is '0' in the idle clocks.
-- The CPU GS can not show a write with the same value. Because of this, the check of o_we
-- is only possible if the word changes (o_we must be '1').
-- The simulation stops with a failure if there is an error or no pixel.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_ztest_tb is
  generic (
    VECTORS : string := "ztest_vectors.txt"
  );
end entity gs_ztest_tb;

architecture sim of gs_ztest_tb is

  signal clk       : std_logic := '0';
  signal i_valid   : std_logic := '0';
  signal i_zpsm    : std_logic_vector(5 downto 0) := (others => '0');
  signal i_zte     : std_logic := '0';
  signal i_ztst    : std_logic_vector(1 downto 0) := (others => '0');
  signal i_zmsk    : std_logic := '0';
  signal i_z_allow : std_logic := '1';
  signal i_z       : std_logic_vector(31 downto 0) := (others => '0');
  signal i_old     : std_logic_vector(31 downto 0) := (others => '0');
  signal i_addr1   : std_logic := '0';
  signal o_valid   : std_logic;
  signal o_pass    : std_logic;
  signal o_we      : std_logic;
  signal o_be      : std_logic_vector(3 downto 0);
  signal o_data    : std_logic_vector(31 downto 0);
  signal o_unsup   : std_logic;

begin

  dut : entity work.gs_ztest
    port map (
      clk       => clk,
      i_valid   => i_valid,
      i_zpsm    => i_zpsm,
      i_zte     => i_zte,
      i_ztst    => i_ztst,
      i_zmsk    => i_zmsk,
      i_z_allow => i_z_allow,
      i_z       => i_z,
      i_old     => i_old,
      i_addr1   => i_addr1,
      o_valid   => o_valid,
      o_pass    => o_pass,
      o_we      => o_we,
      o_be      => o_be,
      o_data    => o_data,
      o_unsup   => o_unsup
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable tag       : character;
    variable psm       : std_logic_vector(7 downto 0);
    variable ztst, zte, zmsk, allow, addr1, pass : integer;
    variable z, before, aft : std_logic_vector(31 downto 0);
    variable lines     : natural := 0;
    variable errors    : natural := 0;
    variable writes    : natural := 0;
    variable passes    : natural := 0;
    -- the pixel of the last clock (the result comes one clock later)
    variable p_busy    : boolean := false;   -- previous clock had a pixel
    variable p_idle    : boolean := false;   -- previous clock was idle
    variable p_valid2  : boolean := false;   -- the clock before had a pixel
    variable p_psm     : std_logic_vector(7 downto 0);
    variable p_pass    : integer;
    variable p_before, p_after : std_logic_vector(31 downto 0);
    variable p_addr1   : integer;
    variable p_n       : natural := 0;
    variable q_busy    : boolean := false;
    variable q_idle    : boolean := false;
    variable q_psm     : std_logic_vector(7 downto 0);
    variable q_pass    : integer;
    variable q_before, q_after : std_logic_vector(31 downto 0);
    variable q_addr1   : integer;
    variable q_n       : natural := 0;
    variable word      : std_logic_vector(31 downto 0);
    variable want_be   : std_logic_vector(3 downto 0);

    procedure error(msg : string; n : natural) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL pixel " & integer'image(n) & ": " & msg severity error;
      end if;
    end procedure;

    -- check the result of the pixel that entered two clocks before
    procedure check is
    begin
      if q_idle then
        if o_valid /= '0' then error("o_valid in an idle clock", q_n); end if;
      elsif q_busy then
        if o_valid /= '1' then
          error("o_valid is not '1'", q_n);
        else
          if o_unsup /= '0' then error("o_unsup", q_n); end if;
          if (o_pass = '1') /= (q_pass = 1) then error("o_pass " & std_logic'image(o_pass) & ", CPU GS " & integer'image(q_pass), q_n); end if;
          word := q_before;
          if o_we = '1' then
            writes := writes + 1;
            if q_psm = x"31" then want_be := "0111";
            elsif q_psm = x"32" or q_psm = x"3A" then
              if q_addr1 = 1 then want_be := "1100"; else want_be := "0011"; end if;
            else want_be := "1111";
            end if;
            if o_be /= want_be then error("o_be", q_n); end if;
            for i in 0 to 3 loop
              if o_be(i) = '1' then word(i * 8 + 7 downto i * 8) := o_data(i * 8 + 7 downto i * 8); end if;
            end loop;
          elsif q_before /= q_after then
            error("Z word changed in the CPU GS but o_we = '0'", q_n);
          end if;
          if word /= q_after then
            error("Z word " & to_hstring(word) & ", CPU GS " & to_hstring(q_after) & " (before " & to_hstring(q_before) & ")", q_n);
          end if;
        end if;
      end if;
    end procedure;

    procedure tick is
    begin
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      -- the result of the pixel of the clock before the last clock is at the output now
      check;
      q_busy := p_busy; q_idle := p_idle; q_psm := p_psm; q_pass := p_pass;
      q_before := p_before; q_after := p_after; q_addr1 := p_addr1; q_n := p_n;
    end procedure;

  begin
    -- two clocks for the start: nothing to check
    tick; tick;
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      assert tag = 'Z' report "expected a Z line, line " & integer'image(lines + 1) severity failure;
      lines := lines + 1;
      hread(l, psm);
      read(l, ztst); read(l, zte); read(l, zmsk); read(l, allow); read(l, addr1);
      hread(l, z); hread(l, before); hread(l, aft);
      read(l, pass);

      i_valid   <= '1';
      i_zpsm    <= psm(5 downto 0);
      i_ztst    <= std_logic_vector(to_unsigned(ztst, 2));
      i_zte     <= '1' when zte = 1 else '0';
      i_zmsk    <= '1' when zmsk = 1 else '0';
      i_z_allow <= '1' when allow = 1 else '0';
      i_z       <= z;
      i_old     <= before;
      i_addr1   <= '1' when addr1 = 1 else '0';
      p_busy := true; p_idle := false; p_psm := psm; p_pass := pass;
      p_before := before; p_after := aft; p_addr1 := addr1; p_n := lines;
      if pass = 1 then passes := passes + 1; end if;
      tick;

      if lines mod 7 = 0 then
        i_valid <= '0';
        -- random data in the idle clock must not matter
        i_z <= not z;
        p_busy := false; p_idle := true;
        tick;
      end if;
    end loop;
    file_close(f);
    i_valid <= '0';
    p_busy := false; p_idle := true;
    tick; tick; tick;

    report integer'image(lines) & " pixels, " & integer'image(passes) & " with colour write, " & integer'image(writes) & " Z writes, " & integer'image(errors) & " errors";
    assert lines > 0 report "FAIL: no pixel in the vector file" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "gs_ztest_tb: PASS";
    wait;
  end process stimulus;

end architecture sim;
