-------------------------------------------------------------------------------
-- Title      : GS depth unit: Z test and Z write (PLAN M5)
-- File       : gs_ztest.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Z test and Z write of one pixel. The rules come from the CPU GS of
-- ps2-native-recomp (runtime/src/gs/raster.cpp, function shade, and z_max).
-- 1. The Z format is the field PSM of ZBUF_1/2 (bits 27..24) with the prefix "11".
--    Supported: PSMZ32 (30), PSMZ24 (31), PSMZ16 (32), PSMZ16S (3A). For other
--    values o_unsup is '1' and the unit works as PSMZ32, as the CPU GS does.
-- 2. The vertex Z (32 bits, unsigned) is clamped to the largest value of the
--    format: FFFFFFFF, 00FFFFFF, 0000FFFF. A larger Z gives the largest value.
--    There is no truncation of bits.
-- 3. The old Z is the value in memory, cut to the width of the format. For PSMZ24
--    the byte 3 of the word is not used. For the Z formats of 16 bits, i_addr1
--    (bit 1 of the byte address from gs_addr) selects the half word of i_old.
-- 4. If TEST ZTE = '1', the test uses ZTST: 0 never, 1 always, 2 greater or equal
--    (new >= old), 3 greater (new > old). The comparison is unsigned.
-- 5. If TEST ZTE = '0', the test is off: o_pass is '1' and there is NO Z write
--    (the CPU GS does not write Z in this case).
-- 6. o_pass is '0' when the test fails. Then the colour write of the pixel is
--    not done and there is no Z write. The registers FBMSK and ZMSK are not used here.
-- 7. Z write (o_we = '1'): ZTE = '1', test passed, ZMSK = '0' and i_z_allow = '1'.
--    i_z_allow comes from the alpha test (AFAIL FB_ONLY and RGB_ONLY give '0'
--    when the alpha test fails). Tie it to '1' if there is no alpha test.
-- 8. Data and byte enables of the write (word of 32 bits):
--    PSMZ32: o_data = Z, o_be = 1111.
--    PSMZ24: o_data = 00 & Z(23..0), o_be = 0111. Byte 3 of the word stays.
--    PSMZ16 and PSMZ16S: the Z (16 bits) is in both halves of o_data.
--    o_be = 0011 if i_addr1 = '0', and 1100 if i_addr1 = '1'.
-- Latency: 2 clocks from i_valid to o_valid. The unit accepts one pixel in each
-- clock. There is no back pressure. o_pass, o_we, o_be and o_data are only valid
-- with o_valid.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_ztest is
  port (
    clk       : in  std_logic;
    i_valid   : in  std_logic;
    i_zpsm    : in  std_logic_vector(5 downto 0);   -- "11" & ZBUF PSM (bits 27..24)
    i_zte     : in  std_logic;                      -- TEST ZTE
    i_ztst    : in  std_logic_vector(1 downto 0);   -- TEST ZTST
    i_zmsk    : in  std_logic;                      -- ZBUF ZMSK
    i_z_allow : in  std_logic;                      -- '1': the alpha test allows the Z write
    i_z       : in  std_logic_vector(31 downto 0);  -- Z of the pixel (vertex Z, unsigned)
    i_old     : in  std_logic_vector(31 downto 0);  -- word of the Z buffer in memory
    i_addr1   : in  std_logic;                      -- bit 1 of the byte address of the pixel
    o_valid   : out std_logic;
    o_pass    : out std_logic;                      -- '1': do the colour write
    o_we      : out std_logic;                      -- '1': write Z
    o_be      : out std_logic_vector(3 downto 0);
    o_data    : out std_logic_vector(31 downto 0);
    o_unsup   : out std_logic                       -- '1': the format is not a Z format
  );
end entity gs_ztest;

architecture rtl of gs_ztest is

  constant PSMZ32  : std_logic_vector(5 downto 0) := "110000";
  constant PSMZ24  : std_logic_vector(5 downto 0) := "110001";
  constant PSMZ16  : std_logic_vector(5 downto 0) := "110010";
  constant PSMZ16S : std_logic_vector(5 downto 0) := "111010";

  -- stage 1
  signal s1_valid : std_logic := '0';
  signal s1_z     : unsigned(31 downto 0) := (others => '0');
  signal s1_old   : unsigned(31 downto 0) := (others => '0');
  signal s1_psm   : std_logic_vector(5 downto 0) := (others => '0');
  signal s1_addr1 : std_logic := '0';
  signal s1_zte   : std_logic := '0';
  signal s1_ztst  : std_logic_vector(1 downto 0) := (others => '0');
  signal s1_wen   : std_logic := '0';               -- ZMSK = '0' and i_z_allow = '1'
  signal s1_unsup : std_logic := '0';

begin

  stage1 : process (clk)
    variable zmax : unsigned(31 downto 0);
    variable half : unsigned(15 downto 0);
  begin
    if rising_edge(clk) then
      s1_valid <= i_valid;
      if i_valid = '1' then
        -- largest Z of the format, clamp of the vertex Z
        if i_zpsm = PSMZ24 then
          zmax := x"00FFFFFF";
        elsif i_zpsm = PSMZ16 or i_zpsm = PSMZ16S then
          zmax := x"0000FFFF";
        else
          zmax := x"FFFFFFFF";
        end if;
        if unsigned(i_z) > zmax then
          s1_z <= zmax;
        else
          s1_z <= unsigned(i_z);
        end if;
        -- old Z: cut to the width of the format
        if i_zpsm = PSMZ24 then
          s1_old <= x"00" & unsigned(i_old(23 downto 0));
        elsif i_zpsm = PSMZ16 or i_zpsm = PSMZ16S then
          if i_addr1 = '1' then
            half := unsigned(i_old(31 downto 16));
          else
            half := unsigned(i_old(15 downto 0));
          end if;
          s1_old <= x"0000" & half;
        else
          s1_old <= unsigned(i_old);
        end if;
        s1_psm   <= i_zpsm;
        s1_addr1 <= i_addr1;
        s1_zte   <= i_zte;
        s1_ztst  <= i_ztst;
        s1_wen   <= (not i_zmsk) and i_z_allow;
        if i_zpsm = PSMZ32 or i_zpsm = PSMZ24 or i_zpsm = PSMZ16 or i_zpsm = PSMZ16S then
          s1_unsup <= '0';
        else
          s1_unsup <= '1';
        end if;
      end if;
    end if;
  end process stage1;

  stage2 : process (clk)
    variable pass : std_logic;
  begin
    if rising_edge(clk) then
      o_valid <= s1_valid;
      if s1_valid = '1' then
        case s1_ztst is
          when "00"   => pass := '0';
          when "01"   => pass := '1';
          when "10"   => if s1_z >= s1_old then pass := '1'; else pass := '0'; end if;
          when others => if s1_z > s1_old then pass := '1'; else pass := '0'; end if;
        end case;
        if s1_zte = '0' then
          pass := '1';
        end if;
        o_pass  <= pass;
        o_we    <= s1_zte and pass and s1_wen;
        o_unsup <= s1_unsup;
        if s1_psm = PSMZ24 then
          o_be   <= "0111";
          o_data <= x"00" & std_logic_vector(s1_z(23 downto 0));
        elsif s1_psm = PSMZ16 or s1_psm = PSMZ16S then
          if s1_addr1 = '1' then
            o_be <= "1100";
          else
            o_be <= "0011";
          end if;
          o_data <= std_logic_vector(s1_z(15 downto 0)) & std_logic_vector(s1_z(15 downto 0));
        else
          o_be   <= "1111";
          o_data <= std_logic_vector(s1_z);
        end if;
      end if;
    end if;
  end process stage2;

end architecture rtl;
