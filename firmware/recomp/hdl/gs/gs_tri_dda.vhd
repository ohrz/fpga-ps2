-------------------------------------------------------------------------------
-- Title      : GS triangle attributes with integer planes (PLAN_PERFORMANCE S5)
-- File       : gs_tri_dda.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-11
-------------------------------------------------------------------------------
-- Description:
-- Gives the pixels of one TRIANGLE with colour, Z and the texture coordinate. The unit replaces
-- gs_tri_iip (COV = true) and gs_tri_stq in gs_core. It has the ports of the two units.
-- The coverage is the coverage of gs_tri_cov (exact rules of the CPU GS). The attributes
-- follow the integer model of the CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp,
-- PS2_GS_TRI_FIXED = 1). The unit gives the same bits as that model. It has no float unit.
-- Model (X, Y are the vertex positions minus XYOFFSET in 1/16 pixel):
--   A  = (X1 - X0) * (Y2 - Y0) - (X2 - X0) * (Y1 - Y0)
--   n  = number of bits of |A|,  R = floor(2^(RB + n - 1) / |A|), RB = 24
--   Each attribute c (integers c0, c1, c2 with F fraction bits and a word of W bits) is a plane:
--   NX = (c0 - c2) * (Y1 - Y2) + (c1 - c2) * (Y2 - Y0),  NY = (c0 - c2) * (X2 - X1) + (c1 - c2) * (X0 - X2)
--   DX = round(sign(A) * NX * R / 2^(n + 19 - F)),  DY the same with NY
--   O  = c2 * 2^F + floor((DX * (16 * minx - X2) + DY * (16 * miny - Y2)) / 16)
--   value(x, y) = O + (x - minx) * DX + (y - miny) * DY, a signed number of W bits (modulo 2^W)
--   minx and miny are the first column and the first line of the box of the triangle in the scissor area.
--   Colour (R, G, B, A): F = 12, W = 24. Pixel value: floor(value / 2^12), clamped to 0..255.
--     IIP = 0: the colour of vertex 2 at the three vertices.
--   Z: F = 16, W = 52. Pixel value: floor(value / 2^16), clamped to 0..2^32 - 1.
--   U, V (FST = 1): F = 12, W = 28. U8 = floor(value / 2^8), the texel coordinate with 8 fraction bits.
--   S, T, Q (FST = 0): a float that is not a normal number counts as 0. E is the largest exponent of the 9
--     floats. c = the 24-bit mantissa, shifted right by E minus its exponent, with the sign (cut toward 0).
--     F = 12, W = 40. s = floor(S value / 2^12), q = floor(Q value / 2^12), a q of 0 becomes 1.
--     U8 = floor(s * 2^(TW + 8) / q), clamped to -2^23..2^23 - 1. V8 the same with T and TH.
--     TW and TH are the fields of TEX0, a value above 10 gives 10.
-- Outputs of the coordinate port (as gs_tri_stq):
--   FST = 1: o_u, o_v = floor(U8 / 16) (the 12.4 form), o_sf, o_tf = the float U8 / 16.
--   FST = 0: o_s, o_t = the floats U8 / 2^(TW + 8) and V8 / 2^(TH + 8). gs_tex and gs_texlin_addr multiply
--            them with 2^TW and 2^TH. The products are exact.
-- Setup (one triangle): each attribute has its own multiplier (56 x 26 bits, 4 clocks) for its 8 products. Two own
--   multipliers (18 x 18 bits) give the area 2 clocks after the copy of the vertices. A serial divider (3 bits in
--   each clock, 9 clocks) then gives R at the same time as the products of NX and NY. The setup needs about
--   32 clocks from i_start to the first position.
-- Faster setup (SU_FAST = true, the same bits): the absolute area comes in S_PREP2. The first digit of the reciprocal
--   comes in R_PRE (the remainder 2^35 is below 2 * am, thus the digit is 1 only for am = 2^35). S_G starts in the
--   clock after the last digit. A second set of multipliers (set B) gives DY at the same time as DX and the second
--   product of O at the same time as the first. The rounding constant of DX and DY and the value c2 * 2^F of O are
--   added in the first adder stage of the multipliers. Thus the result stage shifts and adds only. About 24 clocks.
-- Second coverage unit (COV2 = true, needs PIPE): a queued start also starts the gs_tri_cov unit that does not give
--   records now. Its records stay in its FIFO. At the o_done of the raster stage the record port changes to that unit.
--   Thus the records of the queued triangle can come 2 clocks after o_done, not after the restart of gs_tri_cov.
-- Span scan (SPAN = true, KNOWLEDGE K266): each gs_tri_cov scans in each tile line only the columns of the triangle.
--   The records do not change.
-- Pixel (after the setup): gs_tri_cov gives a position. Three DSP stages give each plane value. The pixel
--   stream has a FIFO and a credit, thus the pipeline does not stop. The coordinate port has no back
--   pressure. Its latency is LAT_TQ clocks (two dividers of 23 stages, one quotient bit in each stage).
-- Interface:
--   i_start (pulse) with the register values. The unit keeps a copy. A start pulse at any time stops the
--   work in progress. o_busy is '1' from the clock after i_start to the clock of o_done.
--   o_valid, o_x, o_y, o_rgba, o_z: one pixel. It passes at the clock edge with i_ready = '1'.
--   o_done: a pulse of one clock after the last pixel. o_valid is '0' with o_done.
--   o_tq_ready = '1': the setup is complete. i_tq_valid, i_tq_x, i_tq_y: a pixel position (only if
--   o_tq_ready = '1'). o_tq_valid comes LAT_TQ clocks later with the coordinate of the pixel.
-- Tile mode (i_tile = '1' at i_start): gs_tri_cov gives tile records (4 x 2 positions, see its header) on
--   o_tr_valid, o_tr_x, o_tr_y, o_tr_mask with i_tr_ready, after the setup. The pixel stream gives no pixel.
--   The planes are on o_pl_o, o_pl_dx, o_pl_dy (attribute k at bits 52 * k + 51 to 52 * k), with o_minx,
--   o_miny, o_fst, o_twc and o_thc, for gs_dda_eval. They are valid while o_tq_ready = '1'.
--   o_done comes after the last record.
-- Setup pipe (PIPE = true, PLAN_PERFORMANCE S9b): the tile mode has a second set of plane registers (front). The
--   records of gs_tri_cov use the front planes (o_pl_*, o_minx, o_miny, o_fst, o_twc, o_thc).
--   A start pulse with i_tile = '1' while a tile triangle is in the raster stage (o_done did not come) is a queued
--   start. It does not stop the raster stage. The setup of the queued triangle runs in the clocks of the raster stage.
--   At the o_done of the raster stage, gs_tri_cov starts with the vertices of the queued triangle. When the setup
--   is complete and i_hold = '0' (gs_ttile has the copy of the front planes), the front planes change to the planes
--   of the queued triangle and o_swap gives a pulse. The records of the queued triangle come only after o_swap.
--   o_busy is '1' while a queued triangle waits. A second queued start before o_swap is not allowed.
--   A queued start is allowed only while o_qok = '1': the front planes have the values of the triangle in the raster
--   stage (its setup is complete) and no triangle waits. A queued start before the end of the setup of the triangle
--   before overwrites the setup registers before the front gets them, then the raster stage stops for all time.
-- Limits: no fog. The reset clears only the control state.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- One plane: o_v = i_o + i_x * i_dx + i_y * i_dy modulo 2^W. Latency 3 clocks. i_o, i_dx and i_dy must be stable.
entity gs_dda_plane is
  generic (
    W : positive := 24
  );
  port (
    clk  : in  std_logic;
    i_o  : in  std_logic_vector(W - 1 downto 0);
    i_dx : in  std_logic_vector(W - 1 downto 0);
    i_dy : in  std_logic_vector(W - 1 downto 0);
    i_x  : in  std_logic_vector(10 downto 0);
    i_y  : in  std_logic_vector(10 downto 0);
    o_v  : out std_logic_vector(W - 1 downto 0)
  );
end entity gs_dda_plane;

architecture rtl of gs_dda_plane is
  function min_n(a, b : natural) return natural is
  begin
    if a < b then return a; else return b; end if;
  end function;
  constant LO : natural := min_n(W, 26);          -- width of the low part of a step
  constant HI : natural := W - LO;                -- width of the high part (0: no high part)
  signal pxl, pyl : unsigned(LO + 10 downto 0) := (others => '0');
  signal lo_s     : unsigned(LO + 11 downto 0) := (others => '0');
  signal hi_s     : unsigned(W - 1 downto 0)   := (others => '0');   -- the high part at its position
  signal v        : unsigned(W - 1 downto 0)   := (others => '0');
begin
  process (clk)
  begin
    if rising_edge(clk) then
      pxl  <= unsigned(i_dx(LO - 1 downto 0)) * unsigned(i_x);
      pyl  <= unsigned(i_dy(LO - 1 downto 0)) * unsigned(i_y);
      lo_s <= resize(pxl, LO + 12) + resize(pyl, LO + 12);
      v    <= unsigned(i_o) + lo_s(min_n(W, LO + 12) - 1 downto 0) + hi_s;
    end if;
  end process;

  g_hi : if HI > 0 generate
    signal pxh, pyh : unsigned(HI + 10 downto 0) := (others => '0');
  begin
    process (clk)
      variable s : unsigned(HI + 10 downto 0);
    begin
      if rising_edge(clk) then
        pxh <= unsigned(i_dx(W - 1 downto LO)) * unsigned(i_x);
        pyh <= unsigned(i_dy(W - 1 downto LO)) * unsigned(i_y);
        s := pxh + pyh;
        hi_s <= (others => '0');
        hi_s(W - 1 downto LO) <= s(HI - 1 downto 0);
      end if;
    end process;
  end generate g_hi;

  o_v <= std_logic_vector(v);
end architecture rtl;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_tri_dda is
  generic (
    PIPE    : boolean := false;                      -- setup pipe of the tile mode (see the header)
    SU_FAST : boolean := false;                      -- faster setup, about 24 clocks (see the header, KNOWLEDGE K200)
    COV2    : boolean := false;                      -- second gs_tri_cov for the queued triangle (needs PIPE, K200)
    SPAN    : boolean := false                       -- span scan of gs_tri_cov in the tile mode (K266)
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_iip      : in  std_logic;                      -- PRIM.IIP
    i_fst      : in  std_logic;                      -- PRIM.FST
    i_tw       : in  std_logic_vector(3 downto 0);   -- TEX0.TW
    i_th       : in  std_logic_vector(3 downto 0);   -- TEX0.TH
    i_xyz0     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 0 (X 15..0, Y 31..16, Z 63..32)
    i_xyz1     : in  std_logic_vector(63 downto 0);
    i_xyz2     : in  std_logic_vector(63 downto 0);
    i_rgba0    : in  std_logic_vector(31 downto 0);  -- colour of vertex 0 (R 7..0, A 31..24)
    i_rgba1    : in  std_logic_vector(31 downto 0);
    i_rgba2    : in  std_logic_vector(31 downto 0);
    i_st0      : in  std_logic_vector(63 downto 0);  -- S (31..0) and T (63..32) of vertex 0, IEEE single
    i_st1      : in  std_logic_vector(63 downto 0);
    i_st2      : in  std_logic_vector(63 downto 0);
    i_q0       : in  std_logic_vector(31 downto 0);  -- Q of vertex 0, IEEE single
    i_q1       : in  std_logic_vector(31 downto 0);
    i_q2       : in  std_logic_vector(31 downto 0);
    i_uv0      : in  std_logic_vector(31 downto 0);  -- U (13..0) and V (29..16) of vertex 0
    i_uv1      : in  std_logic_vector(31 downto 0);
    i_uv2      : in  std_logic_vector(31 downto 0);
    o_busy     : out std_logic;
    o_done     : out std_logic;
    -- pixel stream
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);
    o_y        : out std_logic_vector(10 downto 0);
    o_rgba     : out std_logic_vector(31 downto 0);
    o_z        : out std_logic_vector(31 downto 0);
    -- coordinate port
    o_tq_ready : out std_logic;
    i_tq_valid : in  std_logic;
    i_tq_x     : in  std_logic_vector(10 downto 0);
    i_tq_y     : in  std_logic_vector(10 downto 0);
    o_tq_valid : out std_logic;
    o_u        : out std_logic_vector(15 downto 0);
    o_v        : out std_logic_vector(15 downto 0);
    o_s        : out std_logic_vector(31 downto 0);
    o_t        : out std_logic_vector(31 downto 0);
    o_sf       : out std_logic_vector(31 downto 0);
    o_tf       : out std_logic_vector(31 downto 0);
    -- events for counters: a clock without a position from gs_tri_cov after the setup, a scan step, a record
    o_ev_starve : out std_logic;
    o_ev_step   : out std_logic;
    o_ev_rec    : out std_logic;
    -- tile mode
    i_tile      : in  std_logic := '0';
    -- box mode and diagonal order of gs_tri_cov (a SPRITE: the vertices are (X0, Y0), (X1, Y0), (X1, Y1))
    i_box       : in  std_logic := '0';
    i_diag      : in  std_logic := '0';
    o_tr_valid  : out std_logic;
    i_tr_ready  : in  std_logic := '0';
    o_tr_x      : out std_logic_vector(10 downto 0);
    o_tr_y      : out std_logic_vector(10 downto 0);
    o_tr_mask   : out std_logic_vector(7 downto 0);
    o_pl_o      : out std_logic_vector(415 downto 0);
    o_pl_dx     : out std_logic_vector(415 downto 0);
    o_pl_dy     : out std_logic_vector(415 downto 0);
    o_minx      : out std_logic_vector(10 downto 0);
    o_miny      : out std_logic_vector(10 downto 0);
    o_fst       : out std_logic;
    o_twc       : out std_logic_vector(3 downto 0);
    o_thc       : out std_logic_vector(3 downto 0);
    -- setup pipe (PIPE = true)
    i_hold      : in  std_logic := '0';               -- '1': the front planes must stay (gs_ttile o_cwait)
    o_swap      : out std_logic;                      -- pulse: the queued triangle is now in the raster stage
    o_qok       : out std_logic                       -- '1': a queued start is allowed now
  );
end entity gs_tri_dda;

architecture rtl of gs_tri_dda is
  constant RB     : natural := 24;
  constant NDIV   : natural := 23;                  -- quotient bits of the coordinate dividers
  constant LAT_PX : natural := 5;                   -- position to FIFO write
  constant LAT_TQ : natural := 9 + NDIV;            -- position to o_tq_valid
  constant DEPTH  : natural := 16;                  -- pixel FIFO

  -- attribute numbers
  constant NA  : natural := 8;                      -- 0 R, 1 G, 2 B, 3 A, 4 Z, 5 S or U, 6 T or V, 7 Q
  constant A_Z : natural := 4;
  type t_c33 is array (0 to NA - 1) of signed(32 downto 0);
  type t_n52 is array (0 to NA - 1, 0 to 1) of signed(51 downto 0);
  type t_d56 is array (0 to NA - 1, 0 to 1) of signed(55 downto 0);
  type t_o52 is array (0 to NA - 1) of unsigned(51 downto 0);

  -- copies of the inputs
  signal r_iip, r_fst : std_logic := '0';
  signal r_tw, r_th   : unsigned(3 downto 0) := (others => '0');
  signal r_sc, r_off  : std_logic_vector(63 downto 0) := (others => '0');
  signal r_xyz0, r_xyz1, r_xyz2 : std_logic_vector(63 downto 0) := (others => '0');
  signal r_c0, r_c1, r_c2       : std_logic_vector(31 downto 0) := (others => '0');
  signal r_st0, r_st1, r_st2    : std_logic_vector(63 downto 0) := (others => '0');
  signal r_q0, r_q1, r_q2       : std_logic_vector(31 downto 0) := (others => '0');
  signal r_uv0, r_uv1, r_uv2    : std_logic_vector(31 downto 0) := (others => '0');

  -- setup state
  type t_state is (S_IDLE, S_PREP0, S_PREP1, S_PREP2, S_N, S_WG, S_G, S_WO, S_O, S_WV, S_VALID);
  signal state : t_state := S_IDLE;
  signal cnt   : unsigned(1 downto 0) := (others => '0');
  signal x2r, y2r : signed(17 downto 0) := (others => '0');
  signal dx1, dy1, dx2, dy2 : signed(17 downto 0) := (others => '0');
  signal ky12, ky20, kx21, kx02 : signed(17 downto 0) := (others => '0');
  signal mnx_raw, mny_raw : signed(17 downto 0) := (others => '0');
  signal minx, miny : unsigned(10 downto 0) := (others => '0');
  signal oxr, oyr   : signed(17 downto 0) := (others => '0');
  signal c0a, c1a, c2a : t_c33 := (others => (others => '0'));
  signal narr : t_n52 := (others => (others => (others => '0')));
  signal darr : t_d56 := (others => (others => (others => '0')));
  signal oarr : t_o52 := (others => (others => '0'));
  signal pv   : std_logic := '0';                   -- the planes are valid

  -- float to fixed point of S, T, Q
  type t_f9 is array (0 to 8) of std_logic_vector(31 downto 0);
  signal fl      : t_f9;
  signal em_a, em_b, em_c, emax : unsigned(7 downto 0) := (others => '0');

  -- area and reciprocal
  signal area    : signed(36 downto 0) := (others => '0');
  signal ap1, ap2 : signed(35 downto 0) := (others => '0');   -- (X1 - X0) * (Y2 - Y0) and (X2 - X0) * (Y1 - Y0)
  signal a_neg   : std_logic := '0';
  signal absa    : unsigned(35 downto 0) := (others => '0');
  signal am      : unsigned(35 downto 0) := (others => '0');
  type t_mul7 is array (1 to 7) of unsigned(38 downto 0);
  signal amk     : t_mul7 := (others => (others => '0'));       -- k * am
  signal nsh     : unsigned(5 downto 0) := (others => '0');   -- n + 2
  type t_rs is (R_IDLE, R_ABS, R_NORM, R_PRE, R_DIV, R_OK);
  signal rs      : t_rs := R_IDLE;
  signal r_rem   : unsigned(38 downto 0) := (others => '0');
  signal r_q     : unsigned(25 downto 0) := (others => '0');
  signal r_cnt   : unsigned(3 downto 0) := (others => '0');

  -- multipliers: one for each attribute, 56 x 26 bits signed, 4 clocks. All multipliers work in step.
  type t_kind is (K_NONE, K_N, K_G, K_O);
  type t_tag is record
    k   : t_kind;
    ax  : natural range 0 to 1;
    sec : std_logic;
  end record;
  constant TAG0 : t_tag := (k => K_NONE, ax => 0, sec => '0');
  type t_tags is array (1 to 4) of t_tag;
  signal mt      : t_tags := (others => TAG0);
  type t_ma  is array (0 to NA - 1) of signed(55 downto 0);
  type t_mb  is array (0 to NA - 1) of signed(25 downto 0);
  type t_p44 is array (0 to NA - 1) of signed(43 downto 0);
  type t_p31 is array (0 to NA - 1) of signed(30 downto 0);
  type t_s62 is array (0 to NA - 1) of signed(61 downto 0);
  type t_s48 is array (0 to NA - 1) of signed(47 downto 0);
  type t_p82 is array (0 to NA - 1) of signed(81 downto 0);
  type t_t52 is array (0 to NA - 1) of signed(51 downto 0);
  type t_t56 is array (0 to NA - 1) of unsigned(55 downto 0);
  type t_g57 is array (0 to NA - 1) of signed(56 downto 0);
  signal ma_r    : t_ma := (others => (others => '0'));
  signal mb_r    : t_mb := (others => (others => '0'));
  signal p0, p1, p2 : t_p44 := (others => (others => '0'));
  signal p3      : t_p31 := (others => (others => '0'));
  signal s01     : t_s62 := (others => (others => '0'));
  signal s23     : t_s48 := (others => (others => '0'));
  signal mp      : t_p82 := (others => (others => '0'));
  signal ntmp    : t_t52 := (others => (others => '0'));
  signal otmp    : t_t56 := (others => (others => '0'));
  signal g_t     : t_g57 := (others => (others => '0'));
  signal g_v     : std_logic := '0';
  signal g_ax    : natural range 0 to 1 := 0;
  signal n_last, g_last, o_last : std_logic := '0';
  -- second set of multipliers (SU_FAST)
  signal ma2_r   : t_ma := (others => (others => '0'));
  signal mb2_r   : t_mb := (others => (others => '0'));
  signal q0, q1, q2 : t_p44 := (others => (others => '0'));
  signal q3      : t_p31 := (others => (others => '0'));
  signal s01b    : t_s62 := (others => (others => '0'));
  signal s23b    : t_s48 := (others => (others => '0'));
  signal mpb     : t_p82 := (others => (others => '0'));
  signal rc_z, rc_o : signed(61 downto 0) := (others => '0');   -- rounding constants of DX and DY
  signal ov56    : t_t56 := (others => (others => '0'));          -- c2 * 2^F * 16 of each attribute

  -- coverage
  signal cv_fin, cv_valid, cv_ready : std_logic;
  signal cv_x, cv_y : std_logic_vector(10 downto 0);
  signal cv_step, cv_rec : std_logic;
  signal cv_mask : std_logic_vector(7 downto 0);
  signal r_tile  : std_logic := '0';

  -- setup pipe
  signal qstart, dstart, cstart, swap : std_logic;
  signal qok     : std_logic;
  signal qd      : std_logic := '0';                -- a queued triangle waits (its setup runs or is complete)
  signal qc      : std_logic := '0';                -- gs_tri_cov runs for the queued triangle, the front is old
  signal dir     : std_logic := '1';                -- the setup registers belong to the front
  signal fv      : std_logic := '0';                -- the front planes are valid
  signal r_scm   : std_logic_vector(1 downto 0) := (others => '0');
  signal r_box, r_diag : std_logic := '0';
  signal f_o, f_dx, f_dy : std_logic_vector(415 downto 0) := (others => '0');
  signal f_minx, f_miny  : std_logic_vector(10 downto 0) := (others => '0');
  signal f_fst   : std_logic := '0';
  signal f_tw, f_th : std_logic_vector(3 downto 0) := (others => '0');
  signal pl_o, pl_dx, pl_dy : std_logic_vector(415 downto 0);
  signal cv_start : std_logic;
  signal cv_sc, cv_off : std_logic_vector(63 downto 0);
  signal cv_scm  : std_logic_vector(1 downto 0);
  signal cv_xy0, cv_xy1, cv_xy2 : std_logic_vector(31 downto 0);
  signal cv_tile, cv_box, cv_diag : std_logic;

  -- pixel pipeline
  type t_pos is array (1 to LAT_PX) of std_logic_vector(21 downto 0);
  signal ps_v    : std_logic_vector(1 to LAT_PX) := (others => '0');
  signal ps_xy   : t_pos := (others => (others => '0'));
  signal e_dx, e_dy : std_logic_vector(10 downto 0) := (others => '0');
  type t_v24 is array (0 to 3) of std_logic_vector(23 downto 0);
  signal vcol    : t_v24;
  signal vz      : std_logic_vector(51 downto 0);
  signal c_rgba, c_z : std_logic_vector(31 downto 0) := (others => '0');
  type t_fifo is array (0 to DEPTH - 1) of std_logic_vector(85 downto 0);
  signal fifo    : t_fifo := (others => (others => '0'));
  signal f_wr, f_rd : unsigned(3 downto 0) := (others => '0');
  signal f_cnt   : unsigned(4 downto 0) := (others => '0');
  signal infl    : unsigned(4 downto 0) := (others => '0');
  signal ov      : std_logic := '0';
  signal od      : std_logic_vector(85 downto 0) := (others => '0');
  signal take, f_pop : std_logic;
  signal busy_r, arm, done_r : std_logic := '0';

  -- coordinate pipeline
  signal q_v     : std_logic_vector(1 to LAT_TQ) := (others => '0');
  signal t_dx, t_dy : std_logic_vector(10 downto 0) := (others => '0');
  signal vs, vt, vq : std_logic_vector(39 downto 0);
  signal mag_u, mag_v, dmag : unsigned(27 downto 0) := (others => '0');
  signal sg_u, sg_v : std_logic := '0';
  type t_rem is array (0 to NDIV) of unsigned(28 downto 0);
  type t_dv  is array (0 to NDIV) of unsigned(27 downto 0);
  type t_q   is array (0 to NDIV) of unsigned(22 downto 0);
  signal du_rem, dv_rem : t_rem := (others => (others => '0'));
  signal dd      : t_dv := (others => (others => '0'));
  signal du_num, dv_num, du_q, dv_q : t_q := (others => (others => '0'));
  signal du_sg, dv_sg, du_sat, dv_sat : std_logic_vector(0 to NDIV) := (others => '0');
  signal u8, v8  : signed(23 downto 0) := (others => '0');
  signal fu_mag, fv_mag : unsigned(23 downto 0) := (others => '0');
  signal fu_sg, fv_sg   : std_logic := '0';
  signal fu_i, fv_i     : std_logic_vector(15 downto 0) := (others => '0');
  signal tw_c, th_c     : unsigned(3 downto 0);

  function rel(p, o : std_logic_vector(15 downto 0)) return signed is
  begin
    return signed(resize(unsigned(p), 18)) - signed(resize(unsigned(o), 18));
  end function;

  function min3(a, b, c : signed(17 downto 0)) return signed is
    variable m : signed(17 downto 0);
  begin
    m := a;
    if b < m then m := b; end if;
    if c < m then m := c; end if;
    return m;
  end function;

  -- first pixel of the box: the maximum of the scissor value and ceil(m / 16)
  function box_min(m : signed(17 downto 0); sc : std_logic_vector(10 downto 0)) return unsigned is
    variable c : signed(18 downto 0);
    variable q : signed(14 downto 0);
  begin
    c := resize(m, 19) + 15;
    q := c(18 downto 4);
    if q < signed(resize(unsigned(sc), 15)) then
      return unsigned(sc);
    end if;
    return unsigned(q(10 downto 0));
  end function;

  function f_exp(f : std_logic_vector(31 downto 0)) return unsigned is
  begin
    if f(30 downto 23) = x"FF" then
      return x"00";
    end if;
    return unsigned(f(30 downto 23));
  end function;

  function max8(a, b : unsigned(7 downto 0)) return unsigned is
  begin
    if a > b then return a; else return b; end if;
  end function;

  function lz24(m : unsigned(23 downto 0)) return unsigned is
  begin
    for i in 23 downto 0 loop
      if m(i) = '1' then
        return to_unsigned(23 - i, 5);
      end if;
    end loop;
    return to_unsigned(0, 5);
  end function;

  -- IEEE single of (-1)^sg * mag * 2^-eo, mag has lz leading zeros (mag = 0 gives +0)
  function mk_float(sg : std_logic; mag : unsigned(23 downto 0); lz : unsigned(4 downto 0); eo : natural) return std_logic_vector is
    variable m : unsigned(23 downto 0);
    variable e : unsigned(7 downto 0);
  begin
    if mag = 0 then
      return x"00000000";
    end if;
    m := shift_left(mag, to_integer(lz));
    e := to_unsigned(127 + 23 - eo, 8) - resize(lz, 8);
    return sg & std_logic_vector(e) & std_logic_vector(m(22 downto 0));
  end function;

  function clamp10(v : unsigned(3 downto 0)) return unsigned is
  begin
    if v > 10 then return to_unsigned(10, 4); else return v; end if;
  end function;
begin
  tw_c <= clamp10(r_tw);
  th_c <= clamp10(r_th);

  -- Setup pipe: a queued start (qstart) does not touch gs_tri_cov and the pixel stream. gs_tri_cov starts for the
  -- queued triangle at the o_done of the raster stage (cstart) with the copies of the start values.
  qstart <= '1' when PIPE and i_start = '1' and i_tile = '1' and busy_r = '1' and r_tile = '1' and qd = '0' else '0';
  qok    <= '1' when PIPE and busy_r = '1' and r_tile = '1' and qd = '0' and dir = '1' and fv = '1' else '0';
  o_qok  <= qok;
  dstart <= i_start and not qstart;
  cstart <= '1' when PIPE and qd = '1' and qc = '0' and done_r = '1' else '0';
  swap   <= '1' when PIPE and qc = '1' and pv = '1' and i_hold = '0' else '0';
  o_swap <= swap;
  -- synthesis translate_off
  p_chk_pipe : process (clk)
  begin
    if rising_edge(clk) then
      assert not (PIPE and i_start = '1' and i_tile = '1' and qd = '1')
        report "gs_tri_dda: a second queued start" severity failure;
      assert not (qstart = '1' and qok = '0')
        report "gs_tri_dda: a queued start before the end of the setup of the triangle before" severity failure;
    end if;
  end process p_chk_pipe;
  -- synthesis translate_on
  g_cov1 : if not COV2 generate
    cv_start <= dstart or cstart;
    cv_sc    <= r_sc when cstart = '1' else i_scissor;
    cv_off   <= r_off when cstart = '1' else i_xyoffset;
    cv_scm   <= r_scm when cstart = '1' else i_scanmsk;
    cv_xy0   <= r_xyz0(31 downto 0) when cstart = '1' else i_xyz0(31 downto 0);
    cv_xy1   <= r_xyz1(31 downto 0) when cstart = '1' else i_xyz1(31 downto 0);
    cv_xy2   <= r_xyz2(31 downto 0) when cstart = '1' else i_xyz2(31 downto 0);
    cv_tile  <= '1' when cstart = '1' else i_tile;
    cv_box   <= r_box when cstart = '1' else i_box;
    cv_diag  <= r_diag when cstart = '1' else i_diag;

    u_cov : entity work.gs_tri_cov
      generic map (SPAN => SPAN)
      port map (
        clk => clk, rst => rst, i_start => cv_start,
        i_scissor => cv_sc, i_xyoffset => cv_off, i_scanmsk => cv_scm,
        i_xy0 => cv_xy0, i_xy1 => cv_xy1, i_xy2 => cv_xy2,
        i_tile => cv_tile, i_box => cv_box, i_diag => cv_diag, o_mask => cv_mask,
        o_fin => cv_fin, o_valid => cv_valid, i_ready => cv_ready, o_x => cv_x, o_y => cv_y,
        o_ev_step => cv_step, o_ev_rec => cv_rec);
  end generate g_cov1;

  -- COV2: unit sel gives the records. A direct start starts unit sel, a queued start the other unit. cstart
  -- changes sel (the other unit already has the records of the queued triangle).
  g_cov2 : if COV2 generate
    type t_m8 is array (0 to 1) of std_logic_vector(7 downto 0);
    type t_c11 is array (0 to 1) of std_logic_vector(10 downto 0);
    signal c_start, c_fin, c_valid, c_ready, c_step, c_rec : std_logic_vector(0 to 1);
    signal c_mask : t_m8;
    signal c_x, c_y : t_c11;
    signal sel : natural range 0 to 1 := 0;
  begin
    assert PIPE report "gs_tri_dda: COV2 needs PIPE" severity failure;
    g_u : for u in 0 to 1 generate
      c_start(u) <= dstart when u = sel else qstart;
      c_ready(u) <= cv_ready when u = sel else '0';
      u_cov : entity work.gs_tri_cov
        generic map (SPAN => SPAN)
        port map (
          clk => clk, rst => rst, i_start => c_start(u),
          i_scissor => i_scissor, i_xyoffset => i_xyoffset, i_scanmsk => i_scanmsk,
          i_xy0 => i_xyz0(31 downto 0), i_xy1 => i_xyz1(31 downto 0), i_xy2 => i_xyz2(31 downto 0),
          i_tile => i_tile, i_box => i_box, i_diag => i_diag, o_mask => c_mask(u),
          o_fin => c_fin(u), o_valid => c_valid(u), i_ready => c_ready(u), o_x => c_x(u), o_y => c_y(u),
          o_ev_step => c_step(u), o_ev_rec => c_rec(u));
    end generate g_u;
    cv_fin   <= c_fin(sel);
    cv_valid <= c_valid(sel);
    cv_mask  <= c_mask(sel);
    cv_x     <= c_x(sel);
    cv_y     <= c_y(sel);
    cv_step  <= c_step(0) or c_step(1);
    cv_rec   <= c_rec(0) or c_rec(1);
    p_sel : process (clk)
    begin
      if rising_edge(clk) then
        if cstart = '1' then
          sel <= 1 - sel;
        end if;
        if rst = '1' then
          sel <= 0;
        end if;
      end if;
    end process p_sel;
  end generate g_cov2;

  -- tile mode: the records and the planes
  p_tile : process (clk)
  begin
    if rising_edge(clk) then
      if dstart = '1' then
        r_tile <= i_tile;
      end if;
    end if;
  end process p_tile;
  o_tr_x     <= cv_x;
  o_tr_y     <= cv_y;
  o_tr_mask  <= cv_mask;
  g_plo : for k in 0 to NA - 1 generate
    pl_o(52 * k + 51 downto 52 * k)  <= std_logic_vector(oarr(k));
    pl_dx(52 * k + 51 downto 52 * k) <= std_logic_vector(darr(k, 0)(51 downto 0));
    pl_dy(52 * k + 51 downto 52 * k) <= std_logic_vector(darr(k, 1)(51 downto 0));
  end generate g_plo;
  g_nopipe : if not PIPE generate
    o_tr_valid <= cv_valid and pv and r_tile;
    o_pl_o  <= pl_o;
    o_pl_dx <= pl_dx;
    o_pl_dy <= pl_dy;
    o_minx  <= std_logic_vector(minx);
    o_miny  <= std_logic_vector(miny);
    o_fst   <= r_fst;
    o_twc   <= std_logic_vector(tw_c);
    o_thc   <= std_logic_vector(th_c);
  end generate g_nopipe;
  -- Setup pipe: the front registers follow the setup registers while dir = '1'. A queued start sets dir to '0',
  -- the swap sets it to '1' again.
  g_pipe : if PIPE generate
    o_tr_valid <= cv_valid and fv and r_tile and not qc;
    o_pl_o  <= f_o;
    o_pl_dx <= f_dx;
    o_pl_dy <= f_dy;
    o_minx  <= f_minx;
    o_miny  <= f_miny;
    o_fst   <= f_fst;
    o_twc   <= f_tw;
    o_thc   <= f_th;
    p_front : process (clk)
    begin
      if rising_edge(clk) then
        if dir = '1' or swap = '1' then
          f_o <= pl_o; f_dx <= pl_dx; f_dy <= pl_dy;
          f_minx <= std_logic_vector(minx); f_miny <= std_logic_vector(miny);
          f_fst <= r_fst; f_tw <= std_logic_vector(tw_c); f_th <= std_logic_vector(th_c);
        end if;
        if dir = '1' then
          fv <= pv and not dstart;
        end if;
        if swap = '1' then
          fv <= '1'; dir <= '1'; qd <= '0'; qc <= '0';
        end if;
        if qstart = '1' then
          dir <= '0'; qd <= '1';
        end if;
        if cstart = '1' then
          qc <= '1';
        end if;
        if dstart = '1' or rst = '1' then
          dir <= '1'; qd <= '0'; qc <= '0'; fv <= '0';
        end if;
      end if;
    end process p_front;
  end generate g_pipe;

  ---------------------------------------------------------------------------
  -- Setup: sequence of the products, the reciprocal, the float conversion
  ---------------------------------------------------------------------------
  p_setup : process (clk)
    variable x0, y0, x1, y1, x2, y2 : signed(17 downto 0);
    variable q   : natural range 0 to 3;
    variable ax  : natural range 0 to 1;
    variable cs  : signed(32 downto 0);
    variable df  : signed(33 downto 0);
    variable nv  : signed(52 downto 0);
    variable tg  : t_tag;
    variable ma  : t_ma;
    variable mb  : t_mb;
    variable kb  : signed(17 downto 0);
    variable pw  : signed(81 downto 0);
    variable gs  : signed(81 downto 0);
    variable rnd : signed(56 downto 0);
    variable sm  : unsigned(55 downto 0);
    variable ov52 : unsigned(51 downto 0);
    variable fk  : std_logic_vector(31 downto 0);
    variable sh  : unsigned(7 downto 0);
    variable mant : unsigned(23 downto 0);
    variable fxv : signed(32 downto 0);
    variable lzn : natural range 0 to 36;
    variable ar  : signed(36 downto 0);
    variable t39 : unsigned(38 downto 0);
    variable dg  : unsigned(2 downto 0);
    variable ma2 : t_ma;
    variable mb2 : t_mb;
    variable ija : signed(61 downto 0);
    variable ijb : signed(61 downto 0);
    variable shv : natural range 0 to 63;
    variable sm2 : unsigned(55 downto 0);
  begin
    if rising_edge(clk) then
      -- multiplier pipelines
      tg := TAG0;
      ma := (others => (others => '0'));
      mb := (others => (others => '0'));
      ma2 := (others => (others => '0'));
      mb2 := (others => (others => '0'));
      for j in 0 to NA - 1 loop
        -- SU_FAST: the constants for the products of mt(2)
        ija := (others => '0');
        ijb := (others => '0');
        if SU_FAST and mt(2).k = K_G then
          if j = A_Z then ija := rc_z; else ija := rc_o; end if;
          ijb := ija;
        elsif SU_FAST and mt(2).k = K_O then
          ija := signed(resize(ov56(j), 62));
        end if;
        p0(j)  <= signed('0' & ma_r(j)(16 downto 0)) * mb_r(j);
        p1(j)  <= signed('0' & ma_r(j)(33 downto 17)) * mb_r(j);
        p2(j)  <= signed('0' & ma_r(j)(50 downto 34)) * mb_r(j);
        p3(j)  <= ma_r(j)(55 downto 51) * mb_r(j);
        s01(j) <= resize(p0(j), 62) + shift_left(resize(p1(j), 62), 17) + ija;
        s23(j) <= resize(p2(j), 48) + shift_left(resize(p3(j), 48), 17);
        mp(j)  <= resize(s01(j), 82) + shift_left(resize(s23(j), 82), 34);
        if SU_FAST then
          q0(j)   <= signed('0' & ma2_r(j)(16 downto 0)) * mb2_r(j);
          q1(j)   <= signed('0' & ma2_r(j)(33 downto 17)) * mb2_r(j);
          q2(j)   <= signed('0' & ma2_r(j)(50 downto 34)) * mb2_r(j);
          q3(j)   <= ma2_r(j)(55 downto 51) * mb2_r(j);
          s01b(j) <= resize(q0(j), 62) + shift_left(resize(q1(j), 62), 17) + ijb;
          s23b(j) <= resize(q2(j), 48) + shift_left(resize(q3(j), 48), 17);
          mpb(j)  <= resize(s01b(j), 82) + shift_left(resize(s23b(j), 82), 34);
        end if;
      end loop;
      mt(2) <= mt(1);
      mt(3) <= mt(2);
      mt(4) <= mt(3);
      g_v   <= '0';

      -- area: own multipliers. The products of the differences of S_PREP0 are valid in S_PREP2.
      ap1 <= dx1 * dy2;
      ap2 <= dx2 * dy1;

      -- results of the multipliers
      if SU_FAST and mt(4).k = K_G then
        -- DX (set A) and DY (set B): the sum has the rounding constant, thus only the shift stays
        for j in 0 to NA - 1 loop
          if j = A_Z then shv := to_integer(nsh) + 1; else shv := to_integer(nsh) + 5; end if;
          pw := shift_right(mp(j), shv);
          darr(j, 0) <= pw(55 downto 0);
          pw := shift_right(mpb(j), shv);
          darr(j, 1) <= pw(55 downto 0);
        end loop;
      elsif SU_FAST and mt(4).k = K_O then
        -- O: set A has c2 * 2^F * 16 in its sum
        for j in 0 to NA - 1 loop
          sm2 := unsigned(mp(j)(55 downto 0)) + unsigned(mpb(j)(55 downto 0));
          oarr(j) <= sm2(55 downto 4);
        end loop;
      else
      case mt(4).k is
        when K_N =>
          for j in 0 to NA - 1 loop
            pw := mp(j);
            if mt(4).sec = '0' then
              ntmp(j) <= pw(51 downto 0);
            else
              narr(j, mt(4).ax) <= ntmp(j) + pw(51 downto 0);
            end if;
          end loop;
          if mt(4).sec = '1' and mt(4).ax = 1 then
            n_last <= '1';
          end if;
        when K_G =>
          -- round(P / 2^sh), sh - 1 = n + 2 (Z) or n + 6 (other attributes)
          for j in 0 to NA - 1 loop
            pw := mp(j);
            if j = A_Z then
              gs := pw;
            else
              gs := shift_right(pw, 4);
            end if;
            gs     := shift_right(gs, to_integer(nsh));
            g_t(j) <= gs(56 downto 0);
          end loop;
          g_v  <= '1';
          g_ax <= mt(4).ax;
        when K_O =>
          for j in 0 to NA - 1 loop
            pw := mp(j);
            if mt(4).sec = '0' then
              otmp(j) <= unsigned(pw(55 downto 0));
            else
              sm := otmp(j) + unsigned(pw(55 downto 0));
              if j = A_Z then
                ov52 := unsigned(shift_left(resize(c2a(j), 52), 16));
              else
                ov52 := unsigned(shift_left(resize(c2a(j), 52), 12));
              end if;
              oarr(j) <= ov52 + sm(55 downto 4);
            end if;
          end loop;
          if mt(4).sec = '1' then
            o_last <= '1';
          end if;
        when others =>
          null;
      end case;
      end if;
      if g_v = '1' then
        for j in 0 to NA - 1 loop
          rnd := g_t(j) + 1;
          darr(j, g_ax) <= rnd(56 downto 1);
        end loop;
        if g_ax = 1 then
          g_last <= '1';
        end if;
      end if;

      -- reciprocal of the area: 9 steps of 3 bits. The remainder stays below 8 * am, thus each digit is 0 to 7.
      -- The 27 bits of the 9 digits are floor(2^59 / am), the same value as 13 steps of 2 bits.
      case rs is
        when R_ABS =>
          a_neg <= area(36);
          if area(36) = '1' then
            ar   := -area;
            absa <= unsigned(ar(35 downto 0));
          else
            absa <= unsigned(area(35 downto 0));
          end if;
          rs <= R_NORM;
        when R_NORM =>
          lzn := 36;
          for i in 0 to 35 loop
            if absa(i) = '1' then
              lzn := 35 - i;
            end if;
          end loop;
          if lzn = 36 then                           -- area 0: no pixel uses the planes
            am  <= (others => '1');
            nsh <= to_unsigned(3, 6);
          else
            am  <= shift_left(absa, lzn);
            nsh <= to_unsigned(36 - lzn + 2, 6);
          end if;
          rs <= R_PRE;
        when R_PRE =>
          amk(1) <= resize(am, 39);
          amk(2) <= shift_left(resize(am, 39), 1);
          amk(3) <= resize(am, 39) + shift_left(resize(am, 39), 1);
          amk(4) <= shift_left(resize(am, 39), 2);
          amk(5) <= resize(am, 39) + shift_left(resize(am, 39), 2);
          amk(6) <= shift_left(resize(am, 39), 1) + shift_left(resize(am, 39), 2);
          amk(7) <= shift_left(resize(am, 39), 3) - resize(am, 39);
          r_rem  <= (35 => '1', others => '0');
          r_cnt  <= to_unsigned(8, 4);
          rs     <= R_DIV;
          rc_z   <= shift_left(to_signed(1, 62), to_integer(nsh));
          rc_o   <= shift_left(to_signed(1, 62), to_integer(nsh) + 4);
          if SU_FAST then                          -- first digit: 2^35 / am is 1 only for am = 2^35
            r_q   <= (others => '0');
            r_rem <= (38 => '1', others => '0');
            if am = to_unsigned(2 ** 30, 36) sll 5 then
              r_q(0) <= '1';
              r_rem  <= (others => '0');
            end if;
            r_cnt <= to_unsigned(7, 4);
          end if;
        when R_DIV =>
          dg  := "000";
          t39 := r_rem;
          for k in 1 to 7 loop
            if r_rem >= amk(k) then
              dg  := to_unsigned(k, 3);
              t39 := r_rem - amk(k);
            end if;
          end loop;
          r_q   <= r_q(22 downto 0) & dg;
          r_rem <= shift_left(t39, 3);
          if r_cnt = 0 then
            rs <= R_OK;
          else
            r_cnt <= r_cnt - 1;
          end if;
        when others =>
          null;
      end case;

      -- S, T, Q: the largest exponent
      em_a <= max8(max8(f_exp(fl(0)), f_exp(fl(1))), f_exp(fl(2)));
      em_b <= max8(max8(f_exp(fl(3)), f_exp(fl(4))), f_exp(fl(5)));
      em_c <= max8(max8(f_exp(fl(6)), f_exp(fl(7))), f_exp(fl(8)));
      emax <= max8(max8(em_a, em_b), em_c);

      -- sequence
      case state is
        when S_PREP0 =>
          x0 := rel(r_xyz0(15 downto 0), r_off(15 downto 0));
          y0 := rel(r_xyz0(31 downto 16), r_off(47 downto 32));
          x1 := rel(r_xyz1(15 downto 0), r_off(15 downto 0));
          y1 := rel(r_xyz1(31 downto 16), r_off(47 downto 32));
          x2 := rel(r_xyz2(15 downto 0), r_off(15 downto 0));
          y2 := rel(r_xyz2(31 downto 16), r_off(47 downto 32));
          x2r <= x2;
          y2r <= y2;
          dx1 <= x1 - x0;
          dy1 <= y1 - y0;
          dx2 <= x2 - x0;
          dy2 <= y2 - y0;
          ky12 <= y1 - y2;
          ky20 <= y2 - y0;
          kx21 <= x2 - x1;
          kx02 <= x0 - x2;
          mnx_raw <= min3(x0, x1, x2);
          mny_raw <= min3(y0, y1, y2);
          for i in 0 to 3 loop
            c2a(i) <= signed(resize(unsigned(r_c2(8 * i + 7 downto 8 * i)), 33));
            if r_iip = '1' then
              c0a(i) <= signed(resize(unsigned(r_c0(8 * i + 7 downto 8 * i)), 33));
              c1a(i) <= signed(resize(unsigned(r_c1(8 * i + 7 downto 8 * i)), 33));
            else
              c0a(i) <= signed(resize(unsigned(r_c2(8 * i + 7 downto 8 * i)), 33));
              c1a(i) <= signed(resize(unsigned(r_c2(8 * i + 7 downto 8 * i)), 33));
            end if;
          end loop;
          c0a(A_Z) <= signed('0' & r_xyz0(63 downto 32));
          c1a(A_Z) <= signed('0' & r_xyz1(63 downto 32));
          c2a(A_Z) <= signed('0' & r_xyz2(63 downto 32));
          if r_fst = '1' then
            c0a(5) <= signed(resize(unsigned(r_uv0(13 downto 0)), 33));
            c1a(5) <= signed(resize(unsigned(r_uv1(13 downto 0)), 33));
            c2a(5) <= signed(resize(unsigned(r_uv2(13 downto 0)), 33));
            c0a(6) <= signed(resize(unsigned(r_uv0(29 downto 16)), 33));
            c1a(6) <= signed(resize(unsigned(r_uv1(29 downto 16)), 33));
            c2a(6) <= signed(resize(unsigned(r_uv2(29 downto 16)), 33));
            c0a(7) <= (others => '0');
            c1a(7) <= (others => '0');
            c2a(7) <= (others => '0');
          end if;
          state <= S_PREP1;
        when S_PREP1 =>
          minx <= box_min(mnx_raw, r_sc(10 downto 0));
          miny <= box_min(mny_raw, r_sc(42 downto 32));
          state <= S_PREP2;
        when S_PREP2 =>
          oxr <= signed(resize(minx & "0000", 18)) - x2r;
          oyr <= signed(resize(miny & "0000", 18)) - y2r;
          if r_fst = '0' then                        -- emax is valid now (3 clocks after the copy)
            for k in 0 to 8 loop
              fk   := fl(k);
              sh   := emax - f_exp(fk);
              mant := unsigned('1' & fk(22 downto 0));
              if f_exp(fk) = 0 or sh > 23 then
                mant := (others => '0');
              else
                mant := shift_right(mant, to_integer(sh(4 downto 0)));
              end if;
              if fk(31) = '1' then
                fxv := -signed(resize(mant, 33));
              else
                fxv := signed(resize(mant, 33));
              end if;
              case k is
                when 0 => c0a(5) <= fxv;
                when 1 => c1a(5) <= fxv;
                when 2 => c2a(5) <= fxv;
                when 3 => c0a(6) <= fxv;
                when 4 => c1a(6) <= fxv;
                when 5 => c2a(6) <= fxv;
                when 6 => c0a(7) <= fxv;
                when 7 => c1a(7) <= fxv;
                when others => c2a(7) <= fxv;
              end case;
            end loop;
          end if;
          area  <= resize(ap1, 37) - resize(ap2, 37);
          rs    <= R_ABS;
          if SU_FAST then
            ar := resize(ap1, 37) - resize(ap2, 37);
            a_neg <= ar(36);
            if ar(36) = '1' then
              ar := -ar;
            end if;
            absa <= unsigned(ar(35 downto 0));
            rs   <= R_NORM;
          end if;
          cnt   <= (others => '0');
          state <= S_N;
        when S_N =>
          q := to_integer(cnt);
          case q is
            when 0 => kb := ky12;
            when 1 => kb := ky20;
            when 2 => kb := kx21;
            when others => kb := kx02;
          end case;
          for j in 0 to NA - 1 loop
            if q = 0 or q = 2 then
              cs := c0a(j);
            else
              cs := c1a(j);
            end if;
            df    := resize(cs, 34) - resize(c2a(j), 34);
            ma(j) := resize(df, 56);
            mb(j) := resize(kb, 26);
          end loop;
          tg := (k => K_N, ax => q / 2, sec => cnt(0));
          if cnt = 3 then
            cnt   <= (others => '0');
            state <= S_WG;
          else
            cnt <= cnt + 1;
          end if;
        when S_WG =>
          if n_last = '1' and rs = R_OK then
            state <= S_G;
          end if;
          if SU_FAST and n_last = '1' and rs = R_DIV and r_cnt = 0 then   -- r_q is complete in the next clock
            state <= S_G;
          end if;
        when S_G =>
          ax := to_integer(cnt(0 downto 0));
          for j in 0 to NA - 1 loop
            nv := resize(narr(j, ax), 53);
            if a_neg = '1' then
              nv := -nv;
            end if;
            ma(j) := resize(nv, 56);
            mb(j) := signed(resize(r_q(24 downto 0), 26));
          end loop;
          tg := (k => K_G, ax => ax, sec => '0');
          if cnt = 1 then
            cnt   <= (others => '0');
            state <= S_WO;
          else
            cnt <= cnt + 1;
          end if;
          if SU_FAST then                          -- DY on set B in the same clock
            for j in 0 to NA - 1 loop
              nv := resize(narr(j, 1), 53);
              if a_neg = '1' then
                nv := -nv;
              end if;
              ma2(j) := resize(nv, 56);
              mb2(j) := signed(resize(r_q(24 downto 0), 26));
              if j = A_Z then
                ov56(j) <= unsigned(shift_left(resize(c2a(j), 56), 20));
              else
                ov56(j) <= unsigned(shift_left(resize(c2a(j), 56), 16));
              end if;
            end loop;
            tg    := (k => K_G, ax => 0, sec => '0');
            cnt   <= (others => '0');
            state <= S_WO;
          end if;
        when S_WO =>
          if g_last = '1' then
            state <= S_O;
          end if;
          if SU_FAST and mt(4).k = K_G then        -- darr is complete in the next clock
            state <= S_O;
          end if;
        when S_O =>
          ax := to_integer(cnt(0 downto 0));
          for j in 0 to NA - 1 loop
            ma(j) := darr(j, ax);
            if ax = 0 then
              mb(j) := resize(oxr, 26);
            else
              mb(j) := resize(oyr, 26);
            end if;
          end loop;
          tg := (k => K_O, ax => ax, sec => cnt(0));
          if cnt = 1 then
            cnt   <= (others => '0');
            state <= S_WV;
          else
            cnt <= cnt + 1;
          end if;
          if SU_FAST then                          -- DY * oy on set B in the same clock
            for j in 0 to NA - 1 loop
              ma2(j) := darr(j, 1);
              mb2(j) := resize(oyr, 26);
            end loop;
            tg    := (k => K_O, ax => 0, sec => '1');
            cnt   <= (others => '0');
            state <= S_WV;
          end if;
        when S_WV =>
          if o_last = '1' or (SU_FAST and mt(4).k = K_O) then
            pv    <= '1';
            state <= S_VALID;
          end if;
        when others =>
          null;
      end case;
      ma_r  <= ma;
      mb_r  <= mb;
      ma2_r <= ma2;
      mb2_r <= mb2;
      mt(1) <= tg;

      if i_start = '1' then
        r_iip  <= i_iip;
        r_fst  <= i_fst;
        r_tw   <= unsigned(i_tw);
        r_th   <= unsigned(i_th);
        r_sc   <= i_scissor;
        r_off  <= i_xyoffset;
        r_scm  <= i_scanmsk;
        r_box  <= i_box;
        r_diag <= i_diag;
        r_xyz0 <= i_xyz0;
        r_xyz1 <= i_xyz1;
        r_xyz2 <= i_xyz2;
        r_c0   <= i_rgba0;
        r_c1   <= i_rgba1;
        r_c2   <= i_rgba2;
        r_uv0  <= i_uv0;
        r_uv1  <= i_uv1;
        r_uv2  <= i_uv2;
        fl(0)  <= i_st0(31 downto 0);
        fl(1)  <= i_st1(31 downto 0);
        fl(2)  <= i_st2(31 downto 0);
        fl(3)  <= i_st0(63 downto 32);
        fl(4)  <= i_st1(63 downto 32);
        fl(5)  <= i_st2(63 downto 32);
        fl(6)  <= i_q0;
        fl(7)  <= i_q1;
        fl(8)  <= i_q2;
        state  <= S_PREP0;
      end if;
      if i_start = '1' or rst = '1' then
        pv     <= '0';
        mt     <= (others => TAG0);
        g_v    <= '0';
        rs     <= R_IDLE;
        n_last <= '0';
        g_last <= '0';
        o_last <= '0';
      end if;
      if rst = '1' then
        state <= S_IDLE;
      end if;
    end if;
  end process p_setup;

  ---------------------------------------------------------------------------
  -- Pixel stream: position, plane values, clamp, FIFO
  ---------------------------------------------------------------------------
  g_col : for i in 0 to 3 generate
    u_pl : entity work.gs_dda_plane
      generic map (W => 24)
      port map (clk => clk,
                i_o  => std_logic_vector(oarr(i)(23 downto 0)),
                i_dx => std_logic_vector(darr(i, 0)(23 downto 0)),
                i_dy => std_logic_vector(darr(i, 1)(23 downto 0)),
                i_x => e_dx, i_y => e_dy, o_v => vcol(i));
  end generate g_col;
  u_plz : entity work.gs_dda_plane
    generic map (W => 52)
    port map (clk => clk,
              i_o  => std_logic_vector(oarr(A_Z)),
              i_dx => std_logic_vector(darr(A_Z, 0)(51 downto 0)),
              i_dy => std_logic_vector(darr(A_Z, 1)(51 downto 0)),
              i_x => e_dx, i_y => e_dy, o_v => vz);

  take     <= cv_valid and cv_ready and not r_tile;
  cv_ready <= (fv and not qc and i_tr_ready) when r_tile = '1' and PIPE else
              (pv and i_tr_ready) when r_tile = '1' else
              '1' when pv = '1' and infl < DEPTH else '0';
  f_pop    <= '1' when f_cnt /= 0 and (ov = '0' or i_ready = '1') else '0';

  p_pix : process (clk)
    variable s12 : signed(11 downto 0);
    variable s36 : signed(35 downto 0);
    variable n   : unsigned(4 downto 0);
    variable fc  : unsigned(4 downto 0);
  begin
    if rising_edge(clk) then
      -- stage 1: position relative to the box
      ps_v(1)  <= take;
      ps_xy(1) <= cv_y & cv_x;
      e_dx     <= std_logic_vector(unsigned(cv_x) - minx);
      e_dy     <= std_logic_vector(unsigned(cv_y) - miny);
      for i in 2 to LAT_PX loop
        ps_v(i)  <= ps_v(i - 1);
        ps_xy(i) <= ps_xy(i - 1);
      end loop;
      -- stage 5: clamp (the plane values belong to ps_v(4))
      for i in 0 to 3 loop
        s12 := signed(vcol(i)(23 downto 12));
        if s12 < 0 then
          c_rgba(8 * i + 7 downto 8 * i) <= x"00";
        elsif s12 > 255 then
          c_rgba(8 * i + 7 downto 8 * i) <= x"FF";
        else
          c_rgba(8 * i + 7 downto 8 * i) <= std_logic_vector(s12(7 downto 0));
        end if;
      end loop;
      s36 := signed(vz(51 downto 16));
      if s36 < 0 then
        c_z <= x"00000000";
      elsif s36(35 downto 32) /= "0000" then
        c_z <= x"FFFFFFFF";
      else
        c_z <= std_logic_vector(s36(31 downto 0));
      end if;
      -- FIFO and output register
      fc := f_cnt;
      if ps_v(LAT_PX) = '1' then
        fifo(to_integer(f_wr)) <= c_z & c_rgba & ps_xy(LAT_PX);
        f_wr <= f_wr + 1;
        fc   := fc + 1;
      end if;
      if ov = '1' and i_ready = '1' then
        ov <= '0';
      end if;
      if f_pop = '1' then
        od   <= fifo(to_integer(f_rd));
        ov   <= '1';
        f_rd <= f_rd + 1;
        fc   := fc - 1;
      end if;
      f_cnt <= fc;
      n := infl;
      if take = '1' then
        n := n + 1;
      end if;
      if ov = '1' and i_ready = '1' then
        n := n - 1;
      end if;
      infl <= n;

      -- busy and done
      done_r <= '0';
      arm    <= busy_r;
      if busy_r = '1' and arm = '1' and cv_fin = '1' and cv_valid = '0' and infl = 0 and qc = '0' then
        busy_r <= '0';
        arm    <= '0';
        done_r <= '1';
      end if;
      if cstart = '1' then
        busy_r <= '1';
        arm    <= '0';
      end if;
      if dstart = '1' or rst = '1' then
        ps_v   <= (others => '0');
        f_wr   <= (others => '0');
        f_rd   <= (others => '0');
        f_cnt  <= (others => '0');
        infl   <= (others => '0');
        ov     <= '0';
        arm    <= '0';
        done_r <= '0';
        busy_r <= dstart and not rst;
      end if;
    end if;
  end process p_pix;

  o_busy  <= busy_r or qd;
  o_done  <= done_r;
  o_valid <= ov;
  o_x     <= od(10 downto 0);
  o_y     <= od(21 downto 11);
  o_rgba  <= od(53 downto 22);
  o_z     <= od(85 downto 54);
  o_ev_starve <= '1' when pv = '1' and busy_r = '1' and infl < DEPTH and cv_valid = '0' and cv_fin = '0' else '0';
  o_ev_step   <= cv_step;
  o_ev_rec    <= cv_rec;

  ---------------------------------------------------------------------------
  -- Coordinate port: plane values of S, T, Q, two dividers, float
  ---------------------------------------------------------------------------
  u_pls : entity work.gs_dda_plane
    generic map (W => 40)
    port map (clk => clk,
              i_o  => std_logic_vector(oarr(5)(39 downto 0)),
              i_dx => std_logic_vector(darr(5, 0)(39 downto 0)),
              i_dy => std_logic_vector(darr(5, 1)(39 downto 0)),
              i_x => t_dx, i_y => t_dy, o_v => vs);
  u_plt : entity work.gs_dda_plane
    generic map (W => 40)
    port map (clk => clk,
              i_o  => std_logic_vector(oarr(6)(39 downto 0)),
              i_dx => std_logic_vector(darr(6, 0)(39 downto 0)),
              i_dy => std_logic_vector(darr(6, 1)(39 downto 0)),
              i_x => t_dx, i_y => t_dy, o_v => vt);
  u_plq : entity work.gs_dda_plane
    generic map (W => 40)
    port map (clk => clk,
              i_o  => std_logic_vector(oarr(7)(39 downto 0)),
              i_dx => std_logic_vector(darr(7, 0)(39 downto 0)),
              i_dy => std_logic_vector(darr(7, 1)(39 downto 0)),
              i_x => t_dx, i_y => t_dy, o_v => vq);

  p_tq : process (clk)
    variable sd, td, qd : signed(27 downto 0);
    variable us, vv     : signed(19 downto 0);
    variable nu, nv     : unsigned(45 downto 0);
    variable r          : unsigned(28 downto 0);
    variable qm         : signed(23 downto 0);
  begin
    if rising_edge(clk) then
      -- stage 1: position relative to the box. Stages 2 to 4: the planes.
      q_v(1) <= i_tq_valid;
      t_dx   <= std_logic_vector(unsigned(i_tq_x) - minx);
      t_dy   <= std_logic_vector(unsigned(i_tq_y) - miny);
      for i in 2 to LAT_TQ loop
        q_v(i) <= q_v(i - 1);
      end loop;
      -- stage 5: sizes and signs
      if r_fst = '1' then
        us := signed(vs(27 downto 8));
        vv := signed(vt(27 downto 8));
        mag_u <= unsigned(resize(abs(resize(us, 28)), 28));
        mag_v <= unsigned(resize(abs(resize(vv, 28)), 28));
        sg_u  <= us(19);
        sg_v  <= vv(19);
        dmag  <= to_unsigned(1, 28);
      else
        sd := signed(vs(39 downto 12));
        td := signed(vt(39 downto 12));
        qd := signed(vq(39 downto 12));
        if sd(27) = '1' then mag_u <= unsigned(-sd); else mag_u <= unsigned(sd); end if;
        if td(27) = '1' then mag_v <= unsigned(-td); else mag_v <= unsigned(td); end if;
        if qd = 0 then
          dmag <= to_unsigned(1, 28);
          sg_u <= sd(27);
          sg_v <= td(27);
        else
          if qd(27) = '1' then dmag <= unsigned(-qd); else dmag <= unsigned(qd); end if;
          sg_u <= sd(27) xor qd(27);
          sg_v <= td(27) xor qd(27);
        end if;
      end if;
      -- stage 6: numerator, saturation, first remainder
      if r_fst = '1' then
        nu := resize(mag_u, 46);
        nv := resize(mag_v, 46);
      else
        nu := shift_left(resize(mag_u, 46), to_integer(tw_c) + 8);
        nv := shift_left(resize(mag_v, 46), to_integer(th_c) + 8);
      end if;
      du_rem(0) <= resize(nu(45 downto 23), 29);
      dv_rem(0) <= resize(nv(45 downto 23), 29);
      du_num(0) <= nu(22 downto 0);
      dv_num(0) <= nv(22 downto 0);
      du_q(0)   <= (others => '0');
      dv_q(0)   <= (others => '0');
      if resize(nu(45 downto 23), 28) >= dmag then du_sat(0) <= '1'; else du_sat(0) <= '0'; end if;
      if resize(nv(45 downto 23), 28) >= dmag then dv_sat(0) <= '1'; else dv_sat(0) <= '0'; end if;
      du_sg(0)  <= sg_u;
      dv_sg(0)  <= sg_v;
      dd(0)     <= dmag;
      -- stages 7 to 6 + NDIV: one quotient bit in each stage
      for i in 1 to NDIV loop
        dd(i)     <= dd(i - 1);
        du_sg(i)  <= du_sg(i - 1);
        dv_sg(i)  <= dv_sg(i - 1);
        du_sat(i) <= du_sat(i - 1);
        dv_sat(i) <= dv_sat(i - 1);
        du_num(i) <= du_num(i - 1)(21 downto 0) & '0';
        dv_num(i) <= dv_num(i - 1)(21 downto 0) & '0';
        r := du_rem(i - 1)(27 downto 0) & du_num(i - 1)(22);
        if r >= resize(dd(i - 1), 29) then
          du_rem(i) <= r - resize(dd(i - 1), 29);
          du_q(i)   <= du_q(i - 1)(21 downto 0) & '1';
        else
          du_rem(i) <= r;
          du_q(i)   <= du_q(i - 1)(21 downto 0) & '0';
        end if;
        r := dv_rem(i - 1)(27 downto 0) & dv_num(i - 1)(22);
        if r >= resize(dd(i - 1), 29) then
          dv_rem(i) <= r - resize(dd(i - 1), 29);
          dv_q(i)   <= dv_q(i - 1)(21 downto 0) & '1';
        else
          dv_rem(i) <= r;
          dv_q(i)   <= dv_q(i - 1)(21 downto 0) & '0';
        end if;
      end loop;
      -- stage 7 + NDIV: sign, floor, saturation
      qm := signed(resize(du_q(NDIV), 24));
      if du_sat(NDIV) = '1' then
        if du_sg(NDIV) = '1' then u8 <= x"800000"; else u8 <= x"7FFFFF"; end if;
      elsif du_sg(NDIV) = '1' then
        if du_rem(NDIV) /= 0 then u8 <= -qm - 1; else u8 <= -qm; end if;
      else
        u8 <= qm;
      end if;
      qm := signed(resize(dv_q(NDIV), 24));
      if dv_sat(NDIV) = '1' then
        if dv_sg(NDIV) = '1' then v8 <= x"800000"; else v8 <= x"7FFFFF"; end if;
      elsif dv_sg(NDIV) = '1' then
        if dv_rem(NDIV) /= 0 then v8 <= -qm - 1; else v8 <= -qm; end if;
      else
        v8 <= qm;
      end if;
      -- stage 8 + NDIV: size and leading zeros
      if u8(23) = '1' then fu_mag <= unsigned(-u8); else fu_mag <= unsigned(u8); end if;
      if v8(23) = '1' then fv_mag <= unsigned(-v8); else fv_mag <= unsigned(v8); end if;
      fu_sg <= u8(23);
      fv_sg <= v8(23);
      fu_i  <= std_logic_vector(u8(19 downto 4));
      fv_i  <= std_logic_vector(v8(19 downto 4));
      -- stage 9 + NDIV: outputs
      o_u  <= (others => '0');
      o_v  <= (others => '0');
      o_s  <= (others => '0');
      o_t  <= (others => '0');
      o_sf <= (others => '0');
      o_tf <= (others => '0');
      if r_fst = '1' then
        o_u  <= fu_i;
        o_v  <= fv_i;
        o_sf <= mk_float(fu_sg, fu_mag, lz24(fu_mag), 4);
        o_tf <= mk_float(fv_sg, fv_mag, lz24(fv_mag), 4);
      else
        o_s  <= mk_float(fu_sg, fu_mag, lz24(fu_mag), 8 + to_integer(tw_c));
        o_t  <= mk_float(fv_sg, fv_mag, lz24(fv_mag), 8 + to_integer(th_c));
      end if;
      if i_start = '1' or rst = '1' then
        q_v <= (others => '0');
      end if;
    end if;
  end process p_tq;

  o_tq_ready <= pv;
  o_tq_valid <= q_v(LAT_TQ);
end architecture rtl;
