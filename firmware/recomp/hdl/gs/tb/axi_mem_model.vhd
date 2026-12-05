-------------------------------------------------------------------------------
-- Title      : Simulation AXI4 slave memory with random timing (PLAN M5)
-- File       : axi_mem_model.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Test model of a DDR slave for gs_mem_tb. It has 4 MiB, 128-bit data and INCR
-- bursts. The model has random latency (0 to MAX_LAT clocks) and random gaps
-- in the ready and valid signals. The memory array is in the protected type of
-- the package axi_mem_pkg. Thus the testbench reads and writes it directly.
-- The model checks the rules of the master with assert (severity failure):
-- burst type INCR, size 16 bytes, no 4 KiB crossing, address in range,
-- WLAST at the last beat, no read data before a read address.
-- It counts the bytes of the read and the write bursts. A second counter has
-- only the bytes with a write strobe set. A strobe is valid for each 32-bit word.
-- Generic W_DELAY delays the write data (a slow write path, reads stay fast).
-- Generic W_BEFORE_AW (default false) makes a slave that gives AWREADY only
-- after it has seen WVALID of the burst (AXI4 A3.3.1 allows it). A master that
-- waits for AWREADY before WVALID stops then (deadlock, the testbench timeout
-- finds it). In this mode the model also accepts all beats of a burst before
-- the address in about half of the bursts. The random gaps of AWREADY and
-- WREADY are independent.
-- The latency of this model is random. It is not the timing of a DDR controller.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

package axi_mem_pkg is
  constant MEM_WORDS : natural := 1048576;                -- 4 MiB of 32-bit words
  type word_mem_t is protected
    procedure fill_pattern (seed : natural);
    impure function get (i : natural) return std_logic_vector;
    procedure set (i : natural; v : std_logic_vector(31 downto 0));
    -- the reference array of the testbench (second array, same size)
    impure function rget (i : natural) return std_logic_vector;
    procedure rset (i : natural; v : std_logic_vector(31 downto 0));
    impure function count_diff return natural;           -- words that differ
    impure function first_diff return integer;           -- -1 if none
  end protected word_mem_t;
  type rng_t is protected
    procedure init (a : positive; b : positive);
    impure function nxt (n : natural) return natural;    -- 0 to n - 1
    impure function word return std_logic_vector;
  end protected rng_t;
  function pattern (i : natural; seed : natural) return std_logic_vector;
end package axi_mem_pkg;

package body axi_mem_pkg is
  -- test data: cheap integer hash (no vector arithmetic, for speed)
  function pattern (i : natural; seed : natural) return std_logic_vector is
    variable lo, hi, v : natural;
  begin
    lo := ((i mod 32768) * 9973 + (i / 32768) * 7919 + seed * 31) mod 65521;
    hi := ((i mod 32768) * 40503 + (i / 32768) * 12289 + seed) mod 32768;
    v  := hi * 65536 + lo;
    if ((i / 7) + (i / 1024)) mod 2 = 1 then
      return std_logic_vector(to_unsigned(v, 32) xor x"80000000");
    end if;
    return std_logic_vector(to_unsigned(v, 32));
  end function;

  type rng_t is protected body
    variable s1 : positive := 1;
    variable s2 : positive := 2;
    procedure init (a : positive; b : positive) is
    begin
      s1 := a; s2 := b;
    end procedure;
    impure function nxt (n : natural) return natural is
      variable r : real;
    begin
      uniform(s1, s2, r);
      return natural(floor(r * real(n))) mod n;
    end function;
    impure function word return std_logic_vector is
      variable r : real;
      variable v : unsigned(31 downto 0);
    begin
      uniform(s1, s2, r); v(31 downto 16) := to_unsigned(natural(floor(r * 65535.0)), 16);
      uniform(s1, s2, r); v(15 downto 0) := to_unsigned(natural(floor(r * 65535.0)), 16);
      return std_logic_vector(v);
    end function;
  end protected body rng_t;

  type word_mem_t is protected body
    type int_arr_t is array (0 to MEM_WORDS - 1) of integer;
    type int_arr_ptr_t is access int_arr_t;
    variable a : int_arr_ptr_t := new int_arr_t;
    variable b : int_arr_ptr_t := new int_arr_t;
    procedure fill_pattern (seed : natural) is
    begin
      for i in 0 to MEM_WORDS - 1 loop
        a(i) := to_integer(signed(pattern(i, seed)));
        b(i) := a(i);
      end loop;
    end procedure;
    impure function rget (i : natural) return std_logic_vector is
    begin
      return std_logic_vector(to_signed(b(i), 32));
    end function;
    procedure rset (i : natural; v : std_logic_vector(31 downto 0)) is
    begin
      b(i) := to_integer(signed(v));
    end procedure;
    impure function count_diff return natural is
      variable n : natural := 0;
    begin
      for i in 0 to MEM_WORDS - 1 loop
        if a(i) /= b(i) then n := n + 1; end if;
      end loop;
      return n;
    end function;
    impure function first_diff return integer is
    begin
      for i in 0 to MEM_WORDS - 1 loop
        if a(i) /= b(i) then return i; end if;
      end loop;
      return -1;
    end function;
    impure function get (i : natural) return std_logic_vector is
    begin
      return std_logic_vector(to_signed(a(i), 32));
    end function;
    procedure set (i : natural; v : std_logic_vector(31 downto 0)) is
    begin
      a(i) := to_integer(signed(v));
    end procedure;
  end protected body word_mem_t;
end package body axi_mem_pkg;

library ieee;
use ieee.std_logic_1164.all;
use work.axi_mem_pkg.all;

package axi_mem_store is
  shared variable axi_mem : word_mem_t;
end package axi_mem_store;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity axi_mem_model is
  generic (
    SEED       : positive := 1;
    MAX_LAT    : natural  := 12;      -- maximum latency in clocks
    GAP_PCT    : natural  := 30;      -- chance in percent of a gap in ready or valid
    W_DELAY    : natural  := 0;       -- clocks from AW to the first accepted W beat
    W_BEFORE_AW : boolean := false;   -- true: AWREADY only after WVALID of the burst
    C_BASE     : std_logic_vector(31 downto 0) := x"00000000"
  );
  port (
    clk            : in  std_logic;
    i_axi_araddr   : in  std_logic_vector(31 downto 0);
    i_axi_arlen    : in  std_logic_vector(7 downto 0);
    i_axi_arsize   : in  std_logic_vector(2 downto 0);
    i_axi_arburst  : in  std_logic_vector(1 downto 0);
    i_axi_arvalid  : in  std_logic;
    o_axi_arready  : out std_logic := '0';
    o_axi_rdata    : out std_logic_vector(127 downto 0) := (others => '0');
    o_axi_rresp    : out std_logic_vector(1 downto 0) := "00";
    o_axi_rlast    : out std_logic := '0';
    o_axi_rvalid   : out std_logic := '0';
    i_axi_rready   : in  std_logic;
    i_axi_awaddr   : in  std_logic_vector(31 downto 0);
    i_axi_awlen    : in  std_logic_vector(7 downto 0);
    i_axi_awsize   : in  std_logic_vector(2 downto 0);
    i_axi_awburst  : in  std_logic_vector(1 downto 0);
    i_axi_awvalid  : in  std_logic;
    o_axi_awready  : out std_logic := '0';
    i_axi_wdata    : in  std_logic_vector(127 downto 0);
    i_axi_wstrb    : in  std_logic_vector(15 downto 0);
    i_axi_wlast    : in  std_logic;
    i_axi_wvalid   : in  std_logic;
    o_axi_wready   : out std_logic := '0';
    o_axi_bresp    : out std_logic_vector(1 downto 0) := "00";
    o_axi_bvalid   : out std_logic := '0';
    i_axi_bready   : in  std_logic;
    o_rd_bytes     : out natural := 0;
    o_wr_bytes     : out natural := 0;
    o_wr_strb_bytes : out natural := 0
  );
end entity axi_mem_model;

architecture sim of axi_mem_model is
  signal rd_bytes : natural := 0;
  signal wr_bytes : natural := 0;
  signal wr_sb    : natural := 0;

  shared variable rr : rng_t;
  shared variable rw : rng_t;

  -- word index in the memory from an AXI address
  function widx (a : std_logic_vector(31 downto 0)) return natural is
  begin
    return to_integer(unsigned(a(21 downto 2)));
  end function;
begin
  o_rd_bytes <= rd_bytes;
  o_wr_bytes <= wr_bytes;
  o_wr_strb_bytes <= wr_sb;

  -- read channel
  p_rd : process
    variable addr   : unsigned(31 downto 0);
    variable len    : natural;
    variable lat    : natural;
    variable w      : std_logic_vector(127 downto 0);
    variable base   : natural;
  begin
    rr.init(SEED, SEED + 77);
    o_axi_arready <= '0';
    loop
      -- wait for the handshake
      wait until rising_edge(clk);
      if o_axi_arready = '1' and i_axi_arvalid = '1' then
        addr := unsigned(i_axi_araddr);
        len  := to_integer(unsigned(i_axi_arlen)) + 1;
        assert i_axi_arburst = "01" report "axi_mem_model: read burst is not INCR" severity failure;
        assert i_axi_arsize = "100" report "axi_mem_model: read size is not 16 bytes" severity failure;
        assert (to_integer(addr(11 downto 0)) + len * 16) <= 4096
          report "axi_mem_model: read burst crosses a 4 KiB boundary" severity failure;
        assert addr(31 downto 22) = unsigned(C_BASE(31 downto 22)) and addr(3 downto 0) = "0000"
          report "axi_mem_model: read address out of range or not aligned" severity failure;
        o_axi_arready <= '0';
        lat := rr.nxt(1 + MAX_LAT);
        for i in 1 to lat loop
          wait until rising_edge(clk);
        end loop;
        base := widx(std_logic_vector(addr));
        for b in 0 to len - 1 loop
          -- random gap before the beat
          while rr.nxt(1 + 99) < GAP_PCT loop
            wait until rising_edge(clk);
          end loop;
          for k in 0 to 3 loop
            w(32 * k + 31 downto 32 * k) := axi_mem.get(base + 4 * b + k);
          end loop;
          o_axi_rdata  <= w;
          o_axi_rvalid <= '1';
          if b = len - 1 then o_axi_rlast <= '1'; else o_axi_rlast <= '0'; end if;
          loop
            wait until rising_edge(clk);
            exit when i_axi_rready = '1';
          end loop;
          o_axi_rvalid <= '0';
          o_axi_rlast  <= '0';
          rd_bytes <= rd_bytes + 16;
        end loop;
      else
        if rr.nxt(1 + 99) >= GAP_PCT then
          o_axi_arready <= '1';
        else
          o_axi_arready <= '0';
        end if;
      end if;
    end loop;
  end process;

  -- write channel
  p_wr : process
    type pre_data_t is array (0 to 255) of std_logic_vector(127 downto 0);
    type pre_strb_t is array (0 to 255) of std_logic_vector(15 downto 0);
    variable pre_d  : pre_data_t;
    variable pre_s  : pre_strb_t;
    variable pre_l  : std_logic_vector(0 to 255);
    variable npre   : natural;
    variable addr   : unsigned(31 downto 0);
    variable len    : natural;
    variable base   : natural;
    variable lat    : natural;
    variable w      : std_logic_vector(31 downto 0);
    variable got    : natural;
    variable sb     : natural := 0;

    -- one accepted beat (number k of the burst) into the memory
    procedure put_beat (k : natural; d : std_logic_vector(127 downto 0); st : std_logic_vector(15 downto 0);
                        lst : std_logic) is
    begin
      for j in 0 to 3 loop
        if st(4 * j + 3 downto 4 * j) = "1111" then
          axi_mem.set(base + 4 * k + j, d(32 * j + 31 downto 32 * j));
          sb := sb + 4;
        else
          assert st(4 * j + 3 downto 4 * j) = "0000"
            report "axi_mem_model: partial strobe not supported" severity failure;
        end if;
      end loop;
      assert (lst = '1') = (k = len - 1)
        report "axi_mem_model: WLAST wrong" severity failure;
    end procedure;
  begin
    rw.init(SEED + 5, SEED + 991);
    o_axi_awready <= '0';
    o_axi_wready  <= '0';
    loop
      wait until rising_edge(clk);
      npre := 0;
      if W_BEFORE_AW and i_axi_wvalid = '1' then
        -- W_BEFORE_AW: WVALID of the next burst is high, AWREADY was '0' up to now. In about half of
        -- the bursts the model first accepts all beats of the burst (up to WLAST) and keeps them.
        if rw.nxt(2) = 1 then
          loop
            if rw.nxt(1 + 99) >= GAP_PCT then
              o_axi_wready <= '1';
            else
              o_axi_wready <= '0';
            end if;
            wait until rising_edge(clk);
            if o_axi_wready = '1' and i_axi_wvalid = '1' then
              assert npre < 256 report "axi_mem_model: no WLAST in 256 beats" severity failure;
              pre_d(npre) := i_axi_wdata;
              pre_s(npre) := i_axi_wstrb;
              pre_l(npre) := i_axi_wlast;
              npre := npre + 1;
              exit when i_axi_wlast = '1';
            end if;
          end loop;
          o_axi_wready <= '0';
        end if;
        -- then the address, with random gaps in AWREADY
        loop
          if rw.nxt(1 + 99) >= GAP_PCT then
            o_axi_awready <= '1';
          else
            o_axi_awready <= '0';
          end if;
          wait until rising_edge(clk);
          exit when o_axi_awready = '1' and i_axi_awvalid = '1';
        end loop;
      end if;
      if o_axi_awready = '1' and i_axi_awvalid = '1' then
        addr := unsigned(i_axi_awaddr);
        len  := to_integer(unsigned(i_axi_awlen)) + 1;
        assert i_axi_awburst = "01" report "axi_mem_model: write burst is not INCR" severity failure;
        assert i_axi_awsize = "100" report "axi_mem_model: write size is not 16 bytes" severity failure;
        assert (to_integer(addr(11 downto 0)) + len * 16) <= 4096
          report "axi_mem_model: write burst crosses a 4 KiB boundary" severity failure;
        assert addr(31 downto 22) = unsigned(C_BASE(31 downto 22)) and addr(3 downto 0) = "0000"
          report "axi_mem_model: write address out of range or not aligned" severity failure;
        o_axi_awready <= '0';
        base := widx(std_logic_vector(addr));
        assert npre <= len report "axi_mem_model: more beats than AWLEN + 1 before the address" severity failure;
        if npre > 0 then
          for k in 0 to npre - 1 loop
            put_beat(k, pre_d(k), pre_s(k), pre_l(k));
          end loop;
          wr_bytes <= wr_bytes + 16 * npre;
          wr_sb    <= sb;
        end if;
        got  := npre;
        o_axi_wready <= '0';
        for i in 1 to W_DELAY loop
          wait until rising_edge(clk);
        end loop;
        while got < len loop
          if rw.nxt(1 + 99) >= GAP_PCT then
            o_axi_wready <= '1';
          else
            o_axi_wready <= '0';
          end if;
          wait until rising_edge(clk);
          -- the value of wready before the edge is the one the master sees
          if o_axi_wready = '1' and i_axi_wvalid = '1' then
            put_beat(got, i_axi_wdata, i_axi_wstrb, i_axi_wlast);
            got := got + 1;
            wr_bytes <= wr_bytes + 16;
            wr_sb    <= sb;
          end if;
        end loop;
        o_axi_wready <= '0';
        lat := rw.nxt(1 + MAX_LAT);
        for i in 1 to lat loop
          wait until rising_edge(clk);
        end loop;
        o_axi_bvalid <= '1';
        loop
          wait until rising_edge(clk);
          exit when i_axi_bready = '1';
        end loop;
        o_axi_bvalid <= '0';
      elsif not W_BEFORE_AW then
        if rw.nxt(1 + 99) >= GAP_PCT then
          o_axi_awready <= '1';
        else
          o_axi_awready <= '0';
        end if;
      end if;
    end loop;
  end process;
end architecture sim;
