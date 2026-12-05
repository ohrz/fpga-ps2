-------------------------------------------------------------------------------
-- Title      : Isolated arithmetic checks and cycle measurements
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Description: Use independent x86 vectors. Check every output edge.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;

entity fp32_direct_tb is
  generic (
    VECTORS : string := "vectors.txt";
    UNIT_ID : natural range 0 to 4 := 0;
    LATENCY : positive := 10;
    FAST    : boolean := false;
    BUBBLES : boolean := false;
    REPEATS : positive := 1
  );
end entity;

architecture test of fp32_direct_tb is
  signal clk : std_logic := '0';
  signal iv, ov, mode : std_logic := '0';
  signal a, b, result : std_logic_vector(31 downto 0) := (others => '0');
begin
  clk <= not clk after 5 ns;
  g_add : if UNIT_ID = 0 generate
    dut : entity work.fp32_add
      generic map (FAST => FAST)
      port map (clk, iv, a, b, mode, ov, result);
  end generate;
  g_mul : if UNIT_ID = 1 generate
    dut : entity work.fp32_mul
      generic map (FAST => FAST)
      port map (clk, iv, a, b, ov, result);
  end generate;
  g_div : if UNIT_ID = 2 generate
    dut : entity work.fp32_div
      generic map (FAST => FAST)
      port map (clk, iv, a, b, ov, result);
  end generate;
  g_from : if UNIT_ID = 3 generate
    dut : entity work.fp32_from_int
      generic map (FAST => FAST)
      port map (clk, iv, a, ov, result);
  end generate;
  g_to : if UNIT_ID = 4 generate
    dut : entity work.fp32_to_int
      generic map (FAST => FAST)
      port map (clk, iv, a, mode, ov, result);
  end generate;

  process
    file f : text;
    variable l : line;
    variable op : character;
    variable va, vb, expected : std_logic_vector(31 downto 0);
    type words_t is array (0 to 127) of std_logic_vector(31 downto 0);
    variable queue : words_t := (others => (others => '0'));
    variable valid : std_logic_vector(0 to 127) := (others => '0');
    variable issued, checked, cycles : natural := 0;
    variable first_issue, last_issue : natural := 0;
    variable selected : boolean;
    variable random_bits : unsigned(31 downto 0) := x"871234AB";

    procedure tick(v : std_logic; x, y, exp : std_logic_vector(31 downto 0); m : std_logic) is
      variable slot : natural;
    begin
      wait until falling_edge(clk);
      iv <= v; a <= x; b <= y; mode <= m;
      if v = '1' then
        slot := (cycles + LATENCY - 1) mod 128;
        assert valid(slot) = '0' report "reference queue overflow" severity failure;
        valid(slot) := '1'; queue(slot) := exp;
        if issued = 0 then first_issue := cycles; end if;
        last_issue := cycles;
        issued := issued + 1;
      end if;
      wait until rising_edge(clk);
      wait for 1 ns;
      slot := cycles mod 128;
      assert ov = valid(slot)
        report "valid mismatch, unit " & integer'image(UNIT_ID) & " edge " & integer'image(cycles)
        severity failure;
      if valid(slot) = '1' then
        assert result = queue(slot)
          report "data mismatch, unit " & integer'image(UNIT_ID) & " edge " & integer'image(cycles)
            & " got " & to_hstring(result) & " expected " & to_hstring(queue(slot))
          severity failure;
        checked := checked + 1;
      end if;
      valid(slot) := '0';
      cycles := cycles + 1;
    end procedure;
  begin
    assert LATENCY < 128 severity failure;
    for rep in 1 to REPEATS loop
      file_open(f, VECTORS, read_mode);
      while not endfile(f) loop
        readline(f, l);
        if l'length = 0 or l.all(1) = '#' then deallocate(l); next; end if;
        read(l, op); hread(l, va); hread(l, vb); hread(l, expected);
        deallocate(l);
        selected := (UNIT_ID = 0 and (op = 'A' or op = 'S')) or
                    (UNIT_ID = 1 and op = 'M') or (UNIT_ID = 2 and op = 'D') or
                    (UNIT_ID = 3 and op = 'I') or (UNIT_ID = 4 and (op = 'T' or op = 'F'));
        if selected then
          if BUBBLES then
            for k in 0 to issued mod 3 loop
              random_bits := random_bits xor shift_left(random_bits, 13);
              random_bits := random_bits xor shift_right(random_bits, 17);
              random_bits := random_bits xor shift_left(random_bits, 5);
              tick('0', std_logic_vector(random_bits), not std_logic_vector(random_bits), x"00000000", '0');
            end loop;
          end if;
          if op = 'S' or op = 'F' then
            tick('1', va, vb, expected, '1');
          else
            tick('1', va, vb, expected, '0');
          end if;
        end if;
      end loop;
      file_close(f);
    end loop;
    for k in 0 to LATENCY + 2 loop tick('0', x"DEADBEEF", x"91827364", x"00000000", '0'); end loop;
    assert issued >= 32 and checked = issued report "missing arithmetic checks" severity failure;
    report "PERF unit=" & integer'image(UNIT_ID) & " latency=" & integer'image(LATENCY) &
      " tokens=" & integer'image(issued) & " issue_cycles=" & integer'image(last_issue - first_issue + 1) &
      " total_cycles=" & integer'image(cycles);
    report "PASS fp32_direct_tb";
    finish;
  end process;

  process
  begin
    wait for 60 sec;
    assert false report "arithmetic watchdog" severity failure;
  end process;
end architecture;
