-------------------------------------------------------------------------------
-- Title      : GIF DMA: AXI4 read master for a GIF ring buffer in DDR (PLAN M5)
-- File       : gs_gifdma.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- The software writes GIF quadwords (128 bits) into a ring buffer in DDR.
-- This unit reads the ring buffer and gives the quadwords to the GS input unit.
--
-- Ring buffer: the byte range [i_base, i_base + i_size). i_base and i_size are
--   multiples of 16. All pointers are byte offsets in the range 0 to i_size - 1.
--   i_wr_ptr: the software sets it after it wrote the data. The data before
--   i_wr_ptr is valid. The ring is empty when i_wr_ptr = o_rd_ptr. Thus the
--   software must keep one quadword free (the ring holds i_size / 16 - 1 quadwords).
--   o_rd_ptr: the offset of the next quadword for the output. It moves by 16
--   (with wrap) in the clock after the output takes a quadword. The software
--   writes only the free part of the ring (before o_rd_ptr).
--   The unit does not read more than the software announced.
--
-- Output: o_valid, o_data and i_ready. The unit changes the output only when
--   i_ready is '1' and o_valid is '1' (one quadword is taken). The FIFO keeps
--   the data when i_ready is '0'. The unit does not lose or repeat data.
--
-- Control: i_enable = '1' starts the reads. i_enable = '0' stops the reads and
--   aborts the transfer. The unit then waits for the open bursts, empties the
--   FIFO, sets o_rd_ptr to 0 and sets o_idle to '1'. o_valid is '0' while
--   i_enable is '0'. The software must set i_enable to '1' only when o_idle is '1'.
--   Change i_base and i_size only when o_idle is '1'. After an enable, the
--   software sets i_wr_ptr to 0 or to the first valid offset of the new transfer.
--   i_reset clears all state. The AXI bus must be idle at that time.
--
-- AXI4 master: read channels only. 128-bit data, size 16 bytes, INCR bursts of
--   1 to BURST_LEN beats. A burst never crosses a 4 KiB boundary and never
--   crosses the end of the ring. RREADY is always '1'. The unit takes a burst
--   only when the FIFO has room for all beats (credits). Thus RREADY needs no
--   back pressure and the data cannot overflow.
--   Outstanding bursts: more than one. The unit issues the next address as soon
--   as the credits allow it, but not earlier than 4 clocks after the burst before
--   (see Timing). The number of open bursts is limited by the credits
--   only (FIFO_DEPTH / BURST_LEN or more). Use FIFO_DEPTH >= 2 * BURST_LEN for
--   two open bursts. The unit assumes that the slave returns the data in order.
--   The unit does not use read IDs.
--
-- Error: if one read beat has an RRESP that is not OKAY ("00"), o_error becomes '1'
--   and stays '1' until the next abort (i_enable = '0'). The unit discards this
--   beat and all later beats and does not issue new bursts. The quadwords read
--   before the error beat go to the output as usual.
--
-- Timing: o_valid and o_data come from the FIFO registers (show-ahead FIFO, no
--   output register). The AXI address outputs are registered.
--   The burst length comes from a pipeline of 3 register stages. Stage A makes
--   the distances (i_wr_ptr - ar_ptr, i_size - ar_ptr) and the address. Stage B
--   makes the limits in quadwords (write pointer, ring end, 4 KiB boundary). Stage
--   C makes the minimum with the credits and BURST_LEN. A burst starts from the
--   registers of stage C. After a burst, the stages hold the values of the old
--   address pointer for 3 clocks. The unit does not start a burst in this time.
--   Thus a burst starts 4 clocks after the burst before at the earliest.
--   The unit reads i_wr_ptr up to 3 clocks before the burst starts. The software
--   only adds data, thus an old value of i_wr_ptr is a safe limit. The credits
--   only grow in this time, thus the old value is a safe limit too.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_gifdma is
  generic (
    ADDR_W     : natural range 12 to 32 := 32;   -- width of the AXI address and the pointers
    BURST_LEN  : natural range 1 to 16  := 16;   -- maximum beats in one burst
    FIFO_DEPTH : natural range 2 to 1024 := 32   -- quadwords, at least BURST_LEN
  );
  port (
    clk            : in  std_logic;
    i_reset        : in  std_logic;
    -- control from the software
    i_enable       : in  std_logic;
    i_base         : in  std_logic_vector(ADDR_W - 1 downto 0);
    i_size         : in  std_logic_vector(ADDR_W - 1 downto 0);
    i_wr_ptr       : in  std_logic_vector(ADDR_W - 1 downto 0);
    o_rd_ptr       : out std_logic_vector(ADDR_W - 1 downto 0);
    o_idle         : out std_logic;
    o_error        : out std_logic;
    -- AXI4 read master
    o_axi_araddr   : out std_logic_vector(ADDR_W - 1 downto 0);
    o_axi_arlen    : out std_logic_vector(7 downto 0);
    o_axi_arsize   : out std_logic_vector(2 downto 0);
    o_axi_arburst  : out std_logic_vector(1 downto 0);
    o_axi_arvalid  : out std_logic;
    i_axi_arready  : in  std_logic;
    i_axi_rdata    : in  std_logic_vector(127 downto 0);
    i_axi_rresp    : in  std_logic_vector(1 downto 0);
    i_axi_rlast    : in  std_logic;
    i_axi_rvalid   : in  std_logic;
    o_axi_rready   : out std_logic;
    -- quadword output for gif_unpack
    o_valid        : out std_logic;
    i_ready        : in  std_logic;
    o_data         : out std_logic_vector(127 downto 0)
  );
end entity gs_gifdma;

architecture rtl of gs_gifdma is

  type fifo_t is array (0 to FIFO_DEPTH - 1) of std_logic_vector(127 downto 0);

  signal fifo     : fifo_t;
  signal wr_i     : natural range 0 to FIFO_DEPTH - 1 := 0;
  signal rd_i     : natural range 0 to FIFO_DEPTH - 1 := 0;
  signal count    : natural range 0 to FIFO_DEPTH := 0;
  signal credits  : natural range 0 to FIFO_DEPTH := FIFO_DEPTH;
  signal inflight : natural range 0 to FIFO_DEPTH := 0;   -- beats of the open bursts

  signal ar_ptr   : unsigned(ADDR_W - 1 downto 0) := (others => '0');
  signal rd_ptr   : unsigned(ADDR_W - 1 downto 0) := (others => '0');
  signal araddr   : unsigned(ADDR_W - 1 downto 0) := (others => '0');
  signal arlen    : std_logic_vector(7 downto 0) := (others => '0');
  signal arvalid  : std_logic := '0';
  signal err      : std_logic := '0';
  signal idle     : std_logic := '1';

  -- Burst pipeline. Each stage has registers that come from the stage before.
  -- Stage A: distances (subtractions), stage B: limits in quadwords, stage C: burst length.
  -- A burst is issued from the stage C registers. The stages use ar_ptr of the clock before.
  -- After an issue, ar_ptr changes. The valid bits a_ok, b_ok and c_ok go to '0' for the
  -- clocks in which the stages hold values of the old ar_ptr.
  signal a_d1     : unsigned(ADDR_W downto 0) := (others => '0');          -- i_wr_ptr - ar_ptr, bit ADDR_W = borrow
  signal a_d2     : unsigned(ADDR_W - 1 downto 0) := (others => '0');      -- i_size - ar_ptr
  signal a_addr   : unsigned(ADDR_W - 1 downto 0) := (others => '0');      -- i_base + ar_ptr
  signal a_ok     : std_logic := '0';
  signal b_wrap   : std_logic := '0';                                      -- i_wr_ptr < ar_ptr: the burst ends at the ring end
  signal b_ring   : natural range 0 to 31 := 0;                            -- quadwords up to the limit, at most 31
  signal b_4k     : natural range 1 to 16 := 16;                           -- quadwords to the 4 KiB boundary, at most 16
  signal b_addr   : unsigned(ADDR_W - 1 downto 0) := (others => '0');
  signal b_ok     : std_logic := '0';
  signal c_len    : natural range 0 to 16 := 0;                            -- length of the next burst in beats
  signal c_wrap   : std_logic := '0';                                      -- the next burst reaches the ring end
  signal c_addr   : unsigned(ADDR_W - 1 downto 0) := (others => '0');
  signal c_ok     : std_logic := '0';

  -- next ring offset after n quadwords, with wrap
  function ring_next(p : unsigned; n : natural; size : unsigned) return unsigned is
    variable nx : unsigned(p'length - 1 downto 0);
  begin
    nx := p + to_unsigned(n * 16, p'length);
    if nx >= size then
      return to_unsigned(0, p'length);
    end if;
    return nx;
  end function;

begin

  assert FIFO_DEPTH >= BURST_LEN report "gs_gifdma: FIFO_DEPTH must be at least BURST_LEN" severity failure;

  o_axi_araddr  <= std_logic_vector(araddr);
  o_axi_arlen   <= arlen;
  o_axi_arsize  <= "100";
  o_axi_arburst <= "01";
  o_axi_arvalid <= arvalid;
  o_axi_rready  <= '1';
  o_rd_ptr      <= std_logic_vector(rd_ptr);
  o_idle        <= idle;
  o_error       <= err;
  o_valid       <= '1' when count /= 0 and i_enable = '1' else '0';
  o_data        <= fifo(rd_i);

  p_main : process (clk)
    variable v_count    : natural range 0 to FIFO_DEPTH;
    variable v_credits  : natural range 0 to FIFO_DEPTH;
    variable v_inflight : natural range 0 to FIFO_DEPTH;
    variable v_wr_i     : natural range 0 to FIFO_DEPTH - 1;
    variable v_rd_i     : natural range 0 to FIFO_DEPTH - 1;
    variable v_err      : std_logic;
    variable v_diff     : unsigned(ADDR_W - 1 downto 0);
    variable v_x        : unsigned(7 downto 0);
    variable v_ring     : natural range 0 to 31;
    variable v_4k       : natural range 1 to 16;
    variable v_cred     : natural range 0 to 16;
    variable v_m1       : natural range 0 to 31;
    variable v_m2       : natural range 0 to 16;
    variable issued     : boolean;
    variable size_u     : unsigned(ADDR_W - 1 downto 0);
  begin
    if rising_edge(clk) then
      if i_reset = '1' then
        wr_i <= 0; rd_i <= 0; count <= 0; credits <= FIFO_DEPTH; inflight <= 0;
        ar_ptr <= (others => '0'); rd_ptr <= (others => '0');
        arvalid <= '0'; err <= '0'; idle <= '1';
        a_ok <= '0'; b_ok <= '0'; c_ok <= '0';
      else
        v_count := count; v_credits := credits; v_inflight := inflight;
        v_wr_i := wr_i; v_rd_i := rd_i; v_err := err;
        size_u := unsigned(i_size);
        issued := false;

        -- read data: RREADY is always '1', the credits keep room in the FIFO
        if i_axi_rvalid = '1' then
          if v_inflight > 0 then
            v_inflight := v_inflight - 1;
          end if;
          if v_err = '0' and i_axi_rresp = "00" then
            fifo(v_wr_i) <= i_axi_rdata;
            if v_wr_i = FIFO_DEPTH - 1 then v_wr_i := 0; else v_wr_i := v_wr_i + 1; end if;
            v_count := v_count + 1;
          else
            v_err := '1';                         -- discard this beat and all later beats
            v_credits := v_credits + 1;
          end if;
        end if;

        -- output: the consumer takes one quadword
        if count /= 0 and i_enable = '1' and i_ready = '1' then
          if v_rd_i = FIFO_DEPTH - 1 then v_rd_i := 0; else v_rd_i := v_rd_i + 1; end if;
          v_count := v_count - 1;
          v_credits := v_credits + 1;
          rd_ptr <= ring_next(rd_ptr, 1, size_u);
        end if;

        -- read address channel: issue the burst of the stage C registers
        if arvalid = '1' then
          if i_axi_arready = '1' then
            arvalid <= '0';
          end if;
        elsif i_enable = '1' and err = '0' and c_ok = '1' and c_len /= 0 then
          issued := true;
          araddr  <= c_addr;
          arlen   <= std_logic_vector(to_unsigned(c_len - 1, 8));
          arvalid <= '1';
          if c_wrap = '1' then
            ar_ptr <= (others => '0');
          else
            ar_ptr <= ar_ptr + to_unsigned(c_len * 16, ADDR_W);
          end if;
          v_credits  := v_credits - c_len;
          v_inflight := v_inflight + c_len;
        end if;

        -- stage A: the distances to the write pointer and to the ring end, and the address
        a_d1   <= ('0' & unsigned(i_wr_ptr)) - ('0' & ar_ptr);
        a_d2   <= size_u - ar_ptr;
        a_addr <= unsigned(i_base) + ar_ptr;

        -- stage B: the limits in quadwords. The write pointer is before ar_ptr: the ring end limits the burst.
        b_wrap <= a_d1(ADDR_W);
        if a_d1(ADDR_W) = '1' then
          v_diff := a_d2;
        else
          v_diff := a_d1(ADDR_W - 1 downto 0);
        end if;
        if v_diff(ADDR_W - 1 downto 9) /= 0 then
          v_ring := 31;
        else
          v_ring := to_integer(v_diff(8 downto 4));
        end if;
        b_ring <= v_ring;
        v_x := a_addr(11 downto 4);
        if v_x(7 downto 4) = "1111" then
          v_4k := 16 - to_integer(v_x(3 downto 0));
        else
          v_4k := 16;
        end if;
        b_4k   <= v_4k;
        b_addr <= a_addr;

        -- stage C: the burst length is the minimum of four limits
        if credits >= 16 then v_cred := 16; else v_cred := credits; end if;
        v_m1 := b_ring;
        if b_4k < v_m1 then v_m1 := b_4k; end if;
        v_m2 := BURST_LEN;
        if v_cred < v_m2 then v_m2 := v_cred; end if;
        if v_m2 < v_m1 then v_m1 := v_m2; end if;
        c_len  <= v_m1;
        if b_wrap = '1' and b_ring <= BURST_LEN and b_ring <= b_4k and b_ring <= v_cred then
          c_wrap <= '1';
        else
          c_wrap <= '0';
        end if;
        c_addr <= b_addr;

        -- valid bits: a stage is valid if it holds values of the present ar_ptr and i_enable was '1'
        if issued or i_enable = '0' then
          a_ok <= '0'; b_ok <= '0'; c_ok <= '0';
        else
          a_ok <= '1'; b_ok <= a_ok; c_ok <= b_ok;
        end if;

        -- abort: no open burst and no new burst, empty the FIFO and the pointers
        if i_enable = '0' and arvalid = '0' and not issued and v_inflight = 0 then
          v_count := 0; v_credits := FIFO_DEPTH; v_wr_i := 0; v_rd_i := 0; v_err := '0';
          ar_ptr <= (others => '0');
          rd_ptr <= (others => '0');
          idle   <= '1';
        elsif i_enable = '1' then
          idle <= '0';
        end if;

        count <= v_count; credits <= v_credits; inflight <= v_inflight;
        wr_i <= v_wr_i; rd_i <= v_rd_i; err <= v_err;
      end if;
    end if;
  end process p_main;

end architecture rtl;
