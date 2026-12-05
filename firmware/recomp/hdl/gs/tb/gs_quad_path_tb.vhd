-------------------------------------------------------------------------------
-- Title      : Test of gs_quad_path: 4 pixel lanes, banked store, independent memory model
-- File       : gs_quad_path_tb.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- The testbench fills the frame and the Z region with random words through the host
-- port. Then it draws NPRIM primitives. Each primitive is a sweep over all quads of a
-- W x H rectangle with random masks, colours and Z values. Between two primitives the
-- testbench waits for o_idle. The model computes each pixel in quad order:
--   Z test (ZTE = 1, GEQUAL): the vertex Z is clamped to the format maximum, the old Z
--   is cut to the format width. Pass if new >= old. A pixel that fails writes nothing.
--   Z write if ZTE = 1 and ZMSK = 0. ZTE = 0: no Z test, no Z write.
--   Blend (ABE = 1, A = Cs, B = Cd, C = As, D = Cd): ((Cs - Cd) * As) >> 7 + Cd for R,
--   G and B (arithmetic shift), COLCLAMP = 1. Alpha = source alpha.
--   Formats: PSMCT32, PSMCT24 (byte 3 stays), PSMCT16 and PSMCT16S (5-5-5-1, Cd = 5 bits
--   shifted up by 3), PSMZ32, PSMZ24, PSMZ16, PSMZ16S.
--   FBMSK: a 1 keeps the old bit. 16-bit formats use the mask bits 31, 23..19, 15..11, 7..3.
-- The byte addresses come from an own copy of the GS rules (pages 64 x 32 and 64 x 64,
-- block, column, word), not from gs_addr. At the end the testbench reads all words of
-- both regions and compares them with the model.
-- PERF line: quads and clocks from the first handshake to o_idle of each primitive.
-- NEG = true: the model uses a wrong alpha (negative control, the test must fail).
-- NOWAIT = true: the next primitive follows without a wait for o_idle (test of the quad
-- scoreboard). With SB = false in the DUT the test must fail. H = 2 gives one quad line,
-- thus the next primitive reads the quads that the last primitive writes.
-- PAGED = true: the start memory goes into the DDR model (axi_mem), the DUT reads the pages on
-- a miss. At the end a flush writes all dirty frames, and the testbench compares the DDR model.
-- PF_DY > 0 (PAGED): at the start of quad row y the testbench gives prefetch hints for the frame
-- and the Z pages of row y + PF_DY if that row is the first row of a page band (the next
-- primitive after the last row). A hint that the DUT does not take is lost.
-- TEX = true: the quads go through gs_quad_tex (texture of 64 x 64 texels at page TPAGE, TBW = 1,
-- PSMCT32 or PSMCT16 (TPSM), REPEAT). Texture coordinate of pixel (x, y) in 1/16 texel:
-- u = x * SU + U0, v = y * SV + V0 (random for each primitive). BILIN = true: 4 texels and the
-- fractions u mod 16 / 16, v mod 16 / 16, else texel 0 and fractions 0. The model computes the
-- mix exactly with integers (the fractions have 4 bits, thus the float steps of the CPU GS are
-- exact), then TFX (TFX, TCC) with the quad colour as the vertex colour. The result is the
-- source colour of the pixel model. TNEG = true: the model uses a wrong fraction (must fail).
-- CPORT = true: before each primitive 300 random client requests (reads and writes with byte
-- and nibble masks, back to back) go to the client port. Reads compare with the model. At the end
-- the testbench reads all words back through the client port. With TEX the texture pages get no
-- client writes. CNEG = true: the model ignores the nibble mask (must fail). With NOWAIT the burst
-- waits for o_idle, because client reads are not in order with the quads (as in gs_core).
-- LFRAMES_B: the last LFRAMES_B local frames are in BRAM.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.axi_mem_pkg.all;
use work.axi_mem_store.all;

entity gs_quad_path_tb is
  generic (
    NB      : positive := 8;
    ROTATE  : boolean := true;
    RD_PIPE : natural := 1;
    FPSM    : natural := 16#00#;   -- 16#00#, 16#01#, 16#02#, 16#0A#
    ZPSM    : natural := 16#0#;    -- 16#0# (Z32), 16#1# (Z24), 16#2# (Z16), 16#A# (Z16S)
    FBMSK   : natural := 0;        -- FRAME FBMSK (31 bits max. in a natural)
    ZBPAGE  : natural := 5;        -- Z page (FBP page is 0). NB = 8: other page mod 4 gives no conflict
    ABE     : boolean := true;
    ZTE     : boolean := true;
    W       : natural := 128;      -- multiple of 2, FBW = W / 64 rounded up
    H       : natural := 64;       -- multiple of 64 for 16-bit formats
    NPRIM   : natural := 3;
    SEED    : natural := 1;
    NEG     : boolean := false;
    SB      : boolean := true;         -- quad scoreboard of the DUT
    NOWAIT  : boolean := false;        -- true: no wait for o_idle between the primitives
    PAGED   : boolean := false;        -- page table and DDR model (axi_mem_model)
    LFRAMES : positive := 16;          -- local frames of the DUT (PAGED: fewer frames give misses)
    LFRAMES_B : natural := 0;          -- the last LFRAMES_B local frames are in BRAM
    AXI_LAT : natural := 12;           -- maximum latency of the DDR model
    AXI_GAP : natural := 30;           -- gaps of the DDR model in percent
    PF_DY   : natural := 0;            -- prefetch hints: rows ahead (0: no hints)
    PF_AGE  : natural := 256;
    TEX     : boolean := false;        -- gs_quad_tex in front of the DUT
    TPSM    : natural := 16#00#;       -- texture: 16#00# or 16#02#
    TPAGE   : natural := 12;
    BILIN   : boolean := true;
    TFX     : natural := 0;
    TCC     : boolean := true;
    TWIDE   : boolean := true;         -- line-wide texture port (gs_quad_path TLINE)
    TFW     : positive := 4;           -- gs_quad_tex FW: words of each L1 fill response
    TNEG    : boolean := false;        -- the model uses fx + 1/16 (negative control of the texture path)
    CPORT   : boolean := false;        -- client port: random reads and writes before each primitive, read back
    CNEG    : boolean := false         -- client port: the model ignores the nibble mask (negative control)
  );
end entity gs_quad_path_tb;

architecture test of gs_quad_path_tb is
  constant FBW : natural := (W + 63) / 64;
  constant F16 : boolean := FPSM = 16#02# or FPSM = 16#0A#;
  constant Z16 : boolean := ZPSM = 16#2# or ZPSM = 16#A#;
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal iv, ordy, conf, idle, hwe, hre, hv : std_logic := '0';
  signal c_v, c_we, c_rdy, c_rv : std_logic := '0';
  signal c_addr : std_logic_vector(19 downto 0) := (others => '0');
  signal c_wd, c_rd : std_logic_vector(31 downto 0) := (others => '0');
  signal c_be : std_logic_vector(3 downto 0) := (others => '1');
  signal c_nm : std_logic_vector(7 downto 0) := (others => '1');
  signal ix, iy : std_logic_vector(10 downto 0) := (others => '0');
  signal imask : std_logic_vector(3 downto 0) := (others => '0');
  signal irgba, iz : std_logic_vector(127 downto 0) := (others => '0');
  signal itaddr : std_logic_vector(319 downto 0) := (others => '0');
  signal itlo : std_logic_vector(31 downto 0) := (others => '0');
  signal itmask : std_logic_vector(15 downto 0) := (others => '0');
  signal ifx, ify : std_logic_vector(127 downto 0) := (others => '0');
  -- DUT input (from the testbench or from gs_quad_tex)
  signal q_v, q_rdy, tidle, t_v, t_rdy, t_rsp, tcc_s, inval : std_logic := '0';
  signal q_x, q_y : std_logic_vector(10 downto 0);
  signal q_m : std_logic_vector(3 downto 0);
  signal q_rgba, q_z : std_logic_vector(127 downto 0);
  signal t_addr : std_logic_vector(19 downto 0);
  signal t_data, ctm : std_logic_vector(31 downto 0);
  signal t_line : std_logic_vector(511 downto 0);
  constant T16 : boolean := TPSM = 16#02#;
  signal ev_f1 : std_logic_vector(3 downto 0) := (others => '0');
  signal ev_f2, ev_w : std_logic := '0';
  signal n_f1, n_f2, n_w : natural := 0;
  signal haddr : std_logic_vector(19 downto 0) := (others => '0');
  signal hwd, hrd : std_logic_vector(31 downto 0) := (others => '0');
  signal zte_s, abe_s : std_logic;
  signal cycles : natural := 0;
  signal flush, flush_done : std_logic := '0';
  signal cmiss, cwb, cpf : std_logic_vector(31 downto 0);
  signal pfv, pfr : std_logic := '0';
  signal pfp : std_logic_vector(8 downto 0) := (others => '0');
  signal araddr, awaddr : std_logic_vector(31 downto 0);
  signal arlen, awlen : std_logic_vector(7 downto 0);
  signal arsize, awsize : std_logic_vector(2 downto 0);
  signal arburst, awburst, rresp, bresp : std_logic_vector(1 downto 0);
  signal arvalid, arready, rlast, rvalid, rready, awvalid, awready, wlast, wvalid, wready, bvalid, bready : std_logic;
  signal rdata, wdata : std_logic_vector(127 downto 0);
  signal wstrb : std_logic_vector(15 downto 0);

  type mem_t is array (0 to 2 ** 15 - 1) of std_logic_vector(31 downto 0);   -- 16 pages

  -- byte address of a pixel (gs_addr rules, own copy). b16: 16-bit layout, s16: PSMCT16S order
  function baddrw (page0 : natural; x, y : natural; zbuf, b16, s16 : boolean; bw : natural) return natural is
    variable px, py : unsigned(10 downto 0);
    variable blk : unsigned(4 downto 0);
    variable inner : unsigned(12 downto 0);
    variable page : natural;
  begin
    px := to_unsigned(x mod 64, 11);
    if b16 then
      py := to_unsigned(y mod 64, 11);
      if s16 then blk := px(5) & py(4) & py(5) & px(4) & py(3);
      else blk := py(5) & px(5) & py(4) & px(4) & py(3); end if;
      if zbuf then blk := blk xor "11000"; end if;
      inner := blk & py(2) & py(1) & px(2) & px(1) & py(0) & px(0) & px(3) & '0';
      page := page0 + (y / 64) * bw + x / 64;
    else
      py := to_unsigned(y mod 32, 11);
      blk := px(5) & py(4) & px(4) & py(3) & px(3);
      if zbuf then blk := blk xor "11000"; end if;
      inner := blk & py(2) & py(1) & px(2) & px(1) & py(0) & px(0) & "00";
      page := page0 + (y / 32) * bw + x / 64;
    end if;
    return page * 8192 + to_integer(inner);
  end function;
  function baddr (page0 : natural; x, y : natural; zbuf, b16, s16 : boolean) return natural is
  begin
    return baddrw(page0, x, y, zbuf, b16, s16, FBW);
  end function;
  -- IEEE single of k / 16 (k = 0 .. 15)
  function frac16 (k : natural) return std_logic_vector is
    variable m : natural := 0;
    variable r : unsigned(31 downto 0) := (others => '0');
  begin
    if k = 0 then return x"00000000"; end if;
    for b in 0 to 3 loop if (k / 2 ** b) mod 2 = 1 then m := b; end if; end loop;
    r(30 downto 23) := to_unsigned(127 + m - 4, 8);
    r(22 downto 0) := shift_left(to_unsigned(k, 23), 23 - m);
    return std_logic_vector(r);
  end function;
  function clamp8 (v : integer) return natural is
  begin
    if v < 0 then return 0; elsif v > 255 then return 255; else return v; end if;
  end function;

  -- xorshift32
  procedure rnd (variable s : inout unsigned(31 downto 0); variable r : out unsigned(31 downto 0)) is
    variable t : unsigned(31 downto 0);
  begin
    t := s; t := t xor shift_left(t, 13); t := t xor shift_right(t, 17); t := t xor shift_left(t, 5);
    s := t; r := t;
  end procedure;
begin
  clk <= not clk after 2.5 ns;
  zte_s <= '1' when ZTE else '0';
  abe_s <= '1' when ABE else '0';

  dut : entity work.gs_quad_path
    generic map (NB => NB, ROTATE => ROTATE, FRAMES => LFRAMES, FRAMES_B => LFRAMES_B, RD_PIPE => RD_PIPE, SB => SB, PAGED => PAGED,
      PF_AGE => PF_AGE, TLINE => TWIDE)
    port map (clk => clk, rst => rst, i_valid => q_v, o_ready => q_rdy, i_x => q_x, i_y => q_y,
      i_mask => q_m, i_rgba => q_rgba, i_z => q_z,
      i_t_valid => t_v, i_t_addr => t_addr, o_t_ready => t_rdy, o_t_rsp => t_rsp, o_t_data => t_data, o_t_line => t_line,
      o_cnt_tmiss => ctm,
      i_fbp => std_logic_vector(to_unsigned(0, 14)), i_zbp => std_logic_vector(to_unsigned(32 * ZBPAGE, 14)),
      i_fbw => std_logic_vector(to_unsigned(FBW, 6)),
      i_fpsm => std_logic_vector(to_unsigned(FPSM, 6)), i_zpsm => std_logic_vector(to_unsigned(ZPSM, 4)),
      i_fbmsk => std_logic_vector(to_unsigned(FBMSK, 32)), i_zte => zte_s, i_ztst => "10", i_zmsk => '0',
      i_abe => abe_s, i_a_sel => "00", i_b_sel => "01", i_c_sel => "00", i_d_sel => "01", i_fix => x"80",
      i_c_valid => c_v, o_c_ready => c_rdy, i_c_we => c_we, i_c_addr => c_addr, i_c_wdata => c_wd, i_c_be => c_be,
      i_c_nmask => c_nm, o_c_rvalid => c_rv, o_c_rdata => c_rd,
      i_colclamp => '1', o_conf => conf, o_idle => idle, i_h_we => hwe, i_h_re => hre,
      i_h_addr => haddr, i_h_wd => hwd, o_h_valid => hv, o_h_rd => hrd,
      i_flush => flush, o_flush_done => flush_done, o_cnt_miss => cmiss, o_cnt_wb => cwb, o_cnt_pf => cpf,
      i_pf_valid => pfv, i_pf_page => pfp, o_pf_ready => pfr,
      o_axi_araddr => araddr, o_axi_arlen => arlen, o_axi_arsize => arsize, o_axi_arburst => arburst,
      o_axi_arvalid => arvalid, i_axi_arready => arready, i_axi_rdata => rdata, i_axi_rlast => rlast,
      i_axi_rvalid => rvalid, o_axi_rready => rready, o_axi_awaddr => awaddr, o_axi_awlen => awlen,
      o_axi_awsize => awsize, o_axi_awburst => awburst, o_axi_awvalid => awvalid, i_axi_awready => awready,
      o_axi_wdata => wdata, o_axi_wstrb => wstrb, o_axi_wlast => wlast, o_axi_wvalid => wvalid,
      i_axi_wready => wready, i_axi_bvalid => bvalid, o_axi_bready => bready);

  tcc_s <= '1' when TCC else '0';
  g_tex : if TEX generate
    u_qt : entity work.gs_quad_tex
      generic map (WIDE => TWIDE, FW => TFW)
      port map (clk => clk, rst => rst, i_valid => iv, o_ready => ordy, i_x => ix, i_y => iy, i_mask => imask,
        i_rgba => irgba, i_z => iz, i_taddr => itaddr, i_tlo => itlo, i_tmask => itmask, i_fx => ifx, i_fy => ify,
        i_psm => std_logic_vector(to_unsigned(TPSM, 6)), i_tcc => tcc_s, i_tfx => std_logic_vector(to_unsigned(TFX, 2)),
        i_ta0 => x"20", i_aem => '0', i_ta1 => x"90", i_inval => inval,
        o_valid => q_v, i_ready => q_rdy, o_x => q_x, o_y => q_y, o_mask => q_m, o_rgba => q_rgba, o_z => q_z,
        o_m_valid => t_v, o_m_addr => t_addr, i_m_ready => t_rdy, i_m_rsp => t_rsp, i_m_data => t_data, i_m_line => t_line,
        o_idle => tidle, o_ev_fill1 => ev_f1, o_ev_fill2 => ev_f2, o_ev_wait => ev_w);
  end generate;
  g_notex : if not TEX generate
    q_v <= iv; ordy <= q_rdy; q_x <= ix; q_y <= iy; q_m <= imask; q_rgba <= irgba; q_z <= iz; tidle <= '1';
  end generate;

  u_ddr : entity work.axi_mem_model
    generic map (SEED => SEED, MAX_LAT => AXI_LAT, GAP_PCT => AXI_GAP)
    port map (clk => clk, i_axi_araddr => araddr, i_axi_arlen => arlen, i_axi_arsize => arsize,
      i_axi_arburst => arburst, i_axi_arvalid => arvalid, o_axi_arready => arready, o_axi_rdata => rdata,
      o_axi_rresp => rresp, o_axi_rlast => rlast, o_axi_rvalid => rvalid, i_axi_rready => rready,
      i_axi_awaddr => awaddr, i_axi_awlen => awlen, i_axi_awsize => awsize, i_axi_awburst => awburst,
      i_axi_awvalid => awvalid, o_axi_awready => awready, i_axi_wdata => wdata, i_axi_wstrb => wstrb,
      i_axi_wlast => wlast, i_axi_wvalid => wvalid, o_axi_wready => wready, o_axi_bresp => bresp,
      o_axi_bvalid => bvalid, i_axi_bready => bready, o_rd_bytes => open, o_wr_bytes => open,
      o_wr_strb_bytes => open);

  process (clk)
    variable n : natural;
  begin
    if rising_edge(clk) then
      cycles <= cycles + 1;
      n := n_f1;
      for l in 0 to 3 loop if ev_f1(l) = '1' then n := n + 1; end if; end loop;
      n_f1 <= n;
      if ev_f2 = '1' then n_f2 <= n_f2 + 1; end if;
      if ev_w = '1' then n_w <= n_w + 1; end if;
    end if;
  end process;

  process
    variable mem : mem_t := (others => (others => '0'));
    variable s : unsigned(31 downto 0) := to_unsigned(123456789 + SEED * 7919, 32);
    variable r : unsigned(31 downto 0);
    variable fa, za, t0, nq, total_q, total_c, errors, checks : natural := 0;
    variable cs, cd, al, v, va : integer;
    variable col, zv, oldf, oldz, nf, word, msk : std_logic_vector(31 downto 0);
    variable hn, ho, k16 : std_logic_vector(15 downto 0);
    variable zmax, zold, znew : unsigned(31 downto 0);
    variable hi : boolean;
    variable m : std_logic_vector(3 downto 0);
    variable qr, qz : std_logic_vector(127 downto 0);
    procedure tick is begin wait until rising_edge(clk); wait for 1 ns; end procedure;
    variable y2, p2, bh : natural;
    variable su, sv, u0, v0, uu, vv, ta, kx, ky : natural;
    variable top, bot, o256 : integer;
    type c4_t is array (0 to 3) of std_logic_vector(31 downto 0);
    variable tx : c4_t;
    variable tcol : c4_t;
    variable ta_v : std_logic_vector(319 downto 0) := (others => '0');
    variable tl_v : std_logic_vector(31 downto 0) := (others => '0');
    variable tm_v : std_logic_vector(15 downto 0) := (others => '0');
    variable fx_v, fy_v : std_logic_vector(127 downto 0) := (others => '0');
    variable c16 : std_logic_vector(15 downto 0);
    variable tc, vc : integer;
    variable ch : std_logic_vector(31 downto 0);
    -- client port: n random requests back to back (reads compare with the model in the order of the reads)
    type cexp_t is array (0 to 63) of std_logic_vector(31 downto 0);
    variable cexp : cexp_t;
    variable crp, cwp, cpend, csent, cads : natural;
    variable cr : unsigned(31 downto 0);
    variable cop_we : std_logic;
    variable cop_a : natural;
    variable cop_d : std_logic_vector(31 downto 0);
    variable cop_be : std_logic_vector(3 downto 0);
    variable cop_nm : std_logic_vector(7 downto 0);
    variable chs : boolean;
    variable cword : std_logic_vector(31 downto 0);
    procedure c_new is
    begin
      rnd(s, cr); cop_we := cr(0);
      -- a small address set gives many read-after-write cases
      if cr(1) = '1' then cop_a := to_integer(cr(6 downto 2)) + 2048 * to_integer(cr(10 downto 7));
      else cop_a := to_integer(cr(25 downto 11)); end if;
      rnd(s, cr); cop_d := std_logic_vector(cr);
      rnd(s, cr); cop_be := std_logic_vector(cr(3 downto 0)); cop_nm := std_logic_vector(cr(11 downto 4));
      if cr(12) = '1' then cop_be := "1111"; cop_nm := x"FF"; end if;
      -- the texture pages stay constant (gs_quad_tex has no write snoop, see its coherence rule)
      if TEX and cop_a / 2048 >= TPAGE and cop_a / 2048 <= TPAGE + 1 then cop_we := '0'; end if;
    end procedure;
    procedure c_burst (n : natural) is
      variable r0 : std_logic_vector(31 downto 0);
    begin
      csent := 0; cpend := 0; crp := 0; cwp := 0;
      c_new;
      while csent < n or cpend > 0 loop
        if csent < n then
          c_v <= '1'; c_we <= cop_we; c_addr <= std_logic_vector(to_unsigned(cop_a, 20));
          c_wd <= cop_d; c_be <= cop_be; c_nm <= cop_nm;
        else
          c_v <= '0';
        end if;
        wait until rising_edge(clk);
        chs := c_v = '1' and c_rdy = '1';
        wait for 1 ns;
        if c_rv = '1' then
          checks := checks + 1;
          if cpend = 0 or c_rd /= cexp(crp) then
            if errors < 10 then report "client read: dut " & to_hstring(c_rd) & " expected " & to_hstring(cexp(crp)) severity error; end if;
            errors := errors + 1;
          end if;
          crp := (crp + 1) mod 64; cpend := cpend - 1;
        end if;
        if chs then
          if cop_we = '1' then
            r0 := mem(cop_a);
            for k in 0 to 7 loop
              if cop_be(k / 2) = '1' and (cop_nm(k) = '1' or CNEG) then r0(4 * k + 3 downto 4 * k) := cop_d(4 * k + 3 downto 4 * k); end if;
            end loop;
            mem(cop_a) := r0;
          else
            cexp(cwp) := mem(cop_a); cwp := (cwp + 1) mod 64; cpend := cpend + 1;
          end if;
          csent := csent + 1;
          c_new;
        end if;
      end loop;
      c_v <= '0';
    end procedure;
    procedure hint (pg : natural) is
    begin
      pfv <= '1'; pfp <= std_logic_vector(to_unsigned(pg, 9));
      tick; pfv <= '0';
    end procedure;
  begin
    for k in 0 to 7 loop tick; end loop;
    rst <= '0'; tick;
    msk := std_logic_vector(to_unsigned(FBMSK, 32));
    k16 := msk(31) & msk(23 downto 19) & msk(15 downto 11) & msk(7 downto 3);
    if ZPSM = 16#1# then zmax := x"00FFFFFF"; elsif Z16 then zmax := x"0000FFFF"; else zmax := x"FFFFFFFF"; end if;
    -- initial memory: all words of the 16 pages. Z pages: small old Z, many pixels pass
    for a2 in 0 to 16 * 2048 - 1 loop
      rnd(s, r);
      if a2 >= ZBPAGE * 2048 and not (TEX and a2 >= TPAGE * 2048) then r := r and x"00FF00FF"; end if;
      mem(a2) := std_logic_vector(r);
      if PAGED then
        axi_mem.set(a2, std_logic_vector(r));
      else
        hwe <= '1'; haddr <= std_logic_vector(to_unsigned(a2, 20)); hwd <= std_logic_vector(r);
        tick;
      end if;
    end loop;
    hwe <= '0'; tick;
    for prim in 1 to NPRIM loop
      if CPORT then
        -- client reads are not in order with the quads (port rule). gs_core starts a primitive of the
        -- other path only at i_q_idle, thus with NOWAIT the burst also waits for o_idle.
        if NOWAIT then
          iv <= '0';
          loop tick; exit when idle = '1' and tidle = '1'; end loop;
        end if;
        c_burst(300);
      end if;
      nq := 0;
      rnd(s, r); su := 8 + to_integer(r(3 downto 0)); sv := 8 + to_integer(r(7 downto 4));
      u0 := to_integer(r(17 downto 8)); v0 := to_integer(r(27 downto 18));
      if not NOWAIT or prim = 1 then t0 := 0; end if;
      for qy in 0 to H / 2 - 1 loop
        -- prefetch hints for the page band of row y + PF_DY
        if PAGED and PF_DY > 0 then
          y2 := 2 * qy + PF_DY; p2 := prim;
          if y2 >= H then y2 := y2 - H; p2 := prim + 1; end if;
          if p2 <= NPRIM then
            iv <= '0';
            if F16 then bh := 64; else bh := 32; end if;
            if y2 mod bh = 0 then
              for xc in 0 to FBW - 1 loop hint(baddr(0, 64 * xc, y2, false, F16, false) / 8192); end loop;
            end if;
            if Z16 then bh := 64; else bh := 32; end if;
            if ZTE and y2 mod bh = 0 then
              for xc in 0 to FBW - 1 loop hint(baddr(ZBPAGE, 64 * xc, y2, true, Z16, false) / 8192); end loop;
            end if;
          end if;
        end if;
        for qx in 0 to W / 2 - 1 loop
          rnd(s, r);
          m := std_logic_vector(r(3 downto 0));
          if r(7 downto 4) < 10 then m := "1111"; end if;     -- most quads full
          for p in 0 to 3 loop
            rnd(s, r); qr(32 * p + 31 downto 32 * p) := std_logic_vector(r);
            rnd(s, r);
            if r(31) = '1' then r := r and x"0001FFFF"; end if;   -- Z values near the 16-bit range
            qz(32 * p + 31 downto 32 * p) := std_logic_vector(r);
          end loop;
          -- texture of the quad (TEX): addresses, fractions, model colour
          if TEX then
            ta_v := (others => '0'); tl_v := (others => '0'); tm_v := (others => '0');
            fx_v := (others => '0'); fy_v := (others => '0');
            for p in 0 to 3 loop
              uu := (2 * qx + p mod 2) * su + u0; vv := (2 * qy + p / 2) * sv + v0;
              kx := uu mod 16; ky := vv mod 16;
              if not BILIN then kx := 0; ky := 0; end if;
              fx_v(32 * p + 31 downto 32 * p) := frac16(kx); fy_v(32 * p + 31 downto 32 * p) := frac16(ky);
              if TNEG and kx < 15 then kx := kx + 1; end if;   -- the DUT has the true fraction
              for k in 0 to 3 loop
                ta := baddrw(TPAGE, (uu / 16 + k mod 2) mod 64, (vv / 16 + k / 2) mod 64, false, T16, false, 1);
                ta_v(20 * (4 * p + k) + 19 downto 20 * (4 * p + k)) := std_logic_vector(to_unsigned(ta / 4, 20));
                tl_v(2 * (4 * p + k) + 1 downto 2 * (4 * p + k)) := std_logic_vector(to_unsigned(ta mod 4, 2));
                if T16 then
                  if (ta / 2) mod 2 = 1 then c16 := mem(ta / 4)(31 downto 16); else c16 := mem(ta / 4)(15 downto 0); end if;
                  ch(7 downto 0) := c16(4 downto 0) & "000"; ch(15 downto 8) := c16(9 downto 5) & "000";
                  ch(23 downto 16) := c16(14 downto 10) & "000";
                  if c16(15) = '1' then ch(31 downto 24) := x"90"; else ch(31 downto 24) := x"20"; end if;
                  tx(k) := ch;
                else
                  tx(k) := mem(ta / 4);
                end if;
              end loop;
              if m(p) = '1' then
                if BILIN then tm_v(4 * p + 3 downto 4 * p) := "1111"; else tm_v(4 * p + 3 downto 4 * p) := "0001"; end if;
              end if;
              -- mix (units of 1/16 and 1/256), then TFX
              for c in 0 to 3 loop
                top := to_integer(unsigned(tx(0)(8 * c + 7 downto 8 * c))) * 16 +
                       (to_integer(unsigned(tx(1)(8 * c + 7 downto 8 * c))) - to_integer(unsigned(tx(0)(8 * c + 7 downto 8 * c)))) * kx;
                bot := to_integer(unsigned(tx(2)(8 * c + 7 downto 8 * c))) * 16 +
                       (to_integer(unsigned(tx(3)(8 * c + 7 downto 8 * c))) - to_integer(unsigned(tx(2)(8 * c + 7 downto 8 * c)))) * kx;
                if not BILIN then top := to_integer(unsigned(tx(0)(8 * c + 7 downto 8 * c))) * 16; bot := top; end if;
                o256 := top * 16 + (bot - top) * ky;
                tc := (o256 + 128) / 256;
                vc := to_integer(unsigned(qr(32 * p + 8 * c + 7 downto 32 * p + 8 * c)));
                va := to_integer(unsigned(qr(32 * p + 31 downto 32 * p + 24)));
                if c < 3 then
                  if TFX = 1 then v := tc;
                  elsif TFX = 0 then v := clamp8((tc * vc) / 128);
                  else v := clamp8((tc * vc) / 128 + va); end if;
                else
                  if not TCC then v := va;
                  elsif TFX = 0 then v := clamp8((tc * va) / 128);
                  elsif TFX = 2 then v := clamp8(tc + va);
                  else v := tc; end if;
                end if;
                tcol(p)(8 * c + 7 downto 8 * c) := std_logic_vector(to_unsigned(v, 8));
              end loop;
            end loop;
          end if;
          -- model, quad order, pixel order inside the quad
          for p in 0 to 3 loop
            if m(p) = '1' then
              fa := baddr(0, 2 * qx + p mod 2, 2 * qy + p / 2, false, F16, FPSM = 16#0A#);
              za := baddr(ZBPAGE, 2 * qx + p mod 2, 2 * qy + p / 2, true, Z16, ZPSM = 16#A#);
              col := qr(32 * p + 31 downto 32 * p); zv := qz(32 * p + 31 downto 32 * p);
              if TEX then col := tcol(p); end if;
              oldf := mem(fa / 4); oldz := mem(za / 4);
              znew := unsigned(zv);
              if znew > zmax then znew := zmax; end if;
              if Z16 then
                if (za / 2) mod 2 = 1 then zold := x"0000" & unsigned(oldz(31 downto 16));
                else zold := x"0000" & unsigned(oldz(15 downto 0)); end if;
              else
                zold := unsigned(oldz) and zmax;
              end if;
              if not ZTE or znew >= zold then
                hi := (fa / 2) mod 2 = 1;
                if F16 then
                  if hi then ho := oldf(31 downto 16); else ho := oldf(15 downto 0); end if;
                  word := x"00" & ho(14 downto 10) & "000" & ho(9 downto 5) & "000" & ho(4 downto 0) & "000";
                else
                  word := oldf;
                end if;
                nf := col;
                if ABE then
                  al := to_integer(unsigned(col(31 downto 24)));
                  if NEG then al := (al + 1) mod 256; end if;
                  for c in 0 to 2 loop
                    cs := to_integer(unsigned(col(8 * c + 7 downto 8 * c)));
                    cd := to_integer(unsigned(word(8 * c + 7 downto 8 * c)));
                    v := to_integer(shift_right(to_signed((cs - cd) * al, 20), 7)) + cd;
                    if v < 0 then v := 0; elsif v > 255 then v := 255; end if;
                    nf(8 * c + 7 downto 8 * c) := std_logic_vector(to_unsigned(v, 8));
                  end loop;
                end if;
                if F16 then
                  hn := nf(31) & nf(23 downto 19) & nf(15 downto 11) & nf(7 downto 3);
                  hn := (hn and not k16) or (ho and k16);
                  if hi then mem(fa / 4)(31 downto 16) := hn; else mem(fa / 4)(15 downto 0) := hn; end if;
                else
                  nf := (nf and not msk) or (oldf and msk);
                  if FPSM = 16#01# then mem(fa / 4)(23 downto 0) := nf(23 downto 0);
                  else mem(fa / 4) := nf; end if;
                end if;
                if ZTE then   -- ZTE = 0: no Z write (gs_ztest rule 5)
                  if Z16 then
                    if (za / 2) mod 2 = 1 then mem(za / 4)(31 downto 16) := std_logic_vector(znew(15 downto 0));
                    else mem(za / 4)(15 downto 0) := std_logic_vector(znew(15 downto 0)); end if;
                  elsif ZPSM = 16#1# then mem(za / 4)(23 downto 0) := std_logic_vector(znew(23 downto 0));
                  else mem(za / 4) := std_logic_vector(znew); end if;
                end if;
              end if;
            end if;
          end loop;
          -- drive the quad
          iv <= '1'; ix <= std_logic_vector(to_unsigned(2 * qx, 11)); iy <= std_logic_vector(to_unsigned(2 * qy, 11));
          imask <= m; irgba <= qr; iz <= qz;
          itaddr <= ta_v; itlo <= tl_v; itmask <= tm_v; ifx <= fx_v; ify <= fy_v;
          loop
            wait until rising_edge(clk);
            exit when ordy = '1';
          end loop;
          if nq = 0 and (not NOWAIT or prim = 1) then t0 := cycles; end if;
          nq := nq + 1;
          wait for 1 ns;
        end loop;
      end loop;
      if not NOWAIT or prim = NPRIM then
        iv <= '0';
        loop tick; exit when idle = '1' and tidle = '1'; end loop;
      end if;
      report "PERF quad_path prim=" & integer'image(prim) & " quads=" & integer'image(nq) &
        " clocks=" & integer'image(cycles - t0) & " conf=" & std_logic'image(conf);
      total_q := total_q + nq;
      if not NOWAIT then total_c := total_c + cycles - t0; elsif prim = NPRIM then total_c := cycles - t0; end if;
    end loop;
    -- read back all words of the 16 pages and compare (PAGED: flush, then the DDR model)
    if PAGED then
      flush <= '1'; tick; flush <= '0';
      loop tick; exit when flush_done = '1'; end loop;
      report "PERF quad_path paged misses=" & integer'image(to_integer(unsigned(cmiss))) &
        " writebacks=" & integer'image(to_integer(unsigned(cwb))) &
        " prefetches=" & integer'image(to_integer(unsigned(cpf)));
    end if;
    if CPORT then
      -- read back through the client port (one read in each clock if the banks are free)
      loop exit when idle = '1'; tick; end loop;
      cpend := 0; crp := 0; cwp := 0; cads := 0;
      while cads < 16 * 2048 or cpend > 0 loop
        if cads < 16 * 2048 then
          c_v <= '1'; c_we <= '0'; c_addr <= std_logic_vector(to_unsigned(cads, 20));
        else
          c_v <= '0';
        end if;
        wait until rising_edge(clk);
        chs := c_v = '1' and c_rdy = '1';
        wait for 1 ns;
        if c_rv = '1' then
          checks := checks + 1;
          if c_rd /= cexp(crp) then
            if errors < 10 then report "client read back: dut " & to_hstring(c_rd) & " expected " & to_hstring(cexp(crp)) severity error; end if;
            errors := errors + 1;
          end if;
          crp := (crp + 1) mod 64; cpend := cpend - 1;
        end if;
        if chs then
          cexp(cwp) := mem(cads); cwp := (cwp + 1) mod 64; cpend := cpend + 1; cads := cads + 1;
        end if;
      end loop;
      c_v <= '0';
    end if;
    for a2 in 0 to 16 * 2048 - 1 loop
      if PAGED then
        word := axi_mem.get(a2);
      else
        hre <= '1'; haddr <= std_logic_vector(to_unsigned(a2, 20));
        tick; hre <= '0';
        loop exit when hv = '1'; tick; end loop;
        word := hrd;
      end if;
      checks := checks + 1;
      if word /= mem(a2) then
        if errors < 10 then
          report "mismatch word " & integer'image(a2) & " dut=" & to_hstring(word) &
            " model=" & to_hstring(mem(a2)) severity error;
        end if;
        errors := errors + 1;
      end if;
    end loop;
    if TEX then
      report "PERF quad_tex lane_fills=" & integer'image(n_f1) & " buffer_fills=" & integer'image(n_f2) &
        " input_waits=" & integer'image(n_w);
    end if;
    report "PERF quad_path total quads=" & integer'image(total_q) & " clocks=" & integer'image(total_c) &
      " pixels_per_clock_x1000=" & integer'image(4000 * total_q / total_c);
    if errors = 0 then
      report "PASS gs_quad_path_tb checks=" & integer'image(checks);
    else
      report "FAIL gs_quad_path_tb errors=" & integer'image(errors) severity failure;
    end if;
    finish;
  end process;
end architecture test;
