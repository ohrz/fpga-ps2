-------------------------------------------------------------------------------
-- Title      : Testbench of gs_sprite with vectors of the CPU GS (PLAN M5f)
-- File       : gs_sprite_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in sprite_vectors.cpp).
-- For each sprite: starts gs_sprite with the register values of the S line and
-- applies the pixel writes to a memory model of 4 MiB. Each byte of the model
-- holds the number of the sprite that wrote it last. Then the testbench compares
-- the written bytes with the W lines: the same bytes, the same values.
-- Back pressure: i_ready is always '1' for even sprites. For odd sprites, i_ready
-- comes from a pseudo-random sequence (75 percent '1').
-- Other checks: o_unsup must be '0', a write must have a byte enable, o_valid
-- must be '0' with o_done, and o_done must come before a time limit.
-- Reports the number of sprites, writes and errors, and the clocks for each
-- write with i_ready = '1'. The simulation stops with a failure if there is an
-- error or if the file has no sprites.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_sprite_tb is
  generic (
    VECTORS : string := "sprite_vectors.txt"
  );
end entity gs_sprite_tb;

architecture sim of gs_sprite_tb is

  constant MEM_BYTES : natural := 4 * 1024 * 1024;

  signal clk        : std_logic := '0';
  signal rst        : std_logic := '1';
  signal i_start    : std_logic := '0';
  signal i_frame    : std_logic_vector(63 downto 0) := (others => '0');
  signal i_scissor  : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyoffset : std_logic_vector(63 downto 0) := (others => '0');
  signal i_fba      : std_logic := '0';
  signal i_scanmsk  : std_logic_vector(1 downto 0) := (others => '0');
  signal i_xyz0     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyz1     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq    : std_logic_vector(63 downto 0) := (others => '0');
  signal o_busy     : std_logic;
  signal o_done     : std_logic;
  signal o_unsup    : std_logic;
  signal o_valid    : std_logic;
  signal i_ready    : std_logic := '1';
  signal o_addr     : std_logic_vector(19 downto 0);
  signal o_be       : std_logic_vector(3 downto 0);
  signal o_data     : std_logic_vector(31 downto 0);
  signal o_x        : std_logic_vector(10 downto 0);
  signal o_y        : std_logic_vector(10 downto 0);

  -- memory model: sprite number * 256 + byte value (0: no write)
  type mem_t is array (0 to MEM_BYTES - 1) of integer;
  type mem_ptr is access mem_t;

begin

  dut : entity work.gs_sprite
    port map (
      clk        => clk,
      rst        => rst,
      i_start    => i_start,
      i_frame    => i_frame,
      i_scissor  => i_scissor,
      i_xyoffset => i_xyoffset,
      i_fba      => i_fba,
      i_scanmsk  => i_scanmsk,
      i_xyz0     => i_xyz0,
      i_xyz1     => i_xyz1,
      i_rgbaq    => i_rgbaq,
      o_busy     => o_busy,
      o_done     => o_done,
      o_unsup    => o_unsup,
      o_valid    => o_valid,
      i_ready    => i_ready,
      o_addr     => o_addr,
      o_be       => o_be,
      o_data     => o_data,
      o_x        => o_x,
      o_y        => o_y
    );

  stimulus : process
    file f              : text;
    variable status     : file_open_status;
    variable l          : line;
    variable tag        : character;
    variable frame, scissor, xyoffset, xyz0, xyz1, rgbaq : std_logic_vector(63 downto 0);
    variable fba, scanmsk, words : integer;
    variable word, be   : integer;
    variable data       : std_logic_vector(31 downto 0);
    variable mem        : mem_ptr := new mem_t'(others => 0);
    variable sprite     : natural := 0;
    variable errors     : natural := 0;
    variable writes     : natural := 0;
    variable got_bytes  : natural := 0;
    variable want_bytes : natural := 0;
    variable clocks     : natural := 0;
    variable fast_clk   : natural := 0;
    variable fast_wr    : natural := 0;
    variable sprite_wr  : natural := 0;
    variable lfsr       : unsigned(15 downto 0) := x"ACE1";
    variable a, v, m    : integer;
    variable done       : boolean;

    procedure error(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL sprite " & integer'image(sprite) & ": " & msg severity error;
      end if;
    end procedure;

    procedure tick is
    begin
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
    end procedure;

  begin
    tick;
    rst <= '0';
    tick;
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      assert tag = 'S' report "expected an S line, sprite " & integer'image(sprite + 1) severity failure;
      sprite := sprite + 1;
      hread(l, frame); hread(l, scissor); hread(l, xyoffset);
      read(l, fba); read(l, scanmsk);
      hread(l, xyz0); hread(l, xyz1); hread(l, rgbaq);
      read(l, words);

      -- start the unit
      i_frame    <= frame;
      i_scissor  <= scissor;
      i_xyoffset <= xyoffset;
      i_fba      <= '1' when fba = 1 else '0';
      i_scanmsk  <= std_logic_vector(to_unsigned(scanmsk, 2));
      i_xyz0     <= xyz0;
      i_xyz1     <= xyz1;
      i_rgbaq    <= rgbaq;
      i_start    <= '1';
      i_ready    <= '1';
      tick;
      i_start    <= '0';

      -- collect the writes until o_done
      clocks    := 1;
      sprite_wr := 0;
      done      := false;
      while not done loop
        if sprite mod 2 = 1 then
          lfsr    := lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
          i_ready <= '0' when lfsr(1 downto 0) = "00" else '1';
        end if;
        wait for 1 ns;   -- i_ready is now valid for the outputs
        if o_valid = '1' and i_ready = '1' then
          writes    := writes + 1;
          sprite_wr := sprite_wr + 1;
          if o_be = "0000" then
            error("write without byte enable");
          end if;
          for i in 0 to 3 loop
            if o_be(i) = '1' then
              a := to_integer(unsigned(o_addr)) * 4 + i;
              v := to_integer(unsigned(o_data(i * 8 + 7 downto i * 8)));
              if mem(a) / 256 /= sprite then
                got_bytes := got_bytes + 1;
              end if;
              mem(a) := sprite * 256 + v;
            end if;
          end loop;
        end if;
        if o_done = '1' then
          done := true;
          if o_unsup = '1' then
            error("o_unsup");
          end if;
          if o_valid = '1' then
            error("o_valid with o_done");
          end if;
        else
          wait for 4 ns;
          tick;
          clocks := clocks + 1;
          if clocks > 4 * (words * 4 + 16) + 2 * 4096 * 4 then
            error("no o_done after " & integer'image(clocks) & " clocks");
            done := true;
          end if;
        end if;
      end loop;
      if sprite mod 2 = 0 then
        fast_clk := fast_clk + clocks;
        fast_wr  := fast_wr + sprite_wr;
      end if;
      wait for 4 ns;
      tick;
      i_ready <= '1';

      -- compare with the W lines
      for k in 1 to words loop
        readline(f, l);
        read(l, tag);
        assert tag = 'W' report "expected a W line, sprite " & integer'image(sprite) severity failure;
        read(l, word); read(l, be); hread(l, data);
        m := be;
        for i in 0 to 3 loop
          if m mod 2 = 1 then
            want_bytes := want_bytes + 1;
            a := word * 4 + i;
            v := to_integer(unsigned(data(i * 8 + 7 downto i * 8)));
            if mem(a) / 256 /= sprite then
              error("byte " & integer'image(a) & " not written, expected " & integer'image(v));
            elsif mem(a) mod 256 /= v then
              error("byte " & integer'image(a) & " is " & integer'image(mem(a) mod 256) & ", expected " & integer'image(v));
            end if;
          end if;
          m := m / 2;
        end loop;
      end loop;
      -- the same number of bytes: the unit wrote no other byte
      if got_bytes /= want_bytes then
        error("wrote " & integer'image(got_bytes) & " bytes, expected " & integer'image(want_bytes) & " (all sprites so far)");
        want_bytes := got_bytes;
      end if;
    end loop;
    file_close(f);
    report "gs_sprite_tb: " & integer'image(sprite) & " sprites, " & integer'image(writes) & " writes, "
      & integer'image(got_bytes) & " bytes, " & integer'image(errors) & " errors" severity note;
    report "gs_sprite_tb: i_ready always 1: " & integer'image(fast_wr) & " writes in " & integer'image(fast_clk)
      & " clocks (start to o_done)" severity note;
    assert sprite > 0 report "no sprites in " & VECTORS severity failure;
    assert errors = 0 report "gs_sprite_tb FAIL" severity failure;
    report "gs_sprite_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
