-------------------------------------------------------------------------------
-- Title      : GS triangle attributes of one pixel from the integer planes (PLAN_PERFORMANCE S5)
-- File       : gs_dda_eval.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- License    : MIT
-- Created    : 2026-11-11
-------------------------------------------------------------------------------
-- Description:
-- Gives the colour, the Z and the texture coordinate of one pixel of a TRIANGLE. The planes come from
-- gs_tri_dda (ports o_pl_*). The rules are the rules of gs_tri_dda (see its header): the pixel stream for
-- the colour and the Z, the coordinate port for the texture coordinate. The unit is a pipeline without
-- back pressure. It takes one position in each clock. The latency is LAT clocks.
-- The tile stage of the textured triangle (gs_ttile) has two units, one for each texture lane.
-- Inputs: the planes, i_minx, i_miny, i_fst, i_tw and i_th must be stable while a position is in the unit.
--   Attribute k (0 R, 1 G, 2 B, 3 A, 4 Z, 5 S or U, 6 T or V, 7 Q) is at bits 52 * k + 51 to 52 * k.
-- Outputs: o_rgba, o_z as the pixel stream of gs_tri_dda. o_s, o_t: the floats for gs_texlin_addr
--   (FST = 1: the texel coordinate, as o_sf and o_tf of gs_tri_dda. FST = 0: as o_s and o_t of gs_tri_dda).
--   o_u, o_v: the 12.4 form of the coordinate for gs_tex (FST = 1 and the nearest filter), as o_u and o_v of gs_tri_dda.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_dda_eval is
  generic (
    LAT : positive := 32                               -- fixed: 9 + 23 (see gs_tri_dda, LAT_TQ)
  );
  port (
    clk     : in  std_logic;
    rst     : in  std_logic;
    i_pl_o  : in  std_logic_vector(415 downto 0);
    i_pl_dx : in  std_logic_vector(415 downto 0);
    i_pl_dy : in  std_logic_vector(415 downto 0);
    i_minx  : in  std_logic_vector(10 downto 0);
    i_miny  : in  std_logic_vector(10 downto 0);
    i_fst   : in  std_logic;
    i_tw    : in  std_logic_vector(3 downto 0);         -- TEX0.TW, at most 10
    i_th    : in  std_logic_vector(3 downto 0);         -- TEX0.TH, at most 10
    i_valid : in  std_logic;
    i_x     : in  std_logic_vector(10 downto 0);
    i_y     : in  std_logic_vector(10 downto 0);
    o_valid : out std_logic;
    o_rgba  : out std_logic_vector(31 downto 0);
    o_z     : out std_logic_vector(31 downto 0);
    o_s     : out std_logic_vector(31 downto 0);
    o_t     : out std_logic_vector(31 downto 0);
    o_u     : out std_logic_vector(15 downto 0);        -- FST = 1: floor(U8 / 16), the 12.4 form (as o_u of gs_tri_dda)
    o_v     : out std_logic_vector(15 downto 0)
  );
end entity gs_dda_eval;

architecture rtl of gs_dda_eval is
  constant NDIV : natural := 23;
  constant CD   : natural := LAT - 5;                   -- delay of the colour and the Z after the clamp stage

  signal q_v     : std_logic_vector(1 to LAT) := (others => '0');
  signal t_dx, t_dy : std_logic_vector(10 downto 0) := (others => '0');
  type t_v24 is array (0 to 3) of std_logic_vector(23 downto 0);
  signal vcol    : t_v24;
  signal vz      : std_logic_vector(51 downto 0);
  type t_cd is array (1 to CD) of std_logic_vector(63 downto 0);
  signal cdl     : t_cd := (others => (others => '0'));
  signal c_rgba, c_z : std_logic_vector(31 downto 0) := (others => '0');
  signal vs, vt, vq : std_logic_vector(39 downto 0);
  signal mag_u, mag_v, dmag : unsigned(27 downto 0) := (others => '0');
  signal sg_u, sg_v : std_logic := '0';
  type t_rem is array (0 to NDIV) of unsigned(28 downto 0);
  type t_dv  is array (0 to NDIV) of unsigned(27 downto 0);
  type t_q   is array (0 to NDIV) of unsigned(22 downto 0);
  signal du_rem, dv_rem : t_rem := (others => (others => '0'));
  signal dd      : t_dv := (others => (others => '0'));
  signal du_num, dv_num, du_q, dv_q : t_q := (others => (others => '0'));
  signal du_sg, dv_sg, du_sat, dv_sat : std_logic_vector(0 to NDIV) := (others => '0');
  signal u8, v8  : signed(23 downto 0) := (others => '0');
  signal fu_mag, fv_mag : unsigned(23 downto 0) := (others => '0');
  signal fu_i, fv_i : std_logic_vector(15 downto 0) := (others => '0');
  signal fu_sg, fv_sg   : std_logic := '0';

  function lz24(m : unsigned(23 downto 0)) return unsigned is
  begin
    for i in 23 downto 0 loop
      if m(i) = '1' then
        return to_unsigned(23 - i, 5);
      end if;
    end loop;
    return to_unsigned(0, 5);
  end function;

  -- IEEE single of (-1)^sg * mag * 2^-eo, mag has lz leading zeros (mag = 0 gives +0)
  function mk_float(sg : std_logic; mag : unsigned(23 downto 0); lz : unsigned(4 downto 0); eo : natural) return std_logic_vector is
    variable m : unsigned(23 downto 0);
    variable e : unsigned(7 downto 0);
  begin
    if mag = 0 then
      return x"00000000";
    end if;
    m := shift_left(mag, to_integer(lz));
    e := to_unsigned(127 + 23 - eo, 8) - resize(lz, 8);
    return sg & std_logic_vector(e) & std_logic_vector(m(22 downto 0));
  end function;

  function pl(v : std_logic_vector(415 downto 0); k : natural; w : positive) return std_logic_vector is
  begin
    return v(52 * k + w - 1 downto 52 * k);
  end function;
begin

  g_col : for i in 0 to 3 generate
    u_pl : entity work.gs_dda_plane
      generic map (W => 24)
      port map (clk => clk, i_o => pl(i_pl_o, i, 24), i_dx => pl(i_pl_dx, i, 24), i_dy => pl(i_pl_dy, i, 24),
                i_x => t_dx, i_y => t_dy, o_v => vcol(i));
  end generate g_col;
  u_plz : entity work.gs_dda_plane
    generic map (W => 52)
    port map (clk => clk, i_o => pl(i_pl_o, 4, 52), i_dx => pl(i_pl_dx, 4, 52), i_dy => pl(i_pl_dy, 4, 52),
              i_x => t_dx, i_y => t_dy, o_v => vz);
  u_pls : entity work.gs_dda_plane
    generic map (W => 40)
    port map (clk => clk, i_o => pl(i_pl_o, 5, 40), i_dx => pl(i_pl_dx, 5, 40), i_dy => pl(i_pl_dy, 5, 40),
              i_x => t_dx, i_y => t_dy, o_v => vs);
  u_plt : entity work.gs_dda_plane
    generic map (W => 40)
    port map (clk => clk, i_o => pl(i_pl_o, 6, 40), i_dx => pl(i_pl_dx, 6, 40), i_dy => pl(i_pl_dy, 6, 40),
              i_x => t_dx, i_y => t_dy, o_v => vt);
  u_plq : entity work.gs_dda_plane
    generic map (W => 40)
    port map (clk => clk, i_o => pl(i_pl_o, 7, 40), i_dx => pl(i_pl_dx, 7, 40), i_dy => pl(i_pl_dy, 7, 40),
              i_x => t_dx, i_y => t_dy, o_v => vq);

  p_ev : process (clk)
    variable s12 : signed(11 downto 0);
    variable s36 : signed(35 downto 0);
    variable sd, td, qd : signed(27 downto 0);
    variable us, vv     : signed(19 downto 0);
    variable nu, nv     : unsigned(45 downto 0);
    variable r          : unsigned(28 downto 0);
    variable qm         : signed(23 downto 0);
    variable cr, cz     : std_logic_vector(31 downto 0);
    variable twn, thn   : natural range 0 to 15;
  begin
    if rising_edge(clk) then
      twn := to_integer(unsigned(i_tw));
      thn := to_integer(unsigned(i_th));
      -- stage 1: position relative to the box. Stages 2 to 4: the planes.
      q_v(1) <= i_valid;
      t_dx   <= std_logic_vector(unsigned(i_x) - unsigned(i_minx));
      t_dy   <= std_logic_vector(unsigned(i_y) - unsigned(i_miny));
      for i in 2 to LAT loop
        q_v(i) <= q_v(i - 1);
      end loop;
      -- stage 5: clamp of the colour and the Z, then a delay line to the output
      for i in 0 to 3 loop
        s12 := signed(vcol(i)(23 downto 12));
        if s12 < 0 then
          cr(8 * i + 7 downto 8 * i) := x"00";
        elsif s12 > 255 then
          cr(8 * i + 7 downto 8 * i) := x"FF";
        else
          cr(8 * i + 7 downto 8 * i) := std_logic_vector(s12(7 downto 0));
        end if;
      end loop;
      s36 := signed(vz(51 downto 16));
      if s36 < 0 then
        cz := x"00000000";
      elsif s36(35 downto 32) /= "0000" then
        cz := x"FFFFFFFF";
      else
        cz := std_logic_vector(s36(31 downto 0));
      end if;
      cdl(1) <= cz & cr;
      for i in 2 to CD loop
        cdl(i) <= cdl(i - 1);
      end loop;
      -- stage 5: sizes and signs
      if i_fst = '1' then
        us := signed(vs(27 downto 8));
        vv := signed(vt(27 downto 8));
        mag_u <= unsigned(resize(abs(resize(us, 28)), 28));
        mag_v <= unsigned(resize(abs(resize(vv, 28)), 28));
        sg_u  <= us(19);
        sg_v  <= vv(19);
        dmag  <= to_unsigned(1, 28);
      else
        sd := signed(vs(39 downto 12));
        td := signed(vt(39 downto 12));
        qd := signed(vq(39 downto 12));
        if sd(27) = '1' then mag_u <= unsigned(-sd); else mag_u <= unsigned(sd); end if;
        if td(27) = '1' then mag_v <= unsigned(-td); else mag_v <= unsigned(td); end if;
        if qd = 0 then
          dmag <= to_unsigned(1, 28);
          sg_u <= sd(27);
          sg_v <= td(27);
        else
          if qd(27) = '1' then dmag <= unsigned(-qd); else dmag <= unsigned(qd); end if;
          sg_u <= sd(27) xor qd(27);
          sg_v <= td(27) xor qd(27);
        end if;
      end if;
      -- stage 6: numerator, saturation, first remainder
      if i_fst = '1' then
        nu := resize(mag_u, 46);
        nv := resize(mag_v, 46);
      else
        nu := shift_left(resize(mag_u, 46), twn + 8);
        nv := shift_left(resize(mag_v, 46), thn + 8);
      end if;
      du_rem(0) <= resize(nu(45 downto 23), 29);
      dv_rem(0) <= resize(nv(45 downto 23), 29);
      du_num(0) <= nu(22 downto 0);
      dv_num(0) <= nv(22 downto 0);
      du_q(0)   <= (others => '0');
      dv_q(0)   <= (others => '0');
      if resize(nu(45 downto 23), 28) >= dmag then du_sat(0) <= '1'; else du_sat(0) <= '0'; end if;
      if resize(nv(45 downto 23), 28) >= dmag then dv_sat(0) <= '1'; else dv_sat(0) <= '0'; end if;
      du_sg(0)  <= sg_u;
      dv_sg(0)  <= sg_v;
      dd(0)     <= dmag;
      -- stages 7 to 6 + NDIV: one quotient bit in each stage
      for i in 1 to NDIV loop
        dd(i)     <= dd(i - 1);
        du_sg(i)  <= du_sg(i - 1);
        dv_sg(i)  <= dv_sg(i - 1);
        du_sat(i) <= du_sat(i - 1);
        dv_sat(i) <= dv_sat(i - 1);
        du_num(i) <= du_num(i - 1)(21 downto 0) & '0';
        dv_num(i) <= dv_num(i - 1)(21 downto 0) & '0';
        r := du_rem(i - 1)(27 downto 0) & du_num(i - 1)(22);
        if r >= resize(dd(i - 1), 29) then
          du_rem(i) <= r - resize(dd(i - 1), 29);
          du_q(i)   <= du_q(i - 1)(21 downto 0) & '1';
        else
          du_rem(i) <= r;
          du_q(i)   <= du_q(i - 1)(21 downto 0) & '0';
        end if;
        r := dv_rem(i - 1)(27 downto 0) & dv_num(i - 1)(22);
        if r >= resize(dd(i - 1), 29) then
          dv_rem(i) <= r - resize(dd(i - 1), 29);
          dv_q(i)   <= dv_q(i - 1)(21 downto 0) & '1';
        else
          dv_rem(i) <= r;
          dv_q(i)   <= dv_q(i - 1)(21 downto 0) & '0';
        end if;
      end loop;
      -- stage 7 + NDIV: sign, floor, saturation
      qm := signed(resize(du_q(NDIV), 24));
      if du_sat(NDIV) = '1' then
        if du_sg(NDIV) = '1' then u8 <= x"800000"; else u8 <= x"7FFFFF"; end if;
      elsif du_sg(NDIV) = '1' then
        if du_rem(NDIV) /= 0 then u8 <= -qm - 1; else u8 <= -qm; end if;
      else
        u8 <= qm;
      end if;
      qm := signed(resize(dv_q(NDIV), 24));
      if dv_sat(NDIV) = '1' then
        if dv_sg(NDIV) = '1' then v8 <= x"800000"; else v8 <= x"7FFFFF"; end if;
      elsif dv_sg(NDIV) = '1' then
        if dv_rem(NDIV) /= 0 then v8 <= -qm - 1; else v8 <= -qm; end if;
      else
        v8 <= qm;
      end if;
      -- stage 8 + NDIV: size
      if u8(23) = '1' then fu_mag <= unsigned(-u8); else fu_mag <= unsigned(u8); end if;
      if v8(23) = '1' then fv_mag <= unsigned(-v8); else fv_mag <= unsigned(v8); end if;
      fu_sg <= u8(23);
      fv_sg <= v8(23);
      fu_i  <= std_logic_vector(u8(19 downto 4));
      fv_i  <= std_logic_vector(v8(19 downto 4));
      o_u   <= fu_i;
      o_v   <= fv_i;
      -- stage 9 + NDIV: outputs
      if i_fst = '1' then
        o_s <= mk_float(fu_sg, fu_mag, lz24(fu_mag), 4);
        o_t <= mk_float(fv_sg, fv_mag, lz24(fv_mag), 4);
      else
        o_s <= mk_float(fu_sg, fu_mag, lz24(fu_mag), 8 + twn);
        o_t <= mk_float(fv_sg, fv_mag, lz24(fv_mag), 8 + thn);
      end if;
      c_rgba <= cdl(CD)(31 downto 0);
      c_z    <= cdl(CD)(63 downto 32);
      if rst = '1' then
        q_v <= (others => '0');
      end if;
    end if;
  end process p_ev;

  -- The colour of a position is in cdl(1) after stage 5 (5 clocks after i_valid). The output register is LAT clocks
  -- after i_valid: cdl(1) at 5, cdl(k) at 4 + k, cdl(CD) at LAT - 1, c_rgba at LAT.
  assert LAT = 9 + NDIV report "gs_dda_eval: LAT must be 32" severity failure;
  o_valid <= q_v(LAT);
  o_rgba  <= c_rgba;
  o_z     <= c_z;
end architecture rtl;
