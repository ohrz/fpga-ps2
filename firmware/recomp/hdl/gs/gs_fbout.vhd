-------------------------------------------------------------------------------
-- Title      : Frame buffer writer for the GS picture (PLAN M5)
-- File       : gs_fbout.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Writes the pixel stream of gs_pcrtc into a linear frame buffer in DDR. The
-- DRM plane of the base system (frame buffer read, format XR24 = XRGB8888) shows the
-- buffer. This unit needs no change of the HDMI pipeline.
--
-- Pixel layout: one 32-bit little-endian word for each pixel. Bits 7..0 are B,
-- 15..8 are G, 23..16 are R and 31..24 are X_BYTE. The row y of the picture
-- starts at the byte address base + (OFFY + y) * STRIDE_BYTES + OFFX * 4.
--
-- Placement: the picture goes to the centre of the buffer. H_REP and V_REP (1
-- or 2) repeat each pixel and each row. The size is W * H_REP by H * V_REP.
--  * A picture that is smaller than the buffer has a border. The unit does
--    not write the border. The border keeps the old data of the buffer. Linux
--    sets the buffers to black one time. A change of the size leaves old
--    pixels in the border.
--  * A picture that is larger than the buffer is cut at the right and at the
--    bottom.
--  * OFFX is a multiple of 4 pixels. Thus each burst starts at a 16-byte
--    address.
--
-- Use: put i_base0 and i_base1 (byte addresses, multiple of 16) on the
-- inputs. Wait until o_busy = '0'. Set the start of gs_pcrtc. Put the size
-- (o_width and o_height of gs_pcrtc) on i_width and i_height. The unit
-- reads the size with the first pixel (i_sof). The frame is complete when
-- o_frame_done is high for one clock. At that clock o_front shows the buffer
-- that has the new picture. Linux must show this buffer.
--
-- Double buffer: the unit writes a frame into the back buffer. The buffer
-- that is not the back buffer keeps the last complete frame. At the end of
-- a complete frame the buffers change their role. A frame with an error does
-- not change the roles. The next frame uses the same back buffer.
-- A frame has an error in these cases (o_frame_drop is high for one clock):
--  * The line buffer is full and STALL_EN is false (the AXI side is too slow).
--    With STALL_EN = true this case cannot occur (see Stall).
--  * The width is 0 or more than MAX_W, the height is 0, or the pixels do
--    not agree with i_width.
--  * An AXI write response is not OKAY.
--  * i_sof comes while o_busy = '1'. The unit ignores the pixels of this
--    frame up to its i_eof. The frame in work is not affected.
--
-- Data path: the line buffer has 4 banks of 32-bit words (pixel x is in bank
-- x mod 4). The read side gets 4 pixels (one 16-byte beat) in each clock. Each
-- bank is a separate signal (ring0 to ring3). Each bank has an asynchronous read
-- port. The synthesis tool makes distributed RAM from each bank. One array of
-- all banks is not inferred as RAM by Vivado.
--
-- AXI4 master: write only, 128-bit data, size 16 bytes, INCR, bursts of
-- MAX_BEATS beats at most, no burst crosses a 4 KiB boundary. The address
-- channel runs up to AW_AHEAD bursts before the data channel. The data channel
-- does not wait for AWREADY (AXI4 A3.3.1). The unit has no AXI ID. The top level ties AWCACHE, AWPROT, AWLOCK, AWQOS and AWID.
-- The unit uses one clock for the stream and for the AXI port.
--
-- Burst path: the address channel sends one burst address in each clock. The
-- first burst of a row follows the last burst of the row before without an idle
-- clock. When the address channel loads an address into its output register, the
-- unit also puts the burst into a queue of AW_AHEAD entries. An entry has the
-- beats of the burst and a flag for the last burst of a row. The data channel
-- takes the bursts from this queue. It does not wait for the AW handshake. Thus
-- the data of a burst can come before, with or after its address (AXI4 A3.3.1).
-- A slave that waits for WVALID before it gives AWREADY does not stop the unit.
-- The data channel can lead the address channel by one burst at most: the next
-- burst goes into the queue only after the slave has accepted the open address.
-- The data channel takes the first beat of a burst in the clock of the last beat
-- of the burst before. The first beat of the next row follows in the same way.
-- Thus the data channel gives one beat in each clock if WREADY = '1'. It has no
-- idle clock between two bursts and between two rows. The address channel loads
-- a new address if two conditions are true. The address register is free (no
-- open address, or AWREADY = '1'). The queue has a free entry. A slave that
-- accepts one address at a time, or that needs idle clocks between two bursts,
-- limits the rate. The testbench model axi_mem_model is such a slave.
--
-- Rate: gs_pcrtc gives one pixel in each clock. The AXI side needs on average
-- one beat in 4 / H_REP clocks. It needs the latency of the first burst of each
-- row too. The line buffer absorbs LINES rows of delay.
-- With a repeat of 2 in both directions the AXI side needs one beat in each clock.
-- This is the peak rate of the port. The unit gives it if the slave accepts one
-- beat in each clock.
-- Narrow pictures: a row of 1 to 4 pixels is one burst of one beat. The unit
-- writes one such row in each clock. A row stays in the line buffer for 4 clocks
-- (end of the row, address register and queue, first beat, release). Thus
-- LINES rows give LINES / 4 rows in each clock at most. After a cache miss of
-- gs_mem, 8 rows (one GS block) arrive in 8 clocks and fill fewer than 8 rows
-- of the buffer.
--
-- Stall (generic STALL_EN, default true): o_ready is the stall output. Connect it to
-- i_ready of gs_pcrtc. o_ready is a flip-flop. It is '0' when the next pixel is the
-- first pixel of a row and the line buffer has no free row (LINES rows are in use). A
-- row is free one clock after the data channel has written its last beat.
-- The unit takes a pixel only if i_valid = '1' and o_ready = '1' in the same clock.
-- gs_pcrtc holds the pixel and its flags while i_ready = '0'. This is a valid and
-- ready handshake, thus the unit needs no margin for pixels in flight. The unit
-- computes o_ready from the state after the pixel of this clock. Thus o_ready is
-- '1' only if a row is free for the pixel that can move in the next clock.
-- The line buffer cannot overrun, and the stall costs only frame time (it is the
-- time that the AXI side needs). The unit has no deadlock: each row in the buffer
-- is complete, and the AXI side does not need more pixels to write it.
-- If the source ignores o_ready, the unit ignores each pixel that comes while
-- o_ready = '0'. The frame has an error then. With STALL_EN = false, o_ready is
-- always '1' and a full line buffer drops the frame (the safety path of the
-- unit). The pixels that come when the frame is ignored are always taken.
-----------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_fbout is
  generic (
    FB_W         : positive := 1280;   -- pixels in a row of the frame buffer, multiple of 4
    FB_H         : positive := 720;    -- rows of the frame buffer
    STRIDE_BYTES : positive := 5120;   -- bytes from row to row, multiple of 16, at least FB_W * 4
    H_REP        : positive range 1 to 2 := 1;   -- repeat of each pixel
    V_REP        : positive range 1 to 2 := 1;   -- repeat of each row
    MAX_W        : positive := 640;    -- largest input width, multiple of 4
    LINES        : positive := 8;      -- rows in the line buffer
    MAX_BEATS    : positive range 1 to 256 := 16;   -- beats in a burst
    AW_AHEAD     : positive range 1 to 100 := 4;    -- bursts that the address channel can lead
    X_BYTE       : std_logic_vector(7 downto 0) := x"FF";
    STALL_EN     : boolean := true     -- true: o_ready stalls gs_pcrtc, false: o_ready = '1' and a full buffer drops the frame
  );
  port (
    clk            : in  std_logic;
    rst            : in  std_logic;                       -- synchronous, active high
    -- pixel stream of gs_pcrtc
    i_valid        : in  std_logic;
    i_sof          : in  std_logic;
    i_eol          : in  std_logic;
    i_eof          : in  std_logic;
    i_r            : in  std_logic_vector(7 downto 0);
    i_g            : in  std_logic_vector(7 downto 0);
    i_b            : in  std_logic_vector(7 downto 0);
    i_width        : in  std_logic_vector(11 downto 0);   -- valid at i_sof
    i_height       : in  std_logic_vector(11 downto 0);   -- valid at i_sof
    o_ready        : out std_logic;                       -- stall output: connect to i_ready of gs_pcrtc
    -- frame buffers (byte addresses, multiple of 16, stable while o_busy = '1')
    i_base0        : in  std_logic_vector(31 downto 0);
    i_base1        : in  std_logic_vector(31 downto 0);
    -- status
    o_busy         : out std_logic;                       -- a frame is in work
    o_frame_done   : out std_logic;                       -- one clock: complete frame
    o_frame_drop   : out std_logic;                       -- one clock: frame with error
    o_front        : out std_logic;                       -- buffer of the last complete frame
    o_frame_cnt    : out std_logic_vector(15 downto 0);   -- complete frames
    o_drop_cnt     : out std_logic_vector(15 downto 0);   -- frames with error
    -- AXI4 write master
    o_axi_awaddr   : out std_logic_vector(31 downto 0);
    o_axi_awlen    : out std_logic_vector(7 downto 0);
    o_axi_awsize   : out std_logic_vector(2 downto 0);
    o_axi_awburst  : out std_logic_vector(1 downto 0);
    o_axi_awvalid  : out std_logic;
    i_axi_awready  : in  std_logic;
    o_axi_wdata    : out std_logic_vector(127 downto 0);
    o_axi_wstrb    : out std_logic_vector(15 downto 0);
    o_axi_wlast    : out std_logic;
    o_axi_wvalid   : out std_logic;
    i_axi_wready   : in  std_logic;
    i_axi_bresp    : in  std_logic_vector(1 downto 0);
    i_axi_bvalid   : in  std_logic;
    o_axi_bready   : out std_logic
  );
end entity gs_fbout;

architecture rtl of gs_fbout is

  constant SLOT_W : natural := MAX_W / 4;   -- groups of 4 pixels in a row of the line buffer

  type bank_t is array (0 to LINES * SLOT_W - 1) of std_logic_vector(31 downto 0);
  signal ring0, ring1, ring2, ring3 : bank_t := (others => (others => '0'));

  type fstate_t is (F_IDLE, F_RUN);
  signal fstate : fstate_t := F_IDLE;

  -- frame control (driven by p_frame)
  signal wb        : std_logic := '0';      -- back buffer
  signal front     : std_logic := '1';
  signal rx_on     : std_logic := '0';      -- pixels of the frame go to the line buffer
  signal lost      : std_logic := '0';      -- pixels of a frame are ignored
  signal bad_in    : std_logic := '0';
  signal in_eof    : std_logic := '0';
  signal ready_r   : std_logic := '1';      -- stall output: '0' = no free row for the next first pixel
  signal in_x      : natural range 0 to MAX_W := 0;
  signal in_slot   : natural range 0 to LINES - 1 := 0;
  signal in_started : natural range 0 to 4095 := 0;
  signal lines_done : natural range 0 to 4095 := 0;
  signal r_w       : natural range 0 to 4095 := 0;
  signal r_nout    : natural range 0 to 4096 := 0;    -- pixels written in each row
  signal r_beats   : natural range 0 to 1024 := 0;    -- beats in each row
  signal r_nlast   : natural range 0 to 4 := 4;       -- pixels in the last beat
  signal r_rows    : natural range 0 to 4096 := 0;    -- rows written
  signal r_row0    : unsigned(31 downto 0) := (others => '0');
  signal frame_cnt : unsigned(15 downto 0) := (others => '0');
  signal drop_cnt  : unsigned(15 downto 0) := (others => '0');
  signal frame_done_r, frame_drop_r : std_logic := '0';

  -- address channel (driven by p_aw). aw_addr and aw_rem describe the next burst: aw_rem beats are left
  -- in the row aw_line, aw_rep. aw_row is the start of this row.
  signal aw_init   : std_logic := '1';                            -- '1': the first row of the frame is not loaded
  signal aw_line   : natural range 0 to 4095 := 0;
  signal aw_rep    : natural range 0 to 2 := 0;
  signal aw_row    : unsigned(31 downto 0) := (others => '0');   -- start of this row
  signal aw_addr   : unsigned(31 downto 0) := (others => '0');
  signal aw_rem    : natural range 0 to 1024 := 0;
  signal awvalid_r : std_logic := '0';
  signal awaddr_r  : std_logic_vector(31 downto 0) := (others => '0');
  signal awlen_r   : std_logic_vector(7 downto 0) := (others => '0');
  signal aw_cnt    : unsigned(7 downto 0) := (others => '0');    -- bursts put into the queue
  signal aw_wp     : natural range 0 to AW_AHEAD := 0;            -- write pointer of the burst queue
  signal pend_b    : natural range 0 to 1023 := 0;                -- bursts without response
  signal berr      : std_logic := '0';

  -- burst queue: p_aw writes an entry when it loads an address into the AW register. p_w reads it. Bits 7..0 are the
  -- beats of the burst minus 1. Bit 8 is '1' for the last burst of a row.
  type desc_arr_t is array (0 to AW_AHEAD - 1) of std_logic_vector(8 downto 0);
  signal desc      : desc_arr_t := (others => (others => '0'));

  -- data channel (driven by p_w)
  signal w_act     : std_logic := '0';                            -- '1': a burst is open, w_bl beats - 1 are left
  signal w_bl      : natural range 0 to 255 := 0;
  signal w_rl      : std_logic := '0';                            -- the open burst is the last burst of its row
  signal w_rp      : natural range 0 to AW_AHEAD := 0;            -- read pointer of the burst queue
  signal w_line    : natural range 0 to 4095 := 0;
  signal w_rep     : natural range 0 to 2 := 0;
  signal w_slot    : natural range 0 to LINES - 1 := 0;
  signal w_grp     : natural range 0 to SLOT_W := 0;
  signal w_ph      : natural range 0 to 1 := 0;
  signal w_cnt     : unsigned(7 downto 0) := (others => '0');    -- bursts that the data channel started
  signal wv        : std_logic := '0';
  signal wd        : std_logic_vector(127 downto 0) := (others => '0');
  signal wstr      : std_logic_vector(15 downto 0) := (others => '0');
  signal wl        : std_logic := '0';

  -- number of beats of the next burst: limited by the rest, MAX_BEATS and the 4 KiB boundary
  function burst_len (a : unsigned(31 downto 0); left_n : natural) return natural is
    variable n : natural;
  begin
    n := 256 - to_integer(a(11 downto 4));
    if n > MAX_BEATS then n := MAX_BEATS; end if;
    if n > left_n then n := left_n; end if;
    return n;
  end function;

begin

  assert FB_W mod 4 = 0 report "gs_fbout: FB_W must be a multiple of 4" severity failure;
  assert MAX_W mod 4 = 0 report "gs_fbout: MAX_W must be a multiple of 4" severity failure;
  assert STRIDE_BYTES mod 16 = 0 and STRIDE_BYTES >= FB_W * 4
    report "gs_fbout: STRIDE_BYTES must be a multiple of 16 and at least FB_W * 4" severity failure;

  o_ready       <= ready_r;
  o_busy        <= '1' when fstate = F_RUN else '0';
  o_frame_done  <= frame_done_r;
  o_frame_drop  <= frame_drop_r;
  o_front       <= front;
  o_frame_cnt   <= std_logic_vector(frame_cnt);
  o_drop_cnt    <= std_logic_vector(drop_cnt);

  o_axi_awaddr  <= awaddr_r;
  o_axi_awlen   <= awlen_r;
  o_axi_awsize  <= "100";
  o_axi_awburst <= "01";
  o_axi_awvalid <= awvalid_r;
  o_axi_wdata   <= wd;
  o_axi_wstrb   <= wstr;
  o_axi_wlast   <= wl;
  o_axi_wvalid  <= wv;
  o_axi_bready  <= '1';

  ---------------------------------------------------------------------------
  -- input stream, line buffer write and frame control
  ---------------------------------------------------------------------------
  p_frame : process (clk)
    variable v_x       : natural range 0 to MAX_W;
    variable v_slot    : natural range 0 to LINES - 1;
    variable v_on      : std_logic;
    variable v_started : natural range 0 to 4095;
    variable v_done    : natural range 0 to 4095;
    variable v_w       : natural range 0 to 4095;
    variable v_bad     : std_logic;
    variable v_lost    : std_logic;
    variable v_take    : std_logic;
    variable v_wl      : natural range 0 to 4095;
    variable w, h      : natural;
    variable wfull     : natural;
    variable hfull     : natural;
    variable offx      : natural;
    variable offy      : natural;
    variable nout      : natural;
    variable rows      : natural;
    variable nlast     : natural;
    variable base      : unsigned(31 downto 0);
  begin
    if rising_edge(clk) then
      frame_done_r <= '0';
      frame_drop_r <= '0';
      if rst = '1' then
        fstate <= F_IDLE; wb <= '0'; front <= '1'; rx_on <= '0'; lost <= '0'; bad_in <= '0';
        ready_r <= '1';
        in_eof <= '0'; in_x <= 0; in_slot <= 0; in_started <= 0; lines_done <= 0;
        frame_cnt <= (others => '0'); drop_cnt <= (others => '0');
      else
        v_x := in_x; v_slot := in_slot; v_on := rx_on; v_started := in_started;
        v_done := lines_done; v_w := r_w; v_bad := bad_in; v_lost := lost;

        v_take := i_valid and ready_r;          -- the pixel moves only with o_ready

        if v_take = '1' then
          if i_sof = '1' then
            if fstate = F_IDLE then
              -- start of a frame
              fstate <= F_RUN;
              in_eof <= '0';
              v_x := 0; v_slot := 0; v_started := 0; v_done := 0; v_bad := '0'; v_lost := '0';
              w := to_integer(unsigned(i_width));
              h := to_integer(unsigned(i_height));
              v_w := w;
              wfull := w * H_REP;
              hfull := h * V_REP;
              if wfull >= FB_W then offx := 0; nout := FB_W;
              else offx := ((FB_W - wfull) / 2 / 4) * 4; nout := wfull; end if;
              if hfull >= FB_H then offy := 0; rows := FB_H;
              else offy := (FB_H - hfull) / 2; rows := hfull; end if;
              nlast := nout mod 4;
              if nlast = 0 then nlast := 4; end if;
              if wb = '0' then base := unsigned(i_base0); else base := unsigned(i_base1); end if;
              base(3 downto 0) := "0000";
              r_nout  <= nout;
              r_beats <= (nout + 3) / 4;
              r_nlast <= nlast;
              r_rows  <= rows;
              r_row0  <= base + to_unsigned(offy * STRIDE_BYTES + offx * 4, 32);
              if w = 0 or w > MAX_W or h = 0 then
                v_bad := '1'; v_on := '0';
              else
                v_on := '1';
              end if;
            else
              -- a frame while the unit is busy: ignore its pixels
              v_lost := '1'; v_on := '0';
            end if;
          end if;

          if v_on = '1' then
            if v_x = 0 then
              -- first pixel of a row: is a row of the line buffer free?
              if v_started - w_line >= LINES then
                v_bad := '1'; v_on := '0';
              else
                v_started := v_started + 1;
              end if;
            end if;
          end if;

          if v_on = '1' then
            case v_x mod 4 is
              when 0 => ring0(v_slot * SLOT_W + v_x / 4) <= X_BYTE & i_r & i_g & i_b;
              when 1 => ring1(v_slot * SLOT_W + v_x / 4) <= X_BYTE & i_r & i_g & i_b;
              when 2 => ring2(v_slot * SLOT_W + v_x / 4) <= X_BYTE & i_r & i_g & i_b;
              when others => ring3(v_slot * SLOT_W + v_x / 4) <= X_BYTE & i_r & i_g & i_b;
            end case;
            if i_eol = '1' then
              if v_x /= v_w - 1 then v_bad := '1'; v_on := '0'; end if;
              v_done := v_done + 1;
              v_x := 0;
              if v_slot = LINES - 1 then v_slot := 0; else v_slot := v_slot + 1; end if;
            elsif v_x = v_w - 1 then
              v_bad := '1'; v_on := '0';          -- row is longer than i_width
            else
              v_x := v_x + 1;
            end if;
          end if;

          if i_eof = '1' then
            v_on := '0';
            if v_lost = '1' then
              v_lost := '0';
              frame_drop_r <= '1';
              drop_cnt <= drop_cnt + 1;
            else
              in_eof <= '1';
            end if;
          end if;
        end if;

        -- end of a frame in work
        if fstate = F_RUN and in_eof = '1' and w_line = lines_done and aw_line = lines_done
           and awvalid_r = '0' and w_act = '0' and wv = '0' and pend_b = 0 then
          fstate <= F_IDLE;
          in_eof <= '0';
          if bad_in = '1' or berr = '1' then
            frame_drop_r <= '1';
            drop_cnt <= drop_cnt + 1;
          else
            frame_done_r <= '1';
            front <= wb;
            wb <= not wb;
            frame_cnt <= frame_cnt + 1;
          end if;
        end if;

        in_x <= v_x; in_slot <= v_slot; rx_on <= v_on; in_started <= v_started;
        lines_done <= v_done; r_w <= v_w; bad_in <= v_bad; lost <= v_lost;

        -- stall output for the next clock: the state is the state after the pixel of this clock. The data
        -- channel clears w_line at the first clock of a frame, thus w_line is 0 for a new frame.
        if fstate = F_IDLE then v_wl := 0; else v_wl := w_line; end if;
        if STALL_EN and v_on = '1' and v_x = 0 and v_started - v_wl >= LINES then
          ready_r <= '0';
        else
          ready_r <= '1';
        end if;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- address channel and write responses
  ---------------------------------------------------------------------------
  p_aw : process (clk)
    variable y     : natural;
    variable len   : natural;
    variable lead  : natural;
    variable inc   : natural range 0 to 1;
    variable dec   : natural range 0 to 1;
    variable hs    : boolean;
    variable last  : std_logic;
  begin
    if rising_edge(clk) then
      inc := 0; dec := 0;
      hs := (awvalid_r = '1' and i_axi_awready = '1');
      if i_axi_bvalid = '1' then
        dec := 1;
        if i_axi_bresp /= "00" then berr <= '1'; end if;
      end if;
      if rst = '1' or fstate = F_IDLE then
        aw_init <= '1'; aw_line <= 0; aw_rep <= 0; awvalid_r <= '0'; aw_cnt <= (others => '0'); aw_wp <= 0;
        berr <= '0';
      else
        -- the slave accepts the address: the burst waits for its write response
        if hs then
          awvalid_r <= '0';
          inc := 1;
        end if;
        -- bursts in the queue that the data channel did not start
        lead := to_integer(aw_cnt - w_cnt);
        if aw_init = '1' then
          -- the first row: r_row0 and r_beats are valid in the first clock of a frame
          aw_init <= '0'; aw_row <= r_row0; aw_addr <= r_row0; aw_rem <= r_beats;
        elsif aw_line < lines_done then
          y := aw_line * V_REP + aw_rep;
          if y >= r_rows then
            -- row outside of the buffer: skip it (and the next repeat of it)
            aw_rep <= 0; aw_line <= aw_line + 1;
          elsif (awvalid_r = '0' or i_axi_awready = '1') and lead < AW_AHEAD then
            -- next burst of the row (the first burst of the row too): one burst in each clock. The burst
            -- goes into the queue of the data channel now, thus the data does not wait for AWREADY.
            len := burst_len(aw_addr, aw_rem);
            if aw_rem = len then last := '1'; else last := '0'; end if;
            awaddr_r  <= std_logic_vector(aw_addr);
            awlen_r   <= std_logic_vector(to_unsigned(len - 1, 8));
            awvalid_r <= '1';
            desc(aw_wp) <= last & std_logic_vector(to_unsigned(len - 1, 8));
            if aw_wp = AW_AHEAD - 1 then aw_wp <= 0; else aw_wp <= aw_wp + 1; end if;
            aw_cnt <= aw_cnt + 1;
            if last = '1' then
              aw_row   <= aw_row + to_unsigned(STRIDE_BYTES, 32);
              aw_addr  <= aw_row + to_unsigned(STRIDE_BYTES, 32);
              aw_rem   <= r_beats;
              if aw_rep = V_REP - 1 then aw_rep <= 0; aw_line <= aw_line + 1; else aw_rep <= aw_rep + 1; end if;
            else
              aw_addr  <= aw_addr + to_unsigned(len * 16, 32);
              aw_rem   <= aw_rem - len;
            end if;
          end if;
        end if;
      end if;
      if rst = '1' then pend_b <= 0; else pend_b <= pend_b + inc - dec; end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- data channel
  ---------------------------------------------------------------------------
  p_w : process (clk)
    variable free   : boolean;
    variable have   : boolean;
    variable cur_m1 : natural range 0 to 255;    -- beats of the burst after this beat
    variable cur_rl : std_logic;
    variable idx    : natural;
    variable p      : std_logic_vector(127 downto 0);
    variable q0, q1, q2, q3 : std_logic_vector(31 downto 0);
    variable strb   : std_logic_vector(15 downto 0);
  begin
    if rising_edge(clk) then
      if wv = '1' and i_axi_wready = '1' then wv <= '0'; end if;
      if rst = '1' or fstate = F_IDLE then
        w_act <= '0'; w_line <= 0; w_rep <= 0; w_slot <= 0; w_grp <= 0; w_ph <= 0; w_cnt <= (others => '0');
        w_rp <= 0;
        if rst = '1' then wv <= '0'; end if;
      else
        free := (wv = '0') or (i_axi_wready = '1');
        -- the burst of this beat: the open burst, or the next burst of the queue (its address can be open)
        if w_act = '1' then
          have := true; cur_m1 := w_bl; cur_rl := w_rl;
        elsif aw_cnt /= w_cnt then
          have := true; cur_m1 := to_integer(unsigned(desc(w_rp)(7 downto 0))); cur_rl := desc(w_rp)(8);
        else
          have := false; cur_m1 := 0; cur_rl := '0';
        end if;
        if have then
          if free then
            idx := w_slot * SLOT_W + w_grp;
            q0 := ring0(idx); q1 := ring1(idx); q2 := ring2(idx); q3 := ring3(idx);
            if H_REP = 1 then
              p := q3 & q2 & q1 & q0;
            elsif w_ph = 0 then
              p := q1 & q1 & q0 & q0;
            else
              p := q3 & q3 & q2 & q2;
            end if;
            strb := (others => '1');
            if cur_m1 = 0 and cur_rl = '1' then
              -- last beat of the row: only the pixels of the row
              for k in 0 to 3 loop
                if k >= r_nlast then strb(4 * k + 3 downto 4 * k) := "0000"; end if;
              end loop;
            end if;
            wd   <= p;
            wstr <= strb;
            if cur_m1 = 0 then wl <= '1'; else wl <= '0'; end if;
            wv   <= '1';
            if w_act = '0' then
              -- first beat of a burst: take it from the queue
              w_cnt <= w_cnt + 1;
              if w_rp = AW_AHEAD - 1 then w_rp <= 0; else w_rp <= w_rp + 1; end if;
            end if;
            if cur_m1 = 0 then
              w_act <= '0';
            else
              w_act <= '1'; w_bl <= cur_m1 - 1; w_rl <= cur_rl;
            end if;
            if cur_m1 = 0 and cur_rl = '1' then
              -- last beat of the row: next row (or the next repeat of this row)
              w_grp <= 0; w_ph <= 0;
              if w_rep = V_REP - 1 then
                w_rep <= 0; w_line <= w_line + 1;
                if w_slot = LINES - 1 then w_slot <= 0; else w_slot <= w_slot + 1; end if;
              else
                w_rep <= w_rep + 1;
              end if;
            elsif H_REP = 2 and w_ph = 0 then
              w_ph <= 1;
            else
              w_ph <= 0;
              w_grp <= w_grp + 1;
            end if;
          end if;
        elsif w_line < lines_done then
          -- no burst for this row: skip a row outside of the buffer (and the next repeat of it)
          if w_line * V_REP + w_rep >= r_rows then
            w_rep <= 0; w_line <= w_line + 1;
            if w_slot = LINES - 1 then w_slot <= 0; else w_slot <= w_slot + 1; end if;
          end if;
        end if;
      end if;
    end if;
  end process;

end architecture rtl;
