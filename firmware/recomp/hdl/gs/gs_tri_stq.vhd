-------------------------------------------------------------------------------
-- Title      : GS texture coordinates of a triangle pixel: S, T, Q or U, V (PLAN M5f)
-- File       : gs_tri_stq.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Gives the texture coordinate for a pixel of a textured TRIANGLE. The unit does not scan
-- the triangle. The caller gives the pixel position (x, y) of each pixel that a rasterizer
-- (gs_tri_iip) draws. The rules are the rules of the CPU GS of ps2-native-recomp
-- (runtime/src/gs/raster.cpp: triangle, attr_of, lerp3, shade). The unit does the float
-- steps of the CPU GS with the pipelined units of K56 (fp32_mul, fp32_add, fp32_div,
-- fp32_to_int). These units give the same bits as the SSE instructions of the PC.
-- The library has no FMA instruction (objdump of raster.cpp.o).
-- Float steps of one pixel (the vertex order is the order of the primitive):
--   x0 .. y2 = (X - OFX) / 16 and (Y - OFY) / 16     (exact in float)
--   area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
--   inv  = 1.0f / area                               (one divide for each triangle)
--   e0 = (x1 - px) * (y2 - py) - (x2 - px) * (y1 - py)
--   e1 = (x2 - px) * (y0 - py) - (x0 - px) * (y2 - py)
--   (each product and each difference of the area, e0 and e1 rounds to nearest even)
--   w0 = e0 * inv,  w1 = e1 * inv,  w2 = (1.0f - w0) - w1
--   s = (a.s * w0 + b.s * w1) + c.s * w2      (each operation rounds to nearest even)
--   t, q the same
--   FST = 1: a.s = float(U), a.t = float(V), a.q = 1.0f. The texel coordinate is
--            floor(s / 16). The unit gives floor(s) and floor(t) as 16-bit integers (the 12.4
--            form of the UV register, as gs_sprite_uv). gs_tex takes the bits 15..4.
--   FST = 0: q' = q if q is not 0 (also -0), else 1.0f. The unit gives RN(s / q') and
--            RN(t / q') as IEEE single floats. gs_tex does the exact product with 2^TW
--            and 2^TH and the floor.
-- Edge values (float rule of K48a, no box limit): a difference such as x1 - px is an integer
-- in the unit 1/16 pixel with a size of at most 17 bits. Thus its float is exact. The unit makes the
-- float of each difference, then the products with fp32_mul and the differences of the
-- products with fp32_add. These are the float steps of the CPU GS for all 16-bit positions.
-- The values of the unit are 16 times (positions) and 256 times (products, e0, e1, area) the
-- values of the CPU GS. The factors are powers of two and no value is denormal, thus each
-- rounding is the same. inv = 1.0f / (256 x area) is 2^-8 times the inv of the CPU GS, thus
-- w0 = e0 x inv is equal to the w0 of the CPU GS. The signs of zero are the same too.
-- The area goes through the same pipeline as a pixel: the area is the edge value e0 at
-- the position of vertex 0. In the clock after i_start, the pipeline takes vertex 0
-- in place of the pixel position. A tag bit goes with it through the pipeline. Thus a
-- second i_start can come at any time, also before the setup of the first one ends.
-- Pipeline (all stages work in each clock, no back pressure, no clock enable):
--   3 clocks   vertex minus position (integer), sign and size, float of the difference (exact)
--   9 clocks   the 4 products of the differences (fp32_mul)
--   10 clocks  e0 and e1: the differences of the products (fp32_add)
--   9 clocks   w0 = e0 * inv and w1 = e1 * inv
--   20 clocks  w2 = (1.0f - w0) - w1 (two dependent subtractions). In parallel: 9 + 10 clocks for the
--              products a * w0, b * w1 and their sum, with a delay of 10 clocks for the sum.
--   9 clocks   c * w2
--   10 clocks  (a * w0 + b * w1) + c * w2
--   1 clock    q' = q (1.0f if q is zero)
--   33 clocks  fp32_div (STQ). In FST mode, fp32_to_int (floor) runs at the same time and a delay line
--              equalises the latency.
--   1 clock    output register
-- Interface:
--   i_start (pulse) with the vertices. The unit keeps a copy. o_ready goes to '0' in the
--   clock after i_start and to '1' after the setup (about 57 clocks: the area through the pipeline
--   of the edge values, 22 clocks, then fp32_div for inv). If i_start comes again during the setup,
--   o_ready goes to '1' after the setup of the last i_start. Do not send a pixel while o_ready is
--   '0'. Do not send i_start while pixels are in the pipeline.
--   i_valid, i_x, i_y: one pixel in each clock. No back pressure.
--   o_valid: the result of a pixel, 105 clocks (FAST: 78) after the clock edge that took the pixel (LATENCY).
--   o_u, o_v (FST = 1) and o_s, o_t (FST = 0). The other pair is 0.
--   o_sf, o_tf (FST = 1 only, else 0): the float values RN(s) and RN(t) before the division by 16. The
--   bilinear filter (gs_texlin_addr with i_fstf = 1) needs them, because the fraction below 1/16 counts.
-- Inputs: i_xyoffset (OFX bits 15..0, OFY bits 47..32), i_xy0 .. i_xy2 (X bits 15..0, Y bits
--   31..16, 12.4 fixed point), i_st0 .. i_st2 (S bits 31..0, T bits 63..32), i_q0 .. i_q2 (Q
--   of each vertex, the RGBAQ bits 63..32), i_uv0 .. i_uv2 (U bits 13..0, V bits 29..16).
-- Limits (the CPU GS is not defined or the unit does not copy it):
--   - No limit for the box: all 16-bit vertex positions and all pixel positions 0 to 2047.
--   - Denormal numbers are real values (as in the SSE unit of the PC). An infinity or NaN
--     input gives the NaN and infinity results of the SSE unit.
--   - FST = 1: the 16-bit result is the low part of floor(s).
--   - Synthesis (KNOWLEDGE K48c): about 16700 LUT, 14500 FF, 30 DSP, meets 4.0 ns in Vivado OOC.
--   - The reset clears only the valid flags of the unit. Do not reset while pixels are in the pipeline.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Delay line without reset (a shift register: the synthesis uses SRL cells)
entity stq_dly is
  generic (
    W : natural := 32;
    N : natural := 8
  );
  port (
    clk : in  std_logic;
    i_d : in  std_logic_vector(W - 1 downto 0);
    o_d : out std_logic_vector(W - 1 downto 0)
  );
end entity stq_dly;

architecture rtl of stq_dly is
  type arr_t is array (1 to N) of std_logic_vector(W - 1 downto 0);
  signal sr : arr_t := (others => (others => '0'));
begin
  process (clk)
  begin
    if rising_edge(clk) then
      sr(1) <= i_d;
      for k in 2 to N loop
        sr(k) <= sr(k - 1);
      end loop;
    end if;
  end process;
  o_d <= sr(N);
end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity gs_tri_stq is
  generic (
    FAST : boolean := false    -- true: the FAST variants of the fp32 units (fewer stages)
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_fst      : in  std_logic;                      -- PRIM bit 8
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_xy0      : in  std_logic_vector(31 downto 0);  -- Y << 16 | X
    i_xy1      : in  std_logic_vector(31 downto 0);
    i_xy2      : in  std_logic_vector(31 downto 0);
    i_st0      : in  std_logic_vector(63 downto 0);
    i_st1      : in  std_logic_vector(63 downto 0);
    i_st2      : in  std_logic_vector(63 downto 0);
    i_q0       : in  std_logic_vector(31 downto 0);
    i_q1       : in  std_logic_vector(31 downto 0);
    i_q2       : in  std_logic_vector(31 downto 0);
    i_uv0      : in  std_logic_vector(31 downto 0);
    i_uv1      : in  std_logic_vector(31 downto 0);
    i_uv2      : in  std_logic_vector(31 downto 0);
    o_ready    : out std_logic;
    -- pixel in
    i_valid    : in  std_logic;
    i_x        : in  std_logic_vector(10 downto 0);
    i_y        : in  std_logic_vector(10 downto 0);
    -- result
    o_valid    : out std_logic;
    o_u        : out std_logic_vector(15 downto 0);
    o_v        : out std_logic_vector(15 downto 0);
    o_s        : out std_logic_vector(31 downto 0);
    o_t        : out std_logic_vector(31 downto 0);
    o_sf       : out std_logic_vector(31 downto 0);   -- FST = 1: float s, else 0
    o_tf       : out std_logic_vector(31 downto 0)    -- FST = 1: float t, else 0
  );
end entity gs_tri_stq;

architecture rtl of gs_tri_stq is
  -- latencies of the fp32 units (FAST or not)
  constant LAT_ADD : positive := fp32_cycles(0, FAST);
  constant LAT_MUL : positive := fp32_cycles(1, FAST);
  constant LAT_DIV : positive := fp32_cycles(2, FAST);
  constant LAT_FI  : positive := fp32_cycles(3, FAST);
  constant LAT_TI  : positive := fp32_cycles(4, FAST);

  constant F_ZERO : fp32_t := (others => '0');
  constant F_ONE  : fp32_t := x"3F800000";

  -- Register stages from i_valid to o_valid: 3 + 9 + 10 + 9 + 10 + 10 + 9 + 10 + 1 + 33 + 1 = 105 (FAST: 78)
  -- (see the header). The testbench counts one more, because it counts the clock edge that takes the pixel.
  constant LATENCY : natural := 3 + LAT_MUL + LAT_ADD + LAT_MUL + LAT_ADD + LAT_ADD + LAT_MUL + LAT_ADD + 1 + LAT_DIV + 1;

  type f3_t  is array (0 to 2) of fp32_t;
  type f4_t  is array (0 to 3) of fp32_t;
  type k3_t  is array (0 to 2) of signed(17 downto 0);
  type sub_t is array (0 to 2) of signed(18 downto 0);
  type mag_t is array (0 to 2) of unsigned(17 downto 0);

  -- copy of the inputs
  signal r_fst   : std_logic := '0';
  signal r_kx    : k3_t := (others => (others => '0'));    -- X - OFX, 1/16 pixel
  signal r_ky    : k3_t := (others => (others => '0'));
  signal r_s     : f3_t := (others => F_ZERO);
  signal r_t     : f3_t := (others => F_ZERO);
  signal r_q     : f3_t := (others => F_ZERO);
  signal inv_a   : fp32_t := F_ZERO;                       -- 1.0f / (area * 256)
  signal ready   : std_logic := '0';

  -- setup: the area (edge value e0 at vertex 0), inverse
  signal s1       : std_logic := '0';
  signal n_set    : natural range 0 to 63 := 0;            -- setups in progress (i_start without inv)
  signal a_go     : std_logic;
  signal a_zero   : std_logic_vector(0 downto 0);          -- the area is 0 (at the input of the divider)
  signal z_d      : std_logic_vector(0 downto 0);          -- the same at the output of the divider
  signal dv_a_ov  : std_logic;
  signal dv_a_res : fp32_t;

  -- pixel pipeline: differences (integers), sign and size, floats, products, edge values
  signal vA, vB, vC : std_logic := '0';
  signal tA, tB     : std_logic := '0';                    -- tag: the position is vertex 0 (area)
  signal tC, t_e    : std_logic_vector(0 downto 0) := "0";
  signal d2x, d2y : sub_t := (others => (others => '0'));
  signal sx, sy   : std_logic_vector(0 to 2) := (others => '0');
  signal mx, my   : mag_t := (others => (others => '0'));
  signal fdx, fdy : f3_t := (others => F_ZERO);
  signal m4       : f4_t;
  signal m_ov     : std_logic;

  signal fe0, fe1       : fp32_t;
  signal e_ov           : std_logic;
  signal fe_ov          : std_logic;
  signal w0, w1         : fp32_t;
  signal w_ov           : std_logic;
  signal t1             : fp32_t;
  signal t1_ov          : std_logic;
  signal w1_d           : fp32_t;
  signal w2             : fp32_t;
  signal w2_ov          : std_logic;

  -- products with w0, w1 (at w_ov + 9) and with w2 (at w2_ov + 9)
  signal pq01_ov        : std_logic;
  signal p0s, p1s, p0t, p1t, p0q, p1q : fp32_t;
  signal p2s, p2t, p2q  : fp32_t;
  signal p2_ov          : std_logic;
  signal ps01, pt01, pq01 : fp32_t;
  signal ps01_ov        : std_logic;
  signal ps01_d, pt01_d, pq01_d : fp32_t;
  signal tot_s, tot_t, tot_q : fp32_t;
  signal tot_ov         : std_logic;

  -- division and floor
  signal q_eff          : fp32_t := F_ONE;
  signal da_s, da_t     : fp32_t := F_ZERO;
  signal dv_in          : std_logic := '0';
  signal dv_s, dv_t     : fp32_t;
  signal dv_ov          : std_logic;
  signal ti_u, ti_v     : fp32_t;
  signal ti_ov          : std_logic;
  signal ti_u_d, ti_v_d : fp32_t;
  signal sf_d, tf_d     : fp32_t;

  signal ov             : std_logic := '0';
  signal ou, ovr        : std_logic_vector(15 downto 0) := (others => '0');
  signal os, ot         : fp32_t := (others => '0');
  signal osf, otf       : fp32_t := (others => '0');

  -- float of a 14-bit unsigned integer (exact), constant loop bounds
  function f_u14(v : std_logic_vector(13 downto 0)) return fp32_t is
    variable p  : integer range 0 to 13 := 0;
    variable nz : boolean := false;
    variable m  : unsigned(23 downto 0);
  begin
    for k in 0 to 13 loop
      if v(k) = '1' then
        p  := k;
        nz := true;
      end if;
    end loop;
    if not nz then
      return F_ZERO;
    end if;
    m := shift_left(resize(unsigned(v), 24), 23 - p);
    return '0' & std_logic_vector(to_unsigned(127 + p, 8)) & std_logic_vector(m(22 downto 0));
  end function;

  -- float of a sign and an 18-bit size (exact), constant loop bounds. The size 0 gives +0.
  function f_sm18(sg : std_logic; v : unsigned(17 downto 0)) return fp32_t is
    variable p  : integer range 0 to 17 := 0;
    variable nz : boolean := false;
    variable m  : unsigned(23 downto 0);
  begin
    for k in 0 to 17 loop
      if v(k) = '1' then
        p  := k;
        nz := true;
      end if;
    end loop;
    if not nz then
      return F_ZERO;
    end if;
    m := shift_left(resize(v, 24), 23 - p);
    return sg & std_logic_vector(to_unsigned(127 + p, 8)) & std_logic_vector(m(22 downto 0));
  end function;

  -- (vertex - offset) as a signed value with 4 bits of fraction
  function rel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return signed is
  begin
    return signed(resize(unsigned(v), 18)) - signed(resize(unsigned(o), 18));
  end function;

begin

  o_ready <= ready;
  o_valid <= ov;
  o_u     <= ou;
  o_v     <= ovr;
  o_s     <= os;
  o_t     <= ot;
  o_sf    <= osf;
  o_tf    <= otf;

  ---------------------------------------------------------------------------
  -- Setup: copy (clock 0). In the clock s1 the pixel pipeline takes vertex 0 (see below).
  -- 22 clocks later, e0 is the area (tag t_e). Then inv = 1.0f / area.
  ---------------------------------------------------------------------------
  process (clk)
    variable n : natural range 0 to 63;
  begin
    if rising_edge(clk) then
      s1 <= i_start;
      if i_start = '1' then
        r_fst   <= i_fst;
        r_kx(0) <= rel(i_xy0(15 downto 0), i_xyoffset(15 downto 0));
        r_kx(1) <= rel(i_xy1(15 downto 0), i_xyoffset(15 downto 0));
        r_kx(2) <= rel(i_xy2(15 downto 0), i_xyoffset(15 downto 0));
        r_ky(0) <= rel(i_xy0(31 downto 16), i_xyoffset(47 downto 32));
        r_ky(1) <= rel(i_xy1(31 downto 16), i_xyoffset(47 downto 32));
        r_ky(2) <= rel(i_xy2(31 downto 16), i_xyoffset(47 downto 32));
        if i_fst = '1' then
          r_s(0) <= f_u14(i_uv0(13 downto 0));  r_t(0) <= f_u14(i_uv0(29 downto 16));
          r_s(1) <= f_u14(i_uv1(13 downto 0));  r_t(1) <= f_u14(i_uv1(29 downto 16));
          r_s(2) <= f_u14(i_uv2(13 downto 0));  r_t(2) <= f_u14(i_uv2(29 downto 16));
          r_q    <= (others => F_ONE);
        else
          r_s(0) <= i_st0(31 downto 0);  r_t(0) <= i_st0(63 downto 32);
          r_s(1) <= i_st1(31 downto 0);  r_t(1) <= i_st1(63 downto 32);
          r_s(2) <= i_st2(31 downto 0);  r_t(2) <= i_st2(63 downto 32);
          r_q(0) <= i_q0;  r_q(1) <= i_q1;  r_q(2) <= i_q2;
        end if;
      end if;
      -- n_set counts the setups in progress. o_ready goes to '1' at the end of the last setup.
      n := n_set;
      if i_start = '1' then
        n := n + 1;
        ready <= '0';
      end if;
      -- The CPU GS draws nothing if the area is 0 (+0 or -0). Then inv = 0.
      if dv_a_ov = '1' then
        if z_d(0) = '1' then
          inv_a <= F_ZERO;
        else
          inv_a <= dv_a_res;
        end if;
      end if;
      if dv_a_ov = '1' and n > 0 then
        n := n - 1;
        if n = 0 then
          ready <= '1';
        end if;
      end if;
      n_set <= n;
      if rst = '1' then
        s1    <= '0';
        n_set <= 0;
        ready <= '0';
      end if;
    end if;
  end process;

  -- the edge result with the tag is the area, the others are pixels
  a_go  <= e_ov and t_e(0);
  fe_ov <= e_ov and not t_e(0);
  a_zero(0) <= '1' when fp32_is_zero(fe0) else '0';

  u_zd : entity work.stq_dly
    generic map (W => 1, N => LAT_DIV)
    port map (clk => clk, i_d => a_zero, o_d => z_d);

  u_div_inv : entity work.fp32_div generic map (FAST => FAST)
    port map (clk => clk, i_valid => a_go, i_a => F_ONE, i_b => fe0,
              o_valid => dv_a_ov, o_res => dv_a_res);

  ---------------------------------------------------------------------------
  -- Pixel pipeline: vertex minus position (integer, 1/16 pixel), sign and size, float (exact)
  -- In the clock s1 the position is vertex 0: then e0 is the area of the triangle.
  ---------------------------------------------------------------------------
  process (clk)
    variable px, py : signed(18 downto 0);
  begin
    if rising_edge(clk) then
      vA <= i_valid or s1;
      vB <= vA;
      vC <= vB;
      tA <= s1;
      tB <= tA;
      tC(0) <= tB;
      if s1 = '1' then
        px := resize(r_kx(0), 19);
        py := resize(r_ky(0), 19);
      else
        px := shift_left(signed(resize(unsigned(i_x), 19)), 4);
        py := shift_left(signed(resize(unsigned(i_y), 19)), 4);
      end if;
      for k in 0 to 2 loop
        d2x(k) <= resize(r_kx(k), 19) - px;
        d2y(k) <= resize(r_ky(k), 19) - py;
        sx(k)  <= d2x(k)(18);
        sy(k)  <= d2y(k)(18);
        mx(k)  <= resize(unsigned(abs(d2x(k))), 18);
        my(k)  <= resize(unsigned(abs(d2y(k))), 18);
        fdx(k) <= f_sm18(sx(k), mx(k));
        fdy(k) <= f_sm18(sy(k), my(k));
      end loop;
      if rst = '1' then
        vA <= '0'; vB <= '0'; vC <= '0';
        tA <= '0'; tB <= '0'; tC <= "0";
      end if;
    end if;
  end process;

  -- the tag waits for the products and the differences (the latency of fp32_mul and fp32_add)
  u_tag : entity work.stq_dly
    generic map (W => 1, N => LAT_MUL + LAT_ADD)
    port map (clk => clk, i_d => tC, o_d => t_e);

  -- products of the differences, each rounds to nearest even (RN24)
  u_m0 : entity work.fp32_mul generic map (FAST => FAST)       -- (x1 - px) * (y2 - py)
    port map (clk => clk, i_valid => vC, i_a => fdx(1), i_b => fdy(2), o_valid => m_ov, o_res => m4(0));
  u_m1 : entity work.fp32_mul generic map (FAST => FAST)       -- (x2 - px) * (y1 - py)
    port map (clk => clk, i_valid => vC, i_a => fdx(2), i_b => fdy(1), o_valid => open, o_res => m4(1));
  u_m2 : entity work.fp32_mul generic map (FAST => FAST)       -- (x2 - px) * (y0 - py)
    port map (clk => clk, i_valid => vC, i_a => fdx(2), i_b => fdy(0), o_valid => open, o_res => m4(2));
  u_m3 : entity work.fp32_mul generic map (FAST => FAST)       -- (x0 - px) * (y2 - py)
    port map (clk => clk, i_valid => vC, i_a => fdx(0), i_b => fdy(2), o_valid => open, o_res => m4(3));

  -- e0 = m0 - m1, e1 = m2 - m3 (RN24 of the difference of the rounded products)
  u_e0 : entity work.fp32_add generic map (FAST => FAST)
    port map (clk => clk, i_valid => m_ov, i_a => m4(0), i_b => m4(1), i_sub => '1', o_valid => e_ov, o_res => fe0);
  u_e1 : entity work.fp32_add generic map (FAST => FAST)
    port map (clk => clk, i_valid => m_ov, i_a => m4(2), i_b => m4(3), i_sub => '1', o_valid => open, o_res => fe1);

  -- w0 = e0 * inv, w1 = e1 * inv
  u_w0 : entity work.fp32_mul generic map (FAST => FAST)
    port map (clk => clk, i_valid => fe_ov, i_a => fe0, i_b => inv_a, o_valid => w_ov, o_res => w0);
  u_w1 : entity work.fp32_mul generic map (FAST => FAST)
    port map (clk => clk, i_valid => fe_ov, i_a => fe1, i_b => inv_a, o_valid => open, o_res => w1);

  -- w2 = (1.0f - w0) - w1
  u_t1 : entity work.fp32_add generic map (FAST => FAST)
    port map (clk => clk, i_valid => w_ov, i_a => F_ONE, i_b => w0, i_sub => '1',
              o_valid => t1_ov, o_res => t1);
  u_w1d : entity work.stq_dly
    generic map (W => 32, N => LAT_ADD)
    port map (clk => clk, i_d => w1, o_d => w1_d);
  u_w2 : entity work.fp32_add generic map (FAST => FAST)
    port map (clk => clk, i_valid => t1_ov, i_a => t1, i_b => w1_d, i_sub => '1',
              o_valid => w2_ov, o_res => w2);

  -- attribute * weight: the products of w0 and w1 start at w_ov, the products of w2 at w2_ov
  u_p0s : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w_ov, i_a => r_s(0), i_b => w0, o_valid => pq01_ov, o_res => p0s);
  u_p1s : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w_ov, i_a => r_s(1), i_b => w1, o_valid => open, o_res => p1s);
  u_p0t : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w_ov, i_a => r_t(0), i_b => w0, o_valid => open, o_res => p0t);
  u_p1t : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w_ov, i_a => r_t(1), i_b => w1, o_valid => open, o_res => p1t);
  u_p0q : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w_ov, i_a => r_q(0), i_b => w0, o_valid => open, o_res => p0q);
  u_p1q : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w_ov, i_a => r_q(1), i_b => w1, o_valid => open, o_res => p1q);
  u_p2s : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w2_ov, i_a => r_s(2), i_b => w2, o_valid => p2_ov, o_res => p2s);
  u_p2t : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w2_ov, i_a => r_t(2), i_b => w2, o_valid => open, o_res => p2t);
  u_p2q : entity work.fp32_mul generic map (FAST => FAST) port map (clk => clk, i_valid => w2_ov, i_a => r_q(2), i_b => w2, o_valid => open, o_res => p2q);

  -- (p0 + p1)
  u_a01s : entity work.fp32_add generic map (FAST => FAST) port map (clk => clk, i_valid => pq01_ov, i_a => p0s, i_b => p1s, i_sub => '0', o_valid => ps01_ov, o_res => ps01);
  u_a01t : entity work.fp32_add generic map (FAST => FAST) port map (clk => clk, i_valid => pq01_ov, i_a => p0t, i_b => p1t, i_sub => '0', o_valid => open, o_res => pt01);
  u_a01q : entity work.fp32_add generic map (FAST => FAST) port map (clk => clk, i_valid => pq01_ov, i_a => p0q, i_b => p1q, i_sub => '0', o_valid => open, o_res => pq01);

  -- The sum (p0 + p1) is ready 10 clocks before the products of w2. The sum waits 10 clocks (adder latency).
  u_d01s : entity work.stq_dly generic map (W => 32, N => LAT_ADD) port map (clk => clk, i_d => ps01, o_d => ps01_d);
  u_d01t : entity work.stq_dly generic map (W => 32, N => LAT_ADD) port map (clk => clk, i_d => pt01, o_d => pt01_d);
  u_d01q : entity work.stq_dly generic map (W => 32, N => LAT_ADD) port map (clk => clk, i_d => pq01, o_d => pq01_d);

  u_as : entity work.fp32_add generic map (FAST => FAST) port map (clk => clk, i_valid => p2_ov, i_a => ps01_d, i_b => p2s, i_sub => '0', o_valid => tot_ov, o_res => tot_s);
  u_at : entity work.fp32_add generic map (FAST => FAST) port map (clk => clk, i_valid => p2_ov, i_a => pt01_d, i_b => p2t, i_sub => '0', o_valid => open, o_res => tot_t);
  u_aq : entity work.fp32_add generic map (FAST => FAST) port map (clk => clk, i_valid => p2_ov, i_a => pq01_d, i_b => p2q, i_sub => '0', o_valid => open, o_res => tot_q);

  ---------------------------------------------------------------------------
  -- q' = q (1.0f if q is zero), divisions, floor
  ---------------------------------------------------------------------------
  process (clk)
  begin
    if rising_edge(clk) then
      dv_in <= tot_ov;
      da_s  <= tot_s;
      da_t  <= tot_t;
      if fp32_is_zero(tot_q) then
        q_eff <= F_ONE;
      else
        q_eff <= tot_q;
      end if;
    end if;
  end process;

  u_dvs : entity work.fp32_div generic map (FAST => FAST)
    port map (clk => clk, i_valid => dv_in, i_a => da_s, i_b => q_eff, o_valid => dv_ov, o_res => dv_s);
  u_dvt : entity work.fp32_div generic map (FAST => FAST)
    port map (clk => clk, i_valid => dv_in, i_a => da_t, i_b => q_eff, o_valid => open, o_res => dv_t);

  -- FST: floor(s) and floor(t) as 32-bit integers (the low 16 bits go out)
  u_tis : entity work.fp32_to_int generic map (FAST => FAST)
    port map (clk => clk, i_valid => tot_ov, i_a => tot_s, i_floor => '1', o_valid => ti_ov, o_res => ti_u);
  u_tit : entity work.fp32_to_int generic map (FAST => FAST)
    port map (clk => clk, i_valid => tot_ov, i_a => tot_t, i_floor => '1', o_valid => open, o_res => ti_v);
  -- The divider has the latency LAT_DIV after one input register: the floor results wait.
  u_dfs : entity work.stq_dly generic map (W => 16, N => LAT_DIV + 1 - LAT_TI)
    port map (clk => clk, i_d => ti_u(15 downto 0), o_d => ti_u_d(15 downto 0));
  u_dft : entity work.stq_dly generic map (W => 16, N => LAT_DIV + 1 - LAT_TI)
    port map (clk => clk, i_d => ti_v(15 downto 0), o_d => ti_v_d(15 downto 0));
  ti_u_d(31 downto 16) <= (others => '0');
  ti_v_d(31 downto 16) <= (others => '0');
  -- The floats s and t (FST) wait for the same time.
  u_dsf : entity work.stq_dly generic map (W => 32, N => LAT_DIV + 1)
    port map (clk => clk, i_d => tot_s, o_d => sf_d);
  u_dtf : entity work.stq_dly generic map (W => 32, N => LAT_DIV + 1)
    port map (clk => clk, i_d => tot_t, o_d => tf_d);

  process (clk)
  begin
    if rising_edge(clk) then
      ov <= dv_ov;
      if dv_ov = '1' then
        if r_fst = '1' then
          ou  <= ti_u_d(15 downto 0);
          ovr <= ti_v_d(15 downto 0);
          os  <= (others => '0');
          ot  <= (others => '0');
          osf <= sf_d;
          otf <= tf_d;
        else
          ou  <= (others => '0');
          ovr <= (others => '0');
          os  <= dv_s;
          ot  <= dv_t;
          osf <= (others => '0');
          otf <= (others => '0');
        end if;
      end if;
      if rst = '1' then
        ov <= '0';
      end if;
    end if;
  end process;

end architecture rtl;
