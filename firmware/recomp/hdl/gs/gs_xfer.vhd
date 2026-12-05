-------------------------------------------------------------------------------
-- Title      : GS transfer from the host to the local memory (PLAN M5)
-- File       : gs_xfer.vhd
-- Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
-- Company    : OHRZ
-- Created    : 2026-11-07
-------------------------------------------------------------------------------
-- Description:
-- Writes IMAGE data into the GS memory (TRXDIR 0, host to local). The rules are
-- the rules of the CPU GS of ps2-native-recomp (runtime/src/gs/gs.cpp: write()
-- for the registers 0x50 to 0x53, feed_image, transfer_pixel, write_pixel).
--
-- Registers (the unit reads them at the TRXDIR write):
--   BITBLTBUF: DBP bits 45..32, DBW bits 53..48, DPSM bits 61..56.
--   TRXPOS:    DSAX bits 42..32, DSAY bits 58..48. The DIR bits are not used.
--   TRXREG:    RRW bits 11..0, RRH bits 43..32.
-- The pixel order is left to right, then top to bottom. The position of a pixel
-- is ((DSAX + x) mod 2048, (DSAY + y) mod 2048). The transfer ends after the
-- pixel x = RRW - 1 of the row y with y + 1 >= RRH. Thus RRH 0 gives one row.
-- RRW 0 gives no pixels: the transfer stays active and discards all data.
-- The unit discards data after the end of the rectangle and data without an
-- active transfer. A TRXDIR write with a value other than 0 stops the transfer.
--
-- Data: a stream of bytes, the least significant byte of a quadword first.
--   32-bit formats (PSMCT32, PSMZ32, unknown formats): 4 bytes for each pixel.
--   24-bit formats (PSMCT24, PSMZ24): 3 bytes for each pixel. A pixel can go
--   across two quadwords. The TRXDIR write discards a part pixel.
--   16-bit formats: 2 bytes. 8-bit formats (PSMT8, PSMT8H): 1 byte.
--   4-bit formats (PSMT4, PSMT4HL, PSMT4HH): bits 3..0 of a byte first.
-- i_img_half = '1': only bits 63..0 contain data (a write to HWREG, 0x54).
--
-- A TRXDIR write does not discard data that the unit has in its buffer. The
-- unit first writes the pixels of the old transfer, then it starts the new
-- transfer (or stops). o_img_ready is '0' during this time. Thus the result is
-- the same as the result of the CPU GS, which writes the pixels immediately.
--
-- Memory port: one 32-bit word for each pixel, at the clock of o_wr_valid.
--   o_wr_addr: word address (byte address / 4) in the 4 MiB memory.
--   o_wr_mask: one enable bit for each 4-bit nibble of o_wr_data.
--     Bit 2n is bits 4n+3..4n of the word. A byte has the bits 2n+1 and 2n.
--   The 4-bit formats and PSMCT24/PSMZ24 write only a part of a byte or of the
--   word. A memory with byte enables only must do a read-modify-write for the
--   4-bit formats (the mask then has one bit of a byte).
--   The memory must accept one write in each clock (no back pressure).
-- Throughput: one pixel in each clock, if the data stream has data.
-- GROUP4 (KNOWLEDGE K188): a PSMT4 transfer with DSAX and RRW multiples of 32 writes 4 pixels in each clock.
--   Then a quadword is a row part of 32 pixels (x = 32 n to 32 n + 31). In the PSMT4 layout, the pixels
--   x + k + 8 j (j = 0 to 3) of one row are byte j of the same word, with the nibble y1. Thus the unit
--   writes 8 words for each quadword (k = 0 to 7), each with 4 nibble enables. The memory gets the same
--   nibbles as with one pixel in each clock, in an other order.
--   A half word (HWREG, 64 bits) is a half group: 8 words with 2 nibble enables each (bytes 0 and 1 for the
--   pixels 0 to 15 of the row part, bytes 2 and 3 for the pixels 16 to 31). The unit writes a half group when
--   the buffer has less than a full group at word k = 0. Thus all pixels of the data that came are written.
-- TILE32 (PLAN_PERFORMANCE G-S2, KNOWLEDGE K233): a PSMCT32 transfer with DSAX and RRW multiples of 4 (RRW 4 to
--   2044) writes 4 pixels in each clock through the tile port (o_tw_*, tile lane of gs_pcache). A quadword is
--   the pixels x to x + 3 of one row (x a multiple of 4). In the PSMCT32 layout these pixels are 4 words of one
--   tile of 8 words (4 x 2 pixels): pixel j is word kb + (j mod 2) + 4 (j / 2) of the tile, kb = 2 (y mod 2).
--   A FIFO of 4 tile writes holds the writes while i_tw_ready is '0'. i_tw_miss = '1' (the page is not on chip):
--   the unit writes the 4 words of the head of the FIFO through the word port (o_wr_*, one word in each clock).
--   These writes load the page. Then the next tile write can use the page.
-- Latency: 3 clocks from the quadword to the first write.
-- o_busy: '1' while a transfer is active or a write is in the pipeline.
-- o_done: one clock pulse together with the write of the last pixel.
-------------------------------------------------------------------------------
-- Copyright (c) 2026 by OHRZ
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity gs_xfer is
  generic (
    GROUP4 : boolean := false;             -- true: 4 pixels in each clock for aligned PSMT4 transfers
    TILE32 : boolean := false              -- true: 4 pixels in each clock for aligned PSMCT32 transfers (tile port)
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                       -- synchronous reset
    -- register values (the unit reads them when i_trxdir_we is '1')
    i_bitbltbuf : in  std_logic_vector(63 downto 0);
    i_trxpos    : in  std_logic_vector(63 downto 0);
    i_trxreg    : in  std_logic_vector(63 downto 0);
    i_trxdir_we : in  std_logic;                       -- write to TRXDIR (0x53)
    i_trxdir    : in  std_logic_vector(1 downto 0);    -- XDIR: "00" starts, other values stop
    -- image data (IMAGE quadwords of the GIF, or HWREG writes)
    i_img_valid : in  std_logic;
    i_img_half  : in  std_logic;                       -- '1': only bits 63..0 are data
    i_img_data  : in  std_logic_vector(127 downto 0);
    o_img_ready : out std_logic;
    -- memory writes
    o_wr_valid  : out std_logic;
    o_wr_addr   : out std_logic_vector(19 downto 0);   -- word address
    o_wr_data   : out std_logic_vector(31 downto 0);
    o_wr_mask   : out std_logic_vector(7 downto 0);    -- nibble enables
    o_busy      : out std_logic;
    o_done      : out std_logic;
    -- tile writes (TILE32): 8 words of the tile o_tw_addr (word address bits 19 downto 3), one enable for each byte
    o_tw_valid  : out std_logic;
    o_tw_addr   : out std_logic_vector(16 downto 0);
    o_tw_data   : out std_logic_vector(255 downto 0);
    o_tw_be     : out std_logic_vector(31 downto 0);
    i_tw_ready  : in  std_logic := '0';
    i_tw_miss   : in  std_logic := '0';
    o_tw_busy   : out std_logic                        -- a tile group is in stage A, B or in the FIFO
  );
end entity gs_xfer;

architecture rtl of gs_xfer is

  constant PSMCT24  : std_logic_vector(5 downto 0) := "000001";
  constant PSMCT16  : std_logic_vector(5 downto 0) := "000010";
  constant PSMCT32  : std_logic_vector(5 downto 0) := "000000";
  constant PSMCT16S : std_logic_vector(5 downto 0) := "001010";
  constant PSMT8    : std_logic_vector(5 downto 0) := "010011";
  constant PSMT4    : std_logic_vector(5 downto 0) := "010100";
  constant PSMT8H   : std_logic_vector(5 downto 0) := "011011";
  constant PSMT4HL  : std_logic_vector(5 downto 0) := "100100";
  constant PSMT4HH  : std_logic_vector(5 downto 0) := "101100";
  constant PSMZ24   : std_logic_vector(5 downto 0) := "110001";
  constant PSMZ16   : std_logic_vector(5 downto 0) := "110010";
  constant PSMZ16S  : std_logic_vector(5 downto 0) := "111010";

  -- 128 bits of a quadword and a rest of 32 bits. GROUP4: a rest of 64 bits. A group transfer uses 128 bits at a
  -- time. After a half word (HWREG, 64 bits) it must take the next data with 64 bits in the buffer.
  function buf_size(g : boolean) return natural is
  begin
    if g then
      return 192;
    end if;
    return 160;
  end function;
  constant BUF_BITS : natural := buf_size(GROUP4);

  -- Bits of a pixel in the data stream (bits_per_pixel in gs.cpp)
  function pixel_bits(psm : std_logic_vector(5 downto 0)) return natural is
  begin
    case psm is
      when PSMCT24 | PSMZ24                     => return 24;
      when PSMCT16 | PSMCT16S | PSMZ16 | PSMZ16S => return 16;
      when PSMT8 | PSMT8H                       => return 8;
      when PSMT4 | PSMT4HL | PSMT4HH            => return 4;
      when others                               => return 32;
    end case;
  end function;

  -- The registers of the next transfer, from the TRXDIR write
  signal pending   : std_logic := '0';
  signal pend_go   : std_logic := '0';                 -- '1': XDIR 0 (start), '0': stop
  signal pend_psm  : std_logic_vector(5 downto 0) := (others => '0');
  signal pend_bp   : std_logic_vector(13 downto 0) := (others => '0');
  signal pend_bw   : std_logic_vector(5 downto 0) := (others => '0');
  signal pend_dsax : unsigned(10 downto 0) := (others => '0');
  signal pend_dsay : unsigned(10 downto 0) := (others => '0');
  signal pend_rrw  : unsigned(11 downto 0) := (others => '0');
  signal pend_rrh  : unsigned(11 downto 0) := (others => '0');

  -- The active transfer
  signal active    : std_logic := '0';
  signal psm       : std_logic_vector(5 downto 0) := (others => '0');
  signal bp        : std_logic_vector(13 downto 0) := (others => '0');
  signal bw        : std_logic_vector(5 downto 0) := (others => '0');
  signal dsax      : unsigned(10 downto 0) := (others => '0');
  signal dsay      : unsigned(10 downto 0) := (others => '0');
  signal rrw       : unsigned(11 downto 0) := (others => '0');
  signal rrh       : unsigned(11 downto 0) := (others => '0');
  signal bits      : natural range 4 to 32 := 32;
  signal is24      : std_logic := '0';
  signal x, y      : unsigned(11 downto 0) := (others => '0');
  signal grp       : std_logic := '0';                 -- group mode (GROUP4) for this transfer
  signal gk        : unsigned(2 downto 0) := (others => '0');   -- word k of the quadword in group mode
  signal gh        : std_logic := '0';                 -- '1': the pixels 0 to 15 of the row part are written
  signal gfl       : std_logic := '0';                 -- the group of word gk is a full group (kept from k = 0)
  signal g_full    : std_logic;                        -- the group of this clock is a full group (128 bits)
  signal t32       : std_logic := '0';                 -- tile mode (TILE32) for this transfer
  signal t_room    : std_logic;                        -- the FIFO of the tile writes has room for one more group

  -- Data buffer: bit 0 is the next bit of the stream, cnt is the number of bits
  signal buf       : std_logic_vector(BUF_BITS - 1 downto 0) := (others => '0');
  signal cnt       : natural range 0 to BUF_BITS := 0;

  signal can_emit  : std_logic;
  signal rest      : natural range 0 to BUF_BITS;
  signal ready     : std_logic;

  -- Stage A: pixel position and value, input of gs_addr
  signal a_valid   : std_logic := '0';
  signal a_last    : std_logic := '0';
  signal a_is24    : std_logic := '0';
  signal a_psm     : std_logic_vector(5 downto 0) := (others => '0');
  signal a_bp      : std_logic_vector(13 downto 0) := (others => '0');
  signal a_bw      : std_logic_vector(5 downto 0) := (others => '0');
  signal a_x, a_y  : std_logic_vector(10 downto 0) := (others => '0');
  signal a_val     : std_logic_vector(31 downto 0) := (others => '0');
  signal a_grp     : std_logic := '0';                 -- a_val has 4 pixels (nibbles 0 to 3), group mode
  signal a_bytes   : std_logic_vector(3 downto 0) := (others => '0');   -- bytes of the word with a pixel (group mode)
  signal a_t32     : std_logic := '0';                 -- a_v128 has the 4 pixels of a tile group
  signal a_v128    : std_logic_vector(127 downto 0) := (others => '0');

  -- Stage B: output of gs_addr and the delayed pixel value
  signal g_valid   : std_logic;
  signal g_addr    : std_logic_vector(21 downto 0);
  signal g_nibble  : std_logic;
  signal g_size    : std_logic_vector(1 downto 0);
  signal b_last    : std_logic := '0';
  signal b_is24    : std_logic := '0';
  signal b_val     : std_logic_vector(31 downto 0) := (others => '0');
  signal b_grp     : std_logic := '0';
  signal b_bytes   : std_logic_vector(3 downto 0) := (others => '0');
  signal b_t32     : std_logic := '0';
  signal b_v128    : std_logic_vector(127 downto 0) := (others => '0');

  -- Stage C of the tile mode: FIFO of the tile writes. An entry is the tile, kb and the 4 pixels.
  type tf_t is array (0 to 3) of std_logic_vector(16 + 3 + 128 downto 0);
  signal tf        : tf_t := (others => (others => '0'));
  signal tf_rd, tf_wr : unsigned(1 downto 0) := (others => '0');
  signal tf_cnt    : natural range 0 to 4 := 0;
  signal tf_head   : std_logic_vector(16 + 3 + 128 downto 0);
  signal tw_v      : std_logic;
  signal sp_on     : std_logic := '0';                 -- the head goes out as 4 word writes (after i_tw_miss)
  signal sp_j      : unsigned(1 downto 0) := (others => '0');
  signal tw_req    : std_logic := '0';                 -- a tile write without the handshake in the clock before

begin

  -- A pixel is in the buffer (group mode: a half group of 64 bits). The rest is the number of bits after this
  -- clock. In group mode the unit uses a group in 8 clocks. It removes the bits in the clock of the word k = 7.
  -- A full group needs 128 bits at k = 0 and the pixels 0 to 15 of the row part not written.
  g_full   <= gfl when gk /= 0 else '1' when gh = '0' and cnt >= 128 else '0';
  -- tile mode: a group needs 128 bits and room in the FIFO for this group and the groups in stage A and B
  t_room_p : process (tf_cnt, a_valid, a_t32, g_valid, b_t32)
    variable n : natural range 0 to 6;
  begin
    n := tf_cnt;
    if a_valid = '1' and a_t32 = '1' then n := n + 1; end if;
    if g_valid = '1' and b_t32 = '1' then n := n + 1; end if;
    if n <= 3 then t_room <= '1'; else t_room <= '0'; end if;
  end process;
  can_emit <= '1' when active = '1' and t32 = '0' and
                       ((grp = '0' and cnt >= bits) or (grp = '1' and (gk /= 0 or cnt >= 64))) else
              '1' when TILE32 and active = '1' and t32 = '1' and cnt >= 128 and t_room = '1' else '0';

  remainder : process (active, cnt, bits, grp, gk, g_full, t32, t_room)
  begin
    if TILE32 and active = '1' and t32 = '1' then
      if cnt >= 128 and t_room = '1' then rest <= cnt - 128; else rest <= cnt; end if;
    elsif active = '1' and grp = '0' and cnt >= bits then
      rest <= cnt - bits;
    elsif active = '1' and grp = '1' and gk = 7 and g_full = '1' then
      rest <= cnt - 128;
    elsif active = '1' and grp = '1' and gk = 7 then
      rest <= cnt - 64;
    else
      rest <= cnt;
    end if;
  end process;
  -- A quadword (128 bits) must fit into the buffer after this clock.
  -- During a pending TRXDIR write, the unit does not take new data.
  ready    <= '1' when pending = '0' and (active = '0' or rest <= BUF_BITS - 128) else '0';
  o_img_ready <= ready;
  o_busy   <= '1' when active = '1' or pending = '1' or a_valid = '1' or g_valid = '1' or tf_cnt /= 0 or
                       sp_on = '1' else '0';

  control : process (clk)
    variable nbuf    : std_logic_vector(BUF_BITS - 1 downto 0);
    variable ncnt    : natural range 0 to BUF_BITS;
    variable nactive : std_logic;
    variable nx, ny  : unsigned(11 downto 0);
    variable value   : std_logic_vector(31 downto 0);
    variable last    : boolean;
    variable step    : unsigned(11 downto 0);
    variable pix     : natural range 0 to 31;
  begin
    if rising_edge(clk) then
      nbuf    := buf;
      ncnt    := cnt;
      nactive := active;
      nx      := x;
      ny      := y;
      last    := false;
      a_valid <= '0';
      a_last  <= '0';
      step    := to_unsigned(1, 12);

      -- one pixel from the buffer (transfer_pixel), or in group mode the 4 pixels of word gk
      if can_emit = '1' then
        value := (others => '0');
        case bits is
          when 4      => value(3 downto 0)  := buf(3 downto 0);
          when 8      => value(7 downto 0)  := buf(7 downto 0);
          when 16     => value(15 downto 0) := buf(15 downto 0);
          when 24     => value(23 downto 0) := buf(23 downto 0);
          when others => value              := buf(31 downto 0);
        end case;
        nbuf := std_logic_vector(shift_right(unsigned(buf), bits));
        ncnt := cnt - bits;
        a_grp <= '0';
        a_t32 <= '0';
        if TILE32 and t32 = '1' then
          -- tile mode: 4 pixels of 32 bits
          a_v128 <= buf(127 downto 0);
          a_t32  <= '1';
          nbuf   := std_logic_vector(shift_right(unsigned(buf), 128));
          ncnt   := cnt - 128;
          step   := to_unsigned(4, 12);
        end if;
        if GROUP4 and grp = '1' then
          -- Full group: the pixels gk + 8 j of the buffer are byte j. Half group: the pixels gk + 8 i (i = 0, 1)
          -- are byte i (gh = '0') or byte 2 + i (gh = '1'). Only the word k = 7 removes the bits and moves x.
          value := (others => '0');
          if g_full = '1' then
            for j in 0 to 3 loop
              pix := to_integer(gk) + 8 * j;
              value(4 * j + 3 downto 4 * j) := buf(4 * pix + 3 downto 4 * pix);
            end loop;
            a_bytes <= "1111";
          else
            for i in 0 to 1 loop
              pix := to_integer(gk) + 8 * i;
              if gh = '1' then
                value(4 * i + 11 downto 4 * i + 8) := buf(4 * pix + 3 downto 4 * pix);
              else
                value(4 * i + 3 downto 4 * i) := buf(4 * pix + 3 downto 4 * pix);
              end if;
            end loop;
            if gh = '1' then
              a_bytes <= "1100";
            else
              a_bytes <= "0011";
            end if;
          end if;
          a_grp <= '1';
          step  := to_unsigned(32, 12);
          gk    <= gk + 1;
          gfl   <= g_full;
          if gk /= 7 then
            nbuf := buf;
            ncnt := cnt;
          elsif g_full = '1' then
            nbuf := std_logic_vector(shift_right(unsigned(buf), 128));
            ncnt := cnt - 128;
          else
            nbuf := std_logic_vector(shift_right(unsigned(buf), 64));
            ncnt := cnt - 64;
            gh   <= not gh;
          end if;
        end if;
        -- RRW 0: the CPU GS uses the data, but it writes no pixel
        if rrw /= 0 then
          a_valid <= '1';
          a_psm   <= psm;
          a_bp    <= bp;
          a_bw    <= bw;
          a_is24  <= is24;
          a_val   <= value;
          if GROUP4 and grp = '1' then
            a_x <= std_logic_vector(resize(dsax + x + gk, 11));
          else
            a_x <= std_logic_vector(resize(dsax + x, 11));
          end if;
          a_y     <= std_logic_vector(resize(dsay + y, 11));
          if GROUP4 and grp = '1' and (gk /= 7 or (g_full = '0' and gh = '0')) then
            null;                                -- same row part: x and y stay
          elsif ('0' & x) + step >= ('0' & rrw) then
            nx := (others => '0');
            if ('0' & y) + 1 >= ('0' & rrh) then
              last := true;
            else
              ny := y + 1;
            end if;
          else
            nx := x + step;
          end if;
        end if;
        if last then
          -- end of the rectangle: discard the remaining data
          nactive := '0';
          ncnt    := 0;
          a_last  <= '1';
        end if;
      end if;

      -- new data at the end of the buffer (ready: ncnt = rest <= 32)
      if i_img_valid = '1' and ready = '1' and nactive = '1' then
        for k in 0 to (BUF_BITS - 128) / 4 loop
          if ncnt = 4 * k then
            if i_img_half = '1' then
              nbuf(4 * k + 63 downto 4 * k) := i_img_data(63 downto 0);
            else
              nbuf(4 * k + 127 downto 4 * k) := i_img_data;
            end if;
          end if;
        end loop;
        if i_img_half = '1' then
          ncnt := ncnt + 64;
        else
          ncnt := ncnt + 128;
        end if;
      end if;

      -- the old transfer has no complete pixel: start the pending transfer
      if pending = '1' and can_emit = '0' and
         (not TILE32 or (tf_cnt = 0 and sp_on = '0' and a_valid = '0' and g_valid = '0')) then
        nactive := pend_go;
        psm     <= pend_psm;
        bp      <= pend_bp;
        bw      <= pend_bw;
        dsax    <= pend_dsax;
        dsay    <= pend_dsay;
        rrw     <= pend_rrw;
        rrh     <= pend_rrh;
        bits    <= pixel_bits(pend_psm);
        if pend_psm = PSMCT24 or pend_psm = PSMZ24 then
          is24 <= '1';
        else
          is24 <= '0';
        end if;
        nx      := (others => '0');
        ny      := (others => '0');
        gk      <= (others => '0');
        gh      <= '0';
        -- group mode: PSMT4, DSAX and RRW multiples of 32, RRW not 0
        if GROUP4 and pend_psm = PSMT4 and pend_dsax(4 downto 0) = 0 and pend_rrw(4 downto 0) = 0 and pend_rrw /= 0 then
          grp <= '1';
        else
          grp <= '0';
        end if;
        -- tile mode: PSMCT32, DSAX and RRW multiples of 4, RRW 4 to 2044 (no pixel twice in a row)
        if TILE32 and pend_psm = PSMCT32 and pend_dsax(1 downto 0) = 0 and pend_rrw(1 downto 0) = 0 and
           pend_rrw /= 0 and pend_rrw(11) = '0' then
          t32 <= '1';
        else
          t32 <= '0';
        end if;
        ncnt    := 0;          -- discards a part pixel (g_carried = 0)
        pending <= '0';
      end if;

      -- TRXDIR write: keep the registers until the buffer is empty
      if i_trxdir_we = '1' then
        pending   <= '1';
        if i_trxdir = "00" then
          pend_go <= '1';
        else
          pend_go <= '0';
        end if;
        pend_bp   <= i_bitbltbuf(45 downto 32);
        pend_bw   <= i_bitbltbuf(53 downto 48);
        pend_psm  <= i_bitbltbuf(61 downto 56);
        pend_dsax <= unsigned(i_trxpos(42 downto 32));
        pend_dsay <= unsigned(i_trxpos(58 downto 48));
        pend_rrw  <= unsigned(i_trxreg(11 downto 0));
        pend_rrh  <= unsigned(i_trxreg(43 downto 32));
      end if;

      buf    <= nbuf;
      cnt    <= ncnt;
      active <= nactive;
      x      <= nx;
      y      <= ny;

      if rst = '1' then
        active  <= '0';
        pending <= '0';
        cnt     <= 0;
        gk      <= (others => '0');
        gh      <= '0';
        a_valid <= '0';
        a_last  <= '0';
        t32     <= '0';
      end if;
    end if;
  end process;

  -- Stage B: byte address of the pixel (1 clock)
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

  delay : process (clk)
  begin
    if rising_edge(clk) then
      b_last <= a_last and a_valid;
      b_is24 <= a_is24;
      b_val  <= a_val;
      b_grp  <= a_grp;
      b_bytes <= a_bytes;
      b_t32  <= a_t32;
      b_v128 <= a_v128;
    end if;
  end process;

  -- Stage C: data word and nibble enables (write_pixel)
  memory : process (clk)
    variable lane : natural range 0 to 3;
    variable data : std_logic_vector(31 downto 0);
    variable mask : std_logic_vector(7 downto 0);
  begin
    if rising_edge(clk) then
      lane := to_integer(to_01(unsigned(g_addr(1 downto 0))));   -- to_01: no warning before the first pixel
      mask := (others => '0');
      case g_size is
        when "11" =>
          -- 32 bits. PSMCT24 and PSMZ24 keep byte 3.
          data := b_val;
          if b_is24 = '1' then
            mask := "00111111";
          else
            mask := "11111111";
          end if;
        when "10" =>
          data := b_val(15 downto 0) & b_val(15 downto 0);
          if g_addr(1) = '1' then
            mask := "11110000";
          else
            mask := "00001111";
          end if;
        when "01" =>
          -- PSMT8, and PSMT8H (gs_addr gives byte 3)
          data := b_val(7 downto 0) & b_val(7 downto 0) & b_val(7 downto 0) & b_val(7 downto 0);
          mask(2 * lane + 1) := '1';
          mask(2 * lane)     := '1';
        when others =>
          if GROUP4 and b_grp = '1' then
            -- group mode: the pixel of byte j is nibble j of b_val, nibble y1 (g_nibble), lane 0
            for j in 0 to 3 loop
              data(8 * j + 7 downto 8 * j) := b_val(4 * j + 3 downto 4 * j) & b_val(4 * j + 3 downto 4 * j);
              if b_bytes(j) = '1' and g_nibble = '1' then
                mask(2 * j + 1) := '1';
              elsif b_bytes(j) = '1' then
                mask(2 * j) := '1';
              end if;
            end loop;
          else
            -- PSMT4, PSMT4HL, PSMT4HH: one nibble
            data := b_val(3 downto 0) & b_val(3 downto 0) & b_val(3 downto 0) & b_val(3 downto 0)
                  & b_val(3 downto 0) & b_val(3 downto 0) & b_val(3 downto 0) & b_val(3 downto 0);
            if g_nibble = '1' then
              mask(2 * lane + 1) := '1';
            else
              mask(2 * lane) := '1';
            end if;
          end if;
      end case;
      o_wr_valid <= g_valid;
      o_wr_addr  <= g_addr(21 downto 2);
      o_wr_data  <= data;
      o_wr_mask  <= mask;
      o_done     <= g_valid and b_last;
      if TILE32 then
        -- tile mode: the group goes into the FIFO (process tiles). A word write comes only from a spill.
        if b_t32 = '1' then
          o_wr_valid <= '0';
        end if;
        if sp_on = '1' then
          o_wr_valid <= '1';
          -- word kb + (j mod 2) + 4 (j / 2) of the tile, j = sp_j
          o_wr_addr  <= tf_head(147 downto 131) &
                        std_logic_vector(unsigned(tf_head(130 downto 128)) + ("00" & sp_j(0)) + (sp_j(1) & "00"));
          o_wr_data  <= tf_head(32 * to_integer(sp_j) + 31 downto 32 * to_integer(sp_j));
          o_wr_mask  <= "11111111";
        end if;
      end if;
      if rst = '1' then
        o_wr_valid <= '0';
        o_done     <= '0';
      end if;
    end if;
  end process;

  o_tw_busy <= '1' when TILE32 and (tf_cnt /= 0 or sp_on = '1' or (a_valid = '1' and a_t32 = '1') or
                                     (g_valid = '1' and b_t32 = '1')) else '0';
  -- Tile mode: FIFO of the tile writes, handshake with the tile port, spill after a miss
  tf_head <= tf(to_integer(tf_rd));
  tw_v    <= '1' when TILE32 and tf_cnt /= 0 and sp_on = '0' else '0';
  o_tw_valid <= tw_v;
  o_tw_addr  <= tf_head(147 downto 131);
  tw_data : process (tf_head)
    variable kb, k : natural range 0 to 7;
    variable d     : std_logic_vector(255 downto 0);
    variable be    : std_logic_vector(31 downto 0);
  begin
    kb := to_integer(unsigned(tf_head(130 downto 128)));
    d  := (others => '0');
    be := (others => '0');
    for j in 0 to 3 loop
      k := (kb + (j mod 2) + 4 * (j / 2)) mod 8;
      d(32 * k + 31 downto 32 * k) := tf_head(32 * j + 31 downto 32 * j);
      be(4 * k + 3 downto 4 * k)   := "1111";
    end loop;
    o_tw_data <= d;
    o_tw_be   <= be;
  end process;

  tiles : process (clk)
    variable cnt : natural range 0 to 4;
  begin
    if rising_edge(clk) then
      cnt := tf_cnt;
      if TILE32 and g_valid = '1' and b_t32 = '1' then
        tf(to_integer(tf_wr)) <= g_addr(21 downto 5) & g_addr(4 downto 2) & b_v128;
        tf_wr <= tf_wr + 1;
        cnt   := cnt + 1;
      end if;
      -- a request without the handshake: i_tw_miss comes in the next clock
      tw_req <= tw_v and not i_tw_ready;
      if tw_v = '1' and i_tw_ready = '1' then
        tf_rd <= tf_rd + 1;
        cnt   := cnt - 1;
      elsif sp_on = '0' and tw_req = '1' and i_tw_miss = '1' then
        sp_on <= '1';
        sp_j  <= (others => '0');
      elsif sp_on = '1' then
        sp_j <= sp_j + 1;
        if sp_j = 3 then
          sp_on <= '0';
          tf_rd <= tf_rd + 1;
          cnt   := cnt - 1;
        end if;
      end if;
      tf_cnt <= cnt;
      if rst = '1' then
        tf_rd  <= (others => '0');
        tf_wr  <= (others => '0');
        tf_cnt <= 0;
        sp_on  <= '0';
        tw_req <= '0';
      end if;
    end if;
  end process;

end architecture rtl;
