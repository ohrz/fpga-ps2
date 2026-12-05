-------------------------------------------------------------------------------
-- Title      : GS point and line rasterizer (PLAN M5)
-- File       : gs_line.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Draws one POINT (PRIM 0), LINE (PRIM 1) or LINESTRIP segment (PRIM 2). No texture,
-- no fog. The unit gives the covered pixels as a stream. The rules are the rules
-- of the CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp: line, draw case 0,
-- shade, make_setup).
-- Inputs: PRIM bits 2..0, IIP, SCISSOR, XYOFFSET, SCANMSK, the XYZ2 values and RGBAQ.
-- A point uses the "last vertex" ports (i_xyz1, i_rgbaq). A line uses i_xyz0 and
-- RGBAQ of the first vertex (i_rgbaq0, only with IIP = 1) and i_xyz1 and i_rgbaq.
-- The unit keeps a copy of the inputs at the start pulse.
-- Rules:
--   1. Position: (X - OFX) and (Y - OFY) in 1/16 pixel. X, Y and OF are 16 bits unsigned.
--   2. Point: x = (X - OFX) / 16, y = (Y - OFY) / 16, rounded towards zero.
--      A position from -15 to 15 (1/16 pixel) gives pixel 0.
--   3. Line: dx = x1 - x0 and dy = y1 - y0 in pixel. steps = trunc(max(|dx|, |dy|)).
--      n = max(steps, 1) pixels for i = 0 to n - 1. The end vertex does not give a pixel.
--      t = i / steps (t = 0 if steps = 0). The pixel is
--      (round(x0 + dx * t), round(y0 + dy * t)). The rounding goes away from zero
--      for a half (C function lround). The major axis has no special rule.
--      The pixel i = 0 is the start vertex, rounded.
--   4. Float: the CPU GS does this in float (24 bit mantissa) with these steps:
--      t = RN(i / steps), m = RN(d * t), v = RN(x0 + m), RN = round to nearest even.
--      The unit does the same steps with integers. The result is bit exact for
--      all inputs (the vertices are 16 bit, steps are 12 bit). A pure rational
--      rounding is not enough: at an exact half it differs from the float in about
--      0.1 percent of the lines (model test of random lines with |coordinate| less
--      than 250 pixel). For |coordinate| of about 2000 pixel, it also differs where
--      the exact value is not a half.
--   5. Clip each pixel to SCISSOR (SCAX0 <= x <= SCAX1, SCAY0 <= y <= SCAY1).
--      There is no clip of the line itself. A pixel with a negative x or y is out.
--   6. SCANMSK 2 removes the even lines, SCANMSK 3 removes the odd lines.
--   7. Colour with IIP = 0: R, G, B, A of RGBAQ of the last vertex.
--      Colour with IIP = 1: c = trunc(RN(c0 + RN((c1 - c0) * t))), each channel,
--      with the same t as the position. The unit is bit exact for this too.
--   8. A PRIM code other than 0, 1 and 2 gives no pixel.
-- The order of the pixels is along the line, from the first vertex to the last.
--   9. Z (o_z): a point has the Z of its vertex. A line has z = z0 + sign * floor(|z1 - z0| * i / steps) for the pixel i
--      (z0 for steps = 0). This is the integer rule of the CPU GS with PS2_GS_TRI_FIXED. The unit divides |z1 - z0| by
--      steps once (32 clocks, at the same time as the divider of t). Then each pixel adds the quotient and the remainder.
-- Not in this unit: fog, texture coordinates.
-- Interface: i_start (pulse, only if o_busy = 0) starts the unit. Then o_valid = 1
-- shows one pixel (o_x, o_y, o_rgba). The pixel passes if i_ready = 1 at the clock.
-- The unit gives one pixel in each clock. A pixel that the clip removes costs one
-- clock. o_done is a pulse of 1 clock after the last pixel. o_valid is 0 with o_done.
-- Latency (measured in simulation): o_valid of the first pixel comes 21 clocks after the
-- clock with i_start for a point or a line with steps < 2. For a longer line, it comes
-- 68 clocks after (the divider needs 47 clocks more). o_done comes 2 clocks after the
-- clock of the last pixel. A line with 29 pixels needs 98 clocks from i_start to o_done.
-- Pipeline: the setup has 2 to 5 clocks and the divider has 45 clocks. The divider computes
-- 2**44 / steps once. After that, the issue stage adds the step for each pixel (quotient
-- and remainder), so each pixel needs no division. The pixel pipeline has 15 stages and
-- gives one pixel in each clock. A stall of i_ready stops all stages. Stages:
--   T1..T3  round t to 24 bit (RN24): top bit, window, round up.
--   M1..M3  products of the 24 bit mantissa of t with |dx|, |dy| and the 4 colour
--           differences (6 DSP blocks, 24 x 16 bit and 24 x 8 bit).
--   R1, R2  round each product to 24 bit (RN24).
--   A1, A2  align the product and add the start value.
--   P1..P4  position: magnitude, top bit, rounding carry, sign. C1..C4: colour.
-- Width rules (each rule is exact, a check in simulation proves the rule):
--   1. A difference is shifted left until its top bit is 1 (setup). The product of
--      this value with the 24 bit mantissa has 39 or 40 bit. Thus the window of RN24
--      has only two positions and the unit needs no top-bit search for a product.
--      The shift is a power of two, so it does not change the rounding.
--   2. The sum of a product and the start value has 10 zero bits at the low end. The
--      unit cuts them. The sum has 54 bit (position) or 46 bit (colour).
--   3. The last rounding does not need the rounded value. The result is the integer part
--      of the sum plus a carry. The carry is 1 if the half bit is 1 (position) or if all
--      bits from the bit below the integer part down to the RN24 round bit are 1.
--      A tie goes up, because the next bound is an even float.
--   4. The colour sum is never negative (the product is not larger than the start
--      value for a falling colour), so the colour path has no sign.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_line is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_prim     : in  std_logic_vector(2 downto 0);   -- PRIM bits 2..0: 0 point, 1 line, 2 line strip
    i_iip      : in  std_logic;                      -- PRIM bit 3
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_xyz0     : in  std_logic_vector(63 downto 0);  -- XYZ2 of the first vertex (line)
    i_xyz1     : in  std_logic_vector(63 downto 0);  -- XYZ2 of the last vertex (point: the vertex)
    i_rgbaq0   : in  std_logic_vector(63 downto 0);  -- RGBAQ of the first vertex (IIP = 1)
    i_rgbaq    : in  std_logic_vector(63 downto 0);  -- RGBAQ of the last vertex
    o_busy     : out std_logic;
    o_done     : out std_logic;
    -- pixel stream
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);
    o_y        : out std_logic_vector(10 downto 0);
    o_rgba     : out std_logic_vector(31 downto 0);  -- R in bits 7..0, A in bits 31..24
    o_z        : out std_logic_vector(31 downto 0)   -- Z of the pixel (rule 9)
  );
end entity gs_line;

architecture rtl of gs_line is

  constant NV : natural := 15;   -- stages of the pixel pipeline

  type state_t is (S_IDLE, S_SU1, S_SU2, S_SU3, S_SU4, S_SU5, S_DIV, S_PRE, S_RUN, S_DONE);
  type byte_arr_t is array (0 to 3) of unsigned(7 downto 0);
  type s18_arr_t  is array (0 to 1) of signed(17 downto 0);
  type u16_arr_t  is array (0 to 1) of unsigned(15 downto 0);
  type u4_arr_t   is array (0 to 1) of unsigned(3 downto 0);
  type u3_arr_t   is array (0 to 3) of unsigned(2 downto 0);
  type m24_p_t    is array (0 to 1) of unsigned(23 downto 0);
  type m24_c_t    is array (0 to 3) of unsigned(23 downto 0);
  type x5_p_t     is array (0 to 1) of unsigned(4 downto 0);
  type x5_c_t     is array (0 to 3) of unsigned(4 downto 0);
  type prod_p_t   is array (0 to 1) of unsigned(39 downto 0);
  type prod_c_t   is array (0 to 3) of unsigned(31 downto 0);
  type al_p_t     is array (0 to 1) of unsigned(53 downto 0);
  type al_c_t     is array (0 to 3) of unsigned(43 downto 0);
  type sum_p_t    is array (0 to 1) of signed(53 downto 0);
  type sum_c_t    is array (0 to 3) of signed(45 downto 0);
  type abs_p_t    is array (0 to 1) of unsigned(51 downto 0);
  type oh_p_t     is array (0 to 1) of std_logic_vector(14 downto 0);
  type oh_c_t     is array (0 to 3) of std_logic_vector(8 downto 0);
  type hi_p_t     is array (0 to 1) of unsigned(12 downto 0);
  type hi_c_t     is array (0 to 3) of unsigned(7 downto 0);

  signal state : state_t := S_IDLE;

  -- copy of the inputs
  signal r_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal r_off     : std_logic_vector(63 downto 0) := (others => '0');
  signal r_scanmsk : std_logic_vector(1 downto 0)  := (others => '0');
  signal r_prim    : std_logic_vector(2 downto 0)  := (others => '0');
  signal r_iip     : std_logic := '0';
  signal r_xyz0    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz1    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_c0      : std_logic_vector(31 downto 0) := (others => '0');
  signal r_c1      : std_logic_vector(31 downto 0) := (others => '0');

  -- setup results. Index 0 is x, index 1 is y.
  signal a_x0, a_y0, a_x1, a_y1 : signed(17 downto 0) := (others => '0');  -- relative to the offset
  signal dd        : s18_arr_t := (others => (others => '0'));   -- x1 - x0 and y1 - y0
  signal s0        : s18_arr_t := (others => (others => '0'));   -- start in 1/16 pixel
  signal ad        : u16_arr_t := (others => (others => '0'));   -- |dx|, |dy| in 1/16 pixel
  signal adq       : u16_arr_t := (others => (others => '0'));   -- ad, shifted left until bit 15 is 1
  signal pdp       : u4_arr_t  := (others => (others => '0'));   -- position of the top bit of ad
  signal ng        : std_logic_vector(0 to 1) := (others => '0'); -- dx < 0, dy < 0
  signal mxr       : unsigned(15 downto 0) := (others => '0');
  signal steps     : unsigned(12 downto 0) := (others => '0');
  signal npix      : unsigned(12 downto 0) := (others => '0');  -- max(steps, 1)
  signal ca        : byte_arr_t := (others => (others => '0'));  -- start value of each channel
  signal cd        : byte_arr_t := (others => (others => '0'));  -- |c1 - c0|
  signal cdq       : byte_arr_t := (others => (others => '0'));  -- cd, shifted left until bit 7 is 1
  signal pdc       : u3_arr_t  := (others => (others => '0'));   -- position of the top bit of cd
  signal cn        : std_logic_vector(3 downto 0) := (others => '0');  -- c1 < c0

  -- divider: quotient and remainder of 2**44 / steps
  signal dv_rem    : unsigned(13 downto 0) := (others => '0');
  signal dv_q      : unsigned(44 downto 0) := (others => '0');
  signal dv_k      : natural range 0 to 44 := 0;
  signal q_step    : unsigned(43 downto 0) := (others => '0');
  signal r_step    : unsigned(12 downto 0) := (others => '0');
  signal rminus    : signed(14 downto 0) := (others => '0');    -- r_step - steps

  -- issue stage: t = (qacc + rem_r / steps) / 2**44 for the pixel i
  signal issuing   : std_logic := '0';
  signal first     : std_logic := '0';
  signal cnt       : unsigned(12 downto 0) := (others => '0');
  -- Z (rule 9)
  type zch_t is array (0 to NV - 1) of unsigned(31 downto 0);
  signal zch       : zch_t := (others => (others => '0'));
  signal r_z0, r_z1 : unsigned(31 downto 0) := (others => '0');
  signal z_mag     : unsigned(31 downto 0) := (others => '0');   -- |z1 - z0|, shifted out by the divider
  signal z_neg     : std_logic := '0';
  signal zd_k      : natural range 0 to 32 := 0;                 -- quotient bits to do
  signal zd_rem    : unsigned(13 downto 0) := (others => '0');
  signal zq        : unsigned(31 downto 0) := (others => '0');   -- floor(|dz| / steps)
  signal z_cur     : unsigned(31 downto 0) := (others => '0');   -- Z of the pixel at the issue
  signal z_acc     : unsigned(13 downto 0) := (others => '0');   -- remainder sum, less than steps
  signal oz        : unsigned(31 downto 0) := (others => '0');
  signal qacc      : unsigned(43 downto 0) := (others => '0');
  signal racc      : unsigned(12 downto 0) := (others => '0');
  signal rem_r     : unsigned(12 downto 0) := (others => '0');
  signal cy_r      : std_logic := '0';

  -- valid flags of the pipeline: index 0 is the issue stage, index NV - 1 is the stage of p_x
  signal vch       : std_logic_vector(0 to NV - 1) := (others => '0');
  signal v5        : std_logic;

  -- T1 to T3: t rounded to a float value, t = t3_m * 2**(t3_e + 10 - 45)
  signal t1_x      : unsigned(45 downto 0) := (others => '0');
  signal t1_lz     : unsigned(3 downto 0) := (others => '0');
  signal t1_pre    : std_logic_vector(11 downto 0) := (others => '0');
  signal t2_m      : unsigned(23 downto 0) := (others => '0');
  signal t2_rb     : std_logic := '0';
  signal t2_st     : std_logic := '0';
  signal t2_e      : unsigned(3 downto 0) := (others => '0');
  signal t3_m      : unsigned(23 downto 0) := (others => '0');
  signal t3_e      : unsigned(3 downto 0) := (others => '0');
  -- M1 to M3: products of the mantissa of t with ad and cd (DSP blocks)
  signal ma        : unsigned(23 downto 0) := (others => '0');
  signal me1, me2, me3 : unsigned(3 downto 0) := (others => '0');
  signal mq_p, mp_p : prod_p_t := (others => (others => '0'));
  signal mq_c, mp_c : prod_c_t := (others => (others => '0'));
  -- R1, R2: product rounded to 24 bit (RN24), as mantissa and exponent
  signal r1_pm     : m24_p_t := (others => (others => '0'));
  signal r1_prb, r1_pst, r1_pb : std_logic_vector(0 to 1) := (others => '0');
  signal r1_cm     : m24_c_t := (others => (others => '0'));
  signal r1_crb, r1_cst, r1_cb : std_logic_vector(0 to 3) := (others => '0');
  signal r1_e      : unsigned(3 downto 0) := (others => '0');
  signal r2_pm     : m24_p_t := (others => (others => '0'));
  signal r2_pex    : x5_p_t  := (others => (others => '0'));
  signal r2_cm     : m24_c_t := (others => (others => '0'));
  signal r2_cex    : x5_c_t  := (others => (others => '0'));
  -- A1, A2: product aligned (scale 2**-39 position, 2**-35 colour), sum with the start value
  signal a1_p      : al_p_t  := (others => (others => '0'));
  signal a1_c      : al_c_t  := (others => (others => '0'));
  signal s_p       : sum_p_t := (others => (others => '0'));
  signal s_c       : sum_c_t := (others => (others => '0'));
  -- P1 to P4: magnitude, rounding carry, result
  signal p1_a      : abs_p_t := (others => (others => '0'));
  signal p1_neg    : std_logic_vector(0 to 1) := (others => '0');
  signal p2_oh, p2_pa : oh_p_t := (others => (others => '0'));
  signal p2_hi     : hi_p_t := (others => (others => '0'));
  signal p2_l38    : std_logic_vector(0 to 1) := (others => '0');
  signal p2_neg    : std_logic_vector(0 to 1) := (others => '0');
  signal p3_cy     : std_logic_vector(0 to 1) := (others => '0');
  signal p3_hi     : hi_p_t := (others => (others => '0'));
  signal p3_neg    : std_logic_vector(0 to 1) := (others => '0');
  signal p_x, p_y  : signed(15 downto 0) := (others => '0');
  -- C1 to C4: colour, same steps, no sign
  signal c2_oh, c2_pa : oh_c_t := (others => (others => '0'));
  signal c2_hi     : hi_c_t := (others => (others => '0'));
  signal c3_cy     : std_logic_vector(0 to 3) := (others => '0');
  signal c3_hi     : hi_c_t := (others => (others => '0'));
  signal c4_res    : hi_c_t := (others => (others => '0'));
  signal p_rgba    : std_logic_vector(31 downto 0) := (others => '0');
  -- output register
  signal ov        : std_logic := '0';
  signal ox, oy    : std_logic_vector(10 downto 0) := (others => '0');
  signal orgba     : std_logic_vector(31 downto 0) := (others => '0');

  signal en        : std_logic;

  function xrel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return signed is
  begin
    return signed(resize(unsigned(v), 18)) - signed(resize(unsigned(o), 18));
  end function;

  -- division by 16 towards zero, result in 1/16 pixel (multiple of 16)
  function trunc16(v : signed(17 downto 0)) return signed is
    variable m : signed(17 downto 0);
  begin
    if v < 0 then
      m := -v;
      m := signed(shift_left(shift_right(unsigned(m), 4), 4));
      return -m;
    end if;
    return signed(shift_left(shift_right(unsigned(v), 4), 4));
  end function;

  -- index of the top bit that is 1 (0 if the value is 0)
  function lead1(v : unsigned) return natural is
    variable p : natural := 0;
  begin
    for k in v'low to v'high loop
      if v(k) = '1' then p := k; end if;
    end loop;
    return p;
  end function;

begin

  en      <= '0' when ov = '1' and i_ready = '0' else '1';
  o_busy  <= '0' when state = S_IDLE else '1';
  o_done  <= '1' when state = S_DONE else '0';
  o_valid <= ov;
  o_x     <= ox;
  o_y     <= oy;
  o_rgba  <= orgba;
  o_z     <= std_logic_vector(oz);
  v5      <= vch(NV - 1);

  process (clk)
    variable ax0, ay0, ax1, ay1 : signed(17 downto 0);
    variable mx        : unsigned(15 downto 0);
    variable stp       : unsigned(12 downto 0);
    variable rem2      : unsigned(13 downto 0);
    variable dif       : signed(14 downto 0);
    variable qb        : std_logic;
    variable qv        : unsigned(44 downto 0);
    variable alt       : signed(14 downto 0);
    variable cyn       : std_logic;
    variable cyv       : unsigned(0 downto 0);
    variable bv        : unsigned(0 downto 0);
    variable x45       : unsigned(45 downto 0);
    variable y46       : unsigned(45 downto 0);
    variable lz        : natural range 0 to 11;
    variable up        : std_logic;
    variable s25       : unsigned(24 downto 0);
    variable ex        : unsigned(4 downto 0);
    variable ab        : unsigned(53 downto 0);
    variable hit       : std_logic;
    variable allone    : std_logic;
    variable cy1       : std_logic;
    variable s16       : unsigned(15 downto 0);
    variable s8        : unsigned(7 downto 0);
    variable pass      : boolean;
    variable ub        : unsigned(7 downto 0);
    variable empty     : boolean;
    variable mp40      : unsigned(39 downto 0);
    variable mp32      : unsigned(31 downto 0);
    variable zr        : unsigned(14 downto 0);
    variable za        : unsigned(14 downto 0);
    variable zn        : unsigned(31 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state   <= S_IDLE;
        issuing <= '0';
        vch     <= (others => '0');
        ov      <= '0';
      else
        -- divider of Z: |dz| / steps, one quotient bit in each clock. It starts with S_DIV and ends before S_PRE.
        if zd_k /= 0 then
          zr := zd_rem & z_mag(31);
          if zr >= resize(steps, 15) then
            zr := zr - resize(steps, 15);
            zq <= zq(30 downto 0) & '1';
          else
            zq <= zq(30 downto 0) & '0';
          end if;
          zd_rem <= zr(13 downto 0);
          z_mag  <= z_mag(30 downto 0) & '0';
          zd_k   <= zd_k - 1;
        end if;
        case state is

          when S_IDLE =>
            if i_start = '1' then
              r_scissor <= i_scissor;
              r_off     <= i_xyoffset;
              r_scanmsk <= i_scanmsk;
              r_prim    <= i_prim;
              r_iip     <= i_iip;
              r_xyz0    <= i_xyz0(31 downto 0);
              r_z0      <= unsigned(i_xyz0(63 downto 32));
              r_z1      <= unsigned(i_xyz1(63 downto 32));
              r_xyz1    <= i_xyz1(31 downto 0);
              r_c0      <= i_rgbaq0(31 downto 0);
              r_c1      <= i_rgbaq(31 downto 0);
              state     <= S_SU1;
            end if;

          -- setup 1: positions relative to the offset, colour start value and difference
          when S_SU1 =>
            if r_prim = "000" or r_z1 >= r_z0 then z_neg <= '0'; else z_neg <= '1'; end if;
            if r_prim = "000" then z_mag <= (others => '0'); z_cur <= r_z1;
            elsif r_z1 >= r_z0 then z_mag <= r_z1 - r_z0; z_cur <= r_z0;
            else z_mag <= r_z0 - r_z1; z_cur <= r_z0; end if;
            zq <= (others => '0'); zd_rem <= (others => '0'); z_acc <= (others => '0'); zd_k <= 0;
            ax1 := xrel(r_xyz1(15 downto 0), r_off(15 downto 0));
            ay1 := xrel(r_xyz1(31 downto 16), r_off(47 downto 32));
            ax0 := xrel(r_xyz0(15 downto 0), r_off(15 downto 0));
            ay0 := xrel(r_xyz0(31 downto 16), r_off(47 downto 32));
            a_x1 <= ax1;
            a_y1 <= ay1;
            a_x0 <= ax0;
            a_y0 <= ay0;
            ad  <= (others => (others => '0'));
            adq <= (others => (others => '0'));
            ng  <= (others => '0');
            cdq <= (others => (others => '0'));
            -- colour: flat, or start value and difference for IIP = 1
            for c in 0 to 3 loop
              ub := unsigned(r_c1(8 * c + 7 downto 8 * c));
              ca(c) <= ub;
              cd(c) <= (others => '0');
              cn(c) <= '0';
              if r_iip = '1' and r_prim /= "000" then
                ca(c) <= unsigned(r_c0(8 * c + 7 downto 8 * c));
                if ub >= unsigned(r_c0(8 * c + 7 downto 8 * c)) then
                  cd(c) <= ub - unsigned(r_c0(8 * c + 7 downto 8 * c));
                else
                  cd(c) <= unsigned(r_c0(8 * c + 7 downto 8 * c)) - ub;
                  cn(c) <= '1';
                end if;
              end if;
            end loop;
            steps <= (others => '0');
            npix  <= to_unsigned(1, 13);
            if r_prim = "000" or r_prim = "001" or r_prim = "010" then
              state <= S_SU2;
            else
              state <= S_DONE;
            end if;

          -- setup 2: start point, differences
          when S_SU2 =>
            if r_prim = "000" then
              s0(0) <= trunc16(a_x1);
              s0(1) <= trunc16(a_y1);
              state <= S_DIV;
            else
              s0(0) <= a_x0;
              s0(1) <= a_y0;
              dd(0) <= a_x1 - a_x0;
              dd(1) <= a_y1 - a_y0;
              state <= S_SU3;
            end if;

          -- setup 3: magnitude and sign of the differences
          when S_SU3 =>
            for ch in 0 to 1 loop
              if dd(ch) < 0 then
                ng(ch) <= '1';
                ad(ch) <= unsigned(resize(-dd(ch), 16));
              else
                ad(ch) <= unsigned(resize(dd(ch), 16));
              end if;
            end loop;
            state <= S_SU4;

          -- setup 4: longer axis, position of the top bits
          when S_SU4 =>
            mx := ad(0);
            if ad(1) > mx then mx := ad(1); end if;
            mxr <= mx;
            for ch in 0 to 1 loop
              pdp(ch) <= to_unsigned(lead1(ad(ch)), 4);
            end loop;
            for c in 0 to 3 loop
              pdc(c) <= to_unsigned(lead1(cd(c)), 3);
            end loop;
            state <= S_SU5;

          -- setup 5: steps, pixel count, operands for the multipliers
          when S_SU5 =>
            for ch in 0 to 1 loop
              adq(ch) <= shift_left(ad(ch), 15 - to_integer(pdp(ch)));
            end loop;
            for c in 0 to 3 loop
              cdq(c) <= shift_left(cd(c), 7 - to_integer(pdc(c)));
            end loop;
            if r_prim = "001" or r_prim = "010" then
              stp := resize(shift_right(mxr, 4), 13);
              steps <= stp;
              if stp > 1 then
                npix <= stp;
              end if;
              -- divider start: 2**44 / steps
              dv_rem <= (others => '0');
              dv_q   <= (others => '0');
              dv_k   <= 44;
              if stp > 1 then zd_k <= 32; end if;
              state  <= S_DIV;
            end if;

          when S_DIV =>
            if steps < 2 then
              -- point, or a line with steps 0 or 1: only t = 0, no division
              q_step  <= (others => '0');
              r_step  <= (others => '0');
              state   <= S_PRE;
            else
              -- restoring division, one quotient bit in each clock (dividend 2**44)
              if dv_k = 44 then
                rem2 := to_unsigned(1, 14);
              else
                rem2 := dv_rem(12 downto 0) & '0';
              end if;
              dif := signed(resize(rem2, 15)) - signed(resize(steps, 15));
              if dif >= 0 then
                rem2 := unsigned(dif(13 downto 0));
                qb   := '1';
              else
                qb   := '0';
              end if;
              qv     := dv_q(43 downto 0) & qb;
              dv_q   <= qv;
              dv_rem <= rem2;
              if dv_k = 0 then
                q_step  <= qv(43 downto 0);
                r_step  <= resize(rem2, 13);
                state   <= S_PRE;
              else
                dv_k <= dv_k - 1;
              end if;
            end if;

          -- start of the issue stage
          when S_PRE =>
            rminus  <= signed(resize(r_step, 15)) - signed(resize(steps, 15));
            racc    <= (others => '0');
            cy_r    <= '0';
            first   <= '1';
            cnt     <= npix;
            issuing <= '1';
            state   <= S_RUN;

          when S_RUN =>
            if en = '1' then
              -- output stage: clip and scan mask
              pass := v5 = '1' and
                      p_x >= signed(resize(unsigned(r_scissor(10 downto 0)), 16)) and
                      p_x <= signed(resize(unsigned(r_scissor(26 downto 16)), 16)) and
                      p_y >= signed(resize(unsigned(r_scissor(42 downto 32)), 16)) and
                      p_y <= signed(resize(unsigned(r_scissor(58 downto 48)), 16)) and
                      not (r_scanmsk = "10" and p_y(0) = '0') and
                      not (r_scanmsk = "11" and p_y(0) = '1');
              if pass then ov <= '1'; else ov <= '0'; end if;
              ox    <= std_logic_vector(p_x(10 downto 0));
              oy    <= std_logic_vector(p_y(10 downto 0));
              orgba <= p_rgba;

              vch <= issuing & vch(0 to NV - 2);
              zch <= z_cur & zch(0 to NV - 2);
              oz  <= zch(NV - 1);

              -- P4: sign applied. -(hi + cy) = not hi + not cy
              for ch in 0 to 1 loop
                s16 := resize(p3_hi(ch), 16);
                cyv(0) := p3_cy(ch);
                if p3_neg(ch) = '1' then
                  s16 := not s16;
                  cyv(0) := not p3_cy(ch);
                end if;
                s16 := s16 + resize(cyv, 16);
                if ch = 0 then p_x <= signed(s16); else p_y <= signed(s16); end if;
              end loop;
              -- C4
              for c in 0 to 3 loop
                p_rgba(8 * c + 7 downto 8 * c) <= std_logic_vector(c4_res(c));
              end loop;

              -- P3: rounding carry. The carry is 1 if the half bit (bit 38) is 1, or if the bits
              -- below the top bit, from bit 37 down to the rounding bit of RN24, are all 1.
              for ch in 0 to 1 loop
                cy1 := p2_l38(ch);
                for k in 0 to 14 loop
                  if p2_oh(ch)(k) = '1' and p2_pa(ch)(k) = '1' then cy1 := '1'; end if;
                end loop;
                p3_cy(ch)  <= cy1;
                p3_hi(ch)  <= p2_hi(ch);
                p3_neg(ch) <= p2_neg(ch);
              end loop;
              -- C3: same for the colour (the half bit does not exist, the carry is for bit 35)
              for c in 0 to 3 loop
                cy1 := '0';
                for k in 0 to 8 loop
                  if c2_oh(c)(k) = '1' and c2_pa(c)(k) = '1' then cy1 := '1'; end if;
                end loop;
                c3_cy(c) <= cy1;
                c3_hi(c) <= c2_hi(c);
              end loop;
              for c in 0 to 3 loop
                s8 := c3_hi(c);
                cyv(0) := c3_cy(c);
                c4_res(c) <= s8 + resize(cyv, 8);
              end loop;

              -- P2: top bit of the magnitude (one hot, bit 37 to 51), and for each top bit
              -- the AND of the bits from 37 down to the rounding bit
              for ch in 0 to 1 loop
                ab := resize(p1_a(ch), 54);
                for k in 37 to 51 loop
                  hit := ab(k);
                  for j in k + 1 to 53 loop
                    if ab(j) = '1' then hit := '0'; end if;
                  end loop;
                  p2_oh(ch)(k - 37) <= hit;
                  allone := '1';
                  for j in k - 24 to 37 loop
                    if ab(j) = '0' then allone := '0'; end if;
                  end loop;
                  p2_pa(ch)(k - 37) <= allone;
                end loop;
                p2_hi(ch)  <= ab(51 downto 39);
                p2_l38(ch) <= ab(38);
                p2_neg(ch) <= p1_neg(ch);
              end loop;
              -- C2: same for the colour: top bit 34 to 42, AND of the bits from 34 down
              for c in 0 to 3 loop
                ab := resize(unsigned(s_c(c)(42 downto 0)), 54);
                for k in 34 to 42 loop
                  hit := ab(k);
                  for j in k + 1 to 45 loop
                    if ab(j) = '1' then hit := '0'; end if;
                  end loop;
                  c2_oh(c)(k - 34) <= hit;
                  allone := '1';
                  for j in k - 24 to 34 loop
                    if ab(j) = '0' then allone := '0'; end if;
                  end loop;
                  c2_pa(c)(k - 34) <= allone;
                end loop;
                c2_hi(c) <= ab(42 downto 35);
              end loop;

              -- P1: magnitude and sign of the sum
              for ch in 0 to 1 loop
                p1_neg(ch) <= s_p(ch)(53);
                if s_p(ch)(53) = '1' then
                  ab := unsigned(-s_p(ch));
                else
                  ab := unsigned(s_p(ch));
                end if;
                p1_a(ch) <= ab(51 downto 0);
              end loop;

              -- A2: add the start value to the product (scale 2**-39 position, 2**-35 colour)
              for ch in 0 to 1 loop
                if ng(ch) = '1' then
                  s_p(ch) <= shift_left(resize(s0(ch), 54), 35) - signed(a1_p(ch));
                else
                  s_p(ch) <= shift_left(resize(s0(ch), 54), 35) + signed(a1_p(ch));
                end if;
              end loop;
              for c in 0 to 3 loop
                if cn(c) = '1' then
                  s_c(c) <= shift_left(signed(resize(ca(c), 46)), 35) - signed(resize(a1_c(c), 46));
                else
                  s_c(c) <= shift_left(signed(resize(ca(c), 46)), 35) + signed(resize(a1_c(c), 46));
                end if;
              end loop;

              -- A1: align the product: value = mantissa * 2**ex (ex counted from 2**10)
              for ch in 0 to 1 loop
                a1_p(ch) <= shift_left(resize(r2_pm(ch), 54), to_integer(r2_pex(ch)));
              end loop;
              for c in 0 to 3 loop
                a1_c(c) <= shift_left(resize(r2_cm(c), 44), to_integer(r2_cex(c)));
              end loop;

              -- R2: round the product (RN24), exponent = top bit of the operand + exponent of t + shift
              for ch in 0 to 1 loop
                up  := r1_prb(ch) and (r1_pst(ch) or r1_pm(ch)(0));
                s25 := resize(r1_pm(ch), 25);
                if up = '1' then s25 := s25 + 1; end if;
                bv(0) := r1_pb(ch);
                ex := resize(pdp(ch), 5) + resize(r1_e, 5) + resize(bv, 5);
                if s25(24) = '1' then
                  r2_pm(ch)  <= x"800000";
                  r2_pex(ch) <= ex + 1;
                else
                  r2_pm(ch)  <= s25(23 downto 0);
                  r2_pex(ch) <= ex;
                end if;
              end loop;
              for c in 0 to 3 loop
                up  := r1_crb(c) and (r1_cst(c) or r1_cm(c)(0));
                s25 := resize(r1_cm(c), 25);
                if up = '1' then s25 := s25 + 1; end if;
                bv(0) := r1_cb(c);
                ex := resize(pdc(c), 5) + resize(r1_e, 5) + resize(bv, 5);
                if s25(24) = '1' then
                  r2_cm(c)  <= x"800000";
                  r2_cex(c) <= ex + 1;
                else
                  r2_cm(c)  <= s25(23 downto 0);
                  r2_cex(c) <= ex;
                end if;
              end loop;

              -- R1: window of 24 bit, round bit and sticky bit of the product
              r1_e <= me3;
              for ch in 0 to 1 loop
                mp40 := mp_p(ch);
                if mp40(39) = '1' then
                  r1_pm(ch)  <= mp40(39 downto 16);
                  r1_prb(ch) <= mp40(15);
                  if mp40(14 downto 0) /= 0 then r1_pst(ch) <= '1'; else r1_pst(ch) <= '0'; end if;
                  r1_pb(ch)  <= '1';
                else
                  r1_pm(ch)  <= mp40(38 downto 15);
                  r1_prb(ch) <= mp40(14);
                  if mp40(13 downto 0) /= 0 then r1_pst(ch) <= '1'; else r1_pst(ch) <= '0'; end if;
                  r1_pb(ch)  <= '0';
                end if;
              end loop;
              for c in 0 to 3 loop
                mp32 := mp_c(c);
                if mp32(31) = '1' then
                  r1_cm(c)  <= mp32(31 downto 8);
                  r1_crb(c) <= mp32(7);
                  if mp32(6 downto 0) /= 0 then r1_cst(c) <= '1'; else r1_cst(c) <= '0'; end if;
                  r1_cb(c)  <= '1';
                else
                  r1_cm(c)  <= mp32(30 downto 7);
                  r1_crb(c) <= mp32(6);
                  if mp32(5 downto 0) /= 0 then r1_cst(c) <= '1'; else r1_cst(c) <= '0'; end if;
                  r1_cb(c)  <= '0';
                end if;
              end loop;

              -- M1 to M3: products (A register, M register, P register of a DSP block)
              ma  <= t3_m;
              me1 <= t3_e;
              me2 <= me1;
              me3 <= me2;
              for ch in 0 to 1 loop
                mq_p(ch) <= ma * adq(ch);
                mp_p(ch) <= mq_p(ch);
              end loop;
              for c in 0 to 3 loop
                mq_c(c) <= ma * cdq(c);
                mp_c(c) <= mq_c(c);
              end loop;

              -- T3: round t (RN24), a carry out of the mantissa moves to the exponent
              up  := t2_rb and (t2_st or t2_m(0));
              s25 := resize(t2_m, 25);
              if up = '1' then s25 := s25 + 1; end if;
              if s25(24) = '1' then
                t3_m <= x"800000";
                t3_e <= t2_e + 1;
              else
                t3_m <= s25(23 downto 0);
                t3_e <= t2_e;
              end if;

              -- T2: window of 24 bit, round bit and sticky bit of t
              lz := to_integer(t1_lz);
              y46 := shift_left(t1_x, lz);
              t2_m  <= y46(44 downto 21);
              t2_rb <= y46(20);
              t2_st <= t1_pre(lz);
              t2_e  <= to_unsigned(11 - lz, 4);

              -- T1: top bit of t and the sticky bits below the round bit, for each top bit
              if rem_r /= 0 then
                x45 := '0' & qacc & '1';
              else
                x45 := '0' & qacc & '0';
              end if;
              lz := 0;
              for k in 0 to 11 loop
                if qacc(32 + k) = '1' then lz := 11 - k; end if;
              end loop;
              -- (the loop runs from the lowest bit up: the last assignment is the top bit)
              t1_x  <= x45;
              t1_lz <= to_unsigned(lz, 4);
              for k in 0 to 11 loop
                if x45(19 - k downto 0) /= 0 then t1_pre(k) <= '1'; else t1_pre(k) <= '0'; end if;
              end loop;

              -- issue: remainder and carry of t for the next pixel, then t as quotient and remainder
              if issuing = '1' then
                alt := signed(resize(racc, 15)) + rminus;
                if alt >= 0 then
                  cyn  := '1';
                  racc <= unsigned(alt(12 downto 0));
                else
                  cyn  := '0';
                  racc <= racc + r_step;
                end if;
                rem_r <= racc;
                cy_r  <= cyn;
                cyv(0) := cy_r;
                if first = '1' then
                  qacc <= (others => '0');
                else
                  qacc <= qacc + q_step + resize(cyv, 44);
                end if;
                -- Z of the next pixel: add the quotient, and one more when the remainder sum reaches steps
                za := resize(z_acc, 15) + resize(zd_rem, 15);
                zn := zq;
                if za >= resize(steps, 15) then
                  za := za - resize(steps, 15);
                  zn := zq + 1;
                end if;
                z_acc <= za(13 downto 0);
                if z_neg = '1' then z_cur <= z_cur - zn; else z_cur <= z_cur + zn; end if;
                first <= '0';
                cnt   <= cnt - 1;
                if cnt = 1 then issuing <= '0'; end if;
              end if;
            end if;
            empty := issuing = '0' and vch = (vch'range => '0') and ov = '0';
            if empty then
              state <= S_DONE;
            end if;

          when S_DONE =>
            state <= S_IDLE;

        end case;
      end if;
    end if;
  end process;

end architecture rtl;
