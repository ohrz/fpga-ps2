-------------------------------------------------------------------------------
-- Title      : Testbench of gs_tex with vectors of the CPU GS (PLAN M5)
-- File       : gs_tex_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file (generic VECTORS, one line for each vector, from
-- tex_vectors.cpp): psm tbp tbw tw th wms wmt minu maxu minv maxv fst A B x y addr
-- nibble. A and B have 8 hex digits: U and V (fst = 1) or the bits of S/Q and T/Q
-- (fst = 0). The testbench builds TEX0 and CLAMP from the fields.
-- It sends one vector in each clock. Each fifth clock has no vector: i_valid is 0 and
-- the inputs have other values. The outputs are compared after LATENCY clocks.
-- o_valid must be 0 for the clocks without a vector. The testbench counts the errors.
-- The simulation stops with a failure if one vector is wrong or if the file has no vector.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity gs_tex_tb is
  generic (
    VECTORS : string := "tex_vectors.txt"
  );
end entity gs_tex_tb;

architecture sim of gs_tex_tb is

  constant LATENCY : natural := 3;   -- clocks from the input to the output of gs_tex

  signal clk      : std_logic := '0';
  signal i_valid  : std_logic := '0';
  signal i_fst    : std_logic := '0';
  signal i_u      : std_logic_vector(15 downto 0) := (others => '0');
  signal i_v      : std_logic_vector(15 downto 0) := (others => '0');
  signal i_s      : std_logic_vector(31 downto 0) := (others => '0');
  signal i_t      : std_logic_vector(31 downto 0) := (others => '0');
  signal i_tex0   : std_logic_vector(63 downto 0) := (others => '0');
  signal i_clamp  : std_logic_vector(63 downto 0) := (others => '0');
  signal o_valid  : std_logic;
  signal o_x      : std_logic_vector(9 downto 0);
  signal o_y      : std_logic_vector(9 downto 0);
  signal o_addr   : std_logic_vector(21 downto 0);
  signal o_nibble : std_logic;
  signal o_size   : std_logic_vector(1 downto 0);

  type expect_t is record
    valid  : boolean;
    x, y   : integer;
    addr   : integer;
    nibble : integer;
    psm    : integer;
    line   : integer;
  end record;
  type expect_array_t is array (0 to 3) of expect_t;

begin

  dut : entity work.gs_tex
    port map (
      clk      => clk,
      i_valid  => i_valid,
      i_fst    => i_fst,
      i_u      => i_u,
      i_v      => i_v,
      i_s      => i_s,
      i_t      => i_t,
      i_tex0   => i_tex0,
      i_clamp  => i_clamp,
      o_valid  => o_valid,
      o_x      => o_x,
      o_y      => o_y,
      o_addr   => o_addr,
      o_nibble => o_nibble,
      o_size   => o_size
    );

  stimulus : process
    file f             : text;
    variable status    : file_open_status;
    variable l         : line;
    variable psm, tbp, tbw, tw, th, wms, wmt, minu, maxu, minv, maxv, fst : integer;
    variable a, b      : std_logic_vector(31 downto 0);
    variable x, y, addr, nibble : integer;
    variable expected  : expect_array_t;
    variable slot      : natural;
    variable k         : natural := 0;       -- clock number
    variable lines     : natural := 0;       -- vectors sent
    variable count     : natural := 0;       -- vectors checked
    variable errors    : natural := 0;
    variable idle      : natural := 0;       -- clocks without a vector at the end
    variable noise     : unsigned(31 downto 0) := x"1234ABCD";
    variable have      : boolean;

    procedure fail(what : string; e : expect_t) is
    begin
      errors := errors + 1;
      if errors <= 10 then
        report "FAIL vector " & integer'image(e.line) & " psm " & integer'image(e.psm) & ": " & what
          & " x " & integer'image(to_integer(unsigned(o_x))) & " y " & integer'image(to_integer(unsigned(o_y)))
          & " addr " & integer'image(to_integer(unsigned(o_addr))) & " nibble " & std_logic'image(o_nibble)
          & ", expected x " & integer'image(e.x) & " y " & integer'image(e.y)
          & " addr " & integer'image(e.addr) & " nibble " & integer'image(e.nibble) severity error;
      end if;
    end procedure;

    procedure check(e : expect_t) is
    begin
      if e.valid then
        if o_valid /= '1' then
          fail("o_valid is not 1", e);
        elsif is_x(o_x) or is_x(o_y) or is_x(o_addr) or is_x(o_nibble) then
          fail("unknown output", e);
        elsif to_integer(unsigned(o_x)) /= e.x or to_integer(unsigned(o_y)) /= e.y
          or to_integer(unsigned(o_addr)) /= e.addr or (o_nibble = '1') /= (e.nibble = 1) then
          fail("wrong output", e);
        end if;
        count := count + 1;
      elsif o_valid /= '0' then
        fail("o_valid is not 0 in a clock without a vector", e);
      end if;
    end procedure;

    -- other values for the clocks without a vector
    procedure next_noise is
    begin
      noise := noise xor shift_left(noise, 13);   -- xorshift32
      noise := noise xor shift_right(noise, 17);
      noise := noise xor shift_left(noise, 5);
    end procedure;

  begin
    file_open(status, f, VECTORS, read_mode);
    assert status = open_ok report "cannot open " & VECTORS severity failure;
    for n in expected'range loop
      expected(n) := (valid => false, x => 0, y => 0, addr => 0, nibble => 0, psm => 0, line => 0);
    end loop;

    loop
      slot := k mod 4;
      have := (not endfile(f)) and (k mod 5 /= 3);
      if have then
        readline(f, l);
        read(l, psm); read(l, tbp); read(l, tbw); read(l, tw); read(l, th);
        read(l, wms); read(l, wmt); read(l, minu); read(l, maxu); read(l, minv); read(l, maxv); read(l, fst);
        hread(l, a); hread(l, b);
        read(l, x); read(l, y); read(l, addr); read(l, nibble);
        lines := lines + 1;
        i_valid <= '1';
        i_fst   <= '1' when fst = 1 else '0';
        if fst = 1 then
          i_u <= a(15 downto 0);
          i_v <= b(15 downto 0);
          i_s <= std_logic_vector(noise);
          next_noise;
          i_t <= std_logic_vector(noise);
        else
          i_s <= a;
          i_t <= b;
          i_u <= std_logic_vector(noise(15 downto 0));
          next_noise;
          i_v <= std_logic_vector(noise(31 downto 16));
        end if;
        i_tex0  <= (others => '0');
        i_tex0(13 downto 0)  <= std_logic_vector(to_unsigned(tbp, 14));
        i_tex0(19 downto 14) <= std_logic_vector(to_unsigned(tbw, 6));
        i_tex0(25 downto 20) <= std_logic_vector(to_unsigned(psm, 6));
        i_tex0(29 downto 26) <= std_logic_vector(to_unsigned(tw, 4));
        i_tex0(33 downto 30) <= std_logic_vector(to_unsigned(th, 4));
        i_tex0(63 downto 34) <= std_logic_vector(noise(29 downto 0));   -- the other fields have no effect
        i_clamp <= (others => '0');
        i_clamp(1 downto 0)   <= std_logic_vector(to_unsigned(wms, 2));
        i_clamp(3 downto 2)   <= std_logic_vector(to_unsigned(wmt, 2));
        i_clamp(13 downto 4)  <= std_logic_vector(to_unsigned(minu, 10));
        i_clamp(23 downto 14) <= std_logic_vector(to_unsigned(maxu, 10));
        i_clamp(33 downto 24) <= std_logic_vector(to_unsigned(minv, 10));
        i_clamp(43 downto 34) <= std_logic_vector(to_unsigned(maxv, 10));
        i_clamp(63 downto 44) <= std_logic_vector(noise(19 downto 0));
        expected(slot) := (valid => true, x => x, y => y, addr => addr, nibble => nibble, psm => psm, line => lines);
      else
        next_noise;
        i_valid <= '0';
        i_fst   <= noise(0);
        i_u     <= std_logic_vector(noise(15 downto 0));
        i_v     <= std_logic_vector(noise(31 downto 16));
        next_noise;
        i_s     <= std_logic_vector(noise);
        next_noise;
        i_t     <= std_logic_vector(noise);
        next_noise;
        i_tex0  <= std_logic_vector(noise) & std_logic_vector(noise xor x"A5A5A5A5");
        next_noise;
        i_clamp <= std_logic_vector(noise) & std_logic_vector(noise xor x"5A5A5A5A");
        expected(slot) := (valid => false, x => 0, y => 0, addr => 0, nibble => 0, psm => 0, line => 0);
        if endfile(f) then
          idle := idle + 1;
        end if;
      end if;
      clk <= '1'; wait for 5 ns;
      clk <= '0'; wait for 5 ns;
      -- the output of the input of clock k - (LATENCY - 1) is now in the register
      if k >= LATENCY - 1 then
        check(expected((k - (LATENCY - 1)) mod 4));
      end if;
      k := k + 1;
      exit when endfile(f) and idle > LATENCY;
    end loop;
    file_close(f);
    report "gs_tex_tb: " & integer'image(lines) & " vectors, " & integer'image(count) & " checked, "
      & integer'image(errors) & " errors" severity note;
    assert lines > 0 report "no vectors in " & VECTORS severity failure;
    assert count = lines report "gs_tex_tb: some vectors were not checked" severity failure;
    assert errors = 0 report "gs_tex_tb FAIL" severity failure;
    report "gs_tex_tb PASS" severity note;
    wait;
  end process;

end architecture sim;
