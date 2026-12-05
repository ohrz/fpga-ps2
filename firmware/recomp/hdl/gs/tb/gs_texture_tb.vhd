-------------------------------------------------------------------------------
-- Title      : Testbench of gs_texture with vectors of the CPU GS (PLAN M5)
-- File       : gs_texture_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, from texture_vectors.cpp). Lines that start
-- with # are comments. Other lines:
--   M seed               new memory image. The testbench waits until the unit is empty.
--   W reg value load     register write. The testbench waits for o_ready, then it sends the
--                        write in one clock. For TEX0 and TEX2 the testbench checks the
--                        load decision of gs_clut (o_dec_load of the unit) against the
--                        value "load" of the CPU GS.
--   S ctx fst A B r g b a exp
--                        sample. The testbench waits for o_ready, then it sends the sample.
--                        fst = 2: FST with the floats s and t (A and B), i_fstf = 1 (bilinear samples).
-- Bilinear filter (generic LINEAR = true): the testbench keeps TEX1 bit 5 (MMAG) of both contexts from the writes of
-- the registers 14 and 15. A sample of a context with MMAG = 1 is a bilinear sample. It has the latency
-- MEM_LATENCY + 82. If the filter mode of a sample is not the mode of the sample before, the testbench waits
-- until the unit has no sample in the pipeline (rule of gs_texture). A vector file with a bilinear sample needs
-- LINEAR = true.
-- Memory model: the word is mem_word(address, seed) MEM_LATENCY clocks after o_mem_addr.
-- The function is the same as mem_word in texture_vectors.cpp. The word is 'X' if the unit
-- does not read, so the unit cannot use data of a clock without a read.
-- Gaps: a random gap of 0 to 3 clocks before each line, with random data and i_valid = 0.
-- Test of o_ready: while o_ready = 0 the testbench sends random samples (i_valid = 1) and
-- random register writes in half of the clocks. The unit must ignore them.
-- Checks: o_valid and the RGBA value of each sample after the fixed latency
-- MEM_LATENCY + 7 clocks (nearest filter, bilinear filter: MEM_LATENCY + 82), o_valid = 0 for all other
-- clocks, o_conflict = 0, o_mix = 0, the load decisions, a timeout of o_ready.
-- Rate test (LINEAR, after the last line, if a context has MMAG = 1): 6 bilinear samples, one in 4 clocks (o_ready
-- is 0 for 3 clocks after each sample, then 1). The testbench does not compare the results of these samples.
-- Reset test (LINEAR, after the last line, if a context has MMAG = 1): the testbench sends a bilinear sample,
-- 5 clocks (the first time) or 25 clocks (the second time) later it asserts rst for 2 clocks, then it checks
-- that o_ready is 0 for 20 clocks, that no result comes out (o_valid = 0 for 250 clocks) and that o_ready returns to 1. The simulation stops with a failure if one check fails
-- or if the file has no samples.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity gs_texture_tb is
  generic (
    VECTORS     : string  := "texture_vectors.txt";
    MEM_LATENCY : positive := 2;
    LINEAR      : boolean  := false     -- the DUT has the bilinear filter
  );
end entity gs_texture_tb;

architecture sim of gs_texture_tb is

  constant DELAY   : natural := MEM_LATENCY + 7;      -- latency of the unit in clocks (nearest filter)
  constant DELAY_L : natural := MEM_LATENCY + 82;     -- latency of the bilinear filter

  signal clk        : std_logic := '0';
  signal rst        : std_logic := '1';
  signal i_reg_we   : std_logic := '0';
  signal i_reg_addr : std_logic_vector(7 downto 0) := (others => '0');
  signal i_reg_data : std_logic_vector(63 downto 0) := (others => '0');
  signal o_ready    : std_logic;
  signal i_valid    : std_logic := '0';
  signal i_ctx      : std_logic := '0';
  signal i_fst      : std_logic := '0';
  signal i_fstf     : std_logic := '0';
  signal i_u        : std_logic_vector(15 downto 0) := (others => '0');
  signal i_v        : std_logic_vector(15 downto 0) := (others => '0');
  signal i_s        : std_logic_vector(31 downto 0) := (others => '0');
  signal i_t        : std_logic_vector(31 downto 0) := (others => '0');
  signal i_r        : std_logic_vector(7 downto 0) := (others => '0');
  signal i_g        : std_logic_vector(7 downto 0) := (others => '0');
  signal i_b        : std_logic_vector(7 downto 0) := (others => '0');
  signal i_a        : std_logic_vector(7 downto 0) := (others => '0');
  signal o_valid    : std_logic;
  signal o_r        : std_logic_vector(7 downto 0);
  signal o_g        : std_logic_vector(7 downto 0);
  signal o_b        : std_logic_vector(7 downto 0);
  signal o_a        : std_logic_vector(7 downto 0);
  signal o_mem_valid : std_logic;
  signal o_mem_addr : std_logic_vector(19 downto 0);
  signal i_mem_data : std_logic_vector(31 downto 0) := (others => 'X');
  signal o_conflict : std_logic;

  signal mem_seed   : unsigned(31 downto 0) := (others => '0');
  type pipe_t is array (1 to MEM_LATENCY) of std_logic_vector(31 downto 0);
  signal mem_pipe   : pipe_t := (others => (others => 'X'));

  signal dec_valid  : std_logic;
  signal dec_load   : std_logic;
  signal o_mix      : std_logic;

  -- Memory word: the same function as mem_word in texture_vectors.cpp
  function mem_word(wa : unsigned(19 downto 0); seed : unsigned(31 downto 0)) return std_logic_vector is
    constant K1 : unsigned(31 downto 0) := x"9E3779B1";
    constant K2 : unsigned(31 downto 0) := x"85EBCA77";
    constant K3 : unsigned(31 downto 0) := x"2C1B3C6D";
    constant K4 : unsigned(31 downto 0) := x"297A2D39";
    variable h : unsigned(31 downto 0);
    variable p : unsigned(63 downto 0);
  begin
    p := resize(wa, 32) * K1;
    h := p(31 downto 0);
    p := seed * K2;
    h := h + p(31 downto 0);
    h := h xor shift_right(h, 15);
    p := h * K3;
    h := p(31 downto 0);
    h := h xor shift_right(h, 13);
    p := h * K4;
    h := p(31 downto 0);
    h := h xor shift_right(h, 16);
    case seed(31 downto 30) is
      when "01"   => return std_logic_vector(h and rotate_left(h, 5) and rotate_left(h, 11));
      when "10"   => return std_logic_vector(h or rotate_left(h, 3) or rotate_left(h, 9));
      when others => return std_logic_vector(h);
    end case;
  end function;

begin

  clk <= not clk after 5 ns;

  dut : entity work.gs_texture
    generic map (
      MEM_LATENCY => MEM_LATENCY,
      LINEAR      => LINEAR
    )
    port map (
      clk         => clk,
      rst         => rst,
      i_reg_we    => i_reg_we,
      i_reg_addr  => i_reg_addr,
      i_reg_data  => i_reg_data,
      o_ready     => o_ready,
      i_valid     => i_valid,
      i_ctx       => i_ctx,
      i_fst       => i_fst,
      i_fstf      => i_fstf,
      i_u         => i_u,
      i_v         => i_v,
      i_s         => i_s,
      i_t         => i_t,
      i_r         => i_r,
      i_g         => i_g,
      i_b         => i_b,
      i_a         => i_a,
      o_valid     => o_valid,
      o_r         => o_r,
      o_g         => o_g,
      o_b         => o_b,
      o_a         => o_a,
      o_mem_valid => o_mem_valid,
      o_mem_addr  => o_mem_addr,
      i_mem_data  => i_mem_data,
      o_conflict  => o_conflict,
      o_dec_valid => dec_valid,
      o_dec_load  => dec_load,
      o_mix       => o_mix
    );

  -- Memory model: the word comes MEM_LATENCY clocks after the address
  mem_model : process (clk)
  begin
    if rising_edge(clk) then
      if o_mem_valid = '1' and not is_x(o_mem_addr) then
        mem_pipe(1) <= mem_word(unsigned(o_mem_addr), mem_seed);
      else
        mem_pipe(1) <= (others => 'X');
      end if;
      for i in 2 to MEM_LATENCY loop
        mem_pipe(i) <= mem_pipe(i - 1);
      end loop;
    end if;
  end process;
  i_mem_data <= mem_pipe(MEM_LATENCY);

  stimulus : process
    type sched_t is record
      valid : boolean;
      rgba  : std_logic_vector(31 downto 0);
      skip  : boolean;                       -- a result without an expected value (rate test)
    end record;
    type sched_array_t is array (0 to 255) of sched_t;
    type load_array_t is array (0 to 63) of std_logic;

    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable ch        : character;
    variable sched     : sched_array_t := (others => (false, (others => '0'), false));
    variable loads_q   : load_array_t := (others => '0');
    variable lq_head   : natural := 0;
    variable lq_tail   : natural := 0;
    variable cycle     : natural := 0;
    variable outstanding : natural := 0;
    variable reg_v     : std_logic_vector(7 downto 0);
    variable val64     : std_logic_vector(63 downto 0);
    variable seed32    : std_logic_vector(31 downto 0);
    variable ld, ctx, fst, r, g, b, a : integer;
    variable tex1_lin  : std_logic_vector(1 downto 0) := "00";      -- MMAG of the contexts
    variable last_lin  : std_logic := '0';                          -- filter mode of the last sample
    variable cur_lin   : std_logic;
    variable n_lin     : natural := 0;
    variable n_fstf    : natural := 0;
    variable n_drain   : natural := 0;
    variable dly       : natural;
    variable n_resets  : natural := 0;
    variable n_rate    : natural := 0;
    variable rctx      : natural range 0 to 1;
    variable ua, ub, expd : std_logic_vector(31 downto 0);
    variable n_samples : natural := 0;
    variable n_writes  : natural := 0;
    variable n_tex_wr  : natural := 0;
    variable n_loads   : natural := 0;
    variable n_images  : natural := 0;
    variable n_wait    : natural := 0;
    variable n_junk    : natural := 0;
    variable n_gaps    : natural := 0;
    variable errors    : natural := 0;
    variable noise     : unsigned(31 downto 0) := x"1234ABCD";
    variable got       : std_logic_vector(31 downto 0);
    variable waited    : natural;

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

    -- No transfer: random data and i_valid = 0, i_reg_we = 0
    procedure idle_inputs is
    begin
      next_noise;
      i_valid    <= '0';
      i_reg_we   <= '0';
      i_reg_addr <= std_logic_vector(noise(7 downto 0));
      i_reg_data <= std_logic_vector(noise) & std_logic_vector(noise(15 downto 0)) & std_logic_vector(noise(31 downto 16));
      i_ctx      <= noise(9);
      i_fst      <= noise(10);
      i_fstf     <= noise(11);
      i_u        <= std_logic_vector(noise(15 downto 0));
      i_v        <= std_logic_vector(noise(31 downto 16));
      i_s        <= std_logic_vector(noise);
      i_t        <= std_logic_vector(noise(15 downto 0)) & std_logic_vector(noise(31 downto 16));
      i_r        <= std_logic_vector(noise(7 downto 0));
      i_g        <= std_logic_vector(noise(15 downto 8));
      i_b        <= std_logic_vector(noise(23 downto 16));
      i_a        <= std_logic_vector(noise(31 downto 24));
    end procedure;

    -- One clock: wait for the edge, then look at the outputs. The inputs that the testbench sets
    -- after this procedure go into the unit at the next edge.
    procedure tick is
      variable lat : natural;
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
      if o_conflict /= '0' then
        fail("o_conflict is not 0 at cycle " & integer'image(cycle));
      end if;
      if o_mix /= '0' then
        fail("o_mix is not 0 at cycle " & integer'image(cycle));
      end if;
      if sched(cycle mod 256).valid then
        got := o_a & o_b & o_g & o_r;
        if o_valid /= '1' then
          fail("o_valid is 0 for a sample at cycle " & integer'image(cycle));
        elsif not sched(cycle mod 256).skip and got /= sched(cycle mod 256).rgba then
          fail("sample " & integer'image(n_samples) & ": RGBA " & to_hstring(got) & ", expected " & to_hstring(sched(cycle mod 256).rgba));
        end if;
        sched(cycle mod 256).valid := false;
        outstanding := outstanding - 1;
      elsif o_valid /= '0' then
        fail("o_valid is 1 without a sample at cycle " & integer'image(cycle));
      end if;
      if dec_valid = '1' then
        if lq_head = lq_tail then
          fail("load decision without a TEX0 or TEX2 write");
        else
          if dec_load /= loads_q(lq_head mod 64) then
            fail("load decision " & std_logic'image(dec_load) & ", the CPU GS has " & std_logic'image(loads_q(lq_head mod 64)));
          end if;
          if dec_load = '1' then
            n_loads := n_loads + 1;
          end if;
          lq_head := lq_head + 1;
        end if;
      end if;
      cycle := cycle + 1;
      idle_inputs;
    end procedure;

    -- Wait until o_ready = 1. In half of the clocks the testbench sends junk. The unit must ignore it.
    procedure wait_ready is
    begin
      waited := 0;
      while o_ready /= '1' loop
        n_wait := n_wait + 1;
        waited := waited + 1;
        if waited > 3000 then
          fail("o_ready stays 0");
          exit;
        end if;
        next_noise;
        if noise(20) = '1' then
          n_junk := n_junk + 1;
          if noise(21) = '1' then
            i_valid <= '1';
          else
            i_reg_we <= '1';
            case noise(24 downto 22) is
              when "000"  => i_reg_addr <= x"06";
              when "001"  => i_reg_addr <= x"07";
              when "010"  => i_reg_addr <= x"16";
              when "011"  => i_reg_addr <= x"17";
              when "100"  => i_reg_addr <= x"08";
              when "101"  => i_reg_addr <= x"1C";
              when "110"  => i_reg_addr <= x"3B";
              when others => i_reg_addr <= x"09";
            end case;
            -- the junk can also be a TEX1 write: the unit must not take it
            if noise(25) = '1' then
              if noise(26) = '1' then
                i_reg_addr <= x"14";
              else
                i_reg_addr <= x"15";
              end if;
            end if;
          end if;
        end if;
        tick;
      end loop;
    end procedure;

    -- Wait until all samples have left the unit (a unit that never gives a result: the testbench stops after 3000 clocks)
    procedure drain is
    begin
      for i in 1 to 3000 loop
        exit when outstanding = 0;
        tick;
      end loop;
      if outstanding > 0 then
        fail(integer'image(outstanding) & " results never came");
        outstanding := 0;
      end if;
    end procedure;

    -- The gap before a line: 0 to 3 clocks of no transfer
    procedure gap is
      variable n : natural;
    begin
      next_noise;
      n := to_integer(noise(27 downto 26));
      for i in 1 to n loop
        n_gaps := n_gaps + 1;
        tick;
      end loop;
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    idle_inputs;
    for i in 1 to 4 loop
      tick;
    end loop;
    rst <= '0';
    tick;
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0 or l(l'left) = '#';
      read(l, ch);
      if ch = 'M' then
        hread(l, seed32);
        -- drain: no sample in the unit, ready
        wait_ready;
        drain;
        for i in 1 to DELAY_L + 2 loop
          tick;
        end loop;
        mem_seed <= unsigned(seed32);
        n_images := n_images + 1;
        tick;
      elsif ch = 'W' then
        hread(l, reg_v);
        hread(l, val64);
        read(l, ld);
        gap;
        wait_ready;
        i_reg_we   <= '1';
        i_reg_addr <= reg_v;
        i_reg_data <= val64;
        if reg_v = x"06" or reg_v = x"07" or reg_v = x"16" or reg_v = x"17" then
          loads_q(lq_tail mod 64) := '1' when ld = 1 else '0';
          lq_tail := lq_tail + 1;
          n_tex_wr := n_tex_wr + 1;
        end if;
        if reg_v = x"14" or reg_v = x"15" then
          tex1_lin(to_integer(unsigned(reg_v(0 downto 0)))) := val64(5);
          if val64(5) = '1' and not LINEAR then
            fail("the vector file has a bilinear context, set LINEAR");
          end if;
        end if;
        n_writes := n_writes + 1;
        tick;
      elsif ch = 'S' then
        read(l, ctx); read(l, fst);
        hread(l, ua); hread(l, ub);
        read(l, r); read(l, g); read(l, b); read(l, a);
        hread(l, expd);
        gap;
        wait_ready;
        -- filter mode of the sample. A change of the mode waits until the unit is empty.
        cur_lin := tex1_lin(ctx);
        if cur_lin /= last_lin then
          n_drain := n_drain + 1;
          drain;
          for i in 1 to 6 loop
            tick;
          end loop;
          wait_ready;
        end if;
        last_lin := cur_lin;
        i_valid <= '1';
        i_ctx   <= '1' when ctx = 1 else '0';
        i_fst   <= '1' when fst >= 1 else '0';
        i_fstf  <= '1' when fst = 2 else '0';
        if fst = 1 then
          i_u <= ua(15 downto 0);
          i_v <= ub(15 downto 0);
        else
          i_s <= ua;
          i_t <= ub;
        end if;
        i_r <= std_logic_vector(to_unsigned(r, 8));
        i_g <= std_logic_vector(to_unsigned(g, 8));
        i_b <= std_logic_vector(to_unsigned(b, 8));
        i_a <= std_logic_vector(to_unsigned(a, 8));
        dly := DELAY_L when cur_lin = '1' else DELAY;
        if cur_lin = '1' then
          n_lin := n_lin + 1;
        end if;
        if fst = 2 then
          n_fstf := n_fstf + 1;
        end if;
        sched((cycle + dly - 1) mod 256) := (true, expd, false);   -- cycle is the edge that takes the sample
        outstanding := outstanding + 1;
        n_samples := n_samples + 1;
        tick;
      else
        fail("unknown line");
      end if;
    end loop;
    wait_ready;
    for i in 1 to DELAY_L + 40 loop
      tick;
    end loop;
    -- Rate test of the bilinear way: samples that follow each other are 4 clocks apart (o_ready is 0 for 3 clocks).
    -- The results of these samples are not compared.
    if LINEAR and tex1_lin /= "00" then
      rctx := 1 when tex1_lin(1) = '1' else 0;
      if last_lin /= '1' then
        drain;
        for i in 1 to 6 loop
          tick;
        end loop;
      end if;
      wait_ready;
      for k in 1 to 6 loop
        if o_ready /= '1' then
          fail("o_ready is 0 four clocks after a bilinear sample");
        end if;
        i_valid <= '1';
        i_ctx   <= '1' when rctx = 1 else '0';
        i_fst   <= '0';
        i_fstf  <= '0';
        i_s     <= x"3F000000";
        i_t     <= x"3E800000";
        sched((cycle + DELAY_L - 1) mod 256) := (true, x"00000000", true);
        outstanding := outstanding + 1;
        n_rate := n_rate + 1;
        tick;                                -- the unit takes the sample at this clock edge
        for i in 1 to 3 loop
          if o_ready /= '0' then
            fail("o_ready is 1 less than 4 clocks after a bilinear sample");
          end if;
          tick;
        end loop;
      end loop;
      drain;
      last_lin := '1';
    end if;
    -- Reset test of the bilinear way
    if LINEAR and tex1_lin /= "00" then
      for rt in 1 to 2 loop
        rctx := 1 when tex1_lin(1) = '1' else 0;
        if last_lin /= '1' then
          drain;
          for i in 1 to 6 loop
            tick;
          end loop;
        end if;
        wait_ready;
        -- the reset of the previous round cleared TEX1
        i_reg_we   <= '1';
        i_reg_addr <= std_logic_vector(to_unsigned(16#14# + rctx, 8));
        i_reg_data <= x"0000000000000020";
        tick;
        wait_ready;
        i_valid <= '1';
        i_ctx   <= '1' when rctx = 1 else '0';
        i_fst   <= '0';
        i_fstf  <= '0';
        i_s     <= x"3F000000";
        i_t     <= x"3F000000";
        tick;                                -- the unit takes the sample, no result is expected
        for i in 1 to rt * 20 - 15 loop
          tick;
        end loop;
        rst <= '1';
        tick;
        tick;
        rst <= '0';
        n_resets := n_resets + 1;
        -- the unit waits after a reset: o_ready is 0
        for i in 1 to 20 loop
          tick;
          if o_ready /= '0' then
            fail("o_ready is 1 in the wait after a reset");
          end if;
        end loop;
        for i in 1 to MEM_LATENCY + 230 loop
          tick;
        end loop;
        wait_ready;
        last_lin := '1';
      end loop;
    end if;
    file_close(f);
    if lq_head /= lq_tail then
      fail("a load decision is missing");
    end if;
    report integer'image(n_samples) & " samples, " & integer'image(n_loads) & " CLUT loads, " & integer'image(n_tex_wr) & " TEX0/TEX2 writes, "
           & integer'image(n_writes) & " writes, " & integer'image(n_images) & " memory images, " & integer'image(n_wait) & " clocks of wait, "
           & integer'image(n_junk) & " junk transfers while not ready, " & integer'image(n_gaps) & " gap clocks, "
           & integer'image(n_lin) & " bilinear samples (" & integer'image(n_fstf) & " with floats s and t), " & integer'image(n_drain) & " filter mode changes, "
           & integer'image(n_rate) & " samples of the rate test, "
           & integer'image(n_resets) & " resets with a sample in the pipeline, " & integer'image(errors) & " errors";
    assert n_samples > 0 report "the vector file has no samples" severity failure;
    assert errors = 0 report "FAIL: " & integer'image(errors) & " errors" severity failure;
    report "PASS gs_texture";
    finish;
  end process stimulus;

end architecture sim;
