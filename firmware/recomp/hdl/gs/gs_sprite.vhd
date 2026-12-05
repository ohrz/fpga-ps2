-------------------------------------------------------------------------------
-- Title      : GS sprite with one colour: pixel writes into GS memory (PLAN M5f)
-- File       : gs_sprite.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Draws one SPRITE primitive with one colour (no texture, no blending, no Z test,
-- no fog). The rules are the rules of the CPU GS of ps2-native-recomp
-- (runtime/src/gs/raster.cpp: sprite, shade, write_frame, make_setup).
-- Inputs: the register values of the drawing context (FRAME, SCISSOR, XYOFFSET,
-- FBA), SCANMSK, the two XYZ2 values and RGBAQ at the time of the second XYZ2.
-- The unit keeps a copy of the inputs at the start pulse.
-- Rules:
--   1. Position: (X - OFX) / 16 and (Y - OFY) / 16, X, Y and OF are 16 bits unsigned.
--   2. The vertex order is not important (minimum and maximum of the two vertices).
--   3. Pixels: x from ceil(left) to ceil(right) - 1, y from ceil(top) to ceil(bottom) - 1.
--   4. Clip to SCISSOR (SCAX0 <= x <= SCAX1, SCAY0 <= y <= SCAY1).
--   5. SCANMSK 2 removes the even lines, SCANMSK 3 removes the odd lines.
--   6. Colour: R, G, B, A of RGBAQ. FBA = 1 sets bit 7 of A.
--   7. Pixel data for each format of FRAME.PSM:
--      PSMCT32, PSMZ32, unknown codes: 32 bits.
--      PSMCT24, PSMZ24: bytes 0 to 2, byte 3 does not change.
--      PSMCT16, PSMCT16S: A1 B5 G5 R5 (the high 5 bits of each colour, bit 7 of A).
--      PSMZ16, PSMZ16S: bits 15..0 of the 32-bit colour.
--      PSMT8, PSMT8H: R (bits 7..0 of the colour).
--      PSMT4, PSMT4HL, PSMT4HH: not supported, the unit writes nothing.
-- The order of the pixel writes is line by line, left to right.
-- Output: one pixel write in each clock, with back pressure (o_valid, i_ready).
-- A write is a 32-bit word address, data on the byte lanes and a byte enable.
-- The address comes from gs_addr (1 clock). o_done is a pulse of 1 clock after
-- the last write. o_unsup is '1' with o_done if the format is not supported.
-- The unit does not use FBMSK (it must be 0), TEST, ALPHA, ZBUF, PRIM and DTHE.
-- Tile stage (PLAN_PERFORMANCE S4 part 2): with i_tile = '1' at the start pulse the unit gives the rectangle
-- (o_rect_valid, a pulse, with o_rx0, o_rx1, o_ry0 and o_ry1) and gives no pixel. Then it waits. i_tile_rej
-- (a pulse) starts the pixels as without i_tile. i_tile_done (a pulse) ends the primitive (o_done).
-- An empty rectangle or a format that is not supported ends the primitive without o_rect_valid.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_sprite is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    -- start pulse and the register values (kept at the start pulse)
    i_start    : in  std_logic;
    i_frame    : in  std_logic_vector(63 downto 0);  -- FRAME_1 or FRAME_2
    i_scissor  : in  std_logic_vector(63 downto 0);  -- SCISSOR_1 or SCISSOR_2
    i_xyoffset : in  std_logic_vector(63 downto 0);  -- XYOFFSET_1 or XYOFFSET_2
    i_fba      : in  std_logic;                      -- FBA_1 or FBA_2, bit 0
    i_scanmsk  : in  std_logic_vector(1 downto 0);   -- SCANMSK, bits 1..0
    i_xyz0     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 0
    i_xyz1     : in  std_logic_vector(63 downto 0);  -- XYZ2 of vertex 1
    i_rgbaq    : in  std_logic_vector(63 downto 0);  -- RGBAQ of vertex 1
    -- tile stage
    i_tile      : in  std_logic := '0';
    o_rect_valid: out std_logic;
    o_rx0       : out std_logic_vector(10 downto 0);
    o_rx1       : out std_logic_vector(10 downto 0);
    o_ry0       : out std_logic_vector(10 downto 0);
    o_ry1       : out std_logic_vector(10 downto 0);
    i_tile_rej  : in  std_logic := '0';
    i_tile_done : in  std_logic := '0';
    o_busy     : out std_logic;
    o_done     : out std_logic;
    o_unsup    : out std_logic;
    -- pixel writes
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_addr     : out std_logic_vector(19 downto 0);  -- 32-bit word address (byte address / 4)
    o_be       : out std_logic_vector(3 downto 0);   -- byte enable, bit 0 = byte 0 of the word
    o_data     : out std_logic_vector(31 downto 0);
    o_x        : out std_logic_vector(10 downto 0);  -- pixel position (for test only)
    o_y        : out std_logic_vector(10 downto 0)
  );
end entity gs_sprite;

architecture rtl of gs_sprite is

  type state_t is (S_IDLE, S_REL, S_ORD, S_CEIL, S_CLIP, S_FIN, S_TILE, S_RUN);
  -- F16P: 16 bits packed (A1 B5 G5 R5), F16R: bits 15..0 of the colour
  type fmt_t is (F32, F24, F16P, F16R, F8, FNONE);

  signal state     : state_t := S_IDLE;

  -- copy of the inputs
  signal r_frame   : std_logic_vector(63 downto 0) := (others => '0');
  signal r_scissor : std_logic_vector(63 downto 0) := (others => '0');
  signal r_offset  : std_logic_vector(63 downto 0) := (others => '0');
  signal r_xyz0    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_xyz1    : std_logic_vector(31 downto 0) := (others => '0');
  signal r_colour  : std_logic_vector(31 downto 0) := (others => '0');
  signal r_scanmsk : std_logic_vector(1 downto 0)  := (others => '0');
  signal r_tile    : std_logic := '0';
  signal rect_v    : std_logic := '0';

  -- values of the setup clock
  signal fmt       : fmt_t := F32;
  signal min_x     : unsigned(10 downto 0) := (others => '0');
  signal max_x     : unsigned(10 downto 0) := (others => '0');
  signal max_y     : unsigned(10 downto 0) := (others => '0');

  -- registers of the setup pipeline (one step in each clock)
  signal p_x0, p_x1, p_y0, p_y1     : signed(17 downto 0) := (others => '0');
  signal p_lx, p_hx, p_ly, p_hy     : signed(17 downto 0) := (others => '0');
  signal p_cx0, p_cx1, p_cy0, p_cy1 : signed(17 downto 0) := (others => '0');
  signal p_f                        : fmt_t := F32;

  -- pixel counter
  signal it_run    : std_logic := '0';
  signal it_x      : unsigned(10 downto 0) := (others => '0');
  signal it_y      : unsigned(10 downto 0) := (others => '0');

  -- output stage (aligned with the gs_addr output)
  signal out_valid : std_logic := '0';
  signal out_x     : unsigned(10 downto 0) := (others => '0');
  signal out_y     : unsigned(10 downto 0) := (others => '0');
  signal stall     : std_logic;

  -- gs_addr connection
  signal a_x       : std_logic_vector(10 downto 0);
  signal a_y       : std_logic_vector(10 downto 0);
  signal a_valid   : std_logic;
  signal a_addr    : std_logic_vector(21 downto 0);
  signal a_nibble  : std_logic;
  signal a_size    : std_logic_vector(1 downto 0);

  -- ceil(v / 16) for a value with 4 bits of fraction
  function ceil16(v : signed(17 downto 0)) return signed is
  begin
    return shift_right(v + 15, 4);
  end function;

  -- (vertex - offset) as a signed value with 4 bits of fraction
  function rel(v : std_logic_vector(15 downto 0); o : std_logic_vector(15 downto 0)) return signed is
  begin
    return signed(resize(unsigned(v), 18)) - signed(resize(unsigned(o), 18));
  end function;

  function minimum(a, b : signed(17 downto 0)) return signed is
  begin
    if a < b then
      return a;
    end if;
    return b;
  end function;

  function maximum(a, b : signed(17 downto 0)) return signed is
  begin
    if a > b then
      return a;
    end if;
    return b;
  end function;

  -- SCANMSK: '1' if the unit writes the line y
  function line_on(y : unsigned(10 downto 0); msk : std_logic_vector(1 downto 0)) return std_logic is
  begin
    if (msk = "10" and y(0) = '0') or (msk = "11" and y(0) = '1') then
      return '0';
    end if;
    return '1';
  end function;

  function format_of(psm : std_logic_vector(5 downto 0)) return fmt_t is
  begin
    case psm is
      when "000001" | "110001" => return F24;    -- PSMCT24, PSMZ24
      when "000010" | "001010" => return F16P;   -- PSMCT16, PSMCT16S
      when "110010" | "111010" => return F16R;   -- PSMZ16, PSMZ16S
      when "010011" | "011011" => return F8;     -- PSMT8, PSMT8H
      when "010100" | "100100" | "101100" => return FNONE;  -- PSMT4, PSMT4HL, PSMT4HH
      when others => return F32;                 -- PSMCT32, PSMZ32, unknown codes
    end case;
  end function;

begin

  addr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => '1',
      i_psm    => r_frame(29 downto 24),
      i_bp     => r_frame(8 downto 0) & "00000",   -- FBP * 32 blocks
      i_bw     => r_frame(21 downto 16),
      i_x      => a_x,
      i_y      => a_y,
      o_valid  => a_valid,
      o_addr   => a_addr,
      o_nibble => a_nibble,
      o_size   => a_size
    );

  -- A stalled output stage sends its own pixel again to gs_addr. Thus the address stays.
  stall <= out_valid and not i_ready;
  a_x   <= std_logic_vector(out_x) when stall = '1' else std_logic_vector(it_x);
  a_y   <= std_logic_vector(out_y) when stall = '1' else std_logic_vector(it_y);

  process (clk)
    variable sc_x0, sc_x1       : signed(17 downto 0);
    variable sc_y0, sc_y1       : signed(17 downto 0);
  begin
    if rising_edge(clk) then
      o_done  <= '0';
      o_unsup <= '0';
      rect_v  <= '0';

      -- output stage and pixel counter
      if stall = '0' then
        out_valid <= it_run and line_on(it_y, r_scanmsk);
        out_x     <= it_x;
        out_y     <= it_y;
        if it_run = '1' then
          if it_x = max_x then
            it_x <= min_x;
            if it_y = max_y then
              it_run <= '0';
            else
              it_y <= it_y + 1;
            end if;
          else
            it_x <= it_x + 1;
          end if;
        end if;
      end if;

      case state is
        when S_IDLE =>
          if i_start = '1' then
            r_frame   <= i_frame;
            r_scissor <= i_scissor;
            r_offset  <= i_xyoffset;
            r_xyz0    <= i_xyz0(31 downto 0);
            r_xyz1    <= i_xyz1(31 downto 0);
            r_colour  <= (i_rgbaq(31) or i_fba) & i_rgbaq(30 downto 0);
            r_scanmsk <= i_scanmsk;
            r_tile    <= i_tile;
            state     <= S_REL;
          end if;

        when S_REL =>
          -- step 1, rule 1: position relative to the offset (12.4 fixed point)
          p_x0  <= rel(r_xyz0(15 downto 0), r_offset(15 downto 0));
          p_x1  <= rel(r_xyz1(15 downto 0), r_offset(15 downto 0));
          p_y0  <= rel(r_xyz0(31 downto 16), r_offset(47 downto 32));
          p_y1  <= rel(r_xyz1(31 downto 16), r_offset(47 downto 32));
          p_f   <= format_of(r_frame(29 downto 24));
          state <= S_ORD;

        when S_ORD =>
          -- step 2, rule 2: the vertex order is not important
          p_lx  <= minimum(p_x0, p_x1);
          p_hx  <= maximum(p_x0, p_x1);
          p_ly  <= minimum(p_y0, p_y1);
          p_hy  <= maximum(p_y0, p_y1);
          state <= S_CEIL;

        when S_CEIL =>
          -- step 3, rule 3: pixel centres in [left, right)
          -- ceil16(v) - 1 is the same as shift_right(v - 1, 4)
          p_cx0 <= ceil16(p_lx);
          p_cx1 <= shift_right(p_hx - 1, 4);
          p_cy0 <= ceil16(p_ly);
          p_cy1 <= shift_right(p_hy - 1, 4);
          state <= S_CLIP;

        when S_CLIP =>
          -- step 4, rule 4: clip to the scissor
          sc_x0 := signed(resize(unsigned(r_scissor(10 downto 0)), 18));
          sc_x1 := signed(resize(unsigned(r_scissor(26 downto 16)), 18));
          sc_y0 := signed(resize(unsigned(r_scissor(42 downto 32)), 18));
          sc_y1 := signed(resize(unsigned(r_scissor(58 downto 48)), 18));
          p_lx  <= maximum(sc_x0, p_cx0);
          p_hx  <= minimum(sc_x1, p_cx1);
          p_ly  <= maximum(sc_y0, p_cy0);
          p_hy  <= minimum(sc_y1, p_cy1);
          state <= S_FIN;

        when S_FIN =>
          -- step 5: the range is 0 to 2047 if the rectangle is not empty
          fmt    <= p_f;
          min_x  <= unsigned(p_lx(10 downto 0));
          max_x  <= unsigned(p_hx(10 downto 0));
          max_y  <= unsigned(p_hy(10 downto 0));
          it_x   <= unsigned(p_lx(10 downto 0));
          it_y   <= unsigned(p_ly(10 downto 0));
          if p_lx > p_hx or p_ly > p_hy or p_f = FNONE then
            it_run  <= '0';
            o_done  <= '1';
            o_unsup <= '1' when p_f = FNONE else '0';
            state   <= S_IDLE;
          elsif r_tile = '1' then
            rect_v <= '1';
            state  <= S_TILE;
          else
            it_run <= '1';
            state  <= S_RUN;
          end if;

        when S_TILE =>
          if i_tile_rej = '1' then
            it_run <= '1';
            state  <= S_RUN;
          elsif i_tile_done = '1' then
            o_done <= '1';
            state  <= S_IDLE;
          end if;

        when S_RUN =>
          -- end after the output stage sent the last pixel
          if it_run = '0' and stall = '0' then
            o_done <= '1';
            state  <= S_IDLE;
          end if;
      end case;

      if rst = '1' then
        state     <= S_IDLE;
        it_run    <= '0';
        out_valid <= '0';
        o_done    <= '0';
        o_unsup   <= '0';
        rect_v    <= '0';
      end if;
    end if;
  end process;

  -- rules 6 and 7: data and byte enable for the format
  process (all)
    variable c   : std_logic_vector(31 downto 0);
    variable h   : std_logic_vector(15 downto 0);
    variable sel : std_logic_vector(1 downto 0);
  begin
    c   := r_colour;
    sel := a_addr(1 downto 0);
    case fmt is
      when F24 =>
        o_data <= c;
        o_be   <= "0111";
      when F16P | F16R =>
        if fmt = F16P then
          h := c(31) & c(23 downto 19) & c(15 downto 11) & c(7 downto 3);
        else
          h := c(15 downto 0);
        end if;
        o_data <= h & h;
        o_be   <= "1100" when sel(1) = '1' else "0011";
      when F8 =>
        o_data <= c(7 downto 0) & c(7 downto 0) & c(7 downto 0) & c(7 downto 0);
        case sel is
          when "00"   => o_be <= "0001";
          when "01"   => o_be <= "0010";
          when "10"   => o_be <= "0100";
          when others => o_be <= "1000";
        end case;
      when others =>
        o_data <= c;
        o_be   <= "1111";
    end case;
  end process;

  o_valid <= out_valid;
  o_addr  <= a_addr(21 downto 2);
  o_x     <= std_logic_vector(out_x);
  o_y     <= std_logic_vector(out_y);
  o_busy  <= '0' when state = S_IDLE else '1';
  o_rect_valid <= rect_v;
  o_rx0   <= std_logic_vector(min_x);
  o_rx1   <= std_logic_vector(max_x);
  o_ry0   <= std_logic_vector(it_y);
  o_ry1   <= std_logic_vector(max_y);

end architecture rtl;
