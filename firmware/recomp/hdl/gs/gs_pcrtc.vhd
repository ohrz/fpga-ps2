-------------------------------------------------------------------------------
-- Title      : PCRTC display read-out of the PS2 GS (PLAN M5)
-- File       : gs_pcrtc.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the frame buffer of the GS memory and outputs one RGB pixel in each clock
-- in raster order. The rules come from ps2::gs::display of the CPU GS of
-- ps2-native-recomp (runtime/src/gs/gs.cpp).
--
-- Use: put the display registers on the inputs. Set i_start for one clock. The
-- unit latches the registers at that clock. The registers can change after it.
--
-- Rules of the CPU GS that this unit implements:
--  * Circuit: PMODE EN2 selects circuit 2. Else PMODE EN1 selects circuit 1.
--    Without EN1 and EN2 there is no picture (o_active = '0').
--  * Width = (DW + 1) / (MAGH + 1). The division rounds down.
--  * Height = lines / (MAGV + 1). The value "lines" is DH + 1 with these limits:
--    - SMODE2 INT = 1 and FFMD = 0 and (DH + 1) / (MAGV + 1) > 576: half of it.
--    - Only if i_tv = '1' (video mode 0, 2 or 3 of SetGsCrt): at most 240 lines
--      (NTSC) or 288 lines (PAL), the double with INT = 1. A DY below the first
--      line of the mode cuts more lines (see stages 3 and 4 of p_pre).
--  * No picture if the width or the height is 0 or more than 2048.
--  * Pixel (x, y) comes from the frame buffer at (DBX + x, DBY + y). With
--    SMODE2 INT = 1 and FFMD = 1, the line is DBY + y / 2.
--  * Formats: PSMCT32 and PSMCT24 give the low 24 bits (R = bits 7..0,
--    G = bits 15..8, B = bits 23..16). The alpha bits are not used.
--    PSMCT16 and PSMCT16S expand each 5-bit value V to the 8-bit value V * 8. The
--    low 3 bits are 0. The CPU GS does not copy the high bits. Other formats
--    (index formats, Z formats) give the raw value of the pixel as the colour.
--  * Merge of both circuits: only one case. All of these must be true: PMODE
--    EN1 = EN2 = 1, MMOD = 1, SLBG = 0, ALP = 255, same MAGH and MAGV in
--    DISPLAY1 and DISPLAY2, and the rectangle of circuit 1 has a width and
--    a height of 1 to 2048. Then the rectangle of circuit 1 replaces the pixels of
--    circuit 2. Its size is (DW1 + 1) / (MAGH + 1) by the height rule with DY = 0.
--    Its position is ((DX1 - DX2) / (MAGH + 1), (DY1 - DY2) / (MAGV + 1)). The
--    divisions round toward zero. The part outside the picture is cut.
--    The pixels use DISPFB1 (FBP, FBW, PSM, DBX, DBY).
--
-- What the CPU GS does not do. This unit leaves it out too:
--  * No blend of the circuits (AMOD, SLBG, ALP other than 255, the alpha of the
--    frame buffer). The CPU GS shows circuit 2 alone in these cases.
--  * No background colour (BGCOLOR). No anti-flicker filter. No DX and DY
--    offset of the picture: the output starts at the first pixel of the rectangle.
--    No field output: INT = 1 gives one frame of the lines that the rules above give.
--  * No scaling for MAGH and MAGV: they only reduce the size.
--
-- Limits:
--  * gs_addr has 11-bit coordinates. DBX + x and DBY + line must be 2047 or
--    less. A larger value wraps and differs from the CPU GS.
--  * The DISPFB address FBP is in units of 32 blocks. BP = FBP * 32.
--
-- Read port: the unit sets o_rd_en and o_rd_addr (word address, 32-bit words).
-- The memory puts the data on i_rd_data in the next clock (latency 1, no wait).
--
-- Variable memory port (generic MEM_VAR = true): the port maps 1:1 to a read-only client of
-- gs_memarb. The unit sets o_rd_valid and o_rd_addr (word address). A request moves when
-- o_rd_valid = '1' and i_rd_ready = '1'. The unit holds the address until the request
-- moves. The memory answers each request in order with i_rd_rvalid = '1' and i_rd_data. The
-- latency is 1 clock or more and can change for each request. The unit has no back pressure
-- on the responses. o_rd_en is '0' in this mode. The ports i_rd_ready and i_rd_rvalid have
-- defaults, thus an instance without them compiles.
-- In-flight rule: the unit counts each pixel from the counter step until the pixel enters
-- the output register. This count covers the pixel pipeline, the request queue, the reads
-- in flight and the FIFO entries. The unit steps the counters only while the count is less
-- than FIFO_DEPTH. Thus the FIFO and the request queue (each FIFO_DEPTH entries) cannot
-- overflow. A request queue holds the address and the flags of each pixel until its
-- response. The counters run ahead of the request handshake, but only within this count.
-- A request moves only with the handshake. The pixels leave in order. No pixel is lost or
-- repeated.
-- Full speed (one pixel in each clock with i_ready = '1' and no request back pressure)
-- needs FIFO_DEPTH = L + 4 for a memory latency of L clocks (L = 1 means the response is in
-- the clock after the request). The simulation gives FIFO_DEPTH 8 for L = 4 and 12 for L = 8
-- and 16 for L = 12. A gs_memarb hit has L = 4 or more. The default FIFO_DEPTH = 16 gives
-- full speed up to L = 12. A larger L gives a lower rate: about FIFO_DEPTH / (L + 4) pixels
-- in each clock.
--
-- Latency: after the setup, the unit issues one pixel in each clock. A pixel
-- leaves the unit 4 clocks after its issue. The setup needs 4 clocks to prepare
-- the first division, then 14 clocks for each division, at most 6 divisions, and
-- 1 load clock for each division. A 4-stage pipeline prepares the operands of the
-- next division while the divider works. Thus the divider has no long decode path.
--
-- Stall: o_valid and i_ready are a valid/ready handshake. A pixel moves when
-- o_valid = '1' and i_ready = '1' in the same clock. With i_ready = '0' the
-- output register holds the pixel and its flags. The unit loses no pixel and
-- repeats no pixel. The memory port and gs_addr cannot stop. The pixels in the
-- pipeline (at most 4) go to a FIFO of 8 pixels behind the memory. The unit
-- stops the issue of new pixels while the FIFO has more than 4 pixels. With
-- i_ready = '1' all the time the FIFO stays empty and the output has the same
-- clocks as a unit without the input.
-- Output flags: o_sof with the first pixel of the frame, o_eol with the last
-- pixel of each line, o_eof with the last pixel of the frame.
-- o_info_valid goes high when o_active, o_width and o_height are valid.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_pcrtc is
  generic (
    MEM_VAR    : boolean  := false;                      -- true: variable memory port
    FIFO_DEPTH : positive := 16                          -- pixel FIFO depth with MEM_VAR = true
  );
  port (
    clk          : in  std_logic;
    rst          : in  std_logic;                       -- synchronous, active high
    i_start      : in  std_logic;                       -- one clock: start of a frame
    i_pmode      : in  std_logic_vector(63 downto 0);
    i_smode2     : in  std_logic_vector(63 downto 0);
    i_dispfb1    : in  std_logic_vector(63 downto 0);
    i_dispfb2    : in  std_logic_vector(63 downto 0);
    i_display1   : in  std_logic_vector(63 downto 0);
    i_display2   : in  std_logic_vector(63 downto 0);
    i_tv         : in  std_logic;                       -- video mode is 0, 2 or 3 (TV mode)
    i_pal        : in  std_logic;                       -- 1: PAL, 0: NTSC
    i_ready      : in  std_logic := '1';                -- 0: hold the output pixel
    -- status
    o_busy       : out std_logic;
    o_info_valid : out std_logic;
    o_active     : out std_logic;                       -- a picture follows
    o_width      : out std_logic_vector(11 downto 0);
    o_height     : out std_logic_vector(11 downto 0);
    -- GS memory read port (latency 1)
    o_rd_en      : out std_logic;
    o_rd_addr    : out std_logic_vector(19 downto 0);   -- word address
    i_rd_data    : in  std_logic_vector(31 downto 0);
    -- GS memory read port with request handshake (MEM_VAR = true, client of gs_memarb)
    o_rd_valid   : out std_logic;
    i_rd_ready   : in  std_logic := '1';
    i_rd_rvalid  : in  std_logic := '0';                -- response, in order, no back pressure
    -- pixel output
    o_valid      : out std_logic;
    o_sof        : out std_logic;
    o_eol        : out std_logic;
    o_eof        : out std_logic;
    o_r          : out std_logic_vector(7 downto 0);
    o_g          : out std_logic_vector(7 downto 0);
    o_b          : out std_logic_vector(7 downto 0)
  );
end entity gs_pcrtc;

architecture rtl of gs_pcrtc is

  type state_t is (S_IDLE, S_PRE, S_LOAD, S_DIV, S_RUN, S_DRAIN);
  type job_t is (J_W, J_H, J_OW, J_OH, J_OX, J_OY);

  signal state : state_t := S_IDLE;
  signal job   : job_t   := J_W;

  -- latched registers
  signal r_pmode, r_smode2, r_fb1, r_fb2, r_d1, r_d2 : std_logic_vector(63 downto 0) := (others => '0');
  signal r_tv, r_pal : std_logic := '0';

  -- divider
  signal dv_q   : unsigned(13 downto 0) := (others => '0');
  signal dv_rem : unsigned(5 downto 0)  := (others => '0');
  signal dv_den : unsigned(5 downto 0)  := (others => '0');
  signal dv_cnt : natural range 0 to 15 := 0;
  signal neg    : std_logic := '0';

  -- operand pipeline of the divider (4 stages)
  type kind_t is (K_DIM, K_LINES, K_DIFF);
  signal p1_kind  : kind_t := K_DIM;
  signal p1_a, p1_b : unsigned(11 downto 0) := (others => '0');
  signal p1_den   : unsigned(5 downto 0) := (others => '0');
  signal p1_crop  : std_logic := '0';
  signal p2_kind  : kind_t := K_DIM;
  signal p2_num   : unsigned(13 downto 0) := (others => '0');
  signal p2_dy    : unsigned(11 downto 0) := (others => '0');
  signal p2_den   : unsigned(5 downto 0) := (others => '0');
  signal p2_neg   : std_logic := '0';
  signal p3_r     : unsigned(13 downto 0) := (others => '0');
  signal p3_below : unsigned(11 downto 0) := (others => '0');
  signal p3_span  : unsigned(11 downto 0) := (others => '0');
  signal p3_kind  : kind_t := K_DIM;
  signal p3_num   : unsigned(13 downto 0) := (others => '0');
  signal p3_den   : unsigned(5 downto 0) := (others => '0');
  signal p3_neg   : std_logic := '0';
  signal pre_num  : unsigned(13 downto 0) := (others => '0');
  signal pre_den  : unsigned(5 downto 0) := (others => '0');
  signal pre_neg  : std_logic := '0';
  signal pj       : job_t;

  -- results of the setup
  signal width, height : unsigned(11 downto 0) := (others => '0');
  signal ow, oh        : unsigned(11 downto 0) := (others => '0');
  signal ox, oy        : signed(15 downto 0)   := (others => '0');
  signal ov_active     : std_logic := '0';
  signal active        : std_logic := '0';
  signal info_valid    : std_logic := '0';

  -- raster counters
  signal px, py : unsigned(11 downto 0) := (others => '0');
  signal run_v  : std_logic := '0';

  -- selected circuit (circuit 2 if EN2, else circuit 1)
  signal s_fb, s_disp : std_logic_vector(63 downto 0);
  signal s_ov_cand    : std_logic;

  -- pipeline
  signal g_valid : std_logic := '0';
  signal g_psm   : std_logic_vector(5 downto 0) := (others => '0');
  signal g_bp    : std_logic_vector(13 downto 0) := (others => '0');
  signal g_bw    : std_logic_vector(5 downto 0) := (others => '0');
  signal g_x, g_y : std_logic_vector(10 downto 0) := (others => '0');
  signal s1_sof, s1_eol, s1_eof : std_logic := '0';
  signal s1_psm  : std_logic_vector(4 downto 0) := (others => '0');
  signal m2_sof, m2_eol, m2_eof : std_logic := '0';
  signal m2_psm  : std_logic_vector(4 downto 0) := (others => '0');
  signal a_valid : std_logic;
  signal a_addr  : std_logic_vector(21 downto 0);
  signal a_nib   : std_logic;
  signal a_size  : std_logic_vector(1 downto 0);
  signal m3_v, m3_sof, m3_eol, m3_eof, m3_nib : std_logic := '0';
  signal m3_psm  : std_logic_vector(4 downto 0) := (others => '0');
  signal m3_lo   : std_logic_vector(1 downto 0) := (others => '0');
  signal m3_size : std_logic_vector(1 downto 0) := (others => '0');
  signal out_eof : std_logic := '0';

  -- stall FIFO behind the memory
  function sel_depth(v : boolean; d : positive) return positive is
  begin
    if v then return d; else return 8; end if;
  end function;
  constant FD    : positive := sel_depth(MEM_VAR, FIFO_DEPTH);
  type fifo_t is array (0 to FD - 1) of std_logic_vector(26 downto 0);
  signal fifo    : fifo_t := (others => (others => '0'));
  signal f_wp, f_rp : natural range 0 to FD - 1 := 0;
  signal f_cnt   : natural range 0 to FD := 0;
  signal go      : std_logic;

  -- request queue (MEM_VAR = true): address and flags of each pixel, from the address
  -- unit to the response. Entries q_rs .. q_rq - 1 are in flight, q_rq .. q_wp - 1 wait.
  type rq_t is array (0 to FD - 1) of std_logic_vector(32 downto 0);
  signal rq      : rq_t := (others => (others => '0'));
  signal q_wp, q_rq, q_rs : natural range 0 to FD - 1 := 0;
  signal q_wait, q_infl   : natural range 0 to FD := 0;
  signal outst   : natural range 0 to FD := 0;           -- pixels from the counter step to the output register
  signal adv     : std_logic;
  signal req_fire : std_logic;
  signal u_head  : std_logic_vector(32 downto 0);

begin

  s_fb   <= r_fb2 when r_pmode(1) = '1' else r_fb1;
  s_disp <= r_d2  when r_pmode(1) = '1' else r_d1;
  s_ov_cand <= '1' when r_pmode(1 downto 0) = "11" and r_pmode(5) = '1' and r_pmode(7) = '0'
                        and r_pmode(15 downto 8) = x"FF"
                        and r_d1(26 downto 23) = r_d2(26 downto 23)
                        and r_d1(28 downto 27) = r_d2(28 downto 27) else '0';

  -- next job of the setup order (the last job stays)
  pj <= job when state /= S_DIV else
        J_H  when job = J_W  else
        J_OW when job = J_H  else
        J_OH when job = J_OW else
        J_OX when job = J_OH else
        J_OY;

  -- the unit issues a pixel only if the FIFO has room for all pixels in flight
  go <= '1' when (not MEM_VAR and f_cnt <= 4) or (MEM_VAR and outst < FD) else '0';
  adv <= run_v and go;

  o_busy       <= '0' when state = S_IDLE else '1';
  o_info_valid <= info_valid;
  o_active     <= active;
  o_width      <= std_logic_vector(width);
  o_height     <= std_logic_vector(height);

  -- Setup and raster counters
  p_ctrl : process (clk)
    variable rem_n : unsigned(5 downto 0);
    variable q_n   : unsigned(13 downto 0);
    variable w_ok : boolean;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state <= S_IDLE; info_valid <= '0'; active <= '0'; run_v <= '0'; ov_active <= '0';
      else
        case state is
          when S_IDLE =>
            if i_start = '1' then
              r_pmode <= i_pmode; r_smode2 <= i_smode2; r_fb1 <= i_dispfb1; r_fb2 <= i_dispfb2;
              r_d1 <= i_display1; r_d2 <= i_display2; r_tv <= i_tv; r_pal <= i_pal;
              info_valid <= '0'; active <= '0'; ov_active <= '0';
              width <= (others => '0'); height <= (others => '0');
              if i_pmode(1 downto 0) = "00" then
                info_valid <= '1';                       -- no circuit: no picture
              else
                job <= J_W; state <= S_PRE; dv_cnt <= 0;
              end if;
            end if;

          when S_PRE =>
            -- wait for the operand pipeline (4 stages) of the first division
            if dv_cnt = 3 then
              dv_cnt <= 0; state <= S_LOAD;
            else
              dv_cnt <= dv_cnt + 1;
            end if;

          when S_LOAD =>
            neg    <= pre_neg;
            dv_q   <= pre_num;
            dv_den <= pre_den;
            dv_rem <= (others => '0');
            dv_cnt <= 0;
            state  <= S_DIV;

          when S_DIV =>
            -- restoring division, one quotient bit in each clock
            rem_n := dv_rem(4 downto 0) & dv_q(13);
            q_n   := dv_q(12 downto 0) & '0';
            if rem_n >= dv_den then
              rem_n := rem_n - dv_den;
              q_n(0) := '1';
            end if;
            dv_rem <= rem_n;
            dv_q   <= q_n;
            if dv_cnt = 13 then
              dv_cnt <= 0;
              case job is
                when J_W =>
                  width <= q_n(11 downto 0);
                  if q_n > 2048 then width <= (others => '0'); end if;   -- no picture
                  job <= J_H; state <= S_LOAD;
                when J_H =>
                  height <= q_n(11 downto 0);
                  if q_n > 2048 then height <= (others => '0'); end if;
                  if width /= 0 and q_n /= 0 and q_n <= 2048 then
                    active <= '1';
                    if s_ov_cand = '1' then
                      job <= J_OW; state <= S_LOAD;
                    else
                      px <= (others => '0'); py <= (others => '0'); run_v <= '1';
                      info_valid <= '1'; state <= S_RUN;
                    end if;
                  else
                    info_valid <= '1'; state <= S_IDLE;
                  end if;
                when J_OW =>
                  ow <= q_n(11 downto 0);
                  if q_n > 2048 then ow <= (others => '0'); end if;
                  job <= J_OH; state <= S_LOAD;
                when J_OH =>
                  oh <= q_n(11 downto 0);
                  if q_n > 2048 then oh <= (others => '0'); end if;
                  job <= J_OX; state <= S_LOAD;
                when J_OX =>
                  if neg = '1' then ox <= -signed(resize(q_n, 16)); else ox <= signed(resize(q_n, 16)); end if;
                  job <= J_OY; state <= S_LOAD;
                when J_OY =>
                  if neg = '1' then oy <= -signed(resize(q_n, 16)); else oy <= signed(resize(q_n, 16)); end if;
                  if ow /= 0 and oh /= 0 then ov_active <= '1'; end if;
                  px <= (others => '0'); py <= (others => '0'); run_v <= '1';
                  info_valid <= '1'; state <= S_RUN;
              end case;
            else
              dv_cnt <= dv_cnt + 1;
            end if;

          when S_RUN =>
            if go = '0' then
              null;                                      -- FIFO is full: hold the counters
            elsif px = width - 1 then
              px <= (others => '0');
              if py = height - 1 then
                run_v <= '0'; state <= S_DRAIN;
              else
                py <= py + 1;
              end if;
            else
              px <= px + 1;
            end if;

          when S_DRAIN =>
            if out_eof = '1' and i_ready = '1' then
              state <= S_IDLE;                           -- the last pixel moves now
            end if;
        end case;
      end if;
    end if;
  end process p_ctrl;

  -- Operand pipeline of the divider. The registers r_* do not change during the setup.
  -- Stage 1 picks the fields. Stage 2 makes the sum, the halving or the difference.
  -- Stages 3 and 4 apply the limits of the video mode (shown_lines of the CPU GS).
  p_pre : process (clk)
    variable dh, dy, scale, hlim, lmax, top, span, below : natural;
  begin
    if rising_edge(clk) then
      -- stage 1
      p1_crop <= '0';
      case pj is
        when J_W =>
          p1_kind <= K_DIM; p1_a <= unsigned(s_disp(43 downto 32));
          p1_den <= resize(unsigned(s_disp(26 downto 23)), 6) + 1;
        when J_OW =>
          p1_kind <= K_DIM; p1_a <= unsigned(r_d1(43 downto 32));
          p1_den <= resize(unsigned(r_d1(26 downto 23)), 6) + 1;
        when J_H =>
          p1_kind <= K_LINES; p1_a <= resize(unsigned(s_disp(54 downto 44)), 12);
          p1_b <= resize(unsigned(s_disp(22 downto 12)), 12); p1_crop <= '1';
          p1_den <= resize(unsigned(s_disp(28 downto 27)), 6) + 1;
        when J_OH =>
          p1_kind <= K_LINES; p1_a <= resize(unsigned(r_d1(54 downto 44)), 12);
          p1_b <= resize(unsigned(r_d1(22 downto 12)), 12);
          p1_den <= resize(unsigned(r_d1(28 downto 27)), 6) + 1;
        when J_OX =>
          p1_kind <= K_DIFF; p1_a <= unsigned(r_d1(11 downto 0)); p1_b <= unsigned(r_d2(11 downto 0));
          p1_den <= resize(unsigned(r_d2(26 downto 23)), 6) + 1;
        when J_OY =>
          p1_kind <= K_DIFF; p1_a <= resize(unsigned(r_d1(22 downto 12)), 12);
          p1_b <= resize(unsigned(r_d2(22 downto 12)), 12);
          p1_den <= resize(unsigned(r_d2(28 downto 27)), 6) + 1;
      end case;

      -- stage 2
      p2_kind <= p1_kind; p2_den <= p1_den; p2_neg <= '0'; p2_dy <= (others => '0');
      case p1_kind is
        when K_DIM =>
          p2_num <= resize(p1_a, 14) + 1;
        when K_LINES =>
          dh := to_integer(p1_a) + 1;
          case to_integer(p1_den) is
            when 1      => hlim := 577;
            when 2      => hlim := 1154;
            when 3      => hlim := 1731;
            when others => hlim := 2308;
          end case;
          if r_smode2(1 downto 0) = "01" and dh >= hlim then
            dh := dh / 2;
          end if;
          p2_num <= to_unsigned(dh, 14);
          if p1_crop = '1' then p2_dy <= p1_b; end if;
        when K_DIFF =>
          if p1_a < p1_b then
            p2_num <= resize(p1_b - p1_a, 14); p2_neg <= '1';
          else
            p2_num <= resize(p1_a - p1_b, 14);
          end if;
      end case;

      -- stage 3: shown_lines, part 1 (the number of lines below the first line, the first limit)
      p3_kind <= p2_kind; p3_den <= p2_den; p3_neg <= p2_neg; p3_num <= p2_num;
      if r_tv = '0' then
        p3_r <= p2_num; p3_below <= (others => '0'); p3_span <= (others => '0');
      else
        if r_smode2(0) = '1' then scale := 2; else scale := 1; end if;
        if r_pal = '1' then
          lmax := 288 * scale; top := 36 * scale; span := 256 * scale;
        else
          lmax := 240 * scale; top := 25 * scale; span := 224 * scale;
        end if;
        dy := to_integer(p2_dy);
        if dy > top then below := minimum(dy - top, span); else below := 0; end if;
        p3_r <= to_unsigned(minimum(to_integer(p2_num), lmax), 14);
        p3_below <= to_unsigned(below, 12);
        p3_span <= to_unsigned(span, 12);
      end if;

      -- stage 4: shown_lines, part 2
      pre_den <= p3_den; pre_neg <= p3_neg;
      if p3_kind = K_LINES then
        if p3_below /= 0 then
          pre_num <= to_unsigned(minimum(to_integer(p3_r), to_integer(p3_span - p3_below)), 14);
        else
          pre_num <= p3_r;
        end if;
      else
        pre_num <= p3_num;
      end if;
    end if;
  end process p_pre;

  -- Pipeline stage 1: select the circuit for the pixel and make the input of gs_addr.
  p_s1 : process (clk)
    variable lx, ly : signed(15 downto 0);
    variable inside : boolean;
    variable halved : boolean;
    variable xs, ys : unsigned(11 downto 0);
    variable row    : unsigned(11 downto 0);
    variable fbp    : unsigned(8 downto 0);
  begin
    if rising_edge(clk) then
      halved := r_smode2(1 downto 0) = "11";
      lx := signed(resize(px, 16)) - ox;
      ly := signed(resize(py, 16)) - oy;
      inside := ov_active = '1' and lx >= 0 and lx < signed(resize(ow, 16)) and ly >= 0 and ly < signed(resize(oh, 16));
      g_valid <= run_v and go;
      s1_sof  <= '0'; s1_eol <= '0'; s1_eof <= '0';
      if px = 0 and py = 0 then s1_sof <= '1'; end if;
      if px = width - 1 then
        s1_eol <= '1';
        if py = height - 1 then s1_eof <= '1'; end if;
      end if;
      if inside then
        -- circuit 1 over the picture
        if halved then row := unsigned(ly(11 downto 0)) srl 1; else row := unsigned(ly(11 downto 0)); end if;
        xs := resize(unsigned(r_fb1(42 downto 32)), 12) + unsigned(lx(11 downto 0));
        ys := resize(unsigned(r_fb1(53 downto 43)), 12) + row;
        g_psm <= '0' & r_fb1(19 downto 15);
        s1_psm <= r_fb1(19 downto 15);
        fbp := unsigned(r_fb1(8 downto 0));
        g_bw  <= r_fb1(14 downto 9);
      else
        if halved then row := py srl 1; else row := py; end if;
        xs := resize(unsigned(s_fb(42 downto 32)), 12) + px;
        ys := resize(unsigned(s_fb(53 downto 43)), 12) + row;
        g_psm <= '0' & s_fb(19 downto 15);
        s1_psm <= s_fb(19 downto 15);
        fbp := unsigned(s_fb(8 downto 0));
        g_bw  <= s_fb(14 downto 9);
      end if;
      g_bp <= std_logic_vector(fbp) & "00000";
      g_x  <= std_logic_vector(xs(10 downto 0));
      g_y  <= std_logic_vector(ys(10 downto 0));
    end if;
  end process p_s1;

  u_addr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => g_valid,
      i_psm    => g_psm,
      i_bp     => g_bp,
      i_bw     => g_bw,
      i_x      => g_x,
      i_y      => g_y,
      o_valid  => a_valid,
      o_addr   => a_addr,
      o_nibble => a_nib,
      o_size   => a_size
    );

  o_rd_en   <= a_valid when not MEM_VAR else '0';
  o_rd_addr <= a_addr(21 downto 2) when not MEM_VAR else rq(q_rq)(19 downto 0);
  o_rd_valid <= '1' when MEM_VAR and q_wait /= 0 else '0';
  req_fire  <= '1' when MEM_VAR and q_wait /= 0 and i_rd_ready = '1' else '0';
  u_head    <= rq(q_rs);

  -- Request queue and count of the pixels in the unit (MEM_VAR = true only)
  p_rq : process (clk)
    variable wait_n, infl_n : natural range 0 to FD;
    variable o_n : natural range 0 to FD;
    variable dec : boolean;
  begin
    if rising_edge(clk) then
      if MEM_VAR then
        wait_n := q_wait; infl_n := q_infl; o_n := outst;
        if a_valid = '1' then
          rq(q_wp) <= m2_sof & m2_eol & m2_eof & m2_psm & a_addr(1 downto 0) & a_nib & a_size & a_addr(21 downto 2);
          assert q_wait + q_infl < FD report "gs_pcrtc: request queue overflow" severity failure;
          if q_wp = FD - 1 then q_wp <= 0; else q_wp <= q_wp + 1; end if;
          wait_n := wait_n + 1;
        end if;
        if req_fire = '1' then
          if q_rq = FD - 1 then q_rq <= 0; else q_rq <= q_rq + 1; end if;
          wait_n := wait_n - 1; infl_n := infl_n + 1;
        end if;
        if i_rd_rvalid = '1' then
          assert q_infl /= 0 report "gs_pcrtc: response without a request" severity failure;
          if q_rs = FD - 1 then q_rs <= 0; else q_rs <= q_rs + 1; end if;
          infl_n := infl_n - 1;
        end if;
        if adv = '1' then o_n := o_n + 1; end if;
        if i_ready = '1' and (f_cnt /= 0 or i_rd_rvalid = '1') then o_n := o_n - 1; end if;
        q_wait <= wait_n; q_infl <= infl_n; outst <= o_n;
        if rst = '1' then
          q_wp <= 0; q_rq <= 0; q_rs <= 0; q_wait <= 0; q_infl <= 0; outst <= 0;
        end if;
      end if;
    end if;
  end process p_rq;

  -- Pipeline stage 2 and 3: carry the flags while the memory reads
  p_meta : process (clk)
  begin
    if rising_edge(clk) then
      m2_sof <= s1_sof; m2_eol <= s1_eol; m2_eof <= s1_eof; m2_psm <= s1_psm;
      m3_v   <= a_valid;
      m3_sof <= m2_sof; m3_eol <= m2_eol; m3_eof <= m2_eof; m3_psm <= m2_psm;
      m3_lo  <= a_addr(1 downto 0); m3_nib <= a_nib; m3_size <= a_size;
    end if;
  end process p_meta;

  -- Pipeline stage 4: pick the pixel value from the word and make the colour. The output
  -- register takes the pixel when i_ready = '1'. The pixels that come while the output holds
  -- go to the FIFO. The output register takes the FIFO pixels first.
  p_out : process (clk)
    variable w : std_logic_vector(31 downto 0);
    variable v : std_logic_vector(31 downto 0);
    variable b : std_logic_vector(7 downto 0);
    variable c : std_logic_vector(23 downto 0);
    variable n : std_logic_vector(26 downto 0);   -- sof, eol, eof, R, G, B of the new pixel
    variable h : std_logic_vector(26 downto 0);   -- pixel for the output register
    variable hv : std_logic;
    variable push, pop : boolean;
    variable cnt : natural range 0 to FD;
    variable u_v, u_sof, u_eol, u_eof, u_nib : std_logic;
    variable u_psm  : std_logic_vector(4 downto 0);
    variable u_lo, u_size : std_logic_vector(1 downto 0);
  begin
    if rising_edge(clk) then
      w := i_rd_data;
      if MEM_VAR then
        u_v := i_rd_rvalid;
        u_sof := u_head(32); u_eol := u_head(31); u_eof := u_head(30); u_psm := u_head(29 downto 25);
        u_lo := u_head(24 downto 23); u_nib := u_head(22); u_size := u_head(21 downto 20);
      else
        u_v := m3_v; u_sof := m3_sof; u_eol := m3_eol; u_eof := m3_eof; u_psm := m3_psm;
        u_lo := m3_lo; u_nib := m3_nib; u_size := m3_size;
      end if;
      case u_size is
        when "11" => v := w;
        when "10" =>
          if u_lo(1) = '1' then v := x"0000" & w(31 downto 16); else v := x"0000" & w(15 downto 0); end if;
        when others =>
          case u_lo is
            when "00" => b := w(7 downto 0);
            when "01" => b := w(15 downto 8);
            when "10" => b := w(23 downto 16);
            when others => b := w(31 downto 24);
          end case;
          if u_size = "00" then
            if u_nib = '1' then v := x"0000000" & b(7 downto 4); else v := x"0000000" & b(3 downto 0); end if;
          else
            v := x"000000" & b;
          end if;
      end case;
      if u_psm = "00010" or u_psm = "01010" then
        -- PSMCT16 and PSMCT16S: 5 bits to 8 bits, the low 3 bits are 0
        c := v(14 downto 10) & "000" & v(9 downto 5) & "000" & v(4 downto 0) & "000";
      else
        c := v(23 downto 0);
      end if;
      n := (u_v and u_sof) & (u_v and u_eol) & (u_v and u_eof) & c(7 downto 0) & c(15 downto 8) & c(23 downto 16);

      push := false; pop := false;
      cnt := f_cnt;
      if i_ready = '1' then
        if f_cnt /= 0 then
          h := fifo(f_rp); hv := '1';
          pop := true;
          push := u_v = '1';
        else
          h := n; hv := u_v;
        end if;
        o_valid <= hv;
        o_sof   <= h(26);
        o_eol   <= h(25);
        o_eof   <= h(24);
        out_eof <= hv and h(24);
        o_r     <= h(23 downto 16);
        o_g     <= h(15 downto 8);
        o_b     <= h(7 downto 0);
      else
        push := u_v = '1';
      end if;
      if push then
        fifo(f_wp) <= n;
        if f_wp = FD - 1 then f_wp <= 0; else f_wp <= f_wp + 1; end if;
        assert cnt < FD report "gs_pcrtc: FIFO overflow" severity failure;
        cnt := cnt + 1;
      end if;
      if pop then
        if f_rp = FD - 1 then f_rp <= 0; else f_rp <= f_rp + 1; end if;
        cnt := cnt - 1;
      end if;
      f_cnt <= cnt;
      if rst = '1' then
        f_cnt <= 0; f_wp <= 0; f_rp <= 0;
      end if;
    end if;
  end process p_out;

end architecture rtl;
