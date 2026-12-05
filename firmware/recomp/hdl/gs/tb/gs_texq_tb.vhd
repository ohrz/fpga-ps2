-------------------------------------------------------------------------------
-- Title      : Test of gs_texq: texel words of 4 pixel lanes, shared line buffer
-- File       : gs_texq_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- One process drives the unit, models the memory and checks the results.
-- Texture: TW x TH texels of one word, linear layout at word address BASE (the caches do
-- not know the format, thus a linear layout tests the same logic).
-- Quads: a sweep in raster order over the texture with the step STEP_Q (in 1/16 texel for
-- each pixel), with random jumps (JUMP_PCT). Pixel l has the sample point (u + l mod 2 * s,
-- v + l / 2 * s). Each pixel has the 4 texels of its bilinear sample (wrap at the edges).
-- Masks: most pixels have all 4 texels, some have none (not covered), some only texel 0.
-- Memory: random ready (RDY_PCT), random latency MIN_LAT .. MAX_LAT, responses in order.
-- Writes: after each group of GRP quads the testbench waits until the unit is empty, then it
-- writes NWR random words of the texture (memory and i_wr_valid), and sometimes it gives i_inval.
-- Checks: each result word of the mask is the memory word at the input handshake of its quad,
-- the results come in the input order, the number of results.
-- Reports the clocks, the quads, the memory reads and the line fills of the caches and of gs_texl2.
-- NEG = true changes one expected word (negative control).
-- LANE_Q: lane input FIFOs of gs_texq. WIDE = true: the memory model gives a line in one response.
-- FW: words of each L1 fill response of gs_texq.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity gs_texq_tb is
  generic (
    NQ       : natural := 20000;
    TW       : natural := 128;   -- BASE + TW * TH <= 65536
    TH       : natural := 128;
    BASE     : natural := 16#4000#;
    STEP_Q   : natural := 16;         -- 16: one texel for each pixel
    JUMP_PCT : natural := 2;
    RDY_PCT  : natural := 70;
    OUT_PCT  : natural := 90;         -- i_ready of the consumer
    MIN_LAT  : natural := 2;
    MAX_LAT  : natural := 12;
    GRP    : natural := 2000;
    NWR      : natural := 200;
    SET_BITS : natural := 5;
    NSLOT    : natural := 6;
    SEED     : natural := 1;
    LANE_Q   : natural := 0;
    WIDE     : boolean := false;
    FW       : positive := 1;        -- words of each L1 fill response
    NEG      : boolean := false
  );
end entity gs_texq_tb;

architecture sim of gs_texq_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, ordy, ov, ird, mv, mr, mrsp, wv, inval : std_logic := '0';
  signal addr : std_logic_vector(319 downto 0) := (others => '0');
  signal mask : std_logic_vector(15 downto 0) := (others => '0');
  signal data : std_logic_vector(511 downto 0);
  signal maddr, waddr : std_logic_vector(19 downto 0) := (others => '0');
  signal mdata : std_logic_vector(31 downto 0) := (others => '0');
  signal mline : std_logic_vector(511 downto 0) := (others => '0');
  signal f1 : std_logic_vector(3 downto 0);
  signal f2, evw : std_logic;
begin
  dut : entity work.gs_texq
    generic map (SET_BITS => SET_BITS, NS => NSLOT, DEPTH => 8, LANE_Q => LANE_Q, WIDE => WIDE, FW => FW)
    port map (clk => clk, rst => rst, i_valid => iv, o_ready => ordy, i_addr => addr, i_mask => mask,
      o_valid => ov, i_ready => ird, o_data => data, o_m_valid => mv, o_m_addr => maddr, i_m_ready => mr,
      i_m_rsp => mrsp, i_m_data => mdata, i_m_line => mline, i_wr_valid => wv, i_wr_addr => waddr, i_inval => inval,
      o_ev_fill1 => f1, o_ev_fill2 => f2, o_ev_wait => evw);

  p : process
    type mem_t is array (0 to 2 ** 16 - 1) of std_logic_vector(31 downto 0);
    type mem_p is access mem_t;
    variable mem : mem_p := new mem_t;
    type q_t is array (0 to 63) of std_logic_vector(511 downto 0);
    type m_t is array (0 to 63) of std_logic_vector(15 downto 0);
    variable eq : q_t; variable em : m_t;
    variable ewr, erd : natural := 0;
    type lq_t is array (0 to 255) of natural;
    variable lq_a, lq_t0 : lq_t;           -- memory requests: address, time of the response
    variable lw, lr : natural := 0;
    variable s : unsigned(31 downto 0) := to_unsigned(316069923 + SEED, 32);
    variable now_c, quads, sent, results, errors, reads, fills1, fills2, waits : natural := 0;
    variable u, v, pu, pv, tu, tv, a : integer;
    variable sq : integer := STEP_Q;
    variable naddr : std_logic_vector(319 downto 0);
    variable nmask : std_logic_vector(15 downto 0);
    variable have : boolean := false;
    variable in_group : natural := 0;
    variable wr_left : integer := -1;
    variable e : std_logic_vector(511 downto 0);
    variable r : natural;

    impure function rnd (n : positive) return natural is
    begin
      s := s xor shift_left(s, 13); s := s xor shift_right(s, 17); s := s xor shift_left(s, 5);
      return to_integer(s(30 downto 0)) mod n;
    end function;
  begin
    for k in 0 to 2 ** 16 - 1 loop mem(k) := std_logic_vector(to_unsigned(k, 16) & to_unsigned((k * 4053) mod 65536, 16)); end loop;
    u := 0; v := 0;
    for k in 0 to 3 loop wait until rising_edge(clk); end loop;
    rst <= '0';
    loop
      -- this is the delta of the clock edge: the signals have the values of the edge (handshakes)
      -- result check
      if ov = '1' and ird = '1' then
        e := eq(erd mod 64);
        for k in 0 to 15 loop
          if em(erd mod 64)(k) = '1' and data(32 * k + 31 downto 32 * k) /= e(32 * k + 31 downto 32 * k) then
            errors := errors + 1;
            if errors <= 10 then
              report "quad " & integer'image(erd) & " word " & integer'image(k) & ": dut " &
                to_hstring(data(32 * k + 31 downto 32 * k)) & " expected " & to_hstring(e(32 * k + 31 downto 32 * k))
                severity error;
            end if;
          end if;
        end loop;
        erd := erd + 1; results := results + 1;
      end if;
      -- input handshake of the last edge: record the expected words
      if iv = '1' and ordy = '1' then
        e := (others => '0');
        for k in 0 to 15 loop
          e(32 * k + 31 downto 32 * k) := mem(to_integer(unsigned(addr(20 * k + 15 downto 20 * k))));
        end loop;
        if NEG and ewr = 100 then e(0) := not e(0); end if;
        eq(ewr mod 64) := e; em(ewr mod 64) := mask;
        ewr := ewr + 1; sent := sent + 1; have := false; in_group := in_group + 1;
      elsif iv = '1' then
        waits := waits + 1;
      end if;
      -- memory request handshake of the last edge
      if mv = '1' and mr = '1' then
        lq_a(lw mod 256) := to_integer(unsigned(maddr(15 downto 0)));
        lq_t0(lw mod 256) := now_c + MIN_LAT + rnd(MAX_LAT - MIN_LAT + 1);
        if lw > lr and lq_t0(lw mod 256) < lq_t0((lw - 1) mod 256) then lq_t0(lw mod 256) := lq_t0((lw - 1) mod 256); end if;
        lw := lw + 1; reads := reads + 1;
      end if;
      if f1 /= "0000" then
        for l in 0 to 3 loop if f1(l) = '1' then fills1 := fills1 + 1; end if; end loop;
      end if;
      if f2 = '1' then fills2 := fills2 + 1; end if;
      -- drive the next clock
      wv <= '0'; inval <= '0';
      mrsp <= '0';
      if lr < lw and lq_t0(lr mod 256) <= now_c then
        mrsp <= '1'; mdata <= mem(lq_a(lr mod 256));
        for k in 0 to 15 loop mline(32 * k + 31 downto 32 * k) <= mem(lq_a(lr mod 256) + k); end loop;
        lr := lr + 1;
      end if;
      if rnd(100) < RDY_PCT then mr <= '1'; else mr <= '0'; end if;
      if rnd(100) < OUT_PCT then ird <= '1'; else ird <= '0'; end if;
      if wr_left > 0 then
        -- write phase: the unit is empty
        iv <= '0';
        a := BASE + rnd(TW * TH);
        mem(a) := std_logic_vector(to_unsigned(rnd(2 ** 30), 32));
        wv <= '1'; waddr <= std_logic_vector(to_unsigned(a, 20));
        if rnd(100) = 0 then inval <= '1'; end if;
        wr_left := wr_left - 1;
        if wr_left = 0 then wr_left := -1; in_group := 0; end if;
      elsif in_group >= GRP and sent < NQ then
        iv <= '0';
        if results = sent and lr = lw then wr_left := NWR; end if;
      elsif sent < NQ then
        if not have then
          -- next quad: raster sweep with jumps
          if rnd(100) < JUMP_PCT then
            u := rnd(TW * 16); v := rnd(TH * 16); sq := STEP_Q / 2 + rnd(STEP_Q + 1);
          else
            u := u + 2 * sq;
            if u >= TW * 16 then u := 0; v := v + 2 * sq; end if;
            if v >= TH * 16 then v := 0; end if;
          end if;
          for l in 0 to 3 loop
            pu := (u + (l mod 2) * sq) / 16; pv := (v + (l / 2) * sq) / 16;
            for t in 0 to 3 loop
              tu := (pu + t mod 2) mod TW; tv := (pv + t / 2) mod TH;
              naddr(20 * (4 * l + t) + 19 downto 20 * (4 * l + t)) := std_logic_vector(to_unsigned(BASE + tv * TW + tu, 20));
            end loop;
            r := rnd(100);
            if r < 85 then nmask(4 * l + 3 downto 4 * l) := "1111";
            elsif r < 95 then nmask(4 * l + 3 downto 4 * l) := "0000";
            else nmask(4 * l + 3 downto 4 * l) := "0001"; end if;
          end loop;
          have := true;
        end if;
        iv <= '1'; addr <= naddr; mask <= nmask;
      else
        iv <= '0';
        if results = sent then exit; end if;
      end if;
      wait until rising_edge(clk);
      now_c := now_c + 1;
      if now_c > 200 * NQ + 100000 then
        report "time limit" severity error; errors := errors + 1; exit;
      end if;
    end loop;
    report "gs_texq_tb: " & integer'image(results) & " quads, " & integer'image(now_c) & " clocks, " &
      integer'image(reads) & " memory reads, cache fills " & integer'image(fills1) & ", line buffer fills " &
      integer'image(fills2) & ", input waits " & integer'image(waits) & ", " & integer'image(errors) & " errors";
    if errors = 0 and results = NQ then report "gs_texq_tb PASS"; else report "gs_texq_tb FAIL" severity failure; end if;
    finish;
  end process p;

  clk <= not clk after 2.5 ns;
end architecture sim;
