-------------------------------------------------------------------------------
-- Title      : Isolated page-store bank and halfword checks
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity gs_pstore_direct_tb is
  generic (NB : positive := 4; RD_PIPE : natural := 1);
end entity;
architecture test of gs_pstore_direct_tb is
  signal clk : std_logic := '0';
  signal re : std_logic_vector(NB - 1 downto 0) := (others => '0');
  signal we : std_logic_vector(2 * NB - 1 downto 0) := (others => '0');
  signal ra, wa : std_logic_vector(20 * NB - 1 downto 0) := (others => '0');
  signal wd, q : std_logic_vector(64 * NB - 1 downto 0) := (others => '0');
begin
  clk <= not clk after 5 ns;
  dut : entity work.gs_pstore
    generic map (NB => NB, NU => 1, NBR => 1, RD_PIPE => RD_PIPE)
    port map (clk, re, ra, q, we, wa, wd);
  process
    variable expected : std_logic_vector(64 * NB - 1 downto 0);
    variable a : unsigned(19 downto 0);
    variable checks : natural := 0;
  begin
    for memory_kind in 0 to 1 loop
      for row in 0 to 3 loop
        a := to_unsigned(memory_kind * 2 ** 19 + row, 20);
        for half in 0 to 1 loop
          wait until falling_edge(clk);
          re <= (others => '0'); we <= (others => '0');
          for bank in 0 to NB - 1 loop
            we(2 * bank + half) <= '1'; wa(20 * bank + 19 downto 20 * bank) <= std_logic_vector(a);
            wd(64 * bank + 32 * half + 31 downto 64 * bank + 32 * half) <=
              std_logic_vector(to_unsigned(10000 * memory_kind + 1000 * row + 13 * bank + half + 1, 32));
          end loop;
          wait until rising_edge(clk);
        end loop;
        wait until falling_edge(clk); we <= (others => '0'); re <= (others => '1');
        for bank in 0 to NB - 1 loop
          ra(20 * bank + 19 downto 20 * bank) <= std_logic_vector(a);
          for half in 0 to 1 loop
            expected(64 * bank + 32 * half + 31 downto 64 * bank + 32 * half) :=
              std_logic_vector(to_unsigned(10000 * memory_kind + 1000 * row + 13 * bank + half + 1, 32));
          end loop;
        end loop;
        for delay in 0 to RD_PIPE loop wait until rising_edge(clk); end loop;
        wait for 1 ns;
        assert q = expected report "store bank/type/lane mismatch" severity failure;
        checks := checks + 2 * NB;
      end loop;
    end loop;
    report "PERF pstore banks=" & integer'image(NB) & " read_registers=" & integer'image(1 + RD_PIPE);
    report "PASS gs_pstore_direct_tb checks=" & integer'image(checks);
    finish;
  end process;
end architecture;
