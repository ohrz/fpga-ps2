-------------------------------------------------------------------------------
-- Title      : Compact, exact bilinear data path
-- Author     : mr_pleasant@gmx.de
-- Company    : OHRZ
-- Latency: 20 register stages. Initiation interval: 1 sample. Each normalization and its
-- rounding have a register stage of their own (timing at the GS clock).
-- Finite fractions in [0, 1], including subnormal fractions, are supported.
-- No synthesis timing result is available. Keep this path opt-in.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fp32_pkg.all;
use work.gs_texlin_math.all;

entity gs_texlin_compact is
  generic (SIDE_W : positive := 1);
  port (
    clk, i_valid : in std_logic;
    i_a, i_b, i_c, i_d, i_fx, i_fy : in fp32_t;
    i_side : in std_logic_vector(SIDE_W - 1 downto 0);
    o_valid : out std_logic;
    o_texel : out fp32_t;
    o_side : out std_logic_vector(SIDE_W - 1 downto 0)
  );
end entity;

architecture rtl of gs_texlin_compact is
  constant LATENCY : positive := 20;
  type words_t is array (natural range <>) of fp32_t;
  type sides_t is array (1 to LATENCY) of std_logic_vector(SIDE_W - 1 downto 0);
  signal valid : std_logic_vector(1 to LATENCY) := (others => '0');
  signal side : sides_t := (others => (others => '0'));
  signal y : words_t(1 to 12) := (others => (others => '0'));
  signal fx : fp32_t := (others => '0');
begin
  o_valid <= valid(LATENCY);
  o_side <= side(LATENCY);
  process(clk)
  begin
    if rising_edge(clk) then
      valid <= i_valid & valid(1 to LATENCY - 1);
      side(1) <= i_side;
      for k in 2 to LATENCY loop side(k) <= side(k - 1); end loop;
      fx <= i_fx;
      y(1) <= i_fy;
      for k in 2 to 12 loop y(k) <= y(k - 1); end loop;
      -- synthesis translate_off
      if i_valid = '1' then
        assert ((i_fx(31) = '0' and unsigned(i_fx) <= unsigned'(x"3F800000")) or fp32_is_zero(i_fx)) and
               ((i_fy(31) = '0' and unsigned(i_fy) <= unsigned'(x"3F800000")) or fp32_is_zero(i_fy))
          report "compact filter requires fractions in [0, 1]" severity failure;
      end if;
      -- synthesis translate_on
    end if;
  end process;

  channels : for n in 0 to 3 generate
    signal da, dc : signed(8 downto 0) := (others => '0');
    signal a, c : words_t(1 to 4) := (others => (others => '0'));
    signal ht, hb : small_product_t := SMALL_ZERO;
    signal pt, pb, top, bottom, difference, vertical, result : fp32_t := (others => '0');
    signal ta, ba, ea, sa : aligned_t := ALIGNED_ZERO;
    signal ts, bs, es, ss : sum_t := SUM_ZERO;
    signal vp : product_t := PRODUCT_ZERO;
    signal vn, ptn, pbn, topn, botn, dn, rn : fp32_rnd_t := FP32_RND_INIT;
    signal top_delay : words_t(1 to 7) := (others => (others => '0'));
  begin
    process(clk)
    begin
      if rising_edge(clk) then
        -- 1: The two integer differences and the base conversions are parallel.
        da <= signed('0' & i_b(8*n+7 downto 8*n)) - signed('0' & i_a(8*n+7 downto 8*n));
        dc <= signed('0' & i_d(8*n+7 downto 8*n)) - signed('0' & i_c(8*n+7 downto 8*n));
        a(1) <= int_to_fp('0', unsigned(i_a(8*n+7 downto 8*n)));
        c(1) <= int_to_fp('0', unsigned(i_c(8*n+7 downto 8*n)));
        for k in 2 to 4 loop a(k) <= a(k-1); c(k) <= c(k-1); end loop;
        -- 2..4: Two 8 x 24 products. Normalize and round each product.
        ht <= small_product(da, fx); hb <= small_product(dc, fx);
        ptn <= norm(ht); pbn <= norm(hb);
        pt <= rounded(ptn); pb <= rounded(pbn);
        -- 5..8: The two horizontal add paths remain independent.
        ta <= align(a(4), pt, '0'); ba <= align(c(4), pb, '0');
        ts <= add(ta); bs <= add(ba);
        topn <= norm(ts); botn <= norm(bs);
        top <= rounded(topn); bottom <= rounded(botn);
        -- 9..12: Both horizontal results are required here.
        ea <= align(bottom, top, '1'); es <= add(ea); dn <= norm(es); difference <= rounded(dn);
        -- 13..15: Exact vertical product, with a separate binary32 rounding.
        vp <= product(difference, y(12)); vn <= normalize(vp); vertical <= rounded(vn);
        top_delay(1) <= top;
        for k in 2 to 7 loop top_delay(k) <= top_delay(k-1); end loop;
        -- 16..19: Final sum. Do not replace these operations with an FMA.
        sa <= align(top_delay(7), vertical, '0'); ss <= add(sa); rn <= norm(ss); result <= rounded(rn);
        -- 20: Convert the channel directly into the output register.
        if valid(19) = '1' then o_texel(8*n+7 downto 8*n) <= round_final(result); end if;
      end if;
    end process;
  end generate;
end architecture;
