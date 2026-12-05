-------------------------------------------------------------------------------
-- Title      : Testbench of the setup pipe of gs_tri_dda with SU_FAST and COV2 (KNOWLEDGE K200)
-- File       : gs_tri_dda_pipe_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-15
-------------------------------------------------------------------------------
-- Description:
-- Two gs_tri_dda units with PIPE = true in tile mode get the same list of random triangles: the unit A is the
-- reference (SU_FAST = false, COV2 = false, SPAN = false), the unit B has the generics SU_FAST_B, COV2_B and SPAN_B.
-- The span scan (SPAN_B, K266) only removes scan steps without a record, thus the lists must also be equal.
-- One half of the large triangles have a flat edge (dy 1 to 4 in 1/16 pixel) through a sample line and a third
-- vertex 64 to 128 pixels higher. This makes a large product in the span setup of gs_tri_cov (K266).
-- Each unit has its own driver, because the units need different numbers of clocks. A driver gives the next
-- triangle when the unit is not busy (direct start) or when o_qok = '1' (queued start), after a random gap.
-- i_tr_ready and i_hold are random for each unit.
-- For each tile record (o_tr_valid = '1' and i_tr_ready = '1') the testbench makes a check word from the record
-- (o_tr_x, o_tr_y, o_tr_mask), the front planes (o_pl_o, o_pl_dx, o_pl_dy), o_minx, o_miny, o_fst, o_twc and
-- o_thc. At the end, the lists of the check words of the two units must be equal.
-- Reports the triangles, the records and the clocks of the two units. The simulation stops with a failure if the
-- lists are different.
-- Generics: N triangles, SU_FAST_B, COV2_B, SPAN_B, RDY_PCT (i_tr_ready), HOLD_PCT (i_hold), GAP (maximum gap in clocks),
-- BOX_PCT (triangles in box mode).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gs_tri_dda_pipe_tb is
  generic (
    N         : positive := 3000;
    SU_FAST_B : boolean  := true;
    COV2_B    : boolean  := false;
    SPAN_B    : boolean  := false;
    RDY_PCT   : natural  := 70;
    HOLD_PCT  : natural  := 10;
    GAP       : natural  := 3;
    BOX_PCT   : natural  := 10
  );
end entity gs_tri_dda_pipe_tb;

architecture sim of gs_tri_dda_pipe_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';

  type t_tri is record
    iip, fst, box, diag : std_logic;
    tw, th : std_logic_vector(3 downto 0);
    sc : std_logic_vector(63 downto 0);
    xyz0, xyz1, xyz2, st0, st1, st2 : std_logic_vector(63 downto 0);
    c0, c1, c2, q0, q1, q2, uv0, uv1, uv2 : std_logic_vector(31 downto 0);
  end record;
  type t_tris is array (0 to N - 1) of t_tri;
  type t_chk is array (natural range <>) of std_logic_vector(63 downto 0);
  constant MAXR : natural := 4000000;

  signal tris : t_tris;
  signal tris_ok : boolean := false;
  -- the lists of the check words
  type t_lists is protected
    procedure put(u, i : natural; v : std_logic_vector(63 downto 0));
    impure function get(u, i : natural) return std_logic_vector;
  end protected t_lists;
  type t_lists is protected body
    type t_chk_p is access t_chk;
    variable a : t_chk_p := new t_chk(0 to MAXR - 1);
    variable b : t_chk_p := new t_chk(0 to MAXR - 1);
    procedure put(u, i : natural; v : std_logic_vector(63 downto 0)) is
    begin
      if u = 0 then a(i) := v; else b(i) := v; end if;
    end procedure;
    impure function get(u, i : natural) return std_logic_vector is
    begin
      if u = 0 then return a(i); else return b(i); end if;
    end function;
  end protected body t_lists;
  shared variable lists : t_lists;
  type t_nat2 is array (0 to 1) of natural;
  signal n_rec, n_clk : t_nat2 := (0, 0);
  signal fin : std_logic_vector(0 to 1) := "00";
  type t_sum2 is array (0 to 1) of std_logic_vector(63 downto 0);
  signal first_bad : t_nat2 := (0, 0);
  constant SC  : std_logic_vector(63 downto 0) := x"01BF0000027F0000";   -- 0 to 639, 0 to 447
  constant OFS : std_logic_vector(63 downto 0) := x"0000800000008000";
begin
  clk <= not clk after 2.5 ns when fin /= "11" else '0';

  -- the list of the triangles
  p_gen : process
    variable s1, s2 : positive := 11;
    variable r : real;
    impure function rnd(n : natural) return natural is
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
    begin
      case rnd(16) is
        when 0      => return x"00000000";
        when 1      => return rv(1) & x"00" & rv(23);
        when others => return rv(1) & std_logic_vector(to_unsigned(100 + rnd(50), 8)) & rv(23);
      end case;
    end function;
    impure function vtx(bx, by, sz : natural) return std_logic_vector is
    begin
      return rv(32) & std_logic_vector(to_unsigned((by + rnd(sz)) mod 65536, 16)) &
             std_logic_vector(to_unsigned((bx + rnd(sz)) mod 65536, 16));
    end function;
    variable bx, by, sz : natural;
    variable t : t_tri;
  begin
    for k in 0 to N - 1 loop
      bx := 16#8000# - 1024 + rnd(640 * 16 + 2048);      -- also left of and above the window
      by := 16#8000# - 1024 + rnd(448 * 16 + 2048);
      case rnd(8) is
        when 0 | 1 | 2 => sz := 64;
        when 3 | 4     => sz := 512;
        when 5         => sz := 2048;
        when others    => sz := 8;
      end case;
      t.xyz0 := vtx(bx, by, sz); t.xyz1 := vtx(bx, by, sz); t.xyz2 := vtx(bx, by, sz);
      if sz = 2048 and rnd(2) = 0 then
        -- a flat edge (dy 1 to 4) through a sample line in a tall triangle, to the left or to the right. The slope
        -- dx / dy is large, thus the product of the span setup of gs_tri_cov is large (KNOWLEDGE K266).
        t.xyz0(31 downto 16) := std_logic_vector(unsigned(t.xyz0(31 downto 16) and x"FFF0") + 14 + rnd(2));
        t.xyz1(31 downto 16) := std_logic_vector(unsigned(t.xyz0(31 downto 16) and x"FFF0") + 16 + rnd(3));
        if rnd(2) = 0 then
          t.xyz1(15 downto 0) := std_logic_vector(unsigned(t.xyz0(15 downto 0)) + 1024 + rnd(1024));
        else
          t.xyz1(15 downto 0) := std_logic_vector(unsigned(t.xyz0(15 downto 0)) - 1024 - rnd(1024));
        end if;
        t.xyz2(31 downto 16) := std_logic_vector(unsigned(t.xyz0(31 downto 16)) - 1024 - rnd(1024));
      end if;
      t.c0 := rv(32); t.c1 := rv(32); t.c2 := rv(32);
      t.st0 := rfloat & rfloat; t.st1 := rfloat & rfloat; t.st2 := rfloat & rfloat;
      t.q0 := rfloat; t.q1 := rfloat; t.q2 := rfloat;
      t.uv0 := rv(32); t.uv1 := rv(32); t.uv2 := rv(32);
      t.iip := rv(1)(0); t.fst := rv(1)(0);
      t.tw := rv(4); t.th := rv(4);
      t.box := '0'; t.diag := '0';
      t.sc := SC;
      if rnd(4) = 0 then                             -- a small scissor window
        bx := rnd(500); by := rnd(300);
        t.sc := "00000" & std_logic_vector(to_unsigned(by + rnd(140), 11)) & "00000" & std_logic_vector(to_unsigned(by, 11)) &
                "00000" & std_logic_vector(to_unsigned(bx + rnd(130), 11)) & "00000" & std_logic_vector(to_unsigned(bx, 11));
      end if;
      if rnd(100) < BOX_PCT then
        t.box := '1'; t.diag := rv(1)(0);
      end if;
      tris(k) <= t;
    end loop;
    tris_ok <= true;
    wait for 20 ns;
    wait until rising_edge(clk);
    rst <= '0';
    wait;
  end process p_gen;

  g_u : for u in 0 to 1 generate
    signal start, busy, qok, trv, trr, hold, swap : std_logic := '0';
    signal k : natural := 0;
    signal gap : natural := 0;
    signal cur : t_tri;
    signal po, pdx, pdy : std_logic_vector(415 downto 0);
    signal mx, my, trx, try : std_logic_vector(10 downto 0);
    signal trm : std_logic_vector(7 downto 0);
    signal fs : std_logic;
    signal twc, thc : std_logic_vector(3 downto 0);
  begin
    cur <= tris(k mod N);
    start <= '1' when rst = '0' and k < N and gap = 0 and (busy = '0' or qok = '1') else '0';

    u_dda : entity work.gs_tri_dda
      generic map (PIPE => true, SU_FAST => u = 1 and SU_FAST_B, COV2 => u = 1 and COV2_B, SPAN => u = 1 and SPAN_B)
      port map (
        clk => clk, rst => rst, i_start => start, i_scissor => cur.sc, i_xyoffset => OFS, i_scanmsk => "00",
        i_iip => cur.iip, i_fst => cur.fst, i_tw => cur.tw, i_th => cur.th,
        i_xyz0 => cur.xyz0, i_xyz1 => cur.xyz1, i_xyz2 => cur.xyz2, i_rgba0 => cur.c0, i_rgba1 => cur.c1,
        i_rgba2 => cur.c2, i_st0 => cur.st0, i_st1 => cur.st1, i_st2 => cur.st2, i_q0 => cur.q0, i_q1 => cur.q1,
        i_q2 => cur.q2, i_uv0 => cur.uv0, i_uv1 => cur.uv1, i_uv2 => cur.uv2,
        o_busy => busy, o_done => open, o_valid => open, i_ready => '1', o_x => open, o_y => open,
        o_rgba => open, o_z => open, o_tq_ready => open, i_tq_valid => '0', i_tq_x => (others => '0'),
        i_tq_y => (others => '0'), o_tq_valid => open, o_u => open, o_v => open, o_s => open, o_t => open,
        o_sf => open, o_tf => open, o_ev_starve => open, o_ev_step => open, o_ev_rec => open,
        i_tile => '1', i_box => cur.box, i_diag => cur.diag, o_tr_valid => trv, i_tr_ready => trr,
        o_tr_x => trx, o_tr_y => try, o_tr_mask => trm,
        o_pl_o => po, o_pl_dx => pdx, o_pl_dy => pdy, o_minx => mx, o_miny => my,
        o_fst => fs, o_twc => twc, o_thc => thc, i_hold => hold, o_swap => swap, o_qok => qok);

    p_drv : process (clk)
      variable s1 : positive := 100 + u;
      variable s2 : positive := 7;
      variable r : real;
      variable idle : natural := 0;
      variable nr : natural := 0;
      variable all_v : std_logic_vector(3 * 416 + 22 + 9 + 30 - 1 downto 0);
      variable h : std_logic_vector(63 downto 0);
    begin
      if rising_edge(clk) and rst = '0' then
        n_clk(u) <= n_clk(u) + 1;
        uniform(s1, s2, r);
        if integer(floor(r * 100.0)) < RDY_PCT then trr <= '1'; else trr <= '0'; end if;
        uniform(s1, s2, r);
        if integer(floor(r * 100.0)) < HOLD_PCT then hold <= '1'; else hold <= '0'; end if;
        if gap /= 0 then gap <= gap - 1; end if;
        if start = '1' then
          k <= k + 1;
          uniform(s1, s2, r);
          gap <= integer(floor(r * real(GAP + 1)));
        end if;
        if trv = '1' and trr = '1' then
          all_v := po & pdx & pdy & mx & my & fs & twc & thc & trx & try & trm;
          h := (others => '0');
          for i in 0 to all_v'length / 64 - 1 loop
            h := (h(62 downto 0) & h(63)) xor all_v(64 * i + 63 downto 64 * i);
          end loop;
          h := h xor std_logic_vector(resize(unsigned(all_v(all_v'high downto all_v'length / 64 * 64)), 64));
          if nr < MAXR then
            lists.put(u, nr, h);
          end if;
          nr := nr + 1;
          n_rec(u) <= nr;
        end if;
        -- the end: all triangles are in, and the unit is idle for 2000 clocks
        if k = N and busy = '0' then idle := idle + 1; else idle := 0; end if;
        if idle = 2000 then fin(u) <= '1'; end if;
        assert n_clk(u) < 400000000 report "gs_tri_dda_pipe_tb: time limit" severity failure;
      end if;
    end process p_drv;
  end generate g_u;

  p_end : process
    variable errs : natural := 0;
  begin
    wait until fin = "11";
    if n_rec(0) /= n_rec(1) then
      report "gs_tri_dda_pipe_tb: records " & integer'image(n_rec(0)) & " and " & integer'image(n_rec(1)) severity error;
      errs := errs + 1;
    end if;
    for i in 0 to n_rec(0) - 1 loop
      exit when i >= n_rec(1) or i >= MAXR;
      if lists.get(0, i) /= lists.get(1, i) then
        errs := errs + 1;
        if errs <= 5 then
          report "gs_tri_dda_pipe_tb: record " & integer'image(i) & " differs" severity error;
        end if;
      end if;
    end loop;
    report "gs_tri_dda_pipe_tb: " & integer'image(N) & " triangles, " & integer'image(n_rec(0)) & " records, " &
      integer'image(errs) & " errors, clocks A " & integer'image(n_clk(0)) & ", B " & integer'image(n_clk(1));
    assert errs = 0 report "gs_tri_dda_pipe_tb: FAIL" severity failure;
    report "gs_tri_dda_pipe_tb: PASS";
    wait;
  end process p_end;
end architecture sim;
