-------------------------------------------------------------------------------
-- Title      : Testbench of vu_fmac with vectors of the runtime VU rules
-- File       : vu_fmac_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Reads the vector file of vu_fmac_vectors.cpp (generic VECTORS). The testbench gives one
-- operation in each clock when the random gate allows it (GAP_PCT percent of the clocks are
-- empty). The checker reads the same file a second time and takes the next line for each
-- o_valid (the unit keeps the order). EXACT selects the
-- expected column (false: host rules of vuops, true: rules of ps2::fp).
-- Checks: each result, its MAC flags, the number of results, no o_valid without an operation.
-- NEG = true changes bit 0 of the expected result of the first operation (negative control).
-- EMAC = true (K281, LEAN): o_emac with o_emac_ok = 1 must be equal to the expected MAC flags of the next result. At
-- least one operation must have early flags. ENEG = true changes bit 0 of the first early flags (negative control).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity vu_fmac_tb is
  generic (
    VECTORS : string := "vu_fmac_vectors.txt";
    EXACT   : boolean := false;
    FAST    : boolean := false;
    LEAN    : boolean := false;
    LAT4    : boolean := false;        -- LEAN with 4 clocks (K243)
    GAP_PCT : natural := 20;
    NEG     : boolean := false;
    EMAC    : boolean := false;
    ENEG    : boolean := false
  );
end entity vu_fmac_tb;

architecture sim of vu_fmac_tb is
  signal clk : std_logic := '0';
  signal iv, ov : std_logic := '0';
  signal op : std_logic_vector(2 downto 0) := (others => '0');
  signal dest : std_logic_vector(3 downto 0) := (others => '0');
  signal fs, ft, acc, old, res : std_logic_vector(127 downto 0) := (others => '0');
  signal mac : std_logic_vector(15 downto 0);
  signal e_ok : std_logic;
  signal e_mac : std_logic_vector(15 downto 0);

  signal eof : boolean := false;
  signal acc_s, acc_f, acc_1, acc_2, acc_3, acc_4, acc_r : std_logic_vector(127 downto 0) := (others => '0');
  signal nops : natural := 0;
begin
  clk <= not clk after 2.5 ns;
  -- LEAN: the unit reads ACC VU_LEAN_ACC (4) clocks after the operands
  acc_1 <= acc when rising_edge(clk); acc_2 <= acc_1 when rising_edge(clk); acc_3 <= acc_2 when rising_edge(clk);
  acc_4 <= acc_3 when rising_edge(clk);
  acc_s <= acc_4 when LEAN else acc;
  -- i_acc_rf: the register file has only fixed values of ACC (results of vu_fmac). LEAN reads it in stage A1,
  -- one clock before i_acc (VU_LEAN_ACC - 1 = 3 clocks after the operands). LAT4: one clock earlier
  acc_r <= acc_2 when LAT4 else acc_3;
  g_fix : for l in 0 to 3 generate
    acc_f(32 * l + 31 downto 32 * l) <= acc_r(32 * l + 31) & "000" & x"0000000" when acc_r(32 * l + 30 downto 32 * l + 23) = x"00" else
                                        acc_r(32 * l + 31) & "111" & x"F7FFFFF" when acc_r(32 * l + 30 downto 32 * l + 23) = x"FF" else
                                        acc_r(32 * l + 31 downto 32 * l);
  end generate;

  dut : entity work.vu_fmac
    generic map (FAST => FAST, EXACT => EXACT, LEAN => LEAN, LAT4 => LAT4, EMAC => EMAC)
    port map (clk => clk, i_valid => iv, i_op => op, i_dest => dest, i_fs => fs, i_ft => ft,
              i_acc => acc_s, i_acc_rf => acc_f, i_old => old, o_valid => ov, o_res => res, o_mac => mac,
              o_emac_ok => e_ok, o_emac => e_mac);

  p_in : process
    file f : text;
    variable st : file_open_status;
    variable l : line;
    variable tag : character;
    variable o : integer;
    variable d : std_logic_vector(3 downto 0);
    variable a, b, c, e, hr, xr : std_logic_vector(127 downto 0);
    variable hm, xm : std_logic_vector(15 downto 0);
    variable s : unsigned(31 downto 0) := x"2545F491";
    variable n : natural := 0;
  begin
    file_open(st, f, VECTORS, read_mode);
    assert st = open_ok report "cannot open " & VECTORS severity failure;
    wait until rising_edge(clk);
    while not endfile(f) loop
      readline(f, l);
      next when l'length = 0;
      read(l, tag); read(l, o); hread(l, d);
      hread(l, a); hread(l, b); hread(l, c); hread(l, e);
      hread(l, hr); hread(l, hm); hread(l, xr); hread(l, xm);
      loop
        s := s xor shift_left(s, 13); s := s xor shift_right(s, 17); s := s xor shift_left(s, 5);
        exit when to_integer(s(15 downto 0)) mod 100 >= GAP_PCT;
        iv <= '0';
        wait until rising_edge(clk);
      end loop;
      n := n + 1;
      nops <= n;
      iv <= '1'; op <= std_logic_vector(to_unsigned(o, 3)); dest <= d;
      fs <= a; ft <= b; acc <= c; old <= e;
      wait until rising_edge(clk);
    end loop;
    iv <= '0';
    for k in 0 to 40 loop wait until rising_edge(clk); end loop;
    eof <= true;
    wait;
  end process p_in;

  p_chk : process
    file f : text;
    variable st : file_open_status;
    variable l : line;
    variable tag : character;
    variable o : integer;
    variable d : std_logic_vector(3 downto 0);
    variable a, hr, xr, r : std_logic_vector(127 downto 0);
    variable hm, xm, m : std_logic_vector(15 downto 0);
    variable errors, results, early : natural := 0;
    variable p_ok : std_logic := '0';
    variable p_mac : std_logic_vector(15 downto 0);
  begin
    file_open(st, f, VECTORS, read_mode);
    loop
      wait until rising_edge(clk);
      if p_ok = '1' and ov = '0' then
        errors := errors + 1;
        report "o_emac_ok without a result in the next clock" severity error;
      end if;
      if ov = '1' then
        if endfile(f) then
          errors := errors + 1;
          report "o_valid without an operation" severity error;
        else
          loop
            readline(f, l);
            exit when l'length > 0;
          end loop;
          read(l, tag); read(l, o); hread(l, d);
          hread(l, a); hread(l, a); hread(l, a); hread(l, a);
          hread(l, hr); hread(l, hm); hread(l, xr); hread(l, xm);
          if EXACT then r := xr; m := xm; else r := hr; m := hm; end if;
          results := results + 1;
          if NEG and results = 1 then r(0) := not r(0); end if;
          if p_ok = '1' then
            early := early + 1;
            if ENEG and early = 1 then p_mac(0) := not p_mac(0); end if;
            if p_mac /= m then
              errors := errors + 1;
              if errors <= 10 then
                report "operation " & integer'image(results) & ": early MAC " & to_hstring(p_mac) & ", expected " &
                  to_hstring(m) severity error;
              end if;
            end if;
          end if;
          if res /= r or mac /= m then
            errors := errors + 1;
            if errors <= 10 then
              report "operation " & integer'image(results) & ": dut " & to_hstring(res) & " " & to_hstring(mac) &
                ", expected " & to_hstring(r) & " " & to_hstring(m) severity error;
            end if;
          end if;
        end if;
      end if;
      p_ok := e_ok; p_mac := e_mac;
      if eof then
        if EMAC and early = 0 then
          errors := errors + 1;
          report "no operation with early MAC flags" severity error;
        end if;
        if results /= nops then
          errors := errors + 1;
          report "results " & integer'image(results) & ", operations " & integer'image(nops) severity error;
        end if;
        report "vu_fmac_tb: " & integer'image(results) & " operations, " & integer'image(early) & " with early MAC flags, " &
          integer'image(errors) & " errors";
        if errors = 0 then report "vu_fmac_tb PASS"; else report "vu_fmac_tb FAIL" severity failure; end if;
        finish;
      end if;
    end loop;
  end process p_chk;
end architecture sim;
