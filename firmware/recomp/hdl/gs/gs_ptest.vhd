-------------------------------------------------------------------------------
-- Title      : GS pixel test unit: fog, alpha test, destination alpha test (PLAN M5)
-- File       : gs_ptest.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Fog, alpha test and destination alpha test of one pixel. The rules come from
-- the CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp, function shade).
-- The order in the CPU GS is: texture, fog, alpha test, destination alpha test,
-- Z test, alpha blend, write. This unit does the first four steps. gs_ztest does
-- the Z test. gs_blend does the alpha blend.
-- 1. Fog (i_fge = '1'): c = (F * Cs + (255 - F) * FOGCOL) >> 8 for each of R, G and
--    B. The shift truncates. There is no rounding. F 255 and Cs 255 give 254.
--    The alpha value does not change. If i_fge = '0', the colour stays.
-- 2. Alpha test (i_ate = '1'): the unit compares the source alpha i_rgba(31..24)
--    with AREF. The alpha value is the value after texture and after fog.
--    ATST: 0 NEVER, 1 ALWAYS, 2 LESS (a < aref), 3 LEQUAL, 4 EQUAL, 5 GEQUAL,
--    6 GREATER, 7 NOTEQUAL. The compare is unsigned. If i_ate = '0', the test passes.
-- 3. AFAIL, if the alpha test fails:
--    0 KEEP: no colour write and no Z write.
--    1 FB_ONLY: colour write, no Z write.
--    2 ZB_ONLY: no colour write, Z write.
--    3 RGB_ONLY: colour write without alpha, no Z write. The mask keeps the alpha bits.
-- 4. Destination alpha test (i_date = '1'): the unit takes the destination alpha bit
--    of the old frame word. The bit is bit 31 for PSMCT32, bit 15 of the half word
--    for PSMCT16 and PSMCT16S, and always 1 for PSMCT24. If the bit is not equal to
--    DATM, there is no colour write and no Z write. This test is independent of
--    the alpha test. It works also with i_ate = '0'.
-- 5. Colour word: the alpha byte is the source alpha. If i_fba = '1', bit 7 of the
--    alpha byte is set. o_data has the pixel in the format of the frame word:
--    PSMCT32 and PSMCT24: A B G R as bytes 3 to 0. PSMCT16 and PSMCT16S: 5 bits of
--    each colour (bits 7..3 of the byte) and bit 7 of the alpha in bit 15. The
--    16 bits are in both halves of o_data.
-- 6. o_mask is a bit mask of the frame word. A bit of 1 keeps the old bit. It has the
--    FBMSK, the alpha bits for AFAIL RGB_ONLY, and the bytes of the format that
--    the write does not change: byte 3 for PSMCT24 and the other half word for the
--    formats of 16 bits. i_addr1 (bit 1 of the byte address) selects the half word.
--    FBMSK of the formats of 16 bits: bits 7..3, 15..11, 23..19 and 31 of FBMSK.
--    The new word is (o_data and not o_mask) or (i_old and o_mask), if o_fb_we = '1'.
-- 7. o_z_allow is '1' if the alpha test and the destination alpha test allow the Z
--    write. Connect it to i_z_allow of gs_ztest. gs_ztest adds the Z test and ZMSK.
-- 8. Frame formats: i_fpsm is PSMCT32 000000, PSMCT24 000001, PSMCT16 000010 and
--    PSMCT16S 001010. For other values o_unsup is '1' and the unit works as PSMCT32,
--    as the CPU GS does. Alpha blend is not in this unit (ABE = 0).
-- Latency: 2 clocks from i_valid to o_valid. The unit accepts one pixel in each
-- clock. There is no back pressure. The outputs are only valid with o_valid.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_ptest is
  port (
    clk       : in  std_logic;
    i_valid   : in  std_logic;
    i_fpsm    : in  std_logic_vector(5 downto 0);   -- FRAME PSM (bits 29..24)
    i_ate     : in  std_logic;                      -- TEST ATE
    i_atst    : in  std_logic_vector(2 downto 0);   -- TEST ATST
    i_aref    : in  std_logic_vector(7 downto 0);   -- TEST AREF
    i_afail   : in  std_logic_vector(1 downto 0);   -- TEST AFAIL
    i_date    : in  std_logic;                      -- TEST DATE
    i_datm    : in  std_logic;                      -- TEST DATM
    i_fba     : in  std_logic;                      -- FBA
    i_fbmsk   : in  std_logic_vector(31 downto 0);  -- FRAME FBMSK
    i_fge     : in  std_logic;                      -- PRIM FGE
    i_fogcol  : in  std_logic_vector(23 downto 0);  -- FOGCOL: B 23..16, G 15..8, R 7..0
    i_f       : in  std_logic_vector(7 downto 0);   -- fog coefficient F of the pixel
    i_rgba    : in  std_logic_vector(31 downto 0);  -- source colour: A 31..24, B, G, R 7..0
    i_old     : in  std_logic_vector(31 downto 0);  -- old frame word
    i_addr1   : in  std_logic;                      -- bit 1 of the byte address of the pixel
    o_valid   : out std_logic;
    o_color   : out std_logic_vector(31 downto 0);  -- fogged colour, A with FBA, format PSMCT32
    o_fb_we   : out std_logic;                      -- '1': write the colour
    o_z_allow : out std_logic;                      -- '1': the tests allow the Z write
    o_data    : out std_logic_vector(31 downto 0);  -- new data in the format of the frame word
    o_mask    : out std_logic_vector(31 downto 0);  -- '1' keeps the old bit
    o_unsup   : out std_logic                       -- '1': the format is not a frame format
  );
end entity gs_ptest;

architecture rtl of gs_ptest is

  constant PSMCT32  : std_logic_vector(5 downto 0) := "000000";
  constant PSMCT24  : std_logic_vector(5 downto 0) := "000001";
  constant PSMCT16  : std_logic_vector(5 downto 0) := "000010";
  constant PSMCT16S : std_logic_vector(5 downto 0) := "001010";

  -- stage 1
  signal s1_valid : std_logic := '0';
  signal s1_color : std_logic_vector(31 downto 0) := (others => '0');
  signal s1_fpsm  : std_logic_vector(5 downto 0) := (others => '0');
  signal s1_addr1 : std_logic := '0';
  signal s1_fbmsk : std_logic_vector(31 downto 0) := (others => '0');
  signal s1_wfb   : std_logic := '0';
  signal s1_wz    : std_logic := '0';
  signal s1_noal  : std_logic := '0';               -- AFAIL RGB_ONLY: keep the alpha bits
  signal s1_unsup : std_logic := '0';

  function fog_mix(c : std_logic_vector(7 downto 0); fc : std_logic_vector(7 downto 0);
                   f : unsigned(7 downto 0)) return std_logic_vector is
    variable p : unsigned(16 downto 0);
  begin
    p := resize(f * unsigned(c), 17) + resize((to_unsigned(255, 8) - f) * unsigned(fc), 17);
    return std_logic_vector(p(15 downto 8));
  end function fog_mix;

begin

  stage1 : process (clk)
    variable f      : unsigned(7 downto 0);
    variable r, g, b : std_logic_vector(7 downto 0);
    variable a      : unsigned(7 downto 0);
    variable pass   : std_logic;
    variable fail   : std_logic;
    variable wfb    : std_logic;
    variable wz     : std_logic;
    variable noal   : std_logic;
    variable dbit   : std_logic;
    variable dpass  : std_logic;
    variable aout   : std_logic_vector(7 downto 0);
  begin
    if rising_edge(clk) then
      s1_valid <= i_valid;
      if i_valid = '1' then
        -- fog
        f := unsigned(i_f);
        r := i_rgba(7 downto 0);
        g := i_rgba(15 downto 8);
        b := i_rgba(23 downto 16);
        if i_fge = '1' then
          r := fog_mix(r, i_fogcol(7 downto 0), f);
          g := fog_mix(g, i_fogcol(15 downto 8), f);
          b := fog_mix(b, i_fogcol(23 downto 16), f);
        end if;
        a    := unsigned(i_rgba(31 downto 24));
        aout := i_rgba(31 downto 24);
        if i_fba = '1' then
          aout(7) := '1';
        end if;
        -- alpha test
        case i_atst is
          when "000"  => pass := '0';
          when "001"  => pass := '1';
          when "010"  => if a < unsigned(i_aref)  then pass := '1'; else pass := '0'; end if;
          when "011"  => if a <= unsigned(i_aref) then pass := '1'; else pass := '0'; end if;
          when "100"  => if a = unsigned(i_aref)  then pass := '1'; else pass := '0'; end if;
          when "101"  => if a >= unsigned(i_aref) then pass := '1'; else pass := '0'; end if;
          when "110"  => if a > unsigned(i_aref)  then pass := '1'; else pass := '0'; end if;
          when others => if a /= unsigned(i_aref) then pass := '1'; else pass := '0'; end if;
        end case;
        fail := i_ate and (not pass);
        wfb  := '1';
        wz   := '1';
        noal := '0';
        if fail = '1' then
          case i_afail is
            when "00"   => wfb := '0'; wz := '0';
            when "01"   => wz := '0';
            when "10"   => wfb := '0';
            when others => wz := '0'; noal := '1';
          end case;
        end if;
        -- destination alpha test
        if i_fpsm = PSMCT24 then
          dbit := '1';
        elsif i_fpsm = PSMCT16 or i_fpsm = PSMCT16S then
          if i_addr1 = '1' then dbit := i_old(31); else dbit := i_old(15); end if;
        else
          dbit := i_old(31);
        end if;
        if i_date = '1' and dbit /= i_datm then
          dpass := '0';
        else
          dpass := '1';
        end if;
        s1_wfb   <= wfb and dpass;
        s1_wz    <= wz and dpass;
        s1_noal  <= noal;
        s1_color <= aout & b & g & r;
        s1_fpsm  <= i_fpsm;
        s1_addr1 <= i_addr1;
        s1_fbmsk <= i_fbmsk;
        if i_fpsm = PSMCT32 or i_fpsm = PSMCT24 or i_fpsm = PSMCT16 or i_fpsm = PSMCT16S then
          s1_unsup <= '0';
        else
          s1_unsup <= '1';
        end if;
      end if;
    end if;
  end process stage1;

  stage2 : process (clk)
    variable m32  : std_logic_vector(31 downto 0);
    variable m16  : std_logic_vector(15 downto 0);
    variable d16  : std_logic_vector(15 downto 0);
  begin
    if rising_edge(clk) then
      o_valid <= s1_valid;
      if s1_valid = '1' then
        o_color   <= s1_color;
        o_fb_we   <= s1_wfb;
        o_z_allow <= s1_wz;
        o_unsup   <= s1_unsup;
        m32 := s1_fbmsk;
        if s1_noal = '1' then
          m32(31 downto 24) := x"FF";
        end if;
        if s1_fpsm = PSMCT16 or s1_fpsm = PSMCT16S then
          m16 := m32(31) & m32(23 downto 19) & m32(15 downto 11) & m32(7 downto 3);
          d16 := s1_color(31) & s1_color(23 downto 19) & s1_color(15 downto 11) & s1_color(7 downto 3);
          o_data <= d16 & d16;
          if s1_addr1 = '1' then
            o_mask <= m16 & x"FFFF";
          else
            o_mask <= x"FFFF" & m16;
          end if;
        elsif s1_fpsm = PSMCT24 then
          o_data <= s1_color;
          o_mask <= x"FF" & m32(23 downto 0);
        else
          o_data <= s1_color;
          o_mask <= m32;
        end if;
      end if;
    end if;
  end process stage2;

end architecture rtl;
