-------------------------------------------------------------------------------
-- Title      : Ordered result queue checks without a cache or memory model
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
entity gs_texc_queue_tb is
  generic (FAULT : boolean := false);
end entity;
architecture test of gs_texc_queue_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, ready, issue, inc, take, probe, ptake, c0, c1, ov : std_logic := '0';
  signal a, ia, pa : std_logic_vector(79 downto 0) := (others => '0');
  signal m, im, pm : std_logic_vector(3 downto 0) := "1111";
  signal iid, pid, id0, id1 : natural range 0 to 3 := 0;
  signal d0, d1, od : std_logic_vector(127 downto 0) := (others => '0');
  signal count : natural range 0 to 4;
begin
  clk <= not clk after 5 ns;
  dut : entity work.gs_texc_queue generic map (DEPTH => 4)
    port map(clk, rst, iv, ready, a, m, '0', issue, iid, ia, im, inc, take,
      probe, pid, pa, pm, ptake, c0, c1, id0, id1, d0, d1, ov, od, count);
  process
    type ids_t is array(0 to 3) of natural;
    variable ids : ids_t;
    procedure edge is
    begin
      wait until rising_edge(clk); wait for 1 ns;
    end procedure;
    procedure low is
    begin wait until falling_edge(clk); end procedure;
  begin
    edge; low; rst <= '0';
    for iteration in 0 to 31 loop
      -- Fill all slots. The backend owns the oldest request only.
      for k in 0 to 3 loop
        ids(k) := k;
        iv <= '1'; a <= std_logic_vector(to_unsigned(iteration*4+k, 80));
        wait for 1 ns;
        assert ready = '1' and issue = '1' severity failure;
        if k = 0 then take <= '1'; ids(0) := iid; else take <= '0'; end if;
        edge; low;
      end loop;
      iv <= '0'; take <= '0'; wait for 1 ns;
      assert count = 4 and ready = '0' and ov = '0' severity failure;
      if FAULT then
        c0 <= '1'; c1 <= '1'; id0 <= ids(0); id1 <= ids(0); edge;
      end if;
      -- Mark each younger request as an independent probe.
      for k in 1 to 3 loop
        wait for 1 ns;
        assert probe = '1' severity failure;
        ptake <= '1'; edge; low; ptake <= '0';
      end loop;
      -- Two younger completions arrive together. Neither can retire yet.
      c0 <= '1'; id0 <= ids(2); d0 <= std_logic_vector(to_unsigned(102, 128));
      c1 <= '1'; id1 <= ids(3); d1 <= std_logic_vector(to_unsigned(103, 128));
      wait for 1 ns; assert ov = '0' severity failure;
      edge; low;
      c1 <= '0'; id0 <= ids(1); d0 <= std_logic_vector(to_unsigned(101, 128));
      edge; low; c0 <= '0';
      wait for 1 ns; assert ov = '0' and count = 4 severity failure;
      -- Completion bypass retires the head, then the stored results follow.
      c0 <= '1'; id0 <= ids(0); d0 <= std_logic_vector(to_unsigned(100, 128));
      wait for 1 ns;
      assert ov = '1' and unsigned(od) = 100 and ready = '1' severity failure;
      edge; low; c0 <= '0';
      for k in 1 to 3 loop
        wait for 1 ns;
        assert ov = '1' and unsigned(od) = 100+k report "queue order mismatch" severity failure;
        edge; low;
      end loop;
      wait for 1 ns; assert count = 0 and ov = '0' severity failure;
    end loop;
    -- Full-buffer retirement and allocation reuse the same slot at one edge.
    for k in 0 to 3 loop
      iv <= '1'; take <= '1'; edge; low;
    end loop;
    c0 <= '1'; id0 <= 0; d0 <= std_logic_vector(to_unsigned(10, 128));
    wait for 1 ns;
    assert count = 4 and ready = '1' and ov = '1' and iid = 0 and unsigned(od) = 10 severity failure;
    edge; low; iv <= '0'; take <= '0';
    id0 <= 3; d0 <= std_logic_vector(to_unsigned(13, 128));
    c1 <= '1'; id1 <= 1; d1 <= std_logic_vector(to_unsigned(11, 128));
    wait for 1 ns; assert ov = '1' and unsigned(od) = 11 severity failure;
    edge; low; c1 <= '0'; id0 <= 0; d0 <= std_logic_vector(to_unsigned(14, 128));
    wait for 1 ns; assert ov = '0' severity failure;
    edge; low; id0 <= 2; d0 <= std_logic_vector(to_unsigned(12, 128));
    wait for 1 ns; assert ov = '1' and unsigned(od) = 12 severity failure;
    edge; low; c0 <= '0';
    for value in 13 to 14 loop
      wait for 1 ns; assert ov = '1' and unsigned(od) = value severity failure;
      edge; low;
    end loop;
    wait for 1 ns; assert count = 0 severity failure;
    -- Coordinated reset discards allocated queue state.
    iv <= '1'; edge; low; iv <= '0'; rst <= '1'; edge;
    assert count = 0 and ov = '0' severity failure;
    report "PASS gs_texc_queue_tb 32 full-capacity out-of-order rounds";
    finish;
  end process;
end architecture;
