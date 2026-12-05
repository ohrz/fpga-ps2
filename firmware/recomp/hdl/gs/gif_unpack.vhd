-------------------------------------------------------------------------------
-- Title      : GIF unpack: GIF tags and data into GS register writes (PLAN M5e)
-- File       : gif_unpack.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Gets one quadword (128 bits) of GIF data in each clock, with its path (1, 2 or 3).
-- Each path has its own tag state. The first quadword of a packet is the GIF tag:
-- NLOOP, EOP, PRE, PRIM, FLG, NREG and the register list REGS.
-- PACKED (FLG 0): one register write for each quadword. The unit changes the data
--   format as the GS does (RGBAQ, ST, UV, XYZF2, XYZ2, FOG, A+D, NOP).
-- REGLIST (FLG 1): two register writes for each quadword (bits 63..0, then 127..64).
-- IMAGE (FLG 2 and 3): the quadword goes to the image output.
-- The rules are the rules of the CPU GS of ps2-native-recomp (runtime/src/gs/gif.cpp
-- and write_packed_generic in gs.cpp). Q (the 32-bit float of ST) is 1.0 after each tag.
-- PRE is used only in PACKED mode, as in the CPU GS.
-- i_reset clears the tag state of all paths (GIF reset).
-- Outputs: write 0 and write 1 (write 1 only in REGLIST mode), image quadword.
-- Latency: 1 clock. The unit takes a quadword in each clock (no back pressure).
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gif_unpack is
  port (
    clk         : in  std_logic;
    i_reset     : in  std_logic;
    i_valid     : in  std_logic;
    i_path      : in  std_logic_vector(1 downto 0);
    i_data      : in  std_logic_vector(127 downto 0);
    o_w0_valid  : out std_logic;
    o_w0_reg    : out std_logic_vector(7 downto 0);
    o_w0_data   : out std_logic_vector(63 downto 0);
    o_w1_valid  : out std_logic;
    o_w1_reg    : out std_logic_vector(7 downto 0);
    o_w1_data   : out std_logic_vector(63 downto 0);
    o_img_valid : out std_logic;
    o_img_data  : out std_logic_vector(127 downto 0)
  );
end entity gif_unpack;

architecture rtl of gif_unpack is

  type path_t is record
    active : std_logic;
    nloop  : unsigned(14 downto 0);
    loop_n : unsigned(14 downto 0);
    nreg   : unsigned(4 downto 0);   -- 1 to 16
    reg    : unsigned(3 downto 0);   -- index into regs
    flg    : std_logic_vector(1 downto 0);
    regs   : std_logic_vector(63 downto 0);
  end record;

  constant PATH_IDLE : path_t := (active => '0', nloop => (others => '0'), loop_n => (others => '0'),
                                  nreg => (others => '0'), reg => (others => '0'), flg => "00",
                                  regs => (others => '0'));

  type paths_t is array (0 to 3) of path_t;

  constant Q_ONE : std_logic_vector(31 downto 0) := x"3F800000";  -- 1.0 (IEEE 754 single)

  signal paths : paths_t := (others => PATH_IDLE);
  signal q_reg : std_logic_vector(31 downto 0) := Q_ONE;

  function descriptor(regs : std_logic_vector(63 downto 0); idx : unsigned(3 downto 0)) return std_logic_vector is
    variable i : natural;
  begin
    i := to_integer(idx);
    return regs(i * 4 + 3 downto i * 4);
  end function;

  -- XYZF format of PACKED: X, Y (16 bits), Z (24 bits from bits 91..68), F (8 bits from bits 107..100)
  function xyzf(d : std_logic_vector(127 downto 0)) return std_logic_vector is
  begin
    return d(107 downto 100) & d(91 downto 68) & d(47 downto 32) & d(15 downto 0);
  end function;

  -- XYZ format of PACKED: X, Y (16 bits), Z (32 bits)
  function xyz(d : std_logic_vector(127 downto 0)) return std_logic_vector is
  begin
    return d(95 downto 64) & d(47 downto 32) & d(15 downto 0);
  end function;

begin

  process (clk)
    variable p      : path_t;
    variable idx    : natural range 0 to 3;
    variable d      : std_logic_vector(127 downto 0);
    variable desc   : std_logic_vector(3 downto 0);
    variable w0v    : std_logic;
    variable w0r    : std_logic_vector(7 downto 0);
    variable w0d    : std_logic_vector(63 downto 0);
    variable w1v    : std_logic;
    variable w1r    : std_logic_vector(7 downto 0);
    variable w1d    : std_logic_vector(63 downto 0);
    variable imgv   : std_logic;
    variable q      : std_logic_vector(31 downto 0);
    variable adc    : std_logic;

    -- next register of the list; at the end of the list, the next loop
    procedure advance(variable pp : inout path_t) is
    begin
      if resize(pp.reg, 5) + 1 >= pp.nreg then
        pp.reg := (others => '0');
        if pp.loop_n + 1 >= pp.nloop then
          pp.active := '0';
        end if;
        pp.loop_n := pp.loop_n + 1;
      else
        pp.reg := pp.reg + 1;
      end if;
    end procedure;

  begin
    if rising_edge(clk) then
      w0v  := '0';
      w1v  := '0';
      imgv := '0';
      w0r  := (others => '0');
      w0d  := (others => '0');
      w1r  := (others => '0');
      w1d  := (others => '0');
      q    := q_reg;
      d    := i_data;

      if i_reset = '1' then
        paths <= (others => PATH_IDLE);
      elsif i_valid = '1' then
        idx := to_integer(unsigned(i_path));
        p   := paths(idx);
        adc := d(111);
        if p.active = '0' then
          -- GIF tag
          p.nloop  := unsigned(d(14 downto 0));
          p.flg    := d(59 downto 58);
          if d(63 downto 60) = "0000" then
            p.nreg := to_unsigned(16, 5);
          else
            p.nreg := resize(unsigned(d(63 downto 60)), 5);
          end if;
          p.regs   := d(127 downto 64);
          p.loop_n := (others => '0');
          p.reg    := (others => '0');
          q        := Q_ONE;
          if d(46) = '1' and d(59 downto 58) = "00" then
            w0v := '1';
            w0r := x"00";
            w0d := (63 downto 11 => '0') & d(57 downto 47);
          end if;
          if unsigned(d(14 downto 0)) /= 0 then
            p.active := '1';
          end if;
        else
          case p.flg is
            when "00" =>                                   -- PACKED
              desc := descriptor(p.regs, p.reg);
              w0v  := '1';
              case desc is
                when x"0" =>                               -- PRIM
                  w0r := x"00";
                  w0d := (63 downto 11 => '0') & d(10 downto 0);
                when x"1" =>                               -- RGBAQ, Q from the last ST
                  w0r := x"01";
                  w0d := q & d(103 downto 96) & d(71 downto 64) & d(39 downto 32) & d(7 downto 0);
                when x"2" =>                               -- ST, Q into the Q register
                  w0r := x"02";
                  w0d := d(63 downto 0);
                  q   := d(95 downto 64);
                when x"3" =>                               -- UV
                  w0r := x"03";
                  w0d := (63 downto 30 => '0') & d(45 downto 32) & "00" & d(13 downto 0);
                when x"4" =>                               -- XYZF2, XYZF3 with ADC
                  w0r := x"0C" when adc = '1' else x"04";
                  w0d := xyzf(d);
                when x"5" =>                               -- XYZ2, XYZ3 with ADC
                  w0r := x"0D" when adc = '1' else x"05";
                  w0d := xyz(d);
                when x"A" =>                               -- FOG
                  w0r := x"0A";
                  w0d := d(107 downto 100) & (55 downto 0 => '0');
                when x"C" =>                               -- XYZF3
                  w0r := x"0C";
                  w0d := xyzf(d);
                when x"D" =>                               -- XYZ3
                  w0r := x"0D";
                  w0d := xyz(d);
                when x"E" =>                               -- A+D
                  w0r := d(71 downto 64);
                  w0d := d(63 downto 0);
                when x"F" =>                               -- NOP
                  w0v := '0';
                when others =>                             -- TEX0, CLAMP, TEX1, TEX2, ... : bits 63..0
                  w0r := "0000" & desc;
                  w0d := d(63 downto 0);
              end case;
              advance(p);
            when "01" =>                                   -- REGLIST: two registers in one quadword
              w0v := '1';
              w0r := "0000" & descriptor(p.regs, p.reg);
              w0d := d(63 downto 0);
              advance(p);
              if p.active = '1' then
                w1v := '1';
                w1r := "0000" & descriptor(p.regs, p.reg);
                w1d := d(127 downto 64);
                advance(p);
              end if;
            when others =>                                 -- IMAGE
              imgv := '1';
              if p.loop_n + 1 >= p.nloop then
                p.active := '0';
              end if;
              p.loop_n := p.loop_n + 1;
          end case;
        end if;
        paths(idx) <= p;
      end if;

      q_reg       <= q;
      o_w0_valid  <= w0v;
      o_w0_reg    <= w0r;
      o_w0_data   <= w0d;
      o_w1_valid  <= w1v;
      o_w1_reg    <= w1r;
      o_w1_data   <= w1d;
      o_img_valid <= imgv;
      o_img_data  <= d;
    end if;
  end process;

end architecture rtl;
