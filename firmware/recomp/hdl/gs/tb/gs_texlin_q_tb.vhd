-------------------------------------------------------------------------------
-- Title      : Direct QUAD filter test with an independent C++ float oracle
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.std_logic_textio.all;
use std.textio.all;
use std.env.all;

entity gs_texlin_q_tb is
  generic (
    VECTORS : string := "texlin.txt";
    FAST : boolean := false;
    COMPACT : boolean := false;
    LATENCY : positive := 51;
    BUBBLES : boolean := false
  );
end entity;
architecture test of gs_texlin_q_tb is
  signal clk, iv, ov : std_logic := '0';
  signal a, b, c, d, fx, fy, result : std_logic_vector(31 downto 0) := (others => '0');
  signal tag, otag : std_logic_vector(15 downto 0) := (others => '0');
begin
  clk <= not clk after 5 ns;
  dut : entity work.gs_texlin_q
    generic map (SIDE_W => 16, FAST => FAST, COMPACT => COMPACT)
    port map (clk, iv, a, b, c, d, fx, fy, tag, ov, result, otag);
  process
    file f : text;
    variable l : line;
    variable op : character;
    type words_t is array (0 to 127) of std_logic_vector(31 downto 0);
    type tags_t is array (0 to 127) of std_logic_vector(15 downto 0);
    variable expq : words_t;
    variable tagq : tags_t;
    variable valid : std_logic_vector(0 to 127) := (others => '0');
    variable va, vb, vc, vd, vx, vy, ve : std_logic_vector(31 downto 0);
    variable issued, received, cyc : natural := 0;
    procedure tick(v : std_logic) is
      variable slot : natural;
    begin
      wait until falling_edge(clk);
      iv <= v; a <= va; b <= vb; c <= vc; d <= vd; fx <= vx; fy <= vy;
      tag <= std_logic_vector(to_unsigned(issued mod 65536, 16));
      if v = '0' then
        a <= not va; b <= not vb; c <= not vc; d <= not vd;
        fx <= x"00800001"; fy <= x"3F7FFFFF";
        tag <= not std_logic_vector(to_unsigned(cyc mod 65536, 16));
      end if;
      if v = '1' then
        slot := (cyc + LATENCY - 1) mod 128;
        assert valid(slot) = '0' severity failure;
        expq(slot) := ve; tagq(slot) := std_logic_vector(to_unsigned(issued mod 65536, 16));
        valid(slot) := '1'; issued := issued + 1;
      end if;
      wait until rising_edge(clk); wait for 1 ns;
      slot := cyc mod 128;
      assert ov = valid(slot) report "QUAD valid edge mismatch" severity failure;
      if ov = '1' then
        assert result = expq(slot) report "QUAD colour got " & to_hstring(result) &
          " expected " & to_hstring(expq(slot)) severity failure;
        assert otag = tagq(slot) report "QUAD tag mismatch" severity failure;
        received := received + 1;
      end if;
      valid(slot) := '0'; cyc := cyc + 1;
    end procedure;
  begin
    assert LATENCY < 128 severity failure;
    file_open(f, VECTORS, read_mode);
    while not endfile(f) loop
      readline(f, l);
      if l'length = 0 or l.all(1) = '#' then deallocate(l); next; end if;
      read(l, op);
      assert op = 'B' severity failure;
      hread(l, va); hread(l, vb); hread(l, vc); hread(l, vd);
      hread(l, vx); hread(l, vy); hread(l, ve); deallocate(l);
      if BUBBLES and issued mod 3 = 1 then tick('0'); tick('0'); end if;
      tick('1');
    end loop;
    file_close(f);
    for k in 0 to LATENCY + 2 loop tick('0'); end loop;
    assert received = issued and issued >= 32 report "missing QUAD samples" severity failure;
    report "PERF quad latency=" & integer'image(LATENCY) & " samples=" & integer'image(issued) &
      " total_cycles=" & integer'image(cyc);
    report "PASS gs_texlin_q_tb";
    finish;
  end process;
  process
  begin
    wait for 10 ms;
    assert false report "QUAD watchdog" severity failure;
  end process;
end architecture;
