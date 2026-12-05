-------------------------------------------------------------------------------
-- Title      : GS events SIGNAL, FINISH and LABEL from the GIF stream (PLAN M5ag)
-- File       : gs_events.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- gs_core does not give the events of the GS registers SIGNAL (0x60), FINISH (0x61)
-- and LABEL (0x62). This unit looks at the GIF quadwords that go into gs_core. It has its
-- own gif_unpack that sees the same quadwords. It puts each write of these three registers
-- into a queue. It gives the event to gs_regs when gs_core has drawn all earlier data.
-- It does not change the data path. The unit only reads the stream.
--
-- Rules (the same as the CPU GS of the fork, gs.cpp, function signal):
--   SIGNAL: SIGID = (SIGID and not mask) or (id and mask). Then CSR.SIGNAL is set.
--           The data bits 31..0 are the id, the bits 63..32 are the mask.
--   FINISH: CSR.FINISH is set.
--   LABEL:  LBLID = (LBLID and not mask) or (id and mask). No CSR bit.
--
-- Time of an event: the CPU GS handles a register write after it has drawn all earlier
-- primitives. gs_core has no output for the register writes, thus this unit cannot see the
-- clock where gs_core handles the write. The unit gives the event when gs_core is idle
-- (i_core_idle) for SETTLE clocks and no quadword went in during this time. gs_core is
-- idle only if its FIFO is empty. Thus an event comes after all data that was in the
-- stream before it has been drawn, but also after the data behind it, if the stream runs
-- without a gap. Software that waits for FINISH before it sends more data sees no
-- difference. The events leave the queue in the order of the writes.
--
-- The queue has DEPTH entries. o_hold is '1' when the queue has DEPTH - 3 entries or more. The
-- stream must stop then: the quadwords that are already on their way (up to 3) still fit.
-- The queue becomes empty when gs_core becomes idle, thus the stream starts again.
--
-- o_pending is '1' while the queue is not empty. gs_top uses it for the GIF idle value.
-- The outputs o_signal and o_finish are pulses of one clock. o_sig_we, o_sig_data and
-- o_sig_mask are the inputs i_sig_* of gs_regs (0: SIGID, 1: LBLID). They come from registers.
-- i_reset (the GS reset) clears the queue and the unpack state.
-- i_gif_reset (the GIF unpack reset of gs_top, GIF_CTRL bit 1) clears only the unpack state.
-- The queue keeps its events: they came from writes before the reset, and they go out as usual.
--
-- Not done: gs_regs does not count FINISH events that come while CSR.FINISH is still set.
-- The CPU GS counts them (g_finish_pending). Two events that are close together give one event bit.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_events is
  generic (
    DEPTH  : natural range 4 to 64 := 8;       -- events in the queue
    SETTLE : natural range 1 to 15 := 4        -- clocks of an idle core before an event goes out
  );
  port (
    clk         : in  std_logic;
    i_reset     : in  std_logic;               -- synchronous, active high (GS reset)
    i_gif_reset : in  std_logic := '0';        -- synchronous, active high: reset of the unpack state only
    -- the GIF quadword that goes into gs_core (i_take = valid and ready)
    i_take      : in  std_logic;
    i_path      : in  std_logic_vector(1 downto 0);
    i_data      : in  std_logic_vector(127 downto 0);
    i_core_idle : in  std_logic;               -- o_idle of gs_core
    o_hold      : out std_logic;               -- '1': the stream must wait
    o_pending   : out std_logic;               -- '1': the queue is not empty
    -- events for gs_regs (registered)
    o_signal    : out std_logic := '0';
    o_finish    : out std_logic := '0';
    o_sig_we    : out std_logic_vector(1 downto 0) := "00";
    o_sig_data  : out std_logic_vector(31 downto 0) := (others => '0');
    o_sig_mask  : out std_logic_vector(31 downto 0) := (others => '0')
  );
end entity gs_events;

architecture rtl of gs_events is

  -- queue entry: kind (2 bits: 00 SIGNAL, 01 FINISH, 10 LABEL) and the 64-bit data
  type q_t is array (0 to DEPTH - 1) of std_logic_vector(65 downto 0);

  signal u_w0_valid : std_logic;
  signal u_w0_reg   : std_logic_vector(7 downto 0);
  signal u_w0_data  : std_logic_vector(63 downto 0);
  signal u_w1_valid : std_logic;
  signal u_w1_reg   : std_logic_vector(7 downto 0);
  signal u_w1_data  : std_logic_vector(63 downto 0);
  signal u_img_valid : std_logic;
  signal u_img_data : std_logic_vector(127 downto 0);

  signal q        : q_t := (others => (others => '0'));
  signal wr_ptr   : natural range 0 to DEPTH - 1 := 0;
  signal rd_ptr   : natural range 0 to DEPTH - 1 := 0;
  signal count    : natural range 0 to DEPTH := 0;
  signal settle_n : natural range 0 to SETTLE := 0;
  signal ev_kind  : std_logic_vector(1 downto 0);
  signal ev_hit   : std_logic;
  signal unp_rst  : std_logic;                 -- reset of gif_unpack: GS reset or GIF unpack reset

begin

  -- A write of SIGNAL, FINISH or LABEL comes only from a PACKED A+D quadword (register 0xE gives the address
  -- in bits 71..64). A REGLIST write has a 4-bit register number. Thus only write 0 can carry the registers.
  -- Write 1 of the unpack unit is not used.
  unp_rst <= i_reset or i_gif_reset;

  unpack : entity work.gif_unpack
    port map (
      clk         => clk,
      i_reset     => unp_rst,
      i_valid     => i_take,
      i_path      => i_path,
      i_data      => i_data,
      o_w0_valid  => u_w0_valid,
      o_w0_reg    => u_w0_reg,
      o_w0_data   => u_w0_data,
      o_w1_valid  => u_w1_valid,
      o_w1_reg    => u_w1_reg,
      o_w1_data   => u_w1_data,
      o_img_valid => u_img_valid,
      o_img_data  => u_img_data
    );

  ev_kind <= "00" when u_w0_reg = x"60" else
             "01" when u_w0_reg = x"61" else
             "10";
  ev_hit  <= '1' when u_w0_valid = '1' and (u_w0_reg = x"60" or u_w0_reg = x"61" or u_w0_reg = x"62") else '0';

  o_hold    <= '1' when count >= DEPTH - 3 else '0';
  o_pending <= '1' when count /= 0 else '0';

  -- the stream stops in time (o_hold), thus the queue never overflows
  process (clk)
  begin
    if rising_edge(clk) then
      assert not (ev_hit = '1' and count = DEPTH and i_reset = '0')
        report "FAIL gs_events: queue overflow, an event is lost" severity failure;
    end if;
  end process;

  process (clk)
    variable pop  : boolean;
    variable push : boolean;
    variable e    : std_logic_vector(65 downto 0);
    variable cnt  : natural range 0 to DEPTH;
  begin
    if rising_edge(clk) then
      o_signal   <= '0';
      o_finish   <= '0';
      o_sig_we   <= "00";
      if i_reset = '1' then
        wr_ptr   <= 0;
        rd_ptr   <= 0;
        count    <= 0;
        settle_n <= 0;
      else
        -- clocks of an idle core without a new quadword
        if i_core_idle = '1' and i_take = '0' then
          if settle_n < SETTLE then settle_n <= settle_n + 1; end if;
        else
          settle_n <= 0;
        end if;
        pop  := count /= 0 and settle_n = SETTLE and i_core_idle = '1' and i_take = '0';
        push := ev_hit = '1' and count < DEPTH;
        if push then
          q(wr_ptr) <= ev_kind & u_w0_data;
          wr_ptr    <= (wr_ptr + 1) mod DEPTH;
        end if;
        if pop then
          e      := q(rd_ptr);
          rd_ptr <= (rd_ptr + 1) mod DEPTH;
          case e(65 downto 64) is
            when "00" =>
              o_signal   <= '1';
              o_sig_we   <= "01";
              o_sig_data <= e(31 downto 0);
              o_sig_mask <= e(63 downto 32);
            when "01" =>
              o_finish   <= '1';
            when others =>
              o_sig_we   <= "10";
              o_sig_data <= e(31 downto 0);
              o_sig_mask <= e(63 downto 32);
          end case;
        end if;
        cnt := count;
        if push then cnt := cnt + 1; end if;
        if pop then cnt := cnt - 1; end if;
        count <= cnt;
      end if;
    end if;
  end process;

end architecture rtl;
