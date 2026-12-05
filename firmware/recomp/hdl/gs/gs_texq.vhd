-------------------------------------------------------------------------------
-- Title      : Texture words for 4 pixel lanes (PLAN_PERFORMANCE)
-- File       : gs_texq.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Gives the texel words of one pixel quad in each clock: 4 pixels with up to 4 texel words
-- each (one bilinear sample for each pixel), 16 words in each clock.
-- Pixel lane l has its own gs_texc (unchanged, 4 words in each clock). The read ports of the
-- four caches go into gs_texl2, which reads each line once from the memory and gives it to
-- each cache that needs it. Thus the memory traffic is approximately the traffic of one cache.
--
-- Input: i_addr has 16 word addresses (pixel l, texel t at bits 20 (4 l + t) + 19 .. 20 (4 l + t)),
-- i_mask has 16 bits (the same order). The four caches take the quad in the same clock
-- (each cache shows o_ready). A cache that misses stops the input until its fill is done.
-- Output: each cache gives its words in the input order, 3 clocks after its hit. A FIFO for
-- each lane joins the four results. o_valid = 1 if all four FIFOs have a result. The quad
-- passes if i_ready = 1. A credit counter limits the quads in the unit to DEPTH, thus no
-- FIFO overflows (gs_texc has no back pressure at its output).
-- Coherence: i_wr_valid, i_wr_addr and i_inval go to the four caches and to gs_texl2.
-- The gs_texc rules apply (no write into a word of a quad that is in the unit).
-- LANE_Q > 0: each lane has an input FIFO of LANE_Q quads. The input takes a quad if each FIFO
-- has a free place. Thus a lane with a miss does not stop the other lanes, and the fills of
-- different lanes overlap. The credit DEPTH counts the quads from the input to the output.
-- FW > 1: a fill of a cache takes FW words in each clock from gs_texl2 (16 / FW responses for
-- a line instead of 16).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texq is
  generic (
    SET_BITS : natural range 2 to 7 := 5;
    NS       : positive := 6;      -- slots of gs_texl2
    DEPTH    : positive := 8;      -- quads in the unit
    WIDE     : boolean := false;   -- line-wide memory port (gs_texl2 WIDE)
    LANE_Q   : natural := 0;       -- input FIFO of each lane (0: the four caches take a quad together)
    FW       : positive := 1       -- words of each L1 fill response (1, 2, 4, 8 or 16)
  );
  port (
    clk, rst   : in  std_logic;
    i_valid    : in  std_logic;
    o_ready    : out std_logic;
    i_addr     : in  std_logic_vector(319 downto 0);
    i_mask     : in  std_logic_vector(15 downto 0);
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_data     : out std_logic_vector(511 downto 0);   -- pixel l, texel t: bits 32 (4 l + t) + 31 ..
    -- memory read port
    o_m_valid  : out std_logic;
    o_m_addr   : out std_logic_vector(19 downto 0);
    i_m_ready  : in  std_logic;
    i_m_rsp    : in  std_logic;
    i_m_data   : in  std_logic_vector(31 downto 0);
    i_m_line   : in  std_logic_vector(511 downto 0) := (others => '0');
    -- coherence
    i_wr_valid : in  std_logic;
    i_wr_addr  : in  std_logic_vector(19 downto 0);
    i_inval    : in  std_logic;
    -- events
    o_ev_fill1 : out std_logic_vector(3 downto 0);      -- line fill of each cache
    o_ev_fill2 : out std_logic;                         -- line fill of gs_texl2 (memory)
    o_ev_wait  : out std_logic                          -- input valid, not taken
  );
end entity gs_texq;

architecture rtl of gs_texq is
  signal c_ready, c_valid : std_logic_vector(3 downto 0);
  signal c_data : std_logic_vector(511 downto 0);
  signal rd_v, rd_r, rsp_v : std_logic_vector(3 downto 0);
  signal rd_a : std_logic_vector(79 downto 0);
  signal rsp_d : std_logic_vector(127 downto 0);
  signal rsp_l : std_logic_vector(128 * FW - 1 downto 0);
  type line4_t is array (0 to 3) of std_logic_vector(511 downto 0);
  signal rsp_ln : line4_t;
  signal take, pop : std_logic;
  signal cred : natural range 0 to DEPTH := 0;

  type fifo_t is array (0 to DEPTH - 1) of std_logic_vector(127 downto 0);
  type fifos_t is array (0 to 3) of fifo_t;
  signal ff : fifos_t;
  type ptr_t is array (0 to 3) of natural range 0 to DEPTH - 1;
  signal wp, rp : ptr_t := (others => 0);
  type cnt_t is array (0 to 3) of natural range 0 to DEPTH;
  signal cnt : cnt_t := (others => 0);
  signal all_v : std_logic;
  -- lane input FIFOs (LANE_Q > 0)
  constant LQN : positive := LANE_Q + 1;
  type lq_t is array (0 to LQN - 1) of std_logic_vector(83 downto 0);
  type lqs_t is array (0 to 3) of lq_t;
  signal lq : lqs_t;
  type lptr_t is array (0 to 3) of natural range 0 to LQN - 1;
  signal lwp, lrp : lptr_t := (others => 0);
  type lcnt_t is array (0 to 3) of natural range 0 to LQN;
  signal lcnt : lcnt_t := (others => 0);
  signal c_iv, c_take, lq_room : std_logic_vector(3 downto 0);
  type lin_t is array (0 to 3) of std_logic_vector(83 downto 0);
  signal c_in : lin_t;
begin
  g_direct : if LANE_Q = 0 generate
    take <= '1' when i_valid = '1' and c_ready = "1111" and cred < DEPTH and rst = '0' else '0';
    o_ready <= '1' when c_ready = "1111" and cred < DEPTH and rst = '0' else '0';
    g_l : for l in 0 to 3 generate
      c_iv(l) <= take;
      c_in(l) <= i_mask(4 * l + 3 downto 4 * l) & i_addr(80 * l + 79 downto 80 * l);
    end generate;
  end generate;
  g_queued : if LANE_Q > 0 generate
    g_l : for l in 0 to 3 generate
      lq_room(l) <= '1' when lcnt(l) < LANE_Q else '0';
      c_iv(l) <= '1' when lcnt(l) > 0 else '0';
      c_in(l) <= lq(l)(lrp(l));
      c_take(l) <= c_iv(l) and c_ready(l);
    end generate;
    take <= '1' when i_valid = '1' and lq_room = "1111" and cred < DEPTH and rst = '0' else '0';
    o_ready <= '1' when lq_room = "1111" and cred < DEPTH and rst = '0' else '0';
    p_lq : process (clk)
      variable c : natural;
    begin
      if rising_edge(clk) then
        for l in 0 to 3 loop
          c := lcnt(l);
          if take = '1' then
            lq(l)(lwp(l)) <= i_mask(4 * l + 3 downto 4 * l) & i_addr(80 * l + 79 downto 80 * l);
            lwp(l) <= (lwp(l) + 1) mod LQN; c := c + 1;
          end if;
          if c_take(l) = '1' then lrp(l) <= (lrp(l) + 1) mod LQN; c := c - 1; end if;
          lcnt(l) <= c;
        end loop;
        if rst = '1' then lwp <= (others => 0); lrp <= (others => 0); lcnt <= (others => 0); end if;
      end if;
    end process;
  end generate;
  o_ev_wait <= i_valid and not take;

  g_lane : for l in 0 to 3 generate
    p_ln : process (all)
    begin
      rsp_ln(l) <= (others => '0');
      rsp_ln(l)(32 * FW - 1 downto 0) <= rsp_l(32 * FW * l + 32 * FW - 1 downto 32 * FW * l);
    end process;
    u_c : entity work.gs_texc_store
      generic map (SET_BITS => SET_BITS, FW => FW)
      port map (clk => clk, rst => rst, i_valid => c_iv(l), o_ready => c_ready(l),
        i_addr => c_in(l)(79 downto 0), i_mask => c_in(l)(83 downto 80),
        i_nc => '0', i_go => '1', o_valid => c_valid(l), o_data => c_data(128 * l + 127 downto 128 * l),
        o_rd_valid => rd_v(l), o_rd_addr => rd_a(20 * l + 19 downto 20 * l), i_rd_ready => rd_r(l),
        i_rsp_valid => rsp_v(l), i_rsp_data => rsp_d(32 * l + 31 downto 32 * l),
        i_wr_valid => i_wr_valid, i_wr_addr => i_wr_addr, i_inval => i_inval,
        o_ev_done => open, o_ev_fill => o_ev_fill1(l), o_ev_dir => open, o_ev_wait => open,
        i_probe => '0', i_probe_addr => (others => '0'), i_probe_mask => (others => '0'), o_probe_accept => open,
        o_probe_valid => open, o_probe_data => open, i_rsp_line => rsp_ln(l));
  end generate;

  u_l2 : entity work.gs_texl2
    generic map (NP => 4, NS => NS, WIDE => WIDE, FW => FW)
    port map (clk => clk, rst => rst, i_rd_valid => rd_v, i_rd_addr => rd_a, o_rd_ready => rd_r,
      o_rsp_valid => rsp_v, o_rsp_data => rsp_d, o_rsp_line => rsp_l, o_m_valid => o_m_valid, o_m_addr => o_m_addr,
      i_m_ready => i_m_ready, i_m_rsp => i_m_rsp, i_m_data => i_m_data, i_m_line => i_m_line,
      i_wr_valid => i_wr_valid, i_wr_addr => i_wr_addr, i_inval => i_inval,
      o_ev_fill => o_ev_fill2, o_ev_share => open);

  all_v <= '1' when cnt(0) > 0 and cnt(1) > 0 and cnt(2) > 0 and cnt(3) > 0 else '0';
  pop <= all_v and i_ready;
  o_valid <= all_v;
  g_out : for l in 0 to 3 generate
    o_data(128 * l + 127 downto 128 * l) <= ff(l)(rp(l));
  end generate;

  p_seq : process (clk)
    variable c : natural;
  begin
    if rising_edge(clk) then
      for l in 0 to 3 loop
        c := cnt(l);
        if c_valid(l) = '1' then
          ff(l)(wp(l)) <= c_data(128 * l + 127 downto 128 * l);
          wp(l) <= (wp(l) + 1) mod DEPTH;
          c := c + 1;
        end if;
        if pop = '1' then
          rp(l) <= (rp(l) + 1) mod DEPTH;
          c := c - 1;
        end if;
        cnt(l) <= c;
      end loop;
      if take = '1' and pop = '0' then cred <= cred + 1;
      elsif take = '0' and pop = '1' then cred <= cred - 1; end if;
      if rst = '1' then
        wp <= (others => 0); rp <= (others => 0); cnt <= (others => 0); cred <= 0;
      end if;
    end if;
  end process p_seq;
end architecture rtl;
