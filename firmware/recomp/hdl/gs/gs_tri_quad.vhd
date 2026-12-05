-------------------------------------------------------------------------------
-- Title      : Quad raster front end: 4 lattice rasterizers, 2 x 2 quads (PLAN_PERFORMANCE)
-- File       : gs_tri_quad.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-10
-------------------------------------------------------------------------------
-- Description:
-- Draws one TRIANGLE primitive as aligned 2 x 2 quads for gs_quad_path.
-- Four gs_tri_iip units (STEP = 2) scan the four pixel lattices of the box. Lane l
-- has the pixels with x mod 2 = l mod 2 and y mod 2 = l / 2. Each unit does the
-- float operations of the CPU GS for its pixels without a change. A pixel value does not
-- depend on other pixels (the weights come from the edge values of the pixel, there is no
-- running sum). Thus each pixel is the same as the pixel of one gs_tri_iip unit (STEP = 1).
--
-- Merge: each lane gives its pixels in the order of its scan (line by line, left to right).
-- The quad key of a pixel is (y / 2, x / 2). The keys of a lane increase. The merge waits
-- until each lane shows a pixel or has finished. The current key is the smallest key of the
-- lanes that show a pixel. All lanes with this key give their pixel in the same clock.
-- The output is one quad (x and y even, mask of 4 bits, colour and Z of each lane).
-- The quads come in the order of the keys. A quad without pixels does not come.
--
-- Rate: each lane scans one position in each clock, thus the box takes a quarter of the clocks
-- of one gs_tri_iip unit. The output gives one quad in each clock.
-- Setup: each unit does its own setup (also the division of the area). The setup latency is
-- the latency of gs_tri_iip. A shared setup would save 3 dividers (open item).
--
-- Interface: i_start (pulse, only if o_busy = 0) and the register values as gs_tri_iip.
-- o_busy is a register value: '1' in the clock after i_start, and it goes to '0' one clock after the end.
-- o_valid = 1 shows one quad. The quad passes if i_ready = 1 at the clock.
-- o_done is a pulse of 1 clock after the last quad. o_valid is 0 with o_done.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_tri_quad is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    i_start    : in  std_logic;
    i_scissor  : in  std_logic_vector(63 downto 0);
    i_xyoffset : in  std_logic_vector(63 downto 0);
    i_scanmsk  : in  std_logic_vector(1 downto 0);
    i_iip      : in  std_logic;
    i_xyz0     : in  std_logic_vector(63 downto 0);
    i_xyz1     : in  std_logic_vector(63 downto 0);
    i_xyz2     : in  std_logic_vector(63 downto 0);
    i_rgbaq0   : in  std_logic_vector(63 downto 0);
    i_rgbaq1   : in  std_logic_vector(63 downto 0);
    i_rgbaq2   : in  std_logic_vector(63 downto 0);
    o_busy     : out std_logic;
    o_done     : out std_logic;
    -- quad stream (pixel p = (x + p mod 2, y + p / 2))
    o_valid    : out std_logic;
    i_ready    : in  std_logic;
    o_x        : out std_logic_vector(10 downto 0);   -- even
    o_y        : out std_logic_vector(10 downto 0);   -- even
    o_mask     : out std_logic_vector(3 downto 0);
    o_rgba     : out std_logic_vector(127 downto 0);  -- lane p in bits 32 p + 31 .. 32 p
    o_z        : out std_logic_vector(127 downto 0)
  );
end entity gs_tri_quad;

architecture rtl of gs_tri_quad is
  type v11_t is array (0 to 3) of std_logic_vector(10 downto 0);
  type v32_t is array (0 to 3) of std_logic_vector(31 downto 0);
  type key_t is array (0 to 3) of unsigned(19 downto 0);

  signal l_busy, l_done, l_valid, l_ready : std_logic_vector(3 downto 0);
  signal l_x, l_y : v11_t;
  signal l_rgba, l_z : v32_t;
  signal fin  : std_logic_vector(3 downto 0) := (others => '0');   -- lane has finished
  signal run  : std_logic := '0';                                 -- a primitive is active
  signal take : std_logic_vector(3 downto 0);
  signal step : std_logic;                                        -- a quad goes to the output register
  signal all_fin : std_logic;
  signal ov   : std_logic := '0';
  signal ox, oy : std_logic_vector(10 downto 0) := (others => '0');
  signal om   : std_logic_vector(3 downto 0) := (others => '0');
  signal orgba, oz : std_logic_vector(127 downto 0) := (others => '0');
  signal done_q : std_logic := '0';
  signal busy_q : std_logic := '0';
begin

  g_lane : for l in 0 to 3 generate
    u_tri : entity work.gs_tri_iip
      generic map (STEP => 2, LAT_X => l mod 2, LAT_Y => l / 2)
      port map (
        clk => clk, rst => rst, i_start => i_start, i_scissor => i_scissor, i_xyoffset => i_xyoffset,
        i_scanmsk => i_scanmsk, i_iip => i_iip, i_xyz0 => i_xyz0, i_xyz1 => i_xyz1, i_xyz2 => i_xyz2,
        i_rgbaq0 => i_rgbaq0, i_rgbaq1 => i_rgbaq1, i_rgbaq2 => i_rgbaq2,
        o_busy => l_busy(l), o_done => l_done(l), o_over => open,
        o_valid => l_valid(l), i_ready => l_ready(l),
        o_x => l_x(l), o_y => l_y(l), o_rgba => l_rgba(l), o_z => l_z(l));
  end generate;

  -- merge: smallest key of the lanes that show a pixel. Lane l has the smallest key if its key is not
  -- larger than the key of each other lane that shows a pixel. The 6 pair compares are parallel (no chain).
  p_merge : process (all)
    variable k : key_t;
    variable any, wait_l, min_l : boolean;
  begin
    any := false;
    wait_l := false;
    for l in 0 to 3 loop
      k(l) := unsigned(l_y(l)(10 downto 1)) & unsigned(l_x(l)(10 downto 1));
      if l_valid(l) = '1' then
        any := true;
      elsif fin(l) = '0' then
        wait_l := true;   -- the lane can still give a pixel with a smaller key
      end if;
    end loop;
    take <= (others => '0');
    step <= '0';
    if run = '1' and any and not wait_l and (ov = '0' or i_ready = '1') then
      step <= '1';
      for l in 0 to 3 loop
        min_l := l_valid(l) = '1';
        for j in 0 to 3 loop
          if j /= l and l_valid(j) = '1' and k(j) < k(l) then min_l := false; end if;
        end loop;
        if min_l then take(l) <= '1'; end if;
      end loop;
    end if;
  end process p_merge;

  l_ready <= take;
  all_fin <= '1' when (fin or l_done) = "1111" else '0';

  p_out : process (clk)
  begin
    if rising_edge(clk) then
      done_q <= '0';
      if rst = '1' then
        ov <= '0'; fin <= (others => '0'); run <= '0';
      else
        if i_start = '1' then
          run <= '1';
          fin <= (others => '0');
        else
          fin <= fin or l_done;
        end if;
        if step = '1' then
          ov <= '1';
          om <= take;
          for l in 0 to 3 loop
            if take(l) = '1' then
              ox <= l_x(l)(10 downto 1) & '0';
              oy <= l_y(l)(10 downto 1) & '0';
            end if;
            orgba(32 * l + 31 downto 32 * l) <= l_rgba(l);
            oz(32 * l + 31 downto 32 * l) <= l_z(l);
          end loop;
        elsif i_ready = '1' then
          ov <= '0';
        end if;
        -- end of the primitive: all lanes have finished, no quad in the output register
        if run = '1' and i_start = '0' and all_fin = '1' and l_valid = "0000" and
           (ov = '0' or i_ready = '1') and step = '0' then
          run <= '0';
          done_q <= '1';
        end if;
      end if;
      -- o_busy is a register value: '1' from the clock after i_start, '0' one clock after the last activity
      if run = '1' or l_busy /= "0000" or ov = '1' or i_start = '1' then busy_q <= '1'; else busy_q <= '0'; end if;
      if rst = '1' then busy_q <= '0'; end if;
    end if;
  end process p_out;

  o_valid <= ov and not done_q;
  o_x <= ox;
  o_y <= oy;
  o_mask <= om;
  o_rgba <= orgba;
  o_z <= oz;
  o_done <= done_q;
  o_busy <= busy_q;
end architecture rtl;
