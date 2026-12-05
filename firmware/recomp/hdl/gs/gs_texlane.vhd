-------------------------------------------------------------------------------
-- Title      : GS texture lane: bilinear sample of one pixel in each clock (PLAN_PERFORMANCE S5)
-- File       : gs_texlane.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-11
-------------------------------------------------------------------------------
-- Description:
-- One texture lane of the tile stage of the textured triangle (gs_ttile). The lane gives the colour of a
-- pixel after the bilinear filter and the texture function. It has the units of the texel pipeline of
-- gs_core: gs_texlin_addr (QUAD, FASTSUB), a texture cache gs_texc with line fills, and gs_texture
-- (LIN_DIRECT, LIN_SHORT). Thus the colour is the colour of the pixel path of gs_core.
-- Flow: i_valid with the floats i_s, i_t (the outputs of gs_dda_eval) and the pixel colour i_rgba.
--   The lane has no back pressure at the input. The user keeps fewer than D samples in the lane (from i_valid
--   to o_valid). o_valid gives the colours in the order of the samples. The output has no back pressure.
--   A cache miss stops the samples behind it until the line is in the cache.
-- Registers: the lane gets each register write of the texture unit of gs_core in the same clock (i_reg_we,
--   i_reg_addr, i_reg_data) and the CLUT words on i_mem_data (the signal of gs_core for its texture unit).
--   The lane must be empty at a write. Then its texture unit does the same steps as the unit of gs_core.
-- Nearest filter (i_lin = '0'): the address unit is gs_tex, the cache reads one word, and the texture unit takes
--   the nearest way. With FST the 12.4 coordinate is in i_s(15 downto 0) and i_t(15 downto 0). i_lin must be the
--   TEX1 MMAG bit of the context of the sample. The lane must be empty at a change of i_lin.
-- Sample values: i_ctx, i_fst, i_lin, i_tex0 and i_clamp must be stable while a sample is in the lane.
-- Fill port: one request for each line of 16 words (o_fl_valid, o_fl_addr, i_fl_ready), the response on
--   i_fl_rsp with i_fl_data. Coherence: the inputs i_wr_*, i_wr2_* and i_inval of gs_texc (see its header).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texlane is
  generic (
    TEX_COMPACT : boolean := true;
    LIN_FIXED   : boolean := true;
    D           : positive := 128;                    -- entries of each FIFO, more than the samples in the lane
    SET_BITS    : natural range 2 to 7 := 5;          -- 2 ** SET_BITS sets of 4 lines in the cache (gs_texc, K175)
    PREF        : boolean := false;                   -- true: prefetch of the next line for nearest samples (gs_texc, K182)
    LOOK        : natural := 0;                       -- look ahead: up to LOOK quads of the address FIFO before the cache (K183)
    SBUF        : boolean := false                    -- (needs LOOK > 0) line buffer of 2 lines that the lane loads before the cache fill
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;
    -- register writes and CLUT words of the texture unit
    i_reg_we    : in  std_logic;
    i_reg_addr  : in  std_logic_vector(7 downto 0);
    i_reg_data  : in  std_logic_vector(63 downto 0);
    i_mem_data  : in  std_logic_vector(31 downto 0);
    o_ready     : out std_logic;
    o_mem_valid : out std_logic;
    -- values of the primitive
    i_ctx       : in  std_logic;
    i_fst       : in  std_logic;
    i_lin       : in  std_logic := '1';                -- '1' bilinear filter, '0' nearest filter (TEX1 MMAG of the context)
    i_clut      : in  std_logic := '1';                -- '1': i_mem_data is a CLUT word of the load of gs_core
    i_tex0      : in  std_logic_vector(63 downto 0);
    i_clamp     : in  std_logic_vector(63 downto 0);
    -- sample
    i_valid     : in  std_logic;
    i_s         : in  std_logic_vector(31 downto 0);
    i_t         : in  std_logic_vector(31 downto 0);
    i_rgba      : in  std_logic_vector(31 downto 0);
    o_valid     : out std_logic;
    o_rgba      : out std_logic_vector(31 downto 0);
    o_empty     : out std_logic;
    -- fill port
    o_fl_valid  : out std_logic;
    o_fl_addr   : out std_logic_vector(19 downto 0);
    i_fl_ready  : in  std_logic;
    i_fl_rsp    : in  std_logic;
    i_fl_data   : in  std_logic_vector(511 downto 0);
    -- coherence
    i_wr_valid  : in  std_logic;
    i_wr_addr   : in  std_logic_vector(19 downto 0);
    i_wr2_valid : in  std_logic;
    i_wr2_addr  : in  std_logic_vector(19 downto 0);
    i_inval     : in  std_logic;
    -- events for counters
    o_ev_fill   : out std_logic;
    o_ev_wait   : out std_logic
  );
end entity gs_texlane;

architecture rtl of gs_texlane is
  type m1_t is array (0 to D - 1) of std_logic_vector(95 downto 0);    -- colour, t, s
  type aq_t is array (0 to D - 1) of std_logic_vector(79 downto 0);
  type lq_t is array (0 to D - 1) of std_logic_vector(75 downto 0);
  type w_t  is array (0 to D - 1) of std_logic_vector(127 downto 0);
  signal m1_fifo : m1_t := (others => (others => '0'));
  signal aq_fifo : aq_t := (others => (others => '0'));
  signal lq_fifo : lq_t := (others => (others => '0'));
  signal w_fifo  : w_t  := (others => (others => '0'));
  signal m1_wr, m1_rd, aq_wr, aq_rd, lq_wr, lq_rd, w_wr, w_rd : natural range 0 to D - 1 := 0;
  signal aq_count, w_count : natural range 0 to D := 0;
  signal cnt     : natural range 0 to 2 * D := 0;                      -- samples from i_valid to o_valid
  signal m1_head : std_logic_vector(95 downto 0);
  signal lq_head : std_logic_vector(75 downto 0);
  signal al_valid : std_logic;
  signal al_fx, al_fy : std_logic_vector(31 downto 0);
  signal al_q    : std_logic_vector(87 downto 0);
  signal al_nib  : std_logic_vector(3 downto 0);
  signal tc_take, tc_ready, tc_valid : std_logic;
  signal tc_data : std_logic_vector(127 downto 0);
  signal inj     : std_logic;
  signal b_ready, b_ov : std_logic;
  signal b_r, b_g, b_b, b_a : std_logic_vector(7 downto 0);
  signal ax_valid : std_logic;
  signal ax_addr  : std_logic_vector(21 downto 0);
  signal al_go, ax_go : std_logic;
  signal tmask    : std_logic_vector(3 downto 0);
  type wdel_t is array (1 to 4) of std_logic_vector(31 downto 0);
  signal wdel     : wdel_t := (others => (others => '0'));
  signal mdat     : std_logic_vector(31 downto 0);
  signal c_rd_valid, c_rd_ready, c_rsp_valid : std_logic;
  signal c_rd_addr : std_logic_vector(19 downto 0);
  signal c_rsp_line : std_logic_vector(511 downto 0);
  signal f_line   : std_logic_vector(511 downto 0) := (others => '0');
  signal f_acc    : natural range 0 to 4 := 0;      -- accepted requests of the fill in progress
  signal f_rsp    : natural range 0 to 3 := 0;      -- group of the next response
  signal f_have   : std_logic := '0';               -- f_line has the line of the fill
  -- look ahead (LOOK > 0): la_a is the quad la_ptr - 1 of the address FIFO, la_pos quads after aq_rd
  signal la_v     : std_logic := '0';
  signal la_a     : std_logic_vector(79 downto 0) := (others => '0');
  signal la_ptr   : natural range 0 to D - 1 := 0;
  signal la_pos   : natural range 0 to D := 0;
  signal la_take  : std_logic;
  signal la_tk    : std_logic := '0';               -- tc_take of the clock before (timing: not from S1 of the cache)
  -- line buffer (SBUF): 2 lines that the lane loaded for a hint of the cache
  type sbd_t is array (0 to 1) of std_logic_vector(511 downto 0);
  type sbl_t is array (0 to 1) of std_logic_vector(15 downto 0);
  signal hint_v   : std_logic_vector(1 downto 0);
  signal hint_la  : std_logic_vector(31 downto 0);
  signal hint_vr  : std_logic_vector(1 downto 0) := "00";   -- the hints of the clock before (timing)
  signal hint_lar : std_logic_vector(31 downto 0) := (others => '0');
  signal sb_v, sb_have, sb_poi : std_logic_vector(1 downto 0) := "00";
  signal sb_la    : sbl_t := (others => (others => '0'));
  signal sb_data  : sbd_t := (others => (others => '0'));
  signal sb_out   : std_logic := '0';               -- the request of the fill port is for the line buffer
  signal sb_oi    : natural range 0 to 1 := 0;      -- its entry
  signal sb_rr    : natural range 0 to 1 := 0;
  signal sb_serve : std_logic;                      -- the first request of the cache fill takes a line of the buffer
  signal sb_si    : natural range 0 to 1;
  signal sb_drop  : std_logic_vector(1 downto 0);   -- a poisoned line of the request of the cache leaves the buffer
  signal sb_req   : std_logic;                      -- the line buffer sends a request on the fill port
  signal sb_rla   : std_logic_vector(15 downto 0);
  signal sb_ri    : natural range 0 to 1;
  signal c_wait   : std_logic;                      -- the first request of the cache waits for the buffer
begin

  al_go <= i_valid and i_lin;
  ax_go <= i_valid and not i_lin;
  tmask <= "1111" when i_lin = '1' else "0001";
  -- nearest filter: the address unit of gs_core (3 clocks). The word of the sample goes to the texture unit 4
  -- clocks after the injection (wdel), as in gs_core. A CLUT load uses the word of gs_core.
  mdat  <= i_mem_data when i_clut = '1' else wdel(4);

  atx : entity work.gs_tex
    port map (
      clk => clk, i_valid => ax_go, i_fst => i_fst,
      i_u => i_s(15 downto 0), i_v => i_t(15 downto 0), i_s => i_s, i_t => i_t,
      i_tex0 => i_tex0, i_clamp => i_clamp,
      o_valid => ax_valid, o_x => open, o_y => open, o_addr => ax_addr, o_nibble => open, o_size => open);

  alx : entity work.gs_texlin_addr
    generic map (QUAD => true, FASTSUB => true)
    port map (
      clk => clk, i_valid => al_go, i_fst => i_fst, i_fstf => i_fst,
      i_u => (others => '0'), i_v => (others => '0'), i_s => i_s, i_t => i_t,
      i_tex0 => i_tex0, i_clamp => i_clamp, i_side => "0",
      o_valid => al_valid, o_k => open, o_x => open, o_y => open, o_addr => open, o_nibble => open, o_size => open,
      o_fx => al_fx, o_fy => al_fy, o_side => open, o_quad_addr => al_q, o_quad_nib => al_nib);

  tc_take <= '1' when aq_count > 0 and tc_ready = '1' else '0';

  tcache : entity work.gs_texc
    generic map (SET_BITS => SET_BITS, WUPD => false, FW => 4, PREF => PREF, LOOK => LOOK > 0)
    port map (
      clk => clk, rst => rst, i_valid => tc_take, o_ready => tc_ready, i_addr => aq_fifo(aq_rd),
      i_mask => tmask, i_nc => '0', i_go => '1', o_valid => tc_valid, o_data => tc_data,
      o_rd_valid => c_rd_valid, o_rd_addr => c_rd_addr, i_rd_ready => c_rd_ready, i_rsp_valid => c_rsp_valid,
      i_rsp_data => (others => '0'), i_wr_valid => i_wr_valid, i_wr_addr => i_wr_addr, i_inval => i_inval,
      o_ev_done => open, o_ev_fill => o_ev_fill, o_ev_dir => open, o_ev_wait => o_ev_wait,
      i_rsp_line => c_rsp_line, i_wr2_valid => i_wr2_valid, i_wr2_addr => i_wr2_addr,
      i_la_valid => la_v, i_la_addr => la_a, i_la_mask => tmask, o_la_take => la_take,
      o_hint_v => hint_v, o_hint_la => hint_la);

  -- Look ahead (LOOK > 0): a second read pointer walks the address FIFO before aq_rd, at most LOOK quads. gs_texc
  -- takes a quad when its lines are in the cache or on the way, else it puts the first missing line into its
  -- prefetch register. Thus a miss of a later quad fills while the quads before it hit (K183).
  -- Timing: the pointer uses tc_take of the clock before (la_tk), not the S1 stage of the cache. Thus it can show
  -- a quad that goes into the cache in this clock. This has no effect on the result, only on the prefetch.
  g_look : if LOOK > 0 generate
    p_look : process (clk)
      variable pos : natural range 0 to D;
      variable ptr : natural range 0 to D - 1;
      variable v   : std_logic;
      variable ld  : boolean;
    begin
      if rising_edge(clk) then
        pos := la_pos; ptr := la_ptr; v := la_v; ld := true;
        if v = '1' and la_take = '1' then v := '0'; end if;
        if la_tk = '1' then
          if pos = 0 then
            ptr := (ptr + 1) mod D;       -- la_ptr stays at aq_rd
            ld  := false;
          else
            pos := pos - 1;
            if pos = 0 then v := '0'; end if;  -- the look ahead quad goes into the cache now
          end if;
        end if;
        if ld and v = '0' and pos < LOOK and pos + 1 < aq_count then
          la_a <= aq_fifo(ptr);
          v    := '1';
          ptr  := (ptr + 1) mod D;
          pos  := pos + 1;
        end if;
        la_v <= v; la_ptr <= ptr; la_pos <= pos;
        la_tk <= tc_take;
        if rst = '1' then
          la_v <= '0'; la_ptr <= 0; la_pos <= 0; la_tk <= '0';
        end if;
      end if;
    end process p_look;
  end generate g_look;

  -- Fill of the cache: the cache asks for 4 groups of 4 words (FW = 4, thus each data copy needs 4 block RAMs and
  -- not 16). The first request of a fill goes to the fill port (one line of 16 words). The lane accepts the 3
  -- other requests itself. It keeps the line of the response and gives the 4 groups in 4 clocks.
  -- Line buffer (SBUF): the first request of a cache fill takes the line from the buffer when the buffer has it
  -- (not poisoned), or waits while the buffer loads it. Else it goes to the fill port as before. The buffer sends
  -- a request for a hint line of the cache (pq first, then the look ahead line) when the fill port has no request.
  -- A write into a line of the buffer from the clock of its request poisons the line (the order rule of the line
  -- port, see gs_core), and i_inval poisons all lines.
  -- Timing: the buffer uses the hints of the clock before (hint_vr, hint_lar). A request for a line that is in the
  -- buffer already does not occur, because the compare with sb_la uses the new entry.
  p_sb : process (all)
    variable m : std_logic_vector(1 downto 0);
    variable h : std_logic_vector(15 downto 0);
    variable hv : boolean;
  begin
    sb_serve <= '0'; sb_si <= 0; c_wait <= '0'; sb_drop <= "00"; sb_req <= '0'; sb_rla <= (others => '0'); sb_ri <= sb_rr;
    if SBUF then
      for i in 0 to 1 loop
        if sb_v(i) = '1' and sb_la(i) = c_rd_addr(19 downto 4) then m(i) := '1'; else m(i) := '0'; end if;
      end loop;
      if c_rd_valid = '1' and f_acc = 0 then
        for i in 0 to 1 loop
          if m(i) = '1' then
            if sb_have(i) = '1' and sb_poi(i) = '0' then
              sb_serve <= '1'; sb_si <= i;
            elsif sb_have(i) = '1' then
              sb_drop(i) <= '1'; c_wait <= '1';
            else
              c_wait <= '1';
            end if;
          end if;
        end loop;
        if sb_out = '1' then c_wait <= '1'; end if;
      elsif sb_out = '0' and f_acc = 0 and f_have = '0' then
        hv := false; h := (others => '0');
        if hint_vr(0) = '1' then h := hint_lar(15 downto 0); hv := true;
        elsif hint_vr(1) = '1' then h := hint_lar(31 downto 16); hv := true; end if;
        for i in 0 to 1 loop
          if sb_v(i) = '1' and sb_la(i) = h then hv := false; end if;
        end loop;
        if hv then
          sb_req <= '1'; sb_rla <= h;
          if sb_v(0) = '0' then sb_ri <= 0; elsif sb_v(1) = '0' then sb_ri <= 1; else sb_ri <= sb_rr; end if;
        end if;
      end if;
    end if;
  end process p_sb;

  o_fl_valid <= sb_req when SBUF and sb_req = '1' else
                c_rd_valid and not sb_serve and not c_wait when f_acc = 0 else '0';
  o_fl_addr  <= sb_rla & "0000" when SBUF and sb_req = '1' else c_rd_addr;
  c_rd_ready <= '1' when sb_serve = '1' else
                i_fl_ready and not c_wait when f_acc = 0 else '1';
  c_rsp_valid <= '1' when f_have = '1' and f_rsp < f_acc else '0';
  p_rsl : process (all)
  begin
    c_rsp_line <= (others => '0');
    c_rsp_line(127 downto 0) <= f_line(128 * f_rsp + 127 downto 128 * f_rsp);
  end process p_rsl;
  p_fill : process (clk)
  begin
    if rising_edge(clk) then
      if c_rd_valid = '1' and c_rd_ready = '1' then
        f_acc <= f_acc + 1;
      end if;
      if SBUF and sb_serve = '1' then
        f_line <= sb_data(sb_si);
        f_have <= '1';
      end if;
      if i_fl_rsp = '1' and not (SBUF and sb_out = '1') then
        f_line <= i_fl_data;
        f_have <= '1';
      end if;
      hint_vr <= hint_v; hint_lar <= hint_la;
      if SBUF then
        -- line buffer
        if i_fl_rsp = '1' and sb_out = '1' then
          sb_data(sb_oi) <= i_fl_data;
          sb_have(sb_oi) <= '1';
          sb_out <= '0';
        end if;
        if sb_req = '1' and i_fl_ready = '1' then
          sb_out <= '1'; sb_oi <= sb_ri;
          sb_v(sb_ri) <= '1'; sb_have(sb_ri) <= '0'; sb_poi(sb_ri) <= '0'; sb_la(sb_ri) <= sb_rla;
          sb_rr <= 1 - sb_ri;
          if (i_wr_valid = '1' and i_wr_addr(19 downto 4) = sb_rla) or (i_wr2_valid = '1' and i_wr2_addr(19 downto 4) = sb_rla) or i_inval = '1' then
            sb_poi(sb_ri) <= '1';
          end if;
        end if;
        for i in 0 to 1 loop
          if sb_v(i) = '1' and ((i_wr_valid = '1' and i_wr_addr(19 downto 4) = sb_la(i)) or
                                (i_wr2_valid = '1' and i_wr2_addr(19 downto 4) = sb_la(i)) or i_inval = '1') then
            sb_poi(i) <= '1';
          end if;
          if (sb_serve = '1' and sb_si = i) or sb_drop(i) = '1' then
            sb_v(i) <= '0';
          end if;
        end loop;
      end if;
      if c_rsp_valid = '1' then
        if f_rsp = 3 then
          f_rsp <= 0; f_acc <= 0; f_have <= '0';
        else
          f_rsp <= f_rsp + 1;
        end if;
      end if;
      if rst = '1' then
        f_acc <= 0; f_rsp <= 0; f_have <= '0';
        sb_v <= "00"; sb_out <= '0';
      end if;
    end if;
  end process p_fill;

  m1_head <= m1_fifo(m1_rd);
  lq_head <= lq_fifo(lq_rd);
  inj     <= '1' when w_count > 0 and b_ready = '1' else '0';

  tex : entity work.gs_texture
    generic map (MEM_LATENCY => 1, LINEAR => true, KEEP_CBP => true, QUAD => true, LIN_COMPACT => TEX_COMPACT,
                 LIN_FIXED => LIN_FIXED, LIN_DIRECT => true, LIN_SHORT => true)
    port map (
      clk => clk, rst => rst,
      i_reg_we => i_reg_we, i_reg_addr => i_reg_addr, i_reg_data => i_reg_data, o_ready => b_ready,
      i_valid => inj, i_ctx => i_ctx, i_fst => i_fst, i_fstf => i_fst,
      i_u => m1_head(15 downto 0), i_v => m1_head(47 downto 32), i_s => m1_head(31 downto 0), i_t => m1_head(63 downto 32),
      i_r => m1_head(71 downto 64), i_g => m1_head(79 downto 72), i_b => m1_head(87 downto 80), i_a => m1_head(95 downto 88),
      o_valid => b_ov, o_r => b_r, o_g => b_g, o_b => b_b, o_a => b_a,
      o_mem_valid => o_mem_valid, o_mem_addr => open, i_mem_data => mdat, i_mem_quad => w_fifo(w_rd),
      i_lin_fx => lq_head(75 downto 44), i_lin_fy => lq_head(43 downto 12), i_lin_alo => lq_head(11 downto 4),
      i_lin_nib => lq_head(3 downto 0),
      o_conflict => open, o_dec_valid => open, o_dec_load => open, o_mix => open);

  o_ready <= b_ready;
  o_valid <= b_ov;
  o_rgba  <= b_a & b_b & b_g & b_r;
  o_empty <= '1' when cnt = 0 else '0';

  p_lane : process (clk)
    variable n_aq, n_w : natural range 0 to D;
    variable n : natural range 0 to 2 * D;
  begin
    if rising_edge(clk) then
      n_aq := aq_count; n_w := w_count; n := cnt;
      if i_valid = '1' then
        m1_fifo(m1_wr) <= i_rgba & i_t & i_s;
        m1_wr <= (m1_wr + 1) mod D;
        n := n + 1;
      end if;
      if al_valid = '1' then
        aq_fifo(aq_wr) <= al_q(87 downto 68) & al_q(65 downto 46) & al_q(43 downto 24) & al_q(21 downto 2);
        aq_wr <= (aq_wr + 1) mod D;
        n_aq  := n_aq + 1;
        lq_fifo(lq_wr) <= al_fx & al_fy & al_q(67 downto 66) & al_q(45 downto 44) & al_q(23 downto 22) & al_q(1 downto 0) & al_nib;
        lq_wr <= (lq_wr + 1) mod D;
      end if;
      if ax_valid = '1' then                           -- nearest filter: one word in lane 0, an LQ entry that is not used
        aq_fifo(aq_wr) <= x"000000000000000" & ax_addr(21 downto 2);
        aq_wr <= (aq_wr + 1) mod D;
        n_aq  := n_aq + 1;
        lq_fifo(lq_wr) <= (others => '0');
        lq_wr <= (lq_wr + 1) mod D;
      end if;
      wdel(1) <= w_fifo(w_rd)(31 downto 0);
      for i in 2 to 4 loop
        wdel(i) <= wdel(i - 1);
      end loop;
      if tc_take = '1' then
        aq_rd <= (aq_rd + 1) mod D;
        n_aq  := n_aq - 1;
      end if;
      if tc_valid = '1' then
        w_fifo(w_wr) <= tc_data;
        w_wr <= (w_wr + 1) mod D;
        n_w  := n_w + 1;
      end if;
      if inj = '1' then
        w_rd  <= (w_rd + 1) mod D;
        n_w   := n_w - 1;
        m1_rd <= (m1_rd + 1) mod D;
        lq_rd <= (lq_rd + 1) mod D;
      end if;
      if b_ov = '1' then
        n := n - 1;
      end if;
      aq_count <= n_aq; w_count <= n_w; cnt <= n;
      if rst = '1' then
        m1_wr <= 0; m1_rd <= 0; aq_wr <= 0; aq_rd <= 0; lq_wr <= 0; lq_rd <= 0; w_wr <= 0; w_rd <= 0;
        aq_count <= 0; w_count <= 0; cnt <= 0;
      end if;
    end if;
  end process p_lane;
end architecture rtl;
