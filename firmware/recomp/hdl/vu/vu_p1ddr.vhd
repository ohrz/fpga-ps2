-------------------------------------------------------------------------------
-- Title      : PATH1 overflow FIFO in DDR (PLAN_PERFORMANCE, VU1)
-- File       : vu_p1ddr.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-14
-------------------------------------------------------------------------------
-- Description:
-- The unit is between the PATH1 FIFO of vu1_port and its output register (GS clock). It keeps the order of the
-- quadwords. Each quadword has 128 data bits and one path bit (bit 128: 1 = ring data of PASS, 0 = PATH1).
-- Direct mode (o_spill = 0): the input goes to the output without a register (o_valid = i_valid,
--   o_ready = i_ready).
-- Spill mode (o_spill = 1): the input goes into two buffers of 15 quadwords. A full buffer goes to a ring of
--   blocks in DDR with one write burst. The read side reads the blocks back into a read FIFO, and the output comes
--   from the read FIFO. The unit goes into the spill mode when i_hi = 1 (the PATH1 FIFO is half full or more). It
--   goes back to the direct mode when i_hi = 0 and the buffers, the ring and the read FIFO are empty.
-- Block (16 beats of 128 bits, 256 bytes, aligned): beat 0 is the header (bits 3 .. 0: the number n of quadwords,
--   1 to 15, bits 18 .. 4: the path bits of the quadwords 1 to 15). Beats 1 to 15 are the quadwords, beats after n
--   are not used. A burst never crosses a 4 KiB boundary.
-- Ring: 2 ** LOG2_BLK blocks at BASE (default 16 MiB at 0x71000000, the free part of the reserved region of the GS,
--   PLAN_PERFORMANCE). The unit reads a block only after the write response of the block (BVALID).
-- Partial block: in the spill mode with i_hi = 1, a buffer with fewer than 15 quadwords goes to DDR when the read
--   side has no work (all written blocks read, the read FIFO empty, no write in work). Thus the output does not wait
--   for more input.
-- Drain: in the spill mode with i_hi = 0 and an empty DDR side, the unit takes no input and gives the quadwords of
--   the input buffer from its head to the output. Then it goes back to the direct mode. A started drain ends also
--   if i_hi becomes 1.
-- AXI4 master: 128-bit data, INCR bursts of 16 beats, one ID, in order. RREADY and BREADY are always 1: the read
--   FIFO has room for all open reads (credits). o_error = 1 (sticky until rst) after a response that is not OKAY.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu_p1ddr is
  generic (
    BASE     : std_logic_vector(31 downto 0) := x"71000000";
    LOG2_BLK : positive := 16;          -- ring of 2 ** LOG2_BLK blocks of 256 bytes
    RQ_LOG2  : positive := 6            -- read FIFO of 2 ** RQ_LOG2 quadwords (at least 32)
  );
  port (
    clk, rst  : in  std_logic;
    i_hi      : in  std_logic;
    i_valid   : in  std_logic;
    o_ready   : out std_logic;
    i_data    : in  std_logic_vector(128 downto 0);
    o_valid   : out std_logic;
    i_ready   : in  std_logic;
    o_data    : out std_logic_vector(128 downto 0);
    o_spill   : out std_logic;
    o_error   : out std_logic;
    -- AXI4 master
    o_awaddr  : out std_logic_vector(31 downto 0);
    o_awlen   : out std_logic_vector(7 downto 0);
    o_awvalid : out std_logic;
    i_awready : in  std_logic;
    o_wdata   : out std_logic_vector(127 downto 0);
    o_wlast   : out std_logic;
    o_wvalid  : out std_logic;
    i_wready  : in  std_logic;
    i_bresp   : in  std_logic_vector(1 downto 0);
    i_bvalid  : in  std_logic;
    o_araddr  : out std_logic_vector(31 downto 0);
    o_arlen   : out std_logic_vector(7 downto 0);
    o_arvalid : out std_logic;
    i_arready : in  std_logic;
    i_rdata   : in  std_logic_vector(127 downto 0);
    i_rresp   : in  std_logic_vector(1 downto 0);
    i_rlast   : in  std_logic;
    i_rvalid  : in  std_logic
  );
end entity vu_p1ddr;

architecture rtl of vu_p1ddr is
  constant NB : positive := LOG2_BLK + 1;
  constant RQ_N : positive := 2 ** RQ_LOG2;
  type buf_t is array (0 to 14) of std_logic_vector(128 downto 0);
  type bufs_t is array (0 to 1) of buf_t;
  signal sb : bufs_t;
  type cnt2_t is array (0 to 1) of unsigned(3 downto 0);
  signal sb_n : cnt2_t := (others => (others => '0'));
  signal sb_rdy : std_logic_vector(1 downto 0) := "00";      -- the buffer waits for its write or is in the write
  signal fb, wb : natural range 0 to 1 := 0;                -- buffer for the input, buffer for the next write
  signal spill : std_logic := '0';
  signal take, exit_now, dr, ddr_empty : std_logic;
  signal sb_h : unsigned(3 downto 0) := (others => '0');    -- drain: head of the input buffer fb
  -- write side
  signal w_act : std_logic := '0';                          -- a block write is in work (buffer wb)
  signal aw_v : std_logic := '0';
  signal aw_a : std_logic_vector(31 downto 0) := (others => '0');
  signal w_v, w_l : std_logic := '0';
  signal w_d : std_logic_vector(127 downto 0) := (others => '0');
  signal w_beat : unsigned(4 downto 0) := (others => '0');  -- next beat to load (0 .. 15), 16: all loaded
  signal aw_done : std_logic := '0';
  signal n_wr, n_cm, n_rd, n_rdone : unsigned(NB - 1 downto 0) := (others => '0');   -- blocks
  -- read side
  signal ar_v : std_logic := '0';
  signal ar_a : std_logic_vector(31 downto 0) := (others => '0');
  signal r_beat : unsigned(3 downto 0) := (others => '0');
  signal r_hdr : std_logic_vector(18 downto 0) := (others => '0');
  signal r_open : natural range 0 to 7 := 0;                -- open read bursts
  type rq_t is array (0 to RQ_N - 1) of std_logic_vector(128 downto 0);
  signal rq : rq_t;
  attribute ram_style : string;
  attribute ram_style of rq : signal is "distributed";
  signal rq_wp, rq_rp : unsigned(RQ_LOG2 downto 0) := (others => '0');
  signal rq_cnt : unsigned(RQ_LOG2 downto 0);
  signal rq_v, rq_pop, rq_push : std_logic;
  signal rq_wd : std_logic_vector(128 downto 0);
  signal err : std_logic := '0';
  signal rd_idle : std_logic;
begin
  rq_cnt <= rq_wp - rq_rp;
  rq_v <= '1' when rq_cnt /= 0 else '0';
  -- the read side has no work: all written blocks are read and the read FIFO is empty
  rd_idle <= '1' when n_cm = n_rd and r_open = 0 and rq_v = '0' else '0';
  ddr_empty <= '1' when sb_rdy = "00" and w_act = '0' and n_wr = n_rdone and rq_v = '0' and r_open = 0 else '0';
  dr <= '1' when spill = '1' and ddr_empty = '1' and sb_n(fb) /= 0 and (i_hi = '0' or sb_h /= 0) else '0';
  exit_now <= '1' when spill = '1' and i_hi = '0' and sb_n(0) = 0 and sb_n(1) = 0 and ddr_empty = '1' else '0';
  take <= '1' when spill = '1' and exit_now = '0' and dr = '0' and i_valid = '1' and sb_rdy(fb) = '0' else '0';

  o_ready  <= i_ready when spill = '0' else take;
  o_valid  <= i_valid when spill = '0' else '1' when dr = '1' else rq_v;
  o_data   <= i_data when spill = '0' else sb(fb)(to_integer(sb_h)) when dr = '1' else
              rq(to_integer(rq_rp(RQ_LOG2 - 1 downto 0)));
  rq_pop   <= '1' when spill = '1' and dr = '0' and rq_v = '1' and i_ready = '1' else '0';
  o_spill  <= spill;
  o_error  <= err;

  o_awaddr <= aw_a; o_awlen <= x"0F"; o_awvalid <= aw_v;
  o_wdata <= w_d; o_wlast <= w_l; o_wvalid <= w_v;
  o_araddr <= ar_a; o_arlen <= x"0F"; o_arvalid <= ar_v;

  -- read beats into the read FIFO (beat 0 is the header)
  rq_push <= '1' when i_rvalid = '1' and r_beat /= 0 and r_beat <= unsigned(r_hdr(3 downto 0)) else '0';
  rq_wd <= r_hdr(4 + to_integer(r_beat) - 1) & i_rdata when r_beat /= 0 else '0' & i_rdata;

  p_main : process (clk)
    variable nb : natural range 0 to 1;
    variable k : natural range 0 to 15;
    variable hdr : std_logic_vector(127 downto 0);
  begin
    if rising_edge(clk) then
      -- mode
      if spill = '0' and i_hi = '1' then spill <= '1'; end if;
      if exit_now = '1' then spill <= '0'; end if;

      -- input into the buffer fb
      if dr = '1' and i_ready = '1' then
        if sb_h + 1 = sb_n(fb) then sb_h <= (others => '0'); sb_n(fb) <= (others => '0'); else sb_h <= sb_h + 1; end if;
      elsif take = '1' then
        sb(fb)(to_integer(sb_n(fb))) <= i_data;
        sb_n(fb) <= sb_n(fb) + 1;
        if sb_n(fb) = 14 then sb_rdy(fb) <= '1'; fb <= 1 - fb; end if;
      elsif spill = '1' and i_hi = '1' and dr = '0' and sb_n(fb) /= 0 and sb_rdy(fb) = '0' and rd_idle = '1' and w_act = '0' and
            sb_rdy(1 - fb) = '0' then
        -- partial block: the output has nothing else
        sb_rdy(fb) <= '1'; fb <= 1 - fb;
      end if;

      -- start of a block write (buffer wb), the ring must have room
      if w_act = '0' and sb_rdy(wb) = '1' and n_wr - n_rdone /= 2 ** LOG2_BLK then
        w_act <= '1'; aw_v <= '1'; aw_done <= '0';
        aw_a <= std_logic_vector(unsigned(BASE) + shift_left(resize(n_wr(LOG2_BLK - 1 downto 0), 32), 8));
        w_beat <= (others => '0');
      end if;
      if aw_v = '1' and i_awready = '1' then aw_v <= '0'; aw_done <= '1'; n_wr <= n_wr + 1; end if;
      -- W beats: a register that loads the next beat when it is empty or taken
      if w_v = '1' and i_wready = '1' then w_v <= '0'; w_l <= '0'; end if;
      if w_act = '1' and w_beat /= 16 and (w_v = '0' or i_wready = '1') then
        if w_beat = 0 then
          hdr := (others => '0');
          hdr(3 downto 0) := std_logic_vector(sb_n(wb));
          for j in 0 to 14 loop hdr(4 + j) := sb(wb)(j)(128); end loop;
          w_d <= hdr;
        else
          k := to_integer(w_beat) - 1;
          w_d <= sb(wb)(k)(127 downto 0);
        end if;
        w_v <= '1';
        if w_beat = 15 then w_l <= '1'; else w_l <= '0'; end if;
        w_beat <= w_beat + 1;
      end if;
      -- end of the block write: all beats taken and the address taken
      if w_act = '1' and w_beat = 16 and (w_v = '0' or i_wready = '1') and (aw_done = '1' or (aw_v = '1' and i_awready = '1')) then
        w_act <= '0'; sb_rdy(wb) <= '0'; sb_n(wb) <= (others => '0'); wb <= 1 - wb;
      end if;
      if i_bvalid = '1' then
        n_cm <= n_cm + 1;
        if i_bresp /= "00" then err <= '1'; end if;
      end if;

      -- read bursts: a committed block and room for 16 more beats in the read FIFO
      if ar_v = '1' and i_arready = '1' then ar_v <= '0'; end if;
      if ar_v = '0' and n_cm /= n_rd and r_open < 3 and to_integer(rq_cnt) + 15 * (r_open + 1) <= RQ_N then
        ar_v <= '1';
        ar_a <= std_logic_vector(unsigned(BASE) + shift_left(resize(n_rd(LOG2_BLK - 1 downto 0), 32), 8));
        n_rd <= n_rd + 1;
      end if;
      if i_rvalid = '1' then
        if r_beat = 0 then r_hdr <= i_rdata(18 downto 0); end if;
        r_beat <= r_beat + 1;
        if i_rresp /= "00" then err <= '1'; end if;
      end if;
      -- open reads: +1 at the address (counted when ar_v is set), -1 at the last beat
      if ar_v = '0' and n_cm /= n_rd and r_open < 3 and to_integer(rq_cnt) + 15 * (r_open + 1) <= RQ_N then
        if not (i_rvalid = '1' and i_rlast = '1') then r_open <= r_open + 1; end if;
      elsif i_rvalid = '1' and i_rlast = '1' then
        r_open <= r_open - 1;
      end if;
      if i_rvalid = '1' and i_rlast = '1' then n_rdone <= n_rdone + 1; end if;

      -- read FIFO
      if rq_push = '1' then rq(to_integer(rq_wp(RQ_LOG2 - 1 downto 0))) <= rq_wd; rq_wp <= rq_wp + 1; end if;
      if rq_pop = '1' then rq_rp <= rq_rp + 1; end if;

      if rst = '1' then
        spill <= '0'; sb_h <= (others => '0'); sb_n <= (others => (others => '0')); sb_rdy <= "00"; fb <= 0; wb <= 0;
        w_act <= '0'; aw_v <= '0'; w_v <= '0'; w_l <= '0'; w_beat <= (others => '0'); aw_done <= '0';
        n_wr <= (others => '0'); n_cm <= (others => '0'); n_rd <= (others => '0'); n_rdone <= (others => '0');
        ar_v <= '0'; r_beat <= (others => '0'); r_open <= 0; rq_wp <= (others => '0'); rq_rp <= (others => '0');
        err <= '0';
      end if;
    end if;
  end process p_main;
end architecture rtl;
