-------------------------------------------------------------------------------
-- Title      : Testbench of gif_unpack with GS dumps (PLAN M5e)
-- File       : gif_unpack_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- STIMULUS: one line for each quadword, "G <path> <32 hex digits>" (bits 127..0),
--   or "X" for a GIF reset. gif_vectors.cpp writes it from a GS dump.
-- EXPECTED: the register writes of the CPU GS, in order:
--   "R <2 hex digits register> <16 hex digits value>" or "I <32 hex digits>" (image).
-- The testbench sends one stimulus line in each clock. It compares each output with
-- the next expected line: write 0, then write 1, then the image quadword.
-- At the end, all expected lines must be used.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gif_unpack_tb is
  generic (
    STIMULUS : string := "gif_stimulus.txt";
    EXPECTED : string := "gif_expected.txt"
  );
end entity gif_unpack_tb;

architecture sim of gif_unpack_tb is

  signal clk         : std_logic := '0';
  signal i_reset     : std_logic := '0';
  signal i_valid     : std_logic := '0';
  signal i_path      : std_logic_vector(1 downto 0) := "00";
  signal i_data      : std_logic_vector(127 downto 0) := (others => '0');
  signal o_w0_valid  : std_logic;
  signal o_w0_reg    : std_logic_vector(7 downto 0);
  signal o_w0_data   : std_logic_vector(63 downto 0);
  signal o_w1_valid  : std_logic;
  signal o_w1_reg    : std_logic_vector(7 downto 0);
  signal o_w1_data   : std_logic_vector(63 downto 0);
  signal o_img_valid : std_logic;
  signal o_img_data  : std_logic_vector(127 downto 0);

begin

  dut : entity work.gif_unpack
    port map (
      clk => clk, i_reset => i_reset, i_valid => i_valid, i_path => i_path, i_data => i_data,
      o_w0_valid => o_w0_valid, o_w0_reg => o_w0_reg, o_w0_data => o_w0_data,
      o_w1_valid => o_w1_valid, o_w1_reg => o_w1_reg, o_w1_data => o_w1_data,
      o_img_valid => o_img_valid, o_img_data => o_img_data
    );

  driver : process
    file fs, fe       : text;
    variable status   : file_open_status;
    variable ls, le   : line;
    variable kind     : character;
    variable path     : integer;
    variable data     : std_logic_vector(127 downto 0);
    variable count    : natural := 0;
    variable outputs  : natural := 0;
    variable errors   : natural := 0;

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL at quadword " & integer'image(count) & ", output " & integer'image(outputs) & ": " & msg severity error;
      end if;
    end procedure;

    procedure expect_reg(r : std_logic_vector(7 downto 0); v : std_logic_vector(63 downto 0)) is
      variable er : std_logic_vector(7 downto 0);
      variable ev : std_logic_vector(63 downto 0);
      variable k  : character;
    begin
      outputs := outputs + 1;
      if endfile(fe) then
        fail("write " & to_hstring(r) & " " & to_hstring(v) & ", no more expected lines");
        return;
      end if;
      readline(fe, le);
      read(le, k);
      if k /= 'R' then
        fail("write " & to_hstring(r) & " " & to_hstring(v) & ", expected an image quadword");
        return;
      end if;
      hread(le, er);
      hread(le, ev);
      if er /= r or ev /= v then
        fail("write " & to_hstring(r) & " " & to_hstring(v) & ", expected " & to_hstring(er) & " " & to_hstring(ev));
      end if;
    end procedure;

    procedure expect_img(v : std_logic_vector(127 downto 0)) is
      variable ev : std_logic_vector(127 downto 0);
      variable k  : character;
    begin
      outputs := outputs + 1;
      if endfile(fe) then
        fail("image " & to_hstring(v) & ", no more expected lines");
        return;
      end if;
      readline(fe, le);
      read(le, k);
      if k /= 'I' then
        fail("image " & to_hstring(v) & ", expected a register write");
        return;
      end if;
      hread(le, ev);
      if ev /= v then
        fail("image " & to_hstring(v) & ", expected " & to_hstring(ev));
      end if;
    end procedure;

    procedure check_outputs is
    begin
      if o_w0_valid = '1' then expect_reg(o_w0_reg, o_w0_data); end if;
      if o_w1_valid = '1' then expect_reg(o_w1_reg, o_w1_data); end if;
      if o_img_valid = '1' then expect_img(o_img_data); end if;
    end procedure;

  begin
    file_open(status, fs, STIMULUS, read_mode);
    assert status = open_ok report "cannot open " & STIMULUS severity failure;
    file_open(status, fe, EXPECTED, read_mode);
    assert status = open_ok report "cannot open " & EXPECTED severity failure;
    while not endfile(fs) loop
      readline(fs, ls);
      read(ls, kind);
      i_reset <= '0';
      i_valid <= '0';
      if kind = 'X' then
        i_reset <= '1';
      else
        read(ls, path);
        hread(ls, data);
        i_valid <= '1';
        i_path  <= std_logic_vector(to_unsigned(path, 2));
        i_data  <= data;
        count := count + 1;
      end if;
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      check_outputs;
    end loop;
    file_close(fs);
    if not endfile(fe) then
      fail("expected lines are left after the last quadword");
    end if;
    file_close(fe);
    report "gif_unpack_tb: " & integer'image(count) & " quadwords, " & integer'image(outputs) & " outputs, "
      & integer'image(errors) & " errors" severity note;
    assert count > 0 report "no quadwords in " & STIMULUS severity failure;
    assert errors = 0 report "gif_unpack_tb FAIL" severity failure;
    report "gif_unpack_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
