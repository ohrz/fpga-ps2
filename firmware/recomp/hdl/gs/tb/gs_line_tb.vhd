-------------------------------------------------------------------------------
-- Title      : Testbench of gs_line with vectors of the CPU GS (PLAN M5)
-- File       : gs_line_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in line_vectors.cpp).
-- For each primitive (point or line): reads the P lines of the CPU GS into a
-- pixel map of 1024 x 1024 entries. Then the testbench starts gs_line with the
-- register values of the L line and collects the pixel stream until o_done.
-- The comparison does not depend on the order of the pixels. Each pixel of the
-- stream must be in the map. A pixel can come twice (float rounding of the CPU GS
-- plots it twice). The last write of a pixel must have the expected value. After o_done, the
-- number of different pixels of the stream must be equal to the number of P lines.
-- The number of pixel writes (with repeats) must be equal to the writes field of the L line.
-- Back pressure: i_ready is always '1' for even primitives. For odd primitives,
-- i_ready comes from a pseudo-random sequence (75 percent '1').
-- Other checks: o_valid must be '0' with o_done, the position must be in the map,
-- and o_done must come before a time limit. The unit must have o_busy = '0' at
-- the next start.
-- Reports the number of primitives, pixels and errors, and the clocks for the
-- primitives with i_ready = '1'. The simulation stops with a failure if there is
-- an error or if the file has no primitives.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_line_tb is
  generic (
    VECTORS : string := "line_vectors.txt"
  );
end entity gs_line_tb;

architecture sim of gs_line_tb is

  constant MAP_W : natural := 1024;

  signal clk        : std_logic := '0';
  signal rst        : std_logic := '1';
  signal i_start    : std_logic := '0';
  signal i_scissor  : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyoffset : std_logic_vector(63 downto 0) := (others => '0');
  signal i_scanmsk  : std_logic_vector(1 downto 0) := (others => '0');
  signal i_prim     : std_logic_vector(2 downto 0) := (others => '0');
  signal i_iip      : std_logic := '0';
  signal i_xyz0     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyz1     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq0   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq    : std_logic_vector(63 downto 0) := (others => '0');
  signal o_busy     : std_logic;
  signal o_done     : std_logic;
  signal o_valid    : std_logic;
  signal i_ready    : std_logic := '1';
  signal o_x        : std_logic_vector(10 downto 0);
  signal o_y        : std_logic_vector(10 downto 0);
  signal o_rgba     : std_logic_vector(31 downto 0);

  -- pixel map: primitive number (expected), minus primitive number (seen), 0 (not expected)
  type map_t is array (0 to MAP_W * MAP_W - 1) of integer;
  type map_ptr is access map_t;

begin

  dut : entity work.gs_line
    port map (
      clk        => clk,
      rst        => rst,
      i_start    => i_start,
      i_prim     => i_prim,
      i_iip      => i_iip,
      i_scissor  => i_scissor,
      i_xyoffset => i_xyoffset,
      i_scanmsk  => i_scanmsk,
      i_xyz0     => i_xyz0,
      i_xyz1     => i_xyz1,
      i_rgbaq0   => i_rgbaq0,
      i_rgbaq    => i_rgbaq,
      o_busy     => o_busy,
      o_done     => o_done,
      o_valid    => o_valid,
      i_ready    => i_ready,
      o_x        => o_x,
      o_y        => o_y,
      o_rgba     => o_rgba
    );

  stimulus : process
    file f              : text;
    variable status     : file_open_status;
    variable l          : line;
    variable tag        : character;
    variable xyoffset, scissor, xyz0, xyz1, rgbaq0, rgbaq : std_logic_vector(63 downto 0);
    variable prim, iip, scanmsk, npix, nwrites : integer;
    variable px, py     : integer;
    variable rgba       : std_logic_vector(31 downto 0);
    variable stamp      : map_ptr := new map_t'(others => 0);   -- primitive number
    variable colour     : map_ptr := new map_t'(others => 0);   -- expected R, G, B
    variable alpha      : map_ptr := new map_t'(others => 0);   -- expected A
    variable lastc      : map_ptr := new map_t'(others => 0);   -- R, G, B of the last write in the stream
    variable lasta      : map_ptr := new map_t'(others => 0);   -- A of the last write in the stream
    type list_t is array (0 to 16383) of integer;
    variable seen       : list_t;                                -- pixel indices in the stream (first write)
    variable nseen       : natural := 0;
    variable dups       : natural := 0;
    variable dup_prims  : natural := 0;
    variable prim_dups  : natural := 0;
    variable prm        : natural := 0;
    variable errors     : natural := 0;
    variable pixels     : natural := 0;
    variable tri_px     : natural := 0;
    variable clocks     : natural := 0;
    variable fast_clk   : natural := 0;
    variable fast_px    : natural := 0;
    variable lfsr       : unsigned(15 downto 0) := x"ACE1";
    variable idx        : integer;
    variable done       : boolean;

    procedure error(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL primitive " & integer'image(prm) & ": " & msg severity error;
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
      assert tag = 'L' report "expected an L line, primitive " & integer'image(prm + 1) severity failure;
      prm := prm + 1;
      read(l, prim); read(l, iip);
      hread(l, xyoffset); hread(l, scissor); read(l, scanmsk);
      hread(l, xyz0); hread(l, xyz1); hread(l, rgbaq0); hread(l, rgbaq);
      read(l, npix); read(l, nwrites);

      -- expected pixels of the CPU GS
      for k in 1 to npix loop
        readline(f, l);
        read(l, tag);
        assert tag = 'P' report "expected a P line, primitive " & integer'image(prm) severity failure;
        read(l, px); read(l, py); hread(l, rgba);
        idx := py * MAP_W + px;
        stamp(idx)  := prm;
        colour(idx) := to_integer(unsigned(rgba(23 downto 0)));
        alpha(idx)  := to_integer(unsigned(rgba(31 downto 24)));
      end loop;

      -- start the unit
      assert o_busy = '0' report "unit is busy before the start" severity failure;
      i_scissor  <= scissor;
      i_xyoffset <= xyoffset;
      i_scanmsk  <= std_logic_vector(to_unsigned(scanmsk, 2));
      i_xyz0     <= xyz0;
      i_xyz1     <= xyz1;
      i_prim     <= std_logic_vector(to_unsigned(prim, 3));
      i_iip      <= '1' when iip = 1 else '0';
      i_rgbaq0   <= rgbaq0;
      i_rgbaq    <= rgbaq;
      i_start    <= '1';
      i_ready    <= '1';
      tick;
      i_start    <= '0';

      -- collect the pixels until o_done
      clocks := 1;
      tri_px := 0;
      nseen     := 0;
      prim_dups := 0;
      done   := false;
      while not done loop
        if prm mod 2 = 1 then
          lfsr    := lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
          i_ready <= '0' when lfsr(1 downto 0) = "00" else '1';
        end if;
        wait for 1 ns;   -- i_ready is now valid for the outputs
        if o_valid = '1' and i_ready = '1' then
          tri_px := tri_px + 1;
          px := to_integer(unsigned(o_x));
          py := to_integer(unsigned(o_y));
          if px >= MAP_W or py >= MAP_W then
            error("pixel " & integer'image(px) & "," & integer'image(py) & " outside the map");
          else
            idx := py * MAP_W + px;
            if stamp(idx) = -prm then
              -- a repeated pixel: the last write wins (the CPU GS can plot a pixel twice)
              dups := dups + 1;
              prim_dups := prim_dups + 1;
            elsif stamp(idx) /= prm then
              error("pixel " & integer'image(px) & "," & integer'image(py) & " not expected");
            else
              stamp(idx) := -prm;
              if nseen <= 16383 then seen(nseen) := idx; end if;
              nseen := nseen + 1;
            end if;
            if stamp(idx) = -prm then
              lastc(idx) := to_integer(unsigned(o_rgba(23 downto 0)));
              lasta(idx) := to_integer(unsigned(o_rgba(31 downto 24)));
            end if;
          end if;
        end if;
        if o_done = '1' then
          done := true;
          if o_valid = '1' then
            error("o_valid with o_done");
          end if;
        else
          wait for 4 ns;
          tick;
          clocks := clocks + 1;
          if clocks > 20000 then
            error("no o_done after " & integer'image(clocks) & " clocks");
            done := true;
          end if;
        end if;
      end loop;
      if prm mod 2 = 0 then
        fast_clk := fast_clk + clocks;
        fast_px  := fast_px + tri_px;
      end if;
      wait for 4 ns;
      tick;
      i_ready <= '1';

      -- pixels of the CPU GS that the unit did not give
      if tri_px /= nwrites then
        error("unit gave " & integer'image(tri_px) & " pixel writes, CPU GS " & integer'image(nwrites));
      end if;
      if nseen /= npix then
        error("unit gave " & integer'image(nseen) & " different pixels, CPU GS " & integer'image(npix));
      end if;
      for k in 0 to minimum(nseen, 16384) - 1 loop
        idx := seen(k);
        if lastc(idx) /= colour(idx) or lasta(idx) /= alpha(idx) then
          error("pixel " & integer'image(idx mod MAP_W) & "," & integer'image(idx / MAP_W) & " has the wrong colour");
        end if;
      end loop;
      if prim_dups > 0 then dup_prims := dup_prims + 1; end if;
      pixels := pixels + nseen;
    end loop;
    file_close(f);
    report "gs_line_tb: " & integer'image(prm) & " primitives, " & integer'image(pixels) & " pixels, "
      & integer'image(errors) & " errors" severity note;
    report "gs_line_tb: " & integer'image(dups) & " repeated pixels in " & integer'image(dup_prims)
      & " primitives (the last write wins, the CPU GS gives the same colour)" severity note;
    report "gs_line_tb: i_ready always 1 (even primitives): " & integer'image(fast_px) & " pixels in "
      & integer'image(fast_clk) & " clocks (start to o_done)" severity note;
    assert prm > 0 report "no primitives in " & VECTORS severity failure;
    assert errors = 0 report "gs_line_tb FAIL" severity failure;
    report "gs_line_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
