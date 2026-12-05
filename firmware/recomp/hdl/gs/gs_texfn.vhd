-------------------------------------------------------------------------------
-- Title      : GS texel decode and texture function unit (PLAN M5)
-- File       : gs_texfn.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Turns the raw memory word of a texel into the textured colour RGBA. The unit sits
-- after the texel memory read and before gs_ptest. Nearest filter only. The rules are
-- the rules of the CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp: fetch,
-- expand16, shade, and runtime/src/gs/gs.cpp: read_pixel).
-- Inputs of one texel:
--   i_word      the 32-bit memory word at the word address of the texel.
--   i_addr_lo   bits 1..0 of the byte address from gs_addr (o_addr). They select the byte
--               of an 8-bit or 4-bit texel and the half of a 16-bit texel (bit 1).
--   i_nibble    o_nibble of gs_addr. '1' selects bits 7..4 of the byte (PSMT4 only).
--   i_psm       PSM of TEX0. The unit does not need o_size of gs_addr, as the PSM gives
--               the same information.
--   i_tcc, i_tfx, i_cpsm, i_csa   fields of TEX0 (TCC bit 34, TFX bits 36..35,
--               CPSM bits 54..51, CSA bits 60..56).
--   i_ta0, i_aem, i_ta1           fields of TEXA (TA0 bits 7..0, AEM bit 15, TA1 bits 39..32).
--   i_r, i_g, i_b, i_a            the vertex colour of RGBAQ. The value 128 (0x80) is 1.0.
--   i_lk_data   the CLUT entry. See the CLUT lookup below.
-- Rules:
--   1. Texel colour for each PSM (raw is the field that gs.cpp read_pixel gives):
--      PSMCT32 (00), PSMZ32 (30), and each unknown code: RGBA = the word. TEXA has no
--        effect and TCC decides only at the TFX step.
--      PSMCT24 (01), PSMZ24 (31): RGB = bits 23..0. Alpha = 0 if AEM = 1 and RGB = 0,
--        else TA0.
--      PSMCT16 (02), PSMCT16S (0A), PSMZ16 (32), PSMZ16S (3A): the half of the word that
--        i_addr_lo(1) selects, then expand16.
--      expand16 of a 16-bit value c: R = c(4..0) x 8, G = c(9..5) x 8, B = c(14..10) x 8.
--        Alpha = TA1 if c(15) = 1, else 0 if AEM = 1 and c(14..0) = 0, else TA0.
--      PSMT8 (13): index = the byte that i_addr_lo selects. PSMT8H (1B): index = bits 31..24.
--      PSMT4 (14): index = the nibble that i_nibble selects in the byte that i_addr_lo selects.
--      PSMT4HL (24): index = bits 27..24. PSMT4HH (2C): index = bits 31..28.
--   2. CLUT lookup (the formats of rule 1 with an index). The unit gives o_lk_four ('1' for
--      the 4-bit formats), o_lk_csa (CSA bits 3..0) and o_lk_idx. Connect them to the lookup
--      port of gs_clut (i_lk_four, i_lk_csa, i_lk_idx). Connect o_lk_data of gs_clut to
--      i_lk_data. The slot is the index for 8-bit formats and (CSA mod 16) x 16 + index
--      for 4-bit formats. The caller does not need extra delay: gs_clut has the latency 1
--      and the unit holds the other data of the texel for the same time.
--      The entry is a 32-bit colour if CPSM is 0 (PSMCT32) or 1 (PSMCT24): RGBA = the
--      entry, TEXA has no effect. For PSMCT24 the CPU GS gives the alpha of the entry,
--      not TA0. For all other CPSM values, expand16 of bits 15..0 of the entry.
--   3. TFX (TEX0), the texel is T and the vertex colour is V. All products use integers:
--      clamp(x) = 0 if x < 0, 255 if x > 255, else x. ">> 7" is a floor shift.
--      0 MODULATE   RGB = clamp((T x V) >> 7). A = clamp((Ta x Va) >> 7) if TCC = 1, else Va.
--      1 DECAL      RGB = T. A = Ta if TCC = 1, else Va.
--      2 HIGHLIGHT  RGB = clamp(((T x V) >> 7) + Va). A = clamp(Ta + Va) if TCC = 1, else Va.
--      3 HIGHLIGHT2 RGB = clamp(((T x V) >> 7) + Va). A = Ta if TCC = 1, else Va.
--      For TCC = 0 the alpha of the vertex goes through. The texel alpha has no effect.
-- Output: o_r, o_g, o_b, o_a go to gs_ptest (alpha test) and to the fog step.
-- Pipeline, no back pressure, no stall, one texel in each clock:
--   stage 1: decode of the texel, o_lk_* (registered).
--   stage 2: delay of the other data. gs_clut looks up the entry in this clock.
--   stage 3: texel colour (CLUT entry converted).
--   stage 4: TFX function, outputs.
-- Latency: 4 clocks. If clock edge n takes a texel, o_* is valid after clock edge n + 3.
-- o_lk_* is valid after clock edge n and i_lk_data must be valid at clock edge n + 2.
-- All inputs except i_lk_data are part of the texel and can change in each clock.
-- Limits:
--   - Nearest filter only. The bilinear filter of the CPU GS is not in this unit.
--   - The CPU GS has no check for a Z format or an unknown PSM as a texture. The unit
--     does the same as the CPU GS and does not copy the real GS.
--   - The fog step and the alpha test are outside of this unit.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texfn is
  generic (
    -- true: the unit has only the TFX stage (1 clock). i_word is the texel colour RGBA (no decode, no CLUT).
    -- If clock edge n takes a texel, o_* is valid after clock edge n. The CLUT ports are not used.
    FN_ONLY : boolean := false
  );
  port (
    clk        : in  std_logic;
    i_valid    : in  std_logic;
    i_word     : in  std_logic_vector(31 downto 0);   -- raw memory word of the texel
    i_addr_lo  : in  std_logic_vector(1 downto 0);    -- byte address bits 1..0 (gs_addr o_addr)
    i_nibble   : in  std_logic;                       -- gs_addr o_nibble
    i_psm      : in  std_logic_vector(5 downto 0);    -- TEX0 PSM
    i_tcc      : in  std_logic;                       -- TEX0 TCC
    i_tfx      : in  std_logic_vector(1 downto 0);    -- TEX0 TFX
    i_cpsm     : in  std_logic_vector(3 downto 0);    -- TEX0 CPSM
    i_csa      : in  std_logic_vector(4 downto 0);    -- TEX0 CSA
    i_ta0      : in  std_logic_vector(7 downto 0);    -- TEXA
    i_aem      : in  std_logic;
    i_ta1      : in  std_logic_vector(7 downto 0);
    i_r        : in  std_logic_vector(7 downto 0);    -- vertex colour, 0x80 is 1.0
    i_g        : in  std_logic_vector(7 downto 0);
    i_b        : in  std_logic_vector(7 downto 0);
    i_a        : in  std_logic_vector(7 downto 0);
    -- CLUT lookup (to gs_clut)
    o_lk_four  : out std_logic;
    o_lk_csa   : out std_logic_vector(3 downto 0);
    o_lk_idx   : out std_logic_vector(7 downto 0);
    i_lk_data  : in  std_logic_vector(31 downto 0);   -- gs_clut o_lk_data
    -- textured colour
    o_valid    : out std_logic;
    o_r        : out std_logic_vector(7 downto 0);
    o_g        : out std_logic_vector(7 downto 0);
    o_b        : out std_logic_vector(7 downto 0);
    o_a        : out std_logic_vector(7 downto 0);
    -- texel colour before the TFX step (stage 3): valid after clock edge n + 2. Not used with FN_ONLY.
    o_tex_valid : out std_logic;
    o_tex       : out std_logic_vector(31 downto 0)
  );
end entity gs_texfn;

architecture rtl of gs_texfn is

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

  -- Data of one texel that goes through the stages
  type ctx_t is record
    valid     : std_logic;
    use_clut  : std_logic;                       -- the colour comes from the CLUT entry
    cl32      : std_logic;                       -- the CLUT entry is a 32-bit colour (CPSM 0 or 1)
    col       : std_logic_vector(31 downto 0);   -- decoded colour (if use_clut = '0')
    ta0       : std_logic_vector(7 downto 0);
    aem       : std_logic;
    ta1       : std_logic_vector(7 downto 0);
    tcc       : std_logic;
    tfx       : std_logic_vector(1 downto 0);
    vr        : std_logic_vector(7 downto 0);
    vg        : std_logic_vector(7 downto 0);
    vb        : std_logic_vector(7 downto 0);
    va        : std_logic_vector(7 downto 0);
  end record;

  constant CTX_NONE : ctx_t := ('0', '0', '0', (others => '0'), (others => '0'), '0', (others => '0'),
                                '0', "00", (others => '0'), (others => '0'), (others => '0'), (others => '0'));

  -- expand16 of raster.cpp. The result is A(31..24) B(23..16) G(15..8) R(7..0).
  function expand16(c : std_logic_vector(15 downto 0); ta0 : std_logic_vector(7 downto 0);
                    aem : std_logic; ta1 : std_logic_vector(7 downto 0)) return std_logic_vector is
    variable a : std_logic_vector(7 downto 0);
  begin
    if c(15) = '1' then
      a := ta1;
    elsif aem = '1' and c(14 downto 0) = (14 downto 0 => '0') then
      a := (others => '0');
    else
      a := ta0;
    end if;
    return a & c(14 downto 10) & "000" & c(9 downto 5) & "000" & c(4 downto 0) & "000";
  end function;

  -- the limit of a sum to 0 .. 255
  function clamp255(v : unsigned(10 downto 0)) return unsigned is
  begin
    if v > 255 then
      return to_unsigned(255, 8);
    end if;
    return v(7 downto 0);
  end function;

  -- The product T x V uses 4 partial products. Each one is a digit of 2 bits of T times V.
  -- The multiple 3 x V comes from stage 3 (V is known before the texel), thus a digit
  -- selects one of 0, V, 2 x V and 3 x V.
  function mul4(t : unsigned(7 downto 0); v : unsigned(7 downto 0); v3 : unsigned(9 downto 0);
                add : unsigned(16 downto 0)) return unsigned is
    variable sum : unsigned(16 downto 0);
    variable pp  : unsigned(9 downto 0);
  begin
    sum := add;
    for i in 0 to 3 loop
      case t(2 * i + 1 downto 2 * i) is
        when "00"   => pp := (others => '0');
        when "01"   => pp := resize(v, 10);
        when "10"   => pp := resize(v & '0', 10);
        when others => pp := v3;
      end case;
      sum := sum + shift_left(resize(pp, 17), 2 * i);
    end loop;
    return sum;
  end function;

  signal s1, s2, s3 : ctx_t := CTX_NONE;
  signal s3_v3r, s3_v3g, s3_v3b, s3_v3a : unsigned(9 downto 0) := (others => '0');
  signal s3_tex     : std_logic_vector(31 downto 0) := (others => '0');
  signal s3_add     : unsigned(16 downto 0) := (others => '0');   -- Va << 7 for HIGHLIGHT and HIGHLIGHT2
  -- inputs of the TFX stage
  signal f_valid, f_tcc : std_logic;
  signal f_tex      : std_logic_vector(31 downto 0);
  signal f_tfx      : std_logic_vector(1 downto 0);
  signal f_vr, f_vg, f_vb, f_va : std_logic_vector(7 downto 0);
  signal f_v3r, f_v3g, f_v3b, f_v3a : unsigned(9 downto 0);
  signal f_add      : unsigned(16 downto 0);
  signal lk_four    : std_logic := '0';
  signal lk_csa     : std_logic_vector(3 downto 0) := (others => '0');
  signal lk_idx     : std_logic_vector(7 downto 0) := (others => '0');
  signal o_valid_r  : std_logic := '0';
  signal o_rgba     : std_logic_vector(31 downto 0) := (others => '0');

begin

  o_lk_four <= lk_four;
  o_lk_csa  <= lk_csa;
  o_lk_idx  <= lk_idx;
  o_valid   <= o_valid_r;
  o_r       <= o_rgba(7 downto 0);
  o_g       <= o_rgba(15 downto 8);
  o_b       <= o_rgba(23 downto 16);
  o_a       <= o_rgba(31 downto 24);

  -- stage 1: decode of the texel
  p_decode : process (clk)
    variable half  : std_logic_vector(15 downto 0);
    variable bt    : std_logic_vector(7 downto 0);
    variable nib   : std_logic_vector(3 downto 0);
    variable c     : ctx_t;
    variable idx   : std_logic_vector(7 downto 0);
    variable four  : std_logic;
    variable rgb   : std_logic_vector(23 downto 0);
  begin
    if rising_edge(clk) then
      if i_addr_lo(1) = '1' then
        half := i_word(31 downto 16);
      else
        half := i_word(15 downto 0);
      end if;
      case i_addr_lo is
        when "00"   => bt := i_word(7 downto 0);
        when "01"   => bt := i_word(15 downto 8);
        when "10"   => bt := i_word(23 downto 16);
        when others => bt := i_word(31 downto 24);
      end case;
      if i_nibble = '1' then
        nib := bt(7 downto 4);
      else
        nib := bt(3 downto 0);
      end if;

      c          := CTX_NONE;
      c.valid    := i_valid;
      c.col      := i_word;                       -- PSMCT32, PSMZ32 and unknown codes
      c.ta0      := i_ta0;
      c.aem      := i_aem;
      c.ta1      := i_ta1;
      c.tcc      := i_tcc;
      c.tfx      := i_tfx;
      c.vr       := i_r;
      c.vg       := i_g;
      c.vb       := i_b;
      c.va       := i_a;
      c.cl32     := '1' when i_cpsm = "0000" or i_cpsm = "0001" else '0';
      idx        := (others => '0');
      four       := '0';

      if i_psm = PSMCT24 or i_psm = PSMZ24 then
        rgb := i_word(23 downto 0);
        if i_aem = '1' and rgb = x"000000" then
          c.col := x"00" & rgb;
        else
          c.col := i_ta0 & rgb;
        end if;
      elsif i_psm = PSMCT16 or i_psm = PSMCT16S or i_psm = PSMZ16 or i_psm = PSMZ16S then
        c.col := expand16(half, i_ta0, i_aem, i_ta1);
      elsif i_psm = PSMT8 then
        c.use_clut := '1';
        idx        := bt;
      elsif i_psm = PSMT8H then
        c.use_clut := '1';
        idx        := i_word(31 downto 24);
      elsif i_psm = PSMT4 then
        c.use_clut := '1';
        four       := '1';
        idx        := "0000" & nib;
      elsif i_psm = PSMT4HL then
        c.use_clut := '1';
        four       := '1';
        idx        := "0000" & i_word(27 downto 24);
      elsif i_psm = PSMT4HH then
        c.use_clut := '1';
        four       := '1';
        idx        := "0000" & i_word(31 downto 28);
      end if;

      s1       <= c;
      lk_four  <= four;
      lk_csa   <= i_csa(3 downto 0);
      lk_idx   <= idx;
    end if;
  end process p_decode;

  -- stage 2 and stage 3: delay for gs_clut, then the texel colour
  p_texel : process (clk)
  begin
    if rising_edge(clk) then
      s2 <= s1;
      s3 <= s2;
      s3_v3r <= resize(unsigned(s2.vr), 10) + resize(unsigned(s2.vr & '0'), 10);
      s3_v3g <= resize(unsigned(s2.vg), 10) + resize(unsigned(s2.vg & '0'), 10);
      s3_v3b <= resize(unsigned(s2.vb), 10) + resize(unsigned(s2.vb & '0'), 10);
      s3_v3a <= resize(unsigned(s2.va), 10) + resize(unsigned(s2.va & '0'), 10);
      if s2.tfx(1) = '1' then
        s3_add <= resize(unsigned(s2.va) & "0000000", 17);
      else
        s3_add <= (others => '0');
      end if;
      if s2.use_clut = '1' then
        if s2.cl32 = '1' then
          s3_tex <= i_lk_data;
        else
          s3_tex <= expand16(i_lk_data(15 downto 0), s2.ta0, s2.aem, s2.ta1);
        end if;
      else
        s3_tex <= s2.col;
      end if;
    end if;
  end process p_texel;

  -- stage 4: TFX function
  -- The product and the vertex alpha add in one sum: (T x V + (Va << 7)) >> 7 is the same
  -- as ((T x V) >> 7) + Va, because Va << 7 has no low bits. The addend comes from stage 3.
  -- Inputs of the TFX stage: stage 3, or the inputs of the unit with FN_ONLY
  o_tex_valid <= s3.valid;
  o_tex       <= s3_tex;
  g_fn_full : if not FN_ONLY generate
    f_valid <= s3.valid; f_tex <= s3_tex; f_tfx <= s3.tfx; f_tcc <= s3.tcc;
    f_vr <= s3.vr; f_vg <= s3.vg; f_vb <= s3.vb; f_va <= s3.va;
    f_v3r <= s3_v3r; f_v3g <= s3_v3g; f_v3b <= s3_v3b; f_v3a <= s3_v3a; f_add <= s3_add;
  end generate g_fn_full;
  g_fn_only : if FN_ONLY generate
    f_valid <= i_valid; f_tex <= i_word; f_tfx <= i_tfx; f_tcc <= i_tcc;
    f_vr <= i_r; f_vg <= i_g; f_vb <= i_b; f_va <= i_a;
    f_v3r <= resize(unsigned(i_r), 10) + resize(unsigned(i_r & '0'), 10);
    f_v3g <= resize(unsigned(i_g), 10) + resize(unsigned(i_g & '0'), 10);
    f_v3b <= resize(unsigned(i_b), 10) + resize(unsigned(i_b & '0'), 10);
    f_v3a <= resize(unsigned(i_a), 10) + resize(unsigned(i_a & '0'), 10);
    f_add <= resize(unsigned(i_a) & "0000000", 17) when i_tfx(1) = '1' else (others => '0');
  end generate g_fn_only;

  p_tfx : process (clk)
    variable tr, tg, tb, ta : unsigned(7 downto 0);
    variable sr, sg, sb, sa : unsigned(16 downto 0);
    variable r, g, b, a     : unsigned(7 downto 0);
    variable va             : unsigned(7 downto 0);
    variable va11           : unsigned(10 downto 0);
  begin
    if rising_edge(clk) then
      tr := unsigned(f_tex(7 downto 0));
      tg := unsigned(f_tex(15 downto 8));
      tb := unsigned(f_tex(23 downto 16));
      ta := unsigned(f_tex(31 downto 24));
      va := unsigned(f_va);
      sr := mul4(tr, unsigned(f_vr), f_v3r, f_add);
      sg := mul4(tg, unsigned(f_vg), f_v3g, f_add);
      sb := mul4(tb, unsigned(f_vb), f_v3b, f_add);
      sa := mul4(ta, va, f_v3a, (others => '0'));
      va11 := resize(va, 11);

      r := tr; g := tg; b := tb; a := va;
      case f_tfx is
        when "00" | "10" | "11" =>                     -- MODULATE, HIGHLIGHT, HIGHLIGHT2
          -- the sum is 255 x 255 + 255 x 128 at most. A value of 32768 or more gives 255.
          if sr(16 downto 15) /= "00" then r := x"FF"; else r := sr(14 downto 7); end if;
          if sg(16 downto 15) /= "00" then g := x"FF"; else g := sg(14 downto 7); end if;
          if sb(16 downto 15) /= "00" then b := x"FF"; else b := sb(14 downto 7); end if;
        when others =>                                 -- DECAL: the texel goes through
          null;
      end case;
      case f_tfx is
        when "00" =>                                   -- MODULATE
          if f_tcc = '1' then
            a := clamp255(resize(sa(15 downto 7), 11));
          end if;
        when "01" =>                                   -- DECAL
          if f_tcc = '1' then
            a := ta;
          end if;
        when "10" =>                                   -- HIGHLIGHT
          if f_tcc = '1' then
            a := clamp255(resize(ta, 11) + va11);
          end if;
        when others =>                                 -- HIGHLIGHT2
          if f_tcc = '1' then
            a := ta;
          end if;
      end case;

      o_valid_r <= f_valid;
      o_rgba    <= std_logic_vector(a) & std_logic_vector(b) & std_logic_vector(g) & std_logic_vector(r);
    end if;
  end process p_tfx;

end architecture rtl;
