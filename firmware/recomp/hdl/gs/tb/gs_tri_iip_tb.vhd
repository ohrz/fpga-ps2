-------------------------------------------------------------------------------
-- Title      : Testbench of gs_tri_iip with vectors of the CPU GS (PLAN O6 study)
-- File       : gs_tri_iip_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in tri_iip_vectors.cpp).
-- For each triangle: reads the P lines of the CPU GS into a pixel map of
-- 1024 x 1024 entries (colour and Z). Then the testbench starts gs_tri_iip with the
-- register values of the T line and collects the pixel stream until o_done.
-- The comparison does not depend on the order of the pixels. Each pixel of the
-- stream must be in the map, once, with the same colour and Z. After o_done, the
-- number of pixels of the stream must be equal to the number of P lines.
-- Back pressure: i_ready is always '1' for even triangles. For odd triangles,
-- i_ready comes from a pseudo-random sequence (75 percent '1').
-- Other checks: o_valid must be '0' with o_done, the position must be in the map,
-- o_over must be 0, and o_done must come before a time limit. The unit must have o_busy = '0' at
-- the next start.
-- Reports the number of triangles, pixels and errors, and the clocks for the
-- triangles with i_ready = '1'. The simulation stops with a failure if there is
-- an error or if the file has no triangles.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_tri_iip_tb is
  generic (
    VECTORS : string := "tri_vectors.txt";
    COV     : boolean := false   -- gs_tri_iip with gs_tri_cov (the pixels must be the same)
  );
end entity gs_tri_iip_tb;

architecture sim of gs_tri_iip_tb is

  constant MAP_W : natural := 1024;

  signal clk        : std_logic := '0';
  signal rst        : std_logic := '1';
  signal i_start    : std_logic := '0';
  signal i_scissor  : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyoffset : std_logic_vector(63 downto 0) := (others => '0');
  signal i_scanmsk  : std_logic_vector(1 downto 0) := (others => '0');
  signal i_iip      : std_logic := '0';
  signal i_xyz0     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyz1     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyz2     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq0   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq1   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq2   : std_logic_vector(63 downto 0) := (others => '0');
  signal o_busy     : std_logic;
  signal o_done     : std_logic;
  signal o_over     : std_logic;
  signal o_valid    : std_logic;
  signal i_ready    : std_logic := '1';
  signal o_x        : std_logic_vector(10 downto 0);
  signal o_y        : std_logic_vector(10 downto 0);
  signal o_rgba     : std_logic_vector(31 downto 0);
  signal o_z        : std_logic_vector(31 downto 0);

  -- pixel map: triangle number (expected), minus triangle number (seen), 0 (not expected)
  type map_t is array (0 to MAP_W * MAP_W - 1) of integer;
  type map_ptr is access map_t;

begin

  dut : entity work.gs_tri_iip
    generic map (COV => COV)
    port map (
      clk        => clk,
      rst        => rst,
      i_start    => i_start,
      i_scissor  => i_scissor,
      i_xyoffset => i_xyoffset,
      i_scanmsk  => i_scanmsk,
      i_iip      => i_iip,
      i_xyz0     => i_xyz0,
      i_xyz1     => i_xyz1,
      i_xyz2     => i_xyz2,
      i_rgbaq0   => i_rgbaq0,
      i_rgbaq1   => i_rgbaq1,
      i_rgbaq2   => i_rgbaq2,
      o_busy     => o_busy,
      o_done     => o_done,
      o_over     => o_over,
      o_valid    => o_valid,
      i_ready    => i_ready,
      o_x        => o_x,
      o_y        => o_y,
      o_rgba     => o_rgba,
      o_z        => o_z
    );

  stimulus : process
    file f              : text;
    variable status     : file_open_status;
    variable l          : line;
    variable tag        : character;
    variable xyoffset, scissor, xyz0, xyz1, xyz2, rgbaq0, rgbaq1, rgbaq2 : std_logic_vector(63 downto 0);
    variable scanmsk, iip, npix : integer;
    variable px, py     : integer;
    variable rgba, zv   : std_logic_vector(31 downto 0);
    variable stamp      : map_ptr := new map_t'(others => 0);   -- triangle number
    variable colour     : map_ptr := new map_t'(others => 0);   -- expected R, G, B
    variable alpha      : map_ptr := new map_t'(others => 0);   -- expected A
    variable zhi        : map_ptr := new map_t'(others => 0);   -- expected Z, bits 31..16
    variable zlo        : map_ptr := new map_t'(others => 0);   -- expected Z, bits 15..0
    variable tri        : natural := 0;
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
        report "FAIL triangle " & integer'image(tri) & ": " & msg severity error;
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
      assert tag = 'T' report "expected a T line, triangle " & integer'image(tri + 1) severity failure;
      tri := tri + 1;
      hread(l, xyoffset); hread(l, scissor); read(l, scanmsk); read(l, iip);
      hread(l, xyz0); hread(l, xyz1); hread(l, xyz2); hread(l, rgbaq0); hread(l, rgbaq1); hread(l, rgbaq2);
      read(l, npix);

      -- expected pixels of the CPU GS
      for k in 1 to npix loop
        readline(f, l);
        read(l, tag);
        assert tag = 'P' report "expected a P line, triangle " & integer'image(tri) severity failure;
        read(l, px); read(l, py); hread(l, rgba); hread(l, zv);
        idx := py * MAP_W + px;
        stamp(idx)  := tri;
        colour(idx) := to_integer(unsigned(rgba(23 downto 0)));
        alpha(idx)  := to_integer(unsigned(rgba(31 downto 24)));
        zhi(idx)    := to_integer(unsigned(zv(31 downto 16)));
        zlo(idx)    := to_integer(unsigned(zv(15 downto 0)));
      end loop;

      -- start the unit
      assert o_busy = '0' report "unit is busy before the start" severity failure;
      i_scissor  <= scissor;
      i_xyoffset <= xyoffset;
      i_scanmsk  <= std_logic_vector(to_unsigned(scanmsk, 2));
      i_xyz0     <= xyz0;
      i_xyz1     <= xyz1;
      i_xyz2     <= xyz2;
      i_iip      <= '1' when iip = 1 else '0';
      i_rgbaq0   <= rgbaq0;
      i_rgbaq1   <= rgbaq1;
      i_rgbaq2   <= rgbaq2;
      i_start    <= '1';
      i_ready    <= '1';
      tick;
      i_start    <= '0';

      -- collect the pixels until o_done
      clocks := 1;
      tri_px := 0;
      done   := false;
      while not done loop
        if tri mod 2 = 1 then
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
            if stamp(idx) = -tri then
              error("pixel " & integer'image(px) & "," & integer'image(py) & " twice");
            elsif stamp(idx) /= tri then
              error("pixel " & integer'image(px) & "," & integer'image(py) & " not expected");
            else
              stamp(idx) := -tri;
              if to_integer(unsigned(o_rgba(23 downto 0))) /= colour(idx) or
                 to_integer(unsigned(o_rgba(31 downto 24))) /= alpha(idx) then
                error("pixel " & integer'image(px) & "," & integer'image(py) & " has the wrong colour");
              end if;
              if to_integer(unsigned(o_z(31 downto 16))) /= zhi(idx) or
                 to_integer(unsigned(o_z(15 downto 0))) /= zlo(idx) then
                error("pixel " & integer'image(px) & "," & integer'image(py) & " has the wrong Z");
              end if;
            end if;
          end if;
        end if;
        if o_done = '1' then
          done := true;
          if o_valid = '1' then
            error("o_valid with o_done");
          end if;
          if o_over = '1' then
            error("o_over is set");
          end if;
        else
          wait for 4 ns;
          tick;
          clocks := clocks + 1;
          if clocks > 4 * 300 * 300 then
            error("no o_done after " & integer'image(clocks) & " clocks");
            done := true;
          end if;
        end if;
      end loop;
      if tri mod 2 = 0 then
        fast_clk := fast_clk + clocks;
        fast_px  := fast_px + tri_px;
      end if;
      wait for 4 ns;
      tick;
      i_ready <= '1';

      -- pixels of the CPU GS that the unit did not give
      if tri_px /= npix then
        error("unit gave " & integer'image(tri_px) & " pixels, CPU GS " & integer'image(npix));
      end if;
      pixels := pixels + tri_px;
    end loop;
    file_close(f);
    report "gs_tri_iip_tb: " & integer'image(tri) & " triangles, " & integer'image(pixels) & " pixels, "
      & integer'image(errors) & " errors" severity note;
    report "gs_tri_iip_tb: i_ready always 1 (even triangles): " & integer'image(fast_px) & " pixels in "
      & integer'image(fast_clk) & " clocks (start to o_done)" severity note;
    assert tri > 0 report "no triangles in " & VECTORS severity failure;
    assert errors = 0 report "gs_tri_iip_tb FAIL" severity failure;
    report "gs_tri_iip_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
