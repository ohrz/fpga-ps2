-------------------------------------------------------------------------------
-- Title      : FIFO between two clocks (PLAN_PERFORMANCE, VU1)
-- File       : vu_xfifo.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-12
-------------------------------------------------------------------------------
-- Description:
-- A FIFO with a write clock and a read clock. The clocks can be related or not related (D6 of PLAN_PERFORMANCE).
-- Each side gives its pointer as a Gray code in a register. The other side reads it through two registers
-- (attribute ASYNC_REG). Thus a side sees the other side about 2 to 3 clocks late: the FIFO shows fewer entries or
-- less room than it has. The design must limit the delay of the paths between the clocks to one period of the
-- faster clock (set_max_delay -datapath_only). The Gray code then changes only one bit at the other side.
-- Write side: i_valid, o_ready, i_data. Read side: o_valid, o_data, i_ready. The memory has a
-- registered read. o_data is the oldest entry while o_valid = 1.
-- o_rhalf (read clock, a register): the read side sees half of the entries or more in use (for vu_p1ddr).
-- OUT_REG (M14-T1d): a register behind the memory (the output register of the block RAMs). A deep FIFO is a chain of
-- block RAMs, and the path through the chain is long. An entry comes one clock later, the rate stays one entry in
-- each clock, and the FIFO has room for one more entry.
-- rst clears the FIFO. Each side reads rst through two registers. rst must stay 1 for some clocks of each side.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vu_xfifo is
  generic (
    DATA_W     : positive := 129;
    LOG2_DEPTH : positive := 9;
    MEM_STYLE  : string := "block";
    OUT_REG    : boolean := false
  );
  port (
    rst     : in  std_logic;
    wclk    : in  std_logic;
    i_valid : in  std_logic;
    o_ready : out std_logic;
    i_data  : in  std_logic_vector(DATA_W - 1 downto 0);
    rclk    : in  std_logic;
    o_valid : out std_logic;
    i_ready : in  std_logic;
    o_data  : out std_logic_vector(DATA_W - 1 downto 0);
    o_rhalf : out std_logic
  );
end entity vu_xfifo;

architecture rtl of vu_xfifo is
  constant N : positive := LOG2_DEPTH + 1;
  type mem_t is array (0 to 2 ** LOG2_DEPTH - 1) of std_logic_vector(DATA_W - 1 downto 0);
  signal mem : mem_t := (others => (others => '0'));
  attribute ram_style : string;
  attribute ram_style of mem : signal is MEM_STYLE;
  signal wp, rp, rp_n, wp_r, rp_w : unsigned(N - 1 downto 0) := (others => '0');
  signal wp_g, rp_g : std_logic_vector(N - 1 downto 0) := (others => '0');            -- Gray codes (registers)
  signal wp_g1, wp_g2, rp_g1, rp_g2 : std_logic_vector(N - 1 downto 0) := (others => '0');   -- synchronizers
  signal rst_w, rst_r : std_logic_vector(1 downto 0) := (others => '1');
  attribute async_reg : string;
  attribute async_reg of wp_g1, wp_g2, rp_g1, rp_g2, rst_w, rst_r : signal is "TRUE";
  signal q : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
  signal ov : std_logic := '0';
  signal q2 : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');   -- OUT_REG
  signal ov2 : std_logic := '0';
  signal q_take : std_logic;                                              -- the entry in q goes out
  signal full : std_logic;
  signal rhalf : std_logic := '0';

  function to_gray (b : unsigned) return std_logic_vector is
  begin
    return std_logic_vector(b xor shift_right(b, 1));
  end function;
  function from_gray (g : std_logic_vector) return unsigned is
    variable b : unsigned(g'length - 1 downto 0);
    variable x : std_logic_vector(g'length - 1 downto 0);
  begin
    x := g;
    b(g'length - 1) := x(g'length - 1);
    for k in g'length - 2 downto 0 loop b(k) := b(k + 1) xor x(k); end loop;
    return b;
  end function;
begin
  full <= '1' when wp - rp_w = to_unsigned(2 ** LOG2_DEPTH, N) else '0';
  o_ready <= not full and not rst_w(1);

  p_wr : process (wclk)
    variable nw : unsigned(N - 1 downto 0);
  begin
    if rising_edge(wclk) then
      rst_w <= rst_w(0) & rst;
      rp_g1 <= rp_g; rp_g2 <= rp_g1;
      rp_w <= from_gray(rp_g2);
      nw := wp;
      if i_valid = '1' and full = '0' and rst_w(1) = '0' then
        mem(to_integer(wp(LOG2_DEPTH - 1 downto 0))) <= i_data;
        nw := wp + 1;
      end if;
      wp <= nw; wp_g <= to_gray(nw);
      if rst_w(1) = '1' then wp <= (others => '0'); wp_g <= (others => '0'); rp_w <= (others => '0'); end if;
    end if;
  end process;

  rp_n <= rp + 1 when ov = '1' and q_take = '1' else rp;
  g_direct : if not OUT_REG generate
    q_take <= i_ready;
    o_valid <= ov;
    o_data <= q;
  end generate g_direct;
  g_reg : if OUT_REG generate
    q_take <= i_ready or not ov2;
    o_valid <= ov2;
    o_data <= q2;
    p_out : process (rclk)
    begin
      if rising_edge(rclk) then
        if q_take = '1' then q2 <= q; ov2 <= ov; end if;
        if rst_r(1) = '1' then ov2 <= '0'; end if;
      end if;
    end process p_out;
  end generate g_reg;
  o_rhalf <= rhalf;

  p_rd : process (rclk)
  begin
    if rising_edge(rclk) then
      rst_r <= rst_r(0) & rst;
      wp_g1 <= wp_g; wp_g2 <= wp_g1;
      wp_r <= from_gray(wp_g2);
      rp <= rp_n; rp_g <= to_gray(rp_n);
      q <= mem(to_integer(rp_n(LOG2_DEPTH - 1 downto 0)));
      -- wp_r is a write pointer of some clocks before: the entry is in the memory
      if rp_n /= wp_r then ov <= '1'; else ov <= '0'; end if;
      if wp_r - rp >= 2 ** (LOG2_DEPTH - 1) then rhalf <= '1'; else rhalf <= '0'; end if;
      if rst_r(1) = '1' then rp <= (others => '0'); rp_g <= (others => '0'); wp_r <= (others => '0'); ov <= '0'; rhalf <= '0'; end if;
    end if;
  end process;
end architecture rtl;
