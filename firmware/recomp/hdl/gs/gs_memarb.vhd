-------------------------------------------------------------------------------
-- Title      : Memory arbiter of the GS clients for gs_mem (PLAN M5)
-- File       : gs_memarb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- This unit joins N_CLIENTS client ports to the one word port of gs_mem. The
-- ports of the clients are bit vectors. Client K uses the slice K of each vector
-- (address: bits 20 * K + 19 downto 20 * K). Client 0 has the highest priority.
-- Suggested use of the clients:
--   0: gs_pcrtc read (display)     1: gs_core write port
--   2: gs_core read port           3: host (CPU word access)
-- A read-only client ties i_we to '0'. A client without a read ignores o_rvalid.
--
-- Request port of a client (valid/ready):
--   The unit takes a request at the clock edge where i_valid and o_ready are '1'.
--   i_we, i_addr, i_wdata, i_be and i_nmask have the meaning of the gs_mem port.
--   o_ready depends on i_m_ready and on i_valid of the other clients (no
--   register). A client must not make i_valid depend on o_ready of its own port.
-- Response: o_rvalid(K) with o_rdata gives the data of a read of client K. The
--   data come in the order of the reads of this client. A response comes 1 clock
--   later than the gs_mem response (the response register). A write gives no
--   response. There is no back pressure on a response.
--
-- Order rule:
--   The unit takes at most one request in each clock. A request goes into the
--   stage register at the clock edge of its o_ready. The stage register gives the
--   requests to gs_mem in the same order. Thus the order of the requests at gs_mem
--   is the order of the handshakes at the client ports. A client port gives its
--   requests in its own order. Thus the unit never changes the order inside one
--   client. A read after a write of the same word sees the new data if the write
--   handshake comes before the read handshake. The unit does not compare
--   the addresses of different ports.
--   What gs_core must guarantee: gs_core starts a read of a word only after the
--   write handshake of each earlier write to this word. The hazard rule of
--   gs_core (all writes of the last primitive are done) gives this. The unit does
--   not need an order between the write port and the read port of gs_core in the
--   same clock. If both ports ask in the same clock, the lower port number wins.
--
-- Priority:
--   Client 0 first, then the next numbers. A client that has waited STARVE_LIMIT
--   clocks (with a request that the unit could take) gets a higher priority than
--   all other clients. If more clients have waited, the lowest number of them wins.
--   Thus a request waits for at most STARVE_LIMIT + 2 * N_CLIENTS grants of other
--   clients.
--
-- Throughput: one request in each clock if gs_mem has o_ready = '1'. The outputs
--   toward gs_mem come from registers (o_m_valid and all data signals).
--
-- Tags: a FIFO of TAG_DEPTH entries has the client number of each read that is
--   in flight. A read waits if the FIFO is full. A write never waits for the FIFO.
--   RECYCLE_TAGS allows a read on the edge that returns a tag from a full FIFO.
--   The default keeps the original admission rule until implementation timing is checked.
--   o_err is set (sticky) if gs_mem gives a response without a read in flight.
--   A pulse on i_err_clr clears o_err. A response without a read in the same
--   clock as the clear pulse wins: o_err stays 1. A reset also clears o_err.
--   The port i_err_clr has the default value '0'. A unit that does not use it
--   can leave it open.
--
-- Flush: a pulse on i_flush (any time) stops new requests. When the stage
--   register is empty and no read is in flight, the unit gives a pulse on o_m_flush.
--   o_flush_done is a pulse after i_m_flush_done. o_flush_busy is '1' from the
--   clock after i_flush to o_flush_done. A flush pulse in this time gives one more
--   flush after the first one. The requests wait during the flush.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_memarb is
  generic (
    N_CLIENTS    : natural range 1 to 16 := 4;
    TAG_DEPTH    : natural range 2 to 64 := 16;     -- reads in flight
    STARVE_LIMIT : natural range 1 to 1023 := 16;   -- clocks of waiting before a client has priority
    RECYCLE_TAGS : boolean := false                -- opt-in reuse on the response edge
  );
  port (
    clk            : in  std_logic;
    rst            : in  std_logic;                 -- synchronous reset
    -- client ports (slice K of each vector is client K)
    i_valid        : in  std_logic_vector(N_CLIENTS - 1 downto 0);
    o_ready        : out std_logic_vector(N_CLIENTS - 1 downto 0);
    i_we           : in  std_logic_vector(N_CLIENTS - 1 downto 0);
    i_addr         : in  std_logic_vector(20 * N_CLIENTS - 1 downto 0);
    i_wdata        : in  std_logic_vector(32 * N_CLIENTS - 1 downto 0);
    i_be           : in  std_logic_vector(4 * N_CLIENTS - 1 downto 0);
    i_nmask        : in  std_logic_vector(8 * N_CLIENTS - 1 downto 0);
    o_rvalid       : out std_logic_vector(N_CLIENTS - 1 downto 0);
    o_rdata        : out std_logic_vector(31 downto 0);
    -- flush (host)
    i_flush        : in  std_logic;
    o_flush_done   : out std_logic;
    o_flush_busy   : out std_logic;
    o_err          : out std_logic;
    i_err_clr      : in  std_logic := '0';          -- one clock pulse clears o_err
    -- word port of gs_mem
    o_m_valid      : out std_logic;
    i_m_ready      : in  std_logic;
    o_m_we         : out std_logic;
    o_m_addr       : out std_logic_vector(19 downto 0);
    o_m_wdata      : out std_logic_vector(31 downto 0);
    o_m_be         : out std_logic_vector(3 downto 0);
    o_m_nmask      : out std_logic_vector(7 downto 0);
    i_m_rvalid     : in  std_logic;
    i_m_rdata      : in  std_logic_vector(31 downto 0);
    o_m_flush      : out std_logic;
    i_m_flush_done : in  std_logic
  );
end entity gs_memarb;

architecture rtl of gs_memarb is

  type wait_arr_t is array (0 to N_CLIENTS - 1) of natural range 0 to STARVE_LIMIT;
  type tag_arr_t  is array (0 to TAG_DEPTH - 1) of natural range 0 to N_CLIENTS - 1;
  type fl_state_t is (F_IDLE, F_WAIT, F_RUN);

  signal wait_c  : wait_arr_t := (others => 0);
  signal tag_mem : tag_arr_t := (others => 0);
  signal tag_wr  : natural range 0 to TAG_DEPTH - 1 := 0;
  signal tag_rd  : natural range 0 to TAG_DEPTH - 1 := 0;
  signal tag_cnt : natural range 0 to TAG_DEPTH := 0;

  signal s_valid : std_logic := '0';
  signal s_we    : std_logic := '0';
  signal s_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal s_wdata : std_logic_vector(31 downto 0) := (others => '0');
  signal s_be    : std_logic_vector(3 downto 0) := (others => '0');
  signal s_nmask : std_logic_vector(7 downto 0) := (others => '0');

  signal fl_state : fl_state_t := F_IDLE;
  signal fl_again : std_logic := '0';
  signal fl_pulse : std_logic := '0';
  signal fl_done  : std_logic := '0';
  signal err_r    : std_logic := '0';

  signal grant    : std_logic_vector(N_CLIENTS - 1 downto 0) := (others => '0');
  signal win      : natural range 0 to N_CLIENTS - 1 := 0;
  signal any_g    : std_logic := '0';
  signal elig_v   : std_logic_vector(N_CLIENTS - 1 downto 0) := (others => '0');
  signal rsp_v    : std_logic_vector(N_CLIENTS - 1 downto 0) := (others => '0');
  signal rsp_d    : std_logic_vector(31 downto 0) := (others => '0');

begin

  o_m_valid    <= s_valid;
  o_m_we       <= s_we;
  o_m_addr     <= s_addr;
  o_m_wdata    <= s_wdata;
  o_m_be       <= s_be;
  o_m_nmask    <= s_nmask;
  o_m_flush    <= fl_pulse;
  o_flush_done <= fl_done;
  o_flush_busy <= '1' when fl_state /= F_IDLE else '0';
  o_err        <= err_r;
  o_ready      <= grant;
  o_rvalid     <= rsp_v;
  o_rdata      <= rsp_d;

  -- Choice of the client. The stage register takes a request if it is empty or
  -- if gs_mem takes its request in this clock.
  p_choice : process (all)
    variable go      : std_logic;
    variable elig    : std_logic_vector(N_CLIENTS - 1 downto 0);
    variable found_p : boolean;
    variable found   : boolean;
    variable w_p     : natural range 0 to N_CLIENTS - 1;
    variable w_n     : natural range 0 to N_CLIENTS - 1;
    variable w       : natural range 0 to N_CLIENTS - 1;
  begin
    go := (not s_valid or i_m_ready);
    if fl_state /= F_IDLE then
      go := '0';
    end if;
    found_p := false;
    found   := false;
    w_p := 0;
    w_n := 0;
    for i in 0 to N_CLIENTS - 1 loop
      elig(i) := i_valid(i);
      if i_we(i) = '0' and tag_cnt >= TAG_DEPTH and
         not (RECYCLE_TAGS and i_m_rvalid = '1') then
        elig(i) := '0';                                 -- a read waits for a free tag
      end if;
      if elig(i) = '1' then
        if not found then
          found := true;
          w_n := i;
        end if;
        if wait_c(i) >= STARVE_LIMIT and not found_p then
          found_p := true;
          w_p := i;
        end if;
      end if;
    end loop;
    if found_p then
      w := w_p;
    else
      w := w_n;
    end if;
    grant <= (others => '0');
    any_g <= '0';
    if go = '1' and found then
      grant(w) <= '1';
      any_g    <= '1';
    end if;
    win    <= w;
    elig_v <= elig and (elig'range => go);
  end process;

  p_seq : process (clk)
    variable push : boolean;
    variable pop  : boolean;
    variable c    : natural range 0 to TAG_DEPTH;
  begin
    if rising_edge(clk) then
      fl_pulse <= '0';
      fl_done  <= '0';
      rsp_v    <= (others => '0');

      -- stage register
      if i_m_ready = '1' then
        s_valid <= '0';
      end if;
      push := false;
      if any_g = '1' then
        s_valid <= '1';
        s_we    <= i_we(win);
        s_addr  <= i_addr(20 * win + 19 downto 20 * win);
        s_wdata <= i_wdata(32 * win + 31 downto 32 * win);
        s_be    <= i_be(4 * win + 3 downto 4 * win);
        s_nmask <= i_nmask(8 * win + 7 downto 8 * win);
        push    := i_we(win) = '0';
        if push then
          tag_mem(tag_wr) <= win;
          if tag_wr = TAG_DEPTH - 1 then tag_wr <= 0; else tag_wr <= tag_wr + 1; end if;
        end if;
      end if;

      -- wait counters (a client that could win but does not)
      for i in 0 to N_CLIENTS - 1 loop
        if grant(i) = '1' then
          wait_c(i) <= 0;
        elsif elig_v(i) = '1' and wait_c(i) < STARVE_LIMIT then
          wait_c(i) <= wait_c(i) + 1;
        end if;
      end loop;

      -- error flag: a clear pulse has no effect on a set in the same clock (set is below)
      if i_err_clr = '1' then
        err_r <= '0';
      end if;

      -- response routing
      pop := false;
      if i_m_rvalid = '1' then
        if tag_cnt = 0 then
          err_r <= '1';
        else
          pop := true;
          rsp_v(tag_mem(tag_rd)) <= '1';
          rsp_d <= i_m_rdata;
          if tag_rd = TAG_DEPTH - 1 then tag_rd <= 0; else tag_rd <= tag_rd + 1; end if;
        end if;
      end if;
      c := tag_cnt;
      if push and not pop then
        c := c + 1;
      elsif pop and not push then
        c := c - 1;
      end if;
      tag_cnt <= c;

      -- flush
      case fl_state is
        when F_IDLE =>
          if i_flush = '1' then
            fl_state <= F_WAIT;
          end if;
        when F_WAIT =>
          if i_flush = '1' then
            fl_again <= '1';
          end if;
          if tag_cnt = 0 and s_valid = '0' then
            fl_pulse <= '1';
            fl_state <= F_RUN;
          end if;
        when F_RUN =>
          if i_flush = '1' then
            fl_again <= '1';
          end if;
          if i_m_flush_done = '1' then
            fl_done  <= '1';
            fl_again <= '0';
            if fl_again = '1' or i_flush = '1' then
              fl_state <= F_WAIT;
            else
              fl_state <= F_IDLE;
            end if;
          end if;
      end case;

      if rst = '1' then
        s_valid  <= '0';
        tag_wr   <= 0;
        tag_rd   <= 0;
        tag_cnt  <= 0;
        wait_c   <= (others => 0);
        fl_state <= F_IDLE;
        fl_again <= '0';
        fl_pulse <= '0';
        fl_done  <= '0';
        rsp_v    <= (others => '0');
        err_r    <= '0';
      end if;
    end if;
  end process;

end architecture rtl;
