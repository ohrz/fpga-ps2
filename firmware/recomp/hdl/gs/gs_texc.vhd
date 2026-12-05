-------------------------------------------------------------------------------
-- Title      : GS texture cache with a quad port (PLAN M9c)
-- File       : gs_texc.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Texture cache of gs_core. It is between the texel address units of the core and the read port of the core.
-- The unit takes one quad in each clock: up to 4 word addresses (lanes 0 to 3, the 4 texels of a bilinear
-- sample, or lane 0 alone for the nearest filter). It gives the 4 words of a quad in one clock (quad port).
-- The words are the words of the GS memory. The unit does not know the texture format. Thus the swizzle, the
-- wrap modes, the CLUT and CSM stay in the address units and in gs_texture, and the result is bit exact.
--
-- Organisation: 2**SET_BITS sets of 4 lines (ways). A line has 16 words (64 bytes, one GS column), aligned to
-- 16 words. The line address la is the word address bits 19 to 4. The set is a fold of la: bit b of the set
-- is the XOR of all bits la(k) with k mod SET_BITS = b. The tag is la(15 downto SET_BITS). The tag and the set
-- give la again, because each fold term above bit SET_BITS - 1 is in the tag. Tags, valid bits and the
-- round robin pointers are registers. The data has 4 copies (one for each lane) of 2**SET_BITS * 64 words in
-- block RAM. A fill writes all 4 copies. Each lane reads its own copy. Thus 4 lanes never conflict.
--
-- Pipeline (in order, one quad at a time in S1):
--   S1   the quad from the input. The unit compares the 4 lanes with the tags. A lane is a hit if its line is
--        valid and no write in the snoop register (see below) has the same line. If all lanes of the mask hit and
--        i_go is '1', the quad leaves S1 (o_ev_done) and the next quad can enter in the same clock.
--   S2   the read address of each lane (way, set, word) in a register.
--   S3   the block RAM output. S4: output register. o_valid is '1' 3 clocks after the clock where the quad
--        left S1. A hit quad needs one clock in S1.
-- Miss (a lane of the mask does not hit, i_go = '1', i_nc = '0' at the input of the quad):
--   1. F_VICT: the unit selects a way of the set of the first missing lane: first an invalid way, else the way
--      of the round robin pointer of the set. It does not select a way that holds a line of a lane of the same
--      quad (the quad needs it). A quad has at most 3 other lines, thus a way is free. The way becomes invalid
--      and gets the new tag.
--   2. F_FILL: 16 / FW read requests (o_rd_valid, o_rd_addr) and 16 / FW responses. Each response goes to all
--      4 copies. FW = 1: the word is on i_rsp_data. FW > 1: a request asks for FW words from an address with
--      bits (log2 FW - 1) .. 0 = 0. The response has the FW words on i_rsp_line (word k at bits 32 k + 31 ..
--      32 k). Each copy has FW block RAMs (word index mod FW). Thus a response writes FW words in one clock.
--   3. F_DONE: the line becomes valid, but only if no write in the snoop register had the same line from
--      F_VICT to F_DONE ("poison"). Then S1 compares again. A quad with k missing lines needs k fills.
-- Direct reads (i_nc = '1' at the input of the quad, the overlap mode of gs_core): a quad that does not hit
--   does not change the cache. The unit reads the words of the lanes of the mask (lane order) through the read
--   port, and gives them as the quad (o_ev_dir). A response comes at least 1 clock after its request. Thus the
--   direct quad comes after the earlier hit quads (3 clocks in S2 to S4), and the order of the quads stays.
--
-- Coherence (proof in KNOWLEDGE K94): the unit must see each write into the GS memory.
--   i_wr_valid, i_wr_addr: the write handshake (one word) of the write port of the core. The unit keeps it one
--     clock in the snoop register. In that clock S1 does not hit a lane of the same line. At the clock edge
--     after it, the line becomes invalid. A fill of the same line in progress does not set its line valid.
--   i_inval: a write of another writer of the memory (host port, memory clear). In the next clock no lane hits,
--     and at the clock edge after it all lines become invalid (also a fill in progress).
--   i_wr2_valid, i_wr2_addr: the handshake of a second write port of the core (PLAN_PERFORMANCE S4, one word in
--     the same clock as the first port). The rules are the rules of i_wr_valid without WUPD: the line always
--     becomes invalid.
--   A reset (rst) makes all lines invalid and clears the pipeline.
--   WUPD = true (write update): at the clock edge after the snoop clock, a write into a valid line writes its
--     bytes (i_wr_data, i_wr_nmask) into the 4 copies, and the line stays valid. The unit uses the update only
--     if each byte has 2 equal nibble bits and no fill response writes the block RAM in the same clock. Else the
--     line becomes invalid as above. A hit that S1 decides after the snoop clock reads the block RAM 2 clocks
--     later. Thus it reads the new bytes (the block RAM write is 1 clock after the snoop clock).
--     In the snoop clock S1 does not decide a quad with a lane in the line of the write (no hit, no fill, no
--     direct read). Else a fill could load a line that is valid in another way (two ways with the same tag).
--   PUPD = true (with WUPD, PLAN_PERFORMANCE G8): if a fill response has the block RAM write port in the snoop clock,
--     the update waits in the register pu (one entry) and does not make the line invalid. It writes in the next
--     clock without a fill response. While it waits, S1 does not hit a lane in its line and does not decide a quad
--     with a lane in it (as in the snoop clock). It writes only if its way is still valid and is not the way of the
--     fill in progress. A second update that cannot write and cannot wait makes its line invalid (as without PUPD).
-- Rules for the user:
--   - The memory gives the responses in the order of the requests. A read sees all writes with a handshake
--     before the read request handshake. The latency is 1 clock or more.
--   - A write into a word of a quad that is in the unit (between the input handshake and o_valid) is not
--     allowed if the quad needs the new data. The unit gives the old or the new word.
--   - i_go = '0' stops the decision of S1 (no hit, no fill, no direct read). gs_core sets it to '0' in the
--     overlap mode until the word scoreboard is free for the words of the quad.
--   - The unit has no back pressure at the output. The user must have room for each quad that it gives.
-- Read port: o_rd_valid and o_rd_addr stay the same until the handshake (o_rd_valid and i_rd_ready). Responses
--   come on i_rsp_valid and i_rsp_data (a direct read always uses i_rsp_data, also with FW > 1). The user must give only the responses of the requests of this unit.
-- Prefetch (PREF = true, KNOWLEDGE K172): a fill of the next line (line address + 1) for nearest quads (mask "0001").
--   Trigger 1: a demand fill of a nearest quad with the line address of the last demand fill + 1 (a vertical walk).
--   Trigger 2: the first hit of a nearest quad in a line that came by a prefetch (bit pfb of the line).
--   The trigger keeps the line in the register pq. In F_IDLE the prefetch starts if S1 has no quad that does not hit
--   and the line is not in the cache. It uses F_VICT, F_FILL and F_DONE with pf = '1'. In these states S1 can hit
--   (the victim way is invalid after F_VICT, and a hit in the F_VICT clock reads the block RAM before the first
--   fill write). The victim is not a way with a line of the quad in S1. A demand miss waits until F_DONE of the
--   prefetch. The coherence rules (snoop, poison) are the rules of a demand fill. o_ev_fill counts demand fills.
-- Events (one clock pulses for counters): o_ev_done a quad leaves S1, o_ev_fill a demand fill starts (F_VICT), o_ev_dir
--   a quad leaves S1 with direct reads, o_ev_wait a quad is in S1 and does not leave in this clock.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texc_store is
  generic (
    SET_BITS : natural range 2 to 7 := 5;  -- 2**SET_BITS sets of 4 lines of 16 words
    FW       : positive := 1;              -- words of each fill response: 1, 2, 4, 8 or 16
    WUPD     : boolean := false;           -- true: a write into a valid line updates the line (see Coherence)
    PREF     : boolean := false;           -- true: prefetch of the next line for nearest quads (see Prefetch)
    LOOK     : boolean := false;           -- true: prefetch from look ahead quads (see Look ahead)
    PUPD     : boolean := false            -- true (with WUPD): a write update can wait one clock (see Coherence)
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                        -- synchronous: all lines invalid, empty pipeline
    -- quad input
    i_valid     : in  std_logic;
    o_ready     : out std_logic;
    i_addr      : in  std_logic_vector(79 downto 0);    -- word address of lane k: bits 20 * k + 19 to 20 * k
    i_mask      : in  std_logic_vector(3 downto 0);     -- lanes of the quad
    i_nc        : in  std_logic;                        -- '1': a miss gives direct reads (no fill)
    i_go        : in  std_logic;                        -- '1': S1 can decide in this clock
    -- quad output (no back pressure), in the order of the input
    o_valid     : out std_logic;
    o_data      : out std_logic_vector(127 downto 0);   -- word of lane k: bits 32 * k + 31 to 32 * k
    -- read port of the memory
    o_rd_valid  : out std_logic;
    o_rd_addr   : out std_logic_vector(19 downto 0);
    i_rd_ready  : in  std_logic;
    i_rsp_valid : in  std_logic;
    i_rsp_data  : in  std_logic_vector(31 downto 0);
    -- coherence
    i_wr_valid  : in  std_logic;                        -- write handshake of the core write port
    i_wr_addr   : in  std_logic_vector(19 downto 0);
    i_inval     : in  std_logic;                        -- write of another writer: all lines invalid
    -- events
    o_ev_done   : out std_logic;
    o_ev_fill   : out std_logic;
    o_ev_dir    : out std_logic;
    o_ev_wait   : out std_logic;
    -- A probe can use the read ports during F_FILL. A failed attempt has no state.
    i_probe     : in std_logic;
    i_probe_addr : in std_logic_vector(79 downto 0);
    i_probe_mask : in std_logic_vector(3 downto 0);
    o_probe_accept : out std_logic;
    o_probe_valid : out std_logic;
    o_probe_data : out std_logic_vector(127 downto 0);
    -- fill response with FW words (FW > 1)
    i_rsp_line  : in  std_logic_vector(511 downto 0) := (others => '0');
    -- data and nibble mask ('1' = write the nibble) of the write handshake (only for WUPD = true)
    i_wr_data   : in  std_logic_vector(31 downto 0) := (others => '0');
    i_wr_nmask  : in  std_logic_vector(7 downto 0) := (others => '1');
    -- handshake of the second write port of the core (the line becomes invalid)
    i_wr2_valid : in  std_logic := '0';
    i_wr2_addr  : in  std_logic_vector(19 downto 0) := (others => '0');
    -- '1': the fill in progress is a prefetch (PREF, for the testbench)
    o_pf        : out std_logic;
    -- look ahead quad (LOOK): a later quad of the input. o_la_take '1': all its lines are in the cache or on the way.
    i_la_valid  : in  std_logic := '0';
    i_la_addr   : in  std_logic_vector(79 downto 0) := (others => '0');
    i_la_mask   : in  std_logic_vector(3 downto 0) := (others => '0');
    o_la_take   : out std_logic;
    -- LOOK: the lines that the cache will fill soon (the user can load them before): pq and the look ahead line
    o_hint_v    : out std_logic_vector(1 downto 0);
    o_hint_la   : out std_logic_vector(31 downto 0)
  );
end entity gs_texc_store;

architecture rtl of gs_texc_store is

  constant NS : natural := 2 ** SET_BITS;
  constant TB : natural := 16 - SET_BITS;
  constant AW : natural := SET_BITS + 6;               -- way (2), set, word (4)
  function log2(n : positive) return natural is
    variable r : natural := 0;
  begin
    while 2 ** r < n loop r := r + 1; end loop;
    return r;
  end function;
  constant LFW : natural := log2(FW);                  -- bits of the word index in a fill response
  constant NB  : positive := 16 / FW;                  -- requests of a fill
  constant BW  : natural := AW - LFW;                  -- address bits of one block RAM of a copy

  subtype ix_t  is unsigned(SET_BITS - 1 downto 0);
  subtype tag_t is std_logic_vector(TB - 1 downto 0);
  type tag_way_t is array (0 to 3) of tag_t;
  type tag_arr_t is array (0 to NS - 1) of tag_way_t;
  type val_arr_t is array (0 to NS - 1) of std_logic_vector(3 downto 0);
  type rr_arr_t  is array (0 to NS - 1) of unsigned(1 downto 0);
  type ix4_t     is array (0 to 3) of ix_t;
  type way4_t    is array (0 to 3) of unsigned(1 downto 0);
  type ra4_t     is array (0 to 3) of unsigned(AW - 1 downto 0);
  type w4_t      is array (0 to 3) of std_logic_vector(31 downto 0);
  type state_t   is (F_IDLE, F_VICT, F_FILL, F_DONE, F_DIR);

  -- set of a line address: fold of the 16 bits into SET_BITS bits
  function fold(la : std_logic_vector(15 downto 0)) return ix_t is
    variable r : ix_t := (others => '0');
  begin
    for k in 0 to 15 loop
      r(k mod SET_BITS) := r(k mod SET_BITS) xor la(k);
    end loop;
    return r;
  end function;

  -- first lane at or above k with a mask bit, 4 if none
  function next_lane(m : std_logic_vector(3 downto 0); k : natural) return natural is
  begin
    for l in 0 to 3 loop
      if l >= k and m(l) = '1' then
        return l;
      end if;
    end loop;
    return 4;
  end function;

  -- true if each byte has 2 equal nibble bits (a byte write can do the write)
  function byte_mask(nm : std_logic_vector(7 downto 0)) return boolean is
  begin
    for y in 0 to 3 loop
      if nm(2 * y) /= nm(2 * y + 1) then
        return false;
      end if;
    end loop;
    return true;
  end function;

  function la_of(a : std_logic_vector(79 downto 0); l : natural) return std_logic_vector is
  begin
    return a(20 * l + 19 downto 20 * l + 4);
  end function;

  -- Tags (K187): one copy in distributed RAM for each read port, one write port. An array of flip-flops with 15 read
  -- ports made multiplexers that the router could not route (VU12). Ports: 0 to 3 probe lines, 4 to 7 the lanes of S1,
  -- 8 pq, 9 to 12 the lines of the look ahead quad, 13 and 14 the snoop registers.
  constant NP : natural := 15;
  type tag_ram_t is array (0 to NS - 1) of tag_t;
  type ixp_t     is array (0 to NP - 1) of ix_t;
  type tagp_t    is array (0 to NP - 1) of tag_way_t;
  signal rix     : ixp_t;
  signal rtg     : tagp_t;
  -- write of a tag: one clock after F_VICT. The way is not valid from F_VICT to the end of the fill, thus no
  -- compare uses the tag in this clock.
  signal tw_v    : std_logic := '0';
  signal tw_ix   : ix_t := (others => '0');
  signal tw_w    : unsigned(1 downto 0) := (others => '0');
  signal tw_d    : tag_t := (others => '0');
  attribute ram_style : string;
  signal val     : val_arr_t := (others => (others => '0'));
  signal rr      : rr_arr_t := (others => (others => '0'));

  -- S1
  signal s1_v    : std_logic := '0';
  signal s1_a    : std_logic_vector(79 downto 0) := (others => '0');
  signal s1_m    : std_logic_vector(3 downto 0) := (others => '0');
  signal s1_nc   : std_logic := '0';
  signal s1_ix   : ix4_t := (others => (others => '0'));
  signal hit     : std_logic_vector(3 downto 0);
  signal way     : way4_t;
  signal all_hit : std_logic;
  signal adv_hit : std_logic;
  signal adv_dir : std_logic;
  signal s1_free : std_logic;
  signal miss_l  : natural range 0 to 3;
  signal excl    : std_logic_vector(3 downto 0);
  signal sn_blk  : std_logic;                            -- WUPD: a lane of S1 has the line of the snoop register

  -- snoop register
  signal sn_v    : std_logic := '0';
  signal sn_la   : std_logic_vector(15 downto 0) := (others => '0');
  signal sn_ix   : ix_t := (others => '0');
  signal inv_r   : std_logic := '0';
  signal sn_d    : std_logic_vector(31 downto 0) := (others => '0');
  signal sn_nm   : std_logic_vector(7 downto 0) := (others => '0');
  signal sn_w    : unsigned(3 downto 0) := (others => '0');
  signal sn2_v   : std_logic := '0';                     -- snoop register of the second write port
  -- PUPD: a write update that waits for the block RAM write port (a fill response had it in the snoop clock)
  signal pu_v    : std_logic := '0';
  signal pu_la   : std_logic_vector(15 downto 0) := (others => '0');
  signal pu_ix   : ix_t := (others => '0');
  signal pu_way  : natural range 0 to 3 := 0;
  signal pu_d    : std_logic_vector(31 downto 0) := (others => '0');
  signal pu_nm   : std_logic_vector(7 downto 0) := (others => '0');
  signal pu_w    : unsigned(3 downto 0) := (others => '0');
  signal sn2_la  : std_logic_vector(15 downto 0) := (others => '0');
  signal sn2_ix  : ix_t := (others => '0');

  -- fill and direct reads
  signal fs      : state_t := F_IDLE;
  signal m_la    : std_logic_vector(15 downto 0) := (others => '0');
  signal m_ix    : ix_t := (others => '0');
  signal m_excl  : std_logic_vector(3 downto 0) := (others => '0');
  signal m_way   : unsigned(1 downto 0) := (others => '0');
  signal poison  : std_logic := '0';
  signal m_hit   : std_logic;                            -- the snoop register has the line of the fill
  signal nreq    : natural range 0 to 16 := 0;
  signal nrsp    : natural range 0 to 15 := 0;
  signal qk      : natural range 0 to 4 := 4;            -- lane of the next direct read request
  signal rk      : natural range 0 to 4 := 4;            -- lane of the next direct read response
  signal dq      : w4_t := (others => (others => '0'));
  signal dout_v  : std_logic := '0';
  signal rd_v    : std_logic;

  -- block RAM write port (all copies) and the hit pipeline
  signal wr_v    : std_logic := '0';
  signal wr_a    : unsigned(BW - 1 downto 0) := (others => '0');
  signal wr_d    : std_logic_vector(32 * FW - 1 downto 0) := (others => '0');
  signal wr_be   : std_logic_vector(4 * FW - 1 downto 0) := (others => '0');  -- byte enables of the banks
  signal ra      : ra4_t := (others => (others => '0'));
  signal q1      : w4_t := (others => (others => '0'));
  signal q2      : w4_t := (others => (others => '0'));
  signal hp      : std_logic_vector(1 to 3) := (others => '0');
  signal pp      : std_logic_vector(1 to 3) := (others => '0');
  signal probe_fire : std_logic;
  signal probe_ra : ra4_t;

  -- prefetch (PREF)
  signal pf      : std_logic := '0';                     -- the fill in progress is a prefetch
  signal pq_v    : std_logic := '0';                     -- a prefetch is requested
  signal pq_la   : std_logic_vector(15 downto 0) := (others => '0');
  signal lm_la   : std_logic_vector(15 downto 0) := (others => '1');  -- line of the last demand fill
  signal m_near  : std_logic := '0';                     -- the demand fill is for a nearest quad
  signal pfb     : val_arr_t := (others => (others => '0'));  -- the line came by a prefetch and has no hit yet
  signal pq_in   : std_logic;                            -- the line of pq is in the cache or in a snoop register
  signal pq_ex   : std_logic_vector(3 downto 0);         -- ways of the set of pq with a line of the quad in S1
  signal pf_go   : std_logic;                            -- F_IDLE: the prefetch starts
  signal s1_wait : std_logic;                            -- S1 has a quad that does not hit
  constant PFE   : boolean := PREF or LOOK;              -- the prefetch engine (pq, pf)
  signal la_want : std_logic;                            -- LOOK: the look ahead quad has a line that is not on the way
  signal la_line : std_logic_vector(15 downto 0);        -- LOOK: that line

begin
  -- read ports of the tag copies (see the declaration of rtg)
  g_rix : for l in 0 to 3 generate
    rix(l)     <= fold(la_of(i_probe_addr, l));
    rix(4 + l) <= s1_ix(l);
    rix(9 + l) <= fold(la_of(i_la_addr, l));
  end generate g_rix;
  rix(8)  <= fold(pq_la);
  rix(13) <= sn_ix;
  rix(14) <= sn2_ix;
  g_tport : for p in 0 to NP - 1 generate
    g_tway : for w in 0 to 3 generate
      signal ram : tag_ram_t := (others => (others => '0'));
      attribute ram_style of ram : signal is "distributed";
    begin
      p_tw : process (clk)
      begin
        if rising_edge(clk) then
          if tw_v = '1' and tw_w = to_unsigned(w, 2) then
            ram(to_integer(tw_ix)) <= tw_d;
          end if;
        end if;
      end process p_tw;
      rtg(p)(w) <= ram(to_integer(rix(p)));
    end generate g_tway;
  end generate g_tport;

  -- Tag checks for all four probe lanes run beside fill requests and responses.
  p_probe : process(all)
    variable la : std_logic_vector(15 downto 0);
    variable ix : ix_t;
    variable found, ok : boolean;
    variable selected : unsigned(1 downto 0);
  begin
    ok := true;
    for l in 0 to 3 loop
      la := la_of(i_probe_addr, l); ix := fold(la);
      found := false; selected := (others => '0');
      for w in 0 to 3 loop
        if val(to_integer(ix))(w) = '1' and rtg(l)(w) = la(15 downto SET_BITS) then
          found := true; selected := to_unsigned(w, 2);
        end if;
      end loop;
      if (sn_v = '1' and sn_la = la) or (sn2_v = '1' and sn2_la = la) or inv_r = '1' then found := false; end if;
      if PUPD and pu_v = '1' and pu_la = la then found := false; end if;
      if i_probe_mask(l) = '1' and not found then ok := false; end if;
      probe_ra(l) <= selected & ix & unsigned(i_probe_addr(20*l+3 downto 20*l));
    end loop;
    probe_fire <= '0';
    if i_probe = '1' and fs = F_FILL and pf = '0' and ok and rst = '0' then probe_fire <= '1'; end if;
  end process;
  o_probe_accept <= probe_fire;
  o_probe_valid <= pp(3);
  probe_outputs : for l in 0 to 3 generate
    o_probe_data(32*l+31 downto 32*l) <= q2(l);
  end generate;

  ----------------------------------------------------------------------------
  -- S1: compare of the 4 lanes
  ----------------------------------------------------------------------------
  p_hit : process (all)
    variable la  : std_logic_vector(15 downto 0);
    variable hw  : std_logic_vector(3 downto 0);
    variable ok  : std_logic;
    variable ml  : natural range 0 to 3;
    variable fnd : boolean;
    variable h   : std_logic_vector(3 downto 0);
    variable wy  : way4_t;
    variable ex  : std_logic_vector(3 downto 0);
    variable sb  : std_logic;
  begin
    ok := '1'; ml := 0; fnd := false; sb := '0';
    for l in 0 to 3 loop
      la := la_of(s1_a, l);
      if WUPD and s1_m(l) = '1' and sn_v = '1' and sn_la = la then sb := '1'; end if;
      if PUPD and s1_m(l) = '1' and pu_v = '1' and pu_la = la then sb := '1'; end if;
      for w in 0 to 3 loop
        if val(to_integer(s1_ix(l)))(w) = '1' and rtg(4 + l)(w) = la(15 downto SET_BITS) then
          hw(w) := '1';
        else
          hw(w) := '0';
        end if;
      end loop;
      if hw /= "0000" and not ((sn_v = '1' and sn_la = la) or (sn2_v = '1' and sn2_la = la) or inv_r = '1' or
                               (PUPD and pu_v = '1' and pu_la = la)) then
        h(l) := '1';
      else
        h(l) := '0';
      end if;
      wy(l)(1) := hw(2) or hw(3);
      wy(l)(0) := hw(1) or hw(3);
      if s1_m(l) = '1' and h(l) = '0' then
        ok := '0';
        if not fnd then
          ml := l; fnd := true;
        end if;
      end if;
    end loop;
    -- ways that hold a line of another lane of the quad in the set of the first missing lane
    ex := "0000";
    for l in 0 to 3 loop
      if s1_m(l) = '1' and h(l) = '1' and s1_ix(l) = s1_ix(ml) then
        ex(to_integer(wy(l))) := '1';
      end if;
    end loop;
    hit <= h; way <= wy; all_hit <= ok; miss_l <= ml; excl <= ex; sn_blk <= sb;
  end process p_hit;

  adv_hit <= '1' when s1_v = '1' and i_go = '1' and all_hit = '1' and
                      (fs = F_IDLE or (PFE and pf = '1' and fs /= F_DIR)) else '0';

  -- prefetch: the line of pq in the cache, and the ways of the quad in S1 in the set of pq
  p_pq : process (all)
    variable ix : ix_t;
    variable ex : std_logic_vector(3 downto 0);
  begin
    ix := fold(pq_la);
    pq_in <= '0';
    for w in 0 to 3 loop
      if val(to_integer(ix))(w) = '1' and rtg(8)(w) = pq_la(15 downto SET_BITS) then pq_in <= '1'; end if;
    end loop;
    if (sn_v = '1' and sn_la = pq_la) or (sn2_v = '1' and sn2_la = pq_la) or inv_r = '1' then pq_in <= '1'; end if;
    ex := "0000";
    for l in 0 to 3 loop
      if s1_v = '1' and s1_m(l) = '1' and hit(l) = '1' and s1_ix(l) = ix then ex(to_integer(way(l))) := '1'; end if;
    end loop;
    pq_ex <= ex;
  end process p_pq;
  -- Look ahead (LOOK): a line of the look ahead quad is on the way if it is in the cache, in a snoop register, in pq,
  -- in the fill in progress or in the quad in S1 (S1 fills it itself). The first line that is not on the way goes
  -- into pq when pq is free. The quad is taken when all its lines are on the way.
  p_la : process (all)
    variable la   : std_logic_vector(15 downto 0);
    variable ix   : ix_t;
    variable onway   : boolean;
    variable fnd  : boolean;
  begin
    fnd := false; la_line <= (others => '0');
    for l in 0 to 3 loop
      la := la_of(i_la_addr, l); ix := fold(la);
      onway := false;
      for w in 0 to 3 loop
        if val(to_integer(ix))(w) = '1' and rtg(9 + l)(w) = la(15 downto SET_BITS) then onway := true; end if;
      end loop;
      if (sn_v = '1' and sn_la = la) or (sn2_v = '1' and sn2_la = la) then onway := true; end if;
      if pq_v = '1' and pq_la = la then onway := true; end if;
      if fs /= F_IDLE and fs /= F_DIR and m_la = la then onway := true; end if;
      for k in 0 to 3 loop
        if s1_v = '1' and s1_m(k) = '1' and la_of(s1_a, k) = la then onway := true; end if;
      end loop;
      if i_la_mask(l) = '1' and not onway and not fnd then
        fnd := true; la_line <= la;
      end if;
    end loop;
    if LOOK and i_la_valid = '1' and fnd then la_want <= '1'; else la_want <= '0'; end if;
    if LOOK and i_la_valid = '1' and not fnd and inv_r = '0' then o_la_take <= '1'; else o_la_take <= '0'; end if;
  end process p_la;
  s1_wait <= s1_v and not all_hit;
  o_hint_v  <= (la_want & pq_v) when LOOK else "00";
  o_hint_la <= la_line & pq_la;
  pf_go   <= '1' when PFE and fs = F_IDLE and pq_v = '1' and s1_wait = '0' and pq_in = '0' and pq_ex /= "1111" else '0';
  adv_dir <= '1' when fs = F_DIR and i_rsp_valid = '1' and next_lane(s1_m, rk + 1) = 4 else '0';
  s1_free <= adv_hit or adv_dir;
  o_ready <= (not s1_v) or s1_free;
  m_hit   <= '1' when (sn_v = '1' and sn_la = m_la) or (sn2_v = '1' and sn2_la = m_la) or inv_r = '1' else '0';

  rd_v       <= '1' when (fs = F_FILL and nreq < NB) or (fs = F_DIR and qk < 4) else '0';
  o_rd_valid <= rd_v;
  p_rda : process (all)
  begin
    if fs = F_FILL then
      o_rd_addr <= m_la & std_logic_vector(to_unsigned((nreq * FW) mod 16, 4));
    else
      case qk is
        when 0      => o_rd_addr <= s1_a(19 downto 0);
        when 1      => o_rd_addr <= s1_a(39 downto 20);
        when 2      => o_rd_addr <= s1_a(59 downto 40);
        when others => o_rd_addr <= s1_a(79 downto 60);
      end case;
    end if;
  end process p_rda;

  ----------------------------------------------------------------------------
  -- control: S1, snoop, valid bits, fill and direct reads
  ----------------------------------------------------------------------------
  p_ctl : process (clk)
    variable vict : natural range 0 to 3;
    variable fnd  : boolean;
    variable w    : natural range 0 to 3;
    variable nx   : natural range 0 to 4;
    variable upd  : boolean;
    variable app  : boolean;                             -- PUPD: the waiting update writes in this clock
    variable fwr  : boolean;                             -- a fill response writes the block RAM in this clock
    variable uway : natural range 0 to 3;
  begin
    if rising_edge(clk) then
      sn_v  <= i_wr_valid;
      sn_la <= i_wr_addr(19 downto 4);
      sn_ix <= fold(i_wr_addr(19 downto 4));
      sn_d  <= i_wr_data;
      sn_nm <= i_wr_nmask;
      sn_w  <= unsigned(i_wr_addr(3 downto 0));
      sn2_v  <= i_wr2_valid;
      sn2_la <= i_wr2_addr(19 downto 4);
      sn2_ix <= fold(i_wr2_addr(19 downto 4));
      inv_r <= i_inval;
      -- S1 takes the next quad
      if s1_v = '0' or s1_free = '1' then
        s1_v <= i_valid;
        if i_valid = '1' then
          s1_a  <= i_addr;
          s1_m  <= i_mask;
          s1_nc <= i_nc;
          for l in 0 to 3 loop
            s1_ix(l) <= fold(la_of(i_addr, l));
          end loop;
        end if;
      end if;
      -- hit pipeline: S2 read address, S3 block RAM, S4 output register
      hp <= adv_hit & hp(1 to 2);
      pp <= probe_fire & pp(1 to 2);
      -- synthesis translate_off
      if rst = '0' then
        assert not (hp(3) = '1' and pp(3) = '1')
          report "texture RAM output has two owners" severity failure;
      end if;
      -- synthesis translate_on
      for l in 0 to 3 loop
        ra(l) <= way(l) & s1_ix(l) & unsigned(s1_a(20 * l + 3 downto 20 * l));
        if probe_fire = '1' then ra(l) <= probe_ra(l); end if;
      end loop;
      q2 <= q1;
      dout_v <= '0';
      wr_v   <= '0';
      tw_v <= '0';
      -- snoop: the line of the write becomes invalid, or (WUPD) the write updates the line
      upd := false; uway := 0; app := false;
      fwr := fs = F_FILL and i_rsp_valid = '1';
      -- PUPD: the waiting update writes when no fill response has the write port. It writes only if its line is
      -- still valid and is not the line of the fill in progress (else the line has a new owner and the data is old).
      -- m_way is the way of the fill only in F_FILL and F_DONE. In F_VICT it is the way of the fill before (KNOWLEDGE
      -- K208). If F_VICT selects the way of the update, the update writes the old line, and the fill writes all
      -- words of the line after it.
      if PUPD and pu_v = '1' and not fwr then
        pu_v <= '0';
        if val(to_integer(pu_ix))(pu_way) = '1' and
           not ((fs = F_FILL or fs = F_DONE) and m_ix = pu_ix and to_integer(m_way) = pu_way) then
          app := true;
        end if;
      end if;
      if sn_v = '1' then
        for k in 0 to 3 loop
          if val(to_integer(sn_ix))(k) = '1' and rtg(13)(k) = sn_la(15 downto SET_BITS) then
            if WUPD and byte_mask(sn_nm) and not fwr and not app then
              upd := true; uway := k;
            elsif PUPD and WUPD and byte_mask(sn_nm) and (pu_v = '0' or app) then
              -- the write port is busy: the update waits in pu (the line stays valid, but does not hit)
              pu_v <= '1'; pu_la <= sn_la; pu_ix <= sn_ix; pu_way <= k; pu_d <= sn_d; pu_nm <= sn_nm; pu_w <= sn_w;
            else
              val(to_integer(sn_ix))(k) <= '0';
            end if;
          end if;
        end loop;
      end if;
      -- second snoop: after the first snoop, thus the line becomes invalid also with an update of the first snoop
      if sn2_v = '1' then
        for k in 0 to 3 loop
          if val(to_integer(sn2_ix))(k) = '1' and rtg(14)(k) = sn2_la(15 downto SET_BITS) then
            val(to_integer(sn2_ix))(k) <= '0';
          end if;
        end loop;
      end if;
      if fs /= F_IDLE and fs /= F_DIR and m_hit = '1' then
        poison <= '1';
      end if;
      case fs is
        when F_IDLE =>
          pf <= '0';
          if pf_go = '1' then
            m_la   <= pq_la;
            m_ix   <= fold(pq_la);
            m_excl <= pq_ex;
            poison <= '0';
            pf     <= '1';
            pq_v   <= '0';
            fs     <= F_VICT;
          elsif s1_v = '1' and i_go = '1' and all_hit = '0' and sn_blk = '0' then
            if s1_nc = '0' then
              m_la   <= la_of(s1_a, miss_l);
              m_ix   <= s1_ix(miss_l);
              m_excl <= excl;
              m_near <= '1' when s1_m = "0001" else '0';
              poison <= '0';
              fs     <= F_VICT;
            else
              qk <= next_lane(s1_m, 0);
              rk <= next_lane(s1_m, 0);
              fs <= F_DIR;
            end if;
          end if;
        when F_VICT =>
          -- an invalid way first, else the round robin way (never a way of the quad)
          fnd := false; vict := 0;
          for k in 0 to 3 loop
            w := (to_integer(rr(to_integer(m_ix))) + k) mod 4;
            if not fnd and m_excl(w) = '0' and val(to_integer(m_ix))(w) = '0' then
              vict := w; fnd := true;
            end if;
          end loop;
          for k in 0 to 3 loop
            w := (to_integer(rr(to_integer(m_ix))) + k) mod 4;
            if not fnd and m_excl(w) = '0' then
              vict := w; fnd := true;
            end if;
          end loop;
          val(to_integer(m_ix))(vict)  <= '0';
          pfb(to_integer(m_ix))(vict)  <= '0';
          tw_v <= '1'; tw_ix <= m_ix; tw_w <= to_unsigned(vict, 2); tw_d <= m_la(15 downto SET_BITS);
          rr(to_integer(m_ix))         <= to_unsigned(vict, 2) + 1;
          m_way <= to_unsigned(vict, 2);
          nreq  <= 0;
          nrsp  <= 0;
          fs    <= F_FILL;
        when F_FILL =>
          if rd_v = '1' and i_rd_ready = '1' then
            nreq <= nreq + 1;
          end if;
          if i_rsp_valid = '1' then
            wr_v <= '1';
            wr_a <= resize(m_way & m_ix & to_unsigned(nrsp * FW, 4) srl LFW, BW);
            if FW = 1 then wr_d <= i_rsp_data; else wr_d <= i_rsp_line(32 * FW - 1 downto 0); end if;
            wr_be <= (others => '1');
            if nrsp = NB - 1 then
              nrsp <= 0;
              fs <= F_DONE;
            else
              nrsp <= nrsp + 1;
            end if;
          end if;
        when F_DONE =>
          -- the last word is in the block RAM at this clock edge
          val(to_integer(m_ix))(to_integer(m_way)) <= not (poison or m_hit);
          fs <= F_IDLE;
          if PFE then
            if pf = '1' then
              pfb(to_integer(m_ix))(to_integer(m_way)) <= not (poison or m_hit);
            else
              -- trigger 1: a vertical walk of a nearest quad
              lm_la <= m_la;
              if not LOOK and m_near = '1' and unsigned(m_la) = unsigned(lm_la) + 1 then
                pq_v  <= '1';
                pq_la <= std_logic_vector(unsigned(m_la) + 1);
              end if;
            end if;
          end if;
        when F_DIR =>
          if rd_v = '1' and i_rd_ready = '1' then
            qk <= next_lane(s1_m, qk + 1);
          end if;
          if i_rsp_valid = '1' then
            dq(rk) <= i_rsp_data;
            nx := next_lane(s1_m, rk + 1);
            rk <= nx;
            if nx = 4 then
              dout_v <= '1';
              fs     <= F_IDLE;
            end if;
          end if;
      end case;
      if pf_go = '0' and fs = F_IDLE and pq_v = '1' and (pq_in = '1' or pq_ex = "1111") then
        pq_v <= '0';                    -- the line is in the cache, or no way is free
      end if;
      -- trigger 2: the first hit of a nearest quad in a line that came by a prefetch
      if PREF and not LOOK and adv_hit = '1' and s1_m = "0001" and pfb(to_integer(s1_ix(0)))(to_integer(way(0))) = '1' then
        pfb(to_integer(s1_ix(0)))(to_integer(way(0))) <= '0';
        pq_v  <= '1';
        pq_la <= std_logic_vector(unsigned(la_of(s1_a, 0)) + 1);
      end if;
      -- look ahead: the first line of the look ahead quad that is not on the way goes into a free pq
      if la_want = '1' and pq_v = '0' then
        pq_v  <= '1';
        pq_la <= la_line;
      end if;
      if app then
        wr_v <= '1';
        wr_a <= resize(to_unsigned(pu_way, 2) & pu_ix & pu_w srl LFW, BW);
        for b in 0 to FW - 1 loop
          wr_d(32 * b + 31 downto 32 * b) <= pu_d;
          for y in 0 to 3 loop
            if to_integer(pu_w) mod FW = b then
              wr_be(4 * b + y) <= pu_nm(2 * y);
            else
              wr_be(4 * b + y) <= '0';
            end if;
          end loop;
        end loop;
      end if;
      if upd then
        -- the fill does not write the block RAM in this clock (see above)
        wr_v <= '1';
        wr_a <= resize(to_unsigned(uway, 2) & sn_ix & sn_w srl LFW, BW);
        for b in 0 to FW - 1 loop
          wr_d(32 * b + 31 downto 32 * b) <= sn_d;
          for y in 0 to 3 loop
            if to_integer(sn_w) mod FW = b then
              wr_be(4 * b + y) <= sn_nm(2 * y);
            else
              wr_be(4 * b + y) <= '0';
            end if;
          end loop;
        end loop;
      end if;
      if inv_r = '1' then
        val <= (others => (others => '0'));
      end if;
      if rst = '1' then
        val    <= (others => (others => '0'));
        pfb    <= (others => (others => '0'));
        pf     <= '0';
        pq_v   <= '0';
        s1_v   <= '0';
        hp     <= (others => '0');
        pp     <= (others => '0');
        dout_v <= '0';
        wr_v   <= '0';
        sn_v   <= '0';
        sn2_v  <= '0';
        pu_v   <= '0';
        inv_r  <= '0';
        fs     <= F_IDLE;
      end if;
    end if;
  end process p_ctl;

  ----------------------------------------------------------------------------
  -- data: 4 copies, one write port (the fill), one read port for each lane.
  -- Each copy has FW block RAMs: word index mod FW selects the block RAM.
  ----------------------------------------------------------------------------
  g_ram : for l in 0 to 3 generate
    type bq_t is array (0 to FW - 1) of std_logic_vector(31 downto 0);
    signal bq : bq_t;
    signal bsel : natural range 0 to FW - 1 := 0;
  begin
    g_bank : for b in 0 to FW - 1 generate
      type ram_t is array (0 to 2 ** BW - 1) of std_logic_vector(31 downto 0);
      signal mem : ram_t := (others => (others => '0'));
      attribute ram_style : string;
      attribute ram_style of mem : signal is "block";
    begin
      p_ram : process (clk)
      begin
        if rising_edge(clk) then
          -- byte write template of Vivado (KNOWLEDGE K104)
          for y in 0 to 3 loop
            if wr_v = '1' and wr_be(4 * b + y) = '1' then
              mem(to_integer(wr_a))(8 * y + 7 downto 8 * y) <= wr_d(32 * b + 8 * y + 7 downto 32 * b + 8 * y);
            end if;
          end loop;
          bq(b) <= mem(to_integer(ra(l)(AW - 1 downto LFW)));
        end if;
      end process p_ram;
    end generate g_bank;
    p_sel : process (clk)
    begin
      if rising_edge(clk) then
        bsel <= to_integer(ra(l)) mod FW;
      end if;
    end process p_sel;
    q1(l) <= bq(bsel);
  end generate g_ram;

  o_valid <= hp(3) or dout_v;
  g_out : for l in 0 to 3 generate
    o_data(32 * l + 31 downto 32 * l) <= q2(l) when hp(3) = '1' else dq(l);
  end generate g_out;

  o_ev_done <= s1_free;
  o_ev_fill <= '1' when fs = F_VICT and pf = '0' else '0';

  o_ev_dir  <= adv_dir;
  o_ev_wait <= s1_v and not s1_free;
  o_pf      <= pf;

end architecture rtl;

-- Keep the public blocking interface and its timing unchanged.
library ieee;
use ieee.std_logic_1164.all;
entity gs_texc is
  generic (SET_BITS : natural range 2 to 7 := 5; WUPD : boolean := false; FW : positive := 1; PREF : boolean := false;
           LOOK : boolean := false; PUPD : boolean := false);
  port (
    clk, rst, i_valid : in std_logic;
    o_ready : out std_logic;
    i_addr : in std_logic_vector(79 downto 0);
    i_mask : in std_logic_vector(3 downto 0);
    i_nc, i_go : in std_logic;
    o_valid : out std_logic;
    o_data : out std_logic_vector(127 downto 0);
    o_rd_valid : out std_logic;
    o_rd_addr : out std_logic_vector(19 downto 0);
    i_rd_ready, i_rsp_valid : in std_logic;
    i_rsp_data : in std_logic_vector(31 downto 0);
    i_wr_valid : in std_logic;
    i_wr_addr : in std_logic_vector(19 downto 0);
    i_inval : in std_logic;
    o_ev_done, o_ev_fill, o_ev_dir, o_ev_wait : out std_logic;
    i_wr_data : in std_logic_vector(31 downto 0) := (others => '0');
    i_wr_nmask : in std_logic_vector(7 downto 0) := (others => '1');
    i_rsp_line : in std_logic_vector(511 downto 0) := (others => '0');  -- fill response with FW words (FW > 1)
    i_wr2_valid : in std_logic := '0';
    i_wr2_addr : in std_logic_vector(19 downto 0) := (others => '0');
    o_pf : out std_logic;               -- '1': the fill in progress is a prefetch (PREF)
    i_la_valid : in std_logic := '0';   -- look ahead quad (LOOK)
    i_la_addr : in std_logic_vector(79 downto 0) := (others => '0');
    i_la_mask : in std_logic_vector(3 downto 0) := (others => '0');
    o_la_take : out std_logic;
    o_hint_v : out std_logic_vector(1 downto 0);
    o_hint_la : out std_logic_vector(31 downto 0)
  );
end entity;
architecture compatible of gs_texc is
begin
  cache : entity work.gs_texc_store
    generic map (SET_BITS => SET_BITS, WUPD => WUPD, FW => FW, PREF => PREF, LOOK => LOOK, PUPD => PUPD)
    port map (clk, rst, i_valid, o_ready, i_addr, i_mask, i_nc, i_go,
      o_valid, o_data, o_rd_valid, o_rd_addr, i_rd_ready, i_rsp_valid, i_rsp_data,
      i_wr_valid, i_wr_addr, i_inval, o_ev_done, o_ev_fill, o_ev_dir, o_ev_wait,
      '0', (others => '0'), (others => '0'), open, open, open, i_rsp_line, i_wr_data, i_wr_nmask, i_wr2_valid, i_wr2_addr,
      o_pf, i_la_valid, i_la_addr, i_la_mask, o_la_take, o_hint_v, o_hint_la);
end architecture;
