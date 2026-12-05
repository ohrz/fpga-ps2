-------------------------------------------------------------------------------
-- Title      : Testbench of gs_texlin (bilinear blend) with vectors of the float rule of the CPU GS
-- File       : gs_texlin_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from texlin_vectors.cpp). Lines that start with # are
-- comments. Other lines:
--   B c00 c10 c01 c11 fx fy exp   one sample: the 4 beats, then the result is checked.
-- Stimulus: each sample is 4 beats in 4 consecutive clocks (i_k = 0, 1, 2, 3). Between two
-- samples is a random gap of GAP_MIN to GAP_MIN + 5 clocks (GAP_MIN = 0 is a sample every 4
-- clocks, the fastest rate of the unit). In the gaps the testbench sends random data with i_valid = 0.
-- The data i_fx, i_fy and i_side are random in the beats 0, 1 and 2 (the unit takes them in beat 3).
-- i_side carries the number of the sample (16 bits).
-- Checks: o_valid, o_texel and o_side of each sample exactly LATENCY clocks after the clock that takes the
-- beat 3, o_valid = 0 in all other clocks. The simulation stops with a failure if one check fails
-- or if the file has no samples.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_texlin_tb is
  generic (
    VECTORS : string  := "texlin_vectors.txt";
    GAP_MIN : natural := 0
  );
end entity gs_texlin_tb;

architecture sim of gs_texlin_tb is

  constant SIDE_W  : positive := 16;
  constant LATENCY : natural  := 55;       -- clocks from the beat 3 to o_valid (see gs_texlin)

  signal clk     : std_logic := '0';
  signal i_valid : std_logic := '0';
  signal i_k     : std_logic_vector(1 downto 0) := "00";
  signal i_texel : std_logic_vector(31 downto 0) := (others => '0');
  signal i_fx    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_fy    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_side  : std_logic_vector(SIDE_W - 1 downto 0) := (others => '0');
  signal o_valid : std_logic;
  signal o_texel : std_logic_vector(31 downto 0);
  signal o_side  : std_logic_vector(SIDE_W - 1 downto 0);

begin

  clk <= not clk after 5 ns;

  dut : entity work.gs_texlin
    generic map (SIDE_W => SIDE_W)
    port map (
      clk     => clk,
      i_valid => i_valid,
      i_k     => i_k,
      i_texel => i_texel,
      i_fx    => i_fx,
      i_fy    => i_fy,
      i_side  => i_side,
      o_valid => o_valid,
      o_texel => o_texel,
      o_side  => o_side
    );

  stimulus : process
    type sched_t is record
      valid : boolean;
      texel : std_logic_vector(31 downto 0);
      side  : std_logic_vector(SIDE_W - 1 downto 0);
    end record;
    type sched_array_t is array (0 to 127) of sched_t;

    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable ch        : character;
    variable sched     : sched_array_t := (others => (false, (others => '0'), (others => '0')));
    variable cycle     : natural := 0;
    variable outstanding : natural := 0;
    variable c         : std_logic_vector(31 downto 0);
    variable t00, t10, t01, t11, fxv, fyv, expd : std_logic_vector(31 downto 0);
    variable n_samples : natural := 0;
    variable n_gaps    : natural := 0;
    variable errors    : natural := 0;
    variable noise     : unsigned(31 downto 0) := x"1234ABCD";

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL " & msg severity error;
      end if;
      -- 10 errors are enough: stop at once (a unit that fails can produce unknown values in each clock)
      assert errors < 10 report "FAIL: 10 errors, the testbench stops" severity failure;
    end procedure;

    procedure next_noise is
    begin
      noise := noise xor shift_left(noise, 13);
      noise := noise xor shift_right(noise, 17);
      noise := noise xor shift_left(noise, 5);
    end procedure;

    -- No beat: random data and i_valid = 0
    procedure idle_inputs is
    begin
      next_noise;
      i_valid <= '0';
      i_k     <= std_logic_vector(noise(1 downto 0));
      i_texel <= std_logic_vector(noise);
      i_fx    <= std_logic_vector(noise(15 downto 0)) & std_logic_vector(noise(31 downto 16));
      i_fy    <= std_logic_vector(noise(7 downto 0)) & std_logic_vector(noise(31 downto 8));
      i_side  <= std_logic_vector(noise(23 downto 8));
    end procedure;

    -- One clock: wait for the edge, then look at the outputs.
    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
      if sched(cycle mod 128).valid then
        if o_valid /= '1' then
          fail("o_valid is 0 for a sample at cycle " & integer'image(cycle));
        else
          if o_texel /= sched(cycle mod 128).texel then
            fail("sample at cycle " & integer'image(cycle) & ": texel " & to_hstring(o_texel) & ", expected " & to_hstring(sched(cycle mod 128).texel));
          end if;
          if o_side /= sched(cycle mod 128).side then
            fail("sample at cycle " & integer'image(cycle) & ": side " & to_hstring(o_side) & ", expected " & to_hstring(sched(cycle mod 128).side));
          end if;
        end if;
        sched(cycle mod 128).valid := false;
        outstanding := outstanding - 1;
      elsif o_valid /= '0' then
        fail("o_valid is 1 without a sample at cycle " & integer'image(cycle));
      end if;
      cycle := cycle + 1;
      idle_inputs;
    end procedure;

    procedure beat(k : natural; texel : std_logic_vector(31 downto 0); is_last : boolean) is
    begin
      i_valid <= '1';
      i_k     <= std_logic_vector(to_unsigned(k, 2));
      i_texel <= texel;
      if is_last then
        i_fx   <= fxv;
        i_fy   <= fyv;
        i_side <= std_logic_vector(to_unsigned(n_samples mod 65536, SIDE_W));
        sched((cycle + LATENCY - 1) mod 128) := (true, expd, std_logic_vector(to_unsigned(n_samples mod 65536, SIDE_W)));
        outstanding := outstanding + 1;
      end if;
      tick;
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    idle_inputs;
    for i in 1 to 4 loop
      tick;
    end loop;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0 or l(l'left) = '#';
      read(l, ch);
      if ch = 'B' then
        hread(l, t00); hread(l, t10); hread(l, t01); hread(l, t11);
        hread(l, fxv); hread(l, fyv); hread(l, expd);
        -- gap
        next_noise;
        for i in 1 to GAP_MIN + to_integer(noise(27 downto 26)) loop
          n_gaps := n_gaps + 1;
          tick;
        end loop;
        beat(0, t00, false);
        beat(1, t10, false);
        beat(2, t01, false);
        beat(3, t11, true);
        n_samples := n_samples + 1;
      else
        fail("unknown line");
      end if;
    end loop;
    -- the results of the last samples (a unit that never gives them: the testbench stops after 500 clocks)
    for i in 1 to 500 loop
      exit when outstanding = 0;
      tick;
    end loop;
    if outstanding > 0 then
      fail(integer'image(outstanding) & " results never came");
    end if;
    for i in 1 to 10 loop
      tick;
    end loop;
    file_close(f);
    report integer'image(n_samples) & " samples, " & integer'image(n_gaps) & " gap clocks, " & integer'image(errors) & " errors";
    assert n_samples > 0 report "the vector file has no samples" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "PASS gs_texlin";
    finish;
  end process stimulus;

end architecture sim;
