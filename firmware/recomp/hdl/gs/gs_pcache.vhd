-------------------------------------------------------------------------------
-- Title      : GS local memory on chip: page cache in URAM and BRAM (PLAN speed step 2)
-- File       : gs_pcache.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This unit replaces gs_mem. It has the same client port, the same control port
-- and the same AXI4 master port. The 4 MiB of GS memory stay in the DDR region
-- (backing store at C_BASE). The unit keeps up to NU + NBR pages of 8 KiB on chip
-- (gs_pstore: NU frames in URAM, NBR frames in BRAM). The default 384 + 64
-- frames hold 3.5 MiB. With NU + NBR = 512 all pages fit, and after the first
-- access of each page there is no miss.
--
-- Page table: one entry for each of the 512 GS pages (valid bit in a flip-flop,
-- frame number and store address in distributed RAM). The client address gives
-- the page (word address bits 19 downto 11). The lookup is in the clock of the
-- request handshake. There is no tag compare.
-- Frame table: the page of each frame, a dirty bit and a reference bit.
-- Replacement: first the free frames in order, then CLOCK (second chance): the
-- hand clears the reference bits until it finds a frame with the bit at '0'.
-- A hit sets the reference bit of its frame.
--
-- Client port (valid/ready), the same as gs_mem:
--   The unit takes a request at the clock edge where i_valid and o_ready are '1'.
--   o_ready is a register. i_we, i_addr (word address), i_wdata, i_be and i_nmask
--   have the meaning of gs_mem: a nibble is written only if its byte enable and its
--   nibble enable are '1'. A read gives o_rvalid with o_rdata in the order of the
--   requests. A write gives no response. A read after a write sees the new data.
-- Latency (hit): o_rvalid comes 2 + RD_PIPE clocks after the clock edge of the
--   request (3 with the default RD_PIPE = 1). This value is fixed. One request in
--   each clock (read or write). gs_mem has 2 clocks, but it has misses each 256 bytes.
-- Write path: each write is a read-modify-write of one 32-bit word. The unit reads
--   the row with the request (as a read), merges the new nibbles at the end of the
--   read pipeline and writes the word 2 clocks later. The write history (the last
--   RD_PIPE + 2 writes) patches each read: a read takes the newest write of the same
--   word address from the history. Thus there is no stall for a read after a write
--   and none for many nibble writes to one word (PSMT4).
-- Miss: the request with the miss and at most one request after it go into a
--   replay queue (2 entries). o_ready goes to '0'. When the older requests are done,
--   the unit selects a victim frame. A dirty victim goes to the DDR (32 bursts
--   of 16 beats). At the same time the unit reads the new page from the DDR (32
--   bursts). A fill beat goes into the frame only after the write-back has read the
--   same beat. The unit waits for all B responses, then it changes the page table.
--   Then the requests of the replay queue run again, in order.
--   Cost: about 512 clocks plus the AXI latency for a clean victim, the same for a
--   dirty victim (write-back and fill overlap if the AXI port has the bandwidth).
-- Flush (host read path): a pulse on i_flush writes all dirty frames to the DDR.
--   o_ready is '0' from the clock after the pulse. Requests that the unit took
--   before are done first (also the replay queue). Then the unit scans all frames
--   (one frame in each clock) and writes each dirty frame (8 KiB). o_flush_done is a
--   pulse after the last B response. The frames stay valid and clean. After the
--   pulse the DDR region holds the full GS memory. A pulse during a flush gives one
--   more flush after it. Cost: NU + NBR clocks plus about 512 clocks for each dirty
--   frame.
-- AXI4 master: 128-bit data, INCR bursts of 16 beats (256 bytes, aligned, no 4 KiB
--   crossing), one burst for each 256 bytes of a page. Write strobes are all '1'.
--   Up to 32 read bursts and 32 write bursts can be open. W beats do not wait for
--   AWREADY (AXI4 A3.3.1). The unit uses no ID, no lock and no QoS. o_axi_err is
--   sticky (RRESP or BRESP other than OKAY). A pulse on i_err_clr clears it, an error
--   in the same clock wins. A reset clears it.
-- Reset: a reset makes all pages invalid. The content of the frames is then not
--   used. A reset loses the dirty frames (the same as gs_mem). Do not reset during an
--   AXI transfer.
-- Counters (32 bits, from the reset): o_cnt_access (requests taken), o_cnt_miss
--   (page misses), o_cnt_wb (pages written to the DDR), o_cnt_fill (pages read).
-- o_idle: '1' if no request is in the unit, no miss and no flush is active, and no
--   AXI transfer is open.
--
-- Banks (generic NB): the word address bits log2(NB) downto 1, XOR a fold of the
-- page number, select the bank of gs_pstore. The fold puts the frame word and the
-- Z word of a pixel into different banks for most pixels: the two words have the
-- same low address bits, but they are in different pages.
-- Second read lane (PLAN M9g): i_l1_valid, i_l1_addr, o_l1_ready. The unit takes a
-- word read at the clock edge with i_l1_valid = '1'. i_l1_valid must be '1' only if
-- o_l1_ready = '1'. o_l1_ready does not depend on i_l1_valid. It is '1' if the
-- request of the client port in this clock (i_valid) uses an other bank and if the
-- page of i_l1_addr is the page of i_l1_addr of the clock before and is on chip.
-- The lane has the latency of the client port (o_l1_rvalid, o_l1_rdata, no back
-- pressure, in the order of the requests). A lane read sees the writes that the
-- client port took in earlier clocks. The same word in the same clock is
-- not possible, because the same word has the same bank.
-- Write lane (PLAN M9h): i_w1_valid, i_w1_addr, i_w1_wdata, i_w1_be, i_w1_nmask,
-- o_w1_ready. The unit takes a word write at the clock edge with i_w1_valid = '1'.
-- i_w1_valid must be '1' only if o_w1_ready = '1'. o_w1_ready does not depend on
-- i_w1_valid or on the second read lane. It is '1' if the request of the client
-- port in this clock uses an other bank and if the page of i_w1_addr is the page of
-- i_w1_addr of the clock before and is on chip. The second read lane gives way to
-- the write lane (same bank: o_l1_ready = '0'). The lane write has the pipeline of
-- a client write and a write history of its own.
-- Second write lane (PLAN_PERFORMANCE S4): i_w2_valid, i_w2_addr, i_w2_wdata, i_w2_be, i_w2_nmask, o_w2_ready,
-- i_w2_req. The rules are the rules of the write lane. In addition o_w2_ready is '0' if the write lane takes a
-- write into the same bank in this clock (i_w1_valid). Thus the two lanes never write the same word in one clock.
-- i_w2_req must be '1' in each clock with i_w2_valid = '1'. It can be '1' in other clocks. The second read lane
-- gives way to i_w2_req (same bank as i_w2_addr: o_l1_ready = '0'). i_w2_req is not a function of a ready output.
-- The lane has a page register, a pipeline and a write history of its own. The user gives the frame words to
-- one lane and the Z words to the other lane. Then the page of each lane changes seldom.
-- Line lane (generic LINE, PLAN_PERFORMANCE S2, needs NB = 4): i_ln_valid, i_ln_addr, o_ln_ready. The unit takes
-- a request for the 16 words of a line (i_ln_addr bits 19 downto 4, one GS column) at the clock edge where
-- i_ln_valid and o_ln_ready are '1' (o_ln_ready needs o_ready = '1'). One request at a time. The line has 8 rows of the store, 2 rows in each bank.
-- From the second clock after the request the lane reads in each clock one row from each bank that the other ports do not use in this
-- clock. Thus the lane never stops the other ports. The best case is 2 clocks for the 8 rows. o_ln_rvalid gives
-- the 16 words on o_ln_data (word k at bits 32 k + 31 downto 32 k) for one clock.
-- Order rule: the line has each write that the client port or the write lane took in the clock of the line
-- request or before. The lane reads no row while a write into the line is in the write pipeline (registered
-- compare of each pipeline stage with the line address). A write that the unit takes after the line request can
-- be in the line or not (old or new word). The user must not use such a line (gs_texc: poison).
-- o_ln_miss (one clock, in place of o_ln_rvalid): the unit did not read the line. The page is not on chip, or
-- o_ready became '0' (miss, replay queue, flush). The user then sends a word read of the line through the client
-- port (it loads the page) and repeats the line request.
-- Tile lane (generic TILE, PLAN_PERFORMANCE S4 part 2, needs NB = 4): a tile is 8 words (word address bits 19
-- downto 3 in i_tr_addr and i_tw_addr). It has 4 rows of the store, one row in each bank. Thus the lane reads or
-- writes a tile in one clock. In the 32-bit formats a tile holds 4 x 2 pixels of one GS column.
-- Read: the unit takes a request at the clock edge where i_tr_valid and o_tr_ready are '1'. o_tr_ready is '1'
-- if the page of the tile is on chip and is in the page register of the slot (i_tr_sel selects one of two
-- slots, for example frame and Z), and if no other port has a request in this clock (i_valid, i_l1_valid,
-- i_w1_valid, i_w2_req). o_tr_rvalid gives the 8 words on o_tr_rdata (word k at bits 32 k + 31 downto 32 k),
-- 3 + RD_PIPE clocks after the request, in the order of the requests.
-- Write: the unit takes a tile at the clock edge where i_tw_valid and o_tw_ready are '1'. i_tw_be has one bit for
-- each byte. The write goes into the store in the first clock in which the write stage of the word ports is
-- empty. There is no read-modify-write.
-- Page register: a request loads the page register of its slot. If the page is not on chip, o_tr_miss or
-- o_tw_miss is '1' in the next clock. The user then sends a word read of the page through the client port (it
-- loads the page) and repeats the request.
-- Order rule: the tile lane does not use the write history. The user must not read a tile while a word write
-- into the tile is in the unit, and the reverse. o_tl_quiet = '1' (a register): no write was in the unit in the
-- clock before (word ports and tile lane, with the requests of that clock) and no miss service or flush was active.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_pcache is
  generic (
    NU      : natural  := 384;                                    -- frames in URAM
    NBR     : natural  := 64;                                     -- frames in BRAM
    NB      : positive := 4;                                      -- banks of gs_pstore: 2, 4, 8 or 16
    RD_PIPE : natural range 0 to 4 := 1;                          -- extra read registers of gs_pstore
    C_BASE  : std_logic_vector(31 downto 0) := x"00000000";       -- AXI address of the memory (8 KiB aligned)
    LINE    : boolean := false;                                   -- true: the line lane is present (needs NB = 4)
    UCAS    : natural := 0;                                       -- URAM blocks in one cascade chain (gs_pstore UCAS), 0: all
    TILE    : boolean := false                                    -- true: the tile lane is present (needs NB = 4)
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
    -- second read lane
    i_l1_valid     : in  std_logic := '0';
    i_l1_addr      : in  std_logic_vector(19 downto 0) := (others => '0');
    o_l1_ready     : out std_logic;
    o_l1_rvalid    : out std_logic;
    o_l1_rdata     : out std_logic_vector(31 downto 0);
    -- write lane (M9h)
    i_w1_valid     : in  std_logic := '0';
    i_w1_addr      : in  std_logic_vector(19 downto 0) := (others => '0');
    i_w1_wdata     : in  std_logic_vector(31 downto 0) := (others => '0');
    i_w1_be        : in  std_logic_vector(3 downto 0) := (others => '0');
    i_w1_nmask     : in  std_logic_vector(7 downto 0) := (others => '0');
    o_w1_ready     : out std_logic;
    -- second write lane (S4)
    i_w2_req       : in  std_logic := '0';
    i_w2_valid     : in  std_logic := '0';
    i_w2_addr      : in  std_logic_vector(19 downto 0) := (others => '0');
    i_w2_wdata     : in  std_logic_vector(31 downto 0) := (others => '0');
    i_w2_be        : in  std_logic_vector(3 downto 0) := (others => '0');
    i_w2_nmask     : in  std_logic_vector(7 downto 0) := (others => '0');
    o_w2_ready     : out std_logic;
    -- line lane (LINE = true)
    i_ln_valid     : in  std_logic := '0';
    i_ln_addr      : in  std_logic_vector(19 downto 0) := (others => '0');
    o_ln_ready     : out std_logic;
    o_ln_rvalid    : out std_logic;
    o_ln_miss      : out std_logic;
    o_ln_data      : out std_logic_vector(511 downto 0);
    -- tile lane (TILE = true)
    i_tr_valid     : in  std_logic := '0';
    i_tr_sel       : in  std_logic := '0';
    i_tr_sel2      : in  std_logic := '0';   -- '1': the third slot (the early Z test of gs_ttile), i_tr_sel is not used
    i_tr_addr      : in  std_logic_vector(16 downto 0) := (others => '0');
    i_tr_addr2     : in  std_logic_vector(16 downto 0) := (others => '0');  -- address of a request with i_tr_sel2 = '1'
    o_tr_ready     : out std_logic;
    o_tr_miss      : out std_logic;
    o_tr_rvalid    : out std_logic;
    o_tr_rdata     : out std_logic_vector(255 downto 0);
    i_tw_valid     : in  std_logic := '0';
    i_tw_sel       : in  std_logic := '0';
    i_tw_addr      : in  std_logic_vector(16 downto 0) := (others => '0');
    i_tw_data      : in  std_logic_vector(255 downto 0) := (others => '0');
    i_tw_be        : in  std_logic_vector(31 downto 0) := (others => '0');
    o_tw_ready     : out std_logic;
    o_tw_miss      : out std_logic;
    o_tl_quiet     : out std_logic;
    -- control
    i_flush        : in  std_logic;
    o_flush_done   : out std_logic;
    o_idle         : out std_logic;
    o_axi_err      : out std_logic;
    i_err_clr      : in  std_logic := '0';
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
end entity gs_pcache;

architecture rtl of gs_pcache is

  function lg (n : positive) return natural is
    variable r : natural := 0;
  begin
    while 2 ** r < n loop r := r + 1; end loop;
    return r;
  end function;

  constant NF    : natural := NU + NBR;                           -- frames
  constant NBB   : natural := lg(NB);                             -- bank bits
  constant SUBW  : natural := 10 - NBB;                           -- row bits of a frame in one bank
  constant HD    : natural := RD_PIPE + 2;                        -- entries of the write history
  constant FIFO_D : natural := 16;                                -- W FIFO of the write-back

  -- store address of a frame: bit 9 = BRAM, bits 8 downto 0 = local frame number
  function frame_loc (f : natural) return std_logic_vector is
  begin
    if f >= NU then
      return '1' & std_logic_vector(to_unsigned(f - NU, 9));
    end if;
    return '0' & std_logic_vector(to_unsigned(f, 9));
  end function;

  -- bank address slice (20 bits, see gs_pstore) from the frame location and the row bits of the bank
  function bank_addr (loc : std_logic_vector(9 downto 0); sub : std_logic_vector(SUBW - 1 downto 0))
    return std_logic_vector is
    variable r : std_logic_vector(19 downto 0) := (others => '0');
    variable i : unsigned(18 downto 0);
  begin
    i := resize(unsigned(loc(8 downto 0) & sub), 19);
    r(19) := loc(9);
    r(18 downto 0) := std_logic_vector(i);
    return r;
  end function;

  -- bank of a row: the low row bits XOR the fold of the page number
  function bank_of (pg : std_logic_vector(8 downto 0); row : std_logic_vector(NBB - 1 downto 0)) return natural is
    variable r : std_logic_vector(NBB - 1 downto 0) := row;
  begin
    for k in 0 to 8 loop
      r(k mod NBB) := r(k mod NBB) xor pg(k);
    end loop;
    return to_integer(unsigned(r));
  end function;

  function bank_w (a : std_logic_vector(19 downto 0)) return natural is
  begin
    return bank_of(a(19 downto 11), a(NBB downto 1));
  end function;

  function bank_e (pg : unsigned(8 downto 0); e : natural) return natural is
  begin
    return bank_of(std_logic_vector(pg), std_logic_vector(to_unsigned(e, NBB)));
  end function;

  -- nibble merge of a write
  function merge (old : std_logic_vector(31 downto 0); d : std_logic_vector(31 downto 0);
                  be : std_logic_vector(3 downto 0); nm : std_logic_vector(7 downto 0))
    return std_logic_vector is
    variable r : std_logic_vector(31 downto 0) := old;
  begin
    for n in 0 to 7 loop
      if be(n / 2) = '1' and nm(n) = '1' then
        r(4 * n + 3 downto 4 * n) := d(4 * n + 3 downto 4 * n);
      end if;
    end loop;
    return r;
  end function;

  type state_t is (S_RUN, S_DRAIN, S_VICT, S_XFER, S_MAP, S_FDRAIN, S_FSCAN, S_FWB, S_FWAITB);
  signal state : state_t := S_RUN;

  -- page table: valid bits in flip-flops, entry (frame number and location) in distributed RAM
  type pt_t is array (0 to 511) of std_logic_vector(18 downto 0);  -- 18..10 frame, 9..0 location
  signal pt_mem   : pt_t := (others => (others => '0'));
  attribute ram_style : string;
  attribute ram_style of pt_mem : signal is "distributed";
  signal pt_valid : std_logic_vector(0 to 511) := (others => '0');

  -- frame table
  type ft_t is array (0 to NF - 1) of unsigned(8 downto 0);
  signal ft_page  : ft_t := (others => (others => '0'));
  attribute ram_style of ft_page : signal is "distributed";
  signal dirty    : std_logic_vector(0 to NF - 1) := (others => '0');
  signal refb     : std_logic_vector(0 to NF - 1) := (others => '0');
  signal used     : natural range 0 to NF := 0;
  signal hand     : natural range 0 to NF - 1 := 0;

  -- request record
  type req_t is record
    we    : std_logic;
    addr  : std_logic_vector(19 downto 0);
    wdata : std_logic_vector(31 downto 0);
    be    : std_logic_vector(3 downto 0);
    nm    : std_logic_vector(7 downto 0);
  end record;
  constant REQ0 : req_t := ('0', (others => '0'), (others => '0'), (others => '0'), (others => '0'));
  type req_arr_t is array (0 to 1) of req_t;

  signal rdy_r   : std_logic := '0';
  signal q       : req_arr_t := (others => REQ0);                  -- replay queue
  signal q_cnt   : natural range 0 to 2 := 0;
  signal fl_pend : std_logic := '0';

  -- stage A (lookup result)
  signal a_v     : std_logic := '0';
  signal a_hit   : std_logic := '0';
  signal a_req   : req_t := REQ0;
  signal a_frame : natural range 0 to 511 := 0;
  signal a_ra    : std_logic_vector(19 downto 0) := (others => '0');

  -- read pipeline (stage k is at the store register k)
  type pipe_t is record
    v    : std_logic;
    req  : req_t;
    ra   : std_logic_vector(19 downto 0);
  end record;
  constant PIPE0 : pipe_t := ('0', REQ0, (others => '0'));
  type pipe_arr_t is array (0 to RD_PIPE) of pipe_t;
  signal p : pipe_arr_t := (others => PIPE0);

  -- write stage and write history (hist(0) = write stage)
  type hist_t is record
    v    : std_logic;
    addr : std_logic_vector(19 downto 0);
    ra   : std_logic_vector(19 downto 0);
    data : std_logic_vector(31 downto 0);
  end record;
  constant HIST0 : hist_t := ('0', (others => '0'), (others => '0'), (others => '0'));
  type hist_arr_t is array (0 to HD - 1) of hist_t;
  signal h : hist_arr_t := (others => HIST0);

  -- write lane
  signal w1_ok     : std_logic;
  signal w1_pg     : std_logic_vector(8 downto 0) := (others => '0');
  signal w1_pv     : std_logic := '0';
  signal w1_ent    : std_logic_vector(18 downto 0) := (others => '0');
  signal aw_v      : std_logic := '0';
  signal aw_req    : req_t := REQ0;
  signal aw_ra     : std_logic_vector(19 downto 0) := (others => '0');
  signal aw_frame  : natural range 0 to 511 := 0;
  signal aw_bk     : natural range 0 to NB - 1 := 0;               -- bank of aw_req.addr (a register in front of the store address)
  signal pw        : pipe_arr_t := (others => PIPE0);
  signal hw        : hist_arr_t := (others => HIST0);

  -- second write lane
  signal w2_ok     : std_logic;
  signal w2_pg     : std_logic_vector(8 downto 0) := (others => '0');
  signal w2_pv     : std_logic := '0';
  signal w2_ent    : std_logic_vector(18 downto 0) := (others => '0');
  signal ax_v      : std_logic := '0';
  signal ax_req    : req_t := REQ0;
  signal ax_ra     : std_logic_vector(19 downto 0) := (others => '0');
  signal ax_frame  : natural range 0 to 511 := 0;
  signal ax_bk     : natural range 0 to NB - 1 := 0;
  signal px        : pipe_arr_t := (others => PIPE0);
  signal hx        : hist_arr_t := (others => HIST0);

  -- second read lane
  signal l1_ok     : std_logic;
  signal l1_pg     : std_logic_vector(8 downto 0) := (others => '0');
  signal l1_pv     : std_logic := '0';
  signal l1_ent    : std_logic_vector(18 downto 0) := (others => '0');
  signal a1_v      : std_logic := '0';
  signal a1_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal a1_ra     : std_logic_vector(19 downto 0) := (others => '0');
  signal a1_frame  : natural range 0 to 511 := 0;
  type pipe1_t is record
    v    : std_logic;
    addr : std_logic_vector(19 downto 0);
  end record;
  type pipe1_arr_t is array (0 to RD_PIPE) of pipe1_t;
  signal p1        : pipe1_arr_t := (others => ('0', (others => '0')));
  signal r1v       : std_logic := '0';
  signal r1d       : std_logic_vector(31 downto 0) := (others => '0');

  signal rv_r    : std_logic := '0';
  signal rd_r    : std_logic_vector(31 downto 0) := (others => '0');

  -- line lane
  signal ln_act   : std_logic := '0';                             -- a line request is in the unit
  signal ln_ab    : std_logic := '0';                             -- the request ends with o_ln_miss
  signal ln_la    : std_logic_vector(15 downto 0) := (others => '0');   -- line address (word address bits 19 downto 4)
  signal ln_ent   : std_logic_vector(18 downto 0) := (others => '0');
  signal ln_pv    : std_logic := '0';
  signal ln_nlo   : std_logic_vector(3 downto 0) := (others => '0');    -- bank b: its first row has no read request
  signal ln_nhi   : std_logic_vector(3 downto 0) := (others => '0');    -- bank b: its second row has no read request
  signal ln_got   : std_logic_vector(7 downto 0) := (others => '0');    -- rows with data (bit b first row, bit 4 + b second row of bank b)
  signal ln_rdy   : std_logic := '0';                             -- ln_base and ln_fr are valid
  signal ln_base  : std_logic_vector(19 downto 0) := (others => '0');   -- store address of the first row of a bank
  signal ln_fr    : unsigned(1 downto 0) := (others => '0');      -- register of ln_fold
  signal ln_blk   : std_logic := '0';                             -- a write into the line is in the write pipeline
  signal ln_rd    : std_logic_vector(3 downto 0);                 -- read request of the lane for each bank
  signal ln_hi    : std_logic_vector(3 downto 0);                 -- the request of the bank is its second row
  type ln_ra_t is array (0 to 3) of std_logic_vector(19 downto 0);
  signal ln_ra    : ln_ra_t;
  type ln_pipe_t is array (0 to RD_PIPE) of std_logic_vector(3 downto 0);
  signal ln_v     : ln_pipe_t := (others => (others => '0'));
  signal ln_h     : ln_pipe_t := (others => (others => '0'));
  signal ln_data  : std_logic_vector(511 downto 0) := (others => '0');
  signal ln_rv    : std_logic := '0';
  signal ln_ms    : std_logic := '0';
  signal ln_fold  : unsigned(1 downto 0);                         -- bank of row 0 of the line

  -- tile lane
  type tslot_t is record
    pg  : std_logic_vector(8 downto 0);
    ent : std_logic_vector(18 downto 0);
    pv  : std_logic;
  end record;
  type tslot_arr_t is array (0 to 1) of tslot_t;
  type tslot3_t is array (0 to 2) of tslot_t;
  signal trs      : tslot3_t := (others => ((others => '0'), (others => '0'), '0'));   -- page registers of the reads
  signal tws      : tslot_arr_t := (others => ((others => '0'), (others => '0'), '0'));   -- page registers of the writes
  signal tr_ok    : std_logic;
  signal tr_a     : std_logic_vector(16 downto 0);  -- address of the request (i_tr_addr2 with i_tr_sel2 = '1')
  signal tw_ok    : std_logic;
  signal tw_go    : std_logic;
  signal at_v     : std_logic := '0';                             -- read stage
  signal at_ra    : std_logic_vector(19 downto 0) := (others => '0');
  signal at_fold  : unsigned(1 downto 0) := (others => '0');      -- bank of row 0 of the tile
  signal at_frame : natural range 0 to 511 := 0;
  type tfold_arr_t is array (0 to RD_PIPE) of unsigned(1 downto 0);
  signal tp_v     : std_logic_vector(RD_PIPE downto 0) := (others => '0');
  signal tp_f     : tfold_arr_t := (others => (others => '0'));
  signal tr_rv    : std_logic := '0';
  signal tr_ms    : std_logic := '0';
  signal tr_data  : std_logic_vector(255 downto 0) := (others => '0');
  signal tw_v     : std_logic := '0';                             -- write stage
  signal tw_ra    : std_logic_vector(19 downto 0) := (others => '0');
  signal tw_fold  : unsigned(1 downto 0) := (others => '0');
  signal tw_d     : std_logic_vector(255 downto 0) := (others => '0');
  signal tw_b     : std_logic_vector(31 downto 0) := (others => '0');
  signal tw_ms    : std_logic := '0';
  signal quiet_r  : std_logic := '0';

  -- lookup (combinational)
  signal take_ext, take_rep, miss_now : std_logic;
  signal lk_req  : req_t;
  signal lk_ent  : std_logic_vector(18 downto 0);
  signal lk_hit  : std_logic;
  signal pipe_empty : std_logic;

  -- store ports
  signal s_re    : std_logic_vector(NB - 1 downto 0);
  signal s_ra    : std_logic_vector(NB * 20 - 1 downto 0);
  signal s_q     : std_logic_vector(NB * 64 - 1 downto 0);
  signal s_we    : std_logic_vector(2 * NB - 1 downto 0);
  signal s_wa    : std_logic_vector(NB * 20 - 1 downto 0);
  signal s_wd    : std_logic_vector(NB * 64 - 1 downto 0);
  signal s_wbe   : std_logic_vector(NB * 8 - 1 downto 0);

  -- miss and flush
  signal m_page  : unsigned(8 downto 0) := (others => '0');      -- page of the miss
  signal v_frame : natural range 0 to NF - 1 := 0;               -- victim frame
  signal v_loc   : std_logic_vector(9 downto 0) := (others => '0');
  signal fi      : natural range 0 to NF := 0;                   -- flush scan

  -- write-back engine
  signal wb_act  : std_logic := '0';
  signal wb_page : unsigned(8 downto 0) := (others => '0');
  signal wb_loc  : std_logic_vector(9 downto 0) := (others => '0');
  signal wb_aw   : natural range 0 to 32 := 0;                   -- address bursts issued
  signal wb_rd   : natural range 0 to 512 := 0;                  -- store reads issued (beats)
  signal wb_wn   : natural range 0 to 512 := 0;                  -- W beats sent
  signal er_v    : std_logic_vector(RD_PIPE downto 0) := (others => '0');
  type ebank_arr_t is array (0 to RD_PIPE) of natural range 0 to NB - 1;
  signal er_e    : ebank_arr_t := (others => 0);
  signal er_n    : natural range 0 to FIFO_D := 0;               -- reads in flight
  type fifo_t is array (0 to FIFO_D - 1) of std_logic_vector(127 downto 0);
  signal fifo    : fifo_t := (others => (others => '0'));
  attribute ram_style of fifo : signal is "distributed";
  signal f_wp, f_rp : natural range 0 to FIFO_D - 1 := 0;
  signal f_cnt   : natural range 0 to FIFO_D := 0;
  signal b_pend  : natural range 0 to 63 := 0;                   -- write bursts without a B response
  signal wb_rd_go : std_logic := '0';

  -- fill engine
  signal fl_act  : std_logic := '0';
  signal fl_page : unsigned(8 downto 0) := (others => '0');
  signal fl_loc  : std_logic_vector(9 downto 0) := (others => '0');
  signal fl_ar   : natural range 0 to 32 := 0;
  signal fl_rn   : natural range 0 to 512 := 0;
  signal fl_wb   : std_logic := '0';                              -- the fill waits for the write-back reads
  signal fw_v    : std_logic := '0';
  signal fw_j    : natural range 0 to 511 := 0;
  signal fw_d    : std_logic_vector(127 downto 0) := (others => '0');
  signal rready  : std_logic;

  signal err_r   : std_logic := '0';
  signal fdone_r : std_logic := '0';
  signal c_acc, c_miss, c_wb, c_fill : unsigned(31 downto 0) := (others => '0');

begin

  assert NU + NBR >= 2 and NU + NBR <= 512 report "gs_pcache: NU + NBR must be 2 to 512" severity failure;
  assert NB = 2 or NB = 4 or NB = 8 or NB = 16 report "gs_pcache: NB must be 2, 4, 8 or 16" severity failure;
  assert not LINE or NB = 4 report "gs_pcache: LINE needs NB = 4" severity failure;
  assert not TILE or NB = 4 report "gs_pcache: TILE needs NB = 4" severity failure;

  -- tile lane: the page register of the slot, no request of an other port in this clock
  tr_ok <= '1' when TILE and rdy_r = '1' and miss_now = '0' and
                    ((i_tr_sel2 = '0' and i_tr_sel = '0' and trs(0).pv = '1' and trs(0).pg = i_tr_addr(16 downto 8)) or
                     (i_tr_sel2 = '0' and i_tr_sel = '1' and trs(1).pv = '1' and trs(1).pg = i_tr_addr(16 downto 8)) or
                     (i_tr_sel2 = '1' and trs(2).pv = '1' and trs(2).pg = i_tr_addr2(16 downto 8))) and
                    i_valid = '0' and i_l1_valid = '0' and i_w1_valid = '0' and i_w2_req = '0' else '0';
  tw_go <= tw_v and not (h(0).v or hw(0).v or hx(0).v or fw_v);
  tw_ok <= '1' when TILE and rdy_r = '1' and miss_now = '0' and
                    ((i_tw_sel = '0' and tws(0).pv = '1' and tws(0).pg = i_tw_addr(16 downto 8)) or
                     (i_tw_sel = '1' and tws(1).pv = '1' and tws(1).pg = i_tw_addr(16 downto 8))) and
                    (tw_v = '0' or tw_go = '1') else '0';
  tr_a <= i_tr_addr2 when i_tr_sel2 = '1' else i_tr_addr;
  o_tr_ready  <= tr_ok;
  o_tr_miss   <= tr_ms;
  o_tr_rvalid <= tr_rv;
  o_tr_rdata  <= tr_data;
  o_tw_ready  <= tw_ok;
  o_tw_miss   <= tw_ms;
  o_tl_quiet  <= quiet_r;

  o_ready      <= rdy_r;
  o_rvalid     <= rv_r;
  o_rdata      <= rd_r;
  o_l1_rvalid  <= r1v;
  o_l1_rdata   <= r1d;
  -- the lane uses the registers of the last address: short logic in front of the pixel path
  l1_ok <= '1' when rdy_r = '1' and miss_now = '0' and l1_pv = '1' and l1_pg = i_l1_addr(19 downto 11) and
                    not (i_valid = '1' and bank_w(i_addr) = bank_w(i_l1_addr)) and
                    not (i_w1_valid = '1' and bank_w(i_w1_addr) = bank_w(i_l1_addr)) and
                    not (i_w2_req = '1' and bank_w(i_w2_addr) = bank_w(i_l1_addr)) else '0';
  o_l1_ready   <= l1_ok;
  w1_ok <= '1' when rdy_r = '1' and miss_now = '0' and w1_pv = '1' and w1_pg = i_w1_addr(19 downto 11) and
                    not (i_valid = '1' and bank_w(i_addr) = bank_w(i_w1_addr)) else '0';
  o_w1_ready   <= w1_ok;
  w2_ok <= '1' when rdy_r = '1' and miss_now = '0' and w2_pv = '1' and w2_pg = i_w2_addr(19 downto 11) and
                    not (i_valid = '1' and bank_w(i_addr) = bank_w(i_w2_addr)) and
                    not (i_w1_valid = '1' and bank_w(i_w1_addr) = bank_w(i_w2_addr)) else '0';
  o_w2_ready   <= w2_ok;
  o_flush_done <= fdone_r;
  o_axi_err    <= err_r;
  o_cnt_access <= std_logic_vector(c_acc);
  o_cnt_miss   <= std_logic_vector(c_miss);
  o_cnt_wb     <= std_logic_vector(c_wb);
  o_cnt_fill   <= std_logic_vector(c_fill);

  ---------------------------------------------------------------------------
  -- lookup: replay queue first, else the client port
  ---------------------------------------------------------------------------
  miss_now <= a_v and not a_hit;
  take_ext <= i_valid and rdy_r;
  take_rep <= '1' when state = S_RUN and q_cnt > 0 and miss_now = '0' else '0';
  lk_req   <= q(0) when take_rep = '1' else (i_we, i_addr, i_wdata, i_be, i_nmask);
  lk_ent   <= pt_mem(to_integer(unsigned(lk_req.addr(19 downto 11))));
  lk_hit   <= pt_valid(to_integer(unsigned(lk_req.addr(19 downto 11))));

  p_empty : process (all)
    variable e : std_logic;
  begin
    e := not a_v and not h(0).v and not a1_v and not aw_v and not hw(0).v and not ax_v and not hx(0).v and
         not at_v and not tw_v;
    for k in 0 to RD_PIPE loop
      e := e and not p(k).v and not p1(k).v and not pw(k).v and not px(k).v and not tp_v(k);
      if LINE and ln_v(k) /= "0000" then
        e := '0';
      end if;
    end loop;
    pipe_empty <= e;
  end process;

  ---------------------------------------------------------------------------
  -- store ports: the word pipeline in S_RUN and S_DRAIN, the engines in the other states
  ---------------------------------------------------------------------------
  p_ports : process (all)
    variable bk : natural range 0 to NB - 1;
    variable e  : natural range 0 to NB - 1;
    variable j  : natural range 0 to 512;                       -- 512 only in a delta cycle
    variable e0 : natural range 0 to NB - 1;
    variable e1 : natural range 0 to NB - 1;
  begin
    s_re <= (others => '0');
    s_we <= (others => '0');
    s_ra <= (others => '0');
    s_wa <= (others => '0');
    s_wd <= (others => '0');
    s_wbe <= (others => '1');
    -- read: stage A (word) or the write-back engine (two banks: rows 2j and 2j + 1)
    if wb_rd_go = '1' then
      j := wb_rd;
      e := (2 * j) mod NB;
      e0 := bank_e(wb_page, e);
      e1 := bank_e(wb_page, e + 1);
      s_re(e0) <= '1';
      s_re(e1) <= '1';
      s_ra(20 * e0 + 19 downto 20 * e0) <=
        bank_addr(wb_loc, std_logic_vector(to_unsigned(((2 * j) / NB) mod 2 ** SUBW, SUBW)));
      s_ra(20 * e1 + 19 downto 20 * e1) <=
        bank_addr(wb_loc, std_logic_vector(to_unsigned(((2 * j) / NB) mod 2 ** SUBW, SUBW)));
    else
      bk := bank_w(a_req.addr);
      for b in 0 to NB - 1 loop
        s_ra(20 * b + 19 downto 20 * b) <= a_ra;              -- the same address for all banks (only bank bk reads)
      end loop;
      if a1_v = '1' then
        s_re(bank_w(a1_addr)) <= '1';
        s_ra(20 * bank_w(a1_addr) + 19 downto 20 * bank_w(a1_addr)) <= a1_ra;
      end if;
      if aw_v = '1' then
        s_re(aw_bk) <= '1';
        s_ra(20 * aw_bk + 19 downto 20 * aw_bk) <= aw_ra;
      end if;
      if ax_v = '1' then
        s_re(ax_bk) <= '1';
        s_ra(20 * ax_bk + 19 downto 20 * ax_bk) <= ax_ra;
      end if;
      if a_v = '1' and a_hit = '1' then
        s_re(bk) <= '1';
      end if;
      -- line lane: only the banks without a request of the other ports in this clock
      if LINE then
        for b in 0 to NB - 1 loop
          if ln_rd(b mod 4) = '1' then
            s_re(b) <= '1';
            s_ra(20 * b + 19 downto 20 * b) <= ln_ra(b mod 4);
          end if;
        end loop;
      end if;
      -- tile lane: one row in each bank (no other port has a read in this clock)
      if TILE and at_v = '1' then
        s_re <= (others => '1');
        for b in 0 to NB - 1 loop
          s_ra(20 * b + 19 downto 20 * b) <= at_ra;
        end loop;
      end if;
    end if;
    -- write: write stage (word) or the fill engine (two banks)
    if fw_v = '1' then
      j := fw_j;
      e := (2 * j) mod NB;
      e0 := bank_e(fl_page, e);
      e1 := bank_e(fl_page, e + 1);
      s_we(2 * e0)     <= '1';
      s_we(2 * e0 + 1) <= '1';
      s_we(2 * e1)     <= '1';
      s_we(2 * e1 + 1) <= '1';
      s_wa(20 * e0 + 19 downto 20 * e0) <=
        bank_addr(fl_loc, std_logic_vector(to_unsigned(((2 * j) / NB) mod 2 ** SUBW, SUBW)));
      s_wa(20 * e1 + 19 downto 20 * e1) <=
        bank_addr(fl_loc, std_logic_vector(to_unsigned(((2 * j) / NB) mod 2 ** SUBW, SUBW)));
      s_wd(64 * e0 + 63 downto 64 * e0) <= fw_d(63 downto 0);
      s_wd(64 * e1 + 63 downto 64 * e1) <= fw_d(127 downto 64);
    else
      bk := bank_w(h(0).addr);
      if h(0).addr(0) = '0' then
        s_we(2 * bk) <= h(0).v;
      else
        s_we(2 * bk + 1) <= h(0).v;
      end if;
      for b in 0 to NB - 1 loop
        s_wa(20 * b + 19 downto 20 * b) <= h(0).ra;
        s_wd(64 * b + 63 downto 64 * b) <= h(0).data & h(0).data;
      end loop;
      if hw(0).v = '1' then
        bk := bank_w(hw(0).addr);
        if hw(0).addr(0) = '0' then
          s_we(2 * bk) <= '1';
        else
          s_we(2 * bk + 1) <= '1';
        end if;
        s_wa(20 * bk + 19 downto 20 * bk) <= hw(0).ra;
        s_wd(64 * bk + 63 downto 64 * bk) <= hw(0).data & hw(0).data;
      end if;
      if hx(0).v = '1' then
        bk := bank_w(hx(0).addr);
        if hx(0).addr(0) = '0' then
          s_we(2 * bk) <= '1';
        else
          s_we(2 * bk + 1) <= '1';
        end if;
        s_wa(20 * bk + 19 downto 20 * bk) <= hx(0).ra;
        s_wd(64 * bk + 63 downto 64 * bk) <= hx(0).data & hx(0).data;
      end if;
      -- tile lane: row r of the tile is in bank r xor fold (the write stage of the word ports is empty)
      if TILE and tw_go = '1' then
        for r in 0 to 3 loop
          bk := to_integer(to_unsigned(r, 2) xor tw_fold) mod NB;
          s_we(2 * bk)     <= '1';
          s_we(2 * bk + 1) <= '1';
          s_wa(20 * bk + 19 downto 20 * bk) <= tw_ra;
          s_wd(64 * bk + 63 downto 64 * bk) <= tw_d(64 * r + 63 downto 64 * r);
          s_wbe(8 * bk + 7 downto 8 * bk)   <= tw_b(8 * r + 7 downto 8 * r);
        end loop;
      end if;
    end if;
  end process;

  u_store : entity work.gs_pstore
    generic map (NB => NB, NU => NU, NBR => NBR, RD_PIPE => RD_PIPE, UCAS => UCAS)
    port map (clk => clk, i_re => s_re, i_ra => s_ra, o_q => s_q, i_we => s_we, i_wa => s_wa, i_wd => s_wd,
              i_wbe => s_wbe);

  ---------------------------------------------------------------------------
  -- AXI outputs
  ---------------------------------------------------------------------------
  o_axi_arlen   <= x"0F";
  o_axi_arsize  <= "100";
  o_axi_arburst <= "01";
  o_axi_awlen   <= x"0F";
  o_axi_awsize  <= "100";
  o_axi_awburst <= "01";
  o_axi_arvalid <= '1' when fl_act = '1' and fl_ar < 32 else '0';
  o_axi_araddr  <= std_logic_vector(unsigned(C_BASE) + shift_left(resize(fl_page, 32), 13) +
                   shift_left(to_unsigned(fl_ar mod 32, 32), 8));
  o_axi_awvalid <= '1' when wb_act = '1' and wb_aw < 32 else '0';
  o_axi_awaddr  <= std_logic_vector(unsigned(C_BASE) + shift_left(resize(wb_page, 32), 13) +
                   shift_left(to_unsigned(wb_aw mod 32, 32), 8));
  o_axi_wvalid  <= '1' when f_cnt > 0 else '0';
  o_axi_wdata   <= fifo(f_rp);
  o_axi_wstrb   <= (others => '1');
  o_axi_wlast   <= '1' when wb_wn mod 16 = 15 else '0';
  o_axi_bready  <= '1';
  -- a fill beat goes into the frame only after the write-back has read all beats of the same sub-row group: the old
  -- page and the new page can have different bank folds, thus a beat can use the store rows of an other beat of the group
  rready        <= '1' when fl_act = '1' and fl_rn < 512 and
                   (fl_wb = '0' or wb_rd > (fl_rn / (NB / 2)) * (NB / 2) + NB / 2 - 1) else '0';
  o_axi_rready  <= rready;

  o_idle <= '1' when state = S_RUN and pipe_empty = '1' and q_cnt = 0 and fl_pend = '0' and wb_act = '0'
                     and fl_act = '0' and b_pend = 0 and f_cnt = 0 else '0';

  ---------------------------------------------------------------------------
  -- line lane: read requests for the free banks (see the header)
  ---------------------------------------------------------------------------
  o_ln_ready  <= not ln_act and rdy_r when LINE else '0';
  o_ln_rvalid <= ln_rv;
  o_ln_miss   <= ln_ms;
  o_ln_data   <= ln_data;
  ln_fold     <= to_unsigned(bank_of(ln_la(15 downto 7), (NBB - 1 downto 0 => '0')) mod 4, 2);

  p_ln : process (all)
    variable busy : std_logic_vector(3 downto 0);
    variable lo   : natural range 0 to 3;
    variable go   : std_logic;
  begin
    -- All inputs are registers. The address of a bank differs only in bit 0 (first or second row).
    ln_rd <= "0000";
    ln_hi <= "0000";
    ln_ra <= (others => (others => '0'));
    if LINE then
      busy := "0000";
      if a_v = '1' and a_hit = '1' then busy(bank_w(a_req.addr) mod 4) := '1'; end if;
      if a1_v = '1' then busy(bank_w(a1_addr) mod 4) := '1'; end if;
      if aw_v = '1' then busy(aw_bk mod 4) := '1'; end if;
      if ax_v = '1' then busy(ax_bk mod 4) := '1'; end if;
      if TILE and at_v = '1' then busy := "1111"; end if;
      go := ln_act and ln_rdy and not ln_ab and rdy_r and ln_pv and not ln_blk;
      for b in 0 to 3 loop
        ln_hi(b) <= not ln_nlo(b);
        ln_rd(b) <= go and (ln_nlo(b) or ln_nhi(b)) and not busy(b);
        ln_ra(b) <= ln_base(19 downto 1) & (not ln_nlo(b));
      end loop;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- main process
  ---------------------------------------------------------------------------
  p_main : process (clk)
    variable raw  : std_logic_vector(63 downto 0);
    variable base : std_logic_vector(31 downto 0);
    variable bk   : natural range 0 to NB - 1;
    variable qn   : req_arr_t;
    variable qc   : natural range 0 to 2;
    variable st   : state_t;
    variable fp   : std_logic;
    variable aw_hs, w_hs, b_hs : boolean;
    variable fc   : natural range 0 to FIFO_D;
    variable bp   : natural range 0 to 63;
    variable en   : natural range 0 to FIFO_D;
    variable cn   : std_logic_vector(15 downto 0);
    variable blk  : std_logic;
    variable gn   : std_logic_vector(7 downto 0);
    variable lo   : natural range 0 to 3;
    variable rr   : natural range 0 to 7;
    variable fly  : boolean;
  begin
    if rising_edge(clk) then
      fdone_r <= '0';
      rv_r    <= '0';

      -------------------------------------------------------------------------
      -- line lane
      -------------------------------------------------------------------------
      if LINE then
        ln_rv <= '0';
        ln_ms <= '0';
        -- Writes into the line in the write pipeline of the next clock. Each term is the stage before, thus the
        -- result is correct in each clock (also in the first clock after the line request).
        if ln_act = '1' then cn := ln_la; else cn := i_ln_addr(19 downto 4); end if;
        blk := '0';
        if take_ext = '1' and i_we = '1' and i_addr(19 downto 4) = cn then blk := '1'; end if;
        if a_v = '1' and a_req.we = '1' and a_req.addr(19 downto 4) = cn then blk := '1'; end if;
        if i_w1_valid = '1' and i_w1_addr(19 downto 4) = cn then blk := '1'; end if;
        if aw_v = '1' and aw_req.addr(19 downto 4) = cn then blk := '1'; end if;
        if i_w2_valid = '1' and i_w2_addr(19 downto 4) = cn then blk := '1'; end if;
        if ax_v = '1' and ax_req.addr(19 downto 4) = cn then blk := '1'; end if;
        for k in 0 to RD_PIPE loop
          if p(k).v = '1' and p(k).req.we = '1' and p(k).req.addr(19 downto 4) = cn then blk := '1'; end if;
          if pw(k).v = '1' and pw(k).req.addr(19 downto 4) = cn then blk := '1'; end if;
          if px(k).v = '1' and px(k).req.addr(19 downto 4) = cn then blk := '1'; end if;
        end loop;
        ln_blk <= blk;
        -- read pipeline of the lane and the data of the rows
        ln_v(0) <= ln_rd;
        ln_h(0) <= ln_hi;
        for k in 1 to RD_PIPE loop
          ln_v(k) <= ln_v(k - 1);
          ln_h(k) <= ln_h(k - 1);
        end loop;
        gn := ln_got;
        for b in 0 to 3 loop
          lo := to_integer(to_unsigned(b, 2) xor ln_fr);        -- first row of the line in bank b
          for hh in 0 to 1 loop
            rr := lo + 4 * hh;
            if ln_v(RD_PIPE)(b) = '1' and ln_h(RD_PIPE)(b) = to_unsigned(hh, 1)(0) then
              ln_data(64 * rr + 63 downto 64 * rr) <= s_q(64 * b + 63 downto 64 * b);
              gn(4 * hh + b) := '1';
            end if;
          end loop;
          if ln_rd(b) = '1' then
            if ln_hi(b) = '0' then ln_nlo(b) <= '0'; else ln_nhi(b) <= '0'; end if;
          end if;
        end loop;
        -- one clock after the request: the store address and the bank of row 0 (registers in front of the store)
        ln_rdy  <= ln_act;
        ln_base <= bank_addr(ln_ent(9 downto 0), ln_la(SUBW - 2 downto 0) & '0');
        ln_fr   <= ln_fold;
        ln_got <= gn;
        fly := ln_rd /= "0000";
        for k in 0 to RD_PIPE loop
          if ln_v(k) /= "0000" then fly := true; end if;
        end loop;
        if ln_act = '0' then
          -- last page of the request address (the request waits one clock or more in front of the lane)
          ln_ent <= pt_mem(to_integer(unsigned(i_ln_addr(19 downto 11))));
          ln_pv  <= pt_valid(to_integer(unsigned(i_ln_addr(19 downto 11))));
          if state /= S_RUN then
            ln_pv <= '0';
          end if;
          if i_ln_valid = '1' and rdy_r = '1' then
            ln_act  <= '1';
            ln_ab   <= '0';
            ln_la   <= i_ln_addr(19 downto 4);
            ln_nlo  <= (others => '1');
            ln_nhi  <= (others => '1');
            ln_rdy  <= '0';
            ln_got  <= (others => '0');
          end if;
        elsif gn = x"FF" then
          ln_rv  <= '1';
          ln_act <= '0';
          ln_rdy <= '0';
          refb(to_integer(unsigned(ln_ent(18 downto 10)))) <= '1';
        elsif ln_ab = '1' or ln_pv = '0' or rdy_r = '0' then
          ln_ab <= '1';
          if not fly then
            ln_ms  <= '1';
            ln_act <= '0';
            ln_rdy <= '0';
          end if;
        end if;
        if rst = '1' then
          ln_act <= '0';
          ln_ab  <= '0';
          ln_v   <= (others => (others => '0'));
        end if;
      end if;
      st      := state;
      fp      := fl_pend or i_flush;

      -------------------------------------------------------------------------
      -- stage A and the replay queue
      -------------------------------------------------------------------------
      qn := q;
      qc := q_cnt;
      if miss_now = '1' then
        -- the request of stage A goes to the front of the queue, a request of this edge to the end
        if qc = 1 then
          qn(1) := q(0);
        end if;
        qn(0) := a_req;
        qc := qc + 1;
        if take_ext = '1' and qc < 2 then
          qn(qc) := (i_we, i_addr, i_wdata, i_be, i_nmask);
          qc := qc + 1;
        end if;
        a_v <= '0';
        m_page <= unsigned(a_req.addr(19 downto 11));
        st := S_DRAIN;
      else
        if take_rep = '1' then
          qn(0) := q(1);
          qc := qc - 1;
        end if;
        a_v <= take_rep or take_ext;
        a_hit <= lk_hit;
        a_req <= lk_req;
        a_frame <= to_integer(unsigned(lk_ent(18 downto 10)));
        a_ra <= bank_addr(lk_ent(9 downto 0), lk_req.addr(10 downto NBB + 1));
        -- a hit sets the reference bit, a write hit sets the dirty bit
        if a_v = '1' then
          refb(a_frame) <= '1';
          if a_req.we = '1' then
            dirty(a_frame) <= '1';
          end if;
        end if;
      end if;
      q <= qn;
      q_cnt <= qc;
      if take_ext = '1' then
        c_acc <= c_acc + 1;
      end if;

      -------------------------------------------------------------------------
      -- read pipeline, merge stage, write history
      -------------------------------------------------------------------------
      p(0).v   <= a_v and a_hit;
      p(0).req <= a_req;
      p(0).ra  <= a_ra;
      for k in 1 to RD_PIPE loop
        p(k) <= p(k - 1);
      end loop;
      for k in 1 to HD - 1 loop
        h(k) <= h(k - 1);
      end loop;
      -- write lane: last page, stage AW, read pipeline, merge, write history of the lane
      w1_pg  <= i_w1_addr(19 downto 11);
      w1_ent <= pt_mem(to_integer(unsigned(i_w1_addr(19 downto 11))));
      w1_pv  <= pt_valid(to_integer(unsigned(i_w1_addr(19 downto 11))));
      if state /= S_RUN or st /= S_RUN then
        w1_pv <= '0';
      end if;
      aw_v     <= i_w1_valid;
      aw_req   <= ('1', i_w1_addr, i_w1_wdata, i_w1_be, i_w1_nmask);
      aw_ra    <= bank_addr(w1_ent(9 downto 0), i_w1_addr(10 downto NBB + 1));
      aw_frame <= to_integer(unsigned(w1_ent(18 downto 10)));
      aw_bk    <= bank_w(i_w1_addr);
      if aw_v = '1' then
        refb(aw_frame)  <= '1';
        dirty(aw_frame) <= '1';
      end if;
      pw(0).v   <= aw_v;
      pw(0).req <= aw_req;
      pw(0).ra  <= aw_ra;
      for k in 1 to RD_PIPE loop
        pw(k) <= pw(k - 1);
      end loop;
      for k in 1 to HD - 1 loop
        hw(k) <= hw(k - 1);
      end loop;
      raw := s_q(64 * bank_w(pw(RD_PIPE).req.addr) + 63 downto 64 * bank_w(pw(RD_PIPE).req.addr));
      if pw(RD_PIPE).req.addr(0) = '0' then
        base := raw(31 downto 0);
      else
        base := raw(63 downto 32);
      end if;
      for k in HD - 1 downto 0 loop
        if h(k).v = '1' and h(k).addr = pw(RD_PIPE).req.addr then
          base := h(k).data;
        end if;
        if hw(k).v = '1' and hw(k).addr = pw(RD_PIPE).req.addr then
          base := hw(k).data;
        end if;
        if hx(k).v = '1' and hx(k).addr = pw(RD_PIPE).req.addr then
          base := hx(k).data;
        end if;
      end loop;
      hw(0).v    <= pw(RD_PIPE).v;
      hw(0).addr <= pw(RD_PIPE).req.addr;
      hw(0).ra   <= pw(RD_PIPE).ra;
      hw(0).data <= merge(base, pw(RD_PIPE).req.wdata, pw(RD_PIPE).req.be, pw(RD_PIPE).req.nm);
      -- second write lane: the same structure as the write lane
      w2_pg  <= i_w2_addr(19 downto 11);
      w2_ent <= pt_mem(to_integer(unsigned(i_w2_addr(19 downto 11))));
      w2_pv  <= pt_valid(to_integer(unsigned(i_w2_addr(19 downto 11))));
      if state /= S_RUN or st /= S_RUN then
        w2_pv <= '0';
      end if;
      ax_v     <= i_w2_valid;
      ax_req   <= ('1', i_w2_addr, i_w2_wdata, i_w2_be, i_w2_nmask);
      ax_ra    <= bank_addr(w2_ent(9 downto 0), i_w2_addr(10 downto NBB + 1));
      ax_frame <= to_integer(unsigned(w2_ent(18 downto 10)));
      ax_bk    <= bank_w(i_w2_addr);
      if ax_v = '1' then
        refb(ax_frame)  <= '1';
        dirty(ax_frame) <= '1';
      end if;
      px(0).v   <= ax_v;
      px(0).req <= ax_req;
      px(0).ra  <= ax_ra;
      for k in 1 to RD_PIPE loop
        px(k) <= px(k - 1);
      end loop;
      for k in 1 to HD - 1 loop
        hx(k) <= hx(k - 1);
      end loop;
      raw := s_q(64 * bank_w(px(RD_PIPE).req.addr) + 63 downto 64 * bank_w(px(RD_PIPE).req.addr));
      if px(RD_PIPE).req.addr(0) = '0' then
        base := raw(31 downto 0);
      else
        base := raw(63 downto 32);
      end if;
      for k in HD - 1 downto 0 loop
        if h(k).v = '1' and h(k).addr = px(RD_PIPE).req.addr then
          base := h(k).data;
        end if;
        if hw(k).v = '1' and hw(k).addr = px(RD_PIPE).req.addr then
          base := hw(k).data;
        end if;
        if hx(k).v = '1' and hx(k).addr = px(RD_PIPE).req.addr then
          base := hx(k).data;
        end if;
      end loop;
      hx(0).v    <= px(RD_PIPE).v;
      hx(0).addr <= px(RD_PIPE).req.addr;
      hx(0).ra   <= px(RD_PIPE).ra;
      hx(0).data <= merge(base, px(RD_PIPE).req.wdata, px(RD_PIPE).req.be, px(RD_PIPE).req.nm);
      -- second read lane: last page, stage A1, read pipeline, patch with the write history
      l1_pg  <= i_l1_addr(19 downto 11);
      l1_ent <= pt_mem(to_integer(unsigned(i_l1_addr(19 downto 11))));
      l1_pv  <= pt_valid(to_integer(unsigned(i_l1_addr(19 downto 11))));
      if state /= S_RUN or st /= S_RUN then
        l1_pv <= '0';
      end if;
      a1_v     <= i_l1_valid;
      a1_addr  <= i_l1_addr;
      a1_ra    <= bank_addr(l1_ent(9 downto 0), i_l1_addr(10 downto NBB + 1));
      a1_frame <= to_integer(unsigned(l1_ent(18 downto 10)));
      if a1_v = '1' then
        refb(a1_frame) <= '1';
      end if;
      p1(0).v    <= a1_v;
      p1(0).addr <= a1_addr;
      for k in 1 to RD_PIPE loop
        p1(k) <= p1(k - 1);
      end loop;
      raw := s_q(64 * bank_w(p1(RD_PIPE).addr) + 63 downto 64 * bank_w(p1(RD_PIPE).addr));
      if p1(RD_PIPE).addr(0) = '0' then
        base := raw(31 downto 0);
      else
        base := raw(63 downto 32);
      end if;
      for k in HD - 1 downto 0 loop
        if h(k).v = '1' and h(k).addr = p1(RD_PIPE).addr then
          base := h(k).data;
        end if;
        if hw(k).v = '1' and hw(k).addr = p1(RD_PIPE).addr then
          base := hw(k).data;
        end if;
        if hx(k).v = '1' and hx(k).addr = p1(RD_PIPE).addr then
          base := hx(k).data;
        end if;
      end loop;
      r1v <= p1(RD_PIPE).v;
      r1d <= base;
      bk  := bank_w(p(RD_PIPE).req.addr);
      raw := s_q(64 * bk + 63 downto 64 * bk);
      if p(RD_PIPE).req.addr(0) = '0' then
        base := raw(31 downto 0);
      else
        base := raw(63 downto 32);
      end if;
      -- patch with the writes that came after the read of the store (oldest first, newest wins)
      for k in HD - 1 downto 0 loop
        if h(k).v = '1' and h(k).addr = p(RD_PIPE).req.addr then
          base := h(k).data;
        end if;
        if hw(k).v = '1' and hw(k).addr = p(RD_PIPE).req.addr then
          base := hw(k).data;
        end if;
        if hx(k).v = '1' and hx(k).addr = p(RD_PIPE).req.addr then
          base := hx(k).data;
        end if;
      end loop;
      h(0).v <= '0';
      if p(RD_PIPE).v = '1' then
        if p(RD_PIPE).req.we = '1' then
          h(0).v    <= '1';
          h(0).addr <= p(RD_PIPE).req.addr;
          h(0).ra   <= p(RD_PIPE).ra;
          h(0).data <= merge(base, p(RD_PIPE).req.wdata, p(RD_PIPE).req.be, p(RD_PIPE).req.nm);
        else
          rv_r <= '1';
          rd_r <= base;
        end if;
      end if;

      -------------------------------------------------------------------------
      -- write-back engine (store read -> FIFO -> W, AW, B)
      -------------------------------------------------------------------------
      aw_hs := wb_act = '1' and wb_aw < 32 and i_axi_awready = '1';
      w_hs  := f_cnt > 0 and i_axi_wready = '1';
      b_hs  := i_axi_bvalid = '1';
      fc := f_cnt;
      bp := b_pend;
      en := er_n;
      if aw_hs then
        wb_aw <= wb_aw + 1;
        bp := bp + 1;
      end if;
      if b_hs then
        bp := bp - 1;
        if i_axi_bresp /= "00" then
          err_r <= '1';
        end if;
      end if;
      if w_hs then
        if f_rp = FIFO_D - 1 then f_rp <= 0; else f_rp <= f_rp + 1; end if;
        fc := fc - 1;
        wb_wn <= wb_wn + 1;
      end if;
      -- store read data of the write-back. The read request is a register (short path to the URAM address):
      -- it counts the read of this clock, thus the W FIFO keeps space and the engine stops after 512 reads
      if wb_act = '1' and (wb_rd < 511 or (wb_rd = 511 and wb_rd_go = '0')) and
         f_cnt + er_n + 1 < FIFO_D then
        wb_rd_go <= '1';
      else
        wb_rd_go <= '0';
      end if;
      er_v(0) <= wb_rd_go;
      er_e(0) <= (2 * wb_rd) mod NB;
      for k in 1 to RD_PIPE loop
        er_v(k) <= er_v(k - 1);
        er_e(k) <= er_e(k - 1);
      end loop;
      if wb_rd_go = '1' then
        wb_rd <= wb_rd + 1;
        en := en + 1;
      end if;
      if er_v(RD_PIPE) = '1' then
        fifo(f_wp) <= s_q(64 * bank_e(wb_page, er_e(RD_PIPE) + 1) + 63 downto 64 * bank_e(wb_page, er_e(RD_PIPE) + 1)) &
                      s_q(64 * bank_e(wb_page, er_e(RD_PIPE)) + 63 downto 64 * bank_e(wb_page, er_e(RD_PIPE)));
        if f_wp = FIFO_D - 1 then f_wp <= 0; else f_wp <= f_wp + 1; end if;
        fc := fc + 1;
        en := en - 1;
      end if;
      f_cnt <= fc;
      b_pend <= bp;
      er_n <= en;
      if wb_act = '1' and (wb_aw = 32 or (wb_aw = 31 and aw_hs)) and
         (wb_wn = 512 or (wb_wn = 511 and w_hs)) then
        wb_act <= '0';
      end if;

      -------------------------------------------------------------------------
      -- fill engine (AR, R -> store write)
      -------------------------------------------------------------------------
      if fl_act = '1' and fl_ar < 32 and i_axi_arready = '1' then
        fl_ar <= fl_ar + 1;
      end if;
      fw_v <= '0';
      if rready = '1' and i_axi_rvalid = '1' then
        fw_v  <= '1';
        fw_j  <= fl_rn;
        fw_d  <= i_axi_rdata;
        fl_rn <= fl_rn + 1;
        if i_axi_rresp /= "00" then
          err_r <= '1';
        end if;
      end if;
      if fl_act = '1' and fl_rn = 512 and fw_v = '0' then
        fl_act <= '0';
      end if;

      -------------------------------------------------------------------------
      -- control: miss service and flush
      -------------------------------------------------------------------------
      case state is
        when S_RUN =>
          if miss_now = '0' and fl_pend = '1' and q_cnt = 0 and a_v = '0' and take_ext = '0' then
            fp := i_flush;                                   -- this flush starts, a new pulse gives one more
            st := S_FDRAIN;
          end if;

        when S_DRAIN =>
          if pipe_empty = '1' then
            st := S_VICT;
          end if;

        when S_VICT =>
          if used < NF then
            v_frame <= used;
            v_loc   <= frame_loc(used);
            used    <= used + 1;
            fl_wb   <= '0';
            st := S_XFER;
            -- start the fill
            fl_act  <= '1';
            fl_page <= m_page;
            fl_loc  <= frame_loc(used);
            fl_ar   <= 0;
            fl_rn   <= 0;
          elsif refb(hand) = '1' then
            refb(hand) <= '0';
            if hand = NF - 1 then hand <= 0; else hand <= hand + 1; end if;
          else
            v_frame <= hand;
            v_loc   <= frame_loc(hand);
            if hand = NF - 1 then hand <= 0; else hand <= hand + 1; end if;
            pt_valid(to_integer(ft_page(hand))) <= '0';
            st := S_XFER;
            fl_act  <= '1';
            fl_page <= m_page;
            fl_loc  <= frame_loc(hand);
            fl_ar   <= 0;
            fl_rn   <= 0;
            fl_wb   <= dirty(hand);
            if dirty(hand) = '1' then
              wb_act  <= '1';
              wb_page <= ft_page(hand);
              wb_loc  <= frame_loc(hand);
              wb_aw   <= 0;
              wb_rd   <= 0;
              wb_wn   <= 0;
              c_wb    <= c_wb + 1;
            end if;
          end if;

        when S_XFER =>
          if fl_act = '0' and wb_act = '0' and b_pend = 0 and fw_v = '0' then
            st := S_MAP;
          end if;

        when S_MAP =>
          pt_mem(to_integer(m_page)) <= std_logic_vector(to_unsigned(v_frame, 9)) & v_loc;
          pt_valid(to_integer(m_page)) <= '1';
          ft_page(v_frame) <= m_page;
          dirty(v_frame) <= '0';
          refb(v_frame)  <= '1';
          c_miss <= c_miss + 1;
          c_fill <= c_fill + 1;
          st := S_RUN;

        when S_FDRAIN =>
          if pipe_empty = '1' then
            fi <= 0;
            st := S_FSCAN;
          end if;

        when S_FSCAN =>
          if fi = NF then
            st := S_FWAITB;
          elsif fi < used and dirty(fi) = '1' then
            dirty(fi) <= '0';
            wb_act  <= '1';
            wb_page <= ft_page(fi);
            wb_loc  <= frame_loc(fi);
            wb_aw   <= 0;
            wb_rd   <= 0;
            wb_wn   <= 0;
            c_wb    <= c_wb + 1;
            st := S_FWB;
          else
            fi <= fi + 1;
          end if;

        when S_FWB =>
          if wb_act = '0' then
            fi <= fi + 1;
            st := S_FSCAN;
          end if;

        when S_FWAITB =>
          if b_pend = 0 and f_cnt = 0 then
            fdone_r <= '1';
            st := S_RUN;
          end if;
      end case;
      state   <= st;
      fl_pend <= fp;

      -------------------------------------------------------------------------
      -- tile lane
      -------------------------------------------------------------------------
      if TILE then
        -- page registers: a request loads the register of its slot
        tr_ms <= '0';
        tw_ms <= '0';
        if i_tr_valid = '1' then
          lo := 0;
          if i_tr_sel = '1' then lo := 1; end if;
          if i_tr_sel2 = '1' then lo := 2; end if;
          trs(lo).pg  <= tr_a(16 downto 8);
          trs(lo).ent <= pt_mem(to_integer(unsigned(tr_a(16 downto 8))));
          trs(lo).pv  <= pt_valid(to_integer(unsigned(tr_a(16 downto 8))));
          if state = S_RUN and st = S_RUN and rdy_r = '1' and miss_now = '0' then
            tr_ms <= not pt_valid(to_integer(unsigned(tr_a(16 downto 8))));
          end if;
        end if;
        if i_tw_valid = '1' then
          lo := 0;
          if i_tw_sel = '1' then lo := 1; end if;
          tws(lo).pg  <= i_tw_addr(16 downto 8);
          tws(lo).ent <= pt_mem(to_integer(unsigned(i_tw_addr(16 downto 8))));
          tws(lo).pv  <= pt_valid(to_integer(unsigned(i_tw_addr(16 downto 8))));
          if state = S_RUN and st = S_RUN and rdy_r = '1' and miss_now = '0' then
            tw_ms <= not pt_valid(to_integer(unsigned(i_tw_addr(16 downto 8))));
          end if;
        end if;
        if state /= S_RUN or st /= S_RUN then
          trs(0).pv <= '0'; trs(1).pv <= '0'; trs(2).pv <= '0'; tws(0).pv <= '0'; tws(1).pv <= '0';
        end if;
        -- read: stage, pipeline, the rows in the order of the tile
        lo := 0;
        if i_tr_sel = '1' then lo := 1; end if;
        if i_tr_sel2 = '1' then lo := 2; end if;
        at_v     <= i_tr_valid and tr_ok;
        at_ra    <= bank_addr(trs(lo).ent(9 downto 0), tr_a(SUBW - 1 downto 0));
        at_frame <= to_integer(unsigned(trs(lo).ent(18 downto 10)));
        at_fold  <= to_unsigned(bank_of(tr_a(16 downto 8), (NBB - 1 downto 0 => '0')) mod 4, 2);
        if at_v = '1' then
          refb(at_frame) <= '1';
        end if;
        tp_v(0) <= at_v;
        tp_f(0) <= at_fold;
        for k in 1 to RD_PIPE loop
          tp_v(k) <= tp_v(k - 1);
          tp_f(k) <= tp_f(k - 1);
        end loop;
        tr_rv <= tp_v(RD_PIPE);
        for r in 0 to 3 loop
          bk := to_integer(to_unsigned(r, 2) xor tp_f(RD_PIPE)) mod NB;
          tr_data(64 * r + 63 downto 64 * r) <= s_q(64 * bk + 63 downto 64 * bk);
        end loop;
        -- write: stage (it holds the tile until the write stage of the word ports is empty)
        if tw_go = '1' then
          tw_v <= '0';
        end if;
        if i_tw_valid = '1' and tw_ok = '1' then
          lo := 0;
          if i_tw_sel = '1' then lo := 1; end if;
          tw_v    <= '1';
          tw_ra   <= bank_addr(tws(lo).ent(9 downto 0), i_tw_addr(SUBW - 1 downto 0));
          tw_fold <= to_unsigned(bank_of(i_tw_addr(16 downto 8), (NBB - 1 downto 0 => '0')) mod 4, 2);
          tw_d    <= i_tw_data;
          tw_b    <= i_tw_be;
          refb(to_integer(unsigned(tws(lo).ent(18 downto 10))))  <= '1';
          dirty(to_integer(unsigned(tws(lo).ent(18 downto 10)))) <= '1';
        end if;
        -- o_tl_quiet: no write is in the unit (the requests of this clock count)
        blk := '0';
        if (take_ext = '1' and i_we = '1') or (a_v = '1' and a_req.we = '1') or h(0).v = '1' then blk := '1'; end if;
        if i_w1_valid = '1' or aw_v = '1' or hw(0).v = '1' or i_w2_valid = '1' or ax_v = '1' or hx(0).v = '1' then
          blk := '1';
        end if;
        if tw_v = '1' or (i_tw_valid = '1' and tw_ok = '1') then blk := '1'; end if;
        for k in 0 to RD_PIPE loop
          if (p(k).v = '1' and p(k).req.we = '1') or pw(k).v = '1' or px(k).v = '1' then blk := '1'; end if;
        end loop;
        if blk = '0' and state = S_RUN and st = S_RUN and qc = 0 and q_cnt = 0 then
          quiet_r <= '1';
        else
          quiet_r <= '0';
        end if;
      end if;

      -- o_ready: only in S_RUN with an empty queue and no flush request, not in the clock of o_flush_done
      if st = S_RUN and state /= S_FWAITB and qc = 0 and fp = '0' and miss_now = '0' then
        rdy_r <= '1';
      else
        rdy_r <= '0';
      end if;

      -- error flag: the clear has no effect on an error of the same clock (set above)
      if i_err_clr = '1' and not ((b_hs and i_axi_bresp /= "00") or
                                  (rready = '1' and i_axi_rvalid = '1' and i_axi_rresp /= "00")) then
        err_r <= '0';
      end if;

      if rst = '1' then
        state    <= S_RUN;
        rdy_r    <= '0';
        q_cnt    <= 0;
        fl_pend  <= '0';
        a_v      <= '0';
        a1_v     <= '0';
        aw_v     <= '0';
        w1_pv    <= '0';
        at_v     <= '0';
        tp_v     <= (others => '0');
        tw_v     <= '0';
        tr_rv    <= '0';
        tr_ms    <= '0';
        tw_ms    <= '0';
        quiet_r  <= '0';
        trs(0).pv <= '0'; trs(1).pv <= '0'; trs(2).pv <= '0'; tws(0).pv <= '0'; tws(1).pv <= '0';
        ax_v     <= '0';
        w2_pv    <= '0';
        r1v      <= '0';
        l1_pv    <= '0';
        for k in 0 to RD_PIPE loop
          p(k).v <= '0';
          p1(k).v <= '0';
          pw(k).v <= '0';
          px(k).v <= '0';
        end loop;
        for k in 0 to HD - 1 loop
          h(k).v <= '0';
          hw(k).v <= '0';
          hx(k).v <= '0';
        end loop;
        rv_r     <= '0';
        pt_valid <= (others => '0');
        dirty    <= (others => '0');
        refb     <= (others => '0');
        used     <= 0;
        hand     <= 0;
        wb_act   <= '0';
        wb_rd_go <= '0';
        fl_act   <= '0';
        fw_v     <= '0';
        er_v     <= (others => '0');
        er_n     <= 0;
        f_cnt    <= 0;
        f_wp     <= 0;
        f_rp     <= 0;
        b_pend   <= 0;
        err_r    <= '0';
        fdone_r  <= '0';
        c_acc    <= (others => '0');
        c_miss   <= (others => '0');
        c_wb     <= (others => '0');
        c_fill   <= (others => '0');
      end if;
    end if;
  end process;

end architecture rtl;
