-------------------------------------------------------------------------------
-- Title      : Testbench of gs_xfer with vectors of the CPU GS (PLAN M5)
-- File       : gs_xfer_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, format in xfer_vectors.cpp).
-- T lines: one clock with the TRXDIR write. Q and H lines: one data word with
-- valid/ready. GAP is the percentage of clocks without data (random).
-- The writes of the unit go into a memory model of 4 MiB with the pattern of
-- xfer_vectors.cpp. At each E line, the testbench waits until o_busy is '0'
-- (maximum 64 clocks). Then it compares:
--   1. o_busy with the busy value of the line,
--   2. the number of o_done pulses and of pixels in the group. A write is one pixel. With GROUP4, a write with
--      the nibble mask 0x55 or 0xAA is 4 pixels, 0x05, 0x0A, 0x50 or 0xA0 is 2 pixels (group mode, no other
--      format writes these masks),
--   3. each byte of the M lines with the memory model,
--   4. each other byte that the unit wrote: it must have the pattern value.
-- Then the testbench writes the pattern into all these bytes again.
-- It also reports the lowest number of pixels for each clock (from the first to
-- the last write of a group) in the groups with 1024 or more pixels.
-- The simulation stops with a failure if one compare is wrong or if the file
-- has no groups.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;

entity gs_xfer_tb is
  generic (
    VECTORS : string  := "xfer_vectors.txt";
    GAP     : natural := 20;  -- percent of the clocks without data
    GROUP4  : boolean := false    -- generic of gs_xfer: 4 pixels in each clock for aligned PSMT4 transfers
  );
end entity gs_xfer_tb;

architecture sim of gs_xfer_tb is

  signal clk         : std_logic := '0';
  signal rst         : std_logic := '1';
  signal bitbltbuf   : std_logic_vector(63 downto 0) := (others => '0');
  signal trxpos      : std_logic_vector(63 downto 0) := (others => '0');
  signal trxreg      : std_logic_vector(63 downto 0) := (others => '0');
  signal trxdir_we   : std_logic := '0';
  signal trxdir      : std_logic_vector(1 downto 0) := (others => '0');
  signal img_valid   : std_logic := '0';
  signal img_half    : std_logic := '0';
  signal img_data    : std_logic_vector(127 downto 0) := (others => '0');
  signal img_ready   : std_logic;
  signal wr_valid    : std_logic;
  signal wr_addr     : std_logic_vector(19 downto 0);
  signal wr_data     : std_logic_vector(31 downto 0);
  signal wr_mask     : std_logic_vector(7 downto 0);
  signal busy        : std_logic;
  signal done        : std_logic;

begin

  dut : entity work.gs_xfer
    generic map (GROUP4 => GROUP4)
    port map (
      clk         => clk,
      rst         => rst,
      i_bitbltbuf => bitbltbuf,
      i_trxpos    => trxpos,
      i_trxreg    => trxreg,
      i_trxdir_we => trxdir_we,
      i_trxdir    => trxdir,
      i_img_valid => img_valid,
      i_img_half  => img_half,
      i_img_data  => img_data,
      o_img_ready => img_ready,
      o_wr_valid  => wr_valid,
      o_wr_addr   => wr_addr,
      o_wr_data   => wr_data,
      o_wr_mask   => wr_mask,
      o_busy      => busy,
      o_done      => done
    );

  stimulus : process
    constant MEM_SIZE  : natural := 4194304;
    constant MAX_DIRTY : natural := 1048576;
    type mem_t is array (natural range <>) of natural range 0 to 255;
    type mem_ptr is access mem_t;
    type nat_arr is array (natural range <>) of natural;
    type nat_ptr is access nat_arr;

    variable mem       : mem_ptr;
    variable dirty     : nat_ptr;
    variable ndirty    : natural := 0;
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable cmd       : character;
    variable v64a, v64b, v64c : std_logic_vector(63 downto 0);
    variable v128      : std_logic_vector(127 downto 0);
    variable dir       : integer;
    variable e_busy, e_done, e_pix, e_count : integer;
    variable addr, value : integer;
    variable s1, s2    : positive := 42;
    variable rnd       : real;
    variable idle      : natural;
    variable lineno    : natural := 0;
    -- counters
    variable groups, transfers, words, errors : natural := 0;
    variable writes, gwrites, gdone, gfirst, glast : natural := 0;
    variable ticks     : natural := 0;
    variable min_rate  : real := 2.0;
    variable rate      : real;

    function pattern(a : natural) return natural is
    begin
      return ((a mod 256) * 37 + ((a / 256) mod 256) * 101 + (a / 65536) * 59 + 90) mod 256;
    end function;

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 20 then
        report "FAIL group " & integer'image(groups) & " (line " & integer'image(lineno) & "): " & msg severity error;
      end if;
    end procedure;

    -- One clock. The inputs are already set. Takes the write of the unit.
    procedure tick is
      variable a, nv, lo, hi : natural;
    begin
      clk <= '1';
      wait for 5 ns;
      ticks  := ticks + 1;
      if wr_valid = '1' then
        if gwrites = 0 then
          gfirst := ticks;
        end if;
        glast   := ticks;
        writes  := writes + 1;
        if GROUP4 and (wr_mask = x"55" or wr_mask = x"AA") then
          gwrites := gwrites + 4;
        elsif GROUP4 and (wr_mask = x"05" or wr_mask = x"0A" or wr_mask = x"50" or wr_mask = x"A0") then
          gwrites := gwrites + 2;
        else
          gwrites := gwrites + 1;
        end if;
        a := to_integer(unsigned(wr_addr)) * 4;
        for i in 0 to 3 loop
          if wr_mask(2 * i) = '1' or wr_mask(2 * i + 1) = '1' then
            nv := mem(a + i);
            lo := to_integer(unsigned(wr_data(8 * i + 3 downto 8 * i)));
            hi := to_integer(unsigned(wr_data(8 * i + 7 downto 8 * i + 4)));
            if wr_mask(2 * i) = '1' then
              nv := (nv / 16) * 16 + lo;
            end if;
            if wr_mask(2 * i + 1) = '1' then
              nv := hi * 16 + (nv mod 16);
            end if;
            mem(a + i) := nv;
            if ndirty < MAX_DIRTY then
              dirty(ndirty) := a + i;
              ndirty := ndirty + 1;
            else
              fail("too many writes for the list of written bytes");
            end if;
          end if;
        end loop;
      end if;
      if done = '1' then
        gdone := gdone + 1;
      end if;
      clk <= '0';
      wait for 5 ns;
    end procedure;

    -- One data word with valid/ready and random clocks without data
    procedure send(d : std_logic_vector(127 downto 0); half : std_logic) is
      variable taken : boolean := false;
    begin
      while not taken loop
        uniform(s1, s2, rnd);
        if rnd * 100.0 < real(GAP) then
          img_valid <= '0';
          tick;
        else
          img_valid <= '1';
          img_half  <= half;
          img_data  <= d;
          taken := img_ready = '1';   -- ready comes from registers of the unit
          tick;
        end if;
      end loop;
      img_valid <= '0';
      words := words + 1;
    end procedure;

  begin
    mem   := new mem_t(0 to MEM_SIZE - 1);
    dirty := new nat_arr(0 to MAX_DIRTY - 1);
    for a in 0 to MEM_SIZE - 1 loop
      mem(a) := pattern(a);
    end loop;
    rst <= '1';
    tick;
    tick;
    rst <= '0';
    tick;
    gwrites := 0;

    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    while not endfile(f) loop
      readline(f, l);
      lineno := lineno + 1;
      read(l, cmd);
      case cmd is
        when 'T' =>
          hread(l, v64a);
          hread(l, v64b);
          hread(l, v64c);
          read(l, dir);
          bitbltbuf <= v64a;
          trxpos    <= v64b;
          trxreg    <= v64c;
          trxdir    <= std_logic_vector(to_unsigned(dir, 2));
          trxdir_we <= '1';
          tick;
          trxdir_we <= '0';
          transfers := transfers + 1;
        when 'Q' =>
          hread(l, v128);
          send(v128, '0');
        when 'H' =>
          hread(l, v64a);
          send(x"0000000000000000" & v64a, '1');
        when 'E' =>
          read(l, e_busy);
          read(l, e_done);
          read(l, e_pix);
          read(l, e_count);
          idle := 0;
          while busy = '1' and idle < 64 loop
            tick;
            idle := idle + 1;
          end loop;
          if (busy = '1') /= (e_busy = 1) then
            fail("o_busy " & std_logic'image(busy) & ", expected " & integer'image(e_busy));
          end if;
          if gdone /= e_done then
            fail(integer'image(gdone) & " done pulses, expected " & integer'image(e_done));
          end if;
          if gwrites /= e_pix then
            fail(integer'image(gwrites) & " writes, expected " & integer'image(e_pix));
          end if;
          -- the expected bytes, then the pattern into these bytes
          for i in 1 to e_count loop
            readline(f, l);
            lineno := lineno + 1;
            read(l, cmd);
            read(l, addr);
            read(l, value);
            if mem(addr) /= value then
              fail("byte " & integer'image(addr) & " is " & integer'image(mem(addr))
                   & ", expected " & integer'image(value));
            end if;
            mem(addr) := pattern(addr);
          end loop;
          -- all other written bytes must have the pattern value
          for i in 0 to ndirty - 1 loop
            addr := dirty(i);
            if mem(addr) /= pattern(addr) then
              fail("byte " & integer'image(addr) & " is " & integer'image(mem(addr))
                   & ", expected no change (" & integer'image(pattern(addr)) & ")");
              mem(addr) := pattern(addr);
            end if;
          end loop;
          if gwrites >= 1024 then
            rate := real(gwrites) / real(glast - gfirst + 1);
            if rate < min_rate then
              min_rate := rate;
            end if;
          end if;
          ndirty  := 0;
          gdone   := 0;
          gwrites := 0;
          groups  := groups + 1;
        when others =>
          fail("unknown line");
      end case;
    end loop;
    file_close(f);
    report "gs_xfer_tb: " & integer'image(groups) & " groups, " & integer'image(transfers) & " transfers, "
      & integer'image(words) & " data words, " & integer'image(writes) & " writes, "
      & integer'image(ticks) & " clocks, " & integer'image(errors) & " errors" severity note;
    if min_rate <= 1.0 then
      report "gs_xfer_tb: GAP " & integer'image(GAP) & ", lowest pixels per clock from the first to the last write "
        & "(groups with 1024 pixels or more): "
        & real'image(min_rate) severity note;
    end if;
    assert groups > 0 report "no groups in " & VECTORS severity failure;
    assert errors = 0 report "gs_xfer_tb FAIL" severity failure;
    report "gs_xfer_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
