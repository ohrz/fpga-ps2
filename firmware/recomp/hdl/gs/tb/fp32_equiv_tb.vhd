-------------------------------------------------------------------------------
-- Title      : Preserve every compatible arithmetic output, including bubbles
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
library original;

entity fp32_equiv_tb is end entity;
architecture test of fp32_equiv_tb is
  signal clk, iv, mode : std_logic := '0';
  signal a, b : std_logic_vector(31 downto 0) := (others => '0');
  type words_t is array (0 to 4) of std_logic_vector(31 downto 0);
  signal old_data, new_data : words_t;
  signal old_valid, new_valid : std_logic_vector(0 to 4);
begin
  clk <= not clk after 5 ns;
  a0 : entity original.fp32_add port map (clk, iv, a, b, mode, old_valid(0), old_data(0));
  a1 : entity work.fp32_add port map (clk, iv, a, b, mode, new_valid(0), new_data(0));
  m0 : entity original.fp32_mul port map (clk, iv, a, b, old_valid(1), old_data(1));
  m1 : entity work.fp32_mul port map (clk, iv, a, b, new_valid(1), new_data(1));
  d0 : entity original.fp32_div port map (clk, iv, a, b, old_valid(2), old_data(2));
  d1 : entity work.fp32_div port map (clk, iv, a, b, new_valid(2), new_data(2));
  i0 : entity original.fp32_from_int port map (clk, iv, a, old_valid(3), old_data(3));
  i1 : entity work.fp32_from_int port map (clk, iv, a, new_valid(3), new_data(3));
  t0 : entity original.fp32_to_int port map (clk, iv, a, mode, old_valid(4), old_data(4));
  t1 : entity work.fp32_to_int port map (clk, iv, a, mode, new_valid(4), new_data(4));
  process
    variable x : unsigned(31 downto 0) := x"DE810574";
  begin
    for cycle in 0 to 1023 loop
      wait until falling_edge(clk);
      x := x xor shift_left(x, 13); x := x xor shift_right(x, 17); x := x xor shift_left(x, 5);
      a <= std_logic_vector(x);
      x := x xor shift_left(x, 13); x := x xor shift_right(x, 17); x := x xor shift_left(x, 5);
      b <= std_logic_vector(x); mode <= x(0);
      iv <= '0';
      if cycle mod 7 = 0 or cycle > 500 then iv <= '1'; end if;
      wait until rising_edge(clk); wait for 1 ns;
      assert old_valid = new_valid report "compatible valid changed" severity failure;
      for unit_id in 0 to 4 loop
        assert old_data(unit_id) = new_data(unit_id)
          report "compatible raw output changed, unit " & integer'image(unit_id) severity failure;
      end loop;
    end loop;
    report "PASS fp32_equiv_tb, 5120 raw data checks and 1024 valid-vector checks";
    finish;
  end process;
end architecture;
