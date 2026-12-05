-------------------------------------------------------------------------------
-- Title      : GS texture sampler: gs_tex, gs_clut and gs_texfn in one unit (PLAN M5)
-- File       : gs_texture.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Connects the texture units of the GS study to one sampler. The unit takes the
-- register writes of the texture registers and one sample for each clock. It gives
-- the textured colour RGBA of the sample (nearest filter, or the bilinear filter if the
-- generic LINEAR is true). The rules are the rules of
-- the CPU GS of ps2-native-recomp (runtime/src/gs/raster.cpp and gs.cpp). The unit
-- does not copy the other units. It instantiates gs_tex, gs_clut and gs_texfn (and, if LINEAR is
-- true, gs_texlin_addr, gs_texlin and a second gs_texfn).
--
-- Register interface (i_reg_we, i_reg_addr, i_reg_data): the unit decodes these
-- GS register addresses and ignores all other addresses.
--   0x06, 0x07  TEX0_1, TEX0_2         0x16, 0x17  TEX2_1, TEX2_2
--   0x08, 0x09  CLAMP_1, CLAMP_2       0x1C  TEXCLUT       0x3B  TEXA
--   0x14, 0x15  TEX1_1, TEX1_2 (only bit 5, MMAG, counts: see the bilinear filter below)
-- A TEX2 write changes only the PSM bits and the CLUT bits (63..37) of TEX0 of the
-- same context. The mask is the mask of the CPU GS (0xFFFFFFE003F00000).
-- Send a register write and a sample in the same clock never.
-- Send a register write or a sample only while o_ready = '1'. A unit that is not
-- ready ignores the write or the sample. The testbench checks that o_ready works.
--
-- Sample interface (i_valid, i_ctx, i_fst, i_fstf, i_u, i_v, i_s, i_t, i_r, i_g, i_b, i_a):
--   i_ctx      the context of the sample (0: registers _1, 1: registers _2).
--   i_fst = 1  texture coordinate U and V (i_u, i_v: 16 bits, 12.4 fixed point,
--              the UV register).
--   i_fst = 0  texture coordinate S/Q and T/Q (i_s, i_t: IEEE single float). The
--              division by Q is not in this unit (see gs_tex). The caller uses Q = 1
--              for Q = 0, as the CPU GS does.
--   i_fstf = 1 (with i_fst = 1, bilinear samples only) i_s and i_t are the floats s and t of the
--              CPU GS before the division by 16. The sprite and triangle units give them with a
--              fraction below 1/16. The nearest filter ignores i_fstf and uses i_u and i_v.
--   i_r .. i_a the vertex colour. The value 0x80 is 1.0.
-- The unit takes TEX0, CLAMP and TEXA of the context at the clock of the sample.
-- Later writes do not change a sample that the unit has taken.
--
-- Output (o_valid, o_r, o_g, o_b, o_a): the textured colour. It goes to gs_ptest.
--
-- Wait rule for a TEX0 or TEX2 write (CLUT load):
--   1. The unit takes the write. o_ready goes to '0' in the next clock.
--   2. The unit waits until all samples that it took before have left the pipeline.
--      The CLUT lookup of these samples needs the old CLUT.
--   3. The unit gives the write to gs_clut. gs_clut loads the CLUT or decides to
--      load nothing.
--   4. o_ready goes to '1' when gs_clut is ready. The unit takes the next sample.
-- All register writes wait for o_ready. Thus the order of the writes stays the same
-- as the order at the input. Example: a TEXCLUT write after a TEX0 write cannot
-- change the load of the TEX0 write.
--
-- Memory port (one read port for the texture and for the CLUT load):
--   o_mem_valid, o_mem_addr (word address, byte address / 4). i_mem_data shows the word
--   MEM_LATENCY clocks after o_mem_addr. The memory must accept one read in each
--   clock. The unit has no valid signal for the data.
--   Choice: one port with a fixed priority, the CLUT load first. The two readers
--   never read in the same clock, because a CLUT load starts only after the pipeline
--   is empty, and no sample enters while the load runs. o_conflict shows each clock
--   in which both readers ask for the memory. It is '0' in all valid use. The
--   address of the CLUT reader wins in such a clock.
-- Monitor: o_dec_valid and o_dec_load show the load decision of gs_clut. The decision comes
--   after the write of TEX0 or TEX2 has left the wait for an empty pipeline.
--
-- Pipeline of one sample (L is MEM_LATENCY):
--   gs_tex 3 clocks, memory read L clocks, gs_texfn 4 clocks (including the CLUT lookup).
--   If clock edge n takes a sample, o_* is valid after clock edge n + L + 6.
--   The latency is L + 7 clocks. Each clock can take a new sample. No stall in the pipeline.
--
-- Bilinear filter (generic LINEAR = true, TEX1 bit 5 MMAG = 1 in the context of the sample):
--   The CPU GS (raster.cpp, sample) filters if MMAG = 1. It does not look at MMIN (no MIP levels, no
--   LOD). A sample with MMAG = 0 goes the nearest way above, with the same latency as before.
--   The bilinear way: gs_texlin_addr gives 4 texel coordinates and the fractions, the unit reads
--   4 words (4 beats in 4 consecutive clocks on o_mem_valid and o_mem_addr), gs_texfn decodes each
--   word (the CLUT lookup and TEXA, with TFX = DECAL and TCC = 1: the result is the texel of the
--   CPU GS function fetch), gs_texlin mixes the 4 texels (float rule of the CPU GS) and a second gs_texfn
--   does the TFX function (the vertex colour, TFX and TCC) with the mixed texel.
--   Rate: o_ready goes to '0' for 3 clocks after each bilinear sample. A bilinear sample takes
--   4 clocks (one pixel in 4 clocks, 4 memory reads for each pixel).
--   Latency: L + 82 clocks, if clock edge n takes the sample, o_* is valid after clock edge n + L + 81.
--   Memory: the beat k of the sample (k = 0 .. 3: the texels (x0, y0), (x0 + 1, y0), (x0, y0 + 1), (x0 + 1, y0 + 1))
--   shows its address on o_mem_addr after clock edge n + 15 + k. i_mem_data shows the word L clocks
--   after the address, as for the nearest filter. The unit has no valid signal for the data.
--   Filter mode rule: the nearest samples and the bilinear samples go through different paths with
--   different latencies. Change the filter mode (the TEX1 MMAG of the context that a sample uses) only
--   when the unit has no sample in the pipeline. Else the results can come in the wrong order and
--   o_mix shows it (one clock pulse). A TEX1 write does not wait for the pipeline.
--   QUAD = true (PLAN M9f): the bilinear way takes one sample in each clock. i_mem_quad shows the 4 words of a sample
--   L clocks after the address of beat 0, lane k is the word of beat k. o_mem_valid and o_mem_addr of the bilinear way
--   are not used. The 4 words get 4 own texel decoders, and gs_clut gives 4 more lookup ports.
--   Reset: a reset clears the registers of the unit. The bilinear way has about 100 clocks of pipeline. Thus
--   after a reset the unit holds o_ready at '0' for MEM_LATENCY + 100 clocks and removes all results of this way.
-- Limits:
--   - Bilinear filter: only with LINEAR = true, no MIP levels, no LOD, MMIN has no effect (as in the CPU GS).
--   - The other limits of gs_tex, gs_clut and gs_texfn apply (see their headers).
--   - The CLUT buffer of the unit has 512 words, as the CPU GS (not the 1 KiB of the GS).
--   - The unit does not check the frame buffer or the texture memory for an overlap.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_texture is
  generic (
    MEM_LATENCY : positive := 2;       -- clocks from o_mem_addr to i_mem_data
    LINEAR      : boolean  := false;   -- true: the bilinear filter (TEX1 MMAG = 1), more logic
    KEEP_CBP    : boolean  := false;   -- true: rst keeps CBP0 and CBP1 of gs_clut (CPU GS)
    QUAD        : boolean  := false;   -- true: bilinear way with one sample in each clock and i_mem_quad (PLAN M9f)
    LIN_COMPACT : boolean  := false;   -- true (QUAD only): compact filter of gs_texlin_q, 20 clocks instead of 51
    LIN_FIXED   : boolean  := false;   -- true (QUAD only): fixed point filter of gs_texlin_q, 4 clocks (PLAN D17, class R)
    LIN_SHORT   : boolean  := false;   -- true (QUAD only): the filter takes the texel colours before the TFX stage of the
                                       -- lanes, and the TFX of the mixed texel is 1 clock (gs_texfn FN_ONLY). 4 clocks less.
    LIN_DIRECT  : boolean  := false    -- true (QUAD only): the caller gives the fractions and the address bits of a bilinear
                                       -- sample (i_lin_*). The own address unit is not in the path (16 clocks less).
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                       -- synchronous reset
    -- register writes
    i_reg_we    : in  std_logic;
    i_reg_addr  : in  std_logic_vector(7 downto 0);
    i_reg_data  : in  std_logic_vector(63 downto 0);
    o_ready     : out std_logic;                       -- '1': the unit takes a write or a sample
    -- sample
    i_valid     : in  std_logic;
    i_ctx       : in  std_logic;
    i_fst       : in  std_logic;
    i_fstf      : in  std_logic := '0';                -- FST with the floats s and t in i_s and i_t (bilinear)
    i_u         : in  std_logic_vector(15 downto 0);
    i_v         : in  std_logic_vector(15 downto 0);
    i_s         : in  std_logic_vector(31 downto 0);
    i_t         : in  std_logic_vector(31 downto 0);
    i_r         : in  std_logic_vector(7 downto 0);
    i_g         : in  std_logic_vector(7 downto 0);
    i_b         : in  std_logic_vector(7 downto 0);
    i_a         : in  std_logic_vector(7 downto 0);
    -- textured colour
    o_valid     : out std_logic;
    o_r         : out std_logic_vector(7 downto 0);
    o_g         : out std_logic_vector(7 downto 0);
    o_b         : out std_logic_vector(7 downto 0);
    o_a         : out std_logic_vector(7 downto 0);
    -- GS memory, read port
    o_mem_valid : out std_logic;
    o_mem_addr  : out std_logic_vector(19 downto 0);
    i_mem_data  : in  std_logic_vector(31 downto 0);
    i_mem_quad  : in  std_logic_vector(127 downto 0) := (others => '0');  -- QUAD = true: the 4 words of a sample
    -- LIN_DIRECT = true: data of a bilinear sample in the clock of i_valid. The values are the outputs o_fx, o_fy,
    -- o_quad_nib and bits 1 to 0 of each lane of o_quad_addr of a gs_texlin_addr unit for the same sample.
    -- The 4 words of the sample must be on i_mem_quad in the clock after the unit takes the sample (MEM_LATENCY = 1).
    -- With LIN_SHORT the words must be on i_mem_quad in the clock of i_valid.
    i_lin_fx    : in  std_logic_vector(31 downto 0) := (others => '0');
    i_lin_fy    : in  std_logic_vector(31 downto 0) := (others => '0');
    i_lin_alo   : in  std_logic_vector(7 downto 0) := (others => '0');
    i_lin_nib   : in  std_logic_vector(3 downto 0) := (others => '0');
    o_conflict  : out std_logic;                       -- '1': both readers ask for the memory
    -- monitor: the load decision of gs_clut for each TEX0 or TEX2 write (one clock pulse)
    o_dec_valid : out std_logic;
    o_dec_load  : out std_logic;
    -- monitor: a sample came while the other filter way had samples in the pipeline (one clock pulse)
    o_mix       : out std_logic
  );
end entity gs_texture;

architecture rtl of gs_texture is

  constant TEX2_MASK : std_logic_vector(63 downto 0) := x"FFFFFFE003F00000";

  -- clocks after a reset in which the bilinear way can still have old samples (L + 82 clocks of latency)
  constant FLUSH_N   : natural := MEM_LATENCY + 100;

  -- Data of one sample that goes with it through the pipeline
  type ctx_t is record
    valid : std_logic;
    psm   : std_logic_vector(5 downto 0);
    tcc   : std_logic;
    tfx   : std_logic_vector(1 downto 0);
    cpsm  : std_logic_vector(3 downto 0);
    csa   : std_logic_vector(4 downto 0);
    ta0   : std_logic_vector(7 downto 0);
    aem   : std_logic;
    ta1   : std_logic_vector(7 downto 0);
    r     : std_logic_vector(7 downto 0);
    g     : std_logic_vector(7 downto 0);
    b     : std_logic_vector(7 downto 0);
    a     : std_logic_vector(7 downto 0);
  end record;
  constant CTX_IDLE : ctx_t := (
    valid => '0', psm => (others => '0'), tcc => '0', tfx => (others => '0'), cpsm => (others => '0'),
    csa => (others => '0'), ta0 => (others => '0'), aem => '0', ta1 => (others => '0'),
    r => (others => '0'), g => (others => '0'), b => (others => '0'), a => (others => '0'));
  type ctx_array_t is array (1 to MEM_LATENCY + 3) of ctx_t;
  type lo_t is record
    alo : std_logic_vector(1 downto 0);
    nib : std_logic;
  end record;
  type lo_array_t is array (1 to MEM_LATENCY) of lo_t;

  -- One beat of a bilinear sample (4 beats for each sample)
  type beat_t is record
    valid : std_logic;
    k     : std_logic_vector(1 downto 0);
    alo   : std_logic_vector(1 downto 0);
    nib   : std_logic;
    fx    : std_logic_vector(31 downto 0);
    fy    : std_logic_vector(31 downto 0);
    side  : std_logic_vector(66 downto 0);   -- psm, cpsm, csa, ta0, aem, ta1, tcc, tfx, vertex colour
  end record;
  constant BEAT_IDLE : beat_t := (valid => '0', k => "00", alo => "00", nib => '0', fx => (others => '0'),
                                  fy => (others => '0'), side => (others => '0'));
  type beat_array_t is array (1 to MEM_LATENCY) of beat_t;
  type beat2_array_t is array (1 to 4) of beat_t;

  -- registers of the two contexts
  type reg64_array_t is array (0 to 1) of std_logic_vector(63 downto 0);
  signal tex0_r      : reg64_array_t := (others => (others => '0'));
  signal clamp_r     : reg64_array_t := (others => (others => '0'));
  signal texa_r      : std_logic_vector(63 downto 0) := (others => '0');
  signal texclut_we  : std_logic;

  -- write of TEX0 or TEX2 that waits for an empty pipeline
  signal pend        : std_logic := '0';
  signal pend_tex2   : std_logic := '0';
  signal pend_data   : std_logic_vector(63 downto 0) := (others => '0');
  signal rel_tex0    : std_logic := '0';       -- one clock: write to gs_clut
  signal rel_tex2    : std_logic := '0';
  signal inflight    : natural range 0 to 255 := 0;
  signal clut_ready  : std_logic;
  signal ready       : std_logic;

  -- the bilinear filter
  signal tex1_r      : reg64_array_t := (others => (others => '0'));
  signal lin_sel     : std_logic;                -- the sample goes the bilinear way
  signal take_f      : std_logic;                -- the sample goes the nearest way
  signal take_l      : std_logic;
  signal lin_wait    : natural range 0 to 3 := 0;
  signal lkq_four    : std_logic_vector(3 downto 0)   := (others => '0');
  signal lkq_csa     : std_logic_vector(15 downto 0)  := (others => '0');
  signal lkq_idx     : std_logic_vector(31 downto 0)  := (others => '0');
  signal lkq_data    : std_logic_vector(127 downto 0);
  signal la_qaddr    : std_logic_vector(87 downto 0);
  signal la_qnib     : std_logic_vector(3 downto 0);
  signal flush       : natural range 0 to 255 := 0;
  signal inflight_l  : natural range 0 to 255 := 0;
  signal lin_done    : std_logic;                -- a bilinear sample leaves the unit
  signal fast_done   : std_logic;                -- a nearest sample leaves the unit
  signal la_valid    : std_logic;
  signal la_k        : std_logic_vector(1 downto 0);
  signal la_addr     : std_logic_vector(21 downto 0);
  signal la_nibble   : std_logic;
  signal la_fx       : std_logic_vector(31 downto 0);
  signal la_fy       : std_logic_vector(31 downto 0);
  signal la_side     : std_logic_vector(66 downto 0);
  signal ctx_side    : std_logic_vector(66 downto 0);
  signal bt_pipe     : beat_array_t := (others => BEAT_IDLE);
  signal bt2         : beat2_array_t := (others => BEAT_IDLE);
  signal lb          : beat_t;                   -- the beat that gs_texfn takes
  signal tl_valid    : std_logic;
  signal tl_texel    : std_logic_vector(31 downto 0);
  signal tl_side     : std_logic_vector(34 downto 0);
  signal fn2_valid   : std_logic;
  signal fn2_r       : std_logic_vector(7 downto 0);
  signal fn2_g       : std_logic_vector(7 downto 0);
  signal fn2_b       : std_logic_vector(7 downto 0);
  signal fn2_a       : std_logic_vector(7 downto 0);
  signal mix_r       : std_logic := '0';
  signal fn1_r       : std_logic_vector(7 downto 0);
  signal fn1_g       : std_logic_vector(7 downto 0);
  signal fn1_b       : std_logic_vector(7 downto 0);
  signal fn1_a       : std_logic_vector(7 downto 0);

  -- sample into gs_tex
  signal take        : std_logic;
  signal tex0_in     : std_logic_vector(63 downto 0);
  signal clamp_in    : std_logic_vector(63 downto 0);
  signal ctx_in      : ctx_t;
  signal ctx_pipe    : ctx_array_t := (others => CTX_IDLE);
  signal lo_pipe     : lo_array_t := (others => (alo => "00", nib => '0'));

  -- gs_tex output
  signal tx_valid    : std_logic;
  signal tx_addr     : std_logic_vector(21 downto 0);
  signal tx_nibble   : std_logic;

  -- memory
  signal clut_mvalid : std_logic;
  signal clut_maddr  : std_logic_vector(19 downto 0);

  -- gs_clut lookup
  signal lk_four     : std_logic;
  signal lk_csa      : std_logic_vector(3 downto 0);
  signal lk_idx      : std_logic_vector(7 downto 0);
  signal lk_data     : std_logic_vector(31 downto 0);

  -- gs_texfn
  signal fn_valid    : std_logic;
  signal fn_ctx      : ctx_t;
  signal fn_alo      : std_logic_vector(1 downto 0);
  signal fn_nib      : std_logic;

begin

  -- The bilinear way takes 4 clocks for each sample (lin_wait), and the unit waits after a reset (flush).
  ready   <= '1' when pend = '0' and rel_tex0 = '0' and rel_tex2 = '0' and clut_ready = '1' and lin_wait = 0 and flush = 0 else '0';
  o_ready <= ready;

  -- A sample goes into the pipeline only while the unit is ready.
  take    <= i_valid and ready;

  -- Filter of the sample: the bilinear way if TEX1 MMAG (bit 5) of the context is 1
  lin_sel <= '1' when LINEAR and ((i_ctx = '1' and tex1_r(1)(5) = '1') or (i_ctx = '0' and tex1_r(0)(5) = '1')) else '0';
  take_l  <= take and lin_sel;
  take_f  <= take and not lin_sel;

  ----------------------------------------------------------------------------
  -- Registers of the contexts, TEXA, and the write that waits for a CLUT load
  ----------------------------------------------------------------------------
  texclut_we <= '1' when i_reg_we = '1' and ready = '1' and i_reg_addr = x"1C" else '0';

  reg_proc : process (clk)
    variable c : natural range 0 to 1;
  begin
    if rising_edge(clk) then
      rel_tex0 <= '0';
      rel_tex2 <= '0';
      if rst = '1' then
        tex0_r    <= (others => (others => '0'));
        clamp_r   <= (others => (others => '0'));
        texa_r    <= (others => '0');
        tex1_r    <= (others => (others => '0'));
        pend      <= '0';
        pend_tex2 <= '0';
        inflight  <= 0;
        inflight_l <= 0;
        lin_wait  <= 0;
        if LINEAR then
          flush <= FLUSH_N;
        end if;
      else
        -- count of the samples in the pipeline
        if take_f = '1' and fast_done = '0' then
          inflight <= inflight + 1;
        elsif take_f = '0' and fast_done = '1' and inflight /= 0 then
          inflight <= inflight - 1;
        end if;
        -- count of the bilinear samples in the pipeline
        if take_l = '1' and lin_done = '0' then
          inflight_l <= inflight_l + 1;
        elsif take_l = '0' and lin_done = '1' and inflight_l /= 0 then
          inflight_l <= inflight_l - 1;
        end if;
        -- the bilinear way takes 4 clocks for each sample, and the wait after a reset
        if take_l = '1' and not QUAD then
          lin_wait <= 3;
        elsif lin_wait /= 0 then
          lin_wait <= lin_wait - 1;
        end if;
        if flush /= 0 then
          flush      <= flush - 1;
          inflight_l <= 0;
        end if;
        -- write of a register
        if i_reg_we = '1' and ready = '1' then
          case i_reg_addr is
            when x"06" | x"07" =>
              c := to_integer(unsigned(i_reg_addr(0 downto 0)));
              tex0_r(c)  <= i_reg_data;
              pend       <= '1';
              pend_tex2  <= '0';
              pend_data  <= i_reg_data;
            when x"16" | x"17" =>
              c := to_integer(unsigned(i_reg_addr(0 downto 0)));
              tex0_r(c)  <= (tex0_r(c) and not TEX2_MASK) or (i_reg_data and TEX2_MASK);
              pend       <= '1';
              pend_tex2  <= '1';
              pend_data  <= i_reg_data;
            when x"08" | x"09" =>
              c := to_integer(unsigned(i_reg_addr(0 downto 0)));
              clamp_r(c) <= i_reg_data;
            when x"14" | x"15" =>
              c := to_integer(unsigned(i_reg_addr(0 downto 0)));
              tex1_r(c)  <= i_reg_data;
            when x"3B" =>
              texa_r <= i_reg_data;
            when others =>
              null;
          end case;
        end if;
        -- release of the write when the pipeline is empty
        if pend = '1' and inflight = 0 and inflight_l = 0 then
          pend     <= '0';
          rel_tex0 <= not pend_tex2;
          rel_tex2 <= pend_tex2;
        end if;
      end if;
    end if;
  end process;

  ----------------------------------------------------------------------------
  -- Sample: registers of the context and data for the pipeline
  ----------------------------------------------------------------------------
  tex0_in  <= tex0_r(1) when i_ctx = '1' else tex0_r(0);
  clamp_in <= clamp_r(1) when i_ctx = '1' else clamp_r(0);

  ctx_in <= (
    valid => take_f,
    psm   => tex0_in(25 downto 20),
    tcc   => tex0_in(34),
    tfx   => tex0_in(36 downto 35),
    cpsm  => tex0_in(54 downto 51),
    csa   => tex0_in(60 downto 56),
    ta0   => texa_r(7 downto 0),
    aem   => texa_r(15),
    ta1   => texa_r(39 downto 32),
    r     => i_r,
    g     => i_g,
    b     => i_b,
    a     => i_a);

  u_tex : entity work.gs_tex
    port map (
      clk      => clk,
      i_valid  => take_f,
      i_fst    => i_fst,
      i_u      => i_u,
      i_v      => i_v,
      i_s      => i_s,
      i_t      => i_t,
      i_tex0   => tex0_in,
      i_clamp  => clamp_in,
      o_valid  => tx_valid,
      o_x      => open,
      o_y      => open,
      o_addr   => tx_addr,
      o_nibble => tx_nibble,
      o_size   => open
    );

  -- Delay of the sample data: 3 clocks for gs_tex, then MEM_LATENCY clocks for the memory
  pipe_proc : process (clk)
  begin
    if rising_edge(clk) then
      ctx_pipe(1) <= ctx_in;
      for i in 2 to MEM_LATENCY + 3 loop
        ctx_pipe(i) <= ctx_pipe(i - 1);
      end loop;
      lo_pipe(1) <= (alo => tx_addr(1 downto 0), nib => tx_nibble);
      for i in 2 to MEM_LATENCY loop
        lo_pipe(i) <= lo_pipe(i - 1);
      end loop;
      if rst = '1' then
        for i in 1 to MEM_LATENCY + 3 loop
          ctx_pipe(i).valid <= '0';
        end loop;
      end if;
    end if;
  end process;

  -- The texel decode takes the data of a nearest sample or of a beat of a bilinear sample. For a beat the
  -- unit makes the texel of the CPU GS function fetch: TFX = DECAL and TCC = 1 give the texel unchanged.
  lb     <= bt_pipe(MEM_LATENCY);
  fn_ctx <= ctx_pipe(MEM_LATENCY + 3) when lb.valid = '0' else (
    valid => '1',
    psm   => lb.side(66 downto 61),
    tcc   => '1',
    tfx   => "01",
    cpsm  => lb.side(60 downto 57),
    csa   => lb.side(56 downto 52),
    ta0   => lb.side(51 downto 44),
    aem   => lb.side(43),
    ta1   => lb.side(42 downto 35),
    r     => (others => '0'),
    g     => (others => '0'),
    b     => (others => '0'),
    a     => (others => '0'));
  fn_alo <= lo_pipe(MEM_LATENCY).alo when lb.valid = '0' else lb.alo;
  fn_nib <= lo_pipe(MEM_LATENCY).nib when lb.valid = '0' else lb.nib;

  ----------------------------------------------------------------------------
  -- One memory port for the texture and the CLUT load
  ----------------------------------------------------------------------------
  o_mem_valid <= clut_mvalid or tx_valid or la_valid;
  o_mem_addr  <= clut_maddr when clut_mvalid = '1' else la_addr(21 downto 2) when la_valid = '1' else tx_addr(21 downto 2);
  o_conflict  <= (clut_mvalid and (tx_valid or la_valid)) or (tx_valid and la_valid);

  ----------------------------------------------------------------------------
  -- CLUT load and lookup
  ----------------------------------------------------------------------------
  u_clut : entity work.gs_clut
    generic map (
      MEM_LATENCY => MEM_LATENCY,
      DEBUG_PORT  => false,
      KEEP_CBP    => KEEP_CBP,
      QUAD_LK     => QUAD
    )
    port map (
      clk          => clk,
      rst          => rst,
      i_tex0_we    => rel_tex0,
      i_tex0       => pend_data,
      i_tex2_we    => rel_tex2,
      i_tex2       => pend_data,
      i_texclut_we => texclut_we,
      i_texclut    => i_reg_data,
      o_ready      => clut_ready,
      o_dec_valid  => o_dec_valid,
      o_dec_load   => o_dec_load,
      o_done       => open,
      o_mem_valid  => clut_mvalid,
      o_mem_addr   => clut_maddr,
      i_mem_data   => i_mem_data,
      i_lk_four    => lk_four,
      i_lk_csa     => lk_csa,
      i_lk_idx     => lk_idx,
      o_lk_data    => lk_data,
      i_lkq_four   => lkq_four,
      i_lkq_csa    => lkq_csa,
      i_lkq_idx    => lkq_idx,
      o_lkq_data   => lkq_data,
      o_wr_valid   => open,
      o_wr_slot    => open,
      o_wr_data    => open,
      i_dbg_addr   => (others => '0'),
      o_dbg_data   => open
    );

  ----------------------------------------------------------------------------
  -- Texel decode, CLUT entry, TEXA and TFX
  ----------------------------------------------------------------------------
  u_fn : entity work.gs_texfn
    port map (
      clk       => clk,
      i_valid   => fn_ctx.valid,
      i_word    => i_mem_data,
      i_addr_lo => fn_alo,
      i_nibble  => fn_nib,
      i_psm     => fn_ctx.psm,
      i_tcc     => fn_ctx.tcc,
      i_tfx     => fn_ctx.tfx,
      i_cpsm    => fn_ctx.cpsm,
      i_csa     => fn_ctx.csa,
      i_ta0     => fn_ctx.ta0,
      i_aem     => fn_ctx.aem,
      i_ta1     => fn_ctx.ta1,
      i_r       => fn_ctx.r,
      i_g       => fn_ctx.g,
      i_b       => fn_ctx.b,
      i_a       => fn_ctx.a,
      o_lk_four => lk_four,
      o_lk_csa  => lk_csa,
      o_lk_idx  => lk_idx,
      i_lk_data => lk_data,
      o_valid   => fn_valid,
      o_r       => fn1_r,
      o_g       => fn1_g,
      o_b       => fn1_b,
      o_a       => fn1_a
    );

  -- A beat of a bilinear sample (bt2(4).valid) does not go to the output: it goes to gs_texlin.
  fast_done <= fn_valid and not bt2(4).valid;
  o_valid   <= fn2_valid or fast_done;
  o_r       <= fn2_r when fn2_valid = '1' else fn1_r;
  o_g       <= fn2_g when fn2_valid = '1' else fn1_g;
  o_b       <= fn2_b when fn2_valid = '1' else fn1_b;
  o_a       <= fn2_a when fn2_valid = '1' else fn1_a;
  lin_done  <= fn2_valid;

  ----------------------------------------------------------------------------
  -- The bilinear filter: 4 beats of each sample, gs_texlin and the second gs_texfn (TFX)
  ----------------------------------------------------------------------------
  lin_gen : if LINEAR generate
    signal fn2_raw : std_logic;
    signal la_take : std_logic;
  begin

    la_take <= take_l when not (QUAD and LIN_DIRECT) else '0';

    -- data of the sample for the beats (6 + 4 + 5 + 8 + 1 + 8 bits of the texel decode, then TCC, TFX, vertex colour)
    ctx_side <= ctx_in.psm & ctx_in.cpsm & ctx_in.csa & ctx_in.ta0 & ctx_in.aem & ctx_in.ta1 & ctx_in.tcc & ctx_in.tfx &
                ctx_in.a & ctx_in.b & ctx_in.g & ctx_in.r;

    u_la : entity work.gs_texlin_addr
      generic map (SIDE_W => 67, QUAD => QUAD)
      port map (
        clk      => clk,
        i_valid  => la_take,
        i_fst    => i_fst,
        i_fstf   => i_fstf,
        i_u      => i_u,
        i_v      => i_v,
        i_s      => i_s,
        i_t      => i_t,
        i_tex0   => tex0_in,
        i_clamp  => clamp_in,
        i_side   => ctx_side,
        o_valid  => la_valid,
        o_k      => la_k,
        o_x      => open,
        o_y      => open,
        o_addr   => la_addr,
        o_nibble => la_nibble,
        o_size   => open,
        o_fx     => la_fx,
        o_fy     => la_fy,
        o_side   => la_side,
        o_quad_addr => la_qaddr,
        o_quad_nib  => la_qnib
      );

    g_beats : if not QUAD generate
      -- Delay of the beats: MEM_LATENCY clocks for the memory (the texel decode takes bt_pipe(MEM_LATENCY)),
      -- then 4 clocks for the texel decode
      beat_proc : process (clk)
      begin
        if rising_edge(clk) then
          bt_pipe(1) <= (valid => la_valid, k => la_k, alo => la_addr(1 downto 0), nib => la_nibble,
                         fx => la_fx, fy => la_fy, side => la_side);
          for i in 2 to MEM_LATENCY loop
            bt_pipe(i) <= bt_pipe(i - 1);
          end loop;
          bt2(1) <= lb;
          for i in 2 to 4 loop
            bt2(i) <= bt2(i - 1);
          end loop;
          -- The beats that are already in the texel decode stay in bt2: gs_texlin has to see the same beats as the
          -- texel decode. The unit removes their result after the reset (fn2_valid).
          if rst = '1' or flush /= 0 then
            for i in 1 to MEM_LATENCY loop
              bt_pipe(i).valid <= '0';
            end loop;
          end if;
        end if;
      end process;

      u_tl : entity work.gs_texlin
        generic map (SIDE_W => 35)
        port map (
          clk     => clk,
          i_valid => bt2(4).valid,
          i_k     => bt2(4).k,
          i_texel => fn1_a & fn1_b & fn1_g & fn1_r,
          i_fx    => bt2(4).fx,
          i_fy    => bt2(4).fy,
          i_side  => bt2(4).side(34 downto 0),
          o_valid => tl_valid,
          o_texel => tl_texel,
          o_side  => tl_side
        );

    end generate g_beats;

    g_quad : if QUAD generate
      type qbeat_t is record
        valid : std_logic;
        alo   : std_logic_vector(7 downto 0);
        nib   : std_logic_vector(3 downto 0);
        fx    : std_logic_vector(31 downto 0);
        fy    : std_logic_vector(31 downto 0);
        side  : std_logic_vector(66 downto 0);
      end record;
      constant QB_IDLE : qbeat_t := (valid => '0', alo => (others => '0'), nib => (others => '0'),
                                     fx => (others => '0'), fy => (others => '0'), side => (others => '0'));
      type qb_arr_t is array (natural range <>) of qbeat_t;
      type tx_arr_t is array (0 to 3) of std_logic_vector(31 downto 0);
      signal qb  : qb_arr_t(1 to MEM_LATENCY) := (others => QB_IDLE);
      signal qb2 : qb_arr_t(1 to 4) := (others => QB_IDLE);
      signal ql  : qbeat_t;
      signal qbf : qbeat_t;   -- the sample at the filter input
      signal tx  : tx_arr_t;
      signal alo : std_logic_vector(7 downto 0);
    begin
      bt_pipe <= (others => BEAT_IDLE);
      bt2     <= (others => BEAT_IDLE);
      -- LIN_DIRECT and LIN_SHORT: the lanes take the sample and its words in the clock of i_valid (no register qb).
      ql      <= (valid => take_l, alo => i_lin_alo, nib => i_lin_nib, fx => i_lin_fx, fy => i_lin_fy, side => ctx_side)
                 when LIN_DIRECT and LIN_SHORT else qb(MEM_LATENCY);
      qbf     <= qb2(3) when LIN_SHORT else qb2(4);
      alo     <= la_qaddr(67 downto 66) & la_qaddr(45 downto 44) & la_qaddr(23 downto 22) & la_qaddr(1 downto 0);

      q_proc : process (clk)
      begin
        if rising_edge(clk) then
          if LIN_DIRECT then
            qb(1) <= (valid => take_l, alo => i_lin_alo, nib => i_lin_nib, fx => i_lin_fx, fy => i_lin_fy, side => ctx_side);
          else
            qb(1) <= (valid => la_valid, alo => alo, nib => la_qnib, fx => la_fx, fy => la_fy, side => la_side);
          end if;
          for i in 2 to MEM_LATENCY loop
            qb(i) <= qb(i - 1);
          end loop;
          qb2(1) <= ql;
          for i in 2 to 4 loop
            qb2(i) <= qb2(i - 1);
          end loop;
          if rst = '1' or flush /= 0 then
            for i in 1 to MEM_LATENCY loop
              qb(i).valid <= '0';
            end loop;
          end if;
        end if;
      end process q_proc;

      -- One texel decoder for each lane (TFX = DECAL and TCC = 1 give the texel unchanged)
      g_lane : for k in 0 to 3 generate
        signal r, g, b, a : std_logic_vector(7 downto 0);
        signal tq         : std_logic_vector(31 downto 0);
      begin
        u_fnq : entity work.gs_texfn
          port map (
            clk       => clk,
            i_valid   => ql.valid,
            i_word    => i_mem_quad(32 * k + 31 downto 32 * k),
            i_addr_lo => ql.alo(2 * k + 1 downto 2 * k),
            i_nibble  => ql.nib(k),
            i_psm     => ql.side(66 downto 61),
            i_tcc     => '1',
            i_tfx     => "01",
            i_cpsm    => ql.side(60 downto 57),
            i_csa     => ql.side(56 downto 52),
            i_ta0     => ql.side(51 downto 44),
            i_aem     => ql.side(43),
            i_ta1     => ql.side(42 downto 35),
            i_r       => (others => '0'),
            i_g       => (others => '0'),
            i_b       => (others => '0'),
            i_a       => (others => '0'),
            o_lk_four => lkq_four(k),
            o_lk_csa  => lkq_csa(4 * k + 3 downto 4 * k),
            o_lk_idx  => lkq_idx(8 * k + 7 downto 8 * k),
            i_lk_data => lkq_data(32 * k + 31 downto 32 * k),
            o_valid   => open,
            o_r       => r,
            o_g       => g,
            o_b       => b,
            o_a       => a,
            o_tex_valid => open,
            o_tex     => tq
          );
        tx(k) <= tq when LIN_SHORT else a & b & g & r;
      end generate g_lane;

      u_tlq : entity work.gs_texlin_q
        generic map (SIDE_W => 35, COMPACT => LIN_COMPACT, FIXED => LIN_FIXED)
        port map (
          clk     => clk,
          i_valid => qbf.valid,
          i_a     => tx(0),
          i_b     => tx(1),
          i_c     => tx(2),
          i_d     => tx(3),
          i_fx    => qbf.fx,
          i_fy    => qbf.fy,
          i_side  => qbf.side(34 downto 0),
          o_valid => tl_valid,
          o_texel => tl_texel,
          o_side  => tl_side
        );
    end generate g_quad;

    -- TFX of the mixed texel: the texel decode of PSMCT32 gives the word unchanged
    u_fn2 : entity work.gs_texfn
      generic map (FN_ONLY => QUAD and LIN_SHORT)
      port map (
        clk       => clk,
        i_valid   => tl_valid,
        i_word    => tl_texel,
        i_addr_lo => "00",
        i_nibble  => '0',
        i_psm     => "000000",
        i_tcc     => tl_side(34),
        i_tfx     => tl_side(33 downto 32),
        i_cpsm    => "0000",
        i_csa     => "00000",
        i_ta0     => x"00",
        i_aem     => '0',
        i_ta1     => x"00",
        i_r       => tl_side(7 downto 0),
        i_g       => tl_side(15 downto 8),
        i_b       => tl_side(23 downto 16),
        i_a       => tl_side(31 downto 24),
        o_lk_four => open,
        o_lk_csa  => open,
        o_lk_idx  => open,
        i_lk_data => (others => '0'),
        o_valid   => fn2_raw,
        o_r       => fn2_r,
        o_g       => fn2_g,
        o_b       => fn2_b,
        o_a       => fn2_a
      );

    -- after a reset the unit removes the results of the old samples
    fn2_valid <= fn2_raw when flush = 0 else '0';

    -- monitor: a sample came while the other filter way had samples in the pipeline
    mix_proc : process (clk)
    begin
      if rising_edge(clk) then
        mix_r <= '0';
        if (take_f = '1' and inflight_l /= 0) or (take_l = '1' and inflight /= 0) then
          mix_r <= '1';
        end if;
      end if;
    end process;

  end generate;

  no_lin_gen : if not LINEAR generate
  begin
    ctx_side  <= (others => '0');
    la_valid  <= '0';
    la_k      <= "00";
    la_addr   <= (others => '0');
    la_nibble <= '0';
    la_fx     <= (others => '0');
    la_fy     <= (others => '0');
    la_side   <= (others => '0');
    bt_pipe   <= (others => BEAT_IDLE);
    bt2       <= (others => BEAT_IDLE);
    la_qaddr  <= (others => '0');
    la_qnib   <= (others => '0');
    tl_valid  <= '0';
    tl_texel  <= (others => '0');
    tl_side   <= (others => '0');
    fn2_valid <= '0';
    fn2_r     <= (others => '0');
    fn2_g     <= (others => '0');
    fn2_b     <= (others => '0');
    fn2_a     <= (others => '0');
    mix_r     <= '0';
  end generate;

  o_mix <= mix_r;

end architecture rtl;
