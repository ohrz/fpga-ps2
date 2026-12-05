-------------------------------------------------------------------------------
-- Title      : Testbench of gs_xcopy with vectors of the CPU GS (PLAN M5)
-- File       : gs_xcopy_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- The pattern is a quadratic function of the address (same function in xcopy_vectors.cpp).
-- Reads the vector file (generic VECTORS, format in xcopy_vectors.cpp).
-- Each T line is one clock with the TRXDIR write. The testbench then waits until
-- o_busy is '0' (maximum 4 million clocks). The memory model has 4 MiB with the
-- pattern of xcopy_vectors.cpp. It answers each read request after a delay.
-- GAP is the percentage of clocks in which a port is not ready (the read port,
-- the write port and the readback stream, each with its own random value). With GAP
-- greater than 0, the delay of the read response is random (1 to 4 clocks).
-- At the end of each group, the testbench compares:
--   1. o_busy is '0' and the number of o_done pulses (1 for TRXDIR 1 and 2),
--   2. the number and the data of the readback quadwords and o_q_last,
--   3. each byte of the M lines with the memory model,
--   4. each other byte that the unit wrote: it must have the pattern value,
--   5. that a readback does not write and a copy sends no quadword.
-- Then the testbench writes the pattern into all changed bytes again.
-- It reports the lowest number of writes for each clock in copies with 1024 or
-- more writes (from the first to the last write of the group).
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

entity gs_xcopy_tb is
  generic (
    VECTORS : string  := "xcopy_vectors.txt";
    GAP     : natural := 20    -- percent of the clocks in which a port is not ready
  );
end entity gs_xcopy_tb;

architecture sim of gs_xcopy_tb is

  signal clk         : std_logic := '0';
  signal rst         : std_logic := '1';
  signal bitbltbuf   : std_logic_vector(63 downto 0) := (others => '0');
  signal trxpos      : std_logic_vector(63 downto 0) := (others => '0');
  signal trxreg      : std_logic_vector(63 downto 0) := (others => '0');
  signal trxdir_we   : std_logic := '0';
  signal trxdir      : std_logic_vector(1 downto 0) := (others => '0');
  signal rd_valid    : std_logic;
  signal rd_addr     : std_logic_vector(19 downto 0);
  signal rd_ready    : std_logic := '0';
  signal rsp_valid   : std_logic := '0';
  signal rsp_data    : std_logic_vector(31 downto 0) := (others => '0');
  signal wr_valid    : std_logic;
  signal wr_addr     : std_logic_vector(19 downto 0);
  signal wr_data     : std_logic_vector(31 downto 0);
  signal wr_mask     : std_logic_vector(7 downto 0);
  signal wr_ready    : std_logic := '0';
  signal q_valid     : std_logic;
  signal q_data      : std_logic_vector(127 downto 0);
  signal q_last      : std_logic;
  signal q_ready     : std_logic := '0';
  signal busy        : std_logic;
  signal done        : std_logic;

begin

  dut : entity work.gs_xcopy
    port map (
      clk         => clk,
      rst         => rst,
      i_bitbltbuf => bitbltbuf,
      i_trxpos    => trxpos,
      i_trxreg    => trxreg,
      i_trxdir_we => trxdir_we,
      i_trxdir    => trxdir,
      o_rd_valid  => rd_valid,
      o_rd_addr   => rd_addr,
      i_rd_ready  => rd_ready,
      i_rd_valid  => rsp_valid,
      i_rd_data   => rsp_data,
      o_wr_valid  => wr_valid,
      o_wr_addr   => wr_addr,
      o_wr_data   => wr_data,
      o_wr_mask   => wr_mask,
      i_wr_ready  => wr_ready,
      o_q_valid   => q_valid,
      o_q_data    => q_data,
      o_q_last    => q_last,
      i_q_ready   => q_ready,
      o_busy      => busy,
      o_done      => done
    );

  stimulus : process
    constant MEM_SIZE  : natural := 4194304;
    constant MAX_DIRTY : natural := 1048576;
    constant MAX_Q     : natural := 8192;
    constant QDEPTH    : natural := 64;
    type mem_t is array (natural range <>) of natural range 0 to 255;
    type mem_ptr is access mem_t;
    type nat_arr is array (natural range <>) of natural;
    type nat_ptr is access nat_arr;
    type q_arr is array (natural range <>) of std_logic_vector(127 downto 0);
    type q_ptr is access q_arr;
    type w_arr is array (natural range <>) of std_logic_vector(31 downto 0);

    variable mem       : mem_ptr;
    variable dirty     : nat_ptr;
    variable ndirty    : natural := 0;
    variable expq      : q_ptr;
    variable rq_data   : w_arr(0 to QDEPTH - 1);          -- open read responses
    variable rq_due    : nat_arr(0 to QDEPTH - 1);
    variable rq_head, rq_count : natural := 0;
    variable last_due  : natural := 0;
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable cmd       : character;
    variable v64a, v64b, v64c : std_logic_vector(63 downto 0);
    variable v128      : std_logic_vector(127 downto 0);
    variable dir       : integer;
    variable e_nq, e_count : integer;
    variable addr, value : integer;
    variable s1, s2    : positive := 42;
    variable rnd       : real;
    variable idle      : natural;
    variable lineno    : natural := 0;
    variable cyc       : natural := 0;
    variable stuck     : boolean;
    -- counters
    variable groups, copies, reads, quads, errors : natural := 0;
    variable writes, rdreqs, gwrites, gdone, gq, gfirst, glast : natural := 0;
    variable min_rate  : real := 2.0;
    variable rate      : real;

    function pattern(a : natural) return natural is
      variable u, v, t : natural;
    begin
      u := a mod 32749;
      v := a / 32749;
      t := (u * u + v * 977 + 12345) mod 32749;
      return (t + (t / 256) * 31 + v) mod 256;
    end function;

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 20 then
        report "FAIL group " & integer'image(groups) & " (line " & integer'image(lineno) & "): " & msg severity error;
      end if;
    end procedure;

    impure function gap_now return boolean is
      variable r : real;
    begin
      uniform(s1, s2, r);
      return r * 100.0 < real(GAP);
    end function;

    -- One clock. Sets the readies and the response, takes the handshakes before the clock edge.
    procedure tick is
      variable a, nv, lo, hi, extra : natural;
      variable r : real;
    begin
      if gap_now then rd_ready <= '0'; else rd_ready <= '1'; end if;
      if gap_now then wr_ready <= '0'; else wr_ready <= '1'; end if;
      if gap_now then q_ready  <= '0'; else q_ready  <= '1'; end if;
      if rq_count > 0 and rq_due(rq_head) <= cyc then
        rsp_valid <= '1';
        rsp_data  <= rq_data(rq_head);
        rq_head   := (rq_head + 1) mod QDEPTH;
        rq_count  := rq_count - 1;
      else
        rsp_valid <= '0';
      end if;
      wait for 1 ns;
      -- read request
      if rd_valid = '1' and rd_ready = '1' then
        a := to_integer(unsigned(rd_addr)) * 4;
        rdreqs := rdreqs + 1;
        if rq_count >= QDEPTH then
          fail("more than " & integer'image(QDEPTH) & " open read requests");
        else
          extra := 0;
          if GAP > 0 then
            uniform(s1, s2, r);
            extra := natural(floor(r * 4.0));
          end if;
          if cyc + 1 + extra > last_due then
            last_due := cyc + 1 + extra;
          end if;
          rq_data((rq_head + rq_count) mod QDEPTH) :=
            std_logic_vector(to_unsigned(mem(a + 3), 8)) & std_logic_vector(to_unsigned(mem(a + 2), 8))
            & std_logic_vector(to_unsigned(mem(a + 1), 8)) & std_logic_vector(to_unsigned(mem(a), 8));
          rq_due((rq_head + rq_count) mod QDEPTH) := last_due;   -- in order
          rq_count := rq_count + 1;
        end if;
      end if;
      -- write
      if wr_valid = '1' and wr_ready = '1' then
        if gwrites = 0 then
          gfirst := cyc;
        end if;
        glast   := cyc;
        writes  := writes + 1;
        gwrites := gwrites + 1;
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
      -- readback quadword
      if q_valid = '1' and q_ready = '1' then
        if gq < e_nq then
          if q_data /= expq(gq) then
            fail("quadword " & integer'image(gq) & " is " & to_hstring(q_data) & ", expected " & to_hstring(expq(gq)));
          end if;
          if (q_last = '1') /= (gq = e_nq - 1) then
            fail("o_q_last " & std_logic'image(q_last) & " at quadword " & integer'image(gq));
          end if;
        else
          fail("more than " & integer'image(e_nq) & " quadwords");
        end if;
        gq    := gq + 1;
        quads := quads + 1;
      end if;
      if done = '1' then
        gdone := gdone + 1;
      end if;
      cyc := cyc + 1;
      clk <= '1';
      wait for 5 ns;
      clk <= '0';
      wait for 4 ns;
    end procedure;

  begin
    mem   := new mem_t(0 to MEM_SIZE - 1);
    dirty := new nat_arr(0 to MAX_DIRTY - 1);
    expq  := new q_arr(0 to MAX_Q - 1);
    for a in 0 to MEM_SIZE - 1 loop
      mem(a) := pattern(a);
    end loop;
    e_nq := 0;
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
          -- the expected result: E line, then the R lines
          readline(f, l);
          lineno := lineno + 1;
          read(l, cmd);
          assert cmd = 'E' report "E line expected at line " & integer'image(lineno) severity failure;
          read(l, e_nq);
          read(l, e_count);
          assert e_nq <= MAX_Q report "too many quadwords in the vector file" severity failure;
          for i in 0 to e_nq - 1 loop
            readline(f, l);
            lineno := lineno + 1;
            read(l, cmd);
            hread(l, v128);
            expq(i) := v128;
          end loop;
          gq      := 0;
          gdone   := 0;
          gwrites := 0;
          bitbltbuf <= v64a;
          trxpos    <= v64b;
          trxreg    <= v64c;
          trxdir    <= std_logic_vector(to_unsigned(dir, 2));
          trxdir_we <= '1';
          tick;
          trxdir_we <= '0';
          -- wait for the end
          idle  := 0;
          stuck := false;
          tick;
          tick;
          while busy = '1' and not stuck loop
            tick;
            idle := idle + 1;
            if idle > 4000000 then
              stuck := true;
            end if;
          end loop;
          if stuck then
            fail("o_busy stays '1'");
          end if;
          for i in 1 to 8 loop
            tick;
          end loop;
          if dir = 1 or dir = 2 then
            if gdone /= 1 then
              fail(integer'image(gdone) & " done pulses, expected 1");
            end if;
          elsif gdone /= 0 then
            fail(integer'image(gdone) & " done pulses, expected 0");
          end if;
          if gq /= e_nq then
            fail(integer'image(gq) & " quadwords, expected " & integer'image(e_nq));
          end if;
          if rq_count /= 0 then
            fail("open read responses at the end");
          end if;
          if dir = 1 and gwrites /= 0 then
            fail("a readback wrote " & integer'image(gwrites) & " words");
          end if;
          if dir = 1 then
            reads := reads + 1;
          elsif dir = 2 then
            copies := copies + 1;
            if gwrites >= 1024 then
              rate := real(gwrites) / real(glast - gfirst + 1);
              if rate < min_rate then
                min_rate := rate;
              end if;
            end if;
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
          ndirty := 0;
          groups := groups + 1;
        when others =>
          fail("unknown line");
      end case;
    end loop;
    file_close(f);
    report "gs_xcopy_tb: " & integer'image(groups) & " transfers, " & integer'image(copies) & " copies, "
      & integer'image(reads) & " readbacks, " & integer'image(quads) & " quadwords, "
      & integer'image(writes) & " writes, " & integer'image(rdreqs) & " reads, "
      & integer'image(cyc) & " clocks, " & integer'image(errors) & " errors" severity note;
    if min_rate <= 1.0 then
      report "gs_xcopy_tb: GAP " & integer'image(GAP) & ", lowest writes per clock from the first to the last write "
        & "(copies with 1024 writes or more): " & real'image(min_rate) severity note;
    end if;
    assert groups > 0 report "no groups in " & VECTORS severity failure;
    assert errors = 0 report "gs_xcopy_tb FAIL" severity failure;
    report "gs_xcopy_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
