-------------------------------------------------------------------------------
-- Title      : Ordered requests and two completion ports for texture service
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Allocate, issue, probe, complete, and retire can occur at the same edge.
-- A slot stays allocated until ordered retirement. No result can overwrite it.
-- Probe: a register holds the first probe candidate (from the scan position) with its address.
-- o_probe_addr and o_probe_mask come directly from this register. The flags of the slot only
-- give o_probe. Thus the scan and the flags are not in the path from the address to the probe
-- take (the tag compare of the store). A candidate that became busy gives one clock without probe.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texc_queue is
  generic (DEPTH : positive := 8);
  port (
    clk, rst : in std_logic;
    i_valid : in std_logic;
    o_ready : out std_logic;
    i_addr : in std_logic_vector(79 downto 0);
    i_mask : in std_logic_vector(3 downto 0);
    i_nc : in std_logic;
    o_issue : out std_logic;
    o_issue_id : out natural range 0 to DEPTH-1;
    o_issue_addr : out std_logic_vector(79 downto 0);
    o_issue_mask : out std_logic_vector(3 downto 0);
    o_issue_nc : out std_logic;
    i_issue_take : in std_logic;
    o_probe : out std_logic;
    o_probe_id : out natural range 0 to DEPTH-1;
    o_probe_addr : out std_logic_vector(79 downto 0);
    o_probe_mask : out std_logic_vector(3 downto 0);
    i_probe_take : in std_logic;
    i_complete0, i_complete1 : in std_logic;
    i_id0, i_id1 : in natural range 0 to DEPTH-1;
    i_data0, i_data1 : in std_logic_vector(127 downto 0);
    o_valid : out std_logic;
    o_data : out std_logic_vector(127 downto 0);
    o_count : out natural range 0 to DEPTH
  );
end entity;

architecture rtl of gs_texc_queue is
  type addr_t is array(0 to DEPTH-1) of std_logic_vector(79 downto 0);
  type mask_t is array(0 to DEPTH-1) of std_logic_vector(3 downto 0);
  type data_t is array(0 to DEPTH-1) of std_logic_vector(127 downto 0);
  signal addresses : addr_t := (others => (others => '0'));
  signal masks : mask_t := (others => (others => '0'));
  signal data : data_t := (others => (others => '0'));
  signal allocated, busy, complete, nc : std_logic_vector(0 to DEPTH-1) := (others => '0');
  signal head, tail, scan : natural range 0 to DEPTH-1 := 0;
  signal count : natural range 0 to DEPTH := 0;
  signal retire, accept, room : std_logic;
  signal issue_id, probe_id : natural range 0 to DEPTH-1 := 0;
  signal issue_v, probe_v : std_logic;
  -- registered probe candidates
  signal c_v : std_logic := '0';
  signal c_id : natural range 0 to DEPTH-1 := 0;
  signal c_addr : std_logic_vector(79 downto 0) := (others => '0');
  signal c_mask : std_logic_vector(3 downto 0) := (others => '0');
begin
  -- Completion bypass keeps a head result on the original cache output cycle.
  retire <= '1' when count > 0 and (complete(head) = '1' or
    (i_complete0 = '1' and i_id0 = head) or (i_complete1 = '1' and i_id1 = head)) and rst = '0' else '0';
  o_data <= i_data0 when i_complete0 = '1' and i_id0 = head else
            i_data1 when i_complete1 = '1' and i_id1 = head else data(head);
  o_valid <= retire;
  room <= '1' when (count < DEPTH or retire = '1') and rst = '0' else '0';
  o_ready <= room;
  accept <= i_valid and room;
  o_count <= count;
  o_issue <= issue_v;
  o_issue_id <= issue_id;
  o_probe <= probe_v;
  o_probe_id <= probe_id;

  p_select : process(all)
    variable idx : natural range 0 to DEPTH-1;
    variable found : boolean;
  begin
    issue_id <= tail; issue_v <= '0';
    o_issue_addr <= i_addr; o_issue_mask <= i_mask; o_issue_nc <= i_nc;
    found := false;
    -- Oldest unissued request first. A new request can use an idle input directly.
    for k in 0 to DEPTH-1 loop
      idx := (head+k) mod DEPTH;
      if not found and allocated(idx) = '1' and busy(idx) = '0' and complete(idx) = '0' then
        issue_id <= idx; issue_v <= '1';
        o_issue_addr <= addresses(idx); o_issue_mask <= masks(idx); o_issue_nc <= nc(idx);
        found := true;
      end if;
    end loop;
    if not found and accept = '1' then issue_v <= '1'; end if;
    -- Probe: the registered candidate if it is still free. A slot that was a candidate is not
    -- retired or allocated again before it is complete, thus the registered address stays correct.
    probe_id <= c_id; o_probe_addr <= c_addr; o_probe_mask <= c_mask;
    probe_v <= c_v and not busy(c_id) and not complete(c_id);
  end process;

  -- Round robin skips nonresident candidates instead of blocking later hits. The scan starts
  -- after the slot of a probe attempt of this clock (the next value of scan).
  p_cand : process(clk)
    variable idx, st : natural range 0 to DEPTH-1;
    variable found : boolean;
  begin
    if rising_edge(clk) then
      found := false; c_v <= '0';
      if probe_v = '1' then st := (c_id+1) mod DEPTH; else st := scan; end if;
      for k in 0 to DEPTH-1 loop
        idx := (st+k) mod DEPTH;
        if not found and allocated(idx) = '1' and busy(idx) = '0' and complete(idx) = '0' and nc(idx) = '0' then
          found := true;
          c_v <= '1'; c_id <= idx; c_addr <= addresses(idx); c_mask <= masks(idx);
        end if;
      end loop;
      if rst = '1' then c_v <= '0'; end if;
    end if;
  end process;

  process(clk)
  begin
    if rising_edge(clk) then
      if i_complete0 = '1' then
        data(i_id0) <= i_data0; complete(i_id0) <= '1'; busy(i_id0) <= '0';
      end if;
      if i_complete1 = '1' then
        data(i_id1) <= i_data1; complete(i_id1) <= '1'; busy(i_id1) <= '0';
      end if;
      if retire = '1' then
        allocated(head) <= '0'; complete(head) <= '0'; busy(head) <= '0';
        head <= (head+1) mod DEPTH;
      end if;
      if accept = '1' then
        addresses(tail) <= i_addr; masks(tail) <= i_mask; nc(tail) <= i_nc;
        allocated(tail) <= '1'; complete(tail) <= '0'; busy(tail) <= '0';
        tail <= (tail+1) mod DEPTH;
      end if;
      if i_issue_take = '1' then busy(issue_id) <= '1'; end if;
      if i_probe_take = '1' then busy(probe_id) <= '1'; end if;
      if probe_v = '1' then scan <= (probe_id+1) mod DEPTH; end if;
      if accept = '1' and retire = '0' then count <= count+1;
      elsif accept = '0' and retire = '1' then count <= count-1; end if;
      -- synthesis translate_off
      if rst = '0' then
        assert not (i_complete0 = '1' and i_complete1 = '1' and i_id0 = i_id1)
          report "texture queue duplicate completion" severity failure;
        if i_complete0 = '1' then
          assert allocated(i_id0) = '1' and busy(i_id0) = '1' and complete(i_id0) = '0'
            report "texture queue invalid completion 0" severity failure;
        end if;
        if i_complete1 = '1' then
          assert allocated(i_id1) = '1' and busy(i_id1) = '1' and complete(i_id1) = '0'
            report "texture queue invalid completion 1" severity failure;
        end if;
        assert not (i_issue_take = '1' and i_probe_take = '1' and issue_id = probe_id)
          report "texture queue double issue" severity failure;
        if i_issue_take = '1' then assert issue_v = '1' severity failure; end if;
        if i_probe_take = '1' then assert probe_v = '1' severity failure; end if;
      end if;
      -- synthesis translate_on
      if rst = '1' then
        allocated <= (others => '0'); busy <= (others => '0'); complete <= (others => '0');
        head <= 0; tail <= 0; scan <= 0; count <= 0;
      end if;
    end if;
  end process;
end architecture;
