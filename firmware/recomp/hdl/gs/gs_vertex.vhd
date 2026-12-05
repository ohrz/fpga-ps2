-------------------------------------------------------------------------------
-- Title      : GS vertex queue and primitive kick (PLAN M5)
-- File       : gs_vertex.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Gets GS register writes (register number 8 bits, value 64 bits), one write in
-- each clock. The format is the format of gif_unpack. Gives one record for each
-- primitive that the GS draws.
-- The rules are the rules of the CPU GS of ps2-native-recomp (runtime/src/gs/gs.cpp:
-- write, vertex and kick):
--   PRIM (0x00): keeps the value and clears the vertex queue (count 0).
--   RGBAQ (0x01), ST (0x02), UV (0x03), FOG (0x0A): latches for the next vertex.
--   XYZF2 (0x04), XYZ2 (0x05): add a vertex and kick.
--   XYZF3 (0x0C), XYZ3 (0x0D): add a vertex and do the kick without a draw.
--     The queue moves as for a drawn primitive, but there is no output record.
--   XYZF: Z is bits 55..32, F is bits 63..56. XYZ: Z is bits 63..32, F is FOG bits 63..56.
--   Each vertex gets RGBA (RGBAQ bits 31..0), Q (RGBAQ bits 63..32), S and T (ST),
--   U and V (UV bits 13..0 and 29..16) of the latches at the time of the XYZ write.
--   Vertices for each PRIM type: 0 point 1, 1 line 2, 2 line strip 2, 3 triangle 3,
--   4 triangle strip 3, 5 triangle fan 3, 6 sprite 2, 7 (not valid) 1.
--   After a kick: line strip keeps vertex 1 as vertex 0. Triangle strip keeps
--   vertices 1 and 2 as 0 and 1. Triangle fan keeps vertex 0 and moves vertex 2 to 1.
--   All other types clear the queue.
--   Attributes: PRIM bits 10..0 if PRMODECONT bit 0 (AC) is 1. Else PRIM type
--   (bits 2..0) with PRMODE bits 10..3. Attribute bit 9 (CTXT) selects XYOFFSET_1
--   (0x18) or XYOFFSET_2 (0x19) for the record.
--   Other register numbers (all 8 bits are compared) have no effect.
-- i_reset sets all registers to zero, as render_reset of the CPU GS does
-- (PRMODECONT is 0 after the reset).
-- Latency: 1 clock. No back pressure. The record is valid while o_valid is 1.
-- In the record, only the vertices 0 to nvert-1 are valid.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package gs_vertex_pkg is

  type gs_vertex_t is record
    x    : std_logic_vector(15 downto 0);   -- 12.4 fixed point, without the offset
    y    : std_logic_vector(15 downto 0);
    z    : std_logic_vector(31 downto 0);
    rgba : std_logic_vector(31 downto 0);   -- R bits 7..0, G 15..8, B 23..16, A 31..24
    s    : std_logic_vector(31 downto 0);   -- IEEE 754 single
    t    : std_logic_vector(31 downto 0);
    q    : std_logic_vector(31 downto 0);
    u    : std_logic_vector(13 downto 0);   -- 10.4 fixed point
    v    : std_logic_vector(13 downto 0);
    f    : std_logic_vector(7 downto 0);
  end record;

  constant GS_VERTEX_ZERO : gs_vertex_t := (x => (others => '0'), y => (others => '0'), z => (others => '0'),
                                            rgba => (others => '0'), s => (others => '0'), t => (others => '0'),
                                            q => (others => '0'), u => (others => '0'), v => (others => '0'),
                                            f => (others => '0'));

  type gs_vertex_array_t is array (0 to 2) of gs_vertex_t;

  type gs_prim_t is record
    ptype : std_logic_vector(2 downto 0);   -- PRIM type
    attr  : std_logic_vector(10 downto 0);  -- attributes (bits 2..0: the type)
    ctxt  : std_logic;                      -- attr bit 9
    nvert : unsigned(1 downto 0);           -- 1 to 3
    ofx   : std_logic_vector(15 downto 0);  -- XYOFFSET of the context
    ofy   : std_logic_vector(15 downto 0);
    v     : gs_vertex_array_t;
  end record;

  constant GS_PRIM_ZERO : gs_prim_t := (ptype => (others => '0'), attr => (others => '0'), ctxt => '0',
                                        nvert => (others => '0'), ofx => (others => '0'), ofy => (others => '0'),
                                        v => (others => GS_VERTEX_ZERO));

end package gs_vertex_pkg;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.gs_vertex_pkg.all;

entity gs_vertex is
  port (
    clk     : in  std_logic;
    i_reset : in  std_logic;
    i_valid : in  std_logic;
    i_reg   : in  std_logic_vector(7 downto 0);
    i_data  : in  std_logic_vector(63 downto 0);
    o_valid : out std_logic;
    o_prim  : out gs_prim_t
  );
end entity gs_vertex;

architecture rtl of gs_vertex is

  type offset_array_t is array (0 to 1) of std_logic_vector(31 downto 0);  -- OFY & OFX

  signal prim_r   : std_logic_vector(10 downto 0)  := (others => '0');
  signal prmode_r : std_logic_vector(10 downto 3)  := (others => '0');
  signal ac_r     : std_logic                      := '0';
  signal rgbaq_r  : std_logic_vector(63 downto 0)  := (others => '0');
  signal st_r     : std_logic_vector(63 downto 0)  := (others => '0');
  signal u_r      : std_logic_vector(13 downto 0)  := (others => '0');
  signal v_r      : std_logic_vector(13 downto 0)  := (others => '0');
  signal fog_r    : std_logic_vector(7 downto 0)   := (others => '0');
  signal ofs_r    : offset_array_t                 := (others => (others => '0'));
  signal queue_r  : gs_vertex_array_t              := (others => GS_VERTEX_ZERO);
  signal count_r  : unsigned(1 downto 0)           := (others => '0');
  signal valid_r  : std_logic                      := '0';
  signal prim_out : gs_prim_t                      := GS_PRIM_ZERO;

  -- Number of vertices for a primitive of this type (kick in gs.cpp)
  function needed(ptype : std_logic_vector(2 downto 0)) return unsigned is
  begin
    case ptype is
      when "000" | "111"         => return to_unsigned(1, 2);
      when "001" | "010" | "110" => return to_unsigned(2, 2);
      when others                => return to_unsigned(3, 2);
    end case;
  end function;

begin

  o_valid <= valid_r;
  o_prim  <= prim_out;

  process (clk)
    variable vtx   : gs_vertex_t;
    variable q     : gs_vertex_array_t;
    variable c     : unsigned(1 downto 0);
    variable n     : unsigned(1 downto 0);
    variable attr  : std_logic_vector(10 downto 0);
    variable ofs   : std_logic_vector(31 downto 0);
  begin
    if rising_edge(clk) then
      valid_r <= '0';
      if i_reset = '1' then
        prim_r   <= (others => '0');
        prmode_r <= (others => '0');
        ac_r     <= '0';
        rgbaq_r  <= (others => '0');
        st_r     <= (others => '0');
        u_r      <= (others => '0');
        v_r      <= (others => '0');
        fog_r    <= (others => '0');
        ofs_r    <= (others => (others => '0'));
        count_r  <= (others => '0');
      elsif i_valid = '1' then
        case i_reg is
          when x"00" =>                                    -- PRIM
            prim_r  <= i_data(10 downto 0);
            count_r <= (others => '0');
          when x"01" => rgbaq_r <= i_data;                 -- RGBAQ
          when x"02" => st_r    <= i_data;                 -- ST
          when x"03" =>                                    -- UV
            u_r <= i_data(13 downto 0);
            v_r <= i_data(29 downto 16);
          when x"0A" => fog_r <= i_data(63 downto 56);     -- FOG
          when x"18" => ofs_r(0) <= i_data(47 downto 32) & i_data(15 downto 0);  -- XYOFFSET_1
          when x"19" => ofs_r(1) <= i_data(47 downto 32) & i_data(15 downto 0);  -- XYOFFSET_2
          when x"1A" => ac_r <= i_data(0);                 -- PRMODECONT
          when x"1B" => prmode_r <= i_data(10 downto 3);   -- PRMODE
          when x"04" | x"05" | x"0C" | x"0D" =>            -- XYZF2, XYZ2, XYZF3, XYZ3
            vtx.x := i_data(15 downto 0);
            vtx.y := i_data(31 downto 16);
            if i_reg(0) = '0' then                         -- XYZF2, XYZF3
              vtx.z := x"00" & i_data(55 downto 32);
              vtx.f := i_data(63 downto 56);
            else                                           -- XYZ2, XYZ3
              vtx.z := i_data(63 downto 32);
              vtx.f := fog_r;
            end if;
            vtx.rgba := rgbaq_r(31 downto 0);
            vtx.q    := rgbaq_r(63 downto 32);
            vtx.s    := st_r(31 downto 0);
            vtx.t    := st_r(63 downto 32);
            vtx.u    := u_r;
            vtx.v    := v_r;
            -- vertex(): the new vertex goes to slot count (count 3 is not possible, slot 2 then)
            q := queue_r;
            c := count_r;
            if c = 3 then
              c := to_unsigned(2, 2);
            end if;
            q(to_integer(c)) := vtx;
            c := c + 1;
            -- kick()
            n := needed(prim_r(2 downto 0));
            if c >= n then
              if i_reg(3) = '0' then                       -- XYZF2, XYZ2: draw
                if ac_r = '1' then
                  attr := prim_r;
                else
                  attr := prmode_r & prim_r(2 downto 0);
                end if;
                if attr(9) = '1' then
                  ofs := ofs_r(1);
                else
                  ofs := ofs_r(0);
                end if;
                valid_r        <= '1';
                prim_out.ptype <= prim_r(2 downto 0);
                prim_out.attr  <= attr;
                prim_out.ctxt  <= attr(9);
                prim_out.nvert <= n;
                prim_out.ofx   <= ofs(15 downto 0);
                prim_out.ofy   <= ofs(31 downto 16);
                prim_out.v     <= q;
              end if;
              case prim_r(2 downto 0) is
                when "010" =>                              -- line strip
                  q(0) := q(1);
                  c    := to_unsigned(1, 2);
                when "100" =>                              -- triangle strip
                  q(0) := q(1);
                  q(1) := q(2);
                  c    := to_unsigned(2, 2);
                when "101" =>                              -- triangle fan
                  q(1) := q(2);
                  c    := to_unsigned(2, 2);
                when others =>
                  c    := to_unsigned(0, 2);
              end case;
            end if;
            queue_r <= q;
            count_r <= c;
          when others => null;
        end case;
      end if;
    end if;
  end process;

end architecture rtl;
