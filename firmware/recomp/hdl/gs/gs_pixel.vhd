-------------------------------------------------------------------------------
-- Title      : PS2 GS pixel pipeline: fog, alpha test, Z test, alpha blend (PLAN M5)
-- File       : gs_pixel.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Connects gs_ptest, gs_ztest and gs_blend. The unit takes one pixel in each clock.
-- The latency is 7 clocks. A pixel at the input in clock k gives its result after
-- the clock edge k + 6. The unit has no stall and no flow control.
--
-- Order of the stages (as in the shade function of the CPU GS):
--   gs_ptest: fog, alpha test (AFAIL), DATE. Latency 2.
--   gs_ztest: Z test and Z write. It takes o_z_allow of gs_ptest. Latency 2.
--   gs_blend: alpha blend, COLCLAMP, FBA, FBMSK, RGB_ONLY. Latency 5.
--
-- Decision for the overlap of gs_ptest and gs_blend (FBA, FBMSK, frame mask):
--   1. The frame word comes from gs_blend (o_data, o_be). gs_blend merges the new
--      colour with the old frame word. It applies FBA and FBMSK. The outputs
--      o_data and o_mask of gs_ptest are not used.
--   2. gs_blend gets the alpha of the source, not the alpha of o_color of gs_ptest.
--      PABE and the blend factor use the alpha without FBA. Fog does not change alpha.
--   3. gs_blend gets the colour (R, G, B) of o_color of gs_ptest. This is the fogged colour.
--   4. i_keep_alpha of gs_blend comes from the alpha bit of o_mask of gs_ptest.
--      The bit is '1' if FBMSK or AFAIL RGB_ONLY blocks the alpha. If only FBMSK
--      blocks it, the result is the same as without the signal. Because of this,
--      the alpha test is in one place only.
--   5. The frame write is enabled if gs_ptest o_fb_we and the Z test pass flag
--      (o_pass of gs_ztest) are '1' and gs_blend has a valid result.
--      In the CPU GS, a failed Z test blocks the frame write. A disabled Z test (ZTE = '0')
--      does not block it. gs_ztest gives o_pass = '1' for ZTE = '0'.
--   6. The Z write comes from gs_ztest (o_we, o_data, o_be). o_z_allow already holds
--      the alpha test, DATE and ZMSK. A delay register adds 3 clocks to align it
--      with the frame write.
--
-- Frame write: o_fb_data holds the merged word. o_fb_be selects the bytes.
--   CT32: 1111. CT24: 0111. CT16 and CT16S: 0011 or 1100 (bit 1 of the byte address).
--   The 16-bit data is in both halves of the word.
-- Z write: o_z_data and o_z_be as in gs_ztest (Z32 1111, Z24 0111, Z16 0011 or 1100).
-- Limits: the unit does not check the order of pixels with the same address (no hazard
--   check). The frame formats are CT32, CT24, CT16 and CT16S. The Z formats are Z32, Z24,
--   Z16 and Z16S. The texture stage is not part of this unit.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_pixel is
  generic (
    -- true: gs_blend with 3 clocks (generic SHORT of gs_blend). The latency of the unit is 5 clocks, not 7.
    SHORT : boolean := false
  );
  port (
    clk        : in  std_logic;
    i_valid    : in  std_logic;
    -- pixel
    i_rgba     : in  std_logic_vector(31 downto 0);  -- source colour: A 31..24, B, G, R 7..0
    i_f        : in  std_logic_vector(7 downto 0);   -- fog coefficient F
    i_z        : in  std_logic_vector(31 downto 0);  -- Z of the pixel
    i_old_fb   : in  std_logic_vector(31 downto 0);  -- old frame word
    i_old_z    : in  std_logic_vector(31 downto 0);  -- old Z word
    i_fb_addr1 : in  std_logic;                      -- bit 1 of the byte address in the frame buffer
    i_z_addr1  : in  std_logic;                      -- bit 1 of the byte address in the Z buffer
    -- registers of one context
    i_fpsm     : in  std_logic_vector(5 downto 0);   -- FRAME PSM
    i_fbmsk    : in  std_logic_vector(31 downto 0);  -- FRAME FBMSK
    i_zpsm     : in  std_logic_vector(3 downto 0);   -- ZBUF PSM (bits 27..24)
    i_zmsk     : in  std_logic;                      -- ZBUF ZMSK
    i_ate      : in  std_logic;                      -- TEST ATE
    i_atst     : in  std_logic_vector(2 downto 0);
    i_aref     : in  std_logic_vector(7 downto 0);
    i_afail    : in  std_logic_vector(1 downto 0);
    i_date     : in  std_logic;
    i_datm     : in  std_logic;
    i_zte      : in  std_logic;
    i_ztst     : in  std_logic_vector(1 downto 0);
    i_abe      : in  std_logic;                      -- PRIM ABE
    i_a_sel    : in  std_logic_vector(1 downto 0);   -- ALPHA A
    i_b_sel    : in  std_logic_vector(1 downto 0);   -- ALPHA B
    i_c_sel    : in  std_logic_vector(1 downto 0);   -- ALPHA C
    i_d_sel    : in  std_logic_vector(1 downto 0);   -- ALPHA D
    i_fix      : in  std_logic_vector(7 downto 0);   -- ALPHA FIX
    i_pabe     : in  std_logic;
    i_fba      : in  std_logic;
    i_colclamp : in  std_logic;
    i_fge      : in  std_logic;                      -- PRIM FGE
    i_fogcol   : in  std_logic_vector(23 downto 0);
    -- result, 7 clocks after the input
    o_valid    : out std_logic;
    o_fb_we    : out std_logic;
    o_fb_data  : out std_logic_vector(31 downto 0);
    o_fb_be    : out std_logic_vector(3 downto 0);
    o_z_we     : out std_logic;
    o_z_data   : out std_logic_vector(31 downto 0);
    o_z_be     : out std_logic_vector(3 downto 0)
  );
end entity gs_pixel;

architecture rtl of gs_pixel is

  -- fields that gs_ztest and gs_blend need 2 clocks after the input
  type ctl_t is record
    a      : std_logic_vector(7 downto 0);     -- source alpha
    fpsm   : std_logic_vector(5 downto 0);
    fbmsk  : std_logic_vector(31 downto 0);
    dst    : std_logic_vector(31 downto 0);    -- old frame colour for gs_blend
    fbhi   : std_logic;                        -- bit 1 of the frame address
    abe    : std_logic;
    pabe   : std_logic;
    fba    : std_logic;
    clamp  : std_logic;
    a_sel  : std_logic_vector(1 downto 0);
    b_sel  : std_logic_vector(1 downto 0);
    c_sel  : std_logic_vector(1 downto 0);
    d_sel  : std_logic_vector(1 downto 0);
    fix    : std_logic_vector(7 downto 0);
    zpsm   : std_logic_vector(5 downto 0);
    zte    : std_logic;
    ztst   : std_logic_vector(1 downto 0);
    zmsk   : std_logic;
    z      : std_logic_vector(31 downto 0);
    old_z  : std_logic_vector(31 downto 0);
    zhi    : std_logic;                        -- bit 1 of the Z address
  end record;

  constant CTL_INIT : ctl_t := (
    a => (others => '0'), fpsm => (others => '0'), fbmsk => (others => '0'),
    dst => (others => '0'), fbhi => '0', abe => '0', pabe => '0', fba => '0', clamp => '0',
    a_sel => "00", b_sel => "00", c_sel => "00", d_sel => "00", fix => (others => '0'),
    zpsm => (others => '0'), zte => '0', ztst => "00", zmsk => '0',
    z => (others => '0'), old_z => (others => '0'), zhi => '0');

  type ctl_arr_t is array (0 to 1) of ctl_t;
  signal d : ctl_arr_t := (others => CTL_INIT);

  -- outputs of gs_ptest
  signal pt_valid   : std_logic;
  signal pt_color   : std_logic_vector(31 downto 0);
  signal pt_fb_we   : std_logic;
  signal pt_z_allow : std_logic;
  signal pt_mask    : std_logic_vector(31 downto 0);
  signal pt_keep    : std_logic;

  -- outputs of gs_ztest
  signal zt_valid   : std_logic;
  signal zt_pass    : std_logic;
  signal zt_we      : std_logic;
  signal zt_be      : std_logic_vector(3 downto 0);
  signal zt_data    : std_logic_vector(31 downto 0);

  -- outputs of gs_blend
  signal bl_valid   : std_logic;
  signal bl_data    : std_logic_vector(31 downto 0);
  signal bl_be      : std_logic_vector(3 downto 0);

  -- delay registers: frame side BL clocks after gs_ptest (the latency of gs_blend), Z side ZL clocks after gs_ztest
  function bl_f return positive is
  begin
    if SHORT then return 3; else return 5; end if;
  end function;
  constant BL : positive := bl_f;
  constant ZL : positive := BL - 2;
  signal fbwe_p  : std_logic_vector(1 to BL) := (others => '0');
  signal is16_p  : std_logic_vector(1 to BL) := (others => '0');
  signal fbhi_p  : std_logic_vector(1 to BL) := (others => '0');
  signal pass_p  : std_logic_vector(1 to ZL) := (others => '0');
  signal zwe_p   : std_logic_vector(1 to ZL) := (others => '0');
  type data_arr_t is array (1 to ZL) of std_logic_vector(31 downto 0);
  type be_arr_t   is array (1 to ZL) of std_logic_vector(3 downto 0);
  signal zdata_p : data_arr_t := (others => (others => '0'));
  signal zbe_p   : be_arr_t   := (others => (others => '0'));

  function is_16bit(psm : std_logic_vector(5 downto 0)) return std_logic is
  begin
    if psm = "000010" or psm = "001010" then
      return '1';
    end if;
    return '0';
  end function is_16bit;

begin

  u_ptest : entity work.gs_ptest
    port map (
      clk       => clk,
      i_valid   => i_valid,
      i_fpsm    => i_fpsm,
      i_ate     => i_ate,
      i_atst    => i_atst,
      i_aref    => i_aref,
      i_afail   => i_afail,
      i_date    => i_date,
      i_datm    => i_datm,
      i_fba     => i_fba,
      i_fbmsk   => i_fbmsk,
      i_fge     => i_fge,
      i_fogcol  => i_fogcol,
      i_f       => i_f,
      i_rgba    => i_rgba,
      i_old     => i_old_fb,
      i_addr1   => i_fb_addr1,
      o_valid   => pt_valid,
      o_color   => pt_color,
      o_fb_we   => pt_fb_we,
      o_z_allow => pt_z_allow,
      o_data    => open,
      o_mask    => pt_mask,
      o_unsup   => open
    );

  -- The alpha bit of the mask of gs_ptest is the mask for the alpha of the format.
  -- CT32: byte 31..24. CT16 and CT16S: bit 31 or bit 15 of the halfword. CT24: not used.
  p_keep : process (all)
  begin
    if d(1).fpsm = "000001" then
      pt_keep <= '0';
    elsif is_16bit(d(1).fpsm) = '1' then
      if d(1).fbhi = '1' then
        pt_keep <= pt_mask(31);
      else
        pt_keep <= pt_mask(15);
      end if;
    else
      pt_keep <= pt_mask(31) and pt_mask(30) and pt_mask(29) and pt_mask(28)
                 and pt_mask(27) and pt_mask(26) and pt_mask(25) and pt_mask(24);
    end if;
  end process p_keep;

  u_ztest : entity work.gs_ztest
    port map (
      clk       => clk,
      i_valid   => pt_valid,
      i_zpsm    => d(1).zpsm,
      i_zte     => d(1).zte,
      i_ztst    => d(1).ztst,
      i_zmsk    => d(1).zmsk,
      i_z_allow => pt_z_allow,
      i_z       => d(1).z,
      i_old     => d(1).old_z,
      i_addr1   => d(1).zhi,
      o_valid   => zt_valid,
      o_pass    => zt_pass,
      o_we      => zt_we,
      o_be      => zt_be,
      o_data    => zt_data,
      o_unsup   => open
    );

  u_blend : entity work.gs_blend
    generic map (SHORT => SHORT)
    port map (
      clk          => clk,
      i_valid      => pt_valid,
      i_r          => pt_color(7 downto 0),
      i_g          => pt_color(15 downto 8),
      i_b          => pt_color(23 downto 16),
      i_a          => d(1).a,
      i_dst        => d(1).dst,
      i_psm        => d(1).fpsm,
      i_fbmsk      => d(1).fbmsk,
      i_abe        => d(1).abe,
      i_pabe       => d(1).pabe,
      i_fba        => d(1).fba,
      i_colclamp   => d(1).clamp,
      i_keep_alpha => pt_keep,
      i_a_sel      => d(1).a_sel,
      i_b_sel      => d(1).b_sel,
      i_c_sel      => d(1).c_sel,
      i_d_sel      => d(1).d_sel,
      i_fix        => d(1).fix,
      o_need_dst   => open,
      o_valid      => bl_valid,
      o_data       => bl_data,
      o_be         => bl_be
    );

  -- stage 0 and 1 of the context: align the fields with the output of gs_ptest
  p_ctl : process (clk)
    variable c : ctl_t;
  begin
    if rising_edge(clk) then
      c.a     := i_rgba(31 downto 24);
      c.fpsm  := i_fpsm;
      c.fbmsk := i_fbmsk;
      if is_16bit(i_fpsm) = '1' then
        if i_fb_addr1 = '1' then
          c.dst := x"0000" & i_old_fb(31 downto 16);
        else
          c.dst := x"0000" & i_old_fb(15 downto 0);
        end if;
      else
        c.dst := i_old_fb;
      end if;
      c.fbhi  := i_fb_addr1;
      c.abe   := i_abe;
      c.pabe  := i_pabe;
      c.fba   := i_fba;
      c.clamp := i_colclamp;
      c.a_sel := i_a_sel;
      c.b_sel := i_b_sel;
      c.c_sel := i_c_sel;
      c.d_sel := i_d_sel;
      c.fix   := i_fix;
      c.zpsm  := "11" & i_zpsm;
      c.zte   := i_zte;
      c.ztst  := i_ztst;
      c.zmsk  := i_zmsk;
      c.z     := i_z;
      c.old_z := i_old_z;
      c.zhi   := i_z_addr1;
      d(0) <= c;
      d(1) <= d(0);
    end if;
  end process p_ctl;

  -- delay registers: all result bits are valid at clock edge k + 6
  p_delay : process (clk)
  begin
    if rising_edge(clk) then
      -- frame side: gs_ptest result at k + 1, gs_blend result at k + 6
      fbwe_p(1) <= pt_valid and pt_fb_we;
      is16_p(1) <= is_16bit(d(1).fpsm);
      fbhi_p(1) <= d(1).fbhi;
      for i in 2 to BL loop
        fbwe_p(i) <= fbwe_p(i - 1);
        is16_p(i) <= is16_p(i - 1);
        fbhi_p(i) <= fbhi_p(i - 1);
      end loop;
      -- Z side: gs_ztest result at k + 3
      pass_p(1)  <= zt_pass;
      zwe_p(1)   <= zt_valid and zt_we;
      zdata_p(1) <= zt_data;
      zbe_p(1)   <= zt_be;
      for i in 2 to ZL loop
        pass_p(i)  <= pass_p(i - 1);
        zwe_p(i)   <= zwe_p(i - 1);
        zdata_p(i) <= zdata_p(i - 1);
        zbe_p(i)   <= zbe_p(i - 1);
      end loop;
    end if;
  end process p_delay;

  o_valid   <= bl_valid;
  o_fb_we   <= bl_valid and fbwe_p(BL) and pass_p(ZL);
  o_z_we    <= zwe_p(ZL);
  o_z_data  <= zdata_p(ZL);
  o_z_be    <= zbe_p(ZL);

  p_fb_out : process (all)
  begin
    if is16_p(BL) = '1' then
      o_fb_data <= bl_data(15 downto 0) & bl_data(15 downto 0);
      if fbhi_p(BL) = '1' then
        o_fb_be <= "1100";
      else
        o_fb_be <= "0011";
      end if;
    else
      o_fb_data <= bl_data;
      o_fb_be   <= bl_be;
    end if;
  end process p_fb_out;

end architecture rtl;
