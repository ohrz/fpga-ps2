-------------------------------------------------------------------------------
-- Title      : Testbench of gs_clut with vectors of the CPU GS (PLAN M5)
-- File       : gs_clut_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from clut_vectors.cpp) and sends the
-- register writes to gs_clut. The format of the lines is in clut_vectors.cpp:
--   M seed: new memory image. The memory model gives the word hash32(address, seed)
--     after MEM_LATENCY clocks. The function mem_word is the same as hash32 of the
--     generator.
--   C value: write of TEXCLUT. If a load runs, the testbench sends the write at a
--     random clock during the load. The load must use its own TEXCLUT value.
--   T reg value dec n, then n lines S slot value: write of TEX0 (reg 6 and 7) or of TEX2
--     (reg 22 and 23). The port of the other register gets the inverted value. The
--     testbench checks: the decision one clock after the write, the clock of o_done
--     (N + MEM_LATENCY + 2 clocks after the write), the set of the buffer writes and
--     their values (monitor port), o_ready, and after a load all 512 slots (debug port).
--     It also reads 256 slots through the lookup port (PSMT8 and PSMT4 mode, the
--     slot rules of raster.cpp, function fetch).
-- The simulation stops with a failure at a wrong decision, at a time-out, or at the
-- end if the number of errors is not 0.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_clut_tb is
  generic (
    VECTORS     : string   := "clut_vectors.txt";
    MEM_LATENCY : positive := 2
  );
end entity gs_clut_tb;

architecture sim of gs_clut_tb is

  signal clk          : std_logic := '0';
  signal rst          : std_logic := '1';
  signal i_tex0_we    : std_logic := '0';
  signal i_tex0       : std_logic_vector(63 downto 0) := (others => '0');
  signal i_tex2_we    : std_logic := '0';
  signal i_tex2       : std_logic_vector(63 downto 0) := (others => '0');
  signal i_texclut_we : std_logic := '0';
  signal i_texclut    : std_logic_vector(63 downto 0) := (others => '0');
  signal o_ready      : std_logic;
  signal o_dec_valid  : std_logic;
  signal o_dec_load   : std_logic;
  signal o_done       : std_logic;
  signal o_mem_valid  : std_logic;
  signal o_mem_addr   : std_logic_vector(19 downto 0);
  signal i_mem_data   : std_logic_vector(31 downto 0);
  signal i_lk_four    : std_logic := '0';
  signal i_lk_csa     : std_logic_vector(3 downto 0) := (others => '0');
  signal i_lk_idx     : std_logic_vector(7 downto 0) := (others => '0');
  signal o_lk_data    : std_logic_vector(31 downto 0);
  signal o_wr_valid   : std_logic;
  signal o_wr_slot    : std_logic_vector(8 downto 0);
  signal o_wr_data    : std_logic_vector(31 downto 0);
  signal i_dbg_addr   : std_logic_vector(8 downto 0) := (others => '0');
  signal o_dbg_data   : std_logic_vector(31 downto 0);

  signal mem_seed     : unsigned(31 downto 0) := (others => '0');
  type pipe_t is array (1 to MEM_LATENCY) of std_logic_vector(31 downto 0);
  signal mem_pipe     : pipe_t := (others => (others => 'X'));

  type word_array_t is array (0 to 511) of std_logic_vector(31 downto 0);
  type bool_array_t is array (0 to 511) of boolean;

  -- Memory word: the same function as hash32 in clut_vectors.cpp
  function mem_word(wa : unsigned(19 downto 0); seed : unsigned(31 downto 0)) return std_logic_vector is
    constant K1 : unsigned(31 downto 0) := x"9E3779B1";
    constant K2 : unsigned(31 downto 0) := x"85EBCA77";
    constant K3 : unsigned(31 downto 0) := x"2C1B3C6D";
    constant K4 : unsigned(31 downto 0) := x"297A2D39";
    variable h : unsigned(31 downto 0);
    variable p : unsigned(63 downto 0);
  begin
    p := resize(wa, 32) * K1;
    h := p(31 downto 0);
    p := seed * K2;
    h := h + p(31 downto 0);
    h := h xor shift_right(h, 15);
    p := h * K3;
    h := p(31 downto 0);
    h := h xor shift_right(h, 13);
    p := h * K4;
    h := p(31 downto 0);
    h := h xor shift_right(h, 16);
    return std_logic_vector(h);
  end function;

begin

  clk <= not clk after 5 ns;

  dut : entity work.gs_clut
    generic map (
      MEM_LATENCY => MEM_LATENCY,
      DEBUG_PORT  => true
    )
    port map (
      clk          => clk,
      rst          => rst,
      i_tex0_we    => i_tex0_we,
      i_tex0       => i_tex0,
      i_tex2_we    => i_tex2_we,
      i_tex2       => i_tex2,
      i_texclut_we => i_texclut_we,
      i_texclut    => i_texclut,
      o_ready      => o_ready,
      o_dec_valid  => o_dec_valid,
      o_dec_load   => o_dec_load,
      o_done       => o_done,
      o_mem_valid  => o_mem_valid,
      o_mem_addr   => o_mem_addr,
      i_mem_data   => i_mem_data,
      i_lk_four    => i_lk_four,
      i_lk_csa     => i_lk_csa,
      i_lk_idx     => i_lk_idx,
      o_lk_data    => o_lk_data,
      o_wr_valid   => o_wr_valid,
      o_wr_slot    => o_wr_slot,
      o_wr_data    => o_wr_data,
      i_dbg_addr   => i_dbg_addr,
      o_dbg_data   => o_dbg_data
    );

  -- Memory model: the word comes MEM_LATENCY clocks after the address
  mem_model : process (clk)
  begin
    if rising_edge(clk) then
      -- Only a valid read gets data. Else the word is 'X', so the unit must not use it.
      if o_mem_valid = '1' and not is_x(o_mem_addr) then
        mem_pipe(1) <= mem_word(unsigned(o_mem_addr), mem_seed);
      else
        mem_pipe(1) <= (others => 'X');
      end if;
      for k in 2 to MEM_LATENCY loop
        mem_pipe(k) <= mem_pipe(k - 1);
      end loop;
    end if;
  end process mem_model;

  i_mem_data <= mem_pipe(MEM_LATENCY);

  stimulus : process
    file f                : text;
    variable status       : file_open_status;
    variable l            : line;
    variable tag          : character;
    variable reg, dec, n, slot : integer;
    variable v64          : std_logic_vector(63 downto 0);
    variable v32          : std_logic_vector(31 downto 0);
    variable seed32       : std_logic_vector(31 downto 0);

    variable exp_clut     : word_array_t := (others => (others => '0'));
    variable new_val      : word_array_t := (others => (others => '0'));
    variable want_wr      : bool_array_t := (others => false);
    variable got_val      : word_array_t := (others => (others => '0'));
    variable got_wr       : bool_array_t := (others => false);
    variable got_n        : natural := 0;

    variable cycle        : natural := 0;
    variable errors       : natural := 0;
    variable n_lines      : natural := 0;
    variable n_tex        : natural := 0;
    variable n_load       : natural := 0;
    variable n_skip       : natural := 0;
    variable n_slots      : natural := 0;
    variable n_clut_w     : natural := 0;

    variable load_active  : boolean := false;
    variable load_n       : natural := 0;
    variable strobe_cycle : natural := 0;
    variable dec_seen     : boolean := false;
    variable dec_cycle    : natural := 0;
    variable dec_val      : std_logic := '0';
    variable done_seen    : boolean := false;
    variable done_cycle   : natural := 0;
    variable lfsr         : unsigned(31 downto 0) := x"2A6F1C93";

    procedure err(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL (clock " & integer'image(cycle) & ") " & msg severity error;
      end if;
    end procedure;

    procedure step_rnd is
    begin
      lfsr := lfsr xor shift_left(lfsr, 13);
      lfsr := lfsr xor shift_right(lfsr, 17);
      lfsr := lfsr xor shift_left(lfsr, 5);
    end procedure;

    -- One clock. The testbench samples the outputs 1 ns after the clock edge and
    -- drives the inputs at the same time, so the inputs are stable at the next edge.
    procedure tick is
      variable s : integer;
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
      cycle := cycle + 1;
      if o_dec_valid = '1' then
        dec_seen  := true;
        dec_cycle := cycle;
        dec_val   := o_dec_load;
      end if;
      if o_done = '1' then
        done_seen  := true;
        done_cycle := cycle;
      end if;
      if o_wr_valid = '1' then
        s := to_integer(unsigned(o_wr_slot));
        if not load_active or done_seen then
          err("buffer write of slot " & integer'image(s) & " outside a load");
        end if;
        if got_wr(s) then
          err("slot " & integer'image(s) & " written twice");
        end if;
        got_wr(s)  := true;
        got_val(s) := o_wr_data;
        got_n      := got_n + 1;
      end if;
      -- o_ready is '0' from the clock after the write until the clock of o_done
      if (o_ready = '0') /= (load_active and not done_seen) then
        err("o_ready is " & std_logic'image(o_ready) & " while load_active is " & boolean'image(load_active and not done_seen));
      end if;
    end procedure;

    -- Wait for the end of a load, then compare the buffer writes and read back all slots
    procedure finish_load is
      variable guard : natural := 0;
      variable lk_slot, lk_csa : integer;
      variable four  : std_logic;
    begin
      if not load_active then
        return;
      end if;
      while not done_seen loop
        tick;
        guard := guard + 1;
        assert guard < 2000 report "gs_clut_tb FAIL: time-out, o_done did not come" severity failure;
      end loop;
      if done_cycle /= strobe_cycle + load_n + MEM_LATENCY + 2 then
        err("o_done at clock " & integer'image(done_cycle) & ", expected " & integer'image(strobe_cycle + load_n + MEM_LATENCY + 2));
      end if;
      -- the set of the buffer writes and the values
      if got_n /= load_n then
        err("number of buffer writes " & integer'image(got_n) & ", expected " & integer'image(load_n));
      end if;
      for s in 0 to 511 loop
        if want_wr(s) then
          if not got_wr(s) then
            err("slot " & integer'image(s) & " not written");
          elsif got_val(s) /= new_val(s) then
            err("slot " & integer'image(s) & " has value " & to_hstring(got_val(s)) & ", expected " & to_hstring(new_val(s)));
          end if;
          exp_clut(s) := new_val(s);
        elsif got_wr(s) then
          err("slot " & integer'image(s) & " written, but the CPU GS does not write it");
        end if;
      end loop;
      load_active := false;
      -- read back with the debug port (latency 1 clock)
      for s in 0 to 511 loop
        i_dbg_addr <= std_logic_vector(to_unsigned(s, 9));
        tick;
        if o_dbg_data /= exp_clut(s) then
          err("debug read of slot " & integer'image(s) & " gives " & to_hstring(o_dbg_data) & ", expected " & to_hstring(exp_clut(s)));
        end if;
      end loop;
      -- lookup port: PSMT8 and PSMT4 mode (latency 1 clock)
      for k in 0 to 255 loop
        step_rnd;
        four    := lfsr(0);
        lk_csa  := to_integer(lfsr(4 downto 1));
        i_lk_four <= four;
        i_lk_csa  <= std_logic_vector(to_unsigned(lk_csa, 4));
        i_lk_idx  <= std_logic_vector(to_unsigned(k, 8));
        tick;
        if four = '1' then
          lk_slot := lk_csa * 16 + (k mod 16);
        else
          lk_slot := k;
        end if;
        if o_lk_data /= exp_clut(lk_slot) then
          err("lookup four " & std_logic'image(four) & " csa " & integer'image(lk_csa) & " index " & integer'image(k) & " gives " & to_hstring(o_lk_data)
              & ", expected " & to_hstring(exp_clut(lk_slot)));
        end if;
      end loop;
    end procedure;

    procedure write_texclut(v : std_logic_vector(63 downto 0)) is
    begin
      i_texclut    <= v;
      i_texclut_we <= '1';
      tick;
      i_texclut_we <= '0';
      i_texclut    <= not v;
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;

    -- reset
    rst <= '1';
    for k in 1 to 4 loop
      tick;
    end loop;
    rst <= '0';
    tick;
    assert o_ready = '1' report "gs_clut_tb FAIL: o_ready is not 1 after reset" severity failure;

    while not endfile(f) loop
      readline(f, l);
      read(l, tag);
      n_lines := n_lines + 1;
      case tag is
        when 'M' =>
          finish_load;
          hread(l, seed32);
          mem_seed <= unsigned(seed32);
          tick;
          tick;

        when 'C' =>
          hread(l, v64);
          if load_active and not done_seen then
            -- the load runs: write TEXCLUT at a random clock of the load
            step_rnd;
            for k in 1 to to_integer(lfsr(3 downto 0)) loop
              exit when done_seen;
              tick;
            end loop;
          else
            finish_load;
          end if;
          write_texclut(v64);

        when 'T' =>
          finish_load;
          read(l, reg);
          hread(l, v64);
          read(l, dec);
          read(l, n);
          want_wr := (others => false);
          for k in 1 to n loop
            readline(f, l);
            read(l, tag);
            assert tag = 'S' report "gs_clut_tb: S line expected" severity failure;
            read(l, slot);
            hread(l, v32);
            want_wr(slot) := true;
            new_val(slot) := v32;
          end loop;
          n_tex   := n_tex + 1;
          got_wr  := (others => false);
          got_n   := 0;
          dec_seen  := false;
          done_seen := false;
          load_active := (dec = 1);
          load_n      := n;
          strobe_cycle := cycle;
          if reg = 6 or reg = 7 then
            i_tex0    <= v64;
            i_tex2    <= not v64;
            i_tex0_we <= '1';
          else
            i_tex2    <= v64;
            i_tex0    <= not v64;
            i_tex2_we <= '1';
          end if;
          tick;
          i_tex0_we <= '0';
          i_tex2_we <= '0';
          -- the decision comes 1 clock after the write
          assert dec_seen report "gs_clut_tb FAIL: no decision after the write, clut line " & integer'image(n_lines) severity failure;
          if dec_cycle /= strobe_cycle + 1 then
            err("decision at clock " & integer'image(dec_cycle) & ", expected " & integer'image(strobe_cycle + 1));
          end if;
          assert (dec_val = '1') = (dec = 1)
            report "gs_clut_tb FAIL: decision " & std_logic'image(dec_val) & ", expected " & integer'image(dec) & " for reg " & integer'image(reg) & " value "
                   & to_hstring(v64) & " (line " & integer'image(n_lines) & ")" severity failure;
          if dec = 1 then
            n_load  := n_load + 1;
            n_slots := n_slots + n;
          else
            n_skip := n_skip + 1;
            -- no load: the unit must stay idle and write nothing
            for k in 1 to MEM_LATENCY + 6 loop
              tick;
            end loop;
            if got_n /= 0 then
              err("buffer write after a decision without load");
            end if;
          end if;

        when others =>
          report "gs_clut_tb FAIL: unknown line tag " & character'image(tag) severity failure;
      end case;
    end loop;
    finish_load;
    file_close(f);
    report "gs_clut_tb: " & integer'image(n_tex) & " TEX writes, " & integer'image(n_load) & " loads, " & integer'image(n_skip) & " without load, "
           & integer'image(n_slots) & " slot writes, MEM_LATENCY " & integer'image(MEM_LATENCY) & ", " & integer'image(errors) & " errors" severity note;
    assert n_tex > 0 and n_load > 0 report "no vectors in " & VECTORS severity failure;
    assert errors = 0 report "gs_clut_tb FAIL" severity failure;
    report "gs_clut_tb PASS" severity note;
    finish;
  end process stimulus;

end architecture sim;
