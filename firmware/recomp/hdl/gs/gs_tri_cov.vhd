-------------------------------------------------------------------------------
-- Title      : GS triangle coverage: 8 scan positions in each clock (PLAN_PERFORMANCE S1)
-- File       : gs_tri_cov.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-11
-------------------------------------------------------------------------------
-- Description:
-- Gives the positions (x, y) of the pixels of one TRIANGLE. The unit has no colour, no Z
-- and no texture. A triangle unit (gs_tri_iip with COV = true) takes the positions and
-- calculates the values of each pixel. Thus a position outside the triangle does not use
-- a clock of the pixel pipeline.
-- Rules: the rules of gs_tri.vhd and gs_tri_iip.vhd (CPU GS, raster.cpp: triangle).
--   Box, scissor, sample point, the float edge rule with RN24 products, the tie rule and
--   SCANMSK are the same. The order of the positions is line by line, left to right.
-- Method:
--   The unit goes through the box line by line. In each clock it tests N = 8 adjacent
--   positions of one line (lanes 0 to 7, x = base + lane). Each lane has the 6 products of
--   the 3 edge values (one DSP48E2 for each product, 17 x 17 bits, sizes without sign).
--   The stages are the stages t1 to t8 of gs_tri_iip:
--     s1  sizes and signs of the position differences
--     s2  products of the sizes
--     s3  one-hot code of the bits that RN24 removes
--     s4  guard, lsb and sticky bit, product with the low bits cleared
--     s5  rounded products
--     s6  order of the two rounded products of each edge (equal, less, zero)
--     s7  inside rule of each lane: the mask of 8 bits
--   A record (base x, y, mask) with a mask other than 0 goes into a FIFO of DEPTH records.
--   A serial stage gives the positions of a record, one position in each clock.
--   The area goes through lane 0 before the first line (the area is the edge value e0 at
--   vertex 0, as in gs_tri_iip). It gives the sign of the area and the tie rules. If the
--   float area is 0, the unit gives no position.
--   A line that SCANMSK removes uses one clock and gives no record.
-- Flow control: the pipeline does not stop. Each scan step takes one credit. A record
--   gives the credit back when it leaves the FIFO, or at s7 if its mask is 0.
-- Interface:
--   i_start (pulse) with the register values. A start pulse at any time stops the work
--   in progress and starts the new triangle.
--   o_valid, o_x, o_y: one position. The position passes at the clock edge with i_ready = 1.
--   o_fin = 1: the unit gave all positions of the triangle (o_valid is 0). o_fin is 0 from
--   the clock after i_start.
--   o_ev_step is a pulse for each scan step (8 positions), o_ev_rec for each record that
--   goes into the FIFO (counters).
-- Tile mode (i_tile = '1' at i_start, PLAN_PERFORMANCE S5): a scan step tests a tile of 4 x 2
--   positions. The tile origin has an x that is a multiple of 4 and a y that is a multiple of 2.
--   Lane j is the position (x + j mod 4, y + j / 4). The output gives one record for each tile
--   that has a pixel: o_x and o_y are the tile origin, o_mask has one bit for each lane.
--   The mask is 0 for a position outside the box and for a line that SCANMSK removes.
-- Box mode (i_box = '1' at i_start, PLAN_PERFORMANCE S6): each position of the box is a pixel (a SPRITE: the
--   three vertices are (X0, Y0), (X1, Y0), (X1, Y1) of the sprite). The edge rule is not used.
-- Diagonal order (i_diag = '1' at i_start, only with i_box = '1' and i_tile = '0', SCANMSK 0 or 1): the
--   positions come in the order of the diagonals d = (x - minx) + (y - miny), from d = 0. In a diagonal the
--   order is from the top to the bottom (y up, x down). Thus the positions (x - 1, y), (x, y - 1) and
--   (x - 1, y - 1) come before (x, y), and the positions of one diagonal do not depend on each other.
-- Span scan (generic SPAN = true, only the tile mode without the box mode, KNOWLEDGE K266): the scan of a tile line
--   starts at the first tile of the span of the line and stops after the tile of the last column of the span. The span
--   is the column range of the triangle in the two sample lines of the tile line, with a margin of 1 to 2 columns. The
--   mask test of each tile does not change, thus the records are the same as without the span scan.
--   Setup: for each edge (end a has the lower y) a serial divider gives the slope k = dx / dy with 16 fraction bits
--   (2 bits in each clock, 17 clocks). One product gives the x of the edge at the first sample line.
--   Each clock then gives the span of one tile line into a FIFO of 4 entries (3 stages). An edge counts in a tile line
--   if its y range touches the two sample lines. Its x values are the x at the two lines, or the end point if the line is
--   outside the edge. An empty span gives one tile at minx.
--   The scan loads the span of the next line in the clock of the last step of a line. If the FIFO is empty, the scan
--   waits. The error of k is below 2 ** -16, thus the error of an x value is below 2 / 16 pixel inside the edge.
--   A check of the simulation compares each span with the exact range of the triangle.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
-- synthesis translate_off
use ieee.math_real.all;
-- synthesis translate_on

entity gs_tri_cov is
  generic (
    SPAN : boolean := false   -- span scan of the tile mode (see the header)
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    i_start    : in  std_logic;
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_xy0      : in  std_logic_vector(31 downto 0);  -- X (15..0) and Y (31..16) of vertex 0
    i_xy1      : in  std_logic_vector(31 downto 0);
    i_xy2      : in  std_logic_vector(31 downto 0);
    i_tile     : in  std_logic := '0';               -- '1': tile mode (see the header)
    i_box      : in  std_logic := '0';               -- '1': box mode (see the header)
    i_diag     : in  std_logic := '0';               -- '1': diagonal order (see the header)
    o_mask     : out std_logic_vector(7 downto 0);   -- tile mode: the lanes of the tile
    o_fin      : out std_logic;
    -- position stream
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);
    o_y        : out std_logic_vector(10 downto 0);
    -- events for counters
    o_ev_step  : out std_logic;
    o_ev_rec   : out std_logic
  );
end entity gs_tri_cov;

architecture rtl of gs_tri_cov is

  constant N     : natural := 8;     -- lanes
  constant DEPTH : natural := 32;    -- credits and entries of the record FIFO

  type state_t is (C_IDLE, C_P1, C_P2, C_P3, C_P4, C_P5, C_P6, C_P7, C_RUN, C_DIAG, C_FIN);
  subtype coord_t is signed(19 downto 0);   -- position in 1/16 pixel or in pixel
  subtype crd_t   is signed(17 downto 0);   -- difference of two positions in 1/16 pixel
  subtype mag17_t is unsigned(16 downto 0); -- size of such a difference
  subtype prod_t  is unsigned(33 downto 0); -- product of two sizes
  subtype oh_t    is std_logic_vector(9 downto 0);
  type coord3_t  is array (0 to 2) of coord_t;
  type crd3_t    is array (0 to 2) of crd_t;
  type mag3_t    is array (0 to 2) of mag17_t;
  type lcrd_t    is array (0 to N - 1) of crd3_t;
  type lmag_t    is array (0 to N - 1) of mag3_t;
  type prod6_t   is array (0 to 5) of prod_t;
  type lprod_t   is array (0 to N - 1) of prod6_t;
  type oh6_t     is array (0 to 5) of oh_t;
  type loh_t     is array (0 to N - 1) of oh6_t;
  subtype bit3_t is std_logic_vector(0 to 2);
  subtype bit6_t is std_logic_vector(0 to 5);
  type lbit3_t   is array (0 to N - 1) of bit3_t;
  type lbit6_t   is array (0 to N - 1) of bit6_t;
  subtype pos_t  is std_logic_vector(10 downto 0);
  subtype lv_t   is std_logic_vector(N - 1 downto 0);
  subtype rec_t  is std_logic_vector(29 downto 0);   -- mask (29..22), y (21..11), base x (10..0)
  type fifo_t    is array (0 to DEPTH - 1) of rec_t;
  constant LV0   : lv_t := (others => '0');

  signal state     : state_t := C_IDLE;

  -- copy of the inputs
  signal r_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal r_off     : std_logic_vector(63 downto 0) := (others => '0');
  signal r_scanmsk : std_logic_vector(1 downto 0)  := (others => '0');
  signal r_xy0, r_xy1, r_xy2 : std_logic_vector(31 downto 0) := (others => '0');
  signal r_tile    : std_logic := '0';
  signal r_box, r_diag : std_logic := '0';
  -- diagonal order: the position, the first position of the diagonal, state
  signal dgx, dgy, dsx, dsy : coord_t := (others => '0');
  signal dg_act, dg_done : std_logic := '0';
  signal bx0, by0  : coord_t := (others => '0');         -- first scan position (the box corner, or the tile origin)
  signal sy2       : crd3_t := (others => (others => '0'));  -- line differences of the lanes 4 to 7
  signal asy1b     : mag3_t := (others => (others => '0'));
  signal nsy1b     : bit3_t := (others => '0');
  signal om        : lv_t := (others => '0');

  -- setup
  signal x0, y0, x1, y1, x2, y2 : coord_t := (others => '0');
  signal ax, ay, bx, byy : coord_t := (others => '0');   -- x1-x0, y2-y0, x2-x0, y1-y0
  signal g0x, g0y        : coord_t := (others => '0');   -- y1-y2, x2-x1
  signal rminx, rmaxx, rminy, rmaxy : coord_t := (others => '0');
  signal cminx, cmaxx, cminy, cmaxy : coord_t := (others => '0');
  signal minx, maxx, miny, maxy     : coord_t := (others => '0');
  signal empty     : std_logic := '0';
  signal ux, vy    : coord3_t := (others => (others => '0'));  -- vertex minus the first sample point
  signal uxl       : lcrd_t := (others => (others => (others => '0')));  -- the same for each lane
  signal neg       : std_logic := '0';
  signal tb        : std_logic_vector(2 downto 0) := (others => '0');
  signal dead      : std_logic := '0';     -- the float area is 0

  -- scan position: base x, y, the differences of each lane (x) and of the line (y)
  signal px, py    : coord_t := (others => '0');
  signal sxl       : lcrd_t := (others => (others => (others => '0')));
  signal sy        : crd3_t := (others => (others => '0'));
  signal iss       : std_logic;
  signal skip      : std_logic;            -- SCANMSK removes the line py
  signal area_go   : std_logic := '0';     -- the operands of the area are in lane 0
  signal cred      : natural range 0 to DEPTH := DEPTH;
  signal cok       : std_logic := '1';

  -- pipeline
  signal v1, v2, v3, v4, v5, v6 : std_logic := '0';
  signal a1, a2, a3, a4, a5, a6 : std_logic := '0';
  signal x1r, x2r, x3r, x4r, x5r, x6r : pos_t := (others => '0');
  signal y1r, y2r, y3r, y4r, y5r, y6r : pos_t := (others => '0');
  signal l1, l2, l3, l4, l5, l6 : lv_t := (others => '0');   -- lanes inside the box
  signal asx1      : lmag_t := (others => (others => (others => '0')));
  signal nsx1      : lbit3_t := (others => (others => '0'));
  signal asy1      : mag3_t := (others => (others => '0'));
  signal nsy1      : bit3_t := (others => '0');
  signal m2, m3, m4, r5 : lprod_t := (others => (others => (others => '0')));
  signal ns2, ns3, ns4, ns5 : lbit6_t := (others => (others => '0'));
  signal oh3, oh4  : loh_t := (others => (others => (others => '0')));
  signal g4, lb4, st4 : lbit6_t := (others => (others => '0'));
  signal eq6, lt6, zz6, es6, sa6 : lbit3_t := (others => (others => '0'));

  -- record FIFO and serial stage
  signal fifo      : fifo_t := (others => (others => '0'));
  signal wr_ptr, rd_ptr : natural range 0 to DEPTH - 1 := 0;
  signal fcnt      : natural range 0 to DEPTH := 0;
  signal rem_m     : lv_t := (others => '0');
  signal rem_x, rem_y : pos_t := (others => '0');
  signal ov        : std_logic := '0';
  signal ox, oy    : pos_t := (others => '0');
  signal fin_r     : std_logic := '0';

  -- span scan (SPAN = true, tile mode without box mode)
  constant KW    : natural := 36;          -- an x value: 1/16 pixel with 16 fraction bits, modulo 2 ** KW
  constant SPD   : natural := 4;           -- entries of the span FIFO
  subtype kx_t   is signed(KW - 1 downto 0);
  subtype col_t  is signed(15 downto 0);   -- a pixel column
  type kx3_t     is array (0 to 2) of kx_t;
  type col3_t    is array (0 to 2) of col_t;
  type q3_t      is array (0 to 2) of unsigned(33 downto 0);
  type r3_t      is array (0 to 2) of unsigned(18 downto 0);
  type d3_t      is array (0 to 2) of unsigned(17 downto 0);
  type sp_st_t   is (S_IDLE, S_DIV, S_MUL1, S_MUL2, S_MUL3, S_RUN, S_END);
  type spf_t     is array (0 to SPD - 1) of std_logic_vector(49 downto 0);  -- d (49..32), R (31..16), L (15..0)
  signal use_sp    : std_logic := '0';     -- the span scan is in use for this triangle
  signal sp_st     : sp_st_t := S_IDLE;
  signal sp_n      : natural range 0 to 17 := 0;
  signal e_on, e_ng : bit3_t := (others => '0');  -- edge not flat, slope below 0
  signal e_xa, e_ya, e_xb, e_yb : coord3_t := (others => (others => '0'));  -- end a has the lower y
  signal dv_n      : q3_t := (others => (others => '0'));  -- dividend bits (|dx| * 2 ** 16)
  signal dv_q      : q3_t := (others => (others => '0'));  -- quotient
  signal dv_r      : r3_t := (others => (others => '0'));  -- remainder
  signal dv_d      : d3_t := (others => (others => '0'));  -- divisor dy
  signal e_k       : kx3_t := (others => (others => '0'));  -- slope dx / dy with 16 fraction bits
  signal e_dy0     : coord3_t := (others => (others => '0'));  -- first line (16 * by0) minus ya
  signal e_acc     : kx3_t := (others => (others => '0'));  -- x of the edge at the line sp_s
  signal sp_s      : coord_t := (others => '0');            -- first sample line of the tile line, in 1/16 pixel
  signal sp_y      : coord_t := (others => '0');            -- the same in pixels
  signal sp1_v, sp2_v : std_logic := '0';
  signal sp1_lo, sp1_hi : col3_t := (others => (others => '0'));
  signal sp1_on    : bit3_t := (others => '0');
  signal sp2_lo, sp2_hi : col_t := (others => '0');
  signal sp2_on    : std_logic := '0';
  signal spf       : spf_t := (others => (others => '0'));
  signal sp_wr, sp_rd : unsigned(2 downto 0) := (others => '0');
  signal sp_have   : std_logic := '0';     -- the span of the line py is loaded (cur_r)
  signal cur_r     : coord_t := (others => '0');

  attribute use_dsp : string;
  attribute use_dsp of m2 : signal is "yes";

  function rel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return coord_t is
  begin
    return signed(resize(unsigned(v), 20)) - signed(resize(unsigned(o), 20));
  end function;

  function ceil16(v : coord_t) return coord_t is
  begin
    return shift_right(v + 15, 4);
  end function;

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

  -- synthesis translate_off
  -- Check of the span scan (simulation only): the exact column range of the triangle in the tile line at the
  -- pixel line y (sample lines y and y + 1), cut to mn .. mx. side 0: the first column, side 1: the last column.
  -- If no edge crosses the tile line, the result is mn.
  function span_chk(xa, ya, xb, yb, xc, yc : coord_t; y, mn, mx : coord_t; side : natural) return integer is
    type ia is array (0 to 2) of integer;
    constant X  : ia := (to_integer(xa), to_integer(xb), to_integer(xc));
    constant Yv : ia := (to_integer(ya), to_integer(yb), to_integer(yc));
    variable lo, hi, s0, s1, t, xv : real;
    variable seen : boolean := false;
    variable e2, l, r : integer;
  begin
    s0 := real(16 * to_integer(y)); s1 := s0 + 16.0;
    lo := 1.0e9; hi := -1.0e9;
    for e in 0 to 2 loop
      e2 := (e + 1) mod 3;
      if Yv(e) /= Yv(e2) then
        for q in 0 to 1 loop
          if q = 0 then t := s0; else t := s1; end if;
          if t < real(minimum(Yv(e), Yv(e2))) then t := real(minimum(Yv(e), Yv(e2))); end if;
          if t > real(maximum(Yv(e), Yv(e2))) then t := real(maximum(Yv(e), Yv(e2))); end if;
          if t >= s0 and t <= s1 then
            xv := real(X(e)) + real(X(e2) - X(e)) * (t - real(Yv(e))) / real(Yv(e2) - Yv(e));
            lo := realmin(lo, xv); hi := realmax(hi, xv); seen := true;
          end if;
        end loop;
      end if;
    end loop;
    if not seen then return to_integer(mn); end if;
    l := maximum(integer(floor(lo / 16.0)), to_integer(mn));
    r := minimum(integer(ceil(hi / 16.0)), to_integer(mx));
    if side = 0 then return l; else return r; end if;
  end function;
  -- synthesis translate_on

  -- tie rule: gradient (gx, gy) after the sign of the area
  function tie(gx : coord_t; gy : coord_t; an : std_logic) return std_logic is
  begin
    if an = '0' then
      if gx > 0 or (gx = 0 and gy > 0) then return '1'; end if;
    else
      if gx < 0 or (gx = 0 and gy < 0) then return '1'; end if;
    end if;
    return '0';
  end function;

  function absu(s : crd_t) return mag17_t is
  begin
    if s < 0 then
      return unsigned(resize(-s, 17));
    end if;
    return unsigned(resize(s, 17));
  end function;

  -- one-hot code of the number sh (1 to 10) of the bits that RN24 removes (bit 0: sh = 1)
  function onehot(m : prod_t) return oh_t is
    variable r   : oh_t := (others => '0');
    variable hit : std_logic := '0';
  begin
    for s in 10 downto 1 loop
      if hit = '0' and m(23 + s) = '1' then
        r(s - 1) := '1';
        hit := '1';
      end if;
    end loop;
    return r;
  end function;

  -- clear the bits below position sh
  function clear_low(m : prod_t; oh : oh_t) return prod_t is
    variable r  : prod_t := m;
    variable gt : std_logic;
  begin
    for i in 0 to 9 loop
      gt := '0';
      for s in 1 to 10 loop
        if s > i then gt := gt or oh(s - 1); end if;
      end loop;
      if gt = '1' then r(i) := '0'; end if;
    end loop;
    return r;
  end function;

  -- lowest bit of a mask (one-hot) and its index
  function low_bit(m : lv_t) return lv_t is
    variable r : lv_t := (others => '0');
  begin
    for i in 0 to N - 1 loop
      if m(i) = '1' then
        r(i) := '1';
        return r;
      end if;
    end loop;
    return r;
  end function;

  function low_idx(m : lv_t) return natural is
  begin
    for i in 0 to N - 1 loop
      if m(i) = '1' then return i; end if;
    end loop;
    return 0;
  end function;

begin

  skip <= '1' when r_tile = '0' and ((r_scanmsk = "10" and py(0) = '0') or (r_scanmsk = "11" and py(0) = '1')) else '0';
  iss  <= '1' when state = C_RUN and cok = '1' and skip = '0' and dead = '0' and (use_sp = '0' or sp_have = '1') else '0';

  o_valid   <= ov;
  o_x       <= ox;
  o_y       <= oy;
  o_mask    <= om;
  o_fin     <= fin_r;
  o_ev_step <= iss;

  ---------------------------------------------------------------------------
  -- setup and scan control
  ---------------------------------------------------------------------------
  p_fsm : process (clk)
    variable last_x, last_y : boolean;
    variable bxv, byv : coord_t;
    variable stx, sty : natural range 1 to N;
    variable lo : natural range 0 to N - 1;
    variable hd : std_logic_vector(49 downto 0);
    variable ny : coord_t;
  begin
    if rising_edge(clk) then
      area_go <= '0';
      if rst = '1' then
        state <= C_IDLE;
      else
        case state is

          when C_IDLE =>
            null;

          when C_P1 =>
            x0 <= rel(r_xy0(15 downto 0),  r_off(15 downto 0));
            y0 <= rel(r_xy0(31 downto 16), r_off(47 downto 32));
            x1 <= rel(r_xy1(15 downto 0),  r_off(15 downto 0));
            y1 <= rel(r_xy1(31 downto 16), r_off(47 downto 32));
            x2 <= rel(r_xy2(15 downto 0),  r_off(15 downto 0));
            y2 <= rel(r_xy2(31 downto 16), r_off(47 downto 32));
            state <= C_P2;

          when C_P2 =>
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
            state <= C_P3;

          when C_P3 =>
            cminx <= ceil16(rminx);
            cmaxx <= ceil16m1(rmaxx);
            cminy <= ceil16(rminy);
            cmaxy <= ceil16m1(rmaxy);
            -- the operands of the area: the products (x1-x0)(y2-y0) and (x2-x0)(y1-y0) are the
            -- products 0 and 1 of lane 0
            sxl(0)(0) <= (others => '0');
            sxl(0)(1) <= resize(ax, 18);
            sxl(0)(2) <= resize(bx, 18);
            sy(0)     <= (others => '0');
            sy(2)     <= resize(ay, 18);
            sy(1)     <= resize(byy, 18);
            sy2       <= (others => (others => '0'));
            area_go   <= '1';
            state <= C_P4;

          when C_P4 =>
            minx <= smax(sc(r_scissor(10 downto 0)),  cminx);
            maxx <= smin(sc(r_scissor(26 downto 16)), cmaxx);
            miny <= smax(sc(r_scissor(42 downto 32)), cminy);
            maxy <= smin(sc(r_scissor(58 downto 48)), cmaxy);
            state <= C_P5;

          when C_P5 =>
            if minx > maxx or miny > maxy then empty <= '1'; else empty <= '0'; end if;
            bxv := minx;
            byv := miny;
            if r_tile = '1' then
              bxv(1 downto 0) := "00";
              byv(0) := '0';
            end if;
            bx0 <= bxv;
            by0 <= byv;
            ux(0) <= x0 - shift_left(bxv, 4);
            ux(1) <= x1 - shift_left(bxv, 4);
            ux(2) <= x2 - shift_left(bxv, 4);
            vy(0) <= y0 - shift_left(byv, 4);
            vy(1) <= y1 - shift_left(byv, 4);
            vy(2) <= y2 - shift_left(byv, 4);
            state <= C_P6;

          when C_P6 =>
            for j in 0 to N - 1 loop
              if r_tile = '1' then lo := j mod 4; else lo := j; end if;
              for k in 0 to 2 loop
                uxl(j)(k) <= resize(ux(k) - 16 * lo, 18);
              end loop;
            end loop;
            state <= C_P7;

          when C_P7 =>
            sxl <= uxl;
            for k in 0 to 2 loop
              sy(k) <= resize(vy(k), 18);
              if r_tile = '1' then
                sy2(k) <= resize(vy(k) - 16, 18);
              else
                sy2(k) <= resize(vy(k), 18);
              end if;
            end loop;
            px <= bx0;
            py <= by0;
            if empty = '1' then
              state <= C_FIN;
            elsif r_diag = '1' then
              state <= C_DIAG;
            else
              state <= C_RUN;
            end if;

          when C_DIAG =>
            if dg_done = '1' then
              state <= C_FIN;
            end if;

          when C_RUN =>
            if r_tile = '1' then stx := 4; sty := 2; else stx := N; sty := 1; end if;
            if use_sp = '1' then
              last_x := px + stx > cur_r;
            else
              last_x := px + stx > maxx;
            end if;
            hd := spf(to_integer(sp_rd(1 downto 0)));
            last_y := py + sty > maxy;
            if dead = '1' then
              state <= C_FIN;
            elsif use_sp = '1' and sp_have = '0' then
              -- span scan: load the span of the line py
              if sp_wr /= sp_rd then
                px <= resize(signed(hd(15 downto 0)), 20);
                cur_r <= resize(signed(hd(31 downto 16)), 20);
                for j in 0 to N - 1 loop
                  for k in 0 to 2 loop
                    sxl(j)(k) <= uxl(j)(k) - signed(hd(49 downto 32));
                  end loop;
                end loop;
                sp_rd <= sp_rd + 1;
                sp_have <= '1';
                -- synthesis translate_off
                assert span_chk(x0, y0, x1, y1, x2, y2, py, minx, maxx, 0) > span_chk(x0, y0, x1, y1, x2, y2, py, minx, maxx, 1) or
                       (to_integer(signed(hd(15 downto 0))) <= span_chk(x0, y0, x1, y1, x2, y2, py, minx, maxx, 0) and
                        to_integer(signed(hd(31 downto 16))) >= span_chk(x0, y0, x1, y1, x2, y2, py, minx, maxx, 1))
                  report "gs_tri_cov: the span does not hold the line: L " & integer'image(to_integer(signed(hd(15 downto 0)))) &
                    " R " & integer'image(to_integer(signed(hd(31 downto 16)))) & " chk " &
                    integer'image(span_chk(x0, y0, x1, y1, x2, y2, py, minx, maxx, 0)) & " " &
                    integer'image(span_chk(x0, y0, x1, y1, x2, y2, py, minx, maxx, 1)) & " y " & integer'image(to_integer(py)) &
                    " v " & integer'image(to_integer(x0)) & " " & integer'image(to_integer(y0)) & " " &
                    integer'image(to_integer(x1)) & " " & integer'image(to_integer(y1)) & " " &
                    integer'image(to_integer(x2)) & " " & integer'image(to_integer(y2)) & " box " &
                    integer'image(to_integer(minx)) & " " & integer'image(to_integer(maxx)) & " " &
                    integer'image(to_integer(miny)) & " " & integer'image(to_integer(maxy)) severity failure;
                -- synthesis translate_on
              end if;
            elsif iss = '1' or skip = '1' then
              if last_x or skip = '1' then
                if use_sp = '1' then
                  -- the span of the next line, if it is in the FIFO
                  if sp_wr /= sp_rd then
                    px <= resize(signed(hd(15 downto 0)), 20);
                    cur_r <= resize(signed(hd(31 downto 16)), 20);
                    for j in 0 to N - 1 loop
                      for k in 0 to 2 loop
                        sxl(j)(k) <= uxl(j)(k) - signed(hd(49 downto 32));
                      end loop;
                    end loop;
                    sp_rd <= sp_rd + 1;
                    -- synthesis translate_off
                    ny := py + sty;
                    assert last_y or span_chk(x0, y0, x1, y1, x2, y2, ny, minx, maxx, 0) > span_chk(x0, y0, x1, y1, x2, y2, ny, minx, maxx, 1) or
                           (to_integer(signed(hd(15 downto 0))) <= span_chk(x0, y0, x1, y1, x2, y2, ny, minx, maxx, 0) and
                           to_integer(signed(hd(31 downto 16))) >= span_chk(x0, y0, x1, y1, x2, y2, ny, minx, maxx, 1))
                      report "gs_tri_cov: the span does not hold the line: L " & integer'image(to_integer(signed(hd(15 downto 0)))) &
                        " R " & integer'image(to_integer(signed(hd(31 downto 16)))) & " chk " &
                        integer'image(span_chk(x0, y0, x1, y1, x2, y2, ny, minx, maxx, 0)) & " " &
                        integer'image(span_chk(x0, y0, x1, y1, x2, y2, ny, minx, maxx, 1)) & " y " & integer'image(to_integer(ny)) &
                        " v " & integer'image(to_integer(x0)) & " " & integer'image(to_integer(y0)) & " " &
                        integer'image(to_integer(x1)) & " " & integer'image(to_integer(y1)) & " " &
                        integer'image(to_integer(x2)) & " " & integer'image(to_integer(y2)) & " box " &
                        integer'image(to_integer(minx)) & " " & integer'image(to_integer(maxx)) & " " &
                        integer'image(to_integer(miny)) & " " & integer'image(to_integer(maxy)) severity failure;
                    -- synthesis translate_on
                  else
                    sp_have <= '0';
                  end if;
                else
                  sxl <= uxl;
                  px  <= bx0;
                end if;
                py  <= py + sty;
                for k in 0 to 2 loop
                  sy(k)  <= sy(k) - 16 * sty;
                  sy2(k) <= sy2(k) - 16 * sty;
                end loop;
                if last_y then
                  state <= C_FIN;
                end if;
              else
                px <= px + stx;
                for j in 0 to N - 1 loop
                  for k in 0 to 2 loop
                    sxl(j)(k) <= sxl(j)(k) - 16 * stx;
                  end loop;
                end loop;
              end if;
            end if;

          when C_FIN =>
            null;

        end case;
        -- a start has priority. The registers of the data path do not use i_start, because i_start comes late
        -- (timing, KNOWLEDGE K266). Their values from the case above are not used after a start.
        if i_start = '1' then
          r_scissor <= i_scissor;
          r_off     <= i_xyoffset;
          r_scanmsk <= i_scanmsk;
          r_xy0     <= i_xy0;
          r_xy1     <= i_xy1;
          r_xy2     <= i_xy2;
          r_tile    <= i_tile;
          r_box     <= i_box;
          r_diag    <= i_diag and i_box and not i_tile;
          state     <= C_P1;
          if SPAN then use_sp <= i_tile and not i_box; else use_sp <= '0'; end if;
          sp_rd     <= (others => '0');
          sp_have   <= '0';
          area_go   <= '0';
        end if;
      end if;
    end if;
  end process p_fsm;

  ---------------------------------------------------------------------------
  -- pipeline s1 to s7. The stages do not stop.
  ---------------------------------------------------------------------------
  p_pipe : process (clk)
    variable ja, jb : natural;
    variable g, l, st, inc : std_logic;
    variable addv : prod_t;
    variable ra, rb : prod_t;
    variable zero, sd, ins : std_logic;
    variable lv : lv_t;
    variable cx, cy : coord_t;
  begin
    if rising_edge(clk) then
      -- s7 (in p_out) uses the registers of s6: the valid bit v6 goes with the order flags.
      -- s6: order of the two rounded products of each edge
      v6 <= v5; a6 <= a5; x6r <= x5r; y6r <= y5r; l6 <= l5;
      for j in 0 to N - 1 loop
        for i in 0 to 2 loop
          ra := r5(j)(2 * i);
          rb := r5(j)(2 * i + 1);
          if ra = rb then eq6(j)(i) <= '1'; else eq6(j)(i) <= '0'; end if;
          if ra < rb then lt6(j)(i) <= '1'; else lt6(j)(i) <= '0'; end if;
          if ra = 0 and rb = 0 then zz6(j)(i) <= '1'; else zz6(j)(i) <= '0'; end if;
          if ns5(j)(2 * i) = ns5(j)(2 * i + 1) then es6(j)(i) <= '1'; else es6(j)(i) <= '0'; end if;
          sa6(j)(i) <= ns5(j)(2 * i);
        end loop;
      end loop;
      -- s5: rounded products
      v5 <= v4; a5 <= a4; x5r <= x4r; y5r <= y4r; l5 <= l4;
      for j in 0 to N - 1 loop
        for p in 0 to 5 loop
          inc := g4(j)(p) and (st4(j)(p) or lb4(j)(p));
          addv := (others => '0');
          for s in 1 to 10 loop
            addv(s) := inc and oh4(j)(p)(s - 1);
          end loop;
          r5(j)(p) <= m4(j)(p) + addv;
        end loop;
      end loop;
      ns5 <= ns4;
      -- s4: clear the low bits, guard, lsb and sticky bit
      v4 <= v3; a4 <= a3; x4r <= x3r; y4r <= y3r; l4 <= l3;
      for j in 0 to N - 1 loop
        for p in 0 to 5 loop
          g := '0'; l := '0'; st := '0';
          for s in 1 to 10 loop
            if oh3(j)(p)(s - 1) = '1' then
              g := g or m3(j)(p)(s - 1);
              l := l or m3(j)(p)(s);
            end if;
          end loop;
          for s in 2 to 10 loop
            if oh3(j)(p)(s - 1) = '1' and m3(j)(p)(s - 2 downto 0) /= 0 then
              st := '1';
            end if;
          end loop;
          g4(j)(p) <= g; lb4(j)(p) <= l; st4(j)(p) <= st;
          m4(j)(p) <= clear_low(m3(j)(p), oh3(j)(p));
        end loop;
      end loop;
      oh4 <= oh3;
      ns4 <= ns3;
      -- s3: one-hot code of the rounding position
      v3 <= v2; a3 <= a2; x3r <= x2r; y3r <= y2r; l3 <= l2;
      m3 <= m2;
      for j in 0 to N - 1 loop
        for p in 0 to 5 loop
          oh3(j)(p) <= onehot(m2(j)(p));
        end loop;
      end loop;
      ns3 <= ns2;
      -- s2: products of the sizes
      v2 <= v1; a2 <= a1; x2r <= x1r; y2r <= y1r; l2 <= l1;
      for j in 0 to N - 1 loop
        for p in 0 to 5 loop
          case p is
            when 0 => ja := 1; jb := 2;
            when 1 => ja := 2; jb := 1;
            when 2 => ja := 2; jb := 0;
            when 3 => ja := 0; jb := 2;
            when 4 => ja := 0; jb := 1;
            when others => ja := 1; jb := 0;
          end case;
          if j < N / 2 then
            m2(j)(p)  <= asx1(j)(ja) * asy1(jb);
            ns2(j)(p) <= nsx1(j)(ja) xor nsy1(jb);
          else
            m2(j)(p)  <= asx1(j)(ja) * asy1b(jb);
            ns2(j)(p) <= nsx1(j)(ja) xor nsy1b(jb);
          end if;
        end loop;
      end loop;
      -- s1: sizes and signs of the differences, lanes inside the box
      v1 <= iss;
      a1 <= area_go;
      x1r <= std_logic_vector(px(10 downto 0));
      y1r <= std_logic_vector(py(10 downto 0));
      for j in 0 to N - 1 loop
        if r_tile = '1' then
          cx := px + (j mod 4);
          cy := py + (j / 4);
          if cx < minx or cx > maxx or cy < miny or cy > maxy or
             (r_scanmsk = "10" and j < 4) or (r_scanmsk = "11" and j >= 4) then
            lv(j) := '0';
          else
            lv(j) := '1';
          end if;
        elsif px + j > maxx then
          lv(j) := '0';
        else
          lv(j) := '1';
        end if;
        for k in 0 to 2 loop
          asx1(j)(k) <= absu(sxl(j)(k));
          if sxl(j)(k) < 0 then nsx1(j)(k) <= '1'; else nsx1(j)(k) <= '0'; end if;
        end loop;
      end loop;
      l1 <= lv;
      for k in 0 to 2 loop
        asy1(k) <= absu(sy(k));
        if sy(k) < 0 then nsy1(k) <= '1'; else nsy1(k) <= '0'; end if;
        asy1b(k) <= absu(sy2(k));
        if sy2(k) < 0 then nsy1b(k) <= '1'; else nsy1b(k) <= '0'; end if;
      end loop;
      if rst = '1' or i_start = '1' then
        v1 <= '0'; v2 <= '0'; v3 <= '0'; v4 <= '0'; v5 <= '0'; v6 <= '0';
        a1 <= '0'; a2 <= '0'; a3 <= '0'; a4 <= '0'; a5 <= '0'; a6 <= '0';
      end if;
    end if;
  end process p_pipe;

  ---------------------------------------------------------------------------
  -- s7: inside rule, record FIFO, serial stage, credits
  ---------------------------------------------------------------------------
  p_out : process (clk)
    variable zero, sd, ins : std_logic;
    variable mask : lv_t;
    variable push, pop, ret : std_logic;
    variable fc : natural range 0 to DEPTH;
    variable cr : natural range 0 to DEPTH;
    variable hd : rec_t;
    variable hm : lv_t;
    variable nv : std_logic;
  begin
    if rising_edge(clk) then
      push := '0'; pop := '0'; ret := '0';
      o_ev_rec <= '0';

      -- the area: sign, tie rules, zero flag (edge 0 of lane 0)
      if a6 = '1' then
        if es6(0)(0) = '1' then
          zero := eq6(0)(0);
          nv   := sa6(0)(0) xor lt6(0)(0);
        else
          zero := zz6(0)(0);
          nv   := sa6(0)(0);
        end if;
        neg   <= nv;
        tb(0) <= tie(g0x,  g0y,  nv);
        tb(1) <= tie(ay,   -bx,  nv);
        tb(2) <= tie(-byy, ax,   nv);
        dead  <= zero;
      end if;

      -- the mask of a scan step
      mask := (others => '0');
      for j in 0 to N - 1 loop
        ins := l6(j);
        for i in 0 to 2 loop
          if es6(j)(i) = '1' then
            zero := eq6(j)(i);
            sd   := sa6(j)(i) xor lt6(j)(i);
          else
            zero := zz6(j)(i);
            sd   := sa6(j)(i);
          end if;
          if r_box = '1' then
            null;
          elsif zero = '1' then
            ins := ins and tb(i);
          elsif sd /= neg then
            ins := '0';
          end if;
        end loop;
        mask(j) := ins;
      end loop;
      if v6 = '1' then
        if mask /= LV0 and dead = '0' then
          push := '1';
        else
          ret := '1';
        end if;
      end if;
      if push = '1' then
        fifo(wr_ptr) <= mask & y6r & x6r;
        wr_ptr <= (wr_ptr + 1) mod DEPTH;
        o_ev_rec <= '1';
      end if;

      -- serial stage: the next position comes from the rest of the record, else from the FIFO
      hd := fifo(rd_ptr);
      hm := hd(29 downto 22);
      if state = C_P7 then
        dgx <= minx; dgy <= miny; dsx <= minx; dsy <= miny;
        dg_act  <= r_diag and not empty;
        dg_done <= '0';
      end if;
      if ov = '0' or i_ready = '1' then
        if dg_act = '1' then
          -- diagonal order: one position in each clock
          ox <= std_logic_vector(dgx(10 downto 0));
          oy <= std_logic_vector(dgy(10 downto 0));
          ov <= '1';
          if dgx = minx or dgy = maxy then
            -- the next diagonal starts in the top line, then in the last column
            if dsx = maxx and dsy = maxy then
              dg_act  <= '0';
              dg_done <= '1';
            elsif dsx /= maxx then
              dsx <= dsx + 1; dgx <= dsx + 1; dgy <= dsy;
            else
              dsy <= dsy + 1; dgx <= dsx; dgy <= dsy + 1;
            end if;
          else
            dgx <= dgx - 1;
            dgy <= dgy + 1;
          end if;
        elsif rem_m /= LV0 then
          ox    <= std_logic_vector(unsigned(rem_x) + low_idx(rem_m));
          oy    <= rem_y;
          rem_m <= rem_m and not low_bit(rem_m);
          ov    <= '1';
        elsif fcnt /= 0 then
          if r_tile = '1' then
            ox    <= hd(10 downto 0);
            rem_m <= (others => '0');
          else
            ox    <= std_logic_vector(unsigned(hd(10 downto 0)) + low_idx(hm));
            rem_m <= hm and not low_bit(hm);
          end if;
          om    <= hm;
          oy    <= hd(21 downto 11);
          rem_x <= hd(10 downto 0);
          rem_y <= hd(21 downto 11);
          ov    <= '1';
          pop   := '1';
          rd_ptr <= (rd_ptr + 1) mod DEPTH;
        else
          ov <= '0';
        end if;
      end if;

      fc := fcnt;
      if push = '1' then fc := fc + 1; end if;
      if pop = '1' then fc := fc - 1; end if;
      fcnt <= fc;

      -- credits: one for each scan step in the pipeline or in the FIFO
      cr := cred;
      if iss = '1' then cr := cr - 1; end if;
      if ret = '1' then cr := cr + 1; end if;
      if pop = '1' then cr := cr + 1; end if;
      cred <= cr;
      if cr /= 0 then cok <= '1'; else cok <= '0'; end if;

      -- all positions are out: the scan is at its end, no step is in the pipeline or in the
      -- FIFO, and the serial stage is empty (after the last handshake)
      if state = C_FIN and cr = DEPTH and rem_m = LV0 and
         (ov = '0' or i_ready = '1') and fcnt = 0 then
        fin_r <= '1';
      else
        fin_r <= '0';
      end if;

      if rst = '1' or i_start = '1' then
        wr_ptr <= 0; rd_ptr <= 0; fcnt <= 0; cred <= DEPTH; cok <= '1';
        ov <= '0'; rem_m <= (others => '0'); fin_r <= '0'; dead <= '0';
        dg_act <= '0'; dg_done <= '0';
      end if;
    end if;
  end process p_out;

  ---------------------------------------------------------------------------
  -- span scan (SPAN = true): the first and the last column of each tile line
  ---------------------------------------------------------------------------
  g_span : if SPAN generate
    signal e_ac1 : kx3_t := (others => (others => '0'));  -- x of the edge at the line sp_s + 16
    signal e_mp  : kx3_t := (others => (others => '0'));  -- product (first line - ya) * k
  begin
    p_span : process (clk)
      variable r : unsigned(18 downto 0);
      variable q, nb : unsigned(33 downto 0);
      variable xa, ya, xb, yb, dxv, s1 : coord_t;
      variable act : boolean;
      variable v0, v1 : kx_t;
      variable c0, c1, lo, hi, l, rr : col_t;
      variable k : kx_t;
      variable infl : natural range 0 to 2;
      variable dd : signed(19 downto 0);
      variable pm : signed(KW + 19 downto 0);
    begin
      if rising_edge(clk) then
        sp1_v <= '0';
        sp2_v <= sp1_v;
        case sp_st is
          when S_IDLE | S_END =>
            null;

          when S_DIV =>
            -- restoring division, 2 quotient bits in each clock: |dx| * 2 ** 16 / dy
            for e in 0 to 2 loop
              r := dv_r(e); q := dv_q(e); nb := dv_n(e);
              for it in 0 to 1 loop
                r := r(17 downto 0) & nb(33);
                nb := nb(32 downto 0) & '0';
                if r >= ('0' & dv_d(e)) then
                  r := r - ('0' & dv_d(e));
                  q := q(32 downto 0) & '1';
                else
                  q := q(32 downto 0) & '0';
                end if;
              end loop;
              dv_r(e) <= r; dv_q(e) <= q; dv_n(e) <= nb;
            end loop;
            if sp_n = 16 then
              sp_st <= S_MUL1;
            else
              sp_n <= sp_n + 1;
            end if;

          when S_MUL1 =>
            for e in 0 to 2 loop
              k := resize(signed('0' & dv_q(e)), KW);
              if e_ng(e) = '1' then k := -k; end if;
              e_k(e) <= k;
              e_dy0(e) <= shift_left(by0, 4) - e_ya(e);
            end loop;
            sp_s <= shift_left(by0, 4);
            sp_y <= by0;
            sp_st <= S_MUL2;

          when S_MUL2 =>
            for e in 0 to 2 loop
              -- the low KW bits (modulo 2 ** KW). resize would keep the sign bit (KNOWLEDGE K266)
              pm := e_dy0(e) * e_k(e);
              e_mp(e) <= pm(KW - 1 downto 0);
            end loop;
            sp_st <= S_MUL3;

          when S_MUL3 =>
            for e in 0 to 2 loop
              e_acc(e) <= shift_left(resize(e_xa(e), KW), 16) + e_mp(e);
              e_ac1(e) <= shift_left(resize(e_xa(e), KW), 16) + e_mp(e) + shift_left(e_k(e), 4);
            end loop;
            sp_st <= S_RUN;

          when S_RUN =>
            infl := 0;
            if sp1_v = '1' then infl := infl + 1; end if;
            if sp2_v = '1' then infl := infl + 1; end if;
            if to_integer(sp_wr - sp_rd) + infl < SPD then
              -- stage 1: the columns of each edge in the tile line (sample lines sp_s and sp_s + 16)
              s1 := sp_s + 16;
              for e in 0 to 2 loop
                act := e_on(e) = '1' and not (s1 < e_ya(e)) and not (sp_s > e_yb(e));
                if sp_s <= e_ya(e) then v0 := shift_left(resize(e_xa(e), KW), 16); else v0 := e_acc(e); end if;
                if s1 >= e_yb(e) then v1 := shift_left(resize(e_xb(e), KW), 16); else v1 := e_ac1(e); end if;
                c0 := resize(shift_right(v0, 20), 16);
                c1 := resize(shift_right(v1, 20), 16);
                if act then
                  if c0 < c1 then sp1_lo(e) <= c0 - 1; sp1_hi(e) <= c1 + 2; else sp1_lo(e) <= c1 - 1; sp1_hi(e) <= c0 + 2; end if;
                  sp1_on(e) <= '1';
                else
                  sp1_lo(e) <= to_signed(32767, 16); sp1_hi(e) <= to_signed(-32768, 16);
                  sp1_on(e) <= '0';
                end if;
                e_acc(e) <= e_acc(e) + shift_left(e_k(e), 5);
                e_ac1(e) <= e_ac1(e) + shift_left(e_k(e), 5);
              end loop;
              sp1_v <= '1';
              sp_s <= sp_s + 32;
              sp_y <= sp_y + 2;
              if sp_y + 2 > maxy then
                sp_st <= S_END;
              end if;
            end if;
        end case;

        -- stage 2: the range of the three edges
        if sp1_v = '1' then
          lo := sp1_lo(0); hi := sp1_hi(0);
          for e in 1 to 2 loop
            if sp1_lo(e) < lo then lo := sp1_lo(e); end if;
            if sp1_hi(e) > hi then hi := sp1_hi(e); end if;
          end loop;
          sp2_lo <= lo; sp2_hi <= hi;
          sp2_on <= sp1_on(0) or sp1_on(1) or sp1_on(2);
        end if;

        -- stage 3: cut to the box, the first column on a tile, into the FIFO
        if sp2_v = '1' then
          l := sp2_lo; rr := sp2_hi;
          if l < resize(minx, 16) then l := resize(minx, 16); end if;
          if rr > resize(maxx, 16) then rr := resize(maxx, 16); end if;
          if sp2_on = '0' or rr < l then
            l := resize(minx, 16); rr := l;
          end if;
          l(1 downto 0) := "00";
          dd := shift_left(resize(l, 20) - bx0, 4);
          spf(to_integer(sp_wr(1 downto 0))) <= std_logic_vector(dd(17 downto 0)) & std_logic_vector(rr) & std_logic_vector(l);
          sp_wr <= sp_wr + 1;
        end if;

        -- start: the vertices are ready in C_P2. End a of each edge has the lower y.
        if state = C_P2 and use_sp = '1' then
          for e in 0 to 2 loop
            case e is
              when 0 => xa := x0; ya := y0; xb := x1; yb := y1;
              when 1 => xa := x1; ya := y1; xb := x2; yb := y2;
              when others => xa := x2; ya := y2; xb := x0; yb := y0;
            end case;
            if yb < ya then
              e_xa(e) <= xb; e_ya(e) <= yb; e_xb(e) <= xa; e_yb(e) <= ya;
              dxv := xa - xb;
              dv_d(e) <= unsigned(resize(ya - yb, 18));
            else
              e_xa(e) <= xa; e_ya(e) <= ya; e_xb(e) <= xb; e_yb(e) <= yb;
              dxv := xb - xa;
              dv_d(e) <= unsigned(resize(yb - ya, 18));
            end if;
            if ya = yb then e_on(e) <= '0'; else e_on(e) <= '1'; end if;
            if dxv < 0 then
              e_ng(e) <= '1';
              dv_n(e) <= unsigned(resize(-dxv, 18)) & to_unsigned(0, 16);
            else
              e_ng(e) <= '0';
              dv_n(e) <= unsigned(resize(dxv, 18)) & to_unsigned(0, 16);
            end if;
            dv_q(e) <= (others => '0');
            dv_r(e) <= (others => '0');
          end loop;
          sp_n <= 0;
          sp_st <= S_DIV;
        end if;

        if rst = '1' or i_start = '1' then
          sp_st <= S_IDLE;
          sp_wr <= (others => '0');
          sp1_v <= '0';
          sp2_v <= '0';
        end if;
      end if;
    end process p_span;
  end generate g_span;

end architecture rtl;
