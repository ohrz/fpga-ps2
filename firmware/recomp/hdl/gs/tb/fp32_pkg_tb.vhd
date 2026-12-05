-------------------------------------------------------------------------------
-- Title      : Independent checks of arithmetic bit helpers
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.fp32_pkg.all;

entity fp32_pkg_tb is end entity;
architecture test of fp32_pkg_tb is
begin
  process
    variable checks : natural := 0;
    variable r, s : fp32_rnd_t := FP32_RND_INIT;
    variable expected_float : std_logic_vector(31 downto 0);
    variable exponent, power : natural;
    procedure check_width(w : positive) is
      variable x, expected : unsigned(w - 1 downto 0);
      variable sticky : std_logic;
      variable zeros : natural;
    begin
      for pattern in 0 to w + 2 loop
        x := (others => '0');
        if pattern < w then x(pattern) := '1';
        elsif pattern = w then x := (others => '1');
        elsif pattern = w + 1 then
          for k in 0 to w - 1 loop if k mod 3 = 1 then x(k) := '1'; end if; end loop;
        end if;
        zeros := 0;
        for k in w - 1 downto 0 loop exit when x(k) = '1'; zeros := zeros + 1; end loop;
        assert fp32_clz(x) = zeros report "CLZ mismatch" severity failure;
        checks := checks + 1;
        for sh in 0 to 2 * w + 1 loop
          expected := shift_right(x, sh); sticky := '0';
          for k in 0 to w - 1 loop if k < sh then sticky := sticky or x(k); end if; end loop;
          expected(0) := expected(0) or sticky;
          assert fp32_shr_jam(x, to_unsigned(sh, 8)) = expected report "shift/sticky mismatch" severity failure;
          checks := checks + 1;
        end loop;
      end loop;
    end procedure;
  begin
    check_width(1); check_width(7); check_width(24); check_width(26);
    check_width(27); check_width(28); check_width(32); check_width(33); check_width(48); check_width(53);
    -- Independent anchors for classification, gradual underflow, and RNE.
    r.ex := to_signed(255, 12); r.v := (others => '1');
    s := fp32_rnd_a1(r);
    assert s.ex = 255 and s.v = 0 and s.sh = 0 severity failure;
    r.ex := to_signed(-31, 12); s := fp32_rnd_a1(r);
    assert s.ex = 0 and s.sh = 31 severity failure;
    r.ex := to_signed(0, 12); s := fp32_rnd_a1(r);
    assert s.ex = 0 and s.sh = 1 severity failure;
    r.ex := to_signed(127, 12); s := fp32_rnd_a1(r);
    assert s.ex = 126 and s.sh = 0 severity failure;
    r := FP32_RND_INIT; r.ex := to_signed(126, 12); r.v := to_unsigned(2 ** 25, 26);
    assert fp32_rnd_b(r) = x"3F800000" severity failure;
    r.v := to_unsigned(2 ** 25 + 2, 26);
    assert fp32_rnd_b(r) = x"3F800000" report "even tie" severity failure;
    r.v := to_unsigned(2 ** 25 + 6, 26);
    assert fp32_rnd_b(r) = x"3F800002" report "odd tie" severity failure;
    r.ex := to_signed(253, 12); r.v := (others => '1');
    assert fp32_rnd_b(r) = x"7F800000" report "rounded overflow" severity failure;
    r := FP32_RND_INIT; r.v := to_unsigned(4, 26);
    assert fp32_rnd_b(r) = x"00000001" report "subnormal pack" severity failure;
    r.v := to_unsigned(9, 26); r.sh := to_unsigned(2, 5); s := fp32_rnd_a2(r);
    assert s.v = 3 and s.sh = 0 report "round shift with sticky" severity failure;
    checks := checks + 10;
    assert fp32_is_nan(x"7F800001") and fp32_is_nan(x"FFC12345") and not fp32_is_nan(x"7F800000")
      report "NaN classification" severity failure;
    assert fp32_is_inf(x"FF800000") and not fp32_is_inf(x"7FC00000") report "infinity classification" severity failure;
    assert fp32_is_zero(x"80000000") and not fp32_is_zero(x"00000001") report "zero classification" severity failure;
    assert fp32_quiet(x"FF812345") = x"FFC12345" report "NaN payload" severity failure;
    for n in 0 to 255 loop
      if n = 0 then expected_float := x"00000000";
      else
        exponent := 0; power := 1;
        while 2 * power <= n loop power := 2 * power; exponent := exponent + 1; end loop;
        expected_float := std_logic_vector(to_unsigned((127 + exponent) * 2 ** 23 + (n - power) * 2 ** (23 - exponent), 32));
      end if;
      assert int_to_fp('0', to_unsigned(n, 8)) = expected_float report "positive channel conversion" severity failure;
      assert round_final(expected_float) = std_logic_vector(to_unsigned(n, 8)) report "integer channel output" severity failure;
      if n > 0 then expected_float(31) := '1'; end if;
      assert int_to_fp('1', to_unsigned(n, 8)) = expected_float report "negative channel conversion" severity failure;
      checks := checks + 3;
    end loop;
    assert round_final(x"3EFFFFFF") = x"01" and round_final(x"3F000000") = x"01"
      report "float-add-half boundary" severity failure;
    assert round_final(x"43800000") = x"FF" and round_final(x"BF800000") = x"00"
      report "channel clamp" severity failure;
    checks := checks + 6;
    report "PASS fp32_pkg_tb checks=" & integer'image(checks);
    finish;
  end process;
end architecture;
