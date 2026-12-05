-------------------------------------------------------------------------------
-- Title      : Testbench of gs_texlin_addr (bilinear coordinates) with vectors of the float rule of the CPU GS
-- File       : gs_texlin_addr_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from texlin_addr_vectors.cpp). Lines that start with
-- # are comments. Other lines:
--   A tex0 clamp fst fstf A B xa xb ya yb fx fy   one sample
-- The testbench sends the sample and checks the 4 beats. The beat k is valid after clock edge
-- n + LATENCY - 1 + k if clock edge n takes the sample. The checks for each beat: o_valid, o_k, o_x
-- and o_y (xa, xb, ya, yb: (xa, ya), (xb, ya), (xa, yb), (xb, yb)), o_fx, o_fy, o_side, and
-- o_addr, o_nibble and o_size against a second gs_addr (the reference) that takes the expected
-- coordinates with TBP0, TBW and PSM. o_valid must be 0 in all other clocks.
-- Spacing: a random gap of SPACING - 1 to SPACING + 4 clocks between two samples (SPACING = 4 is
-- the fastest rate of the unit). In the gaps the testbench sends random data with i_valid = 0.
-- i_side carries the number of the sample (16 bits). The simulation stops with a failure if one
-- check fails or if the file has no samples.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_texlin_addr_tb is
  generic (
    VECTORS : string  := "texlin_addr_vectors.txt";
    SPACING : natural := 4;
    FASTSUB : boolean := false   -- the integer path of the unit for u - 0.5 (LATENCY 6)
  );
end entity gs_texlin_addr_tb;

architecture sim of gs_texlin_addr_tb is

  constant SIDE_W  : positive := 16;
  function latency_f return natural is
  begin
    if FASTSUB then return 6; else return 16; end if;
  end function;
  constant LATENCY : natural  := latency_f;  -- clocks from the sample to the beat 0 (see gs_texlin_addr)

  signal clk      : std_logic := '0';
  signal i_valid  : std_logic := '0';
  signal i_fst    : std_logic := '0';
  signal i_fstf   : std_logic := '0';
  signal i_u      : std_logic_vector(15 downto 0) := (others => '0');
  signal i_v      : std_logic_vector(15 downto 0) := (others => '0');
  signal i_s      : std_logic_vector(31 downto 0) := (others => '0');
  signal i_t      : std_logic_vector(31 downto 0) := (others => '0');
  signal i_tex0   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_clamp  : std_logic_vector(63 downto 0) := (others => '0');
  signal i_side   : std_logic_vector(SIDE_W - 1 downto 0) := (others => '0');
  signal o_valid  : std_logic;
  signal o_k      : std_logic_vector(1 downto 0);
  signal o_x      : std_logic_vector(9 downto 0);
  signal o_y      : std_logic_vector(9 downto 0);
  signal o_addr   : std_logic_vector(21 downto 0);
  signal o_nibble : std_logic;
  signal o_size   : std_logic_vector(1 downto 0);
  signal o_fx     : std_logic_vector(31 downto 0);
  signal o_fy     : std_logic_vector(31 downto 0);
  signal o_side   : std_logic_vector(SIDE_W - 1 downto 0);

  -- reference address unit
  signal r_valid  : std_logic := '0';
  signal r_psm    : std_logic_vector(5 downto 0) := (others => '0');
  signal r_bp     : std_logic_vector(13 downto 0) := (others => '0');
  signal r_bw     : std_logic_vector(5 downto 0) := (others => '0');
  signal r_x      : std_logic_vector(10 downto 0) := (others => '0');
  signal r_y      : std_logic_vector(10 downto 0) := (others => '0');
  signal r_ovalid : std_logic;
  signal r_addr   : std_logic_vector(21 downto 0);
  signal r_nibble : std_logic;
  signal r_size   : std_logic_vector(1 downto 0);

begin

  clk <= not clk after 5 ns;

  dut : entity work.gs_texlin_addr
    generic map (SIDE_W => SIDE_W, FASTSUB => FASTSUB)
    port map (
      clk      => clk,
      i_valid  => i_valid,
      i_fst    => i_fst,
      i_fstf   => i_fstf,
      i_u      => i_u,
      i_v      => i_v,
      i_s      => i_s,
      i_t      => i_t,
      i_tex0   => i_tex0,
      i_clamp  => i_clamp,
      i_side   => i_side,
      o_valid  => o_valid,
      o_k      => o_k,
      o_x      => o_x,
      o_y      => o_y,
      o_addr   => o_addr,
      o_nibble => o_nibble,
      o_size   => o_size,
      o_fx     => o_fx,
      o_fy     => o_fy,
      o_side   => o_side
    );

  ref : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => r_valid,
      i_psm    => r_psm,
      i_bp     => r_bp,
      i_bw     => r_bw,
      i_x      => r_x,
      i_y      => r_y,
      o_valid  => r_ovalid,
      o_addr   => r_addr,
      o_nibble => r_nibble,
      o_size   => r_size
    );

  stimulus : process
    type beat_t is record
      valid : boolean;
      k     : natural range 0 to 3;
      x     : unsigned(9 downto 0);
      y     : unsigned(9 downto 0);
      fx    : std_logic_vector(31 downto 0);
      fy    : std_logic_vector(31 downto 0);
      side  : std_logic_vector(SIDE_W - 1 downto 0);
      psm   : std_logic_vector(5 downto 0);
      bp    : std_logic_vector(13 downto 0);
      bw    : std_logic_vector(5 downto 0);
      num   : natural;
    end record;
    constant NO_BEAT : beat_t := (false, 0, (others => '0'), (others => '0'), (others => '0'), (others => '0'),
                                  (others => '0'), (others => '0'), (others => '0'), (others => '0'), 0);
    type sched_array_t is array (0 to 63) of beat_t;

    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable ch        : character;
    variable sched     : sched_array_t := (others => NO_BEAT);
    variable cycle     : natural := 0;
    variable outstanding : natural := 0;
    variable tex0, clamp : std_logic_vector(63 downto 0);
    variable fst, fstf : integer;
    variable ua, ub, fxv, fyv : std_logic_vector(31 downto 0);
    variable xa, xb, ya, yb : integer;
    variable n_samples : natural := 0;
    variable n_gaps    : natural := 0;
    variable errors    : natural := 0;
    variable noise     : unsigned(31 downto 0) := x"1234ABCD";
    variable b         : beat_t;

    procedure fail(msg : string) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL " & msg severity error;
      end if;
      -- 10 errors are enough: stop at once (a unit that fails can produce unknown values in each clock)
      assert errors < 10 report "FAIL: 10 errors, the testbench stops" severity failure;
    end procedure;

    procedure next_noise is
    begin
      noise := noise xor shift_left(noise, 13);
      noise := noise xor shift_right(noise, 17);
      noise := noise xor shift_left(noise, 5);
    end procedure;

    -- No sample: random data and i_valid = 0
    procedure idle_inputs is
    begin
      next_noise;
      i_valid <= '0';
      i_fst   <= noise(3);
      i_fstf  <= noise(4);
      i_u     <= std_logic_vector(noise(15 downto 0));
      i_v     <= std_logic_vector(noise(31 downto 16));
      i_s     <= std_logic_vector(noise);
      i_t     <= std_logic_vector(noise(15 downto 0)) & std_logic_vector(noise(31 downto 16));
      i_tex0  <= std_logic_vector(noise) & std_logic_vector(rotate_left(noise, 7));
      i_clamp <= std_logic_vector(noise(15 downto 0)) & std_logic_vector(noise) & std_logic_vector(noise(31 downto 16));
      i_side  <= std_logic_vector(noise(23 downto 8));
    end procedure;

    -- One clock: wait for the edge, then look at the outputs.
    procedure tick is
      variable s : beat_t;
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
      s := sched(cycle mod 64);
      if s.valid then
        if o_valid /= '1' then
          fail("o_valid is 0 for a beat at cycle " & integer'image(cycle));
        else
          if unsigned(o_k) /= s.k then
            fail("cycle " & integer'image(cycle) & ": k " & integer'image(to_integer(unsigned(o_k))) & ", expected " & integer'image(s.k));
          end if;
          if unsigned(o_x) /= s.x or unsigned(o_y) /= s.y then
            fail("sample " & integer'image(s.num) & " beat " & integer'image(s.k) & ": x y " & integer'image(to_integer(unsigned(o_x))) & " " &
                 integer'image(to_integer(unsigned(o_y))) & ", expected " & integer'image(to_integer(s.x)) & " " & integer'image(to_integer(s.y)));
          end if;
          if o_fx /= s.fx or o_fy /= s.fy then
            fail("cycle " & integer'image(cycle) & " beat " & integer'image(s.k) & ": fx fy " & to_hstring(o_fx) & " " & to_hstring(o_fy) &
                 ", expected " & to_hstring(s.fx) & " " & to_hstring(s.fy));
          end if;
          if o_side /= s.side then
            fail("cycle " & integer'image(cycle) & ": side " & to_hstring(o_side) & ", expected " & to_hstring(s.side));
          end if;
          if r_ovalid /= '1' then
            fail("reference unit has no beat at cycle " & integer'image(cycle));
          elsif o_addr /= r_addr or o_nibble /= r_nibble or o_size /= r_size then
            fail("cycle " & integer'image(cycle) & " beat " & integer'image(s.k) & ": address " & to_hstring("00" & o_addr) & " nibble " & std_logic'image(o_nibble) &
                 " size " & to_hstring(o_size) & ", the reference has " & to_hstring("00" & r_addr) & " " & std_logic'image(r_nibble) & " " & to_hstring(r_size));
          end if;
          if s.k = 3 then
            outstanding := outstanding - 1;
          end if;
        end if;
        sched(cycle mod 64) := NO_BEAT;
      elsif o_valid /= '0' then
        fail("o_valid is 1 without a beat at cycle " & integer'image(cycle));
      end if;
      cycle := cycle + 1;
      idle_inputs;
      -- the reference takes the coordinates of the beat that the unit makes at the next edge
      s := sched(cycle mod 64);
      r_valid <= '1' when s.valid else '0';
      r_psm   <= s.psm;
      r_bp    <= s.bp;
      r_bw    <= s.bw;
      r_x     <= '0' & std_logic_vector(s.x);
      r_y     <= '0' & std_logic_vector(s.y);
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    idle_inputs;
    for i in 1 to 4 loop
      tick;
    end loop;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0 or l(l'left) = '#';
      read(l, ch);
      if ch = 'A' then
        hread(l, tex0); hread(l, clamp);
        read(l, fst); read(l, fstf);
        hread(l, ua); hread(l, ub);
        read(l, xa); read(l, xb); read(l, ya); read(l, yb);
        hread(l, fxv); hread(l, fyv);
        -- gap: the spacing of two samples is SPACING clocks or more
        next_noise;
        for i in 1 to SPACING - 1 + to_integer(noise(26 downto 24)) mod 6 loop
          n_gaps := n_gaps + 1;
          tick;
        end loop;
        -- the sample (cycle is the clock edge that takes it)
        i_valid <= '1';
        i_fst   <= '1' when fst = 1 else '0';
        i_fstf  <= '1' when fstf = 1 else '0';
        if fst = 1 and fstf = 0 then
          i_u <= ua(15 downto 0);
          i_v <= ub(15 downto 0);
        else
          i_s <= ua;
          i_t <= ub;
        end if;
        i_tex0  <= tex0;
        i_clamp <= clamp;
        i_side  <= std_logic_vector(to_unsigned(n_samples mod 65536, SIDE_W));
        for k in 0 to 3 loop
          b.valid := true;
          b.k     := k;
          if k mod 2 = 0 then b.x := to_unsigned(xa, 10); else b.x := to_unsigned(xb, 10); end if;
          if k < 2 then b.y := to_unsigned(ya, 10); else b.y := to_unsigned(yb, 10); end if;
          b.fx    := fxv;
          b.fy    := fyv;
          b.side  := std_logic_vector(to_unsigned(n_samples mod 65536, SIDE_W));
          b.psm   := tex0(25 downto 20);
          b.bp    := tex0(13 downto 0);
          b.bw    := tex0(19 downto 14);
          b.num   := n_samples;
          sched((cycle + LATENCY - 1 + k) mod 64) := b;
        end loop;
        outstanding := outstanding + 1;
        n_samples := n_samples + 1;
        tick;
      else
        fail("unknown line");
      end if;
    end loop;
    -- the beats of the last samples (a unit that never gives them: the testbench stops after 500 clocks)
    for i in 1 to 500 loop
      exit when outstanding = 0;
      tick;
    end loop;
    if outstanding > 0 then
      fail(integer'image(outstanding) & " samples without the last beat");
    end if;
    for i in 1 to 10 loop
      tick;
    end loop;
    file_close(f);
    report integer'image(n_samples) & " samples, " & integer'image(n_gaps) & " gap clocks, " & integer'image(errors) & " errors";
    assert n_samples > 0 report "the vector file has no samples" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "PASS gs_texlin_addr";
    finish;
  end process stimulus;

end architecture sim;
