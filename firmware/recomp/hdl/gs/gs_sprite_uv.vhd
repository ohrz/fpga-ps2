-------------------------------------------------------------------------------
-- Title      : GS sprite texture coordinates, float steps with the fp32 units (PLAN M5)
-- File       : gs_sprite_uv.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Gives the texture coordinate of each pixel of a textured SPRITE. The unit has the
-- pixel order and the handshake of gs_sprite. It does not draw: it gives x, y and the
-- coordinate in the form that gs_tex takes. The rules are the rules of the CPU GS of
-- ps2-native-recomp (runtime/src/gs/raster.cpp: sprite, attr_of, shade).
-- The CPU GS does these float steps for each pixel (x, y) of a sprite. The library has no
-- FMA instruction (objdump of raster.cpp.o). The unit does each step with the units of K56
-- (fp32_from_int, fp32_div, fp32_mul, fp32_add, fp32_to_int). They give the same bits as the
-- SSE instructions of the PC.
--   x0, x1, y0, y1 = (X - OFX) / 16 and (Y - OFY) / 16 (exact in float)
--   dx = x1 - x0 and dy = y1 - y0 (exact)
--   tx = dx /= 0 ? RN((x - x0) / dx) : 0          (x is the integer pixel)
--   ty = dy /= 0 ? RN((y - y0) / dy) : 0
--   FST = 1: a.s = float(U0), b.s = float(U1), a.t = float(V0), b.t = float(V1)
--   FST = 0: a.s = S0, b.s = S1, a.t = T0, b.t = T1
--   s = RN(a.s + RN(RN(b.s - a.s) * tx))
--   t = RN(a.t + RN(RN(b.t - a.t) * ty))
--   FST = 1: the texel coordinate is floor(s / 16) and floor(t / 16). The division by 16
--            is exact. The unit gives floor(s) and floor(t) as 16-bit integers (the
--            12.4 form of the UV register). gs_tex takes the bits 15..4.
--            The unit also gives s and t as IEEE single floats (o_sf, o_tf). The bilinear filter needs the
--            fraction below 1/16 (gs_texlin_addr with i_fstf = 1).
--   FST = 0: q = Q1 (the Q of the second vertex), 1.0 if Q1 is zero (also -0).
--            The unit gives RN(s / q) and RN(t / q) as IEEE single floats.
--            gs_tex does the exact product with 2^TW and 2^TH and the floor. Thus the
--            division by Q is in this unit and gs_tex gets S/Q and T/Q.
-- Pixels: x from max(SCAX0, ceil(left)) to min(SCAX1, ceil(right) - 1), y the same.
-- The origin of tx and ty is the vertex 0 (x0, y0), not the first pixel.
-- If dx or dy is 0, the sprite has no pixel (ceil(left) > ceil(right) - 1). Thus the chain does not run
-- and there is no division by 0.
-- SCANMSK 2 removes the even lines, SCANMSK 3 removes the odd lines.
-- Method (K43): s depends only on x and t depends only on y (see sprite() in raster.cpp), and q is
-- one value for the sprite. Thus the unit does not repeat the float steps for each pixel. It makes
-- two tables of the sprite, one for each axis, and reads them for each pixel:
--   table X: for each x of the sprite, the word of s (FST: floor(s) and s, STQ: s / q)
--   table Y: the same for each y with t
-- Both tables are RAM with 2048 words of 48 bits (block RAM). One chain of the fp32 units fills
-- them, one entry in each clock: first all x, then all y. The chain has one divider for tx, one
-- multiplier, one adder and, for STQ, one divider for the division by q. The units in the setup
-- (dx, dy, b - a) are 2 more units that work only at the start.
-- Time for a sprite: about 20 clocks (setup) + 61 (FST) or 90 (STQ) clocks (chain) + width + height
-- (one entry in each clock), then one pixel in each clock.
-- Inputs (kept at the start pulse):
--   i_fst      PRIM bit 8
--   i_scissor, i_xyoffset, i_scanmsk, i_xyz0, i_xyz1: as in gs_sprite
--   i_uv0, i_uv1   UV register of vertex 0 and 1 (U bits 13..0, V bits 29..16)
--   i_st0, i_st1   ST register of vertex 0 and 1 (S bits 31..0, T bits 63..32)
--   i_rgbaq        RGBAQ of vertex 1 (Q in bits 63..32)
-- Outputs: one pixel in each clock with o_valid and i_ready. The unit stops all
-- stages if o_valid = 1 and i_ready = 0. o_u, o_v are for FST = 1 and o_s, o_t are
-- for FST = 0. The other pair is 0. o_sf and o_tf are the floats s and t for FST = 1 (0 for FST = 0).
-- o_done is a pulse of 1 clock after the last pixel.
-- Stages of the pixel stream: pixel counter, position register, table read, output register.
-- Limits (the CPU GS is not defined or the unit does not copy it):
--   - Denormal numbers are real values (as in the SSE unit of the PC). An infinity or NaN
--     input gives the NaN and infinity results of the SSE unit.
--   - FST = 1: the 16-bit result is the low part of floor(s). U and V have 14 bits, thus
--     s stays in 0 to 16383 and the result is exact.
--   - The reset clears the control. Do not reset while the chain works.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;

entity gs_sprite_uv is
  generic (
    FAST : boolean := false    -- true: the FAST variants of the fp32 units (fewer stages)
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_fst      : in  std_logic;                      -- PRIM bit 8
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_xyz0     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 0
    i_xyz1     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 1
    i_uv0      : in  std_logic_vector(63 downto 0);  -- UV of vertex 0
    i_uv1      : in  std_logic_vector(63 downto 0);  -- UV of vertex 1
    i_st0      : in  std_logic_vector(63 downto 0);  -- ST of vertex 0
    i_st1      : in  std_logic_vector(63 downto 0);  -- ST of vertex 1
    i_rgbaq    : in  std_logic_vector(63 downto 0);  -- RGBAQ of vertex 1 (Q)
    o_busy     : out std_logic;
    o_done     : out std_logic;
    -- pixel stream
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);  -- pixel position
    o_y        : out std_logic_vector(10 downto 0);
    o_u        : out std_logic_vector(15 downto 0);  -- FST = 1: floor(s), 12.4 form, input of gs_tex i_u
    o_v        : out std_logic_vector(15 downto 0);  -- FST = 1: floor(t), input of gs_tex i_v
    o_s        : out std_logic_vector(31 downto 0);  -- FST = 0: S/Q as IEEE single, input of gs_tex i_s
    o_t        : out std_logic_vector(31 downto 0);  -- FST = 0: T/Q as IEEE single, input of gs_tex i_t
    o_sf       : out std_logic_vector(31 downto 0);  -- FST = 1: RN(s) as IEEE single (before the division by 16)
    o_tf       : out std_logic_vector(31 downto 0)   -- FST = 1: RN(t) as IEEE single
  );
end entity gs_sprite_uv;

architecture rtl of gs_sprite_uv is
  -- latencies of the fp32 units (FAST or not)
  constant LAT_ADD : positive := fp32_cycles(0, FAST);
  constant LAT_MUL : positive := fp32_cycles(1, FAST);
  constant LAT_DIV : positive := fp32_cycles(2, FAST);
  constant LAT_FI  : positive := fp32_cycles(3, FAST);
  constant LAT_TI  : positive := fp32_cycles(4, FAST);

  constant F_ZERO : fp32_t := (others => '0');
  constant F_ONE  : fp32_t := x"3F800000";

  -- Position of the tag (valid, axis, index) along the chain. Index i is the tag i clocks after the
  -- register of the integer n (the input of fp32_from_int).
  constant TG_DIV : natural := LAT_FI;                       -- input of the divider (tx)
  constant TG_MUL : natural := TG_DIV + LAT_DIV;                   -- input of the multiplier
  constant TG_ADD : natural := TG_MUL + LAT_MUL;                   -- input of the adder
  constant TG_FST : natural := TG_ADD + LAT_ADD + LAT_TI;   -- table write, FST
  constant TG_STQ : natural := TG_ADD + LAT_ADD + LAT_DIV;      -- table write, STQ

  type state_t is (S_IDLE, S_B1, S_B2, S_B3, S_B4, S_B5, S_SETUP, S_FILL, S_DRAIN, S_RUN);
  signal state : state_t := S_IDLE;

  type tag_arr_t is array (0 to TG_STQ) of std_logic_vector(11 downto 0);
  type tab_t     is array (0 to 2047) of std_logic_vector(47 downto 0);
  type sf_dly_t  is array (1 to LAT_TI) of fp32_t;

  -- copy of the inputs
  signal r_fst     : std_logic := '0';
  signal r_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal r_offset  : std_logic_vector(63 downto 0) := (others => '0');
  signal r_xyz0    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz1    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_uv0     : std_logic_vector(31 downto 0) := (others => '0');
  signal r_uv1     : std_logic_vector(31 downto 0) := (others => '0');
  signal r_st0     : std_logic_vector(63 downto 0) := (others => '0');
  signal r_st1     : std_logic_vector(63 downto 0) := (others => '0');
  signal r_q       : std_logic_vector(31 downto 0) := (others => '0');
  signal r_scanmsk : std_logic_vector(1 downto 0)  := (others => '0');

  -- setup values
  signal kx0, ky0  : signed(17 downto 0) := (others => '0');   -- vertex 0 in 1/16 pixel
  signal kx1, ky1  : signed(17 downto 0) := (others => '0');   -- vertex 1 in 1/16 pixel
  signal kdx, kdy  : signed(17 downto 0) := (others => '0');   -- vertex 1 minus vertex 0
  signal mn_x, mx_x, mn_y, mx_y : signed(17 downto 0) := (others => '0');
  signal lo_x, hi_x, lo_y, hi_y : signed(17 downto 0) := (others => '0');
  signal a_s, a_t  : fp32_t := (others => '0');                -- start values
  signal b_s, b_t  : fp32_t := (others => '0');                -- end values
  signal d_s, d_t  : fp32_t := (others => '0');                -- RN(b - a)
  signal dkf_x, dkf_y : fp32_t := F_ONE;                       -- float of kdx and kdy
  signal q_eff     : fp32_t := F_ONE;

  -- setup units: float of the extents and b - a
  signal su_v      : std_logic := '0';
  signal su_a, su_b : fp32_t := (others => '0');
  signal su_k      : std_logic_vector(31 downto 0) := (others => '0');
  signal su_fi_ov  : std_logic;
  signal su_fi_res : fp32_t;
  signal su_ad_ov  : std_logic;
  signal su_ad_res : fp32_t;
  signal n_d       : natural range 0 to 2 := 0;
  signal n_f       : natural range 0 to 2 := 0;

  -- entries of the tables: issue counter
  signal issuing   : std_logic := '0';
  signal ia        : std_logic := '0';                         -- axis: 0 = x, 1 = y
  signal ix        : signed(17 downto 0) := (others => '0');
  signal pend      : natural range 0 to 4200 := 0;

  -- chain
  signal n_in      : std_logic_vector(31 downto 0) := (others => '0');
  signal tv        : std_logic_vector(0 to TG_STQ) := (others => '0');
  signal ta        : tag_arr_t := (others => (others => '0'));
  signal fi_res    : fp32_t;
  signal dv_a      : fp32_t;
  signal dv_b      : fp32_t;
  signal tx_res    : fp32_t;
  signal ml_a      : fp32_t;
  signal ml_res    : fp32_t;
  signal ad_a      : fp32_t;
  signal ad_res    : fp32_t;
  signal ti_res    : fp32_t;
  signal dq_res    : fp32_t;
  signal sf_dly    : sf_dly_t := (others => (others => '0'));

  -- table write register and the tables
  signal wr_v      : std_logic := '0';
  signal wr_ax     : std_logic := '0';
  signal wr_idx    : std_logic_vector(10 downto 0) := (others => '0');
  signal wr_word   : std_logic_vector(47 downto 0) := (others => '0');
  signal x_tab     : tab_t := (others => (others => '0'));
  signal y_tab     : tab_t := (others => (others => '0'));

  -- pixel counter
  signal it_run    : std_logic := '0';
  signal it_x      : unsigned(10 downto 0) := (others => '0');
  signal it_y      : unsigned(10 downto 0) := (others => '0');

  -- stage 0: pixel position
  signal v0        : std_logic := '0';
  signal x0p, y0p  : unsigned(10 downto 0) := (others => '0');
  -- stage 1: table read
  signal v1        : std_logic := '0';
  signal x1p, y1p  : unsigned(10 downto 0) := (others => '0');
  signal xq, yq    : std_logic_vector(47 downto 0) := (others => '0');
  -- output register
  signal ov        : std_logic := '0';
  signal ox, oy    : unsigned(10 downto 0) := (others => '0');
  signal ou, ovv   : std_logic_vector(15 downto 0) := (others => '0');
  signal os, ot    : fp32_t := (others => '0');
  signal osf, otf  : fp32_t := (others => '0');

  signal en        : std_logic;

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

  -- (vertex - offset) as a signed value with 4 bits of fraction
  function rel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return signed is
  begin
    return signed(resize(unsigned(v), 18)) - signed(resize(unsigned(o), 18));
  end function;

  -- ceil(v / 16) for a value with 4 bits of fraction
  function ceil16(v : signed(17 downto 0)) return signed is
  begin
    return shift_right(v + 15, 4);
  end function;

  -- ceil(v / 16) - 1 = floor((v - 1) / 16)
  function ceil16m1(v : signed(17 downto 0)) return signed is
  begin
    return shift_right(v - 1, 4);
  end function;

  function minimum(a, b : signed(17 downto 0)) return signed is
  begin
    if a < b then return a; end if;
    return b;
  end function;

  function maximum(a, b : signed(17 downto 0)) return signed is
  begin
    if a > b then return a; end if;
    return b;
  end function;

  -- SCANMSK: '1' if the unit gives the line y
  function line_on(y : unsigned(10 downto 0); msk : std_logic_vector(1 downto 0)) return std_logic is
  begin
    if (msk = "10" and y(0) = '0') or (msk = "11" and y(0) = '1') then
      return '0';
    end if;
    return '1';
  end function;

begin

  en      <= '0' when ov = '1' and i_ready = '0' else '1';
  o_busy  <= '0' when state = S_IDLE else '1';
  o_valid <= ov;
  o_x     <= std_logic_vector(ox);
  o_y     <= std_logic_vector(oy);
  o_u     <= ou;
  o_v     <= ovv;
  o_s     <= os;
  o_t     <= ot;
  o_sf    <= osf;
  o_tf    <= otf;

  ---------------------------------------------------------------------------
  -- Setup units: float of the two extents and b - a for s and t. Each unit takes two
  -- operations in two consecutive clocks (first x or s, then y or t).
  ---------------------------------------------------------------------------
  u_su_fi : entity work.fp32_from_int generic map (FAST => FAST)
    port map (clk => clk, i_valid => su_v, i_a => su_k, o_valid => su_fi_ov, o_res => su_fi_res);

  u_su_ad : entity work.fp32_add generic map (FAST => FAST)
    port map (clk => clk, i_valid => su_v, i_a => su_b, i_b => su_a, i_sub => '1',
              o_valid => su_ad_ov, o_res => su_ad_res);

  ---------------------------------------------------------------------------
  -- Chain of the table entries. Stage n: integer n = x * 16 - x0 (or y), then
  --   tx = n / dk, m = d * tx, sf = a + m, FST: floor(sf), STQ: sf / q
  ---------------------------------------------------------------------------
  u_fi : entity work.fp32_from_int generic map (FAST => FAST)
    port map (clk => clk, i_valid => '1', i_a => n_in, o_valid => open, o_res => fi_res);

  dv_a <= fi_res;
  dv_b <= dkf_y when ta(TG_DIV)(11) = '1' else dkf_x;

  u_dv_tx : entity work.fp32_div generic map (FAST => FAST)
    port map (clk => clk, i_valid => '1', i_a => dv_a, i_b => dv_b, o_valid => open, o_res => tx_res);

  ml_a <= d_t when ta(TG_MUL)(11) = '1' else d_s;

  u_ml : entity work.fp32_mul generic map (FAST => FAST)
    port map (clk => clk, i_valid => '1', i_a => ml_a, i_b => tx_res, o_valid => open, o_res => ml_res);

  ad_a <= a_t when ta(TG_ADD)(11) = '1' else a_s;

  u_ad : entity work.fp32_add generic map (FAST => FAST)
    port map (clk => clk, i_valid => '1', i_a => ad_a, i_b => ml_res, i_sub => '0', o_valid => open, o_res => ad_res);

  -- FST: floor of s or t
  u_ti : entity work.fp32_to_int generic map (FAST => FAST)
    port map (clk => clk, i_valid => '1', i_a => ad_res, i_floor => '1', o_valid => open, o_res => ti_res);

  -- STQ: division by q
  u_dv_q : entity work.fp32_div generic map (FAST => FAST)
    port map (clk => clk, i_valid => '1', i_a => ad_res, i_b => q_eff, o_valid => open, o_res => dq_res);

  ---------------------------------------------------------------------------
  -- Control, setup, issue of the entries, table write and the pixel stream
  ---------------------------------------------------------------------------
  process (clk)
    variable n_v        : signed(31 downto 0);
    variable k0_v       : signed(17 downto 0);
    variable pe         : natural range 0 to 4200;
    variable sc_x0, sc_x1 : signed(17 downto 0);
    variable sc_y0, sc_y1 : signed(17 downto 0);
  begin
    if rising_edge(clk) then
      o_done <= '0';

      ------------------------------------------------------------------------
      -- Setup unit results
      ------------------------------------------------------------------------
      if su_fi_ov = '1' then
        if n_f = 0 then
          dkf_x <= su_fi_res;
          n_f   <= 1;
        else
          dkf_y <= su_fi_res;
          n_f   <= 2;
        end if;
      end if;
      if su_ad_ov = '1' then
        if n_d = 0 then
          d_s <= su_ad_res;
          n_d <= 1;
        else
          d_t <= su_ad_res;
          n_d <= 2;
        end if;
      end if;
      su_v <= '0';

      ------------------------------------------------------------------------
      -- Issue stage: the integer n of an entry and its tag
      ------------------------------------------------------------------------
      if ia = '1' then k0_v := ky0; else k0_v := kx0; end if;
      n_v := signed(resize(ix, 14) & "0000") - resize(k0_v, 32);
      n_in  <= std_logic_vector(n_v);
      tv(0) <= issuing;
      ta(0) <= ia & std_logic_vector(ix(10 downto 0));
      for i in 1 to TG_STQ loop
        tv(i) <= tv(i - 1);
        ta(i) <= ta(i - 1);
      end loop;
      -- The FST mode ends the chain at TG_FST. The valid bits of the end of the chain stay 0 then. Thus
      -- a sprite of the STQ mode does not see the entries of a sprite of the FST mode before it.
      tv(TG_FST + 1) <= tv(TG_FST) and not r_fst;

      -- floats s and t of the FST mode wait until the floor is ready
      sf_dly(1) <= ad_res;
      for i in 2 to LAT_TI loop
        sf_dly(i) <= sf_dly(i - 1);
      end loop;

      ------------------------------------------------------------------------
      -- Table write register (FST: floor and float, STQ: s / q)
      ------------------------------------------------------------------------
      if r_fst = '1' then
        wr_v    <= tv(TG_FST);
        wr_ax   <= ta(TG_FST)(11);
        wr_idx  <= ta(TG_FST)(10 downto 0);
        wr_word <= ti_res(15 downto 0) & sf_dly(LAT_TI);
      else
        wr_v    <= tv(TG_STQ);
        wr_ax   <= ta(TG_STQ)(11);
        wr_idx  <= ta(TG_STQ)(10 downto 0);
        wr_word <= x"0000" & dq_res;
      end if;
      if wr_v = '1' then
        if wr_ax = '0' then
          x_tab(to_integer(unsigned(wr_idx))) <= wr_word;
        else
          y_tab(to_integer(unsigned(wr_idx))) <= wr_word;
        end if;
      end if;
      pe := pend;
      if issuing = '1' then pe := pe + 1; end if;
      if wr_v = '1' then pe := pe - 1; end if;
      pend <= pe;

      ------------------------------------------------------------------------
      -- Pixel stream: counter, position, table read, output register
      ------------------------------------------------------------------------
      if en = '1' then
        -- output register: the words of the two tables
        ov  <= v1;
        ox  <= x1p;
        oy  <= y1p;
        if r_fst = '1' then
          ou  <= xq(47 downto 32);
          ovv <= yq(47 downto 32);
          os  <= (others => '0');
          ot  <= (others => '0');
          osf <= xq(31 downto 0);
          otf <= yq(31 downto 0);
        else
          ou  <= (others => '0');
          ovv <= (others => '0');
          os  <= xq(31 downto 0);
          ot  <= yq(31 downto 0);
          osf <= (others => '0');
          otf <= (others => '0');
        end if;

        -- table read (the block RAM has a read register with a clock enable)
        v1  <= v0;
        x1p <= x0p;
        y1p <= y0p;
        xq  <= x_tab(to_integer(x0p));
        yq  <= y_tab(to_integer(y0p));

        -- stage 0 and pixel counter
        v0  <= it_run and line_on(it_y, r_scanmsk);
        x0p <= it_x;
        y0p <= it_y;
        if it_run = '1' then
          if it_x = unsigned(hi_x(10 downto 0)) then
            it_x <= unsigned(lo_x(10 downto 0));
            if it_y = unsigned(hi_y(10 downto 0)) then
              it_run <= '0';
            else
              it_y <= it_y + 1;
            end if;
          else
            it_x <= it_x + 1;
          end if;
        end if;
      end if;

      ------------------------------------------------------------------------
      -- State machine
      ------------------------------------------------------------------------
      case state is
        when S_IDLE =>
          if i_start = '1' then
            r_fst     <= i_fst;
            r_scissor <= i_scissor;
            r_offset  <= i_xyoffset;
            r_xyz0    <= i_xyz0(31 downto 0);
            r_xyz1    <= i_xyz1(31 downto 0);
            r_uv0     <= i_uv0(31 downto 0);
            r_uv1     <= i_uv1(31 downto 0);
            r_st0     <= i_st0;
            r_st1     <= i_st1;
            r_q       <= i_rgbaq(63 downto 32);
            r_scanmsk <= i_scanmsk;
            n_d       <= 0;
            n_f       <= 0;
            state     <= S_B1;
          end if;

        when S_B1 =>
          -- the vertices relative to the offset, the start and end values (float), q
          kx0 <= rel(r_xyz0(15 downto 0), r_offset(15 downto 0));
          kx1 <= rel(r_xyz1(15 downto 0), r_offset(15 downto 0));
          ky0 <= rel(r_xyz0(31 downto 16), r_offset(47 downto 32));
          ky1 <= rel(r_xyz1(31 downto 16), r_offset(47 downto 32));
          if r_fst = '1' then
            a_s <= f_u14(r_uv0(13 downto 0));
            b_s <= f_u14(r_uv1(13 downto 0));
            a_t <= f_u14(r_uv0(29 downto 16));
            b_t <= f_u14(r_uv1(29 downto 16));
          else
            a_s <= r_st0(31 downto 0);
            b_s <= r_st1(31 downto 0);
            a_t <= r_st0(63 downto 32);
            b_t <= r_st1(63 downto 32);
          end if;
          if fp32_is_zero(r_q) then
            q_eff <= F_ONE;
          else
            q_eff <= r_q;
          end if;
          state <= S_B2;

        when S_B2 =>
          -- extent of the interpolation: the vertices, not the pixels
          kdx  <= kx1 - kx0;
          kdy  <= ky1 - ky0;
          mn_x <= minimum(kx0, kx1);
          mx_x <= maximum(kx0, kx1);
          mn_y <= minimum(ky0, ky1);
          mx_y <= maximum(ky0, ky1);
          state <= S_B3;

        when S_B3 =>
          sc_x0 := signed(resize(unsigned(r_scissor(10 downto 0)), 18));
          sc_x1 := signed(resize(unsigned(r_scissor(26 downto 16)), 18));
          sc_y0 := signed(resize(unsigned(r_scissor(42 downto 32)), 18));
          sc_y1 := signed(resize(unsigned(r_scissor(58 downto 48)), 18));
          lo_x <= maximum(sc_x0, ceil16(mn_x));
          hi_x <= minimum(sc_x1, ceil16m1(mx_x));
          lo_y <= maximum(sc_y0, ceil16(mn_y));
          hi_y <= minimum(sc_y1, ceil16m1(mx_y));
          state <= S_B4;

        when S_B4 =>
          it_x <= unsigned(lo_x(10 downto 0));
          it_y <= unsigned(lo_y(10 downto 0));
          ix   <= lo_x;
          ia   <= '0';
          if lo_x > hi_x or lo_y > hi_y then
            -- no pixel: the setup units do not start
            o_done <= '1';
            state  <= S_IDLE;
          else
            -- setup units, first operation: x and s
            su_v <= '1';
            su_k <= std_logic_vector(resize(kdx, 32));
            su_a <= a_s;
            su_b <= b_s;
            state <= S_B5;
          end if;

        when S_B5 =>
          -- setup units, second operation: y and t
          su_v <= '1';
          su_k <= std_logic_vector(resize(kdy, 32));
          su_a <= a_t;
          su_b <= b_t;
          state <= S_SETUP;

        when S_SETUP =>
          -- wait for the results of the setup units
          if n_d = 2 and n_f = 2 then
            issuing <= '1';
            state   <= S_FILL;
          end if;

        when S_FILL =>
          -- one entry in each clock: x from lo_x to hi_x, then y from lo_y to hi_y
          if ia = '0' then
            if ix = hi_x then
              ia <= '1';
              ix <= lo_y;
            else
              ix <= ix + 1;
            end if;
          else
            if ix = hi_y then
              issuing <= '0';
              state   <= S_DRAIN;
            else
              ix <= ix + 1;
            end if;
          end if;

        when S_DRAIN =>
          -- wait until all entries are in the tables, then start the pixel counter
          if pend = 0 and issuing = '0' and wr_v = '0' then
            it_run <= '1';
            state  <= S_RUN;
          end if;

        when S_RUN =>
          if it_run = '0' and v0 = '0' and v1 = '0' and ov = '0' then
            o_done <= '1';
            state  <= S_IDLE;
          end if;
      end case;

      if rst = '1' then
        state   <= S_IDLE;
        it_run  <= '0';
        v0 <= '0'; v1 <= '0'; ov <= '0';
        o_done  <= '0';
        issuing <= '0';
        su_v    <= '0';
        tv      <= (others => '0');
        wr_v    <= '0';
        pend    <= 0;
        n_d     <= 0;
        n_f     <= 0;
      end if;
    end if;
  end process;

end architecture rtl;
