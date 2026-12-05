-------------------------------------------------------------------------------
-- Title      : Testbench of gs_tri_quad with vectors of the CPU GS (PLAN_PERFORMANCE)
-- File       : gs_tri_quad_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file of tri_iip_vectors.cpp or tri_iip_big_vectors.cpp (generic VECTORS).
-- For each triangle: reads the P lines of the CPU GS into a pixel map (colour and Z). Then
-- the testbench starts gs_tri_quad and collects the quads until o_done.
-- Checks of each quad: x and y are even, the mask is not 0, the quad key (y / 2, x / 2)
-- is larger than the key of the quad before. Checks of each pixel of the mask: it is in the
-- map, once, with the same colour and Z. After o_done: the number of pixels is the number
-- of P lines. o_valid must be 0 with o_done. o_done must come before a time limit.
-- Back pressure: i_ready = 1 for even triangles. For odd triangles, i_ready comes from a
-- pseudo-random sequence (75 percent 1).
-- Reports the triangles, pixels, quads and errors, and the clocks of the even triangles.
-- NEG = true changes the expected colour of one pixel (negative control, must fail).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_tri_quad_tb is
  generic (
    VECTORS : string := "tri_iip_vectors.txt";
    NEG     : boolean := false
  );
end entity gs_tri_quad_tb;

architecture sim of gs_tri_quad_tb is

  constant MAP_W : natural := 2048;

  signal clk        : std_logic := '0';
  signal rst        : std_logic := '1';
  signal i_start    : std_logic := '0';
  signal i_scissor, i_xyoffset, i_xyz0, i_xyz1, i_xyz2 : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq0, i_rgbaq1, i_rgbaq2 : std_logic_vector(63 downto 0) := (others => '0');
  signal i_scanmsk  : std_logic_vector(1 downto 0) := (others => '0');
  signal i_iip      : std_logic := '0';
  signal o_busy, o_done, o_valid : std_logic;
  signal i_ready    : std_logic := '1';
  signal o_x, o_y   : std_logic_vector(10 downto 0);
  signal o_mask     : std_logic_vector(3 downto 0);
  signal o_rgba, o_z : std_logic_vector(127 downto 0);

  type map_t is array (0 to MAP_W * MAP_W - 1) of integer;
  type map_ptr is access map_t;

begin

  dut : entity work.gs_tri_quad
    port map (
      clk => clk, rst => rst, i_start => i_start, i_scissor => i_scissor, i_xyoffset => i_xyoffset,
      i_scanmsk => i_scanmsk, i_iip => i_iip, i_xyz0 => i_xyz0, i_xyz1 => i_xyz1, i_xyz2 => i_xyz2,
      i_rgbaq0 => i_rgbaq0, i_rgbaq1 => i_rgbaq1, i_rgbaq2 => i_rgbaq2, o_busy => o_busy, o_done => o_done,
      o_valid => o_valid, i_ready => i_ready, o_x => o_x, o_y => o_y, o_mask => o_mask,
      o_rgba => o_rgba, o_z => o_z);

  stimulus : process
    file f              : text;
    variable status     : file_open_status;
    variable l          : line;
    variable tag        : character;
    variable xyoffset, scissor, xyz0, xyz1, xyz2, rgbaq0, rgbaq1, rgbaq2 : std_logic_vector(63 downto 0);
    variable scanmsk, iip, npix : integer;
    variable px, py, qx, qy, key, last_key : integer;
    variable rgba, zv   : std_logic_vector(31 downto 0);
    variable stamp      : map_ptr := new map_t'(others => 0);
    variable colour     : map_ptr := new map_t'(others => 0);
    variable alpha      : map_ptr := new map_t'(others => 0);
    variable zhi        : map_ptr := new map_t'(others => 0);
    variable zlo        : map_ptr := new map_t'(others => 0);
    variable tri, errors, pixels, quads, tri_px, clocks, fast_clk, fast_px : natural := 0;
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
      for k in 1 to npix loop
        readline(f, l);
        read(l, tag);
        assert tag = 'P' report "expected a P line, triangle " & integer'image(tri) severity failure;
        read(l, px); read(l, py); hread(l, rgba); hread(l, zv);
        idx := py * MAP_W + px;
        stamp(idx)  := tri;
        colour(idx) := to_integer(unsigned(rgba(23 downto 0)));
        if NEG and k = 1 then colour(idx) := (colour(idx) + 1) mod 2 ** 24; end if;
        alpha(idx)  := to_integer(unsigned(rgba(31 downto 24)));
        zhi(idx)    := to_integer(unsigned(zv(31 downto 16)));
        zlo(idx)    := to_integer(unsigned(zv(15 downto 0)));
      end loop;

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

      clocks := 1;
      tri_px := 0;
      last_key := -1;
      done   := false;
      while not done loop
        if tri mod 2 = 1 then
          lfsr    := lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
          i_ready <= '0' when lfsr(1 downto 0) = "00" else '1';
        end if;
        wait for 1 ns;
        if o_valid = '1' and i_ready = '1' then
          quads := quads + 1;
          qx := to_integer(unsigned(o_x));
          qy := to_integer(unsigned(o_y));
          key := (qy / 2) * 1024 + qx / 2;
          if qx mod 2 /= 0 or qy mod 2 /= 0 then error("quad position not even"); end if;
          if o_mask = "0000" then error("quad without pixels"); end if;
          if key <= last_key then error("quad order " & integer'image(qx) & "," & integer'image(qy)); end if;
          last_key := key;
          for p in 0 to 3 loop
            if o_mask(p) = '1' then
              tri_px := tri_px + 1;
              px := qx + p mod 2;
              py := qy + p / 2;
              idx := py * MAP_W + px;
              if stamp(idx) = -tri then
                error("pixel " & integer'image(px) & "," & integer'image(py) & " twice");
              elsif stamp(idx) /= tri then
                error("pixel " & integer'image(px) & "," & integer'image(py) & " not expected");
              else
                stamp(idx) := -tri;
                if to_integer(unsigned(o_rgba(32 * p + 23 downto 32 * p))) /= colour(idx) or
                   to_integer(unsigned(o_rgba(32 * p + 31 downto 32 * p + 24))) /= alpha(idx) then
                  error("pixel " & integer'image(px) & "," & integer'image(py) & " has the wrong colour");
                end if;
                if to_integer(unsigned(o_z(32 * p + 31 downto 32 * p + 16))) /= zhi(idx) or
                   to_integer(unsigned(o_z(32 * p + 15 downto 32 * p))) /= zlo(idx) then
                  error("pixel " & integer'image(px) & "," & integer'image(py) & " has the wrong Z");
                end if;
              end if;
            end if;
          end loop;
        end if;
        if o_done = '1' then
          done := true;
          if o_valid = '1' then error("o_valid with o_done"); end if;
        else
          wait for 4 ns;
          tick;
          clocks := clocks + 1;
          if clocks > 4 * 2100 * 2100 then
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
      if tri_px /= npix then
        error("unit gave " & integer'image(tri_px) & " pixels, CPU GS " & integer'image(npix));
      end if;
      pixels := pixels + tri_px;
    end loop;
    file_close(f);
    report "gs_tri_quad_tb: " & integer'image(tri) & " triangles, " & integer'image(pixels) & " pixels, "
      & integer'image(quads) & " quads, " & integer'image(errors) & " errors" severity note;
    report "gs_tri_quad_tb: i_ready always 1 (even triangles): " & integer'image(fast_px) & " pixels in "
      & integer'image(fast_clk) & " clocks (start to o_done)" severity note;
    assert tri > 0 report "no triangles in " & VECTORS severity failure;
    assert errors = 0 report "gs_tri_quad_tb FAIL" severity failure;
    report "gs_tri_quad_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
