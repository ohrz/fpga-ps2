-------------------------------------------------------------------------------
-- Title      : GS transfer local to local and local to host (PLAN M5)
-- File       : gs_xcopy.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Copies a rectangle inside the GS memory (TRXDIR 2) and reads a rectangle for
-- the host (TRXDIR 1). The rules are the rules of the CPU GS of ps2-native-recomp
-- (runtime/src/gs/gs.cpp: local_copy, render_read_image, read_pixel, write_pixel).
--
-- Registers (the unit reads them at the TRXDIR write, same layout as gs_xfer):
--   BITBLTBUF: SBP bits 13..0, SBW bits 21..16, SPSM bits 29..24,
--              DBP bits 45..32, DBW bits 53..48, DPSM bits 61..56.
--   TRXPOS:    SSAX bits 10..0, SSAY bits 26..16, DSAX bits 42..32, DSAY bits 58..48,
--              DIR bits 60..59 (bit 59 turns the x order, bit 60 turns the y order).
--   TRXREG:    RRW bits 11..0, RRH bits 43..32.
--   i_trxdir:  "10" starts a copy, "01" starts a readback. "00" (host to local,
--              see gs_xfer) and "11" start nothing. The unit ignores a TRXDIR write
--              while o_busy is '1'. The user must wait for o_busy = '0'.
--
-- Copy (TRXDIR 2): The CPU GS reads all pixels of the source rectangle first,
-- then it writes them. The destination pixel (x, y) gets the source pixel
-- (sx, sy) with sx = RRW - 1 - x if DIR bit 0 is set, else x, and sy = RRH - 1 - y
-- if DIR bit 1 is set, else y. The positions are (SSAX + sx, SSAY + sy) and
-- (DSAX + x, DSAY + y), each modulo 2048. The pixels are written row by row,
-- left to right. If two pixels write the same byte, the last one counts.
-- The unit reads the pixel value with the source format (SPSM) and writes it with
-- the destination format (DPSM). A format change keeps the low bits of the value:
-- the 24-bit formats read 24 bits, PSMT8H reads bits 31..24, PSMT4HL bits 27..24,
-- PSMT4HH bits 31..28. The write keeps the other bits of the word, as gs_xfer does.
-- Unknown formats use PSMCT32. RRW 0 or RRH 0 copies no pixel (o_done pulses).
--
-- Overlap: The unit copies whole destination rows in chunks of DEPTH pixels or
-- less (at least one row, RRW is less than 4096). It reads a chunk into a buffer,
-- then it writes the chunk. Thus a copy of DEPTH pixels or less gives the same
-- memory as the CPU GS for each overlap. A bigger copy gives the same memory if
-- the writes of a chunk do not change a source pixel of a later chunk.
-- Limit: the user must keep other copies with overlap below DEPTH pixels.
--
-- Readback (TRXDIR 1): The unit reads the pixels left to right, then top to bottom,
-- from (SSAX + x, SSAY + y) modulo 2048, with the source format. RRW 0 gives the
-- width 1. RRH 0 gives the height 1. The unit packs the pixel values without gaps
-- into the stream, the least significant bit first:
--   32-bit formats and unknown formats: 4 bytes, least significant byte first.
--   24-bit formats: 3 bytes. 16-bit formats: 2 bytes. 8-bit formats: 1 byte.
--   4-bit formats: bits 3..0 of a byte first.
-- The unit sends ceil(pixels * bits / 128) quadwords, in the order of the stream
-- (byte 0 is bits 7..0 of o_q_data). The last quadword has zero bits after the
-- last pixel. o_q_last marks the last quadword. After it, the CPU GS gives only
-- zero quadwords. The unit sends nothing more. The host side must read all
-- quadwords of a readback. The unit has no abort.
--
-- Memory read port: request and response. o_rd_valid with o_rd_addr (word
-- address = byte address / 4) is a request. The memory takes it at a clock with
-- i_rd_ready = '1'. The memory sends one response for each request, in the same
-- order, with i_rd_valid and i_rd_data (32 bits). The response comes 1 clock or
-- more after the clock of the request. The delay can change. The unit takes each
-- response without back pressure. At most RING (16) requests are open.
-- Memory write port: o_wr_valid with o_wr_addr, o_wr_data, o_wr_mask. The memory
-- takes the write at a clock with i_wr_ready = '1'. The mask has one bit for each
-- 4-bit nibble of the word, as in gs_xfer (bit 2n is bits 4n+3..4n).
-- The unit never reads and writes at the same time. The copy first reads a chunk
-- and then writes it, so the memory may use one port.
--
-- Throughput: one pixel for each clock on each port, if the memory is ready.
-- Latency: 3 clocks from the first request to the response plus the delay of the
-- memory. The unit uses gs_addr (1 clock).
-- Buffer: DEPTH = 2 ** DEPTH_LOG2 words of 32 bits (4096 words: 4 BRAM of 36 Kbit).
-- The buffer is a block RAM (ram_style "block") with one write port and one
-- synchronous read port. The read address is the register a_idx. The read data
-- (rdata) comes 1 clock later, at the same clock as the output of gs_addr.
-- The write goes through the registers buf_we, buf_wa and buf_wd (1 clock more).
-- This does not change the latency or the throughput of the unit.
-- o_busy: '1' from the TRXDIR write to the end. o_done: pulse of one clock at the
-- end. The end of a copy: the last write is complete. The end of a readback: the
-- unit has sent the last quadword (i_q_ready = '1').
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_xcopy is
  generic (
    DEPTH_LOG2 : natural := 12          -- 2 ** DEPTH_LOG2 pixels in the chunk buffer (12 or more)
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                       -- synchronous reset
    -- register values (the unit reads them when i_trxdir_we is '1')
    i_bitbltbuf : in  std_logic_vector(63 downto 0);
    i_trxpos    : in  std_logic_vector(63 downto 0);
    i_trxreg    : in  std_logic_vector(63 downto 0);
    i_trxdir_we : in  std_logic;                       -- write to TRXDIR (0x53)
    i_trxdir    : in  std_logic_vector(1 downto 0);    -- "10" copy, "01" readback
    -- memory read port
    o_rd_valid  : out std_logic;
    o_rd_addr   : out std_logic_vector(19 downto 0);   -- word address
    i_rd_ready  : in  std_logic;
    i_rd_valid  : in  std_logic;
    i_rd_data   : in  std_logic_vector(31 downto 0);
    -- memory write port
    o_wr_valid  : out std_logic;
    o_wr_addr   : out std_logic_vector(19 downto 0);   -- word address
    o_wr_data   : out std_logic_vector(31 downto 0);
    o_wr_mask   : out std_logic_vector(7 downto 0);    -- nibble enables
    i_wr_ready  : in  std_logic;
    -- readback stream to the host
    o_q_valid   : out std_logic;
    o_q_data    : out std_logic_vector(127 downto 0);
    o_q_last    : out std_logic;
    i_q_ready   : in  std_logic;
    -- status
    o_busy      : out std_logic;
    o_done      : out std_logic
  );
end entity gs_xcopy;

architecture rtl of gs_xcopy is

  constant PSMCT24  : std_logic_vector(5 downto 0) := "000001";
  constant PSMCT16  : std_logic_vector(5 downto 0) := "000010";
  constant PSMCT16S : std_logic_vector(5 downto 0) := "001010";
  constant PSMT8    : std_logic_vector(5 downto 0) := "010011";
  constant PSMT4    : std_logic_vector(5 downto 0) := "010100";
  constant PSMT8H   : std_logic_vector(5 downto 0) := "011011";
  constant PSMT4HL  : std_logic_vector(5 downto 0) := "100100";
  constant PSMT4HH  : std_logic_vector(5 downto 0) := "101100";
  constant PSMZ24   : std_logic_vector(5 downto 0) := "110001";
  constant PSMZ16   : std_logic_vector(5 downto 0) := "110010";
  constant PSMZ16S  : std_logic_vector(5 downto 0) := "111010";

  constant RING   : natural := 16;                 -- pixels in the pipeline
  constant DEPTH  : natural := 2 ** DEPTH_LOG2;
  constant DWIDTH : natural := DEPTH_LOG2 + 2;     -- width of the counters of the buffer
  constant ACCW   : natural := 160;                -- readback packer: 128 bits and a rest

  function pixel_bits(psm : std_logic_vector(5 downto 0)) return natural is
  begin
    case psm is
      when PSMCT24 | PSMZ24                      => return 24;
      when PSMCT16 | PSMCT16S | PSMZ16 | PSMZ16S => return 16;
      when PSMT8 | PSMT8H                        => return 8;
      when PSMT4 | PSMT4HL | PSMT4HH             => return 4;
      when others                                => return 32;
    end case;
  end function;

  function is_24(psm : std_logic_vector(5 downto 0)) return std_logic is
  begin
    if psm = PSMCT24 or psm = PSMZ24 then
      return '1';
    end if;
    return '0';
  end function;

  function b2i(b : std_logic) return natural is
  begin
    if b = '1' then
      return 1;
    end if;
    return 0;
  end function;

  type state_t is (S_IDLE, S_DIV, S_CINIT, S_RD, S_WR, S_READ);
  signal state    : state_t := S_IDLE;

  -- The registers of the transfer
  signal spsm     : std_logic_vector(5 downto 0) := (others => '0');
  signal sbp      : std_logic_vector(13 downto 0) := (others => '0');
  signal sbw      : std_logic_vector(5 downto 0) := (others => '0');
  signal ssax     : unsigned(10 downto 0) := (others => '0');
  signal ssay     : unsigned(10 downto 0) := (others => '0');
  signal dpsm     : std_logic_vector(5 downto 0) := (others => '0');
  signal dbp      : std_logic_vector(13 downto 0) := (others => '0');
  signal dbw      : std_logic_vector(5 downto 0) := (others => '0');
  signal dsax     : unsigned(10 downto 0) := (others => '0');
  signal dsay     : unsigned(10 downto 0) := (others => '0');
  signal rrw      : unsigned(11 downto 0) := (others => '0');
  signal rrh      : unsigned(11 downto 0) := (others => '0');
  signal dir      : std_logic_vector(1 downto 0) := (others => '0');
  signal rbits    : natural range 4 to 32 := 32;     -- bits of a pixel of the readback

  -- Stage A: pixel position, input of gs_addr
  signal a_valid  : std_logic := '0';
  signal a_last   : std_logic := '0';
  signal a_is24   : std_logic := '0';
  signal a_psm    : std_logic_vector(5 downto 0) := (others => '0');
  signal a_bp     : std_logic_vector(13 downto 0) := (others => '0');
  signal a_bw     : std_logic_vector(5 downto 0) := (others => '0');
  signal a_x, a_y : std_logic_vector(10 downto 0) := (others => '0');
  signal a_idx    : unsigned(DEPTH_LOG2 - 1 downto 0) := (others => '0');
  signal rdata    : std_logic_vector(31 downto 0) := (others => '0');   -- read of the buffer (block RAM)

  -- The chunk buffer: one write port, one synchronous read port
  type buf_t is array (0 to DEPTH - 1) of std_logic_vector(31 downto 0);
  signal buf      : buf_t;
  attribute ram_style : string;
  attribute ram_style of buf : signal is "block";
  signal buf_we   : std_logic := '0';
  signal buf_wa   : unsigned(DEPTH_LOG2 - 1 downto 0) := (others => '0');
  signal buf_wd   : std_logic_vector(31 downto 0) := (others => '0');

  -- Stage B: output of gs_addr and the delayed values
  signal g_valid  : std_logic;
  signal g_addr   : std_logic_vector(21 downto 0);
  signal g_nibble : std_logic;
  signal g_size   : std_logic_vector(1 downto 0);
  signal b_last   : std_logic := '0';
  signal b_is24   : std_logic := '0';
  signal b_idx    : unsigned(DEPTH_LOG2 - 1 downto 0) := (others => '0');

  signal rd_valid : std_logic := '0';
  signal wr_valid : std_logic := '0';
  signal q_valid  : std_logic := '0';
  signal q_last   : std_logic := '0';

begin

  o_rd_valid <= rd_valid;
  o_wr_valid <= wr_valid;
  o_q_valid  <= q_valid;
  o_q_last   <= q_last;

  assert DEPTH_LOG2 >= 12 report "gs_xcopy: DEPTH_LOG2 must be 12 or more (RRW up to 4095)" severity failure;

  addr : entity work.gs_addr
    port map (
      clk      => clk,
      i_valid  => a_valid,
      i_psm    => a_psm,
      i_bp     => a_bp,
      i_bw     => a_bw,
      i_x      => a_x,
      i_y      => a_y,
      o_valid  => g_valid,
      o_addr   => g_addr,
      o_nibble => g_nibble,
      o_size   => g_size
    );

  -- The block RAM: write port and read port
  bufram : process (clk)
  begin
    if rising_edge(clk) then
      if buf_we = '1' then
        buf(to_integer(buf_wa)) <= buf_wd;
      end if;
      rdata <= buf(to_integer(a_idx));
    end if;
  end process;

  delay : process (clk)
  begin
    if rising_edge(clk) then
      b_last <= a_last;
      b_is24 <= a_is24;
      b_idx  <= a_idx;
    end if;
  end process;

  control : process (clk)
    -- One pixel in the ring: the address, the format data and the value
    type slot_t is record
      addr : std_logic_vector(19 downto 0);
      lane : std_logic_vector(1 downto 0);
      size : std_logic_vector(1 downto 0);
      nib  : std_logic;
      is24 : std_logic;
      last : std_logic;
      done : std_logic;                           -- the value is valid
      idx  : unsigned(DEPTH_LOG2 - 1 downto 0);
      val  : std_logic_vector(31 downto 0);
    end record;
    type slots_t is array (0 to RING - 1) of slot_t;
    constant EMPTY : slot_t := (addr => (others => '0'), lane => "00", size => "11", nib => '0', is24 => '0',
                                last => '0', done => '0', idx => (others => '0'), val => (others => '0'));

    variable slots  : slots_t := (others => EMPTY);
    variable tail, rp, sp, head : natural range 0 to RING - 1 := 0;
    variable occ, nreq : natural range 0 to RING := 0;   -- pixels in the ring, requests not yet taken
    variable idle_pipe, credit : boolean;
    variable busy_r : std_logic := '0';
    variable pop    : boolean;
    variable issue  : boolean;
    variable fin_run : boolean;

    -- the issue engine
    variable ex, ey     : unsigned(11 downto 0) := (others => '0');
    variable wlim, hlim : unsigned(11 downto 0) := (others => '0');
    variable eidx       : unsigned(DWIDTH - 1 downto 0) := (others => '0');
    variable rowbase    : unsigned(DWIDTH - 1 downto 0) := (others => '0');
    variable iss_done   : boolean := true;
    variable y0, nchunk : unsigned(11 downto 0) := (others => '0');
    variable symin      : unsigned(11 downto 0) := (others => '0');
    variable sx         : unsigned(11 downto 0);
    variable widx       : unsigned(DWIDTH - 1 downto 0);
    variable lastpix    : boolean;

    -- the divider: rows for each chunk = DEPTH / RRW
    variable dv_rem  : unsigned(DEPTH_LOG2 + 1 downto 0) := (others => '0');
    variable dv_quo  : unsigned(DEPTH_LOG2 downto 0) := (others => '0');
    variable dv_k    : natural range 0 to DEPTH_LOG2 := 0;
    variable rows_max : unsigned(DEPTH_LOG2 downto 0) := (others => '0');
    variable left    : unsigned(DEPTH_LOG2 downto 0);

    -- the readback packer
    variable acc     : std_logic_vector(ACCW - 1 downto 0) := (others => '0');
    variable cnt     : natural range 0 to ACCW := 0;
    variable fin     : boolean := false;
    variable qv, ql  : std_logic;
    variable qaccept : boolean;
    variable finished : boolean;
    variable done_v  : std_logic;

    variable d       : std_logic_vector(31 downto 0);
    variable byte    : std_logic_vector(7 downto 0);
    variable m       : std_logic_vector(7 downto 0);
    variable lane_i  : natural range 0 to 3;
    variable s       : slot_t;
  begin
    if rising_edge(clk) then
      done_v    := '0';
      finished  := false;
      a_valid   <= '0';
      a_last    <= '0';
      buf_we    <= '0';
      idle_pipe := occ = 0 and a_valid = '0' and g_valid = '0';
      -- room in the ring for the pixels in the stages A and B and for a new pixel
      credit    := occ + 1 + b2i(a_valid) + b2i(g_valid) <= RING;
      pop       := false;

      -- 1. memory response: extract the pixel value
      if i_rd_valid = '1' then
        s := slots(sp);
        d := i_rd_data;
        lane_i := to_integer(unsigned(s.lane));
        case s.size is
          when "11" =>
            if s.is24 = '1' then
              s.val := x"00" & d(23 downto 0);
            else
              s.val := d;
            end if;
          when "10" =>
            if s.lane(1) = '1' then
              s.val := x"0000" & d(31 downto 16);
            else
              s.val := x"0000" & d(15 downto 0);
            end if;
          when "01" =>
            s.val := x"000000" & d(8 * lane_i + 7 downto 8 * lane_i);
          when others =>
            byte := d(8 * lane_i + 7 downto 8 * lane_i);
            if s.nib = '1' then
              s.val := x"0000000" & byte(7 downto 4);
            else
              s.val := x"0000000" & byte(3 downto 0);
            end if;
        end case;
        s.done := '1';
        slots(sp) := s;
        sp := (sp + 1) mod RING;
      end if;

      -- 2. the memory takes a request
      if rd_valid = '1' and i_rd_ready = '1' then
        rp   := (rp + 1) mod RING;
        nreq := nreq - 1;
      end if;

      -- 3. a pixel with its address from gs_addr: new slot
      if g_valid = '1' then
        s.addr := g_addr(21 downto 2);
        s.lane := g_addr(1 downto 0);
        s.size := g_size;
        s.nib  := g_nibble;
        s.is24 := b_is24;
        s.last := b_last;
        s.idx  := b_idx;
        s.val  := rdata;
        if state = S_WR then
          s.done := '1';
          rp := (tail + 1) mod RING;             -- no read request and no response in a write
          sp := (tail + 1) mod RING;
        else
          s.done := '0';
          nreq   := nreq + 1;
        end if;
        slots(tail) := s;
        tail := (tail + 1) mod RING;
        occ  := occ + 1;
      end if;

      -- 4. the consumer of the ring
      case state is
        when S_RD =>
          -- copy, first phase: the value goes into the buffer
          if occ > 0 and slots(head).done = '1' then
            buf_we <= '1';
            buf_wa <= slots(head).idx;
            buf_wd <= slots(head).val;
            pop := true;
          end if;
        when S_WR =>
          -- copy, second phase: the memory takes the write
          if wr_valid = '1' and i_wr_ready = '1' then
            pop := true;
          end if;
        when S_READ =>
          -- readback: the packer
          qv := q_valid;
          ql := q_last;
          qaccept := q_valid = '1' and i_q_ready = '1';
          if qaccept then
            qv := '0';
            if q_last = '1' then
              finished := true;
            end if;
          end if;
          if qv = '0' then
            if cnt >= 128 then
              q_valid <= '1';
              o_q_data <= acc(127 downto 0);
              if cnt <= 128 and fin then
                q_last <= '1';
              else
                q_last <= '0';
              end if;
              acc := std_logic_vector(shift_right(unsigned(acc), 128));
              cnt := cnt - 128;
              qv := '1';
            elsif fin and cnt > 0 then
              q_valid  <= '1';
              q_last   <= '1';
              o_q_data <= acc(127 downto 0);
              acc := (others => '0');
              cnt := 0;
              qv := '1';
            else
              q_valid <= '0';
            end if;
          end if;
          if qaccept and qv = '0' then
            q_valid <= '0';
          end if;
          if occ > 0 and slots(head).done = '1' and cnt <= 128 then
            for k in 0 to 32 loop
              if cnt = 4 * k then
                acc(4 * k + 31 downto 4 * k) := slots(head).val;
              end if;
            end loop;
            cnt := cnt + rbits;
            if slots(head).last = '1' then
              fin := true;
            end if;
            pop := true;
          end if;
        when others =>
          null;
      end case;
      if pop then
        head := (head + 1) mod RING;
        occ  := occ - 1;
      end if;

      -- 5. the state machine and the issue engine
      issue := state = S_RD or state = S_WR or state = S_READ;
      if iss_done or not credit then
        issue := false;
      end if;
      case state is
        when S_IDLE =>
          if i_trxdir_we = '1' then
            spsm <= i_bitbltbuf(29 downto 24);
            sbp  <= i_bitbltbuf(13 downto 0);
            sbw  <= i_bitbltbuf(21 downto 16);
            dpsm <= i_bitbltbuf(61 downto 56);
            dbp  <= i_bitbltbuf(45 downto 32);
            dbw  <= i_bitbltbuf(53 downto 48);
            ssax <= unsigned(i_trxpos(10 downto 0));
            ssay <= unsigned(i_trxpos(26 downto 16));
            dsax <= unsigned(i_trxpos(42 downto 32));
            dsay <= unsigned(i_trxpos(58 downto 48));
            dir  <= i_trxpos(60 downto 59);
            rrw  <= unsigned(i_trxreg(11 downto 0));
            rrh  <= unsigned(i_trxreg(43 downto 32));
            rbits <= pixel_bits(i_bitbltbuf(29 downto 24));
            if i_trxdir = "10" then
              if unsigned(i_trxreg(11 downto 0)) = 0 or unsigned(i_trxreg(43 downto 32)) = 0 then
                done_v := '1';                   -- no pixel
              else
                state  <= S_DIV;
                busy_r := '1';
                dv_rem := (others => '0');
                dv_quo := (others => '0');
                dv_k   := DEPTH_LOG2;
              end if;
            elsif i_trxdir = "01" then
              -- readback: width 1 for RRW 0, height 1 for RRH 0
              state    <= S_READ;
              busy_r := '1';
              ex := (others => '0');
              ey := (others => '0');
              if unsigned(i_trxreg(11 downto 0)) = 0 then
                wlim := to_unsigned(1, 12);
              else
                wlim := unsigned(i_trxreg(11 downto 0));
              end if;
              if unsigned(i_trxreg(43 downto 32)) = 0 then
                hlim := to_unsigned(1, 12);
              else
                hlim := unsigned(i_trxreg(43 downto 32));
              end if;
              iss_done := false;
              acc  := (others => '0');
              cnt  := 0;
              fin  := false;
              q_valid <= '0';
              q_last  <= '0';
            end if;
          end if;

        when S_DIV =>
          -- restoring division of DEPTH by RRW, one bit for each clock
          dv_rem := shift_left(dv_rem, 1);
          if dv_k = DEPTH_LOG2 then
            dv_rem(0) := '1';
          end if;
          if dv_rem >= resize(rrw, dv_rem'length) then
            dv_rem := dv_rem - resize(rrw, dv_rem'length);
            dv_quo(dv_k) := '1';
          end if;
          if dv_k = 0 then
            rows_max := dv_quo;
            y0       := (others => '0');
            state    <= S_CINIT;
          else
            dv_k := dv_k - 1;
          end if;

        when S_CINIT =>
          -- the chunk: nchunk destination rows from the row y0
          left := resize(rrh - y0, left'length);
          if rows_max < left then
            nchunk := resize(rows_max, 12);
          else
            nchunk := resize(left, 12);
          end if;
          if dir(1) = '1' then
            symin := rrh - y0 - nchunk;
          else
            symin := y0;
          end if;
          ex := (others => '0');
          ey := (others => '0');
          eidx := (others => '0');
          wlim := rrw;
          hlim := nchunk;
          iss_done := false;
          state <= S_RD;

        when S_RD =>
          if iss_done and idle_pipe then
            -- the chunk is in the buffer: write it
            ex := (others => '0');
            ey := (others => '0');
            iss_done := false;
            if dir(1) = '1' then
              rowbase := eidx - resize(rrw, DWIDTH);
            else
              rowbase := (others => '0');
            end if;
            state <= S_WR;
          end if;

        when S_WR =>
          if iss_done and idle_pipe then
            y0 := y0 + nchunk;
            if y0 >= rrh then
              state  <= S_IDLE;
              done_v := '1';
            else
              state <= S_CINIT;
            end if;
          end if;

        when S_READ =>
          if finished then
            state  <= S_IDLE;
            done_v := '1';
          end if;
      end case;

      if issue then
        lastpix := ex + 1 = wlim and ey + 1 = hlim;
        a_valid <= '1';
        if state = S_WR then
          a_psm  <= dpsm;
          a_bp   <= dbp;
          a_bw   <= dbw;
          a_is24 <= is_24(dpsm);
          a_x    <= std_logic_vector(resize(dsax + resize(ex, 11), 11));
          a_y    <= std_logic_vector(resize(dsay + resize(y0 + ey, 11), 11));
          if dir(0) = '1' then
            sx := wlim - 1 - ex;
          else
            sx := ex;
          end if;
          widx := rowbase + resize(sx, DWIDTH);
          a_idx <= widx(DEPTH_LOG2 - 1 downto 0);
        else
          a_psm  <= spsm;
          a_bp   <= sbp;
          a_bw   <= sbw;
          a_is24 <= is_24(spsm);
          a_x    <= std_logic_vector(resize(ssax + resize(ex, 11), 11));
          if state = S_RD then
            a_y  <= std_logic_vector(resize(ssay + resize(symin + ey, 11), 11));
          else
            a_y  <= std_logic_vector(resize(ssay + resize(ey, 11), 11));
          end if;
          a_idx <= eidx(DEPTH_LOG2 - 1 downto 0);
          if lastpix then
            a_last <= '1';
          end if;
        end if;
        eidx := eidx + 1;
        if lastpix then
          iss_done := true;
        elsif ex + 1 = wlim then
          ex := (others => '0');
          ey := ey + 1;
          if state = S_WR then
            if dir(1) = '1' then
              rowbase := rowbase - resize(rrw, DWIDTH);
            else
              rowbase := rowbase + resize(rrw, DWIDTH);
            end if;
          end if;
        else
          ex := ex + 1;
        end if;
      end if;

      -- 6. outputs from the new state
      if (state = S_RD or state = S_READ) and nreq > 0 then
        rd_valid <= '1';
        o_rd_addr <= slots(rp).addr;
      else
        rd_valid <= '0';
      end if;
      if state = S_WR and occ > 0 then
        s := slots(head);
        lane_i := to_integer(unsigned(s.lane));
        m := (others => '0');
        case s.size is
          when "11" =>
            d := s.val;
            if s.is24 = '1' then
              m := "00111111";
            else
              m := "11111111";
            end if;
          when "10" =>
            d := s.val(15 downto 0) & s.val(15 downto 0);
            if s.lane(1) = '1' then
              m := "11110000";
            else
              m := "00001111";
            end if;
          when "01" =>
            d := s.val(7 downto 0) & s.val(7 downto 0) & s.val(7 downto 0) & s.val(7 downto 0);
            m(2 * lane_i + 1) := '1';
            m(2 * lane_i)     := '1';
          when others =>
            d := s.val(3 downto 0) & s.val(3 downto 0) & s.val(3 downto 0) & s.val(3 downto 0)
               & s.val(3 downto 0) & s.val(3 downto 0) & s.val(3 downto 0) & s.val(3 downto 0);
            if s.nib = '1' then
              m(2 * lane_i + 1) := '1';
            else
              m(2 * lane_i) := '1';
            end if;
        end case;
        wr_valid  <= '1';
        o_wr_addr <= s.addr;
        o_wr_data <= d;
        o_wr_mask <= m;
      else
        wr_valid <= '0';
      end if;
      if done_v = '1' then
        busy_r := '0';
      end if;
      o_busy <= busy_r;
      o_done <= done_v;

      if rst = '1' then
        state    <= S_IDLE;
        rd_valid <= '0';
        wr_valid <= '0';
        q_valid  <= '0';
        q_last   <= '0';
        a_valid  <= '0';
        o_busy   <= '0';
        o_done   <= '0';
        busy_r   := '0';
        tail := 0; rp := 0; sp := 0; head := 0;
        occ := 0; nreq := 0;
        cnt := 0;
        fin := false;
        iss_done := true;
      end if;
    end if;
  end process;

end architecture rtl;
