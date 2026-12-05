-------------------------------------------------------------------------------
-- Title      : GS memory address (swizzle) for all pixel formats (PLAN M5)
-- File       : gs_addr.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Calculates the byte address of a pixel in the 4 MiB memory of the GS.
-- Inputs: pixel format (PSM), base pointer (BP, in 256-byte blocks), buffer width
-- (BW, in 64 pixels), pixel position x and y.
-- The memory has pages of 8 KiB. A page has 32 blocks of 256 bytes. A block has
-- 4 columns of 64 bytes. The order of the blocks and the words in a page depends
-- on the format. The bit permutations come from the swizzle tables of the CPU GS
-- of ps2-native-recomp (runtime/src/gs/gs.cpp, build_tables).
-- Output: byte address (22 bits, the address wraps at 4 MiB), the nibble select
-- for 4-bit formats ('1' = bits 7..4 of the byte) and the size of the pixel.
-- For PSMT8H, PSMT4HL and PSMT4HH, the address is byte 3 of the 32-bit word.
-- Unknown formats use the PSMCT32 layout, as the CPU GS does.
-- Latency: 1 clock. i_en = '0' keeps the outputs (a clock enable of the output registers).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_addr is
  port (
    clk      : in  std_logic;
    i_valid  : in  std_logic;
    i_en     : in  std_logic := '1';              -- '0': the outputs keep their values
    i_psm    : in  std_logic_vector(5 downto 0);
    i_bp     : in  std_logic_vector(13 downto 0);
    i_bw     : in  std_logic_vector(5 downto 0);
    i_x      : in  std_logic_vector(10 downto 0);
    i_y      : in  std_logic_vector(10 downto 0);
    o_valid  : out std_logic;
    o_addr   : out std_logic_vector(21 downto 0);
    o_nibble : out std_logic;                     -- '1': bits 7..4 of the byte (4-bit formats)
    o_size   : out std_logic_vector(1 downto 0)   -- "00" 4 bits, "01" 8 bits, "10" 16 bits, "11" 32 bits
  );
end entity gs_addr;

architecture rtl of gs_addr is

  constant PSMCT32  : std_logic_vector(5 downto 0) := "000000";
  constant PSMCT24  : std_logic_vector(5 downto 0) := "000001";
  constant PSMCT16  : std_logic_vector(5 downto 0) := "000010";
  constant PSMCT16S : std_logic_vector(5 downto 0) := "001010";
  constant PSMT8    : std_logic_vector(5 downto 0) := "010011";
  constant PSMT4    : std_logic_vector(5 downto 0) := "010100";
  constant PSMT8H   : std_logic_vector(5 downto 0) := "011011";
  constant PSMT4HL  : std_logic_vector(5 downto 0) := "100100";
  constant PSMT4HH  : std_logic_vector(5 downto 0) := "101100";
  constant PSMZ32   : std_logic_vector(5 downto 0) := "110000";
  constant PSMZ24   : std_logic_vector(5 downto 0) := "110001";
  constant PSMZ16   : std_logic_vector(5 downto 0) := "110010";
  constant PSMZ16S  : std_logic_vector(5 downto 0) := "111010";

  -- The page layouts. Each one has its own page size and its own offset in the page.
  type layout_t is (L32, L16, L16S, L8, L4);

  -- Offset in a page of 32-bit pixels (page 64 x 32). Z formats: blocks in the other order.
  function inner32(x : unsigned(10 downto 0); y : unsigned(10 downto 0); z : std_logic) return unsigned is
    variable blk : unsigned(4 downto 0);
    variable r     : unsigned(12 downto 0);
  begin
    blk := x(5) & y(4) & x(4) & y(3) & x(3);
    if z = '1' then
      blk := blk xor "11000";
    end if;
    -- blk (5 bits), column y2 y1, word x2 x1 y0 x0, byte 0
    r := blk & y(2) & y(1) & x(2) & x(1) & y(0) & x(0) & "00";
    return r;
  end function;

  -- Offset in a page of 16-bit pixels (page 64 x 64). s: PSMCT16S order of the blocks.
  function inner16(x : unsigned(10 downto 0); y : unsigned(10 downto 0); s : std_logic; z : std_logic) return unsigned is
    variable blk : unsigned(4 downto 0);
    variable r     : unsigned(12 downto 0);
  begin
    if s = '1' then
      blk := x(5) & y(4) & y(5) & x(4) & y(3);
    else
      blk := y(5) & x(5) & y(4) & x(4) & y(3);
    end if;
    if z = '1' then
      blk := blk xor "11000";
    end if;
    -- blk, column y2 y1, halfword x2 x1 y0 x0 x3, byte 0
    r := blk & y(2) & y(1) & x(2) & x(1) & y(0) & x(0) & x(3) & '0';
    return r;
  end function;

  -- Offset in a page of 8-bit pixels (page 128 x 64)
  function inner8(x : unsigned(10 downto 0); y : unsigned(10 downto 0)) return unsigned is
    variable blk : unsigned(4 downto 0);
    variable tbl   : std_logic;
    variable r     : unsigned(12 downto 0);
  begin
    blk := x(6) & y(5) & x(5) & y(4) & x(4);
    tbl   := y(1) xor y(2);
    -- blk, column y3 y2, word (x2 xor tbl) x1 y0 x0, byte x3 y1
    r := blk & y(3) & y(2) & (x(2) xor tbl) & x(1) & y(0) & x(0) & x(3) & y(1);
    return r;
  end function;

  -- Offset in a page of 4-bit pixels (page 128 x 128). The nibble select is y1.
  function inner4(x : unsigned(10 downto 0); y : unsigned(10 downto 0)) return unsigned is
    variable blk : unsigned(4 downto 0);
    variable tbl   : std_logic;
    variable r     : unsigned(12 downto 0);
  begin
    blk := y(6) & x(6) & y(5) & x(5) & y(4);
    tbl   := y(1) xor y(2);
    -- blk, column y3 y2, word (x2 xor tbl) x1 y0 x0, byte x4 x3
    r := blk & y(3) & y(2) & (x(2) xor tbl) & x(1) & y(0) & x(0) & x(4) & x(3);
    return r;
  end function;

begin

  process (clk)
    variable x, y      : unsigned(10 downto 0);
    variable bw        : unsigned(5 downto 0);
    variable layout    : layout_t;
    variable z         : std_logic;
    variable page_x    : unsigned(4 downto 0);   -- x / page width (64 or 128)
    variable page_y    : unsigned(6 downto 0);   -- y / page height (32, 64 or 128)
    variable per_row   : unsigned(5 downto 0);   -- pages in a row: BW * 64 / page width, minimum 1
    variable page      : unsigned(12 downto 0);
    variable offset    : unsigned(12 downto 0);
    variable addr      : unsigned(21 downto 0);
    variable nibble    : std_logic;
    variable size      : std_logic_vector(1 downto 0);
    variable byte3     : boolean;
  begin
    if rising_edge(clk) then
      x  := unsigned(i_x);
      y  := unsigned(i_y);
      bw := unsigned(i_bw);
      z  := '0';
      nibble := '0';
      byte3  := false;
      case i_psm is
        when PSMCT32 | PSMCT24 => layout := L32;  size := "11";
        when PSMZ32  | PSMZ24  => layout := L32;  size := "11"; z := '1';
        when PSMCT16           => layout := L16;  size := "10";
        when PSMCT16S          => layout := L16S; size := "10";
        when PSMZ16            => layout := L16;  size := "10"; z := '1';
        when PSMZ16S           => layout := L16S; size := "10"; z := '1';
        when PSMT8             => layout := L8;   size := "01";
        when PSMT4             => layout := L4;   size := "00";
        when PSMT8H            => layout := L32;  size := "01"; byte3 := true;
        when PSMT4HL           => layout := L32;  size := "00"; byte3 := true;
        when PSMT4HH           => layout := L32;  size := "00"; byte3 := true; nibble := '1';
        when others            => layout := L32;  size := "11";
      end case;

      case layout is
        when L32 =>
          page_x := x(10 downto 6);
          page_y := resize(y(10 downto 5), 7);
          per_row := bw;
          offset := inner32(x, y, z);
        when L16 | L16S =>
          page_x := x(10 downto 6);
          page_y := resize(y(10 downto 6), 7);
          per_row := bw;
          if layout = L16S then
            offset := inner16(x, y, '1', z);
          else
            offset := inner16(x, y, '0', z);
          end if;
        when L8 =>
          page_x := resize(x(10 downto 7), 5);
          page_y := resize(y(10 downto 6), 7);
          per_row := '0' & bw(5 downto 1);
          offset := inner8(x, y);
        when L4 =>
          page_x := resize(x(10 downto 7), 5);
          page_y := resize(y(10 downto 7), 7);
          per_row := '0' & bw(5 downto 1);
          offset := inner4(x, y);
          nibble := y(1);
      end case;
      if per_row = 0 then
        per_row := to_unsigned(1, per_row'length);
      end if;

      page := resize(page_x, 13) + resize(page_y * per_row, 13);
      addr := (unsigned(i_bp) & x"00") + (page(8 downto 0) & "0000000000000") + resize(offset, 22);
      if byte3 then
        addr(1 downto 0) := "11";
      end if;

      if i_en = '1' then
        o_valid  <= i_valid;
        o_addr   <= std_logic_vector(addr);
        o_nibble <= nibble;
        o_size   <= size;
      end if;
    end if;
  end process;

end architecture rtl;
