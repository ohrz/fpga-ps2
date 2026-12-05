-------------------------------------------------------------------------------
-- Title      : Check every compact arithmetic boundary with C++ float traces
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;
use work.fp32_pkg.all;
use work.gs_texlin_math.all;

entity gs_texlin_math_tb is
  generic (VECTORS : string := "leaves.txt");
end entity;
architecture test of gs_texlin_math_tb is
begin
  process
    file f : text open read_mode is VECTORS;
    variable l : line;
    variable op : character;
    variable a, b, expected, actual : fp32_t;
    variable checks : natural := 0;
  begin
    while not endfile(f) loop
      readline(f, l);
      read(l, op); hread(l, a); hread(l, b); hread(l, expected); deallocate(l);
      case op is
        when 'H' => actual := finish(small_product(resize(signed(a), 9), b));
        when 'A' => actual := finish(add(align(a, b, '0')));
        when 'S' => actual := finish(add(align(a, b, '1')));
        when 'M' => actual := rounded(normalize(product(a, b)));
        when others => assert false report "unknown leaf operation" severity failure;
      end case;
      assert actual = expected report "leaf " & op & " check " & integer'image(checks) &
        " a=" & to_hstring(a) & " b=" & to_hstring(b) & " got=" & to_hstring(actual) &
        " expected=" & to_hstring(expected) severity failure;
      checks := checks + 1;
    end loop;
    assert checks > 1000 severity failure;
    report "PASS gs_texlin_math_tb checks=" & integer'image(checks);
    finish;
  end process;
end architecture;
