-------------------------------------------------------------------------------
-- Title      : Testbench of gs_pixel with vectors of the CPU GS (PLAN M5)
-- File       : gs_pixel_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in pixel_vectors.cpp).
-- One X line gives one pixel to gs_pixel in a clock. After each line, the testbench
-- adds 0 to 3 idle clocks (i_valid = '0') with a pseudo-random pattern. The idle clocks
-- have other data on the inputs. The latency of the unit is 7 clocks.
-- Checks for each pixel:
--  1. The new frame word (the old word with o_fb_data and o_fb_be applied if o_fb_we = '1')
--     is equal to the frame word after the draw of the CPU GS.
--  2. The new Z word (the old word with o_z_data and o_z_be applied if o_z_we = '1')
--     is equal to the Z word after the draw of the CPU GS.
--  3. o_valid is '1' for a pixel and '0' for an idle clock. In an idle clock, o_fb_we
--     and o_z_we are '0'.
-- The CPU GS can not show a write with the same value. Because of this, a write that
-- does not change a word is correct.
-- The simulation stops with a failure if there is an error or no pixel.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_pixel_tb is
  generic (
    VECTORS : string := "pixel_vectors.txt"
  );
end entity gs_pixel_tb;

architecture sim of gs_pixel_tb is

  constant LAT : natural := 7;   -- latency in clocks

  signal clk        : std_logic := '0';
  signal i_valid    : std_logic := '0';
  signal i_rgba     : std_logic_vector(31 downto 0) := (others => '0');
  signal i_f        : std_logic_vector(7 downto 0) := (others => '0');
  signal i_z        : std_logic_vector(31 downto 0) := (others => '0');
  signal i_old_fb   : std_logic_vector(31 downto 0) := (others => '0');
  signal i_old_z    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_fb_addr1 : std_logic := '0';
  signal i_z_addr1  : std_logic := '0';
  signal i_fpsm     : std_logic_vector(5 downto 0) := (others => '0');
  signal i_fbmsk    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_zpsm     : std_logic_vector(3 downto 0) := (others => '0');
  signal i_zmsk     : std_logic := '0';
  signal i_ate      : std_logic := '0';
  signal i_atst     : std_logic_vector(2 downto 0) := (others => '0');
  signal i_aref     : std_logic_vector(7 downto 0) := (others => '0');
  signal i_afail    : std_logic_vector(1 downto 0) := (others => '0');
  signal i_date     : std_logic := '0';
  signal i_datm     : std_logic := '0';
  signal i_zte      : std_logic := '0';
  signal i_ztst     : std_logic_vector(1 downto 0) := (others => '0');
  signal i_abe      : std_logic := '0';
  signal i_a_sel    : std_logic_vector(1 downto 0) := (others => '0');
  signal i_b_sel    : std_logic_vector(1 downto 0) := (others => '0');
  signal i_c_sel    : std_logic_vector(1 downto 0) := (others => '0');
  signal i_d_sel    : std_logic_vector(1 downto 0) := (others => '0');
  signal i_fix      : std_logic_vector(7 downto 0) := (others => '0');
  signal i_pabe     : std_logic := '0';
  signal i_fba      : std_logic := '0';
  signal i_colclamp : std_logic := '0';
  signal i_fge      : std_logic := '0';
  signal i_fogcol   : std_logic_vector(23 downto 0) := (others => '0');
  signal o_valid    : std_logic;
  signal o_fb_we    : std_logic;
  signal o_fb_data  : std_logic_vector(31 downto 0);
  signal o_fb_be    : std_logic_vector(3 downto 0);
  signal o_z_we     : std_logic;
  signal o_z_data   : std_logic_vector(31 downto 0);
  signal o_z_be     : std_logic_vector(3 downto 0);

begin

  dut : entity work.gs_pixel
    port map (
      clk        => clk,
      i_valid    => i_valid,
      i_rgba     => i_rgba,
      i_f        => i_f,
      i_z        => i_z,
      i_old_fb   => i_old_fb,
      i_old_z    => i_old_z,
      i_fb_addr1 => i_fb_addr1,
      i_z_addr1  => i_z_addr1,
      i_fpsm     => i_fpsm,
      i_fbmsk    => i_fbmsk,
      i_zpsm     => i_zpsm,
      i_zmsk     => i_zmsk,
      i_ate      => i_ate,
      i_atst     => i_atst,
      i_aref     => i_aref,
      i_afail    => i_afail,
      i_date     => i_date,
      i_datm     => i_datm,
      i_zte      => i_zte,
      i_ztst     => i_ztst,
      i_abe      => i_abe,
      i_a_sel    => i_a_sel,
      i_b_sel    => i_b_sel,
      i_c_sel    => i_c_sel,
      i_d_sel    => i_d_sel,
      i_fix      => i_fix,
      i_pabe     => i_pabe,
      i_fba      => i_fba,
      i_colclamp => i_colclamp,
      i_fge      => i_fge,
      i_fogcol   => i_fogcol,
      o_valid    => o_valid,
      o_fb_we    => o_fb_we,
      o_fb_data  => o_fb_data,
      o_fb_be    => o_fb_be,
      o_z_we     => o_z_we,
      o_z_data   => o_z_data,
      o_z_be     => o_z_be
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable tag       : character;
    variable fpsm, aref, zpsm, fix, fval : std_logic_vector(7 downto 0);
    variable fbmsk, rgba, zval, fbb, fba_w, zb, za : std_logic_vector(31 downto 0);
    variable fogcol    : std_logic_vector(23 downto 0);
    variable ate, atst, afail, date, datm, zmsk, zte, ztst, abe, sa, sb, sc, sd : integer;
    variable pabe, fba, clamp, fge, fbadr1, zadr1 : integer;
    variable lines     : natural := 0;
    variable errors    : natural := 0;
    variable fbwrites  : natural := 0;
    variable zwrites   : natural := 0;
    variable fbchg     : natural := 0;
    variable zchg      : natural := 0;
    variable tickno    : natural := 0;
    variable seed      : natural := 12345;
    variable gap       : natural;
    variable word      : std_logic_vector(31 downto 0);

    -- history of the last 16 clocks: what the CPU GS gives for the pixel of each clock
    type hist_t is record
      busy  : boolean;
      n     : natural;
      fbb   : std_logic_vector(31 downto 0);
      fba   : std_logic_vector(31 downto 0);
      zb    : std_logic_vector(31 downto 0);
      za    : std_logic_vector(31 downto 0);
    end record;
    type hist_arr_t is array (0 to 15) of hist_t;
    variable hist      : hist_arr_t := (others => (false, 0, (others => '0'), (others => '0'), (others => '0'), (others => '0')));
    variable cur       : hist_t := (false, 0, (others => '0'), (others => '0'), (others => '0'), (others => '0'));

    procedure error(msg : string; n : natural) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL pixel " & integer'image(n) & ": " & msg severity error;
      end if;
    end procedure;

    -- check the output against the pixel of LAT - 1 clocks before
    procedure check is
      variable h : hist_t;
    begin
      h := hist((tickno + 16 - (LAT - 1)) mod 16);
      if tickno < 20 then
        return;
      end if;
      if not h.busy then
        if o_valid /= '0' then error("o_valid in an idle clock", h.n); end if;
        if o_fb_we /= '0' then error("o_fb_we in an idle clock", h.n); end if;
        if o_z_we /= '0' then error("o_z_we in an idle clock", h.n); end if;
      else
        if o_valid /= '1' then
          error("o_valid is not '1'", h.n);
        else
          word := h.fbb;
          if o_fb_we = '1' then
            fbwrites := fbwrites + 1;
            for i in 0 to 3 loop
              if o_fb_be(i) = '1' then word(i * 8 + 7 downto i * 8) := o_fb_data(i * 8 + 7 downto i * 8); end if;
            end loop;
          elsif o_fb_we /= '0' then
            error("o_fb_we is undefined", h.n);
          end if;
          if h.fbb /= h.fba then fbchg := fbchg + 1; end if;
          if word /= h.fba then
            error("frame word " & to_hstring(word) & ", CPU GS " & to_hstring(h.fba) & " (before " & to_hstring(h.fbb) & ")", h.n);
          end if;
          word := h.zb;
          if o_z_we = '1' then
            zwrites := zwrites + 1;
            for i in 0 to 3 loop
              if o_z_be(i) = '1' then word(i * 8 + 7 downto i * 8) := o_z_data(i * 8 + 7 downto i * 8); end if;
            end loop;
          elsif o_z_we /= '0' then
            error("o_z_we is undefined", h.n);
          end if;
          if h.zb /= h.za then zchg := zchg + 1; end if;
          if word /= h.za then
            error("Z word " & to_hstring(word) & ", CPU GS " & to_hstring(h.za) & " (before " & to_hstring(h.zb) & ")", h.n);
          end if;
        end if;
      end if;
    end procedure;

    -- one clock: the history entry of this clock is cur
    procedure tick is
    begin
      hist(tickno mod 16) := cur;
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      check;
      tickno := tickno + 1;
    end procedure;

    function rnd_next(s : natural) return natural is
    begin
      return (s * 75 + 74) mod 65537;
    end function;

  begin
    cur.busy := false;
    for i in 1 to 24 loop
      tick;
    end loop;
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      next when l(l'left) = '#';
      read(l, tag);
      assert tag = 'X' report "expected an X line, line " & integer'image(lines + 1) severity failure;
      lines := lines + 1;
      hread(l, fpsm); hread(l, fbmsk);
      read(l, ate); read(l, atst); hread(l, aref); read(l, afail); read(l, date); read(l, datm);
      hread(l, zpsm); read(l, zmsk); read(l, zte); read(l, ztst);
      read(l, abe); read(l, sa); read(l, sb); read(l, sc); read(l, sd); hread(l, fix);
      read(l, pabe); read(l, fba); read(l, clamp); read(l, fge); hread(l, fogcol);
      read(l, fbadr1); read(l, zadr1);
      hread(l, rgba); hread(l, fval); hread(l, zval);
      hread(l, fbb); hread(l, fba_w); hread(l, zb); hread(l, za);

      i_valid    <= '1';
      i_rgba     <= rgba;
      i_f        <= fval;
      i_z        <= zval;
      i_old_fb   <= fbb;
      i_old_z    <= zb;
      i_fb_addr1 <= '1' when fbadr1 = 1 else '0';
      i_z_addr1  <= '1' when zadr1 = 1 else '0';
      i_fpsm     <= fpsm(5 downto 0);
      i_fbmsk    <= fbmsk;
      i_zpsm     <= zpsm(3 downto 0);
      i_zmsk     <= '1' when zmsk = 1 else '0';
      i_ate      <= '1' when ate = 1 else '0';
      i_atst     <= std_logic_vector(to_unsigned(atst, 3));
      i_aref     <= aref;
      i_afail    <= std_logic_vector(to_unsigned(afail, 2));
      i_date     <= '1' when date = 1 else '0';
      i_datm     <= '1' when datm = 1 else '0';
      i_zte      <= '1' when zte = 1 else '0';
      i_ztst     <= std_logic_vector(to_unsigned(ztst, 2));
      i_abe      <= '1' when abe = 1 else '0';
      i_a_sel    <= std_logic_vector(to_unsigned(sa, 2));
      i_b_sel    <= std_logic_vector(to_unsigned(sb, 2));
      i_c_sel    <= std_logic_vector(to_unsigned(sc, 2));
      i_d_sel    <= std_logic_vector(to_unsigned(sd, 2));
      i_fix      <= fix;
      i_pabe     <= '1' when pabe = 1 else '0';
      i_fba      <= '1' when fba = 1 else '0';
      i_colclamp <= '1' when clamp = 1 else '0';
      i_fge      <= '1' when fge = 1 else '0';
      i_fogcol   <= fogcol;
      cur := (true, lines, fbb, fba_w, zb, za);
      tick;

      seed := rnd_next(seed);
      gap  := (seed / 7) mod 4;
      for g in 1 to gap loop
        i_valid <= '0';
        -- other data in the idle clock must not matter
        i_rgba   <= not rgba;
        i_z      <= not zval;
        i_old_fb <= not fbb;
        i_old_z  <= not zb;
        i_fbmsk  <= not fbmsk;
        i_ate    <= not i_ate;
        i_zte    <= not i_zte;
        i_abe    <= not i_abe;
        i_date   <= not i_date;
        cur.busy := false;
        cur.n    := lines;
        tick;
      end loop;
    end loop;
    file_close(f);
    i_valid  <= '0';
    cur.busy := false;
    for i in 1 to LAT + 2 loop
      tick;
    end loop;

    report integer'image(lines) & " pixels, " & integer'image(fbchg) & " frame changes, " & integer'image(zchg) & " Z changes, " &
           integer'image(fbwrites) & " frame writes, " & integer'image(zwrites) & " Z writes, " & integer'image(errors) & " errors";
    assert lines > 0 report "FAIL: no pixel in the vector file" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "gs_pixel_tb: PASS";
    wait;
  end process stimulus;

end architecture sim;
