-------------------------------------------------------------------------------
-- Title      : Testbench of gs_tri_stq with the float model of the CPU GS (PLAN M5f)
-- File       : gs_tri_stq_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from tri_stq_vectors.cpp). Each triangle is one
-- T line and then npix P lines. The testbench sends one start pulse with the vertices,
-- waits for o_ready and sends the pixels. The pixels have gaps. The gap pattern changes
-- for each triangle (no gap, or about 30 percent of the clocks without a pixel).
-- About one triangle in four gets an extra start pulse first (the inputs of the last triangle,
-- 1, 2, 25 or 46 clocks before the real start, no pixel). Thus a start comes during the setup of the
-- last start (gs_core can do this, see KNOWLEDGE.md).
-- Checks: o_ready is '0' in the clock after the start and '1' after the setup, each result
-- comes in the order of the pixels and exactly LAT clocks after the pixel, the values are
-- the values of the vector file (also the floats o_sf and o_tf for FST = 1, they are 0 for
-- FST = 0), the unused pair of outputs is 0, and no result comes without a pixel.
-- The simulation stops with a failure if one value is wrong. At the end the testbench
-- reports "<n> triangles, <m> pixels, <e> errors".
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_tri_stq_tb is
  generic (
    VECTORS : string  := "tri_stq_vectors.txt";
    LAT     : natural := 106;    -- clocks from the drive edge of a pixel to the edge that sees o_valid (FAST: 79)
    FAST    : boolean := false   -- FAST fp32 units in the unit
  );
end entity gs_tri_stq_tb;

architecture sim of gs_tri_stq_tb is

  constant MAXP : natural := 256;
  type int_arr_t is array (0 to MAXP - 1) of integer;
  type slv_arr_t is array (0 to MAXP - 1) of std_logic_vector(31 downto 0);

  signal clk      : std_logic := '0';
  signal rst      : std_logic := '1';
  signal i_start  : std_logic := '0';
  signal i_fst    : std_logic := '0';
  signal i_xyoff  : std_logic_vector(63 downto 0) := (others => '0');
  signal i_xy0, i_xy1, i_xy2 : std_logic_vector(31 downto 0) := (others => '0');
  signal i_st0, i_st1, i_st2 : std_logic_vector(63 downto 0) := (others => '0');
  signal i_q0, i_q1, i_q2    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_uv0, i_uv1, i_uv2 : std_logic_vector(31 downto 0) := (others => '0');
  signal o_ready  : std_logic;
  signal i_valid  : std_logic := '0';
  signal i_x, i_y : std_logic_vector(10 downto 0) := (others => '0');
  signal o_valid  : std_logic;
  signal o_u, o_v : std_logic_vector(15 downto 0);
  signal o_s, o_t : std_logic_vector(31 downto 0);
  signal o_sf, o_tf : std_logic_vector(31 downto 0);
  signal finished : boolean := false;

begin

  clk <= not clk after 5 ns when not finished else clk;

  dut : entity work.gs_tri_stq
    generic map (FAST => FAST)
    port map (
      clk => clk, rst => rst, i_start => i_start, i_fst => i_fst, i_xyoffset => i_xyoff,
      i_xy0 => i_xy0, i_xy1 => i_xy1, i_xy2 => i_xy2,
      i_st0 => i_st0, i_st1 => i_st1, i_st2 => i_st2,
      i_q0 => i_q0, i_q1 => i_q1, i_q2 => i_q2,
      i_uv0 => i_uv0, i_uv1 => i_uv1, i_uv2 => i_uv2,
      o_ready => o_ready, i_valid => i_valid, i_x => i_x, i_y => i_y,
      o_valid => o_valid, o_u => o_u, o_v => o_v, o_s => o_s, o_t => o_t,
      o_sf => o_sf, o_tf => o_tf);

  stimulus : process
    file f              : text;
    variable status     : file_open_status;
    variable l          : line;
    variable tag        : character;
    variable fst, npix  : integer;
    variable h          : std_logic_vector(31 downto 0);
    variable ofx, ofy   : std_logic_vector(31 downto 0);
    variable xy0, xy1, xy2 : std_logic_vector(31 downto 0);
    variable s0, t0, s1, t1, s2, t2 : std_logic_vector(31 downto 0);
    variable q0, q1, q2, uv0, uv1, uv2 : std_logic_vector(31 downto 0);
    variable xs, ys     : int_arr_t;
    variable ea, eb, ec, ed : slv_arr_t;
    variable ts         : int_arr_t;
    variable ntri       : natural := 0;
    variable npixels    : natural := 0;
    variable errors     : natural := 0;
    variable sent, recv : natural;
    variable now        : integer := 0;
    variable lfsr       : unsigned(15 downto 0) := x"BEEF";
    variable gapmode    : natural := 0;
    variable go         : boolean;
    variable ok         : boolean;
    variable want_u, want_v : std_logic_vector(15 downto 0);

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      report "FAIL: " & msg & " (triangle " & integer'image(ntri) & ")" severity error;
    end procedure;

    procedure tick is
    begin
      wait until rising_edge(clk);
      now := now + 1;
      lfsr := lfsr(14 downto 0) & (lfsr(15) xor lfsr(13) xor lfsr(12) xor lfsr(10));
    end procedure;
  begin
    rst <= '1';
    tick; tick; tick;
    rst <= '0';
    tick;
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag);
      if tag = 'T' then
        read(l, fst);
        hread(l, ofx); hread(l, ofy);
        hread(l, xy0); hread(l, xy1); hread(l, xy2);
        hread(l, s0); hread(l, t0); hread(l, s1); hread(l, t1); hread(l, s2); hread(l, t2);
        hread(l, q0); hread(l, q1); hread(l, q2);
        hread(l, uv0); hread(l, uv1); hread(l, uv2);
        read(l, npix);
        assert npix <= MAXP report "too many pixels" severity failure;
        for k in 0 to npix - 1 loop
          readline(f, l);
          read(l, tag);
          assert tag = 'P' report "P line expected" severity failure;
          read(l, xs(k)); read(l, ys(k));
          hread(l, ea(k)); hread(l, eb(k)); hread(l, ec(k)); hread(l, ed(k));
        end loop;
        ntri := ntri + 1;
        -- start, sometimes after an extra start without pixels
        if (lfsr(1 downto 0)) = "00" then tick; end if;
        if lfsr(9 downto 8) = "11" then
          i_start <= '1';
          tick;
          i_start <= '0';
          case to_integer(lfsr(11 downto 10)) is
            when 0      => null;
            when 1      => tick;
            when 2      => for k in 1 to 24 loop tick; end loop;
            when others => for k in 1 to 45 loop tick; end loop;
          end case;
        end if;
        if fst = 1 then i_fst <= '1'; else i_fst <= '0'; end if;
        i_xyoff <= x"0000" & ofy(15 downto 0) & x"0000" & ofx(15 downto 0);
        i_xy0 <= xy0; i_xy1 <= xy1; i_xy2 <= xy2;
        i_st0 <= t0 & s0; i_st1 <= t1 & s1; i_st2 <= t2 & s2;
        i_q0 <= q0; i_q1 <= q1; i_q2 <= q2;
        i_uv0 <= uv0; i_uv1 <= uv1; i_uv2 <= uv2;
        i_start <= '1';
        tick;
        i_start <= '0';
        tick;
        if o_ready /= '0' then fail("o_ready is not 0 after the start"); end if;
        tick;
        -- wait for the setup
        go := false;
        for k in 0 to 80 loop
          if o_ready = '1' then go := true; exit; end if;
          tick;
        end loop;
        if not go then fail("o_ready stays 0"); end if;
        -- pixels
        gapmode := to_integer(lfsr(3 downto 2));
        sent := 0; recv := 0;
        while recv < npix loop
          -- check the output of this edge
          if o_valid = '1' then
            if recv >= sent then
              fail("result without a pixel");
            else
              if now - ts(recv) /= LAT then
                fail("latency " & integer'image(now - ts(recv)) & " clocks, expected " & integer'image(LAT));
              end if;
              ok := true;
              if fst = 1 then
                want_u := ea(recv)(15 downto 0);
                want_v := eb(recv)(15 downto 0);
                if o_u /= want_u or o_v /= want_v then ok := false; end if;
                if o_s /= x"00000000" or o_t /= x"00000000" then ok := false; end if;
                if o_sf /= ec(recv) or o_tf /= ed(recv) then ok := false; end if;
              else
                if o_s /= ea(recv) or o_t /= eb(recv) then ok := false; end if;
                if o_u /= x"0000" or o_v /= x"0000" then ok := false; end if;
                if o_sf /= x"00000000" or o_tf /= x"00000000" then ok := false; end if;
              end if;
              if not ok then
                fail("pixel " & integer'image(xs(recv)) & "," & integer'image(ys(recv)) & " fst " & integer'image(fst)
                     & ": " & to_hstring(o_u) & " " & to_hstring(o_v) & " " & to_hstring(o_s) & " " & to_hstring(o_t)
                     & " " & to_hstring(o_sf) & " " & to_hstring(o_tf)
                     & ", expected " & to_hstring(ea(recv)) & " " & to_hstring(eb(recv)) & " " & to_hstring(ec(recv))
                     & " " & to_hstring(ed(recv)));
              end if;
              npixels := npixels + 1;
              recv := recv + 1;
            end if;
          end if;
          -- drive the next pixel
          i_valid <= '0';
          if sent < npix then
            if gapmode = 0 or lfsr(7 downto 5) > 1 then
              i_valid <= '1';
              i_x <= std_logic_vector(to_unsigned(xs(sent), 11));
              i_y <= std_logic_vector(to_unsigned(ys(sent), 11));
              ts(sent) := now;
              sent := sent + 1;
            end if;
          end if;
          tick;
        end loop;
        i_valid <= '0';
        -- drain: no further result
        for k in 0 to 20 loop
          if o_valid = '1' then fail("extra result"); end if;
          tick;
        end loop;
      end if;
    end loop;
    report "gs_tri_stq_tb: " & integer'image(ntri) & " triangles, " & integer'image(npixels) & " pixels, "
      & integer'image(errors) & " errors";
    if errors = 0 and ntri > 0 then
      report "gs_tri_stq_tb: PASS";
    else
      report "gs_tri_stq_tb: FAIL" severity failure;
    end if;
    finished <= true;
    stop;
  end process;

end architecture sim;
