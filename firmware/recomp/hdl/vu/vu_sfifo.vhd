-------------------------------------------------------------------------------
-- Title      : FIFO with one clock, a mark and an undo (PLAN_PERFORMANCE section 12)
-- File       : vu_sfifo.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-15
-------------------------------------------------------------------------------
-- Description:
-- A FIFO of 2 ** LOG2 - 1 entries in a block RAM. The output shows the first entry (o_valid, o_d). i_re = '1' with
-- o_valid = '1' removes it. An entry is at the output two clocks after its write, or later.
-- i_we = '1' writes i_d if o_full = '0'. o_afull = '1': fewer than 4 entries are free.
-- i_mark = '1' (alone or with a write): the entries up to here are final.
-- i_undo = '1' (not with a write): removes all entries after the last mark. The reader must not be after the mark.
-- o_empty = '1': the FIFO has no entry.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu_sfifo is
  generic (
    W     : positive := 8;
    LOG2  : positive := 9;
    STYLE : string := "block"
  );
  port (
    clk, rst : in  std_logic;
    i_we     : in  std_logic;
    i_d      : in  std_logic_vector(W - 1 downto 0);
    o_full   : out std_logic;
    o_afull  : out std_logic;
    i_mark   : in  std_logic := '0';
    i_undo   : in  std_logic := '0';
    o_valid  : out std_logic;
    o_d      : out std_logic_vector(W - 1 downto 0);
    i_re     : in  std_logic;
    o_empty  : out std_logic
  );
end entity vu_sfifo;

architecture rtl of vu_sfifo is
  type mem_t is array (0 to 2 ** LOG2 - 1) of std_logic_vector(W - 1 downto 0);
  signal mem : mem_t := (others => (others => '0'));
  attribute ram_style : string;
  attribute ram_style of mem : signal is STYLE;
  -- wp: write address. wv: the entries before wv are at the read side. wc: the mark. rp: read address.
  signal wp, wv, wc, rp, ra : unsigned(LOG2 - 1 downto 0) := (others => '0');
  signal q : std_logic_vector(W - 1 downto 0) := (others => '0');
  signal full, valid, pop : std_logic;
begin
  full  <= '1' when wp + 1 = rp else '0';
  valid <= '1' when rp /= wv else '0';
  pop   <= valid and i_re;
  ra    <= rp + 1 when pop = '1' else rp;
  o_full  <= full;
  o_afull <= '1' when (rp - wp - 1) < 4 else '0';
  o_valid <= valid;
  o_d     <= q;
  o_empty <= '1' when wp = rp else '0';

  p_main : process (clk)
    variable wn : unsigned(LOG2 - 1 downto 0);
  begin
    if rising_edge(clk) then
      wn := wp;
      if i_we = '1' and full = '0' then
        mem(to_integer(wp)) <= i_d;
        wn := wp + 1;
      end if;
      q  <= mem(to_integer(ra));
      rp <= ra;
      wv <= wp;
      if i_undo = '1' then
        wn := wc;
        if (wp - rp) > (wc - rp) then wv <= wc; end if;      -- wv is not after the mark
      end if;
      if i_mark = '1' then wc <= wn; end if;
      wp <= wn;
      if rst = '1' then
        wp <= (others => '0'); wv <= (others => '0'); wc <= (others => '0'); rp <= (others => '0');
      end if;
    end if;
  end process p_main;
end architecture rtl;
