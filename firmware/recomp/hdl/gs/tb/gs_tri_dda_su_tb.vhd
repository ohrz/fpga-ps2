-------------------------------------------------------------------------------
-- Title      : Testbench of the faster setup of gs_tri_dda (KNOWLEDGE K200)
-- File       : gs_tri_dda_su_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-15
-------------------------------------------------------------------------------
-- Description:
-- Two gs_tri_dda units in tile mode get the same random triangles: the unit A with SU_FAST = false (reference)
-- and the unit B with SU_FAST = true. For each triangle the testbench waits until o_tq_ready = '1' in both units.
-- Then it compares the planes (o_pl_o, o_pl_dx, o_pl_dy), o_minx, o_miny, o_fst, o_twc and o_thc.
-- The triangles: random vertices of different sizes, areas of 0 and areas that are a power of 2 (the first digit
-- of the reciprocal is 1), random colours, Z, U and V, S, T and Q with random exponents (also 0, not normal and
-- 0xFF), IIP and FST random.
-- Reports the number of triangles, the errors and the mean setup clocks of the two units (i_start to
-- o_tq_ready). The simulation stops with a failure if there is an error.
-- Generic N: number of triangles.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gs_tri_dda_su_tb is
  generic (
    N : positive := 20000
  );
end entity gs_tri_dda_su_tb;

architecture sim of gs_tri_dda_su_tb is
  signal clk   : std_logic := '0';
  signal rst   : std_logic := '1';
  signal start : std_logic := '0';
  signal sc, off : std_logic_vector(63 downto 0) := (others => '0');
  signal iip, fst : std_logic := '0';
  signal tw, th  : std_logic_vector(3 downto 0) := (others => '0');
  signal xyz0, xyz1, xyz2 : std_logic_vector(63 downto 0) := (others => '0');
  signal c0, c1, c2 : std_logic_vector(31 downto 0) := (others => '0');
  signal st0, st1, st2 : std_logic_vector(63 downto 0) := (others => '0');
  signal q0, q1, q2 : std_logic_vector(31 downto 0) := (others => '0');
  signal uv0, uv1, uv2 : std_logic_vector(31 downto 0) := (others => '0');

  type t_out is record
    rdy  : std_logic;
    po, pdx, pdy : std_logic_vector(415 downto 0);
    mx, my : std_logic_vector(10 downto 0);
    fs   : std_logic;
    twc, thc : std_logic_vector(3 downto 0);
  end record;
  type t_outs is array (0 to 1) of t_out;
  signal o : t_outs;
  signal done : boolean := false;
begin
  clk <= not clk after 2.5 ns when not done else '0';

  g_u : for u in 0 to 1 generate
    u_dda : entity work.gs_tri_dda
      generic map (PIPE => false, SU_FAST => u = 1)
      port map (
        clk => clk, rst => rst, i_start => start, i_scissor => sc, i_xyoffset => off, i_scanmsk => "00",
        i_iip => iip, i_fst => fst, i_tw => tw, i_th => th,
        i_xyz0 => xyz0, i_xyz1 => xyz1, i_xyz2 => xyz2, i_rgba0 => c0, i_rgba1 => c1, i_rgba2 => c2,
        i_st0 => st0, i_st1 => st1, i_st2 => st2, i_q0 => q0, i_q1 => q1, i_q2 => q2,
        i_uv0 => uv0, i_uv1 => uv1, i_uv2 => uv2,
        o_busy => open, o_done => open, o_valid => open, i_ready => '1', o_x => open, o_y => open,
        o_rgba => open, o_z => open, o_tq_ready => o(u).rdy, i_tq_valid => '0', i_tq_x => (others => '0'),
        i_tq_y => (others => '0'), o_tq_valid => open, o_u => open, o_v => open, o_s => open, o_t => open,
        o_sf => open, o_tf => open, o_ev_starve => open, o_ev_step => open, o_ev_rec => open,
        i_tile => '1', i_box => '0', i_diag => '0', o_tr_valid => open, i_tr_ready => '1',
        o_tr_x => open, o_tr_y => open, o_tr_mask => open,
        o_pl_o => o(u).po, o_pl_dx => o(u).pdx, o_pl_dy => o(u).pdy, o_minx => o(u).mx, o_miny => o(u).my,
        o_fst => o(u).fs, o_twc => o(u).twc, o_thc => o(u).thc, i_hold => '0', o_swap => open, o_qok => open);
  end generate g_u;

  p_main : process
    variable s1, s2 : positive := 7;
    variable r      : real;
    variable errs   : natural := 0;
    variable sum_a, sum_b : natural := 0;
    variable ca, cb, t : natural;
    variable kind   : natural;

    impure function rnd(n : natural) return natural is   -- 0 to n - 1
    begin
      uniform(s1, s2, r);
      return integer(floor(r * real(n)));
    end function;

    impure function rv(w : natural) return std_logic_vector is
      variable v : std_logic_vector(w - 1 downto 0);
    begin
      for i in 0 to w - 1 loop
        if rnd(2) = 1 then v(i) := '1'; else v(i) := '0'; end if;
      end loop;
      return v;
    end function;

    impure function rfloat return std_logic_vector is
      variable e : natural;
    begin
      case rnd(16) is
        when 0      => return x"00000000";
        when 1      => return rv(1) & x"00" & rv(23);                    -- not normal
        when 2      => return rv(1) & x"FF" & rv(23);
        when others =>
          e := 100 + rnd(50);
          return rv(1) & std_logic_vector(to_unsigned(e, 8)) & rv(23);
      end case;
    end function;

    -- a vertex: offset + position. kind 0: small, 1: medium, 2: large triangle
    impure function vtx(bx, by, sz : natural) return std_logic_vector is
      variable x, y : natural;
    begin
      x := (bx + rnd(sz)) mod 65536;
      y := (by + rnd(sz)) mod 65536;
      return rv(32) & std_logic_vector(to_unsigned(y, 16)) & std_logic_vector(to_unsigned(x, 16));
    end function;

    variable bx, by, sz : natural;
    variable a, b : natural;
  begin
    sc  <= x"01BF0000027F0000";                   -- 0 to 639, 0 to 447
    off <= x"00000000_00008000" or x"00008000_00000000";
    wait for 20 ns;
    wait until rising_edge(clk);
    rst <= '0';
    for k in 0 to N - 1 loop
      wait until rising_edge(clk);
      bx := 16#8000# + rnd(640 * 16);
      by := 16#8000# + rnd(448 * 16);
      kind := rnd(8);
      case kind is
        when 0 | 1 | 2 => sz := 64;
        when 3 | 4     => sz := 512;
        when 5         => sz := 8192;
        when others    => sz := 4;
      end case;
      xyz0 <= vtx(bx, by, sz);
      xyz1 <= vtx(bx, by, sz);
      xyz2 <= vtx(bx, by, sz);
      if rnd(10) = 0 then                         -- area of a power of 2: legs 2^a and 2^b
        a := 2 ** rnd(10);
        b := 2 ** rnd(10);
        xyz0 <= rv(32) & std_logic_vector(to_unsigned(by, 16)) & std_logic_vector(to_unsigned(bx, 16));
        xyz1 <= rv(32) & std_logic_vector(to_unsigned(by, 16)) & std_logic_vector(to_unsigned((bx + a) mod 65536, 16));
        xyz2 <= rv(32) & std_logic_vector(to_unsigned((by + b) mod 65536, 16)) & std_logic_vector(to_unsigned(bx, 16));
      elsif rnd(20) = 0 then                      -- area 0
        xyz2 <= xyz0;
      end if;
      c0 <= rv(32); c1 <= rv(32); c2 <= rv(32);
      st0 <= rfloat & rfloat; st1 <= rfloat & rfloat; st2 <= rfloat & rfloat;
      q0 <= rfloat; q1 <= rfloat; q2 <= rfloat;
      uv0 <= rv(32); uv1 <= rv(32); uv2 <= rv(32);
      iip <= rv(1)(0); fst <= rv(1)(0);
      tw <= rv(4); th <= rv(4);
      start <= '1';
      wait until rising_edge(clk);
      start <= '0';
      ca := 0; cb := 0; t := 0;
      while ca = 0 or cb = 0 loop
        wait until rising_edge(clk);
        t := t + 1;
        if o(0).rdy = '1' and ca = 0 then ca := t; end if;
        if o(1).rdy = '1' and cb = 0 then cb := t; end if;
        assert t < 200 report "gs_tri_dda_su_tb: no o_tq_ready" severity failure;
      end loop;
      sum_a := sum_a + ca;
      sum_b := sum_b + cb;
      if o(0).po /= o(1).po or o(0).pdx /= o(1).pdx or o(0).pdy /= o(1).pdy or o(0).mx /= o(1).mx or
         o(0).my /= o(1).my or o(0).fs /= o(1).fs or o(0).twc /= o(1).twc or o(0).thc /= o(1).thc then
        errs := errs + 1;
        if errs <= 10 then
          for j in 0 to 7 loop
            if o(0).po(52 * j + 51 downto 52 * j) /= o(1).po(52 * j + 51 downto 52 * j) then
              report "triangle " & integer'image(k) & ": O of attribute " & integer'image(j) & " differs" severity error;
            end if;
            if o(0).pdx(52 * j + 51 downto 52 * j) /= o(1).pdx(52 * j + 51 downto 52 * j) then
              report "triangle " & integer'image(k) & ": DX of attribute " & integer'image(j) & " differs" severity error;
            end if;
            if o(0).pdy(52 * j + 51 downto 52 * j) /= o(1).pdy(52 * j + 51 downto 52 * j) then
              report "triangle " & integer'image(k) & ": DY of attribute " & integer'image(j) & " differs" severity error;
            end if;
          end loop;
        end if;
      end if;
    end loop;
    report "gs_tri_dda_su_tb: " & integer'image(N) & " triangles, " & integer'image(errs) & " errors, setup clocks A "
      & real'image(real(sum_a) / real(N)) & ", B " & real'image(real(sum_b) / real(N));
    assert errs = 0 report "gs_tri_dda_su_tb: FAIL" severity failure;
    report "gs_tri_dda_su_tb: PASS";
    done <= true;
    wait;
  end process p_main;
end architecture sim;
