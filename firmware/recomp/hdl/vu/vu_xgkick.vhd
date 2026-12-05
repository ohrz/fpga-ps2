-------------------------------------------------------------------------------
-- Title      : VU1 XGKICK: GIF packet from the data memory to PATH1 (PLAN_PERFORMANCE)
-- File       : vu_xgkick.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Reads one GIF packet from the VU1 data memory and gives its quadwords in order. The rules are the
-- rules of xgkick() in runtime/src/vu_micro.cpp (ps2-native-recomp):
--   - The packet starts at the qword i_addr mod 1024. The addresses wrap at 1024.
--   - A GIF tag has NLOOP (bits 14 .. 0), EOP (bit 15), FLG (bits 59 .. 58) and NREG (bits 63 .. 60,
--     0 is 16). The body has NLOOP * NREG qwords (PACKED), (NLOOP * NREG + 1) / 2 qwords (REGLIST) or
--     NLOOP qwords (IMAGE and FLG 3).
--   - The packet ends after the body of a tag with EOP = 1, or after 1024 qwords.
-- i_start (one clock, only if o_busy = 0) starts a packet. The unit reads the data memory through
-- o_m_addr: the data comes on i_m_data one clock later (registered read). Up to 4 reads are in flight
-- or in the output FIFO. Reads after the end of the packet are dropped.
-- Output: o_valid, o_data, o_last (the last qword of the packet), i_ready (handshake).
-- o_busy = 1 from i_start to the handshake of the last qword.
-- o_prot = 1: the packet can still read the qword i_chk_addr. The user must not change this qword (vu1_core makes
-- the store word wait). The qwords before the read address are in the FIFO or out. After the tag with EOP = 1 the
-- unit knows the end of the packet: then only the qwords from the read address to the end are protected. Before
-- that tag, all qwords that the packet did not read are protected (D2 of PLAN_PERFORMANCE).
-- o_prot2: the same check for i_chk2_addr (the host writes of vu1_core with HOVL, KNOWLEDGE K194).
-- Rate: one qword in each clock if i_ready = 1.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu_xgkick is
  port (
    clk, rst  : in  std_logic;
    i_start   : in  std_logic;
    i_addr    : in  std_logic_vector(9 downto 0);
    o_busy    : out std_logic;
    -- data memory read port
    o_m_addr  : out std_logic_vector(9 downto 0);
    i_m_data  : in  std_logic_vector(127 downto 0);
    -- PATH1 output
    o_valid   : out std_logic;
    o_data    : out std_logic_vector(127 downto 0);
    o_last    : out std_logic;
    i_ready   : in  std_logic;
    -- protection of the qwords that the packet can still read
    i_chk_addr : in  std_logic_vector(9 downto 0) := (others => '0');
    o_prot     : out std_logic;
    i_chk2_addr : in  std_logic_vector(9 downto 0) := (others => '0');
    o_prot2     : out std_logic
  );
end entity vu_xgkick;

architecture rtl of vu_xgkick is
  constant FD : positive := 4;
  type fifo_t is array (0 to FD - 1) of std_logic_vector(128 downto 0);   -- last & data
  signal ff : fifo_t := (others => (others => '0'));
  signal wp, rp : natural range 0 to FD - 1 := 0;
  signal cnt : natural range 0 to FD := 0;
  signal busy : std_logic := '0';
  signal rd_on : std_logic := '0';                      -- reads go on
  signal ra : unsigned(9 downto 0) := (others => '0');
  signal fl : natural range 0 to FD := 0;               -- reads in flight (0 or 1: registered read)
  signal rv : std_logic := '0';                         -- the data of the read of the last clock comes now
  signal left : unsigned(19 downto 0) := (others => '0');   -- body qwords of the current tag
  signal eop : std_logic := '0';
  signal got : natural range 0 to 1024 := 0;            -- qwords of the packet
  signal fin : std_logic := '0';                        -- the last qword is in the FIFO
  signal rd : std_logic;
  signal pop : std_logic;
  signal st_a, end_a : unsigned(9 downto 0) := (others => '0');   -- start of the packet, end (after EOP)
  signal end_ok : std_logic := '0';                               -- end_a is known
begin
  p_prot : process (all)
    -- 1 if the packet can still read the qword ca
    function prot_of(ca, ra, st_a, end_a : unsigned(9 downto 0); busy, fin, end_ok : std_logic) return std_logic is
    begin
      if busy = '0' or fin = '1' then
        return '0';
      elsif end_ok = '1' then
        if ca - ra < end_a - ra then return '1'; else return '0'; end if;   -- modulo 1024
      elsif ca - st_a < ra - st_a then
        return '0';                                                        -- read already
      else
        return '1';
      end if;
    end function;
  begin
    o_prot <= prot_of(unsigned(i_chk_addr), ra, st_a, end_a, busy, fin, end_ok);
    o_prot2 <= prot_of(unsigned(i_chk2_addr), ra, st_a, end_a, busy, fin, end_ok);
  end process;

  -- a new read if the FIFO has room for it and for the read in flight
  rd <= '1' when busy = '1' and rd_on = '1' and fin = '0' and
                ((rv = '0' and cnt < FD - 1) or (rv = '1' and cnt < FD - 2)) else '0';
  o_m_addr <= std_logic_vector(ra);
  o_busy <= busy;
  o_valid <= '1' when cnt > 0 else '0';
  o_data <= ff(rp)(127 downto 0);
  o_last <= ff(rp)(128);
  pop <= '1' when cnt > 0 and i_ready = '1' else '0';

  p_seq : process (clk)
    variable c : natural range 0 to FD;
    variable nloop, nreg, blen : unsigned(19 downto 0);
    variable lst : std_logic;
    variable take : boolean;
    variable lf : unsigned(19 downto 0);
    variable e : std_logic;
  begin
    if rising_edge(clk) then
      c := cnt;
      rv <= rd;
      if rd = '1' then ra <= ra + 1; end if;
      -- data of the read of the last clock
      if rv = '1' and fin = '0' then
        lf := left; e := eop;
        if left = 0 then
          -- a GIF tag
          nloop := resize(unsigned(i_m_data(14 downto 0)), 20);
          nreg := resize(unsigned(i_m_data(63 downto 60)), 20);
          if nreg = 0 then nreg := to_unsigned(16, 20); end if;
          case i_m_data(59 downto 58) is
            when "00" => blen := resize(nloop * nreg, 20);
            when "01" => blen := resize((nloop * nreg + 1) / 2, 20);
            when others => blen := nloop;
          end case;
          lf := blen; e := i_m_data(15);
          -- the tag is at ra - 1, its body ends at ra + blen (if the packet has less than 1024 qwords)
          if e = '1' and blen < 1024 then end_ok <= '1'; end_a <= ra + blen(9 downto 0); end if;
        else
          lf := left - 1;
        end if;
        lst := '0';
        if got + 1 = 1024 or (lf = 0 and e = '1') then lst := '1'; end if;
        ff(wp) <= lst & i_m_data; wp <= (wp + 1) mod FD; c := c + 1;
        left <= lf; eop <= e; got <= got + 1;
        if lst = '1' then fin <= '1'; rd_on <= '0'; end if;
      end if;
      if pop = '1' then
        rp <= (rp + 1) mod FD; c := c - 1;
        if ff(rp)(128) = '1' then busy <= '0'; end if;
      end if;
      cnt <= c;
      if i_start = '1' and busy = '0' then
        busy <= '1'; rd_on <= '1'; fin <= '0'; ra <= unsigned(i_addr); left <= (others => '0'); eop <= '0'; got <= 0;
        st_a <= unsigned(i_addr); end_ok <= '0';
        rv <= '0';
      end if;
      if rst = '1' then
        busy <= '0'; rd_on <= '0'; fin <= '0'; cnt <= 0; wp <= 0; rp <= 0; rv <= '0';
      end if;
    end if;
  end process p_seq;
end architecture rtl;
