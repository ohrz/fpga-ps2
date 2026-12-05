-------------------------------------------------------------------------------
-- Title      : On-chip page store of the GS memory: banks of URAM and BRAM (PLAN speed step 2)
-- File       : gs_pstore.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-08
-------------------------------------------------------------------------------
-- Description:
-- This unit holds the frames of gs_pcache. A frame holds one GS page (8 KiB,
-- 2048 words of 32 bits). A row of the store has 64 bits (two words). Thus a
-- frame has 1024 rows.
--
-- Banks: NB banks (2, 4, 8 or 16). Row R of a frame goes to bank R mod NB. Thus
-- the word address bits log2(NB) downto 1 select the bank, and bit 0 selects the
-- lane (half) of the row. Each bank has its own read port and its own write
-- port. All banks have the same latency. A later unit with 2 to 4 pixels in each
-- clock can use the banks in parallel (one request for each bank and clock).
--
-- Memory type: frames 0 to NU - 1 are in URAM (attribute ram_style "ultra"),
-- frames NU to NU + NBR - 1 are in BRAM (ram_style "block"). Each bank has one
-- URAM array and one BRAM array.
-- Address slice of a bank (20 bits for each bank in i_ra and i_wa):
--   bit 19          : 0 = URAM frame, 1 = BRAM frame
--   bits 18 to 0    : index in the array = local frame * (1024 / NB) + row in the bank
-- The caller makes the index from the bits of the local frame number and the row
-- (a concatenation, no adder). The local frame number is 0 to NU - 1 (URAM) or
-- 0 to NBR - 1 (BRAM).
-- Capacity of one bank: NU * 1024 / NB rows of URAM and NBR * 1024 / NB rows of BRAM.
-- Example NB = 4, NU = 384, NBR = 64: 24 URAM and 32 BRAM36 in each bank,
-- 96 URAM and 128 BRAM36 in total, 3.5 MiB of GS memory.
--
-- Read port of a bank: i_re(b) = '1' reads the row at the clock edge. o_q gives
-- the data 1 + RD_PIPE clock edges later (RD_PIPE extra registers). The output
-- registers run in each clock. Thus the user counts the clocks. A read of an
-- index outside the array gives no new data.
-- Write port of a bank: i_we(2 * b + l) = '1' writes lane l (bits 32 * l + 31
-- downto 32 * l) of the row with the lane l of i_wd at the clock edge. Only the bytes
-- with i_wbe = '1' change (default: all bytes, as before).
-- A read and a write of the same row at the same clock edge: the read gives the
-- old data in this model. URAM hardware can give the new data. The user must not
-- depend on the result (gs_pcache patches such a read with its write history).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_pstore is
  generic (
    NB      : positive := 4;                    -- banks: 2, 4, 8 or 16
    NU      : natural  := 384;                  -- frames in URAM
    NBR     : natural  := 64;                   -- frames in BRAM
    RD_PIPE : natural range 0 to 4 := 1;        -- extra read registers
    -- true: one of the RD_PIPE registers is at the input (read enable, addresses, write enables, data).
    -- The latency stays 1 + RD_PIPE. The write also comes one clock later, thus the order of the reads
    -- and the writes does not change. Needs RD_PIPE >= 1.
    IN_REG  : boolean := false;
    -- URAM blocks in one cascade chain of a bank (synthesis attribute cascade_height). 0: all blocks of the bank
    -- in one chain. A small value gives short address paths and a multiplexer at the outputs.
    UCAS    : natural := 0
  );
  port (
    clk  : in  std_logic;
    -- read ports (bank b uses bit b and slice b)
    i_re : in  std_logic_vector(NB - 1 downto 0);
    i_ra : in  std_logic_vector(NB * 20 - 1 downto 0);
    o_q  : out std_logic_vector(NB * 64 - 1 downto 0);
    -- write ports (lane l of bank b is bit 2 * b + l of i_we)
    i_we : in  std_logic_vector(2 * NB - 1 downto 0);
    i_wa : in  std_logic_vector(NB * 20 - 1 downto 0);
    i_wd : in  std_logic_vector(NB * 64 - 1 downto 0);
    -- byte enables of the write ports (byte k of the row of bank b is bit 8 * b + k).
    -- The default (all '1') gives the full-lane writes of gs_pcache.
    i_wbe : in  std_logic_vector(NB * 8 - 1 downto 0) := (others => '1')
  );
end entity gs_pstore;

architecture rtl of gs_pstore is

  function lg (n : positive) return natural is
    variable r : natural := 0;
  begin
    while 2 ** r < n loop r := r + 1; end loop;
    return r;
  end function;

  constant SUB : natural := 1024 / NB;           -- rows of a frame in one bank
  -- output registers after the memory
  function op_n return natural is
  begin
    if IN_REG and RD_PIPE > 0 then return RD_PIPE - 1; end if;
    return RD_PIPE;
  end function;
  constant OP : natural := op_n;

begin

  assert NB = 2 or NB = 4 or NB = 8 or NB = 16 report "gs_pstore: NB must be 2, 4, 8 or 16" severity failure;
  assert NU + NBR >= 2 and NU + NBR <= 512 report "gs_pstore: NU + NBR must be 2 to 512" severity failure;
  assert lg(NB) >= 1 report "gs_pstore: NB too small" severity failure;
  assert not IN_REG or RD_PIPE >= 1 report "gs_pstore: IN_REG needs RD_PIPE >= 1" severity failure;

  g_bank : for b in 0 to NB - 1 generate
    type pipe_t is array (0 to OP) of std_logic_vector(63 downto 0);
    signal ra, wa       : std_logic_vector(19 downto 0);
    signal r_idx, w_idx : natural range 0 to 2 ** 19 - 1;
    signal uq, bq       : pipe_t := (others => (others => '0'));
    signal sel          : std_logic_vector(OP downto 0) := (others => '0');   -- '1': BRAM data
    signal re           : std_logic;
    signal bwe_c        : std_logic_vector(7 downto 0);
    signal bwe          : std_logic_vector(7 downto 0);   -- byte enables of the row (lane enable and i_wbe)
    signal wd           : std_logic_vector(63 downto 0);
  begin
    -- byte-write template of Vivado: one address condition, one enable for each byte
    g_bwe : for k in 0 to 7 generate
      bwe_c(k) <= i_we(2 * b + k / 4) and i_wbe(8 * b + k);
    end generate g_bwe;
    g_direct : if not (IN_REG and RD_PIPE > 0) generate
      bwe <= bwe_c;
      wd  <= i_wd(64 * b + 63 downto 64 * b);
      ra  <= i_ra(20 * b + 19 downto 20 * b);
      wa  <= i_wa(20 * b + 19 downto 20 * b);
      re  <= i_re(b);
    end generate g_direct;
    g_inreg : if IN_REG and RD_PIPE > 0 generate
      p_in : process (clk)
      begin
        if rising_edge(clk) then
          bwe <= bwe_c;
          wd  <= i_wd(64 * b + 63 downto 64 * b);
          ra  <= i_ra(20 * b + 19 downto 20 * b);
          wa  <= i_wa(20 * b + 19 downto 20 * b);
          re  <= i_re(b);
        end if;
      end process;
    end generate g_inreg;
    r_idx <= to_integer(unsigned(ra(18 downto 0)));
    w_idx <= to_integer(unsigned(wa(18 downto 0)));

    g_u : if NU > 0 generate
      type uram_t is array (0 to NU * SUB - 1) of std_logic_vector(63 downto 0);
      signal umem : uram_t := (others => (others => '0'));
      attribute ram_style : string;
      attribute ram_style of umem : signal is "ultra";
      function cas_f return positive is
      begin
        if UCAS /= 0 then return UCAS; end if;
        if NU * SUB > 4096 then return NU * SUB / 4096; end if;
        return 1;
      end function;
      attribute cascade_height : integer;
      attribute cascade_height of umem : signal is cas_f;
    begin
      p_uram : process (clk)
      begin
        if rising_edge(clk) then
          if re = '1' and ra(19) = '0' and r_idx < NU * SUB then
            uq(0) <= umem(r_idx);
          end if;
          if wa(19) = '0' and w_idx < NU * SUB then
            for k in 0 to 7 loop
              if bwe(k) = '1' then
                umem(w_idx)(8 * k + 7 downto 8 * k) <= wd(8 * k + 7 downto 8 * k);
              end if;
            end loop;
          end if;
          for k in 1 to OP loop
            uq(k) <= uq(k - 1);
          end loop;
        end if;
      end process;
    end generate g_u;

    g_b : if NBR > 0 generate
      type bram_t is array (0 to NBR * SUB - 1) of std_logic_vector(63 downto 0);
      signal bmem : bram_t := (others => (others => '0'));
      attribute ram_style : string;
      attribute ram_style of bmem : signal is "block";
    begin
      p_bram : process (clk)
      begin
        if rising_edge(clk) then
          if re = '1' and ra(19) = '1' and r_idx < NBR * SUB then
            bq(0) <= bmem(r_idx);
          end if;
          if wa(19) = '1' and w_idx < NBR * SUB then
            for k in 0 to 7 loop
              if bwe(k) = '1' then
                bmem(w_idx)(8 * k + 7 downto 8 * k) <= wd(8 * k + 7 downto 8 * k);
              end if;
            end loop;
          end if;
          for k in 1 to OP loop
            bq(k) <= bq(k - 1);
          end loop;
        end if;
      end process;
    end generate g_b;

    -- the type bit of each read moves with the data
    p_sel : process (clk)
    begin
      if rising_edge(clk) then
        sel(0) <= ra(19);
        for k in 1 to OP loop
          sel(k) <= sel(k - 1);
        end loop;
      end if;
    end process;

    o_q(64 * b + 63 downto 64 * b) <= bq(OP) when sel(OP) = '1' else uq(OP);

  end generate g_bank;

end architecture rtl;
