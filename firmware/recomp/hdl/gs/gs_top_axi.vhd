-------------------------------------------------------------------------------
-- Title      : Block design wrapper of the FPGA GS (PLAN M5)
-- File       : gs_top_axi.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This unit is the module reference of the FPGA GS in a Vivado block design
-- (firmware/targets/zcu106/scripts/2025.2/zcu106_hdmi_gs.tcl). It contains
-- gs_top with the drawing core (CORE_EN) and the video timer (VT_ENABLE).
--
-- The file uses only VHDL-93, because Vivado does not accept a VHDL-2008
-- file as the top of a module reference. The units below it are VHDL-2008.
--
-- Interfaces (Vivado finds them from the names and the attributes):
--   aclk, aresetn  one clock for all interfaces. aresetn is active low and
--                  synchronous to aclk (proc_sys_reset). The unit makes the
--                  active high reset of gs_top with one register.
--   s_axi          AXI4-Lite slave, 4 KB of registers (gs_regs.h)
--   m_gif_axi      AXI4 master, read only: the GIF ring (gs_gifdma)
--   m_mem_axi      AXI4 master, read and write: the GS memory (gs_mem, or
--                  gs_pcache with MEM_ONCHIP = true)
--   m_fb_axi       AXI4 master, write only: the frame buffers (gs_fbout)
--   irq            level interrupt of gs_regs (CSR and IMR)
--
-- The masters have no ID signals. All addresses are 32 bits. MEM_BASE_MB
-- gives the AXI address of the GS memory in MiB. The status outputs of
-- gs_top have no port here. The software reads them through the registers.
--
-- MEM_ONCHIP = true puts the GS memory on chip (gs_pcache: PC_NU frames of
-- 8 KiB in URAM, PC_NBR frames in BRAM, PC_NB banks, PC_RD_PIPE extra read
-- registers). The DDR region at MEM_BASE_MB stays the backing store, and the
-- flush of MEM_CTRL writes the dirty pages to it (same host read path).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_top_axi is
  generic (
    CORE_EN      : boolean := true;                      -- true: gs_core is inside gs_top
    VT_ENABLE    : boolean := true;                      -- true: gs_vtimer makes vsync, hsint and field
    VT_CLK_HZ    : integer := 200000000;                 -- frequency of aclk
    MEM_BASE_MB  : integer := 1792;                      -- AXI address of the GS memory in MiB (1792 = 0x70000000)
    MEM_ONCHIP   : boolean := false;                     -- true: GS memory on chip (gs_pcache), DDR is the backing store
    PC_NU        : integer := 384;                       -- gs_pcache: frames in URAM (8 KiB each)
    PC_NBR       : integer := 64;                        -- gs_pcache: frames in BRAM
    PC_NB        : integer := 4;                         -- gs_pcache: banks (2, 4, 8 or 16)
    PC_RD_PIPE   : integer := 1;                         -- gs_pcache: extra read registers (0 to 4)
    PC_UCAS      : integer := 0;                         -- gs_pcache: URAM blocks in one cascade chain, 0: all
    FB_W         : integer := 1280;                      -- pixels in a row of the frame buffer
    FB_H         : integer := 720;                       -- rows of the frame buffer
    STRIDE_BYTES : integer := 5120;                      -- bytes from row to row
    MAX_W        : integer := 640;                       -- largest picture width
    TEX_COMPACT  : boolean := false;                     -- true: compact bilinear filter in gs_core (20 clocks, PLAN_PERFORMANCE)
    LIN_FIXED    : boolean := false;                     -- true: fixed point bilinear filter in gs_core (4 clocks, PLAN D17)
    LIN_DIRECT   : boolean := false;                     -- true: bilinear items of gs_core go to the texture unit with their words
    LIN_FASTSUB  : boolean := false;                     -- true: integer path for u - 0.5 in the bilinear address unit (needs LIN_DIRECT)
    LIN_SHORT    : boolean := false;                     -- true: short decode and TFX stages of the bilinear path
    PIX_SHORT    : boolean := false;                     -- true: gs_pixel of gs_core with 5 clocks
    SB_FAST      : boolean := false;                     -- true: short release of the word scoreboard of gs_core
    FAST_FP      : boolean := false;                     -- true: FAST fp32 units in gs_tri_stq and gs_sprite_uv
    TEX_HUM      : boolean := false;                     -- true: texture cache with hit under miss in gs_core
    MEM_QUAD     : boolean := false;                     -- true: gs_quad_path (4 pixel lanes) as the GS memory (PC_NB 4 or 8)
    QTEX         : boolean := true;                      -- with MEM_QUAD: textured triangles as quads (gs_tri_qtex)
    TRI_COV      : boolean := false;                     -- true: gs_tri_cov gives the triangle positions (8 in each clock)
    TEX_LINE     : boolean := false;                     -- true: the texture cache fills a line with one read of 16 words (gs_pcache line lane)
    PERF_CLASS   : boolean := false;                     -- true: class counters of gs_core (a measurement build)
    DUAL_WR      : boolean := false;                     -- true: frame word and Z word of a pixel in one clock (second write lane of gs_pcache)
    TILE         : boolean := false;                     -- true: SPRITE without texture in tiles of 8 pixels (gs_tile, tile lane of gs_pcache)
    TRI_FIXED    : boolean := false;                     -- true: gs_tri_dda gives the attributes of a triangle (integer planes)
    TTILE        : boolean := false;                     -- true: TRIANGLE with the bilinear filter in tiles (gs_ttile, 2 texture lanes)
    SPR_FIXED    : boolean := false;                     -- true: SPRITE with texture through gs_tri_dda (integer planes)
    TT_NOTEX     : boolean := false;                     -- true: TRIANGLE without texture in tiles (gs_ttile)
    TT_NEAR      : boolean := false;                     -- true: texture with the nearest filter in tiles (gs_ttile)
    TT_LANES     : positive := 2;                        -- number of texture lanes of gs_ttile: 2 or 4
    TT_CHAIN     : boolean := false;                     -- true: tile chain of gs_core (PLAN_PERFORMANCE S9a)
    TT_PIPE      : boolean := false;                     -- true: setup pipe of the tile chain (PLAN_PERFORMANCE S9b)
    OVL_RECT     : boolean := false;                     -- true: overlap rule of a SPRITE with its rectangle (K161)
    TEX_PREF     : boolean := false;                     -- true: prefetch of the texture cache (K172)
    TEX_LOOK     : natural := 0;                         -- look ahead of the texture cache of the pixel path (G8)
    TT_SET_BITS  : natural range 2 to 7 := 5;            -- 2 ** TT_SET_BITS sets in the cache of each texture lane (K175)
    TT_CT16      : boolean := false;                     -- true: tile path for a PSMCT16 frame (K182)
    TT_PREF      : boolean := false;                     -- true: prefetch in the cache of each texture lane (K182)
    TT_LOOK      : natural := 0;                         -- look ahead quads of each texture lane, 0 is off (K183)
    TT_SBUF      : boolean := false;                     -- true: line buffer of each texture lane (K184, needs TT_LOOK)
    XF_GROUP     : boolean := false;                     -- true: 4 pixels in each clock for aligned PSMT4 IMAGE (K188)
    TT_SBOX      : boolean := false;                     -- true: gs_tile checks a textured SPRITE with its rectangle (K196)
    TT_SUFAST    : boolean := false;                     -- true: faster setup of gs_tri_dda (K200)
    TT_COV2      : boolean := false;                     -- true: second gs_tri_cov for the queued triangle (K200)
    CH_PRIM      : boolean := false;                     -- true: a PRIM write with the same value keeps the tile chain (K232)
    TCOPY        : boolean := false;                     -- true: gs_tile copies the texels of a SPRITE with a scale of 1 (K256)
    TT_ZPRE      : boolean := false;                     -- true: early Z test of each tile record in gs_ttile (K263)
    TT_ZPART     : boolean := false;
    -- structure of the read request of gs_tile, the same decisions for 0 to 2 (M14-T1)
    TILE_RQ      : natural range 0 to 2 := 0;
    TT_SPAN      : boolean := false;                     -- true: span scan of gs_tri_cov in the tile mode (K266)
    XF_TILE      : boolean := false;                     -- true: aligned PSMCT32 IMAGE transfers through the tile lane (K233)
    CH_FAST      : natural range 0 to 7 := 0;            -- faster tile chain (K239): 1 early plane copy, 2 short decision, 4 pops
    VU1_EN       : boolean := false;                     -- true: VU1 in the GIF stream (vu1_port), needs vclk
    VU_PF_REG    : boolean := false;                     -- output register of the PATH1 FIFO of vu1_port (M14-T1d)
    VU_PF_LOG2   : positive := 11;                       -- depth of the PATH1 FIFO of vu1_port: 2 ** VU_PF_LOG2
    VU_P1_DDR    : boolean := false;                     -- true: overflow ring of the PATH1 FIFO in DDR (m_p1_axi, K171)
    VU_P1_LOG2_BLK : positive := 16;                     -- ring of 2 ** VU_P1_LOG2_BLK blocks of 256 bytes at 0x71000000
    VU_DOVL      : boolean := false;                     -- true: DATA commands write while a VU1 program runs (K194)
    VU_DUAL      : boolean := false;                     -- true: two VU1 cores with speculation (K202, needs VU_DOVL)
    VU_FAST      : natural range 0 to 255 := 0;          -- faster VU1 core (K243, K244, K249, K251 to K253, K281): the sum of the VFAST values of vu1_port
    VU_PB_LOG2   : natural range 0 to 13 := 0;           -- pass buffer of vu1_port (K292, needs VU_DOVL): 0 off, else 2 ** VU_PB_LOG2 - 1 quadwords
    GIF_FIFO     : natural range 32 to 1024 := 32         -- quadwords in the FIFO of gs_gifdma: GIF_FIFO / 16 open bursts of the ring reader (K278)
  );
  port (
    aclk              : in  std_logic;
    vclk              : in  std_logic := '0';       -- VU clock: aclk divided by 2, aligned edges (VU1_EN)
    aresetn           : in  std_logic;
    irq               : out std_logic;
    -- AXI4-Lite slave
    s_axi_awaddr      : in  std_logic_vector(11 downto 0);
    s_axi_awvalid     : in  std_logic;
    s_axi_awready     : out std_logic;
    s_axi_wdata       : in  std_logic_vector(31 downto 0);
    s_axi_wstrb       : in  std_logic_vector(3 downto 0);
    s_axi_wvalid      : in  std_logic;
    s_axi_wready      : out std_logic;
    s_axi_bresp       : out std_logic_vector(1 downto 0);
    s_axi_bvalid      : out std_logic;
    s_axi_bready      : in  std_logic;
    s_axi_araddr      : in  std_logic_vector(11 downto 0);
    s_axi_arvalid     : in  std_logic;
    s_axi_arready     : out std_logic;
    s_axi_rdata       : out std_logic_vector(31 downto 0);
    s_axi_rresp       : out std_logic_vector(1 downto 0);
    s_axi_rvalid      : out std_logic;
    s_axi_rready      : in  std_logic;
    -- AXI4 master of gs_gifdma (read only)
    m_gif_axi_araddr  : out std_logic_vector(31 downto 0);
    m_gif_axi_arlen   : out std_logic_vector(7 downto 0);
    m_gif_axi_arsize  : out std_logic_vector(2 downto 0);
    m_gif_axi_arburst : out std_logic_vector(1 downto 0);
    m_gif_axi_arlock  : out std_logic_vector(0 downto 0);
    m_gif_axi_arcache : out std_logic_vector(3 downto 0);
    m_gif_axi_arprot  : out std_logic_vector(2 downto 0);
    m_gif_axi_arqos   : out std_logic_vector(3 downto 0);
    m_gif_axi_arvalid : out std_logic;
    m_gif_axi_arready : in  std_logic;
    m_gif_axi_rdata   : in  std_logic_vector(127 downto 0);
    m_gif_axi_rresp   : in  std_logic_vector(1 downto 0);
    m_gif_axi_rlast   : in  std_logic;
    m_gif_axi_rvalid  : in  std_logic;
    m_gif_axi_rready  : out std_logic;
    -- AXI4 master of gs_mem (read and write)
    m_mem_axi_araddr  : out std_logic_vector(31 downto 0);
    m_mem_axi_arlen   : out std_logic_vector(7 downto 0);
    m_mem_axi_arsize  : out std_logic_vector(2 downto 0);
    m_mem_axi_arburst : out std_logic_vector(1 downto 0);
    m_mem_axi_arlock  : out std_logic_vector(0 downto 0);
    m_mem_axi_arcache : out std_logic_vector(3 downto 0);
    m_mem_axi_arprot  : out std_logic_vector(2 downto 0);
    m_mem_axi_arqos   : out std_logic_vector(3 downto 0);
    m_mem_axi_arvalid : out std_logic;
    m_mem_axi_arready : in  std_logic;
    m_mem_axi_rdata   : in  std_logic_vector(127 downto 0);
    m_mem_axi_rresp   : in  std_logic_vector(1 downto 0);
    m_mem_axi_rlast   : in  std_logic;
    m_mem_axi_rvalid  : in  std_logic;
    m_mem_axi_rready  : out std_logic;
    m_mem_axi_awaddr  : out std_logic_vector(31 downto 0);
    m_mem_axi_awlen   : out std_logic_vector(7 downto 0);
    m_mem_axi_awsize  : out std_logic_vector(2 downto 0);
    m_mem_axi_awburst : out std_logic_vector(1 downto 0);
    m_mem_axi_awlock  : out std_logic_vector(0 downto 0);
    m_mem_axi_awcache : out std_logic_vector(3 downto 0);
    m_mem_axi_awprot  : out std_logic_vector(2 downto 0);
    m_mem_axi_awqos   : out std_logic_vector(3 downto 0);
    m_mem_axi_awvalid : out std_logic;
    m_mem_axi_awready : in  std_logic;
    m_mem_axi_wdata   : out std_logic_vector(127 downto 0);
    m_mem_axi_wstrb   : out std_logic_vector(15 downto 0);
    m_mem_axi_wlast   : out std_logic;
    m_mem_axi_wvalid  : out std_logic;
    m_mem_axi_wready  : in  std_logic;
    m_mem_axi_bresp   : in  std_logic_vector(1 downto 0);
    m_mem_axi_bvalid  : in  std_logic;
    m_mem_axi_bready  : out std_logic;
    -- AXI4 master of gs_fbout (write only)
    m_fb_axi_awaddr   : out std_logic_vector(31 downto 0);
    m_fb_axi_awlen    : out std_logic_vector(7 downto 0);
    m_fb_axi_awsize   : out std_logic_vector(2 downto 0);
    m_fb_axi_awburst  : out std_logic_vector(1 downto 0);
    m_fb_axi_awlock   : out std_logic_vector(0 downto 0);
    m_fb_axi_awcache  : out std_logic_vector(3 downto 0);
    m_fb_axi_awprot   : out std_logic_vector(2 downto 0);
    m_fb_axi_awqos    : out std_logic_vector(3 downto 0);
    m_fb_axi_awvalid  : out std_logic;
    m_fb_axi_awready  : in  std_logic;
    m_fb_axi_wdata    : out std_logic_vector(127 downto 0);
    m_fb_axi_wstrb    : out std_logic_vector(15 downto 0);
    m_fb_axi_wlast    : out std_logic;
    m_fb_axi_wvalid   : out std_logic;
    m_fb_axi_wready   : in  std_logic;
    m_fb_axi_bresp    : in  std_logic_vector(1 downto 0);
    m_fb_axi_bvalid   : in  std_logic;
    m_fb_axi_bready   : out std_logic;
    -- AXI4 master of vu_p1ddr (read and write, VU_P1_DDR)
    m_p1_axi_araddr   : out std_logic_vector(31 downto 0);
    m_p1_axi_arlen    : out std_logic_vector(7 downto 0);
    m_p1_axi_arsize   : out std_logic_vector(2 downto 0);
    m_p1_axi_arburst  : out std_logic_vector(1 downto 0);
    m_p1_axi_arlock   : out std_logic_vector(0 downto 0);
    m_p1_axi_arcache  : out std_logic_vector(3 downto 0);
    m_p1_axi_arprot   : out std_logic_vector(2 downto 0);
    m_p1_axi_arqos    : out std_logic_vector(3 downto 0);
    m_p1_axi_arvalid  : out std_logic;
    m_p1_axi_arready  : in  std_logic;
    m_p1_axi_rdata    : in  std_logic_vector(127 downto 0);
    m_p1_axi_rresp    : in  std_logic_vector(1 downto 0);
    m_p1_axi_rlast    : in  std_logic;
    m_p1_axi_rvalid   : in  std_logic;
    m_p1_axi_rready   : out std_logic;
    m_p1_axi_awaddr   : out std_logic_vector(31 downto 0);
    m_p1_axi_awlen    : out std_logic_vector(7 downto 0);
    m_p1_axi_awsize   : out std_logic_vector(2 downto 0);
    m_p1_axi_awburst  : out std_logic_vector(1 downto 0);
    m_p1_axi_awlock   : out std_logic_vector(0 downto 0);
    m_p1_axi_awcache  : out std_logic_vector(3 downto 0);
    m_p1_axi_awprot   : out std_logic_vector(2 downto 0);
    m_p1_axi_awqos    : out std_logic_vector(3 downto 0);
    m_p1_axi_awvalid  : out std_logic;
    m_p1_axi_awready  : in  std_logic;
    m_p1_axi_wdata    : out std_logic_vector(127 downto 0);
    m_p1_axi_wstrb    : out std_logic_vector(15 downto 0);
    m_p1_axi_wlast    : out std_logic;
    m_p1_axi_wvalid   : out std_logic;
    m_p1_axi_wready   : in  std_logic;
    m_p1_axi_bresp    : in  std_logic_vector(1 downto 0);
    m_p1_axi_bvalid   : in  std_logic;
    m_p1_axi_bready   : out std_logic
  );
end entity gs_top_axi;

architecture rtl of gs_top_axi is

  attribute X_INTERFACE_INFO      : string;
  attribute X_INTERFACE_PARAMETER : string;
  attribute X_INTERFACE_INFO      of aclk    : signal is "xilinx.com:signal:clock:1.0 aclk CLK";
  attribute X_INTERFACE_PARAMETER of aclk    : signal is "ASSOCIATED_BUSIF s_axi:m_gif_axi:m_mem_axi:m_fb_axi:m_p1_axi, ASSOCIATED_RESET aresetn";
  attribute X_INTERFACE_INFO      of vclk    : signal is "xilinx.com:signal:clock:1.0 vclk CLK";
  attribute X_INTERFACE_INFO      of aresetn : signal is "xilinx.com:signal:reset:1.0 aresetn RST";
  attribute X_INTERFACE_PARAMETER of aresetn : signal is "POLARITY ACTIVE_LOW";
  attribute X_INTERFACE_INFO      of irq     : signal is "xilinx.com:signal:interrupt:1.0 irq INTERRUPT";
  attribute X_INTERFACE_PARAMETER of irq     : signal is "SENSITIVITY LEVEL_HIGH";

  constant MEM_BASE : std_logic_vector(31 downto 0) := std_logic_vector(to_unsigned(MEM_BASE_MB, 12)) & x"00000";

  signal rst : std_logic := '1';

begin

  -- active high reset of gs_top, one register after the reset block
  p_rst : process (aclk)
  begin
    if rising_edge(aclk) then
      rst <= not aresetn;
    end if;
  end process p_rst;

  u_top : entity work.gs_top
    generic map (
      FB_W         => FB_W,
      FB_H         => FB_H,
      STRIDE_BYTES => STRIDE_BYTES,
      MAX_W        => MAX_W,
      GS_MEM_BASE  => MEM_BASE,
      VT_ENABLE    => VT_ENABLE,
      VT_CLK_HZ    => VT_CLK_HZ,
      CORE_EN      => CORE_EN,
      MEM_ONCHIP   => MEM_ONCHIP,
      PC_NU        => PC_NU,
      PC_NBR       => PC_NBR,
      PC_NB        => PC_NB,
      PC_RD_PIPE   => PC_RD_PIPE,
      PC_UCAS      => PC_UCAS,
      TEX_COMPACT  => TEX_COMPACT,
      LIN_FIXED    => LIN_FIXED,
      LIN_DIRECT   => LIN_DIRECT,
      LIN_FASTSUB  => LIN_FASTSUB,
      LIN_SHORT    => LIN_SHORT,
      PIX_SHORT    => PIX_SHORT,
      SB_FAST      => SB_FAST,
      FAST_FP      => FAST_FP,
      TEX_HUM      => TEX_HUM,
      MEM_QUAD     => MEM_QUAD,
      QTEX         => QTEX,
      TRI_COV      => TRI_COV,
      TEX_LINE     => TEX_LINE,
      PERF_CLASS   => PERF_CLASS,
      DUAL_WR      => DUAL_WR,
      TILE         => TILE,
      TRI_FIXED    => TRI_FIXED,
      TTILE        => TTILE,
      SPR_FIXED    => SPR_FIXED,
      TT_NOTEX     => TT_NOTEX,
      TT_NEAR      => TT_NEAR,
      TT_LANES     => TT_LANES,
      TT_CHAIN     => TT_CHAIN,
      TT_PIPE      => TT_PIPE,
      OVL_RECT     => OVL_RECT,
      TEX_PREF     => TEX_PREF,
      TEX_LOOK     => TEX_LOOK,
      TT_SET_BITS  => TT_SET_BITS,
      TT_CT16      => TT_CT16,
      TT_PREF      => TT_PREF,
      TT_LOOK      => TT_LOOK,
      TT_SBUF      => TT_SBUF,
      XF_GROUP     => XF_GROUP,
      TT_SBOX      => TT_SBOX,
      TT_SUFAST    => TT_SUFAST,
      TT_COV2      => TT_COV2,
      CH_PRIM      => CH_PRIM,
      TCOPY        => TCOPY,
      TT_ZPRE      => TT_ZPRE,
      TT_ZPART     => TT_ZPART,
      TILE_RQ      => TILE_RQ,
      TT_SPAN      => TT_SPAN,
      XF_TILE      => XF_TILE,
      CH_FAST      => CH_FAST,
      VU1_EN       => VU1_EN,
      VU_PF_LOG2   => VU_PF_LOG2,
      VU_PF_REG    => VU_PF_REG,
      VU_P1_DDR    => VU_P1_DDR,
      VU_P1_LOG2_BLK => VU_P1_LOG2_BLK,
      VU_DOVL      => VU_DOVL,
      VU_DUAL      => VU_DUAL,
      VU_FAST      => VU_FAST,
      VU_PB_LOG2   => VU_PB_LOG2,
      GIF_FIFO     => GIF_FIFO
    )
    port map (
      clk               => aclk,
      vclk              => vclk,
      rst               => rst,
      s_axi_awaddr      => s_axi_awaddr,
      s_axi_awvalid     => s_axi_awvalid,
      s_axi_awready     => s_axi_awready,
      s_axi_wdata       => s_axi_wdata,
      s_axi_wstrb       => s_axi_wstrb,
      s_axi_wvalid      => s_axi_wvalid,
      s_axi_wready      => s_axi_wready,
      s_axi_bresp       => s_axi_bresp,
      s_axi_bvalid      => s_axi_bvalid,
      s_axi_bready      => s_axi_bready,
      s_axi_araddr      => s_axi_araddr,
      s_axi_arvalid     => s_axi_arvalid,
      s_axi_arready     => s_axi_arready,
      s_axi_rdata       => s_axi_rdata,
      s_axi_rresp       => s_axi_rresp,
      s_axi_rvalid      => s_axi_rvalid,
      s_axi_rready      => s_axi_rready,
      o_irq             => irq,
      o_gs_reset        => open,
      o_gif_valid       => open,
      i_gif_ready       => '1',
      o_gif_data        => open,
      o_core_wr_ready   => open,
      o_core_rd_ready   => open,
      o_core_rd_rvalid  => open,
      o_host_ready      => open,
      o_host_rvalid     => open,
      o_mem_rdata       => open,
      o_mem_idle        => open,
      o_cnt_access      => open,
      o_cnt_miss        => open,
      o_cnt_wb          => open,
      o_cnt_fill        => open,
      o_smode1          => open,
      o_srfsh           => open,
      o_synch1          => open,
      o_synch2          => open,
      o_syncv           => open,
      o_extbuf          => open,
      o_extdata         => open,
      o_extwrite        => open,
      o_bgcolor         => open,
      o_busdir          => open,
      o_siglblid        => open,
      m_gif_axi_araddr  => m_gif_axi_araddr,
      m_gif_axi_arlen   => m_gif_axi_arlen,
      m_gif_axi_arsize  => m_gif_axi_arsize,
      m_gif_axi_arburst => m_gif_axi_arburst,
      m_gif_axi_arlock  => m_gif_axi_arlock(0),
      m_gif_axi_arcache => m_gif_axi_arcache,
      m_gif_axi_arprot  => m_gif_axi_arprot,
      m_gif_axi_arqos   => m_gif_axi_arqos,
      m_gif_axi_arvalid => m_gif_axi_arvalid,
      m_gif_axi_arready => m_gif_axi_arready,
      m_gif_axi_rdata   => m_gif_axi_rdata,
      m_gif_axi_rresp   => m_gif_axi_rresp,
      m_gif_axi_rlast   => m_gif_axi_rlast,
      m_gif_axi_rvalid  => m_gif_axi_rvalid,
      m_gif_axi_rready  => m_gif_axi_rready,
      m_mem_axi_araddr  => m_mem_axi_araddr,
      m_mem_axi_arlen   => m_mem_axi_arlen,
      m_mem_axi_arsize  => m_mem_axi_arsize,
      m_mem_axi_arburst => m_mem_axi_arburst,
      m_mem_axi_arlock  => m_mem_axi_arlock(0),
      m_mem_axi_arcache => m_mem_axi_arcache,
      m_mem_axi_arprot  => m_mem_axi_arprot,
      m_mem_axi_arqos   => m_mem_axi_arqos,
      m_mem_axi_arvalid => m_mem_axi_arvalid,
      m_mem_axi_arready => m_mem_axi_arready,
      m_mem_axi_rdata   => m_mem_axi_rdata,
      m_mem_axi_rresp   => m_mem_axi_rresp,
      m_mem_axi_rlast   => m_mem_axi_rlast,
      m_mem_axi_rvalid  => m_mem_axi_rvalid,
      m_mem_axi_rready  => m_mem_axi_rready,
      m_mem_axi_awaddr  => m_mem_axi_awaddr,
      m_mem_axi_awlen   => m_mem_axi_awlen,
      m_mem_axi_awsize  => m_mem_axi_awsize,
      m_mem_axi_awburst => m_mem_axi_awburst,
      m_mem_axi_awlock  => m_mem_axi_awlock(0),
      m_mem_axi_awcache => m_mem_axi_awcache,
      m_mem_axi_awprot  => m_mem_axi_awprot,
      m_mem_axi_awqos   => m_mem_axi_awqos,
      m_mem_axi_awvalid => m_mem_axi_awvalid,
      m_mem_axi_awready => m_mem_axi_awready,
      m_mem_axi_wdata   => m_mem_axi_wdata,
      m_mem_axi_wstrb   => m_mem_axi_wstrb,
      m_mem_axi_wlast   => m_mem_axi_wlast,
      m_mem_axi_wvalid  => m_mem_axi_wvalid,
      m_mem_axi_wready  => m_mem_axi_wready,
      m_mem_axi_bresp   => m_mem_axi_bresp,
      m_mem_axi_bvalid  => m_mem_axi_bvalid,
      m_mem_axi_bready  => m_mem_axi_bready,
      m_fb_axi_awaddr   => m_fb_axi_awaddr,
      m_fb_axi_awlen    => m_fb_axi_awlen,
      m_fb_axi_awsize   => m_fb_axi_awsize,
      m_fb_axi_awburst  => m_fb_axi_awburst,
      m_fb_axi_awlock   => m_fb_axi_awlock(0),
      m_fb_axi_awcache  => m_fb_axi_awcache,
      m_fb_axi_awprot   => m_fb_axi_awprot,
      m_fb_axi_awqos    => m_fb_axi_awqos,
      m_fb_axi_awvalid  => m_fb_axi_awvalid,
      m_fb_axi_awready  => m_fb_axi_awready,
      m_fb_axi_wdata    => m_fb_axi_wdata,
      m_fb_axi_wstrb    => m_fb_axi_wstrb,
      m_fb_axi_wlast    => m_fb_axi_wlast,
      m_fb_axi_wvalid   => m_fb_axi_wvalid,
      m_fb_axi_wready   => m_fb_axi_wready,
      m_fb_axi_bresp    => m_fb_axi_bresp,
      m_fb_axi_bvalid   => m_fb_axi_bvalid,
      m_fb_axi_bready   => m_fb_axi_bready,
      m_p1_axi_araddr   => m_p1_axi_araddr,
      m_p1_axi_arlen    => m_p1_axi_arlen,
      m_p1_axi_arsize   => m_p1_axi_arsize,
      m_p1_axi_arburst  => m_p1_axi_arburst,
      m_p1_axi_arlock   => m_p1_axi_arlock(0),
      m_p1_axi_arcache  => m_p1_axi_arcache,
      m_p1_axi_arprot   => m_p1_axi_arprot,
      m_p1_axi_arqos    => m_p1_axi_arqos,
      m_p1_axi_arvalid  => m_p1_axi_arvalid,
      m_p1_axi_arready  => m_p1_axi_arready,
      m_p1_axi_rdata    => m_p1_axi_rdata,
      m_p1_axi_rresp    => m_p1_axi_rresp,
      m_p1_axi_rlast    => m_p1_axi_rlast,
      m_p1_axi_rvalid   => m_p1_axi_rvalid,
      m_p1_axi_rready   => m_p1_axi_rready,
      m_p1_axi_awaddr   => m_p1_axi_awaddr,
      m_p1_axi_awlen    => m_p1_axi_awlen,
      m_p1_axi_awsize   => m_p1_axi_awsize,
      m_p1_axi_awburst  => m_p1_axi_awburst,
      m_p1_axi_awlock   => m_p1_axi_awlock(0),
      m_p1_axi_awcache  => m_p1_axi_awcache,
      m_p1_axi_awprot   => m_p1_axi_awprot,
      m_p1_axi_awqos    => m_p1_axi_awqos,
      m_p1_axi_awvalid  => m_p1_axi_awvalid,
      m_p1_axi_awready  => m_p1_axi_awready,
      m_p1_axi_wdata    => m_p1_axi_wdata,
      m_p1_axi_wstrb    => m_p1_axi_wstrb,
      m_p1_axi_wlast    => m_p1_axi_wlast,
      m_p1_axi_wvalid   => m_p1_axi_wvalid,
      m_p1_axi_wready   => m_p1_axi_wready,
      m_p1_axi_bresp    => m_p1_axi_bresp,
      m_p1_axi_bvalid   => m_p1_axi_bvalid,
      m_p1_axi_bready   => m_p1_axi_bready
    );

end architecture rtl;
