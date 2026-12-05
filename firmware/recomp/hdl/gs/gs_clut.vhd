-------------------------------------------------------------------------------
-- Title      : GS CLUT load and CLUT buffer (PLAN M5)
-- File       : gs_clut.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Loads the color look-up table (CLUT) from the GS memory into the CLUT buffer.
-- The rules are the rules of the CPU GS of ps2-native-recomp (runtime/src/gs/gs.cpp:
-- load_clut, and write() for the registers TEX0, TEX2 and TEXCLUT).
--
-- Register writes (fields of TEX0 and TEX2 are at the same bit positions):
--   TEX0 (i_tex0_we, 0x06 and 0x07) and TEX2 (i_tex2_we, 0x16 and 0x17):
--     PSM bits 25..20, CBP bits 50..37, CPSM bits 54..51, CSM bit 55,
--     CSA bits 60..56, CLD bits 63..61.
--     The CPU GS keeps the other TEX2 bits out of the TEX0 value and then loads
--     the CLUT from the TEX0 value. The load uses only bits that TEX2 writes.
--     Thus the unit needs no copy of TEX0 and has no context number.
--   TEXCLUT (i_texclut_we, 0x1C): CBW bits 5..0, COU bits 11..6, COV bits 21..12.
-- Send one write of TEX0 or TEX2 only while o_ready = '1'. A write of TEXCLUT is
-- possible at all times: a load that runs uses the value of its own start.
-- Do not write TEXCLUT and TEX0/TEX2 in the same clock.
--
-- Load decision (CLD, the unit keeps CBP0 and CBP1, which start as invalid):
--   0 no load.   1 load.   2 load, CBP0 = CBP.   3 load, CBP1 = CBP.
--   4 load if CBP0 is not CBP, then CBP0 = CBP.  5 the same with CBP1.
--   6 and 7 no load.
-- The unit reports the decision one clock after the write (o_dec_valid, o_dec_load).
--
-- Entries: 256 if PSM is PSMT8 (0x13) or PSMT8H (0x1B), else 16 (PSMT4, PSMT4HL,
-- PSMT4HH and all other values of PSM).
-- Position of entry i in the memory, format = CPSM (0 is PSMCT32, 1 is PSMCT24,
-- 2 is PSMCT16, 0xA is PSMCT16S, other values read a 32-bit word of PSMCT32):
--   CSM = 1 (CSM2): x = COU * 16 + i, y = COV, buffer width = CBW. Slot =
--     (CSA * 16 + i) mod 512.
--   CSM = 0 (CSM1): buffer width = 1.
--     256 entries: j = i with bit 3 and bit 4 swapped, x = j mod 16, y = j / 16,
--       slot = i. CSA has no effect.
--     16 entries: x = i mod 8, y = i / 8, slot = ((CSA mod 16) * 16 + i) mod 256.
-- The memory address of a pixel comes from gs_addr (CBP is the base pointer).
-- PSMCT24 keeps bits 23..0 of the word. 16-bit formats give bits 15..0 and the
-- upper 16 bits are 0. The CLUT buffer has 512 words of 32 bits as the array
-- g_state.clut of the CPU GS. Real hardware has 1 KiB.
--
-- Memory port: o_mem_addr (word address) is valid when o_mem_valid = '1'.
--   i_mem_data shows the word MEM_LATENCY clocks after o_mem_addr. The memory
--   must accept one read in each clock. The unit has no valid signal for data.
-- Lookup port (for the texture unit): i_lk_four = '0' is PSMT8 (slot = index),
--   i_lk_four = '1' is PSMT4 (slot = CSA mod 16 * 16 + index mod 16, as
--   raster.cpp, function fetch). o_lk_data is the word 1 clock later. The word is
--   a 32-bit color or a 16-bit color: the texture unit must convert it. A lookup
--   while o_ready = '0' gives old or new data. It can reach slots 0 to 255 only.
-- Debug port: reads one slot (0 to 511) with a latency of 1 clock. DEBUG_PORT =
--   false removes the port, and o_dbg_data is 0.
-- Monitor: o_wr_valid, o_wr_slot, o_wr_data show each write into the buffer.
--
-- Timing of one load, T is the clock of the register write:
--   T+1: o_dec_valid, o_ready = '0' (if the decision is load).
--   T+1+i: entry i goes to gs_addr. o_mem_addr of entry i is valid at T+2+i.
--   T+2+i+MEM_LATENCY: entry i is written into the buffer (o_wr_valid).
--   T+N+MEM_LATENCY+2: o_done and o_ready, N is the number of entries.
-- The CPU GS keeps CBP0 and CBP1 in static variables and does not reset them.
-- KEEP_CBP = false: rst clears them, thus the next CLD 4 or 5 after a reset loads.
-- KEEP_CBP = true: rst does not change them (rule of the CPU GS, gs_core uses it
-- because a CSR RESET is a reset of the unit, KNOWLEDGE K79, PLAN O12). The power-up
-- value is "not valid". Hold rst for at least 2 clocks.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_clut is
  generic (
    MEM_LATENCY : positive := 2;       -- clocks from o_mem_addr to i_mem_data
    DEBUG_PORT  : boolean  := true;
    KEEP_CBP    : boolean  := false;   -- true: rst keeps CBP0 and CBP1 (CPU GS)
    QUAD_LK     : boolean  := false    -- true: 4 more lookup ports with own copies of the buffer
  );
  port (
    clk          : in  std_logic;
    rst          : in  std_logic;                       -- synchronous reset
    -- register writes
    i_tex0_we    : in  std_logic;
    i_tex0       : in  std_logic_vector(63 downto 0);
    i_tex2_we    : in  std_logic;
    i_tex2       : in  std_logic_vector(63 downto 0);
    i_texclut_we : in  std_logic;
    i_texclut    : in  std_logic_vector(63 downto 0);
    -- control
    o_ready      : out std_logic;                       -- '1': the unit accepts TEX0 and TEX2
    o_dec_valid  : out std_logic;                       -- one clock pulse: decision of a write
    o_dec_load   : out std_logic;                       -- '1': load, '0': no load
    o_done       : out std_logic;                       -- one clock pulse at the end of a load
    -- GS memory, read port
    o_mem_valid  : out std_logic;
    o_mem_addr   : out std_logic_vector(19 downto 0);   -- word address (byte address / 4)
    i_mem_data   : in  std_logic_vector(31 downto 0);
    -- lookup port of the texture unit
    i_lk_four    : in  std_logic;                       -- '1': 4-bit index (PSMT4)
    i_lk_csa     : in  std_logic_vector(3 downto 0);
    i_lk_idx     : in  std_logic_vector(7 downto 0);
    o_lk_data    : out std_logic_vector(31 downto 0);
    -- QUAD_LK = true: 4 lookup ports, lane k uses bit k, bits 4 * k + 3 .. 4 * k, bits 8 * k + 7 .. 8 * k, bits 32 * k + 31 .. 32 * k
    i_lkq_four   : in  std_logic_vector(3 downto 0)   := (others => '0');
    i_lkq_csa    : in  std_logic_vector(15 downto 0)  := (others => '0');
    i_lkq_idx    : in  std_logic_vector(31 downto 0)  := (others => '0');
    o_lkq_data   : out std_logic_vector(127 downto 0);
    -- monitor of the buffer writes
    o_wr_valid   : out std_logic;
    o_wr_slot    : out std_logic_vector(8 downto 0);
    o_wr_data    : out std_logic_vector(31 downto 0);
    -- debug read port
    i_dbg_addr   : in  std_logic_vector(8 downto 0);
    o_dbg_data   : out std_logic_vector(31 downto 0)
  );
end entity gs_clut;

architecture rtl of gs_clut is

  type info_t is record
    valid : std_logic;
    slot  : std_logic_vector(8 downto 0);
    is24  : std_logic;                     -- PSMCT24: keep bits 23..0
    half  : std_logic;                     -- 16-bit format: one half of the word
    hi    : std_logic;                     -- byte address bit 1: upper half of the word
  end record;
  constant INFO_IDLE : info_t := (valid => '0', slot => (others => '0'), is24 => '0', half => '0', hi => '0');
  type info_array_t is array (1 to MEM_LATENCY) of info_t;

  type ram_t is array (0 to 511) of std_logic_vector(31 downto 0);

  -- decision
  signal cbp0, cbp1     : std_logic_vector(13 downto 0) := (others => '0');
  signal v0, v1         : std_logic := '0';
  signal texclut_r      : std_logic_vector(21 downto 0) := (others => '0');
  signal dec_valid      : std_logic := '0';
  signal dec_load       : std_logic := '0';

  -- parameters of the load that runs (latched when the load starts)
  signal run            : std_logic := '0';
  signal icount         : unsigned(7 downto 0) := (others => '0');
  signal p_last         : unsigned(7 downto 0) := (others => '0');
  signal p_eight        : std_logic := '0';
  signal p_csm          : std_logic := '0';
  signal p_csa          : std_logic_vector(4 downto 0) := (others => '0');
  signal p_cpsm         : std_logic_vector(3 downto 0) := (others => '0');
  signal p_cbp          : std_logic_vector(13 downto 0) := (others => '0');
  signal p_clut         : std_logic_vector(21 downto 0) := (others => '0');

  -- entry i: position and slot (from the counter)
  signal e_x, e_y       : std_logic_vector(10 downto 0);
  signal e_bw           : std_logic_vector(5 downto 0);
  signal e_slot         : std_logic_vector(8 downto 0);

  -- gs_addr
  signal ga_valid       : std_logic;
  signal ga_addr        : std_logic_vector(21 downto 0);
  signal ga_nibble      : std_logic;
  signal ga_size        : std_logic_vector(1 downto 0);
  signal s1_slot        : std_logic_vector(8 downto 0) := (others => '0');
  signal s1_is24        : std_logic := '0';

  -- pipeline of the memory
  signal cur            : info_t;
  signal dl             : info_array_t := (others => INFO_IDLE);

  -- write into the buffer
  signal busy, busy_d   : std_logic;
  signal wr_en          : std_logic;
  signal wr_slot        : std_logic_vector(8 downto 0);
  signal wr_data        : std_logic_vector(31 downto 0);

  signal ram            : ram_t := (others => (others => '0'));
  signal lk_slot        : std_logic_vector(8 downto 0);
  signal lk_q           : std_logic_vector(31 downto 0) := (others => '0');
  signal dbg_q          : std_logic_vector(31 downto 0) := (others => '0');

begin

  ---------------------------------------------------------------------------
  -- Decision and start of a load
  ---------------------------------------------------------------------------
  ctrl : process (clk)
    variable tex   : std_logic_vector(63 downto 0);
    variable cld   : std_logic_vector(2 downto 0);
    variable cbp   : std_logic_vector(13 downto 0);
    variable psm   : std_logic_vector(5 downto 0);
    variable load  : boolean;
    variable eight : boolean;
  begin
    if rising_edge(clk) then
      dec_valid <= '0';
      if rst = '1' then
        run       <= '0';
        if not KEEP_CBP then
          v0 <= '0';
          v1 <= '0';
        end if;
        texclut_r <= (others => '0');
      else
        if i_texclut_we = '1' then
          texclut_r <= i_texclut(21 downto 0);
        end if;

        if i_tex0_we = '1' or i_tex2_we = '1' then
          assert busy = '0' report "gs_clut: TEX0 or TEX2 write while o_ready is 0" severity error;
          assert not (i_tex0_we = '1' and i_tex2_we = '1') report "gs_clut: TEX0 and TEX2 write in the same clock" severity error;
          if i_tex0_we = '1' then
            tex := i_tex0;
          else
            tex := i_tex2;
          end if;
          cld := tex(63 downto 61);
          cbp := tex(50 downto 37);
          psm := tex(25 downto 20);
          load := false;
          case cld is
            when "000" => load := false;
            when "001" => load := true;
            when "010" =>
              load := true;
              cbp0 <= cbp;
              v0   <= '1';
            when "011" =>
              load := true;
              cbp1 <= cbp;
              v1   <= '1';
            when "100" =>
              load := not (v0 = '1' and cbp0 = cbp);
              cbp0 <= cbp;
              v0   <= '1';
            when "101" =>
              load := not (v1 = '1' and cbp1 = cbp);
              cbp1 <= cbp;
              v1   <= '1';
            when others => load := false;
          end case;
          dec_valid <= '1';
          if load then
            dec_load <= '1';
            eight := (psm = "010011") or (psm = "011011");   -- PSMT8, PSMT8H
            run      <= '1';
            icount   <= (others => '0');
            if eight then
              p_eight <= '1';
              p_last  <= x"FF";
            else
              p_eight <= '0';
              p_last  <= x"0F";
            end if;
            p_csm  <= tex(55);
            p_csa  <= tex(60 downto 56);
            p_cpsm <= tex(54 downto 51);
            p_cbp  <= cbp;
            p_clut <= texclut_r;
          else
            dec_load <= '0';
          end if;
        end if;

        if run = '1' then
          if icount = p_last then
            run <= '0';
          else
            icount <= icount + 1;
          end if;
        end if;
      end if;
    end if;
  end process ctrl;

  o_dec_valid <= dec_valid;
  o_dec_load  <= dec_load;

  ---------------------------------------------------------------------------
  -- Entry i: position (x, y), buffer width and slot
  ---------------------------------------------------------------------------
  entry : process (all)
    variable i8 : unsigned(7 downto 0);
    variable j  : std_logic_vector(7 downto 0);
    variable cou : unsigned(5 downto 0);
    variable cov : unsigned(9 downto 0);
    variable slot : unsigned(8 downto 0);
    variable cat10 : std_logic_vector(9 downto 0);
    variable cat9  : std_logic_vector(8 downto 0);
  begin
    i8  := icount;
    cou := unsigned(p_clut(11 downto 6));
    cov := unsigned(p_clut(21 downto 12));
    if p_csm = '1' then
      -- CSM2: x = COU * 16 + i, y = COV, slot = (CSA * 16 + i) mod 512
      cat10  := std_logic_vector(cou) & "0000";
      e_x    <= std_logic_vector(resize(unsigned(cat10), 11) + resize(i8, 11));
      e_y    <= std_logic_vector(resize(cov, 11));
      e_bw   <= p_clut(5 downto 0);
      cat9   := p_csa & "0000";
      slot   := unsigned(cat9) + resize(i8, 9);
      e_slot <= std_logic_vector(slot);
    else
      e_bw <= "000001";
      if p_eight = '1' then
        -- CSM1, 256 entries: bit 3 and bit 4 of i are swapped
        j      := std_logic_vector(i8(7 downto 5)) & std_logic(i8(3)) & std_logic(i8(4)) & std_logic_vector(i8(2 downto 0));
        e_x    <= "0000000" & j(3 downto 0);
        e_y    <= "0000000" & j(7 downto 4);
        e_slot <= '0' & std_logic_vector(i8);
      else
        -- CSM1, 16 entries
        e_x    <= "00000000" & std_logic_vector(i8(2 downto 0));
        e_y    <= "0000000000" & std_logic(i8(3));
        e_slot <= "0" & p_csa(3 downto 0) & std_logic_vector(i8(3 downto 0));
      end if;
    end if;
  end process entry;

  ---------------------------------------------------------------------------
  -- Address of the entry (gs_addr has 1 clock of latency)
  ---------------------------------------------------------------------------
  addr_i : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => run,
      i_psm    => "00" & p_cpsm,
      i_bp     => p_cbp,
      i_bw     => e_bw,
      i_x      => e_x,
      i_y      => e_y,
      o_valid  => ga_valid,
      o_addr   => ga_addr,
      o_nibble => ga_nibble,
      o_size   => ga_size
    );

  side : process (clk)
  begin
    if rising_edge(clk) then
      s1_slot <= e_slot;
      if p_cpsm = "0001" then
        s1_is24 <= '1';
      else
        s1_is24 <= '0';
      end if;
    end if;
  end process side;

  o_mem_valid <= ga_valid;
  o_mem_addr  <= ga_addr(21 downto 2);

  -- info of the entry in the clock where its address is valid
  cur.valid <= ga_valid;
  cur.slot  <= s1_slot;
  cur.is24  <= s1_is24;
  cur.half  <= '1' when ga_size = "10" else '0';
  cur.hi    <= ga_addr(1);

  mem_pipe : process (clk)
  begin
    if rising_edge(clk) then
      dl(1) <= cur;
      for k in 2 to MEM_LATENCY loop
        dl(k) <= dl(k - 1);
      end loop;
      if rst = '1' then
        -- the reset removes the entries in the pipeline (2 clocks of reset are enough)
        for k in 1 to MEM_LATENCY loop
          dl(k).valid <= '0';
        end loop;
      end if;
    end if;
  end process mem_pipe;

  ---------------------------------------------------------------------------
  -- Data of the memory to the buffer
  ---------------------------------------------------------------------------
  extract : process (all)
    variable w : std_logic_vector(31 downto 0);
  begin
    w := i_mem_data;
    wr_en   <= dl(MEM_LATENCY).valid;
    wr_slot <= dl(MEM_LATENCY).slot;
    if dl(MEM_LATENCY).half = '1' then
      if dl(MEM_LATENCY).hi = '1' then
        wr_data <= x"0000" & w(31 downto 16);
      else
        wr_data <= x"0000" & w(15 downto 0);
      end if;
    elsif dl(MEM_LATENCY).is24 = '1' then
      wr_data <= x"00" & w(23 downto 0);
    else
      wr_data <= w;
    end if;
  end process extract;

  o_wr_valid <= wr_en;
  o_wr_slot  <= wr_slot;
  o_wr_data  <= wr_data;

  busy_p : process (all)
    variable b : std_logic;
  begin
    b := run or ga_valid;
    for k in 1 to MEM_LATENCY loop
      b := b or dl(k).valid;
    end loop;
    busy <= b;
  end process busy_p;

  edge_p : process (clk)
  begin
    if rising_edge(clk) then
      busy_d <= busy;
    end if;
  end process edge_p;

  o_ready <= not busy;
  o_done  <= busy_d and not busy;

  ---------------------------------------------------------------------------
  -- CLUT buffer: one write port, one lookup port, one debug port
  ---------------------------------------------------------------------------
  lk_slot <= '0' & i_lk_csa & i_lk_idx(3 downto 0) when i_lk_four = '1' else '0' & i_lk_idx;

  buffer_p : process (clk)
  begin
    if rising_edge(clk) then
      if wr_en = '1' then
        ram(to_integer(unsigned(wr_slot))) <= wr_data;
      end if;
      lk_q <= ram(to_integer(unsigned(lk_slot)));
    end if;
  end process buffer_p;

  o_lk_data <= lk_q;

  g_lkq : if QUAD_LK generate
    g_lane : for k in 0 to 3 generate
      signal ramq : ram_t := (others => (others => '0'));
      signal slot : std_logic_vector(8 downto 0);
      signal q    : std_logic_vector(31 downto 0) := (others => '0');
    begin
      slot <= '0' & i_lkq_csa(4 * k + 3 downto 4 * k) & i_lkq_idx(8 * k + 3 downto 8 * k) when i_lkq_four(k) = '1'
              else '0' & i_lkq_idx(8 * k + 7 downto 8 * k);
      lane_p : process (clk)
      begin
        if rising_edge(clk) then
          if wr_en = '1' then
            ramq(to_integer(unsigned(wr_slot))) <= wr_data;
          end if;
          q <= ramq(to_integer(unsigned(slot)));
        end if;
      end process lane_p;
      o_lkq_data(32 * k + 31 downto 32 * k) <= q;
    end generate g_lane;
  end generate g_lkq;

  g_nolkq : if not QUAD_LK generate
    o_lkq_data <= (others => '0');
  end generate g_nolkq;

  dbg_on : if DEBUG_PORT generate
    dbg_p : process (clk)
    begin
      if rising_edge(clk) then
        dbg_q <= ram(to_integer(unsigned(i_dbg_addr)));
      end if;
    end process dbg_p;
    o_dbg_data <= dbg_q;
  end generate dbg_on;

  dbg_off : if not DEBUG_PORT generate
    o_dbg_data <= (others => '0');
  end generate dbg_off;

end architecture rtl;
