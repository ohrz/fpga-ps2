-------------------------------------------------------------------------------
-- Title      : Testbench of gs_addr with vectors of the CPU GS (PLAN M5)
-- File       : gs_addr_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, one line: psm bp bw x y addr nibble,
-- from gs_addr_vectors.cpp). Sends one vector in each clock and compares the
-- output one clock later. Reports the number of errors. The simulation stops with
-- a failure if a vector is wrong or if the file has no vectors.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_addr_tb is
  generic (
    VECTORS : string := "gs_addr_vectors.txt"
  );
end entity gs_addr_tb;

architecture sim of gs_addr_tb is

  signal clk      : std_logic := '0';
  signal i_valid  : std_logic := '0';
  signal i_psm    : std_logic_vector(5 downto 0) := (others => '0');
  signal i_bp     : std_logic_vector(13 downto 0) := (others => '0');
  signal i_bw     : std_logic_vector(5 downto 0) := (others => '0');
  signal i_x      : std_logic_vector(10 downto 0) := (others => '0');
  signal i_y      : std_logic_vector(10 downto 0) := (others => '0');
  signal o_valid  : std_logic;
  signal o_addr   : std_logic_vector(21 downto 0);
  signal o_nibble : std_logic;
  signal o_size   : std_logic_vector(1 downto 0);

begin

  dut : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => i_valid,
      i_psm    => i_psm,
      i_bp     => i_bp,
      i_bw     => i_bw,
      i_x      => i_x,
      i_y      => i_y,
      o_valid  => o_valid,
      o_addr   => o_addr,
      o_nibble => o_nibble,
      o_size   => o_size
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable psm, bp, bw, x, y, addr, nibble : integer;
    variable want_addr : integer := 0;
    variable want_nib  : integer := 0;
    variable want_psm  : integer := 0;
    variable pending   : boolean := false;
    variable count     : natural := 0;
    variable errors    : natural := 0;

    procedure check is
    begin
      if pending then
        if o_valid /= '1' or to_integer(unsigned(o_addr)) /= want_addr
          or (o_nibble = '1') /= (want_nib = 1) then
          errors := errors + 1;
          if errors <= 10 then
            report "FAIL psm " & integer'image(want_psm) & ": addr " & integer'image(to_integer(unsigned(o_addr)))
              & " nibble " & std_logic'image(o_nibble) & ", expected " & integer'image(want_addr)
              & " nibble " & integer'image(want_nib) severity error;
          end if;
        end if;
      end if;
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      read(l, psm); read(l, bp); read(l, bw); read(l, x); read(l, y); read(l, addr); read(l, nibble);
      i_valid <= '1';
      i_psm   <= std_logic_vector(to_unsigned(psm, 6));
      i_bp    <= std_logic_vector(to_unsigned(bp, 14));
      i_bw    <= std_logic_vector(to_unsigned(bw, 6));
      i_x     <= std_logic_vector(to_unsigned(x, 11));
      i_y     <= std_logic_vector(to_unsigned(y, 11));
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      -- the output of this vector is now in the register
      pending   := true;
      want_addr := addr;
      want_nib  := nibble;
      want_psm  := psm;
      check;
      count := count + 1;
    end loop;
    file_close(f);
    report "gs_addr_tb: " & integer'image(count) & " vectors, " & integer'image(errors) & " errors" severity note;
    assert count > 0 report "no vectors in " & VECTORS severity failure;
    assert errors = 0 report "gs_addr_tb FAIL" severity failure;
    report "gs_addr_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
