-------------------------------------------------------------------------------
-- Title      : Register slice with 2 entries (valid and ready)
-- Project    : fpga-ps2
-------------------------------------------------------------------------------
-- File       : gs_rslice.vhd
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Standard   : VHDL 2008
-------------------------------------------------------------------------------
-- Description:
-- The slice cuts the combinational paths of valid, data and ready between two units.
-- o_ready is a register value ('1' while an entry is free). o_valid and o_data come
-- from registers. The slice moves one word in each clock (full rate), and keeps the
-- order of the words. o_empty = '1' when the slice has no word.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity gs_rslice is
  generic (W : positive := 32);
  port (
    clk, rst : in  std_logic;
    i_valid  : in  std_logic;
    o_ready  : out std_logic;
    i_data   : in  std_logic_vector(W - 1 downto 0);
    o_valid  : out std_logic;
    i_ready  : in  std_logic;
    o_data   : out std_logic_vector(W - 1 downto 0);
    o_empty  : out std_logic
  );
end entity gs_rslice;

architecture rtl of gs_rslice is
  -- m: main register (output), s: second register (holds a word when the output stops)
  signal m_v, s_v : std_logic := '0';
  signal m_d, s_d : std_logic_vector(W - 1 downto 0) := (others => '0');
begin
  o_valid <= m_v;
  o_data  <= m_d;
  o_ready <= not s_v;
  o_empty <= not m_v and not s_v;

  p_slice : process (clk)
    variable take : boolean;
  begin
    if rising_edge(clk) then
      take := i_valid = '1' and s_v = '0';
      if m_v = '0' or i_ready = '1' then
        -- the output register is free in this clock
        if s_v = '1' then
          m_d <= s_d; m_v <= '1'; s_v <= '0';
          if take then s_d <= i_data; s_v <= '1'; end if;
        elsif take then
          m_d <= i_data; m_v <= '1';
        else
          m_v <= '0';
        end if;
      elsif take then
        -- the output stops: the new word goes into the second register
        s_d <= i_data; s_v <= '1';
      end if;
      if rst = '1' then m_v <= '0'; s_v <= '0'; end if;
    end if;
  end process p_slice;
end architecture rtl;
