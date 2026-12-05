-------------------------------------------------------------------------------
-- Title      : GS local memory interface: cache and AXI4 master (PLAN M5)
-- File       : gs_mem.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- The 4 MiB local memory of the GS is in the DDR4 of the ZynqMP. This unit gives
-- the pixel units a word port with a cache. The cache reads and writes the DDR
-- through an AXI4 master port.
--
-- Cache organisation:
--   Line: 256 bytes (64 words). This is one GS block.
--   Ways: 4. Sets: 2**SET_BITS (default 64). Size: 64 KiB with the default.
--   Policy: write-back, write-allocate, pseudo LRU (tree) in each set.
--   Index: the low bits of the line number. A hash adds bit 6 and bit 7 of the
--   line number to the index bits 1 and 3. A GS page has 32 lines. Thus
--   neighbour pages go to different sets and a row of pages does not collide.
--   The tag is the full line number (14 bits). Tag, valid, dirty and LRU bits
--   are in flip-flops. The data is in one RAM for each way (128 bits wide).
--   The RAM is inferred from plain VHDL. It has one read port and one write port.
--   A write of the client does a read-modify-write of one word in one clock.
--   Thus the RAM needs a write enable for each 32-bit lane only.
--
-- Write without fetch (write-validate):
--   Each line has a valid mask with one bit for each 32-bit word. The mask is in
--   one RAM for each way (64 bits wide, one entry for each set). A write miss
--   with a full word (all byte enables and all nibble enables) takes a line
--   without a read of the DDR. The mask of the new line is empty, then the
--   write sets one bit. A read of a word with a mask bit of '0', or a partial
--   write to such a word, reads the line from the DDR. Then the unit writes
--   only the words with a mask bit of '0' into the RAM (merge). The old data of
--   the valid words stays. A fill after a read miss makes all mask bits '1'.
--   The write-back of a partly valid line sets the AXI write strobes of the
--   words with a mask bit of '1' only. The DDR keeps the other words.
--
-- Victim buffer: one line (16 beats, 256 bytes) and its mask.
--   A miss with a dirty victim copies the victim line from the cache RAM into
--   the victim buffer (16 clocks, the client waits). A background engine writes
--   the buffer to the DDR (AW, W, B). AW and W are independent: the W beats do
--   not wait for AWREADY (AXI4 A3.3.1). A W beat goes out when the copy has put
--   it into the buffer. The engine waits for the B response after the AW
--   handshake and the last W beat. The read of the new line (AR, R) starts
--   with the copy and does not wait for the B response. The fill reads a beat
--   only after the copy has read the same beat of the old line. Hits continue
--   while the buffer is written. The unit starts a read of a line (fill or
--   merge) only if the buffer is free or holds another line. Thus a read of a
--   line in the buffer waits for the B response and then sees the new data.
--   A second dirty victim waits until the buffer is free.
--
-- AXI4 master: 128-bit data, one burst for each line.
--   Burst: INCR, 16 beats, size 16 bytes, address aligned to 256 bytes.
--   An aligned burst of 256 bytes never crosses a 4 KiB boundary.
--   One read burst and one write burst can be active at the same time.
--   The unit uses no ID, no lock and no QoS. The wrapper ties these signals.
--   Suggested port on the board: HP0 (S_AXI_HP0_FPD) with a cache-coherent
--   setting only if the CPU reads the memory (see the report).
--   The error flag o_axi_err is sticky. It is set by a response other than OKAY.
--   A pulse on i_err_clr clears it. A response other than OKAY in the same clock
--   as the clear pulse wins: o_axi_err stays 1. A reset also clears the flag.
--   The port i_err_clr has the default value '0'. A unit that does not use it
--   can leave it open.
--
-- Client port (valid/ready):
--   i_valid, o_ready: the client gives a request. The unit takes it at the
--   clock edge where both are '1'. o_ready is a register. It does not depend on
--   the tag compare. A skid buffer of one request holds a request that comes
--   while a miss is active. Then o_ready is '0' until the buffer is empty.
--   o_ready is also '0' from the clock after a flush request to the flush done.
--   i_we: '1' write, '0' read. i_addr: word address (byte address / 4).
--   i_wdata: write data. i_be: one enable bit for each byte.
--   i_nmask: one enable bit for each nibble. A nibble is written only if its
--   byte enable and its nibble enable are '1'. Use x"FF" if not needed.
--   A read gives o_rvalid with o_rdata in the order of the requests.
--   A write gives no response. A read after a write sees the new data.
-- Latency: a read hit gives o_rvalid 2 clocks after the clock edge of the
--   request. Throughput: one hit in each clock (read or write).
--   A miss with a clean victim costs the AXI read of 16 beats plus about 9 clocks.
--   A miss with a dirty victim costs the copy of 16 clocks, but the copy
--   and the read overlap. A write miss with a full word costs no AXI read.
--
-- Timing structure (the logic between two registers is short):
--   The tag compare is one clock before stage 1. The lookup registers (lk_thit, lk_way,
--   lk_set) hold its result. In the state IDLE the compare is for the next request.
--   In the other states it is for stage 1 again (the tags change only there).
--   The select signals of the forwards (fm1, fm2, fe1, fe2) also come one clock before.
--   The hit result drives only a few flags. All other registers of a hit take their
--   value in each clock. A hit updates the pseudo LRU and the dirty bit one clock later.
--   A miss uses two clocks (MISS_W, MISS_S) before the write-back and the fill start.
--   In MISS_W the lookup registers and the mask RAM read stage 1 again, and the unit
--   chooses the victim. In MISS_S the unit sets up the write-back and the fill.
--   The flush scan uses two clocks for each line.
--
-- Flush: a pulse on i_flush writes all dirty lines to the DDR. o_flush_done
--   is a pulse after the last B response. The unit takes no new request from the
--   flush request to the pulse. A request that the unit took before is done
--   first. Use the flush before the display or the host reads the memory.
--   The cache keeps the lines (they are clean after the flush).
--
-- Counters (32 bits, count from the reset): o_cnt_access (requests taken),
--   o_cnt_miss (requests that had a miss, also a write miss without a read),
--   o_cnt_wb (lines written back), o_cnt_fill (lines read).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_mem is
  generic (
    SET_BITS : natural range 4 to 8 := 6;                         -- 2**SET_BITS sets
    C_BASE   : std_logic_vector(31 downto 0) := x"00000000"       -- AXI address of the memory
  );
  port (
    clk            : in  std_logic;
    rst            : in  std_logic;                               -- synchronous reset
    -- client port
    i_valid        : in  std_logic;
    o_ready        : out std_logic;
    i_we           : in  std_logic;
    i_addr         : in  std_logic_vector(19 downto 0);
    i_wdata        : in  std_logic_vector(31 downto 0);
    i_be           : in  std_logic_vector(3 downto 0);
    i_nmask        : in  std_logic_vector(7 downto 0);
    o_rvalid       : out std_logic;
    o_rdata        : out std_logic_vector(31 downto 0);
    -- control
    i_flush        : in  std_logic;
    o_flush_done   : out std_logic;
    o_idle         : out std_logic;
    o_axi_err      : out std_logic;
    i_err_clr      : in  std_logic := '0';                        -- one clock pulse clears o_axi_err
    o_cnt_access   : out std_logic_vector(31 downto 0);
    o_cnt_miss     : out std_logic_vector(31 downto 0);
    o_cnt_wb       : out std_logic_vector(31 downto 0);
    o_cnt_fill     : out std_logic_vector(31 downto 0);
    -- AXI4 master: read address
    o_axi_araddr   : out std_logic_vector(31 downto 0);
    o_axi_arlen    : out std_logic_vector(7 downto 0);
    o_axi_arsize   : out std_logic_vector(2 downto 0);
    o_axi_arburst  : out std_logic_vector(1 downto 0);
    o_axi_arvalid  : out std_logic;
    i_axi_arready  : in  std_logic;
    -- AXI4 master: read data
    i_axi_rdata    : in  std_logic_vector(127 downto 0);
    i_axi_rresp    : in  std_logic_vector(1 downto 0);
    i_axi_rlast    : in  std_logic;
    i_axi_rvalid   : in  std_logic;
    o_axi_rready   : out std_logic;
    -- AXI4 master: write address
    o_axi_awaddr   : out std_logic_vector(31 downto 0);
    o_axi_awlen    : out std_logic_vector(7 downto 0);
    o_axi_awsize   : out std_logic_vector(2 downto 0);
    o_axi_awburst  : out std_logic_vector(1 downto 0);
    o_axi_awvalid  : out std_logic;
    i_axi_awready  : in  std_logic;
    -- AXI4 master: write data
    o_axi_wdata    : out std_logic_vector(127 downto 0);
    o_axi_wstrb    : out std_logic_vector(15 downto 0);
    o_axi_wlast    : out std_logic;
    o_axi_wvalid   : out std_logic;
    i_axi_wready   : in  std_logic;
    -- AXI4 master: write response
    i_axi_bresp    : in  std_logic_vector(1 downto 0);
    i_axi_bvalid   : in  std_logic;
    o_axi_bready   : out std_logic
  );
end entity gs_mem;

architecture rtl of gs_mem is

  constant WAYS  : natural := 4;
  constant SETS  : natural := 2 ** SET_BITS;
  constant LINES : natural := WAYS * SETS;
  constant BEATS : natural := 16;                                 -- 16 beats of 16 bytes

  type state_t is (IDLE, MISS_W, MISS_S, VBW, CPY, RF_AR, RF_R, ALLOC, REREAD, FL_SCAN);
  type wb_t is (W_IDLE, W_W, W_B);
  type kind_t is (K_FILL, K_MERGE, K_ALLOC, K_FLUSH);
  signal state : state_t := IDLE;

  type tag_arr_t is array (0 to LINES - 1) of unsigned(13 downto 0);
  signal tags  : tag_arr_t := (others => (others => '0'));
  signal valid : std_logic_vector(0 to LINES - 1) := (others => '0');
  signal dirty : std_logic_vector(0 to LINES - 1) := (others => '0');
  type plru_arr_t is array (0 to SETS - 1) of std_logic_vector(2 downto 0);
  signal plru  : plru_arr_t := (others => (others => '0'));

  -- data RAM, one for each way
  type ram_t is array (0 to SETS * BEATS - 1) of std_logic_vector(127 downto 0);
  type ram_q_t is array (0 to WAYS - 1) of std_logic_vector(127 downto 0);
  type lane_we_t is array (0 to WAYS - 1) of std_logic_vector(3 downto 0);
  signal ram_q   : ram_q_t := (others => (others => '0'));
  signal ram_we  : lane_we_t;
  signal ram_wa  : natural range 0 to SETS * BEATS - 1;
  signal ram_wd  : std_logic_vector(127 downto 0);
  signal ram_ra  : natural range 0 to SETS * BEATS - 1;
  signal ram_re  : std_logic;

  -- word valid mask of each line (one bit for each 32-bit word), one RAM for each way
  type msk_ram_t is array (0 to SETS - 1) of std_logic_vector(63 downto 0);
  type msk_arr_t is array (0 to WAYS - 1) of std_logic_vector(63 downto 0);
  signal msk_q   : msk_arr_t := (others => (others => '0'));
  signal c_cm    : msk_arr_t;                                     -- mask with forward
  signal msk_we  : std_logic_vector(WAYS - 1 downto 0);
  signal msk_wa  : natural range 0 to SETS - 1;
  signal msk_wd  : std_logic_vector(63 downto 0);
  signal msk_ra  : natural range 0 to SETS - 1;
  signal mf_valid : std_logic := '0';                             -- forward of the last mask write
  signal mf_way   : natural range 0 to WAYS - 1 := 0;
  signal mf_set   : natural range 0 to SETS - 1 := 0;
  signal mf_data  : std_logic_vector(63 downto 0) := (others => '0');
  signal mf2_data  : std_logic_vector(63 downto 0) := (others => '0');   -- the mask write one clock before
  -- Select of the mask forward for each way. The lookup stage computes it one clock before.
  signal fm1       : std_logic_vector(WAYS - 1 downto 0) := (others => '0');   -- take mf_data
  signal fm2       : std_logic_vector(WAYS - 1 downto 0) := (others => '0');   -- take mf2_data
  signal n_fm1     : std_logic_vector(WAYS - 1 downto 0);
  signal n_fm2     : std_logic_vector(WAYS - 1 downto 0);
  signal kind     : kind_t := K_FILL;
  signal ev_mask  : std_logic_vector(63 downto 0) := (others => '0');
  signal fill_mask : std_logic_vector(63 downto 0) := (others => '0');
  signal fl_rdy   : std_logic := '0';
  signal fl_dq    : std_logic := '0';                             -- the line of fl_cnt is valid and dirty
  signal c_thit   : std_logic;
  signal c_full   : std_logic;
  signal c_nmsk   : std_logic_vector(63 downto 0);

  -- stage 1: the request that the unit resolves
  signal s1_valid  : std_logic := '0';
  signal s1_we     : std_logic := '0';
  signal s1_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal s1_wdata  : std_logic_vector(31 downto 0) := (others => '0');
  signal s1_be     : std_logic_vector(3 downto 0) := (others => '0');
  signal s1_nmask  : std_logic_vector(7 downto 0) := (others => '0');
  signal s1_missed : std_logic := '0';

  -- skid buffer: the request that the unit took while stage 1 was busy
  signal in_rdy    : std_logic := '0';
  signal sk_valid  : std_logic := '0';
  signal sk_we     : std_logic := '0';
  signal sk_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal sk_wdata  : std_logic_vector(31 downto 0) := (others => '0');
  signal sk_be     : std_logic_vector(3 downto 0) := (others => '0');
  signal sk_nmask  : std_logic_vector(7 downto 0) := (others => '0');
  signal flushing  : std_logic := '0';

  -- forward of the last write (the RAM read of the next request was before it)
  signal fwd_valid : std_logic := '0';
  signal fwd_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal fwd_data  : std_logic_vector(31 downto 0) := (others => '0');
  signal fwd2_data  : std_logic_vector(31 downto 0) := (others => '0');   -- the write one clock before
  -- Select of the data forward. The lookup stage computes it one clock before.
  signal fe1        : std_logic := '0';                           -- take fwd_data
  signal fe2        : std_logic := '0';                           -- take fwd2_data
  signal n_fe1      : std_logic;
  signal n_fe2      : std_logic;

  -- lookup registers: the tag compare of the request of stage 1, done one clock before
  signal lk_thit   : std_logic := '0';
  signal lk_way    : natural range 0 to WAYS - 1 := 0;
  signal lk_set    : natural range 0 to SETS - 1 := 0;
  signal n_thit    : std_logic;
  signal n_way     : natural range 0 to WAYS - 1;
  signal n_set     : natural range 0 to SETS - 1;
  signal hq_valid  : std_logic := '0';                            -- a hit one clock before: update the pseudo LRU

  -- combinational results of stage 1
  signal c_hit    : std_logic;
  signal c_way    : natural range 0 to WAYS - 1;
  signal c_set    : natural range 0 to SETS - 1;
  signal c_old    : std_logic_vector(31 downto 0);
  signal c_merged : std_logic_vector(31 downto 0);
  signal c_ready  : std_logic;
  signal c_take   : std_logic;
  signal c_done   : std_logic;
  -- c_take drives the clock enables of about 65 registers. The synthesis makes copies of its driver.
  attribute max_fanout : integer;
  attribute max_fanout of c_take : signal is 20;

  -- write back and fill
  signal ev_la      : unsigned(13 downto 0);
  signal ev_way     : natural range 0 to WAYS - 1 := 0;
  signal ev_set     : natural range 0 to SETS - 1 := 0;
  -- victim buffer: one line, copied from the cache RAM, then written back in the background
  type vb_data_t is array (0 to BEATS - 1) of std_logic_vector(127 downto 0);
  signal vb_data    : vb_data_t := (others => (others => '0'));
  signal vb_mask    : std_logic_vector(63 downto 0) := (others => '0');
  signal vb_la      : unsigned(13 downto 0) := (others => '0');
  signal vb_busy    : std_logic := '0';
  signal wb_st      : wb_t := W_IDLE;
  signal vb_wk      : natural range 0 to BEATS - 1 := 0;
  signal cp_k       : natural range 0 to BEATS := BEATS;           -- RAM reads issued
  signal cp_st      : natural range 0 to BEATS := BEATS;           -- beats in the buffer
  signal need_copy  : std_logic := '0';
  signal wv         : std_logic;
  signal c_rrdy     : std_logic;
  signal fill_la    : unsigned(13 downto 0);
  signal fill_way   : natural range 0 to WAYS - 1 := 0;
  signal fill_set   : natural range 0 to SETS - 1 := 0;
  signal fill_k     : natural range 0 to BEATS - 1 := 0;
  signal fl_cnt     : natural range 0 to LINES := 0;
  signal flush_pend : std_logic := '0';

  signal r_arvalid : std_logic := '0';
  signal r_araddr  : std_logic_vector(31 downto 0) := (others => '0');
  signal r_awvalid : std_logic := '0';
  signal r_awaddr  : std_logic_vector(31 downto 0) := (others => '0');
  signal r_err     : std_logic := '0';

  signal cnt_access : unsigned(31 downto 0) := (others => '0');
  signal cnt_miss   : unsigned(31 downto 0) := (others => '0');
  signal cnt_wb     : unsigned(31 downto 0) := (others => '0');
  signal cnt_fill   : unsigned(31 downto 0) := (others => '0');

  -- set index of a line number (with the page hash)
  function set_of(la : unsigned(13 downto 0)) return natural is
    variable h : unsigned(SET_BITS - 1 downto 0) := la(SET_BITS - 1 downto 0);
  begin
    h(1) := h(1) xor la(6);
    h(3) := h(3) xor la(7);
    return to_integer(h);
  end function;

  function byte_addr(base : std_logic_vector(31 downto 0); la : unsigned(13 downto 0))
    return std_logic_vector is
    variable r : unsigned(31 downto 0);
  begin
    r := unsigned(base) + shift_left(resize(la, 32), 8);
    return std_logic_vector(r);
  end function;

  -- pseudo LRU: update after an access of way w, and choice of the victim
  function plru_update(p : std_logic_vector(2 downto 0); w : natural) return std_logic_vector is
    variable r : std_logic_vector(2 downto 0) := p;
  begin
    if w < 2 then
      r(0) := '1';
      if w = 0 then r(1) := '1'; else r(1) := '0'; end if;
    else
      r(0) := '0';
      if w = 2 then r(2) := '1'; else r(2) := '0'; end if;
    end if;
    return r;
  end function;

  function plru_victim(p : std_logic_vector(2 downto 0)) return natural is
  begin
    if p(0) = '0' then
      if p(1) = '1' then return 1; end if;
      return 0;
    else
      if p(2) = '1' then return 3; end if;
      return 2;
    end if;
  end function;

begin

  assert SET_BITS >= 4 report "gs_mem: SET_BITS must be 4 or more" severity failure;

  ---------------------------------------------------------------------------
  -- data RAMs (inferred): one write port with lane enables, one read port
  ---------------------------------------------------------------------------
  g_ram : for w in 0 to WAYS - 1 generate
    p_ram : process (clk)
      variable mem : ram_t;
    begin
      if rising_edge(clk) then
        if ram_re = '1' then
          ram_q(w) <= mem(ram_ra);
        end if;
        for l in 0 to 3 loop
          if ram_we(w)(l) = '1' then
            mem(ram_wa)(32 * l + 31 downto 32 * l) := ram_wd(32 * l + 31 downto 32 * l);
          end if;
        end loop;
      end if;
    end process;
  end generate;

  g_msk : for w in 0 to WAYS - 1 generate
    p_msk : process (clk)
      variable mem : msk_ram_t := (others => (others => '0'));
    begin
      if rising_edge(clk) then
        msk_q(w) <= mem(msk_ra);
        if msk_we(w) = '1' then
          mem(msk_wa) := msk_wd;
        end if;
      end if;
    end process;
  end generate;

  ---------------------------------------------------------------------------
  -- stage 1: hit decision, merge of a write, RAM ports
  ---------------------------------------------------------------------------
  p_comb : process (all)
    variable la      : unsigned(13 downto 0);
    variable set     : natural range 0 to SETS - 1;
    variable s1_set  : natural range 0 to SETS - 1;
    variable hitv    : std_logic_vector(WAYS - 1 downto 0);
    variable way     : natural range 0 to WAYS - 1;
    variable lk_addr : std_logic_vector(19 downto 0);
    variable lk_la   : unsigned(13 downto 0);
    variable lk_s    : natural range 0 to SETS - 1;
    variable lk_way_v : natural range 0 to WAYS - 1;
    variable lane    : natural range 0 to 3;
    variable beat    : natural range 0 to BEATS - 1;
    variable old     : std_logic_vector(31 downto 0);
    variable ne      : std_logic_vector(7 downto 0);
    variable mrg     : std_logic_vector(31 downto 0);
    variable hit     : std_logic;
    variable ready   : std_logic;
    variable take    : std_logic;
    variable in_la   : unsigned(13 downto 0);
    variable ra      : natural range 0 to SETS * BEATS - 1;
    variable st_idle : std_logic;
    variable src_addr : std_logic_vector(19 downto 0);
    variable cmv     : msk_arr_t;
    variable widx    : natural range 0 to 63;
    variable full    : std_logic;
    variable thit    : std_logic;
    variable wok     : std_logic;
    variable nmsk    : std_logic_vector(63 downto 0);
  begin
    if state = IDLE then st_idle := '1'; else st_idle := '0'; end if;
    la     := unsigned(s1_addr(19 downto 6));
    s1_set := set_of(la);
    -- the result of the tag compare of stage 1 comes from the lookup registers
    set  := lk_set;
    way  := lk_way;
    thit := lk_thit;
    if sk_valid = '1' then
      src_addr := sk_addr;
    else
      src_addr := i_addr;
    end if;
    -- Tag compare for the next clock. In the state IDLE it is for the next request (skid
    -- buffer or client). In the other states it is for stage 1 again. The tags change only
    -- in the other states. Thus the result is right when the state IDLE returns.
    if st_idle = '1' then
      lk_addr := src_addr;
    else
      lk_addr := s1_addr;
    end if;
    lk_la := unsigned(lk_addr(19 downto 6));
    lk_s  := set_of(lk_la);
    hitv  := (others => '0');
    for w in 0 to WAYS - 1 loop
      if valid(w * SETS + lk_s) = '1' and tags(w * SETS + lk_s) = lk_la then
        hitv(w) := '1';
      end if;
    end loop;
    lk_way_v := 0;
    for w in 0 to WAYS - 1 loop
      if hitv(w) = '1' then
        lk_way_v := w;
      end if;
    end loop;
    n_thit <= hitv(0) or hitv(1) or hitv(2) or hitv(3);
    n_way  <= lk_way_v;
    n_set  <= lk_s;
    -- word valid masks with the forward of the last write
    for w in 0 to WAYS - 1 loop
      cmv(w) := msk_q(w);
      if fm2(w) = '1' then
        cmv(w) := mf2_data;
      end if;
      if fm1(w) = '1' then
        cmv(w) := mf_data;
      end if;
    end loop;
    widx := to_integer(unsigned(s1_addr(5 downto 0)));
    wok  := cmv(way)(widx);
    if s1_be = "1111" and s1_nmask = x"FF" then full := '1'; else full := '0'; end if;
    -- a hit needs a valid word, a full-word write needs only the line
    hit := s1_valid and st_idle and thit and (wok or (s1_we and full));
    -- Forward selects for the request of the next clock (the request of the lookup address).
    -- fm2 and fe2: the hit of the clock before. fm1 and fe1: the hit of this clock.
    for w in 0 to WAYS - 1 loop
      if mf_valid = '1' and mf_way = w and mf_set = lk_s then
        n_fm2(w) <= '1';
      else
        n_fm2(w) <= '0';
      end if;
      if hit = '1' and s1_we = '1' and way = w and set = lk_s then
        n_fm1(w) <= '1';
      else
        n_fm1(w) <= '0';
      end if;
    end loop;
    if fwd_valid = '1' and fwd_addr = lk_addr then n_fe2 <= '1'; else n_fe2 <= '0'; end if;
    if hit = '1' and s1_we = '1' and s1_addr = lk_addr then n_fe1 <= '1'; else n_fe1 <= '0'; end if;
    nmsk := cmv(way);
    nmsk(widx) := '1';
    lane := to_integer(unsigned(s1_addr(1 downto 0)));
    beat := to_integer(unsigned(s1_addr(5 downto 2)));
    old  := ram_q(way)(32 * lane + 31 downto 32 * lane);
    if fe2 = '1' then
      old := fwd2_data;
    end if;
    if fe1 = '1' then
      old := fwd_data;
    end if;
    for i in 0 to 7 loop
      ne(i) := s1_be(i / 2) and s1_nmask(i);
    end loop;
    for i in 0 to 7 loop
      if ne(i) = '1' then
        mrg(4 * i + 3 downto 4 * i) := s1_wdata(4 * i + 3 downto 4 * i);
      else
        mrg(4 * i + 3 downto 4 * i) := old(4 * i + 3 downto 4 * i);
      end if;
    end loop;

    -- ready: stage 1 can take a new request (internal, o_ready is a register)
    ready := st_idle and (not s1_valid or hit);
    if sk_valid = '1' then
      take := ready;
    else
      take := i_valid and in_rdy and ready;
    end if;

    c_hit    <= hit;
    c_cm     <= cmv;
    c_thit   <= thit;
    c_full   <= full;
    c_nmsk   <= nmsk;
    c_way    <= way;
    c_set    <= set;
    c_old    <= old;
    c_merged <= mrg;
    c_ready  <= ready;
    c_take   <= take;
    c_done   <= hit;

    -- RAM read port. In the state IDLE the port reads the address of the next request
    -- (skid buffer or client). It does not wait for the hit result. A request that
    -- misses leaves the state IDLE. In the other states the port reads the address of
    -- stage 1 again, so the RAM data of stage 1 is right when the state IDLE returns.
    in_la := unsigned(src_addr(19 downto 6));
    if st_idle = '1' then
      ra := set_of(in_la) * BEATS + to_integer(unsigned(src_addr(5 downto 2)));
    else
      ra := s1_set * BEATS + beat;
    end if;
    ram_re <= '1';
    msk_ra <= s1_set;
    if st_idle = '1' then
      msk_ra <= set_of(in_la);
    end if;
    if state = FL_SCAN then
      msk_ra <= fl_cnt mod SETS;
    end if;
    if cp_k < BEATS then
      ra := ev_set * BEATS + cp_k;                                 -- copy of the victim line
    end if;
    ram_ra <= ra;

    -- RAM write port
    ram_we <= (others => (others => '0'));
    -- A write hit goes to the RAM one clock after the hit. The registers of the
    -- forward hold the write. Thus the hit result does not drive the RAM enable.
    ram_wa <= mf_set * BEATS + to_integer(unsigned(fwd_addr(5 downto 2)));
    ram_wd <= fwd_data & fwd_data & fwd_data & fwd_data;
    if fwd_valid = '1' then
      ram_we(mf_way)(to_integer(unsigned(fwd_addr(1 downto 0)))) <= '1';
    end if;
    msk_we <= (others => '0');
    msk_wa <= mf_set;
    msk_wd <= mf_data;
    if mf_valid = '1' then
      msk_we(mf_way) <= '1';
    end if;
    if state = RF_R then
      ram_wa <= fill_set * BEATS + fill_k;
      ram_wd <= i_axi_rdata;
      if i_axi_rvalid = '1' and c_rrdy = '1' then
        for l in 0 to 3 loop
          ram_we(fill_way)(l) <= not fill_mask(4 * fill_k + l);
        end loop;
        if fill_k = BEATS - 1 then
          msk_we(fill_way) <= '1';
          msk_wa <= fill_set;
          msk_wd <= (others => '1');
        end if;
      end if;
    elsif state = ALLOC then
      msk_we(ev_way) <= '1';
      msk_wa <= ev_set;
      msk_wd <= (others => '0');
    end if;
  end process;

  o_ready <= in_rdy;
  o_idle  <= '1' when state = IDLE and s1_valid = '0' and sk_valid = '0' and flush_pend = '0'
                      and flushing = '0' and vb_busy = '0' else '0';

  -- the fill reads a beat only after the copy has read the same beat of the old line
  c_rrdy <= '1' when state = RF_R and cp_k > fill_k else '0';
  wv     <= '1' when wb_st = W_W and vb_wk < cp_st else '0';

  -- AXI outputs
  o_axi_araddr  <= r_araddr;
  o_axi_arlen   <= std_logic_vector(to_unsigned(BEATS - 1, 8));
  o_axi_arsize  <= "100";                                         -- 16 bytes
  o_axi_arburst <= "01";                                          -- INCR
  o_axi_arvalid <= r_arvalid;
  o_axi_rready  <= c_rrdy;
  o_axi_awaddr  <= r_awaddr;
  o_axi_awlen   <= std_logic_vector(to_unsigned(BEATS - 1, 8));
  o_axi_awsize  <= "100";
  o_axi_awburst <= "01";
  o_axi_awvalid <= r_awvalid;
  o_axi_wdata   <= vb_data(vb_wk);
  g_strb : for j in 0 to 3 generate
    o_axi_wstrb(4 * j + 3 downto 4 * j) <= (others => vb_mask(4 * vb_wk + j));
  end generate;
  o_axi_wlast   <= '1' when vb_wk = BEATS - 1 else '0';
  o_axi_wvalid  <= wv;
  o_axi_bready  <= '1' when wb_st = W_B else '0';
  o_axi_err     <= r_err;
  o_cnt_access  <= std_logic_vector(cnt_access);
  o_cnt_miss    <= std_logic_vector(cnt_miss);
  o_cnt_wb      <= std_logic_vector(cnt_wb);
  o_cnt_fill    <= std_logic_vector(cnt_fill);

  ---------------------------------------------------------------------------
  -- control
  ---------------------------------------------------------------------------
  p_ctl : process (clk)
    variable v     : natural range 0 to WAYS - 1;
    variable l     : natural range 0 to LINES - 1;
    variable la    : unsigned(13 downto 0);
    variable set   : natural range 0 to SETS - 1;
    variable sk_nf : std_logic;
  begin
    if rising_edge(clk) then
      o_flush_done <= '0';
      -- error flag: a set of r_err below has priority over this clear in the same clock
      if i_err_clr = '1' then
        r_err <= '0';
      end if;
      -- The hit result drives only the valid flags. The other registers take their value in
      -- each clock, so the hit result has no fan-out to clock enables.
      o_rvalid     <= c_hit and not s1_we;
      o_rdata      <= c_old;
      fwd_valid    <= c_hit and s1_we;
      fwd_addr     <= s1_addr;
      fwd_data     <= c_merged;
      mf_valid     <= c_hit and s1_we;
      mf_way       <= c_way;
      mf_set       <= c_set;
      mf_data      <= c_nmsk;
      hq_valid     <= c_hit;
      lk_thit      <= n_thit;
      lk_way       <= n_way;
      lk_set       <= n_set;
      fm1          <= n_fm1;
      fm2          <= n_fm2;
      fe1          <= n_fe1;
      fe2          <= n_fe2;
      fwd2_data    <= fwd_data;
      mf2_data     <= mf_data;
      -- copy engine: the RAM read of beat k is at edge k, the store of the beat at edge k + 1
      if cp_k < BEATS then
        cp_k <= cp_k + 1;
      end if;
      if cp_st < cp_k then
        vb_data(cp_st) <= ram_q(ev_way);
        cp_st          <= cp_st + 1;
      end if;
      -- write-back engine: AW and W (beats that are in the buffer) in parallel, then B. The W beats do not
      -- wait for the AW handshake. A slave gives B only after the AW handshake and the last W beat.
      if i_axi_awready = '1' then
        r_awvalid <= '0';
      end if;
      case wb_st is
        when W_IDLE =>
          null;
        when W_W =>
          if wv = '1' and i_axi_wready = '1' then
            if vb_wk = BEATS - 1 then
              wb_st <= W_B;
            else
              vb_wk <= vb_wk + 1;
            end if;
          end if;
        when W_B =>
          if i_axi_bvalid = '1' then
            cnt_wb <= cnt_wb + 1;
            if i_axi_bresp /= "00" then
              r_err <= '1';
            end if;
            vb_busy <= '0';
            wb_st   <= W_IDLE;
          end if;
      end case;

      if i_flush = '1' then
        flush_pend <= '1';
        flushing   <= '1';
      end if;

      case state is
        when IDLE =>
          -- A hit of the clock before updates the pseudo LRU and the dirty bit of its line now.
          -- The state is IDLE in the clock after a hit. A miss starts two clocks after the
          -- last hit at the earliest, thus it sees both.
          if hq_valid = '1' then
            plru(mf_set) <= plru_update(plru(mf_set), mf_way);
          end if;
          if mf_valid = '1' then
            dirty(mf_way * SETS + mf_set) <= '1';
          end if;
          if s1_valid = '1' then
            if c_hit = '1' then
              -- the request is done (the registers above take the result)
              s1_valid <= '0';
            else
              -- miss: the lookup registers and the mask RAM read stage 1 again in the next clock
              state <= MISS_W;
            end if;
          elsif flush_pend = '1' and sk_valid = '0' then
            flush_pend <= '0';
            fl_cnt     <= 0;
            state      <= FL_SCAN;
          end if;

        when MISS_W =>
          if s1_missed = '0' then
            s1_missed <= '1';
            cnt_miss  <= cnt_miss + 1;
          end if;
          -- The victim of the set: the pseudo LRU and the valid bits are final in this clock.
          set := set_of(unsigned(s1_addr(19 downto 6)));
          v := plru_victim(plru(set));
          for w in WAYS - 1 downto 0 loop
            if valid(w * SETS + set) = '0' then
              v := w;
            end if;
          end loop;
          fill_way <= v;
          ev_way   <= v;
          state    <= MISS_S;

        when MISS_S =>
          -- miss: set up the write-back of the victim and the fill (the lookup registers and
          -- the mask RAM now have the data of stage 1)
          la  := unsigned(s1_addr(19 downto 6));
          set := c_set;
          fill_la  <= la;
          fill_set <= set;
          ev_set   <= set;
          need_copy <= '0';
          if c_thit = '1' then
            -- the line is there but the word is not valid: read the line, keep the valid words
            kind      <= K_MERGE;
            fill_way  <= c_way;
            fill_mask <= c_cm(c_way);
            state     <= VBW;
          else
            -- the victim is in ev_way (from the state MISS_W)
            l := ev_way * SETS + set;
            fill_mask <= (others => '0');
            if s1_we = '1' and c_full = '1' then
              kind <= K_ALLOC;
            else
              kind <= K_FILL;
            end if;
            if valid(l) = '1' and dirty(l) = '1' then
              ev_la     <= tags(l);
              ev_mask   <= c_cm(ev_way);
              need_copy <= '1';
            end if;
            state       <= VBW;
          end if;

        when VBW =>
          -- start the copy of a dirty victim when the buffer is free, start the read
          -- of the new line when the buffer does not hold the same line
          if need_copy = '1' then
            if vb_busy = '0' then
              vb_busy   <= '1';
              vb_la     <= ev_la;
              vb_mask   <= ev_mask;
              cp_k      <= 0;
              cp_st     <= 0;
              wb_st     <= W_W;
              vb_wk     <= 0;
              r_awaddr  <= byte_addr(C_BASE, ev_la);
              r_awvalid <= '1';
              need_copy <= '0';
              if kind = K_FILL then
                r_araddr  <= byte_addr(C_BASE, fill_la);
                r_arvalid <= '1';
                state     <= RF_AR;
              else
                state     <= CPY;
              end if;
            end if;
          elsif kind = K_ALLOC then
            state <= ALLOC;
          elsif vb_busy = '0' or vb_la /= fill_la then
            r_araddr  <= byte_addr(C_BASE, fill_la);
            r_arvalid <= '1';
            state     <= RF_AR;
          end if;

        when CPY =>
          if cp_st = BEATS then
            if kind = K_FLUSH then
              state <= FL_SCAN;
            else
              state <= ALLOC;
            end if;
          end if;

        when RF_AR =>
          if i_axi_arready = '1' then
            r_arvalid <= '0';
            fill_k    <= 0;
            state     <= RF_R;
          end if;

        when RF_R =>
          if i_axi_rvalid = '1' and c_rrdy = '1' then
            if i_axi_rresp /= "00" then
              r_err <= '1';
            end if;
            if fill_k = BEATS - 1 then
              l := fill_way * SETS + fill_set;
              if kind /= K_MERGE then
                tags(l)  <= fill_la;
                valid(l) <= '1';
                dirty(l) <= '0';
              end if;
              plru(fill_set) <= plru_update(plru(fill_set), fill_way);
              cnt_fill <= cnt_fill + 1;
              state    <= REREAD;
            else
              fill_k <= fill_k + 1;
            end if;
          end if;

        when ALLOC =>
          -- a full-word write miss: take the line without a read
          l := ev_way * SETS + ev_set;
          tags(l)  <= fill_la;
          valid(l) <= '1';
          dirty(l) <= '0';
          plru(ev_set) <= plru_update(plru(ev_set), ev_way);
          state    <= REREAD;

        when REREAD =>
          -- the RAM read of this clock sees the new line
          state <= IDLE;

        when FL_SCAN =>
          -- Two clocks for each line. First clock: the unit tests the line and the mask RAM
          -- reads the set. Second clock: the unit takes a dirty line or goes to the next line.
          if fl_cnt = LINES then
            if vb_busy = '0' then
              o_flush_done <= '1';
              flushing     <= '0';
              state        <= IDLE;
            end if;
          elsif fl_rdy = '0' then
            fl_dq  <= valid(fl_cnt) and dirty(fl_cnt);
            fl_rdy <= '1';
          else
            fl_rdy <= '0';
            if fl_dq = '1' then
              l := fl_cnt;
              fl_cnt    <= fl_cnt + 1;
              ev_la     <= tags(l);
              ev_way    <= l / SETS;
              ev_set    <= l mod SETS;
              ev_mask   <= msk_q(l / SETS);
              kind      <= K_FLUSH;
              need_copy <= '1';
              dirty(l)  <= '0';
              state     <= VBW;
            else
              fl_cnt <= fl_cnt + 1;
            end if;
          end if;

      end case;

      if c_take = '1' then
        s1_valid  <= '1';
        s1_missed <= '0';
        if sk_valid = '1' then
          s1_we    <= sk_we;
          s1_addr  <= sk_addr;
          s1_wdata <= sk_wdata;
          s1_be    <= sk_be;
          s1_nmask <= sk_nmask;
          sk_valid <= '0';
        else
          s1_we    <= i_we;
          s1_addr  <= i_addr;
          s1_wdata <= i_wdata;
          s1_be    <= i_be;
          s1_nmask <= i_nmask;
        end if;
      elsif i_valid = '1' and in_rdy = '1' then
        -- stage 1 is busy: keep the request in the skid buffer
        sk_valid <= '1';
      end if;
      -- The skid buffer takes the client request in each clock where it is empty. Then the
      -- hit result has no fan-out to the clock enables of these registers.
      if sk_valid = '0' then
        sk_we    <= i_we;
        sk_addr  <= i_addr;
        sk_wdata <= i_wdata;
        sk_be    <= i_be;
        sk_nmask <= i_nmask;
      end if;
      if i_valid = '1' and in_rdy = '1' and sk_valid = '0' then
        cnt_access <= cnt_access + 1;
      end if;

      if sk_valid = '1' then
        sk_nf := not c_take;
      else
        sk_nf := i_valid and in_rdy and not c_ready;
      end if;
      -- registered ready: low while the skid buffer is full or a flush runs
      if sk_nf = '1' or i_flush = '1' or flush_pend = '1' or flushing = '1' then
        in_rdy <= '0';
      else
        in_rdy <= '1';
      end if;

      if rst = '1' then
        in_rdy     <= '0';
        fl_rdy     <= '0';
        mf_valid   <= '0';
        fm1        <= (others => '0');
        fm2        <= (others => '0');
        fe1        <= '0';
        fe2        <= '0';
        sk_valid   <= '0';
        flushing   <= '0';
        state      <= IDLE;
        valid      <= (others => '0');
        dirty      <= (others => '0');
        plru       <= (others => (others => '0'));
        s1_valid   <= '0';
        s1_missed  <= '0';
        fwd_valid  <= '0';
        hq_valid   <= '0';
        flush_pend <= '0';
        wb_st      <= W_IDLE;
        vb_busy    <= '0';
        need_copy  <= '0';
        cp_k       <= BEATS;
        cp_st      <= BEATS;
        r_arvalid  <= '0';
        r_awvalid  <= '0';
        r_err      <= '0';
        o_rvalid   <= '0';
        o_flush_done <= '0';
        cnt_access <= (others => '0');
        cnt_miss   <= (others => '0');
        cnt_wb     <= (others => '0');
        cnt_fill   <= (others => '0');
      end if;
    end if;
  end process;

end architecture rtl;
