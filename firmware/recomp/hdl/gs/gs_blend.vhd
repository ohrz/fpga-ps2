-------------------------------------------------------------------------------
-- Title      : Pixel back end of the GS: alpha blend, colour clamp, FBMSK, frame formats (PLAN M5)
-- File       : gs_blend.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Takes the colour and the alpha of one source pixel and the old value of the
-- destination pixel. Gives the new value of the destination pixel and the byte enables.
-- The rules come from the per-pixel path of the CPU GS of ps2-native-recomp
-- (runtime/src/gs/raster.cpp: shade, read_frame, write_frame).
--
-- Rules (stage 1 is the first register stage, stage 5 is the last):
--  1. Blend is active if ABE = 1 and (PABE = 0 or bit 7 of the source alpha = 1).
--     If blend is not active, the source colour does not change.
--  2. The destination colour Cd and the destination alpha Ad come from the old value
--     of the pixel (stage 1). The format decides how:
--       PSMCT32, PSMZ32 : R, G, B, A are the bytes 0 to 3.
--       PSMCT24         : R, G, B are the bytes 0 to 2. Ad is 0x80.
--       PSMZ24          : R, G, B are the bytes 0 to 2. Ad is 0.
--       PSMCT16, 16S    : each 5-bit colour moves up by 3 bits (the low 3 bits are 0).
--                         Ad is 0x80 if bit 15 is 1, else 0.
--       PSMZ16, Z16S    : R is bits 7..0, G is bits 15..8, B is 0, Ad is 0 (as the CPU GS).
--  3. For each colour channel (stages 1 to 4):
--       value = (((A - B) * C) >> 7) + D
--     Selections of ALPHA for A, B and D: 0 = Cs (source), 1 = Cd (destination), 2 and 3 = 0.
--     Selections for C: 0 = source alpha, 1 = Ad, 2 and 3 = FIX. The shift is arithmetic (it keeps the sign).
--     The value is in the range -508 to 762.
--  4. COLCLAMP = 1: the value becomes 0 when it is below 0 and 255 when it is above 255.
--     COLCLAMP = 0: the value wraps (the unit uses the 8 low bits). The register applies only
--     to the blend. A source colour has 8 bits, and thus it is always in the range.
--  5. The alpha for the pixel is the source alpha. The blend does not change it.
--     FBA = 1 sets its bit 7. The alpha of PSMCT16 and 16S is bit 7 of this alpha.
--  6. The unit packs the pixel in the frame format (stage 5): 5-5-5-1 for the 16-bit formats,
--     with the 5 high bits of each channel. There is no dither (DTHE and DIMX have no effect in
--     the CPU GS). AA1 has no effect. A real GS dithers 16-bit pixels if DTHE = 1. This unit
--     follows the CPU GS and does not dither.
--  7. FBMSK: a bit that is 1 keeps the old bit of the pixel. The formats use the 32-bit mask
--     as follows:
--       32 bits : 1 to 1.
--       24 bits : the mask bits 23..0. The byte 3 is always the old byte.
--       16 bits : the mask bits 7..3 (R), 15..11 (G), 23..19 (B) and 31 (A) mask the
--                 bits 4..0, 9..5, 14..10 and 15. The other mask bits have no effect.
--       Z16     : the mask bits 15..0 mask the bits 15..0.
--     KEEP_ALPHA = 1 sets the mask bits 31..24 (the RGB_ONLY case of the alpha test).
--
-- Interface to the memory stage:
--   i_dst    : the old pixel value as the memory has it. For 32-bit formats: the 32-bit word.
--              For 24-bit formats: the 32-bit word (byte 3 does not change). For 16-bit formats:
--              the halfword in the bits 15..0 (the bits 31..16 have no effect).
--   o_data   : the new value in the same layout. The bytes that o_be does not enable have
--              these values: 24-bit formats: byte 3 of i_dst. 16-bit formats: 0.
--   o_be     : byte enables: 1111 (32 bits), 0111 (24 bits), 0011 (16 bits).
--   o_need_dst: combinational (no clock). It is 0 if the bytes that o_be enables do not depend on
--              i_dst. Then the memory stage can omit the read of the destination. A 1 is
--              always safe. The value depends on i_abe, i_pabe, i_a, the A/B/C/D selections,
--              i_fbmsk, i_keep_alpha and i_psm of the same clock.
--   Formats: PSM 0x00, 0x01, 0x02, 0x0A, 0x30, 0x31, 0x32, 0x3A. The GS allows only these
--   formats in FRAME. Other values of PSM are not defined. The unit uses the PSMCT32 rule for them.
--
-- Fields of ALPHA (the register has A in bits 1..0, B in 3..2, C in 5..4, D in 7..6, FIX in 39..32).
-- Latency: 5 clocks from i_valid to o_valid (3 clocks with the generic SHORT). The unit takes one pixel in each clock. It has no
-- stall input. The unit ignores the data inputs when i_valid = 0. The registers have no reset.
-- The valid bits have the start value 0.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_blend is
  generic (
    -- true: latency 3 clocks. Stage 2 does (A - B) * C, the shift and the sum with D in one clock. Identical results.
    SHORT : boolean := false
  );
  port (
    clk          : in  std_logic;
    -- source pixel (after texture and fog)
    i_valid      : in  std_logic;
    i_r          : in  std_logic_vector(7 downto 0);
    i_g          : in  std_logic_vector(7 downto 0);
    i_b          : in  std_logic_vector(7 downto 0);
    i_a          : in  std_logic_vector(7 downto 0);
    -- old value of the destination pixel (see the description)
    i_dst        : in  std_logic_vector(31 downto 0);
    -- fields of the registers
    i_psm        : in  std_logic_vector(5 downto 0);   -- FRAME_x.PSM
    i_fbmsk      : in  std_logic_vector(31 downto 0);  -- FRAME_x.FBMSK
    i_abe        : in  std_logic;                      -- PRIM.ABE
    i_pabe       : in  std_logic;                      -- PABE.PABE
    i_fba        : in  std_logic;                      -- FBA_x.FBA
    i_colclamp   : in  std_logic;                      -- COLCLAMP.CLAMP
    i_keep_alpha : in  std_logic;                      -- '1': do not write the alpha (alpha test RGB_ONLY)
    i_a_sel      : in  std_logic_vector(1 downto 0);   -- ALPHA_x.A
    i_b_sel      : in  std_logic_vector(1 downto 0);   -- ALPHA_x.B
    i_c_sel      : in  std_logic_vector(1 downto 0);   -- ALPHA_x.C
    i_d_sel      : in  std_logic_vector(1 downto 0);   -- ALPHA_x.D
    i_fix        : in  std_logic_vector(7 downto 0);   -- ALPHA_x.FIX
    -- combinational: the destination is needed for this pixel
    o_need_dst   : out std_logic;
    -- new value of the destination pixel (latency 5 clocks)
    o_valid      : out std_logic := '0';
    o_data       : out std_logic_vector(31 downto 0);
    o_be         : out std_logic_vector(3 downto 0)
  );
end entity gs_blend;

architecture rtl of gs_blend is

  type fmt_t is (FMT_32, FMT_24, FMT_24Z, FMT_16, FMT_16Z);

  type chan_t is array (0 to 2) of unsigned(7 downto 0);    -- R, G, B
  type diff_t is array (0 to 2) of signed(9 downto 0);      -- A - B: -255 to 255
  type prod_t is array (0 to 2) of signed(18 downto 0);     -- (A - B) * C
  type sum_t  is array (0 to 2) of signed(11 downto 0);     -- ((A - B) * C >> 7) + D

  -- The data that go along with a pixel through the stages
  type ctl_t is record
    valid : std_logic;
    fmt   : fmt_t;
    clamp : std_logic;
    a_out : std_logic_vector(7 downto 0);    -- alpha that goes to the pixel (FBA applied)
    dst   : std_logic_vector(31 downto 0);
    mask  : std_logic_vector(31 downto 0);   -- FBMSK (KEEP_ALPHA applied)
  end record;

  constant CTL_INIT : ctl_t := ('0', FMT_32, '0', (others => '0'), (others => '0'), (others => '0'));

  function decode_fmt(psm : std_logic_vector(5 downto 0)) return fmt_t is
  begin
    case psm is
      when "000001"            => return FMT_24;    -- PSMCT24
      when "110001"            => return FMT_24Z;   -- PSMZ24
      when "000010" | "001010" => return FMT_16;    -- PSMCT16, PSMCT16S
      when "110010" | "111010" => return FMT_16Z;   -- PSMZ16, PSMZ16S
      when others              => return FMT_32;    -- PSMCT32, PSMZ32 (and the undefined values)
    end case;
  end function;

  -- Destination colour from the old pixel value
  function dst_colour(f : fmt_t; d : std_logic_vector(31 downto 0)) return chan_t is
    variable c : chan_t;
  begin
    case f is
      when FMT_16 =>
        c(0) := unsigned(d(4 downto 0) & "000");
        c(1) := unsigned(d(9 downto 5) & "000");
        c(2) := unsigned(d(14 downto 10) & "000");
      when FMT_16Z =>
        c(0) := unsigned(d(7 downto 0));
        c(1) := unsigned(d(15 downto 8));
        c(2) := (others => '0');
      when others =>
        c(0) := unsigned(d(7 downto 0));
        c(1) := unsigned(d(15 downto 8));
        c(2) := unsigned(d(23 downto 16));
    end case;
    return c;
  end function;

  -- Destination alpha from the old pixel value
  function dst_alpha(f : fmt_t; d : std_logic_vector(31 downto 0)) return unsigned is
  begin
    case f is
      when FMT_32  => return unsigned(d(31 downto 24));
      when FMT_24  => return to_unsigned(16#80#, 8);
      when FMT_16  =>
        if d(15) = '1' then
          return to_unsigned(16#80#, 8);
        end if;
        return to_unsigned(0, 8);
      when others  => return to_unsigned(0, 8);   -- FMT_24Z, FMT_16Z
    end case;
  end function;

  -- Selection of A, B and D: 0 = source, 1 = destination, 2 and 3 = zero
  function pick(s : std_logic_vector(1 downto 0); cs : unsigned(7 downto 0); cd : unsigned(7 downto 0)) return unsigned is
  begin
    case s is
      when "00"   => return cs;
      when "01"   => return cd;
      when others => return to_unsigned(0, 8);
    end case;
  end function;

  -- Mask bits that the format uses (bits that o_be enables), as a 32-bit vector
  function mask_used(f : fmt_t; m : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable r : std_logic_vector(31 downto 0) := (others => '0');
  begin
    case f is
      when FMT_32            => r := m;
      when FMT_24 | FMT_24Z  => r(23 downto 0) := m(23 downto 0);
      when FMT_16            => r(15 downto 0) := m(31) & m(23 downto 19) & m(15 downto 11) & m(7 downto 3);
      when FMT_16Z           => r(15 downto 0) := m(15 downto 0);
    end case;
    return r;
  end function;

  signal s1 : ctl_t := CTL_INIT;
  signal s2 : ctl_t := CTL_INIT;
  signal s3 : ctl_t := CTL_INIT;
  signal s4 : ctl_t := CTL_INIT;

  signal s1_av, s1_bv, s1_dv : chan_t;
  signal s1_cc               : unsigned(7 downto 0);
  signal s2_d                : diff_t;
  signal s2_cc               : unsigned(7 downto 0);
  signal s2_dv               : chan_t;
  signal s3_p                : prod_t;
  signal s3_dv               : chan_t;
  signal s4_sum              : sum_t;

begin

  -- The memory stage can ask in the same clock if it must read the destination
  p_need : process (all)
    variable fmt     : fmt_t;
    variable blend   : boolean;
    variable refs    : boolean;
    variable m       : std_logic_vector(31 downto 0);
    variable used    : std_logic_vector(31 downto 0);
  begin
    fmt   := decode_fmt(i_psm);
    blend := i_abe = '1' and (i_pabe = '0' or i_a(7) = '1');
    refs  := i_a_sel = "01" or i_b_sel = "01" or i_c_sel = "01" or i_d_sel = "01";
    m     := i_fbmsk;
    if i_keep_alpha = '1' then
      m(31 downto 24) := (others => '1');
    end if;
    used := mask_used(fmt, m);
    if (blend and refs) or unsigned(used) /= 0 then
      o_need_dst <= '1';
    else
      o_need_dst <= '0';
    end if;
  end process p_need;

  -- Stage 1: destination colour, selection of the operands
  p_s1 : process (clk)
    variable fmt   : fmt_t;
    variable cs    : chan_t;
    variable cd    : chan_t;
    variable ad    : unsigned(7 downto 0);
    variable cc    : unsigned(7 downto 0);
    variable blend : boolean;
    variable m     : std_logic_vector(31 downto 0);
    variable a_out : std_logic_vector(7 downto 0);
  begin
    if rising_edge(clk) then
      fmt   := decode_fmt(i_psm);
      cs    := (unsigned(i_r), unsigned(i_g), unsigned(i_b));
      cd    := dst_colour(fmt, i_dst);
      ad    := dst_alpha(fmt, i_dst);
      blend := i_abe = '1' and (i_pabe = '0' or i_a(7) = '1');
      case i_c_sel is
        when "00"   => cc := unsigned(i_a);
        when "01"   => cc := ad;
        when others => cc := unsigned(i_fix);
      end case;
      for k in 0 to 2 loop
        if blend then
          s1_av(k) <= pick(i_a_sel, cs(k), cd(k));
          s1_bv(k) <= pick(i_b_sel, cs(k), cd(k));
          s1_dv(k) <= pick(i_d_sel, cs(k), cd(k));
        else
          -- (Cs - 0) * 128 >> 7 + 0 = Cs: the source colour goes through
          s1_av(k) <= cs(k);
          s1_bv(k) <= (others => '0');
          s1_dv(k) <= (others => '0');
        end if;
      end loop;
      if blend then
        s1_cc <= cc;
      else
        s1_cc <= to_unsigned(128, 8);
      end if;
      m     := i_fbmsk;
      a_out := i_a;
      if i_keep_alpha = '1' then
        m(31 downto 24) := (others => '1');
      end if;
      if i_fba = '1' then
        a_out(7) := '1';
      end if;
      s1.valid <= i_valid;
      s1.fmt   <= fmt;
      s1.clamp <= i_colclamp;
      s1.a_out <= a_out;
      s1.dst   <= i_dst;
      s1.mask  <= m;
    end if;
  end process p_s1;

  g_long : if not SHORT generate
  -- Stage 2: A - B
  p_s2 : process (clk)
  begin
    if rising_edge(clk) then
      for k in 0 to 2 loop
        s2_d(k) <= signed(resize(s1_av(k), 10)) - signed(resize(s1_bv(k), 10));
      end loop;
      s2_cc <= s1_cc;
      s2_dv <= s1_dv;
      s2    <= s1;
    end if;
  end process p_s2;

  -- Stage 3: (A - B) * C
  p_s3 : process (clk)
  begin
    if rising_edge(clk) then
      for k in 0 to 2 loop
        s3_p(k) <= s2_d(k) * signed(resize(s2_cc, 9));
      end loop;
      s3_dv <= s2_dv;
      s3    <= s2;
    end if;
  end process p_s3;

  -- Stage 4: shift by 7 (arithmetic) and add D
  p_s4 : process (clk)
  begin
    if rising_edge(clk) then
      for k in 0 to 2 loop
        s4_sum(k) <= resize(shift_right(s3_p(k), 7), 12) + signed(resize(s3_dv(k), 12));
      end loop;
      s4 <= s3;
    end if;
  end process p_s4;

  end generate g_long;

  -- SHORT: stages 2 to 4 in one clock. floor(((A - B) * C + D * 128) / 128) = floor(((A - B) * C) / 128) + D.
  g_short : if SHORT generate
    p_s24 : process (clk)
      variable df : signed(9 downto 0);
      variable pr : signed(19 downto 0);
    begin
      if rising_edge(clk) then
        for k in 0 to 2 loop
          df := signed(resize(s1_av(k), 10)) - signed(resize(s1_bv(k), 10));
          pr := resize(df * signed(resize(s1_cc, 9)), 20) + signed(resize(s1_dv(k) & "0000000", 20));
          s4_sum(k) <= resize(shift_right(pr, 7), 12);
        end loop;
        s4 <= s1;
      end if;
    end process p_s24;
  end generate g_short;

  -- Stage 5: clamp or wrap, pack, merge with the old pixel by FBMSK
  p_s5 : process (clk)
    variable col  : chan_t;
    variable c32  : std_logic_vector(31 downto 0);
    variable m    : std_logic_vector(31 downto 0);
    variable p16  : std_logic_vector(15 downto 0);
    variable k16  : std_logic_vector(15 downto 0);
    variable data : std_logic_vector(31 downto 0);
    variable be   : std_logic_vector(3 downto 0);
  begin
    if rising_edge(clk) then
      for k in 0 to 2 loop
        if s4.clamp = '1' and s4_sum(k) < 0 then
          col(k) := (others => '0');
        elsif s4.clamp = '1' and s4_sum(k) > 255 then
          col(k) := (others => '1');
        else
          col(k) := unsigned(s4_sum(k)(7 downto 0));
        end if;
      end loop;
      c32 := s4.a_out & std_logic_vector(col(2)) & std_logic_vector(col(1)) & std_logic_vector(col(0));
      case s4.fmt is
        when FMT_32 =>
          data := (c32 and not s4.mask) or (s4.dst and s4.mask);
          be   := "1111";
        when FMT_24 | FMT_24Z =>
          m    := s4.mask or x"FF000000";
          data := (c32 and not m) or (s4.dst and m);
          be   := "0111";
        when FMT_16 =>
          p16  := c32(31) & c32(23 downto 19) & c32(15 downto 11) & c32(7 downto 3);
          k16  := s4.mask(31) & s4.mask(23 downto 19) & s4.mask(15 downto 11) & s4.mask(7 downto 3);
          data := x"0000" & ((p16 and not k16) or (s4.dst(15 downto 0) and k16));
          be   := "0011";
        when FMT_16Z =>
          data := x"0000" & ((c32(15 downto 0) and not s4.mask(15 downto 0)) or (s4.dst(15 downto 0) and s4.mask(15 downto 0)));
          be   := "0011";
      end case;
      o_valid <= s4.valid;
      o_data  <= data;
      o_be    <= be;
    end if;
  end process p_s5;

end architecture rtl;
