-------------------------------------------------------------------------------
-- Title      : Ordered hit-under-miss texture cache candidate
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- This is not a drop-in gs_core replacement. i_issue_safe is a per-request
-- authorization for early texture service. The present gs_core has no such port.
-- Output order is input order. A direct request does not use the probe path.
-- Reset requires the memory response stream to be reset or drained as well.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity gs_texc_hum is
  generic (SET_BITS : natural range 2 to 7 := 5; DEPTH : positive := 8; WUPD : boolean := false);
  port (
    clk, rst, i_valid : in std_logic;
    o_ready : out std_logic;
    i_addr : in std_logic_vector(79 downto 0);
    i_mask : in std_logic_vector(3 downto 0);
    i_nc, i_go, i_issue_safe : in std_logic;
    o_valid : out std_logic;
    o_data : out std_logic_vector(127 downto 0);
    o_rd_valid : out std_logic;
    o_rd_addr : out std_logic_vector(19 downto 0);
    i_rd_ready, i_rsp_valid : in std_logic;
    i_rsp_data : in std_logic_vector(31 downto 0);
    i_wr_valid : in std_logic;
    i_wr_addr : in std_logic_vector(19 downto 0);
    i_inval : in std_logic;
    o_ev_fill, o_ev_probe : out std_logic;
    o_pending : out natural range 0 to DEPTH;
    -- events of the backend (as gs_texc): a direct request leaves S1, a direct decision, a wait
    o_ev_done, o_ev_dir, o_ev_wait : out std_logic;
    -- data and nibble mask of the write handshake (write update of gs_texc_store, WUPD = true)
    i_wr_data : in std_logic_vector(31 downto 0) := (others => '0');
    i_wr_nmask : in std_logic_vector(7 downto 0) := (others => '1')
  );
end entity;

architecture rtl of gs_texc_hum is
  signal queue_ready, issue, issue_nc, backend_ready, backend_valid, take : std_logic;
  signal probe, probe_take, probe_valid : std_logic;
  signal issue_addr, probe_addr : std_logic_vector(79 downto 0);
  signal issue_mask, probe_mask : std_logic_vector(3 downto 0);
  signal backend_data, probe_data : std_logic_vector(127 downto 0);
  signal issue_id, probe_id : natural range 0 to DEPTH-1;
  type ids_t is array(natural range <>) of natural range 0 to DEPTH-1;
  signal backend_ids : ids_t(0 to DEPTH-1) := (others => 0);
  signal probe_ids : ids_t(1 to 3) := (others => 0);
  signal rd, wr : natural range 0 to DEPTH-1 := 0;
  signal outstanding : natural range 0 to DEPTH := 0;
  signal st_wait : std_logic;
begin
  -- wait event: a quad waits for i_go in S1 of the store, or the head of the queue waits for i_go
  o_ev_wait <= st_wait or (issue and backend_ready and not i_go);
  o_ready <= queue_ready and i_issue_safe;
  -- Only the backend uses the one memory request stream. Probe hits use RAM.
  take <= issue and backend_ready and i_go and not rst;
  queue_unit : entity work.gs_texc_queue
    generic map (DEPTH => DEPTH)
    port map (clk, rst, i_valid and i_issue_safe, queue_ready, i_addr, i_mask, i_nc,
      issue, issue_id, issue_addr, issue_mask, issue_nc, take,
      probe, probe_id, probe_addr, probe_mask, probe_take,
      backend_valid, probe_valid, backend_ids(rd), probe_ids(3), backend_data, probe_data,
      o_valid, o_data, o_pending);
  store_unit : entity work.gs_texc_store
    generic map (SET_BITS => SET_BITS, WUPD => WUPD)
    port map (clk, rst, take, backend_ready, issue_addr, issue_mask, issue_nc, i_go,
      backend_valid, backend_data, o_rd_valid, o_rd_addr, i_rd_ready, i_rsp_valid, i_rsp_data,
      i_wr_valid, i_wr_addr, i_inval, o_ev_done, o_ev_fill, o_ev_dir, st_wait,
      probe and i_go, probe_addr, probe_mask, probe_take, probe_valid, probe_data,
      (others => '0'), i_wr_data, i_wr_nmask);
  o_ev_probe <= probe_take;
  process(clk)
  begin
    if rising_edge(clk) then
      if take = '1' then backend_ids(wr) <= issue_id; wr <= (wr+1) mod DEPTH; end if;
      if backend_valid = '1' then rd <= (rd+1) mod DEPTH; end if;
      if take = '1' and backend_valid = '0' then outstanding <= outstanding+1;
      elsif take = '0' and backend_valid = '1' then outstanding <= outstanding-1; end if;
      probe_ids(1) <= probe_id;
      for k in 2 to 3 loop probe_ids(k) <= probe_ids(k-1); end loop;
      -- synthesis translate_off
      if rst = '0' then
        if backend_valid = '1' then assert outstanding > 0 report "backend response without tag" severity failure; end if;
        assert not (take = '1' and probe_take = '1' and issue_id = probe_id)
          report "same texture request uses both paths" severity failure;
      end if;
      -- synthesis translate_on
      if rst = '1' then rd <= 0; wr <= 0; outstanding <= 0; end if;
    end if;
  end process;
end architecture;
