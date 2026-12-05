-------------------------------------------------------------------------------
-- Title      : Independent memory oracle for ordered hit-under-miss service
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
library original;

entity gs_texc_hum_tb is
  generic (HUM : boolean := true; DEPTH : positive := 8;
    SET_BITS : natural range 2 to 7 := 2;
    MEM_LATENCY : positive := 32; STALLS : boolean := false; SEED : positive := 1;
    CORRUPT : boolean := false);
end entity;
architecture test of gs_texc_hum_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, ready, nc, go, safe, ov, rdv, rdr, rsv, wr, inv, fill, probe : std_logic := '0';
  signal addr : std_logic_vector(79 downto 0) := (others => '0');
  signal mask : std_logic_vector(3 downto 0) := "0001";
  signal data : std_logic_vector(127 downto 0);
  signal rda, wra : std_logic_vector(19 downto 0) := (others => '0');
  signal rsd : std_logic_vector(31 downto 0) := (others => '0');
  signal pending : natural range 0 to DEPTH;
begin
  clk <= not clk after 5 ns;
  fast : if HUM generate
    dut : entity work.gs_texc_hum generic map (SET_BITS => SET_BITS, DEPTH => DEPTH)
      port map (clk, rst, iv, ready, addr, mask, nc, go, safe, ov, data,
        rdv, rda, rdr, rsv, rsd, wr, wra, inv, fill, probe, pending);
  end generate;
  baseline_path : if not HUM generate
    dut : entity original.gs_texc generic map (SET_BITS => SET_BITS)
      port map (clk, rst, iv, ready, addr, mask, nc, go, ov, data,
        rdv, rda, rdr, rsv, rsd, wr, wra, inv, open, fill, open, open);
    probe <= '0'; pending <= 0;
  end generate;

  process
    type mem_t is array(0 to 65535) of std_logic_vector(31 downto 0);
    type mem_ptr is access mem_t;
    variable mem : mem_ptr := new mem_t;
    type expected_t is record
      data : std_logic_vector(127 downto 0);
      mask : std_logic_vector(3 downto 0);
      cycle : natural;
    end record;
    type queue_t is array(0 to 255) of expected_t;
    variable expected : queue_t;
    variable head, tail : natural := 0;
    type response_t is record
      due : natural;
      data : std_logic_vector(31 downto 0);
    end record;
    type responses_t is array(0 to 255) of response_t;
    variable responses : responses_t;
    variable rh, rt, due, cyc, accepted, completed, reads, fills, probes : natural := 0;
    variable input_v : boolean := false;
    variable input_a : std_logic_vector(79 downto 0) := (others => '0');
    variable input_mask : std_logic_vector(3 downto 0) := "0001";
    variable input_nc, run, allowed : std_logic := '0';
    variable write_v, invalidate : boolean := false;
    variable write_a : natural := 0;
    variable write_d : std_logic_vector(31 downto 0) := x"BAADF00D";
    variable previous_valid, previous_ready : std_logic := '0';
    variable check_rate : boolean := false;
    variable last_rate_output, cancelled : natural := 0;
    variable previous_addr : std_logic_vector(19 downto 0) := (others => '0');
    variable n, start, first_accept, read_start, probe_start, fill_start, last_accept : natural;
    variable random : unsigned(31 downto 0) := to_unsigned(SEED, 32);

    procedure tick is
      variable a : natural;
      variable q : expected_t;
    begin
      wait until falling_edge(clk);
      iv <= '0'; if input_v then iv <= '1'; end if;
      addr <= input_a; mask <= input_mask; nc <= input_nc; go <= run; safe <= allowed;
      wr <= '0'; inv <= '0';
      if write_v then wr <= '1'; wra <= std_logic_vector(to_unsigned(write_a, 20)); end if;
      if invalidate then inv <= '1'; end if;
      rdr <= '1';
      if (STALLS and (cyc mod 11 = 5 or cyc mod 11 = 6)) or write_v or invalidate then rdr <= '0'; end if;
      rsv <= '0';
      if rh /= rt and responses(rh).due <= cyc then
        rsv <= '1'; rsd <= responses(rh).data; rh := (rh+1) mod 256;
        if CORRUPT then rsd <= responses((rh+255) mod 256).data xor x"00000001"; end if;
      end if;
      wait until rising_edge(clk);
      cyc := cyc+1;
      if rst = '1' then return; end if;
      if write_v then mem(write_a) := write_d; write_v := false; end if;
      if invalidate then mem(write_a) := write_d; end if;
      invalidate := false;
      if previous_valid = '1' and previous_ready = '0' then
        assert rdv = '1' and rda = previous_addr report "unstable memory request" severity failure;
      end if;
      previous_valid := rdv; previous_ready := rdr; previous_addr := rda;
      if rdv = '1' and rdr = '1' then
        a := to_integer(unsigned(rda));
        assert a < 65536 severity failure;
        due := maximum(due+1, cyc+MEM_LATENCY-1);
        responses(rt) := (due => due, data => mem(a));
        assert (rt+1) mod 256 /= rh report "response model overflow" severity failure;
        rt := (rt+1) mod 256; reads := reads+1;
      end if;
      if iv = '1' and ready = '1' then
        q.mask := input_mask; q.cycle := cyc; q.data := (others => '0');
        for l in 0 to 3 loop
          if q.mask(l) = '1' then
            a := to_integer(unsigned(input_a(20*l+19 downto 20*l)));
            q.data(32*l+31 downto 32*l) := mem(a);
          end if;
        end loop;
        assert (tail+1) mod 256 /= head report "reference queue overflow" severity failure;
        expected(tail) := q; tail := (tail+1) mod 256;
        accepted := accepted+1; last_accept := cyc; input_v := false;
      end if;
      if fill = '1' then fills := fills+1; end if;
      if probe = '1' then probes := probes+1; end if;
      assert not (probe = '1' and run = '0') report "probe ignored global go gate" severity failure;
      if HUM and allowed = '0' then assert ready = '0' report "unsafe request admitted" severity failure; end if;
      if ov = '1' then
        assert head /= tail report "unsolicited quad" severity failure;
        q := expected(head);
        if check_rate then
          assert cyc-q.cycle = 4 report "resident hit latency changed" severity failure;
          if last_rate_output /= 0 then assert cyc = last_rate_output+1 report "resident initiation interval changed" severity failure; end if;
          last_rate_output := cyc;
        end if;
        for l in 0 to 3 loop
          if q.mask(l) = '1' then
            assert data(32*l+31 downto 32*l) = q.data(32*l+31 downto 32*l)
              report "quad data/order mismatch at output " & integer'image(completed) & " lane " & integer'image(l)
              & " got " & to_hstring(data(32*l+31 downto 32*l)) & " expected " & to_hstring(q.data(32*l+31 downto 32*l)) severity failure;
          end if;
        end loop;
        assert cyc-q.cycle < 10000 report "quad latency watchdog" severity failure;
        head := (head+1) mod 256; completed := completed+1;
      end if;
      assert cyc < 200000 report "test watchdog" severity failure;
    end procedure;
    procedure put(a : natural; m : std_logic_vector(3 downto 0) := "0001"; direct : std_logic := '0') is
    begin
      input_v := true; input_mask := m; input_nc := direct;
      for l in 0 to 3 loop input_a(20*l+19 downto 20*l) := std_logic_vector(to_unsigned(a+l, 20)); end loop;
      n := 0;
      while input_v loop tick; n := n+1; assert n < 10000 report "input watchdog" severity failure; end loop;
    end procedure;
    procedure drain is
    begin
      input_v := false; n := 0;
      while head /= tail or rh /= rt loop tick; n := n+1; assert n < 10000 report "drain watchdog" severity failure; end loop;
      for k in 1 to 5 loop tick; end loop;
    end procedure;
    procedure put_four(a, b, c, d : natural) is
    begin
      input_v := true; input_mask := "1111"; input_nc := '0';
      input_a := std_logic_vector(to_unsigned(d, 20)) & std_logic_vector(to_unsigned(c, 20)) &
        std_logic_vector(to_unsigned(b, 20)) & std_logic_vector(to_unsigned(a, 20));
      n := 0;
      while input_v loop tick; n := n+1; assert n < 10000 severity failure; end loop;
    end procedure;
  begin
    for a in 0 to 65535 loop mem(a) := std_logic_vector(to_unsigned(a*7919+12345, 32) xor unsigned'(x"AE192837")); end loop;
    run := '1'; allowed := '1';
    for k in 1 to 4 loop tick; end loop;
    rst <= '0';
    -- Warm resident lines. No later memory request is needed for these words.
    put(16#1000#, "1111"); drain;
    put(16#1100#, "1111"); drain;
    start := cyc; read_start := reads; first_accept := accepted;
    check_rate := true;
    for k in 0 to 31 loop put(16#1000#+(k mod 8), "1111"); end loop;
    drain;
    check_rate := false;
    assert reads = read_start report "resident stream used memory" severity failure;
    report "PERF resident quads=" & integer'image(accepted-first_accept) & " cycles=" & integer'image(cyc-start);
    -- One miss followed by hits. Ordered output can hide the internal gain.
    start := cyc; read_start := reads; probe_start := probes;
    put(16#2000#);
    for k in 0 to 15 loop put(16#1000#+(k mod 8)); end loop;
    drain;
    assert reads-read_start = 16 report "unexpected reads for miss plus hits" severity failure;
    if HUM then assert probes > probe_start report "no hit-under-miss work" severity failure; end if;
    report "PERF one_miss_hits cycles=" & integer'image(cyc-start) & " probes=" & integer'image(probes-probe_start);
    -- Several misses separated by six resident quads expose fill/retirement overlap.
    start := cyc; read_start := reads; probe_start := probes;
    for batch in 0 to 3 loop
      put(16#3000#+batch*16);
      for k in 0 to 5 loop put(16#1100#+k, "1111"); end loop;
    end loop;
    drain;
    report "PERF repeated_miss_hits cycles=" & integer'image(cyc-start) & " probes=" & integer'image(probes-probe_start)
      & " reads=" & integer'image(reads-read_start);
    -- A dependent same-line request must wait rather than read an incomplete fill.
    read_start := reads; fill_start := fills;
    put(16#4000#, "1111"); put(16#4004#, "1111"); drain;
    assert reads-read_start = 16 and fills-fill_start = 1 report "duplicate or partial same-line fill" severity failure;
    -- A second miss cannot block a later resident candidate in the probe scan.
    probe_start := probes;
    put(16#4100#); put(16#4200#); put(16#1100#, "1111"); drain;
    if HUM then assert probes > probe_start report "probe scan blocked behind second miss" severity failure; end if;
    -- Direct reads keep lane order and do not enter the probe path.
    put(16#5000#, "1011", '1'); put(16#1100#, "1111"); drain;
    -- Pause decisions while a quad waits. Invalidation forces a fresh lookup.
    run := '0'; put(16#1100#, "1111");
    for k in 1 to 3 loop tick; end loop;
    invalidate := true; tick; tick; run := '1'; drain;
    put(16#1100#, "1111"); drain;
    -- A snoop in an unrequested word of an active fill must poison that fill.
    put(16#6000#); write_a := 16#600F#; write_v := true; tick; drain;
    put(16#600F#); drain;
    -- Snoop a resident line while a different line fills. The old line cannot be probed.
    put(16#1100#, "1111"); drain;
    put(16#6100#);
    while reads mod 16 /= 8 loop tick; end loop;
    write_a := 16#110F#; write_v := true; tick;
    put(16#1100#, "1111"); drain;
    put(16#110F#); drain;
    -- Poison a fill after several requests and repeat with a global invalidation.
    for pass in 0 to 1 loop
      put(16#6200#+pass*16);
      while rdv /= '1' loop tick; end loop;
      for k in 1 to 5 loop tick; end loop;
      if pass = 0 then write_a := 16#620F#; write_v := true;
      else write_a := 16#621F#; invalidate := true; end if;
      tick; put(16#1100#, "1111"); drain;
    end loop;
    put(16#621F#); drain;
    -- Per-request permission is distinct from a global run gate.
    if HUM then
      allowed := '0'; input_v := true; input_mask := "0001";
      start := accepted;
      for k in 1 to 4 loop tick; end loop;
      assert accepted = start report "permission gate accepted request" severity failure;
      allowed := '1'; while input_v loop tick; end loop; drain;
    end if;
    -- Reset only with no outstanding memory response. The cache must refill.
    rst <= '1'; for k in 1 to 3 loop tick; end loop; rst <= '0';
    previous_valid := '0'; previous_ready := '0';
    read_start := reads; put(16#1100#, "1111"); drain;
    assert reads-read_start = 16 report "reset retained valid cache line" severity failure;
    -- An active reset is valid only with a coordinated memory-response flush.
    put(16#8000#);
    for k in 1 to 5 loop tick; end loop;
    cancelled := cancelled+(tail+256-head) mod 256;
    head := 0; tail := 0; rh := 0; rt := 0; due := cyc;
    rst <= '1'; input_v := false;
    for k in 1 to 3 loop tick; end loop;
    rst <= '0'; previous_valid := '0'; previous_ready := '0';
    put(16#8000#); drain;
    -- All four lines share one set. The two resident head lanes stay protected.
    put(16#1000#); drain; put(16#1050#); drain;
    put(16#10A0#); drain; put(16#10F0#); drain;
    read_start := reads; fill_start := fills;
    put_four(16#1000#, 16#1050#, 16#1140#, 16#1410#);
    put_four(16#1000#, 16#1050#, 16#1001#, 16#1051#); drain;
    assert reads-read_start = 32 and fills-fill_start = 2
      report "same-set victim excluded a live quad lane incorrectly" severity failure;
    -- Deterministic random traffic, variable masks, direct mode, and queue wrap.
    for k in 0 to 255 loop
      random := random xor shift_left(random, 13); random := random xor shift_right(random, 17); random := random xor shift_left(random, 5);
      if random(0) = '1' then put(16#1100#+to_integer(random(3 downto 1)), std_logic_vector(random(7 downto 4)));
      else put(16#7000#+16*to_integer(random(5 downto 1)), std_logic_vector(random(9 downto 6)), random(10)); end if;
    end loop;
    drain;
    assert accepted = completed+cancelled and pending = 0 severity failure;
    report "PASS gs_texc_hum_tb quads=" & integer'image(completed) & " reads=" & integer'image(reads) & " probes=" & integer'image(probes);
    finish;
  end process;
end architecture;
