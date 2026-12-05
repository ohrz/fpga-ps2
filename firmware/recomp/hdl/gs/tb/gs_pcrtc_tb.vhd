-------------------------------------------------------------------------------
-- Title      : Testbench of gs_pcrtc with frames of the CPU GS (PLAN M5)
-- File       : gs_pcrtc_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in pcrtc_vectors.cpp). For each
-- frame, the testbench loads the memory words into a memory model with a read
-- latency of 1 clock. It sends the display registers and a start pulse to
-- gs_pcrtc. It compares the status (picture yes or no, width, height), each
-- pixel, the marker of the first pixel (o_sof), the marker of the end of each line
-- (o_eol) and the marker of the last pixel (o_eof) with the values of the CPU GS.
-- The unit must not output other pixels. The testbench reports
-- "<n> frames, <m> pixels, <e> errors". The simulation stops with a failure if
-- there is an error or if the file has no frame.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.finish;

entity gs_pcrtc_tb is
  generic (
    VECTORS : string := "pcrtc_vectors.txt"
  );
end entity gs_pcrtc_tb;

architecture sim of gs_pcrtc_tb is

  signal clk          : std_logic := '0';
  signal rst          : std_logic := '1';
  signal i_start      : std_logic := '0';
  signal i_pmode      : std_logic_vector(63 downto 0) := (others => '0');
  signal i_smode2     : std_logic_vector(63 downto 0) := (others => '0');
  signal i_dispfb1    : std_logic_vector(63 downto 0) := (others => '0');
  signal i_dispfb2    : std_logic_vector(63 downto 0) := (others => '0');
  signal i_display1   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_display2   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_tv         : std_logic := '0';
  signal i_pal        : std_logic := '0';
  signal o_busy       : std_logic;
  signal o_info_valid : std_logic;
  signal o_active     : std_logic;
  signal o_width      : std_logic_vector(11 downto 0);
  signal o_height     : std_logic_vector(11 downto 0);
  signal o_rd_en      : std_logic;
  signal o_rd_addr    : std_logic_vector(19 downto 0);
  signal i_rd_data    : std_logic_vector(31 downto 0) := (others => '0');
  signal o_valid      : std_logic;
  signal o_sof        : std_logic;
  signal o_eol        : std_logic;
  signal o_eof        : std_logic;
  signal o_r, o_g, o_b : std_logic_vector(7 downto 0);

  type mem_t is array (0 to 1048575) of std_logic_vector(31 downto 0);

  -- Parse a hex number of a text line, starting at position pos (skips blanks)
  procedure next_hex(s : in string; pos : inout integer; v : out unsigned(63 downto 0)) is
    variable acc : unsigned(63 downto 0) := (others => '0');
    variable c   : character;
    variable d   : integer;
  begin
    while pos <= s'high and s(pos) = ' ' loop pos := pos + 1; end loop;
    while pos <= s'high and s(pos) /= ' ' loop
      c := s(pos);
      if c >= '0' and c <= '9' then d := character'pos(c) - character'pos('0');
      elsif c >= 'a' and c <= 'f' then d := character'pos(c) - character'pos('a') + 10;
      elsif c >= 'A' and c <= 'F' then d := character'pos(c) - character'pos('A') + 10;
      else d := 0;
      end if;
      acc := acc(59 downto 0) & to_unsigned(d, 4);
      pos := pos + 1;
    end loop;
    v := acc;
  end procedure;

begin

  clk <= not clk after 5 ns;

  dut : entity work.gs_pcrtc
    port map (
      clk => clk, rst => rst, i_start => i_start,
      i_pmode => i_pmode, i_smode2 => i_smode2, i_dispfb1 => i_dispfb1, i_dispfb2 => i_dispfb2,
      i_display1 => i_display1, i_display2 => i_display2, i_tv => i_tv, i_pal => i_pal,
      o_busy => o_busy, o_info_valid => o_info_valid, o_active => o_active,
      o_width => o_width, o_height => o_height,
      o_rd_en => o_rd_en, o_rd_addr => o_rd_addr, i_rd_data => i_rd_data,
      o_valid => o_valid, o_sof => o_sof, o_eol => o_eol, o_eof => o_eof,
      o_r => o_r, o_g => o_g, o_b => o_b
    );

  main : process
    file f : text open read_mode is VECTORS;
    variable mem     : mem_t := (others => (others => '0'));
    type addr_list_t is array (natural range <>) of natural;
    variable touched : addr_list_t(0 to 1048575);
    variable ntouch  : natural := 0;
    variable l       : line;
    variable pos     : integer;
    variable v       : unsigned(63 downto 0);
    variable pmode, smode2, fb1, fb2, d1, d2 : std_logic_vector(63 downto 0);
    variable e_tv, e_pal, e_active : std_logic;
    variable e_w, e_h, nwords : natural;
    variable a, d    : unsigned(63 downto 0);
    variable frames, pixels, errors : natural := 0;
    variable npix, idx, x, y, waited : natural;
    variable e_rgb   : unsigned(63 downto 0);
    variable fe      : natural;
    variable done    : boolean;
    variable last_en : std_logic := '0';

    procedure err(msg : string) is
      variable m : line;
    begin
      errors := errors + 1;
      fe := fe + 1;
      if errors <= 20 then
        write(m, string'("ERROR frame ") & integer'image(frames) & string'(": ") & msg);
        writeline(output, m);
      end if;
    end procedure;

    -- one clock: memory model with latency 1, then the next time step
    procedure tick is
    begin
      wait until rising_edge(clk);
    end procedure;
  begin
    -- reset
    for i in 1 to 4 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    wait until rising_edge(clk);

    while not endfile(f) loop
      readline(f, l);
      if l'length = 0 then next; end if;
      assert l.all(1) = 'F' report "bad line: " & l.all severity failure;
      pos := 2;
      next_hex(l.all, pos, v); pmode  := std_logic_vector(v);
      next_hex(l.all, pos, v); smode2 := std_logic_vector(v);
      next_hex(l.all, pos, v); fb1    := std_logic_vector(v);
      next_hex(l.all, pos, v); fb2    := std_logic_vector(v);
      next_hex(l.all, pos, v); d1     := std_logic_vector(v);
      next_hex(l.all, pos, v); d2     := std_logic_vector(v);
      next_hex(l.all, pos, v); e_tv     := v(0);
      next_hex(l.all, pos, v); e_pal    := v(0);
      next_hex(l.all, pos, v); e_active := v(0);
      next_hex(l.all, pos, v); e_w := to_integer(v(31 downto 0));
      next_hex(l.all, pos, v); e_h := to_integer(v(31 downto 0));
      next_hex(l.all, pos, v); nwords := to_integer(v(31 downto 0));
      frames := frames + 1;
      fe := 0;

      -- load the memory
      for i in 1 to nwords loop
        readline(f, l);
        pos := 2;
        next_hex(l.all, pos, a);
        next_hex(l.all, pos, d);
        mem(to_integer(a(19 downto 0))) := std_logic_vector(d(31 downto 0));
        touched(ntouch) := to_integer(a(19 downto 0));
        ntouch := ntouch + 1;
      end loop;

      -- start
      i_pmode <= pmode; i_smode2 <= smode2; i_dispfb1 <= fb1; i_dispfb2 <= fb2;
      i_display1 <= d1; i_display2 <= d2; i_tv <= e_tv; i_pal <= e_pal;
      i_start <= '1';
      tick;
      i_start <= '0';
      -- the registers can change now: the unit has latched them
      i_pmode <= (others => 'X'); i_smode2 <= (others => 'X'); i_dispfb1 <= (others => 'X'); i_dispfb2 <= (others => 'X');
      i_display1 <= (others => 'X'); i_display2 <= (others => 'X'); i_tv <= 'X'; i_pal <= 'X';

      tick;  -- o_info_valid of the last frame goes low one clock after i_start
      -- run until the unit is idle again. The memory model has a latency of 1.
      npix := 0; idx := 0; x := 0; y := 0; waited := 0; done := false;
      loop
        -- values before the edge are the outputs of the last clock
        if o_rd_en = '1' then
          i_rd_data <= mem(to_integer(unsigned(o_rd_addr)));
        end if;
        if o_valid = '1' then
          if e_active = '0' then
            err("pixel without a picture");
          elsif npix >= e_w * e_h then
            err("too many pixels");
          else
            readline(f, l);
            pos := 2;
            next_hex(l.all, pos, e_rgb);
            if unsigned(std_logic_vector'(o_r & o_g & o_b)) /= e_rgb(23 downto 0) then
              if fe < 5 then
                err("pixel " & integer'image(x) & "," & integer'image(y) & " is " & to_hstring(std_logic_vector'(o_r & o_g & o_b)) & " expected " & to_hstring(std_logic_vector(e_rgb(23 downto 0))));
              else
                errors := errors + 1; fe := fe + 1;
              end if;
            end if;
            if (o_sof = '1') /= (npix = 0) then err("o_sof wrong at pixel " & integer'image(npix)); end if;
            if (o_eol = '1') /= (x = e_w - 1) then err("o_eol wrong at pixel " & integer'image(npix)); end if;
            if (o_eof = '1') /= (npix = e_w * e_h - 1) then err("o_eof wrong at pixel " & integer'image(npix)); end if;
            npix := npix + 1;
            pixels := pixels + 1;
            if x = e_w - 1 then x := 0; y := y + 1; else x := x + 1; end if;
          end if;
        end if;
        if o_info_valid = '1' and idx = 0 then
          idx := 1;
          if o_active /= e_active then err("active is " & std_logic'image(o_active)); end if;
          if e_active = '1' and (to_integer(unsigned(o_width)) /= e_w or to_integer(unsigned(o_height)) /= e_h) then
            err("size is " & integer'image(to_integer(unsigned(o_width))) & "x" & integer'image(to_integer(unsigned(o_height))) &
                " expected " & integer'image(e_w) & "x" & integer'image(e_h));
          end if;
        end if;
        exit when o_busy = '0' and o_info_valid = '1' and o_valid = '0';
        waited := waited + 1;
        if waited > 20000000 then
          err("timeout");
          exit;
        end if;
        tick;
      end loop;
      if e_active = '1' and npix /= e_w * e_h then
        err("pixel count " & integer'image(npix) & " expected " & integer'image(e_w * e_h));
        while npix < e_w * e_h loop  -- skip the lines that the unit did not output
          readline(f, l);
          npix := npix + 1;
        end loop;
      end if;
      -- idle clocks: no pixel is allowed
      for i in 1 to 8 loop
        tick;
        if o_valid = '1' then err("pixel after the frame"); end if;
      end loop;

      -- clear the memory
      for i in 0 to ntouch - 1 loop
        mem(touched(i)) := (others => '0');
      end loop;
      ntouch := 0;
      i_rd_data <= (others => '0');
    end loop;

    report integer'image(frames) & " frames, " & integer'image(pixels) & " pixels, " & integer'image(errors) & " errors";
    assert errors = 0 and frames > 0 report "FAIL" severity failure;
    report "PASS gs_pcrtc";
    finish;
  end process main;

end architecture sim;
