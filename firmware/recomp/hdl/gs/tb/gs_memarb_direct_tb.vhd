-------------------------------------------------------------------------------
-- Title      : Single-pixel word service and response-tag reuse
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Description: One pixel request stream. Check routing, order, and flush.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity gs_memarb_direct_tb is
  generic (
    RECYCLE_TAGS : boolean := true;
    TAG_DEPTH : positive := 2;
    MEM_LATENCY : positive := 2;
    N_READS : positive := 64;
    STALLS : boolean := false;
    MIX_CLIENTS : boolean := false
  );
end entity;
architecture test of gs_memarb_direct_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal valid, ready, we, rv : std_logic_vector(3 downto 0) := (others => '0');
  signal addr : std_logic_vector(79 downto 0) := (others => '0');
  signal rdata, mdata : std_logic_vector(31 downto 0);
  signal mv, mr, mw, mrv, mf, mfd, flush, fd, fb, err : std_logic := '0';
  signal ma : std_logic_vector(19 downto 0);
  signal elapsed : natural := 0;
  function word(a : natural) return std_logic_vector is
  begin
    return std_logic_vector(to_unsigned(a * 7919 + 12345, 32) xor unsigned'(x"AE192837"));
  end function;
begin
  clk <= not clk after 5 ns;
  mr <= '0' when STALLS and (elapsed mod 11 = 5 or elapsed mod 11 = 6) else '1';
  dut : entity work.gs_memarb
    generic map (N_CLIENTS => 4, TAG_DEPTH => TAG_DEPTH, STARVE_LIMIT => 4, RECYCLE_TAGS => RECYCLE_TAGS)
    port map (clk => clk, rst => rst, i_valid => valid, o_ready => ready, i_we => we,
      i_addr => addr, i_wdata => (others => '0'), i_be => (others => '1'), i_nmask => (others => '1'),
      o_rvalid => rv, o_rdata => rdata, i_flush => flush, o_flush_done => fd, o_flush_busy => fb,
      o_err => err, i_err_clr => '0', o_m_valid => mv, i_m_ready => mr, o_m_we => mw,
      o_m_addr => ma, o_m_wdata => open, o_m_be => open, o_m_nmask => open,
      i_m_rvalid => mrv, i_m_rdata => mdata, o_m_flush => mf, i_m_flush_done => mfd);
  process(clk)
    type words_t is array (0 to MEM_LATENCY - 1) of std_logic_vector(31 downto 0);
    variable data_pipe : words_t := (others => (others => '0'));
    variable vp : std_logic_vector(0 to MEM_LATENCY - 1) := (others => '0');
    variable fp : std_logic_vector(0 to 2) := (others => '0');
  begin
    if rising_edge(clk) then
      elapsed <= elapsed + 1;
      mrv <= vp(MEM_LATENCY - 1); mdata <= data_pipe(MEM_LATENCY - 1);
      for k in MEM_LATENCY - 1 downto 1 loop vp(k) := vp(k - 1); data_pipe(k) := data_pipe(k - 1); end loop;
      vp(0) := mv and mr and not mw; data_pipe(0) := word(to_integer(unsigned(ma)));
      mfd <= fp(2); fp(2) := fp(1); fp(1) := fp(0); fp(0) := mf;
      if rst = '1' then vp := (others => '0'); fp := (others => '0'); mrv <= '0'; mfd <= '0'; end if;
    end if;
  end process;
  process
    variable sent, received, cycles, client : natural := 0;
    variable took : boolean;
  begin
    for k in 0 to 2 loop wait until rising_edge(clk); end loop;
    wait until falling_edge(clk); rst <= '0';
    while received < N_READS loop
      wait until falling_edge(clk);
      valid <= (others => '0');
      if sent < N_READS then
        client := 2;
        if MIX_CLIENTS then client := sent mod 4; end if;
        valid(client) <= '1'; addr(20 * client + 19 downto 20 * client) <= std_logic_vector(to_unsigned(sent, 20));
      end if;
      wait until rising_edge(clk);
      took := sent < N_READS and ready(client) = '1';
      if took then sent := sent + 1; end if;
      wait for 1 ns;
      for k in 0 to 3 loop
        if rv(k) = '1' then
          assert (MIX_CLIENTS and k = received mod 4) or (not MIX_CLIENTS and k = 2)
            report "response client order" severity failure;
          assert rdata = word(received) report "response data order" severity failure;
          assert received < sent report "unsolicited response" severity failure;
          received := received + 1;
        end if;
      end loop;
      assert err = '0' report "arbiter error" severity failure;
      cycles := cycles + 1;
      assert cycles < 10000 report "memory watchdog" severity failure;
    end loop;
    report "PERF memarb reads=" & integer'image(received) & " cycles=" & integer'image(cycles);
    wait until falling_edge(clk); valid <= (others => '0'); flush <= '1';
    wait until falling_edge(clk); flush <= '0';
    for k in 0 to 20 loop
      wait until rising_edge(clk); wait for 1 ns;
      exit when fd = '1';
      assert k < 20 report "flush watchdog" severity failure;
    end loop;
    assert err = '0' severity failure;
    report "PASS gs_memarb_direct_tb";
    finish;
  end process;
end architecture;
