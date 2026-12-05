-------------------------------------------------------------------------------
-- Title      : Testbench of gs_blend with vectors of the CPU GS (PLAN M5)
-- File       : gs_blend_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from blend_vectors.cpp). A line has these fields:
--   psm abe pabe fba clamp keep asel bsel csel dsel fix r g b a dep   (decimal)
--   fbmsk dst exp_data                                                (8 hex digits each)
--   exp_be                                                            (decimal)
-- The testbench sends one vector in each clock. After each 7th clock and after each 23rd
-- clock it sends a gap (i_valid = 0 and random data) to test the valid bit.
-- It compares o_valid, o_data and o_be after LATENCY clocks (the latency of gs_blend).
-- It also tests o_need_dst:
--   1. dep = 1 (the CPU GS gives other results for other destination values) needs o_need_dst = 1.
--   2. If o_need_dst = 0, the testbench sends a wrong i_dst. The bytes that o_be enables must
--      stay the same. In this case it does not compare the bytes that o_be does not enable.
-- The simulation stops with a failure if one vector is wrong or if the file has no vectors.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_blend_tb is
  generic (
    SHORT   : boolean := false;   -- gs_blend with 3 clocks
    VECTORS : string := "blend_vectors.txt"
  );
end entity gs_blend_tb;

architecture sim of gs_blend_tb is

  function latency_f return natural is
  begin
    if SHORT then return 3; else return 5; end if;
  end function;
  constant LATENCY : natural := latency_f;

  signal clk          : std_logic := '0';
  signal i_valid      : std_logic := '0';
  signal i_r          : std_logic_vector(7 downto 0) := (others => '0');
  signal i_g          : std_logic_vector(7 downto 0) := (others => '0');
  signal i_b          : std_logic_vector(7 downto 0) := (others => '0');
  signal i_a          : std_logic_vector(7 downto 0) := (others => '0');
  signal i_dst        : std_logic_vector(31 downto 0) := (others => '0');
  signal i_psm        : std_logic_vector(5 downto 0) := (others => '0');
  signal i_fbmsk      : std_logic_vector(31 downto 0) := (others => '0');
  signal i_abe        : std_logic := '0';
  signal i_pabe       : std_logic := '0';
  signal i_fba        : std_logic := '0';
  signal i_colclamp   : std_logic := '0';
  signal i_keep_alpha : std_logic := '0';
  signal i_a_sel      : std_logic_vector(1 downto 0) := (others => '0');
  signal i_b_sel      : std_logic_vector(1 downto 0) := (others => '0');
  signal i_c_sel      : std_logic_vector(1 downto 0) := (others => '0');
  signal i_d_sel      : std_logic_vector(1 downto 0) := (others => '0');
  signal i_fix        : std_logic_vector(7 downto 0) := (others => '0');
  signal o_need_dst   : std_logic;
  signal o_valid      : std_logic;
  signal o_data       : std_logic_vector(31 downto 0);
  signal o_be         : std_logic_vector(3 downto 0);

  type exp_t is record
    valid : boolean;
    subst : boolean;                          -- the testbench sent a wrong i_dst
    data  : std_logic_vector(31 downto 0);
    be    : std_logic_vector(3 downto 0);
    psm   : integer;
  end record;
  type hist_t is array (0 to LATENCY - 1) of exp_t;

  constant EXP_NONE : exp_t := (false, false, (others => '0'), (others => '0'), 0);

begin

  dut : entity work.gs_blend
    generic map (SHORT => SHORT)
    port map (
      clk          => clk,
      i_valid      => i_valid,
      i_r          => i_r,
      i_g          => i_g,
      i_b          => i_b,
      i_a          => i_a,
      i_dst        => i_dst,
      i_psm        => i_psm,
      i_fbmsk      => i_fbmsk,
      i_abe        => i_abe,
      i_pabe       => i_pabe,
      i_fba        => i_fba,
      i_colclamp   => i_colclamp,
      i_keep_alpha => i_keep_alpha,
      i_a_sel      => i_a_sel,
      i_b_sel      => i_b_sel,
      i_c_sel      => i_c_sel,
      i_d_sel      => i_d_sel,
      i_fix        => i_fix,
      o_need_dst   => o_need_dst,
      o_valid      => o_valid,
      o_data       => o_data,
      o_be         => o_be
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable psm, abe, pabe, fba, clamp, keep, asel, bsel, csel, dsel, fix, r, g, b, a, dep, be : integer;
    variable fbmsk, dst, data : std_logic_vector(31 downto 0);
    variable hist      : hist_t := (others => EXP_NONE);
    variable cur       : exp_t;
    variable idle      : boolean;
    variable have      : boolean;
    variable cycle     : natural := 0;
    variable flush     : natural := 0;
    variable count     : natural := 0;
    variable errors    : natural := 0;
    variable substs    : natural := 0;
    variable needs     : natural := 0;
    variable cons      : natural := 0;
    variable noise     : unsigned(31 downto 0) := x"1234ABCD";
    variable bemask    : std_logic_vector(31 downto 0);

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL " & msg severity error;
      end if;
    end procedure;

    -- xorshift: noise for the gaps and for the wrong destination
    procedure next_noise is
    begin
      noise := noise xor shift_left(noise, 13);
      noise := noise xor shift_right(noise, 17);
      noise := noise xor shift_left(noise, 5);
    end procedure;

    function byte_mask(en : std_logic_vector(3 downto 0)) return std_logic_vector is
      variable m : std_logic_vector(31 downto 0) := (others => '0');
    begin
      for k in 0 to 3 loop
        if en(k) = '1' then
          m(8 * k + 7 downto 8 * k) := (others => '1');
        end if;
      end loop;
      return m;
    end function;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    have := false;
    loop
      -- next vector (or a gap)
      idle := (cycle mod 7 = 3) or (cycle mod 23 < 2);
      cur  := EXP_NONE;
      if not idle and not endfile(f) then
        readline(f, l);
        read(l, psm); read(l, abe); read(l, pabe); read(l, fba); read(l, clamp); read(l, keep);
        read(l, asel); read(l, bsel); read(l, csel); read(l, dsel); read(l, fix);
        read(l, r); read(l, g); read(l, b); read(l, a); read(l, dep);
        hread(l, fbmsk); hread(l, dst); hread(l, data);
        read(l, be);
        have         := true;
        i_valid      <= '1';
        i_psm        <= std_logic_vector(to_unsigned(psm, 6));
        i_abe        <= '1' when abe = 1 else '0';
        i_pabe       <= '1' when pabe = 1 else '0';
        i_fba        <= '1' when fba = 1 else '0';
        i_colclamp   <= '1' when clamp = 1 else '0';
        i_keep_alpha <= '1' when keep = 1 else '0';
        i_a_sel      <= std_logic_vector(to_unsigned(asel, 2));
        i_b_sel      <= std_logic_vector(to_unsigned(bsel, 2));
        i_c_sel      <= std_logic_vector(to_unsigned(csel, 2));
        i_d_sel      <= std_logic_vector(to_unsigned(dsel, 2));
        i_fix        <= std_logic_vector(to_unsigned(fix, 8));
        i_r          <= std_logic_vector(to_unsigned(r, 8));
        i_g          <= std_logic_vector(to_unsigned(g, 8));
        i_b          <= std_logic_vector(to_unsigned(b, 8));
        i_a          <= std_logic_vector(to_unsigned(a, 8));
        i_fbmsk      <= fbmsk;
        i_dst        <= dst;
        cur := (true, false, data, std_logic_vector(to_unsigned(be, 4)), psm);
        count := count + 1;
        wait for 1 ns;                       -- o_need_dst settles
        if o_need_dst = '1' then
          needs := needs + 1;
          if dep = 0 then
            cons := cons + 1;                -- allowed, but the unit reads a destination that it does not need
          end if;
        elsif dep = 1 then
          fail("psm " & integer'image(psm) & " vector " & integer'image(count)
               & ": o_need_dst is 0, but the result depends on the destination");
        else
          -- the destination is not needed: send a wrong one
          next_noise;
          i_dst      <= std_logic_vector(noise) xor dst;
          cur.subst  := true;
          substs     := substs + 1;
        end if;
      else
        -- gap, or flush after the last vector: random data, i_valid = 0
        exit when endfile(f) and flush >= LATENCY;
        if endfile(f) then
          flush := flush + 1;
        end if;
        next_noise;
        i_valid      <= '0';
        i_dst        <= std_logic_vector(noise);
        i_fbmsk      <= std_logic_vector(noise rol 7);
        i_r          <= std_logic_vector(noise(7 downto 0));
        i_a          <= std_logic_vector(noise(15 downto 8));
        i_psm        <= std_logic_vector(noise(21 downto 16));
        i_abe        <= noise(22);
        i_a_sel      <= std_logic_vector(noise(24 downto 23));
        wait for 1 ns;
      end if;
      -- clock: the inputs go into the first stage
      wait for 3 ns;
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 1 ns;
      cycle := cycle + 1;
      -- the output after this clock belongs to the vector of LATENCY - 1 clocks before
      for k in LATENCY - 1 downto 1 loop
        hist(k) := hist(k - 1);
      end loop;
      hist(0) := cur;
      if hist(LATENCY - 1).valid then
        bemask := byte_mask(hist(LATENCY - 1).be);
        if o_valid /= '1' then
          fail("clock " & integer'image(cycle) & ": o_valid is not 1");
        else
          if o_be /= hist(LATENCY - 1).be then
            fail("psm " & integer'image(hist(LATENCY - 1).psm) & " clock " & integer'image(cycle)
                 & ": o_be differs from the expected value");
          end if;
          if hist(LATENCY - 1).subst then
            if ((o_data xor hist(LATENCY - 1).data) and bemask) /= x"00000000" then
              fail("psm " & integer'image(hist(LATENCY - 1).psm) & " clock " & integer'image(cycle)
                   & ": o_data differs in an enabled byte (wrong destination sent)");
            end if;
          elsif o_data /= hist(LATENCY - 1).data then
            fail("psm " & integer'image(hist(LATENCY - 1).psm) & " clock " & integer'image(cycle)
                 & ": o_data differs from the expected value");
          end if;
        end if;
      elsif o_valid /= '0' then
        fail("clock " & integer'image(cycle) & ": o_valid is 1 without a vector");
      end if;
      wait for 1 ns;
    end loop;
    file_close(f);
    report "gs_blend_tb: " & integer'image(count) & " vectors, " & integer'image(errors) & " errors, "
      & integer'image(needs) & " with o_need_dst = 1 (" & integer'image(cons) & " of them without a dependence on the destination), "
      & integer'image(substs) & " with o_need_dst = 0 and a wrong destination"
      severity note;
    assert have report "no vectors in " & VECTORS severity failure;
    assert errors = 0 report "gs_blend_tb FAIL" severity failure;
    report "gs_blend_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
