-------------------------------------------------------------------------------
-- Title      : Testbench of gs_sprite_uv with vectors of the CPU GS (PLAN M5)
-- File       : gs_sprite_uv_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from sprite_uv_vectors.cpp). Each sprite is
-- one S line and then npix P lines. An optional last field of the S line is SCANMSK
-- (0 if not there). The testbench builds the registers (PRIM bit 8,
-- SCISSOR, XYOFFSET, XYZ2, UV, ST, RGBAQ) and sends one start pulse.
-- gs_sprite_uv gives the coordinate of each pixel. The testbench sends each accepted
-- pixel to gs_tex (nearest filter, TEX0 with TW and TH, CLAMP with WMS and WMT, PSMCT32)
-- and compares the texel coordinate at the output of gs_tex with the vector.
-- It compares the pixel position (x, y) of each accepted pixel too.
-- i_ready has random values (about 70 percent 1, with long runs of 0 and of 1).
-- Checks: the pixel order and count, the stable output during a stall, o_busy and
-- o_done, and no output after the last pixel. Unused outputs (o_u, o_v for STQ and o_s,
-- o_t for FST) must be 0. The floats o_sf and o_tf must be the float bits of the vector (FST) or 0 (STQ).
-- The simulation stops with a failure if one value is wrong or if the file has no
-- sprite. At the end the testbench reports "<n> sprites, <m> pixels, <e> errors".
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_sprite_uv_tb is
  generic (
    VECTORS : string := "sprite_uv_vectors.txt";
    FAST    : boolean := false     -- FAST fp32 units in the unit
  );
end entity gs_sprite_uv_tb;

architecture sim of gs_sprite_uv_tb is

  constant MAXP : natural := 32768;
  type int_arr_t is array (0 to MAXP - 1) of integer;

  signal clk       : std_logic := '0';
  signal rst       : std_logic := '1';
  signal i_start   : std_logic := '0';
  signal i_fst     : std_logic := '0';
  signal i_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyoff   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_scanmsk : std_logic_vector(1 downto 0) := (others => '0');
  signal i_xyz0    : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xyz1    : std_logic_vector(63 downto 0) := (others => '0');
  signal i_uv0     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_uv1     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_st0     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_st1     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_rgbaq   : std_logic_vector(63 downto 0) := (others => '0');
  signal o_busy    : std_logic;
  signal o_done    : std_logic;
  signal o_valid   : std_logic;
  signal i_ready   : std_logic := '0';
  signal o_sf, o_tf : std_logic_vector(31 downto 0);
  signal o_x       : std_logic_vector(10 downto 0);
  signal o_y       : std_logic_vector(10 downto 0);
  signal o_u       : std_logic_vector(15 downto 0);
  signal o_v       : std_logic_vector(15 downto 0);
  signal o_s       : std_logic_vector(31 downto 0);
  signal o_t       : std_logic_vector(31 downto 0);

  -- gs_tex
  signal t_valid   : std_logic;
  signal i_tex0    : std_logic_vector(63 downto 0) := (others => '0');
  signal i_clamp   : std_logic_vector(63 downto 0) := (others => '0');
  signal g_valid   : std_logic;
  signal g_x       : std_logic_vector(9 downto 0);
  signal g_y       : std_logic_vector(9 downto 0);
  signal g_addr    : std_logic_vector(21 downto 0);
  signal g_nibble  : std_logic;
  signal g_size    : std_logic_vector(1 downto 0);

begin

  clk <= not clk after 5 ns;

  dut : entity work.gs_sprite_uv
    generic map (FAST => FAST)
    port map (
      clk        => clk,
      rst        => rst,
      i_start    => i_start,
      i_fst      => i_fst,
      i_scissor  => i_scissor,
      i_xyoffset => i_xyoff,
      i_scanmsk  => i_scanmsk,
      i_xyz0     => i_xyz0,
      i_xyz1     => i_xyz1,
      i_uv0      => i_uv0,
      i_uv1      => i_uv1,
      i_st0      => i_st0,
      i_st1      => i_st1,
      i_rgbaq    => i_rgbaq,
      o_busy     => o_busy,
      o_done     => o_done,
      o_valid    => o_valid,
      i_ready    => i_ready,
      o_x        => o_x,
      o_y        => o_y,
      o_u        => o_u,
      o_v        => o_v,
      o_s        => o_s,
      o_t        => o_t,
      o_sf       => o_sf,
      o_tf       => o_tf
    );

  -- gs_tex takes each accepted pixel
  t_valid <= o_valid and i_ready;

  tex : entity work.gs_tex
    port map (
      clk      => clk,
      i_valid  => t_valid,
      i_fst    => i_fst,
      i_u      => o_u,
      i_v      => o_v,
      i_s      => o_s,
      i_t      => o_t,
      i_tex0   => i_tex0,
      i_clamp  => i_clamp,
      o_valid  => g_valid,
      o_x      => g_x,
      o_y      => g_y,
      o_addr   => g_addr,
      o_nibble => g_nibble,
      o_size   => g_size
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable ch        : character;
    variable fst, tw, th, wms, wmt, ofx, ofy, sx0, sx1, sy0, sy1, npix : integer;
    variable scanmsk : integer;
    variable xyz0, xyz1, a0, b0, a1, b1, q1 : std_logic_vector(31 downto 0);
    variable ex, ey, etx, ety : int_arr_t;
    variable x, y, tx, ty : integer;
    variable sprites   : natural := 0;
    variable pixels    : natural := 0;
    variable errors    : natural := 0;
    variable na, nb    : natural;
    variable done_seen : boolean;
    variable extra     : natural;
    variable clocks    : natural;
    variable limit     : natural;
    variable lfsr      : unsigned(31 downto 0) := x"C0FFEE11";
    variable run_len   : natural := 0;
    variable ready_v   : std_logic := '0';
    variable prev_valid, prev_ready : std_logic := '0';
    variable prev_x, prev_y : std_logic_vector(10 downto 0);
    variable prev_u, prev_v : std_logic_vector(15 downto 0);
    variable prev_s, prev_t : std_logic_vector(31 downto 0);
    variable prev_sf, prev_tf : std_logic_vector(31 downto 0);
    type slv32_arr_t is array (0 to MAXP - 1) of std_logic_vector(31 downto 0);
    variable esf, etf : slv32_arr_t;
    variable lineno    : natural := 0;
    variable sline     : natural := 0;

    procedure fail(what : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL sprite " & integer'image(sprites + 1) & " (line " & integer'image(sline) & "): " & what severity error;
      end if;
    end procedure;

    -- random back pressure: runs of equal values, about 70 percent ready
    procedure next_ready is
    begin
      lfsr := lfsr xor shift_left(lfsr, 13);
      lfsr := lfsr xor shift_right(lfsr, 17);
      lfsr := lfsr xor shift_left(lfsr, 5);
      if run_len = 0 then
        if lfsr(7 downto 0) < 180 then ready_v := '1'; else ready_v := '0'; end if;
        run_len := to_integer(lfsr(10 downto 8));
        if lfsr(31 downto 28) = "0000" then run_len := 8 + to_integer(lfsr(14 downto 11)); end if;
      else
        run_len := run_len - 1;
      end if;
    end procedure;

    -- one clock: drives i_ready, checks the outputs (values before this edge)
    procedure tick(sprite_active : boolean) is
    begin
      wait until rising_edge(clk);
      -- the checks use the values before the clock edge
      if sprite_active then
        if prev_valid = '1' and prev_ready = '0' then
          if o_valid /= '1' or o_x /= prev_x or o_y /= prev_y or o_u /= prev_u or o_v /= prev_v
             or o_s /= prev_s or o_t /= prev_t or o_sf /= prev_sf or o_tf /= prev_tf then
            fail("output changed during a stall");
          end if;
        end if;
        if o_valid = '1' then
          if is_x(o_x) or is_x(o_y) or is_x(o_u) or is_x(o_v) or is_x(o_s) or is_x(o_t) or is_x(o_sf) or is_x(o_tf) then
            fail("unknown output");
          end if;
          if i_ready = '1' then
            if na >= npix then
              fail("more pixels than the vector");
            else
              x := to_integer(unsigned(o_x));
              y := to_integer(unsigned(o_y));
              if x /= ex(na) or y /= ey(na) then
                fail("pixel " & integer'image(na) & " position " & integer'image(x) & "," & integer'image(y)
                     & ", expected " & integer'image(ex(na)) & "," & integer'image(ey(na)));
              end if;
              if o_sf /= esf(na) or o_tf /= etf(na) then
                fail("pixel " & integer'image(na) & " float s " & to_hstring(o_sf) & " t " & to_hstring(o_tf)
                     & ", expected " & to_hstring(esf(na)) & " " & to_hstring(etf(na)));
              end if;
            end if;
            na := na + 1;
          end if;
          if fst = 1 then
            if o_s /= x"00000000" or o_t /= x"00000000" then fail("o_s or o_t is not 0 in FST mode"); end if;
          else
            if o_u /= x"0000" or o_v /= x"0000" then fail("o_u or o_v is not 0 in STQ mode"); end if;
            if o_sf /= x"00000000" or o_tf /= x"00000000" then fail("o_sf or o_tf is not 0 in STQ mode"); end if;
          end if;
        end if;
        if g_valid = '1' then
          if is_x(g_x) or is_x(g_y) then
            fail("unknown texel coordinate");
          elsif nb >= npix then
            fail("more texel coordinates than the vector");
          else
            tx := to_integer(unsigned(g_x));
            ty := to_integer(unsigned(g_y));
            if tx /= etx(nb) or ty /= ety(nb) then
              fail("pixel " & integer'image(nb) & " texel " & integer'image(tx) & "," & integer'image(ty)
                   & ", expected " & integer'image(etx(nb)) & "," & integer'image(ety(nb))
                   & " at " & integer'image(ex(nb)) & "," & integer'image(ey(nb)));
            end if;
          end if;
          nb := nb + 1;
        end if;
        if o_done = '1' then
          if done_seen then fail("o_done twice"); end if;
          done_seen := true;
        end if;
      end if;
      prev_valid := o_valid;
      prev_ready := i_ready;
      prev_x := o_x; prev_y := o_y; prev_u := o_u; prev_v := o_v; prev_s := o_s; prev_t := o_t;
      prev_sf := o_sf; prev_tf := o_tf;
      next_ready;
      i_ready <= ready_v;
    end procedure;

    procedure skip_comments is
    begin
      loop
        exit when endfile(f);
        readline(f, l);
        lineno := lineno + 1;
        exit when l'length > 0 and l(l'left) /= '#';
      end loop;
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    for k in 0 to 4 loop
      wait until rising_edge(clk);
    end loop;
    rst <= '0';
    for k in 0 to 2 loop
      wait until rising_edge(clk);
    end loop;

    while not endfile(f) loop
      l := null;
      skip_comments;
      exit when l = null or l'length = 0;
      sline := lineno;
      read(l, ch);
      assert ch = 'S' report "line " & integer'image(lineno) & ": S expected" severity failure;
      read(l, fst); read(l, tw); read(l, th); read(l, wms); read(l, wmt);
      read(l, ofx); read(l, ofy); read(l, sx0); read(l, sx1); read(l, sy0); read(l, sy1);
      hread(l, xyz0); hread(l, xyz1); hread(l, a0); hread(l, b0); hread(l, a1); hread(l, b1); hread(l, q1);
      read(l, npix);
      scanmsk := 0;
      if l'length > 0 then read(l, scanmsk); end if;   -- optional last field of the S line
      assert npix <= MAXP report "sprite with too many pixels" severity failure;
      for k in 0 to npix - 1 loop
        readline(f, l);
        lineno := lineno + 1;
        read(l, ch);
        assert ch = 'P' report "line " & integer'image(lineno) & ": P expected" severity failure;
        read(l, x); read(l, y); read(l, tx); read(l, ty);
        hread(l, esf(k)); hread(l, etf(k));
        ex(k) := x; ey(k) := y; etx(k) := tx; ety(k) := ty;
      end loop;

      -- registers
      i_fst <= '1' when fst = 1 else '0';
      i_scissor <= (others => '0');
      i_scissor(10 downto 0)  <= std_logic_vector(to_unsigned(sx0, 11));
      i_scissor(26 downto 16) <= std_logic_vector(to_unsigned(sx1, 11));
      i_scissor(42 downto 32) <= std_logic_vector(to_unsigned(sy0, 11));
      i_scissor(58 downto 48) <= std_logic_vector(to_unsigned(sy1, 11));
      i_xyoff <= (others => '0');
      i_xyoff(15 downto 0)  <= std_logic_vector(to_unsigned(ofx, 16));
      i_xyoff(47 downto 32) <= std_logic_vector(to_unsigned(ofy, 16));
      i_scanmsk <= std_logic_vector(to_unsigned(scanmsk, 2));
      i_xyz0  <= x"00000000" & xyz0;
      i_xyz1  <= x"00000000" & xyz1;
      i_uv0 <= (others => '0');
      i_uv1 <= (others => '0');
      i_st0 <= (others => '0');
      i_st1 <= (others => '0');
      i_rgbaq <= x"A5A5A5A5" & x"80808080";
      if fst = 1 then
        i_uv0(13 downto 0)  <= a0(13 downto 0);
        i_uv0(29 downto 16) <= b0(13 downto 0);
        i_uv1(13 downto 0)  <= a1(13 downto 0);
        i_uv1(29 downto 16) <= b1(13 downto 0);
        i_st0 <= x"7F7FFFFF" & x"12345678";   -- values that the mode does not use
        i_st1 <= x"00C0FFEE" & x"FF800001";
      else
        i_st0 <= b0 & a0;
        i_st1 <= b1 & a1;
        i_uv0 <= x"00003FFF" & x"00003FFF";
        i_uv1 <= x"00001234" & x"00000321";
        i_rgbaq <= q1 & x"80808080";
      end if;
      i_tex0 <= (others => '0');
      i_tex0(19 downto 14) <= std_logic_vector(to_unsigned(8, 6));    -- TBW
      i_tex0(29 downto 26) <= std_logic_vector(to_unsigned(tw, 4));
      i_tex0(33 downto 30) <= std_logic_vector(to_unsigned(th, 4));
      i_clamp <= (others => '0');
      i_clamp(1 downto 0) <= std_logic_vector(to_unsigned(wms, 2));
      i_clamp(3 downto 2) <= std_logic_vector(to_unsigned(wmt, 2));

      na := 0; nb := 0; done_seen := false; extra := 0; clocks := 0;
      limit := npix * 12 + 200;
      -- wait for an idle unit, then the start pulse
      clocks := 0;
      while o_busy = '1' loop
        tick(false);
        clocks := clocks + 1;
        assert clocks < 20000 report "FAIL: o_busy stays 1 before the start of sprite " & integer'image(sprites + 1) severity failure;
      end loop;
      i_start <= '1';
      tick(false);
      i_start <= '0';
      loop
        tick(true);
        clocks := clocks + 1;
        if done_seen and na = npix and nb = npix then
          extra := extra + 1;
        end if;
        exit when extra >= 8;
        if clocks > limit then
          fail("timeout, " & integer'image(na) & " pixels accepted, " & integer'image(nb) & " texel coordinates, done " & boolean'image(done_seen));
          exit;
        end if;
      end loop;
      if na /= npix then fail("pixel count " & integer'image(na) & ", expected " & integer'image(npix)); end if;
      if nb /= npix then fail("texel count " & integer'image(nb) & ", expected " & integer'image(npix)); end if;
      if o_busy /= '0' then fail("o_busy is 1 after o_done"); end if;
      sprites := sprites + 1;
      pixels  := pixels + npix;
    end loop;

    assert sprites > 0 report "the vector file has no sprite" severity failure;
    report integer'image(sprites) & " sprites, " & integer'image(pixels) & " pixels, " & integer'image(errors) & " errors";
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "PASS gs_sprite_uv_tb";
    std.env.stop;
    wait;
  end process;

end architecture sim;
