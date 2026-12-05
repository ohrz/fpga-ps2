-------------------------------------------------------------------------------
-- Title      : AXI4-Lite register block of the FPGA GS (PLAN M5)
-- File       : gs_regs.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- The ARM (Linux user space) controls the FPGA GS through this AXI4-Lite
-- slave. Data is 32 bits wide. The address is a byte address. One clock
-- domain. The reset is synchronous and active high. Each write uses the
-- byte strobes (WSTRB). All outputs to the GS units are registers.
--
-- Register map (byte offsets, 32-bit words). The C header gs_regs.h has the
-- same offsets. RW = read and write, RO = read only, W1C = write 1 to clear,
-- PULSE = write-only bit, reads 0, one clock pulse on the output.
--
--   0x000 ID          RO   x"47530001"
--   0x010 GIF_CTRL    RW   bit0 ENABLE, bit1 UNPACK_RESET (PULSE)
--   0x014 GIF_STATUS  RO   bit0 IDLE, bit1 ERROR
--   0x018 GIF_BASE    RW   ring base (byte address)
--   0x01C GIF_SIZE    RW   ring size in bytes
--   0x020 GIF_WR_PTR  RW   write pointer (software)
--   0x024 GIF_RD_PTR  RO   read pointer (gs_gifdma)
--   0x030 FB_BASE0    RW   frame buffer 0 (byte address)
--   0x034 FB_BASE1    RW   frame buffer 1 (byte address)
--   0x038 FB_STATUS   RO   bit0 BUSY, bit1 FRONT
--   0x03C FB_COUNT    RO   bits 15..0 complete frames, bits 31..16 dropped frames
--   0x040 MEM_CTRL    RW   bit0 FLUSH (PULSE), bit1 CLEAR (PULSE)
--   0x044 MEM_STATUS  RO   bit0 FLUSH_BUSY, bit3 CLEAR_BUSY (input i_mem_clear_busy)
--                     W1C  bit1 ERROR (level of i_mem_err, sticky in the memory units),
--                          bit2 FLUSH_DONE (sticky, set by o_flush_done),
--                          bit4 CLEAR_DONE (sticky, set by i_mem_clear_done)
--   0x050 DISP_CTRL   RW   bit0 START (PULSE), bit1 TV, bit2 PAL, bit3 AUTO, bit4 EXT_VSYNC
--   0x054 DISP_STATUS RO   bit0 BUSY (input i_disp_busy: gs_pcrtc or gs_fbout in gs_top)
--   0x058 VSYNC_COUNT RO   vsync counter (input)
--   0x060 IRQ_ENABLE  RW   bit0 FRAME_DONE, bit1 GIF_IDLE, bit2 FRAME_DROP
--   0x064 IRQ_STATUS  RO   bit1 GIF_IDLE (level), bit3 GS_PENDING (level)
--                     W1C  bit0 FRAME_DONE, bit2 FRAME_DROP (sticky)
--   0x070 CORE_STATUS RO   bits 15..0 FLAGS (sticky flags of gs_core, input i_core_flags),
--                          bit16 IDLE (input i_core_idle), bit31 PRESENT (input i_core_present).
--                          gs_top with CORE_EN = false gives 0 for all three inputs.
--   0x080 PERF_CORE   RO   16 words 0x080 to 0x0BC: performance counter n = (offset - 0x080) / 4 of gs_core
--                          (o_perf_sel, i_perf). gs_core has the counters 0 to 11, the others read 0.
--                          The read response comes 3 clocks after the AR handshake (see "Counters").
--   0x0C0 MEM_ACCESS  RO   o_cnt_access of gs_mem (input i_cnt_access)
--   0x0C4 MEM_MISS    RO   o_cnt_miss of gs_mem
--   0x0C8 MEM_WB      RO   o_cnt_wb of gs_mem
--   0x0CC MEM_FILL    RO   o_cnt_fill of gs_mem
--   0x0D0 VU1_RUNS    RO   programs that vu1_port started (input i_vu_runs). 0 without VU1_EN.
--   0x0D4 VU1_PAIRS   RO   instruction pairs that vu1_core executed (input i_vu_pairs)
--   0x0D8 VU1_UNSUP   RO   bit 31: VU1 is in the design. Bits 30..0: commands that vu1_port did not know
--   0x0DC VU1_ACT     RO   GS clocks with VU1 in work (a command, a program or an XGKICK packet, input i_vu_act)
--   0x0E0 VU1_BOTH    RO   GS clocks with VU1 in work and gs_core not idle (input i_vu_both)
--   0x0E4 VU1_XSTALL  RO   GS clocks with VU1 stopped by the full PATH1 FIFO (input i_vu_xstall)
--   0x0E8 VU1_RUN     RO   GS clocks with a VU1 program in work (input i_vu_run)
--   0x0EC VU1_STARVE  RO   GS clocks with a VU1 command that waits for the ring (input i_vu_starve)
--   0x0F0 VU1_SPILL   RO   bit 31: AXI error of the PATH1 ring in DDR (sticky). Bits 30..0: GS clocks in the spill
--                          mode of vu_p1ddr (input i_vu_spill, K171)
--                          gs_top with CORE_EN = false gives 0 for the counters of gs_core.
--
-- Privileged GS registers: 64-bit registers. The low word is at the offset
-- and the high word is at offset + 4. Window 1 is 0x100 + n * 0x10 for the
-- GS address 0x1200_0000 + n * 0x10. Window 2 is 0x200 + m * 0x10 for the GS
-- address 0x1200_1000 + m * 0x10. The words at + 8 and + 12 are not mapped.
--
--   0x100 PMODE    0x110 SMODE1   0x120 SMODE2   0x130 SRFSH
--   0x140 SYNCH1   0x150 SYNCH2   0x160 SYNCV    0x170 DISPFB1
--   0x180 DISPLAY1 0x190 DISPFB2  0x1A0 DISPLAY2 0x1B0 EXTBUF
--   0x1C0 EXTDATA  0x1D0 EXTWRITE 0x1E0 BGCOLOR
--   0x200 CSR      0x210 IMR      0x240 BUSDIR   0x280 SIGLBLID
--
-- All of these registers are RW and reset to 0, with these exceptions:
--  * IMR resets to 0x7F00 (all events masked, as the fork runtime).
--  * CSR low word reads x"551B4000" + FIELD * 0x2000 + event bits. The high
--    word reads 0. The layout comes from the fork runtime. Event bits
--    (set by an input pulse, W1C):
--    bit0 SIGNAL, bit1 FINISH, bit2 HSINT, bit3 VSINT, bit4 EDWINT.
--    Bit 13 FIELD is the input i_field. Bits 31..16 and bit 14 are
--    constant. A write of 1 to bit 9 (RESET) gives a pulse on o_gs_reset
--    and clears the event bits. Bit 8 (FLUSH) has no function.
--    An input event pulse in the same clock as a clear has priority.
--  * SIGLBLID: software writes the whole register. A pulse on i_sig_we(0)
--    changes bits 31..0 (SIGID) and i_sig_we(1) changes bits 63..32
--    (LBLID) as: new = (old and not mask) or (data and mask). The pulse
--    has priority over a software write in the same clock.
--  * The outputs o_<name> show the register content. o_csr shows the CSR
--    read value. o_imr shows IMR.
--
-- MEM_STATUS ERROR: the bit shows the input i_mem_err. The units that drive it
-- keep the flag (sticky). A write of 1 to bit 1 gives one clock pulse on
-- o_mem_err_clr. The units clear their flag with this pulse. A new error in
-- the same clock as the pulse wins: the unit keeps the flag at 1. Thus the
-- clear never hides a new error. The units clear the flag one clock after the
-- write response is valid. A read that starts after the write response
-- handshake shows the cleared bit. A reset also clears the flag in the units.
--
-- GIF unpack reset: a write of 1 to GIF_CTRL bit 1 gives one clock pulse on
-- o_gif_unpack_reset. The same write also sets ENABLE (bit 0). Thus the software
-- writes ENABLE together with the bit to keep the ring on. The bit reads 0.
--
-- Memory clear: a write of 1 to MEM_CTRL bit 1 gives one clock pulse on
-- o_mem_clear. The unit that does the clear drives i_mem_clear_busy (MEM_STATUS
-- bit 3) and gives one pulse on i_mem_clear_done at the end. The pulse sets
-- CLEAR_DONE (bit 4). A write of 1 to bit 4 clears it. A done pulse in the same
-- clock as the clear wins. MEM_CTRL reads 0.
--
-- Display start: a write of 1 to DISP_CTRL bit 0 gives one clock on
-- o_disp_start. If AUTO (bit 3) is 1, a pulse on i_vsync gives the same
-- pulse. TV and PAL go to o_disp_tv and o_disp_pal.
--
-- Vsync source: EXT_VSYNC (bit 4) goes to o_disp_ext_vsync. It selects the vsync
-- source of the video timer in gs_top: 0 is the internal timer, 1 is the external
-- vsync. The reset value is 0. The bit is a register in the clock domain of clk.
-- A write to DISP_CTRL changes TV, PAL, AUTO and EXT_VSYNC together.
--
-- Interrupt: o_irq is a registered output (one clock delay). It is 1 if
-- any of these is true:
--  * (CSR bits 4..0) and not (IMR bits 12..8) is not 0,
--  * IRQ_STATUS.FRAME_DONE and IRQ_ENABLE bit0,
--  * i_gif_idle (level) and IRQ_ENABLE bit1,
--  * IRQ_STATUS.FRAME_DROP and IRQ_ENABLE bit2.
-- The IMR mask bits work as in the GS: a 1 masks the event. GIF idle is a
-- level. It is 1 while the ring is empty. Thus enable it only when
-- software waits for the ring to become empty.
--
-- Counters: all counters are 32 bits. They start at zero after a reset and wrap. Use the
-- difference of two reads (modulo 2^32). A read of PERF_CORE stores the counter number in
-- o_perf_sel (a register). gs_core gives the value on i_perf one clock later. Thus the block
-- waits 2 clocks before it captures i_perf. ARREADY is 0 while it waits. A read gives one
-- counter, so two counters do not come from the same clock.
--
-- AXI behaviour: AW and W can come in any order. The block accepts one
-- write at a time and answers with BRESP = OKAY. A read answers with
-- RRESP = OKAY. An unmapped address (also a write to a RO word, and the
-- words at + 8 and + 12 of a privileged register) gives OKAY. The read
-- value is 0 and the write has no effect. The block ignores address bits 1..0.
-- The width of the pointer registers is C_PTR_W. Higher bits read 0.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_regs is
  generic (
    C_ADDR_W : positive := 12;                           -- 10 to 12
    C_PTR_W  : positive := 32                            -- 1 to 32
  );
  port (
    clk             : in  std_logic;
    rst             : in  std_logic;                     -- synchronous, active high
    -- AXI4-Lite slave
    s_axi_awaddr    : in  std_logic_vector(C_ADDR_W - 1 downto 0);
    s_axi_awvalid   : in  std_logic;
    s_axi_awready   : out std_logic;
    s_axi_wdata     : in  std_logic_vector(31 downto 0);
    s_axi_wstrb     : in  std_logic_vector(3 downto 0);
    s_axi_wvalid    : in  std_logic;
    s_axi_wready    : out std_logic;
    s_axi_bresp     : out std_logic_vector(1 downto 0);
    s_axi_bvalid    : out std_logic;
    s_axi_bready    : in  std_logic;
    s_axi_araddr    : in  std_logic_vector(C_ADDR_W - 1 downto 0);
    s_axi_arvalid   : in  std_logic;
    s_axi_arready   : out std_logic;
    s_axi_rdata     : out std_logic_vector(31 downto 0);
    s_axi_rresp     : out std_logic_vector(1 downto 0);
    s_axi_rvalid    : out std_logic;
    s_axi_rready    : in  std_logic;
    -- gs_gifdma
    o_gif_enable    : out std_logic;
    o_gif_unpack_reset : out std_logic;                  -- one clock pulse (GIF_CTRL bit 1)
    o_gif_base      : out std_logic_vector(C_PTR_W - 1 downto 0);
    o_gif_size      : out std_logic_vector(C_PTR_W - 1 downto 0);
    o_gif_wr_ptr    : out std_logic_vector(C_PTR_W - 1 downto 0);
    i_gif_rd_ptr    : in  std_logic_vector(C_PTR_W - 1 downto 0);
    i_gif_idle      : in  std_logic;
    i_gif_error     : in  std_logic;
    -- gs_fbout
    o_fb_base0      : out std_logic_vector(31 downto 0);
    o_fb_base1      : out std_logic_vector(31 downto 0);
    i_fb_busy       : in  std_logic;
    i_fb_front      : in  std_logic;
    i_fb_frame_cnt  : in  std_logic_vector(15 downto 0);
    i_fb_drop_cnt   : in  std_logic_vector(15 downto 0);
    i_fb_frame_done : in  std_logic;                     -- pulse
    i_fb_frame_drop : in  std_logic;                     -- pulse
    -- gs_memarb
    o_mem_flush     : out std_logic;                     -- one clock pulse
    i_mem_flush_done : in std_logic;                     -- pulse
    i_mem_flush_busy : in std_logic;
    i_mem_err       : in  std_logic;                     -- level, sticky in the units
    o_mem_err_clr   : out std_logic;                     -- one clock pulse (MEM_STATUS bit 1 W1C)
    o_mem_clear     : out std_logic;                     -- one clock pulse (MEM_CTRL bit 1)
    i_mem_clear_busy : in std_logic := '0';              -- level (MEM_STATUS bit 3)
    i_mem_clear_done : in std_logic := '0';              -- pulse, sets MEM_STATUS bit 4
    -- gs_pcrtc
    o_disp_start    : out std_logic;                     -- one clock pulse
    o_disp_tv       : out std_logic;
    o_disp_pal      : out std_logic;
    o_disp_ext_vsync : out std_logic;                    -- DISP_CTRL bit 4: 1 = external vsync
    i_disp_busy     : in  std_logic;
    i_vsync         : in  std_logic;                     -- pulse
    i_vsync_cnt     : in  std_logic_vector(31 downto 0);
    -- gs_core (CORE_STATUS). The unit without a core leaves these inputs at the default value.
    i_core_flags    : in  std_logic_vector(15 downto 0) := (others => '0');   -- o_flags of gs_core
    i_core_idle     : in  std_logic := '0';                                     -- o_idle of gs_core
    i_core_present  : in  std_logic := '0';                                     -- '1': gs_core is in the design
    -- performance counters (PERF_CORE, MEM_*). The unit without the counters leaves the inputs at 0.
    o_perf_sel      : out std_logic_vector(3 downto 0);                         -- i_perf_sel of gs_core
    i_perf          : in  unsigned(31 downto 0) := (others => '0');             -- o_perf of gs_core
    i_cnt_access    : in  std_logic_vector(31 downto 0) := (others => '0');     -- o_cnt_access of gs_mem
    i_cnt_miss      : in  std_logic_vector(31 downto 0) := (others => '0');     -- o_cnt_miss of gs_mem
    i_cnt_wb        : in  std_logic_vector(31 downto 0) := (others => '0');     -- o_cnt_wb of gs_mem
    i_cnt_fill      : in  std_logic_vector(31 downto 0) := (others => '0');     -- o_cnt_fill of gs_mem
    -- counters of vu1_port (VU1_RUNS, VU1_PAIRS, VU1_UNSUP)
    i_vu_runs       : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_pairs      : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_unsup      : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_act        : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_both       : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_xstall     : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_run        : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_starve     : in  std_logic_vector(31 downto 0) := (others => '0');
    i_vu_spill      : in  std_logic_vector(31 downto 0) := (others => '0');
    -- GS events (pulses)
    i_ev_signal     : in  std_logic;
    i_ev_finish     : in  std_logic;
    i_ev_hsint      : in  std_logic;
    i_ev_vsint      : in  std_logic;
    i_ev_edwint     : in  std_logic;
    i_field         : in  std_logic;
    i_sig_we        : in  std_logic_vector(1 downto 0);  -- 0: SIGID, 1: LBLID
    i_sig_data      : in  std_logic_vector(31 downto 0);
    i_sig_mask      : in  std_logic_vector(31 downto 0);
    o_gs_reset      : out std_logic;                     -- one clock pulse (CSR RESET)
    -- privileged registers
    o_pmode         : out std_logic_vector(63 downto 0);
    o_smode1        : out std_logic_vector(63 downto 0);
    o_smode2        : out std_logic_vector(63 downto 0);
    o_srfsh         : out std_logic_vector(63 downto 0);
    o_synch1        : out std_logic_vector(63 downto 0);
    o_synch2        : out std_logic_vector(63 downto 0);
    o_syncv         : out std_logic_vector(63 downto 0);
    o_dispfb1       : out std_logic_vector(63 downto 0);
    o_display1      : out std_logic_vector(63 downto 0);
    o_dispfb2       : out std_logic_vector(63 downto 0);
    o_display2      : out std_logic_vector(63 downto 0);
    o_extbuf        : out std_logic_vector(63 downto 0);
    o_extdata       : out std_logic_vector(63 downto 0);
    o_extwrite      : out std_logic_vector(63 downto 0);
    o_bgcolor       : out std_logic_vector(63 downto 0);
    o_csr           : out std_logic_vector(63 downto 0);
    o_imr           : out std_logic_vector(63 downto 0);
    o_busdir        : out std_logic_vector(63 downto 0);
    o_siglblid      : out std_logic_vector(63 downto 0);
    -- interrupt
    o_irq           : out std_logic
  );
end entity gs_regs;

architecture rtl of gs_regs is

  -- byte offsets (the C header uses the same values)
  constant C_OFF_ID         : natural := 16#000#;
  constant C_OFF_GIF_CTRL   : natural := 16#010#;
  constant C_OFF_GIF_STATUS : natural := 16#014#;
  constant C_OFF_GIF_BASE   : natural := 16#018#;
  constant C_OFF_GIF_SIZE   : natural := 16#01C#;
  constant C_OFF_GIF_WR_PTR : natural := 16#020#;
  constant C_OFF_GIF_RD_PTR : natural := 16#024#;
  constant C_OFF_FB_BASE0   : natural := 16#030#;
  constant C_OFF_FB_BASE1   : natural := 16#034#;
  constant C_OFF_FB_STATUS  : natural := 16#038#;
  constant C_OFF_FB_COUNT   : natural := 16#03C#;
  constant C_OFF_MEM_CTRL   : natural := 16#040#;
  constant C_OFF_MEM_STATUS : natural := 16#044#;
  constant C_OFF_DISP_CTRL  : natural := 16#050#;
  constant C_OFF_DISP_STATUS : natural := 16#054#;
  constant C_OFF_VSYNC_COUNT : natural := 16#058#;
  constant C_OFF_IRQ_ENABLE : natural := 16#060#;
  constant C_OFF_IRQ_STATUS : natural := 16#064#;
  constant C_OFF_CORE_STATUS : natural := 16#070#;
  constant C_OFF_PERF_CORE  : natural := 16#080#;
  constant C_OFF_MEM_ACCESS : natural := 16#0C0#;
  constant C_OFF_MEM_MISS   : natural := 16#0C4#;
  constant C_OFF_MEM_WB     : natural := 16#0C8#;
  constant C_OFF_MEM_FILL   : natural := 16#0CC#;
  constant C_OFF_VU1_RUNS   : natural := 16#0D0#;
  constant C_OFF_VU1_PAIRS  : natural := 16#0D4#;
  constant C_OFF_VU1_UNSUP  : natural := 16#0D8#;
  constant C_OFF_VU1_ACT    : natural := 16#0DC#;
  constant C_OFF_VU1_BOTH   : natural := 16#0E0#;
  constant C_OFF_VU1_XSTALL : natural := 16#0E4#;
  constant C_OFF_VU1_RUN    : natural := 16#0E8#;
  constant C_OFF_VU1_STARVE : natural := 16#0EC#;
  constant C_OFF_VU1_SPILL  : natural := 16#0F0#;
  constant C_OFF_PMODE      : natural := 16#100#;
  constant C_OFF_SMODE1     : natural := 16#110#;
  constant C_OFF_SMODE2     : natural := 16#120#;
  constant C_OFF_SRFSH      : natural := 16#130#;
  constant C_OFF_SYNCH1     : natural := 16#140#;
  constant C_OFF_SYNCH2     : natural := 16#150#;
  constant C_OFF_SYNCV      : natural := 16#160#;
  constant C_OFF_DISPFB1    : natural := 16#170#;
  constant C_OFF_DISPLAY1   : natural := 16#180#;
  constant C_OFF_DISPFB2    : natural := 16#190#;
  constant C_OFF_DISPLAY2   : natural := 16#1A0#;
  constant C_OFF_EXTBUF     : natural := 16#1B0#;
  constant C_OFF_EXTDATA    : natural := 16#1C0#;
  constant C_OFF_EXTWRITE   : natural := 16#1D0#;
  constant C_OFF_BGCOLOR    : natural := 16#1E0#;
  constant C_OFF_CSR        : natural := 16#200#;
  constant C_OFF_IMR        : natural := 16#210#;
  constant C_OFF_BUSDIR     : natural := 16#240#;
  constant C_OFF_SIGLBLID   : natural := 16#280#;

  constant C_ID : std_logic_vector(31 downto 0) := x"47530001";

  -- bit numbers of the new bits (gs_regs.h has GS_REGS_<name> = 1u << n, gs-regs-check.sh compares them)
  constant C_BIT_GIF_CTRL_UNPACK_RESET : natural := 1;
  constant C_BIT_MEM_CTRL_CLEAR        : natural := 1;
  constant C_BIT_MEM_STATUS_CLEAR_BUSY : natural := 3;
  constant C_BIT_MEM_STATUS_CLEAR_DONE : natural := 4;

  -- privileged registers: index 0 to 18
  constant N_PRIV : natural := 19;
  type int_array_t is array (0 to N_PRIV - 1) of natural;
  constant PRIV_OFF : int_array_t := (
    C_OFF_PMODE, C_OFF_SMODE1, C_OFF_SMODE2, C_OFF_SRFSH, C_OFF_SYNCH1,
    C_OFF_SYNCH2, C_OFF_SYNCV, C_OFF_DISPFB1, C_OFF_DISPLAY1, C_OFF_DISPFB2,
    C_OFF_DISPLAY2, C_OFF_EXTBUF, C_OFF_EXTDATA, C_OFF_EXTWRITE, C_OFF_BGCOLOR,
    C_OFF_CSR, C_OFF_IMR, C_OFF_BUSDIR, C_OFF_SIGLBLID);
  constant I_CSR : natural := 15;
  constant I_IMR : natural := 16;
  constant I_SIG : natural := 18;

  type reg64_array_t is array (0 to N_PRIV - 1) of std_logic_vector(63 downto 0);
  constant PRIV_RESET : reg64_array_t := (I_IMR => x"0000000000007F00", others => (others => '0'));

  signal pr          : reg64_array_t := PRIV_RESET;
  signal csr_ev      : std_logic_vector(4 downto 0) := (others => '0');
  signal csr_val     : std_logic_vector(31 downto 0);

  signal gif_enable  : std_logic := '0';
  signal gif_base    : std_logic_vector(31 downto 0) := (others => '0');
  signal gif_size    : std_logic_vector(31 downto 0) := (others => '0');
  signal gif_wr_ptr  : std_logic_vector(31 downto 0) := (others => '0');
  signal fb_base0    : std_logic_vector(31 downto 0) := (others => '0');
  signal fb_base1    : std_logic_vector(31 downto 0) := (others => '0');
  signal flush_done_s : std_logic := '0';
  signal clear_done_s : std_logic := '0';
  signal disp_tv     : std_logic := '0';
  signal disp_pal    : std_logic := '0';
  signal disp_auto   : std_logic := '0';
  signal disp_ext_vsync : std_logic := '0';
  signal irq_en      : std_logic_vector(2 downto 0) := (others => '0');
  signal irq_done_s  : std_logic := '0';
  signal irq_drop_s  : std_logic := '0';

  signal mem_flush   : std_logic := '0';
  signal mem_err_clr : std_logic := '0';
  signal mem_clear   : std_logic := '0';
  signal gif_unp_rst : std_logic := '0';
  signal disp_start  : std_logic := '0';
  signal gs_reset    : std_logic := '0';
  signal irq         : std_logic := '0';

  signal aw_got      : std_logic := '0';
  signal w_got       : std_logic := '0';
  signal aw_addr     : std_logic_vector(11 downto 0) := (others => '0');
  signal aw_pi       : integer range -1 to N_PRIV - 1 := -1;   -- privileged register of aw_addr (-1: none)
  signal aw_plo      : boolean := false;                       -- aw_addr is the low word of that register
  signal w_data      : std_logic_vector(31 downto 0) := (others => '0');
  signal w_strb      : std_logic_vector(3 downto 0) := (others => '0');
  signal bvalid      : std_logic := '0';
  signal rvalid      : std_logic := '0';
  signal rdata       : std_logic_vector(31 downto 0) := (others => '0');
  signal rd_mux      : std_logic_vector(31 downto 0);
  signal ar_addr     : std_logic_vector(11 downto 0);
  signal perf_sel    : std_logic_vector(3 downto 0) := (others => '0');
  signal perf_wait   : natural range 0 to 2 := 0;      -- clocks to the capture of i_perf

  signal gs_pending  : std_logic;

  function ptr_mask(v : std_logic_vector(31 downto 0)) return std_logic_vector is
    variable r : std_logic_vector(31 downto 0) := (others => '0');
  begin
    r(C_PTR_W - 1 downto 0) := v(C_PTR_W - 1 downto 0);
    return r;
  end function;

  -- merge new data into old data with byte strobes
  function strobe(old : std_logic_vector(31 downto 0); d : std_logic_vector(31 downto 0);
                  s : std_logic_vector(3 downto 0)) return std_logic_vector is
    variable r : std_logic_vector(31 downto 0) := old;
  begin
    for i in 0 to 3 loop
      if s(i) = '1' then
        r(8 * i + 7 downto 8 * i) := d(8 * i + 7 downto 8 * i);
      end if;
    end loop;
    return r;
  end function;

  -- index of a privileged register for a word offset, -1 if none
  function priv_idx(off : natural) return integer is
  begin
    for i in 0 to N_PRIV - 1 loop
      if off = PRIV_OFF(i) or off = PRIV_OFF(i) + 4 then
        return i;
      end if;
    end loop;
    return -1;
  end function;

begin

  assert C_ADDR_W >= 10 and C_ADDR_W <= 12 report "C_ADDR_W must be 10 to 12" severity failure;
  assert C_PTR_W <= 32 report "C_PTR_W must be 32 or less" severity failure;

  ar_addr  <= std_logic_vector(resize(unsigned(s_axi_araddr), 12));

  csr_val  <= x"551B" & "01" & i_field & "00000000" & csr_ev;

  gs_pending <= '1' when (csr_ev and not pr(I_IMR)(12 downto 8)) /= "00000" else '0';

  -- read multiplexer
  process (all)
    variable off : natural;
    variable i   : integer;
    variable v   : std_logic_vector(31 downto 0);
    variable w   : natural;
  begin
    off := to_integer(unsigned(ar_addr(11 downto 2))) * 4;
    v   := (others => '0');
    i   := priv_idx(off);
    if i >= 0 then
      if off = PRIV_OFF(i) then
        w := 0;
      else
        w := 1;
      end if;
      if i = I_CSR then
        if w = 0 then v := csr_val; end if;
      else
        v := pr(i)(32 * w + 31 downto 32 * w);
      end if;
    else
      case off is
        when C_OFF_ID          => v := C_ID;
        when C_OFF_GIF_CTRL    => v(0) := gif_enable;
        when C_OFF_GIF_STATUS  => v(0) := i_gif_idle; v(1) := i_gif_error;
        when C_OFF_GIF_BASE    => v := gif_base;
        when C_OFF_GIF_SIZE    => v := gif_size;
        when C_OFF_GIF_WR_PTR  => v := gif_wr_ptr;
        when C_OFF_GIF_RD_PTR  => v(C_PTR_W - 1 downto 0) := i_gif_rd_ptr;
        when C_OFF_FB_BASE0    => v := fb_base0;
        when C_OFF_FB_BASE1    => v := fb_base1;
        when C_OFF_FB_STATUS   => v(0) := i_fb_busy; v(1) := i_fb_front;
        when C_OFF_FB_COUNT    => v := i_fb_drop_cnt & i_fb_frame_cnt;
        when C_OFF_MEM_STATUS  => v(0) := i_mem_flush_busy; v(1) := i_mem_err; v(2) := flush_done_s;
          v(C_BIT_MEM_STATUS_CLEAR_BUSY) := i_mem_clear_busy;
          v(C_BIT_MEM_STATUS_CLEAR_DONE) := clear_done_s;
        when C_OFF_DISP_CTRL   => v(1) := disp_tv; v(2) := disp_pal; v(3) := disp_auto; v(4) := disp_ext_vsync;
        when C_OFF_DISP_STATUS => v(0) := i_disp_busy;
        when C_OFF_VSYNC_COUNT => v := i_vsync_cnt;
        when C_OFF_CORE_STATUS => v(15 downto 0) := i_core_flags; v(16) := i_core_idle; v(31) := i_core_present;
        when C_OFF_MEM_ACCESS  => v := i_cnt_access;
        when C_OFF_MEM_MISS    => v := i_cnt_miss;
        when C_OFF_MEM_WB      => v := i_cnt_wb;
        when C_OFF_MEM_FILL    => v := i_cnt_fill;
        when C_OFF_VU1_RUNS    => v := i_vu_runs;
        when C_OFF_VU1_PAIRS   => v := i_vu_pairs;
        when C_OFF_VU1_UNSUP   => v := i_vu_unsup;
        when C_OFF_VU1_ACT     => v := i_vu_act;
        when C_OFF_VU1_BOTH    => v := i_vu_both;
        when C_OFF_VU1_XSTALL  => v := i_vu_xstall;
        when C_OFF_VU1_RUN     => v := i_vu_run;
        when C_OFF_VU1_STARVE  => v := i_vu_starve;
        when C_OFF_VU1_SPILL   => v := i_vu_spill;
        when C_OFF_IRQ_ENABLE  => v(2 downto 0) := irq_en;
        when C_OFF_IRQ_STATUS  =>
          v(0) := irq_done_s; v(1) := i_gif_idle; v(2) := irq_drop_s; v(3) := gs_pending;
        when others => null;
      end case;
    end if;
    rd_mux <= v;
  end process;

  -- AXI handshake
  s_axi_awready <= not aw_got and not bvalid;
  s_axi_wready  <= not w_got and not bvalid;
  s_axi_bvalid  <= bvalid;
  s_axi_bresp   <= "00";
  s_axi_arready <= '1' when rvalid = '0' and perf_wait = 0 else '0';
  o_perf_sel    <= perf_sel;
  s_axi_rvalid  <= rvalid;
  s_axi_rresp   <= "00";
  s_axi_rdata   <= rdata;

  process (clk)
    variable off  : natural;
    variable i    : integer;
    variable lo   : std_logic_vector(31 downto 0);
    variable nv   : std_logic_vector(31 downto 0);
    variable wr   : boolean;
    variable evs  : std_logic_vector(4 downto 0);
    variable clr  : std_logic_vector(4 downto 0);
    variable sw   : std_logic_vector(63 downto 0);
    variable fl   : std_logic;
    variable st   : std_logic;
    variable roff : natural;
  begin
    if rising_edge(clk) then
      mem_flush   <= '0';
      mem_err_clr <= '0';
      disp_start  <= '0';
      gs_reset    <= '0';
      mem_clear   <= '0';
      gif_unp_rst <= '0';

      -- AXI read. PERF_CORE: store the counter number, capture i_perf 2 clocks later.
      roff := to_integer(unsigned(ar_addr(11 downto 2))) * 4;
      if rvalid = '1' and s_axi_rready = '1' then
        rvalid <= '0';
      elsif perf_wait /= 0 then
        if perf_wait = 1 then
          rdata  <= std_logic_vector(i_perf);
          rvalid <= '1';
        end if;
        perf_wait <= perf_wait - 1;
      elsif rvalid = '0' and s_axi_arvalid = '1' then
        if roff >= C_OFF_PERF_CORE and roff < C_OFF_PERF_CORE + 64 then
          perf_sel  <= ar_addr(5 downto 2);
          perf_wait <= 2;
        else
          rdata  <= rd_mux;
          rvalid <= '1';
        end if;
      end if;

      -- AXI write: capture AW and W
      if bvalid = '1' then
        if s_axi_bready = '1' then
          bvalid <= '0';
        end if;
      else
        if aw_got = '0' and s_axi_awvalid = '1' then
          aw_got  <= '1';
          aw_addr <= std_logic_vector(resize(unsigned(s_axi_awaddr), 12));
          -- the decode of the privileged register is a register value (not in the path to pr)
          aw_pi   <= priv_idx(to_integer(shift_right(resize(unsigned(s_axi_awaddr), 12), 2)) * 4);
          aw_plo  <= false;
          for k in 0 to N_PRIV - 1 loop
            if to_integer(shift_right(resize(unsigned(s_axi_awaddr), 12), 2)) * 4 = PRIV_OFF(k) then
              aw_plo <= true;
            end if;
          end loop;
        end if;
        if w_got = '0' and s_axi_wvalid = '1' then
          w_got  <= '1';
          w_data <= s_axi_wdata;
          w_strb <= s_axi_wstrb;
        end if;
      end if;

      -- event bits, clear requests (software write)
      evs := i_ev_edwint & i_ev_vsint & i_ev_hsint & i_ev_finish & i_ev_signal;
      clr := (others => '0');
      st  := '0';
      fl  := '0';

      if aw_got = '1' and w_got = '1' and bvalid = '0' then
        aw_got <= '0';
        w_got  <= '0';
        bvalid <= '1';
        off := to_integer(unsigned(aw_addr(11 downto 2))) * 4;
        i   := aw_pi;
        if i >= 0 then
          if aw_plo then
            lo := pr(i)(31 downto 0);
            nv := strobe(lo, w_data, w_strb);
            if i = I_CSR then
              for b in 0 to 4 loop
                if w_strb(0) = '1' and w_data(b) = '1' then clr(b) := '1'; end if;
              end loop;
              if w_strb(1) = '1' and w_data(9) = '1' then
                gs_reset <= '1';
                clr := (others => '1');
              end if;
            else
              pr(i)(31 downto 0) <= nv;
            end if;
          else
            if i /= I_CSR then
              pr(i)(63 downto 32) <= strobe(pr(i)(63 downto 32), w_data, w_strb);
            end if;
          end if;
        else
          case off is
            when C_OFF_GIF_CTRL =>
              if w_strb(0) = '1' then gif_enable <= w_data(0); end if;
              if w_strb(0) = '1' and w_data(C_BIT_GIF_CTRL_UNPACK_RESET) = '1' then gif_unp_rst <= '1'; end if;
            when C_OFF_GIF_BASE   => gif_base   <= ptr_mask(strobe(gif_base, w_data, w_strb));
            when C_OFF_GIF_SIZE   => gif_size   <= ptr_mask(strobe(gif_size, w_data, w_strb));
            when C_OFF_GIF_WR_PTR => gif_wr_ptr <= ptr_mask(strobe(gif_wr_ptr, w_data, w_strb));
            when C_OFF_FB_BASE0   => fb_base0   <= strobe(fb_base0, w_data, w_strb);
            when C_OFF_FB_BASE1   => fb_base1   <= strobe(fb_base1, w_data, w_strb);
            when C_OFF_MEM_CTRL =>
              if w_strb(0) = '1' and w_data(0) = '1' then mem_flush <= '1'; end if;
              if w_strb(0) = '1' and w_data(C_BIT_MEM_CTRL_CLEAR) = '1' then mem_clear <= '1'; end if;
            when C_OFF_MEM_STATUS =>
              if w_strb(0) = '1' and w_data(1) = '1' then mem_err_clr <= '1'; end if;
              if w_strb(0) = '1' and w_data(2) = '1' then flush_done_s <= '0'; end if;
              if w_strb(0) = '1' and w_data(C_BIT_MEM_STATUS_CLEAR_DONE) = '1' then clear_done_s <= '0'; end if;
            when C_OFF_DISP_CTRL =>
              if w_strb(0) = '1' then
                disp_tv    <= w_data(1);
                disp_pal   <= w_data(2);
                disp_auto  <= w_data(3);
                disp_ext_vsync <= w_data(4);
                if w_data(0) = '1' then st := '1'; end if;
              end if;
            when C_OFF_IRQ_ENABLE =>
              if w_strb(0) = '1' then irq_en <= w_data(2 downto 0); end if;
            when C_OFF_IRQ_STATUS =>
              if w_strb(0) = '1' then
                if w_data(0) = '1' then irq_done_s <= '0'; end if;
                if w_data(2) = '1' then irq_drop_s <= '0'; end if;
              end if;
            when others => null;
          end case;
        end if;
      end if;

      -- CSR events: set has priority over clear
      csr_ev <= (csr_ev and not clr) or evs;

      -- sticky bits: set has priority
      if i_fb_frame_done = '1' then irq_done_s <= '1'; end if;
      if i_fb_frame_drop = '1' then irq_drop_s <= '1'; end if;
      if i_mem_flush_done = '1' then flush_done_s <= '1'; end if;
      if i_mem_clear_done = '1' then clear_done_s <= '1'; end if;

      -- display start
      if st = '1' or (disp_auto = '1' and i_vsync = '1') then
        disp_start <= '1';
      end if;

      -- SIGLBLID: inputs have priority over software
      if i_sig_we(0) = '1' then
        pr(I_SIG)(31 downto 0) <= (pr(I_SIG)(31 downto 0) and not i_sig_mask) or (i_sig_data and i_sig_mask);
      end if;
      if i_sig_we(1) = '1' then
        pr(I_SIG)(63 downto 32) <= (pr(I_SIG)(63 downto 32) and not i_sig_mask) or (i_sig_data and i_sig_mask);
      end if;

      -- interrupt
      irq <= gs_pending or (irq_done_s and irq_en(0)) or (i_gif_idle and irq_en(1)) or
             (irq_drop_s and irq_en(2));

      if rst = '1' then
        pr          <= PRIV_RESET;
        csr_ev      <= (others => '0');
        gif_enable  <= '0';
        gif_base    <= (others => '0');
        gif_size    <= (others => '0');
        gif_wr_ptr  <= (others => '0');
        fb_base0    <= (others => '0');
        fb_base1    <= (others => '0');
        flush_done_s <= '0';
        disp_tv     <= '0';
        disp_pal    <= '0';
        disp_auto   <= '0';
        disp_ext_vsync <= '0';
        irq_en      <= (others => '0');
        irq_done_s  <= '0';
        irq_drop_s  <= '0';
        clear_done_s <= '0';
        mem_clear   <= '0';
        gif_unp_rst <= '0';
        mem_flush   <= '0';
        mem_err_clr <= '0';
        disp_start  <= '0';
        gs_reset    <= '0';
        irq         <= '0';
        aw_got      <= '0';
        w_got       <= '0';
        bvalid      <= '0';
        rvalid      <= '0';
        perf_wait   <= 0;
        perf_sel    <= (others => '0');
      end if;
    end if;
  end process;

  o_gif_enable <= gif_enable;
  o_gif_base   <= gif_base(C_PTR_W - 1 downto 0);
  o_gif_size   <= gif_size(C_PTR_W - 1 downto 0);
  o_gif_wr_ptr <= gif_wr_ptr(C_PTR_W - 1 downto 0);
  o_fb_base0   <= fb_base0;
  o_fb_base1   <= fb_base1;
  o_mem_flush  <= mem_flush;
  o_mem_err_clr <= mem_err_clr;
  o_mem_clear  <= mem_clear;
  o_gif_unpack_reset <= gif_unp_rst;
  o_disp_start <= disp_start;
  o_disp_tv    <= disp_tv;
  o_disp_pal   <= disp_pal;
  o_disp_ext_vsync <= disp_ext_vsync;
  o_gs_reset   <= gs_reset;
  o_pmode      <= pr(0);
  o_smode1     <= pr(1);
  o_smode2     <= pr(2);
  o_srfsh      <= pr(3);
  o_synch1     <= pr(4);
  o_synch2     <= pr(5);
  o_syncv      <= pr(6);
  o_dispfb1    <= pr(7);
  o_display1   <= pr(8);
  o_dispfb2    <= pr(9);
  o_display2   <= pr(10);
  o_extbuf     <= pr(11);
  o_extdata    <= pr(12);
  o_extwrite   <= pr(13);
  o_bgcolor    <= pr(14);
  o_csr        <= x"00000000" & csr_val;
  o_imr        <= pr(I_IMR);
  o_busdir     <= pr(17);
  o_siglblid   <= pr(I_SIG);
  o_irq        <= irq;

end architecture rtl;
