-------------------------------------------------------------------------------
-- Title      : Testbench of gs_texc (texture cache with a quad port)
-- File       : gs_texc_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- The testbench has a memory model of 2**20 words with one port: in each clock it takes a read request of the
-- unit or a write (never both). The responses come in order after MIN_LAT to MIN_LAT + MAX_LAT clocks, the data
-- is the word at the clock of the read handshake. i_rd_ready is '1' in RDY_PCT percent of the clocks.
-- Writes: the core writes (i_wr_valid, i_wr_addr) and the host writes (i_inval) change the memory model at the
-- clock of the handshake. A write never changes a word of a quad that the unit took and did not give yet (rule
-- of the unit), except in phase G. The addresses of the quads and of the writes are in 4 regions of 1024 words
-- with different tags, thus the lines conflict in the sets.
-- Phases:
--   D  directed, one operation at a time (a quad, a core write or a host write), the unit is empty between
--      two operations. A model of the cache (same sets, ways, victim rule) gives the number of fills of each
--      quad. The testbench compares it and the number of read requests. Bilinear quads (2 x 2 words of
--      neighbour lines), nearest quads (lane 0) and random quads, some with i_nc = '1'.
--   R  rate: 4 lines are loaded, then N_RATE quads that hit come back to back with i_go = '1'. The unit must take
--      one quad in each clock, and each o_valid must come 4 clocks after the input handshake.
--   P  poison: the testbench writes into the line of the last fill request while the fill runs (at a random
--      clock up to 2 clocks after the last response). Each third write is a host write (i_inval). The same
--      quad and a nearest quad on the written word follow. They must see the new data.
--   G  i_go (the overlap mode of gs_core): the lines of a quad are in the cache. The quad waits in S1 with
--      i_go = '0'. A core write or a host write changes a word of the quad. i_go becomes '1' 1 to 3 clocks after
--      the write handshake. The quad must give the new word (snoop forwarding). One third of the quads have
--      i_nc = '1'.
--   S  stream (PREF = true): nearest quads walk word by word through the lines of a region (a vertical walk), with
--      jumps, random i_go and core writes into the next lines (poison of a prefetch). At the end the number of
--      demand fills must be less than one half of the lines (the prefetch works).
--   X  random: quads in each clock (IN_PCT), random i_go (GO_PCT), segments with random i_nc and a random
--      part of the regions (128 to 1024 words, many hits or many misses), core writes (WR_PCT) and host writes
--      into the regions, also into the line of the last read request. With WR_RUN > 1 a core write starts a
--      run of WR_RUN writes into one line (as the pixel writes of a sprite), and the run starts in a line of the
--      next quad. Thus many updates of PUPD wait in pu while a fill starts (KNOWLEDGE K208).
-- Checks in all phases: o_data of each quad (the lanes of the mask) = memory model, the order of the quads,
-- o_ev_done = quads, o_ev_fill (one clock after the decision) only after i_go = '1' and for a quad with
-- i_nc = '0', o_ev_dir only for a quad with i_nc = '1', a hit (o_ev_done without o_ev_dir) only with i_go = '1', the fill requests of a fill are the 16
-- words of a line of a lane of the quad in order, the direct reads are the lanes of the mask in order, a quad
-- needs at most one fill for each line of its lanes, one more for each write into these lines and one more for
-- each line after a host write (while it is in the unit), o_rd_valid and o_rd_addr stay until the handshake, each
-- quad leaves the unit within 20000 clocks. PREF = true: a fill with o_pf = '1' (prefetch) has the 16 words of one
-- line in order, and phase D does not compare the fills with the model (the prefetch changes the cache).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity gs_texc_tb is
  generic (
    SEED     : positive := 1;
    SET_BITS : natural  := 5;
    MIN_LAT  : positive := 1;       -- clocks from the read handshake to the response, at least 1
    MAX_LAT  : natural  := 6;       -- random extra latency
    RDY_PCT  : natural  := 80;
    GO_PCT   : natural  := 85;
    IN_PCT   : natural  := 70;
    WR_PCT   : natural  := 10;
    N_SEQ    : natural  := 3000;
    N_RATE   : natural  := 200;
    N_POIS   : natural  := 300;
    N_HOLD   : natural  := 300;
    N_RND    : natural  := 20000;
    WUPD     : boolean  := false;     -- write update of the unit (a write into a valid line updates the line)
    WR2      : boolean  := false;     -- about one half of the core writes use the second write port (i_wr2_valid)
    NM_PCT   : natural  := 0;         -- core writes with a random nibble mask (percent), else all nibbles
    FW       : positive := 1;         -- words of a fill response of the unit (1, 4 or 16)
    PREF     : boolean  := false;     -- prefetch of the unit
    PUPD     : boolean  := false;     -- (with WUPD) a write update can wait one clock for the write port
    N_STRM   : natural  := 20000;     -- quads of phase S (PREF)
    WR_RUN   : positive := 1          -- phase X: a core write starts a run of WR_RUN writes into the same line
                                      -- (WR_RUN > 1: the run starts in the line of lane 0 of the next quad)
  );
end entity gs_texc_tb;

architecture sim of gs_texc_tb is

  signal clk         : std_logic := '0';
  signal rst         : std_logic := '1';
  signal i_valid     : std_logic := '0';
  signal o_ready     : std_logic;
  signal i_addr      : std_logic_vector(79 downto 0) := (others => '0');
  signal i_mask      : std_logic_vector(3 downto 0) := (others => '0');
  signal i_nc        : std_logic := '0';
  signal i_go        : std_logic := '1';
  signal o_valid     : std_logic;
  signal o_data      : std_logic_vector(127 downto 0);
  signal o_rd_valid  : std_logic;
  signal o_rd_addr   : std_logic_vector(19 downto 0);
  signal i_rd_ready  : std_logic := '0';
  signal i_rsp_valid : std_logic := '0';
  signal i_rsp_data  : std_logic_vector(31 downto 0) := (others => '0');
  signal i_rsp_line  : std_logic_vector(511 downto 0) := (others => '0');
  signal i_wr_valid  : std_logic := '0';
  signal i_wr_addr   : std_logic_vector(19 downto 0) := (others => '0');
  signal i_inval     : std_logic := '0';
  signal i_wr_data   : std_logic_vector(31 downto 0) := (others => '0');
  signal i_wr_nmask  : std_logic_vector(7 downto 0) := (others => '1');
  signal i_wr2_valid : std_logic := '0';
  signal i_wr2_addr  : std_logic_vector(19 downto 0) := (others => '0');
  signal o_ev_done   : std_logic;
  signal o_ev_fill   : std_logic;
  signal o_ev_dir    : std_logic;
  signal o_ev_wait   : std_logic;
  signal o_pf        : std_logic;
  signal done        : boolean := false;

begin

  clk <= not clk after 5 ns when not done;

  dut : entity work.gs_texc
    generic map (SET_BITS => SET_BITS, WUPD => WUPD, FW => FW, PREF => PREF, PUPD => PUPD)
    port map (
      i_rsp_line => i_rsp_line,
      i_wr_data => i_wr_data, i_wr_nmask => i_wr_nmask, i_wr2_valid => i_wr2_valid, i_wr2_addr => i_wr2_addr,
      clk => clk, rst => rst,
      i_valid => i_valid, o_ready => o_ready, i_addr => i_addr, i_mask => i_mask, i_nc => i_nc, i_go => i_go,
      o_valid => o_valid, o_data => o_data,
      o_rd_valid => o_rd_valid, o_rd_addr => o_rd_addr, i_rd_ready => i_rd_ready,
      i_rsp_valid => i_rsp_valid, i_rsp_data => i_rsp_data,
      i_wr_valid => i_wr_valid, i_wr_addr => i_wr_addr, i_inval => i_inval,
      o_ev_done => o_ev_done, o_ev_fill => o_ev_fill, o_ev_dir => o_ev_dir, o_ev_wait => o_ev_wait, o_pf => o_pf
    );

  main : process
    constant NW    : natural := 2 ** 20;
    constant NS    : natural := 2 ** SET_BITS;
    constant QMAX  : natural := 64;
    constant RBASE : natural := 1024;           -- words of a region
    type mem_t   is array (0 to NW - 1) of integer;
    type mem_p   is access mem_t;
    type nat4_t  is array (0 to 3) of natural;
    type quad_t is record
      a    : nat4_t;
      m    : std_logic_vector(3 downto 0);
      nc   : std_logic;
      t_in : natural;                            -- clock of the input handshake
      fill : natural;                            -- fills while the quad was in S1
      nl   : natural;                            -- lines of the lanes of the mask
      ex   : natural;                            -- fills that writes allow in addition
    end record;
    type qarr_t  is array (0 to QMAX - 1) of quad_t;
    type line_t  is array (0 to 15) of integer;
    type rq_t    is record
      due  : natural;
      data : integer;
      line : line_t;
    end record;
    type rqarr_t is array (0 to 255) of rq_t;
    type mtag_t  is array (0 to NS - 1, 0 to 3) of integer;
    type mrr_t   is array (0 to NS - 1) of natural;
    type base_t  is array (0 to 3) of natural;
    constant BASES : base_t := (16#00000#, 16#12C00#, 16#7F400#, 16#FFC00#);

    variable mem     : mem_p := new mem_t;
    variable s1, s2  : positive := SEED;
    variable rv      : real;
    variable cyc     : natural := 0;
    variable nerr    : natural := 0;
    variable nchk    : natural := 0;
    -- in-flight quads (taken, not given), qd = first not done (in S1 or before)
    variable qa      : qarr_t;
    variable qh, qt  : natural := 0;              -- head (oldest), tail
    variable qd      : natural := 0;
    -- quad at the input
    variable pq      : quad_t;
    variable pv      : boolean := false;
    variable go_v    : std_logic := '1';
    -- read responses
    variable rq      : rqarr_t;
    variable rh, rt  : natural := 0;
    variable last_due : natural := 0;
    variable n_rdreq : natural := 0;
    variable last_rd : natural := 0;
    -- writes for the next clock
    variable wr_req  : boolean := false;
    variable wr_a    : natural := 0;
    variable wr_p2   : boolean := false;                 -- the write uses the second write port
    variable wr_d    : integer := 0;
    variable wr_nm   : std_logic_vector(7 downto 0) := (others => '1');
    variable inv_req : boolean := false;
    variable inv_a   : natural := 0;
    variable inv_d   : integer := 0;
    variable last_w  : integer := -1;             -- address of the last write of pick_write (-1: none)
    -- monitor of the read requests
    variable fl_n    : natural := 0;              -- requests of the open fill (0 to 16)
    variable fl_la   : natural := 0;
    variable dr_k    : natural := 0;              -- direct read requests of the quad in S1
    variable prev_rv : std_logic := '0';
    variable prev_ra : std_logic_vector(19 downto 0) := (others => '0');
    variable prev_rr : std_logic := '0';
    variable prev_go : std_logic := '0';
    -- counters
    variable n_in, n_out, n_done, n_fill, n_dir : natural := 0;
    variable n_pf    : natural := 0;              -- prefetch fills
    variable t_last  : natural := 0;
    variable t_vout  : natural := 0;
    variable rsp_cnt : natural := 0;              -- responses given
    -- model of the cache (phase D)
    variable mtag    : mtag_t;
    variable rsize   : natural := RBASE;          -- words of a region that the quads use (phase X: hot segments)
    variable mrr     : mrr_t;

    procedure err(msg : string) is
    begin
      nerr := nerr + 1;
      if nerr <= 30 then
        report "gs_texc_tb: ERROR at clock " & integer'image(cyc) & ": " & msg severity error;
      end if;
    end procedure;

    procedure chk(c : boolean; msg : string) is
    begin
      nchk := nchk + 1;
      if not c then err(msg); end if;
    end procedure;

    impure function rnd(n : positive) return natural is
    begin
      uniform(s1, s2, rv);
      return integer(trunc(rv * real(n))) mod n;
    end function;

    impure function pct(p : natural) return boolean is
    begin
      return rnd(100) < p;
    end function;

    impure function rnd32 return integer is
    begin
      return to_integer(signed(std_logic_vector(to_unsigned(rnd(65536), 16)) & std_logic_vector(to_unsigned(rnd(65536), 16))));
    end function;

    function fold(la : natural) return natural is
      variable v : unsigned(15 downto 0);
      variable r : unsigned(SET_BITS - 1 downto 0) := (others => '0');
    begin
      v := to_unsigned(la, 16);
      for k in 0 to 15 loop
        r(k mod SET_BITS) := r(k mod SET_BITS) xor v(k);
      end loop;
      return to_integer(r);
    end function;

    function slv32(x : integer) return std_logic_vector is
    begin
      return std_logic_vector(to_signed(x, 32));
    end function;

    -- old word with the nibbles of d where nm = '1'
    function merge(old, d : integer; nm : std_logic_vector(7 downto 0)) return integer is
      variable o, n : std_logic_vector(31 downto 0);
    begin
      o := slv32(old); n := slv32(d);
      for k in 0 to 7 loop
        if nm(k) = '1' then o(4 * k + 3 downto 4 * k) := n(4 * k + 3 downto 4 * k); end if;
      end loop;
      return to_integer(signed(o));
    end function;

    function byte_nm(nm : std_logic_vector(7 downto 0)) return boolean is
    begin
      for y in 0 to 3 loop
        if nm(2 * y) /= nm(2 * y + 1) then return false; end if;
      end loop;
      return true;
    end function;

    -- nibble mask of a core write: all nibbles, or random (NM_PCT), half of them byte masks
    impure function rnd_nm return std_logic_vector is
      variable m : std_logic_vector(7 downto 0);
    begin
      if not pct(NM_PCT) then return x"FF"; end if;
      for y in 0 to 3 loop
        m(2 * y) := '0'; if rnd(2) = 1 then m(2 * y) := '1'; end if;
        m(2 * y + 1) := m(2 * y);
        if rnd(2) = 1 and rnd(2) = 1 then m(2 * y + 1) := not m(2 * y); end if;
      end loop;
      return m;
    end function;

    -- the word is a lane of a quad in the unit
    impure function busy_word(a : natural) return boolean is
      variable k : natural;
    begin
      k := qh;
      while k /= qt loop
        for l in 0 to 3 loop
          if qa(k).m(l) = '1' and qa(k).a(l) = a then
            return true;
          end if;
        end loop;
        k := (k + 1) mod QMAX;
      end loop;
      return false;
    end function;

    function nlines(q : quad_t) return natural is
      variable n : natural := 0;
      variable dup : boolean;
    begin
      for l in 0 to 3 loop
        if q.m(l) = '1' then
          dup := false;
          for j in 0 to l - 1 loop
            if q.m(j) = '1' and q.a(j) / 16 = q.a(l) / 16 then dup := true; end if;
          end loop;
          if not dup then n := n + 1; end if;
        end if;
      end loop;
      return n;
    end function;

    -- one clock: drive the inputs, wait for the edge, then evaluate the handshakes of the clock before the edge
    procedure tick is
      variable q    : quad_t;
      variable lat  : natural;
      variable a    : natural;
      variable ok   : boolean;
      variable k    : natural;
    begin
      -- inputs of the coming clock
      i_wr_valid <= '0'; i_inval <= '0'; i_wr2_valid <= '0';
      if wr_req and wr_p2 then
        i_wr2_valid <= '1'; i_wr2_addr <= std_logic_vector(to_unsigned(wr_a, 20));
      elsif wr_req then
        i_wr_valid <= '1'; i_wr_addr <= std_logic_vector(to_unsigned(wr_a, 20));
        i_wr_data <= slv32(wr_d); i_wr_nmask <= wr_nm;
      end if;
      if inv_req then
        i_inval <= '1';
      end if;
      if wr_req or inv_req or not pct(RDY_PCT) then
        i_rd_ready <= '0';
      else
        i_rd_ready <= '1';
      end if;
      i_rsp_valid <= '0';
      if rh /= rt then
        if rq(rh).due <= cyc then
          i_rsp_valid <= '1'; i_rsp_data <= slv32(rq(rh).data);
          if FW > 1 then
            for w in 0 to 15 loop
              i_rsp_line(32 * w + 31 downto 32 * w) <= slv32(rq(rh).line(w));
            end loop;
          end if;
          rh := (rh + 1) mod 256;
          rsp_cnt := rsp_cnt + 1;
        end if;
      end if;
      if pv then
        i_valid <= '1';
        for l in 0 to 3 loop
          i_addr(20 * l + 19 downto 20 * l) <= std_logic_vector(to_unsigned(pq.a(l), 20));
        end loop;
        i_mask <= pq.m; i_nc <= pq.nc;
      else
        i_valid <= '0';
      end if;
      i_go <= go_v;
      wait until rising_edge(clk);
      cyc := cyc + 1;
      -- writes at this edge (history for the bound of the fills)
      if wr_req then
        mem(wr_a) := merge(mem(wr_a), wr_d, wr_nm); wr_req := false;
        k := qd;
        while k /= qt loop
          for l in 0 to 3 loop
            if qa(k).m(l) = '1' and qa(k).a(l) / 16 = wr_a / 16 then qa(k).ex := qa(k).ex + 1; exit; end if;
          end loop;
          k := (k + 1) mod QMAX;
        end loop;
      end if;
      if inv_req then
        mem(inv_a) := inv_d; inv_req := false;
        k := qd;
        while k /= qt loop
          qa(k).ex := qa(k).ex + qa(k).nl;
          k := (k + 1) mod QMAX;
        end loop;
      end if;
      if rst = '1' then
        return;
      end if;
      -- read request: protocol and monitor
      if prev_rv = '1' and prev_rr = '0' then
        chk(o_rd_valid = '1' and o_rd_addr = prev_ra, "o_rd_valid or o_rd_addr changed before the handshake");
      end if;
      prev_rv := o_rd_valid; prev_ra := o_rd_addr; prev_rr := i_rd_ready;
      if o_rd_valid = '1' and i_rd_ready = '1' then
        a := to_integer(unsigned(o_rd_addr));
        lat := MIN_LAT - 1 + rnd(MAX_LAT + 1);
        last_due := maximum(last_due + 1, cyc + lat);
        rq(rt).due := last_due;
        rq(rt).data := mem(a);
        if FW > 1 then
          for w in 0 to FW - 1 loop
            rq(rt).line(w) := mem((a / FW) * FW + w);
          end loop;
        end if;
        rt := (rt + 1) mod 256;
        n_rdreq := n_rdreq + 1;
        last_rd := a;
        if PREF and o_pf = '1' then
          -- prefetch: 16 words of one line in order
          if fl_n = 16 or fl_n = 0 then
            chk(a mod 16 = 0, "prefetch request " & integer'image(a) & " is not word 0 of a line");
            fl_la := a / 16; fl_n := FW; n_pf := n_pf + 1;
          else
            chk(a = fl_la * 16 + fl_n, "prefetch request " & integer'image(a) & " is not the next word of the line");
            fl_n := fl_n + FW;
          end if;
        elsif qd = qt then
          err("read request without a quad in S1");
        elsif qa(qd).nc = '0' then
          -- fill: 16 words of a line of a lane, in order
          if fl_n = 16 or fl_n = 0 then
            ok := false;
            for l in 0 to 3 loop
              if qa(qd).m(l) = '1' and qa(qd).a(l) / 16 = a / 16 then ok := true; end if;
            end loop;
            chk(ok and a mod 16 = 0, "fill request " & integer'image(a) & " is not word 0 of a line of the quad");
            fl_la := a / 16; fl_n := FW;
          else
            chk(a = fl_la * 16 + fl_n, "fill request " & integer'image(a) & " is not the next word of the line");
            fl_n := fl_n + FW;
          end if;
        else
          -- direct reads: the lanes of the mask in order
          ok := false;
          for l in 0 to 3 loop
            if not ok and qa(qd).m(l) = '1' then
              if l >= dr_k then
                chk(a = qa(qd).a(l), "direct read " & integer'image(a) & " is not lane " & integer'image(l));
                dr_k := l + 1; ok := true;
              end if;
            end if;
          end loop;
          chk(ok, "more direct reads than lanes");
        end if;
      end if;
      -- input handshake
      if i_valid = '1' and o_ready = '1' then
        q := pq; q.t_in := cyc; q.fill := 0; q.nl := nlines(pq); q.ex := 0;
        qa(qt) := q; qt := (qt + 1) mod QMAX;
        n_in := n_in + 1; pv := false;
      end if;
      -- events of the quad in S1
      if o_ev_fill = '1' then
        n_fill := n_fill + 1;
        chk(prev_go = '1', "fill with i_go = 0 in the clock of the decision");
        if qd = qt then
          err("fill without a quad");
        else
          chk(qa(qd).nc = '0', "fill of a quad with i_nc = 1");
          qa(qd).fill := qa(qd).fill + 1;
          -- one fill for each line, one more for each write into a line of the quad (all lines for a host write)
          chk(qa(qd).fill <= qa(qd).nl + qa(qd).ex, "more fills than lines in the quad");
        end if;
      end if;
      if o_ev_done = '1' then
        n_done := n_done + 1; t_last := cyc;
        if qd = qt then
          err("o_ev_done without a quad");
        else
          if o_ev_dir = '1' then
            n_dir := n_dir + 1;
            chk(qa(qd).nc = '1', "direct reads of a quad with i_nc = 0");
          else
            chk(i_go = '1', "hit with i_go = 0");
          end if;
          qd := (qd + 1) mod QMAX;
          dr_k := 0;
          if fl_n = 16 then fl_n := 0; end if;
        end if;
      else
        chk(o_ev_dir = '0', "o_ev_dir without o_ev_done");
      end if;
      prev_go := i_go;
      -- output
      if o_valid = '1' then
        n_out := n_out + 1; t_vout := cyc;
        if qh = qd then
          err("o_valid without a quad that left S1");
        else
          q := qa(qh);
          for l in 0 to 3 loop
            if q.m(l) = '1' then
              chk(o_data(32 * l + 31 downto 32 * l) = slv32(mem(q.a(l))),
                  "lane " & integer'image(l) & " address " & integer'image(q.a(l)) & ": data " &
                  to_hstring(o_data(32 * l + 31 downto 32 * l)) & ", memory " & to_hstring(slv32(mem(q.a(l)))));
            end if;
          end loop;
          qh := (qh + 1) mod QMAX;
        end if;
      end if;
      if qh /= qt and cyc - qa(qh).t_in > 20000 then
        err("a quad did not leave the unit in 20000 clocks");
        qh := qt; qd := qt;
      end if;
    end procedure;

    -- a word in one of the 4 regions
    impure function raddr return natural is
    begin
      return BASES(rnd(4)) + rnd(rsize);
    end function;

    -- quads: bilinear (2 x 2 words, lane order (x, y), (x + 1, y), (x, y + 1), (x + 1, y + 1) with a row of
    -- 64 words), nearest (lane 0), random (4 random words, random mask)
    impure function mkquad(nc : std_logic) return quad_t is
      variable q : quad_t;
      variable b, x : natural;
    begin
      q.nc := nc; q.t_in := 0; q.fill := 0; q.nl := 0; q.ex := 0;
      case rnd(3) is
        when 0 =>
          b := BASES(rnd(4)); x := rnd(rsize - 65);
          q.a := (b + x, b + x + 1, b + x + 64, b + x + 65); q.m := "1111";
          if rnd(8) = 0 then q.a(1) := q.a(0); q.a(3) := q.a(2); end if;   -- clamp
        when 1 =>
          q.a := (raddr, 0, 0, 0); q.m := "0001";
        when others =>
          q.a := (raddr, raddr, raddr, raddr);
          q.m := std_logic_vector(to_unsigned(1 + rnd(15), 4));
      end case;
      return q;
    end function;

    -- give a quad and wait for the input handshake
    procedure put(q : quad_t) is
      variable n : natural := 0;
    begin
      pq := q; pv := true;
      while pv and n < 20000 loop tick; n := n + 1; end loop;
      chk(not pv, "the unit did not take a quad in 20000 clocks");
      pv := false;
    end procedure;

    -- wait until all quads are out and no read is open
    procedure drain is
      variable n : natural := 0;
    begin
      while (qh /= qt or rh /= rt or o_rd_valid = '1') and n < 10000 loop
        tick; n := n + 1;
      end loop;
      chk(n < 10000, "drain timeout");
    end procedure;

    -- model of the cache: fills and read requests of one quad (phase D)
    procedure model_quad(q : quad_t; fills : out natural; reads : out natural) is
      variable l, s, la, v : natural;
      variable miss, fnd : boolean;
      variable ex : std_logic_vector(3 downto 0);
    begin
      fills := 0; reads := 0;
      loop
        miss := false;
        for k in 0 to 3 loop
          if not miss and q.m(k) = '1' then
            la := q.a(k) / 16; s := fold(la); fnd := false;
            for w in 0 to 3 loop
              if mtag(s, w) = la then fnd := true; end if;
            end loop;
            if not fnd then miss := true; l := k; end if;
          end if;
        end loop;
        exit when not miss;
        if q.nc = '1' then
          for k in 0 to 3 loop
            if q.m(k) = '1' then reads := reads + 1; end if;
          end loop;
          exit;
        end if;
        la := q.a(l) / 16; s := fold(la);
        ex := "0000";
        for k in 0 to 3 loop
          if q.m(k) = '1' and fold(q.a(k) / 16) = s then
            for w in 0 to 3 loop
              if mtag(s, w) = q.a(k) / 16 then ex(w) := '1'; end if;
            end loop;
          end if;
        end loop;
        fnd := false; v := 0;
        for k in 0 to 3 loop
          if not fnd and ex((mrr(s) + k) mod 4) = '0' and mtag(s, (mrr(s) + k) mod 4) = -1 then
            v := (mrr(s) + k) mod 4; fnd := true;
          end if;
        end loop;
        for k in 0 to 3 loop
          if not fnd and ex((mrr(s) + k) mod 4) = '0' then
            v := (mrr(s) + k) mod 4; fnd := true;
          end if;
        end loop;
        mtag(s, v) := la; mrr(s) := (v + 1) mod 4;
        fills := fills + 1; reads := reads + 16 / FW;
      end loop;
    end procedure;

    procedure model_write(a : natural) is
      variable s : natural;
    begin
      s := fold(a / 16);
      -- the unit is empty in phase D: no fill, thus WUPD updates the line if the mask has whole bytes
      -- a write of the second write port always makes the line invalid
      if WUPD and byte_nm(wr_nm) and not wr_p2 then return; end if;
      for w in 0 to 3 loop
        if mtag(s, w) = a / 16 then mtag(s, w) := -1; end if;
      end loop;
    end procedure;

    procedure model_clear is
    begin
      for s in 0 to NS - 1 loop
        for w in 0 to 3 loop mtag(s, w) := -1; end loop;
        mrr(s) := 0;
      end loop;
    end procedure;

    -- a core write or a host write of a random word that no quad in the unit uses
    procedure pick_write(near : natural; host : boolean; p_near : natural := 50) is
      variable a : natural;
      variable n : natural := 0;
    begin
      loop
        if near > 0 and pct(p_near) then
          a := (near / 16) * 16 + rnd(16);
        else
          a := raddr;
        end if;
        n := n + 1;
        exit when not busy_word(a) or n > 20;
      end loop;
      if busy_word(a) then return; end if;
      last_w := a;
      if host then
        inv_req := true; inv_a := a; inv_d := rnd32;
      else
        wr_req := true; wr_a := a; wr_d := rnd32; wr_nm := rnd_nm;
        if WR2 then wr_p2 := rnd(2) = 0; end if;
      end if;
    end procedure;

    variable q     : quad_t;
    variable mf, mr, f0, r0, t0, n0, dly : natural;
    variable nc_v  : std_logic;
    variable seg   : natural;
    variable wr_left : natural := 0;   -- phase X: the writes of the run that come next

  begin
    -- memory: a pattern of the address
    for a in 0 to NW - 1 loop
      mem(a) := to_integer(signed(std_logic_vector(to_unsigned(a, 20)) & std_logic_vector(to_unsigned((a * 37 + 11) mod 4096, 12))));
    end loop;
    model_clear;
    rst <= '1';
    for k in 0 to 3 loop tick; end loop;
    rst <= '0';
    tick;

    ---------------------------------------------------------------- phase D
    for k in 1 to N_SEQ loop
      case rnd(10) is
        when 0 =>
          pick_write(last_rd, false);
          if wr_req then model_write(wr_a); end if;
          tick;
        when 1 =>
          if rnd(4) = 0 then
            pick_write(0, true);
            if inv_req then
              for s in 0 to NS - 1 loop
                for w in 0 to 3 loop mtag(s, w) := -1; end loop;
              end loop;
            end if;
            tick;
          end if;
        when others =>
          if rnd(5) = 0 then nc_v := '1'; else nc_v := '0'; end if;
          q := mkquad(nc_v);
          model_quad(q, mf, mr);
          f0 := n_fill; r0 := n_rdreq;
          put(q);
          drain;
          if not PREF then
            chk(n_fill - f0 = mf, "phase D: " & integer'image(n_fill - f0) & " fills, model " & integer'image(mf));
            chk(n_rdreq - r0 = mr, "phase D: " & integer'image(n_rdreq - r0) & " read requests, model " & integer'image(mr));
          end if;
      end case;
    end loop;
    drain;
    report "gs_texc_tb: phase D done, " & integer'image(n_in) & " quads, " & integer'image(n_fill) & " fills, " &
           integer'image(n_dir) & " direct, " & integer'image(nerr) & " errors" severity note;

    ---------------------------------------------------------------- phase R
    go_v := '1';
    q.nc := '0'; q.m := "1111";
    q.a := (BASES(0) + 100, BASES(0) + 101, BASES(0) + 164, BASES(0) + 165);
    put(q); drain;
    n0 := n_in; t0 := cyc;
    for k in 0 to N_RATE - 1 loop
      q.a := (BASES(0) + 96 + (k mod 7), BASES(0) + 97 + (k mod 7), BASES(0) + 160 + (k mod 9), BASES(0) + 161 + (k mod 5));
      pq := q; pv := true;
      tick;
      chk(not pv, "phase R: the unit did not take a quad that hits");
      pv := false;
    end loop;
    drain;
    chk(t_vout - t_last = 3, "phase R: o_valid " & integer'image(t_vout - t_last) & " clocks after the last hit, expected 3");
    report "gs_texc_tb: phase R: " & integer'image(n_in - n0) & " quads in " & integer'image(t_last - t0) & " clocks" severity note;
    chk(t_last - t0 = N_RATE + 1, "phase R: the last quad left S1 after " & integer'image(t_last - t0) & " clocks");

    ---------------------------------------------------------------- phase P
    for k in 1 to N_POIS loop
      q := mkquad('0');
      put(q);
      -- a write into the line of the open fill (or of lane 0) at a random clock while the quad is in S1
      dly := rnd(16 + MIN_LAT + MAX_LAT + 6);
      n0 := 0; last_w := -1;
      while qh /= qt and n0 < 3000 loop
        if n0 = dly and qd /= qt then
          if fl_n > 0 then
            pick_write(fl_la * 16 + 1, k mod 3 = 0, 100);
          else
            pick_write(q.a(0) + 1, k mod 3 = 0, 100);
          end if;
        end if;
        tick; n0 := n0 + 1;
      end loop;
      drain;
      -- the same quad again and a nearest quad on the written word: the data must be the new data
      put(q); drain;
      if last_w >= 0 then
        q.a := (last_w, 0, 0, 0); q.m := "0001";
        put(q); drain;
      end if;
    end loop;
    report "gs_texc_tb: phase P done, " & integer'image(n_fill) & " fills, " & integer'image(nerr) & " errors" severity note;

    ---------------------------------------------------------------- phase G
    for k in 1 to N_HOLD loop
      -- the lines of the quad into the cache
      q := mkquad('0');
      put(q); drain;
      if k mod 3 = 0 then q.nc := '1'; end if;
      -- the quad waits in S1, a write changes a word of a lane
      go_v := '0';
      put(q);
      for j in 1 to rnd(3) loop tick; end loop;
      n0 := rnd(4);
      while q.m(n0) = '0' loop n0 := (n0 + 1) mod 4; end loop;
      if rnd(3) = 0 then
        inv_req := true; inv_a := q.a(n0); inv_d := rnd32;
      else
        wr_req := true; wr_a := q.a(n0); wr_d := rnd32; wr_nm := rnd_nm;
        if WR2 then wr_p2 := rnd(2) = 0; end if;
      end if;
      tick;
      -- i_go = '1' 1 to 3 clocks after the write handshake
      for j in 1 to rnd(3) loop tick; end loop;
      go_v := '1';
      drain;
    end loop;
    report "gs_texc_tb: phase G done, " & integer'image(n_in) & " quads, " & integer'image(nerr) & " errors" severity note;

    ---------------------------------------------------------------- phase S
    if PREF then
      f0 := n_fill; n0 := n_pf; dly := BASES(1); seg := 0; r0 := 0;
      for k in 1 to N_STRM loop
        if rnd(3000) = 0 then
          dly := BASES(rnd(4)) + 16 * rnd(32); seg := seg + 1;  -- jump
        end if;
        if not pv and pct(IN_PCT) then
          pq.a := (dly, 0, 0, 0); pq.m := "0001"; pq.nc := '0'; pv := true;
          dly := dly + 1;
          if dly mod 1024 = 0 then dly := dly - 1024; seg := seg + 1; end if;
        end if;
        if pct(GO_PCT) then go_v := '1'; else go_v := '0'; end if;
        if rnd(1000) < WR_PCT then
          pick_write((dly + 16 + rnd(32)) mod NW, rnd(100) = 0, 100);
          r0 := r0 + 1;
        end if;
        tick;
      end loop;
      pv := false; go_v := '1';
      drain;
      report "gs_texc_tb: phase S: " & integer'image(n_fill - f0) & " demand fills, " & integer'image(n_pf - n0) &
             " prefetch fills, " & integer'image(seg) & " jumps, " & integer'image(r0) & " writes, " &
             integer'image(nerr) & " errors" severity note;
      chk(n_fill - f0 < N_STRM * IN_PCT / 100 / 32 + 4 * seg + r0,
          "phase S: the prefetch did not remove the demand fills");
    end if;

    ---------------------------------------------------------------- phase X
    seg := 0; nc_v := '0';
    for k in 1 to N_RND loop
      if seg = 0 then
        seg := 50 + rnd(400);
        if rnd(3) = 0 then nc_v := '1'; else nc_v := '0'; end if;
        if rnd(3) = 0 then rsize := RBASE; else rsize := 128 + 64 * rnd(3); end if;
      end if;
      seg := seg - 1;
      if not pv and pct(IN_PCT) then
        pq := mkquad(nc_v); pv := true;
      end if;
      if pct(GO_PCT) then go_v := '1'; else go_v := '0'; end if;
      if wr_left > 0 then
        pick_write(last_w, false, 100);
        wr_left := wr_left - 1;
      elsif pct(WR_PCT) then
        if WR_RUN > 1 and pv then
          pick_write(pq.a(0), false, 100);   -- a run starts in a line of the next quad (often in the cache)
        else
          pick_write(last_rd, rnd(200) = 0, 10);
        end if;
        wr_left := WR_RUN - 1;
      end if;
      tick;
    end loop;
    pv := false; go_v := '1';
    drain;

    -- end checks
    chk(n_done = n_in, "o_ev_done " & integer'image(n_done) & ", quads " & integer'image(n_in));
    chk(n_out = n_in, "o_valid " & integer'image(n_out) & ", quads " & integer'image(n_in));
    chk(rsp_cnt = n_rdreq, "responses " & integer'image(rsp_cnt) & ", requests " & integer'image(n_rdreq));
    report "gs_texc_tb: " & integer'image(n_in) & " quads, " & integer'image(n_fill) & " fills, " & integer'image(n_pf) & " prefetch fills, " & integer'image(n_dir) &
           " direct, " & integer'image(n_rdreq) & " reads, " & integer'image(cyc) & " clocks, " &
           integer'image(nchk) & " checks, " & integer'image(nerr) & " errors" severity note;
    done <= true;
    if nerr > 0 then
      report "gs_texc_tb: FAIL" severity failure;
    end if;
    report "gs_texc_tb: PASS" severity note;
    std.env.finish;
  end process main;

end architecture sim;
