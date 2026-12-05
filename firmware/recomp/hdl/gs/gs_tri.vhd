-------------------------------------------------------------------------------
-- Title      : GS triangle rasterizer: coverage and flat colour (PLAN M5)
-- File       : gs_tri.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Draws one TRIANGLE primitive with one colour (IIP = 0, no texture, no fog).
-- The unit gives the covered pixels as a stream. The rules are the rules of the
-- CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp: triangle, make_setup).
-- Inputs: SCISSOR, XYOFFSET, SCANMSK, the three XYZ2 values and RGBAQ of vertex 2.
-- The unit keeps a copy of the inputs at the start pulse.
-- Rules:
--   1. Position: (X - OFX) and (Y - OFY) in 1/16 pixel. X, Y and OF are 16 bits unsigned.
--   2. Area: (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0). Area = 0: no pixel.
--   3. The sample point of a pixel (x, y) is the point (x, y), not the pixel centre.
--   4. Box: x from ceil(min x) to ceil(max x) - 1, y from ceil(min y) to
--      ceil(max y) - 1, clipped to SCISSOR (SCAX0 <= x <= SCAX1, SCAY0 <= y <= SCAY1).
--   5. Edge function e of each edge at the sample point. The sign of the area makes
--      the inside positive. A pixel is inside if all three e are > 0. For e = 0, the
--      edge counts as inside if its gradient (gx, gy) has gx > 0, or gx = 0 and gy > 0.
--      (e0: gx = y1 - y2, gy = x2 - x1. e1: y2 - y0, x0 - x2. e2: y0 - y1, x1 - x0.)
--   6. SCANMSK 2 removes the even lines, SCANMSK 3 removes the odd lines.
--   7. Colour: R, G, B, A of RGBAQ of vertex 2 (the CPU GS uses it for IIP = 0).
-- The order of the pixels is line by line, left to right.
-- Float rule: the CPU GS uses float. The unit repeats it with integers (KNOWLEDGE.md K39
-- and K46). The positions are exact in float. A product of two position values has up
-- to 34 bits, but float keeps 24 bits. Thus float rounds each product to nearest even
-- at 24 bits (RN24). The edge value e is the float difference of two rounded products.
-- RN24 is monotonic, thus the sign of e is the order of the two rounded products: e = 0
-- if they are equal, also if the exact edge value is not 0. The unit does this for all
-- six products of a pixel and for the two products of the area. A shift by a power of two
-- does not change RN24, thus the unit does not scale the products. The rule is exact for
-- all 16-bit vertex positions. A box of any size works (the old limit was 180 pixels).
-- Not in this unit: Gouraud colour (IIP = 1), Z, fog, texture coordinates. See gs_tri_iip.
-- Interface: i_start (pulse, only if o_busy = 0) starts the unit. Then o_valid = 1
-- shows one pixel (o_x, o_y, o_rgba). The pixel passes if i_ready = 1 at the clock.
-- The unit gives one pixel in each clock. A pixel that is not inside costs one clock.
-- o_done is a pulse of 1 clock after the last pixel. o_valid is 0 with o_done.
-- Latency: 11 clocks from i_start to the first possible o_valid. The setup is a pipeline of
-- 6 steps and the scan has 4 stages (products, size, RN24, compare). o_done is a pulse of
-- 1 clock after the last pixel of the box. Each step has one operation between registers.
-- The six products of a pixel are 20 x 20 bits with a register at the output for the DSP.
-- A back pressure stop (o_valid = 1 and i_ready = 0) freezes the scan and all stages.
-- The unit does not take a new start pulse before o_done.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_tri is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_xyz0     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 0
    i_xyz1     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 1
    i_xyz2     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 2
    i_rgbaq    : in  std_logic_vector(63 downto 0);  -- RGBAQ of vertex 2
    o_busy     : out std_logic;
    o_done     : out std_logic;
    -- pixel stream
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);
    o_y        : out std_logic_vector(10 downto 0);
    o_rgba     : out std_logic_vector(31 downto 0)   -- R in bits 7..0, A in bits 31..24
  );
end entity gs_tri;

architecture rtl of gs_tri is

  type state_t is (S_IDLE, S_P1, S_P2, S_P3, S_P4, S_P5, S_P6, S_RUN, S_DRAIN, S_DONE);
  subtype coord_t is signed(19 downto 0);   -- position in 1/16 pixel or in pixel
  subtype prod_t  is signed(39 downto 0);   -- product of two coordinates
  subtype mag_t   is unsigned(39 downto 0); -- size of a product
  subtype rnd_t   is signed(41 downto 0);   -- product rounded to 24 bits
  type prod_arr_t is array (0 to 5) of prod_t;
  type mag_arr_t  is array (0 to 5) of mag_t;
  type rnd_arr_t  is array (0 to 5) of rnd_t;
  type crd_arr_t  is array (0 to 2) of coord_t;

  signal state    : state_t := S_IDLE;

  -- copy of the inputs
  signal r_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal r_off     : std_logic_vector(63 downto 0) := (others => '0');
  signal r_scanmsk : std_logic_vector(1 downto 0)  := (others => '0');
  signal r_xyz0    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz1    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz2    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_rgba    : std_logic_vector(31 downto 0) := (others => '0');

  -- setup results
  signal neg       : std_logic := '0';      -- area < 0
  signal minx      : coord_t := (others => '0');
  signal maxx      : coord_t := (others => '0');
  signal miny      : coord_t := (others => '0');
  signal maxy      : coord_t := (others => '0');
  signal tb        : std_logic_vector(2 downto 0) := (others => '0');  -- inside rule for e = 0
  signal ux, vy    : crd_arr_t := (others => (others => '0'));  -- vertex minus the first sample point

  -- scan position and the offsets of the vertices to the sample point (1/16 pixel)
  signal px, py    : coord_t := (others => '0');
  signal sx, sy    : crd_arr_t := (others => (others => '0'));

  -- setup pipeline registers
  -- step 1: vertex positions relative to the offset (1/16 pixel)
  signal x0, y0, x1, y1, x2, y2 : coord_t := (others => '0');
  -- step 2: differences, gradients and the corners of the box (1/16 pixel)
  signal ax, ay, bx, byy : coord_t := (others => '0');  -- x1-x0, y2-y0, x2-x0, y1-y0
  signal g0x, g0y        : coord_t := (others => '0');  -- y1-y2, x2-x1
  signal rminx, rmaxx, rminy, rmaxy : coord_t := (others => '0');
  -- step 3: box in pixel, products of the area
  signal cminx, cmaxx, cminy, cmaxy : coord_t := (others => '0');
  signal ma, mb          : prod_t := (others => '0');
  -- step 4: box with scissor, size of the area products
  signal sma, smb        : mag_t := (others => '0');
  signal nma, nmb        : std_logic := '0';
  -- step 5: area products rounded to 24 bits, flags
  signal rma, rmb        : rnd_t := (others => '0');
  signal empty           : std_logic := '0';

  -- scan pipeline. Stage 1: products. Stage 2: size of the products. Stage 3: rounded
  -- products. Stage 4: result (output register).
  signal v1, v2, v3, ov  : std_logic := '0';
  signal x1r, y1r, x2r, y2r, x3r, y3r, oxr, oyr : std_logic_vector(10 downto 0) := (others => '0');
  signal pr              : prod_arr_t := (others => (others => '0'));
  signal pm              : mag_arr_t := (others => (others => '0'));
  signal pn              : std_logic_vector(5 downto 0) := (others => '0');
  signal rr              : rnd_arr_t := (others => (others => '0'));
  signal oin             : std_logic := '0';
  signal en              : std_logic;

  function rel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return coord_t is
  begin
    return signed(resize(unsigned(v), 20)) - signed(resize(unsigned(o), 20));
  end function;

  -- ceil(v / 16)
  function ceil16(v : coord_t) return coord_t is
  begin
    return shift_right(v + 15, 4);
  end function;

  -- ceil(v / 16) - 1
  function ceil16m1(v : coord_t) return coord_t is
  begin
    return shift_right(v - 1, 4);
  end function;

  function smin(a, b : coord_t) return coord_t is
  begin
    if a < b then return a; else return b; end if;
  end function;

  function smax(a, b : coord_t) return coord_t is
  begin
    if a > b then return a; else return b; end if;
  end function;

  function sc(v : std_logic_vector(10 downto 0)) return coord_t is
  begin
    return signed(resize(unsigned(v), 20));
  end function;

  -- size of a product (the size of the most negative value fits in the result)
  function mag(p : prod_t) return mag_t is
  begin
    if p < 0 then
      return unsigned(-p);
    end if;
    return unsigned(p);
  end function;

  -- round to nearest even at 24 significant bits (float). The result has one bit more
  -- than the input. A value of 24 bits or less does not change. The loop goes over the
  -- constant positions of the top bit, thus it is a priority selection with fixed shifts.
  function rn24(x : mag_t) return unsigned is
    constant L : natural := x'length;
    variable r      : unsigned(L downto 0) := resize(x, L + 1);
    variable q      : unsigned(L downto 0);
    variable done   : boolean := false;
    variable sticky : boolean;
  begin
    for s in L - 24 downto 1 loop
      if x(L - 1 downto 24) = 0 then
        exit;   -- 24 bits or less: no rounding (fast path, same result)
      end if;
      if not done and x(23 + s) = '1' then
        done := true;
        q := resize(x(L - 1 downto s), L + 1);
        sticky := false;
        if s >= 2 then
          sticky := x(s - 2 downto 0) /= 0;
        end if;
        if x(s - 1) = '1' and (sticky or q(0) = '1') then
          q := q + 1;
        end if;
        r := shift_left(q, s);
      end if;
    end loop;
    return r;
  end function;

  -- rounded product with the sign
  function rsign(x : mag_t; n : std_logic) return rnd_t is
    variable m : rnd_t;
  begin
    m := signed(resize(rn24(x), 42));
    if n = '1' then
      return -m;
    end if;
    return m;
  end function;

  -- inside rule of one edge from the order of the two rounded products: ra - rb is the
  -- float edge value. n = 1 if the area is negative, t is the tie rule for e = 0
  function edge_in(ra : rnd_t; rb : rnd_t; n : std_logic; t : std_logic) return std_logic is
  begin
    if ra = rb then
      return t;
    end if;
    if n = '0' then
      if ra > rb then return '1'; else return '0'; end if;
    end if;
    if ra < rb then return '1'; else return '0'; end if;
  end function;

  -- tie rule: gradient (gx, gy) after the sign of the area
  function tie(gx : coord_t; gy : coord_t; n : std_logic) return std_logic is
  begin
    if n = '0' then
      if gx > 0 or (gx = 0 and gy > 0) then return '1'; end if;
    else
      if gx < 0 or (gx = 0 and gy < 0) then return '1'; end if;
    end if;
    return '0';
  end function;

begin

  en      <= '0' when ov = '1' and oin = '1' and i_ready = '0' else '1';
  o_busy  <= '0' when state = S_IDLE else '1';
  o_done  <= '1' when state = S_DONE else '0';
  o_valid <= ov and oin;
  o_x     <= oxr;
  o_y     <= oyr;
  o_rgba  <= r_rgba;

  process (clk)
    variable n : std_logic;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= S_IDLE;
        v1 <= '0'; v2 <= '0'; v3 <= '0'; ov <= '0';
      else

        -- scan pipeline (all stages stop together if the output waits)
        if en = '1' then
          -- stage 4: inside rule with the order of the rounded products, SCANMSK
          ov   <= v3;
          oxr  <= x3r;
          oyr  <= y3r;
          if (r_scanmsk = "10" and y3r(0) = '0') or (r_scanmsk = "11" and y3r(0) = '1') then
            oin <= '0';
          else
            oin <= edge_in(rr(0), rr(1), neg, tb(0)) and edge_in(rr(2), rr(3), neg, tb(1)) and
                   edge_in(rr(4), rr(5), neg, tb(2));
          end if;
          -- stage 3: round to 24 bits
          v3  <= v2;
          x3r <= x2r;
          y3r <= y2r;
          for k in 0 to 5 loop
            rr(k) <= rsign(pm(k), pn(k));
          end loop;
          -- stage 2: size of the products
          v2  <= v1;
          x2r <= x1r;
          y2r <= y1r;
          for k in 0 to 5 loop
            pm(k) <= mag(pr(k));
            if pr(k) < 0 then pn(k) <= '1'; else pn(k) <= '0'; end if;
          end loop;
          -- stage 1: products of the edge functions at the sample point
          if state = S_RUN then
            v1 <= '1';
          else
            v1 <= '0';
          end if;
          x1r <= std_logic_vector(px(10 downto 0));
          y1r <= std_logic_vector(py(10 downto 0));
          pr(0) <= sx(1) * sy(2);
          pr(1) <= sx(2) * sy(1);
          pr(2) <= sx(2) * sy(0);
          pr(3) <= sx(0) * sy(2);
          pr(4) <= sx(0) * sy(1);
          pr(5) <= sx(1) * sy(0);
        end if;

        case state is

          when S_IDLE =>
            if i_start = '1' then
              r_scissor <= i_scissor;
              r_off     <= i_xyoffset;
              r_scanmsk <= i_scanmsk;
              r_xyz0    <= i_xyz0(31 downto 0);
              r_xyz1    <= i_xyz1(31 downto 0);
              r_xyz2    <= i_xyz2(31 downto 0);
              r_rgba    <= i_rgbaq(31 downto 0);
              state     <= S_P1;
            end if;

          when S_P1 =>
            -- positions relative to the offset
            x0 <= rel(r_xyz0(15 downto 0),  r_off(15 downto 0));
            y0 <= rel(r_xyz0(31 downto 16), r_off(47 downto 32));
            x1 <= rel(r_xyz1(15 downto 0),  r_off(15 downto 0));
            y1 <= rel(r_xyz1(31 downto 16), r_off(47 downto 32));
            x2 <= rel(r_xyz2(15 downto 0),  r_off(15 downto 0));
            y2 <= rel(r_xyz2(31 downto 16), r_off(47 downto 32));
            state <= S_P2;

          when S_P2 =>
            -- differences and the corners of the box
            ax  <= x1 - x0;
            ay  <= y2 - y0;
            bx  <= x2 - x0;
            byy <= y1 - y0;
            g0x <= y1 - y2;
            g0y <= x2 - x1;
            rminx <= smin(x0, smin(x1, x2));
            rmaxx <= smax(x0, smax(x1, x2));
            rminy <= smin(y0, smin(y1, y2));
            rmaxy <= smax(y0, smax(y1, y2));
            state <= S_P3;

          when S_P3 =>
            -- box in pixel, products of the area
            cminx <= ceil16(rminx);
            cmaxx <= ceil16m1(rmaxx);
            cminy <= ceil16(rminy);
            cmaxy <= ceil16m1(rmaxy);
            ma <= ax * ay;
            mb <= bx * byy;
            state <= S_P4;

          when S_P4 =>
            -- clip the box to the scissor, size of the area products
            minx <= smax(sc(r_scissor(10 downto 0)),  cminx);
            maxx <= smin(sc(r_scissor(26 downto 16)), cmaxx);
            miny <= smax(sc(r_scissor(42 downto 32)), cminy);
            maxy <= smin(sc(r_scissor(58 downto 48)), cmaxy);
            sma  <= mag(ma);
            smb  <= mag(mb);
            if ma < 0 then nma <= '1'; else nma <= '0'; end if;
            if mb < 0 then nmb <= '1'; else nmb <= '0'; end if;
            state <= S_P5;

          when S_P5 =>
            -- area products rounded to 24 bits, flags, offsets of the vertices to the first sample point
            rma <= rsign(sma, nma);
            rmb <= rsign(smb, nmb);
            if minx > maxx or miny > maxy then empty <= '1'; else empty <= '0'; end if;
            ux(0) <= x0 - shift_left(minx, 4);
            ux(1) <= x1 - shift_left(minx, 4);
            ux(2) <= x2 - shift_left(minx, 4);
            vy(0) <= y0 - shift_left(miny, 4);
            vy(1) <= y1 - shift_left(miny, 4);
            vy(2) <= y2 - shift_left(miny, 4);
            state <= S_P6;

          when S_P6 =>
            -- sign of the float area, tie rules, start of the scan
            if rma < rmb then n := '1'; else n := '0'; end if;
            neg   <= n;
            tb(0) <= tie(g0x,  g0y,  n);
            tb(1) <= tie(ay,   -bx,  n);
            tb(2) <= tie(-byy, ax,   n);
            sx <= ux;
            sy <= vy;
            px <= minx;
            py <= miny;
            if rma = rmb or empty = '1' then
              state <= S_DONE;
            else
              state <= S_RUN;
            end if;

          when S_RUN =>
            if en = '1' then
              if px = maxx then
                sx <= ux;
                if py = maxy then
                  state <= S_DRAIN;
                else
                  px <= minx;
                  py <= py + 1;
                  for k in 0 to 2 loop
                    sy(k) <= sy(k) - 16;
                  end loop;
                end if;
              else
                px <= px + 1;
                for k in 0 to 2 loop
                  sx(k) <= sx(k) - 16;
                end loop;
              end if;
            end if;

          when S_DRAIN =>
            if v1 = '0' and v2 = '0' and v3 = '0' and en = '1' then
              state <= S_DONE;
            end if;

          when S_DONE =>
            state <= S_IDLE;

        end case;
      end if;
    end if;
  end process;

end architecture rtl;
