-------------------------------------------------------------------------------
-- Title      : Testbench of gs_texfn with vectors of the CPU GS (PLAN M5)
-- File       : gs_texfn_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from texfn_vectors.cpp). Lines that start
-- with # are comments. A line has these fields:
--   psm tcc tfx cpsm csa ta0 aem ta1 r g b a lo nib slot   (decimal)
--   word clut exp                                           (8 hex digits each)
-- The testbench sends one texel in each clock. After each 7th clock and after each 23rd
-- clock it sends a gap (i_valid = 0 and random data) to test the valid bit.
-- The testbench also does the work of gs_clut. It reads o_lk_four, o_lk_csa and o_lk_idx
-- one clock after the texel, it calculates the CLUT slot and it compares the slot with
-- the slot of the vector (the CPU GS slot). It gives the CLUT entry of the vector on
-- i_lk_data one clock later (the latency 1 of the lookup port of gs_clut).
-- It compares o_valid and the colour RGBA with exp after 4 clocks (the latency of gs_texfn).
-- The simulation stops with a failure if one vector is wrong or if the file has no vectors.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_texfn_tb is
  generic (
    VECTORS : string := "texfn_vectors.txt"
  );
end entity gs_texfn_tb;

architecture sim of gs_texfn_tb is

  signal clk       : std_logic := '0';
  signal i_valid   : std_logic := '0';
  signal i_word    : std_logic_vector(31 downto 0) := (others => '0');
  signal i_addr_lo : std_logic_vector(1 downto 0) := (others => '0');
  signal i_nibble  : std_logic := '0';
  signal i_psm     : std_logic_vector(5 downto 0) := (others => '0');
  signal i_tcc     : std_logic := '0';
  signal i_tfx     : std_logic_vector(1 downto 0) := (others => '0');
  signal i_cpsm    : std_logic_vector(3 downto 0) := (others => '0');
  signal i_csa     : std_logic_vector(4 downto 0) := (others => '0');
  signal i_ta0     : std_logic_vector(7 downto 0) := (others => '0');
  signal i_aem     : std_logic := '0';
  signal i_ta1     : std_logic_vector(7 downto 0) := (others => '0');
  signal i_r       : std_logic_vector(7 downto 0) := (others => '0');
  signal i_g       : std_logic_vector(7 downto 0) := (others => '0');
  signal i_b       : std_logic_vector(7 downto 0) := (others => '0');
  signal i_a       : std_logic_vector(7 downto 0) := (others => '0');
  signal o_lk_four : std_logic;
  signal o_lk_csa  : std_logic_vector(3 downto 0);
  signal o_lk_idx  : std_logic_vector(7 downto 0);
  signal i_lk_data : std_logic_vector(31 downto 0) := (others => '0');
  signal o_valid   : std_logic;
  signal o_r       : std_logic_vector(7 downto 0);
  signal o_g       : std_logic_vector(7 downto 0);
  signal o_b       : std_logic_vector(7 downto 0);
  signal o_a       : std_logic_vector(7 downto 0);

  type exp_t is record
    valid : boolean;
    slot  : integer;
    clut  : std_logic_vector(31 downto 0);
    rgba  : std_logic_vector(31 downto 0);
    psm   : integer;
  end record;
  type hist_t is array (0 to 3) of exp_t;

  constant EXP_NONE : exp_t := (false, -1, (others => '0'), (others => '0'), 0);

begin

  dut : entity work.gs_texfn
    port map (
      clk       => clk,
      i_valid   => i_valid,
      i_word    => i_word,
      i_addr_lo => i_addr_lo,
      i_nibble  => i_nibble,
      i_psm     => i_psm,
      i_tcc     => i_tcc,
      i_tfx     => i_tfx,
      i_cpsm    => i_cpsm,
      i_csa     => i_csa,
      i_ta0     => i_ta0,
      i_aem     => i_aem,
      i_ta1     => i_ta1,
      i_r       => i_r,
      i_g       => i_g,
      i_b       => i_b,
      i_a       => i_a,
      o_lk_four => o_lk_four,
      o_lk_csa  => o_lk_csa,
      o_lk_idx  => o_lk_idx,
      i_lk_data => i_lk_data,
      o_valid   => o_valid,
      o_r       => o_r,
      o_g       => o_g,
      o_b       => o_b,
      o_a       => o_a
    );

  clk <= not clk after 5 ns;

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable psm, tcc, tfx, cpsm, csa, ta0, aem, ta1, r, g, b, a, lo, nib, slot : integer;
    variable word, clut, expd : std_logic_vector(31 downto 0);
    variable hist      : hist_t := (others => EXP_NONE);
    variable nxt       : exp_t  := EXP_NONE;
    variable idle      : boolean;
    variable cycle     : natural := 0;
    variable flush     : natural := 0;
    variable count     : natural := 0;
    variable errors    : natural := 0;
    variable lookups   : natural := 0;
    variable gaps      : natural := 0;
    variable noise     : unsigned(31 downto 0) := x"1234ABCD";
    variable got_slot  : integer;
    variable got       : std_logic_vector(31 downto 0);

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL " & msg severity error;
      end if;
    end procedure;

    -- xorshift: noise for the gaps
    procedure next_noise is
    begin
      noise := noise xor shift_left(noise, 13);
      noise := noise xor shift_right(noise, 17);
      noise := noise xor shift_left(noise, 5);
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    loop
      wait until rising_edge(clk);
      wait for 1 ns;
      -- age the texels: hist(0) is the texel that the last clock edge took
      for i in hist'high downto 1 loop
        hist(i) := hist(i - 1);
      end loop;
      hist(0) := nxt;

      -- lookup port: o_lk_* after the clock edge of the texel
      if hist(0).valid and hist(0).slot >= 0 then
        if o_lk_four = '1' then
          got_slot := (to_integer(unsigned(o_lk_csa)) * 16 + to_integer(unsigned(o_lk_idx(3 downto 0)))) mod 256;
          if o_lk_idx(7 downto 4) /= "0000" then
            fail("texel " & integer'image(count) & ": o_lk_idx has bits 7..4 in a 4-bit format");
          end if;
        else
          got_slot := to_integer(unsigned(o_lk_idx));
        end if;
        lookups := lookups + 1;
        if got_slot /= hist(0).slot then
          fail("psm " & integer'image(hist(0).psm) & ": CLUT slot " & integer'image(got_slot) & ", expected " & integer'image(hist(0).slot));
        end if;
        if (o_lk_four = '1') /= (hist(0).psm = 20 or hist(0).psm = 36 or hist(0).psm = 44) then
          fail("psm " & integer'image(hist(0).psm) & ": o_lk_four is wrong");
        end if;
      end if;
      -- the CLUT entry one clock later (latency 1 of gs_clut)
      if hist(1).valid and hist(1).slot >= 0 then
        i_lk_data <= hist(1).clut;
      else
        next_noise;
        i_lk_data <= std_logic_vector(noise);
      end if;

      -- result after 4 clocks
      if hist(3).valid then
        got := o_a & o_b & o_g & o_r;
        if o_valid /= '1' then
          fail("psm " & integer'image(hist(3).psm) & ": o_valid is 0");
        elsif got /= hist(3).rgba then
          fail("psm " & integer'image(hist(3).psm) & ": RGBA " & to_hstring(got) & ", expected " & to_hstring(hist(3).rgba));
        end if;
      elsif o_valid /= '0' then
        fail("o_valid is 1 for a gap");
      end if;

      exit when flush >= 6;

      -- next texel (or a gap)
      idle := (cycle mod 7 = 3) or (cycle mod 23 < 2);
      nxt  := EXP_NONE;
      l := null;
      if not idle then
        loop
          exit when endfile(f);
          readline(f, l);
          exit when l'length > 0 and l(l'left) /= '#';
          l := null;
        end loop;
      end if;
      if l /= null and l'length > 0 then
        read(l, psm); read(l, tcc); read(l, tfx); read(l, cpsm); read(l, csa); read(l, ta0); read(l, aem); read(l, ta1);
        read(l, r); read(l, g); read(l, b); read(l, a); read(l, lo); read(l, nib); read(l, slot);
        hread(l, word); hread(l, clut); hread(l, expd);
        i_valid   <= '1';
        i_word    <= word;
        i_addr_lo <= std_logic_vector(to_unsigned(lo, 2));
        i_nibble  <= '1' when nib = 1 else '0';
        i_psm     <= std_logic_vector(to_unsigned(psm, 6));
        i_tcc     <= '1' when tcc = 1 else '0';
        i_tfx     <= std_logic_vector(to_unsigned(tfx, 2));
        i_cpsm    <= std_logic_vector(to_unsigned(cpsm, 4));
        i_csa     <= std_logic_vector(to_unsigned(csa, 5));
        i_ta0     <= std_logic_vector(to_unsigned(ta0, 8));
        i_aem     <= '1' when aem = 1 else '0';
        i_ta1     <= std_logic_vector(to_unsigned(ta1, 8));
        i_r       <= std_logic_vector(to_unsigned(r, 8));
        i_g       <= std_logic_vector(to_unsigned(g, 8));
        i_b       <= std_logic_vector(to_unsigned(b, 8));
        i_a       <= std_logic_vector(to_unsigned(a, 8));
        nxt       := (true, slot, clut, expd, psm);
        count     := count + 1;
      else
        -- gap, or the end of the file: random data and i_valid = 0
        if endfile(f) then
          flush := flush + 1;
        else
          gaps := gaps + 1;
        end if;
        next_noise;
        i_valid   <= '0';
        i_word    <= std_logic_vector(noise);
        i_addr_lo <= std_logic_vector(noise(9 downto 8));
        i_nibble  <= noise(10);
        i_psm     <= std_logic_vector(noise(21 downto 16));
        i_tcc     <= noise(11);
        i_tfx     <= std_logic_vector(noise(13 downto 12));
        i_cpsm    <= std_logic_vector(noise(19 downto 16));
        i_csa     <= std_logic_vector(noise(4 downto 0));
        i_ta0     <= std_logic_vector(noise(7 downto 0));
        i_aem     <= noise(14);
        i_ta1     <= std_logic_vector(noise(15 downto 8));
        i_r       <= std_logic_vector(noise(23 downto 16));
        i_g       <= std_logic_vector(noise(31 downto 24));
        i_b       <= std_logic_vector(noise(7 downto 0));
        i_a       <= std_logic_vector(noise(15 downto 8));
      end if;
      cycle := cycle + 1;
    end loop;
    file_close(f);
    report integer'image(count) & " texels, " & integer'image(lookups) & " CLUT lookups, " & integer'image(gaps) & " gaps, "
           & integer'image(errors) & " errors";
    assert count > 0 report "the vector file has no vectors" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "PASS gs_texfn";
    finish;
  end process stimulus;

end architecture sim;
