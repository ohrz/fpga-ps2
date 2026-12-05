-------------------------------------------------------------------------------
-- Title      : One dependent pixel path with real filter, pixel unit, and arbiter
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Description: Read one frame word, filter, blend +1, and write the same word.
-- This synthetic chain is not a complete gs_core or a game workload.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity gs_pixel_path_tb is
  generic (FAST : boolean := false; COMPACT : boolean := false; N_PIXELS : positive := 32; STALLS : boolean := false);
end entity;
architecture test of gs_pixel_path_tb is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal cv, cr, cw, rv : std_logic_vector(3 downto 0) := (others => '0');
  signal cd : std_logic_vector(127 downto 0) := (others => '0');
  signal response, old_frame, memory : std_logic_vector(31 downto 0) := x"01020304";
  signal mv, mr, mw, mrv : std_logic := '0';
  signal md, mrd : std_logic_vector(31 downto 0);
  signal mbe : std_logic_vector(3 downto 0);
  signal mnm : std_logic_vector(7 downto 0);
  signal err : std_logic;
  signal fi, fo, po, fbwe, zwe : std_logic := '0';
  signal colour, pdata : std_logic_vector(31 downto 0);
  signal pbe : std_logic_vector(3 downto 0);
  signal cycles : natural := 0;
begin
  clk <= not clk after 5 ns;
  mr <= '0' when STALLS and cycles mod 7 = 4 else '1';
  filter_unit : entity work.gs_texlin_q
    generic map (FAST => FAST, COMPACT => COMPACT)
    port map (clk, fi, x"01010101", x"01010101", x"01010101", x"01010101",
      x"3F000000", x"3E800000", "0", fo, colour, open);
  pixel_unit : entity work.gs_pixel
    port map (clk => clk, i_valid => fo, i_rgba => colour, i_f => x"00", i_z => x"00000000",
      i_old_fb => old_frame, i_old_z => x"00000000", i_fb_addr1 => '0', i_z_addr1 => '0',
      i_fpsm => "000000", i_fbmsk => x"00000000", i_zpsm => "0000", i_zmsk => '1',
      i_ate => '0', i_atst => "001", i_aref => x"00", i_afail => "00", i_date => '0',
      i_datm => '0', i_zte => '0', i_ztst => "01", i_abe => '1', i_a_sel => "00", i_b_sel => "10",
      i_c_sel => "10", i_d_sel => "01", i_fix => x"80", i_pabe => '0', i_fba => '0',
      i_colclamp => '1', i_fge => '0', i_fogcol => x"000000", o_valid => po,
      o_fb_we => fbwe, o_fb_data => pdata, o_fb_be => pbe, o_z_we => zwe,
      o_z_data => open, o_z_be => open);
  arbiter : entity work.gs_memarb
    generic map (TAG_DEPTH => 2, RECYCLE_TAGS => FAST)
    port map (clk => clk, rst => rst, i_valid => cv, o_ready => cr, i_we => cw,
      i_addr => (others => '0'), i_wdata => cd, i_be => (others => '1'), i_nmask => (others => '1'),
      o_rvalid => rv, o_rdata => response, i_flush => '0', o_flush_done => open,
      o_flush_busy => open, o_err => err, o_m_valid => mv, i_m_ready => mr, o_m_we => mw,
      o_m_addr => open, o_m_wdata => md, o_m_be => mbe, o_m_nmask => mnm,
      i_m_rvalid => mrv, i_m_rdata => mrd, o_m_flush => open, i_m_flush_done => '0');
  process(clk)
  begin
    if rising_edge(clk) then
      cycles <= cycles + 1; mrv <= '0';
      if mv = '1' and mr = '1' then
        if mw = '1' then
          assert mbe = "1111" and mnm = x"FF" report "pixel path mask" severity failure;
          memory <= md;
        else
          mrv <= '1'; mrd <= memory;
        end if;
      end if;
    end if;
  end process;
  process
    variable expected : std_logic_vector(31 downto 0) := x"01020304";
    variable start_cycle : natural;
    procedure tick is
    begin
      wait until rising_edge(clk); wait for 1 ns;
      assert err = '0' report "pixel path arbiter error" severity failure;
    end procedure;
  begin
    assert N_PIXELS < 200 severity failure;
    for k in 0 to 31 loop tick; end loop;
    wait until falling_edge(clk); rst <= '0'; start_cycle := cycles;
    for pixel in 1 to N_PIXELS loop
      cv <= "0100"; cw <= "0000";
      loop
        wait until rising_edge(clk);
        exit when cr(2) = '1';
      end loop;
      wait until falling_edge(clk); cv <= "0000";
      loop tick; exit when rv(2) = '1'; end loop;
      assert response = expected report "pixel RAW order" severity failure;
      wait until falling_edge(clk); old_frame <= response; fi <= '1';
      wait until falling_edge(clk); fi <= '0';
      loop tick; exit when po = '1'; end loop;
      for channel in 0 to 2 loop
        expected(8 * channel + 7 downto 8 * channel) :=
          std_logic_vector(unsigned(expected(8 * channel + 7 downto 8 * channel)) + 1);
      end loop;
      assert fbwe = '1' and zwe = '0' and pbe = "1111" and pdata = expected
        report "pixel colour/test/blend mismatch" severity failure;
      wait until falling_edge(clk); cv <= "0010"; cw <= "0010"; cd(63 downto 32) <= pdata;
      loop
        wait until rising_edge(clk);
        exit when cr(1) = '1';
      end loop;
      wait until falling_edge(clk); cv <= "0000";
    end loop;
    for k in 0 to 3 loop tick; end loop;
    assert memory = expected report "pixel write drain" severity failure;
    report "PERF pixel_path pixels=" & integer'image(N_PIXELS) &
      " cycles=" & integer'image(cycles - start_cycle);
    report "PASS gs_pixel_path_tb";
    finish;
  end process;
  process
  begin
    wait for 1 ms;
    assert false report "pixel path watchdog" severity failure;
  end process;
end architecture;
