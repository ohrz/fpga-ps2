-------------------------------------------------------------------------------
-- Title      : Isolated RAM probe during fill, with an independent word oracle
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
entity gs_texc_probe_tb is end entity;
architecture test of gs_texc_probe_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, ready, ov, rdv, rsv, wr, inv, probe, accept, pv : std_logic := '0';
  signal a, pa : std_logic_vector(79 downto 0) := (others => '0');
  signal pm : std_logic_vector(3 downto 0) := "1111";
  signal od, pd : std_logic_vector(127 downto 0);
  signal rd, wa : std_logic_vector(19 downto 0) := (others => '0');
  signal rsp : std_logic_vector(31 downto 0) := (others => '0');
  function word(a : natural) return std_logic_vector is
  begin return std_logic_vector(to_unsigned(13*a+17, 32) xor unsigned'(x"C876129A")); end function;
begin
  clk <= not clk after 5 ns;
  dut : entity work.gs_texc_store generic map(SET_BITS => 2)
    port map(clk, rst, iv, ready, a, "0001", '0', '1', ov, od, rdv, rd, '1', rsv, rsp,
      wr, wa, inv, open, open, open, open, probe, pa, pm, accept, pv, pd);
  process
    type responses_t is array(0 to 63) of std_logic_vector(31 downto 0);
    variable responses : responses_t;
    variable rh, rt, cyc, normal_outputs, issued, checked : natural := 0;
    variable hold_responses, input_v, request, expected_accept, write_v, invalidate : boolean := false;
    variable input_a, probe_a : natural := 0;
    variable mask : std_logic_vector(3 downto 0) := "1111";
    type expected_t is record
      valid : boolean;
      a : natural;
      mask : std_logic_vector(3 downto 0);
    end record;
    type queue_t is array(0 to 7) of expected_t;
    variable q : queue_t := (others => (valid => false, a => 0, mask => "0000"));
    variable slot : natural;
    procedure tick is
      variable response_a : natural;
    begin
      wait until falling_edge(clk);
      iv <= '0'; if input_v then iv <= '1'; end if;
      a <= (others => '0'); a(19 downto 0) <= std_logic_vector(to_unsigned(input_a, 20));
      probe <= '0'; if request then probe <= '1'; end if;
      pm <= mask;
      for l in 0 to 3 loop pa(20*l+19 downto 20*l) <= std_logic_vector(to_unsigned(probe_a+l, 20)); end loop;
      wr <= '0'; inv <= '0'; wa <= std_logic_vector(to_unsigned(16#100F#, 20));
      if write_v then wr <= '1'; end if;
      if invalidate then inv <= '1'; end if;
      rsv <= '0';
      if not hold_responses and rh /= rt then
        rsv <= '1'; rsp <= responses(rh); rh := (rh+1) mod 64;
      end if;
      wait until rising_edge(clk);
      if rst = '0' then
        assert (accept = '1') = (request and expected_accept) report "probe admission mismatch" severity failure;
        if accept = '1' then
          slot := (cyc+3) mod 8;
          assert not q(slot).valid severity failure;
          q(slot) := (valid => true, a => probe_a, mask => mask); issued := issued+1;
        end if;
        slot := cyc mod 8;
        assert (pv = '1') = q(slot).valid report "probe latency mismatch" severity failure;
        if pv = '1' then
          for l in 0 to 3 loop
            if q(slot).mask(l) = '1' then
              assert pd(32*l+31 downto 32*l) = word(q(slot).a+l) report "probe data mismatch" severity failure;
            end if;
          end loop;
          checked := checked+1;
        end if;
        q(slot).valid := false;
        if iv = '1' and ready = '1' then input_v := false; end if;
        if rdv = '1' then
          response_a := to_integer(unsigned(rd));
          assert (rt+1) mod 64 /= rh severity failure;
          responses(rt) := word(response_a); rt := (rt+1) mod 64;
        end if;
        if ov = '1' then
          normal_outputs := normal_outputs+1;
          if normal_outputs = 1 then assert od(31 downto 0) = word(16#1000#) severity failure;
          elsif normal_outputs = 2 then assert od(31 downto 0) = word(16#1050#) severity failure; end if;
        end if;
      end if;
      cyc := cyc+1;
      assert cyc < 1000 report "probe watchdog" severity failure;
    end procedure;
  begin
    for k in 1 to 3 loop tick; end loop;
    rst <= '0'; input_v := true; input_a := 16#1000#;
    while normal_outputs < 1 loop tick; end loop;
    -- The missing line shares the resident line's set but uses another way.
    hold_responses := true; input_v := true; input_a := 16#1050#;
    while input_v loop tick; end loop;
    while rdv /= '1' loop tick; end loop;
    for k in 0 to 31 loop
      request := true; probe_a := 16#1000#+(k mod 8); mask := "1111"; expected_accept := true;
      tick;
    end loop;
    -- The unfilled victim and an unrelated absent line must not hit.
    probe_a := 16#1050#; expected_accept := false; tick;
    probe_a := 16#2000#; tick;
    -- A missing fourth lane is ignored by the mask, not treated as a dependency.
    probe_a := 16#100D#; mask := "0111"; expected_accept := true; tick;
    -- A core snoop blocks a formerly resident line before the tag update.
    probe_a := 16#1000#; mask := "1111"; write_v := true; tick;
    write_v := false; expected_accept := false; tick; tick;
    invalidate := true; tick; invalidate := false; tick;
    request := false; hold_responses := false;
    while normal_outputs < 2 loop tick; end loop;
    -- A further fill permits probes to the preceding completed line.
    input_v := true; input_a := 16#2000#; hold_responses := true;
    while input_v loop tick; end loop;
    while rdv /= '1' loop tick; end loop;
    request := true; probe_a := 16#1050#; expected_accept := true;
    for k in 1 to 4 loop tick; end loop;
    hold_responses := false;
    -- Twelve clocks have simultaneous fill responses and accepted RAM reads.
    for k in 1 to 12 loop tick; end loop;
    request := false;
    while normal_outputs < 3 loop tick; end loop;
    for k in 1 to 5 loop tick; end loop;
    assert issued = checked and checked >= 48 severity failure;
    report "PASS gs_texc_probe_tb probes=" & integer'image(checked);
    finish;
  end process;
end architecture;
