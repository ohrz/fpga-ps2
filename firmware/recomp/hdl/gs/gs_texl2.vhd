-------------------------------------------------------------------------------
-- Title      : Shared line buffer of 4 texture caches (PLAN_PERFORMANCE)
-- File       : gs_texl2.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Joins the read ports of NP gs_texc units (one for each pixel lane of gs_texq) into one
-- memory read port. The lanes of a quad use mostly the same texture lines. Thus the unit
-- reads a line (16 words, 64 bytes) once from the memory and gives it to each port.
--
-- Slots: NS lines in registers (fully associative). A slot has a line address, 16 word
-- valid bits and a state: free, fill (the memory reads run), full (all words valid).
-- A slot is "open" if it is fill or full and no write has hit it since the allocation.
-- Port request (word address w, line w(19:4)):
--   - An open slot has the line: the unit takes the request. The word comes when its valid
--     bit is 1 (the next clock or later).
--   - No open slot has the line and no fill runs: the unit allocates a slot (a free slot, else
--     a full slot without a waiting port, round robin) and starts the fill. It takes the request.
--   - Else the request waits.
-- FW > 1: a request is a group of FW words (the word address with bits (log2 FW - 1) .. 0 = 0
-- for a fill of gs_texc). The response comes when all FW words of the group are valid. It has
-- the words of the group on o_rsp_line (port p, word k at bits 32 (FW p + k) + 31 ..) and the
-- addressed word on o_rsp_data.
-- Each port has at most one taken request. The response comes at least one clock after the
-- handshake, in the order of the requests (gs_texc rule).
-- Memory: one fill at a time, 16 reads of the line in word order, responses in order.
-- WIDE = true: one read of the line (o_m_addr bits 3..0 = 0) and one response with the
-- 16 words on i_m_line (word k at bits 32 k + 31 .. 32 k). i_m_data is not used.
-- Coherence: i_wr_valid and i_wr_addr (each write into the GS memory) close each slot with
-- the same line in the same clock. A closed slot takes no new request. A taken request of a
-- closed slot gets its word from the fill or from the slot (the old or the new word: allowed,
-- because the request handshake was before the write, see the gs_texc rules). i_inval closes
-- all slots. A closed slot becomes free when no port waits for it and its fill is done.
-- Thus a request with a handshake after a write gets a word that the memory read after the
-- write.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texl2 is
  generic (
    NP : positive := 4;          -- ports
    NS : positive := 6;          -- slots (at least NP + 1)
    WIDE : boolean := false;     -- line-wide memory port
    FW   : positive := 1         -- words of each port response (1, 2, 4, 8 or 16)
  );
  port (
    clk, rst     : in  std_logic;
    -- ports (gs_texc read ports)
    i_rd_valid   : in  std_logic_vector(NP - 1 downto 0);
    i_rd_addr    : in  std_logic_vector(20 * NP - 1 downto 0);
    o_rd_ready   : out std_logic_vector(NP - 1 downto 0);
    o_rsp_valid  : out std_logic_vector(NP - 1 downto 0);
    o_rsp_data   : out std_logic_vector(32 * NP - 1 downto 0);
    o_rsp_line   : out std_logic_vector(32 * FW * NP - 1 downto 0);
    -- memory read port
    o_m_valid    : out std_logic;
    o_m_addr     : out std_logic_vector(19 downto 0);
    i_m_ready    : in  std_logic;
    i_m_rsp      : in  std_logic;
    i_m_data     : in  std_logic_vector(31 downto 0);
    i_m_line     : in  std_logic_vector(511 downto 0) := (others => '0');
    -- coherence
    i_wr_valid   : in  std_logic;
    i_wr_addr    : in  std_logic_vector(19 downto 0);
    i_inval      : in  std_logic;
    -- events
    o_ev_fill    : out std_logic;                     -- a line fill starts
    o_ev_share   : out std_logic_vector(NP - 1 downto 0)  -- a request uses a slot that it did not allocate
  );
end entity gs_texl2;

architecture rtl of gs_texl2 is
  type st_t is (S_FREE, S_FILL, S_FULL);
  type words_t is array (0 to 15) of std_logic_vector(31 downto 0);
  type slot_t is record
    st    : st_t;
    opn   : std_logic;
    line  : unsigned(15 downto 0);
    wv    : std_logic_vector(15 downto 0);
    data  : words_t;
  end record;
  constant SZ : slot_t := (S_FREE, '0', (others => '0'), (others => '0'), (others => (others => '0')));
  type slots_t is array (0 to NS - 1) of slot_t;
  signal sl : slots_t := (others => SZ);

  -- taken request of each port
  type req_t is record
    v    : std_logic;
    slot : natural range 0 to NS - 1;
    word : natural range 0 to 15;
  end record;
  type reqs_t is array (0 to NP - 1) of req_t;
  signal rq : reqs_t := (others => ('0', 0, 0));

  -- fill engine
  signal f_on   : std_logic := '0';
  signal f_slot : natural range 0 to NS - 1 := 0;
  signal f_req  : natural range 0 to 16 := 0;           -- reads issued
  signal f_rsp  : natural range 0 to 16 := 0;           -- responses
  signal rr     : natural range 0 to NS - 1 := 0;

  signal rsp_v  : std_logic_vector(NP - 1 downto 0) := (others => '0');
  signal rsp_d  : std_logic_vector(32 * NP - 1 downto 0) := (others => '0');
  signal rsp_l  : std_logic_vector(32 * FW * NP - 1 downto 0) := (others => '0');
  -- all FW words of the group of word w are valid
  function grp_ok(wv : std_logic_vector(15 downto 0); w : natural) return boolean is
  begin
    for k in 0 to FW - 1 loop
      if wv((w / FW) * FW + k) = '0' then return false; end if;
    end loop;
    return true;
  end function;

  -- combinational decisions
  signal acc    : std_logic_vector(NP - 1 downto 0);    -- request taken in this clock
  type nat_arr is array (0 to NP - 1) of natural range 0 to NS - 1;
  signal acc_slot : nat_arr;
  signal alloc  : std_logic;                            -- a new fill starts in this clock
  signal alloc_slot : natural range 0 to NS - 1;
  signal alloc_line : unsigned(15 downto 0);
  signal alloc_port : natural range 0 to NP - 1;
  signal done_now : std_logic_vector(NP - 1 downto 0);  -- the taken request is answered in this clock
begin

  p_dec : process (all)
    variable line : unsigned(15 downto 0);
    variable hit : boolean;
    variable hs : natural range 0 to NS - 1;
    variable busy : std_logic_vector(NS - 1 downto 0);
    variable al : boolean;
    variable fs : integer;
    variable dn : std_logic;
    variable used : std_logic_vector(NS - 1 downto 0);   -- slots that a port hits in this clock
    variable al_slot : natural range 0 to NS - 1;
    variable al_line : unsigned(15 downto 0);
  begin
    used := (others => '0');
    al_slot := 0;
    al_line := (others => '0');
    acc <= (others => '0');
    acc_slot <= (others => 0);
    done_now <= (others => '0');
    alloc <= '0'; alloc_slot <= 0; alloc_line <= (others => '0'); alloc_port <= 0;
    -- slots with a waiting port
    busy := (others => '0');
    for p in 0 to NP - 1 loop
      if rq(p).v = '1' then busy(rq(p).slot) := '1'; end if;
    end loop;
    -- answers of the taken requests (word valid now)
    for p in 0 to NP - 1 loop
      dn := '0';
      if rq(p).v = '1' and grp_ok(sl(rq(p).slot).wv, rq(p).word) then dn := '1'; end if;
      done_now(p) <= dn;
    end loop;
    al := false;
    for p in 0 to NP - 1 loop
      -- a port can give a new request if it has none, or if its request is answered now
      if i_rd_valid(p) = '1' and (rq(p).v = '0' or (rq(p).v = '1' and grp_ok(sl(rq(p).slot).wv, rq(p).word))) then
        line := unsigned(i_rd_addr(20 * p + 19 downto 20 * p + 4));
        hit := false; hs := 0;
        for s in 0 to NS - 1 loop
          if sl(s).opn = '1' and sl(s).line = line and not (al and s = al_slot) and
             not (i_wr_valid = '1' and unsigned(i_wr_addr(19 downto 4)) = line) and i_inval = '0' then
            hit := true; hs := s;
          end if;
        end loop;
        if al and al_line = line then
          null;   -- the same line as the fill of this clock: the port asks again next clock
        elsif hit then
          acc(p) <= '1'; acc_slot(p) <= hs;
          used(hs) := '1';
        elsif f_on = '0' and not al and i_inval = '0' and
              not (i_wr_valid = '1' and unsigned(i_wr_addr(19 downto 4)) = line) then
          fs := -1;
          for k in 0 to NS - 1 loop          -- free slot first, round robin order
            if fs < 0 and sl((rr + k) mod NS).st = S_FREE and used((rr + k) mod NS) = '0' then fs := (rr + k) mod NS; end if;
          end loop;
          for k in 0 to NS - 1 loop          -- else a full slot without a waiting port
            if fs < 0 and sl((rr + k) mod NS).st = S_FULL and busy((rr + k) mod NS) = '0' and
               used((rr + k) mod NS) = '0' then
              fs := (rr + k) mod NS;
            end if;
          end loop;
          if fs >= 0 then
            al := true; al_slot := fs; al_line := line;
            alloc <= '1'; alloc_slot <= fs; alloc_line <= line; alloc_port <= p;
            acc(p) <= '1'; acc_slot(p) <= fs;
          end if;
        end if;
      end if;
    end loop;
  end process p_dec;

  o_rd_ready <= acc;

  o_m_valid <= '1' when f_on = '1' and ((not WIDE and f_req < 16) or (WIDE and f_req = 0)) else '0';
  o_m_addr  <= std_logic_vector(sl(f_slot).line) & std_logic_vector(to_unsigned(f_req mod 16, 4));

  p_seq : process (clk)
    variable s : slot_t;
    variable wait_n : natural;
  begin
    if rising_edge(clk) then
      o_ev_fill <= alloc;
      o_ev_share <= (others => '0');
      -- answers
      for p in 0 to NP - 1 loop
        rsp_v(p) <= done_now(p);
        if done_now(p) = '1' then
          rsp_d(32 * p + 31 downto 32 * p) <= sl(rq(p).slot).data(rq(p).word);
          for k in 0 to FW - 1 loop
            rsp_l(32 * (FW * p + k) + 31 downto 32 * (FW * p + k)) <= sl(rq(p).slot).data((rq(p).word / FW) * FW + k);
          end loop;
        end if;
      end loop;
      -- taken requests
      for p in 0 to NP - 1 loop
        if acc(p) = '1' then
          rq(p) <= ('1', acc_slot(p), to_integer(unsigned(i_rd_addr(20 * p + 3 downto 20 * p))));
          if not (alloc = '1' and alloc_port = p) then o_ev_share(p) <= '1'; end if;
        elsif done_now(p) = '1' then
          rq(p).v <= '0';
        end if;
      end loop;
      -- fill engine
      if f_on = '1' then
        if f_req < 16 and i_m_ready = '1' then f_req <= f_req + 1; end if;
        if i_m_rsp = '1' and WIDE then
          for k in 0 to 15 loop sl(f_slot).data(k) <= i_m_line(32 * k + 31 downto 32 * k); end loop;
          sl(f_slot).wv <= (others => '1');
          f_on <= '0';
          sl(f_slot).st <= S_FULL;
        elsif i_m_rsp = '1' then
          sl(f_slot).data(f_rsp mod 16) <= i_m_data;
          sl(f_slot).wv(f_rsp mod 16) <= '1';
          if f_rsp = 15 then
            f_on <= '0';
            sl(f_slot).st <= S_FULL;
          end if;
          f_rsp <= f_rsp + 1;
        end if;
      end if;
      if alloc = '1' then
        sl(alloc_slot) <= (S_FILL, '1', alloc_line, (others => '0'), sl(alloc_slot).data);
        f_on <= '1'; f_slot <= alloc_slot; f_req <= 0; f_rsp <= 0;
        rr <= (alloc_slot + 1) mod NS;
      end if;
      -- coherence: close the slots of the written line (also a slot that is allocated now)
      for k in 0 to NS - 1 loop
        if i_inval = '1' or (i_wr_valid = '1' and sl(k).line = unsigned(i_wr_addr(19 downto 4))) then
          sl(k).opn <= '0';
        end if;
      end loop;
      -- a closed full slot without a waiting port becomes free
      for k in 0 to NS - 1 loop
        wait_n := 0;
        for p in 0 to NP - 1 loop
          if rq(p).v = '1' and rq(p).slot = k then wait_n := wait_n + 1; end if;
          if acc(p) = '1' and acc_slot(p) = k then wait_n := wait_n + 1; end if;
        end loop;
        if sl(k).opn = '0' and sl(k).st = S_FULL and wait_n = 0 and not (alloc = '1' and alloc_slot = k) then
          sl(k).st <= S_FREE;
        end if;
      end loop;
      if rst = '1' then
        for k in 0 to NS - 1 loop sl(k).st <= S_FREE; sl(k).opn <= '0'; end loop;
        for p in 0 to NP - 1 loop rq(p).v <= '0'; end loop;
        rsp_v <= (others => '0');
        f_on <= '0';
      end if;
    end if;
  end process p_seq;

  o_rsp_valid <= rsp_v;
  o_rsp_data  <= rsp_d;
  o_rsp_line  <= rsp_l;
end architecture rtl;
