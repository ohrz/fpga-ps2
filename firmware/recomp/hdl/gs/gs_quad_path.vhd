-------------------------------------------------------------------------------
-- Title      : Four pixel lanes on a banked on-chip store (PLAN_PERFORMANCE, P1 and M2 study)
-- File       : gs_quad_path.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Simulation study of the pixel back end with 4 lanes. The unit takes one aligned
-- 2 x 2 quad in each clock (x and y even, a coverage mask of 4 bits). Pixel p of the
-- quad is (x + p(0), y + p(1)). Four gs_pixel units do the tests and the blend.
-- The memory is gs_pstore with NB = 4 or 8 banks and byte enables.
-- Formats: FRAME PSMCT32, 24, 16, 16S; ZBUF PSMZ32, 24, 16, 16S; FBMSK.
--
-- Why one quad fits into one clock: the word bits 3 to 0 of a pixel are x2 x1 y0 x0
-- in the 32-bit and in the 16-bit layouts (gs_addr inner32, inner16; in 16-bit formats
-- byte address bit 1 is x3, the same for the 4 pixels of an aligned quad).
-- Thus the 4 words of a quad are base + p.
-- A store row has 2 words (lane = word bit 0), so a quad is 2 rows, R0 and R0 + 1.
-- Bank of a row: bank = (k xor rot) & row(0), k = row(1) (NB = 4) or row(2 downto 1)
-- (NB = 8), rot = page(0) or page(1 downto 0) if ROTATE.
-- R0 is even, so the quad uses one bank pair (2 k, 2 k + 1) with the same index.
-- The frame word and the Z word of a pixel have the same row in their pages.
-- Without the rotation they use the same bank pair. With the rotation they use
-- different pairs if the frame page and the Z page differ in the low page bits
-- (1 bit for NB = 4, 2 bits for NB = 8). That difference is the difference of FBP/32
-- and ZBP/32 for all pixels of a primitive (the same page offset is added to both).
-- This is true only if frame and Z have the same pixel width (same page height).
-- For mixed widths (for example PSMCT32 with PSMZ16) the unit always uses CONF.
--
-- Schedule: CONF = (the frame reads and the Z reads, or the frame writes and the Z
-- writes, use the same bank pair). CONF = '0': initiation interval 1 (4 pixels in
-- each clock). CONF = '1': interval 2, the frame rows go first, then the Z rows.
-- Edges (e0 = input handshake): e0 gs_addr and stage A, e1 stage S, e2 reads
-- (and e3 for the Z rows if CONF), launch of gs_pixel at the last read + RD_PIPE + 1,
-- writes one clock after the gs_pixel result (Z rows one clock later if CONF).
-- Order: a quad of the same primitive never reads a word that an earlier quad of the
-- same primitive writes (different pixels). Quad scoreboard (SB = true): stage S compares
-- the row pairs that its quad reads with the row pairs of all quads that have a write
-- pending (launch line d, write line w, delayed Z write zw_q). The key is the even bank,
-- the index and the halfword bit (16-bit formats write a halfword with byte enables, so
-- the other half is no conflict). Frame and Z keys are compared in all four combinations.
-- If a key is equal, stage S waits and the input takes no quad. Thus the next primitive
-- can start without o_idle. SB = false: the caller waits for o_idle between primitives.
--
-- Page table (PAGED = true): ptab gives the local frame of each GS page (512 pages).
-- Stage S finds the frames of its quad in each clock. If a page has no frame, stage S
-- waits. The page engine runs while the pipeline runs (see p_pe). It selects a victim (a
-- free frame first, else the oldest frame, never a frame of the quad in stage S), waits
-- until no quad uses the victim, then writes it to the DDR (if dirty) and reads the new page
-- (C_BASE + page * 8192, 32 AXI bursts of 16 beats) at the same time. i_pf_* gives prefetch
-- hints: the engine loads a hinted page if no demand miss waits and a frame is older than
-- PF_AGE clocks. i_flush writes all dirty frames.
-- PAGED = false: identity frame map (local frame = GS page mod FRAMES, no DDR).
--
-- The alpha test, DATE, PABE and FBA ports go to gs_pixel (default: off). The unit always reads both words.
-- The host port (i_h_*) is for the testbench. Use it only if o_idle.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_quad_path is
  generic (
    NB      : positive := 8;                    -- banks: 4 or 8
    ROTATE  : boolean := true;                  -- bank rotation with the low page bits
    FRAMES  : positive := 16;                   -- local frames (pages) of the store
    RD_PIPE : natural range 0 to 2 := 1;        -- extra read registers of gs_pstore
    SB      : boolean := true;                  -- quad scoreboard (false: the caller waits for o_idle)
    PAGED   : boolean := false;                 -- page table and DDR (AXI) instead of the identity map
    PF_AGE  : natural := 256;                   -- PAGED: a prefetch replaces only frames older than this (clocks)
    TLINE   : boolean := false;                 -- texture port reads lines of 16 words (o_t_line)
    FRAMES_B : natural := 0;                    -- the last FRAMES_B of the FRAMES local frames are in BRAM (others URAM)
    C_BASE  : std_logic_vector(31 downto 0) := x"00000000"   -- AXI address of the GS memory
  );
  port (
    clk, rst   : in  std_logic;
    -- quad input
    i_valid    : in  std_logic;
    o_ready    : out std_logic;
    i_x, i_y   : in  std_logic_vector(10 downto 0);   -- even
    i_mask     : in  std_logic_vector(3 downto 0);
    i_rgba     : in  std_logic_vector(127 downto 0);  -- pixel p: bits 32 * p + 31 downto 32 * p
    i_z        : in  std_logic_vector(127 downto 0);
    -- registers of one context (constant while o_idle = '0')
    i_fbp      : in  std_logic_vector(13 downto 0);   -- FRAME FBP in 64-word blocks (gs_addr i_bp)
    i_zbp      : in  std_logic_vector(13 downto 0);
    i_fbw      : in  std_logic_vector(5 downto 0);
    i_fpsm     : in  std_logic_vector(5 downto 0);    -- 00, 01, 02, 0A (30, 31, 32, 3A as frame too)
    i_zpsm     : in  std_logic_vector(3 downto 0);    -- ZBUF PSM bits 27..24 (0, 1, 2, A)
    i_fbmsk    : in  std_logic_vector(31 downto 0);
    i_zte      : in  std_logic;
    i_ztst     : in  std_logic_vector(1 downto 0);
    i_zmsk     : in  std_logic;
    i_abe      : in  std_logic;
    i_a_sel, i_b_sel, i_c_sel, i_d_sel : in std_logic_vector(1 downto 0);
    i_fix      : in  std_logic_vector(7 downto 0);
    i_colclamp : in  std_logic;
    -- alpha test, DATE, PABE and FBA (gs_pixel, the unit reads the frame word and the Z word of each pixel)
    i_ate      : in  std_logic := '0';
    i_atst     : in  std_logic_vector(2 downto 0) := "001";
    i_aref     : in  std_logic_vector(7 downto 0) := x"00";
    i_afail    : in  std_logic_vector(1 downto 0) := "00";
    i_date     : in  std_logic := '0';
    i_datm     : in  std_logic := '0';
    i_pabe     : in  std_logic := '0';
    i_fba      : in  std_logic := '0';
    o_conf     : out std_logic;                       -- '1': interval 2 for this context
    o_idle     : out std_logic;
    o_q_idle   : out std_logic;                       -- '1': no quad in the unit (all quad writes are in the store)
    -- host port (testbench): one word, only while o_idle = '1'
    i_h_we, i_h_re : in std_logic;
    i_h_addr   : in  std_logic_vector(19 downto 0);   -- word address
    i_h_wd     : in  std_logic_vector(31 downto 0);
    o_h_valid  : out std_logic;
    o_h_rd     : out std_logic_vector(31 downto 0);
    -- PAGED: flush (write all dirty frames to the DDR), counters. From i_flush to o_flush_done the unit takes no
    -- quad and no client write (client reads go on). The flush starts when the quads and the client writes are done.
    i_flush    : in  std_logic := '0';
    o_flush_done : out std_logic;
    o_cnt_miss : out std_logic_vector(31 downto 0);
    o_cnt_wb   : out std_logic_vector(31 downto 0);
    o_cnt_pf   : out std_logic_vector(31 downto 0);
    -- PAGED: prefetch hints (GS page numbers), a FIFO of 8 entries
    i_pf_valid : in  std_logic := '0';
    i_pf_page  : in  std_logic_vector(8 downto 0) := (others => '0');
    o_pf_ready : out std_logic;
    -- texture read port (gs_quad_tex): one word, responses in order RD_PIPE + 1 clocks after the
    -- handshake. Lowest priority (the banks that stage S and the page engine do not read).
    -- PAGED: a texture page that is not on chip is a miss for the page engine.
    -- TLINE = true: i_t_addr is the first word of a line (bits 3..0 = 0). The unit reads the 8 rows
    -- of the line (NB = 8: one row in each bank, thus one clock if the banks are free) and gives
    -- the 16 words on o_t_line with o_t_rsp. One request at a time.
    i_t_valid  : in  std_logic := '0';
    i_t_addr   : in  std_logic_vector(19 downto 0) := (others => '0');
    o_t_ready  : out std_logic;
    o_t_rsp    : out std_logic;
    o_t_data   : out std_logic_vector(31 downto 0);
    o_t_line   : out std_logic_vector(511 downto 0);
    o_cnt_tmiss : out std_logic_vector(31 downto 0);
    -- client port (the port of gs_pcache, for gs_memarb): one word read or write in each clock, in order.
    -- The requests go into an input FIFO of 2 entries. o_c_ready = '1' while the FIFO has a free entry (a
    -- register value). A read gives o_c_rvalid and o_c_rdata RD_PIPE + 1 clocks after it leaves the FIFO,
    -- thus 1 + RD_PIPE + 1 clocks or more after the handshake. A write is a read, a merge (i_c_be and i_c_nmask
    -- as gs_mem) and a write. A read after a write sees the new data. A write in the FIFO stops new quads.
    -- Priority: below stage S, above the texture port and the page engine reads.
    -- A write is taken only if no quad is in the unit, and a quad waits for the writes of the port.
    -- PAGED: a page that is not on chip is a miss for the page engine.
    i_c_valid  : in  std_logic := '0';
    o_c_ready  : out std_logic;
    i_c_we     : in  std_logic := '0';
    i_c_addr   : in  std_logic_vector(19 downto 0) := (others => '0');
    i_c_wdata  : in  std_logic_vector(31 downto 0) := (others => '0');
    i_c_be     : in  std_logic_vector(3 downto 0) := (others => '1');
    i_c_nmask  : in  std_logic_vector(7 downto 0) := (others => '1');
    o_c_rvalid : out std_logic;
    o_c_rdata  : out std_logic_vector(31 downto 0);
    o_cnt_cmiss : out std_logic_vector(31 downto 0);
    -- PAGED: AXI4 master, 128-bit data, INCR bursts of 16 beats
    o_axi_araddr  : out std_logic_vector(31 downto 0);
    o_axi_arlen   : out std_logic_vector(7 downto 0);
    o_axi_arsize  : out std_logic_vector(2 downto 0);
    o_axi_arburst : out std_logic_vector(1 downto 0);
    o_axi_arvalid : out std_logic;
    i_axi_arready : in  std_logic := '0';
    i_axi_rdata   : in  std_logic_vector(127 downto 0) := (others => '0');
    i_axi_rlast   : in  std_logic := '0';
    i_axi_rvalid  : in  std_logic := '0';
    o_axi_rready  : out std_logic;
    o_axi_awaddr  : out std_logic_vector(31 downto 0);
    o_axi_awlen   : out std_logic_vector(7 downto 0);
    o_axi_awsize  : out std_logic_vector(2 downto 0);
    o_axi_awburst : out std_logic_vector(1 downto 0);
    o_axi_awvalid : out std_logic;
    i_axi_awready : in  std_logic := '0';
    o_axi_wdata   : out std_logic_vector(127 downto 0);
    o_axi_wstrb   : out std_logic_vector(15 downto 0);
    o_axi_wlast   : out std_logic;
    o_axi_wvalid  : out std_logic;
    i_axi_wready  : in  std_logic := '0';
    i_axi_bvalid  : in  std_logic := '0';
    o_axi_bready  : out std_logic
  );
end entity gs_quad_path;

architecture rtl of gs_quad_path is

  constant PIX_LAT : natural := 7;
  constant LD      : natural := RD_PIPE + 1;          -- last read edge to the launch edge

  -- row place in the store: bank of row R0 (even), index in the bank
  -- place_of gives the bank of the row of the word (word bit 1 included). For a quad base
  -- word (bit 1 = 0) this is the even bank of the pair.
  type place_t is record
    bank : natural range 0 to NB - 1;
    idx  : unsigned(18 downto 0);
    br   : std_logic;                                 -- '1': the frame is in BRAM (gs_pstore address bit 19)
  end record;
  -- gs_pstore address slice of a place
  function slot (pl : place_t) return std_logic_vector is
  begin
    return pl.br & std_logic_vector(pl.idx);
  end function;

  -- place of a word in local frame frm: the bank comes from the word and the GS page bits,
  -- the index from the frame. Pixels, page fills and write-backs use this one rule.
  function place_fr (word : unsigned(19 downto 0); frm : natural) return place_t is
    variable p   : place_t;
    variable rot : std_logic := '0';
    variable rot2 : unsigned(1 downto 0) := "00";
    variable k2  : unsigned(1 downto 0);
    variable fr  : unsigned(11 downto 0);
  begin
    p.br := '0';
    if frm >= FRAMES - FRAMES_B then
      p.br := '1'; fr := to_unsigned(frm - (FRAMES - FRAMES_B), 12);
    else
      fr := to_unsigned(frm, 12);
    end if;
    if NB = 4 then
      if ROTATE then rot := word(11); end if;        -- page bit 0
      p.bank := to_integer(unsigned'((word(2) xor rot) & word(1)));
      p.idx := fr(10 downto 0) & word(10 downto 3);  -- frame, row bits 9..2
    else
      if ROTATE then rot2 := word(12 downto 11); end if;   -- page bits 1..0
      k2 := word(3 downto 2) xor rot2;
      p.bank := to_integer(k2 & word(1));
      p.idx := fr & word(10 downto 4);               -- frame, row bits 9..3
    end if;
    return p;
  end function;

  -- identity map (PAGED = false): local frame = GS page mod FRAMES
  function place_of (word : unsigned(19 downto 0)) return place_t is
  begin
    return place_fr(word, to_integer(word(19 downto 11)) mod FRAMES);
  end function;

  type quad_t is record
    v      : std_logic;
    mask   : std_logic_vector(3 downto 0);
    rgba   : std_logic_vector(127 downto 0);
    z      : std_logic_vector(127 downto 0);
    fpl    : place_t;                                 -- frame row pair (bank of R0, R0 + 1 is bank + 1)
    zpl    : place_t;
    fhi    : std_logic;                               -- byte address bit 1 (16-bit formats)
    zhi    : std_logic;
    pl     : std_logic;                               -- stage A: fw, zw, fhi, zhi are valid
    fw, zw : unsigned(19 downto 0);                   -- word address of the frame and the Z quad base
    pv     : std_logic;                               -- stage S: fpl and zpl are valid (pages on chip)
    ffr, zfr : natural range 0 to FRAMES - 1;         -- local frames of fpl and zpl
  end record;
  constant QZ : quad_t := (v => '0', mask => (others => '0'), rgba => (others => '0'),
    z => (others => '0'), fpl => (0, (others => '0'), '0'), zpl => (0, (others => '0'), '0'), fhi => '0', zhi => '0',
    pl => '0', fw => (others => '0'), zw => (others => '0'), pv => '0', ffr => 0, zfr => 0);

  -- page table (GS page -> local frame) and frame table (PAGED)
  type pte_t is record
    v  : std_logic;
    fr : natural range 0 to FRAMES - 1;
  end record;
  type ptab_t is array (0 to 511) of pte_t;
  type fte_t is record
    v, dirty : std_logic;
    page : natural range 0 to 511;
    t    : unsigned(31 downto 0);                     -- clock of the last use (LRU)
  end record;
  type ftab_t is array (0 to FRAMES - 1) of fte_t;

  -- scoreboard key of a row pair: even bank, index, halfword bit
  function key_of (pl : place_t; hi : std_logic) return unsigned is
  begin
    return to_unsigned(pl.bank / 2, 2) & pl.idx & hi;
  end function;
  type qpipe_t is array (natural range <>) of quad_t;

  signal nf, nz, wf, wz, conf, overlap, mixw : std_logic;
  signal a_q, s_q   : quad_t := QZ;
  signal ph         : std_logic := '0';              -- '1': Z rows of a CONF quad
  signal skip       : std_logic := '0';              -- '1': input waits one clock (CONF)
  signal take       : std_logic;
  signal a_free, haz : std_logic;
  signal fa_addr, za_addr : std_logic_vector(21 downto 0);
  signal d          : qpipe_t(1 to LD) := (others => QZ);
  signal w          : qpipe_t(1 to PIX_LAT) := (others => QZ);
  signal re         : std_logic_vector(NB - 1 downto 0);
  signal ra         : std_logic_vector(NB * 20 - 1 downto 0);
  signal q, q_d     : std_logic_vector(NB * 64 - 1 downto 0);
  signal we         : std_logic_vector(2 * NB - 1 downto 0);
  signal wa         : std_logic_vector(NB * 20 - 1 downto 0);
  signal wd         : std_logic_vector(NB * 64 - 1 downto 0);
  signal wbe        : std_logic_vector(NB * 8 - 1 downto 0);
  signal zpsm6      : std_logic_vector(5 downto 0);
  signal issue_last : std_logic;
  signal old_fb, old_z : std_logic_vector(127 downto 0);
  signal p_v, p_fwe, p_zwe : std_logic_vector(3 downto 0);
  signal p_fd, p_zd : std_logic_vector(127 downto 0);
  type be_t is array (0 to 3) of std_logic_vector(3 downto 0);
  signal p_fbe, p_zbe : be_t;
  signal zw_q       : quad_t := QZ;                  -- Z write of a CONF quad, one clock later
  signal zw_we      : std_logic_vector(3 downto 0) := (others => '0');
  signal zw_d       : std_logic_vector(127 downto 0) := (others => '0');
  signal zw_be      : be_t := (others => (others => '0'));
  signal h_pl       : place_t;
  type hsel_t is array (0 to RD_PIPE) of std_logic_vector(4 downto 0);   -- valid, bank (3), lane
  signal h_sel      : hsel_t := (others => (others => '0'));

  -- PAGED: tables and the page engine
  signal ptab       : ptab_t := (others => ('0', 0));
  signal ftab       : ftab_t := (others => ('0', '0', 0, (others => '0')));
  signal zneed      : std_logic;
  -- frames of the quad in s_q, one clock late (the scan of PE_SCAN keeps them free; PE_DRAIN checks the use)
  signal ex_fv, ex_zv : std_logic := '0';
  signal ex_ffr, ex_zfr : natural range 0 to FRAMES - 1 := 0;
  type pe_st_t is (PE_IDLE, PE_SCAN, PE_INV, PE_DRAIN, PE_MOVE, PE_UPD, PE_FLS);
  signal pe         : pe_st_t := PE_IDLE;
  signal pe_page    : natural range 0 to 511 := 0;    -- page to load
  signal pe_frame   : natural range 0 to FRAMES - 1 := 0;
  signal pe_wbpage  : natural range 0 to 511 := 0;    -- page of the write-back
  signal pe_pf      : std_logic := '0';               -- the load is a prefetch
  signal pe_wb      : std_logic := '0';               -- PE_MOVE: write-back of the frame
  signal pe_fill    : std_logic := '0';               -- PE_MOVE: fill of the frame
  signal hand       : natural range 0 to FRAMES - 1 := 0;   -- flush scan
  signal sc_k, sc_best : natural range 0 to FRAMES - 1 := 0;
  signal sc_found, sc_free : std_logic := '0';
  signal sc_age     : unsigned(31 downto 0) := (others => '0');
  signal tnow       : unsigned(31 downto 0) := (others => '0');
  signal pe_re, pe_we, pe_rrdy : std_logic := '0';
  signal pe_rpl, pe_wpl : place_t;
  signal pe_wd      : std_logic_vector(127 downto 0);
  signal sr_m, pw_m : std_logic_vector(NB - 1 downto 0);   -- banks that stage S reads, that the pixels write
  signal dmiss      : std_logic;                      -- stage S waits for a page
  signal dpage      : natural range 0 to 511;
  signal rd_n, wq_n : natural range 0 to 512 := 0;    -- write-back: beats read, in flight + FIFO
  signal aw_n, ar_n, b_n : natural range 0 to 32 := 0;
  signal w_n, r_n   : natural range 0 to 512 := 0;
  type rpv_t is array (0 to RD_PIPE) of std_logic;
  type rpb_t is array (0 to RD_PIPE) of natural range 0 to NB - 1;
  signal rp_v       : rpv_t := (others => '0');
  signal rp_b       : rpb_t := (others => 0);
  type wf_t is array (0 to 15) of std_logic_vector(127 downto 0);
  signal wfifo      : wf_t;
  signal wf_rp, wf_wp : natural range 0 to 15 := 0;
  signal wf_cnt     : natural range 0 to 16 := 0;
  type hf_t is array (0 to 7) of natural range 0 to 511;
  signal hf         : hf_t := (others => 0);          -- prefetch hint FIFO
  signal hf_rp, hf_wp : natural range 0 to 7 := 0;
  signal hf_n       : natural range 0 to 8 := 0;
  signal flush_req, flush_done_q : std_logic := '0';
  signal fl_on      : std_logic := '0';              -- PAGED: from i_flush to o_flush_done (no quad, no client write)
  signal cnt_miss, cnt_wb, cnt_pf, cnt_tmiss : unsigned(31 downto 0) := (others => '0');
  -- texture read port
  signal t_pl       : place_t;
  signal t_go, tmiss : std_logic;
  signal tpage      : natural range 0 to 511;
  signal t_sel      : hsel_t := (others => (others => '0'));
  signal t_rsp_q    : std_logic := '0';
  signal t_data_q   : std_logic_vector(31 downto 0) := (others => '0');
  -- TLINE: line reader
  type tlpl_t is array (0 to 7) of place_t;
  signal tl_pl      : tlpl_t;
  signal tl_busy, tl_rsp_q : std_logic := '0';
  signal tl_addr    : unsigned(19 downto 0) := (others => '0');
  signal tl_iss, tl_cap, tl_rd : std_logic_vector(7 downto 0) := (others => '0');
  type tlp_t is array (0 to RD_PIPE) of std_logic_vector(7 downto 0);
  signal tl_pipe    : tlp_t := (others => (others => '0'));
  signal tl_data    : std_logic_vector(511 downto 0) := (others => '0');
  signal pipe_empty : std_logic;
  -- client port
  function merge (old : std_logic_vector(31 downto 0); dd : std_logic_vector(31 downto 0);
                  be : std_logic_vector(3 downto 0); nm : std_logic_vector(7 downto 0))
    return std_logic_vector is
    variable r : std_logic_vector(31 downto 0) := old;
  begin
    for n in 0 to 7 loop
      if be(n / 2) = '1' and nm(n) = '1' then r(4 * n + 3 downto 4 * n) := dd(4 * n + 3 downto 4 * n); end if;
    end loop;
    return r;
  end function;
  type creq_t is record
    v, we : std_logic;
    addr  : std_logic_vector(19 downto 0);
    pl    : place_t;
    fr    : natural range 0 to FRAMES - 1;
    wdata : std_logic_vector(31 downto 0);
    be    : std_logic_vector(3 downto 0);
    nm    : std_logic_vector(7 downto 0);
  end record;
  constant CZ : creq_t := ('0', '0', (others => '0'), (0, (others => '0'), '0'), 0, (others => '0'), (others => '0'),
                           (others => '0'));
  type cpipe_t is array (0 to RD_PIPE) of creq_t;
  type chist_t is array (0 to RD_PIPE + 1) of creq_t;   -- ch(0) is the write stage, the newest entry
  signal cp         : cpipe_t := (others => CZ);
  signal ch         : chist_t := (others => CZ);
  signal c_pl       : place_t;
  signal c_go, cmiss, c_wbusy, c_busy : std_logic;
  -- input FIFO of the client port (2 entries): o_c_ready is a register value, not a function of the banks
  type cq_e_t is record
    we : std_logic;
    addr : std_logic_vector(19 downto 0);
    wd : std_logic_vector(31 downto 0);
    be : std_logic_vector(3 downto 0);
    nm : std_logic_vector(7 downto 0);
  end record;
  type cq_t is array (0 to 1) of cq_e_t;
  signal cq : cq_t := (others => ('0', (others => '0'), (others => '0'), (others => '0'), (others => '0')));
  signal cq_n : natural range 0 to 2 := 0;
  signal cq_v, cq_rdy : std_logic;
  signal cpage      : natural range 0 to 511;
  signal cfr        : natural range 0 to FRAMES - 1;
  signal c_rv       : std_logic := '0';
  signal c_rd       : std_logic_vector(31 downto 0) := (others => '0');
  signal cnt_cmiss  : unsigned(31 downto 0) := (others => '0');

begin

  -- reads and writes that the context needs
  nf <= '1' when i_abe = '1' or i_fbmsk /= x"00000000" else '0';   -- destination word needed
  nz <= i_zte when i_ztst(1) = '1' else '0';         -- GEQUAL, GREATER
  wf <= '1';
  wz <= i_zte and not i_zmsk;                        -- ZTE = 0: no Z write (gs_ztest)
  -- Frame and Z of different pixel widths have different page heights (32 and 64 lines).
  -- Then the page difference changes with y, and the rule above does not apply: CONF.
  mixw <= '1' when (i_fpsm(1) = '1') /= (i_zpsm(1) = '1') else '0';
  overlap <= '1' when not ROTATE or mixw = '1' or (NB = 4 and i_fbp(5) = i_zbp(5)) or
                      (NB = 8 and i_fbp(6 downto 5) = i_zbp(6 downto 5)) else '0';
  zpsm6 <= "11" & i_zpsm;
  zneed <= nz or wz;
  conf <= overlap and ((nf and nz) or (wf and wz));
  o_conf <= conf;

  -- stage A can give its quad to stage S
  a_free  <= '1' when a_q.v = '0' or s_q.v = '0' or issue_last = '1' else '0';
  take    <= i_valid and not skip and not rst and a_free and not c_wbusy and not fl_on;
  o_ready <= not skip and not rst and a_free and not c_wbusy and not fl_on;

  -- quad scoreboard: a read of stage S against the pending writes
  p_sb : process (all)
    variable kf, kz, wkf, wkz : unsigned(21 downto 0);
    variable h : std_logic;
    procedure chk (e : quad_t; zwr : std_logic) is
    begin
      if e.v = '1' then
        wkf := key_of(e.fpl, e.fhi);
        wkz := key_of(e.zpl, e.zhi);
        if (nf = '1' and (kf = wkf or (zwr = '1' and kf = wkz))) or
           (nz = '1' and ((zwr = '1' and kz = wkz) or kz = wkf)) then
          h := '1';
        end if;
      end if;
    end procedure;
  begin
    h := '0';
    kf := key_of(s_q.fpl, s_q.fhi);
    kz := key_of(s_q.zpl, s_q.zhi);
    if SB and s_q.v = '1' then
      for k in 1 to LD loop chk(d(k), wz); end loop;
      for k in 1 to PIX_LAT loop chk(w(k), wz); end loop;
      chk(zw_q, wz);
    end if;
    -- CONF: the check at ph = 0 covers the frame rows and the Z rows. At ph = 1 the Z read must
    -- follow the frame read in the next clock (q_d), and no new write can come in front of it.
    if PAGED and s_q.v = '1' and s_q.pv = '0' then h := '1'; end if;   -- a page is not on chip
    if ph = '1' then h := '0'; end if;
    haz <= h;
  end process;

  u_fa : entity work.gs_addr
    port map (clk => clk, i_valid => take, i_psm => i_fpsm, i_bp => i_fbp, i_bw => i_fbw,
      i_x => i_x, i_y => i_y, o_valid => open, o_addr => fa_addr, o_nibble => open, o_size => open);
  u_za : entity work.gs_addr
    port map (clk => clk, i_valid => take, i_psm => zpsm6, i_bp => i_zbp, i_bw => i_fbw,
      i_x => i_x, i_y => i_y, o_valid => open, o_addr => za_addr, o_nibble => open, o_size => open);

  -- read ports: stage S gives the rows of its quad, the host port uses an idle store
  issue_last <= s_q.v and not haz and (not conf or ph);
  p_read : process (all)
    variable pl : place_t;
  begin
    re <= (others => '0'); ra <= (others => '0');
    if s_q.v = '1' and haz = '0' then
      if nf = '1' and ph = '0' then
        for k in 0 to 1 loop
          re(s_q.fpl.bank + k) <= '1';
          ra(20 * (s_q.fpl.bank + k) + 19 downto 20 * (s_q.fpl.bank + k)) <= slot(s_q.fpl);
        end loop;
      end if;
      if nz = '1' and (conf = '0' or ph = '1') then
        for k in 0 to 1 loop
          re(s_q.zpl.bank + k) <= '1';
          ra(20 * (s_q.zpl.bank + k) + 19 downto 20 * (s_q.zpl.bank + k)) <= slot(s_q.zpl);
        end loop;
      end if;
    end if;
    -- the page engine reads only banks that stage S does not read (sr_m)
    if pe_re = '1' then
      for k in 0 to 1 loop
        re(pe_rpl.bank + k) <= '1';
        ra(20 * (pe_rpl.bank + k) + 19 downto 20 * (pe_rpl.bank + k)) <= slot(pe_rpl);
      end loop;
    end if;
    if TLINE then
      for j in 0 to 7 loop
        if tl_rd(j) = '1' then
          re(tl_pl(j).bank) <= '1';
          ra(20 * tl_pl(j).bank + 19 downto 20 * tl_pl(j).bank) <= slot(tl_pl(j));
        end if;
      end loop;
    end if;
    if c_go = '1' then
      re(c_pl.bank) <= '1';
      ra(20 * c_pl.bank + 19 downto 20 * c_pl.bank) <= slot(c_pl);
    end if;
    if t_go = '1' then
      re(t_pl.bank) <= '1';
      ra(20 * t_pl.bank + 19 downto 20 * t_pl.bank) <= slot(t_pl);
    elsif i_h_re = '1' and s_q.v = '0' and pe_re = '0' then
      pl := place_of(unsigned(i_h_addr));          -- bank of the row of this word
      re(pl.bank) <= '1';
      ra(20 * pl.bank + 19 downto 20 * pl.bank) <= slot(pl);
    end if;
  end process;
  h_pl <= place_of(unsigned(i_h_addr));

  -- banks of the stage S reads and of the pixel writes in this clock (the page engine uses the others)
  p_mask : process (all)
    variable r, wm : std_logic_vector(NB - 1 downto 0);
  begin
    r := (others => '0'); wm := (others => '0');
    if s_q.v = '1' and haz = '0' then
      if nf = '1' and ph = '0' then r(s_q.fpl.bank) := '1'; r(s_q.fpl.bank + 1) := '1'; end if;
      if nz = '1' and (conf = '0' or ph = '1') then r(s_q.zpl.bank) := '1'; r(s_q.zpl.bank + 1) := '1'; end if;
    end if;
    if w(PIX_LAT).v = '1' then
      for p in 0 to 3 loop
        if p_fwe(p) = '1' then wm(w(PIX_LAT).fpl.bank + p / 2) := '1'; end if;
        if p_zwe(p) = '1' and conf = '0' then wm(w(PIX_LAT).zpl.bank + p / 2) := '1'; end if;
      end loop;
    end if;
    if zw_q.v = '1' then
      for p in 0 to 3 loop
        if zw_we(p) = '1' then wm(zw_q.zpl.bank + p / 2) := '1'; end if;
      end loop;
    end if;
    if ch(0).v = '1' then wm(ch(0).pl.bank) := '1'; end if;
    sr_m <= r; pw_m <= wm;
  end process;

  -- texture read: place of the word, free bank (not stage S, not the page engine)
  tpage <= to_integer(tl_addr(19 downto 11)) when TLINE else to_integer(unsigned(i_t_addr(19 downto 11)));
  t_pl  <= place_fr(unsigned(i_t_addr), ptab(tpage).fr) when PAGED else place_of(unsigned(i_t_addr));
  tmiss <= '1' when PAGED and TLINE and tl_busy = '1' and tl_iss /= x"FF" and ptab(tpage).v = '0' else
           '1' when PAGED and not TLINE and i_t_valid = '1' and ptab(tpage).v = '0' else '0';
  t_go  <= '1' when not TLINE and i_t_valid = '1' and rst = '0' and (not PAGED or ptab(tpage).v = '1') and sr_m(t_pl.bank) = '0' and
                    not (c_go = '1' and t_pl.bank = c_pl.bank) and
                    not (pe_re = '1' and (t_pl.bank = pe_rpl.bank or t_pl.bank = pe_rpl.bank + 1)) else '0';
  o_t_ready <= t_go when not TLINE else (i_t_valid and not tl_busy and not rst);
  o_t_rsp   <= tl_rsp_q when TLINE else t_rsp_q;
  o_t_data  <= t_data_q;
  o_t_line  <= tl_data;

  -- TLINE: rows of the line that are read in this clock (free banks, the page on chip)
  p_tl : process (all)
    variable used : std_logic_vector(NB - 1 downto 0);
    variable pl : place_t;
    variable w : unsigned(19 downto 0);
  begin
    used := sr_m;
    if pe_re = '1' then used(pe_rpl.bank) := '1'; used(pe_rpl.bank + 1) := '1'; end if;
    if c_go = '1' then used(c_pl.bank) := '1'; end if;
    tl_rd <= (others => '0');
    for j in 0 to 7 loop
      w := tl_addr + 2 * j;
      if PAGED then pl := place_fr(w, ptab(tpage).fr); else pl := place_of(w); end if;
      tl_pl(j) <= pl;
      if TLINE and tl_busy = '1' and tl_iss(j) = '0' and (not PAGED or ptab(tpage).v = '1') and used(pl.bank) = '0' then
        tl_rd(j) <= '1'; used(pl.bank) := '1';
      end if;
    end loop;
  end process;
  o_cnt_tmiss <= std_logic_vector(cnt_tmiss);
  p_tsel : process (clk)
    variable b, l : natural;
  begin
    if rising_edge(clk) then
      t_sel(0) <= t_go & std_logic_vector(to_unsigned(t_pl.bank, 3)) & i_t_addr(0);
      for k in 1 to RD_PIPE loop t_sel(k) <= t_sel(k - 1); end loop;
      t_rsp_q <= t_sel(RD_PIPE)(4);
      -- TLINE: issue, capture, response
      tl_pipe(0) <= tl_rd;
      for k in 1 to RD_PIPE loop tl_pipe(k) <= tl_pipe(k - 1); end loop;
      tl_rsp_q <= '0';
      if TLINE then
        for j in 0 to 7 loop
          if tl_pipe(RD_PIPE)(j) = '1' then
            tl_data(64 * j + 63 downto 64 * j) <= q(64 * tl_pl(j).bank + 63 downto 64 * tl_pl(j).bank);
          end if;
        end loop;
        tl_iss <= tl_iss or tl_rd;
        tl_cap <= tl_cap or tl_pipe(RD_PIPE);
        if tl_busy = '1' and (tl_cap or tl_pipe(RD_PIPE)) = x"FF" then
          tl_rsp_q <= '1'; tl_busy <= '0';
        elsif tl_busy = '0' and i_t_valid = '1' then
          tl_busy <= '1'; tl_addr <= unsigned(i_t_addr(19 downto 4)) & "0000";
          tl_iss <= (others => '0'); tl_cap <= (others => '0');
        end if;
      end if;
      b := to_integer(unsigned(t_sel(RD_PIPE)(3 downto 1))); l := to_integer(unsigned(t_sel(RD_PIPE)(0 downto 0)));
      t_data_q <= q(64 * b + 32 * l + 31 downto 64 * b + 32 * l);
      if rst = '1' then
        for k in 0 to RD_PIPE loop t_sel(k)(4) <= '0'; tl_pipe(k) <= (others => '0'); end loop;
        t_rsp_q <= '0'; tl_busy <= '0'; tl_rsp_q <= '0';
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- client port
  ---------------------------------------------------------------------------
  -- input FIFO: the request at the head (cq(0)) goes with c_go
  cq_v   <= '1' when cq_n > 0 else '0';
  cq_rdy <= '1' when cq_n < 2 and rst = '0' else '0';
  p_cq : process (clk)
    variable n : natural range 0 to 2;
    variable e : cq_e_t;
  begin
    if rising_edge(clk) then
      n := cq_n;
      e := (i_c_we, i_c_addr, i_c_wdata, i_c_be, i_c_nmask);
      if c_go = '1' then
        cq(0) <= cq(1); n := n - 1;
      end if;
      if i_c_valid = '1' and cq_rdy = '1' then
        cq(n) <= e; n := n + 1;
      end if;
      cq_n <= n;
      if rst = '1' then cq_n <= 0; end if;
    end if;
  end process;
  cpage <= to_integer(unsigned(cq(0).addr(19 downto 11)));
  cfr   <= ptab(cpage).fr when PAGED else to_integer(unsigned(cq(0).addr(19 downto 11))) mod FRAMES;
  c_pl  <= place_fr(unsigned(cq(0).addr), ptab(cpage).fr) when PAGED else place_of(unsigned(cq(0).addr));
  cmiss <= '1' when PAGED and cq_v = '1' and ptab(cpage).v = '0' else '0';
  c_go  <= '1' when cq_v = '1' and rst = '0' and (not PAGED or ptab(cpage).v = '1') and sr_m(c_pl.bank) = '0' and
                    not (pe_re = '1' and (c_pl.bank = pe_rpl.bank or c_pl.bank = pe_rpl.bank + 1)) and
                    (cq(0).we = '0' or (pipe_empty = '1' and s_q.v = '0' and a_q.v = '0' and fl_on = '0')) else '0';
  o_c_ready   <= cq_rdy;
  o_c_rvalid  <= c_rv;
  o_c_rdata   <= c_rd;
  o_cnt_cmiss <= std_logic_vector(cnt_cmiss);
  p_cbusy : process (all)
    variable wb, b : std_logic;
  begin
    wb := ch(0).v; b := ch(0).v or c_rv or cq_v;
    -- a write in the input FIFO also stops new quads (the order of gs_memarb and gs_core)
    for k in 0 to 1 loop
      if k < cq_n and cq(k).we = '1' then wb := '1'; end if;
    end loop;
    for k in 0 to RD_PIPE loop
      wb := wb or (cp(k).v and cp(k).we);
      b := b or cp(k).v;
    end loop;
    for k in 1 to RD_PIPE + 1 loop b := b or ch(k).v; end loop;
    c_wbusy <= wb; c_busy <= b;
  end process;
  p_client : process (clk)
    variable base : std_logic_vector(31 downto 0);
    variable bk, l : natural;
  begin
    if rising_edge(clk) then
      cp(0) <= CZ;
      if c_go = '1' then
        cp(0) <= ('1', cq(0).we, cq(0).addr, c_pl, cfr, cq(0).wd, cq(0).be, cq(0).nm);
      end if;
      for k in 1 to RD_PIPE loop cp(k) <= cp(k - 1); end loop;
      for k in 1 to RD_PIPE + 1 loop ch(k) <= ch(k - 1); end loop;
      -- old word of the store, patched with the client writes that the store does not have yet (newest wins)
      bk := cp(RD_PIPE).pl.bank; l := 0;
      if cp(RD_PIPE).addr(0) = '1' then l := 1; end if;
      base := q(64 * bk + 32 * l + 31 downto 64 * bk + 32 * l);
      for k in RD_PIPE + 1 downto 0 loop
        if ch(k).v = '1' and ch(k).addr = cp(RD_PIPE).addr then base := ch(k).wdata; end if;
      end loop;
      ch(0) <= CZ;
      c_rv <= '0';
      if cp(RD_PIPE).v = '1' then
        if cp(RD_PIPE).we = '1' then
          ch(0) <= cp(RD_PIPE);
          ch(0).wdata <= merge(base, cp(RD_PIPE).wdata, cp(RD_PIPE).be, cp(RD_PIPE).nm);
        else
          c_rv <= '1'; c_rd <= base;
        end if;
      end if;
      if rst = '1' then
        for k in 0 to RD_PIPE loop cp(k).v <= '0'; end loop;
        for k in 0 to RD_PIPE + 1 loop ch(k).v <= '0'; end loop;
        c_rv <= '0';
      end if;
    end if;
  end process;

  u_store : entity work.gs_pstore
    generic map (NB => NB, NU => FRAMES - FRAMES_B, NBR => FRAMES_B, RD_PIPE => RD_PIPE, IN_REG => RD_PIPE >= 1)
    port map (clk => clk, i_re => re, i_ra => ra, o_q => q, i_we => we, i_wa => wa, i_wd => wd, i_wbe => wbe);

  -- old words at the launch edge: the frame rows of a CONF quad came one clock earlier
  p_old : process (all)
    variable fq : std_logic_vector(NB * 64 - 1 downto 0);
    variable b  : natural;
  begin
    fq := q;
    if conf = '1' then fq := q_d; end if;
    for p in 0 to 3 loop
      b := d(LD).fpl.bank + p / 2;
      old_fb(32 * p + 31 downto 32 * p) <= fq(64 * b + 32 * (p mod 2) + 31 downto 64 * b + 32 * (p mod 2));
      b := d(LD).zpl.bank + p / 2;
      old_z(32 * p + 31 downto 32 * p) <= q(64 * b + 32 * (p mod 2) + 31 downto 64 * b + 32 * (p mod 2));
    end loop;
  end process;

  g_lane : for p in 0 to 3 generate
    u_pix : entity work.gs_pixel
      port map (clk => clk, i_valid => d(LD).v and d(LD).mask(p),
        i_rgba => d(LD).rgba(32 * p + 31 downto 32 * p), i_f => x"00",
        i_z => d(LD).z(32 * p + 31 downto 32 * p),
        i_old_fb => old_fb(32 * p + 31 downto 32 * p), i_old_z => old_z(32 * p + 31 downto 32 * p),
        i_fb_addr1 => d(LD).fhi, i_z_addr1 => d(LD).zhi, i_fpsm => i_fpsm, i_fbmsk => i_fbmsk,
        i_zpsm => i_zpsm, i_zmsk => i_zmsk, i_ate => i_ate, i_atst => i_atst, i_aref => i_aref,
        i_afail => i_afail, i_date => i_date, i_datm => i_datm, i_zte => i_zte, i_ztst => i_ztst,
        i_abe => i_abe, i_a_sel => i_a_sel, i_b_sel => i_b_sel, i_c_sel => i_c_sel,
        i_d_sel => i_d_sel, i_fix => i_fix, i_pabe => i_pabe, i_fba => i_fba,
        i_colclamp => i_colclamp, i_fge => '0', i_fogcol => x"000000",
        o_valid => p_v(p), o_fb_we => p_fwe(p), o_fb_data => p_fd(32 * p + 31 downto 32 * p),
        o_fb_be => p_fbe(p), o_z_we => p_zwe(p), o_z_data => p_zd(32 * p + 31 downto 32 * p),
        o_z_be => p_zbe(p));
  end generate g_lane;

  -- write ports: frame rows of w(PIX_LAT) now, Z rows now (CONF = '0') or one clock later
  p_write : process (all)
    variable b, l : natural;
  begin
    we <= (others => '0'); wa <= (others => '0'); wd <= (others => '0'); wbe <= (others => '0');
    if w(PIX_LAT).v = '1' then
      for p in 0 to 3 loop
        b := w(PIX_LAT).fpl.bank + p / 2; l := p mod 2;
        if p_fwe(p) = '1' then
          we(2 * b + l) <= '1';
          wa(20 * b + 19 downto 20 * b) <= slot(w(PIX_LAT).fpl);
          wd(64 * b + 32 * l + 31 downto 64 * b + 32 * l) <= p_fd(32 * p + 31 downto 32 * p);
          wbe(8 * b + 4 * l + 3 downto 8 * b + 4 * l) <= p_fbe(p);
        end if;
        b := w(PIX_LAT).zpl.bank + p / 2;
        if p_zwe(p) = '1' and conf = '0' then
          we(2 * b + l) <= '1';
          wa(20 * b + 19 downto 20 * b) <= slot(w(PIX_LAT).zpl);
          wd(64 * b + 32 * l + 31 downto 64 * b + 32 * l) <= p_zd(32 * p + 31 downto 32 * p);
          wbe(8 * b + 4 * l + 3 downto 8 * b + 4 * l) <= p_zbe(p);
        end if;
      end loop;
    end if;
    if zw_q.v = '1' then
      for p in 0 to 3 loop
        b := zw_q.zpl.bank + p / 2; l := p mod 2;
        if zw_we(p) = '1' then
          we(2 * b + l) <= '1';
          wa(20 * b + 19 downto 20 * b) <= slot(zw_q.zpl);
          wd(64 * b + 32 * l + 31 downto 64 * b + 32 * l) <= zw_d(32 * p + 31 downto 32 * p);
          wbe(8 * b + 4 * l + 3 downto 8 * b + 4 * l) <= zw_be(p);
        end if;
      end loop;
    end if;
    if pe_we = '1' then
      -- one AXI beat (4 words) is one row pair
      for k in 0 to 1 loop
        we(2 * (pe_wpl.bank + k)) <= '1'; we(2 * (pe_wpl.bank + k) + 1) <= '1';
        wa(20 * (pe_wpl.bank + k) + 19 downto 20 * (pe_wpl.bank + k)) <= slot(pe_wpl);
        wbe(8 * (pe_wpl.bank + k) + 7 downto 8 * (pe_wpl.bank + k)) <= x"FF";
      end loop;
      wd(64 * pe_wpl.bank + 127 downto 64 * pe_wpl.bank) <= pe_wd;
    end if;
    if ch(0).v = '1' then
      b := ch(0).pl.bank; l := 0;
      if ch(0).addr(0) = '1' then l := 1; end if;
      we(2 * b + l) <= '1';
      wa(20 * b + 19 downto 20 * b) <= slot(ch(0).pl);
      wd(64 * b + 32 * l + 31 downto 64 * b + 32 * l) <= ch(0).wdata;
      wbe(8 * b + 4 * l + 3 downto 8 * b + 4 * l) <= "1111";
    end if;
    if i_h_we = '1' and w(PIX_LAT).v = '0' and zw_q.v = '0' then
      b := h_pl.bank; l := 0;
      if i_h_addr(0) = '1' then l := 1; end if;
      we(2 * b + l) <= '1';
      wa(20 * b + 19 downto 20 * b) <= slot(h_pl);
      wd(64 * b + 32 * l + 31 downto 64 * b + 32 * l) <= i_h_wd;
      wbe(8 * b + 4 * l + 3 downto 8 * b + 4 * l) <= "1111";
    end if;
  end process;

  p_seq : process (clk)
    variable n, m : quad_t;
    variable fp, zp : natural range 0 to 511;
  begin
    if rising_edge(clk) then
      q_d <= q;
      -- stage A: the quad of the handshake (gs_addr runs at the same edge). gs_addr gives
      -- the addresses one clock later only, thus a waiting quad keeps them in a_q.
      n := a_q;
      if n.pl = '0' then
        n.fw := unsigned(fa_addr(21 downto 2)); n.zw := unsigned(za_addr(21 downto 2));
        n.fhi := fa_addr(1); n.zhi := za_addr(1);
      end if;
      -- stage S: the quad of stage A with its places. PAGED: a waiting quad gets its places again
      -- in each clock (the page engine can change the table while the quad waits).
      if s_q.v = '0' or issue_last = '1' then
        m := n;
      else
        m := s_q;
      end if;
      if PAGED then
        fp := to_integer(m.fw(19 downto 11)); zp := to_integer(m.zw(19 downto 11));
        m.fpl := place_fr(m.fw, ptab(fp).fr);
        m.zpl := place_fr(m.zw, ptab(zp).fr);
        m.pv := ptab(fp).v and (ptab(zp).v or not zneed);
        m.ffr := ptab(fp).fr; m.zfr := ptab(zp).fr;
      else
        m.fpl := place_of(m.fw); m.zpl := place_of(m.zw); m.pv := '1';
        m.ffr := to_integer(m.fw(19 downto 11)) mod FRAMES; m.zfr := to_integer(m.zw(19 downto 11)) mod FRAMES;
      end if;
      s_q <= m;
      if take = '1' then
        a_q.v <= '1'; a_q.pl <= '0';
        a_q.mask <= i_mask; a_q.rgba <= i_rgba; a_q.z <= i_z;
      elsif a_free = '1' then
        a_q.v <= '0';
      else
        a_q <= n; a_q.pl <= '1';
      end if;
      if s_q.v = '1' and haz = '0' and conf = '1' then ph <= not ph;
      elsif s_q.v = '0' or conf = '0' then ph <= '0'; end if;
      -- CONF: one input handshake in two clocks
      skip <= take and conf;
      -- launch pipeline (last read edge to gs_pixel) and write pipeline (gs_pixel latency)
      d(1) <= s_q; d(1).v <= issue_last;
      for k in 2 to LD loop d(k) <= d(k - 1); end loop;
      w(1) <= d(LD);
      for k in 2 to PIX_LAT loop w(k) <= w(k - 1); end loop;
      zw_q <= QZ;
      if conf = '1' then
        zw_q <= w(PIX_LAT); zw_we <= p_zwe; zw_d <= p_zd; zw_be <= p_zbe;
      end if;
      -- host read data selection moves with the store pipeline
      h_sel(0) <= (i_h_re and not s_q.v) & std_logic_vector(to_unsigned(h_pl.bank, 3)) & i_h_addr(0);
      for k in 1 to RD_PIPE loop h_sel(k) <= h_sel(k - 1); end loop;
      -- synthesis translate_off
      if rst = '0' then
        for p in 0 to 3 loop
          assert p_v(p) = (w(PIX_LAT).v and w(PIX_LAT).mask(p)) report "gs_quad_path: lane latency" severity failure;
        end loop;
        assert not (i_h_we = '1' and (w(PIX_LAT).v = '1' or zw_q.v = '1')) report "gs_quad_path: host write while busy" severity failure;
      end if;
      -- synthesis translate_on
      if rst = '1' then
        a_q.v <= '0'; s_q.v <= '0'; ph <= '0'; skip <= '0'; zw_q.v <= '0';
        for k in 1 to LD loop d(k).v <= '0'; end loop;
        for k in 1 to PIX_LAT loop w(k).v <= '0'; end loop;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- PAGED: page engine. It runs while the pipeline runs. A demand miss (stage S waits) comes
  -- first, then a flush, then the prefetch hints. The steps of a load:
  --   PE_SCAN:  one frame in each clock. A free frame, else the oldest frame (LRU) that is not
  --             a frame of the quad in stage S. A prefetch takes only frames older than PF_AGE.
  --   PE_DRAIN: the old page of the frame is invalid in ptab. The engine waits until no quad in
  --             stage S and in the pipeline uses the frame.
  --   PE_MOVE:  write-back (if dirty) and fill at the same time. A fill beat goes into index i only
  --             after the write-back has read index i. The engine uses only the banks that stage S
  --             and the pixel writes do not use in that clock.
  --   PE_UPD:   ptab and ftab get the new page.
  ---------------------------------------------------------------------------
  pe_rpl <= place_fr(to_unsigned(pe_wbpage * 2048 + 4 * (rd_n mod 512), 20), pe_frame);
  pe_re  <= '1' when pe = PE_MOVE and pe_wb = '1' and rd_n < 512 and wq_n < 16 and
                     sr_m(pe_rpl.bank) = '0' and sr_m(pe_rpl.bank + 1) = '0' else '0';
  pe_wpl <= place_fr(to_unsigned(pe_page * 2048 + 4 * (r_n mod 512), 20), pe_frame);
  -- The bank rotation comes from the page number: fill beat r goes to the place of an old beat of
  -- the same group of 4 beats (same index). Thus the write-back must have read the full group.
  pe_rrdy <= '1' when pe = PE_MOVE and pe_fill = '1' and r_n < 512 and (pe_wb = '0' or r_n / 4 < rd_n / 4) and
                      pw_m(pe_wpl.bank) = '0' and pw_m(pe_wpl.bank + 1) = '0' else '0';
  pe_we  <= pe_rrdy and i_axi_rvalid;
  pe_wd  <= i_axi_rdata;

  o_axi_arvalid <= '1' when pe = PE_MOVE and pe_fill = '1' and ar_n < 32 else '0';
  o_axi_araddr  <= std_logic_vector(unsigned(C_BASE) + to_unsigned(pe_page * 8192 + ar_n * 256, 32));
  o_axi_arlen <= x"0F"; o_axi_arsize <= "100"; o_axi_arburst <= "01";
  o_axi_rready  <= pe_rrdy;
  o_axi_awvalid <= '1' when pe = PE_MOVE and pe_wb = '1' and aw_n < 32 else '0';
  o_axi_awaddr  <= std_logic_vector(unsigned(C_BASE) + to_unsigned(pe_wbpage * 8192 + aw_n * 256, 32));
  o_axi_awlen <= x"0F"; o_axi_awsize <= "100"; o_axi_awburst <= "01";
  o_axi_wvalid  <= '1' when pe = PE_MOVE and wf_cnt > 0 else '0';
  o_axi_wdata   <= wfifo(wf_rp);
  o_axi_wstrb   <= (others => '1');
  o_axi_wlast   <= '1' when w_n mod 16 = 15 else '0';
  o_axi_bready  <= '1';
  o_flush_done  <= flush_done_q;
  o_cnt_miss    <= std_logic_vector(cnt_miss);
  o_cnt_wb      <= std_logic_vector(cnt_wb);
  o_cnt_pf      <= std_logic_vector(cnt_pf);
  o_pf_ready    <= '1' when hf_n < 8 and rst = '0' else '0';

  -- demand miss of stage S (the table of now)
  p_dmiss : process (all)
    variable fp, zp : natural range 0 to 511;
  begin
    fp := to_integer(s_q.fw(19 downto 11)); zp := to_integer(s_q.zw(19 downto 11));
    dmiss <= '0'; dpage <= fp;
    if PAGED and s_q.v = '1' then
      if ptab(fp).v = '0' then dmiss <= '1';
      elsif zneed = '1' and ptab(zp).v = '0' then dmiss <= '1'; dpage <= zp; end if;
    end if;
  end process;

  p_pe : process (clk)
    variable fp, zp : natural range 0 to 511;
    variable wpop, wpush, used, excl, ok : boolean;
    variable c : natural;
    variable age : unsigned(31 downto 0);
    variable vb : natural range 0 to FRAMES - 1;
    variable va : unsigned(31 downto 0);
    variable vfound, vfree : std_logic;
    variable hpush, hpop : boolean;
    variable f : natural range 0 to FRAMES - 1;
  begin
    if rising_edge(clk) then
      flush_done_q <= '0';
      tnow <= tnow + 1;
      if i_flush = '1' then flush_req <= '1'; end if;
      -- write-back read pipeline: the beat is in q RD_PIPE clocks after the read edge
      rp_v(0) <= pe_re; rp_b(0) <= pe_rpl.bank;
      for k in 1 to RD_PIPE loop rp_v(k) <= rp_v(k - 1); rp_b(k) <= rp_b(k - 1); end loop;
      wpush := PAGED and rp_v(RD_PIPE) = '1';
      wpop := pe = PE_MOVE and wf_cnt > 0 and i_axi_wready = '1';
      if wpush then
        wfifo(wf_wp) <= q(64 * rp_b(RD_PIPE) + 127 downto 64 * rp_b(RD_PIPE));
        wf_wp <= (wf_wp + 1) mod 16;
      end if;
      if wpop then wf_rp <= (wf_rp + 1) mod 16; w_n <= w_n + 1; end if;
      c := wf_cnt;
      if wpush then c := c + 1; end if;
      if wpop then c := c - 1; end if;
      wf_cnt <= c;
      c := wq_n;
      if pe_re = '1' then c := c + 1; rd_n <= rd_n + 1; end if;
      if wpop then c := c - 1; end if;
      wq_n <= c;
      -- AXI counters of PE_MOVE
      if pe = PE_MOVE then
        if o_axi_awvalid = '1' and i_axi_awready = '1' then aw_n <= aw_n + 1; end if;
        if o_axi_arvalid = '1' and i_axi_arready = '1' then ar_n <= ar_n + 1; end if;
        if i_axi_bvalid = '1' then b_n <= b_n + 1; end if;
        if pe_we = '1' then r_n <= r_n + 1; end if;
      end if;
      -- hint FIFO: push here, pop in the states below
      hpush := i_pf_valid = '1' and hf_n < 8 and rst = '0';
      hpop := false;
      if hpush then hf(hf_wp) <= to_integer(unsigned(i_pf_page)); hf_wp <= (hf_wp + 1) mod 8; end if;
      fp := to_integer(s_q.fw(19 downto 11)); zp := to_integer(s_q.zw(19 downto 11));
      ex_fv <= s_q.v and ptab(fp).v; ex_ffr <= ptab(fp).fr;
      ex_zv <= s_q.v and zneed and ptab(zp).v; ex_zfr <= ptab(zp).fr;
      -- use marks: each issued quad gives the clock of use to its frames, a write marks the frame dirty
      if PAGED and issue_last = '1' then
        ftab(s_q.ffr).t <= tnow; ftab(s_q.ffr).dirty <= '1';
        if zneed = '1' then ftab(s_q.zfr).t <= tnow; end if;
        if wz = '1' then ftab(s_q.zfr).dirty <= '1'; end if;
      end if;
      -- client port: a request marks the clock of use, a write marks the frame dirty
      if PAGED and cp(0).v = '1' then ftab(cp(0).fr).t <= tnow; end if;
      if PAGED and ch(0).v = '1' then ftab(ch(0).fr).dirty <= '1'; end if;
      case pe is
        when PE_IDLE =>
          if dmiss = '1' then
            pe_page <= dpage; pe_pf <= '0'; cnt_miss <= cnt_miss + 1;
            sc_k <= 0; sc_found <= '0'; sc_free <= '0'; pe <= PE_SCAN;
          elsif tmiss = '1' then
            pe_page <= tpage; pe_pf <= '0'; cnt_tmiss <= cnt_tmiss + 1;
            sc_k <= 0; sc_found <= '0'; sc_free <= '0'; pe <= PE_SCAN;
          elsif cmiss = '1' then
            pe_page <= cpage; pe_pf <= '0'; cnt_cmiss <= cnt_cmiss + 1;
            sc_k <= 0; sc_found <= '0'; sc_free <= '0'; pe <= PE_SCAN;
          elsif PAGED and flush_req = '1' and pipe_empty = '1' and s_q.v = '0' and a_q.v = '0' and c_wbusy = '0' then
            flush_req <= '0'; hand <= 0; pe <= PE_FLS;
          elsif PAGED and hf_n > 0 then
            if ptab(hf(hf_rp)).v = '1' then
              hpop := true;                         -- the page is on chip
            else
              pe_page <= hf(hf_rp); pe_pf <= '1';
              sc_k <= 0; sc_found <= '0'; sc_free <= '0'; pe <= PE_SCAN;
            end if;
          end if;
        when PE_SCAN =>
          vb := sc_best; va := sc_age; vfound := sc_found; vfree := sc_free;
          age := tnow - ftab(sc_k).t;
          excl := (ex_fv = '1' and ex_ffr = sc_k) or (ex_zv = '1' and ex_zfr = sc_k);
          if ftab(sc_k).v = '0' then
            if vfree = '0' then vb := sc_k; vfree := '1'; vfound := '1'; end if;
          elsif vfree = '0' and not excl and (pe_pf = '0' or age >= PF_AGE) and
                (vfound = '0' or age > va) then
            vb := sc_k; va := age; vfound := '1';
          end if;
          sc_best <= vb; sc_age <= va; sc_found <= vfound; sc_free <= vfree;
          if sc_k = FRAMES - 1 then
            if vfound = '0' or (pe_pf = '1' and dmiss = '1' and dpage /= pe_page) then
              pe <= PE_IDLE;                        -- no frame for the prefetch, or a demand miss waits
            else
              pe_frame <= vb;
              if pe_pf = '1' then hpop := true; cnt_pf <= cnt_pf + 1; end if;
              pe <= PE_INV;
            end if;
          else
            sc_k <= sc_k + 1;
          end if;
        when PE_INV =>
          -- the old page leaves (a quad that took the frame before this clock is in the check of PE_DRAIN)
          if ftab(pe_frame).v = '1' then ptab(ftab(pe_frame).page).v <= '0'; end if;
          pe <= PE_DRAIN;
        when PE_DRAIN =>
          f := pe_frame;
          used := s_q.v = '1' and s_q.pv = '1' and (s_q.ffr = f or (zneed = '1' and s_q.zfr = f));
          for k in 1 to LD loop
            if d(k).v = '1' and (d(k).ffr = f or (zneed = '1' and d(k).zfr = f)) then used := true; end if;
          end loop;
          for k in 1 to PIX_LAT loop
            if w(k).v = '1' and (w(k).ffr = f or (zneed = '1' and w(k).zfr = f)) then used := true; end if;
          end loop;
          if zw_q.v = '1' and zw_q.zfr = f then used := true; end if;
          for k in 0 to RD_PIPE loop
            if cp(k).v = '1' and cp(k).fr = f then used := true; end if;
          end loop;
          for k in 0 to RD_PIPE + 1 loop
            if ch(k).v = '1' and ch(k).fr = f then used := true; end if;
          end loop;
          if not used then
            pe_wb <= ftab(f).v and ftab(f).dirty; pe_fill <= '1'; pe_wbpage <= ftab(f).page;
            if ftab(f).v = '1' and ftab(f).dirty = '1' then cnt_wb <= cnt_wb + 1; end if;
            rd_n <= 0; aw_n <= 0; b_n <= 0; w_n <= 0; wq_n <= 0; ar_n <= 0; r_n <= 0;
            pe <= PE_MOVE;
          end if;
        when PE_MOVE =>
          ok := (pe_wb = '0' or (b_n = 32 and wf_cnt = 0)) and (pe_fill = '0' or r_n = 512);
          if ok then
            if pe_fill = '1' then
              pe <= PE_UPD;
            else
              ftab(pe_frame).dirty <= '0';          -- flush write-back
              if hand = FRAMES - 1 then pe <= PE_IDLE; flush_done_q <= '1'; fl_on <= '0';
              else hand <= hand + 1; pe <= PE_FLS; end if;
            end if;
          end if;
        when PE_UPD =>
          ptab(pe_page) <= ('1', pe_frame);
          ftab(pe_frame) <= ('1', '0', pe_page, tnow);
          pe <= PE_IDLE;
        when PE_FLS =>
          -- scan the frames in order, write back each dirty frame (the frames stay valid)
          if ftab(hand).v = '1' and ftab(hand).dirty = '1' then
            pe_frame <= hand; pe_wbpage <= ftab(hand).page; pe_wb <= '1'; pe_fill <= '0';
            rd_n <= 0; aw_n <= 0; b_n <= 0; w_n <= 0; wq_n <= 0;
            cnt_wb <= cnt_wb + 1;
            pe <= PE_MOVE;
          elsif hand = FRAMES - 1 then
            pe <= PE_IDLE; flush_done_q <= '1'; fl_on <= '0';
          else
            hand <= hand + 1;
          end if;
      end case;
      if PAGED and i_flush = '1' then fl_on <= '1'; end if;
      if hpop then hf_rp <= (hf_rp + 1) mod 8; end if;
      if hpush and not hpop then hf_n <= hf_n + 1;
      elsif hpop and not hpush then hf_n <= hf_n - 1; end if;
      -- synthesis translate_off
      assert not PAGED or FRAMES >= 3 report "gs_quad_path: PAGED needs 3 frames or more" severity failure;
      -- synthesis translate_on
      if rst = '1' then
        pe <= PE_IDLE; flush_req <= '0'; fl_on <= '0';
        for k in 0 to 511 loop ptab(k).v <= '0'; end loop;
        for k in 0 to FRAMES - 1 loop ftab(k).v <= '0'; ftab(k).dirty <= '0'; end loop;
        wf_cnt <= 0; wf_rp <= 0; wf_wp <= 0; rp_v <= (others => '0');
        hf_n <= 0; hf_rp <= 0; hf_wp <= 0;
      end if;
    end if;
  end process p_pe;

  p_idle : process (all)
    variable busy : std_logic;
  begin
    busy := zw_q.v;
    for k in 1 to LD loop busy := busy or d(k).v; end loop;
    for k in 1 to PIX_LAT loop busy := busy or w(k).v; end loop;
    pipe_empty <= not busy;
    o_q_idle <= not (busy or a_q.v or s_q.v);
    busy := busy or a_q.v or s_q.v or flush_req or c_busy;
    if hf_n > 0 then busy := '1'; end if;
    if pe /= PE_IDLE then busy := '1'; end if;
    o_idle <= not busy;
  end process;

  o_h_valid <= h_sel(RD_PIPE)(4);
  o_h_rd <= q(64 * to_integer(unsigned(h_sel(RD_PIPE)(3 downto 1))) + 32 * to_integer(unsigned(h_sel(RD_PIPE)(0 downto 0))) + 31
              downto 64 * to_integer(unsigned(h_sel(RD_PIPE)(3 downto 1))) + 32 * to_integer(unsigned(h_sel(RD_PIPE)(0 downto 0))));

end architecture rtl;
